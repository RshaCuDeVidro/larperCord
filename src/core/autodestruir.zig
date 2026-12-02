//! Mensagens que se apagam sozinhas: "Apagar depois de…" no menu da nossa mensagem e a
//! opção da caixa para a próxima (5 min, 1 h, 8 h, 24 h ou 7 dias). A lista fica só
//! neste computador, num JSON por conta (quem lê e grava o arquivo é ui/autodestruir.zig);
//! o Discord não sabe de nada até a hora: aí sai o DELETE de sempre.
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

pub const Item = struct {
    message: Id,
    channel: Id,
    /// Quando apagar (ms, UTC).
    due_ms: i64,
};

/// O que a interface pede (app_autodestruir.zig faz).
pub const Action = union(enum) {
    /// "Apagar depois de…" numa mensagem nossa: `preset` é o índice (1…).
    marcar: struct { message: Id, preset: u8 },
    cancelar: Id,
};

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

    pub fn deinit(l: *Lista, gpa: std.mem.Allocator) void {
        l.items.deinit(gpa);
    }

    pub fn clear(l: *Lista) void {
        l.items.clearRetainingCapacity();
        l.lote_ate = 0;
        l.n_aguardando = 0;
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

    /// `{"version":1,"items":[{"message":"…","channel":"…","due_ms":…}]}`.
    pub fn write(l: *const Lista, gpa: std.mem.Allocator, out: *std.ArrayList(u8)) !void {
        try out.appendSlice(gpa, "{\"version\":1,\"items\":[");
        for (l.items.items, 0..) |it, i| {
            if (i > 0) try out.append(gpa, ',');
            try out.print(gpa, "\n{{\"message\":\"{d}\",\"channel\":\"{d}\",\"due_ms\":{d}}}", .{ it.message, it.channel, it.due_ms });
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
        l.lote_ate = 0;
        for (j.array(j.get(root, "items"))) |v| {
            if (l.items.items.len >= max_items) break;
            const msg = j.id(j.get(v, "message")) orelse continue;
            const ch = j.id(j.get(v, "channel")) orelse continue;
            const due = j.int(j.get(v, "due_ms")) orelse continue;
            _ = try l.marcar(gpa, msg, ch, due);
        }
    }
};

// --- O tempo que falta, como a mensagem mostra ------------------------------------------

pub const Unidade = enum { min, h, d };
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
