//! Canais de palco (tipo 13 do Discord, docs.discord.food "Stage Instance" e "Voice"):
//! quem fala, quem só ouve, a mão levantada e o que cada um pode fazer.
//!
//!  - O palco está "ao vivo" enquanto tem uma instância (STAGE_INSTANCE_*), com o tema.
//!  - Quem entra fica na plateia (`suppress`). Falar é não ter `suppress` nem
//!    `request_to_speak_timestamp`; com o pedido e sem `suppress`, a pessoa foi convidada
//!    e ainda não aceitou.
//!  - Levantar a mão pede REQUEST_TO_SPEAK; sair do palco (voltar à plateia) e baixar a
//!    mão qualquer um pode. Tirar o `suppress` de alguém (convidar, ou subir sozinho)
//!    pede MUTE_MEMBERS. Começar, mudar o tema e encerrar pedem as três de moderador:
//!    MANAGE_CHANNELS, MUTE_MEMBERS e MOVE_MEMBERS.
//!
//! Aqui: o lugar de cada um, as permissões e o corpo de cada pedido. Tudo puro e testado;
//! a tela é ui/palco.zig e os pedidos saem por net/voz_eventos_net.zig.
const std = @import("std");
const types = @import("types.zig");
const VoiceFlags = @import("event.zig").VoiceFlags;
const Id = types.Id;

pub const bit = struct {
    pub const administrator: u64 = 1 << 3;
    pub const manage_channels: u64 = 1 << 4;
    pub const mention_everyone: u64 = 1 << 17;
    pub const mute_members: u64 = 1 << 22;
    pub const move_members: u64 = 1 << 24;
    pub const request_to_speak: u64 = 1 << 32;
};

/// O tema do palco: de 1 a 120 caracteres.
pub const max_tema = 120;

/// O palco ao vivo (a instância). `tema` é alocado com o c_allocator.
pub const Instancia = struct {
    id: Id = 0,
    guild: Id = 0,
    channel: Id = 0,
    tema: []const u8 = "",
    /// 1 = público (antigo), 2 = só o servidor.
    privacidade: u8 = 2,
    /// O evento marcado que abriu o palco (0 = nenhum).
    evento: Id = 0,
};

/// O lugar de alguém no palco, pelo estado de voz.
pub const Lugar = enum {
    falando,
    plateia,
    /// Na plateia, com a mão levantada.
    mao,
    /// Convidado para falar (sem `suppress`, com o pedido): falta aceitar.
    convidado,
};

pub fn lugar(f: VoiceFlags) Lugar {
    if (f.suppress) return if (f.hand) .mao else .plateia;
    return if (f.hand) .convidado else .falando;
}

/// Na lista "Falando" da tela do palco? O convidado ainda está na plateia.
pub fn fala(f: VoiceFlags) bool {
    return lugar(f) == .falando;
}

fn tem(p: u64, b: u64) bool {
    return p & bit.administrator != 0 or p & b != 0;
}

/// As três de moderador de palco, no canal (as permissões já com as exceções dele).
pub fn moderador(p: u64) bool {
    return tem(p, bit.manage_channels) and tem(p, bit.mute_members) and tem(p, bit.move_members);
}

/// Convidar alguém para falar, mandar alguém para a plateia, subir sozinho.
pub fn podeMudarOutros(p: u64) bool {
    return tem(p, bit.mute_members);
}

pub fn podePedir(p: u64) bool {
    return tem(p, bit.request_to_speak);
}

/// Avisar o @everyone de que o palco começou (sem a permissão, o Discord nem manda).
pub fn podeAvisarTodos(p: u64) bool {
    return tem(p, bit.mention_everyone);
}

/// O que dá para fazer com a própria pessoa, no lugar em que ela está.
pub const Meu = struct {
    levantar: bool = false,
    baixar: bool = false,
    subir: bool = false,
    descer: bool = false,
    aceitar: bool = false,
    recusar: bool = false,
};

pub fn meu(f: VoiceFlags, p: u64) Meu {
    return switch (lugar(f)) {
        .falando => .{ .descer = true },
        .plateia => .{ .levantar = podePedir(p), .subir = podeMudarOutros(p) },
        .mao => .{ .baixar = true, .subir = podeMudarOutros(p) },
        .convidado => .{ .aceitar = true, .recusar = true },
    };
}

/// O que um moderador faz com outra pessoa no palco.
pub const Outro = enum { nada, convidar, descer };

pub fn outro(f: VoiceFlags, p: u64) Outro {
    if (!podeMudarOutros(p)) return .nada;
    return switch (lugar(f)) {
        .falando => .descer,
        .plateia, .mao => .convidar,
        // Já convidada: quem convidou pode desfazer.
        .convidado => .descer,
    };
}

// --- Pedidos --------------------------------------------------------------------------

/// O que muda no nosso estado de voz (PATCH /guilds/{id}/voice-states/@me).
pub const Mudanca = enum {
    /// Levantar a mão: `request_to_speak_timestamp` agora.
    levantar,
    /// Baixar a mão.
    baixar,
    /// Moderador subindo para falar (ou aceitando o convite): sem `suppress` e sem pedido.
    subir,
    /// Voltar para a plateia (ou recusar o convite).
    descer,
};

/// "2026-12-02T18:29:33.000Z" (ms Unix, UTC): o formato dos horários da API.
pub fn iso(buf: []u8, ms: i64) []const u8 {
    const s = @divFloor(ms, 1000);
    const frac: u64 = @intCast(@mod(ms, 1000));
    const days = @divFloor(s, 86400);
    const secs: u64 = @intCast(@mod(s, 86400));
    const c = civil(days);
    return std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}Z", .{ @as(u64, @intCast(@max(c.y, 0))), c.m, c.d, secs / 3600, secs / 60 % 60, secs % 60, frac }) catch "";
}

pub const Civil = struct { y: i64, m: u8, d: u8 };

/// Dia desde 1970 -> ano, mês e dia (o "civil from days" de Howard Hinnant).
pub fn civil(days: i64) Civil {
    const z = days + 719468;
    const era = @divFloor(z, 146097);
    const doe = z - era * 146097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const d: u8 = @intCast(doy - @divFloor(153 * mp + 2, 5) + 1);
    const m: u8 = @intCast(if (mp < 10) mp + 3 else mp - 9);
    return .{ .y = era * 400 + yoe + @as(i64, if (m <= 2) 1 else 0), .m = m, .d = d };
}

/// Ano, mês e dia -> dia desde 1970 (o contrário de `civil`).
pub fn diasDe(y_in: i64, m: u8, d: u8) i64 {
    const y = if (m <= 2) y_in - 1 else y_in;
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const mp: i64 = @mod(@as(i64, m) + 9, 12);
    const doy = @divFloor(153 * mp + 2, 5) + d - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

/// O corpo do PATCH .../voice-states/@me. `agora_ms`: a hora do pedido de falar.
pub fn corpoEu(buf: []u8, channel: Id, m: Mudanca, agora_ms: i64) ?[]const u8 {
    return switch (m) {
        .levantar => blk: {
            var ib: [32]u8 = undefined;
            break :blk std.fmt.bufPrint(buf, "{{\"channel_id\":\"{d}\",\"request_to_speak_timestamp\":\"{s}\"}}", .{ channel, iso(&ib, agora_ms) }) catch null;
        },
        .baixar => std.fmt.bufPrint(buf, "{{\"channel_id\":\"{d}\",\"request_to_speak_timestamp\":null}}", .{channel}) catch null,
        .subir => std.fmt.bufPrint(buf, "{{\"channel_id\":\"{d}\",\"suppress\":false,\"request_to_speak_timestamp\":null}}", .{channel}) catch null,
        .descer => std.fmt.bufPrint(buf, "{{\"channel_id\":\"{d}\",\"suppress\":true,\"request_to_speak_timestamp\":null}}", .{channel}) catch null,
    };
}

/// O corpo do PATCH .../voice-states/{pessoa}: convidar (`suppress` false) ou mandar para
/// a plateia.
pub fn corpoOutro(buf: []u8, channel: Id, suppress: bool) ?[]const u8 {
    return std.fmt.bufPrint(buf, "{{\"channel_id\":\"{d}\",\"suppress\":{}}}", .{ channel, suppress }) catch null;
}

/// O tema como vai no pedido: sem espaços nas pontas e cortado em 120 caracteres.
pub fn temaLimpo(tema: []const u8) []const u8 {
    const s = std.mem.trim(u8, tema, " \t\r\n");
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        if (n == max_tema) return s[0..i];
        const len = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        i = @min(i + len, s.len);
        n += 1;
    }
    return s;
}

/// POST /stage-instances: começar o palco com o tema (`avisar`: o @everyone recebe o
/// aviso de que começou).
pub fn corpoIniciar(gpa: std.mem.Allocator, channel: Id, tema: []const u8, avisar: bool, evento: Id) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.print(gpa, "{{\"channel_id\":\"{d}\",\"topic\":", .{channel});
    try writeString(&out, gpa, temaLimpo(tema));
    try out.appendSlice(gpa, ",\"privacy_level\":2");
    if (avisar) try out.appendSlice(gpa, ",\"send_start_notification\":true");
    if (evento != 0) try out.print(gpa, ",\"guild_scheduled_event_id\":\"{d}\"", .{evento});
    try out.append(gpa, '}');
    return out.toOwnedSlice(gpa);
}

/// PATCH /stage-instances/{canal}: o tema novo.
pub fn corpoTema(gpa: std.mem.Allocator, tema: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "{\"topic\":");
    try writeString(&out, gpa, temaLimpo(tema));
    try out.append(gpa, '}');
    return out.toOwnedSlice(gpa);
}

/// Uma string JSON (com aspas), sem depender da rede.
pub fn writeString(out: *std.ArrayList(u8), gpa: std.mem.Allocator, s: []const u8) !void {
    try out.append(gpa, '"');
    for (s) |ch| switch (ch) {
        '"' => try out.appendSlice(gpa, "\\\""),
        '\\' => try out.appendSlice(gpa, "\\\\"),
        '\n' => try out.appendSlice(gpa, "\\n"),
        '\r' => try out.appendSlice(gpa, "\\r"),
        '\t' => try out.appendSlice(gpa, "\\t"),
        0...8, 11, 12, 14...0x1f => try out.print(gpa, "\\u{x:0>4}", .{ch}),
        else => try out.append(gpa, ch),
    };
    try out.append(gpa, '"');
}

// --- Testes ---------------------------------------------------------------------------

const t = std.testing;

test "palco: o lugar de cada um pelo estado de voz" {
    try t.expectEqual(Lugar.plateia, lugar(.{ .suppress = true }));
    try t.expectEqual(Lugar.mao, lugar(.{ .suppress = true, .hand = true }));
    try t.expectEqual(Lugar.convidado, lugar(.{ .hand = true }));
    try t.expectEqual(Lugar.falando, lugar(.{}));
    // Mudo por conta própria continua falando (o palco é sobre o `suppress`).
    try t.expect(fala(.{ .self_mute = true }));
    try t.expect(!fala(.{ .hand = true }));
    try t.expect(!fala(.{ .suppress = true }));
}

test "palco: permissões de moderador e de cada botão" {
    const tres = bit.manage_channels | bit.mute_members | bit.move_members;
    try t.expect(moderador(tres));
    try t.expect(moderador(bit.administrator));
    try t.expect(!moderador(bit.mute_members | bit.move_members));
    try t.expect(!moderador(bit.manage_channels));
    // Plateia sem REQUEST_TO_SPEAK: não levanta a mão; com MUTE_MEMBERS, sobe sozinha.
    try t.expectEqual(Meu{}, meu(.{ .suppress = true }, 0));
    try t.expectEqual(Meu{ .levantar = true }, meu(.{ .suppress = true }, bit.request_to_speak));
    try t.expectEqual(Meu{ .levantar = true, .subir = true }, meu(.{ .suppress = true }, bit.request_to_speak | bit.mute_members));
    // Baixar a mão e voltar para a plateia não pedem nada.
    try t.expectEqual(Meu{ .baixar = true }, meu(.{ .suppress = true, .hand = true }, 0));
    try t.expectEqual(Meu{ .descer = true }, meu(.{}, 0));
    try t.expectEqual(Meu{ .aceitar = true, .recusar = true }, meu(.{ .hand = true }, 0));
    // Moderar os outros é MUTE_MEMBERS.
    try t.expectEqual(Outro.nada, outro(.{ .suppress = true, .hand = true }, bit.move_members | bit.manage_channels));
    try t.expectEqual(Outro.convidar, outro(.{ .suppress = true, .hand = true }, bit.mute_members));
    try t.expectEqual(Outro.convidar, outro(.{ .suppress = true }, bit.mute_members));
    try t.expectEqual(Outro.descer, outro(.{}, bit.mute_members));
    try t.expectEqual(Outro.descer, outro(.{ .hand = true }, bit.administrator));
    try t.expect(podeAvisarTodos(bit.mention_everyone));
    try t.expect(!podeAvisarTodos(bit.mute_members));
}

test "palco: horário ISO e as datas de volta" {
    var b: [40]u8 = undefined;
    try t.expectEqualStrings("1970-01-01T00:00:00.000Z", iso(&b, 0));
    // 2026-12-02 18:29:33.250 UTC.
    try t.expectEqualStrings("2026-12-02T18:29:33.250Z", iso(&b, 1_796_236_173_250));
    try t.expectEqualStrings("2024-02-29T23:59:59.999Z", iso(&b, 1_709_251_199_999));
    try t.expectEqual(@as(i64, 20_789), diasDe(2026, 12, 2));
    const c = civil(20_789);
    try t.expectEqual(@as(i64, 2026), c.y);
    try t.expectEqual(@as(u8, 12), c.m);
    try t.expectEqual(@as(u8, 2), c.d);
    try t.expectEqual(@as(i64, 0), diasDe(1970, 1, 1));
    try t.expectEqual(@as(i64, 19_782), diasDe(2024, 2, 29));
}

test "palco: corpos dos pedidos" {
    var b: [200]u8 = undefined;
    try t.expectEqualStrings("{\"channel_id\":\"77\",\"request_to_speak_timestamp\":\"2026-12-02T18:29:33.250Z\"}", corpoEu(&b, 77, .levantar, 1_796_236_173_250).?);
    try t.expectEqualStrings("{\"channel_id\":\"77\",\"request_to_speak_timestamp\":null}", corpoEu(&b, 77, .baixar, 0).?);
    try t.expectEqualStrings("{\"channel_id\":\"77\",\"suppress\":false,\"request_to_speak_timestamp\":null}", corpoEu(&b, 77, .subir, 0).?);
    try t.expectEqualStrings("{\"channel_id\":\"77\",\"suppress\":true,\"request_to_speak_timestamp\":null}", corpoEu(&b, 77, .descer, 0).?);
    try t.expectEqualStrings("{\"channel_id\":\"9\",\"suppress\":false}", corpoOutro(&b, 9, false).?);
    try t.expectEqualStrings("{\"channel_id\":\"9\",\"suppress\":true}", corpoOutro(&b, 9, true).?);
    var small: [8]u8 = undefined;
    try t.expect(corpoEu(&small, 77, .baixar, 0) == null);

    const a = t.allocator;
    const ini = try corpoIniciar(a, 5, "  Bate-papo \"livre\"  ", false, 0);
    defer a.free(ini);
    try t.expectEqualStrings("{\"channel_id\":\"5\",\"topic\":\"Bate-papo \\\"livre\\\"\",\"privacy_level\":2}", ini);
    const ini2 = try corpoIniciar(a, 5, "AMA", true, 42);
    defer a.free(ini2);
    try t.expectEqualStrings("{\"channel_id\":\"5\",\"topic\":\"AMA\",\"privacy_level\":2,\"send_start_notification\":true,\"guild_scheduled_event_id\":\"42\"}", ini2);
    const tm = try corpoTema(a, "novo");
    defer a.free(tm);
    try t.expectEqualStrings("{\"topic\":\"novo\"}", tm);
}

test "palco: o tema corta em 120 caracteres, sem partir um caractere" {
    var long: [130 * 2]u8 = undefined;
    var i: usize = 0;
    while (i < long.len) : (i += 2) @memcpy(long[i..][0..2], "é");
    const s = temaLimpo(&long);
    try t.expectEqual(@as(usize, 240), s.len);
    try t.expect(std.unicode.utf8ValidateSlice(s));
    try t.expectEqualStrings("oi", temaLimpo("  oi \n"));
}
