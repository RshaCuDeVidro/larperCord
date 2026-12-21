//! As contas do editor de imagens da bandeja (ui/editor_imagem.zig), em RGBA de 8 bits:
//! endireitar a foto pela orientação do Exif, girar e espelhar, esconder um pedaço com
//! blocos grandes, um desfoque forte ou uma tarja preta, e recortar. Nada aqui desenha
//! nem lê arquivo (as anotações por cima ficam em core/anotacao.zig).
//!
//! Esconder vale de verdade: os pixels de baixo somem do arquivo que sai. Por isso não
//! há desfoque leve (um texto desfocado de leve dá para ler de volta): o desfoque tem o
//! raio pelo tamanho do pedaço, nunca menor que a altura de uma linha de texto nele, e
//! ganha um ruído por pixel. Os blocos são grandes, com o tamanho pelo pedaço e pela
//! imagem, e com um ruído sorteado por bloco: os programas que tentam desfazer uma
//! pixelização comparam a média exata de cada bloco com a de cada letra possível, e o
//! ruído tira essa pista.
const std = @import("std");
const metadados = @import("metadados.zig");

/// O editor abre: JPEG, BMP e PNG parado (ele lida com um quadro só; um GIF ou um PNG
/// animado perderia a animação).
pub fn podeEditar(d: []const u8) bool {
    return switch (metadados.formato(d)) {
        .jpeg => true,
        .png => !pngAnimado(d),
        else => d.len > 2 and d[0] == 'B' and d[1] == 'M',
    };
}

/// Um acTL antes da imagem: é um APNG.
fn pngAnimado(d: []const u8) bool {
    var i: usize = 8;
    while (d.len - i >= 12) {
        const n = std.mem.readInt(u32, d[i..][0..4], .big);
        const tipo = d[i + 4 .. i + 8];
        if (std.mem.eql(u8, tipo, "acTL")) return true;
        if (std.mem.eql(u8, tipo, "IDAT") or n > d.len - i - 12) return false;
        i += 12 + n;
    }
    return false;
}

/// Um retângulo em pixels da imagem inteira (já endireitada).
pub const Ret = struct {
    x: u32 = 0,
    y: u32 = 0,
    w: u32 = 0,
    h: u32 = 0,

    /// O mesmo retângulo depois de girar ou espelhar uma imagem `iw`×`ih` (as medidas de
    /// antes do giro): cobre os mesmos pixels, agora no lugar novo.
    pub fn girado(r: Ret, g: Giro, iw: u32, ih: u32) Ret {
        return switch (g) {
            .direita => .{ .x = ih - r.bottom(), .y = r.x, .w = r.h, .h = r.w },
            .esquerda => .{ .x = r.y, .y = iw - r.right(), .w = r.h, .h = r.w },
            .horizontal => .{ .x = iw - r.right(), .y = r.y, .w = r.w, .h = r.h },
            .vertical => .{ .x = r.x, .y = ih - r.bottom(), .w = r.w, .h = r.h },
        };
    }

    pub fn right(r: Ret) u32 {
        return r.x + r.w;
    }
    pub fn bottom(r: Ret) u32 {
        return r.y + r.h;
    }
    pub fn eql(a: Ret, b: Ret) bool {
        return a.x == b.x and a.y == b.y and a.w == b.w and a.h == b.h;
    }
    /// A parte de `r` dentro de `o` (largura 0 quando não se tocam).
    pub fn dentro(r: Ret, o: Ret) Ret {
        const x0 = @max(r.x, o.x);
        const y0 = @max(r.y, o.y);
        const x1 = @min(r.right(), o.right());
        const y1 = @min(r.bottom(), o.bottom());
        if (x1 <= x0 or y1 <= y0) return .{ .x = x0, .y = y0 };
        return .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
    }
};

pub const Modo = enum { blocos, tarja, desfoque };

/// Um pedaço escondido. `bloco` (o lado do bloco, ou o raio do desfoque) e `semente`
/// são decididos ao criar: a prévia e o arquivo que sai mostram os mesmos blocos com o
/// mesmo ruído.
pub const Area = struct {
    r: Ret,
    modo: Modo,
    bloco: u32 = 0,
    semente: u64 = 0,
};

/// O raio do desfoque de um pedaço `aw`×`ah` numa imagem `iw`×`ih`: um terço do lado
/// menor (a altura de uma linha de texto marcada inteira), um dezesseis avos do maior,
/// 1/120 da imagem, nunca menos que 4 pixels nem mais que `max_raio`. Uma linha de texto
/// vira uma mancha sem letra nenhuma; um rosto, um borrão da cor da pele.
pub fn raioDesfoque(aw: u32, ah: u32, iw: u32, ih: u32) u32 {
    return @min(@max(@max(@min(aw, ah) / 3, @max(aw, ah) / 16), @max(@max(iw, ih) / 120, 4)), max_raio);
}

/// O maior raio do desfoque (a memória da janela que desliza fica na pilha).
pub const max_raio: u32 = 1023;

// --- Girar e espelhar ----------------------------------------------------------------

/// Um giro de um quarto de volta para cada lado, ou um espelho.
pub const Giro = enum {
    direita,
    esquerda,
    horizontal,
    vertical,

    /// O giro que desfaz este.
    pub fn inverso(g: Giro) Giro {
        return switch (g) {
            .direita => .esquerda,
            .esquerda => .direita,
            else => g,
        };
    }
};

/// Como a imagem está depois dos giros do editor: espelhada na horizontal (se `espelho`)
/// e então girada `voltas` quartos de volta para a direita. Começa de pé.
pub const Posicao = struct {
    voltas: u2 = 0,
    espelho: bool = false,

    pub fn aplicar(p: Posicao, g: Giro) Posicao {
        return switch (g) {
            .direita => .{ .voltas = p.voltas +% 1, .espelho = p.espelho },
            .esquerda => .{ .voltas = p.voltas -% 1, .espelho = p.espelho },
            // Espelhar depois de girar g vezes = girar -g vezes depois de espelhar.
            .horizontal => .{ .voltas = 0 -% p.voltas, .espelho = !p.espelho },
            // O espelho vertical é o horizontal com meia volta.
            .vertical => .{ .voltas = 2 -% p.voltas, .espelho = !p.espelho },
        };
    }

    pub fn eql(a: Posicao, b: Posicao) bool {
        return a.voltas == b.voltas and a.espelho == b.espelho;
    }

    /// A mesma posição como orientação do Exif (1..8), a que `orientar` entende.
    pub fn exif(p: Posicao) u8 {
        const t = [2][4]u8{ .{ 1, 6, 3, 8 }, .{ 2, 7, 4, 5 } };
        return t[@intFromBool(p.espelho)][p.voltas];
    }
};

/// O lado do bloco de um pedaço `aw`×`ah` numa imagem `iw`×`ih`: um sexto do lado maior
/// do pedaço, nunca menos que 1/80 da imagem nem que 10 pixels. Uma linha de texto vira
/// uma fileira de poucos blocos, cada um mais largo que várias letras; um rosto, uns
/// 6×6 borrões.
pub fn ladoBloco(aw: u32, ah: u32, iw: u32, ih: u32) u32 {
    return @max(@max(aw, ah) / 6, @max(iw, ih) / 80, 10);
}

/// O tamanho depois de endireitar pela orientação `o` (5 a 8 trocam os lados).
pub fn tamanhoOrientado(w: u32, h: u32, o: u8) [2]u32 {
    return if (o >= 5 and o <= 8) .{ h, w } else .{ w, h };
}

/// Copia `src` (`w`×`h`) para `dst` já endireitada pela orientação `o` do Exif (1..8):
/// `dst` tem o tamanho de `tamanhoOrientado`.
pub fn orientar(src: []const u8, w: u32, h: u32, o: u8, dst: []u8) void {
    const ow, const oh = tamanhoOrientado(w, h, o);
    std.debug.assert(dst.len >= @as(usize, ow) * oh * 4 and src.len >= @as(usize, w) * h * 4);
    if (o < 2 or o > 8) {
        const n = @as(usize, w) * h * 4;
        return @memcpy(dst[0..n], src[0..n]);
    }
    for (0..oh) |y| for (0..ow) |x| {
        const s = origem(o, w, h, x, y);
        dst[(y * ow + x) * 4 ..][0..4].* = src[(s[1] * w + s[0]) * 4 ..][0..4].*;
    };
}

/// De onde vem o pixel (x, y) da imagem `w`×`h` vista na orientação `o` do Exif.
fn origem(o: u8, w: usize, h: usize, x: usize, y: usize) [2]usize {
    return switch (o) {
        2 => .{ w - 1 - x, y },
        3 => .{ w - 1 - x, h - 1 - y },
        4 => .{ x, h - 1 - y },
        5 => .{ y, x },
        6 => .{ y, h - 1 - x },
        7 => .{ w - 1 - y, h - 1 - x },
        8 => .{ w - 1 - y, x },
        else => .{ x, y },
    };
}

/// O pedaço `r` da imagem `src` (`w`×`h`) vista na orientação `o`, reduzido para
/// `dw`×`dh` em `dst` (nunca maior que `r`): cada pixel com a média dos que cobre. A
/// lupa do editor: o pedaço da tela, com os pixels de verdade de uma imagem grande.
pub fn amostrar(src: []const u8, w: u32, h: u32, o: u8, r: Ret, dst: []u8, dw: u32, dh: u32) void {
    std.debug.assert(dw > 0 and dh > 0 and dw <= r.w and dh <= r.h and dst.len >= @as(usize, dw) * dh * 4);
    for (0..dh) |y| {
        const y0 = r.y + y * r.h / dh;
        const y1 = @max(y0 + 1, r.y + (y + 1) * r.h / dh);
        for (0..dw) |x| {
            const x0 = r.x + x * r.w / dw;
            const x1 = @max(x0 + 1, r.x + (x + 1) * r.w / dw);
            var soma: [4]u32 = .{ 0, 0, 0, 0 };
            for (y0..y1) |sy| for (x0..x1) |sx| {
                const s = origem(o, w, h, sx, sy);
                const p = src[(s[1] * w + s[0]) * 4 ..][0..4];
                for (0..4) |k| soma[k] += p[k];
            };
            const n: u32 = @intCast((x1 - x0) * (y1 - y0));
            for (0..4) |k| dst[(y * dw + x) * 4 + k] = @intCast((soma[k] + n / 2) / n);
        }
    }
}

/// Esconde `a` em `px` (`bw`×`bh`), que mostra a imagem a partir do ponto (`ox`, `oy`)
/// numa escala `kx`, `ky` (1 no arquivo que sai, que é o recorte; menos na prévia, que é
/// a imagem inteira reduzida).
pub fn esconder(px: []u8, bw: u32, bh: u32, a: Area, ox: u32, oy: u32, kx: f32, ky: f32) void {
    if (a.r.w == 0 or a.r.h == 0) return;
    const Pos = struct {
        /// A coluna (ou linha) do buffer onde fica a coordenada `v` da imagem.
        fn de(v: u32, o: u32, k: f32, lim: u32) u32 {
            const f = (@as(f32, @floatFromInt(v)) - @as(f32, @floatFromInt(o))) * k;
            return @intFromFloat(std.math.clamp(@round(f), 0, @as(f32, @floatFromInt(lim))));
        }
    };
    switch (a.modo) {
        .desfoque => {
            const x0 = Pos.de(a.r.x, ox, kx, bw);
            const x1 = Pos.de(a.r.right(), ox, kx, bw);
            const y0 = Pos.de(a.r.y, oy, ky, bh);
            const y1 = Pos.de(a.r.bottom(), oy, ky, bh);
            if (x1 <= x0 or y1 <= y0) return;
            const raio: u32 = @intFromFloat(@max(1, @round(@as(f32, @floatFromInt(a.bloco)) * @max(kx, ky))));
            desfocar(px, bw, x0, y0, x1, y1, raio, a.semente);
        },
        .tarja => {
            const x0 = Pos.de(a.r.x, ox, kx, bw);
            const x1 = Pos.de(a.r.right(), ox, kx, bw);
            const y0 = Pos.de(a.r.y, oy, ky, bh);
            const y1 = Pos.de(a.r.bottom(), oy, ky, bh);
            for (y0..y1) |y| for (x0..x1) |x| {
                px[(y * bw + x) * 4 ..][0..4].* = .{ 0, 0, 0, 255 };
            };
        },
        .blocos => {
            const lado = @max(a.bloco, 1);
            var by: u32 = 0;
            while (by * lado < a.r.h) : (by += 1) {
                var bx: u32 = 0;
                while (bx * lado < a.r.w) : (bx += 1) {
                    // O bloco na imagem inteira, e onde ele cai neste buffer.
                    const ix0 = a.r.x + bx * lado;
                    const iy0 = a.r.y + by * lado;
                    const ix1 = @min(ix0 + lado, a.r.right());
                    const iy1 = @min(iy0 + lado, a.r.bottom());
                    const x0 = Pos.de(ix0, ox, kx, bw);
                    const x1 = Pos.de(ix1, ox, kx, bw);
                    const y0 = Pos.de(iy0, oy, ky, bh);
                    const y1 = Pos.de(iy1, oy, ky, bh);
                    if (x1 <= x0 or y1 <= y0) continue;
                    var soma: [4]u64 = .{ 0, 0, 0, 0 };
                    for (y0..y1) |y| for (x0..x1) |x| {
                        const p = px[(y * bw + x) * 4 ..][0..4];
                        for (0..4) |k| soma[k] += p[k];
                    };
                    const n: u64 = @as(u64, x1 - x0) * (y1 - y0);
                    var cor: [4]u8 = undefined;
                    var chave: [12]u8 = undefined;
                    std.mem.writeInt(u32, chave[0..4], bx, .little);
                    std.mem.writeInt(u32, chave[4..8], by, .little);
                    std.mem.writeInt(u32, chave[8..12], lado, .little);
                    const ruido = std.hash.Wyhash.hash(a.semente, &chave);
                    for (0..3) |k| {
                        // Até 16 para cada lado em cada canal.
                        const r: i32 = @as(i32, @intCast((ruido >> @intCast(k * 8)) & 31)) - 16;
                        cor[k] = @intCast(std.math.clamp(@as(i32, @intCast(soma[k] / n)) + r, 0, 255));
                    }
                    cor[3] = @intCast(soma[3] / n);
                    for (y0..y1) |y| for (x0..x1) |x| {
                        px[(y * bw + x) * 4 ..][0..4].* = cor;
                    };
                }
            }
        },
    }
}

/// Desfoque de caixa três vezes em cada direção (quase um gaussiano) dentro do retângulo
/// (`x0`, `y0`)–(`x1`, `y1`) de `px` (`bw` de largura, RGBA), com as bordas dele
/// repetidas: nada de fora entra nem sai. Depois, um ruído de até 8 para cada lado por
/// pixel e canal, sorteado por `semente`: quem tenta adivinhar o texto desfocando cada
/// candidato do mesmo jeito não acha o resultado exato.
pub fn desfocar(px: []u8, bw: u32, x0: u32, y0: u32, x1: u32, y1: u32, raio: u32, semente: u64) void {
    if (x1 <= x0 or y1 <= y0) return;
    const r = @min(raio, max_raio);
    const w: usize = x1 - x0;
    const h: usize = y1 - y0;
    const linha = @as(usize, bw) * 4;
    for (y0..y1) |y| {
        const base = (y * bw + x0) * 4;
        for (0..3) |_| caixa(4, px[base..], w, 4, r);
    }
    for (x0..x1) |x| {
        const base = (@as(usize, y0) * bw + x) * 4;
        for (0..3) |_| caixa(4, px[base..], h, linha, r);
    }
    for (y0..y1) |y| for (x0..x1) |x| {
        const p = px[(y * bw + x) * 4 ..][0..3];
        var z = semente ^ (@as(u64, x) | @as(u64, y) << 32);
        z = (z ^ (z >> 30)) *% 0xbf58476d1ce4e5b9;
        z = (z ^ (z >> 27)) *% 0x94d049bb133111eb;
        z ^= z >> 31;
        for (p, 0..) |*v, k| {
            const n: i32 = @as(i32, @intCast((z >> @intCast(k * 8)) & 15)) - 8;
            v.* = @intCast(std.math.clamp(@as(i32, v.*) + n, 0, 255));
        }
    };
}

/// Uma passada da média de `2r+1` vizinhos ao longo de `n` elementos de `ch` canais,
/// `passo` bytes um do outro, no lugar (as pontas repetidas). Os originais que a janela
/// ainda vai tirar ficam num anel na pilha.
pub fn caixa(comptime ch: usize, d: []u8, n: usize, passo: usize, raio: u32) void {
    if (n < 2 or raio == 0) return;
    const r: usize = @min(raio, max_raio);
    var anel: [max_raio + 1][ch]u8 = undefined;
    const div: u32 = @intCast(2 * r + 1);
    var soma: [ch]u32 = @splat(0);
    const primeiro: [ch]u8 = d[0..ch].*;
    for (0..ch) |k| soma[k] = @as(u32, primeiro[k]) * @as(u32, @intCast(r + 1));
    for (1..r + 1) |i| {
        const p = d[@min(i, n - 1) * passo ..][0..ch];
        for (0..ch) |k| soma[k] += p[k];
    }
    for (0..n) |i| {
        const p = d[i * passo ..][0..ch];
        anel[i % (r + 1)] = p.*;
        for (0..ch) |k| p[k] = @intCast((soma[k] + div / 2) / div);
        if (i + 1 == n) break;
        // Entra o da frente (ainda original), sai o de trás (guardado no anel).
        const entra = d[@min(i + r + 1, n - 1) * passo ..][0..ch];
        const sai: [ch]u8 = if (i < r) primeiro else anel[(i - r) % (r + 1)];
        for (0..ch) |k| soma[k] = soma[k] + entra[k] - sai[k];
    }
}

/// O pedaço `r` da imagem `px` (`w`×`h`) vista na orientação `o` (`Posicao.exif`) numa
/// cópia nova, com as áreas escondidas por cima. Um `r` que passa da imagem não é lido
/// (`error.ForaDaImagem`; o editor prende o corte antes, core/anotacao.zig `prender`).
pub fn recortar(gpa: std.mem.Allocator, px: []const u8, w: u32, h: u32, o: u8, r: Ret, areas: []const Area) ![]u8 {
    const ow, const oh = tamanhoOrientado(w, h, o);
    if (@as(u64, r.x) + r.w > ow or @as(u64, r.y) + r.h > oh or px.len < @as(usize, w) * h * 4) return error.ForaDaImagem;
    const out = try gpa.alloc(u8, @as(usize, r.w) * r.h * 4);
    if (o < 2 or o > 8) {
        for (0..r.h) |y| {
            const de = ((r.y + y) * w + r.x) * 4;
            @memcpy(out[y * r.w * 4 ..][0 .. r.w * 4], px[de..][0 .. r.w * 4]);
        }
    } else for (0..r.h) |y| for (0..r.w) |x| {
        const s = origem(o, w, h, r.x + x, r.y + y);
        out[(y * r.w + x) * 4 ..][0..4].* = px[(s[1] * w + s[0]) * 4 ..][0..4].*;
    };
    for (areas) |a| esconder(out, r.w, r.h, a, r.x, r.y, 1, 1);
    return out;
}

/// O pixel da imagem (de 0 a `lim`) sob a coordenada `m` da tela, com a imagem começando
/// em `ini` e `escala` pontos por pixel. O mouse fora da janela chega como -FLT_MAX (e
/// a conta pode dar infinito ou NaN): fica preso antes de virar inteiro.
pub fn pixelDaTela(m: f32, ini: f32, escala: f32, lim: u32) u32 {
    const v = @round((m - ini) / escala);
    if (std.math.isNan(v)) return 0;
    return @intFromFloat(std.math.clamp(v, 0, @as(f32, @floatFromInt(lim))));
}

// --- Testes ------------------------------------------------------------------------

const testing = std.testing;

test "pixelDaTela: o mouse fora da janela não passa da imagem" {
    try testing.expectEqual(@as(u32, 50), pixelDaTela(110, 10, 2, 100));
    try testing.expectEqual(@as(u32, 0), pixelDaTela(-std.math.floatMax(f32), 10, 0.05, 100));
    try testing.expectEqual(@as(u32, 100), pixelDaTela(std.math.floatMax(f32), 10, 0.05, 100));
    try testing.expectEqual(@as(u32, 0), pixelDaTela(std.math.nan(f32), 10, 2, 100));
    try testing.expectEqual(@as(u32, 0), pixelDaTela(-5, 10, 2, 100));
}

test "recortar: um pedaço que passa da imagem não é lido" {
    const gpa = testing.allocator;
    const px = try gpa.alloc(u8, 20 * 40 * 4);
    defer gpa.free(px);
    @memset(px, 1);
    try testing.expectError(error.ForaDaImagem, recortar(gpa, px, 20, 40, 1, .{ .x = 1, .y = 2, .w = 37, .h = 37 }, &.{}));
    // Deitada (orientação 6), 40×20: o mesmo pedaço também passa (da altura).
    try testing.expectError(error.ForaDaImagem, recortar(gpa, px, 20, 40, 6, .{ .x = 1, .y = 2, .w = 37, .h = 37 }, &.{}));
    const ok = try recortar(gpa, px, 20, 40, 6, .{ .x = 1, .y = 2, .w = 37, .h = 18 }, &.{});
    gpa.free(ok);
}

/// Cada pixel com a própria posição: dá para saber de onde ele veio.
fn numerada(gpa: std.mem.Allocator, w: u32, h: u32) ![]u8 {
    const px = try gpa.alloc(u8, w * h * 4);
    for (0..h) |y| for (0..w) |x| {
        px[(y * w + x) * 4 ..][0..4].* = .{ @intCast(x), @intCast(y), @intCast((x * 7 + y * 3) % 256), 255 };
    };
    return px;
}

fn pixel(px: []const u8, w: u32, x: usize, y: usize) [4]u8 {
    return px[(y * w + x) * 4 ..][0..4].*;
}

test "orientar: as oito orientações do Exif, conferidas pelos cantos" {
    const gpa = testing.allocator;
    const src = try numerada(gpa, 3, 2);
    defer gpa.free(src);
    const dst = try gpa.alloc(u8, 3 * 2 * 4);
    defer gpa.free(dst);
    // O canto de cima à esquerda da foto de pé vem de qual pixel (x, y) do arquivo.
    const cantos = [_][2]u8{ .{ 0, 0 }, .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 0, 1 }, .{ 0, 0 }, .{ 0, 1 }, .{ 2, 1 }, .{ 2, 0 } };
    for (1..9) |o8| {
        const o: u8 = @intCast(o8);
        orientar(src, 3, 2, o, dst);
        const ow, const oh = tamanhoOrientado(3, 2, o);
        try testing.expectEqual(@as(u32, if (o >= 5) 2 else 3), ow);
        try testing.expectEqual(@as(u32, if (o >= 5) 3 else 2), oh);
        const p = pixel(dst, ow, 0, 0);
        try testing.expectEqual(cantos[o][0], p[0]);
        try testing.expectEqual(cantos[o][1], p[1]);
    }
    // Girar 90° para a direita (6): a coluna da esquerda, de baixo para cima, vira a primeira linha.
    orientar(src, 3, 2, 6, dst);
    try testing.expectEqual([4]u8{ 0, 1, 3, 255 }, pixel(dst, 2, 0, 0));
    try testing.expectEqual([4]u8{ 0, 0, 0, 255 }, pixel(dst, 2, 1, 0));
    try testing.expectEqual([4]u8{ 2, 1, 17, 255 }, pixel(dst, 2, 0, 2));
}

test "esconder: blocos cobrem só o pedaço, cada bloco de uma cor; a tarja é preta" {
    const gpa = testing.allocator;
    const w: u32 = 60;
    const h: u32 = 40;
    const px = try numerada(gpa, w, h);
    defer gpa.free(px);
    const orig = try gpa.dupe(u8, px);
    defer gpa.free(orig);
    const a: Area = .{ .r = .{ .x = 10, .y = 5, .w = 25, .h = 17 }, .modo = .blocos, .bloco = 8, .semente = 99 };
    esconder(px, w, h, a, 0, 0, 1, 1);
    for (0..h) |y| for (0..w) |x| {
        const dentro_ = x >= 10 and x < 35 and y >= 5 and y < 22;
        if (!dentro_) try testing.expectEqual(pixel(orig, w, x, y), pixel(px, w, x, y));
    };
    // Um bloco inteiro (10..18 × 5..13) é uma cor só, e não é mais o original.
    const c0 = pixel(px, w, 10, 5);
    for (5..13) |y| for (10..18) |x| try testing.expectEqual(c0, pixel(px, w, x, y));
    var mudaram: usize = 0;
    for (5..22) |y| for (10..35) |x| {
        if (!std.mem.eql(u8, &pixel(orig, w, x, y), &pixel(px, w, x, y))) mudaram += 1;
    };
    try testing.expect(mudaram > 25 * 17 * 9 / 10);
    // A mesma área de novo dá os mesmos blocos (a semente decide o ruído).
    const outra = try gpa.dupe(u8, orig);
    defer gpa.free(outra);
    esconder(outra, w, h, a, 0, 0, 1, 1);
    try testing.expectEqualSlices(u8, px, outra);
    esconder(outra, w, h, .{ .r = .{ .x = 50, .y = 30, .w = 20, .h = 20 }, .modo = .tarja }, 0, 0, 1, 1);
    try testing.expectEqual([4]u8{ 0, 0, 0, 255 }, pixel(outra, w, 59, 39));
    try testing.expectEqual(pixel(orig, w, 49, 39), pixel(outra, w, 49, 39));
}

test "recortar: o pedaço certo, com as áreas no lugar delas dentro do recorte" {
    const gpa = testing.allocator;
    const w: u32 = 50;
    const px = try numerada(gpa, w, 30);
    defer gpa.free(px);
    const corte: Ret = .{ .x = 12, .y = 4, .w = 20, .h = 15 };
    const areas = [_]Area{.{ .r = .{ .x = 20, .y = 10, .w = 30, .h = 30 }, .modo = .tarja }};
    const out = try recortar(gpa, px, w, 30, 1, corte, &areas);
    defer gpa.free(out);
    try testing.expectEqual(pixel(px, w, 12, 4), pixel(out, 20, 0, 0));
    try testing.expectEqual(pixel(px, w, 19, 18), pixel(out, 20, 7, 14));
    // A tarja começa em (20, 10) da imagem: (8, 6) do recorte, até o fim dele.
    try testing.expectEqual([4]u8{ 0, 0, 0, 255 }, pixel(out, 20, 8, 6));
    try testing.expectEqual([4]u8{ 0, 0, 0, 255 }, pixel(out, 20, 19, 14));
    try testing.expectEqual(pixel(px, w, 19, 10), pixel(out, 20, 7, 6));
    // Na prévia (metade do tamanho) a tarja cai no mesmo lugar, em escala.
    const prev = try gpa.alloc(u8, 25 * 15 * 4);
    defer gpa.free(prev);
    @memset(prev, 200);
    esconder(prev, 25, 15, areas[0], 0, 0, 0.5, 0.5);
    try testing.expectEqual([4]u8{ 0, 0, 0, 255 }, pixel(prev, 25, 10, 5));
    try testing.expectEqual([4]u8{ 200, 200, 200, 200 }, pixel(prev, 25, 9, 5));
}

test "podeEditar: JPEG, BMP e PNG parado; APNG, GIF e o resto não" {
    const png_escrita = @import("png_escrita.zig");
    const gpa = testing.allocator;
    const px = try numerada(gpa, 4, 3);
    defer gpa.free(px);
    const png = try png_escrita.codificar(gpa, px, 4, 3, 16);
    defer gpa.free(png);
    try testing.expect(podeEditar(png));
    var apng: std.ArrayList(u8) = .empty;
    defer apng.deinit(gpa);
    try apng.appendSlice(gpa, png[0 .. 8 + 25]);
    try png_escrita.bloco(gpa, &apng, "acTL", &.{ 0, 0, 0, 2, 0, 0, 0, 0 });
    try apng.appendSlice(gpa, png[8 + 25 ..]);
    try testing.expect(!podeEditar(apng.items));
    try testing.expect(podeEditar(&.{ 0xFF, 0xD8, 0xFF, 0xE0 }));
    try testing.expect(podeEditar("BM\x00\x00"));
    try testing.expect(!podeEditar("GIF89a"));
    try testing.expect(!podeEditar("RIFF\x00\x00\x00\x00WEBPVP8 "));
}

test "ladoBloco e Ret.dentro" {
    try testing.expectEqual(@as(u32, 66), ladoBloco(400, 20, 1920, 1080));
    try testing.expectEqual(@as(u32, 24), ladoBloco(30, 12, 1920, 1080));
    try testing.expectEqual(@as(u32, 10), ladoBloco(30, 12, 300, 200));
    const r: Ret = .{ .x = 5, .y = 5, .w = 10, .h = 10 };
    try testing.expect(r.dentro(.{ .x = 0, .y = 0, .w = 8, .h = 100 }).eql(.{ .x = 5, .y = 5, .w = 3, .h = 10 }));
    try testing.expectEqual(@as(u32, 0), r.dentro(.{ .x = 20, .y = 0, .w = 5, .h = 5 }).w);
}

test "desfoque: a caixa é a média dos vizinhos com as pontas repetidas" {
    // Uma linha de 7 valores num canal, raio 1 e raio 3 (maior que meia linha).
    const orig = [_]u8{ 0, 30, 60, 90, 120, 150, 180 };
    var d = orig;
    caixa(1, &d, d.len, 1, 1);
    for (0..orig.len) |i| {
        const a: u32 = orig[if (i == 0) 0 else i - 1];
        const b: u32 = orig[@min(i + 1, orig.len - 1)];
        try testing.expectEqual(@as(u8, @intCast((a + orig[i] + b + 1) / 3)), d[i]);
    }
    var e = orig;
    caixa(1, &e, e.len, 1, 3);
    for (0..orig.len) |i| {
        var soma: u32 = 0;
        for (0..7) |j| {
            const k = @as(i64, @intCast(i)) + @as(i64, @intCast(j)) - 3;
            soma += orig[@intCast(std.math.clamp(k, 0, 6))];
        }
        try testing.expectEqual(@as(u8, @intCast((soma + 3) / 7)), e[i]);
    }
    // Com passo (uma coluna de RGBA): só o canal certo de cada pixel muda.
    var col = [_]u8{ 10, 1, 2, 3, 20, 1, 2, 3, 30, 1, 2, 3 };
    caixa(4, &col, 3, 4, 1);
    try testing.expectEqual(@as(u8, 13), col[0]);
    try testing.expectEqual(@as(u8, 20), col[4]);
    try testing.expectEqual(@as(u8, 27), col[8]);
    try testing.expectEqual(@as(u8, 1), col[5]);
}

test "desfoque: muda o pedaço, alisa, e o resto fica igual" {
    const gpa = testing.allocator;
    const w: u32 = 80;
    const h: u32 = 50;
    // Listras pretas e brancas de 2 pixels: um texto fino.
    const px = try gpa.alloc(u8, w * h * 4);
    defer gpa.free(px);
    for (0..h) |y| for (0..w) |x| {
        const v: u8 = if ((x / 2) % 2 == 0) 0 else 255;
        px[(y * w + x) * 4 ..][0..4].* = .{ v, v, v, 255 };
    };
    const orig = try gpa.dupe(u8, px);
    defer gpa.free(orig);
    const a: Area = .{ .r = .{ .x = 20, .y = 10, .w = 40, .h = 12 }, .modo = .desfoque, .bloco = raioDesfoque(40, 12, w, h), .semente = 7 };
    try testing.expectEqual(@as(u32, 4), a.bloco);
    esconder(px, w, h, a, 0, 0, 1, 1);
    for (0..h) |y| for (0..w) |x| {
        const dentro = x >= 20 and x < 60 and y >= 10 and y < 22;
        if (!dentro) try testing.expectEqual(pixel(orig, w, x, y), pixel(px, w, x, y));
    };
    // Dentro, as listras viram cinza: nenhum pixel perto do preto ou do branco.
    for (10..22) |y| for (20..60) |x| {
        const p = pixel(px, w, x, y);
        try testing.expect(p[0] > 30 and p[0] < 225);
        try testing.expectEqual(@as(u8, 255), p[3]);
    };
    // A mesma área dá o mesmo resultado (a prévia e o arquivo); outra semente, outro ruído.
    const outra = try gpa.dupe(u8, orig);
    defer gpa.free(outra);
    esconder(outra, w, h, a, 0, 0, 1, 1);
    try testing.expectEqualSlices(u8, px, outra);
    @memcpy(outra, orig);
    var b = a;
    b.semente = 8;
    esconder(outra, w, h, b, 0, 0, 1, 1);
    try testing.expect(!std.mem.eql(u8, px, outra));
    // O raio cresce com o pedaço e para no máximo.
    try testing.expectEqual(@as(u32, 33), raioDesfoque(400, 100, 1920, 1080));
    try testing.expectEqual(@as(u32, 16), raioDesfoque(40, 12, 1920, 1080));
    try testing.expectEqual(max_raio, raioDesfoque(20000, 20000, 20000, 20000));
}

test "giro: girar e espelhar compostos dão a mesma imagem que um passo de cada vez" {
    const gpa = testing.allocator;
    const src = try numerada(gpa, 5, 3);
    defer gpa.free(src);
    const passos = [_]Giro{ .direita, .horizontal, .direita, .vertical, .esquerda, .esquerda, .horizontal, .direita, .vertical };
    // Um passo de cada vez, pelos pixels (cada giro sozinho é uma orientação do Exif).
    const atual = try gpa.dupe(u8, src);
    defer gpa.free(atual);
    var aw: u32 = 5;
    var ah: u32 = 3;
    var pos: Posicao = .{};
    const tmp = try gpa.alloc(u8, src.len);
    defer gpa.free(tmp);
    const comp = try gpa.alloc(u8, src.len);
    defer gpa.free(comp);
    for (passos) |g| {
        const o: u8 = switch (g) {
            .direita => 6,
            .esquerda => 8,
            .horizontal => 2,
            .vertical => 4,
        };
        orientar(atual, aw, ah, o, tmp);
        @memcpy(atual, tmp);
        aw, ah = tamanhoOrientado(aw, ah, o);
        pos = pos.aplicar(g);
        // A posição composta, de uma vez a partir da original.
        orientar(src, 5, 3, pos.exif(), comp);
        const cw, const ch = tamanhoOrientado(5, 3, pos.exif());
        try testing.expectEqual(aw, cw);
        try testing.expectEqual(ah, ch);
        try testing.expectEqualSlices(u8, atual, comp);
    }
    // Quatro giros para o mesmo lado, ou dois espelhos iguais, voltam ao começo.
    var p: Posicao = .{};
    for (0..4) |_| p = p.aplicar(.esquerda);
    try testing.expect(p.eql(.{}));
    p = p.aplicar(.vertical).aplicar(.vertical);
    try testing.expect(p.eql(.{}));
    try testing.expect(p.aplicar(.direita).aplicar(Giro.direita.inverso()).eql(.{}));
}

test "giro: o retângulo girado cobre os mesmos pixels" {
    const gpa = testing.allocator;
    const w: u32 = 7;
    const h: u32 = 4;
    const src = try numerada(gpa, w, h);
    defer gpa.free(src);
    const dst = try gpa.alloc(u8, src.len);
    defer gpa.free(dst);
    const r: Ret = .{ .x = 1, .y = 1, .w = 3, .h = 2 };
    for ([_]Giro{ .direita, .esquerda, .horizontal, .vertical }) |g| {
        const o: u8 = switch (g) {
            .direita => 6,
            .esquerda => 8,
            .horizontal => 2,
            .vertical => 4,
        };
        orientar(src, w, h, o, dst);
        const nw, _ = tamanhoOrientado(w, h, o);
        const q = r.girado(g, w, h);
        try testing.expectEqual(r.w * r.h, q.w * q.h);
        // Cada pixel dentro de q veio de dentro de r (os pixels numerados dizem de onde).
        for (q.y..q.bottom()) |y| for (q.x..q.right()) |x| {
            const p = pixel(dst, nw, x, y);
            try testing.expect(p[0] >= r.x and p[0] < r.right() and p[1] >= r.y and p[1] < r.bottom());
        };
    }
}

test "recortar e amostrar: o pedaço da imagem girada, inteiro ou reduzido" {
    const gpa = testing.allocator;
    const src = try numerada(gpa, 6, 4);
    defer gpa.free(src);
    // Girada para a direita: 4×6. O pedaço (1, 2) 2×3 vem da imagem de pé.
    const pos = (Posicao{}).aplicar(.direita);
    const corte: Ret = .{ .x = 1, .y = 2, .w = 2, .h = 3 };
    const out = try recortar(gpa, src, 6, 4, pos.exif(), corte, &.{});
    defer gpa.free(out);
    const inteira = try gpa.alloc(u8, src.len);
    defer gpa.free(inteira);
    orientar(src, 6, 4, pos.exif(), inteira);
    for (0..3) |y| for (0..2) |x| try testing.expectEqual(pixel(inteira, 4, 1 + x, 2 + y), pixel(out, 2, x, y));
    // Amostrar sem reduzir é copiar; pela metade, cada pixel é a média de quatro.
    var a1: [2 * 3 * 4]u8 = undefined;
    amostrar(src, 6, 4, pos.exif(), corte, &a1, 2, 3);
    try testing.expectEqualSlices(u8, out, &a1);
    var a2: [4]u8 = undefined;
    amostrar(src, 6, 4, 1, .{ .x = 2, .y = 0, .w = 2, .h = 2 }, &a2, 1, 1);
    // x: 2, 3, 2, 3 → 2,5 → 3 (arredonda); y: 0, 0, 1, 1 → 1 (0,5 arredonda para cima).
    try testing.expectEqual(@as(u8, 3), a2[0]);
    try testing.expectEqual(@as(u8, 1), a2[1]);
}
