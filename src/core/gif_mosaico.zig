//! O mosaico do seletor de GIFs (sem dependências: testado no `zig build test`), como no
//! app oficial: colunas da mesma largura, a altura de cada GIF pela proporção dele (o
//! tamanho que a busca e os favoritos trazem) e cada um entrando na coluna mais baixa.
//! ui/gif_picker.zig monta uma vez a cada mudança da lista, da largura ou do zoom, e
//! desenha só o que está na tela.
//!
//! Como cada GIF entra na coluna mais baixa, o topo de cada um nunca é menor que o do
//! anterior: os que aparecem numa faixa da rolagem são um intervalo da lista, achado por
//! busca binária (`visible`), por maior que ela seja.
const std = @import("std");

/// Posição e tamanho de um GIF, em pontos, a partir do canto de cima do mosaico.
pub const Tile = struct { x: f32, y: f32, w: f32, h: f32 };

/// Sem o tamanho original: quadrado.
pub const fallback_ratio: f32 = 1;
/// Altura/largura entre estes limites: um GIF muito largo ou muito alto não vira uma tira.
pub const min_ratio: f32 = 0.4;
pub const max_ratio: f32 = 2;
/// Colunas que o zoom do seletor escolhe (a vista pequena) e o máximo na vista grande.
pub const min_cols: u8 = 2;
pub const max_cols: u8 = 6;
pub const max_cols_big: u8 = 16;

/// A altura de um GIF `w`×`h` numa coluna de largura `col_w`.
pub fn tileHeight(w: u16, h: u16, col_w: f32) f32 {
    const ratio: f32 = if (w == 0 or h == 0)
        fallback_ratio
    else
        std.math.clamp(@as(f32, @floatFromInt(h)) / @as(f32, @floatFromInt(w)), min_ratio, max_ratio);
    return @max(1, @round(col_w * ratio));
}

/// As colunas da vista pequena, do zoom guardado (fora da faixa volta para ela).
pub fn zoomCols(saved: u8) u8 {
    return std.math.clamp(saved, min_cols, max_cols);
}

/// Um passo do zoom a partir do guardado: `delta` > 0 é mais colunas (GIFs menores), sempre
/// dentro da faixa.
pub fn zoomStep(saved: u8, delta: i8) u8 {
    const next = std.math.clamp(@as(i16, zoomCols(saved)) + delta, min_cols, max_cols);
    return @intCast(next);
}

/// Colunas numa largura `width` com GIFs do mesmo tamanho dos da vista pequena (`cols`
/// colunas em `small_w`): a vista grande mostra mais, sem aumentar cada um.
pub fn colsFor(width: f32, small_w: f32, cols: u8, gap: f32) u8 {
    const n: f32 = @floatFromInt(zoomCols(cols));
    const cell = (small_w - gap * (n - 1)) / n;
    if (!(cell > 0) or !(width > 0)) return zoomCols(cols);
    const fit = @floor((width + gap) / (cell + gap));
    return @intFromFloat(std.math.clamp(fit, n, @as(f32, max_cols_big)));
}

pub const Range = struct { start: usize, end: usize };

pub const Layout = struct {
    tiles: std.ArrayList(Tile) = .empty,
    /// Altura do conteúdo (a coluna mais alta, sem o espaço depois do último).
    height: f32 = 0,
    /// O GIF mais alto (para achar o primeiro que pode aparecer).
    tallest: f32 = 0,
    cols: u8 = 0,
    col_w: f32 = 0,

    pub fn deinit(l: *Layout, gpa: std.mem.Allocator) void {
        l.tiles.deinit(gpa);
        l.* = .{};
    }

    /// Monta o mosaico de `items` (cada um com `width` e `height`, na ordem da lista) em
    /// `cols` colunas numa largura `width`, com `gap` entre colunas e entre GIFs.
    pub fn build(l: *Layout, gpa: std.mem.Allocator, items: anytype, cols_in: u8, width: f32, gap: f32) !void {
        const cols: u8 = @max(1, @min(cols_in, max_cols_big));
        const n: f32 = @floatFromInt(cols);
        const col_w = @max(1, (width - gap * (n - 1)) / n);
        l.tiles.clearRetainingCapacity();
        try l.tiles.ensureTotalCapacity(gpa, items.len);
        var heights: [max_cols_big]f32 = @splat(0);
        l.tallest = 0;
        for (items) |it| {
            var col: usize = 0;
            for (1..cols) |ci| if (heights[ci] < heights[col]) {
                col = ci;
            };
            const h = tileHeight(it.width, it.height, col_w);
            l.tiles.appendAssumeCapacity(.{ .x = @as(f32, @floatFromInt(col)) * (col_w + gap), .y = heights[col], .w = col_w, .h = h });
            heights[col] += h + gap;
            l.tallest = @max(l.tallest, h);
        }
        var top: f32 = 0;
        for (heights[0..cols]) |hc| top = @max(top, hc);
        l.height = if (items.len == 0) 0 else top - gap;
        l.cols = cols;
        l.col_w = col_w;
    }

    /// Os GIFs que podem ter alguma parte entre `top` e `bottom` (na altura do mosaico):
    /// fora do intervalo nenhum aparece; dentro, quem desenha ainda confere cada um.
    pub fn visible(l: *const Layout, top: f32, bottom: f32) Range {
        const t = l.tiles.items;
        return .{ .start = firstAbove(t, top - l.tallest), .end = firstAbove(t, bottom - 0.001) };
    }

    /// O primeiro GIF com o topo depois de `y` (os topos nunca diminuem).
    fn firstAbove(t: []const Tile, y: f32) usize {
        var lo: usize = 0;
        var hi: usize = t.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (t[mid].y > y) hi = mid else lo = mid + 1;
        }
        return lo;
    }
};

// --- Testes -----------------------------------------------------------------------

const Size = struct { width: u16, height: u16 };

test "mosaico: altura pela proporção, cada GIF na coluna mais baixa" {
    const gpa = std.testing.allocator;
    var l: Layout = .{};
    defer l.deinit(gpa);
    // Duas colunas de 100 com 10 entre elas (210 de largura).
    const items = [_]Size{
        .{ .width = 200, .height = 100 }, // 50, coluna 0
        .{ .width = 100, .height = 100 }, // 100, coluna 1
        .{ .width = 100, .height = 150 }, // 150, coluna 0 (a mais baixa: 60)
        .{ .width = 0, .height = 0 }, // sem tamanho: quadrado, coluna 1 (110)
        .{ .width = 1000, .height = 10 }, // largo demais: 0,4 = 40, coluna 1 (220 < 220? empate: a da esquerda)
    };
    try l.build(gpa, &items, 2, 210, 10);
    try std.testing.expectEqual(5, l.tiles.items.len);
    try std.testing.expectEqual(100, l.col_w);
    const want = [_]Tile{
        .{ .x = 0, .y = 0, .w = 100, .h = 50 },
        .{ .x = 110, .y = 0, .w = 100, .h = 100 },
        .{ .x = 0, .y = 60, .w = 100, .h = 150 },
        .{ .x = 110, .y = 110, .w = 100, .h = 100 },
        .{ .x = 0, .y = 220, .w = 100, .h = 40 },
    };
    for (want, l.tiles.items) |w, got| try std.testing.expectEqual(w, got);
    // A coluna da direita acaba em 210, a da esquerda em 260.
    try std.testing.expectEqual(260, l.height);
    try std.testing.expectEqual(150, l.tallest);
    // Alto demais: no máximo o dobro da largura.
    try std.testing.expectEqual(200, tileHeight(10, 1000, 100));
    // Lista vazia: nada, altura zero.
    try l.build(gpa, &[_]Size{}, 3, 300, 6);
    try std.testing.expectEqual(0, l.tiles.items.len);
    try std.testing.expectEqual(0, l.height);
}

test "mosaico: o topo de cada GIF nunca é menor que o do anterior" {
    const gpa = std.testing.allocator;
    var l: Layout = .{};
    defer l.deinit(gpa);
    var prng = std.Random.DefaultPrng.init(7);
    const r = prng.random();
    var items: [500]Size = undefined;
    for (&items) |*it| it.* = .{ .width = r.intRangeAtMost(u16, 0, 800), .height = r.intRangeAtMost(u16, 0, 800) };
    for ([_]u8{ 2, 3, 5, 6, 11 }) |cols| {
        try l.build(gpa, &items, cols, 1000, 6);
        for (1..l.tiles.items.len) |i| try std.testing.expect(l.tiles.items[i].y >= l.tiles.items[i - 1].y);
        // E nenhum sai da largura nem se sobrepõe a outro da mesma coluna.
        for (l.tiles.items) |t| try std.testing.expect(t.x + t.w <= 1000.01);
    }
}

test "mosaico: só os GIFs da faixa da rolagem, sem perder nenhum" {
    const gpa = std.testing.allocator;
    var l: Layout = .{};
    defer l.deinit(gpa);
    var prng = std.Random.DefaultPrng.init(42);
    const r = prng.random();
    var items: [300]Size = undefined;
    for (&items) |*it| it.* = .{ .width = r.intRangeAtMost(u16, 100, 500), .height = r.intRangeAtMost(u16, 100, 500) };
    try l.build(gpa, &items, 3, 400, 6);
    var top: f32 = 0;
    while (top < l.height) : (top += 97) {
        const bottom = top + 380;
        const v = l.visible(top, bottom);
        for (l.tiles.items, 0..) |t, i| {
            const shows = t.y < bottom and t.y + t.h > top;
            // Quem aparece está no intervalo; o intervalo é pequeno (não a lista toda).
            if (shows) try std.testing.expect(i >= v.start and i < v.end);
        }
        try std.testing.expect(v.end - v.start < 40);
    }
    // Depois do fim: os candidatos que sobram (os mais altos do fim) não aparecem.
    const past = l.height + 10;
    const none = l.visible(past, past + 400);
    for (l.tiles.items[none.start..none.end]) |t| try std.testing.expect(t.y + t.h <= past);
    const first = l.visible(0, 1);
    try std.testing.expectEqual(0, first.start);
}

test "mosaico: zoom de 2 a 6 colunas, e a vista grande com mais colunas do mesmo tamanho" {
    try std.testing.expectEqual(2, zoomCols(0));
    try std.testing.expectEqual(4, zoomCols(4));
    try std.testing.expectEqual(6, zoomCols(200));
    // Os botões e a roda andam de um em um, sem sair da faixa.
    try std.testing.expectEqual(3, zoomStep(2, 1));
    try std.testing.expectEqual(2, zoomStep(2, -1));
    try std.testing.expectEqual(6, zoomStep(6, 1));
    try std.testing.expectEqual(5, zoomStep(6, -1));
    try std.testing.expectEqual(6, zoomStep(250, 1));
    // Vista pequena de 400 com 2 colunas (197 cada): numa de 1200 cabem 5 (de 235).
    try std.testing.expectEqual(5, colsFor(1200, 400, 2, 6));
    // Com 4 na pequena (95 cada), 11 na mesma largura.
    try std.testing.expectEqual(11, colsFor(1200, 400, 4, 6));
    // Nunca menos que na pequena, nem mais que o teto.
    try std.testing.expectEqual(3, colsFor(300, 400, 3, 6));
    try std.testing.expectEqual(max_cols_big, colsFor(5000, 400, 6, 6));
    try std.testing.expectEqual(2, colsFor(0, 400, 2, 6));
}
