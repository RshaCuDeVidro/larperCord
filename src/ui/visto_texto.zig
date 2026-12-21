//! O "Visto por último" escrito (core/visto.zig decide o jeito): "Visto há 3 h" até 24 h,
//! depois "Visto ontem às 22:10" ou "Visto em 12/12/2026 às 22:10", com a data no jeito de
//! cada idioma (ui/horario.zig). Sem SDL: quem chama passa os fusos. Testado no
//! `zig build test`.
const std = @import("std");
const i18n = @import("i18n.zig");
const horario = @import("horario.zig");
const visto = @import("../core/visto.zig");

/// "22:10", ou "10:10 PM" com o relógio de 12 horas.
fn horaMin(buf: []u8, hora: u8, minuto: u8, h12: bool) []const u8 {
    if (h12) return std.fmt.bufPrint(buf, "{d}:{d:0>2} {s}", .{ if (hora % 12 == 0) 12 else hora % 12, minuto, if (hora < 12) "AM" else "PM" }) catch "";
    return std.fmt.bufPrint(buf, "{d:0>2}:{d:0>2}", .{ hora, minuto }) catch "";
}

/// O texto inteiro: "Visto há 3 h". `off_*`: os segundos a somar ao UTC em cada instante.
pub fn texto(buf: []u8, visto_s: i64, agora_s: i64, off_visto: i64, off_agora: i64, h12: bool) []const u8 {
    var hb: [16]u8 = undefined;
    return switch (visto.classificar(visto_s, agora_s, off_visto, off_agora)) {
        .agora => i18n.tr("Visto há menos de 1 min", "Seen less than a minute ago"),
        .minutos => |n| i18n.fmt(buf, "Visto há {d} min", "Seen {d} min ago", .{n}),
        .horas => |n| i18n.fmt(buf, "Visto há {d} h", "Seen {d} h ago", .{n}),
        .ontem => |h| i18n.fmt(buf, "Visto ontem às {s}", "Seen yesterday at {s}", .{horaMin(&hb, h.hora, h.minuto, h12)}),
        .data => |dt| blk: {
            var db: [32]u8 = undefined;
            const p: horario.Parts = .{ .year = @intCast(@max(dt.ano, 0)), .month = dt.mes, .day = dt.dia, .hour = dt.hora, .minute = dt.minuto, .second = 0, .weekday = dt.dia_semana };
            const data = horario.absolute(&db, 'd', p, horario.styleOf(i18n.current()));
            break :blk i18n.fmt(buf, "Visto em {s} às {s}", "Seen on {s} at {s}", .{ data, horaMin(&hb, dt.hora, dt.minuto, h12) });
        },
    };
}

/// A dica: o que o texto quer dizer de verdade (quem fica invisível parece offline).
pub fn dica() []const u8 {
    return i18n.tr(
        "A última vez que este app viu a pessoa online, enquanto estava aberto. Quem fica invisível parece offline, então ela pode ter estado online depois disso.",
        "The last time this app saw them online, while it was open. Invisible people look offline, so they may have been online after that.",
    );
}

const tt = std.testing;

// 15/01/2027 12:00 UTC.
const t0: i64 = 1_800_014_400;

test "visto por último: o texto em português e em inglês" {
    const old = i18n.current();
    defer i18n.set(old);
    var buf: [96]u8 = undefined;
    i18n.set("pt");
    try tt.expectEqualStrings("Visto há menos de 1 min", texto(&buf, t0 - 20, t0, 0, 0, false));
    try tt.expectEqualStrings("Visto há 12 min", texto(&buf, t0 - 12 * 60, t0, 0, 0, false));
    try tt.expectEqualStrings("Visto há 3 h", texto(&buf, t0 - 3 * 3600, t0, 0, 0, false));
    // Menos de 24 h, mesmo sendo ontem: ainda em horas.
    const ontem = t0 + 13 * 3600 + 600 - 86400; // 14/01 às 22:10 em Brasília
    try tt.expectEqualStrings("Visto há 10 h", texto(&buf, ontem, t0, -3 * 3600, -3 * 3600, false));
    // Passou de 24 h e foi ontem: 15/01 às 23:00 em Brasília.
    const noite = t0 + 14 * 3600;
    try tt.expectEqualStrings("Visto ontem às 22:10", texto(&buf, ontem, noite, -3 * 3600, -3 * 3600, false));
    try tt.expectEqualStrings("Visto em 10/01/2027 às 09:00", texto(&buf, t0 - 5 * 86400, t0, -3 * 3600, -3 * 3600, false));
    i18n.set("en");
    try tt.expectEqualStrings("Seen 3 h ago", texto(&buf, t0 - 3 * 3600, t0, 0, 0, false));
    try tt.expectEqualStrings("Seen yesterday at 10:10 PM", texto(&buf, ontem, noite, -3 * 3600, -3 * 3600, true));
    try tt.expectEqualStrings("Seen on 01/10/2027 at 09:00", texto(&buf, t0 - 5 * 86400, t0, -3 * 3600, -3 * 3600, false));
    try tt.expectEqualStrings("Seen on 01/10/2027 at 12:00 PM", texto(&buf, t0 - 5 * 86400, t0, 0, 0, true));
}

test "visto por último: o texto em japonês e em russo" {
    const old = i18n.current();
    defer i18n.set(old);
    var buf: [96]u8 = undefined;
    i18n.set("ja");
    try tt.expectEqualStrings("3時間前にオンライン", texto(&buf, t0 - 3 * 3600, t0, 0, 0, false));
    try tt.expectEqualStrings("2027/01/10 12:00にオンライン", texto(&buf, t0 - 5 * 86400, t0, 0, 0, false));
    i18n.set("ru");
    try tt.expectEqualStrings("Был(а) в сети 3 ч назад", texto(&buf, t0 - 3 * 3600, t0, 0, 0, false));
    try tt.expectEqualStrings("Был(а) в сети 10.01.2027 в 12:00", texto(&buf, t0 - 5 * 86400, t0, 0, 0, false));
}
