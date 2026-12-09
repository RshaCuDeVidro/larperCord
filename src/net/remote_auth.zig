//! A entrada pelo celular na tela de login: uma thread abre o socket do remote auth do
//! Discord, mostra o QR (o link com a impressão digital da nossa chave), conta quem
//! escaneou e, quando a pessoa confirma no celular, troca o ticket pelo token na API e
//! o decifra com a chave da tentativa. O token sai daqui exatamente como um colado no
//! campo: a tela de login segue o mesmo caminho (app.zig `loginResult`), inclusive o
//! "Lembrar neste computador" (chaveiro / Gerenciador de Credenciais).
//!
//! Antes do socket, como a página de login do navegador, a thread pede os experimentos
//! sem conta: a resposta traz a "impressão digital" desta visita, que vai no
//! `X-Fingerprint` da troca do ticket, e os primeiros cookies do discord.com, que vão
//! nela também e, se der certo, viram os da conta (net/identidade.zig).
//!
//! As mensagens e a ordem delas estão em net/remote_auth_proto.zig; a chave RSA, em
//! net/rsa_oaep.zig. A interface só lê `snapshot` e pega o token com `takeToken`. Uma
//! tentativa nova (ou `cancel`) deixa a anterior para trás: ela para no próximo passo
//! sem escrever mais nada. A chave, o ticket e o token são zerados ao sair.
const std = @import("std");
const c = @import("c");
const sys = @import("../platform/sys.zig");
const platform = @import("../platform/window.zig");
const proto = @import("remote_auth_proto.zig");
const rsa = @import("rsa_oaep.zig");
const web = @import("web_client.zig");
const identidade = @import("identidade.zig");
const cookies = @import("cookies.zig");
const enderecos = @import("enderecos.zig");
const proxy = @import("proxy.zig");
const debug_log = @import("../platform/debug_log.zig");
const captcha = @import("../core/captcha.zig");

pub const Stage = enum(u8) {
    idle,
    /// Fazendo a chave e abrindo o socket.
    starting,
    /// O QR está na tela.
    code,
    /// Alguém escaneou: falta confirmar no celular.
    scanned,
    /// O token chegou: a tela pega com `takeToken`.
    done,
    failed,
    /// A pessoa recusou no celular.
    cancelled,
    /// Ninguém escaneou a tempo (o Discord fecha o código em uns 2 minutos).
    expired,
    /// A troca do ticket levou um captcha: a janelinha está aberta (o app pega o
    /// desafio com `takeDesafio` e devolve a resposta com `responderCaptcha`).
    captcha,
};

/// `captcha`: não deu para mostrar o captcha (ou a repetição levou outro);
/// `captcha_cancelado`: a pessoa fechou a janelinha sem resolver.
pub const Why = enum(u8) { none, network, protocol, key, captcha, captcha_cancelado, rate_limited, refused };

/// O que a tela de login mostra. Cópia: a thread continua mexendo no dela.
pub const Snapshot = struct {
    stage: Stage = .idle,
    why: Why = .none,
    link_buf: [proto.link_prefix.len + proto.fingerprint_len]u8 = undefined,
    link_len: u8 = 0,
    user_id: u64 = 0,
    name_buf: [128]u8 = undefined,
    name_len: u8 = 0,
    avatar_buf: [64]u8 = undefined,
    avatar_len: u8 = 0,

    pub fn link(s: *const Snapshot) []const u8 {
        return s.link_buf[0..s.link_len];
    }
    pub fn name(s: *const Snapshot) []const u8 {
        return s.name_buf[0..s.name_len];
    }
    pub fn avatar(s: *const Snapshot) ?[]const u8 {
        return if (s.avatar_len > 0) s.avatar_buf[0..s.avatar_len] else null;
    }
};

var lock: ?*c.SDL_Mutex = null;
var shared: Snapshot = .{};
/// O token decifrado, até a tela pegar (zerado depois).
var token_buf: [256]u8 = undefined;
var token_len: usize = 0;
/// A tentativa de agora: a thread de uma tentativa velha vê que mudou e para.
var session: std.atomic.Value(u32) = .init(0);
var wake_type: u32 = 0;
/// O captcha da troca: o desafio até o app pegar, e a resposta (ou a desistência) até a
/// thread pegar. Tudo sob o `lock`.
var desafio_pub: ?captcha.Desafio = null;
var resposta: ?captcha.Segredo = null;
/// A pessoa desistiu (0 = não; 1 = fechou a janelinha; 2 = a janelinha não existe aqui).
var desistiu: u8 = 0;

fn enter() void {
    if (lock) |m| c.SDL_LockMutex(m);
}
fn leave() void {
    if (lock) |m| c.SDL_UnlockMutex(m);
}

fn current(mine: u32) bool {
    return session.load(.acquire) == mine;
}

/// Muda o que a tela vê (só se ainda é a tentativa de agora) e acorda a interface.
fn publish(mine: u32, f: anytype) void {
    enter();
    const ok = current(mine);
    if (ok) f.apply(&shared);
    leave();
    if (ok) platform.Window.wake(wake_type, .qr);
}

const SetStage = struct {
    stage: Stage,
    why: Why = .none,
    fn apply(s: SetStage, sh: *Snapshot) void {
        sh.stage = s.stage;
        sh.why = s.why;
    }
};

/// Começa uma tentativa (a anterior, se houver, fica para trás). `wake`: o tipo do
/// evento que acorda a interface.
pub fn start(wake: u32) void {
    if (lock == null) lock = c.SDL_CreateMutex();
    wake_type = wake;
    const mine = session.fetchAdd(1, .acq_rel) + 1;
    enter();
    shared = .{ .stage = .starting };
    std.crypto.secureZero(u8, &token_buf);
    token_len = 0;
    leave();
    const arg: ?*anyopaque = @ptrFromInt(@as(usize, mine));
    if (c.SDL_CreateThread(threadMain, "qr-login", arg)) |t| {
        // Solta: uma rede travada não segura o fechamento do app.
        c.SDL_DetachThread(t);
    } else {
        enter();
        shared.stage = .failed;
        shared.why = .network;
        leave();
    }
}

/// Os prints e os clipes da documentação (app_cena.zig): a tela do QR com `link`, um
/// endereço de demonstração, sem abrir conexão nenhuma com o Discord.
pub fn demonstracao(link: []const u8) void {
    if (lock == null) lock = c.SDL_CreateMutex();
    _ = session.fetchAdd(1, .acq_rel);
    enter();
    shared = .{ .stage = .code };
    const n: u8 = @intCast(@min(link.len, shared.link_buf.len));
    @memcpy(shared.link_buf[0..n], link[0..n]);
    shared.link_len = n;
    leave();
}

/// Larga a tentativa (saiu da tela do QR, entrou de outro jeito, fechou o app).
pub fn cancel() void {
    _ = session.fetchAdd(1, .acq_rel);
    enter();
    shared = .{};
    std.crypto.secureZero(u8, &token_buf);
    token_len = 0;
    limparCaptcha();
    leave();
}

/// (Com o lock.)
fn limparCaptcha() void {
    if (desafio_pub) |d| d.deinit(std.heap.c_allocator);
    desafio_pub = null;
    if (resposta) |k| k.free(std.heap.c_allocator);
    resposta = null;
    desistiu = 0;
}

/// O desafio do captcha da troca, uma vez (o app abre a janelinha). Quem pega solta.
pub fn takeDesafio() ?captcha.Desafio {
    enter();
    defer leave();
    const d = desafio_pub orelse return null;
    desafio_pub = null;
    return d;
}

/// A resposta do captcha: a troca sai de novo com ela (a resposta passa a ser daqui).
pub fn responderCaptcha(chave: captcha.Segredo) void {
    enter();
    defer leave();
    if (shared.stage != .captcha) return chave.free(std.heap.c_allocator);
    if (resposta) |k| k.free(std.heap.c_allocator);
    resposta = chave;
}

/// A pessoa fechou a janelinha, ou ela não abriu (`sem_webview`: este sistema não tem
/// o WebKitGTK/WebView2): a entrada para com o motivo.
pub fn desistirCaptcha(sem_webview: bool) void {
    enter();
    defer leave();
    desistiu = if (sem_webview) 2 else 1;
}

pub fn snapshot() Snapshot {
    enter();
    defer leave();
    return shared;
}

/// O token (uma vez só): vai para `out` e é zerado aqui.
pub fn takeToken(out: []u8) ?[]u8 {
    enter();
    defer leave();
    if (shared.stage != .done or token_len == 0 or token_len > out.len) return null;
    @memcpy(out[0..token_len], token_buf[0..token_len]);
    const n = token_len;
    std.crypto.secureZero(u8, &token_buf);
    token_len = 0;
    shared = .{};
    return out[0..n];
}

fn threadMain(arg: ?*anyopaque) callconv(.c) c_int {
    const mine: u32 = @intCast(@intFromPtr(arg));
    const why = run(mine);
    if (why != .none) {
        // Ninguém escaneou a tempo é diferente de dar errado.
        publish(mine, SetStage{ .stage = if (why == .expired_code) .expired else if (why == .cancelled_phone) .cancelled else .failed, .why = whyOf(why) });
    }
    return 0;
}

const End = enum { none, expired_code, cancelled_phone, network, protocol, key, captcha, captcha_cancelado, rate_limited, refused };

fn whyOf(e: End) Why {
    return switch (e) {
        .none, .expired_code, .cancelled_phone => .none,
        .network => .network,
        .protocol => .protocol,
        .key => .key,
        .captcha => .captcha,
        .captcha_cancelado => .captcha_cancelado,
        .rate_limited => .rate_limited,
        .refused => .refused,
    };
}

fn nowMs() i64 {
    return @intCast(c.SDL_GetTicks());
}

/// A tentativa inteira. `.none` = terminou (com o token na tela ou largada).
fn run(mine: u32) End {
    // O Discord de mentira do QA é local: esta entrada nunca vai ao de verdade nele.
    if (enderecos.local()) return .network;
    @import("../ui/images.zig").curlGlobalInit();
    identidade.prepararBuild();
    // Os cookies desta visita à página de login (só na memória até a pessoa entrar).
    const pote = std.heap.c_allocator.create(cookies.Jar) catch return .network;
    pote.* = .{};
    defer {
        pote.clear();
        std.heap.c_allocator.destroy(pote);
    }
    var visita_buf: [128]u8 = undefined;
    const visita = experimentos(pote, &visita_buf);
    if (!current(mine)) return .none;
    const key = rsa.Key.generate() orelse return .key;
    defer key.deinit();
    var spki_buf: [600]u8 = undefined;
    const spki = key.spki(&spki_buf) orelse return .key;
    var fp_buf: [proto.fingerprint_len]u8 = undefined;
    const fp = proto.fingerprint(spki, &fp_buf);
    if (!current(mine)) return .none;

    const h = c.curl_easy_init() orelse return .network;
    defer c.curl_easy_cleanup(h);
    sys.curlTlsWebSocket(h);
    _ = c.curl_easy_setopt(h, c.CURLOPT_URL, proto.gateway_url);
    _ = c.curl_easy_setopt(h, c.CURLOPT_CONNECT_ONLY, @as(c_long, 2));
    _ = c.curl_easy_setopt(h, c.CURLOPT_USERAGENT, web.user_agent.ptr);
    _ = c.curl_easy_setopt(h, c.CURLOPT_CONNECTTIMEOUT, @as(c_long, 15));
    _ = c.curl_easy_setopt(h, c.CURLOPT_NOSIGNAL, @as(c_long, 1));
    _ = c.curl_easy_setopt(h, c.CURLOPT_PROTOCOLS_STR, "https,wss");
    _ = c.curl_easy_setopt(h, c.CURLOPT_REDIR_PROTOCOLS_STR, "https,wss");
    // O socket só aceita a origem do próprio Discord.
    var hs: ?*c.struct_curl_slist = null;
    hs = c.curl_slist_append(hs, "Origin: https://discord.com");
    defer if (hs) |l| c.curl_slist_free_all(l);
    if (hs) |l| _ = c.curl_easy_setopt(h, c.CURLOPT_HTTPHEADER, l);
    var pb: proxy.Buf = undefined;
    if (proxy.forDiscord(&pb)) |p| _ = c.curl_easy_setopt(h, c.CURLOPT_PROXY, p.ptr);
    if (c.curl_easy_perform(h) != c.CURLE_OK) return .network;
    var sock: sys.Socket = sys.no_socket;
    _ = c.curl_easy_getinfo(h, c.CURLINFO_ACTIVESOCKET, &sock);

    var phase: proto.Phase = .connected;
    // Até o hello dizer outra coisa: 5 minutos no máximo, como teto local.
    var deadline = nowMs() + 300_000;
    var hb_ms: i64 = 0;
    var next_hb: i64 = std.math.maxInt(i64);
    var acked = true;
    var frame: std.ArrayList(u8) = .empty;
    defer frame.deinit(std.heap.c_allocator);
    var buf: [16 * 1024]u8 = undefined;
    var out: [1024]u8 = undefined;
    while (true) {
        if (!current(mine)) return .none;
        const now = nowMs();
        if (now >= deadline) return if (phase == .shown) .expired_code else .network;
        if (now >= next_hb) {
            // Sem resposta ao anterior: a conexão morreu.
            if (!acked) return .network;
            if (!sendText(h, sock, proto.heartbeat_frame)) return .network;
            acked = false;
            next_hb = now + hb_ms;
        }
        // Espera o socket, no máximo 250 ms (para ver se a tentativa ainda vale).
        var pfd = [1]sys.PollFd{.{ .fd = sock, .events = c.POLLIN, .revents = 0 }};
        sys.poll(&pfd, 1, @intCast(std.math.clamp(@min(deadline, next_hb) - now, 0, 250)));
        while (true) {
            var got: usize = 0;
            var meta: [*c]const c.struct_curl_ws_frame = null;
            const rc = c.curl_ws_recv(h, &buf, buf.len, &got, &meta);
            if (rc == c.CURLE_AGAIN) break;
            if (rc != c.CURLE_OK or meta == null) return .network;
            if (meta.*.flags & c.CURLWS_CLOSE != 0) {
                const code: u16 = if (got >= 2) (@as(u16, buf[0]) << 8) | buf[1] else 0;
                return if (code == proto.close_timeout and phase == .shown) .expired_code else .network;
            }
            if (meta.*.flags & (c.CURLWS_PING | c.CURLWS_PONG) != 0) continue;
            if (frame.items.len + got > 64 * 1024) return .protocol;
            frame.appendSlice(std.heap.c_allocator, buf[0..got]) catch return .network;
            if (meta.*.bytesleft != 0 or meta.*.flags & c.CURLWS_CONT != 0) continue;
            defer frame.clearRetainingCapacity();

            var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
            defer arena.deinit();
            const msg = proto.parse(arena.allocator(), frame.items) orelse return .protocol;
            if (msg == .cancel) return .cancelled_phone;
            phase = proto.next(phase, msg) orelse return .protocol;
            if (debug_log.isOn()) std.log.info("qr: {t}", .{msg});
            switch (msg) {
                .hello => |hl| {
                    hb_ms = hl.heartbeat_ms;
                    next_hb = nowMs() + hb_ms;
                    if (hl.timeout_ms > 0) deadline = @min(deadline, nowMs() + @max(hl.timeout_ms, 1000));
                    const f = proto.initFrame(&out, spki) catch return .protocol;
                    if (!sendText(h, sock, f)) return .network;
                },
                .nonce_proof => |enc| {
                    var nonce: [rsa.block]u8 = undefined;
                    defer std.crypto.secureZero(u8, &nonce);
                    const plain = decryptB64(key, enc, &nonce) orelse return .protocol;
                    const f = proto.nonceProofFrame(&out, plain) catch return .protocol;
                    if (!sendText(h, sock, f)) return .network;
                },
                .pending_remote_init => |theirs| {
                    // A impressão digital tem que ser a da nossa chave: é ela que liga o
                    // QR da tela a esta tentativa.
                    if (!std.mem.eql(u8, theirs, fp)) return .protocol;
                    publish(mine, ShowCode{ .fp = fp });
                },
                .pending_ticket => |enc| {
                    var payload: [rsa.block]u8 = undefined;
                    defer std.crypto.secureZero(u8, &payload);
                    const plain = decryptB64(key, enc, &payload) orelse return .protocol;
                    publish(mine, ShowUser{ .user = proto.parseUser(plain) });
                },
                .pending_login => |ticket| {
                    // O socket já disse tudo: fecha e troca o ticket pelo token.
                    var tb: [proto.max_ticket]u8 = undefined;
                    defer std.crypto.secureZero(u8, &tb);
                    @memcpy(tb[0..ticket.len], ticket);
                    var sent: usize = 0;
                    _ = c.curl_ws_send(h, "", 0, &sent, 0, c.CURLWS_CLOSE);
                    return exchange(mine, key, tb[0..ticket.len], pote, visita, null);
                },
                .heartbeat_ack => acked = true,
                .cancel, .other => {},
            }
        }
    }
}

/// Publica o desafio para o app abrir a janelinha e espera a resposta (até 5 minutos, ou
/// até a pessoa desistir ou a tentativa ser largada). null = sem resposta.
fn esperarCaptcha(mine: u32, d: *const captcha.Desafio) ?captcha.Segredo {
    enter();
    const ok = current(mine);
    if (ok) {
        limparCaptcha();
        desafio_pub = d.clone(std.heap.c_allocator) catch null;
        shared.stage = .captcha;
    }
    const publicado = ok and desafio_pub != null;
    leave();
    if (!publicado) return null;
    platform.Window.wake(wake_type, .qr);
    const fim = nowMs() + 300_000;
    while (current(mine) and nowMs() < fim) {
        enter();
        if (resposta) |k| {
            resposta = null;
            leave();
            return k;
        }
        const off = desistiu != 0;
        leave();
        if (off) return null;
        c.SDL_Delay(100);
    }
    return null;
}

const ShowCode = struct {
    fp: []const u8,
    fn apply(s: ShowCode, sh: *Snapshot) void {
        const l = proto.link(&sh.link_buf, s.fp) catch return;
        sh.link_len = @intCast(l.len);
        sh.stage = .code;
    }
};

const ShowUser = struct {
    user: ?proto.Scanned,
    fn apply(s: ShowUser, sh: *Snapshot) void {
        sh.stage = .scanned;
        const u = s.user orelse return;
        sh.user_id = u.id;
        const n = @min(u.name.len, sh.name_buf.len);
        @memcpy(sh.name_buf[0..n], u.name[0..n]);
        sh.name_len = @intCast(n);
        const a = u.avatar orelse "";
        const m = @min(a.len, sh.avatar_buf.len);
        @memcpy(sh.avatar_buf[0..m], a[0..m]);
        sh.avatar_len = @intCast(m);
    }
};

const Done = struct {
    fn apply(_: Done, sh: *Snapshot) void {
        sh.stage = .done;
    }
};

fn decryptB64(key: rsa.Key, b64: []const u8, out: *[rsa.block]u8) ?[]u8 {
    var cipher: [rsa.block * 2]u8 = undefined;
    const bytes = proto.decode(&cipher, b64) orelse return null;
    return key.decrypt(bytes, out);
}

/// Uma mensagem de texto inteira no socket (o curl pode mandar aos pedaços).
fn sendText(h: *c.CURL, sock: sys.Socket, data: []const u8) bool {
    var off: usize = 0;
    var first = true;
    var waited: u32 = 0;
    while (off < data.len) {
        var sent: usize = 0;
        const flags: c_uint = if (first) c.CURLWS_TEXT else c.CURLWS_CONT;
        const rc = c.curl_ws_send(h, data.ptr + off, data.len - off, &sent, 0, flags);
        if (rc == c.CURLE_AGAIN) {
            waited += 1;
            if (waited > 100) return false;
            var pfd = [1]sys.PollFd{.{ .fd = sock, .events = c.POLLOUT, .revents = 0 }};
            sys.poll(&pfd, 1, 20);
            continue;
        }
        if (rc != c.CURLE_OK or sent == 0) return false;
        off += sent;
        first = false;
    }
    return true;
}

fn writeCb(ptr: [*c]u8, size: usize, n: usize, user: ?*anyopaque) callconv(.c) usize {
    const body: *std.ArrayList(u8) = @ptrCast(@alignCast(user.?));
    if (body.items.len + size * n > 64 * 1024) return 0;
    body.appendSlice(std.heap.c_allocator, ptr[0 .. size * n]) catch return 0;
    return size * n;
}

/// Os cabeçalhos da página de login: os mesmos dos pedidos da conta (net/discord.zig),
/// sem o token e sem a sessão de uso, com a impressão digital da visita e os cookies dela.
const Linhas = struct {
    super: [2200]u8 = undefined,
    fp: [160]u8 = undefined,
    tz: [96]u8 = undefined,
    tz_valor: [64]u8 = undefined,
};

fn cabecalhos(l: *Linhas, url: []const u8, pote: *const cookies.Jar, visita: ?[]const u8, post: bool, contexto: ?[*:0]const u8, captcha_hs: ?[]const ?[:0]const u8) ?*c.struct_curl_slist {
    var hs: ?*c.struct_curl_slist = null;
    const super_line = identidade.superPropertiesLine(&l.super, false) orelse return null;
    hs = c.curl_slist_append(hs, super_line.ptr);
    if (visita) |f| {
        if (std.fmt.bufPrintSentinel(&l.fp, "X-Fingerprint: {s}", .{f}, 0)) |line| {
            hs = c.curl_slist_append(hs, line.ptr);
        } else |_| {}
    }
    if (post) hs = c.curl_slist_append(hs, "Content-Type: application/json");
    hs = c.curl_slist_append(hs, "Accept: */*");
    hs = c.curl_slist_append(hs, "Priority: u=1, i");
    hs = c.curl_slist_append(hs, "Sec-CH-UA: " ++ web.sec_ch_ua);
    hs = c.curl_slist_append(hs, "Sec-CH-UA-Mobile: ?0");
    hs = c.curl_slist_append(hs, "Sec-CH-UA-Platform: \"Windows\"");
    // O Chrome só manda Origin num pedido da mesma origem quando não é GET.
    if (post) hs = c.curl_slist_append(hs, "Origin: https://discord.com");
    for ([_][*:0]const u8{
        "Referer: https://discord.com/login",
        "Sec-Fetch-Dest: empty",
        "Sec-Fetch-Mode: cors",
        "Sec-Fetch-Site: same-origin",
        "X-Debug-Options: bugReporterEnabled",
        "X-Discord-Locale: " ++ web.locale,
        "Accept-Language: " ++ web.accept_language,
    }) |line| hs = c.curl_slist_append(hs, line);
    if (identidade.timezone(&l.tz_valor)) |z| {
        if (std.fmt.bufPrintSentinel(&l.tz, "X-Discord-Timezone: {s}", .{z}, 0)) |line| {
            hs = c.curl_slist_append(hs, line.ptr);
        } else |_| {}
    }
    if (contexto) |ctx| hs = c.curl_slist_append(hs, ctx);
    if (captcha_hs) |lines| for (lines) |line| if (line) |x| {
        hs = c.curl_slist_append(hs, x.ptr);
    };
    identidade.addFrom(&hs, pote, url);
    return hs;
}

/// O comum aos dois pedidos da página de login (HTTPS só para o discord.com, o proxy do
/// Discord, os cookies que voltam para o pote).
fn preparar(h: *c.CURL, url: [:0]const u8, hs: ?*c.struct_curl_slist, recebe: *identidade.Recebe, resp: *std.ArrayList(u8)) void {
    sys.curlTls(h);
    _ = c.curl_easy_setopt(h, c.CURLOPT_URL, url.ptr);
    _ = c.curl_easy_setopt(h, c.CURLOPT_PROTOCOLS_STR, "https");
    _ = c.curl_easy_setopt(h, c.CURLOPT_REDIR_PROTOCOLS_STR, "https");
    _ = c.curl_easy_setopt(h, c.CURLOPT_HTTPHEADER, hs);
    _ = c.curl_easy_setopt(h, c.CURLOPT_USERAGENT, web.user_agent.ptr);
    _ = c.curl_easy_setopt(h, c.CURLOPT_ACCEPT_ENCODING, sys.acceptEncoding());
    _ = c.curl_easy_setopt(h, c.CURLOPT_NOSIGNAL, @as(c_long, 1));
    _ = c.curl_easy_setopt(h, c.CURLOPT_CONNECTTIMEOUT, @as(c_long, 15));
    _ = c.curl_easy_setopt(h, c.CURLOPT_TIMEOUT, @as(c_long, 20));
    _ = c.curl_easy_setopt(h, c.CURLOPT_WRITEFUNCTION, writeCb);
    _ = c.curl_easy_setopt(h, c.CURLOPT_WRITEDATA, resp);
    _ = c.curl_easy_setopt(h, c.CURLOPT_HEADERFUNCTION, identidade.cabecalhoCb);
    _ = c.curl_easy_setopt(h, c.CURLOPT_HEADERDATA, recebe);
    var pb: proxy.Buf = undefined;
    if (proxy.forDiscord(&pb)) |p| _ = c.curl_easy_setopt(h, c.CURLOPT_PROXY, p.ptr);
}

/// GET /experiments sem conta, como a página de login faz ao abrir: a impressão digital
/// desta visita (null se não veio; a entrada segue sem ela).
fn experimentos(pote: *cookies.Jar, out: []u8) ?[]const u8 {
    const h = c.curl_easy_init() orelse return null;
    defer c.curl_easy_cleanup(h);
    var url_buf: [256]u8 = undefined;
    const url = std.fmt.bufPrintSentinel(&url_buf, "https://discord.com/api/v9{s}", .{proto.experiments_path}, 0) catch return null;
    var linhas: Linhas = .{};
    const hs = cabecalhos(&linhas, url, pote, null, false, "X-Context-Properties: " ++ proto.experiments_context, null) orelse return null;
    defer c.curl_slist_free_all(hs);
    var resp: std.ArrayList(u8) = .empty;
    defer resp.deinit(std.heap.c_allocator);
    var recebe: identidade.Recebe = .{ .url = url, .pote = pote };
    preparar(h, url, hs, &recebe, &resp);
    if (c.curl_easy_perform(h) != c.CURLE_OK) return null;
    var status: c_long = 0;
    _ = c.curl_easy_getinfo(h, c.CURLINFO_RESPONSE_CODE, &status);
    if (status != 200) return null;
    var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena.deinit();
    const fp = proto.experimentsFingerprint(arena.allocator(), resp.items) orelse return null;
    if (fp.len > out.len) return null;
    @memcpy(out[0..fp.len], fp);
    return out[0..fp.len];
}

/// POST /users/@me/remote-auth/login com o ticket, sem conta (como a página de login), e
/// o token que volta cifrado para a nossa chave. `captcha_hs`: a repetição depois do
/// captcha (uma vez só).
fn exchange(mine: u32, key: rsa.Key, ticket: []const u8, pote: *cookies.Jar, visita: ?[]const u8, captcha_hs: ?[]const ?[:0]const u8) End {
    if (!current(mine)) return .none;
    var body_buf: [proto.max_ticket + 32]u8 = undefined;
    defer std.crypto.secureZero(u8, &body_buf);
    const body = proto.exchangeBody(&body_buf, ticket) catch return .protocol;
    const h = c.curl_easy_init() orelse return .network;
    defer c.curl_easy_cleanup(h);
    var url_buf: [256]u8 = undefined;
    const url = std.fmt.bufPrintSentinel(&url_buf, "https://discord.com/api/v9{s}", .{proto.exchange_path}, 0) catch return .protocol;
    var linhas: Linhas = .{};
    const hs = cabecalhos(&linhas, url, pote, visita, true, null, captcha_hs) orelse return .protocol;
    defer c.curl_slist_free_all(hs);
    var resp: std.ArrayList(u8) = .empty;
    defer {
        std.crypto.secureZero(u8, resp.items);
        resp.deinit(std.heap.c_allocator);
    }
    var recebe: identidade.Recebe = .{ .url = url, .pote = pote };
    preparar(h, url, hs, &recebe, &resp);
    _ = c.curl_easy_setopt(h, c.CURLOPT_POSTFIELDS, body.ptr);
    _ = c.curl_easy_setopt(h, c.CURLOPT_POSTFIELDSIZE, @as(c_long, @intCast(body.len)));
    if (c.curl_easy_perform(h) != c.CURLE_OK) return .network;
    var status: c_long = 0;
    _ = c.curl_easy_getinfo(h, c.CURLINFO_RESPONSE_CODE, &status);

    var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena.deinit();
    switch (proto.exchangeResult(arena.allocator(), status, resp.items)) {
        .captcha => {
            // A repetição levou outro captcha, ou este não dá para mostrar: fica o erro.
            if (captcha_hs != null) return .captcha;
            const d = captcha.ler(std.heap.c_allocator, status, resp.items) orelse return .captcha;
            defer d.deinit(std.heap.c_allocator);
            const chave = esperarCaptcha(mine, &d) orelse {
                if (!current(mine)) return .none;
                enter();
                defer leave();
                return if (desistiu == 2) .captcha else .captcha_cancelado;
            };
            defer chave.free(std.heap.c_allocator);
            var cl: captcha.Linhas = .{};
            defer cl.limpar();
            const lines = captcha.cabecalhos(&cl, &d, chave.slice()) orelse return .protocol;
            return exchange(mine, key, ticket, pote, visita, lines);
        },
        .rate_limited => return .rate_limited,
        .refused => return .refused,
        .encrypted => |enc| {
            var plain_buf: [rsa.block]u8 = undefined;
            defer std.crypto.secureZero(u8, &plain_buf);
            const token = decryptB64(key, enc, &plain_buf) orelse return .protocol;
            const t = std.mem.trim(u8, token, " \t\r\n\"");
            if (!proto.tokenOk(t) or t.len > token_buf.len) return .protocol;
            enter();
            const ok = current(mine);
            if (ok) {
                @memcpy(token_buf[0..t.len], t);
                token_len = t.len;
                Done.apply(.{}, &shared);
            }
            leave();
            if (ok) {
                // Os cookies da página de login seguem com a conta, como no navegador.
                identidade.guardarDoLogin(pote, cookies.contaDoToken(t) orelse 0);
                platform.Window.wake(wake_type, .qr);
            }
            return .none;
        },
    }
}
