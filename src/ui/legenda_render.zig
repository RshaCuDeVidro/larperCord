//! O desenho da legenda dos GIFs (a janela é ui/legenda_gif.zig): as letras pelo FreeType
//! (src/ui/font_metrics.cpp), os emoji coloridos da fonte de emoji do sistema, a legenda
//! principal, os textos soltos e tudo isso junto numa camada só (`Cena`), que a thread põe por
//! cima de cada quadro. A prévia usa as mesmas funções: o que se vê é o que sai.
//!
//! Nada aqui toca no estado da interface. Cada thread abre as suas `Letras`.
const std = @import("std");
const fonts = @import("fonts.zig");
const seq = @import("emoji_seq.zig");
const lc = @import("../core/legenda_gif.zig");
const pj = @import("../core/legenda_projeto.zig");
const resample = @import("../core/resample.zig");

const alloc = std.heap.c_allocator;

extern fn larper_tt_novo() ?*anyopaque;
extern fn larper_tt_fim(t: ?*anyopaque) void;
extern fn larper_tt_face(t: *anyopaque, data: *const anyopaque, size: c_long, index: c_int, engrossar: bool) c_int;
extern fn larper_tt_emoji(t: *anyopaque, data: *const anyopaque, size: c_long, index: c_int) ?*anyopaque;
extern fn larper_tt_tamanho(t: *anyopaque, px: f32) void;
extern fn larper_tt_letra(t: *anyopaque, cp: c_uint, gid: *c_uint) c_int;
extern fn larper_tt_avanco(t: *anyopaque, f: c_int, gid: c_uint) f32;
extern fn larper_tt_kern(t: *anyopaque, f: c_int, a: c_uint, b: c_uint) f32;
extern fn larper_tt_linha(t: *anyopaque, asc: *f32, desc: *f32) void;
extern fn larper_tt_desenha(t: *anyopaque, f: c_int, gid: c_uint, x: f32, base: f32, alfa: [*]u8, w: c_int, h: c_int) bool;
extern fn larper_emoji_glyph_index(face: *anyopaque, cp: c_uint) c_uint;
extern fn larper_emoji_gsub(face: *anyopaque, buf: ?[*]u8, cap: c_long) c_long;
extern fn larper_emoji_render(face: *anyopaque, gid: c_uint, px: c_int, out: [*]u8, out_w: c_int, out_h: c_int, drawn_w: *c_int, drawn_h: *c_int, colored: *bool) bool;

pub const max_fontes = 16;

/// As fontes de um texto (dados mapeados por ui/fonts.zig, que duram até o app fechar), na
/// ordem em que cada letra é procurada, e a de emoji.
pub const Fontes = struct {
    lista: [max_fontes]fonts.FonteLegenda = undefined,
    n: usize = 0,
    emoji: ?[]const u8 = null,

    /// A fonte principal tem um peso só (Impact, Anton…): o negrito não muda nada.
    pub fn pesoUnico(f: *const Fontes) bool {
        return f.n > 0 and f.lista[0].peso_unico;
    }
};

// --- Os emoji -----------------------------------------------------------------------------

/// O maior emoji desenhado direto da fonte (as figuras do Noto têm 136 px); maior que isso,
/// ele é ampliado.
const emoji_max: u32 = 136;
/// O lado do emoji e quanto ele anda na linha, em relação ao tamanho da letra.
const emoji_lado: f32 = 1.16;
const emoji_avanco: f32 = 1.24;

const Emojis = struct {
    face: *anyopaque,
    gsub: []u8 = &.{},
    /// O que a fonte tem para cada emoji já perguntado (a quebra das linhas mede o mesmo
    /// texto dezenas de vezes).
    achados: [32]Achado = undefined,
    n: usize = 0,
    prox: usize = 0,

    /// As figuras de um emoji: uma, ou as partes dele quando a fonte não tem a junção.
    const Achado = struct { chave: u64, gids: [4]u16, n: u8 };

    fn abrir(tt: *anyopaque, data: []const u8) ?*Emojis {
        const face = larper_tt_emoji(tt, data.ptr, @intCast(data.len), 0) orelse return null;
        const e = alloc.create(Emojis) catch return null;
        e.* = .{ .face = face };
        const len = larper_emoji_gsub(face, null, 0);
        if (len > 0 and len < 16 << 20) {
            if (alloc.alloc(u8, @intCast(len))) |buf| {
                if (larper_emoji_gsub(face, buf.ptr, len) == len) e.gsub = buf else alloc.free(buf);
            } else |_| {}
        }
        return e;
    }

    fn fechar(e: *Emojis) void {
        if (e.gsub.len > 0) alloc.free(e.gsub);
        alloc.destroy(e);
    }

    fn achar(e: *Emojis, texto: []const u8) *const Achado {
        const chave = std.hash.Wyhash.hash(0, texto);
        for (e.achados[0..e.n]) |*a| if (a.chave == chave) return a;
        const i = e.prox;
        e.prox = (e.prox + 1) % e.achados.len;
        e.n = @max(e.n, i + 1);
        const a = &e.achados[i];
        a.* = .{ .chave = chave, .gids = @splat(0), .n = 0 };
        // Os números das letras, com e sem o FE0F (cada fonte escreve a junção de um jeito).
        var com: [16]u16 = undefined;
        var sem: [16]u16 = undefined;
        var nc: usize = 0;
        var ns: usize = 0;
        var it = std.unicode.Utf8View.initUnchecked(texto).iterator();
        while (it.nextCodepoint()) |cp| {
            if (nc >= com.len) break;
            const g: u16 = @truncate(larper_emoji_glyph_index(e.face, cp));
            com[nc] = g;
            nc += 1;
            if (cp != 0xFE0F) {
                sem[ns] = g;
                ns += 1;
            }
        }
        if (ns == 1 and sem[0] != 0) {
            a.gids[0] = sem[0];
            a.n = 1;
            return a;
        }
        const junto = seq.ligadura(e.gsub, sem[0..ns]) orelse seq.ligadura(e.gsub, com[0..nc]);
        if (junto) |g| {
            a.gids[0] = g;
            a.n = 1;
            return a;
        }
        // As partes, uma do lado da outra (sem o ligador, o tom de pele e as etiquetas).
        it = std.unicode.Utf8View.initUnchecked(texto).iterator();
        while (it.nextCodepoint()) |cp| {
            if (a.n >= a.gids.len) break;
            if (cp == 0x200D or cp == 0xFE0F or cp == 0x20E3 or (cp >= 0x1F3FB and cp <= 0x1F3FF and a.n > 0) or cp >= 0xE0000) continue;
            const g: u16 = @truncate(larper_emoji_glyph_index(e.face, cp));
            if (g == 0) continue;
            a.gids[a.n] = g;
            a.n += 1;
        }
        return a;
    }
};

const EmojiPosto = struct { gid: u16, x: f32, y: f32, lado: f32 };

// --- As letras ----------------------------------------------------------------------------

/// Uma biblioteca do FreeType com as faces, só para quem abriu (cada thread a sua).
pub const Letras = struct {
    tt: *anyopaque,
    em: ?*Emojis = null,
    /// Os emoji das linhas já desenhadas, esperando as letras serem pintadas.
    postos: std.ArrayList(EmojiPosto) = .empty,

    pub fn abrir(fs: *const Fontes) ?*Letras {
        const tt = larper_tt_novo() orelse return null;
        var ok = false;
        for (fs.lista[0..fs.n]) |f| {
            if (larper_tt_face(tt, f.data.ptr, @intCast(f.data.len), f.index, f.engrossar) >= 0) ok = true;
        }
        const l = if (ok) alloc.create(Letras) catch null else null;
        if (l == null) {
            larper_tt_fim(tt);
            return null;
        }
        l.?.* = .{ .tt = tt };
        if (fs.emoji) |e| l.?.em = Emojis.abrir(tt, e);
        return l;
    }

    pub fn fechar(l: *Letras) void {
        if (l.em) |e| e.fechar();
        larper_tt_fim(l.tt);
        l.postos.deinit(alloc);
        alloc.destroy(l);
    }

    /// Mais uma fonte de reserva (uma letra que nenhuma das outras tinha).
    pub fn mais(l: *Letras, f: fonts.FonteLegenda) void {
        _ = larper_tt_face(l.tt, f.data.ptr, @intCast(f.data.len), f.index, f.engrossar);
    }

    /// Alguma fonte tem a letra `cp`.
    pub fn tem(l: *Letras, cp: u21) bool {
        var g: c_uint = 0;
        return larper_tt_letra(l.tt, cp, &g) >= 0;
    }

    /// O emoji de `texto` (inteiro) tem figura na fonte de emoji.
    pub fn temEmoji(l: *Letras, texto: []const u8) bool {
        const e = l.em orelse return false;
        return e.achar(texto).n > 0;
    }

    /// Passa por cada letra e cada emoji que alguma fonte tem, dizendo onde começa.
    fn cada(l: *Letras, texto: []const u8, px: f32, ctx: anytype) f32 {
        const tt = l.tt;
        larper_tt_tamanho(tt, px);
        var x: f32 = 0;
        var prev_f: c_int = -1;
        var prev_g: c_uint = 0;
        var i: usize = 0;
        while (i < texto.len) {
            if (l.em) |e| if (lc.emojiEm(texto, i)) |n| {
                const a = e.achar(texto[i..][0..n]);
                if (a.n > 0) {
                    for (a.gids[0..a.n]) |g| {
                        ctx.emoji(g, x);
                        x += px * emoji_avanco;
                    }
                    prev_f = -1;
                    i += n;
                    continue;
                }
            };
            const n = @min(std.unicode.utf8ByteSequenceLength(texto[i]) catch 1, texto.len - i);
            const cp = std.unicode.utf8Decode(texto[i..][0..n]) catch 0xFFFD;
            i += n;
            var g: c_uint = 0;
            const face = larper_tt_letra(tt, cp, &g);
            if (face < 0) {
                prev_f = -1;
                continue;
            }
            if (prev_f == face) x += larper_tt_kern(tt, face, prev_g, g);
            ctx.letra(face, g, x);
            x += larper_tt_avanco(tt, face, g);
            prev_f = face;
            prev_g = g;
        }
        return x;
    }

    pub fn largura(ctx: *anyopaque, texto: []const u8, px: f32) f32 {
        const Nada = struct {
            fn letra(_: @This(), _: c_int, _: c_uint, _: f32) void {}
            fn emoji(_: @This(), _: u16, _: f32) void {}
        };
        const l: *Letras = @ptrCast(@alignCast(ctx));
        return l.cada(texto, px, Nada{});
    }

    pub fn medidor(l: *Letras) lc.Medidor {
        return .{ .ctx = l, .largura = largura };
    }

    /// Uma linha com o começo em `x0` e a linha de base em `base`: as letras na cobertura
    /// `alfa`, os emoji na lista (`emojis` os desenha depois das letras).
    fn linha(l: *Letras, texto: []const u8, px: f32, x0: f32, base: f32, alfa: []u8, w: u32, h: u32) void {
        const Alvo = struct {
            l: *Letras,
            px: f32,
            x0: f32,
            base: f32,
            alfa: []u8,
            w: u32,
            h: u32,
            fn letra(a: @This(), face: c_int, g: c_uint, x: f32) void {
                _ = larper_tt_desenha(a.l.tt, face, g, a.x0 + x, a.base, a.alfa.ptr, @intCast(a.w), @intCast(a.h));
            }
            fn emoji(a: @This(), g: u16, x: f32) void {
                const lado = a.px * emoji_lado;
                a.l.postos.append(alloc, .{ .gid = g, .x = a.x0 + x + a.px * (emoji_avanco - emoji_lado) / 2, .y = a.base + a.px * 0.2 - lado, .lado = lado }) catch {};
            }
        };
        _ = l.cada(texto, px, Alvo{ .l = l, .px = px, .x0 = x0, .base = base, .alfa = alfa, .w = w, .h = h });
    }

    /// Os emoji das linhas, por cima das letras em `px` (RGBA direto, w×h).
    fn emojis(l: *Letras, px: []u8, w: u32, h: u32, cor: [3]u8) void {
        defer l.postos.clearRetainingCapacity();
        const e = l.em orelse return;
        for (l.postos.items) |p| {
            const lado: u32 = @intFromFloat(std.math.clamp(@round(p.lado), 4, 2048));
            const direto = @min(lado, emoji_max);
            const fig = alloc.alloc(u8, @as(usize, direto) * direto * 4) catch return;
            defer alloc.free(fig);
            var dw: c_int = 0;
            var dh: c_int = 0;
            var colorido = true;
            if (!larper_emoji_render(e.face, p.gid, @intCast(direto), fig.ptr, @intCast(direto), @intCast(direto), &dw, &dh, &colorido)) continue;
            // A fonte sem cores dá só a forma: sai na cor do texto.
            if (!colorido) for (0..@as(usize, direto) * direto) |i| {
                fig[i * 4 ..][0..3].* = cor;
            };
            const x: i32 = @intFromFloat(@round(p.x));
            const y: i32 = @intFromFloat(@round(p.y));
            if (direto == lado) {
                pj.juntar(px, w, h, fig, lado, lado, x, y);
                continue;
            }
            const grande = alloc.alloc(u8, @as(usize, lado) * lado * 4) catch return;
            defer alloc.free(grande);
            resample.bicubic(alloc, fig, direto, direto, grande, lado, lado) catch continue;
            pj.juntar(px, w, h, grande, lado, lado, x, y);
        }
    }

    /// A linha de base de uma linha que começa em `topo` e tem `linha_h` de altura: o texto
    /// (da subida à descida da fonte) centrado nela.
    fn baseDaLinha(l: *Letras, topo: f32, linha_h: f32, px: f32) f32 {
        larper_tt_tamanho(l.tt, px);
        var asc: f32 = 0;
        var desc: f32 = 0;
        larper_tt_linha(l.tt, &asc, &desc);
        return topo + (linha_h - (asc - desc)) / 2 + asc;
    }
};

// --- A legenda principal --------------------------------------------------------------------

/// A legenda principal pronta: no meme, a barra (w × barra, opaca); nos outros modos, a camada
/// do tamanho da imagem (alfa direto).
pub const Camada = struct {
    px: []u8,
    w: u32,
    h: u32,
    barra: u32 = 0,
    barra_embaixo: bool = false,
    /// Caixa do balão normalizada (x, y, w, h em 0..1) para arrastar o próprio balão.
    caixa_norm: [4]f32 = .{ 0, 0, 0, 0 },
    /// A ponta como saiu (o meio da base e a ponta, de 0 a 1 como se vê), no balão e no
    /// recorte: a marca na prévia fica onde a ponta está.
    cauda_norm: ?[2][2]f32 = null,
    /// O clique e a posição do balão com que ela foi feita (arrastando, a camada atrasa um
    /// pouco e a prévia desenha por cima o que mudou).
    ponta_usada: [2]f32 = .{ 0, 0 },
    pos_usada: ?[2]f32 = null,

    pub fn deinit(cm: Camada) void {
        alloc.free(cm.px);
    }
};

fn aplicarTexto(buf: *[lc.max_texto * 2 + 4]u8, src: []const u8, maiusculas: bool) []const u8 {
    if (!maiusculas) return src;
    return lc.paraMaiusculas(buf, src);
}

/// As letras de `alfa` em `px` com a cor, o contorno e a sombra do estilo, e os emoji por cima.
/// `iw`×`ih`: a imagem (o contorno e a sombra acompanham o tamanho dela).
fn pintar(l: *Letras, px: []u8, alfa: []const u8, w: u32, h: u32, est: *const lc.Estilo, iw: u32, ih: u32) void {
    const f = @max(lc.fatorLado(iw, ih), 0.34);
    const sombra: [2]u32 = if (est.sombra_texto) .{ @intFromFloat(@round(2 * f)), @intFromFloat(@round(3 * f)) } else .{ 0, 0 };
    const cor = lc.Estilo.rgb(est.cor_texto);
    lc.pintarTextoLado(px, alfa, w, h, cor, lc.Estilo.rgb(est.cor_borda), lc.contornoPx(est.contorno, iw, ih), sombra);
    l.emojis(px, w, h, cor);
}

fn bloco(l: *Letras, texto: []const u8, a: *const lc.Ajuste, x0: f32, larg: f32, y0: f32, linha_h: f32, al: lc.Alinhamento, alfa: []u8, w: u32, h: u32) void {
    for (a.quebra.slice(), 0..) |ln, i| {
        const t = texto[ln.ini..ln.fim];
        const lw = Letras.largura(l, t, a.px);
        const topo = y0 + @as(f32, @floatFromInt(i)) * linha_h;
        l.linha(t, a.px, lc.alinharX(x0, larg, lw, al), l.baseDaLinha(topo, linha_h, a.px), alfa, w, h);
    }
}

fn zerado(n: usize) ?[]u8 {
    const b = alloc.alloc(u8, n) catch return null;
    @memset(b, 0);
    return b;
}

/// A legenda principal de `p` numa imagem w×h. null = nada para mostrar (sem texto, ou sem
/// fonte para as letras).
pub fn principal(l: *Letras, p: *const pj.Projeto, peso_unico: bool, w: u32, h: u32) ?Camada {
    const est = lc.efetivo(p.modo, p.estilo, peso_unico);
    var cm = principalSo(l, p, &est, w, h) orelse return null;
    cm.ponta_usada = p.ponta;
    cm.pos_usada = p.balao_pos;
    return cm;
}

fn principalSo(l: *Letras, p: *const pj.Projeto, est: *const lc.Estilo, w: u32, h: u32) ?Camada {
    const m = l.medidor();
    var tb1: [lc.max_texto * 2 + 4]u8 = undefined;
    var tb2: [lc.max_texto * 2 + 4]u8 = undefined;
    const texto = aplicarTexto(&tb1, pj.sliceDe(&p.texto), est.maiusculas);
    const wf: f32 = @floatFromInt(w);
    const hf: f32 = @floatFromInt(h);
    const n = @as(usize, w) * h;

    switch (p.modo) {
        .nenhum => return null,
        .meme => {
            const b = lc.barraComEstilo(w, h, texto, est.*, m);
            if (b.altura == 0 or lc.maisLarga(texto, &b.ajuste, m) <= 0) return null;
            const nb = @as(usize, w) * b.altura;
            const px = alloc.alloc(u8, nb * 4) catch return null;
            // A barra fica fora da imagem: sai inteira (lc.efetivo), e as letras por cima dela
            // ficam com a borda suave de verdade.
            const bg = lc.Estilo.rgb(est.cor_fundo);
            for (0..nb) |i| px[i * 4 ..][0..4].* = .{ bg[0], bg[1], bg[2], 255 };
            const alfa = zerado(nb) orelse {
                alloc.free(px);
                return null;
            };
            defer alloc.free(alfa);
            const margem = @max(6, wf * 0.055);
            bloco(l, texto, &b.ajuste, margem, wf - 2 * margem, b.topo, b.linha_h, est.alinhamento, alfa, w, b.altura);
            pintar(l, px, alfa, w, b.altura, est, w, h);
            return .{ .px = px, .w = w, .h = b.altura, .barra = b.altura, .barra_embaixo = est.barra_embaixo };
        },
        .recorte => {
            const rc = lc.recorteEst(w, h, texto, lc.alvoRecorte(p.ponta, w, h, est.barra_embaixo), est.*, m);
            const px = zerado(n * 4) orelse return null;
            lc.pintarRecorte(px, w, h, &rc, est.*);
            if (rc.ajuste.quebra.n > 0) {
                const alfa = zerado(n) orelse {
                    alloc.free(px);
                    return null;
                };
                defer alloc.free(alfa);
                const a = &rc.ajuste;
                const y0 = if (est.barra_embaixo) hf - rc.arco_h + (rc.arco_h - a.altura) * 0.55 else rc.topo;
                bloco(l, texto, a, rc.margem_x, wf - 2 * rc.margem_x, y0, rc.linha_h, est.alinhamento, alfa, w, h);
                pintar(l, px, alfa, w, h, est, w, h);
            }
            // A ponta como se vê (embaixo, o recorte vira de cabeça para baixo).
            const b0 = rc.cauda.p0;
            return .{ .px = px, .w = w, .h = h, .cauda_norm = .{
                .{ b0.x / wf, if (est.barra_embaixo) (hf - b0.y) / hf else b0.y / hf },
                lc.pontaRecorteNaTela(&rc, w, h, est.barra_embaixo),
            } };
        },
        .balao => {
            const alvo: lc.Ponto = .{ .x = p.ponta[0] * wf, .y = p.ponta[1] * hf };
            const b = lc.balaoEx(w, h, texto, alvo, p.balao_pos, est.*, m);
            if (b.ajuste.quebra.n == 0 or lc.maisLarga(texto, &b.ajuste, m) <= 0) return null;
            const px = zerado(n * 4) orelse return null;
            const alfa = zerado(n) orelse {
                alloc.free(px);
                return null;
            };
            defer alloc.free(alfa);
            lc.pintarBalaoEstilo(px, w, h, &b, est.*);
            bloco(l, texto, &b.ajuste, b.caixa.x + b.pad_x, @max(b.caixa.w - 2 * b.pad_x, 1), b.topo, b.linha_h, est.alinhamento, alfa, w, h);
            pintar(l, px, alfa, w, h, est, w, h);
            const bm: lc.Ponto = .{ .x = (b.cauda[0].x + b.cauda[1].x) / 2, .y = (b.cauda[0].y + b.cauda[1].y) / 2 };
            return .{
                .px = px,
                .w = w,
                .h = h,
                .caixa_norm = .{ b.caixa.x / wf, b.caixa.y / hf, b.caixa.w / wf, b.caixa.h / hf },
                .cauda_norm = .{ .{ bm.x / wf, bm.y / hf }, .{ b.cauda[2].x / wf, b.cauda[2].y / hf } },
            };
        },
        .impact => {
            const baixo = aplicarTexto(&tb2, pj.sliceDe(&p.texto_baixo), est.maiusculas);
            if (texto.len == 0 and baixo.len == 0) return null;
            const margem = @max(8, wf * 0.05);
            const max_w = wf - 2 * margem;
            const k = std.math.clamp(est.escala_fonte, 0.5, 2.0);
            const ent = std.math.clamp(est.entrelinha, 0.9, 1.6);
            const px_max = std.math.clamp(wf / 8.0 * k, 14, 110 * @max(1, lc.fatorLado(w, h)));
            const px_min = @min(px_max, @max(11, wf / 24.0 * @min(k, 1.0)));
            const max_h = @max(hf * 0.34, px_min * ent * 2);
            const borda = @max(6, hf * 0.035 * std.math.clamp(est.respiro, 0.5, 1.8));
            const px = zerado(n * 4) orelse return null;
            const alfa = zerado(n) orelse {
                alloc.free(px);
                return null;
            };
            defer alloc.free(alfa);
            var desenhou = false;
            for ([_][]const u8{ texto, baixo }, 0..) |t, i| {
                if (t.len == 0) continue;
                const a = lc.ajustar(t, max_w, max_h, px_min, px_max, ent, m);
                if (a.quebra.n == 0 or lc.maisLarga(t, &a, m) <= 0) continue;
                desenhou = true;
                bloco(l, t, &a, margem, max_w, if (i == 0) borda else @max(6, hf - borda - a.altura), a.px * ent, est.alinhamento, alfa, w, h);
            }
            if (!desenhou) {
                alloc.free(px);
                return null;
            }
            pintar(l, px, alfa, w, h, est, w, h);
            return .{ .px = px, .w = w, .h = h };
        },
    }
}

// --- Um texto solto -------------------------------------------------------------------------

/// Um texto solto desenhado: a figura dele (RGBA direto) e onde o centro da caixa cai nela. A
/// posição na imagem fica de fora: arrastar não desenha de novo.
pub const Sprite = struct {
    px: []u8,
    w: u32,
    h: u32,
    /// A caixa do texto, em pixels da imagem (sem a folga do contorno e da sombra).
    caixa: [2]f32,
    fundo: bool,

    pub fn deinit(s: Sprite) void {
        alloc.free(s.px);
    }

    /// O canto de cima à esquerda da figura numa imagem w×h com o centro do texto em (x, y).
    pub fn canto(s: *const Sprite, x: f32, y: f32, w: u32, h: u32) [2]f32 {
        return .{
            x * @as(f32, @floatFromInt(w)) - @as(f32, @floatFromInt(s.w)) / 2,
            y * @as(f32, @floatFromInt(h)) - @as(f32, @floatFromInt(s.h)) / 2,
        };
    }
};

/// O texto solto `s` para uma imagem w×h. null = sem texto, ou sem fonte para as letras.
pub fn solto(l: *Letras, s: *const pj.Solto, w: u32, h: u32) ?Sprite {
    var tb: [lc.max_texto * 2 + 4]u8 = undefined;
    const texto = aplicarTexto(&tb, pj.sliceDe(&s.texto), s.est.maiusculas);
    if (texto.len == 0) return null;
    var lg = pj.lugarSolto(s, texto, w, h, l.medidor());
    if (lg.quebra.n == 0 or lg.caixa.w <= 2 * lg.pad[0] + 0.01) return null;
    const f = lc.fatorLado(w, h);
    const folga = @as(f32, @floatFromInt(lc.contornoPx(s.est.contorno, w, h))) + 4 * @max(f, 0.5) + 2;
    // Um texto enorme com muitas linhas passa da imagem: o que não aparece não é desenhado.
    const sw: u32 = @intFromFloat(std.math.clamp(@ceil(lg.caixa.w + 2 * folga), 1, @as(f32, @floatFromInt(w)) * 3));
    const sh: u32 = @intFromFloat(std.math.clamp(@ceil(lg.caixa.h + 2 * folga), 1, @as(f32, @floatFromInt(h)) * 3));
    lg.caixa.x = (@as(f32, @floatFromInt(sw)) - lg.caixa.w) / 2;
    lg.caixa.y = (@as(f32, @floatFromInt(sh)) - lg.caixa.h) / 2;
    const n = @as(usize, sw) * sh;
    const px = zerado(n * 4) orelse return null;
    const alfa = zerado(n) orelse {
        alloc.free(px);
        return null;
    };
    defer alloc.free(alfa);
    if (s.fundo) pj.pintarCaixa(px, sw, sh, lg.caixa, @min(lg.px * 0.28, lg.caixa.h / 2), lc.Estilo.rgb(s.est.cor_fundo), lc.alfaFundo(s.est));
    const a: lc.Ajuste = .{ .px = lg.px, .quebra = lg.quebra, .altura = 0 };
    bloco(l, texto, &a, lg.caixa.x + lg.pad[0], lg.caixa.w - 2 * lg.pad[0], lg.caixa.y + lg.pad[1], lg.linha_h, s.est.alinhamento, alfa, sw, sh);
    pintar(l, px, alfa, sw, sh, &s.est, w, h);
    return .{ .px = px, .w = sw, .h = sh, .caixa = .{ lg.caixa.w, lg.caixa.h }, .fundo = s.fundo };
}

// --- Tudo junto -----------------------------------------------------------------------------

/// As fontes de cada texto de um projeto: a 0 é a da legenda principal, a i+1 a do solto i.
pub const Conjunto = struct {
    fontes: [1 + pj.max_soltos]Fontes = @splat(.{}),
};

/// Tudo o que vai por cima de cada quadro, numa imagem w×h: a camada inteira (com a barra,
/// se há) dos textos que aparecem naquele instante, e quais pixels ela cobre.
pub const Cena = struct {
    w: u32,
    h: u32,
    barra: u32 = 0,
    barra_embaixo: bool = false,
    cor_barra: [3]u8 = .{ 255, 255, 255 },
    modo: lc.Modo,
    principal: ?Camada = null,
    sprites: [pj.max_soltos]?Sprite = @splat(null),
    pos: [pj.max_soltos][2]f32 = @splat(.{ 0, 0 }),
    /// w × (h + barra), RGBA direto, dos textos em `vis`.
    total: []u8 = &.{},
    mascara: []u8 = &.{},
    vis: ?u8 = null,

    /// `faltou`: havia texto e nenhuma fonte com as letras dele.
    pub fn montar(p: *const pj.Projeto, conj: *const Conjunto, w: u32, h: u32) !Cena {
        var cn: Cena = .{ .w = w, .h = h, .modo = p.modo };
        errdefer cn.deinit();
        if (p.modo != .nenhum) {
            const fs = &conj.fontes[0];
            const l = Letras.abrir(fs) orelse return error.SemFonte;
            defer l.fechar();
            cn.principal = principal(l, p, fs.pesoUnico(), w, h);
            if (cn.principal) |*cm| {
                cn.barra = cm.barra;
                cn.barra_embaixo = cm.barra_embaixo;
                cn.cor_barra = lc.Estilo.rgb(p.estilo.cor_fundo);
            }
        }
        for (p.lista(), 0..) |*s, i| {
            if (pj.sliceDe(&s.texto).len == 0) continue;
            const l = Letras.abrir(&conj.fontes[i + 1]) orelse return error.SemFonte;
            defer l.fechar();
            cn.sprites[i] = solto(l, s, w, h);
            cn.pos[i] = .{ s.x, s.y };
        }
        const n = @as(usize, w) * cn.altura();
        cn.total = try alloc.alloc(u8, n * 4);
        cn.mascara = try alloc.alloc(u8, n);
        return cn;
    }

    pub fn deinit(cn: *Cena) void {
        if (cn.principal) |cm| cm.deinit();
        for (cn.sprites) |s| if (s) |x| x.deinit();
        if (cn.total.len > 0) alloc.free(cn.total);
        if (cn.mascara.len > 0) alloc.free(cn.mascara);
        cn.principal = null;
        cn.sprites = @splat(null);
        cn.total = &.{};
        cn.mascara = &.{};
    }

    pub fn altura(cn: *const Cena) u32 {
        return cn.h + cn.barra;
    }

    /// Deixa `total` e `mascara` com os textos de `vis` (pj.visiveis). Só refaz quando muda.
    pub fn preparar(cn: *Cena, vis: u8) void {
        if (cn.vis == vis) return;
        cn.vis = vis;
        @memset(cn.total, 0);
        @memset(cn.mascara, 0);
        const nb = @as(usize, cn.w) * cn.barra;
        const ni = @as(usize, cn.w) * cn.h;
        if (nb > 0) {
            // Fora do tempo do texto a barra continua (a imagem não muda de tamanho), vazia.
            const ini: usize = if (cn.barra_embaixo) ni else 0;
            if (vis & 1 != 0) {
                @memcpy(cn.total[ini * 4 ..][0 .. nb * 4], cn.principal.?.px[0 .. nb * 4]);
            } else for (0..nb) |i| {
                cn.total[(ini + i) * 4 ..][0..4].* = .{ cn.cor_barra[0], cn.cor_barra[1], cn.cor_barra[2], 255 };
            }
            @memset(cn.mascara[ini..][0..nb], 1);
        } else if (vis & 1 != 0) if (cn.principal) |cm| {
            @memcpy(cn.total[0 .. ni * 4], cm.px[0 .. ni * 4]);
            // No balão e no recorte só o que é opaco; nas letras em cima da imagem, a borda também.
            const min: u8 = if (cn.modo == .impact) 201 else 255;
            for (cn.mascara[0..ni], 0..) |*o, i| o.* = @intFromBool(cm.px[i * 4 + 3] >= min);
        };
        const y0: f32 = @floatFromInt(if (cn.barra_embaixo) 0 else cn.barra);
        for (&cn.sprites, 0..) |*sp, i| if (sp.*) |*s| {
            if (vis & (@as(u8, 2) << @intCast(i)) == 0) continue;
            const c0 = s.canto(cn.pos[i][0], cn.pos[i][1], cn.w, cn.h);
            const x: i32 = @intFromFloat(@round(c0[0]));
            const y: i32 = @intFromFloat(@round(c0[1] + y0));
            pj.juntar(cn.total, cn.w, cn.altura(), s.px, s.w, s.h, x, y);
            const min: u8 = if (s.fundo) 255 else 201;
            for (0..s.h) |sy| {
                const ty = @as(i64, y) + @as(i64, @intCast(sy));
                if (ty < 0 or ty >= cn.altura()) continue;
                for (0..s.w) |sx| {
                    const tx = @as(i64, x) + @as(i64, @intCast(sx));
                    if (tx < 0 or tx >= cn.w or s.px[(sy * s.w + sx) * 4 + 3] < min) continue;
                    cn.mascara[@as(usize, @intCast(ty)) * cn.w + @as(usize, @intCast(tx))] = 1;
                }
            }
        };
    }

    /// O quadro `quadro` (w×h, já cortado e girado; `bpp` 4 ou 3) com os textos de agora, em
    /// `out` (w × altura).
    pub fn compor(cn: *const Cena, out: []u8, quadro: []const u8, bpp: u8, est: *const lc.Estilo, idx: u32) void {
        // O espelho já foi feito no recorte da imagem (pj.orientar).
        var e = est.*;
        e.espelhar = false;
        e.espelhar_v = false;
        const nb = @as(usize, cn.w) * cn.barra * 4;
        const ni = @as(usize, cn.w) * cn.h * 4;
        const barra_px = if (cn.barra_embaixo) cn.total[ni..][0..nb] else cn.total[0..nb];
        const camada = if (cn.barra_embaixo) cn.total[0..ni] else cn.total[nb..][0..ni];
        lc.comporQuadroBpp(out, quadro, bpp, cn.w, cn.h, barra_px, cn.barra, cn.barra_embaixo, camada, e, idx);
    }
};
