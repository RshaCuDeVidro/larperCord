//! A identidade de cliente web que muda com o tempo, num lugar só (o formato está em
//! net/web_client.zig, net/build_web.zig e net/cookies.zig, que são testados):
//!
//!  - o build do cliente web: o guardado em disco (ou o do executável) vale para esta
//!    abertura inteira; uma vez por dia, no máximo, uma thread solta lê o de agora na
//!    página https://discord.com/app e guarda para a próxima. Ninguém espera essa
//!    busca: a primeira abertura usa o do executável;
//!  - o `client_launch_id` e o `launch_signature` desta abertura;
//!  - a sessão de uso (`client_heartbeat_session_id`, op 41) e o heartbeat de QoS
//!    (op 40), que dependem da janela em foco e de estar numa call;
//!  - os cookies do discord.com, por conta, guardados em ~/.config/larpercord/cookies/<ID>
//!    (pasta 700, arquivo 600), que só vão para https://discord.com (nunca para o CDN,
//!    o armazenamento dos anexos ou os plugins) e somem com a conta;
//!  - o fuso do `X-Discord-Timezone`.
//!
//! Nada daqui vai para o registro de depuração além do número do build.
const std = @import("std");
const builtin = @import("builtin");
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

extern fn RAND_bytes(buf: [*]u8, num: c_int) c_int;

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

/// 16 bytes sorteados: os do OpenSSL (que o app já liga); sem ele, os do SDL.
fn sorteio() [16]u8 {
    var b: [16]u8 = undefined;
    if (comptime !sys.web) if (RAND_bytes(&b, b.len) == 1) return b;
    var i: usize = 0;
    while (i < b.len) : (i += 4) std.mem.writeInt(u32, b[i..][0..4], c.SDL_rand_bits() ^ @as(u32, @truncate(c.SDL_GetPerformanceCounter() >> @intCast(i))), .little);
    return b;
}

// --- Esta abertura -------------------------------------------------------------------

var launch_pronto = false;
var launch_id: [36]u8 = undefined;
var launch_sig: [36]u8 = undefined;

/// Com a trava.
fn launch() void {
    if (launch_pronto) return;
    launch_id = web.uuid(sorteio(), web.sem_mascara);
    launch_sig = web.uuid(sorteio(), web.assinatura_limpa);
    launch_pronto = true;
}

var focado: std.atomic.Value(bool) = .init(true);

/// A janela está em foco (a interface avisa a cada quadro).
pub fn setFocused(f: bool) void {
    focado.store(f, .monotonic);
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

/// Sessão de uso e QoS do gateway (só a thread dele mexe; a trava é para a troca de
/// conta, quando a thread velha ainda pode estar terminando).
var sessao: web.SessaoTempo = .{};
var qos: web.Qos = .{};
var motivos: web.Motivos = .{};
/// Já houve um IDENTIFY nesta abertura (o primeiro é "COLD_START").
var identificou = false;

/// "X-Super-Properties: <base64>", com o zero no fim. `logado`: com a sessão de uso
/// (a tela de login não tem uma, como o cliente web sem conta).
pub fn superPropertiesLine(buf: []u8, logado: bool) ?[:0]const u8 {
    var json: [1536]u8 = undefined;
    const props = blk: {
        trava.lock();
        defer trava.unlock();
        launch();
        break :blk web.properties(&json, .{
            .build = buildNumber(),
            .launch_id = &launch_id,
            .launch_signature = &launch_sig,
            .heartbeat_session = if (logado) sessao.atual(nowMs()) else null,
            .focused = focado.load(.monotonic),
        }, null) catch return null;
    };
    const prefix = "X-Super-Properties: ";
    const n = std.base64.standard.Encoder.calcSize(props.len);
    if (prefix.len + n + 1 > buf.len) return null;
    @memcpy(buf[0..prefix.len], prefix);
    _ = std.base64.standard.Encoder.encode(buf[prefix.len..][0..n], props);
    buf[prefix.len + n] = 0;
    return buf[0 .. prefix.len + n :0];
}

/// O `properties` do IDENTIFY.
pub fn identifyProperties(buf: []u8) ?[]const u8 {
    trava.lock();
    defer trava.unlock();
    launch();
    // A sessão de uso nasce antes do IDENTIFY (com o foco), como a do cliente web, que a
    // leva nas propriedades e anuncia o mesmo ID no op 41 do READY. Sem isto, o primeiro
    // IDENTIFY saía sem `client_heartbeat_session_id` e o op 41 apresentava uma sessão
    // que o Discord nunca viu no IDENTIFY.
    _ = tickSessao(focado.load(.monotonic));
    const cold = !identificou;
    identificou = true;
    return web.properties(buf, .{
        .build = buildNumber(),
        .launch_id = &launch_id,
        .launch_signature = &launch_sig,
        .heartbeat_session = sessao.atual(nowMs()),
        .focused = focado.load(.monotonic),
    }, .{ .cold_start = cold }) catch null;
}

// --- O gateway -----------------------------------------------------------------------

/// A thread do gateway começou com este token: os cookies da conta dele, o build desta
/// abertura e uma sessão de uso nova (o cliente web também começa outra ao trocar de conta).
pub fn comecar(token: []const u8) void {
    vincular(cookies.contaDoToken(token) orelse 0);
    prepararBuild();
    trava.lock();
    defer trava.unlock();
    launch();
    sessao = .{};
    qos = .{};
    motivos = .{ .foco = focado.load(.monotonic) };
    _ = qos.mudou(motivos, false);
}

pub const Tick = struct {
    /// Mandar o op 41 (nasceu outra sessão de uso) e o heartbeat que vai junto.
    op41: bool = false,
    /// O app acabou de ficar em uso: um heartbeat na hora, com estes motivos.
    beat: ?web.Motivos = null,
};

fn tickSessao(ativo: bool) bool {
    const now = nowMs();
    const raw: [16]u8 = if (ativo and sessao.atual(now) == null) sorteio() else @splat(0);
    return sessao.tick(now, ativo, raw);
}

/// A cada volta do laço do gateway. `em_call`: numa call agora. `aberta`: o READY (ou o
/// RESUMED) já veio.
pub fn tick(em_call: bool, aberta: bool) Tick {
    trava.lock();
    defer trava.unlock();
    const m: web.Motivos = .{ .foco = focado.load(.monotonic), .call = em_call };
    var out: Tick = .{};
    if (m.foco != motivos.foco or m.call != motivos.call) {
        motivos = m;
        out.beat = qos.mudou(m, aberta);
    }
    if (tickSessao(m.ativo()) and aberta) out.op41 = true;
    return out;
}

/// READY: true = há uma sessão de uso para anunciar nesta conexão (op 41).
pub fn conectou() bool {
    trava.lock();
    defer trava.unlock();
    _ = tickSessao(motivos.ativo());
    return sessao.atual(nowMs()) != null;
}

/// O op 41 da sessão de uso de agora.
pub fn op41(buf: []u8) ?[]const u8 {
    trava.lock();
    defer trava.unlock();
    launch();
    return web.sessaoTempoOp(buf, &sessao, &launch_id) catch null;
}

/// O heartbeat (op 40). `agora`: os motivos de um heartbeat fora de hora que já foram
/// tirados do estado; null = os acumulados desde o anterior.
pub fn heartbeat(buf: []u8, seq: ?i64, agora: ?web.Motivos) ?[]const u8 {
    trava.lock();
    defer trava.unlock();
    const m = agora orelse qos.consumir();
    return web.qosHeartbeat(buf, seq, m) catch null;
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
    // A autorização da autenticação em duas etapas (5 minutos, net/seguranca_net.zig) vale
    // como a senha: não fica nem na memória nem no arquivo dos cookies.
    if (std.mem.startsWith(u8, std.mem.trimStart(u8, value, " "), "__Secure-recent_mfa=")) return;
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

/// Entrou pelo QR: os cookies da página de login viram os da conta (por cima dos que
/// ela já tinha guardados), como no navegador onde a pessoa entrou.
pub fn guardarDoLogin(login: *const cookies.Jar, conta: u64) void {
    if (conta == 0 or enderecos.local()) return;
    const j = alloc.create(cookies.Jar) catch return;
    defer alloc.destroy(j);
    j.* = .{};
    defer j.clear();
    lerArquivo(conta, j);
    j.merge(login, nowS());
    trava.lock();
    defer trava.unlock();
    escrever(conta, j);
    if (jar_ativo and jar_conta == conta) jar.merge(login, nowS());
}

// --- Fuso ----------------------------------------------------------------------------

/// Fuso IANA para o `X-Discord-Timezone`, como o navegador manda (o mesmo nos pedidos
/// da conta e nos da tela de login). Se não der para descobrir, null: melhor faltar do
/// que mentir.
pub fn timezone(buf: []u8) ?[]const u8 {
    if (c.SDL_getenv("TZ")) |v| {
        const raw = std.mem.span(v);
        const tz = if (raw.len > 0 and raw[0] == ':') raw[1..] else raw;
        if (validTimezone(tz)) return std.fmt.bufPrint(buf, "{s}", .{tz}) catch null;
    }
    switch (builtin.os.tag) {
        .windows => {
            const tz = windowsTimezone() orelse return null;
            return std.fmt.bufPrint(buf, "{s}", .{tz}) catch null;
        },
        else => {
            var link_buf: [4096]u8 = undefined;
            const n = c.readlink("/etc/localtime", &link_buf, link_buf.len);
            if (n > 0) {
                const path = link_buf[0..@intCast(n)];
                if (std.mem.indexOf(u8, path, "/zoneinfo/")) |i| {
                    const tz = path[i + "/zoneinfo/".len ..];
                    if (validTimezone(tz)) return std.fmt.bufPrint(buf, "{s}", .{tz}) catch null;
                }
            }
            return null;
        },
    }
}

var win_tz: [64]u8 = undefined;
var win_tz_len: std.atomic.Value(u8) = .init(0);
/// 0 = ainda não tentou, 1 = tentou e não tem, 2 = tem.
var win_tz_estado: std.atomic.Value(u8) = .init(0);

/// O Windows não tem o nome IANA no ambiente, mas o ICU dele (icu.dll, desde o Windows 10
/// 1903) converte o fuso do sistema, como o Chrome faz com o ICU que traz. Uma vez por
/// abertura (o Chrome também guarda o da página).
fn windowsTimezone() ?[]const u8 {
    switch (win_tz_estado.load(.acquire)) {
        1 => return null,
        2 => return win_tz[0..win_tz_len.load(.acquire)],
        else => {},
    }
    const achou = lerIcu();
    win_tz_estado.store(if (achou) 2 else 1, .release);
    return if (achou) win_tz[0..win_tz_len.load(.acquire)] else null;
}

fn lerIcu() bool {
    const GetDefaultTimeZone = *const fn ([*]u16, i32, *c_int) callconv(.c) i32;
    const lib = c.SDL_LoadObject("icu.dll") orelse return false;
    defer c.SDL_UnloadObject(lib);
    const f: GetDefaultTimeZone = @ptrCast(c.SDL_LoadFunction(lib, "ucal_getDefaultTimeZone") orelse return false);
    var w: [64]u16 = undefined;
    var ec: c_int = 0;
    const n = f(&w, w.len, &ec);
    // UErrorCode: > 0 é erro.
    if (ec > 0 or n <= 0 or n > w.len) return false;
    var tmp: [64]u8 = undefined;
    for (w[0..@intCast(n)], 0..) |ch, i| {
        if (ch > 0x7e) return false;
        tmp[i] = @intCast(ch);
    }
    const tz = tmp[0..@intCast(n)];
    if (!validTimezone(tz)) return false;
    @memcpy(win_tz[0..tz.len], tz);
    win_tz_len.store(@intCast(tz.len), .release);
    return true;
}

fn validTimezone(tz: []const u8) bool {
    if (tz.len == 0 or tz.len > 64) return false;
    if (tz[0] == '/' or std.mem.indexOf(u8, tz, "..") != null) return false;
    for (tz) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '/' or ch == '_' or ch == '-' or ch == '+')) return false;
    return std.mem.eql(u8, tz, "UTC") or std.mem.indexOfScalar(u8, tz, '/') != null;
}
