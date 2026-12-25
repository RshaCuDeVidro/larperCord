//! A cor dos quadros de vídeo: o que vai para a placa de vídeo como o decodificador
//! entregou (YUV 4:2:0 de 8 bits, em três planos ou NV12) e o que continua virando RGBA no
//! processador. Converter um quadro 1080p no processador custa de 1,6 ms (sem reduzir) a
//! 5,5 ms (reduzindo), e ele sobe com 4 bytes por pixel; em YUV é só copiar os planos, com
//! 1,5 byte por pixel, e quem converte e reduz é a placa.
//!
//! Aqui é só a conta (sem SDL nem FFmpeg): a escolha, a matriz e a faixa, e a cópia
//! conferida dos planos. Quem lê o quadro é platform/ffmpeg_cor.zig; quem sobe para a
//! textura, ui/textura_video.zig. Na dúvida, RGBA: vale para todo formato que não é estes.
const std = @import("std");

/// O renderizador em uso aceita os planos (ui/textura_video.zig confere a cada desenho);
/// lido pelas threads que decodificam. Falso até a tela dizer: RGBA, que sempre funciona.
pub var na_placa: std.atomic.Value(bool) = .init(false);

pub const Formato = enum(u8) {
    rgba,
    /// Y, U e V, um depois do outro, sem folga entre as linhas.
    i420,
    /// Y, e depois U e V intercalados.
    nv12,
};

pub const Matriz = enum(u8) { bt601, bt709 };

pub const Cor = struct {
    matriz: Matriz = .bt601,
    /// Faixa cheia (0 a 255); senão, a limitada (Y de 16 a 235).
    cheia: bool = false,

    pub fn eql(a: Cor, b: Cor) bool {
        return a.matriz == b.matriz and a.cheia == b.cheia;
    }
};

/// Uma imagem pronta para subir: `px` tem `bytes(formato, w, h)`.
pub const Imagem = struct { px: []const u8, w: u32, h: u32, formato: Formato = .rgba, cor: Cor = .{} };

/// A matriz pelo AVColorSpace do quadro. Sem dizer (2, ou o 3 reservado), a 601, que é a
/// que o swscale sempre usou aqui. null: outra (BT.2020, FCC…), que fica no RGBA.
pub fn matriz(espaco: i64) ?Matriz {
    return switch (espaco) {
        1 => .bt709,
        2, 3, 5, 6 => .bt601,
        else => null,
    };
}

/// A faixa: os formatos "yuvj" do FFmpeg são sempre a cheia; senão, o AVColorRange
/// (2 = cheia; 0, sem dizer, é a limitada).
pub fn cheia(yuvj: bool, faixa: i64) bool {
    return yuvj or faixa == 2;
}

/// Um quadro decodificado, ainda na memória do FFmpeg.
pub const Planos = struct {
    formato: Formato,
    cor: Cor,
    /// O tamanho de verdade (pode ser ímpar).
    w: u32,
    h: u32,
    data: [3]?[*]const u8,
    passo: [3]c_int,
};

/// Lados fora disto ficam no RGBA (e nenhuma conta daqui passa de 32 bits).
const lado_min = 16;
const lado_max = 4096;

/// O tamanho que sobe para a placa: par (com lado ímpar, a última coluna ou linha fica
/// de fora; a cor é uma para cada dois pixels, e nem todo renderizador aceita ímpar).
pub fn par(w: u32, h: u32) [2]u32 {
    return .{ w & ~@as(u32, 1), h & ~@as(u32, 1) };
}

/// Vale subir os planos de um vídeo `w`×`h` para uma saída `out_w`×`out_h`? Só se não
/// gastar mais memória que o RGBA já reduzido, o que dá uns 61% do tamanho: até ali a
/// placa reduz igual ou melhor que o swscale; abaixo disso ela pularia pixels (o vídeo
/// serrilha), e reduzir no processador ainda deixa menos bytes para subir.
pub fn direto(w: u32, h: u32, out_w: u32, out_h: u32) bool {
    if (w < lado_min or h < lado_min or w > lado_max or h > lado_max or out_w == 0 or out_h == 0) return false;
    const p = par(w, h);
    return @as(u64, p[0]) * p[1] * 3 / 2 <= @as(u64, out_w) * out_h * 4;
}

/// Bytes de uma imagem. O RGBA leva a folga que o swscale pede (ele escreve um pouco além
/// do fim da linha); os planos são de lados pares.
pub fn bytes(f: Formato, w: u32, h: u32) usize {
    const n = @as(usize, w) * h;
    return if (f == .rgba) n * 4 + 256 else n / 2 * 3;
}

/// Dá para copiar estes planos? O quadro veio de outra pessoa: um plano que falta, uma linha
/// menor que a largura ou de cabeça para baixo (o passo negativo), e ele vai pelo RGBA.
pub fn valido(p: Planos) bool {
    if (p.formato == .rgba or p.w < 2 or p.h < 2 or p.w > lado_max or p.h > lado_max) return false;
    const uv: u32 = if (p.formato == .i420) (p.w + 1) / 2 else (p.w + 1) / 2 * 2;
    const n: usize = if (p.formato == .i420) 3 else 2;
    const largura = [3]u32{ p.w, uv, uv };
    for (p.data[0..n], p.passo[0..n], largura[0..n]) |x, passo, l| if (x == null or passo < l) return false;
    return true;
}

/// Os planos do quadro em `dst`, sem folga entre as linhas, no tamanho `par`. Um quadro que
/// não é `valido` ou um destino de outro tamanho: nada é copiado.
pub fn copia(dst: []u8, p: Planos) bool {
    if (!valido(p)) return false;
    const t = par(p.w, p.h);
    const w: usize = t[0];
    const h: usize = t[1];
    if (dst.len != bytes(p.formato, t[0], t[1])) return false;
    const n: usize = if (p.formato == .i420) 3 else 2;
    const uv = if (p.formato == .i420) w / 2 else w;
    const largura = [3]usize{ w, uv, uv };
    const linhas = [3]usize{ h, h / 2, h / 2 };
    var o: usize = 0;
    for (0..n) |i| {
        const passo: usize = @intCast(p.passo[i]);
        const src = p.data[i].?;
        const l = largura[i];
        if (passo == l) {
            @memcpy(dst[o..][0 .. l * linhas[i]], src[0 .. l * linhas[i]]);
        } else for (0..linhas[i]) |y| @memcpy(dst[o + y * l ..][0..l], src[y * passo ..][0..l]);
        o += l * linhas[i];
    }
    return true;
}

/// Um pixel em RGB (a conta de referência dos testes e do QA).
pub fn rgb(cor: Cor, y: u8, u: u8, v: u8) [3]u8 {
    const kr: f32 = if (cor.matriz == .bt709) 0.2126 else 0.299;
    const kb: f32 = if (cor.matriz == .bt709) 0.0722 else 0.114;
    const kg = 1 - kr - kb;
    const yf = if (cor.cheia) @as(f32, @floatFromInt(y)) else (@as(f32, @floatFromInt(y)) - 16) * 255 / 219;
    const k: f32 = if (cor.cheia) 1 else 255.0 / 224.0;
    const cb = (@as(f32, @floatFromInt(u)) - 128) * k;
    const cr = (@as(f32, @floatFromInt(v)) - 128) * k;
    const r = yf + 2 * (1 - kr) * cr;
    const b = yf + 2 * (1 - kb) * cb;
    const g = (yf - kr * r - kb * b) / kg;
    var out: [3]u8 = undefined;
    for ([3]f32{ r, g, b }, &out) |x, *o| o.* = @intFromFloat(@round(std.math.clamp(x, 0, 255)));
    return out;
}

// --- Testes ----------------------------------------------------------------------

const t_ = std.testing;

test "cor do vídeo: a matriz e a faixa do quadro, e o que fica no RGBA" {
    try t_.expectEqual(Matriz.bt709, matriz(1).?);
    for ([_]i64{ 2, 3, 5, 6 }) |e| try t_.expectEqual(Matriz.bt601, matriz(e).?);
    // RGB, FCC, 240M, YCgCo, BT.2020 e lixo.
    for ([_]i64{ 0, 4, 7, 8, 9, 10, 14, 99, -1 }) |e| try t_.expect(matriz(e) == null);
    try t_.expect(cheia(true, 0) and cheia(true, 1) and cheia(false, 2));
    try t_.expect(!cheia(false, 0) and !cheia(false, 1) and !cheia(false, 77));
}

test "cor do vídeo: sobe direto só até onde a memória não passa da do RGBA" {
    try t_.expect(direto(1920, 1080, 1920, 1080));
    try t_.expect(direto(1920, 1080, 1280, 720));
    try t_.expect(!direto(1920, 1080, 854, 480));
    try t_.expect(!direto(1920, 1080, 480, 270));
    try t_.expect(direto(426, 240, 426, 240));
    // Tamanhos fora do comum e saída vazia.
    try t_.expect(!direto(8, 8, 8, 8) and !direto(0, 0, 0, 0) and !direto(1920, 1080, 0, 0));
    try t_.expect(!direto(8192, 64, 8192, 64) and !direto(std.math.maxInt(u32), 2000, 1920, 1080));
    // Em nenhum caso a imagem fica maior que a de antes.
    var ow: u32 = 100;
    while (ow <= 1920) : (ow += 52) {
        const oh = ow * 9 / 16;
        if (direto(1920, 1080, ow, oh)) try t_.expect(bytes(.i420, 1920, 1080) <= bytes(.rgba, ow, oh));
    }
}

test "cor do vídeo: a cópia respeita o passo e os lados ímpares, sem ler fora" {
    const gpa = t_.allocator;
    // 17×17: Y com 17 colunas, U e V com 9; passos com folga diferente em cada plano.
    const w = 17;
    const h = 17;
    const passo = [3]c_int{ 24, 10, 13 };
    // Do tamanho exato (a última linha sem folga): ler além acusa.
    const y = try gpa.alloc(u8, 24 * (h - 1) + w);
    defer gpa.free(y);
    const u = try gpa.alloc(u8, 10 * 8 + 9);
    defer gpa.free(u);
    const v = try gpa.alloc(u8, 13 * 8 + 9);
    defer gpa.free(v);
    for (y, 0..) |*b, i| b.* = if (i % 24 < w) @intCast((i / 24 * 7 + i % 24) % 200) else 255;
    for (u, 0..) |*b, i| b.* = if (i % 10 < 9) @intCast(100 + i / 10 + i % 10) else 255;
    for (v, 0..) |*b, i| b.* = if (i % 13 < 9) @intCast(150 + i / 13 + i % 13) else 255;
    var p: Planos = .{ .formato = .i420, .cor = .{}, .w = w, .h = h, .data = .{ y.ptr, u.ptr, v.ptr }, .passo = passo };
    try t_.expectEqual([2]u32{ 16, 16 }, par(w, h));
    var dst: [16 * 16 * 3 / 2]u8 = undefined;
    try t_.expect(copia(&dst, p));
    for (0..16) |j| for (0..16) |i| try t_.expectEqual(y[j * 24 + i], dst[j * 16 + i]);
    for (0..8) |j| for (0..8) |i| {
        try t_.expectEqual(u[j * 10 + i], dst[256 + j * 8 + i]);
        try t_.expectEqual(v[j * 13 + i], dst[256 + 64 + j * 8 + i]);
    };
    // NV12: o segundo plano tem os dois juntos (18 bytes por linha num lado de 17).
    const uv = try gpa.alloc(u8, 20 * 8 + 18);
    defer gpa.free(uv);
    for (uv, 0..) |*b, i| b.* = @intCast(i % 251);
    p.formato = .nv12;
    p.data = .{ y.ptr, uv.ptr, null };
    p.passo = .{ 24, 20, 0 };
    try t_.expect(copia(&dst, p));
    for (0..8) |j| for (0..16) |i| try t_.expectEqual(uv[j * 20 + i], dst[256 + j * 16 + i]);
}

test "cor do vídeo: passo curto, negativo, plano faltando ou destino errado não copiam" {
    var y: [64 * 64]u8 = @splat(1);
    var dst: [32 * 32 * 3 / 2]u8 = @splat(9);
    const bom: Planos = .{ .formato = .i420, .cor = .{}, .w = 32, .h = 32, .data = .{ &y, &y, &y }, .passo = .{ 32, 16, 16 } };
    var p = bom;
    p.passo[0] = 31;
    try t_.expect(!copia(&dst, p));
    p = bom;
    p.passo[2] = -16;
    try t_.expect(!copia(&dst, p));
    p = bom;
    p.data[1] = null;
    try t_.expect(!copia(&dst, p));
    p = bom;
    p.formato = .rgba;
    try t_.expect(!copia(&dst, p));
    p = bom;
    p.w = 34;
    try t_.expect(!copia(&dst, p));
    try t_.expect(!copia(dst[0 .. dst.len - 1], bom));
    for (dst) |b| try t_.expectEqual(@as(u8, 9), b);
    try t_.expect(copia(&dst, bom));
    // Com lado ímpar, a cor precisa da metade arredondada para cima.
    p = bom;
    p.w = 31;
    p.passo = .{ 31, 15, 16 };
    try t_.expect(!valido(p));
    p.passo[1] = 16;
    try t_.expect(valido(p));
}

test "cor do vídeo: preto, branco e cinza nas duas faixas, e o vermelho de cada matriz" {
    for ([_]Matriz{ .bt601, .bt709 }) |m| {
        try t_.expectEqual([3]u8{ 0, 0, 0 }, rgb(.{ .matriz = m }, 16, 128, 128));
        try t_.expectEqual([3]u8{ 255, 255, 255 }, rgb(.{ .matriz = m }, 235, 128, 128));
        try t_.expectEqual([3]u8{ 16, 16, 16 }, rgb(.{ .matriz = m, .cheia = true }, 16, 128, 128));
    }
    // O vermelho puro de cada uma (limitada): 81,90,240 na 601 e 63,102,240 na 709.
    const a = rgb(.{ .matriz = .bt601 }, 81, 90, 240);
    const b = rgb(.{ .matriz = .bt709 }, 63, 102, 240);
    for ([_][3]u8{ a, b }) |x| try t_.expect(x[0] >= 253 and x[1] <= 2 and x[2] <= 2);
}
