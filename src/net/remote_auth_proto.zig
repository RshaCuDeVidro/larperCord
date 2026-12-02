//! A entrada pelo celular (QR), sem rede, para testar: as mensagens do remote auth v2
//! do Discord (o socket de wss://remote-auth-gateway.discord.gg/?v=2), a ordem em que
//! elas valem, a impressão digital da chave que vira o QR, o que o celular conta de quem
//! escaneou e a troca do ticket pelo token na API. A rede e a criptografia ficam em
//! net/remote_auth.zig e net/rsa_oaep.zig.
//!
//! O fluxo: hello → init (a chave pública) → nonce_proof (o Discord manda um número
//! cifrado; devolvemos decifrado) → pending_remote_init (a impressão digital: o QR é
//! https://discord.com/ra/<ela>) → pending_ticket (alguém escaneou: id, nome e foto,
//! cifrados) → pending_login (o ticket) → POST /users/@me/remote-auth/login → o token,
//! cifrado para a nossa chave. O token nunca passa pelo socket.
const std = @import("std");
const j = @import("jsonx.zig");
const Value = std.json.Value;

pub const gateway_url = "wss://remote-auth-gateway.discord.gg/?v=2";
pub const exchange_path = "/users/@me/remote-auth/login";
pub const link_prefix = "https://discord.com/ra/";
/// Base64url sem `=` de um SHA-256.
pub const fingerprint_len = 43;
/// O Discord fecha um código que ninguém escaneou com 4003.
pub const close_timeout = 4003;
/// O mais longo que aceitamos de um ticket ou de um token cifrado.
pub const max_ticket = 4096;

const b64url = std.base64.url_safe_no_pad;
const b64 = std.base64.standard;

/// A impressão digital da chave (o SPKI em DER): o SHA-256 em base64url sem `=`.
pub fn fingerprint(spki_der: []const u8, out: *[fingerprint_len]u8) []const u8 {
    var h: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(spki_der, &h, .{});
    return b64url.Encoder.encode(out, &h);
}

/// O link que vai no QR.
pub fn link(buf: []u8, fp: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, link_prefix ++ "{s}", .{fp});
}

/// `{"op":"init","encoded_public_key":"<SPKI em base64>"}`.
pub fn initFrame(buf: []u8, spki_der: []const u8) ![]const u8 {
    const head = "{\"op\":\"init\",\"encoded_public_key\":\"";
    const n = b64.Encoder.calcSize(spki_der.len);
    if (buf.len < head.len + n + 2) return error.NoSpaceLeft;
    @memcpy(buf[0..head.len], head);
    _ = b64.Encoder.encode(buf[head.len..][0..n], spki_der);
    @memcpy(buf[head.len + n ..][0..2], "\"}");
    return buf[0 .. head.len + n + 2];
}

/// `{"op":"nonce_proof","nonce":"<o número decifrado, base64url sem =>"}`.
pub fn nonceProofFrame(buf: []u8, nonce: []const u8) ![]const u8 {
    const head = "{\"op\":\"nonce_proof\",\"nonce\":\"";
    const n = b64url.Encoder.calcSize(nonce.len);
    if (buf.len < head.len + n + 2) return error.NoSpaceLeft;
    @memcpy(buf[0..head.len], head);
    _ = b64url.Encoder.encode(buf[head.len..][0..n], nonce);
    @memcpy(buf[head.len + n ..][0..2], "\"}");
    return buf[0 .. head.len + n + 2];
}

pub const heartbeat_frame = "{\"op\":\"heartbeat\"}";

/// O que o Discord mandou. Os textos apontam para o JSON lido (vivem na arena).
pub const Msg = union(enum) {
    hello: struct { heartbeat_ms: u32, timeout_ms: u32 },
    /// O número cifrado (base64).
    nonce_proof: []const u8,
    /// A impressão digital que ele calculou.
    pending_remote_init: []const u8,
    /// Quem escaneou, cifrado (base64).
    pending_ticket: []const u8,
    pending_login: []const u8,
    cancel,
    heartbeat_ack,
    /// Algo mais novo que este cliente: ignorado.
    other,
};

pub fn parse(arena: std.mem.Allocator, text: []const u8) ?Msg {
    const v = std.json.parseFromSliceLeaky(Value, arena, text, .{}) catch return null;
    if (v != .object) return null;
    const op = j.str(j.get(v, "op")) orelse return null;
    const eq = struct {
        fn f(a: []const u8, b: []const u8) bool {
            return std.mem.eql(u8, a, b);
        }
    }.f;
    if (eq(op, "hello")) {
        const hb = j.int(j.get(v, "heartbeat_interval")) orelse return null;
        // Um intervalo absurdo não é do Discord.
        if (hb < 1000 or hb > 120_000) return null;
        const to = j.int(j.get(v, "timeout_ms")) orelse 0;
        return .{ .hello = .{ .heartbeat_ms = @intCast(hb), .timeout_ms = @intCast(std.math.clamp(to, 0, 3_600_000)) } };
    }
    if (eq(op, "nonce_proof")) return .{ .nonce_proof = j.str(j.get(v, "encrypted_nonce")) orelse return null };
    if (eq(op, "pending_remote_init")) return .{ .pending_remote_init = j.str(j.get(v, "fingerprint")) orelse return null };
    if (eq(op, "pending_ticket")) return .{ .pending_ticket = j.str(j.get(v, "encrypted_user_payload")) orelse return null };
    if (eq(op, "pending_login")) {
        const t = j.str(j.get(v, "ticket")) orelse return null;
        if (!plain(t, max_ticket)) return null;
        return .{ .pending_login = t };
    }
    if (eq(op, "cancel")) return .cancel;
    if (eq(op, "heartbeat_ack")) return .heartbeat_ack;
    return .other;
}

/// Texto de 1 a `max` caracteres ASCII visíveis (o ticket, o token: vão para um
/// cabeçalho ou um JSON e não podem trazer nada de controle).
pub fn plain(t: []const u8, max: usize) bool {
    if (t.len == 0 or t.len > max) return false;
    for (t) |ch| if (ch < 0x21 or ch > 0x7e) return false;
    return true;
}

/// Onde está o passo a passo. Cada mensagem vale uma vez e na ordem; fora dela, a
/// sessão acaba (não seguimos um passo trocado).
pub const Phase = enum { connected, greeted, proved, shown, scanned };

/// A fase depois da mensagem `m`, ou null se ela veio fora de ordem. `heartbeat_ack`
/// e `other` não mudam nada; `cancel` é tratado à parte (vale em qualquer fase).
pub fn next(phase: Phase, m: std.meta.Tag(Msg)) ?Phase {
    return switch (m) {
        .hello => if (phase == .connected) .greeted else null,
        .nonce_proof => if (phase == .greeted) .proved else null,
        .pending_remote_init => if (phase == .proved) .shown else null,
        .pending_ticket => if (phase == .shown) .scanned else null,
        .pending_login => if (phase == .scanned) phase else null,
        .heartbeat_ack, .other, .cancel => phase,
    };
}

/// Quem escaneou, como o celular conta: `id:discriminador:foto:nome` (o nome pode ter
/// `:`; foto "0" ou vazia = sem foto). Só para mostrar.
pub const Scanned = struct {
    id: u64,
    discriminator: []const u8,
    avatar: ?[]const u8,
    name: []const u8,
};

pub fn parseUser(payload: []const u8) ?Scanned {
    if (!std.unicode.utf8ValidateSlice(payload)) return null;
    var it = std.mem.splitScalar(u8, payload, ':');
    const id = std.fmt.parseInt(u64, it.next() orelse return null, 10) catch return null;
    if (id == 0) return null;
    const disc = it.next() orelse return null;
    const avatar = it.next() orelse return null;
    const name = it.rest();
    if (it.index == null and name.len == 0) return null;
    if (name.len == 0 or name.len > 128 or disc.len > 8 or avatar.len > 64) return null;
    for (name) |ch| if (ch < 0x20 or ch == 0x7f) return null;
    for (disc) |ch| if (!std.ascii.isDigit(ch)) return null;
    // O hash da foto vira caminho no CDN: só letras, números e `_`.
    for (avatar) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_') return null;
    return .{
        .id = id,
        .discriminator = disc,
        .avatar = if (avatar.len == 0 or std.mem.eql(u8, avatar, "0")) null else avatar,
        .name = name,
    };
}

/// Base64 (o padrão, com `=`) para bytes. null = não é base64 ou não cabe.
pub fn decode(out: []u8, text: []const u8) ?[]u8 {
    const t = std.mem.trim(u8, text, " \t\r\n");
    const n = b64.Decoder.calcSizeForSlice(t) catch return null;
    if (n > out.len) return null;
    b64.Decoder.decode(out[0..n], t) catch return null;
    return out[0..n];
}

/// O corpo da troca: `{"ticket":"…"}` (o ticket já foi conferido por `plain`).
pub fn exchangeBody(buf: []u8, ticket: []const u8) ![]const u8 {
    if (!plain(ticket, max_ticket)) return error.BadTicket;
    for (ticket) |ch| if (ch == '"' or ch == '\\') return error.BadTicket;
    return std.fmt.bufPrint(buf, "{{\"ticket\":\"{s}\"}}", .{ticket});
}

/// O que a troca devolveu.
pub const Exchange = union(enum) {
    /// O token cifrado para a nossa chave (base64).
    encrypted: []const u8,
    /// O Discord pediu captcha: aqui não dá para resolver.
    captcha,
    /// Muitos pedidos: espere.
    rate_limited,
    /// Recusou (o ticket venceu, a conta não pode entrar assim...).
    refused,
};

pub fn exchangeResult(arena: std.mem.Allocator, status: i64, body: []const u8) Exchange {
    if (status == 429) return .rate_limited;
    const v = std.json.parseFromSliceLeaky(Value, arena, body, .{}) catch return .refused;
    if (v != .object) return .refused;
    if (status >= 200 and status < 300) {
        const t = j.str(j.get(v, "encrypted_token")) orelse return .refused;
        return if (plain(t, max_ticket)) .{ .encrypted = t } else .refused;
    }
    if (j.get(v, "captcha_key") != null or j.get(v, "captcha_sitekey") != null) return .captcha;
    return .refused;
}

/// O token decifrado parece um token (o mesmo critério do campo do login)?
pub fn tokenOk(t: []const u8) bool {
    return t.len >= 50 and plain(t, 200);
}

/// O que a página de login pede antes de tudo, sem conta: os experimentos, que trazem a
/// "impressão digital" desta visita. Ela vai no `X-Fingerprint` dos pedidos seguintes
/// até a pessoa entrar (inclusive a troca do ticket).
pub const experiments_path = "/experiments?with_guild_experiments=true";
/// O `X-Context-Properties` dele na página de login: `{"location":"Login"}` em base64.
pub const experiments_context = "eyJsb2NhdGlvbiI6IkxvZ2luIn0=";

/// O `fingerprint` da resposta dos experimentos: um ID do Discord, um ponto e um pedaço
/// em base64url. null = não veio ou não tem essa cara (ele vai num cabeçalho).
pub fn experimentsFingerprint(arena: std.mem.Allocator, body: []const u8) ?[]const u8 {
    const v = std.json.parseFromSliceLeaky(Value, arena, body, .{}) catch return null;
    const fp = j.str(j.get(v, "fingerprint")) orelse return null;
    if (fp.len > 128) return null;
    const dot = std.mem.indexOfScalar(u8, fp, '.') orelse return null;
    if (dot < 15 or dot > 20 or dot + 1 == fp.len) return null;
    for (fp[0..dot]) |ch| if (!std.ascii.isDigit(ch)) return null;
    for (fp[dot + 1 ..]) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_')) return null;
    return fp;
}

// --- Testes -------------------------------------------------------------------------

/// A chave pública de teste (SPKI em DER, base64): uma chave RSA-2048 descartável, feita
/// só para estes testes (net/rsa_oaep.zig tem a privada).
pub const test_spki_b64 = "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAveFMPBlMMp6cenRd5czyo2rPpZC6Adbr2DgT+RexXnK+qB+hygsskO/vt4WW9/JPsnhCtSBk64rGYgKp5qGdP6B53orKpRY9fLgWyz5pVQuHricRJOPF7Jl5bYo82+CD8/Sn4/leTwYdd4U12yjUsWIct1g1AdDbkI2uMYugoYcLi6UPPS67ki8REQU9q6XuidNw46WIrixjAZ2+DumWq6VUnZTEWT/YtOGNyj7MNkToL7ABiBnH/Y/l+89dKJ46GUnEc/66xZyEl6CZHGAAaTbd0+gIz/NJOJy3ginFRFa+6opFlxgh6NKr4T8V6IGkvzTHQfWH2Pjzg7b5ttksowIDAQAB";

test "qr login: impressão digital, link e mensagens de saída" {
    var der: [400]u8 = undefined;
    const spki = decode(&der, test_spki_b64).?;
    try std.testing.expectEqual(@as(usize, 294), spki.len);
    var fb: [fingerprint_len]u8 = undefined;
    // `openssl dgst -sha256 -binary pub.der | base64 | tr '+/' '-_' | tr -d '='`.
    const fp = fingerprint(spki, &fb);
    try std.testing.expectEqualStrings("sjspbVjNjOntJ4t6W4Gcrwk3mfcyfQraoT05my933Xs", fp);
    var lb: [96]u8 = undefined;
    try std.testing.expectEqualStrings("https://discord.com/ra/sjspbVjNjOntJ4t6W4Gcrwk3mfcyfQraoT05my933Xs", try link(&lb, fp));

    var buf: [600]u8 = undefined;
    const init = try initFrame(&buf, spki);
    try std.testing.expectEqualStrings("{\"op\":\"init\",\"encoded_public_key\":\"" ++ test_spki_b64 ++ "\"}", init);
    // O número volta em base64url, sem `=`.
    try std.testing.expectEqualStrings("{\"op\":\"nonce_proof\",\"nonce\":\"-_8A_w\"}", try nonceProofFrame(&buf, &.{ 0xfb, 0xff, 0x00, 0xff }));
    try std.testing.expectError(error.NoSpaceLeft, initFrame(buf[0..40], spki));
    try std.testing.expectEqualStrings("{\"ticket\":\"t.abc-1\"}", try exchangeBody(&buf, "t.abc-1"));
    try std.testing.expectError(error.BadTicket, exchangeBody(&buf, "a\"b"));
    try std.testing.expectError(error.BadTicket, exchangeBody(&buf, "com espaço"));
}

test "qr login: o que o Discord manda e a ordem" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const hello = parse(a, "{\"op\":\"hello\",\"heartbeat_interval\":41250,\"timeout_ms\":120000}").?;
    try std.testing.expectEqual(@as(u32, 41250), hello.hello.heartbeat_ms);
    try std.testing.expectEqual(@as(u32, 120000), hello.hello.timeout_ms);
    try std.testing.expect(parse(a, "{\"op\":\"hello\",\"heartbeat_interval\":5}") == null);
    try std.testing.expectEqualStrings("QUJD", parse(a, "{\"op\":\"nonce_proof\",\"encrypted_nonce\":\"QUJD\"}").?.nonce_proof);
    try std.testing.expectEqualStrings("fp", parse(a, "{\"op\":\"pending_remote_init\",\"fingerprint\":\"fp\"}").?.pending_remote_init);
    try std.testing.expectEqualStrings("x", parse(a, "{\"op\":\"pending_ticket\",\"encrypted_user_payload\":\"x\"}").?.pending_ticket);
    try std.testing.expectEqualStrings("tk.1", parse(a, "{\"op\":\"pending_login\",\"ticket\":\"tk.1\"}").?.pending_login);
    try std.testing.expect(parse(a, "{\"op\":\"pending_login\",\"ticket\":\"com\\nquebra\"}") == null);
    try std.testing.expect(parse(a, "{\"op\":\"cancel\"}").? == .cancel);
    try std.testing.expect(parse(a, "{\"op\":\"heartbeat_ack\"}").? == .heartbeat_ack);
    try std.testing.expect(parse(a, "{\"op\":\"algo_novo\"}").? == .other);
    try std.testing.expect(parse(a, "[1,2]") == null);
    try std.testing.expect(parse(a, "não é json") == null);

    // O caminho certo, passo a passo.
    var p: Phase = .connected;
    for ([_]std.meta.Tag(Msg){ .hello, .heartbeat_ack, .nonce_proof, .pending_remote_init, .pending_ticket, .pending_login }) |m| p = next(p, m).?;
    try std.testing.expectEqual(Phase.scanned, p);
    // Fora de ordem: acaba.
    try std.testing.expect(next(.connected, .nonce_proof) == null);
    try std.testing.expect(next(.greeted, .hello) == null);
    try std.testing.expect(next(.proved, .pending_ticket) == null);
    try std.testing.expect(next(.shown, .pending_login) == null);
    try std.testing.expect(next(.scanned, .pending_remote_init) == null);
}

test "qr login: quem escaneou" {
    const u = parseUser("81234567890:0:a_1b2c3:ana:com:dois pontos").?;
    try std.testing.expectEqual(@as(u64, 81234567890), u.id);
    try std.testing.expectEqualStrings("ana:com:dois pontos", u.name);
    try std.testing.expectEqualStrings("a_1b2c3", u.avatar.?);
    try std.testing.expect(parseUser("42:0:0:sem foto").?.avatar == null);
    try std.testing.expect(parseUser("42:0::sem foto").?.avatar == null);
    for ([_][]const u8{ "42:0:abc", "0:0::nome", "x:0::nome", "42:0:../../etc:nome", "42:0::linha\nquebrada", "42:0::", "42:ab::nome", "\xff:0::n" }) |bad|
        try std.testing.expect(parseUser(bad) == null);
}

test "qr login: a troca do ticket" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("Q0lGUkFETw==", exchangeResult(a, 200, "{\"encrypted_token\":\"Q0lGUkFETw==\"}").encrypted);
    try std.testing.expect(exchangeResult(a, 400, "{\"captcha_key\":[\"captcha-required\"],\"captcha_sitekey\":\"x\"}") == .captcha);
    try std.testing.expect(exchangeResult(a, 429, "") == .rate_limited);
    try std.testing.expect(exchangeResult(a, 400, "{\"message\":\"Invalid ticket\",\"code\":50035}") == .refused);
    try std.testing.expect(exchangeResult(a, 200, "{}") == .refused);
    try std.testing.expect(exchangeResult(a, 200, "<html>") == .refused);
    const a60: [60]u8 = @splat('a');
    var spaced: [60]u8 = @splat('b');
    spaced[40] = ' ';
    try std.testing.expect(tokenOk(&a60) and !tokenOk("curto") and !tokenOk(&spaced));
    var out: [8]u8 = undefined;
    try std.testing.expectEqualStrings("oi", decode(&out, " b2k=\n").?);
    try std.testing.expect(decode(&out, "!!!") == null);
    try std.testing.expect(decode(out[0..1], "b2k=") == null);
}

test "qr login: a impressão digital dos experimentos" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A forma da resposta sem conta (valores inventados).
    try std.testing.expectEqualStrings("1234567890123456789.QUJDREVGR0hJSktMTU5PUFFS-_x", experimentsFingerprint(a, "{\"fingerprint\":\"1234567890123456789.QUJDREVGR0hJSktMTU5PUFFS-_x\",\"assignments\":[[1,0,1,-1,0,0,0,0]],\"guild_experiments\":[]}").?);
    for ([_][]const u8{
        "{\"assignments\":[]}",
        "{\"fingerprint\":\"\"}",
        "{\"fingerprint\":\"123.abc\"}",
        "{\"fingerprint\":\"1234567890123456789.\"}",
        "{\"fingerprint\":\"1234567890123456789.abc\\r\\nX-Evil: 1\"}",
        "{\"fingerprint\":\"abcdefghijklmnopqrs.abc\"}",
        "<html>",
    }) |bad| try std.testing.expect(experimentsFingerprint(a, bad) == null);
    var b: [32]u8 = undefined;
    try std.testing.expectEqualStrings(experiments_context, b64.Encoder.encode(&b, "{\"location\":\"Login\"}"));
}
