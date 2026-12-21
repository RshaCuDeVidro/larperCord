//! Legenda nos GIFs: o botão "Aa" de cada GIF do seletor (ui/gif_picker.zig) abre esta
//! janela. A legenda vai numa barra branca em cima do GIF, com o texto preto centrado numa
//! fonte condensada e pesada (a do sistema: Impact, Anton, Oswald… ou a sans condensada em
//! negrito; ui/fonts.zig `legendaFontes`), quebrado na largura e no maior tamanho que cabe;
//! ou num balão de fala branco no alto, com a ponta para onde a pessoa clicar no GIF. As
//! contas (quebra, tamanho, balão, junção) são de core/legenda_gif.zig; as letras, do
//! FreeType (src/ui/font_metrics.cpp), no tamanho do GIF que sai.
//!
//! O GIF vem do site dos GIFs pelo caminho das imagens (domínios permitidos, proxy, a opção
//! "Animar GIFs do Tenor e do Giphy"): o GIF ou o WebP inteiro quando o site manda um (o
//! `gif_src`), senão o que anima no seletor. Só em MP4 (um favorito antigo, por exemplo),
//! precisa do FFmpeg do sistema; sem ele, a janela diz e Enviar fica apagado.
//!
//! Enviar faz um GIF de verdade (core/gif_escrita.zig), que toca em qualquer lugar, numa
//! thread só (nunca na da interface), com o andamento na janela; Cancelar para. Passando
//! do limite de envio (10 MB, o de quem não tem Nitro), diminui a imagem e depois perde
//! quadros, e o aviso diz o que mudou. O arquivo vai para a pasta temporária nossa e sobe
//! pelo envio comum de anexos (app.zig `pumpCaptionGif`), no canal aberto, como resposta se
//! a caixa estava respondendo; o seletor fecha como quando se escolhe um GIF.
//!
//! A prévia é o GIF animado do seletor (o cache das imagens) com a legenda por cima, na
//! textura dela, desenhada como vai sair. Um GIF que só existe em vídeo mostra o primeiro
//! quadro.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const popup = @import("popup.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const images = @import("images.zig");
const state = @import("state.zig");
const fonts = @import("fonts.zig");
const anim = @import("anim.zig");
const sys = @import("../platform/sys.zig");
const platform = @import("../platform/window.zig");
const temporarios = @import("../platform/temporarios.zig");
const ffmpeg = @import("../platform/ffmpeg.zig");
const media_url = @import("../net/media_url.zig");
const lc = @import("../core/legenda_gif.zig");
const ge = @import("../core/gif_escrita.zig");
const envio = @import("../core/envio.zig");
const resample = @import("../core/resample.zig");
const types = @import("../core/types.zig");
const Id = types.Id;

const alloc = std.heap.c_allocator;

/// O limite de envio de um arquivo (o mesmo das outras partes do app).
pub const limite: u64 = envio.max_upload;

/// Dá para legendar aqui (no navegador não há threads nem o download dos GIFs).
pub fn disponivel() bool {
    return !sys.web;
}

// --- As letras (FreeType, src/ui/font_metrics.cpp) ------------------------------------------

extern fn larper_tt_novo() ?*anyopaque;
extern fn larper_tt_fim(t: ?*anyopaque) void;
extern fn larper_tt_face(t: *anyopaque, data: *const anyopaque, size: c_long, index: c_int, engrossar: bool) c_int;
extern fn larper_tt_tamanho(t: *anyopaque, px: f32) void;
extern fn larper_tt_letra(t: *anyopaque, cp: c_uint, gid: *c_uint) c_int;
extern fn larper_tt_avanco(t: *anyopaque, f: c_int, gid: c_uint) f32;
extern fn larper_tt_kern(t: *anyopaque, f: c_int, a: c_uint, b: c_uint) f32;
extern fn larper_tt_linha(t: *anyopaque, asc: *f32, desc: *f32) void;
extern fn larper_tt_desenha(t: *anyopaque, f: c_int, gid: c_uint, x: f32, base: f32, alfa: [*]u8, w: c_int, h: c_int) bool;

const max_fontes = 16;

/// As fontes da legenda (dados mapeados por ui/fonts.zig, que duram até o app fechar).
const Fontes = struct {
    lista: [max_fontes]fonts.FonteLegenda = undefined,
    n: usize = 0,
};

/// Uma biblioteca do FreeType com as faces, só para quem abriu (cada thread a sua).
const Letras = struct {
    tt: *anyopaque,

    fn abrir(fs: *const Fontes) ?Letras {
        const tt = larper_tt_novo() orelse return null;
        var ok = false;
        for (fs.lista[0..fs.n]) |f| {
            if (larper_tt_face(tt, f.data.ptr, @intCast(f.data.len), f.index, f.engrossar) >= 0) ok = true;
        }
        if (!ok) {
            larper_tt_fim(tt);
            return null;
        }
        return .{ .tt = tt };
    }

    fn fechar(l: Letras) void {
        larper_tt_fim(l.tt);
    }

    /// Passa por cada letra que alguma fonte tem: a face, o número dela e onde ela começa.
    fn cada(tt: *anyopaque, texto: []const u8, px: f32, ctx: anytype, comptime f: fn (@TypeOf(ctx), c_int, c_uint, f32) void) f32 {
        larper_tt_tamanho(tt, px);
        var x: f32 = 0;
        var prev_f: c_int = -1;
        var prev_g: c_uint = 0;
        var it = std.unicode.Utf8View.initUnchecked(texto).iterator();
        while (it.nextCodepoint()) |cp| {
            var g: c_uint = 0;
            const face = larper_tt_letra(tt, cp, &g);
            if (face < 0) {
                prev_f = -1;
                continue;
            }
            if (prev_f == face) x += larper_tt_kern(tt, face, prev_g, g);
            f(ctx, face, g, x);
            x += larper_tt_avanco(tt, face, g);
            prev_f = face;
            prev_g = g;
        }
        return x;
    }

    fn largura(ctx: *anyopaque, texto: []const u8, px: f32) f32 {
        const Nada = struct {
            fn f(_: void, _: c_int, _: c_uint, _: f32) void {}
        };
        return cada(ctx, texto, px, {}, Nada.f);
    }

    fn medidor(l: Letras) lc.Medidor {
        return .{ .ctx = l.tt, .largura = largura };
    }

    /// Uma linha com o começo em `x0` e a linha de base em `base`, na cobertura `alfa`.
    fn linha(l: Letras, texto: []const u8, px: f32, x0: f32, base: f32, alfa: []u8, w: u32, h: u32) void {
        const Alvo = struct {
            tt: *anyopaque,
            x0: f32,
            base: f32,
            alfa: []u8,
            w: u32,
            h: u32,
            fn f(a: *const @This(), face: c_int, g: c_uint, x: f32) void {
                _ = larper_tt_desenha(a.tt, face, g, a.x0 + x, a.base, a.alfa.ptr, @intCast(a.w), @intCast(a.h));
            }
        };
        const alvo: Alvo = .{ .tt = l.tt, .x0 = x0, .base = base, .alfa = alfa, .w = w, .h = h };
        _ = cada(l.tt, texto, px, &alvo, Alvo.f);
    }

    /// A linha de base de uma linha que começa em `topo` e tem `linha_h` de altura: o texto
    /// (da subida à descida da fonte) centrado nela.
    fn baseDaLinha(l: Letras, topo: f32, linha_h: f32, px: f32) f32 {
        larper_tt_tamanho(l.tt, px);
        var asc: f32 = 0;
        var desc: f32 = 0;
        larper_tt_linha(l.tt, &asc, &desc);
        return topo + (linha_h - (asc - desc)) / 2 + asc;
    }
};

// --- A legenda desenhada --------------------------------------------------------------------

/// A legenda pronta para juntar com cada quadro: no meme, a barra (w × barra, opaca); nos
/// outros modos, a camada do tamanho do GIF (alfa direto) e quais pixels ela cobre.
const Camada = struct {
    px: []u8,
    w: u32,
    h: u32,
    barra: u32,
    barra_embaixo: bool = false,
    mascara: []u8 = &.{},
    /// Caixa do balão normalizada (x, y, w, h em 0..1) para arrastar o próprio balão.
    caixa_norm: [4]f32 = .{ 0, 0, 0, 0 },
    /// A ponta como saiu (o meio da base e a ponta, de 0 a 1 como se vê), no balão e no
    /// recorte: a marca na prévia fica onde a ponta está.
    cauda_norm: ?[2][2]f32 = null,
    /// O clique e a posição do balão com que ela foi feita (arrastando, a camada atrasa um
    /// pouco e a prévia desenha por cima o que mudou).
    ponta_usada: [2]f32 = .{ 0, 0 },
    pos_usada: ?[2]f32 = null,

    fn deinit(cm: Camada) void {
        alloc.free(cm.px);
        if (cm.mascara.len > 0) alloc.free(cm.mascara);
    }
};

fn aplicarTexto(buf: *[lc.max_texto * 2 + 4]u8, src: []const u8, maiusculas: bool) []const u8 {
    if (!maiusculas) return src;
    return lc.paraMaiusculas(buf, src);
}

/// A legenda para um GIF w×h usando `l` já aberto (evita reabrir o FreeType a cada tecla).
/// `est` é o estilo `lc.efetivo` (o mesmo na prévia e no GIF).
fn fazerCamadaCom(l: Letras, modo: lc.Modo, texto_raw: []const u8, baixo_raw: []const u8, w: u32, h: u32, ponta: [2]f32, balao_pos: ?[2]f32, est: lc.Estilo) ?Camada {
    var cm = fazerCamadaSo(l, modo, texto_raw, baixo_raw, w, h, ponta, balao_pos, est) orelse return null;
    cm.ponta_usada = ponta;
    cm.pos_usada = balao_pos;
    return cm;
}

fn fazerCamadaSo(l: Letras, modo: lc.Modo, texto_raw: []const u8, baixo_raw: []const u8, w: u32, h: u32, ponta: [2]f32, balao_pos: ?[2]f32, est: lc.Estilo) ?Camada {
    const m = l.medidor();
    var tb1: [lc.max_texto * 2 + 4]u8 = undefined;
    var tb2: [lc.max_texto * 2 + 4]u8 = undefined;
    const texto = aplicarTexto(&tb1, texto_raw, est.maiusculas);
    const baixo = aplicarTexto(&tb2, baixo_raw, est.maiusculas);
    const cor_txt = lc.Estilo.rgb(est.cor_texto);
    const cor_bg = lc.Estilo.rgb(est.cor_fundo);
    const cor_brd = lc.Estilo.rgb(est.cor_borda);
    const wf: f32 = @floatFromInt(w);
    const hf: f32 = @floatFromInt(h);

    switch (modo) {
        .meme => {
            const b = lc.barraComEstilo(w, h, texto, est, m);
            if (b.altura == 0 or lc.maisLarga(texto, &b.ajuste, m) <= 0) return null;
            const n = @as(usize, w) * b.altura;
            const px = alloc.alloc(u8, n * 4) catch return null;
            // A barra fica fora da imagem: sai inteira (lc.efetivo), e as letras por cima dela
            // ficam com a borda suave de verdade.
            const bg_a = lc.alfaFundo(est);
            for (0..n) |i| {
                px[i * 4 + 0] = cor_bg[0];
                px[i * 4 + 1] = cor_bg[1];
                px[i * 4 + 2] = cor_bg[2];
                px[i * 4 + 3] = bg_a;
            }
            const alfa = alloc.alloc(u8, n) catch {
                alloc.free(px);
                return null;
            };
            defer alloc.free(alfa);
            @memset(alfa, 0);
            const margem = @max(6, wf * 0.055);
            const a = &b.ajuste;
            for (a.quebra.slice(), 0..) |ln, i| {
                const t = texto[ln.ini..ln.fim];
                const lw = Letras.largura(l.tt, t, a.px);
                const topo = b.topo + @as(f32, @floatFromInt(i)) * b.linha_h;
                const lx = lc.alinharX(margem, wf - 2 * margem, lw, est.alinhamento);
                l.linha(t, a.px, lx, l.baseDaLinha(topo, b.linha_h, a.px), alfa, w, b.altura);
            }
            lc.pintarTextoCorEx(px, alfa, w, b.altura, cor_txt, cor_brd, est.contorno, est.sombra_texto);
            return .{ .px = px, .w = w, .h = b.altura, .barra = b.altura, .barra_embaixo = est.barra_embaixo };
        },
        .recorte => {
            const rc = lc.recorteEst(w, h, texto, lc.alvoRecorte(ponta, w, h, est.barra_embaixo), est, m);
            const n = @as(usize, w) * h;
            const px = alloc.alloc(u8, n * 4) catch return null;
            @memset(px, 0);
            lc.pintarRecorte(px, w, h, &rc, est);
            if (rc.ajuste.quebra.n > 0) {
                const alfa = alloc.alloc(u8, n) catch {
                    alloc.free(px);
                    return null;
                };
                defer alloc.free(alfa);
                @memset(alfa, 0);
                const a = &rc.ajuste;
                const y_start = if (est.barra_embaixo) hf - rc.arco_h + (rc.arco_h - a.altura) * 0.55 else rc.topo;
                for (a.quebra.slice(), 0..) |ln, i| {
                    const t = texto[ln.ini..ln.fim];
                    const lw = Letras.largura(l.tt, t, a.px);
                    const topo = y_start + @as(f32, @floatFromInt(i)) * rc.linha_h;
                    const lx = lc.alinharX(rc.margem_x, wf - 2 * rc.margem_x, lw, est.alinhamento);
                    l.linha(t, a.px, lx, l.baseDaLinha(topo, rc.linha_h, a.px), alfa, w, h);
                }
                lc.pintarTextoCorEx(px, alfa, w, h, cor_txt, cor_brd, est.contorno, est.sombra_texto);
            }
            const mascara = alloc.alloc(u8, n) catch {
                alloc.free(px);
                return null;
            };
            for (mascara, 0..) |*o, i| o.* = @intFromBool(px[i * 4 + 3] == 255);
            // A ponta como se vê (embaixo, o recorte vira de cabeça para baixo).
            const b0 = rc.cauda.p0;
            const cauda_norm: [2][2]f32 = .{
                .{ b0.x / wf, if (est.barra_embaixo) (hf - b0.y) / hf else b0.y / hf },
                lc.pontaRecorteNaTela(&rc, w, h, est.barra_embaixo),
            };
            return .{ .px = px, .w = w, .h = h, .barra = 0, .mascara = mascara, .cauda_norm = cauda_norm };
        },
        .balao => {
            const alvo: lc.Ponto = .{ .x = ponta[0] * wf, .y = ponta[1] * hf };
            const b = lc.balaoEx(w, h, texto, alvo, balao_pos, est, m);
            if (b.ajuste.quebra.n == 0 or lc.maisLarga(texto, &b.ajuste, m) <= 0) return null;
            const n = @as(usize, w) * h;
            const px = alloc.alloc(u8, n * 4) catch return null;
            @memset(px, 0);
            const alfa = alloc.alloc(u8, n) catch {
                alloc.free(px);
                return null;
            };
            defer alloc.free(alfa);
            @memset(alfa, 0);
            lc.pintarBalaoEstilo(px, w, h, &b, est);
            const a = &b.ajuste;
            const pad_x = b.pad_x;
            for (a.quebra.slice(), 0..) |ln, i| {
                const t = texto[ln.ini..ln.fim];
                const lw = Letras.largura(l.tt, t, a.px);
                const topo = b.topo + @as(f32, @floatFromInt(i)) * b.linha_h;
                const lx = lc.alinharX(b.caixa.x + pad_x, @max(b.caixa.w - 2 * pad_x, 1), lw, est.alinhamento);
                l.linha(t, a.px, lx, l.baseDaLinha(topo, b.linha_h, a.px), alfa, w, h);
            }
            lc.pintarTextoCorEx(px, alfa, w, h, cor_txt, cor_brd, est.contorno, est.sombra_texto);
            const mascara = alloc.alloc(u8, n) catch {
                alloc.free(px);
                return null;
            };
            for (mascara, 0..) |*o, i| o.* = @intFromBool(px[i * 4 + 3] == 255);
            const bm: lc.Ponto = .{ .x = (b.cauda[0].x + b.cauda[1].x) / 2, .y = (b.cauda[0].y + b.cauda[1].y) / 2 };
            return .{
                .px = px,
                .w = w,
                .h = h,
                .barra = 0,
                .mascara = mascara,
                .caixa_norm = .{ b.caixa.x / wf, b.caixa.y / hf, b.caixa.w / wf, b.caixa.h / hf },
                .cauda_norm = .{ .{ bm.x / wf, bm.y / hf }, .{ b.cauda[2].x / wf, b.cauda[2].y / hf } },
            };
        },
        .impact => {
            if (texto.len == 0 and baixo.len == 0) return null;
            const n = @as(usize, w) * h;
            const px = alloc.alloc(u8, n * 4) catch return null;
            @memset(px, 0);
            const alfa = alloc.alloc(u8, n) catch {
                alloc.free(px);
                return null;
            };
            defer alloc.free(alfa);
            @memset(alfa, 0);
            const margem = @max(8, wf * 0.05);
            const max_w = wf - 2 * margem;
            const k = std.math.clamp(est.escala_fonte, 0.5, 2.0);
            const ent = std.math.clamp(est.entrelinha, 0.9, 1.6);
            const px_max = std.math.clamp(wf / 8.0 * k, 14, 110);
            const px_min = @min(px_max, @max(11, wf / 24.0 * @min(k, 1.0)));
            const max_h = @max(hf * 0.34, px_min * ent * 2);
            var desenhou = false;
            if (texto.len > 0) {
                const a = lc.ajustar(texto, max_w, max_h, px_min, px_max, ent, m);
                if (a.quebra.n > 0 and lc.maisLarga(texto, &a, m) > 0) {
                    desenhou = true;
                    const lh = a.px * ent;
                    const y0 = @max(6, hf * 0.035 * std.math.clamp(est.respiro, 0.5, 1.8));
                    for (a.quebra.slice(), 0..) |ln, i| {
                        const t = texto[ln.ini..ln.fim];
                        const lw = Letras.largura(l.tt, t, a.px);
                        const lx = lc.alinharX(margem, max_w, lw, est.alinhamento);
                        l.linha(t, a.px, lx, l.baseDaLinha(y0 + @as(f32, @floatFromInt(i)) * lh, lh, a.px), alfa, w, h);
                    }
                }
            }
            if (baixo.len > 0) {
                const a = lc.ajustar(baixo, max_w, max_h, px_min, px_max, ent, m);
                if (a.quebra.n > 0 and lc.maisLarga(baixo, &a, m) > 0) {
                    desenhou = true;
                    const lh = a.px * ent;
                    const y0 = @max(6, hf - @max(6, hf * 0.035 * std.math.clamp(est.respiro, 0.5, 1.8)) - a.altura);
                    for (a.quebra.slice(), 0..) |ln, i| {
                        const t = baixo[ln.ini..ln.fim];
                        const lw = Letras.largura(l.tt, t, a.px);
                        const lx = lc.alinharX(margem, max_w, lw, est.alinhamento);
                        l.linha(t, a.px, lx, l.baseDaLinha(y0 + @as(f32, @floatFromInt(i)) * lh, lh, a.px), alfa, w, h);
                    }
                }
            }
            if (!desenhou) {
                alloc.free(px);
                return null;
            }
            const borda_px: u8 = if (est.contorno == 0) 0 else @min(@max(est.contorno, 1), 8);
            lc.pintarTextoCorEx(px, alfa, w, h, cor_txt, cor_brd, borda_px, est.sombra_texto);
            const mascara = alloc.alloc(u8, n) catch {
                alloc.free(px);
                return null;
            };
            for (mascara, 0..) |*o, i| o.* = @intFromBool(px[i * 4 + 3] > 200);
            return .{ .px = px, .w = w, .h = h, .barra = 0, .mascara = mascara };
        },
    }
}

// --- Os quadros do original -------------------------------------------------------------------

/// Quem recebe cada quadro do original (RGBA sw×sh, a memória é de quem decodifica) e quanto
/// ele dura. false = parar.
const Receptor = struct {
    ctx: *anyopaque,
    f: *const fn (ctx: *anyopaque, rgba: []const u8, sw: usize, sh: usize, ms: u32) bool,
};

/// Decodifica `bytes` (GIF, WebP, outra imagem, ou o vídeo com o FFmpeg) quadro a quadro,
/// sem o limite de tempo das imagens da conversa (quem recebe codifica enquanto isso).
/// Quantos quadros passaram.
fn porQuadros(bytes: []const u8, url: []const u8, video: bool, r: Receptor) u32 {
    var n: u32 = 0;
    if (std.mem.startsWith(u8, url, "demo:")) {
        const px = images.demoFrames(url, lc.lado_max, &stopping);
        defer px.deinit();
        for (px.frames) |f| {
            n += 1;
            if (!r.f(r.ctx, f.data, px.w, px.h, f.delay_ms)) break;
        }
        return n;
    }
    if (bytes.len < 12 or bytes.len > std.math.maxInt(c_int)) return 0;
    if (std.mem.startsWith(u8, bytes, "GIF8")) {
        if (!media_url.gifSizeAllowed(bytes)) return 0;
        const it = c.larper_gif_open(bytes.ptr, @intCast(bytes.len)) orelse return 0;
        defer c.larper_gif_close(it);
        var w: c_int = 0;
        var h: c_int = 0;
        var ms: c_int = 0;
        while (c.larper_gif_next(it, &w, &h, &ms)) |p| {
            if (stopping.load(.acquire) or w <= 0 or h <= 0) break;
            const sw: usize = @intCast(w);
            const sh: usize = @intCast(h);
            n += 1;
            if (!r.f(r.ctx, p[0 .. sw * sh * 4], sw, sh, images.gifDelay(ms))) break;
        }
        return n;
    }
    if (std.mem.eql(u8, bytes[0..4], "RIFF") and std.mem.eql(u8, bytes[8..12], "WEBP")) return webp(bytes, r);
    if (ffmpeg.looksLikeVideo(bytes)) {
        if (!video) return 0;
        const Ponte = struct {
            r: Receptor,
            n: u32 = 0,
            fn f(ctx: *anyopaque, rgba: []const u8, sw: usize, sh: usize, ms: u32) bool {
                const p: *@This() = @ptrCast(@alignCast(ctx));
                p.n += 1;
                return p.r.f(p.r.ctx, rgba, sw, sh, ms);
            }
        };
        var ponte: Ponte = .{ .r = r };
        const tap: images.Tap = .{ .ctx = &ponte, .frame = Ponte.f, .sem_prazo = true };
        const px = images.decodeFrames(bytes, lc.lado_max, &stopping, true, &tap);
        px.deinit();
        return ponte.n;
    }
    // Uma imagem parada (a prévia que sobrou): um quadro só.
    var w: c_int = 0;
    var h: c_int = 0;
    var comp: c_int = 0;
    if (c.stbi_info_from_memory(bytes.ptr, @intCast(bytes.len), &w, &h, &comp) == 0 or w <= 0 or h <= 0 or w > 8192 or h > 8192) return 0;
    const p = c.stbi_load_from_memory(bytes.ptr, @intCast(bytes.len), &w, &h, &comp, 4) orelse return 0;
    defer c.stbi_image_free(p);
    const sw: usize = @intCast(w);
    const sh: usize = @intCast(h);
    _ = r.f(r.ctx, p[0 .. sw * sh * 4], sw, sh, 1000);
    return 1;
}

fn webp(bytes: []const u8, r: Receptor) u32 {
    var feat: c.WebPBitstreamFeatures = undefined;
    if (c.WebPGetFeatures(bytes.ptr, bytes.len, &feat) != c.VP8_STATUS_OK) return 0;
    if (feat.width <= 0 or feat.height <= 0 or feat.width > 4096 or feat.height > 4096) return 0;
    if (feat.has_animation == 0) {
        var w: c_int = 0;
        var h: c_int = 0;
        const p = c.WebPDecodeRGBA(bytes.ptr, bytes.len, &w, &h) orelse return 0;
        defer c.WebPFree(p);
        const sw: usize = @intCast(w);
        const sh: usize = @intCast(h);
        _ = r.f(r.ctx, p[0 .. sw * sh * 4], sw, sh, 1000);
        return 1;
    }
    var opts: c.WebPAnimDecoderOptions = undefined;
    if (c.WebPAnimDecoderOptionsInit(&opts) == 0) return 0;
    opts.color_mode = c.MODE_RGBA;
    opts.use_threads = 0;
    const wd: c.WebPData = .{ .bytes = bytes.ptr, .size = bytes.len };
    const dec = c.WebPAnimDecoderNew(&wd, &opts) orelse return 0;
    defer c.WebPAnimDecoderDelete(dec);
    var info: c.WebPAnimInfo = undefined;
    if (c.WebPAnimDecoderGetInfo(dec, &info) == 0) return 0;
    if (info.canvas_width == 0 or info.canvas_height == 0 or info.canvas_width > 4096 or info.canvas_height > 4096) return 0;
    const cw: usize = info.canvas_width;
    const ch: usize = info.canvas_height;
    var n: u32 = 0;
    var last: c_int = 0;
    while (c.WebPAnimDecoderHasMoreFrames(dec) != 0) {
        if (stopping.load(.acquire)) break;
        var buf: [*c]u8 = null;
        var ts: c_int = 0;
        if (c.WebPAnimDecoderGetNext(dec, &buf, &ts) == 0 or buf == null) break;
        defer last = ts;
        n += 1;
        if (!r.f(r.ctx, buf[0 .. cw * ch * 4], cw, ch, images.gifDelay(ts -% last))) break;
    }
    return n;
}

/// Reduz (ou copia) um quadro para o tamanho do GIF que sai.
fn reduzir(src: []const u8, sw: usize, sh: usize, dst: []u8, dw: usize, dh: usize) void {
    if (sw == dw and sh == dh) {
        @memcpy(dst[0 .. dw * dh * 4], src[0 .. sw * sh * 4]);
        return;
    }
    resample.bicubic(alloc, src[0 .. sw * sh * 4], sw, sh, dst[0 .. dw * dh * 4], dw, dh) catch images.resize(src[0 .. sw * sh * 4], sw, sh, dst, dw, dh);
}

// --- A thread -----------------------------------------------------------------------------

var wake_type: u32 = 0;

pub fn init(wake: u32) void {
    wake_type = wake;
}

/// Os textos (o endereço do original e as legendas) vão no `pedido`, que tem um dono só.
const Abrir = struct {
    /// Só em vídeo (pela extensão): precisa do FFmpeg e de vir de um site conhecido.
    video: bool,
};

const Fazer = struct {
    modo: lc.Modo,
    ponta: [2]f32,
    balao_pos: ?[2]f32,
    estilo: lc.Estilo,
    fontes: Fontes,
    base: [2]u32,
    total: u32,
    gif: bool,
    nome: [48]u8,
    nome_len: usize,
};

const Job = union(enum) { abrir: Abrir, fazer: Fazer };

/// Um quadro leve decodificado na resolução da prévia (até 320px) para animar ao vivo
/// velocidade, reverso, vai-e-volta e filtros sem travar nem congelar no primeiro quadro.
const PreviaQuadro = struct {
    rgba: []u8,
    ms: u32,
};

/// O que a thread achou do original.
const Aberto = struct {
    ok: bool = false,
    sem_ffmpeg: bool = false,
    w: u32 = 0,
    h: u32 = 0,
    total: u32 = 0,
    /// O que ficou de fora do original (passou dos 30 s ou dos 900 quadros).
    corte: lc.Corte = .nenhum,
    /// O primeiro quadro no tamanho base (RGBA), reserva caso `previa` esteja vazia.
    primeiro: ?[]u8 = null,
    base: [2]u32 = .{ 0, 0 },
    /// Sequência leve para prévia ao vivo de todos os efeitos.
    prev_w: u32 = 0,
    prev_h: u32 = 0,
    previa: []PreviaQuadro = &.{},
    /// GIF de verdade (as cores dele não variam parado; WebP e vídeo variam um pouco).
    gif: bool = false,

    fn free(a: *Aberto) void {
        if (a.primeiro) |p| alloc.free(p);
        for (a.previa) |q| alloc.free(q.rgba);
        if (a.previa.len > 0) alloc.free(a.previa);
        a.* = .{};
    }
};

const Feito = struct {
    path: ?[:0]u8 = null,
    size: u64 = 0,
    w: u32 = 0,
    h: u32 = 0,
    plano: lc.Plano = .{},
    grande: bool = false,
    /// No reverso e no vai-e-volta, até onde do original (ms) coube na memória, se não
    /// coube tudo.
    cortou_ms: ?u64 = null,
};

// A thread lê `job` e `pedido` e escreve o resultado antes de `done`; a da interface só
// mexe neles depois de `done` (e `fonte` fica com a thread enquanto ela roda).
var thread: ?*c.SDL_Thread = null;
var job: Job = .{ .abrir = .{ .video = false } };
/// Os textos do trabalho de agora: a vaga é a única dona (lc.entregar).
var pedido: lc.Pedido = .{};
var done: std.atomic.Value(bool) = .init(false);
var stopping: std.atomic.Value(bool) = .init(false);
/// Andamento da passada de agora (0 a 1000) e qual passada (0 = a primeira).
var progresso: std.atomic.Value(u32) = .init(0);
var passada: std.atomic.Value(u32) = .init(0);
var res_aberto: Aberto = .{};
var res_feito: Feito = .{};
/// O arquivo do original, baixado uma vez (a thread que abre escreve; a que faz lê).
var fonte: std.ArrayList(u8) = .empty;
var fonte_video = false;

/// Começa o trabalho `j` com os textos de `p`. `p` passa para a vaga da thread e fica vazio,
/// dando certo ou não: quem chama nunca solta (antes, quando a thread não nascia, os textos
/// eram soltos aqui e de novo por quem chamou).
fn start(j: Job, p: *lc.Pedido) bool {
    const Criar = struct {
        fn f(_: void) bool {
            thread = c.SDL_CreateThread(work, "legenda-gif", null);
            if (thread == null) std.log.warn("não consegui criar a thread da legenda dos GIFs", .{});
            return thread != null;
        }
    };
    const ocupada = thread != null;
    if (!ocupada) {
        job = j;
        done.store(false, .release);
        stopping.store(false, .release);
        progresso.store(0, .release);
        passada.store(0, .release);
    }
    return lc.entregar(alloc, &pedido, p, ocupada, {}, Criar.f);
}

fn freeJob() void {
    pedido.soltar(alloc);
    job = .{ .abrir = .{ .video = false } };
}

/// Para a thread e espera (o diálogo fechou, o app vai fechar). O que ela fez vai embora.
fn parar() void {
    const t = thread orelse return;
    stopping.store(true, .release);
    c.SDL_WaitThread(t, null);
    thread = null;
    freeJob();
    limparResultados();
}

fn limparResultados() void {
    res_aberto.free();
    if (res_feito.path) |p| {
        temporarios.apagar(p);
        alloc.free(p);
    }
    res_feito = .{};
}

/// Só o QA: segura a thread antes de começar a fazer o GIF (até soltar ou parar), para o
/// QA ver a janela fazendo e mexer nela nesse meio-tempo.
pub var qa_segurar: std.atomic.Value(bool) = .init(false);

fn work(_: ?*anyopaque) callconv(.c) c_int {
    // Nunca disputa a CPU com a interface.
    _ = c.SDL_SetCurrentThreadPriority(c.SDL_THREAD_PRIORITY_LOW);
    switch (job) {
        .abrir => |a| res_aberto = abrirFonte(pedido.url, a),
        .fazer => |f| {
            while (qa_segurar.load(.acquire) and !stopping.load(.acquire)) c.SDL_Delay(5);
            res_feito = fazerGif(&f);
        },
    }
    done.store(true, .release);
    platform.Window.wake(wake_type, .media);
    return 0;
}

/// Baixa o original e passa por ele uma vez: o tamanho, quantos quadros entram e o
/// primeiro (a prévia de um vídeo e a conta do andamento).
fn abrirFonte(url: []const u8, a: Abrir) Aberto {
    fonte.clearRetainingCapacity();
    fonte_video = false;
    const demo = std.mem.startsWith(u8, url, "demo:");
    if (!demo) {
        var allow_video = a.video;
        if (a.video) {
            if (!lc.videoPermitido(url)) return .{};
            if (!(ffmpeg.known() orelse ffmpeg.tem())) return .{ .sem_ffmpeg = true };
        }
        var curl: ?*c.CURL = null;
        defer if (curl) |h| c.curl_easy_cleanup(h);
        if (!images.cachedSource(url, &fonte)) {
            fonte.clearRetainingCapacity();
            if (!images.downloadSource(&curl, url, lc.lado_max, &fonte, &stopping, &allow_video)) return .{};
        }
        if (ffmpeg.looksLikeVideo(fonte.items)) {
            // A página antiga do Tenor só tinha o MP4 (allow_video veio de lá), ou o
            // endereço era de vídeo mesmo.
            if (!allow_video and !lc.videoPermitido(url)) return .{};
            if (!(ffmpeg.known() orelse ffmpeg.tem())) return .{ .sem_ffmpeg = true };
            fonte_video = true;
        }
    }
    const Amostra = lc.AmostraPrevia(PreviaQuadro);
    const Conta = struct {
        r: Aberto = .{},
        ms: u64 = 0,
        /// Os quadros da prévia espalhados pelo GIF inteiro (não só os primeiros).
        amostra: Amostra = Amostra.init(2),
        const max_prev_quadros: usize = 120;
        const max_prev_bytes: usize = 20 * 1024 * 1024;
        const prev_lado_max: u32 = 320;

        fn soltar(q: PreviaQuadro) void {
            alloc.free(q.rgba);
        }

        fn deinit(k: *@This()) void {
            k.amostra.deinit(alloc, soltar);
            if (k.r.primeiro) |p| alloc.free(p);
            k.r = .{};
        }

        fn f(ctx: *anyopaque, rgba: []const u8, sw: usize, sh: usize, ms: u32) bool {
            const k: *@This() = @ptrCast(@alignCast(ctx));
            if (k.r.total == 0) {
                k.r.w = @intCast(sw);
                k.r.h = @intCast(sh);
                k.r.base = lc.tamanhoBase(k.r.w, k.r.h);
                const bw: usize = k.r.base[0];
                const bh: usize = k.r.base[1];
                if (alloc.alloc(u8, bw * bh * 4)) |p| {
                    reduzir(rgba, sw, sh, p, bw, bh);
                    // O transparente como sai no GIF: branco.
                    lc.achatarSobreBranco(p);
                    k.r.primeiro = p;
                } else |_| {}
                const lado = @max(k.r.base[0], k.r.base[1]);
                if (lado > prev_lado_max) {
                    k.r.prev_w = @max(1, k.r.base[0] * prev_lado_max / lado);
                    k.r.prev_h = @max(1, k.r.base[1] * prev_lado_max / lado);
                } else {
                    k.r.prev_w = k.r.base[0];
                    k.r.prev_h = k.r.base[1];
                }
                const psz0 = @as(usize, k.r.prev_w) * k.r.prev_h * 4;
                k.amostra = Amostra.init(@min(max_prev_quadros, max_prev_bytes / @max(psz0, 1)));
            }
            const corte = lc.corteEm(k.r.total, k.ms);
            if (corte != .nenhum) {
                k.r.corte = corte;
                return false;
            }
            const pw: usize = k.r.prev_w;
            const ph: usize = k.r.prev_h;
            const psz = pw * ph * 4;
            const dur = @max(ms, 20);
            if (psz > 0 and k.amostra.chega(dur, soltar)) {
                if (alloc.alloc(u8, psz)) |pb| {
                    if (sw == pw and sh == ph) {
                        @memcpy(pb, rgba[0..psz]);
                    } else {
                        images.resize(rgba[0 .. sw * sh * 4], sw, sh, pb, pw, ph);
                    }
                    lc.achatarSobreBranco(pb);
                    k.amostra.por(alloc, .{ .rgba = pb, .ms = dur }) catch {
                        alloc.free(pb);
                        k.amostra.somar(dur);
                    };
                } else |_| k.amostra.somar(dur);
            }
            k.r.total += 1;
            k.ms += ms;
            return !stopping.load(.acquire);
        }
    };
    var conta: Conta = .{};
    _ = porQuadros(fonte.items, url, fonte_video, .{ .ctx = &conta, .f = Conta.f });
    if (conta.r.total == 0 or stopping.load(.acquire)) {
        conta.deinit();
        return .{};
    }
    conta.r.previa = conta.amostra.lista.toOwnedSlice(alloc) catch blk: {
        conta.amostra.deinit(alloc, Conta.soltar);
        break :blk &.{};
    };
    conta.r.ok = true;
    conta.r.gif = std.mem.startsWith(u8, fonte.items, "GIF8") or demo;
    return conta.r;
}

/// Onde os quadros viram GIF: cada um com a legenda (composta na hora) e o ritmo suave.
const Saida = struct {
    esc: *ge.Escritor,
    camada: *const Camada,
    w: u32,
    h: u32,
    ritmo: lc.Ritmo,
    estilo: lc.Estilo,
    prot: ge.Protecao,
    /// O quadro pendente, já composto, esperando o tempo dele.
    pend: []u8,
    passou: bool = false,
    falhou: bool = false,

    /// Chegou um quadro de `ms`: true = ele vira o pendente (componha com `compor`), false =
    /// o tempo dele foi para o pendente, null = parar (passou do limite ou deu erro).
    fn chega(s: *Saida, ms: u32) ?bool {
        return switch (s.ritmo.proximo(ms)) {
            .acumular => false,
            .guardar => true,
            .emitir => |dms| if (s.escrever(dms)) true else null,
        };
    }

    /// O quadro `px` (`bpp` 4: RGBA; 3: RGB por cima do branco) no tamanho w×h, com a
    /// legenda, vira o pendente. `idx`: o número dele no original (o tremor).
    fn compor(s: *Saida, px: []const u8, bpp: u8, idx: u32) void {
        const cm = s.camada;
        lc.comporQuadroBpp(s.pend, px, bpp, s.w, s.h, if (cm.barra > 0) cm.px else &.{}, cm.barra, cm.barra_embaixo, if (cm.barra > 0) null else cm.px, s.estilo, idx);
    }

    fn escrever(s: *Saida, dms: u32) bool {
        s.esc.quadro(s.pend, dms, s.prot) catch {
            s.falhou = true;
            return false;
        };
        if (s.esc.tamanho() > limite) {
            s.passou = true;
            return false;
        }
        return true;
    }

    /// O último pendente.
    fn fechar(s: *Saida) void {
        if (s.passou or s.falhou) return;
        if (s.ritmo.fechar()) |dms| _ = s.escrever(dms);
    }
};

/// Uma passada na ordem do original: cada quadro reduzido vai direto para a saída.
const Passada = struct {
    saida: *Saida,
    reduzido: []u8,
    saltos: lc.Saltos,
    total: u32,
    vistos: u32 = 0,
    ms: u64 = 0,

    fn f(ctx: *anyopaque, rgba: []const u8, sw: usize, sh: usize, ms: u32) bool {
        const p: *Passada = @ptrCast(@alignCast(ctx));
        if (stopping.load(.acquire)) return false;
        if (p.vistos >= p.total or p.ms >= lc.duracao_max_ms) return false;
        p.vistos += 1;
        p.ms += ms;
        progresso.store(@intCast(@min(1000, @as(u64, p.vistos) * 1000 / @max(p.total, 1))), .release);
        const s = p.saida;
        if (!p.saltos.entra()) {
            // Quadro pulado pelo plano de redução: soma o tempo dele no quadro pendente.
            const v = std.math.clamp(s.ritmo.velocidade, 0.25, 4.0);
            s.ritmo.acc_ms += @as(f32, @floatFromInt(@max(ms, 20))) / v;
            return true;
        }
        const vai = s.chega(ms) orelse return false;
        if (vai) {
            reduzir(rgba, sw, sh, p.reduzido, s.w, s.h);
            s.compor(p.reduzido, 4, p.vistos);
        }
        return true;
    }
};

/// A memória dos quadros guardados para o reverso e o vai-e-volta (lc.Filme guarda só o
/// que muda de um para o outro: um GIF comum cabe inteiro).
const max_mem_reverso: usize = 128 * 1024 * 1024;

/// Guarda os quadros (reduzidos, em RGB, sem a legenda) para tocar de trás para a frente.
const Coletor = struct {
    filme: *lc.Filme,
    w: u32,
    h: u32,
    saltos: lc.Saltos,
    total: u32,
    reduzido: []u8,
    rgb: []u8,
    vistos: u32 = 0,
    ms: u64 = 0,
    /// Até onde do original (ms) vão os quadros guardados.
    ms_guardado: u64 = 0,
    falhou: bool = false,

    fn f(ctx: *anyopaque, rgba: []const u8, sw: usize, sh: usize, ms: u32) bool {
        const co: *Coletor = @ptrCast(@alignCast(ctx));
        if (stopping.load(.acquire)) return false;
        if (co.vistos >= co.total or co.ms >= lc.duracao_max_ms) return false;
        co.vistos += 1;
        co.ms += ms;
        progresso.store(@intCast(@min(450, @as(u64, co.vistos) * 450 / @max(co.total, 1))), .release);
        if (!co.saltos.entra()) {
            co.filme.somar(ms);
            if (!co.filme.cortou) co.ms_guardado = co.ms;
            return true;
        }
        reduzir(rgba, sw, sh, co.reduzido, co.w, co.h);
        lc.rgbSobreBranco(co.rgb, co.reduzido);
        const coube = co.filme.por(co.rgb, @max(ms, 20), co.vistos) catch {
            co.falhou = true;
            return false;
        };
        // Não coube na memória: o resto do original fica de fora (o aviso diz até onde foi).
        if (!coube) return false;
        co.ms_guardado = co.ms;
        return true;
    }
};

/// Um quadro do filme na saída (o `k`-ésimo de `total`). false = parar.
fn emitirDoFilme(s: *Saida, f: *lc.Filme, i: usize, k: *usize, total: usize) bool {
    if (stopping.load(.acquire)) return false;
    k.* += 1;
    progresso.store(@intCast(450 + @min(550, k.* * 550 / @max(total, 1))), .release);
    const q = f.quadros.items[i];
    const vai = s.chega(q.ms) orelse return false;
    if (vai) {
        f.ir(i);
        s.compor(f.atual, 3, q.idx);
    }
    return true;
}

/// Faz o GIF com a legenda, diminuindo até caber no limite, e grava na pasta temporária.
fn fazerGif(fz: *const Fazer) Feito {
    const letras = Letras.abrir(&fz.fontes) orelse return .{};
    defer letras.fechar();
    var fazendo: Fazendo = .{ .fz = fz, .letras = letras };
    return switch (lc.reduzirAteCaber(&fazendo, Fazendo.passar, limite, @max(fz.base[0], fz.base[1]))) {
        .pronto => fazendo.feito,
        .falhou => .{},
        .grande => .{ .grande = true },
    };
}

const Fazendo = struct {
    fz: *const Fazer,
    letras: Letras,
    feito: Feito = .{},

    /// Uma passada com o plano `plano` (a `t`-ésima).
    fn passar(fd: *Fazendo, plano: lc.Plano, t: u32) lc.Passo {
        if (stopping.load(.acquire)) return .falhou;
        const fz = fd.fz;
        passada.store(t, .release);
        progresso.store(0, .release);
        const dims = lc.escalar(fz.base, plano.escala);
        const w = dims[0];
        const h = dims[1];
        const camada = fazerCamadaCom(fd.letras, fz.modo, pedido.texto, pedido.texto_baixo, w, h, fz.ponta, fz.balao_pos, fz.estilo) orelse return .falhou;
        defer camada.deinit();
        const out_h = h + camada.barra;
        if (w > 65535 or out_h > 65535) return .falhou;
        var esc = ge.Escritor.init(alloc, @intCast(w), @intCast(out_h), .{ .tolerancia = if (fz.gif) 0 else 3 }) catch return .falhou;
        defer esc.deinit();
        const red = alloc.alloc(u8, @as(usize, w) * h * 4) catch return .falhou;
        defer alloc.free(red);
        const pend = alloc.alloc(u8, @as(usize, w) * out_h * 4) catch return .falhou;
        defer alloc.free(pend);
        var masc_baixo: []u8 = &.{};
        defer if (masc_baixo.len > 0) alloc.free(masc_baixo);
        if (camada.barra > 0 and camada.barra_embaixo) {
            masc_baixo = alloc.alloc(u8, @as(usize, w) * out_h) catch return .falhou;
            const n_img = @as(usize, w) * h;
            @memset(masc_baixo[0..n_img], 0);
            @memset(masc_baixo[n_img..], 1);
        }
        var s: Saida = .{
            .esc = &esc,
            .camada = &camada,
            .w = w,
            .h = h,
            .ritmo = .{ .velocidade = fz.estilo.velocidade },
            .estilo = fz.estilo,
            .prot = if (camada.barra > 0)
                (if (camada.barra_embaixo) .{ .mascara = masc_baixo } else .{ .linhas = camada.barra })
            else
                .{ .mascara = camada.mascara },
            .pend = pend,
        };
        var vistos: u64 = 0;
        var total_est: u64 = fz.total;
        var cortou_ms: ?u64 = null;

        if (fz.estilo.reproducao == .normal) {
            var p: Passada = .{ .saida = &s, .reduzido = red, .saltos = .{ .passo = plano.passo }, .total = fz.total };
            _ = porQuadros(fonte.items, pedido.url, fonte_video, .{ .ctx = &p, .f = Passada.f });
            vistos = p.vistos;
        } else {
            var filme = lc.Filme.init(alloc, w, h, max_mem_reverso) catch return .falhou;
            defer filme.deinit();
            const rgb = alloc.alloc(u8, @as(usize, w) * h * 3) catch return .falhou;
            defer alloc.free(rgb);
            var co: Coletor = .{ .filme = &filme, .w = w, .h = h, .saltos = .{ .passo = plano.passo }, .total = fz.total, .reduzido = red, .rgb = rgb };
            _ = porQuadros(fonte.items, pedido.url, fonte_video, .{ .ctx = &co, .f = Coletor.f });
            if (stopping.load(.acquire) or co.falhou) return .falhou;
            const n = filme.n();
            if (n == 0) return .falhou;
            if (filme.cortou) cortou_ms = co.ms_guardado;
            const total_out: usize = if (fz.estilo.reproducao == .vai_volta and n > 2) n * 2 - 2 else n;
            total_est = total_out;
            var k: usize = 0;
            if (fz.estilo.reproducao == .reverso) {
                var i = n;
                while (i > 0) {
                    i -= 1;
                    if (!emitirDoFilme(&s, &filme, i, &k, total_out)) break;
                }
            } else {
                // Vai-e-volta: 0..n-1 e depois n-2..1.
                var ok = true;
                for (0..n) |i| {
                    if (!emitirDoFilme(&s, &filme, i, &k, total_out)) {
                        ok = false;
                        break;
                    }
                }
                if (ok and n > 2) {
                    var i = n - 1;
                    while (i > 1) {
                        i -= 1;
                        if (!emitirDoFilme(&s, &filme, i, &k, total_out)) break;
                    }
                }
            }
            vistos = k;
        }
        if (stopping.load(.acquire) or s.falhou) return .falhou;
        s.fechar();
        if (s.falhou) return .falhou;

        var bytes: u64 = esc.tamanho();
        if (s.passou) bytes = lc.estimar(bytes, @intCast(@min(vistos, std.math.maxInt(u32))), @intCast(@min(total_est, std.math.maxInt(u32))));
        if (!s.passou and esc.quadros > 0) {
            const gif = esc.fim() catch return .falhou;
            defer alloc.free(gif);
            if (gif.len <= limite) {
                fd.feito = gravar(fz, gif, w, out_h, plano);
                fd.feito.cortou_ms = cortou_ms;
                return if (fd.feito.path != null) .pronto else .falhou;
            }
            bytes = gif.len;
        }
        return .{ .bytes = bytes };
    }
};

fn gravar(fz: *const Fazer, gif: []const u8, w: u32, h: u32, plano: lc.Plano) Feito {
    var pb: [1100]u8 = undefined;
    const path = temporarios.novo(&pb, fz.nome[0..fz.nome_len]) orelse return .{};
    if (!c.SDL_SaveFile(path.ptr, gif.ptr, gif.len)) {
        temporarios.apagar(path);
        return .{};
    }
    const owned = alloc.dupeSentinel(u8, path, 0) catch {
        temporarios.apagar(path);
        return .{};
    };
    return .{ .path = owned, .size = gif.len, .w = w, .h = h, .plano = plano };
}

// --- A janela -------------------------------------------------------------------------------

pub const Fase = enum {
    /// Sem a opção dos GIFs de fora: explica e deixa ligar.
    sem_previas,
    baixando,
    pronto,
    sem_ffmpeg,
    falhou,
    fazendo,
};

const Dialogo = struct {
    titulo: []u8,
    /// O que a prévia anima (o do seletor) e o parado, se for imagem.
    mostra: []u8,
    fonte_url: []u8,
    video: bool,
    /// Tamanho que o site disse (0 = não disse).
    gif_w: u32,
    gif_h: u32,
    /// Onde o seletor estava (Cancelar volta para ele).
    picker_x: f32,
    picker_y: f32,
    fase: Fase,
    aberto: Aberto = .{},
    primeiro_tex: ?*c.SDL_Texture = null,
    /// Player ao vivo dos quadros decodificados (anima velocidade, reverso, vai-volta e filtros sem travar).
    prev_tex: ?*c.SDL_Texture = null,
    prev_scratch: []u8 = &.{},
    prev_step: usize = 0,
    prev_next_ms: i64 = 0,
    prev_shown_idx: usize = std.math.maxInt(usize),
    prev_shown_filtro: u8 = 0xFF,
    modo: lc.Modo = .meme,
    texto: [lc.max_texto + 1]u8 = @splat(0),
    texto_baixo: [lc.max_texto + 1]u8 = @splat(0),
    ponta: [2]f32 = .{ 0.35, 0.72 },
    /// Posição manual do balão (centro normalizado 0..1); null = automático no topo.
    balao_pos: ?[2]f32 = null,
    /// Arrastando a caixa do balão (true) ou a ponta da cauda (false).
    arrastando_caixa: bool = false,
    /// Onde estavam o centro do balão e o mouse quando o balão foi pego (0 a 1).
    arrasto_centro: [2]f32 = .{ 0, 0 },
    arrasto_mouse: [2]f32 = .{ 0, 0 },
    /// Quando a camada foi refeita: arrastando, no máximo a cada `intervalo_arrasto_ms`.
    camada_ms: i64 = 0,
    /// A fonte principal tem um peso só (Impact, Anton…): o negrito não muda nada e some.
    peso_unico: bool = false,
    /// O GIF feito foi para o envio: ao fechar, o texto não fica guardado.
    enviado: bool = false,
    /// A rolagem da aba do painel (numa janela baixa ela não cabe) e a altura dela.
    painel_rolagem: f32 = 0,
    painel_altura: f32 = 0,
    estilo: lc.Estilo = lc.Estilo.padrao(.meme),
    /// Aba ativa do inspetor: 0 = Estilo, 1 = Texto, 2 = Efeitos.
    aba_inspetor: u8 = 0,
    /// Alvo do seletor de cor: 0 = Texto, 1 = Fundo, 2 = Borda.
    cor_alvo: u8 = 0,
    hex_buf: [10]u8 = @splat(0),
    hex_cor_sync: u32 = 0xFFFF_FFFF,
    hex_alvo_sync: u8 = 0xFF,
    fontes: Fontes = .{},
    fonte_carregada: u8 = 0,
    negrito_carregado: bool = true,
    /// Biblioteca do FreeType mantida aberta enquanto o diálogo existe (evita travar ao digitar).
    tt_cache: ?Letras = null,
    tt_cache_n: usize = 0,
    camada: ?Camada = null,
    camada_sig: u64 = 0,
    camada_tex: ?*c.SDL_Texture = null,
    sem_fonte: bool = false,
    /// Nenhuma fonte tem as letras do texto (todas ficariam de fora).
    sem_letras: bool = false,
    /// Letras já procuradas no sistema (cada uma uma vez só).
    procuradas: [48]u21 = undefined,
    n_procuradas: usize = 0,
    grande: bool = false,
    erro_fazer: bool = false,
    canal: Id = 0,
    conta: Id = 0,
};

var dlg: ?Dialogo = null;

/// O que estava escrito e escolhido quando a janela fechou, para a próxima vez: voltar ao
/// seletor (Cancelar, Esc, o clique fora) não joga o trabalho fora.
const Lembranca = struct {
    modo: lc.Modo,
    estilo: lc.Estilo,
    texto: [lc.max_texto + 1]u8,
    texto_baixo: [lc.max_texto + 1]u8,
    aba: u8,
    cor_alvo: u8,
    /// A ponta e a posição do balão valem para o mesmo GIF.
    url_hash: u64,
    ponta: [2]f32,
    balao_pos: ?[2]f32,
};
var lembranca: ?Lembranca = null;

/// Arrastando na prévia ou num controle, a legenda é refeita no máximo uma vez a cada tanto
/// (ela é desenhada inteira na thread da interface).
const intervalo_arrasto_ms: i64 = 50;

/// Texturas que saem no começo do próximo quadro (a deste quadro ainda pode desenhá-las).
var lixo: [6]?*c.SDL_Texture = @splat(null);

fn jogarFora(t: ?*c.SDL_Texture) void {
    const tex = t orelse return;
    for (&lixo) |*s| if (s.* == null) {
        s.* = tex;
        return;
    };
    c.SDL_DestroyTexture(tex);
}

fn esvaziarLixo() void {
    for (&lixo) |*s| if (s.*) |t| {
        c.SDL_DestroyTexture(t);
        s.* = null;
    };
}

/// O popup fechou (Esc, outro popup, Enviar): solta tudo antes de qualquer desenho do quadro.
pub fn varrer(st: *const state.State) void {
    esvaziarLixo();
    if (dlg != null and st.popup != .legenda_gif) fechar();
}

/// Solta a janela, a thread e as texturas. Só fora do desenho dela.
pub fn fechar() void {
    parar();
    const g: *Dialogo = if (dlg) |*x| x else return;
    lembranca = .{
        .modo = g.modo,
        .estilo = g.estilo,
        .texto = if (g.enviado) @splat(0) else g.texto,
        .texto_baixo = if (g.enviado) @splat(0) else g.texto_baixo,
        .aba = g.aba_inspetor,
        .cor_alvo = g.cor_alvo,
        .url_hash = std.hash.Wyhash.hash(0, g.fonte_url),
        .ponta = g.ponta,
        .balao_pos = g.balao_pos,
    };
    if (g.primeiro_tex) |t| c.SDL_DestroyTexture(t);
    if (g.prev_tex) |t| c.SDL_DestroyTexture(t);
    if (g.camada_tex) |t| c.SDL_DestroyTexture(t);
    if (g.prev_scratch.len > 0) alloc.free(g.prev_scratch);
    if (g.camada) |cm| cm.deinit();
    if (g.tt_cache) |l| l.fechar();
    g.aberto.free();
    alloc.free(g.titulo);
    alloc.free(g.mostra);
    alloc.free(g.fonte_url);
    dlg = null;
    fonte.clearAndFree(alloc);
}

/// O renderizador vai embora (a janela na bandeja): as texturas são refeitas no próximo
/// desenho, dos pixels guardados.
pub fn dropTexture() void {
    esvaziarLixo();
    const g: *Dialogo = if (dlg) |*x| x else return;
    if (g.primeiro_tex) |t| c.SDL_DestroyTexture(t);
    if (g.prev_tex) |t| c.SDL_DestroyTexture(t);
    if (g.camada_tex) |t| c.SDL_DestroyTexture(t);
    g.primeiro_tex = null;
    g.prev_tex = null;
    g.prev_shown_idx = std.math.maxInt(usize);
    g.prev_shown_filtro = 0xFF;
    g.camada_tex = null;
}

/// Ao fechar o app (antes da pasta temporária e do libcurl saírem).
pub fn shutdown() void {
    fechar();
    esvaziarLixo();
}

/// O GIF da `url` vem de fora (não do Discord nem da demonstração).
fn externo(url: []const u8) bool {
    return url.len > 0 and !std.mem.startsWith(u8, url, "demo:") and !std.mem.startsWith(u8, url, "file://") and !media_url.discordHost(url);
}

/// Abre a janela para o GIF `g` do seletor (que estava em x, y).
pub fn abrir(ctx: *d.Ctx, g: types.Gif, x: f32, y: f32) void {
    fechar();
    const f = lc.fonte(g.full, g.src) orelse return;
    const titulo = alloc.dupe(u8, if (g.title.len > 0) g.title else g.url) catch return;
    const mostra = alloc.dupe(u8, if (!media_url.isVideo(g.src)) g.src else if (g.preview.len > 0 and !media_url.isVideo(g.preview)) g.preview else "") catch {
        alloc.free(titulo);
        return;
    };
    const fonte_url = alloc.dupe(u8, f.url) catch {
        alloc.free(titulo);
        alloc.free(mostra);
        return;
    };
    dlg = .{
        .titulo = titulo,
        .mostra = mostra,
        .fonte_url = fonte_url,
        .video = f.video,
        .gif_w = g.width,
        .gif_h = g.height,
        .picker_x = x,
        .picker_y = y,
        .fase = .baixando,
    };
    const dg = &dlg.?;
    // O texto e o estilo da última vez (a ponta e o balão, só no mesmo GIF).
    if (lembranca) |lm| {
        dg.modo = lm.modo;
        dg.estilo = lm.estilo;
        dg.texto = lm.texto;
        dg.texto_baixo = lm.texto_baixo;
        dg.aba_inspetor = lm.aba;
        dg.cor_alvo = lm.cor_alvo;
        if (lm.url_hash == std.hash.Wyhash.hash(0, fonte_url)) {
            dg.ponta = lm.ponta;
            dg.balao_pos = lm.balao_pos;
        }
    }
    carregarFontes(ctx, dg);
    if (!ctx.st.settings.gif_hosts and externo(f.url)) dg.fase = .sem_previas else comecarAbrir(dg);
    ctx.popup(.legenda_gif);
}

/// As fontes do estilo escolhido. Numa fonte de um peso só (Impact, Anton…) o negrito some
/// do painel e vale ligado (também nas fontes reserva das outras escritas).
fn carregarFontes(ctx: *d.Ctx, g: *Dialogo) void {
    g.fontes.n = ctx.fonts.legendaFontesEstilo(g.estilo.fonte, ctx.ui.name, g.estilo.negrito, &g.fontes.lista);
    g.peso_unico = g.fontes.n > 0 and g.fontes.lista[0].peso_unico;
    if (g.peso_unico and !g.estilo.negrito) g.fontes.n = ctx.fonts.legendaFontesEstilo(g.estilo.fonte, ctx.ui.name, true, &g.fontes.lista);
    g.fonte_carregada = g.estilo.fonte;
    g.negrito_carregado = g.estilo.negrito;
    g.sem_fonte = g.fontes.n == 0;
    g.n_procuradas = 0;
    if (g.tt_cache) |l| l.fechar();
    g.tt_cache = null;
    g.tt_cache_n = 0;
    g.camada_sig = 0;
}

fn comecarAbrir(g: *Dialogo) void {
    var p = lc.Pedido.novo(alloc, g.fonte_url, "", "") catch {
        g.fase = .falhou;
        return;
    };
    g.fase = .baixando;
    if (!start(.{ .abrir = .{ .video = g.video } }, &p)) g.fase = .falhou;
}

/// Cancelar e o ×: fazendo o GIF, só para de fazer (a janela fica, com tudo); senão volta
/// ao seletor (o texto e o estilo ficam para a próxima vez).
pub fn cancelar(ctx: *d.Ctx) void {
    const g: *Dialogo = if (dlg) |*x| x else return popup.close(ctx);
    if (g.fase == .fazendo) return pararDeFazer(g);
    @import("gif_picker.zig").voltar(ctx, g.picker_x, g.picker_y);
}

/// O clique fora foi ignorado: o ImGui pôs o fundo do popup na frente da janela, e o
/// próximo clique nela contaria como fora. Ela volta para a frente no próximo desenho.
var trazer_frente = false;

/// Esc ou um clique fora da janela (ui/popup.zig). Fazendo o GIF, o clique fora não faz
/// nada e o Esc só para de fazer; fora isso, volta ao seletor. true = a janela saiu.
pub fn foraOuEsc(ctx: *d.Ctx, esc: bool) bool {
    const g: *Dialogo = if (dlg) |*x| x else {
        popup.close(ctx);
        return true;
    };
    if (g.fase == .fazendo) {
        if (esc) pararDeFazer(g);
        trazer_frente = true;
        return false;
    }
    @import("gif_picker.zig").voltar(ctx, g.picker_x, g.picker_y);
    return true;
}

/// Para a thread que faz o GIF e fica na janela. O que ela tinha feito vai embora: nada sobe
/// (a thread acaba aqui, antes do próximo `pump`).
fn pararDeFazer(g: *Dialogo) void {
    parar();
    g.fase = .pronto;
    g.grande = false;
    g.erro_fazer = false;
}

/// Para o QA: a fase da janela aberta, o texto, a reprodução escolhida e como acabou a
/// última vez que fez o GIF sem mandar.
pub fn qaEstado() ?struct { fase: Fase, texto: []const u8, rep: lc.Reproducao, grande: bool, erro: bool, passada: u32, progresso: u32 } {
    const g: *const Dialogo = if (dlg) |*x| x else return null;
    return .{ .fase = g.fase, .texto = textoDe(g), .rep = g.estilo.reproducao, .grande = g.grande, .erro = g.erro_fazer, .passada = passada.load(.acquire), .progresso = progresso.load(.acquire) };
}

/// O GIF pronto para subir (app.zig): o arquivo (c_allocator, passa para quem envia), o
/// canal e a conta de quando Enviar foi clicado, e o que mudou para caber no limite.
pub const Pronto = struct {
    path: [:0]u8,
    size: u64,
    w: u16,
    h: u16,
    canal: Id,
    conta: Id,
    plano: lc.Plano,
    /// No reverso e no vai-e-volta, os segundos do original que couberam na memória (null =
    /// coube tudo).
    reverso_s: ?u32 = null,
};

/// A thread terminou algo desde a última pergunta (a janela muda).
var atualizou = false;

pub fn mudou() bool {
    defer atualizou = false;
    return atualizou;
}

/// Thread da interface, a cada volta do laço: o que a thread terminou. Volta o GIF pronto
/// para enviar (a janela fecha), ou null.
pub fn pump(st: *state.State) ?Pronto {
    if (thread == null or !done.load(.acquire)) return null;
    c.SDL_WaitThread(thread, null);
    thread = null;
    atualizou = true;
    defer freeJob();
    const g: *Dialogo = if (dlg) |*x| x else {
        limparResultados();
        return null;
    };
    switch (job) {
        .abrir => {
            const a = res_aberto;
            res_aberto = .{};
            g.aberto.free();
            g.aberto = a;
            g.prev_step = 0;
            g.prev_next_ms = 0;
            g.prev_shown_idx = std.math.maxInt(usize);
            g.prev_shown_filtro = 0xFF;
            g.fase = if (a.ok) .pronto else if (a.sem_ffmpeg) .sem_ffmpeg else .falhou;
            return null;
        },
        .fazer => {
            const r = res_feito;
            res_feito = .{};
            g.fase = .pronto;
            // A janela já saiu (Cancelar no último quadro, outro popup) ou o pedido foi
            // parado: nada sobe.
            if (st.popup != .legenda_gif or stopping.load(.acquire)) {
                if (r.path) |p| {
                    temporarios.apagar(p);
                    alloc.free(p);
                }
                return null;
            }
            const path = r.path orelse {
                g.grande = r.grande;
                g.erro_fazer = !r.grande;
                return null;
            };
            const reverso_s: ?u32 = if (r.cortou_ms) |ms| @intCast(@min(ms / 1000, std.math.maxInt(u32))) else null;
            const out: Pronto = .{ .path = path, .size = r.size, .w = @intCast(@min(r.w, 65535)), .h = @intCast(@min(r.h, 65535)), .canal = g.canal, .conta = g.conta, .plano = r.plano, .reverso_s = reverso_s };
            g.enviado = true;
            st.popup = .none;
            st.focus_input = true;
            return out;
        },
    }
}

/// O tamanho base do GIF que sai (o que a thread achou, ou o que o site disse).
fn baseDe(g: *const Dialogo) [2]u32 {
    if (g.aberto.ok) return g.aberto.base;
    if (g.gif_w > 0 and g.gif_h > 0) return lc.tamanhoBase(g.gif_w, g.gif_h);
    return .{ 480, 270 };
}

fn textoDe(g: *const Dialogo) []const u8 {
    return std.mem.trim(u8, std.mem.sliceTo(&g.texto, 0), " \t\r\n");
}

fn textoBaixoDe(g: *const Dialogo) []const u8 {
    return std.mem.trim(u8, std.mem.sliceTo(&g.texto_baixo, 0), " \t\r\n");
}

fn letrasCache(g: *Dialogo) ?Letras {
    if (g.tt_cache) |l| {
        if (g.tt_cache_n == g.fontes.n) return l;
        l.fechar();
        g.tt_cache = null;
    }
    const l = Letras.abrir(&g.fontes) orelse return null;
    g.tt_cache = l;
    g.tt_cache_n = g.fontes.n;
    return l;
}

/// A legenda da prévia, refeita quando o texto, o jeito, a ponta, o estilo ou o tamanho mudam.
fn atualizarCamada(ctx: *d.Ctx, g: *Dialogo) void {
    // Recarrega a família de fontes no FreeType se o usuário mudou fonte ou negrito.
    if (g.fonte_carregada != g.estilo.fonte or g.negrito_carregado != g.estilo.negrito) carregarFontes(ctx, g);
    const est = lc.efetivo(g.modo, g.estilo, g.peso_unico);
    const base = baseDe(g);
    const texto = textoDe(g);
    const baixo = if (g.modo == .impact) textoBaixoDe(g) else "";
    var hs = std.hash.Wyhash.init(@intFromEnum(g.modo));
    hs.update(texto);
    hs.update(&.{0});
    hs.update(baixo);
    hs.update(std.mem.asBytes(&base));
    if (g.modo == .balao or g.modo == .recorte) hs.update(std.mem.asBytes(&g.ponta));
    if (g.modo == .balao) {
        const tem_pos: u8 = if (g.balao_pos != null) 1 else 0;
        hs.update(&.{tem_pos});
        if (g.balao_pos) |bp| hs.update(std.mem.asBytes(&bp));
    }
    // Só os campos do estilo que mudam a camada da legenda (efeitos do GIF não refazem o texto),
    // e no estilo efetivo: o que está escondido neste formato não refaz nada.
    hs.update(std.mem.asBytes(&est.cor_texto));
    hs.update(std.mem.asBytes(&est.cor_fundo));
    hs.update(std.mem.asBytes(&est.cor_borda));
    hs.update(&.{ est.opacidade_fundo, est.fonte, @intFromBool(est.negrito), @intFromEnum(est.alinhamento), @intFromBool(est.maiusculas), @intFromBool(est.barra_embaixo), est.contorno, @intFromBool(est.sombra), @intFromBool(est.sombra_texto), @intFromEnum(est.tipo_balao) });
    hs.update(std.mem.asBytes(&est.escala_fonte));
    hs.update(std.mem.asBytes(&est.entrelinha));
    hs.update(std.mem.asBytes(&est.respiro));
    const sig = hs.final() | 1;
    if (sig == g.camada_sig and (g.camada == null or g.camada_tex != null)) return;
    const outra = sig != g.camada_sig;
    // Arrastando (a ponta, o balão, um controle), a camada antiga fica um pouco mais: no
    // máximo uma camada nova a cada `intervalo_arrasto_ms` (a prévia desenha a ponta nova
    // por cima enquanto isso).
    if (outra and g.camada != null and c.ImGui_IsMouseDown(0) and ctx.now_ms - g.camada_ms < intervalo_arrasto_ms) {
        anim.at(g.camada_ms + intervalo_arrasto_ms);
        return;
    }
    g.camada_sig = sig;
    if (outra) {
        if (g.camada) |cm| cm.deinit();
        g.sem_letras = false;
        const precisa_texto = g.modo != .recorte;
        const tem_algum = texto.len > 0 or baixo.len > 0;
        if (tem_algum and !g.sem_fonte) {
            if (texto.len > 0) completarFontes(ctx, g, texto);
            if (baixo.len > 0) completarFontes(ctx, g, baixo);
        }
        g.camada = if ((precisa_texto and !tem_algum) or g.sem_fonte) null else blk: {
            const l = letrasCache(g) orelse {
                g.sem_fonte = true;
                break :blk null;
            };
            break :blk fazerCamadaCom(l, g.modo, texto, baixo, base[0], base[1], g.ponta, g.balao_pos, est);
        };
        g.camada_ms = ctx.now_ms;
        if (precisa_texto and tem_algum and g.camada == null and !g.sem_fonte) {
            if (letrasCache(g) != null) {
                g.sem_letras = true;
            } else g.sem_fonte = true;
        }
    }
    const cm = g.camada orelse {
        jogarFora(g.camada_tex);
        g.camada_tex = null;
        return;
    };
    if (g.camada_tex) |t| {
        var tw: f32 = 0;
        var th: f32 = 0;
        _ = c.SDL_GetTextureSize(t, &tw, &th);
        if (@as(u32, @intFromFloat(tw)) != cm.w or @as(u32, @intFromFloat(th)) != cm.h) {
            jogarFora(t);
            g.camada_tex = null;
        }
    }
    if (g.camada_tex == null) g.camada_tex = novaTextura(ctx, cm.w, cm.h);
    if (g.camada_tex) |t| _ = c.SDL_UpdateTexture(t, null, cm.px.ptr, @intCast(cm.w * 4));
    ctx.images.texture_changed = true;
}

/// Atualiza o player ao vivo da prévia: velocidade real, reverso, vai-e-volta e filtros de cor.
fn atualizarPreviaTex(ctx: *d.Ctx, g: *Dialogo) void {
    const n = g.aberto.previa.len;
    const pw = g.aberto.prev_w;
    const ph = g.aberto.prev_h;
    if (n == 0 or pw == 0 or ph == 0) return;

    const steps: usize = if (g.estilo.reproducao == .vai_volta and n > 2) n * 2 - 2 else n;
    const idxDe = struct {
        fn f(step: usize, total: usize, total_steps: usize, rep: lc.Reproducao) usize {
            const s = step % total_steps;
            return switch (rep) {
                .normal => s % total,
                .reverso => total - 1 - (s % total),
                .vai_volta => if (s < total) s else (total_steps - s),
            };
        }
    }.f;

    if (steps > 1 and ctx.st.window_focused) {
        const cur_now = idxDe(g.prev_step, n, steps, g.estilo.reproducao);
        const vel = std.math.clamp(g.estilo.velocidade, 0.25, 4.0);
        const cur_d_ms: i64 = @intFromFloat(std.math.clamp(@round(@as(f32, @floatFromInt(@max(g.aberto.previa[cur_now].ms, 20))) / vel), 16.0, 2000.0));
        if (g.prev_next_ms > ctx.now_ms + cur_d_ms) g.prev_next_ms = ctx.now_ms + cur_d_ms;
        if (g.prev_next_ms == 0 or ctx.now_ms >= g.prev_next_ms) {
            if (g.prev_next_ms != 0) g.prev_step = (g.prev_step + 1) % steps;
            const cur = idxDe(g.prev_step, n, steps, g.estilo.reproducao);
            const raw_ms = g.aberto.previa[cur].ms;
            const d_ms: i64 = @intFromFloat(std.math.clamp(@round(@as(f32, @floatFromInt(@max(raw_ms, 20))) / vel), 16.0, 2000.0));
            if (g.prev_next_ms == 0 or ctx.now_ms - g.prev_next_ms > 400) {
                g.prev_next_ms = ctx.now_ms + d_ms;
            } else {
                g.prev_next_ms += d_ms;
            }
        }
        anim.at(g.prev_next_ms);
    }

    const cur_idx = idxDe(g.prev_step, n, steps, g.estilo.reproducao);
    const flt_id: u8 = @intFromEnum(g.estilo.filtro);
    if (cur_idx == g.prev_shown_idx and flt_id == g.prev_shown_filtro and g.prev_tex != null) return;

    if (g.prev_tex) |t| {
        var tw: f32 = 0;
        var th: f32 = 0;
        _ = c.SDL_GetTextureSize(t, &tw, &th);
        if (@as(u32, @intFromFloat(tw)) != pw or @as(u32, @intFromFloat(th)) != ph) {
            jogarFora(t);
            g.prev_tex = null;
        }
    }
    if (g.prev_tex == null) {
        if (ctx.images.renderer) |r| {
            if (c.SDL_CreateTexture(r, c.SDL_PIXELFORMAT_RGBA32, c.SDL_TEXTUREACCESS_STREAMING, @intCast(pw), @intCast(ph))) |t| {
                _ = c.SDL_SetTextureScaleMode(t, c.SDL_SCALEMODE_LINEAR);
                _ = c.SDL_SetTextureBlendMode(t, c.SDL_BLENDMODE_BLEND);
                g.prev_tex = t;
            }
        }
    }
    const tex = g.prev_tex orelse return;
    const src = g.aberto.previa[cur_idx].rgba;
    if (g.estilo.filtro == .nenhum) {
        _ = c.SDL_UpdateTexture(tex, null, src.ptr, @intCast(pw * 4));
    } else {
        const need = @as(usize, pw) * ph * 4;
        if (g.prev_scratch.len < need) {
            if (g.prev_scratch.len > 0) alloc.free(g.prev_scratch);
            g.prev_scratch = alloc.alloc(u8, need) catch return;
        }
        const npx = @as(usize, pw) * ph;
        for (0..npx) |i| {
            const s = src[i * 4 ..][0..4];
            const rgb = lc.filtrarPixel(.{ s[0], s[1], s[2] }, g.estilo.filtro);
            g.prev_scratch[i * 4 + 0] = rgb[0];
            g.prev_scratch[i * 4 + 1] = rgb[1];
            g.prev_scratch[i * 4 + 2] = rgb[2];
            g.prev_scratch[i * 4 + 3] = s[3];
        }
        _ = c.SDL_UpdateTexture(tex, null, g.prev_scratch.ptr, @intCast(pw * 4));
    }
    g.prev_shown_idx = cur_idx;
    g.prev_shown_filtro = flt_id;
    ctx.images.texture_changed = true;
}

/// As letras do texto que nenhuma fonte da lista tem (japonês digitado com uma fonte só de
/// latim, por exemplo): procura no sistema uma que tenha, cada letra uma vez só e no máximo
/// algumas por vez (o fontconfig ordena todas as fontes a cada pergunta).
fn completarFontes(ctx: *d.Ctx, g: *Dialogo, texto: []const u8) void {
    if (g.fontes.n >= max_fontes or g.n_procuradas >= g.procuradas.len) return;
    const l = letrasCache(g) orelse return;
    var novas: usize = 0;
    var it = std.unicode.Utf8View.initUnchecked(texto).iterator();
    while (it.nextCodepoint()) |cp| {
        if (cp <= ' ' or (cp >= 0x7F and cp < 0xA0)) continue;
        var gid: c_uint = 0;
        if (larper_tt_letra(l.tt, cp, &gid) >= 0) continue;
        if (std.mem.indexOfScalar(u21, g.procuradas[0..g.n_procuradas], cp) != null) continue;
        if (novas >= 4 or g.n_procuradas >= g.procuradas.len or g.fontes.n >= max_fontes) break;
        g.procuradas[g.n_procuradas] = cp;
        g.n_procuradas += 1;
        novas += 1;
        const fl = fonts.legendaFonteDe(ctx.fonts, cp) orelse continue;
        const ja = for (g.fontes.lista[0..g.fontes.n]) |e| {
            if (e.data.ptr == fl.data.ptr and e.index == fl.index) break true;
        } else false;
        if (ja) continue;
        g.fontes.lista[g.fontes.n] = fl;
        g.fontes.n += 1;
        _ = larper_tt_face(l.tt, fl.data.ptr, @intCast(fl.data.len), fl.index, fl.engrossar);
        g.tt_cache_n = g.fontes.n;
    }
}

fn novaTextura(ctx: *d.Ctx, w: u32, h: u32) ?*c.SDL_Texture {
    const r = ctx.images.renderer orelse return null;
    const t = c.SDL_CreateTexture(r, c.SDL_PIXELFORMAT_RGBA32, c.SDL_TEXTUREACCESS_STATIC, @intCast(w), @intCast(h)) orelse return null;
    _ = c.SDL_SetTextureScaleMode(t, c.SDL_SCALEMODE_LINEAR);
    _ = c.SDL_SetTextureBlendMode(t, c.SDL_BLENDMODE_BLEND);
    return t;
}

fn imagem(dl: *c.ImDrawList, t: *c.SDL_Texture, r: d.Rect) void {
    const ref: c.ImTextureRef = .{ ._TexData = null, ._TexID = @intFromPtr(t) };
    c.ImDrawList_AddImage(dl, ref, d.v(r.x, r.y), d.v(r.right(), r.bottom()));
}

fn imagemEspelhada(dl: *c.ImDrawList, ref: c.ImTextureRef, r: d.Rect, esp_h: bool, esp_v: bool) void {
    if (!esp_h and !esp_v) {
        c.ImDrawList_AddImage(dl, ref, d.v(r.x, r.y), d.v(r.right(), r.bottom()));
        return;
    }
    const uv_x0: f32 = if (esp_h) 1 else 0;
    const uv_x1: f32 = if (esp_h) 0 else 1;
    const uv_y0: f32 = if (esp_v) 1 else 0;
    const uv_y1: f32 = if (esp_v) 0 else 1;
    c.ImDrawList_AddImageEx(dl, ref, d.v(r.x, r.y), d.v(r.right(), r.bottom()), d.v(uv_x0, uv_y0), d.v(uv_x1, uv_y1), 0xFFFFFFFF);
}

/// Troca de modo mantendo os efeitos do GIF e a fonte escolhida, com as cores padrão do modo novo.
fn trocarModo(g: *Dialogo, novo: lc.Modo) void {
    if (g.modo == novo) return;
    const vel = g.estilo.velocidade;
    const rep = g.estilo.reproducao;
    const esp = g.estilo.espelhar;
    const esp_v = g.estilo.espelhar_v;
    const flt = g.estilo.filtro;
    const trm = g.estilo.tremor;
    const fnt = g.estilo.fonte;
    const neg = g.estilo.negrito;
    g.modo = novo;
    g.estilo = lc.Estilo.padrao(novo);
    g.estilo.velocidade = vel;
    g.estilo.reproducao = rep;
    g.estilo.espelhar = esp;
    g.estilo.espelhar_v = esp_v;
    g.estilo.filtro = flt;
    g.estilo.tremor = trm;
    g.estilo.fonte = fnt;
    g.estilo.negrito = neg;
    g.balao_pos = null;
    g.hex_cor_sync = 0xFFFF_FFFF;
}

/// Começa a fazer o GIF (Enviar).
fn enviar(ctx: *d.Ctx, g: *Dialogo) void {
    if (thread != null or !g.aberto.ok) return;
    var p = lc.Pedido.novo(alloc, g.fonte_url, textoDe(g), if (g.modo == .impact) textoBaixoDe(g) else "") catch return;
    var fz: Fazer = .{
        .modo = g.modo,
        .ponta = g.ponta,
        .balao_pos = g.balao_pos,
        // O mesmo estilo da prévia.
        .estilo = lc.efetivo(g.modo, g.estilo, g.peso_unico),
        .fontes = g.fontes,
        .base = g.aberto.base,
        .total = g.aberto.total,
        .gif = g.aberto.gif,
        .nome = undefined,
        .nome_len = 0,
    };
    fz.nome_len = lc.nomeArquivo(&fz.nome, g.titulo).len;
    g.canal = ctx.st.activeChannel() orelse 0;
    g.conta = ctx.store.me;
    g.grande = false;
    g.erro_fazer = false;
    // `p` passa para a vaga da thread (lc.entregar): dando errado, é solto lá, nunca aqui.
    if (!start(.{ .fazer = fz }, &p)) {
        g.erro_fazer = true;
        return;
    }
    g.fase = .fazendo;
}

// IDs das áreas clicáveis.
const id_modo: usize = 0x7C00;
const id_previa: usize = 0x7C10;
const id_enviar: usize = 0x7C11;
const id_cancelar: usize = 0x7C12;
const id_previas: usize = 0x7C13;
const id_fechar: usize = 0x7C14;
const id_reset: usize = 0x7C15;
const id_aba: usize = 0x7C18;
const id_painel: usize = 0x7C20;

fn segmento(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, r: d.Rect, label: []const u8, on: bool) bool {
    const hb = d.hit(ctx, id, r);
    const radius = @max(ctx.th.radius, 5);
    if (on) {
        d.rect(dl, r, ctx.col(.accent), radius);
    } else if (hb.hovered) {
        d.rect(dl, r, ctx.col(.hover), radius);
    }
    const f = ctx.ui.get(.semibold);
    _ = d.textClipped(dl, f, 12.5, r.x + @max(6, (r.w - d.width(f, 12.5, label)) / 2), d.centerY(r, 12.5), if (on) ctx.col(.accent_text) else ctx.col(.muted), label, r.w - 12);
    return hb.clicked;
}

/// O texto de estado embaixo da prévia (null = nenhum) e se é um problema.
fn estado(buf: []u8, g: *const Dialogo) ?struct { texto: []const u8, ruim: bool } {
    const mb = limite / (1024 * 1024);
    return switch (g.fase) {
        .sem_previas => null,
        .baixando => .{ .texto = i18n.tr("Baixando o GIF…", "Downloading the GIF…"), .ruim = false },
        .falhou => .{ .texto = i18n.tr("Não deu para abrir este GIF.", "Couldn't open this GIF."), .ruim = true },
        .sem_ffmpeg => .{ .texto = i18n.tr("Este GIF só existe em vídeo (MP4), e abrir vídeo precisa do FFmpeg, que não foi encontrado. Ele pode ser escolhido em Configurações → Chat → Vídeos.", "This GIF only exists as a video (MP4), and opening video needs FFmpeg, which wasn't found. You can pick it in Settings → Chat → Videos."), .ruim = true },
        .fazendo => blk: {
            const pct = progresso.load(.acquire) / 10;
            break :blk .{ .texto = if (passada.load(.acquire) == 0)
                i18n.fmt(buf, "Fazendo o GIF… {d}%", "Making the GIF… {d}%", .{pct})
            else
                i18n.fmt(buf, "Passou de {d} MB: fazendo menor… {d}%", "Over {d} MB: making it smaller… {d}%", .{ mb, pct }), .ruim = false };
        },
        .pronto => if (g.sem_fonte)
            .{ .texto = i18n.tr("Nenhuma fonte do sistema serve para a legenda.", "No system font works for the caption."), .ruim = true }
        else if (g.sem_letras)
            .{ .texto = i18n.tr("Nenhuma fonte do sistema tem as letras desta legenda.", "No system font has the letters in this caption."), .ruim = true }
        else if (g.grande)
            .{ .texto = i18n.fmt(buf, "Nem menor e com menos quadros o GIF coube em {d} MB.", "Even smaller and with fewer frames, the GIF didn't fit in {d} MB.", .{mb}), .ruim = true }
        else if (g.erro_fazer)
            .{ .texto = i18n.tr("Não deu para fazer o GIF.", "Couldn't make the GIF."), .ruim = true }
        else switch (g.aberto.corte) {
            .nenhum => null,
            .tempo => .{ .texto = i18n.fmt(buf, "Só os primeiros {d} s do GIF entram.", "Only the first {d} s of the GIF go in.", .{lc.duracao_max_ms / 1000}), .ruim = false },
            .quadros => .{ .texto = i18n.fmt(buf, "Só os primeiros {d} quadros do GIF entram.", "Only the first {d} frames of the GIF go in.", .{lc.quadros_max}), .ruim = false },
        },
    };
}

fn chipPequeno(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, r: d.Rect, label: []const u8, on: bool, enabled: bool) bool {
    const hb = d.hit(ctx, id, r);
    const rad: f32 = 6;
    if (on) {
        d.rect(dl, r, ctx.col(.accent).alpha(0.20), rad);
        d.border(dl, r, ctx.col(.accent), rad, 1.2);
    } else {
        d.rect(dl, r, if (hb.hovered and enabled) ctx.col(.hover) else ctx.col(.rail).alpha(0.55), rad);
        d.border(dl, r, ctx.col(.border), rad, 1);
    }
    const f = ctx.ui.get(.medium);
    const tc = if (!enabled) ctx.col(.faint) else if (on) ctx.col(.text) else ctx.col(.muted);
    _ = d.textClipped(dl, f, 11.5, r.x + @max(4, (r.w - d.width(f, 11.5, label)) / 2), d.centerY(r, 11.5), tc, label, r.w - 8);
    return enabled and hb.clicked;
}

/// Slider com título à esquerda, valor à direita e trilho largo embaixo.
fn sliderRotulado(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, x: f32, y: f32, w: f32, label: []const u8, val_txt: []const u8, val: *f32, min_v: f32, max_v: f32, enabled: bool) f32 {
    const f = ctx.ui.get(.medium);
    d.text(dl, f, 12, x, y, ctx.col(.text), label);
    const vw = d.width(f, 11.5, val_txt);
    d.text(dl, f, 11.5, x + w - vw, y, ctx.col(.muted), val_txt);
    const tr: d.Rect = .{ .x = x + 6, .y = y + 20, .w = w - 12, .h = 4.5 };
    const hr: d.Rect = .{ .x = tr.x - 6, .y = tr.y - 9, .w = tr.w + 12, .h = tr.h + 18 };
    const hb = d.hit(ctx, id, hr);
    if (enabled and hb.held) {
        const k = std.math.clamp((ctx.mouse.x - tr.x) / @max(tr.w, 1), 0, 1);
        val.* = min_v + k * (max_v - min_v);
    }
    const k = std.math.clamp((val.* - min_v) / @max(max_v - min_v, 0.001), 0, 1);
    d.rect(dl, tr, ctx.col(.rail).mix(ctx.col(.text), 0.14), 2.5);
    if (tr.w * k > 0.5) d.rect(dl, .{ .x = tr.x, .y = tr.y, .w = tr.w * k, .h = tr.h }, ctx.col(.accent), 2.5);
    const kx = tr.x + tr.w * k;
    const kr: f32 = if (hb.hovered or hb.held) 6.8 else 5.8;
    d.circle(dl, kx, tr.y + tr.h / 2, kr, d.Rgba.white);
    c.ImDrawList_AddCircleEx(dl, d.v(kx, tr.y + tr.h / 2), kr, ctx.col(.accent).u(), 0, 1.4, 0);
    return 36;
}

/// Desenha o mini-ícone vetorial de cada modo no cartão 2×2.
fn desenharIconeModo(dl: *c.ImDrawList, modo: lc.Modo, r: d.Rect, fg: d.Rgba, dim: d.Rgba) void {
    const pad: f32 = 2;
    const f: d.Rect = .{ .x = r.x + pad, .y = r.y + pad, .w = r.w - pad * 2, .h = r.h - pad * 2 };
    switch (modo) {
        .meme => {
            d.border(dl, f, dim, 3, 1.2);
            d.rect(dl, .{ .x = f.x + 1, .y = f.y + 1, .w = f.w - 2, .h = f.h * 0.38 }, fg, 2);
            d.line(dl, f.x + 4, f.y + f.h * 0.20, f.right() - 4, f.y + f.h * 0.20, dim.alpha(0.75), 1.5);
        },
        .recorte => {
            d.border(dl, f, dim, 3, 1.2);
            d.rect(dl, .{ .x = f.x + 1, .y = f.y + 1, .w = f.w - 2, .h = f.h * 0.30 }, fg, 2);
            c.ImDrawList_AddTriangleFilled(
                dl,
                d.v(f.x + f.w * 0.34, f.y + f.h * 0.28),
                d.v(f.x + f.w * 0.62, f.y + f.h * 0.28),
                d.v(f.x + f.w * 0.30, f.y + f.h * 0.78),
                fg.u(),
            );
        },
        .balao => {
            const b: d.Rect = .{ .x = f.x, .y = f.y + 1, .w = f.w, .h = f.h * 0.64 };
            d.rect(dl, b, fg, 5);
            c.ImDrawList_AddTriangleFilled(
                dl,
                d.v(b.x + 4, b.bottom() - 1),
                d.v(b.x + 10, b.bottom() - 1),
                d.v(b.x + 3, f.bottom()),
                fg.u(),
            );
            d.line(dl, b.x + 4, b.y + b.h * 0.48, b.right() - 4, b.y + b.h * 0.48, dim.alpha(0.75), 1.4);
        },
        .impact => {
            d.border(dl, f, dim, 3, 1.2);
            d.line(dl, f.x + 3.5, f.y + 4.5, f.right() - 3.5, f.y + 4.5, fg, 2.2);
            d.line(dl, f.x + 3.5, f.bottom() - 4.5, f.right() - 3.5, f.bottom() - 4.5, fg, 2.2);
        },
    }
}

fn cartaoModo(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, r: d.Rect, modo: lc.Modo, titulo: []const u8, sub: []const u8, on: bool, enabled: bool) bool {
    const hb = d.hit(ctx, id, r);
    const rad: f32 = 8;
    if (on) {
        d.rect(dl, r, ctx.col(.accent).alpha(0.18), rad);
        d.border(dl, r, ctx.col(.accent), rad, 1.4);
    } else {
        d.rect(dl, r, if (hb.hovered and enabled) ctx.col(.hover) else ctx.col(.rail).alpha(0.55), rad);
        d.border(dl, r, ctx.col(.border), rad, 1);
    }
    const ic: d.Rect = .{ .x = r.x + 8, .y = r.y + (r.h - 22) / 2, .w = 22, .h = 22 };
    desenharIconeModo(dl, modo, ic, if (on) ctx.col(.accent) else ctx.col(.text).alpha(0.85), if (on) ctx.col(.text).alpha(0.55) else ctx.col(.muted).alpha(0.65));
    const tx = ic.right() + 7;
    const tw = r.right() - tx - 6;
    _ = d.textClipped(dl, ctx.ui.get(.semibold), 12, tx, r.y + 6, if (on) ctx.col(.text) else ctx.col(.text).alpha(0.9), titulo, tw);
    _ = d.textClipped(dl, ctx.ui.get(.regular), 10.5, tx, r.y + 21, ctx.col(.muted), sub, tw);
    return enabled and hb.clicked;
}

const paleta_cores = [_]u32{ 0xFFFFFF, 0x111116, 0xFFE600, 0xFF4D6D, 0x5865F2, 0x2ECC71, 0x00E5FF, 0xFF8C00, 0xB565FF, 0x313338 };

fn corAlvoPtr(g: *Dialogo) *u32 {
    return switch (g.cor_alvo) {
        0 => &g.estilo.cor_texto,
        1 => &g.estilo.cor_fundo,
        else => &g.estilo.cor_borda,
    };
}

fn tituloSecao(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, label: []const u8) f32 {
    d.text(dl, ctx.ui.get(.semibold), 10.5, x, y, ctx.col(.muted), label);
    return 16;
}

/// Inspetor lateral em 3 abas: Estilo, Texto e Efeitos.
fn painelInspetor(ctx: *d.Ctx, dl: *c.ImDrawList, g: *Dialogo, area: d.Rect) void {
    const enabled = g.fase != .fazendo;
    const x = area.x;
    const w = area.w;
    var y = area.y;

    // Barra de 3 abas no topo do inspetor.
    const abas = [_]struct { pt: []const u8, en: []const u8 }{
        .{ .pt = "Estilo", .en = "Style" },
        .{ .pt = "Texto", .en = "Text" },
        .{ .pt = "Efeitos", .en = "Effects" },
    };
    const bar_r: d.Rect = .{ .x = x, .y = y, .w = w, .h = 30 };
    d.rect(dl, bar_r, ctx.col(.rail), 7);
    const tw = (w - 4) / 3;
    for (abas, 0..) |ab, i| {
        const sr: d.Rect = .{ .x = x + 2 + @as(f32, @floatFromInt(i)) * tw, .y = y + 2, .w = tw, .h = 26 };
        qa.mark(sr, "gif-caption-tab:{d}", .{i});
        if (segmento(ctx, dl, id_aba + i, sr, i18n.tr(ab.pt, ab.en), g.aba_inspetor == i)) {
            g.aba_inspetor = @intCast(i);
        }
    }
    y += 40;

    // Numa janela baixa a aba não cabe: fica recortada na área dela e rola com a roda.
    const area_aba: d.Rect = .{ .x = x - 2, .y = y - 4, .w = w + 4, .h = @max(area.bottom() - y + 4, 1) };
    const sobra = @max(0, g.painel_altura - area_aba.h);
    if (area_aba.contains(ctx.mouse.x, ctx.mouse.y) and ctx.io.*.MouseWheel != 0) g.painel_rolagem -= ctx.io.*.MouseWheel * 40;
    g.painel_rolagem = std.math.clamp(g.painel_rolagem, 0, sobra);
    c.ImGui_PushClipRect(d.v(area_aba.x, area_aba.y), d.v(area_aba.right(), area_aba.bottom()), true);
    defer c.ImGui_PopClipRect();
    const y_aba = y - g.painel_rolagem;
    const fim = switch (g.aba_inspetor) {
        0 => abaEstilo(ctx, dl, g, x, y_aba, w, enabled),
        1 => abaTexto(ctx, dl, g, x, y_aba, w, enabled),
        else => abaEfeitos(ctx, dl, g, x, y_aba, w, enabled),
    };
    g.painel_altura = fim - y_aba + 8;
}

/// Cada aba devolve onde acabou (a rolagem do painel).
fn abaEstilo(ctx: *d.Ctx, dl: *c.ImDrawList, g: *Dialogo, x: f32, y0: f32, w: f32, enabled: bool) f32 {
    var y = y0;

    // 1. Cartões 2×2 de modo com mini-ícones vetoriais.
    y += tituloSecao(ctx, dl, x, y, i18n.tr("FORMATO", "LAYOUT"));
    const modos = [_]struct { m: lc.Modo, pt: []const u8, en: []const u8 }{
        .{ .m = .meme, .pt = "Barra", .en = "Meme" },
        .{ .m = .recorte, .pt = "Recorte", .en = "Cutout" },
        .{ .m = .balao, .pt = "Balão", .en = "Bubble" },
        .{ .m = .impact, .pt = "Topo/Base", .en = "Top/Bottom" },
    };
    const cw = (w - 6) / 2;
    for (modos, 0..) |m, i| {
        const col: f32 = @floatFromInt(i % 2);
        const row: f32 = @floatFromInt(i / 2);
        const cr: d.Rect = .{ .x = x + col * (cw + 6), .y = y + row * 45, .w = cw, .h = 39 };
        qa.mark(cr, "gif-caption-mode:{s}", .{@tagName(m.m)});
        const sub = switch (m.m) {
            .meme => i18n.tr("Faixa clássica", "Caption bar"),
            .recorte => i18n.tr("Arco com ponta", "Curved arc"),
            .balao => i18n.tr("Fala, nuvem…", "Speech, cloud…"),
            .impact => i18n.tr("Duas legendas", "Impact text"),
        };
        if (cartaoModo(ctx, dl, id_modo + i, cr, m.m, i18n.tr(m.pt, m.en), sub, g.modo == m.m, enabled)) {
            trocarModo(g, m.m);
        }
    }
    y += 94;

    // 2. Opções próprias do modo escolhido.
    if (g.modo == .balao) {
        y += tituloSecao(ctx, dl, x, y, i18n.tr("TIPO DE BALÃO", "BUBBLE SHAPE"));
        const formas = [_]struct { t: lc.TipoBalao, pt: []const u8, en: []const u8 }{
            .{ .t = .quadrinho, .pt = "HQ", .en = "Comic" },
            .{ .t = .pensamento, .pt = "Nuvem", .en = "Thought" },
            .{ .t = .grito, .pt = "Grito", .en = "Shout" },
            .{ .t = .moderno, .pt = "Pílula", .en = "Pill" },
        };
        const fw = (w - 12) / 4;
        for (formas, 0..) |fm, i| {
            const fr: d.Rect = .{ .x = x + @as(f32, @floatFromInt(i)) * (fw + 4), .y = y, .w = fw, .h = 24 };
            qa.mark(fr, "gif-caption-bubble:{s}", .{@tagName(fm.t)});
            if (chipPequeno(ctx, dl, id_painel + 100 + i, fr, i18n.tr(fm.pt, fm.en), g.estilo.tipo_balao == fm.t, enabled)) {
                g.estilo.tipo_balao = fm.t;
            }
        }
        y += 29;
        const hw = (w - 6) / 2;
        if (chipPequeno(ctx, dl, id_painel + 106, .{ .x = x, .y = y, .w = hw, .h = 24 }, i18n.tr("Sombra do balão", "Bubble shadow"), g.estilo.sombra, enabled)) g.estilo.sombra = !g.estilo.sombra;
        // Volta o balão para o lugar automático (no alto, acima da ponta).
        if (chipPequeno(ctx, dl, id_painel + 107, .{ .x = x + hw + 6, .y = y, .w = hw, .h = 24 }, i18n.tr("Posição automática", "Auto position"), false, enabled and g.balao_pos != null)) g.balao_pos = null;
        y += 32;
    } else if (g.modo == .meme or g.modo == .recorte) {
        y += tituloSecao(ctx, dl, x, y, i18n.tr("POSIÇÃO", "POSITION"));
        const hw = (w - 6) / 2;
        const top_lbl = if (g.modo == .meme) i18n.tr("Barra em cima", "Top bar") else i18n.tr("No topo", "Top");
        const bot_lbl = if (g.modo == .meme) i18n.tr("Barra embaixo", "Bottom bar") else i18n.tr("Embaixo", "Bottom");
        if (chipPequeno(ctx, dl, id_painel + 106, .{ .x = x, .y = y, .w = hw, .h = 24 }, top_lbl, !g.estilo.barra_embaixo, enabled)) g.estilo.barra_embaixo = false;
        if (chipPequeno(ctx, dl, id_painel + 107, .{ .x = x + hw + 6, .y = y, .w = hw, .h = 24 }, bot_lbl, g.estilo.barra_embaixo, enabled)) g.estilo.barra_embaixo = true;
        y += 32;
    }

    // 3. Presets rápidos (grade 3×2 com bolinha dupla de prévia). No Topo/Base não há fundo:
    // os presets são do texto e do contorno.
    const ctl = lc.controles(g.modo, g.peso_unico);
    y += tituloSecao(ctx, dl, x, y, i18n.tr("ESTILO RÁPIDO", "QUICK STYLE"));
    const Pres = struct { pt: []const u8, en: []const u8, txt: u32, bg: u32, brd: u32, cont: u8 };
    const presets_fundo = [_]Pres{
        .{ .pt = "Clássico", .en = "Classic", .txt = 0x111116, .bg = 0xFFFFFF, .brd = 0x18181F, .cont = 0 },
        .{ .pt = "Escuro", .en = "Dark", .txt = 0xFFFFFF, .bg = 0x1A1B20, .brd = 0x3A3C46, .cont = 0 },
        .{ .pt = "Roxo", .en = "Blurple", .txt = 0xFFFFFF, .bg = 0x2B2D31, .brd = 0x5865F2, .cont = 0 },
        .{ .pt = "Amarelo", .en = "Yellow", .txt = 0xFFE600, .bg = 0x111116, .brd = 0x000000, .cont = 3 },
        .{ .pt = "Néon", .en = "Neon", .txt = 0x00F5FF, .bg = 0x0D0E1B, .brd = 0xFF2A85, .cont = 2 },
        .{ .pt = "Verde", .en = "Matrix", .txt = 0x39FF14, .bg = 0x09110A, .brd = 0x1E6B24, .cont = 1 },
    };
    // Sem fundo: a bolinha mostra o contorno em volta da letra.
    const presets_texto = [_]Pres{
        .{ .pt = "Clássico", .en = "Classic", .txt = 0xFFFFFF, .bg = 0x000000, .brd = 0x000000, .cont = 3 },
        .{ .pt = "Escuro", .en = "Dark", .txt = 0x111116, .bg = 0xFFFFFF, .brd = 0xFFFFFF, .cont = 3 },
        .{ .pt = "Roxo", .en = "Blurple", .txt = 0xFFFFFF, .bg = 0x5865F2, .brd = 0x5865F2, .cont = 3 },
        .{ .pt = "Amarelo", .en = "Yellow", .txt = 0xFFE600, .bg = 0x000000, .brd = 0x000000, .cont = 3 },
        .{ .pt = "Néon", .en = "Neon", .txt = 0x00F5FF, .bg = 0xFF2A85, .brd = 0xFF2A85, .cont = 2 },
        .{ .pt = "Verde", .en = "Matrix", .txt = 0x39FF14, .bg = 0x09110A, .brd = 0x09110A, .cont = 2 },
    };
    const presets: []const Pres = if (ctl.fundo) &presets_fundo else &presets_texto;
    const pw3 = (w - 10) / 3;
    for (presets, 0..) |pr, i| {
        const col: f32 = @floatFromInt(i % 3);
        const row: f32 = @floatFromInt(i / 3);
        const pr_r: d.Rect = .{ .x = x + col * (pw3 + 5), .y = y + row * 30, .w = pw3, .h = 25 };
        qa.mark(pr_r, "gif-caption-preset:{d}", .{i});
        const on = g.estilo.cor_texto == pr.txt and g.estilo.cor_borda == pr.brd and (!ctl.fundo or g.estilo.cor_fundo == pr.bg) and (ctl.fundo or g.estilo.contorno == pr.cont);
        const hb = d.hit(ctx, id_painel + i, pr_r);
        if (on) {
            d.rect(dl, pr_r, ctx.col(.accent).alpha(0.20), 6);
            d.border(dl, pr_r, ctx.col(.accent), 6, 1.2);
        } else {
            d.rect(dl, pr_r, if (hb.hovered and enabled) ctx.col(.hover) else ctx.col(.rail).alpha(0.55), 6);
            d.border(dl, pr_r, ctx.col(.border), 6, 1);
        }
        // Mini bolinha mostrando fundo + texto do preset.
        const dot_x = pr_r.x + 11;
        const dot_y = pr_r.y + pr_r.h / 2;
        d.circle(dl, dot_x, dot_y, 5.5, d.Rgba.hex(pr.bg));
        c.ImDrawList_AddCircleEx(dl, d.v(dot_x, dot_y), 5.5, d.Rgba.hex(pr.brd).u(), 0, 1.2, 0);
        d.circle(dl, dot_x, dot_y, 2.3, d.Rgba.hex(pr.txt));
        _ = d.textClipped(dl, ctx.ui.get(.medium), 11.5, pr_r.x + 21, d.centerY(pr_r, 11.5), if (on) ctx.col(.text) else ctx.col(.muted), i18n.tr(pr.pt, pr.en), pr_r.w - 25);
        if (enabled and hb.clicked) {
            g.estilo.cor_texto = pr.txt;
            if (ctl.fundo) g.estilo.cor_fundo = pr.bg;
            g.estilo.cor_borda = pr.brd;
            g.estilo.contorno = pr.cont;
            g.hex_cor_sync = 0xFFFF_FFFF;
        }
    }
    y += 66;

    // 4. Seletor unificado de cores (alvo + 10 swatches + hex customizado). Sem fundo (Topo/
    // Base), só o texto e a borda.
    y += tituloSecao(ctx, dl, x, y, i18n.tr("CORES", "COLORS"));
    if (!ctl.fundo and g.cor_alvo == 1) g.cor_alvo = 0;
    const alvos = [_]struct { pt: []const u8, en: []const u8, i: u8 }{
        .{ .pt = "Texto", .en = "Text", .i = 0 },
        .{ .pt = "Fundo", .en = "Fill", .i = 1 },
        .{ .pt = "Borda", .en = "Outline", .i = 2 },
    };
    const n_alvos: f32 = if (ctl.fundo) 3 else 2;
    const aw3 = (w - 4 * (n_alvos - 1)) / n_alvos;
    var ax = x;
    for (alvos) |al| {
        if (al.i == 1 and !ctl.fundo) continue;
        const ar: d.Rect = .{ .x = ax, .y = y, .w = aw3, .h = 23 };
        ax += aw3 + 4;
        if (chipPequeno(ctx, dl, id_painel + 15 + al.i, ar, i18n.tr(al.pt, al.en), g.cor_alvo == al.i, enabled)) {
            g.cor_alvo = al.i;
            g.hex_cor_sync = 0xFFFF_FFFF;
        }
    }
    y += 29;

    const alvo = corAlvoPtr(g);
    const gap: f32 = 4;
    const sw = (w - gap * @as(f32, @floatFromInt(paleta_cores.len - 1))) / @as(f32, @floatFromInt(paleta_cores.len));
    for (paleta_cores, 0..) |hex, i| {
        const sr: d.Rect = .{ .x = x + @as(f32, @floatFromInt(i)) * (sw + gap), .y = y, .w = sw, .h = 21 };
        const hb = d.hit(ctx, id_painel + 20 + i, sr);
        d.rect(dl, sr, d.Rgba.hex(hex), 5);
        const on = alvo.* == hex;
        d.border(dl, sr, if (on) ctx.col(.accent) else ctx.col(.border), 5, if (on) 2 else 1);
        if (enabled and hb.clicked) {
            alvo.* = hex;
            g.hex_cor_sync = 0xFFFF_FFFF;
        }
    }
    y += 27;

    // Campo hex customizado (#RRGGBB) ao vivo.
    if (alvo.* != g.hex_cor_sync or g.cor_alvo != g.hex_alvo_sync) {
        @memset(&g.hex_buf, 0);
        _ = std.fmt.bufPrint(&g.hex_buf, "#{X:0>6}", .{alvo.* & 0xFFFFFF}) catch {};
        g.hex_cor_sync = alvo.*;
        g.hex_alvo_sync = g.cor_alvo;
    }
    const prev_sq: d.Rect = .{ .x = x, .y = y, .w = 28, .h = 28 };
    d.rect(dl, prev_sq, d.Rgba.hex(alvo.*), 6);
    d.border(dl, prev_sq, ctx.col(.border), 6, 1);
    const hex_r: d.Rect = .{ .x = x + 34, .y = y, .w = w - 34, .h = 28 };
    qa.mark(hex_r, "gif-caption-hex", .{});
    // Fazendo o GIF, só leitura (como o resto do painel).
    _ = forum.textInput(ctx, dl, hex_r, "##legenda-hex", "#RRGGBB", &g.hex_buf, if (enabled) 0 else c.ImGuiInputTextFlags_ReadOnly);
    if (enabled) if (lc.parseHex(std.mem.sliceTo(&g.hex_buf, 0))) |parsed| {
        if (parsed != alvo.*) {
            alvo.* = parsed;
            g.hex_cor_sync = parsed;
        }
    };
    return y + 28;
}

fn abaTexto(ctx: *d.Ctx, dl: *c.ImDrawList, g: *Dialogo, x: f32, y0: f32, w: f32, enabled: bool) f32 {
    var y = y0;

    // 1. Família de fonte (5 estilos).
    y += tituloSecao(ctx, dl, x, y, i18n.tr("FONTE", "FONT"));
    const f_nomes = [_]struct { pt: []const u8, en: []const u8 }{
        .{ .pt = "Meme", .en = "Impact" },
        .{ .pt = "Sem serifa", .en = "Sans" },
        .{ .pt = "Serifada", .en = "Serif" },
        .{ .pt = "Mono", .en = "Mono" },
        .{ .pt = "Quadrinho", .en = "Comic" },
    };
    const fw3 = (w - 8) / 3;
    for (f_nomes[0..3], 0..) |fnm, i| {
        const fr: d.Rect = .{ .x = x + @as(f32, @floatFromInt(i)) * (fw3 + 4), .y = y, .w = fw3, .h = 24 };
        qa.mark(fr, "gif-caption-font:{d}", .{i});
        if (chipPequeno(ctx, dl, id_painel + 120 + i, fr, i18n.tr(fnm.pt, fnm.en), g.estilo.fonte == i, enabled)) g.estilo.fonte = @intCast(i);
    }
    y += 28;
    const fw2 = (w - 4) / 2;
    for (f_nomes[3..5], 0..) |fnm, i| {
        const idx = i + 3;
        const fr: d.Rect = .{ .x = x + @as(f32, @floatFromInt(i)) * (fw2 + 4), .y = y, .w = fw2, .h = 24 };
        qa.mark(fr, "gif-caption-font:{d}", .{idx});
        if (chipPequeno(ctx, dl, id_painel + 120 + idx, fr, i18n.tr(fnm.pt, fnm.en), g.estilo.fonte == idx, enabled)) g.estilo.fonte = @intCast(idx);
    }
    y += 32;

    // 2. Sliders de tipografia e preenchimento.
    y += tituloSecao(ctx, dl, x, y, i18n.tr("AJUSTES", "TYPOGRAPHY"));
    var vb: [24]u8 = undefined;

    const pct: u32 = @intFromFloat(@round(g.estilo.escala_fonte * 100));
    const sz_v = std.fmt.bufPrint(&vb, "{d}%", .{pct}) catch "";
    y += sliderRotulado(ctx, dl, id_painel + 130, x, y, w, i18n.tr("Tamanho", "Size"), sz_v, &g.estilo.escala_fonte, 0.5, 2.0, enabled);

    const lh_pct: u32 = @intFromFloat(@round(g.estilo.entrelinha * 100));
    const lh_v = std.fmt.bufPrint(&vb, "{d}%", .{lh_pct}) catch "";
    y += sliderRotulado(ctx, dl, id_painel + 131, x, y, w, i18n.tr("Entrelinha", "Line height"), lh_v, &g.estilo.entrelinha, 0.9, 1.6, enabled);

    const pad_pct: u32 = @intFromFloat(@round(g.estilo.respiro * 100));
    const pad_v = std.fmt.bufPrint(&vb, "{d}%", .{pad_pct}) catch "";
    y += sliderRotulado(ctx, dl, id_painel + 132, x, y, w, i18n.tr("Margem", "Padding"), pad_v, &g.estilo.respiro, 0.5, 1.8, enabled);

    // A opacidade do fundo só onde ele fica por cima da imagem (no balão e no recorte).
    const ctl = lc.controles(g.modo, g.peso_unico);
    if (ctl.opacidade) {
        var op_f: f32 = @floatFromInt(g.estilo.opacidade_fundo);
        const op_v = std.fmt.bufPrint(&vb, "{d}%", .{g.estilo.opacidade_fundo}) catch "";
        y += sliderRotulado(ctx, dl, id_painel + 133, x, y, w, i18n.tr("Opacidade do fundo", "Fill opacity"), op_v, &op_f, 0, 100, enabled);
        g.estilo.opacidade_fundo = @intFromFloat(@round(std.math.clamp(op_f, 0, 100)));
    }

    var cf: f32 = @floatFromInt(g.estilo.contorno);
    const ct_v = std.fmt.bufPrint(&vb, "{d}px", .{g.estilo.contorno}) catch "";
    y += sliderRotulado(ctx, dl, id_painel + 134, x, y, w, i18n.tr("Contorno", "Stroke"), ct_v, &cf, 0, 8, enabled);
    g.estilo.contorno = @intFromFloat(@round(std.math.clamp(cf, 0, 8)));

    // 3. Alinhamento e opções de destaque.
    y += 2;
    y += tituloSecao(ctx, dl, x, y, i18n.tr("ALINHAMENTO", "ALIGNMENT"));
    const al_lbl = [_]struct { a: lc.Alinhamento, pt: []const u8, en: []const u8 }{
        .{ .a = .esquerda, .pt = "Esquerda", .en = "Left" },
        .{ .a = .centro, .pt = "Centro", .en = "Center" },
        .{ .a = .direita, .pt = "Direita", .en = "Right" },
    };
    for (al_lbl, 0..) |al, i| {
        const ar: d.Rect = .{ .x = x + @as(f32, @floatFromInt(i)) * (fw3 + 4), .y = y, .w = fw3, .h = 24 };
        if (chipPequeno(ctx, dl, id_painel + 140 + i, ar, i18n.tr(al.pt, al.en), g.estilo.alinhamento == al.a, enabled)) g.estilo.alinhamento = al.a;
    }
    y += 29;
    // Numa fonte de um peso só (Impact, Anton…) o negrito não muda nada: some.
    const n_chips: f32 = if (ctl.negrito) 3 else 2;
    const cw = (w - 4 * (n_chips - 1)) / n_chips;
    var cx = x;
    if (chipPequeno(ctx, dl, id_painel + 144, .{ .x = cx, .y = y, .w = cw, .h = 24 }, "CAPS", g.estilo.maiusculas, enabled)) g.estilo.maiusculas = !g.estilo.maiusculas;
    cx += cw + 4;
    if (ctl.negrito) {
        if (chipPequeno(ctx, dl, id_painel + 145, .{ .x = cx, .y = y, .w = cw, .h = 24 }, i18n.tr("Negrito", "Bold"), g.estilo.negrito, enabled)) g.estilo.negrito = !g.estilo.negrito;
        cx += cw + 4;
    }
    if (chipPequeno(ctx, dl, id_painel + 146, .{ .x = cx, .y = y, .w = x + w - cx, .h = 24 }, i18n.tr("Sombra", "Shadow"), g.estilo.sombra_texto, enabled)) g.estilo.sombra_texto = !g.estilo.sombra_texto;
    return y + 24;
}

fn abaEfeitos(ctx: *d.Ctx, dl: *c.ImDrawList, g: *Dialogo, x: f32, y0: f32, w: f32, enabled: bool) f32 {
    var y = y0;

    // 1. Velocidade.
    y += tituloSecao(ctx, dl, x, y, i18n.tr("VELOCIDADE", "SPEED"));
    const vels = [_]struct { v: f32, lbl: []const u8 }{
        .{ .v = 0.5, .lbl = "0.5x" },
        .{ .v = 1.0, .lbl = "1x" },
        .{ .v = 1.5, .lbl = "1.5x" },
        .{ .v = 2.0, .lbl = "2x" },
        .{ .v = 3.0, .lbl = "3x" },
        .{ .v = 4.0, .lbl = "4x" },
    };
    const vw6 = (w - 20) / 6;
    for (vels, 0..) |vl, i| {
        const r: d.Rect = .{ .x = x + @as(f32, @floatFromInt(i)) * (vw6 + 4), .y = y, .w = vw6, .h = 25 };
        qa.mark(r, "gif-caption-speed:{d}", .{i});
        if (chipPequeno(ctx, dl, id_painel + 50 + i, r, vl.lbl, @abs(g.estilo.velocidade - vl.v) < 0.05, enabled)) g.estilo.velocidade = vl.v;
    }
    y += 35;

    // 2. Reprodução.
    y += tituloSecao(ctx, dl, x, y, i18n.tr("REPRODUÇÃO", "PLAYBACK"));
    const reps = [_]struct { r: lc.Reproducao, pt: []const u8, en: []const u8 }{
        .{ .r = .normal, .pt = "Normal", .en = "Normal" },
        .{ .r = .reverso, .pt = "Reverso", .en = "Reverse" },
        .{ .r = .vai_volta, .pt = "Vai-volta", .en = "Boomerang" },
    };
    const rw3 = (w - 8) / 3;
    for (reps, 0..) |rp, i| {
        const r: d.Rect = .{ .x = x + @as(f32, @floatFromInt(i)) * (rw3 + 4), .y = y, .w = rw3, .h = 25 };
        qa.mark(r, "gif-caption-rep:{s}", .{@tagName(rp.r)});
        if (chipPequeno(ctx, dl, id_painel + 58 + i, r, i18n.tr(rp.pt, rp.en), g.estilo.reproducao == rp.r, enabled)) g.estilo.reproducao = rp.r;
    }
    y += 35;

    // 3. Espelhamento H / V.
    y += tituloSecao(ctx, dl, x, y, i18n.tr("ESPELHAR", "FLIP"));
    const hw = (w - 6) / 2;
    const flh_r: d.Rect = .{ .x = x, .y = y, .w = hw, .h = 25 };
    const flv_r: d.Rect = .{ .x = x + hw + 6, .y = y, .w = hw, .h = 25 };
    qa.mark(flh_r, "gif-caption-flip:h", .{});
    qa.mark(flv_r, "gif-caption-flip:v", .{});
    if (chipPequeno(ctx, dl, id_painel + 62, flh_r, i18n.tr("Horizontal", "Flip H"), g.estilo.espelhar, enabled)) g.estilo.espelhar = !g.estilo.espelhar;
    if (chipPequeno(ctx, dl, id_painel + 63, flv_r, i18n.tr("Vertical", "Flip V"), g.estilo.espelhar_v, enabled)) g.estilo.espelhar_v = !g.estilo.espelhar_v;
    y += 35;

    // 4. Filtros de cor (grade 3×2).
    y += tituloSecao(ctx, dl, x, y, i18n.tr("FILTRO DE COR", "COLOR FILTER"));
    const filtros = [_]struct { f: lc.FiltroCor, pt: []const u8, en: []const u8 }{
        .{ .f = .nenhum, .pt = "Nenhum", .en = "None" },
        .{ .f = .deepfry, .pt = "Frito", .en = "Deep Fry" },
        .{ .f = .pb, .pt = "P&B", .en = "B&W" },
        .{ .f = .inverter, .pt = "Inverter", .en = "Invert" },
        .{ .f = .sepia, .pt = "Sépia", .en = "Sepia" },
        .{ .f = .triggered, .pt = "Pistola", .en = "Triggered" },
    };
    for (filtros, 0..) |fl, i| {
        const col: f32 = @floatFromInt(i % 3);
        const row: f32 = @floatFromInt(i / 3);
        const fr: d.Rect = .{ .x = x + col * (rw3 + 4), .y = y + row * 30, .w = rw3, .h = 25 };
        qa.mark(fr, "gif-caption-filter:{s}", .{@tagName(fl.f)});
        if (chipPequeno(ctx, dl, id_painel + 70 + i, fr, i18n.tr(fl.pt, fl.en), g.estilo.filtro == fl.f, enabled)) g.estilo.filtro = fl.f;
    }
    y += 68;

    // 5. Tremor / Shake.
    y += tituloSecao(ctx, dl, x, y, i18n.tr("MOVIMENTO", "MOTION"));
    var tb: [24]u8 = undefined;
    var tr_f: f32 = @floatFromInt(g.estilo.tremor);
    const tr_v = std.fmt.bufPrint(&tb, "{d}%", .{g.estilo.tremor}) catch "";
    y += sliderRotulado(ctx, dl, id_painel + 80, x, y, w, i18n.tr("Tremor", "Shake"), tr_v, &tr_f, 0, 100, enabled);
    g.estilo.tremor = @intFromFloat(@round(std.math.clamp(tr_f, 0, 100)));
    return y;
}

fn pilulaInfo(dl: *c.ImDrawList, ctx: *d.Ctx, x: f32, y: f32, txt: []const u8, accent: bool) f32 {
    const f = ctx.ui.get(.medium);
    const pw = d.width(f, 11, txt) + 14;
    const pr: d.Rect = .{ .x = x, .y = y, .w = pw, .h = 20 };
    d.rect(dl, pr, if (accent) ctx.col(.accent).alpha(0.20) else ctx.col(.rail), 10);
    if (accent) d.border(dl, pr, ctx.col(.accent).alpha(0.55), 10, 1);
    d.text(dl, f, 11, pr.x + 7, d.centerY(pr, 11), if (accent) ctx.col(.text) else ctx.col(.muted), txt);
    return pw + 6;
}

/// A marca da ponta na prévia, onde a ponta está de verdade (no recorte embaixo, virada, e
/// com os limites dela). Arrastando, a camada atrasa até `intervalo_arrasto_ms`: uma linha
/// do meio da base até o mouse e o contorno do balão no lugar novo mostram já o que muda.
fn desenharPonta(ctx: *d.Ctx, dl: *c.ImDrawList, g: *const Dialogo, img: d.Rect) void {
    const ac = ctx.col(.accent);
    const P = struct {
        fn em(r: d.Rect, p: [2]f32) [2]f32 {
            return .{ r.x + p[0] * r.w, r.y + p[1] * r.h };
        }
        fn marca(dl_: *c.ImDrawList, t: [2]f32, cor: d.Rgba) void {
            c.ImDrawList_AddCircleEx(dl_, d.v(t[0], t[1]), 6, cor.u(), 0, 1.8, 0);
            d.circle(dl_, t[0], t[1], 2.2, cor);
        }
    };
    const cm = g.camada orelse return P.marca(dl, P.em(img, g.ponta), ac);
    const atrasada_ponta = cm.ponta_usada[0] != g.ponta[0] or cm.ponta_usada[1] != g.ponta[1];
    var tip: [2]f32 = P.em(img, g.ponta);
    if (cm.cauda_norm) |cn| {
        if (atrasada_ponta and !g.arrastando_caixa) {
            const b = P.em(img, cn[0]);
            d.line(dl, b[0], b[1], tip[0], tip[1], ac.alpha(0.85), 2);
        } else tip = P.em(img, cn[1]);
    }
    if (g.arrastando_caixa) if (g.balao_pos) |bp| {
        const usada = cm.pos_usada orelse .{ -1, -1 };
        if (usada[0] != bp[0] or usada[1] != bp[1]) {
            const c0 = cm.caixa_norm;
            const r: d.Rect = .{ .x = img.x + (bp[0] - c0[2] / 2) * img.w, .y = img.y + (bp[1] - c0[3] / 2) * img.h, .w = c0[2] * img.w, .h = c0[3] * img.h };
            d.border(dl, r, ac.alpha(0.85), 6, 1.5);
        }
    };
    P.marca(dl, tip, ac);
}

pub fn draw(ctx: *d.Ctx) void {
    const g: *Dialogo = if (dlg) |*x| x else return popup.close(ctx);
    if (!ctx.st.settings.gif_caption) {
        if (g.fase == .fazendo) pararDeFazer(g);
        return @import("gif_picker.zig").voltar(ctx, g.picker_x, g.picker_y);
    }
    const fam = ctx.ui;
    const scale = ctx.io.*.DisplayFramebufferScale.x;
    if (g.fase == .sem_previas and ctx.st.settings.gif_hosts) {
        media_url.allow_gif_hosts.store(true, .release);
        comecarAbrir(g);
    }
    const shake_pct: u32 = @max(@as(u32, g.estilo.tremor), if (g.estilo.filtro == .triggered) @as(u32, 48) else 0);
    if (g.fase == .fazendo or g.fase == .baixando) anim.at(ctx.now_ms + 120);
    if (shake_pct > 0) anim.at(ctx.now_ms + 45);
    atualizarCamada(ctx, g);
    atualizarPreviaTex(ctx, g);

    const base = baseDe(g);
    const barra: u32 = if (g.camada) |cm| cm.barra else 0;
    const barra_embaixo = if (g.camada) |cm| cm.barra_embaixo else false;
    const bw: f32 = @floatFromInt(base[0]);
    const bh: f32 = @floatFromInt(base[1] + barra);

    const wd_want: f32 = 844;
    const h_want: f32 = 556;
    const r = forum.dialogRect(ctx, wd_want, h_want);
    if (trazer_frente) {
        trazer_frente = false;
        c.ImGui_SetNextWindowFocus();
    }
    const dl = popup.beginWindow("##legenda-gif", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "gif-caption-dialog", .{});

    // --- Cabeçalho ---
    const hdr_h: f32 = 46;
    const x0 = r.x + 18;
    const titulo_txt = i18n.tr("Legenda no GIF", "Caption GIF");
    d.text(dl, fam.get(.bold), 16.5, x0, r.y + 13, ctx.col(.text), titulo_txt);
    var bx = x0 + d.width(fam.get(.bold), 16.5, titulo_txt) + 12;
    var dbuf: [32]u8 = undefined;
    const dim_txt = std.fmt.bufPrint(&dbuf, "{d}×{d}", .{ base[0], base[1] + barra }) catch "";
    bx += pilulaInfo(dl, ctx, bx, r.y + 13, dim_txt, false);
    if (@abs(g.estilo.velocidade - 1.0) > 0.05) {
        var vbuf: [16]u8 = undefined;
        const vtxt = std.fmt.bufPrint(&vbuf, "{d:.1}x", .{g.estilo.velocidade}) catch "";
        bx += pilulaInfo(dl, ctx, bx, r.y + 13, vtxt, true);
    }
    if (g.estilo.filtro != .nenhum) {
        const fl_txt = switch (g.estilo.filtro) {
            .nenhum => "",
            .deepfry => i18n.tr("Frito", "Deep Fry"),
            .pb => i18n.tr("P&B", "B&W"),
            .inverter => i18n.tr("Inverter", "Invert"),
            .sepia => i18n.tr("Sépia", "Sepia"),
            .triggered => i18n.tr("Pistola", "Triggered"),
        };
        bx += pilulaInfo(dl, ctx, bx, r.y + 13, fl_txt, true);
    }
    // Botão fechar (×) no canto superior direito.
    const xr: d.Rect = .{ .x = r.right() - 40, .y = r.y + 10, .w = 26, .h = 26 };
    const xh = d.hit(ctx, id_fechar, xr);
    if (xh.hovered) d.rect(dl, xr, ctx.col(.hover), 6);
    const xcx = xr.x + xr.w / 2;
    const xcy = xr.y + xr.h / 2;
    const xcol = if (xh.hovered) ctx.col(.text) else ctx.col(.muted);
    d.line(dl, xcx - 4.5, xcy - 4.5, xcx + 4.5, xcy + 4.5, xcol, 1.5);
    d.line(dl, xcx + 4.5, xcy - 4.5, xcx - 4.5, xcy + 4.5, xcol, 1.5);
    if (xh.clicked) return cancelar(ctx);
    d.line(dl, r.x + 1, r.y + hdr_h, r.right() - 1, r.y + hdr_h, ctx.col(.border), 1);

    // --- Corpo em duas colunas ---
    const footer_y = r.bottom() - 54;
    const body_y = r.y + hdr_h + 12;
    const side_w: f32 = @min(332, @max(264, r.w * 0.40));
    const iw = @max(r.w - side_w - 52, 240);
    const sx = x0 + iw + 18;
    d.line(dl, sx - 9, r.y + hdr_h, sx - 9, footer_y, ctx.col(.border), 1);

    // --- Coluna esquerda: palco da prévia + caixas de texto ---
    var sb: [200]u8 = undefined;
    const est = estado(&sb, g);
    const est_h: f32 = if (est) |e| inbox.wrapText(null, fam.get(.regular), 12, 0, 0, iw, e.texto, 3, ctx.col(.faint)) + (if (g.fase == .fazendo) @as(f32, 16) else @as(f32, 8)) else 0;
    const dica_h: f32 = if (est == null and (g.modo == .balao or g.modo == .recorte)) 18 else 0;
    const previas_h: f32 = if (g.fase == .sem_previas) 62 else 0;
    const baixo_total = 36 + 10 + dica_h + previas_h + est_h + 8;
    const stage_h = @max(160, (footer_y - body_y) - baixo_total);
    const stage_r: d.Rect = .{ .x = x0, .y = body_y, .w = iw, .h = stage_h };
    d.rect(dl, stage_r, ctx.col(.rail).mix(d.Rgba.black, 0.28), 10);
    d.border(dl, stage_r, ctx.col(.border), 10, 1);

    const pad_stage: f32 = 12;
    const k = @min((stage_r.w - pad_stage * 2) / bw, (stage_r.h - pad_stage * 2) / bh);
    const pw = bw * k;
    const ph = bh * k;
    const pr: d.Rect = .{ .x = stage_r.x + (stage_r.w - pw) / 2, .y = stage_r.y + (stage_r.h - ph) / 2, .w = pw, .h = ph };
    const bar_h = @as(f32, @floatFromInt(barra)) * k;
    const img: d.Rect = if (barra > 0 and barra_embaixo)
        .{ .x = pr.x, .y = pr.y, .w = pw, .h = ph - bar_h }
    else
        .{ .x = pr.x, .y = pr.y + bar_h, .w = pw, .h = ph - bar_h };
    qa.mark(img, "gif-caption-preview", .{});

    // Tremor ao vivo na prévia (recortado na área da imagem).
    var jx: f32 = 0;
    var jy: f32 = 0;
    if (shake_pct > 0) {
        const tick: u32 = @truncate(@as(u64, @intCast(@max(ctx.now_ms, 0))) / 45);
        const amp: f32 = @max(1.5, @min(img.w, img.h) * @as(f32, @floatFromInt(shake_pct)) / 1800.0);
        const h1 = (tick *% 2654435761) ^ 0x9E3779B9;
        const h2 = (tick *% 2246822519) ^ 0x85EBCA6B;
        jx = (@as(f32, @floatFromInt(h1 % 101)) / 50.0 - 1.0) * amp;
        jy = (@as(f32, @floatFromInt(h2 % 101)) / 50.0 - 1.0) * amp;
    }
    const draw_img: d.Rect = .{ .x = img.x + jx, .y = img.y + jy, .w = img.w, .h = img.h };

    d.rect(dl, pr, d.Rgba.black.alpha(0.35), 4);
    c.ImDrawList_PushClipRect(dl, d.v(img.x, img.y), d.v(img.right(), img.bottom()), true);
    var desenhou = false;
    if (g.prev_tex) |pt| {
        const ref: c.ImTextureRef = .{ ._TexData = null, ._TexID = @intFromPtr(pt) };
        imagemEspelhada(dl, ref, draw_img, g.estilo.espelhar, g.estilo.espelhar_v);
        desenhou = true;
    }
    const pode_ver = g.mostra.len > 0 and (ctx.st.settings.gif_hosts or !externo(g.mostra));
    if (!desenhou and pode_ver) switch (ctx.images.getEx(g.mostra, 480 * scale, 480 * scale, ctx.st.window_focused)) {
        .ready => |t| {
            // O transparente como sai no GIF: branco (os quadros da prévia já vêm assim).
            d.rect(dl, draw_img, d.Rgba.white, 0);
            imagemEspelhada(dl, t.ref, draw_img, g.estilo.espelhar, g.estilo.espelhar_v);
            desenhou = true;
        },
        else => {},
    };
    if (!desenhou) if (g.aberto.primeiro) |p| {
        if (g.primeiro_tex == null) {
            g.primeiro_tex = novaTextura(ctx, g.aberto.base[0], g.aberto.base[1]);
            if (g.primeiro_tex) |t| _ = c.SDL_UpdateTexture(t, null, p.ptr, @intCast(g.aberto.base[0] * 4));
        }
        if (g.primeiro_tex) |t| {
            const ref: c.ImTextureRef = .{ ._TexData = null, ._TexID = @intFromPtr(t) };
            imagemEspelhada(dl, ref, draw_img, g.estilo.espelhar, g.estilo.espelhar_v);
            desenhou = true;
        }
    };
    if (!desenhou) {
        const f = fam.get(.medium);
        _ = d.textClipped(dl, f, 12, img.x + 8, d.centerY(img, 12), ctx.col(.muted), g.titulo, img.w - 16);
    }
    c.ImDrawList_PopClipRect(dl);

    if (g.camada_tex) |t| {
        const dst_r: d.Rect = if (barra > 0)
            (if (barra_embaixo) .{ .x = pr.x, .y = pr.bottom() - bar_h, .w = pw, .h = bar_h } else .{ .x = pr.x, .y = pr.y, .w = pw, .h = bar_h })
        else
            img;
        imagem(dl, t, dst_r);
    }
    d.border(dl, pr, d.Rgba.white.alpha(0.08), 0, 1);

    // Interação direta na prévia para balão e recorte.
    if ((g.modo == .balao or g.modo == .recorte) and g.fase != .fazendo) {
        const hb = d.hit(ctx, id_previa, img);
        const mx = std.math.clamp((ctx.mouse.x - img.x) / @max(img.w, 1), 0, 1);
        const my = std.math.clamp((ctx.mouse.y - img.y) / @max(img.h, 1), 0, 1);
        if (hb.hovered and c.ImGui_IsMouseClicked(0)) {
            g.arrastando_caixa = false;
            if (g.modo == .balao) if (g.camada) |cm| {
                const c0 = cm.caixa_norm;
                if (c0[2] > 0 and mx >= c0[0] and mx <= c0[0] + c0[2] and my >= c0[1] and my <= c0[1] + c0[3]) {
                    // Pega o balão onde ele está: o centro anda o que o mouse andar.
                    g.arrastando_caixa = true;
                    g.arrasto_centro = .{ c0[0] + c0[2] / 2, c0[1] + c0[3] / 2 };
                    g.arrasto_mouse = .{ mx, my };
                }
            };
        }
        if (hb.held or hb.clicked) {
            if (g.arrastando_caixa and g.modo == .balao) {
                g.balao_pos = lc.arrastarCentro(g.arrasto_centro, g.arrasto_mouse, .{ mx, my });
            } else {
                g.ponta = .{ mx, my };
            }
        }
        if (!c.ImGui_IsMouseDown(0)) g.arrastando_caixa = false;
        if (hb.hovered or hb.held) {
            c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_Hand);
            desenharPonta(ctx, dl, g, img);
        }
    }

    // Caixas de texto logo abaixo do palco.
    var y = stage_r.bottom() + 10;
    var enter = false;
    // Fazendo o GIF, o texto fica só para ler (o que sai é o de quando Enviar foi clicado).
    const flags_txt: c_int = c.ImGuiInputTextFlags_EnterReturnsTrue | (if (g.fase == .fazendo) c.ImGuiInputTextFlags_ReadOnly else 0);
    if (g.modo == .impact) {
        const hw = (iw - 8) / 2;
        const ir1: d.Rect = .{ .x = x0, .y = y, .w = hw, .h = 36 };
        const ir2: d.Rect = .{ .x = x0 + hw + 8, .y = y, .w = hw, .h = 36 };
        qa.mark(ir1, "gif-caption-text", .{});
        qa.mark(ir2, "gif-caption-text-bottom", .{});
        if (popup.appearing) c.ImGui_SetKeyboardFocusHere();
        if (forum.textInput(ctx, dl, ir1, "##legenda-gif-texto", i18n.trZ("Texto de cima", "Top text").ptr, &g.texto, flags_txt)) enter = true;
        if (forum.textInput(ctx, dl, ir2, "##legenda-gif-baixo", i18n.trZ("Texto de baixo", "Bottom text").ptr, &g.texto_baixo, flags_txt)) enter = true;
    } else {
        const ir: d.Rect = .{ .x = x0, .y = y, .w = iw, .h = 36 };
        qa.mark(ir, "gif-caption-text", .{});
        if (popup.appearing) c.ImGui_SetKeyboardFocusHere();
        const hint = if (g.modo == .recorte)
            i18n.trZ("Texto opcional no recorte", "Optional text in cutout")
        else
            i18n.trZ("Escreva a legenda", "Write the caption");
        enter = forum.textInput(ctx, dl, ir, "##legenda-gif-texto", hint.ptr, &g.texto, flags_txt);
    }
    y += 42;

    if (g.fase == .sem_previas) {
        const br: d.Rect = .{ .x = x0, .y = y, .w = iw, .h = 54 };
        d.rect(dl, br, ctx.col(.elevated), 6);
        _ = d.textClipped(dl, fam.get(.regular), 12, br.x + 10, br.y + 8, ctx.col(.text), i18n.tr("Para legendar, o app baixa o GIF do site dos GIFs (KLIPY ou Tenor), que vê o seu IP.", "To caption it, the app downloads the GIF from the GIF site (KLIPY or Tenor), which sees your IP."), br.w - 20);
        const label = i18n.tr("Ligar prévias", "Turn on previews");
        const bf = fam.get(.semibold);
        const bb: d.Rect = .{ .x = br.x + 10, .y = br.y + 26, .w = d.width(bf, 12, label) + 18, .h = 22 };
        const bh2 = d.hit(ctx, id_previas, bb);
        qa.mark(bb, "gif-caption-previews-on", .{});
        d.rect(dl, bb, if (bh2.hovered) ctx.col(.accent).mix(d.Rgba.white, 0.12) else ctx.col(.accent), 5);
        d.text(dl, bf, 12, bb.x + 9, d.centerY(bb, 12), ctx.col(.accent_text), label);
        if (bh2.clicked) ctx.st.settings.gif_hosts = true;
        y += previas_h;
    }

    if (est) |e| {
        if (g.fase == .fazendo) {
            const bar: d.Rect = .{ .x = x0, .y = y + 2, .w = iw, .h = 4 };
            d.rect(dl, bar, ctx.col(.rail), 2);
            const frac = @as(f32, @floatFromInt(progresso.load(.acquire))) / 1000;
            d.rect(dl, .{ .x = bar.x, .y = bar.y, .w = @max(4, bar.w * frac), .h = bar.h }, ctx.col(.accent), 2);
            qa.mark(bar, "gif-caption-progress", .{});
            y += 10;
        }
        _ = inbox.wrapText(dl, fam.get(.regular), 12, x0, y, iw, e.texto, 3, if (e.ruim) ctx.col(.danger) else ctx.col(.faint));
        qa.mark(.{ .x = x0, .y = y, .w = iw, .h = 16 }, "gif-caption-status:{s}", .{@tagName(g.fase)});
    } else if (g.modo == .balao) {
        _ = d.textClipped(dl, fam.get(.regular), 11.5, x0, y, ctx.col(.faint), i18n.tr("Arraste o balão para mover ou clique no GIF para apontar a cauda.", "Drag the bubble to move it, or click the GIF to aim the tail."), iw);
    } else if (g.modo == .recorte) {
        _ = d.textClipped(dl, fam.get(.regular), 11.5, x0, y, ctx.col(.faint), i18n.tr("Clique no GIF para apontar a cauda do recorte (o texto é opcional).", "Click the GIF to aim the cutout's tail (text is optional)."), iw);
    }

    // --- Coluna direita: inspetor em 3 abas ---
    painelInspetor(ctx, dl, g, .{ .x = sx, .y = body_y, .w = r.right() - 18 - sx, .h = footer_y - body_y - 6 });

    // --- Rodapé ---
    d.line(dl, r.x + 1, footer_y, r.right() - 1, footer_y, ctx.col(.border), 1);
    const rst_lbl = i18n.tr("Redefinir", "Reset");
    const rst_w = inbox.buttonWidth(ctx, rst_lbl);
    const rst_r: d.Rect = .{ .x = x0, .y = footer_y + 13, .w = rst_w, .h = 28 };
    qa.mark(rst_r, "gif-caption-reset", .{});
    if (inbox.button(ctx, dl, id_reset, rst_r, rst_lbl, false) and g.fase != .fazendo) {
        g.estilo = lc.Estilo.padrao(g.modo);
        g.balao_pos = null;
        g.ponta = .{ 0.35, 0.72 };
        g.hex_cor_sync = 0xFFFF_FFFF;
    }

    const tem_conteudo = g.modo == .recorte or textoDe(g).len > 0 or (g.modo == .impact and textoBaixoDe(g).len > 0);
    const pode = g.fase == .pronto and g.aberto.ok and tem_conteudo and g.camada != null and ctx.st.activeChannel() != null;
    const lbl = i18n.tr("Enviar", "Send");
    const bwd = d.width(fam.get(.semibold), 13.5, lbl) + 38;
    const br: d.Rect = .{ .x = r.right() - 18 - bwd, .y = footer_y + 10, .w = bwd, .h = 34 };
    qa.mark(br, "gif-caption-send", .{});
    const go = forum.primary(ctx, dl, fam, id_enviar, br, lbl, pode);
    const cancel = i18n.tr("Cancelar", "Cancel");
    const cw = inbox.buttonWidth(ctx, cancel);
    const cr: d.Rect = .{ .x = br.x - cw - 10, .y = br.y + 3, .w = cw, .h = 28 };
    qa.mark(cr, "gif-caption-cancel", .{});
    if (inbox.button(ctx, dl, id_cancelar, cr, cancel, false)) return cancelar(ctx);
    if ((go or enter) and pode) enviar(ctx, g);
}
