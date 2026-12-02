//! Identidade HTTP do cliente web do Discord.
//!
//! O app se apresenta como o cliente web (Chrome no Windows) porque é o
//! formato que o gateway e a API usam para um cliente que não é bot. Manter
//! tudo num lugar só evita o clássico "atualizei o User-Agent num arquivo e
//! esqueci no outro": inconsistência entre UA, `X-Super-Properties` e
//! `Sec-CH-UA` é justamente o que denuncia um cliente que não é navegador. O mesmo
//! vale um nível abaixo: o aperto de mão TLS e o HTTP/2 seguem o mesmo Chrome
//! (src/platform/tls_chrome.c e tools/curl-chrome-h2.patch).
//!
//! Aqui fica só o formato (sem rede, sem relógio, sem sorteio: testado no `zig build
//! test`). O que muda com o tempo (o build da página, o ID desta abertura, a sessão de
//! uso, os cookies) vive em net/identidade.zig.
//!
//! Isto não é uma garantia contra banimento: cliente de terceiro viola os
//! Termos do Discord e a decisão final é sempre da conta. O objetivo aqui é
//! só não entregar de graça um fingerprint quebrado.
const std = @import("std");

/// Chrome 156 no Windows 10/11. É a mesma versão citada nas propriedades e
/// no `Sec-CH-UA`; mudar a maior aqui muda nos três lugares. É também a do aperto de
/// mão TLS (src/platform/tls_chrome.c, medido com tools/tls_check.sh): ao trocar,
/// medir de novo.
pub const browser_major = "156";
pub const user_agent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/" ++ browser_major ++ ".0.0.0 Safari/537.36";

/// O idioma que o "navegador" diz ter, igual em todo lugar: `system_locale`,
/// `X-Discord-Locale` e o `Accept-Language`.
pub const locale = "en-US";
pub const accept_language = "en-US,en;q=0.9";

/// `Sec-CH-UA` do Chrome 156: a marca GREASE, a ordem e a versão dela mudam a cada
/// versão maior (medido no Chromium 156, que manda o mesmo, com o nome dele no lugar
/// de "Google Chrome").
pub const sec_ch_ua = std.fmt.comptimePrint(
    "\"Not:A-Brand\";v=\"8\", \"Chromium\";v=\"{s}\", \"Google Chrome\";v=\"{s}\"",
    .{ browser_major, browser_major },
);

/// O que muda de um pedido para outro nas propriedades. Os UUIDs vêm em texto (36).
pub const Props = struct {
    /// `client_build_number`: o da página do Discord (net/build_web.zig).
    build: u32,
    /// `client_launch_id`: um por abertura do app, como um por carregamento da página.
    launch_id: []const u8,
    /// `launch_signature`: outro UUID da abertura, com os bits de mod zerados.
    launch_signature: []const u8,
    /// `client_heartbeat_session_id`: a sessão de uso (`SessaoTempo`), se houver uma
    /// valendo. Sem ela o campo nem aparece, como no cliente web.
    heartbeat_session: ?[]const u8 = null,
    /// `client_app_state`: a janela em foco ou não.
    focused: bool = true,
};

/// Só no IDENTIFY: o cliente web, quando não abre pelo atalho do carregamento da
/// página, junta `is_fast_connect: false` e o motivo da conexão.
pub const Identify = struct {
    /// A primeira conexão desta abertura ("COLD_START"); as seguintes, "NO_REASONS".
    cold_start: bool,
};

/// As propriedades do cliente web, na ordem dele: as do aparelho (que o navegador
/// guarda), as da página e as que a sessão acrescenta depois. Base do
/// `X-Super-Properties` (este JSON em base64) e, com `identify`, do `properties` do
/// IDENTIFY. O `browser_user_agent` sai da mesma constante do UA.
pub fn properties(buf: []u8, p: Props, identify: ?Identify) ![]const u8 {
    if (!uuidOk(p.launch_id) or !uuidOk(p.launch_signature)) return error.Uuid;
    if (p.heartbeat_session) |s| if (!uuidOk(s)) return error.Uuid;
    var w: std.Io.Writer = .fixed(buf);
    try w.print(
        "{{\"os\":\"Windows\",\"browser\":\"Chrome\",\"device\":\"\",\"device_model_name\":\"\",\"system_locale\":\"{s}\",\"has_client_mods\":false,\"browser_user_agent\":\"{s}\",\"browser_version\":\"{s}.0.0.0\",\"os_version\":\"10\",\"referrer\":\"\",\"referring_domain\":\"\",\"referrer_current\":\"\",\"referring_domain_current\":\"\",\"release_channel\":\"stable\",\"client_build_number\":{d},\"client_event_source\":null",
        .{ locale, user_agent, browser_major, p.build },
    );
    try w.print(",\"client_launch_id\":\"{s}\",\"launch_signature\":\"{s}\"", .{ p.launch_id, p.launch_signature });
    if (p.heartbeat_session) |s| try w.print(",\"client_heartbeat_session_id\":\"{s}\"", .{s});
    try w.print(",\"client_app_state\":\"{s}\"", .{if (p.focused) "focused" else "unfocused"});
    if (identify) |id| try w.print(",\"is_fast_connect\":false,\"gateway_connect_reasons\":\"{s}\"", .{if (id.cold_start) "COLD_START" else "NO_REASONS"});
    try w.writeByte('}');
    return w.buffered();
}

/// 8-4-4-4-12 em hexadecimal minúsculo (o que `uuid` escreve).
fn uuidOk(s: []const u8) bool {
    if (s.len != 36) return false;
    for (s, 0..) |ch, i| switch (i) {
        8, 13, 18, 23 => if (ch != '-') return false,
        else => if (!(std.ascii.isDigit(ch) or (ch >= 'a' and ch <= 'f'))) return false,
    };
    return true;
}

/// Um UUID versão 4 com os bytes sorteados em `raw`, mantendo só os bits de `mask`.
pub fn uuid(raw: [16]u8, mask: [16]u8) [36]u8 {
    var b = raw;
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    for (&b, mask) |*x, m| x.* &= m;
    var out: [36]u8 = undefined;
    const hex = "0123456789abcdef";
    var o: usize = 0;
    for (b, 0..) |x, i| {
        if (i == 4 or i == 6 or i == 8 or i == 10) {
            out[o] = '-';
            o += 1;
        }
        out[o] = hex[x >> 4];
        out[o + 1] = hex[x & 15];
        o += 2;
    }
    return out;
}

pub const sem_mascara: [16]u8 = @splat(0xff);

/// Os bits do `launch_signature` que o cliente oficial acende quando acha um mod no
/// navegador (contados do bit mais baixo do número de 128 bits; documentados em
/// docs.discord.food). Sem mod nenhum, eles saem zerados: é a assinatura de quem
/// não tem nada.
const bits_de_mod = [_]u7{ 119, 108, 100, 91, 84, 75, 61, 55, 48, 38, 24, 11 };

/// A máscara do `launch_signature` de um cliente sem mods.
pub const assinatura_limpa: [16]u8 = blk: {
    var m: [16]u8 = @splat(0xff);
    for (bits_de_mod) |bit| m[15 - bit / 8] &= ~(@as(u8, 1) << @intCast(bit % 8));
    break :blk m;
};

/// A sessão de "tempo de uso" do cliente oficial (`client_heartbeat_session_id` e o
/// op 41): nasce quando o app está em uso (janela em foco ou numa call), vale enquanto
/// ele continua em uso e morre 30 minutos depois da última vez. Só em memória.
pub const SessaoTempo = struct {
    id: [36]u8 = undefined,
    tem: bool = false,
    /// Quando nasceu e quando foi usada por último (ms Unix).
    criada_ms: i64 = 0,
    usada_ms: i64 = 0,

    pub const ociosa_ms: i64 = 30 * 60 * 1000;

    fn vencida(s: *const SessaoTempo, now_ms: i64) bool {
        return now_ms - s.usada_ms >= ociosa_ms;
    }

    /// Passou o tempo. `em_uso`: foco ou call agora. `raw`: bytes sorteados para uma
    /// sessão nova. true = nasceu uma (o gateway avisa com o op 41).
    pub fn tick(s: *SessaoTempo, now_ms: i64, em_uso: bool, raw: [16]u8) bool {
        if (s.tem and s.vencida(now_ms)) s.tem = false;
        if (!em_uso) return false;
        var nova = false;
        if (!s.tem) {
            s.id = uuid(raw, sem_mascara);
            s.tem = true;
            s.criada_ms = now_ms;
            nova = true;
        }
        s.usada_ms = now_ms;
        return nova;
    }

    /// O ID que vai nas propriedades (null se não há sessão valendo).
    pub fn atual(s: *const SessaoTempo, now_ms: i64) ?[]const u8 {
        if (!s.tem or s.vencida(now_ms)) return null;
        return &s.id;
    }
};

/// Por que o app está "em uso" para o heartbeat de QoS (op 40).
pub const Motivos = struct {
    foco: bool = false,
    call: bool = false,

    pub fn ativo(m: Motivos) bool {
        return m.foco or m.call;
    }
};

/// O estado do heartbeat de QoS, como o socket do cliente web guarda: o próximo
/// heartbeat leva os motivos vistos desde o anterior (um foco rápido entre dois ainda
/// aparece uma vez) e depois volta ao estado de agora.
pub const Qos = struct {
    atual: ?Motivos = null,
    proximo: ?Motivos = null,

    /// O estado mudou. `aberta`: a sessão do gateway já está de pé. Quando o app acaba
    /// de ficar ativo, o cliente web manda um heartbeat na hora: devolve os motivos dele.
    pub fn mudou(q: *Qos, m: Motivos, aberta: bool) ?Motivos {
        const estava_inativo = if (q.atual) |a| !a.ativo() else true;
        if (q.atual == null) q.atual = m;
        var agora: ?Motivos = null;
        if (m.ativo()) {
            q.atual.?.foco = q.atual.?.foco or m.foco;
            q.atual.?.call = q.atual.?.call or m.call;
            if (estava_inativo and aberta) agora = q.consumir();
        }
        q.proximo = m;
        return agora;
    }

    /// Os motivos deste heartbeat (e o próximo passa a ser o estado de agora).
    pub fn consumir(q: *Qos) Motivos {
        const e = q.atual orelse Motivos{};
        q.atual = q.proximo orelse q.atual;
        q.proximo = null;
        return e;
    }
};

/// O heartbeat do cliente web (op 40, no lugar do op 1: para o gateway os dois são o
/// mesmo heartbeat e voltam com o op 11).
pub fn qosHeartbeat(buf: []u8, seq: ?i64, m: Motivos) ![]const u8 {
    var w: std.Io.Writer = .fixed(buf);
    try w.writeAll("{\"op\":40,\"d\":{\"seq\":");
    if (seq) |s| try w.print("{d}", .{s}) else try w.writeAll("null");
    try w.print(",\"qos\":{{\"active\":{},\"ver\":31,\"reasons\":[", .{m.ativo()});
    // Em ordem alfabética, como o cliente web ordena.
    if (m.foco) try w.writeAll("\"foregrounded\"");
    if (m.foco and m.call) try w.writeByte(',');
    if (m.call) try w.writeAll("\"rtc_connected\"");
    try w.writeAll("]}}}");
    return w.buffered();
}

/// Op 41: a sessão de uso desta conexão (ao abrir a sessão e quando nasce outra).
pub fn sessaoTempoOp(buf: []u8, s: *const SessaoTempo, launch_id: []const u8) ![]const u8 {
    if (!s.tem or !uuidOk(launch_id)) return error.Uuid;
    return std.fmt.bufPrint(buf, "{{\"op\":41,\"d\":{{\"initialization_timestamp\":{d},\"session_id\":\"{s}\",\"client_launch_id\":\"{s}\"}}}}", .{ s.criada_ms, &s.id, launch_id });
}

const t_launch = "2bf1c669-4710-4b76-8c99-76f918fd36fc";
const t_sig = "477bea01-90cb-422d-9a38-aaa66ed3e25e";

test "identidade web: UA, propriedades e client hints contam a mesma versão" {
    var buf: [1536]u8 = undefined;
    const p = try properties(&buf, .{ .build = 684317, .launch_id = t_launch, .launch_signature = t_sig }, null);
    try std.testing.expect(std.mem.indexOf(u8, user_agent, browser_major) != null);
    try std.testing.expect(std.mem.indexOf(u8, p, "\"browser_user_agent\":\"" ++ user_agent ++ "\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, p, "\"browser_version\":\"" ++ browser_major ++ ".0.0.0\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, p, "\"client_build_number\":684317,") != null);
    try std.testing.expect(std.mem.indexOf(u8, sec_ch_ua, browser_major) != null);
}

test "identidade web: propriedades na ordem do cliente web e JSON válido" {
    var buf: [1536]u8 = undefined;
    const sess = "fe223885-211d-4826-ba7b-395373da4213";
    const rest = try properties(&buf, .{ .build = 684317, .launch_id = t_launch, .launch_signature = t_sig, .heartbeat_session = sess, .focused = false }, null);
    var parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, rest, .{});
    defer parsed.deinit();
    const keys = parsed.value.object.keys();
    const ordem = [_][]const u8{ "os", "browser", "device", "device_model_name", "system_locale", "has_client_mods", "browser_user_agent", "browser_version", "os_version", "referrer", "referring_domain", "referrer_current", "referring_domain_current", "release_channel", "client_build_number", "client_event_source", "client_launch_id", "launch_signature", "client_heartbeat_session_id", "client_app_state" };
    try std.testing.expectEqual(ordem.len, keys.len);
    for (ordem, keys) |want, got| try std.testing.expectEqualStrings(want, got);
    try std.testing.expectEqualStrings(sess, parsed.value.object.get("client_heartbeat_session_id").?.string);
    try std.testing.expectEqualStrings("unfocused", parsed.value.object.get("client_app_state").?.string);
    try std.testing.expectEqualStrings(locale, parsed.value.object.get("system_locale").?.string);

    // Sem sessão de uso o campo some; o IDENTIFY junta os dois dele no fim.
    var buf2: [1536]u8 = undefined;
    const ident = try properties(&buf2, .{ .build = 684317, .launch_id = t_launch, .launch_signature = t_sig }, .{ .cold_start = true });
    try std.testing.expect(std.mem.indexOf(u8, ident, "client_heartbeat_session_id") == null);
    try std.testing.expect(std.mem.endsWith(u8, ident, ",\"client_app_state\":\"focused\",\"is_fast_connect\":false,\"gateway_connect_reasons\":\"COLD_START\"}"));
    var buf3: [1536]u8 = undefined;
    const depois = try properties(&buf3, .{ .build = 684317, .launch_id = t_launch, .launch_signature = t_sig }, .{ .cold_start = false });
    try std.testing.expect(std.mem.indexOf(u8, depois, "\"NO_REASONS\"") != null);
    // Um ID que não é UUID não vai parar dentro do JSON.
    try std.testing.expectError(error.Uuid, properties(&buf3, .{ .build = 1, .launch_id = "\",\"x\":\"", .launch_signature = t_sig }, null));
}

test "identidade web: UUID v4 e a assinatura sem os bits de mod" {
    const tudo: [16]u8 = @splat(0xff);
    const u = uuid(tudo, sem_mascara);
    try std.testing.expectEqualStrings("ffffffff-ffff-4fff-bfff-ffffffffffff", &u);
    try std.testing.expect(uuidOk(&u));
    // A máscara apaga exatamente os 12 bits documentados (e mais nada).
    const s = uuid(tudo, assinatura_limpa);
    try std.testing.expectEqualStrings("ff7fefef-f7ef-47ff-9f7e-ffbffefff7ff", &s);
    var zeros: u32 = 0;
    for (assinatura_limpa) |b| zeros += @popCount(~b);
    try std.testing.expectEqual(@as(u32, bits_de_mod.len), zeros);
    const nada: [16]u8 = @splat(0);
    try std.testing.expectEqualStrings("00000000-0000-4000-8000-000000000000", &uuid(nada, assinatura_limpa));
}

test "identidade web: sessão de uso nasce com o foco e morre 30 min depois" {
    var s: SessaoTempo = .{};
    const r1: [16]u8 = @splat(0x11);
    const r2: [16]u8 = @splat(0x22);
    // Sem uso, nada nasce.
    try std.testing.expect(!s.tick(1000, false, r1));
    try std.testing.expect(s.atual(1000) == null);
    // Em uso: nasce uma e continua a mesma enquanto houver uso.
    try std.testing.expect(s.tick(2000, true, r1));
    const primeira = s.id;
    const parado = 2000 + SessaoTempo.ociosa_ms - 1;
    try std.testing.expect(!s.tick(parado, true, r2));
    try std.testing.expectEqualStrings(&primeira, s.atual(parado + 1).?);
    // 30 min sem uso: some das propriedades e a próxima vez em uso é outra.
    try std.testing.expect(s.atual(parado + SessaoTempo.ociosa_ms) == null);
    try std.testing.expect(!s.tick(parado + SessaoTempo.ociosa_ms, false, r2));
    try std.testing.expect(s.tick(parado + SessaoTempo.ociosa_ms + 5, true, r2));
    try std.testing.expect(!std.mem.eql(u8, &primeira, &s.id));
    try std.testing.expectEqual(parado + SessaoTempo.ociosa_ms + 5, s.criada_ms);

    var b: [256]u8 = undefined;
    const op = try sessaoTempoOp(&b, &s, t_launch);
    var parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, op, .{});
    defer parsed.deinit();
    try std.testing.expectEqual(@as(i64, 41), parsed.value.object.get("op").?.integer);
    const d = parsed.value.object.get("d").?.object;
    try std.testing.expectEqual(s.criada_ms, d.get("initialization_timestamp").?.integer);
    try std.testing.expectEqualStrings(&s.id, d.get("session_id").?.string);
    try std.testing.expectEqualStrings(t_launch, d.get("client_launch_id").?.string);
}

test "identidade web: heartbeat de QoS leva os motivos vistos desde o anterior" {
    var b: [160]u8 = undefined;
    try std.testing.expectEqualStrings("{\"op\":40,\"d\":{\"seq\":null,\"qos\":{\"active\":false,\"ver\":31,\"reasons\":[]}}}", try qosHeartbeat(&b, null, .{}));
    try std.testing.expectEqualStrings("{\"op\":40,\"d\":{\"seq\":42,\"qos\":{\"active\":true,\"ver\":31,\"reasons\":[\"foregrounded\",\"rtc_connected\"]}}}", try qosHeartbeat(&b, 42, .{ .foco = true, .call = true }));

    var q: Qos = .{};
    // Ficou ativo com a sessão aberta: um heartbeat na hora.
    try std.testing.expectEqual(@as(?Motivos, .{ .foco = true }), q.mudou(.{ .foco = true }, true));
    // Perde o foco e entra numa call entre dois heartbeats: o próximo leva os dois
    // (e nada sai na hora: não chegou a ficar inativo para quem manda).
    try std.testing.expectEqual(@as(?Motivos, null), q.mudou(.{}, true));
    try std.testing.expectEqual(@as(?Motivos, null), q.mudou(.{ .call = true }, true));
    try std.testing.expectEqual(Motivos{ .foco = true, .call = true }, q.consumir());
    // Depois, só o estado de agora.
    try std.testing.expectEqual(Motivos{ .call = true }, q.consumir());
    try std.testing.expectEqual(@as(?Motivos, null), q.mudou(.{}, true));
    try std.testing.expectEqual(Motivos{ .call = true }, q.consumir());
    try std.testing.expectEqual(Motivos{}, q.consumir());
    // Ativo de novo antes de a sessão abrir: espera o heartbeat de sempre.
    try std.testing.expectEqual(@as(?Motivos, null), q.mudou(.{ .foco = true }, false));
    try std.testing.expectEqual(Motivos{ .foco = true }, q.consumir());
}
