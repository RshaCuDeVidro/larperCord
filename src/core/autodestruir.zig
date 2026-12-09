//! Mensagens que se apagam sozinhas: "Apagar depois de…" no menu da nossa mensagem e a
//! opção da caixa para a próxima (os prazos de Configurações → Recursos, de começo 5 min,
//! 1 h, 8 h, 24 h ou 7 dias, ou um tempo escolhido: número e minutos, horas ou dias), e o
//! "sempre neste canal" da caixa, que vale para todas as mensagens de lá até desligar. A
//! lista fica só neste computador, num JSON por conta (quem lê e grava o arquivo é
//! ui/autodestruir.zig); o Discord não sabe de nada até a hora: aí sai o DELETE de sempre.
//!
//! Aqui fica a parte pura: os prazos, marcar, cancelar, o que venceu (só com a conexão
//! pronta: o que venceu com o app fechado sai assim que ele conectar de novo), de quantas
//! em quantas as exclusões saem, quando o app precisa acordar, o tempo que falta como a
//! mensagem mostra, e o arquivo. Testada em `zig build test`.
const std = @import("std");
const types = @import("types.zig");
const j = @import("../net/jsonx.zig");
const Id = types.Id;

pub const max_items = 1000;
/// Quantas exclusões saem de uma vez; as outras, `intervalo_lote_ms` depois (a fila da
/// rede já espera o rate limit, isto só não despeja cem pedidos de uma vez nela).
pub const lote = 5;
pub const intervalo_lote_ms: i64 = 1000;

pub const Preset = struct { ms: i64, pt: []const u8, en: []const u8 };

/// As escolhas do menu e da caixa. O índice 0 é "desligado"; 1 é o primeiro daqui.
pub const presets = [_]Preset{
    .{ .ms = 5 * 60_000, .pt = "5 min", .en = "5 min" },
    .{ .ms = 3_600_000, .pt = "1 h", .en = "1 h" },
    .{ .ms = 8 * 3_600_000, .pt = "8 h", .en = "8 h" },
    .{ .ms = 24 * 3_600_000, .pt = "24 h", .en = "24 h" },
    .{ .ms = 7 * 86_400_000, .pt = "7 dias", .en = "7 days" },
};

/// O prazo da escolha `i` (1 = o primeiro); null = desligado ou fora da lista.
pub fn presetMs(i: u8) ?i64 {
    if (i == 0 or i > presets.len) return null;
    return presets[i - 1].ms;
}

// --- Prazos escolhidos ---------------------------------------------------------------

/// Quantos prazos a lista de Configurações → Recursos guarda.
pub const max_presets = 6;
/// Um prazo vai de 1 minuto a 365 dias.
pub const min_ms: i64 = 60_000;
pub const max_ms: i64 = 365 * 86_400_000;

pub const Unidade = enum { min, h, d };

/// Número e unidade (o tempo escolhido na janela) em ms; null = fora de 1 min…365 dias.
pub fn duracao(n: u32, u: Unidade) ?i64 {
    const passo: i64 = switch (u) {
        .min => 60_000,
        .h => 3_600_000,
        .d => 86_400_000,
    };
    const ms = @as(i64, n) * passo;
    if (ms < min_ms or ms > max_ms) return null;
    return ms;
}

/// "5m", "5 min", "90min", "1h", "8 h", "7d", "7 dias", "2 days" (um número sem unidade
/// são minutos). null = não é um prazo, ou fora de 1 min…365 dias.
pub fn lerDuracao(texto: []const u8) ?i64 {
    const t = std.mem.trim(u8, texto, " \t\r\n");
    var i: usize = 0;
    while (i < t.len and std.ascii.isDigit(t[i])) i += 1;
    if (i == 0 or i > 6) return null;
    const n = std.fmt.parseInt(u32, t[0..i], 10) catch return null;
    const resto = std.mem.trim(u8, t[i..], " ");
    const u: Unidade = if (resto.len == 0) .min else blk: {
        const nomes = [_]struct { s: []const u8, u: Unidade }{
            .{ .s = "m", .u = .min }, .{ .s = "min", .u = .min }, .{ .s = "mins", .u = .min }, .{ .s = "minuto", .u = .min }, .{ .s = "minutos", .u = .min }, .{ .s = "minute", .u = .min }, .{ .s = "minutes", .u = .min },
            .{ .s = "h", .u = .h }, .{ .s = "hr", .u = .h }, .{ .s = "hora", .u = .h }, .{ .s = "horas", .u = .h }, .{ .s = "hour", .u = .h }, .{ .s = "hours", .u = .h },
            .{ .s = "d", .u = .d }, .{ .s = "dia", .u = .d }, .{ .s = "dias", .u = .d }, .{ .s = "day", .u = .d }, .{ .s = "days", .u = .d },
        };
        for (nomes) |x| if (std.ascii.eqlIgnoreCase(resto, x.s)) break :blk x.u;
        return null;
    };
    return duracao(n, u);
}

/// O prazo como a lista das configurações guarda: "5m", "1h", "7d" (a maior unidade exata).
pub fn textoDuracao(buf: []u8, ms: i64) []const u8 {
    if (@mod(ms, 86_400_000) == 0) return std.fmt.bufPrint(buf, "{d}d", .{@divExact(ms, 86_400_000)}) catch "";
    if (@mod(ms, 3_600_000) == 0) return std.fmt.bufPrint(buf, "{d}h", .{@divExact(ms, 3_600_000)}) catch "";
    return std.fmt.bufPrint(buf, "{d}m", .{@divFloor(ms, 60_000)}) catch "";
}

/// O prazo como o menu mostra: o número e a unidade, a maior exata (90 min fica "90 min").
pub fn partes(ms: i64) Restante {
    if (@mod(ms, 86_400_000) == 0) return .{ .n = @divExact(ms, 86_400_000), .unidade = .d };
    if (@mod(ms, 3_600_000) == 0) return .{ .n = @divExact(ms, 3_600_000), .unidade = .h };
    return .{ .n = @max(@divFloor(ms, 60_000), 1), .unidade = .min };
}

/// A lista de Configurações → Recursos ("5m 1h 8h 24h 7d", separados por espaço ou
/// vírgula) em `out`: os que valem, sem repetir, em ordem, até `max_presets`. Vazia (ou
/// sem nenhum que valha): os prazos de sempre. Quantos.
pub fn lerPresets(texto: []const u8, out: *[max_presets]i64) usize {
    var n: usize = 0;
    var it = std.mem.tokenizeAny(u8, texto, " ,;\t");
    while (it.next()) |tok| {
        // "8 h" escrito com espaço: o número sozinho junta com a unidade seguinte.
        var jb: [32]u8 = undefined;
        var junto = tok;
        const so_numero = for (tok) |ch| {
            if (!std.ascii.isDigit(ch)) break false;
        } else true;
        if (so_numero) if (it.peek()) |prox| if (prox.len > 0 and std.ascii.isAlphabetic(prox[0])) {
            junto = std.fmt.bufPrint(&jb, "{s}{s}", .{ tok, prox }) catch tok;
            _ = it.next();
        };
        const ms = lerDuracao(junto) orelse continue;
        if (std.mem.indexOfScalar(i64, out[0..n], ms) != null) continue;
        if (n == max_presets) break;
        out[n] = ms;
        n += 1;
    }
    if (n == 0) {
        for (presets, 0..) |p, i| out[i] = p.ms;
        return presets.len;
    }
    std.sort.insertion(i64, out[0..n], {}, std.sort.asc(i64));
    return n;
}

pub const Item = struct {
    message: Id,
    channel: Id,
    /// Quando apagar (ms, UTC).
    due_ms: i64,
};

/// O que a interface pede (app_autodestruir.zig faz).
pub const Action = union(enum) {
    /// "Apagar depois de…" numa mensagem nossa, daqui a `ms`.
    marcar: struct { message: Id, ms: i64 },
    cancelar: Id,
    /// "Sempre neste canal" da caixa: todas as mensagens nossas de lá se apagam depois de
    /// `ms` (0 desliga).
    padrao: struct { channel: Id, ms: i64 },
};

/// O "sempre neste canal": o prazo das mensagens nossas de um canal.
pub const Padrao = struct { channel: Id, ms: i64 };
pub const max_padroes = 200;

/// Um envio da caixa com o tempo marcado, esperando o Discord dar o ID da mensagem.
const Aguardo = struct { channel: Id, nonce: u64, ms: i64 };

pub const Lista = struct {
    /// Na ordem do prazo (a que vence antes, antes).
    items: std.ArrayList(Item) = .empty,
    /// Conta dona da lista (cada conta tem o seu arquivo); 0 = nenhuma.
    owner: Id = 0,
    /// Até quando o próximo lote espera (o anterior saiu cheio).
    lote_ate: i64 = 0,
    aguardando: [16]Aguardo = undefined,
    n_aguardando: usize = 0,
    /// Os canais com "sempre neste canal" ligado.
    padroes: std.ArrayList(Padrao) = .empty,

    pub fn deinit(l: *Lista, gpa: std.mem.Allocator) void {
        l.items.deinit(gpa);
        l.padroes.deinit(gpa);
    }

    pub fn clear(l: *Lista) void {
        l.items.clearRetainingCapacity();
        l.padroes.clearRetainingCapacity();
        l.lote_ate = 0;
        l.n_aguardando = 0;
    }

    /// O prazo de sempre do canal (null = desligado).
    pub fn padrao(l: *const Lista, channel: Id) ?i64 {
        for (l.padroes.items) |p| if (p.channel == channel) return p.ms;
        return null;
    }

    /// Liga (com o prazo) ou desliga (`ms` 0) o "sempre neste canal". false: cheia.
    pub fn setPadrao(l: *Lista, gpa: std.mem.Allocator, channel: Id, ms: i64) !bool {
        for (l.padroes.items, 0..) |*p, i| if (p.channel == channel) {
            if (ms == 0) _ = l.padroes.orderedRemove(i) else p.ms = ms;
            return true;
        };
        if (ms == 0 or channel == 0) return true;
        if (l.padroes.items.len >= max_padroes) return false;
        try l.padroes.append(gpa, .{ .channel = channel, .ms = ms });
        return true;
    }

    pub fn find(l: *const Lista, message: Id) ?*Item {
        for (l.items.items) |*it| if (it.message == message) return it;
        return null;
    }

    /// Marca (ou troca o prazo de) uma mensagem. false: a lista está cheia.
    pub fn marcar(l: *Lista, gpa: std.mem.Allocator, message: Id, channel: Id, due_ms: i64) !bool {
        if (message == 0) return false;
        if (l.find(message)) |it| {
            it.due_ms = due_ms;
            it.channel = channel;
        } else {
            if (l.items.items.len >= max_items) return false;
            try l.items.append(gpa, .{ .message = message, .channel = channel, .due_ms = due_ms });
        }
        l.sort();
        return true;
    }

    /// "Cancelar autodestruição", ou a mensagem sumiu por outro caminho. false: não estava.
    pub fn cancelar(l: *Lista, message: Id) bool {
        for (l.items.items, 0..) |it, i| if (it.message == message) {
            _ = l.items.orderedRemove(i);
            return true;
        };
        return false;
    }

    /// O prazo mais próximo (ms UTC); null = nada marcado.
    pub fn nextDue(l: *const Lista) ?i64 {
        return if (l.items.items.len > 0) l.items.items[0].due_ms else null;
    }

    /// Quando o laço precisa acordar: o próximo prazo, mas não antes do fim da espera
    /// do lote. Sem conexão, só com um evento (o READY acorda o laço): um prazo que já
    /// passou não pode virar uma volta atrás da outra esperando a rede.
    pub fn nextWake(l: *const Lista, conectado: bool) ?i64 {
        if (!conectado) return null;
        const due = l.nextDue() orelse return null;
        return @max(due, l.lote_ate);
    }

    /// Os que venceram até `now` saem da lista e vão para `out`, no máximo `lote` por
    /// vez (o resto espera `intervalo_lote_ms`). Sem conexão, nenhum: o que venceu com o
    /// app fechado, ou sem rede, espera ela voltar. Quantos.
    pub fn takeDue(l: *Lista, now: i64, conectado: bool, out: []Item) usize {
        if (!conectado or now < l.lote_ate) return 0;
        const max = @min(out.len, lote);
        var n: usize = 0;
        while (n < max and l.items.items.len > 0 and l.items.items[0].due_ms <= now) : (n += 1) {
            out[n] = l.items.orderedRemove(0);
        }
        // Lote cheio e ainda tem vencido: o próximo daqui a pouco.
        l.lote_ate = if (n == max and l.items.items.len > 0 and l.items.items[0].due_ms <= now) now + intervalo_lote_ms else 0;
        return n;
    }

    /// A caixa mandou com o tempo marcado: espera a confirmação pelo nonce. Cabem 16;
    /// o mais velho sai se precisar (um envio que nunca voltou).
    pub fn esperar(l: *Lista, channel: Id, nonce: u64, ms: i64) void {
        if (l.n_aguardando == l.aguardando.len) {
            std.mem.copyForwards(Aguardo, l.aguardando[0 .. l.aguardando.len - 1], l.aguardando[1..]);
            l.n_aguardando -= 1;
        }
        l.aguardando[l.n_aguardando] = .{ .channel = channel, .nonce = nonce, .ms = ms };
        l.n_aguardando += 1;
    }

    /// Chegou a nossa mensagem com esse nonce: o prazo que ela leva (e sai da espera).
    pub fn confirmado(l: *Lista, channel: Id, nonce: u64) ?i64 {
        if (nonce == 0) return null;
        for (l.aguardando[0..l.n_aguardando], 0..) |a, i| if (a.nonce == nonce and a.channel == channel) {
            std.mem.copyForwards(Aguardo, l.aguardando[i .. l.n_aguardando - 1], l.aguardando[i + 1 .. l.n_aguardando]);
            l.n_aguardando -= 1;
            return a.ms;
        };
        return null;
    }

    fn sort(l: *Lista) void {
        std.sort.insertion(Item, l.items.items, {}, before);
    }

    fn before(_: void, a: Item, b: Item) bool {
        return if (a.due_ms != b.due_ms) a.due_ms < b.due_ms else a.message < b.message;
    }

    /// `{"version":1,"items":[{"message":"…","channel":"…","due_ms":…}],
    /// "canais":[{"channel":"…","ms":…}]}` (os canais com "sempre neste canal").
    pub fn write(l: *const Lista, gpa: std.mem.Allocator, out: *std.ArrayList(u8)) !void {
        try out.appendSlice(gpa, "{\"version\":1,\"items\":[");
        for (l.items.items, 0..) |it, i| {
            if (i > 0) try out.append(gpa, ',');
            try out.print(gpa, "\n{{\"message\":\"{d}\",\"channel\":\"{d}\",\"due_ms\":{d}}}", .{ it.message, it.channel, it.due_ms });
        }
        try out.appendSlice(gpa, "\n],\"canais\":[");
        for (l.padroes.items, 0..) |p, i| {
            if (i > 0) try out.append(gpa, ',');
            try out.print(gpa, "\n{{\"channel\":\"{d}\",\"ms\":{d}}}", .{ p.channel, p.ms });
        }
        try out.appendSlice(gpa, "\n]}\n");
    }

    /// Lê o arquivo (substitui a lista). Entradas sem mensagem, canal ou prazo são
    /// puladas. Arquivo estragado: erro, e a lista fica como estava.
    pub fn read(l: *Lista, gpa: std.mem.Allocator, text: []const u8) !void {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const root = try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), text, .{});
        if (root != .object) return error.InvalidFormat;
        l.items.clearRetainingCapacity();
        l.padroes.clearRetainingCapacity();
        l.lote_ate = 0;
        for (j.array(j.get(root, "items"))) |v| {
            if (l.items.items.len >= max_items) break;
            const msg = j.id(j.get(v, "message")) orelse continue;
            const ch = j.id(j.get(v, "channel")) orelse continue;
            const due = j.int(j.get(v, "due_ms")) orelse continue;
            _ = try l.marcar(gpa, msg, ch, due);
        }
        for (j.array(j.get(root, "canais"))) |v| {
            const ch = j.id(j.get(v, "channel")) orelse continue;
            const ms = j.int(j.get(v, "ms")) orelse continue;
            if (ms < min_ms or ms > max_ms) continue;
            _ = try l.setPadrao(gpa, ch, ms);
        }
    }
};

// --- O tempo que falta, como a mensagem mostra ------------------------------------------

pub const Restante = struct { n: i64, unidade: Unidade };

/// "7 d", "24 h", "12 min": de 48 h para cima em dias, de 1 h em horas, abaixo disso em
/// minutos, sempre arredondando para cima (falta 1 s: "1 min").
pub fn restante(left_ms: i64) Restante {
    const left = @max(left_ms, 1);
    if (left > 48 * 3_600_000) return .{ .n = ceilDiv(left, 86_400_000), .unidade = .d };
    if (left > 3_600_000) return .{ .n = ceilDiv(left, 3_600_000), .unidade = .h };
    return .{ .n = ceilDiv(left, 60_000), .unidade = .min };
}

/// Daqui a quanto o texto de `restante` muda (o redesenho é marcado para lá, sem
/// acordar a cada minuto quando ele mostra horas ou dias).
pub fn proximaVirada(left_ms: i64) i64 {
    if (left_ms <= 0) return 1000;
    const passo: i64 = if (left_ms > 48 * 3_600_000) 86_400_000 else if (left_ms > 3_600_000) 3_600_000 else 60_000;
    const r = @mod(left_ms, passo);
    return if (r == 0) passo else r;
}

fn ceilDiv(a: i64, b: i64) i64 {
    return @divFloor(a + b - 1, b);
}

// --- Testes ---------------------------------------------------------------------------

const tt = std.testing;

test "autodestruir: marcar, trocar o prazo, cancelar e a ordem" {
    var l: Lista = .{};
    defer l.deinit(tt.allocator);
    try tt.expect(try l.marcar(tt.allocator, 10, 1, 5000));
    try tt.expect(try l.marcar(tt.allocator, 11, 1, 2000));
    try tt.expect(try l.marcar(tt.allocator, 12, 2, 9000));
    try tt.expectEqual(@as(?i64, 2000), l.nextDue());
    try tt.expectEqual(@as(Id, 11), l.items.items[0].message);
    // Marcar de novo troca o prazo (não duplica).
    try tt.expect(try l.marcar(tt.allocator, 11, 1, 10_000));
    try tt.expectEqual(@as(usize, 3), l.items.items.len);
    try tt.expectEqual(@as(Id, 10), l.items.items[0].message);
    try tt.expectEqual(@as(Id, 11), l.items.items[2].message);
    try tt.expect(l.cancelar(10));
    try tt.expect(!l.cancelar(10));
    try tt.expectEqual(@as(?i64, 9000), l.nextDue());
    try tt.expect(!(try l.marcar(tt.allocator, 0, 1, 1)));
    try tt.expectEqual(@as(?i64, 5 * 60_000), presetMs(1));
    try tt.expectEqual(@as(?i64, 7 * 86_400_000), presetMs(5));
    try tt.expectEqual(@as(?i64, null), presetMs(0));
    try tt.expectEqual(@as(?i64, null), presetMs(6));
}

test "autodestruir: vence na hora, em lotes, e quando acordar" {
    var l: Lista = .{};
    defer l.deinit(tt.allocator);
    for (0..8) |i| _ = try l.marcar(tt.allocator, 100 + i, 1, 1000);
    _ = try l.marcar(tt.allocator, 200, 1, 50_000);
    var out: [16]Item = undefined;
    // Antes da hora, nada; o laço acorda na hora do primeiro.
    try tt.expectEqual(@as(usize, 0), l.takeDue(999, true, &out));
    try tt.expectEqual(@as(?i64, 1000), l.nextWake(true));
    // Na hora: um lote, e o resto um segundo depois (sem voltas seguidas no meio).
    try tt.expectEqual(@as(usize, lote), l.takeDue(1000, true, &out));
    try tt.expectEqual(@as(Id, 100), out[0].message);
    try tt.expectEqual(@as(?i64, 1000 + intervalo_lote_ms), l.nextWake(true));
    try tt.expectEqual(@as(usize, 0), l.takeDue(1500, true, &out));
    try tt.expectEqual(@as(usize, 3), l.takeDue(2000, true, &out));
    // O que sobrou é o de daqui a pouco: acorda para ele, não antes.
    try tt.expectEqual(@as(?i64, 50_000), l.nextWake(true));
    try tt.expectEqual(@as(usize, 0), l.takeDue(2001, true, &out));
    try tt.expectEqual(@as(usize, 1), l.takeDue(60_000, true, &out));
    try tt.expectEqual(@as(?i64, null), l.nextWake(true));
}

test "autodestruir: o que venceu com o app fechado apaga ao conectar, não antes" {
    var l: Lista = .{};
    defer l.deinit(tt.allocator);
    // O arquivo de ontem: duas vencidas enquanto o app estava fechado, uma para amanhã.
    try l.read(tt.allocator,
        \\{"version":1,"items":[
        \\{"message":"900","channel":"7","due_ms":1000},
        \\{"message":"901","channel":"7","due_ms":2000},
        \\{"message":"902","channel":"8","due_ms":99000000}
        \\]}
    );
    const now: i64 = 50_000_000;
    var out: [8]Item = undefined;
    // Abrindo, ainda sem conexão: nada sai e o laço não fica dando voltas por elas.
    try tt.expectEqual(@as(usize, 0), l.takeDue(now, false, &out));
    try tt.expectEqual(@as(?i64, null), l.nextWake(false));
    try tt.expectEqual(@as(usize, 3), l.items.items.len);
    // Conectou: o prazo já passou, então é já.
    try tt.expect(l.nextWake(true).? <= now);
    try tt.expectEqual(@as(usize, 2), l.takeDue(now, true, &out));
    try tt.expectEqual(@as(Id, 900), out[0].message);
    try tt.expectEqual(@as(Id, 7), out[0].channel);
    try tt.expectEqual(@as(Id, 901), out[1].message);
    try tt.expectEqual(@as(?i64, 99_000_000), l.nextWake(true));
}

test "autodestruir: gravar e ler de volta" {
    var l: Lista = .{};
    defer l.deinit(tt.allocator);
    _ = try l.marcar(tt.allocator, 1234567890123456789, 42, 1_700_000_000_000);
    _ = try l.marcar(tt.allocator, 5, 6, 7);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(tt.allocator);
    try l.write(tt.allocator, &out);
    var back: Lista = .{};
    defer back.deinit(tt.allocator);
    try back.read(tt.allocator, out.items);
    try tt.expectEqual(@as(usize, 2), back.items.items.len);
    try tt.expectEqual(@as(Id, 5), back.items.items[0].message);
    try tt.expectEqual(@as(i64, 7), back.items.items[0].due_ms);
    try tt.expectEqual(@as(Id, 1234567890123456789), back.items.items[1].message);
    try tt.expectEqual(@as(Id, 42), back.items.items[1].channel);
    try tt.expectEqual(@as(i64, 1_700_000_000_000), back.items.items[1].due_ms);
    // Estragado: erro, e a lista fica como estava.
    if (back.read(tt.allocator, "{\"items\":[{")) |_| return error.TestUnexpectedResult else |_| {}
    if (back.read(tt.allocator, "[1,2]")) |_| return error.TestUnexpectedResult else |_| {}
    try tt.expectEqual(@as(usize, 2), back.items.items.len);
    // Entradas sem o essencial são puladas.
    try back.read(tt.allocator, "{\"items\":[{\"message\":\"1\"},{\"message\":\"2\",\"channel\":\"3\",\"due_ms\":4}]}");
    try tt.expectEqual(@as(usize, 1), back.items.items.len);
}

test "autodestruir: prazos escritos, a lista das configurações e o tempo escolhido" {
    try tt.expectEqual(@as(?i64, 5 * 60_000), lerDuracao("5m"));
    try tt.expectEqual(@as(?i64, 5 * 60_000), lerDuracao(" 5 min "));
    try tt.expectEqual(@as(?i64, 90 * 60_000), lerDuracao("90"));
    try tt.expectEqual(@as(?i64, 8 * 3_600_000), lerDuracao("8H"));
    try tt.expectEqual(@as(?i64, 7 * 86_400_000), lerDuracao("7 dias"));
    try tt.expectEqual(@as(?i64, 2 * 86_400_000), lerDuracao("2days"));
    // Fora de 1 min…365 dias, sem número ou com unidade que não existe: não.
    try tt.expect(lerDuracao("0m") == null);
    try tt.expect(lerDuracao("366d") == null);
    try tt.expect(lerDuracao("h") == null);
    try tt.expect(lerDuracao("5 semanas") == null);
    try tt.expect(lerDuracao("") == null);
    var out: [max_presets]i64 = undefined;
    // Em ordem, sem repetir, os ruins de fora.
    var n = lerPresets("1h, 5m 1h xx 2d 30", &out);
    try tt.expectEqualSlices(i64, &.{ 5 * 60_000, 30 * 60_000, 3_600_000, 2 * 86_400_000 }, out[0..n]);
    // Com espaço entre o número e a unidade.
    n = lerPresets("8 h, 10 min 3 dias", &out);
    try tt.expectEqualSlices(i64, &.{ 10 * 60_000, 8 * 3_600_000, 3 * 86_400_000 }, out[0..n]);
    // Vazia ou só com ruins: os de sempre.
    n = lerPresets("", &out);
    try tt.expectEqual(presets.len, n);
    try tt.expectEqual(presets[4].ms, out[4]);
    n = lerPresets("abc", &out);
    try tt.expectEqual(presets.len, n);
    // No máximo seis.
    n = lerPresets("1m 2m 3m 4m 5m 6m 7m 8m", &out);
    try tt.expectEqual(@as(usize, max_presets), n);
    var b: [16]u8 = undefined;
    try tt.expectEqualStrings("7d", textoDuracao(&b, 7 * 86_400_000));
    try tt.expectEqualStrings("36h", textoDuracao(&b, 36 * 3_600_000));
    try tt.expectEqualStrings("90m", textoDuracao(&b, 90 * 60_000));
    try tt.expectEqual(Restante{ .n = 90, .unidade = .min }, partes(90 * 60_000));
    try tt.expectEqual(Restante{ .n = 2, .unidade = .d }, partes(2 * 86_400_000));
    try tt.expectEqual(@as(?i64, 3 * 3_600_000), duracao(3, .h));
    try tt.expect(duracao(0, .min) == null);
    try tt.expect(duracao(400, .d) == null);
}

test "autodestruir: o sempre neste canal liga, troca, desliga e vai no arquivo" {
    var l: Lista = .{};
    defer l.deinit(tt.allocator);
    try tt.expect(l.padrao(9) == null);
    try tt.expect(try l.setPadrao(tt.allocator, 9, 3_600_000));
    try tt.expect(try l.setPadrao(tt.allocator, 9, 600_000));
    try tt.expectEqual(@as(?i64, 600_000), l.padrao(9));
    try tt.expect(try l.setPadrao(tt.allocator, 4, 86_400_000));
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(tt.allocator);
    try l.write(tt.allocator, &out);
    var back: Lista = .{};
    defer back.deinit(tt.allocator);
    try back.read(tt.allocator, out.items);
    try tt.expectEqual(@as(?i64, 600_000), back.padrao(9));
    try tt.expectEqual(@as(?i64, 86_400_000), back.padrao(4));
    try tt.expect(try back.setPadrao(tt.allocator, 9, 0));
    try tt.expect(back.padrao(9) == null);
    // O arquivo antigo, sem "canais", ainda lê.
    try back.read(tt.allocator, "{\"version\":1,\"items\":[]}");
    try tt.expect(back.padrao(4) == null);
}

test "autodestruir: o envio da caixa espera a confirmação pelo nonce" {
    var l: Lista = .{};
    defer l.deinit(tt.allocator);
    l.esperar(10, 77, 3_600_000);
    l.esperar(10, 78, 300_000);
    try tt.expectEqual(@as(?i64, null), l.confirmado(11, 77));
    try tt.expectEqual(@as(?i64, 3_600_000), l.confirmado(10, 77));
    try tt.expectEqual(@as(?i64, null), l.confirmado(10, 77));
    try tt.expectEqual(@as(?i64, 300_000), l.confirmado(10, 78));
    try tt.expectEqual(@as(?i64, null), l.confirmado(10, 0));
    // Cheia: o mais velho sai.
    for (0..20) |i| l.esperar(1, 1000 + i, 1);
    try tt.expectEqual(@as(?i64, null), l.confirmado(1, 1000));
    try tt.expectEqual(@as(?i64, 1), l.confirmado(1, 1019));
}

test "autodestruir: o tempo que falta e quando ele muda" {
    const r = restante;
    try tt.expectEqual(Restante{ .n = 7, .unidade = .d }, r(7 * 86_400_000));
    try tt.expectEqual(Restante{ .n = 3, .unidade = .d }, r(48 * 3_600_000 + 1));
    try tt.expectEqual(Restante{ .n = 48, .unidade = .h }, r(48 * 3_600_000));
    try tt.expectEqual(Restante{ .n = 24, .unidade = .h }, r(24 * 3_600_000));
    try tt.expectEqual(Restante{ .n = 2, .unidade = .h }, r(3_600_001));
    try tt.expectEqual(Restante{ .n = 60, .unidade = .min }, r(3_600_000));
    try tt.expectEqual(Restante{ .n = 5, .unidade = .min }, r(5 * 60_000));
    try tt.expectEqual(Restante{ .n = 1, .unidade = .min }, r(1000));
    try tt.expectEqual(Restante{ .n = 1, .unidade = .min }, r(-5));
    // A virada: no minuto, na hora ou no dia que o texto mostra.
    try tt.expectEqual(@as(i64, 60_000), proximaVirada(5 * 60_000));
    try tt.expectEqual(@as(i64, 30_000), proximaVirada(4 * 60_000 + 30_000));
    try tt.expectEqual(@as(i64, 1_000), proximaVirada(8 * 3_600_000 + 1_000));
    try tt.expectEqual(@as(i64, 86_400_000), proximaVirada(7 * 86_400_000));
    // Passando a virada, o texto mudou mesmo.
    const left: i64 = 4 * 60_000 + 30_000;
    try tt.expect(!std.meta.eql(r(left), r(left - proximaVirada(left))));
    try tt.expectEqual(@as(i64, 1000), proximaVirada(0));
}
