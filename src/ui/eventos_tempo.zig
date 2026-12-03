//! As datas dos eventos marcados na tela (core/eventos.zig): quando começa, no fuso de
//! quem lê e no jeito do idioma (o mesmo do `<t:…>`, ui/horario.zig), com o quanto
//! falta, e a recorrência em palavras ("Semanal (quarta-feira)", "Monthly on the 4th
//! Wednesday"). Puro: o fuso entra como `offset_s` (hora local - UTC), e o teste fixa.
const std = @import("std");
const i18n = @import("i18n.zig");
const horario = @import("horario.zig");
const eventos = @import("../core/eventos.zig");
const palco = @import("../core/palco.zig");

/// As partes da data no fuso de quem lê.
pub fn partes(unix_s: i64, offset_s: i64) horario.Parts {
    const local = unix_s + offset_s;
    const nd = @divFloor(local, 86400);
    const c = palco.civil(nd);
    const secs: u32 = @intCast(@mod(local, 86400));
    return .{
        .year = @intCast(@max(c.y, 0)),
        .month = c.m,
        .day = c.d,
        .hour = secs / 3600,
        .minute = secs / 60 % 60,
        .second = secs % 60,
        // 0 = domingo, como o SDL e o horario.zig contam.
        .weekday = @intCast(@mod(nd + 4, 7)),
    };
}

fn lang() horario.Lang {
    return horario.styleOf(i18n.current());
}

/// "quinta-feira, 24 de dezembro de 2026 20:30" (ou "–21:30" no fim, se acaba no mesmo
/// dia).
pub fn absoluto(buf: []u8, inicio_s: i64, fim_s: i64, offset_s: i64) []const u8 {
    var ab: [96]u8 = undefined;
    const p = partes(inicio_s, offset_s);
    const a = horario.absolute(&ab, 'F', p, lang());
    if (fim_s > inicio_s) {
        const q = partes(fim_s, offset_s);
        if (q.year == p.year and q.month == p.month and q.day == p.day)
            return std.fmt.bufPrint(buf, "{s}–{d:0>2}:{d:0>2}", .{ a, q.hour, q.minute }) catch a;
    }
    return std.fmt.bufPrint(buf, "{s}", .{a}) catch "";
}

/// A linha de quando, como a lista e o cartão mostram: "Acontecendo agora", "Terminou",
/// "Cancelado", ou a data e o quanto falta.
pub fn quando(buf: []u8, e: *const eventos.Evento, now_s: i64, offset_s: i64) []const u8 {
    switch (e.status) {
        .ativo => return i18n.tr("Acontecendo agora", "Happening now"),
        .concluido => return i18n.tr("Terminou", "Ended"),
        .cancelado => return i18n.tr("Cancelado", "Canceled"),
        else => {},
    }
    var ab: [128]u8 = undefined;
    const abs = absoluto(&ab, e.inicio_s, e.fim_s, offset_s);
    if (e.inicio_s <= now_s) return i18n.fmt(buf, "{s} · deve começar a qualquer momento", "{s} · starting any minute", .{abs});
    var rb: [64]u8 = undefined;
    return std.fmt.bufPrint(buf, "{s} · {s}", .{ abs, horario.relative(&rb, e.inicio_s - now_s) }) catch abs;
}

const Dia = struct { pt: []const u8, en: []const u8, fem: bool };

/// Na ordem da API (0 = segunda).
const dias = [_]Dia{
    .{ .pt = "segunda-feira", .en = "Monday", .fem = true },
    .{ .pt = "terça-feira", .en = "Tuesday", .fem = true },
    .{ .pt = "quarta-feira", .en = "Wednesday", .fem = true },
    .{ .pt = "quinta-feira", .en = "Thursday", .fem = true },
    .{ .pt = "sexta-feira", .en = "Friday", .fem = true },
    .{ .pt = "sábado", .en = "Saturday", .fem = false },
    .{ .pt = "domingo", .en = "Sunday", .fem = false },
};

const ordinais = [_]struct { pt: []const u8, en: []const u8 }{
    .{ .pt = "1º", .en = "1st" },
    .{ .pt = "2º", .en = "2nd" },
    .{ .pt = "3º", .en = "3rd" },
    .{ .pt = "4º", .en = "4th" },
    .{ .pt = "5º", .en = "5th" },
};

fn diaNome(d: u8) []const u8 {
    const x = dias[@min(d, 6)];
    return i18n.tr(x.pt, x.en);
}

/// "4ª" (quarta-feira) ou "4º" (sábado) em português; "4th" nos outros.
fn ordinal(buf: []u8, n: u8, d: u8) []const u8 {
    const o = ordinais[std.math.clamp(n, 1, 5) - 1];
    if (!i18n.en()) return std.fmt.bufPrint(buf, "{d}{s}", .{ std.math.clamp(n, 1, 5), if (dias[@min(d, 6)].fem) "ª" else "º" }) catch o.pt;
    return i18n.tr(o.pt, o.en);
}

/// "24 de dezembro", "December 24", "12月24日", "24 декабря".
fn dataAnual(buf: []u8, mes: u8, dia: u8) []const u8 {
    const p: horario.Parts = .{ .year = 2000, .month = mes, .day = dia, .hour = 0, .minute = 0, .second = 0, .weekday = 0 };
    var ab: [64]u8 = undefined;
    // O 'D' do idioma com o ano tirado do fim (ou do começo, no japonês).
    const full = horario.absolute(&ab, 'D', p, lang());
    const cut = switch (lang()) {
        .pt => semFim(full, " de 2000"),
        .en => semFim(full, ", 2000"),
        .ja => if (std.mem.startsWith(u8, full, "2000年")) full["2000年".len..] else full,
        .ru => semFim(full, " 2000 г."),
    };
    return std.fmt.bufPrint(buf, "{s}", .{cut}) catch "";
}

fn semFim(s: []const u8, fim: []const u8) []const u8 {
    return if (std.mem.endsWith(u8, s, fim)) s[0 .. s.len - fim.len] else s;
}

/// A recorrência em palavras.
pub fn recorrencia(buf: []u8, r: *const eventos.Recorrencia) []const u8 {
    switch (r.freq) {
        .diaria => {
            if (r.dias == 0) return i18n.tr("Todo dia", "Every day");
            if (r.dias == 0b0011111) return i18n.tr("Todo dia útil (segunda a sexta)", "Every weekday (Monday to Friday)");
            return i18n.tr("Em alguns dias da semana", "On some days of the week");
        },
        .semanal => {
            const d: u8 = if (r.dias == 0) 0 else @ctz(r.dias);
            if (r.intervalo == 2) return i18n.fmt(buf, "A cada duas semanas ({s})", "Every other week ({s})", .{diaNome(d)});
            return i18n.fmt(buf, "Semanal ({s})", "Weekly ({s})", .{diaNome(d)});
        },
        .mensal => {
            var ob: [16]u8 = undefined;
            return i18n.fmt(buf, "Mensal: {s} {s} do mês", "Monthly on the {s} {s}", .{ ordinal(&ob, r.n, r.dia_n), diaNome(r.dia_n) });
        },
        .anual => {
            var db: [48]u8 = undefined;
            return i18n.fmt(buf, "Anual: {s}", "Annually on {s}", .{dataAnual(&db, r.mes, r.dia_mes)});
        },
        _ => return i18n.tr("Repete", "Repeats"),
    }
}

/// O nome de cada opção do formulário (a partir do dia do começo).
pub fn repeteNome(buf: []u8, r: eventos.Repete, inicio_s: i64, offset_s: i64) []const u8 {
    if (r == .nunca) return i18n.tr("Não repete", "Does not repeat");
    const rec = eventos.recorrenciaDe(r, inicio_s, offset_s) orelse return i18n.tr("Não repete", "Does not repeat");
    return recorrencia(buf, &rec);
}

// --- Testes ---------------------------------------------------------------------------

const t = std.testing;

test "eventos: data e hora no fuso e no idioma de quem lê" {
    const old = i18n.current();
    defer i18n.set(old);
    // 2026-12-24 23:30 UTC = 20:30 em São Paulo (-3 h), quinta-feira.
    const s = palco.diasDe(2026, 12, 24) * 86400 + 23 * 3600 + 30 * 60;
    const off: i64 = -3 * 3600;
    const p = partes(s, off);
    try t.expectEqual(@as(u32, 24), p.day);
    try t.expectEqual(@as(u32, 20), p.hour);
    try t.expectEqual(@as(u32, 4), p.weekday);
    var b: [160]u8 = undefined;
    i18n.set("en");
    try t.expectEqualStrings("Thursday, December 24, 2026 20:30", absoluto(&b, s, 0, off));
    try t.expectEqualStrings("Thursday, December 24, 2026 20:30–22:00", absoluto(&b, s, s + 90 * 60, off));
    // Acaba no dia seguinte: sem o fim na mesma linha.
    try t.expectEqualStrings("Thursday, December 24, 2026 20:30", absoluto(&b, s, s + 6 * 3600, off));
    // Em outro fuso, outro dia.
    try t.expectEqualStrings("Friday, December 25, 2026 08:30", absoluto(&b, s, 0, 9 * 3600));
    i18n.set("pt");
    try t.expectEqualStrings("quinta-feira, 24 de dezembro de 2026 20:30", absoluto(&b, s, 0, off));
}

test "eventos: a linha de quando, pelo status e pelo tempo que falta" {
    const old = i18n.current();
    defer i18n.set(old);
    i18n.set("en");
    const s = palco.diasDe(2026, 12, 24) * 86400 + 23 * 3600 + 30 * 60;
    var b: [200]u8 = undefined;
    var e: eventos.Evento = .{ .inicio_s = s };
    try t.expectEqualStrings("Thursday, December 24, 2026 23:30 · in 3 hours", quando(&b, &e, s - 3 * 3600, 0));
    try t.expectEqualStrings("Thursday, December 24, 2026 23:30 · starting any minute", quando(&b, &e, s + 60, 0));
    e.status = .ativo;
    try t.expectEqualStrings("Happening now", quando(&b, &e, s + 60, 0));
    e.status = .concluido;
    try t.expectEqualStrings("Ended", quando(&b, &e, s + 60, 0));
    e.status = .cancelado;
    try t.expectEqualStrings("Canceled", quando(&b, &e, s + 60, 0));
    i18n.set("pt");
    e.status = .agendado;
    try t.expectEqualStrings("quinta-feira, 24 de dezembro de 2026 23:30 · em 2 dias", quando(&b, &e, s - 2 * 86400, 0));
}

test "eventos: a recorrência em palavras" {
    const old = i18n.current();
    defer i18n.set(old);
    // Quarta, 2026-12-23 (4ª quarta do mês), e um sábado.
    const qua = palco.diasDe(2026, 12, 23) * 86400 + 20 * 3600;
    const sab = palco.diasDe(2026, 12, 26) * 86400 + 20 * 3600;
    var b: [96]u8 = undefined;
    i18n.set("en");
    try t.expectEqualStrings("Does not repeat", repeteNome(&b, .nunca, qua, 0));
    try t.expectEqualStrings("Every day", repeteNome(&b, .diario, qua, 0));
    try t.expectEqualStrings("Every weekday (Monday to Friday)", repeteNome(&b, .dias_uteis, qua, 0));
    try t.expectEqualStrings("Weekly (Wednesday)", repeteNome(&b, .semanal, qua, 0));
    try t.expectEqualStrings("Every other week (Wednesday)", repeteNome(&b, .quinzenal, qua, 0));
    try t.expectEqualStrings("Monthly on the 4th Wednesday", repeteNome(&b, .mensal, qua, 0));
    try t.expectEqualStrings("Annually on December 23", repeteNome(&b, .anual, qua, 0));
    i18n.set("pt");
    try t.expectEqualStrings("Mensal: 4ª quarta-feira do mês", repeteNome(&b, .mensal, qua, 0));
    try t.expectEqualStrings("Mensal: 4º sábado do mês", repeteNome(&b, .mensal, sab, 0));
    try t.expectEqualStrings("Anual: 23 de dezembro", repeteNome(&b, .anual, qua, 0));
    try t.expectEqualStrings("Semanal (sábado)", repeteNome(&b, .semanal, sab, 0));
}
