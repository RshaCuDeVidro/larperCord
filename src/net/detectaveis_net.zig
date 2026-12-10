//! A lista de jogos do Discord (core/detectaveis.zig) chegando: do disco primeiro (o
//! que foi guardado da última vez) e do Discord quando ela não existe ou tem mais de
//! um dia, perguntando pela ETag se mudou (sem mudança, nada vem). Só existe com
//! "Detectar jogos sozinho" ligado; desligado, a lista sai da memória. A resposta
//! inteira (uns 10 MB de JSON) vira a lista reduzida na hora e vai embora: o disco
//! ($XDG_CACHE_HOME/larpercord/detectaveis.txt e .meta) e a interface só veem a
//! reduzida. O pedido vai sem a conta (a lista é pública) e numa thread só dele, que
//! acaba no fim: o gateway não espera por ele.
//!
//! A interface (app_presenca.zig) chama `ensure` de tempos em tempos com a opção
//! ligada, `pump` quando a thread acorda ela e `stop` ao desligar. Só ela mexe na
//! lista de agora (`current`); a thread entrega numa caixa com trava.
const std = @import("std");
const c = @import("c");
const sys = @import("../platform/sys.zig");
const fsutil = @import("../platform/fsutil.zig");
const det = @import("../core/detectaveis.zig");
const jogos = @import("../core/jogos.zig");
const enderecos = @import("enderecos.zig");
const proxy = @import("proxy.zig");
const web = @import("web_client.zig");
const identidade = @import("identidade.zig");
const nowMs = @import("fake_gateway.zig").nowMs;

const alloc = std.heap.c_allocator;

pub const Phase = enum(u8) { off, loading, downloading, ready, failed };

/// O que a tela mostra embaixo da opção.
pub const Status = struct {
    phase: Phase = .off,
    games: usize = 0,
    /// ms Unix da última resposta do Discord (0 = nunca).
    fetched_ms: i64 = 0,
    /// Baixando a lista nova com a de antes ainda valendo.
    refreshing: bool = false,
};

var lock: ?*c.SDL_Mutex = null;
/// A vez de agora: a thread de uma vez anterior (desligou no meio) não entrega nada.
var gen = std.atomic.Value(u32).init(0);
/// Uma thread está de pé (no máximo uma por vez, de qualquer vez).
var busy = std.atomic.Value(bool).init(false);
var downloading = std.atomic.Value(bool).init(false);
var wake_fn: ?*const fn () void = null;

/// O que a thread entregou e a interface ainda não pegou (com `lock`).
const Inbox = struct {
    gen: u32 = 0,
    cat: ?*det.Catalog = null,
    meta: ?det.Meta = null,
    failed: bool = false,
};
var inbox: Inbox = .{};

// Da interface.
var current: ?*det.Catalog = null;
var meta: det.Meta = .{};
var on = false;
var disk_tried = false;
var failed_ms: i64 = 0;

/// A lista de agora (null = desligada, ou ainda sem lista). Só na thread da interface.
pub fn catalog() ?*const det.Catalog {
    return current;
}

pub fn status() Status {
    var s: Status = .{ .fetched_ms = meta.fetched_ms, .refreshing = downloading.load(.acquire) };
    if (!on) return s;
    if (current) |cat| {
        s.phase = .ready;
        s.games = cat.apps.len;
    } else if (busy.load(.acquire)) {
        s.phase = if (s.refreshing) .downloading else .loading;
    } else s.phase = if (failed_ms != 0) .failed else .loading;
    return s;
}

/// Com a opção ligada, de tempos em tempos: lê do disco na primeira vez e pergunta ao
/// Discord quando não há lista ou ela passou de um dia (`net`: há conta conectada de
/// verdade; o QA e a demonstração não baixam nada).
pub fn ensure(now_ms: i64, net: bool, wake: *const fn () void) void {
    wake_fn = wake;
    if (lock == null) lock = c.SDL_CreateMutex();
    if (!on) {
        on = true;
        _ = gen.fetchAdd(1, .acq_rel);
        disk_tried = false;
        failed_ms = 0;
    }
    if (busy.load(.acquire)) return;
    const may_fetch = net and (failed_ms == 0 or now_ms - failed_ms >= det.retry_ms);
    if (!disk_tried) {
        disk_tried = true;
        return start(.{ .gen = gen.load(.acquire), .disk = true, .fetch = may_fetch });
    }
    if (may_fetch and (current == null or det.stale(meta, now_ms))) start(.{ .gen = gen.load(.acquire), .disk = false, .fetch = true, .meta = if (current != null) meta else .{} });
}

/// Desligou: a lista sai da memória, e o que a thread de agora trouxer é jogado fora.
pub fn stop() void {
    if (!on) return;
    on = false;
    _ = gen.fetchAdd(1, .acq_rel);
    if (current) |cat| free(cat);
    current = null;
    meta = .{};
    disk_tried = false;
    failed_ms = 0;
    drop();
}

/// Quando a thread acorda a interface: pega o que ela trouxe. true = lista nova.
pub fn pump(now_ms: i64) bool {
    const m = lock orelse return false;
    c.SDL_LockMutex(m);
    const got = inbox;
    inbox = .{};
    c.SDL_UnlockMutex(m);
    if (got.gen != gen.load(.acquire) or !on) {
        if (got.cat) |cat| free(cat);
        return false;
    }
    if (got.meta) |mt| meta = mt;
    if (got.failed) failed_ms = now_ms;
    const cat = got.cat orelse return false;
    if (current) |old| free(old);
    current = cat;
    return true;
}

fn drop() void {
    const m = lock orelse return;
    c.SDL_LockMutex(m);
    const got = inbox;
    inbox = .{};
    c.SDL_UnlockMutex(m);
    if (got.cat) |cat| free(cat);
}

fn free(cat: *det.Catalog) void {
    cat.deinit(alloc);
    alloc.destroy(cat);
}

// --- A thread ----------------------------------------------------------------------

const Job = struct {
    gen: u32,
    /// Ler o que está no disco primeiro.
    disk: bool,
    /// Perguntar ao Discord se a lista falta ou passou de um dia.
    fetch: bool,
    /// A ETag e a hora da lista que a interface já tem.
    meta: det.Meta = .{},
};

fn start(job: Job) void {
    const j = alloc.create(Job) catch return;
    j.* = job;
    busy.store(true, .release);
    const t = c.SDL_CreateThread(threadMain, "jogos-discord", j) orelse {
        alloc.destroy(j);
        busy.store(false, .release);
        return;
    };
    c.SDL_DetachThread(t);
}

fn threadMain(arg: ?*anyopaque) callconv(.c) c_int {
    const job: *Job = @ptrCast(@alignCast(arg.?));
    defer alloc.destroy(job);
    run(job.*);
    busy.store(false, .release);
    // A interface olha de novo (mesmo sem nada novo: o "baixando…" da tela acaba).
    if (wake_fn) |w| w();
    return 0;
}

fn mine(g: u32) bool {
    return gen.load(.acquire) == g;
}

/// Entrega para a interface (que pega em `pump`), se ainda é a vez desta thread.
fn deliver(g: u32, cat: ?*det.Catalog, mt: ?det.Meta, failed: bool) void {
    const m = lock orelse {
        if (cat) |x| free(x);
        return;
    };
    c.SDL_LockMutex(m);
    if (!mine(g)) {
        c.SDL_UnlockMutex(m);
        if (cat) |x| free(x);
        return;
    }
    if (inbox.gen != g) {
        // O que sobrou de uma vez anterior, que a interface nunca pegou.
        if (inbox.cat) |old| free(old);
        inbox = .{ .gen = g };
    }
    if (cat) |x| {
        if (inbox.cat) |old| free(old);
        inbox.cat = x;
    }
    if (mt) |x| inbox.meta = x;
    if (failed) inbox.failed = true;
    c.SDL_UnlockMutex(m);
    if (wake_fn) |w| w();
}

fn run(job: Job) void {
    var have = job.meta.fetched_ms != 0;
    var mt = job.meta;
    if (job.disk) {
        if (readDisk()) |got| {
            have = true;
            mt = got.meta;
            deliver(job.gen, got.cat, got.meta, false);
        }
    }
    if (!mine(job.gen)) return;
    // Sem lista nenhuma e sem poder perguntar agora: a tela diz que não veio.
    if (!job.fetch) {
        if (!have) deliver(job.gen, null, null, true);
        return;
    }
    if (have and !det.stale(mt, nowMs())) return;
    downloading.store(true, .release);
    defer downloading.store(false, .release);
    const t0 = nowMs();
    var got = fetch(if (have) mt.etag() else "") orelse {
        std.log.warn("lista de jogos do Discord: sem resposta", .{});
        return deliver(job.gen, null, null, true);
    };
    defer got.body.deinit(alloc);
    if (got.status == 304 and have) {
        mt.fetched_ms = nowMs();
        if (mine(job.gen)) writeMeta(mt);
        std.log.info("lista de jogos do Discord: não mudou", .{});
        return deliver(job.gen, null, mt, false);
    }
    if (got.status != 200) {
        std.log.warn("lista de jogos do Discord: HTTP {d}", .{got.status});
        return deliver(job.gen, null, null, true);
    }
    const cat = alloc.create(det.Catalog) catch return deliver(job.gen, null, null, true);
    cat.* = det.parseJson(alloc, got.body.items, jogos.native) catch |e| {
        alloc.destroy(cat);
        std.log.warn("lista de jogos do Discord: resposta que não deu para ler ({s})", .{@errorName(e)});
        return deliver(job.gen, null, null, true);
    };
    var fresh: det.Meta = .{ .fetched_ms = nowMs() };
    fresh.setEtag(got.etag.etag());
    std.log.info("lista de jogos do Discord: {d} jogos, {d} executáveis, {d} KB na memória (resposta de {d} KB em {d} ms)", .{ cat.apps.len, cat.exes.len, cat.bytes() / 1024, got.body.items.len / 1024, nowMs() - t0 });
    // Libera os MB da resposta antes de gravar.
    got.body.clearAndFree(alloc);
    if (mine(job.gen) and writeCatalog(cat)) writeMeta(fresh);
    deliver(job.gen, cat, fresh, false);
}

// --- Disco -------------------------------------------------------------------------

fn path(buf: []u8, ext: []const u8) ?[:0]const u8 {
    var hb: [512]u8 = undefined;
    const base = sys.cacheHome(&hb) orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/larpercord/detectaveis.{s}", .{ base, ext }, 0) catch null;
}

fn dir(buf: []u8) ?[]const u8 {
    var hb: [512]u8 = undefined;
    const base = sys.cacheHome(&hb) orelse return null;
    return std.fmt.bufPrint(buf, "{s}/larpercord", .{base}) catch null;
}

const FromDisk = struct { cat: *det.Catalog, meta: det.Meta };

fn readDisk() ?FromDisk {
    var pb: [600]u8 = undefined;
    var mt: det.Meta = .{};
    {
        const p = path(&pb, "meta") orelse return null;
        var size: usize = 0;
        const data = c.SDL_LoadFile(p.ptr, &size) orelse return null;
        defer c.SDL_free(data);
        mt = det.Meta.parse(@as([*]const u8, @ptrCast(data))[0..@min(size, 512)]);
    }
    const p = path(&pb, "txt") orelse return null;
    var size: usize = 0;
    const data = c.SDL_LoadFile(p.ptr, &size) orelse return null;
    defer c.SDL_free(data);
    const cat = alloc.create(det.Catalog) catch return null;
    cat.* = det.readCache(alloc, @as([*]const u8, @ptrCast(data))[0..size], jogos.native) catch {
        alloc.destroy(cat);
        // Estragado: sai do caminho, e a próxima vez baixa de novo.
        _ = c.unlink(p.ptr);
        return null;
    };
    return .{ .cat = cat, .meta = mt };
}

fn writeCatalog(cat: *const det.Catalog) bool {
    var db: [600]u8 = undefined;
    if (!fsutil.ensureDir(dir(&db) orelse return false)) return false;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(alloc);
    det.writeCache(cat, alloc, &out) catch return false;
    var pb: [600]u8 = undefined;
    return fsutil.replacePrivate(path(&pb, "txt") orelse return false, out.items);
}

fn writeMeta(mt: det.Meta) void {
    var db: [600]u8 = undefined;
    if (!fsutil.ensureDir(dir(&db) orelse return)) return;
    var b: [256]u8 = undefined;
    var pb: [600]u8 = undefined;
    _ = fsutil.replacePrivate(path(&pb, "meta") orelse return, mt.write(&b));
}

// --- Rede --------------------------------------------------------------------------

const Got = struct {
    status: c_long = 0,
    etag: det.Meta = .{},
    body: std.ArrayList(u8) = .empty,
};

fn bodyCb(ptr: [*c]u8, size: usize, n: usize, ud: ?*anyopaque) callconv(.c) usize {
    const got: *Got = @ptrCast(@alignCast(ud.?));
    const total = size * n;
    if (got.body.items.len + total > det.max_body) return 0;
    got.body.appendSlice(alloc, ptr[0..total]) catch return 0;
    return total;
}

fn headerCb(ptr: [*c]u8, size: usize, n: usize, ud: ?*anyopaque) callconv(.c) usize {
    const got: *Got = @ptrCast(@alignCast(ud.?));
    const line: []const u8 = ptr[0 .. size * n];
    if (std.ascii.startsWithIgnoreCase(line, "etag:")) got.etag.setEtag(line[5..]);
    return size * n;
}

/// GET /applications/detectable (com If-None-Match quando já há lista). null = sem rede.
fn fetch(etag: []const u8) ?Got {
    @import("../ui/images.zig").curlGlobalInit();
    const h = c.curl_easy_init() orelse return null;
    defer c.curl_easy_cleanup(h);
    sys.curlTls(h);
    var url_buf: [160]u8 = undefined;
    const url = std.fmt.bufPrintSentinel(&url_buf, "{s}/v9/applications/detectable", .{enderecos.apiRaiz()}, 0) catch return null;
    // Sem token, como a página sem conta: as mesmas propriedades dos outros pedidos, sem a
    // sessão de uso.
    var super_buf: [2304]u8 = undefined;
    const super_line = identidade.superPropertiesLine(&super_buf, false) orelse return null;
    var tag_buf: [256]u8 = undefined;
    var hs: ?*c.struct_curl_slist = null;
    defer if (hs) |l| c.curl_slist_free_all(l);
    for ([_][*:0]const u8{
        super_line.ptr,
        "Accept: */*",
        "Sec-CH-UA: " ++ web.sec_ch_ua,
        "Sec-CH-UA-Mobile: ?0",
        "Sec-CH-UA-Platform: \"Windows\"",
        "Referer: https://discord.com/channels/@me",
        "Sec-Fetch-Dest: empty",
        "Sec-Fetch-Mode: cors",
        "Sec-Fetch-Site: same-origin",
        "X-Discord-Locale: en-US",
        "Accept-Language: en-US,en;q=0.9",
    }) |line| hs = c.curl_slist_append(hs, line);
    if (etag.len > 0) if (std.fmt.bufPrintSentinel(&tag_buf, "If-None-Match: {s}", .{etag}, 0)) |line| {
        hs = c.curl_slist_append(hs, line.ptr);
    } else |_| {};
    var got: Got = .{};
    _ = c.curl_easy_setopt(h, c.CURLOPT_URL, url.ptr);
    _ = c.curl_easy_setopt(h, c.CURLOPT_PROTOCOLS_STR, enderecos.protocolosRest());
    _ = c.curl_easy_setopt(h, c.CURLOPT_REDIR_PROTOCOLS_STR, enderecos.protocolosRest());
    _ = c.curl_easy_setopt(h, c.CURLOPT_HTTPHEADER, hs);
    _ = c.curl_easy_setopt(h, c.CURLOPT_USERAGENT, web.user_agent.ptr);
    _ = c.curl_easy_setopt(h, c.CURLOPT_ACCEPT_ENCODING, sys.acceptEncoding());
    _ = c.curl_easy_setopt(h, c.CURLOPT_NOSIGNAL, @as(c_long, 1));
    _ = c.curl_easy_setopt(h, c.CURLOPT_CONNECTTIMEOUT, @as(c_long, 15));
    // Uns MB numa rede lenta: sem teto de tempo, mas sem ficar parado.
    _ = c.curl_easy_setopt(h, c.CURLOPT_LOW_SPEED_LIMIT, @as(c_long, 1024));
    _ = c.curl_easy_setopt(h, c.CURLOPT_LOW_SPEED_TIME, @as(c_long, 30));
    _ = c.curl_easy_setopt(h, c.CURLOPT_WRITEFUNCTION, bodyCb);
    _ = c.curl_easy_setopt(h, c.CURLOPT_WRITEDATA, &got);
    _ = c.curl_easy_setopt(h, c.CURLOPT_HEADERFUNCTION, headerCb);
    _ = c.curl_easy_setopt(h, c.CURLOPT_HEADERDATA, &got);
    var pb: proxy.Buf = undefined;
    if (proxy.forDiscord(&pb)) |p| _ = c.curl_easy_setopt(h, c.CURLOPT_PROXY, p.ptr);
    if (c.curl_easy_perform(h) != c.CURLE_OK) {
        got.body.deinit(alloc);
        return null;
    }
    _ = c.curl_easy_getinfo(h, c.CURLINFO_RESPONSE_CODE, &got.status);
    return got;
}
