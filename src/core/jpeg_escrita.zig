//! Um JPEG baseline (ITU T.81) a partir de pixels RGBA, sem biblioteca nenhuma: a
//! miniatura da nossa transmissão (core/miniatura.zig) vai assim para o Discord, como a do
//! cliente oficial. Cor em YCbCr com o croma pela metade nas duas direções (4:2:0), a DCT
//! de cada bloco de 8×8, as tabelas de quantização do anexo K escaladas pela qualidade
//! (como a libjpeg) e as tabelas de Huffman padrão do anexo K. Sem rede nem SDL
//! (testável: os testes abrem de volta com o stb_image).
const std = @import("std");

/// Ordem em zigue-zague: a posição k da sequência é o coeficiente `zigue[k]` do bloco.
const zigue = [64]u8{
    0,  1,  8,  16, 9,  2,  3,  10, 17, 24, 32, 25, 18, 11, 4,  5,
    12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6,  7,  14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51,
    58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
};

/// As tabelas de quantização do anexo K (na ordem natural do bloco).
const quant_luma = [64]u8{
    16, 11, 10, 16, 24,  40,  51,  61,
    12, 12, 14, 19, 26,  58,  60,  55,
    14, 13, 16, 24, 40,  57,  69,  56,
    14, 17, 22, 29, 51,  87,  80,  62,
    18, 22, 37, 56, 68,  109, 103, 77,
    24, 35, 55, 64, 81,  104, 113, 92,
    49, 64, 78, 87, 103, 121, 120, 101,
    72, 92, 95, 98, 112, 100, 103, 99,
};
const quant_croma = [64]u8{
    17, 18, 24, 47, 99, 99, 99, 99,
    18, 21, 26, 66, 99, 99, 99, 99,
    24, 26, 56, 99, 99, 99, 99, 99,
    47, 66, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
};

/// As tabelas de Huffman padrão do anexo K: quantos códigos de cada tamanho (1 a 16) e
/// os valores, na ordem.
const dc_luma_bits = [16]u8{ 0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0 };
const dc_luma_vals = [_]u8{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11 };
const dc_croma_bits = [16]u8{ 0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0 };
const dc_croma_vals = [_]u8{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11 };
const ac_luma_bits = [16]u8{ 0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 0x7d };
const ac_luma_vals = [_]u8{
    0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07,
    0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xa1, 0x08, 0x23, 0x42, 0xb1, 0xc1, 0x15, 0x52, 0xd1, 0xf0,
    0x24, 0x33, 0x62, 0x72, 0x82, 0x09, 0x0a, 0x16, 0x17, 0x18, 0x19, 0x1a, 0x25, 0x26, 0x27, 0x28,
    0x29, 0x2a, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49,
    0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69,
    0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89,
    0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7,
    0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3, 0xc4, 0xc5,
    0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, 0xe1, 0xe2,
    0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf1, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8,
    0xf9, 0xfa,
};
const ac_croma_bits = [16]u8{ 0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 0x77 };
const ac_croma_vals = [_]u8{
    0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51, 0x07, 0x61, 0x71,
    0x13, 0x22, 0x32, 0x81, 0x08, 0x14, 0x42, 0x91, 0xa1, 0xb1, 0xc1, 0x09, 0x23, 0x33, 0x52, 0xf0,
    0x15, 0x62, 0x72, 0xd1, 0x0a, 0x16, 0x24, 0x34, 0xe1, 0x25, 0xf1, 0x17, 0x18, 0x19, 0x1a, 0x26,
    0x27, 0x28, 0x29, 0x2a, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48,
    0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68,
    0x69, 0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87,
    0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3, 0xa4, 0xa5,
    0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3,
    0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda,
    0xe2, 0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8,
    0xf9, 0xfa,
};

comptime {
    for (.{ .{ dc_luma_bits, dc_luma_vals.len }, .{ dc_croma_bits, dc_croma_vals.len }, .{ ac_luma_bits, ac_luma_vals.len }, .{ ac_croma_bits, ac_croma_vals.len } }) |par| {
        var soma: usize = 0;
        for (par[0]) |b| soma += b;
        if (soma != par[1]) @compileError("tabela de Huffman com contagem errada");
    }
}

/// O código de cada valor de uma tabela de Huffman (anexo C): `codigo` e `tamanho` em bits.
const Huff = struct {
    codigo: [256]u16 = @splat(0),
    tamanho: [256]u8 = @splat(0),

    fn de(comptime bits: [16]u8, comptime vals: []const u8) Huff {
        @setEvalBranchQuota(10_000);
        var h: Huff = .{};
        var cod: u16 = 0;
        var k: usize = 0;
        for (bits, 1..) |n, tam| {
            for (0..n) |_| {
                h.codigo[vals[k]] = cod;
                h.tamanho[vals[k]] = tam;
                cod += 1;
                k += 1;
            }
            cod <<= 1;
        }
        return h;
    }
};

const huff_dc_luma = Huff.de(dc_luma_bits, &dc_luma_vals);
const huff_dc_croma = Huff.de(dc_croma_bits, &dc_croma_vals);
const huff_ac_luma = Huff.de(ac_luma_bits, &ac_luma_vals);
const huff_ac_croma = Huff.de(ac_croma_bits, &ac_croma_vals);

/// cos((2x + 1)uπ/16) com o C(u)/2 da DCT já dentro (C(0) = 1/√2).
const cosenos: [8][8]f32 = blk: {
    @setEvalBranchQuota(10_000);
    var m: [8][8]f32 = undefined;
    for (0..8) |u| for (0..8) |x| {
        const cu: f64 = if (u == 0) 1.0 / @sqrt(2.0) else 1.0;
        m[u][x] = @floatCast(cu / 2.0 * @cos(@as(f64, @floatFromInt((2 * x + 1) * u)) * std.math.pi / 16.0));
    };
    break :blk m;
};

/// A tabela de quantização na qualidade `q` (1 a 100), como a libjpeg escala.
fn escala(base: [64]u8, q: u8) [64]u8 {
    const qq: u32 = std.math.clamp(q, 1, 100);
    const s: u32 = if (qq < 50) 5000 / qq else 200 - qq * 2;
    var out: [64]u8 = undefined;
    for (base, 0..) |b, i| out[i] = @intCast(std.math.clamp((@as(u32, b) * s + 50) / 100, 1, 255));
    return out;
}

/// Os bits que saem, com o 0x00 depois de cada 0xFF (o "byte stuffing").
const Bits = struct {
    out: *std.ArrayList(u8),
    gpa: std.mem.Allocator,
    acc: u32 = 0,
    n: u5 = 0,

    fn poe(b: *Bits, valor: u32, tam: u5) !void {
        var v = valor & ((@as(u32, 1) << tam) - 1);
        var t = tam;
        while (t > 0) {
            const cabe: u5 = @min(t, 8 - @as(u5, b.n));
            const resto: u5 = t - cabe;
            const pedaco = v >> resto;
            b.acc = (b.acc << cabe) | pedaco;
            b.n += cabe;
            v &= (@as(u32, 1) << resto) - 1;
            t = resto;
            if (b.n == 8) {
                const byte: u8 = @intCast(b.acc & 0xFF);
                try b.out.append(b.gpa, byte);
                if (byte == 0xFF) try b.out.append(b.gpa, 0);
                b.acc = 0;
                b.n = 0;
            }
        }
    }

    /// O fim: completa o último byte com uns.
    fn fecha(b: *Bits) !void {
        if (b.n > 0) try b.poe(0x7F, 8 - @as(u5, b.n));
    }
};

/// Quantos bits o valor precisa (a "categoria") e os bits dele (negativo: o complemento).
fn categoria(v: i32) struct { cat: u5, bits: u32 } {
    const a: u32 = @abs(v);
    const cat: u5 = if (a == 0) 0 else @intCast(32 - @clz(a));
    const bits: u32 = if (v >= 0) a else (@as(u32, @bitCast(v)) -% 1) & ((@as(u32, 1) << cat) - 1);
    return .{ .cat = cat, .bits = bits };
}

/// A DCT de um bloco (já com o nível tirado: -128 a 127), quantizada, em zigue-zague.
fn dctQuant(bloco: *const [64]f32, q: *const [64]u8, out: *[64]i32) void {
    var tmp: [64]f32 = undefined;
    // Linhas.
    for (0..8) |y| for (0..8) |u| {
        var s: f32 = 0;
        for (0..8) |x| s += bloco[y * 8 + x] * cosenos[u][x];
        tmp[y * 8 + u] = s;
    };
    // Colunas, a quantização e o zigue-zague.
    var nat: [64]i32 = undefined;
    for (0..8) |u| for (0..8) |v| {
        var s: f32 = 0;
        for (0..8) |y| s += tmp[y * 8 + u] * cosenos[v][y];
        const i = v * 8 + u;
        // Nas categorias das tabelas padrão: até 11 bits na diferença do DC, 10 no AC.
        nat[i] = std.math.clamp(@as(i32, @intFromFloat(@round(s / @as(f32, @floatFromInt(q[i]))))), -1023, 1023);
    };
    for (0..64) |k| out[k] = nat[zigue[k]];
}

fn codificaBloco(b: *Bits, coef: *const [64]i32, dc_antes: *i32, dc: *const Huff, ac: *const Huff) !void {
    const dif = coef[0] - dc_antes.*;
    dc_antes.* = coef[0];
    const c0 = categoria(dif);
    try b.poe(dc.codigo[c0.cat], @intCast(dc.tamanho[c0.cat]));
    if (c0.cat > 0) try b.poe(c0.bits, c0.cat);
    var zeros: u32 = 0;
    for (coef[1..]) |v| {
        if (v == 0) {
            zeros += 1;
            continue;
        }
        while (zeros >= 16) : (zeros -= 16) try b.poe(ac.codigo[0xF0], @intCast(ac.tamanho[0xF0]));
        const cv = categoria(v);
        const sim: u8 = @intCast((zeros << 4) | cv.cat);
        try b.poe(ac.codigo[sim], @intCast(ac.tamanho[sim]));
        try b.poe(cv.bits, cv.cat);
        zeros = 0;
    }
    // O resto do bloco é zero: fim de bloco.
    if (zeros > 0) try b.poe(ac.codigo[0x00], @intCast(ac.tamanho[0x00]));
}

fn marcador(gpa: std.mem.Allocator, out: *std.ArrayList(u8), m: u8, corpo: []const u8) !void {
    try out.appendSlice(gpa, &.{ 0xFF, m });
    var tam: [2]u8 = undefined;
    std.mem.writeInt(u16, &tam, @intCast(corpo.len + 2), .big);
    try out.appendSlice(gpa, &tam);
    try out.appendSlice(gpa, corpo);
}

fn dht(gpa: std.mem.Allocator, out: *std.ArrayList(u8), classe_id: u8, bits: [16]u8, vals: []const u8) !void {
    var corpo: [1 + 16 + 256]u8 = undefined;
    corpo[0] = classe_id;
    @memcpy(corpo[1..17], &bits);
    @memcpy(corpo[17..][0..vals.len], vals);
    try marcador(gpa, out, 0xC4, corpo[0 .. 17 + vals.len]);
}

/// O pixel (x, y) com a borda repetida fora da imagem, em YCbCr.
fn ycc(rgba: []const u8, w: u32, h: u32, passo: usize, x: usize, y: usize) [3]f32 {
    const px = rgba[@min(y, h - 1) * passo + @min(x, w - 1) * 4 ..][0..3];
    const r: f32 = @floatFromInt(px[0]);
    const g: f32 = @floatFromInt(px[1]);
    const b: f32 = @floatFromInt(px[2]);
    return .{
        0.299 * r + 0.587 * g + 0.114 * b,
        -0.168736 * r - 0.331264 * g + 0.5 * b + 128,
        0.5 * r - 0.418688 * g - 0.081312 * b + 128,
    };
}

/// O JPEG de `rgba` (`w`×`h`, `passo` bytes por linha; o alfa fica de fora) na qualidade
/// `qualidade` (1 a 100). Alocado com `gpa`.
pub fn codificar(gpa: std.mem.Allocator, rgba: []const u8, w: u32, h: u32, passo: usize, qualidade: u8) ![]u8 {
    if (w == 0 or h == 0 or w > 65535 or h > 65535 or passo < @as(usize, w) * 4) return error.Tamanho;
    if (rgba.len < passo * (h - 1) + @as(usize, w) * 4) return error.Tamanho;
    const ql = escala(quant_luma, qualidade);
    const qc = escala(quant_croma, qualidade);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, &.{ 0xFF, 0xD8 });
    // JFIF 1.01, sem densidade (proporção 1:1), sem miniatura.
    try marcador(gpa, &out, 0xE0, &.{ 'J', 'F', 'I', 'F', 0, 1, 1, 0, 0, 1, 0, 1, 0, 0 });
    // As duas tabelas de quantização, em zigue-zague.
    var dqt: [2 * 65]u8 = undefined;
    dqt[0] = 0;
    dqt[65] = 1;
    for (0..64) |k| {
        dqt[1 + k] = ql[zigue[k]];
        dqt[66 + k] = qc[zigue[k]];
    }
    try marcador(gpa, &out, 0xDB, &dqt);
    // O quadro: 8 bits, o tamanho e os três componentes (Y 2×2 com a tabela 0; Cb e Cr 1×1
    // com a 1).
    var sof: [15]u8 = .{ 8, 0, 0, 0, 0, 3, 1, 0x22, 0, 2, 0x11, 1, 3, 0x11, 1 };
    std.mem.writeInt(u16, sof[1..3], @intCast(h), .big);
    std.mem.writeInt(u16, sof[3..5], @intCast(w), .big);
    try marcador(gpa, &out, 0xC0, &sof);
    try dht(gpa, &out, 0x00, dc_luma_bits, &dc_luma_vals);
    try dht(gpa, &out, 0x10, ac_luma_bits, &ac_luma_vals);
    try dht(gpa, &out, 0x01, dc_croma_bits, &dc_croma_vals);
    try dht(gpa, &out, 0x11, ac_croma_bits, &ac_croma_vals);
    try marcador(gpa, &out, 0xDA, &.{ 3, 1, 0x00, 2, 0x11, 3, 0x11, 0, 63, 0 });

    var bits: Bits = .{ .out = &out, .gpa = gpa };
    var dc_y: i32 = 0;
    var dc_cb: i32 = 0;
    var dc_cr: i32 = 0;
    var by: [4][64]f32 = undefined;
    var bcb: [64]f32 = undefined;
    var bcr: [64]f32 = undefined;
    var coef: [64]i32 = undefined;
    const mcus_x = (w + 15) / 16;
    const mcus_y = (h + 15) / 16;
    for (0..mcus_y) |my| for (0..mcus_x) |mx| {
        const x0 = mx * 16;
        const y0 = my * 16;
        @memset(&bcb, 0);
        @memset(&bcr, 0);
        for (0..16) |dy| for (0..16) |dx| {
            const p = ycc(rgba, w, h, passo, x0 + dx, y0 + dy);
            const qi = (dy / 8) * 2 + dx / 8;
            by[qi][(dy % 8) * 8 + dx % 8] = p[0] - 128;
            // O croma: a média de cada 2×2.
            const ci = (dy / 2) * 8 + dx / 2;
            bcb[ci] += (p[1] - 128) / 4;
            bcr[ci] += (p[2] - 128) / 4;
        };
        for (&by) |*bl| {
            dctQuant(bl, &ql, &coef);
            try codificaBloco(&bits, &coef, &dc_y, &huff_dc_luma, &huff_ac_luma);
        }
        dctQuant(&bcb, &qc, &coef);
        try codificaBloco(&bits, &coef, &dc_cb, &huff_dc_croma, &huff_ac_croma);
        dctQuant(&bcr, &qc, &coef);
        try codificaBloco(&bits, &coef, &dc_cr, &huff_dc_croma, &huff_ac_croma);
    };
    try bits.fecha();
    try out.appendSlice(gpa, &.{ 0xFF, 0xD9 });
    return out.toOwnedSlice(gpa);
}

// --- Testes ------------------------------------------------------------------------

const stb = struct {
    extern fn stbi_load_from_memory(buffer: [*]const u8, len: c_int, x: *c_int, y: *c_int, comp: *c_int, req_comp: c_int) ?[*]u8;
    extern fn stbi_image_free(p: ?*anyopaque) void;
};

/// A diferença média por canal entre o original e o que voltou do JPEG.
fn diferencaMedia(a: []const u8, b: []const u8, n: usize) f64 {
    var soma: u64 = 0;
    for (0..n) |i| for (0..3) |ch| {
        const x: i32 = a[i * 4 + ch];
        const y: i32 = b[i * 4 + ch];
        soma += @abs(x - y);
    };
    return @as(f64, @floatFromInt(soma)) / @as(f64, @floatFromInt(n * 3));
}

test "JPEG: o stb_image abre de volta, perto do original, em tamanho que não é múltiplo de 16" {
    const gpa = std.testing.allocator;
    const w: u32 = 100;
    const h: u32 = 37;
    const px = try gpa.alloc(u8, w * h * 4);
    defer gpa.free(px);
    // Um degradê em cada canal e uma faixa branca: borda dura e área lisa.
    for (0..h) |y| for (0..w) |x| {
        const o = px[(y * w + x) * 4 ..][0..4];
        o.* = .{ @intCast(x * 255 / w), @intCast(y * 255 / h), @intCast((x + y) * 255 / (w + h)), 255 };
        if (x >= 40 and x < 50) o.* = .{ 255, 255, 255, 255 };
    };
    for ([_]u8{ 92, 50 }) |q| {
        const jpg = try codificar(gpa, px, w, h, w * 4, q);
        defer gpa.free(jpg);
        try std.testing.expectEqualSlices(u8, &.{ 0xFF, 0xD8 }, jpg[0..2]);
        try std.testing.expectEqualSlices(u8, &.{ 0xFF, 0xD9 }, jpg[jpg.len - 2 ..]);
        var iw: c_int = 0;
        var ih: c_int = 0;
        var comp: c_int = 0;
        const back = stb.stbi_load_from_memory(jpg.ptr, @intCast(jpg.len), &iw, &ih, &comp, 4) orelse return error.NaoAbriu;
        defer stb.stbi_image_free(back);
        try std.testing.expectEqual(@as(c_int, w), iw);
        try std.testing.expectEqual(@as(c_int, h), ih);
        const d = diferencaMedia(px, back[0 .. w * h * 4], w * h);
        // Na 92 quase igual; na 50 ainda perto (uma tabela errada dá dezenas).
        try std.testing.expect(d < (if (q == 92) @as(f64, 3) else 6));
    }
}

test "JPEG: categoria, os bits de um negativo e o 0xFF seguido de 0x00" {
    try std.testing.expectEqual(@as(u5, 0), categoria(0).cat);
    try std.testing.expectEqual(@as(u5, 1), categoria(-1).cat);
    try std.testing.expectEqual(@as(u32, 0), categoria(-1).bits);
    try std.testing.expectEqual(@as(u5, 3), categoria(5).cat);
    try std.testing.expectEqual(@as(u32, 5), categoria(5).bits);
    // -5: categoria 3, bits 010 (o complemento de 101).
    try std.testing.expectEqual(@as(u5, 3), categoria(-5).cat);
    try std.testing.expectEqual(@as(u32, 2), categoria(-5).bits);
    const gpa = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var b: Bits = .{ .out = &out, .gpa = gpa };
    try b.poe(0xFF, 8);
    try b.poe(0b101, 3);
    try b.fecha();
    try std.testing.expectEqualSlices(u8, &.{ 0xFF, 0x00, 0b1011_1111 }, out.items);
    // A qualidade escala a tabela como a libjpeg: 50 é a do anexo, 100 é tudo 1.
    try std.testing.expectEqual(@as(u8, 16), escala(quant_luma, 50)[0]);
    try std.testing.expectEqual(@as(u8, 1), escala(quant_luma, 100)[0]);
    try std.testing.expectEqual(@as(u8, 32), escala(quant_luma, 25)[0]);
}
