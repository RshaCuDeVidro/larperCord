//! A imagem com texto da demonstração ("demo:texto"): um bilhete com letras grandes de traço
//! (cada letra é um punhado de segmentos numa grade 4×6, desenhados aqui com borda suave),
//! para ler um pedaço da imagem no visualizador sem rede nenhuma. Só calcula:
//! ui/images.zig pinta no tamanho pedido.
const std = @import("std");

pub const largura: f32 = 960;
pub const altura: f32 = 540;

const linhas = [_][]const u8{ "LARPERCORD 0.8.1", "OCR: READ ONE PART", "HELLO FROM THE DEMO" };
/// Pixels da imagem cheia por unidade da grade, o passo de uma letra e de uma linha (em
/// unidades), a meia espessura do traço e onde o texto começa.
const escala: f32 = 7;
const passo_x: f32 = 6;
const passo_y: f32 = 11;
const meio_traco: f32 = 0.5;
const x0: f32 = 64;
const y0: f32 = 150;

const P = [2]f32;
/// Os traços de cada letra: linhas quebradas pelos pontos (x de 0 a 4, y de 0 a 6, de cima
/// para baixo). Um traço de um ponto só é um ponto (o do "." e o do ":").
fn tracos(ch: u8) []const []const P {
    const o: []const P = &.{ .{ 1, 0 }, .{ 3, 0 }, .{ 4, 1 }, .{ 4, 5 }, .{ 3, 6 }, .{ 1, 6 }, .{ 0, 5 }, .{ 0, 1 }, .{ 1, 0 } };
    const p: []const P = &.{ .{ 0, 6 }, .{ 0, 0 }, .{ 3, 0 }, .{ 4, 1 }, .{ 4, 2 }, .{ 3, 3 }, .{ 0, 3 } };
    return switch (ch) {
        'A' => &.{ &.{ .{ 0, 6 }, .{ 2, 0 }, .{ 4, 6 } }, &.{ .{ 1, 4 }, .{ 3, 4 } } },
        'C' => &.{&.{ .{ 4, 1 }, .{ 3, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 0, 5 }, .{ 1, 6 }, .{ 3, 6 }, .{ 4, 5 } }},
        'D' => &.{&.{ .{ 0, 0 }, .{ 0, 6 }, .{ 3, 6 }, .{ 4, 5 }, .{ 4, 1 }, .{ 3, 0 }, .{ 0, 0 } }},
        'E' => &.{ &.{ .{ 4, 0 }, .{ 0, 0 }, .{ 0, 6 }, .{ 4, 6 } }, &.{ .{ 0, 3 }, .{ 3, 3 } } },
        'F' => &.{ &.{ .{ 4, 0 }, .{ 0, 0 }, .{ 0, 6 } }, &.{ .{ 0, 3 }, .{ 3, 3 } } },
        'H' => &.{ &.{ .{ 0, 0 }, .{ 0, 6 } }, &.{ .{ 4, 0 }, .{ 4, 6 } }, &.{ .{ 0, 3 }, .{ 4, 3 } } },
        'L' => &.{&.{ .{ 0, 0 }, .{ 0, 6 }, .{ 4, 6 } }},
        'M' => &.{&.{ .{ 0, 6 }, .{ 0, 0 }, .{ 2, 3 }, .{ 4, 0 }, .{ 4, 6 } }},
        'N' => &.{&.{ .{ 0, 6 }, .{ 0, 0 }, .{ 4, 6 }, .{ 4, 0 } }},
        'O', '0' => &.{o},
        'P' => &.{p},
        'R' => &.{ p, &.{ .{ 2, 3 }, .{ 4, 6 } } },
        'T' => &.{ &.{ .{ 0, 0 }, .{ 4, 0 } }, &.{ .{ 2, 0 }, .{ 2, 6 } } },
        'U' => &.{&.{ .{ 0, 0 }, .{ 0, 5 }, .{ 1, 6 }, .{ 3, 6 }, .{ 4, 5 }, .{ 4, 0 } }},
        'W' => &.{&.{ .{ 0, 0 }, .{ 1, 6 }, .{ 2, 3 }, .{ 3, 6 }, .{ 4, 0 } }},
        '1' => &.{ &.{ .{ 1, 1 }, .{ 2, 0 }, .{ 2, 6 } }, &.{ .{ 1, 6 }, .{ 3, 6 } } },
        '8' => &.{ &.{ .{ 1, 0 }, .{ 3, 0 }, .{ 4, 1 }, .{ 4, 2 }, .{ 3, 3 }, .{ 1, 3 }, .{ 0, 4 }, .{ 0, 5 }, .{ 1, 6 }, .{ 3, 6 }, .{ 4, 5 }, .{ 4, 4 }, .{ 3, 3 } }, &.{ .{ 1, 3 }, .{ 0, 2 }, .{ 0, 1 }, .{ 1, 0 } } },
        '.' => &.{&.{.{ 2, 6 }}},
        ':' => &.{ &.{.{ 2, 2 }}, &.{.{ 2, 5 }} },
        else => &.{},
    };
}

fn distSegmento(px: f32, py: f32, a: P, b: P) f32 {
    const dx = b[0] - a[0];
    const dy = b[1] - a[1];
    const l2 = dx * dx + dy * dy;
    const k = if (l2 == 0) 0 else std.math.clamp(((px - a[0]) * dx + (py - a[1]) * dy) / l2, 0, 1);
    return std.math.hypot(px - (a[0] + k * dx), py - (a[1] + k * dy));
}

/// Quanto de tinta (0 a 1) no ponto (x, y) da imagem cheia: a distância até o traço mais
/// perto, com a borda suave de um pixel.
fn tinta(x: f32, y: f32) f32 {
    const gx = (x - x0) / escala;
    const gy = (y - y0) / escala;
    if (gx < -1 or gy < -1) return 0;
    const li: usize = @intFromFloat(@max(0, @floor((gy + 2) / passo_y)));
    if (li >= linhas.len) return 0;
    const ly = gy - @as(f32, @floatFromInt(li)) * passo_y;
    if (ly < -1 or ly > 7) return 0;
    const ci: usize = @intFromFloat(@max(0, @floor((gx + 1) / passo_x)));
    const linha = linhas[li];
    if (ci >= linha.len) return 0;
    const lx = gx - @as(f32, @floatFromInt(ci)) * passo_x;
    var dmin: f32 = 99;
    for (tracos(linha[ci])) |t| {
        if (t.len == 1) dmin = @min(dmin, distSegmento(lx, ly, t[0], t[0]));
        for (1..t.len) |i| dmin = @min(dmin, distSegmento(lx, ly, t[i - 1], t[i]));
    }
    return std.math.clamp((meio_traco - dmin) * escala + 0.5, 0, 1);
}

/// A cor (0 a 1) no ponto (x, y) da imagem cheia: papel claro, uma faixa em cima e as letras.
pub fn cor(x: f32, y: f32) [3]f32 {
    if (y < 64) return .{ 0.35, 0.40, 0.95 };
    // As linhas do papel, bem de leve, entre as linhas de texto.
    const pauta = @mod(y - y0 + 2 * escala, passo_y * escala) < 2;
    const papel: [3]f32 = if (pauta) .{ 0.86, 0.87, 0.90 } else .{ 0.96, 0.95, 0.92 };
    const k = tinta(x, y);
    const letra = [3]f32{ 0.13, 0.14, 0.17 };
    var out: [3]f32 = undefined;
    for (0..3) |i| out[i] = papel[i] + (letra[i] - papel[i]) * k;
    return out;
}

test "demo texto: as letras caem onde a linha diz" {
    const t = std.testing;
    // O "L" de LARPERCORD: a haste de cima a baixo e a base, e nada à direita no alto.
    try t.expect(tinta(x0, y0 + 1 * escala) > 0.9);
    try t.expect(tinta(x0, y0 + 5 * escala) > 0.9);
    try t.expect(tinta(x0 + 3 * escala, y0 + 6 * escala) > 0.9);
    try t.expect(tinta(x0 + 3 * escala, y0 + 1 * escala) < 0.1);
    // Fora das linhas, nada.
    try t.expect(tinta(x0 - 3 * escala, y0) == 0);
    try t.expect(tinta(x0, y0 + 3 * passo_y * escala) == 0);
    // A borda é suave: metade da tinta na beira do traço.
    try t.expectApproxEqAbs(@as(f32, 0.5), tinta(x0 + meio_traco * escala, y0 + 3 * escala), 0.05);
}
