//! A identidade de cliente web que muda com o tempo, num lugar só (o formato está em
//! net/web_client.zig, net/build_web.zig e net/cookies.zig, que são testados):
//!
//!  - o build do cliente web: o guardado em disco (ou o do executável) vale para esta
//!    abertura inteira; uma vez por dia, no máximo, uma thread solta lê o de agora na
//!    página https://discord.com/app e guarda para a próxima. Ninguém espera essa
//!    busca: a primeira abertura usa o do executável;
//!  - os cookies do discord.com, por conta, guardados em ~/.config/larpercord/cookies/<ID>
//!    (pasta 700, arquivo 600), que só vão para https://discord.com (nunca para o CDN,
//!    o armazenamento dos anexos ou os plugins) e somem com a conta.
//!
//! Nada daqui vai para o registro de depuração além do número do build.
const std = @import("std");
const c = @import("c");
const sys = @import("../platform/sys.zig");
const fsutil = @import("../platform/fsutil.zig");
const debug_log = @import("../platform/debug_log.zig");
const web = @import("web_client.zig");
const build_web = @import("build_web.zig");
const cookies = @import("cookies.zig");
const enderecos = @import("enderecos.zig");
const proxy = @import("proxy.zig");

const alloc = std.heap.c_allocator;

/// Trava curta (nada de disco nem rede dentro dela, fora a gravação rara dos cookies).
const Trava = struct {
    v: std.atomic.Value(bool) = .init(false),
    fn lock(t: *Trava) void {
        while (t.v.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    }
    fn unlock(t: *Trava) void {
        t.v.store(false, .release);
    }
};
var trava: Trava = .{};

fn nowMs() i64 {
    var t: c.SDL_Time = 0;
    _ = c.SDL_GetCurrentTime(&t);
    return @divTrunc(t, 1_000_000);
}

fn nowS() i64 {
    return @divTrunc(nowMs(), 1000);
}

// --- O build do cliente web ----------------------------------------------------------

/// O melhor conhecido (0 = ainda nem leu o disco) e o desta abertura (0 = ninguém pediu).
var build_lido: std.atomic.Value(u32) = .init(0);
var build_fixo: std.atomic.Value(u32) = .init(0);
var build_comecou: std.atomic.Value(bool) = .init(false);

fn buildCachePath(buf: []u8) ?[:0]const u8 {
    var hb: [400]u8 = undefined;
    const base = sys.cacheHome(&hb) orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/larpercord/build-web", .{base}, 0) catch null;
}

fn lerBuildCache() ?build_web.Cache {
    var pb: [512]u8 = undefined;
    const path = buildCachePath(&pb) orelse return null;
    var size: usize = 0;
    const data = c.SDL_LoadFile(path.ptr, &size) orelse return null;
    defer c.SDL_free(data);
    if (size > 64) return null;
    return build_web.Cache.parse(@as([*]const u8, @ptrCast(data))[0..size]);
}

/// Uma vez por abertura, antes do primeiro pedido: o build guardado e, se ele tem mais
/// de um dia, a busca do de agora numa thread solta. Nunca espera a rede.
pub fn prepararBuild() void {
    if (build_comecou.swap(true, .acq_rel)) return;
    const cached: ?build_web.Cache = if (comptime sys.web) null else lerBuildCache();
    build_lido.store(build_web.choose(cached), .release);
    // O QA não fala com o Discord de verdade; o navegador não tem curl.
    if (comptime sys.web) return;
    if (enderecos.local()) return;
    if (cached) |cc| if (cc.fresh(nowS())) return;
    if (c.SDL_CreateThread(buscaMain, "build-web", null)) |t| c.SDL_DetachThread(t);
}

/// O `client_build_number` desta abertura: o primeiro pedido decide e ele não muda
/// mais (como uma página carregada). Se a busca terminar antes, já é o dela.
pub fn buildNumber() u32 {
    const f = build_fixo.load(.acquire);
    if (f != 0) return f;
    var n = build_lido.load(.acquire);
    if (n == 0) n = build_web.fallback;
    return build_fixo.cmpxchgStrong(0, n, .acq_rel, .acquire) orelse n;
}

const Corpo = struct {
    data: std.ArrayList(u8) = .empty,
    max: usize,
};

fn corpoCb(ptr: [*c]u8, size: usize, n: usize, user: ?*anyopaque) callconv(.c) usize {
    const b: *Corpo = @ptrCast(@alignCast(user.?));
    if (b.data.items.len + size * n > b.max) return 0;
    b.data.appendSlice(alloc, ptr[0 .. size * n]) catch return 0;
    return size * n;
}

/// Quem recebe os `Set-Cookie` de um pedido nosso ao discord.com fora do gateway.
pub const Recebe = struct {
    url: []const u8,
    /// A conta ligada (`conta`) ou o pote da entrada pelo QR (`pote`).
    conta: u64 = 0,
    pote: ?*cookies.Jar = null,
};

/// HEADERFUNCTION do curl para quem usa `Recebe`.
pub fn cabecalhoCb(ptr: [*c]u8, size: usize, n: usize, user: ?*anyopaque) callconv(.c) usize {
    const r: *const Recebe = @ptrCast(@alignCast(user.?));
    const line = ptr[0 .. size * n];
    const name = "set-cookie:";
    if (line.len > name.len and std.ascii.startsWithIgnoreCase(line, name)) {
        const value = std.mem.trim(u8, line[name.len..], " \t\r\n");
        if (r.pote) |p| {
            if (discordPath(r.url)) |path| _ = p.set(value, path, nowS());
        } else takeCookie(r.url, r.conta, value);
    }
    return size * n;
}

fn buscaMain(_: ?*anyopaque) callconv(.c) c_int {
    const n = buscarBuild() orelse return 0;
    if (!build_web.accept(n)) return 0;
    build_lido.store(n, .release);
    var pb: [512]u8 = undefined;
    var tb: [32]u8 = undefined;
    if (buildCachePath(&pb)) |path| {
        if (std.mem.lastIndexOfScalar(u8, path, '/')) |slash| _ = fsutil.ensureDir(path[0..slash]);
        if (build_web.Cache.write(.{ .number = n, .at = nowS() }, &tb)) |txt| {
            _ = fsutil.replacePrivate(path, txt);
        } else |_| {}
    }
    if (debug_log.isOn()) std.log.info("identidade: build do cliente web {d} (página do Discord)", .{n});
    return 0;
}

/// GET https://discord.com/app como o Chrome abre a página (sem conta; com os cookies
/// da conta ligada, como o mesmo navegador levaria).
fn buscarBuild() ?u32 {
    @import("../ui/images.zig").curlGlobalInit();
    const h = c.curl_easy_init() orelse return null;
    defer c.curl_easy_cleanup(h);
    sys.curlTls(h);
    const url = "https://discord.com/app";
    var hs: ?*c.struct_curl_slist = null;
    for ([_][*:0]const u8{
        "Sec-CH-UA: " ++ web.sec_ch_ua,
        "Sec-CH-UA-Mobile: ?0",
        "Sec-CH-UA-Platform: \"Windows\"",
        "Upgrade-Insecure-Requests: 1",
        "Accept: text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,image/apng,*/*;q=0.8,application/signed-exchange;v=b3;q=0.7",
        "Sec-Fetch-Site: none",
        "Sec-Fetch-Mode: navigate",
        "Sec-Fetch-User: ?1",
        "Sec-Fetch-Dest: document",
        "Accept-Language: " ++ web.accept_language,
        "Priority: u=0, i",
    }) |line| hs = c.curl_slist_append(hs, line);
    trava.lock();
    const conta = if (jar_ativo) jar_conta else 0;
    const ativo = jar_ativo;
    trava.unlock();
    if (ativo) addCookies(&hs, url, conta);
    defer if (hs) |l| c.curl_slist_free_all(l);
    var corpo: Corpo = .{ .max = build_web.max_pagina };
    defer corpo.data.deinit(alloc);
    var recebe: Recebe = .{ .url = url, .conta = conta };
    _ = c.curl_easy_setopt(h, c.CURLOPT_URL, url);
    _ = c.curl_easy_setopt(h, c.CURLOPT_PROTOCOLS_STR, "https");
    _ = c.curl_easy_setopt(h, c.CURLOPT_REDIR_PROTOCOLS_STR, "https");
    _ = c.curl_easy_setopt(h, c.CURLOPT_FOLLOWLOCATION, @as(c_long, 0));
    _ = c.curl_easy_setopt(h, c.CURLOPT_HTTPHEADER, hs);
    _ = c.curl_easy_setopt(h, c.CURLOPT_USERAGENT, web.user_agent.ptr);
    _ = c.curl_easy_setopt(h, c.CURLOPT_ACCEPT_ENCODING, sys.acceptEncoding());
    _ = c.curl_easy_setopt(h, c.CURLOPT_NOSIGNAL, @as(c_long, 1));
    _ = c.curl_easy_setopt(h, c.CURLOPT_CONNECTTIMEOUT, @as(c_long, 15));
    _ = c.curl_easy_setopt(h, c.CURLOPT_TIMEOUT, @as(c_long, 30));
    _ = c.curl_easy_setopt(h, c.CURLOPT_WRITEFUNCTION, corpoCb);
    _ = c.curl_easy_setopt(h, c.CURLOPT_WRITEDATA, &corpo);
    if (ativo) {
        _ = c.curl_easy_setopt(h, c.CURLOPT_HEADERFUNCTION, cabecalhoCb);
        _ = c.curl_easy_setopt(h, c.CURLOPT_HEADERDATA, &recebe);
    }
    var pb: proxy.Buf = undefined;
    if (proxy.forDiscord(&pb)) |p| _ = c.curl_easy_setopt(h, c.CURLOPT_PROXY, p.ptr);
    if (c.curl_easy_perform(h) != c.CURLE_OK) return null;
    var status: c_long = 0;
    _ = c.curl_easy_getinfo(h, c.CURLINFO_RESPONSE_CODE, &status);
    if (status != 200) return null;
    return build_web.fromPage(corpo.data.items);
}

// --- Propriedades --------------------------------------------------------------------

/// "X-Super-Properties: <base64>", com o zero no fim.
pub fn superPropertiesLine(buf: []u8) ?[:0]const u8 {
    var json: [1024]u8 = undefined;
    const props = web.properties(&json, buildNumber()) catch return null;
    const prefix = "X-Super-Properties: ";
    const n = std.base64.standard.Encoder.calcSize(props.len);
    if (prefix.len + n + 1 > buf.len) return null;
    @memcpy(buf[0..prefix.len], prefix);
    _ = std.base64.standard.Encoder.encode(buf[prefix.len..][0..n], props);
    buf[prefix.len + n] = 0;
    return buf[0 .. prefix.len + n :0];
}

/// O `properties` do IDENTIFY (o mesmo JSON do `X-Super-Properties`).
pub fn identifyProperties(buf: []u8) ?[]const u8 {
    return web.properties(buf, buildNumber()) catch null;
}
// --- O gateway -----------------------------------------------------------------------

/// A thread do gateway começou com este token: os cookies da conta dele e o build desta
/// abertura.
pub fn comecar(token: []const u8) void {
    vincular(cookies.contaDoToken(token) orelse 0);
    prepararBuild();
}

// --- Cookies -------------------------------------------------------------------------

var jar: cookies.Jar = .{};
var jar_conta: u64 = 0;
/// Há uma conta ligada (com `jar_conta` 0, um token sem ID: só na memória).
var jar_ativo = false;

/// A conta de um token (0 = sem ID nele).
pub fn contaDoToken(token: []const u8) u64 {
    return cookies.contaDoToken(token) orelse 0;
}

/// O caminho de uma URL do https://discord.com (null = outro host, outro esquema ou
/// outra porta: lá os cookies não vão nem são aceitos).
pub fn discordPath(url: []const u8) ?[]const u8 {
    const base = "https://discord.com";
    if (!std.mem.startsWith(u8, url, base)) return null;
    const rest = url[base.len..];
    if (rest.len == 0 or rest[0] != '/') return null;
    const end = std.mem.indexOfAny(u8, rest, "?#") orelse rest.len;
    return rest[0..end];
}

fn cookiePath(buf: []u8, conta: u64) ?[:0]const u8 {
    var nb: [40]u8 = undefined;
    return fsutil.configPath(buf, std.fmt.bufPrint(&nb, "cookies/{d}", .{conta}) catch return null);
}

fn lerArquivo(conta: u64, into: *cookies.Jar) void {
    var pb: [512]u8 = undefined;
    const path = cookiePath(&pb, conta) orelse return;
    if (!sys.ownerOnly(path.ptr)) return;
    var size: usize = 0;
    const data = c.SDL_LoadFile(path.ptr, &size) orelse return;
    const bytes = @as([*]u8, @ptrCast(data))[0..size];
    defer {
        std.crypto.secureZero(u8, bytes);
        c.SDL_free(data);
    }
    if (size > 64 * 1024) return;
    into.load(bytes, nowS());
}

/// Grava os persistentes de `from` no arquivo da conta (com a trava: duas threads
/// gravando ao mesmo tempo usariam o mesmo temporário).
fn escrever(conta: u64, from: *const cookies.Jar) void {
    if (conta == 0 or enderecos.local()) return;
    var pb: [512]u8 = undefined;
    const path = cookiePath(&pb, conta) orelse return;
    var out: std.ArrayList(u8) = .empty;
    defer {
        std.crypto.secureZero(u8, out.items);
        out.deinit(alloc);
    }
    from.write(&out, alloc) catch return;
    if (out.items.len == 0) {
        _ = c.unlink(path.ptr);
        return;
    }
    _ = fsutil.writePrivate(path, out.items);
}

/// Liga os cookies à conta desta sessão (os de outra conta saem da memória).
fn vincular(conta: u64) void {
    const novo = alloc.create(cookies.Jar) catch return;
    defer alloc.destroy(novo);
    novo.* = .{};
    defer novo.clear();
    if (conta != 0 and !enderecos.local()) lerArquivo(conta, novo);
    trava.lock();
    defer trava.unlock();
    jar.clear();
    jar = novo.*;
    jar_conta = conta;
    jar_ativo = true;
}

/// Põe os cookies num pedido a `url` (só https://discord.com, e só os da conta `conta`).
/// Em HTTP/2 vai um `Cookie` por cookie, como o Chrome; sem HTTP/2, todos num só.
pub fn addCookies(list: *?*c.struct_curl_slist, url: []const u8, conta: u64) void {
    trava.lock();
    defer trava.unlock();
    if (!jar_ativo or conta != jar_conta) return;
    addFrom(list, &jar, url);
}

/// O mesmo, de um pote que não é o da conta (a entrada pelo QR). Sem trava.
pub fn addFrom(list: *?*c.struct_curl_slist, from: *const cookies.Jar, url: []const u8) void {
    const path = discordPath(url) orelse return;
    var line: [1200]u8 = undefined;
    defer std.crypto.secureZero(u8, &line);
    const now = nowS();
    if (sys.curlHas(c.CURL_VERSION_HTTP2)) {
        var idx: [cookies.max]u8 = undefined;
        for (from.forRequest(path, now, &idx)) |i| {
            const k = &from.items[i];
            const l = std.fmt.bufPrintSentinel(&line, "Cookie: {s}={s}", .{ k.name(), k.value() }, 0) catch continue;
            list.* = c.curl_slist_append(list.*, l.ptr);
        }
    } else {
        var joined: [cookies.max * 1100]u8 = undefined;
        defer std.crypto.secureZero(u8, &joined);
        const v = from.header(path, now, &joined) orelse return;
        var big: [cookies.max * 1100 + 16]u8 = undefined;
        defer std.crypto.secureZero(u8, &big);
        const l = std.fmt.bufPrintSentinel(&big, "Cookie: {s}", .{v}, 0) catch return;
        list.* = c.curl_slist_append(list.*, l.ptr);
    }
}

/// Um `Set-Cookie` de uma resposta a `url`, para a conta `conta`.
pub fn takeCookie(url: []const u8, conta: u64, value: []const u8) void {
    const path = discordPath(url) orelse return;
    trava.lock();
    defer trava.unlock();
    if (!jar_ativo or conta != jar_conta) return;
    if (jar.set(value, path, nowS()) == .disco) escrever(jar_conta, &jar);
}

/// A conta saiu ou foi removida: os cookies dela somem da memória e do disco.
pub fn esquecerConta(conta: u64) void {
    if (conta == 0) return;
    trava.lock();
    if (jar_ativo and jar_conta == conta) {
        jar.clear();
        jar_ativo = false;
    }
    trava.unlock();
    var pb: [512]u8 = undefined;
    if (cookiePath(&pb, conta)) |p| _ = c.unlink(p.ptr);
}
