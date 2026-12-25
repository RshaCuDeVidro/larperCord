//! Editor de imagem da bandeja: antes de enviar, cortar, esconder pedaços (um nome num
//! print, um endereço, um rosto), anotar e girar. Abre pelo botão Editar no cartão de uma
//! imagem parada (ui/upload_opts.zig) e cobre a janela com o estilo do tema. Esconder vale
//! de verdade: blocos grandes, um desfoque forte ou uma tarja preta entram nos pixels do
//! arquivo que sai (as contas em core/imagem_edicao.zig). Pronto grava um PNG novo na
//! pasta temporária nossa (core/png_escrita.zig, platform/temporarios.zig), e ele toma o
//! lugar do arquivo na bandeja com o spoiler e o texto alternativo de antes; o arquivo da
//! pessoa não muda.
//!
//! As anotações (caneta, marca-texto, seta, retângulo, elipse e texto) são objetos até o
//! Pronto (core/anotacao.zig): Selecionar escolhe, arrasta e apaga cada uma, e a cor, a
//! espessura e o tamanho da barra valem para a escolhida. Na tela elas são desenhadas por
//! cima da prévia; no Pronto entram no arquivo no tamanho de verdade da imagem, por cima
//! dos pedaços escondidos (core/desenho.zig), e o texto pelo FreeType, com a mesma fonte
//! que a tela usa para cada letra (`larper_glifo`, ui/font_metrics.cpp).
//!
//! A imagem fica inteira na memória enquanto o editor está aberto, já de pé (a
//! orientação do Exif aplicada), e a tela mostra uma cópia reduzida de até 2048 pixels
//! de lado. Girar e espelhar não mexem nela: a prévia e o arquivo que sai leem a imagem
//! pela posição de agora. Com o zoom além do que a prévia tem, a lupa mostra o pedaço da
//! tela com os pixels de verdade (até 2048 de lado, feita quando o zoom para). Acima de
//! `max_pixels` o editor não abre.
//!
//! Teclas, fora de um texto sendo escrito: a letra de cada ferramenta (na dica dela),
//! Ctrl+Z desfaz, Ctrl+Shift+Z e Ctrl+Y refazem, Delete apaga a anotação escolhida,
//! Ctrl+0 ajusta à tela, Ctrl+1 mostra em tamanho real, a roda do mouse dá zoom onde está
//! o cursor, o botão do meio (ou Espaço + arrastar) move a vista, Enter = Pronto, Esc
//! solta a escolha e, sem nada escolhido, cancela.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const popup = @import("popup.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const images = @import("images.zig");
const icons = @import("icons.zig");
const bidi = @import("bidi.zig");
const state = @import("state.zig");
const ie = @import("../core/imagem_edicao.zig");
const an = @import("../core/anotacao.zig");
const dw = @import("../core/desenho.zig");
const metadados = @import("../core/metadados.zig");
const png_escrita = @import("../core/png_escrita.zig");
const pastas = @import("../core/pastas.zig");
const temporarios = @import("../platform/temporarios.zig");

const alloc = std.heap.c_allocator;

/// 20 MP em RGBA são 80 MB na memória enquanto o editor está aberto (uma foto de celular
/// de 12 MP, um print de 5K e três telas lado a lado cabem).
pub const max_pixels: u64 = 20_000_000;
/// O lado maior da prévia (a textura na tela) e o da lupa.
const lado_previa: f32 = 2048;
const lado_lupa: u32 = 2048;
/// O texto de uma anotação, em bytes.
const max_texto = 1000;
/// Na tela, o texto passa deste tamanho esticado (letras maiores encheriam o atlas).
const max_letra_tela: f32 = 128;

pub const Ferramenta = enum { selecionar, cortar, caneta, marca_texto, seta, retangulo, elipse, texto, blocos, desfoque, tarja };

const Icone = enum { selecionar, cortar, caneta, marca_texto, seta, retangulo, elipse, texto, blocos, desfoque, tarja, girar_esq, girar_dir, espelhar_h, espelhar_v, menos, mais, ajustar, desfazer, refazer, cheio, apagar };

/// A letra de cada ferramenta vale em qualquer idioma (aparece na dica).
const ferramentas = [_]struct { f: Ferramenta, pt: []const u8, en: []const u8, tecla: c.ImGuiKey, letra: u8, grupo: u2 }{
    .{ .f = .selecionar, .pt = "Selecionar", .en = "Select", .tecla = c.ImGuiKey_S, .letra = 'S', .grupo = 0 },
    .{ .f = .cortar, .pt = "Cortar", .en = "Crop", .tecla = c.ImGuiKey_C, .letra = 'C', .grupo = 0 },
    .{ .f = .caneta, .pt = "Caneta", .en = "Pen", .tecla = c.ImGuiKey_P, .letra = 'P', .grupo = 1 },
    .{ .f = .marca_texto, .pt = "Marca-texto", .en = "Highlighter", .tecla = c.ImGuiKey_H, .letra = 'H', .grupo = 1 },
    .{ .f = .seta, .pt = "Seta", .en = "Arrow", .tecla = c.ImGuiKey_A, .letra = 'A', .grupo = 1 },
    .{ .f = .retangulo, .pt = "Retângulo", .en = "Rectangle", .tecla = c.ImGuiKey_R, .letra = 'R', .grupo = 1 },
    .{ .f = .elipse, .pt = "Elipse", .en = "Ellipse", .tecla = c.ImGuiKey_E, .letra = 'E', .grupo = 1 },
    .{ .f = .texto, .pt = "Texto", .en = "Text", .tecla = c.ImGuiKey_T, .letra = 'T', .grupo = 1 },
    .{ .f = .blocos, .pt = "Pixelar", .en = "Pixelate", .tecla = c.ImGuiKey_X, .letra = 'X', .grupo = 2 },
    .{ .f = .desfoque, .pt = "Desfocar", .en = "Blur", .tecla = c.ImGuiKey_B, .letra = 'B', .grupo = 2 },
    .{ .f = .tarja, .pt = "Tarja preta", .en = "Black bar", .tecla = c.ImGuiKey_K, .letra = 'K', .grupo = 2 },
};

const paleta = [_]struct { cor: u32, pt: []const u8, en: []const u8 }{
    .{ .cor = 0xE53935, .pt = "Vermelho", .en = "Red" },
    .{ .cor = 0xFB8C00, .pt = "Laranja", .en = "Orange" },
    .{ .cor = 0xFDD835, .pt = "Amarelo", .en = "Yellow" },
    .{ .cor = 0x43A047, .pt = "Verde", .en = "Green" },
    .{ .cor = 0x1E88E5, .pt = "Azul", .en = "Blue" },
    .{ .cor = 0x8E24AA, .pt = "Roxo", .en = "Purple" },
    .{ .cor = 0x000000, .pt = "Preto", .en = "Black" },
    .{ .cor = 0xFFFFFF, .pt = "Branco", .en = "White" },
};

/// As espessuras do traço e os tamanhos do texto numa imagem de 1280 pixels de lado; as
/// maiores crescem junto (ver `fator`).
const espessuras = [4]f32{ 2, 4, 7, 12 };
const tamanhos = [4]f32{ 18, 28, 42, 64 };
const nomes_espessura = [4]struct { pt: []const u8, en: []const u8 }{
    .{ .pt = "Fino", .en = "Thin" },
    .{ .pt = "Médio", .en = "Medium" },
    .{ .pt = "Grosso", .en = "Thick" },
    .{ .pt = "Muito grosso", .en = "Extra thick" },
};
const nomes_tamanho = [4]struct { pt: []const u8, en: []const u8 }{
    .{ .pt = "Letra pequena", .en = "Small text" },
    .{ .pt = "Letra média", .en = "Medium text" },
    .{ .pt = "Letra grande", .en = "Large text" },
    .{ .pt = "Letra muito grande", .en = "Extra large text" },
};

fn corDe(v: u32) dw.Cor {
    return .{ @intCast((v >> 16) & 0xff), @intCast((v >> 8) & 0xff), @intCast(v & 0xff), 255 };
}

fn rgba(cor: dw.Cor, k: f32) d.Rgba {
    return .{ .r = @as(f32, @floatFromInt(cor[0])) / 255, .g = @as(f32, @floatFromInt(cor[1])) / 255, .b = @as(f32, @floatFromInt(cor[2])) / 255, .a = @as(f32, @floatFromInt(cor[3])) / 255 * k };
}

fn alfa(a: u8) f32 {
    return @as(f32, @floatFromInt(a)) / 255;
}

/// O que o mouse está arrastando. `alca`: 0..7 os cantos e os lados do corte (do canto de
/// cima à esquerda, no sentido do relógio), 8 o meio (mover o corte).
const Arrasto = struct {
    tipo: enum { corte_novo, alca, area, desenho, mover, vista },
    alca: u8 = 0,
    /// Onde começou, em pixels da imagem.
    x0: i64 = 0,
    y0: i64 = 0,
    p0: dw.P = .{},
    /// O corte quando começou (para mexer a partir dele, ou voltar).
    antes: ie.Ret = .{},
    /// O pedaço que está sendo marcado.
    atual: ie.Ret = .{},
    /// Mover: o objeto e quanto ele já andou.
    i: usize = 0,
    dx: f32 = 0,
    dy: f32 = 0,
    /// Vista: o mouse e o centro de quando começou, e o botão que segura.
    m0: c.ImVec2 = .{ .x = 0, .y = 0 },
    centro0: dw.P = .{},
    botao: c_int = 0,
    /// Clicou num texto com a ferramenta Texto: soltar sem arrastar abre para escrever.
    editar: bool = false,
};

/// O texto sendo escrito.
const Edicao = struct {
    /// O objeto que está sendo editado (null: um texto novo).
    i: ?usize,
    pos: dw.P,
    buf: [max_texto + 1]u8 = @splat(0),
    cor: dw.Cor,
    nivel: u2,
    estilo: dw.EstiloTexto,
    /// Quadros pedindo o foco do teclado até o campo ficar ativo.
    focar: u8 = 6,
    ativo: bool = false,
};

const Lupa = struct {
    px: []u8 = &.{},
    tex: ?*c.SDL_Texture = null,
    tw: u32 = 0,
    th: u32 = 0,
    /// O pedaço da imagem (girada) que ela mostra.
    r: ie.Ret = .{},
    versao: u32 = 0,
    ok: bool = false,
    nitida: bool = false,
};

const Editor = struct {
    /// O arquivo da bandeja que abriu (Pronto confere que ainda é ele).
    caminho: [:0]u8,
    /// A imagem inteira, de pé (sem os giros do editor).
    px: []u8,
    w: u32,
    h: u32,
    /// A prévia reduzida de pé, e a da tela (girada, com os pedaços escondidos).
    base: []u8,
    bw: u32,
    bh: u32,
    prev: []u8,
    pw: u32,
    ph: u32,
    /// Null depois de a janela ir para a bandeja (`dropTexture`) ou de um giro: refeita
    /// de `prev`.
    tex: ?*c.SDL_Texture,
    tex_w: u32 = 0,
    tex_h: u32 = 0,
    /// A textura está sem suavizar (ampliada, cada pixel aparece como é).
    nitida: bool = false,
    doc: an.Documento,
    versao_previa: u32 = 0,
    ferramenta: Ferramenta = .cortar,
    arrasto: ?Arrasto = null,
    /// A anotação sendo desenhada, e o caminho da caneta (o `pts` dela aponta para ele).
    novo: ?an.Objeto = null,
    traco: std.ArrayList(dw.P) = .empty,
    sel: ?usize = null,
    edicao: ?Edicao = null,
    /// Um texto acabou de ser fechado neste quadro: o clique e o Enter foram dele.
    fechou_texto: bool = false,
    cor: dw.Cor = corDe(paleta[0].cor),
    nivel: u2 = 1,
    nivel_texto: u2 = 1,
    cheio: bool = false,
    estilo: dw.EstiloTexto = .contorno,
    cor_propria: ?dw.Cor = null,
    hex: [8]u8 = @splat(0),
    hex_aberto: bool = false,
    /// Quadros pedindo o foco do teclado para o campo do código da cor, que acabou de
    /// abrir (digitar "E5" não troca de ferramenta).
    hex_focar: u8 = 0,
    /// O zoom (1 = cabe na tela) e o ponto da imagem no meio da tela (null: o meio dela).
    zoom: f32 = 1,
    centro: ?dw.P = null,
    vista_ms: i64 = 0,
    /// A escala da tela no último quadro (pontos por pixel da imagem).
    escala: f32 = 1,
    lupa: Lupa = .{},
    /// A lupa foi desenhada no último quadro.
    lupa_na_tela: bool = false,
    pontos: std.ArrayList(c.ImVec2) = .empty,

    fn inteira(e: *const Editor) ie.Ret {
        return e.doc.inteira();
    }
    fn dims(e: *const Editor) [2]f32 {
        const w, const h = e.doc.dims();
        return .{ @floatFromInt(w), @floatFromInt(h) };
    }
    /// Quanto as espessuras e os tamanhos crescem nesta imagem.
    fn fator(e: *const Editor) f32 {
        const w, const h = e.dims();
        return std.math.clamp(@max(w, h) / 1280, 0.5, 8);
    }
};

var ed: ?Editor = null;

/// Solta tudo (as texturas também). Só fora do desenho do editor: a textura pode estar
/// na lista de desenho do quadro.
pub fn fechar() void {
    const e: *Editor = if (ed) |*x| x else return;
    if (e.tex) |t| c.SDL_DestroyTexture(t);
    if (e.lupa.tex) |t| c.SDL_DestroyTexture(t);
    if (e.lupa.px.len > 0) alloc.free(e.lupa.px);
    alloc.free(e.px);
    alloc.free(e.base);
    alloc.free(e.prev);
    alloc.free(e.caminho);
    if (e.novo) |*o| {
        // O caminho de uma caneta no meio do traço é o `traco`.
        if (o.tipo == .caneta or o.tipo == .marca_texto) o.pts = &.{};
        o.deinit(alloc);
    }
    e.traco.deinit(alloc);
    e.pontos.deinit(alloc);
    e.doc.deinit(alloc);
    ed = null;
}

/// O renderizador vai embora (a janela na bandeja, App.releaseGpu). O editor aberto
/// continua com o que foi feito: as texturas são refeitas no próximo quadro dele.
pub fn dropTexture() void {
    const e: *Editor = if (ed) |*x| x else return;
    if (e.tex) |t| c.SDL_DestroyTexture(t);
    e.tex = null;
    if (e.lupa.tex) |t| c.SDL_DestroyTexture(t);
    e.lupa.tex = null;
    e.lupa.ok = false;
}

/// Esc é do editor: fecha o texto sendo escrito ou o código da cor, solta a anotação
/// escolhida ou cancela o arrasto, em vez de fechar tudo (ui/popup.zig).
pub fn ownsEsc() bool {
    const e: *const Editor = if (ed) |*x| x else return false;
    return e.edicao != null or e.sel != null or e.arrasto != null or e.hex_aberto;
}

/// A textura da prévia (refeita depois da bandeja ou de um giro). Null se o SDL não deu.
fn textura(ctx: *d.Ctx, e: *Editor) ?*c.SDL_Texture {
    if (e.tex) |t| return t;
    const t = c.SDL_CreateTexture(ctx.images.renderer, c.SDL_PIXELFORMAT_RGBA32, c.SDL_TEXTUREACCESS_STATIC, @intCast(e.pw), @intCast(e.ph)) orelse return null;
    _ = c.SDL_SetTextureScaleMode(t, if (e.nitida) c.SDL_SCALEMODE_NEAREST else c.SDL_SCALEMODE_LINEAR);
    _ = c.SDL_SetTextureBlendMode(t, c.SDL_BLENDMODE_BLEND);
    _ = c.SDL_UpdateTexture(t, null, e.prev.ptr, @intCast(e.pw * 4));
    e.tex = t;
    e.tex_w = e.pw;
    e.tex_h = e.ph;
    ctx.images.texture_changed = true;
    return t;
}

/// O popup do editor fechou (Pronto, Cancelar, Esc, outro popup por cima): a memória
/// volta no quadro seguinte, antes de qualquer desenho.
pub fn varrer(st: *const state.State) void {
    if (ed != null and st.popup != .editar_imagem) fechar();
}

/// Para o QA: o corte, os pedaços escondidos, o tamanho da imagem (girada), a ferramenta
/// e as anotações.
pub const Visto = struct {
    corte: ie.Ret,
    areas: []const ie.Area,
    w: u32,
    h: u32,
    ferramenta: Ferramenta,
    objs: []const an.Objeto,
    sel: ?usize,
    desfazer: bool,
    refazer: bool,
    zoom: f32,
    /// Um texto está sendo escrito, com o teclado nele.
    escrevendo: bool,
    /// A lupa que está na tela: o pedaço da imagem e os pixels dele (vazio sem lupa).
    lupa_r: ie.Ret,
    lupa_px: []const u8,
    lupa_w: u32,
};
pub fn visto() ?Visto {
    const e: *const Editor = if (ed) |*x| x else return null;
    const w, const h = e.doc.dims();
    return .{ .corte = e.doc.corte, .areas = e.doc.areas.items, .w = w, .h = h, .ferramenta = e.ferramenta, .objs = e.doc.objs.items, .sel = e.sel, .desfazer = e.doc.podeDesfazer(), .refazer = e.doc.podeRefazer(), .zoom = e.zoom, .escrevendo = if (e.edicao) |x| x.ativo else false, .lupa_r = e.lupa.r, .lupa_px = if (e.lupa_na_tela) e.lupa.px[0 .. @as(usize, e.lupa.tw) * e.lupa.th * 4] else &.{}, .lupa_w = e.lupa.tw };
}

// --- Abrir -------------------------------------------------------------------------

fn falha(ctx: *d.Ctx) void {
    ctx.st.showToast(ctx.now_ms, true, "não consegui abrir a imagem", "couldn't open the image", .{});
}
fn semMemoria(ctx: *d.Ctx) void {
    ctx.st.showToast(ctx.now_ms, true, "sem memória para editar essa imagem", "not enough memory to edit this image", .{});
}

/// Abre o arquivo `index` da bandeja no editor.
pub fn abrir(ctx: *d.Ctx, index: usize) void {
    fechar();
    const st = ctx.st;
    if (index >= st.uploads.items.len or index > std.math.maxInt(u8)) return;
    const u = &st.uploads.items[index];
    var size: usize = 0;
    const data = c.SDL_LoadFile(u.path.ptr, &size) orelse return falha(ctx);
    defer c.SDL_free(data);
    if (size > std.math.maxInt(c_int)) return falha(ctx);
    const bytes = @as([*]const u8, @ptrCast(data))[0..size];
    var w: c_int = 0;
    var h: c_int = 0;
    var comp: c_int = 0;
    if (c.stbi_info_from_memory(bytes.ptr, @intCast(size), &w, &h, &comp) == 0 or w <= 0 or h <= 0) return falha(ctx);
    if (@as(u64, @intCast(w)) * @as(u64, @intCast(h)) > max_pixels)
        return st.showToast(ctx.now_ms, true, "imagem grande demais para editar aqui (até {d} megapixels)", "image too large to edit here (up to {d} megapixels)", .{max_pixels / 1_000_000});
    const src = c.stbi_load_from_memory(bytes.ptr, @intCast(size), &w, &h, &comp, 4) orelse return falha(ctx);
    defer c.stbi_image_free(src);
    const sw: u32 = @intCast(w);
    const sh: u32 = @intCast(h);
    // De pé, como o Discord vai mostrar (o stb lê os pixels como estão no arquivo).
    const o = metadados.orientacao(bytes);
    const iw, const ih = ie.tamanhoOrientado(sw, sh, o);
    const px = alloc.alloc(u8, @as(usize, iw) * ih * 4) catch return semMemoria(ctx);
    ie.orientar(src[0 .. @as(usize, sw) * sh * 4], sw, sh, o, px);
    // A prévia no tamanho em que a imagem aparece, em pixels da tela.
    const tela = medidas(ctx, null).tela;
    const fb = ctx.io.*.DisplayFramebufferScale.x;
    const fw: f32 = @floatFromInt(iw);
    const fh: f32 = @floatFromInt(ih);
    const k = @min(1, @min(@min(lado_previa, @max(64, tela.w * fb)) / fw, @min(lado_previa, @max(64, tela.h * fb)) / fh));
    const pw: u32 = @max(1, @as(u32, @intFromFloat(@round(fw * k))));
    const ph: u32 = @max(1, @as(u32, @intFromFloat(@round(fh * k))));
    const base = alloc.alloc(u8, @as(usize, pw) * ph * 4) catch {
        alloc.free(px);
        return semMemoria(ctx);
    };
    if (pw == iw and ph == ih) @memcpy(base, px) else images.resize(px, iw, ih, base, pw, ph);
    const prev = alloc.dupe(u8, base) catch {
        alloc.free(px);
        alloc.free(base);
        return semMemoria(ctx);
    };
    const caminho = alloc.dupeSentinel(u8, u.path, 0) catch {
        alloc.free(px);
        alloc.free(base);
        alloc.free(prev);
        return semMemoria(ctx);
    };
    ed = .{ .caminho = caminho, .px = px, .w = iw, .h = ih, .base = base, .bw = pw, .bh = ph, .prev = prev, .pw = pw, .ph = ph, .tex = null, .doc = an.Documento.init(iw, ih) };
    if (textura(ctx, &ed.?) == null) {
        fechar();
        return falha(ctx);
    }
    ctx.popup(.{ .editar_imagem = .{ .index = @intCast(index) } });
}

// --- A prévia e a lupa ---------------------------------------------------------------

/// A prévia com a posição e os pedaços escondidos de agora. No começo do quadro: a
/// textura de antes ainda não está na lista de desenho dele.
fn refazerPrevia(ctx: *d.Ctx, e: *Editor) void {
    const o = e.doc.pos.exif();
    const pw, const ph = ie.tamanhoOrientado(e.bw, e.bh, o);
    ie.orientar(e.base, e.bw, e.bh, o, e.prev);
    e.pw = pw;
    e.ph = ph;
    const w, const h = e.dims();
    const kx = @as(f32, @floatFromInt(pw)) / w;
    const ky = @as(f32, @floatFromInt(ph)) / h;
    for (e.doc.areas.items) |a| ie.esconder(e.prev, pw, ph, a, 0, 0, kx, ky);
    if (e.tex) |t| {
        if (e.tex_w != pw or e.tex_h != ph) {
            c.SDL_DestroyTexture(t);
            e.tex = null;
        } else _ = c.SDL_UpdateTexture(t, null, e.prev.ptr, @intCast(pw * 4));
    }
    e.versao_previa = e.doc.versao;
    e.lupa.ok = false;
    // A mesma textura com outra imagem: o quadro não pode ser pulado por "igual".
    ctx.images.texture_changed = true;
}

/// A prévia não tem pixels para o zoom de agora (uma prévia do tamanho da imagem tem todos).
fn precisaLupa(ctx: *const d.Ctx, e: *const Editor, s: f32) bool {
    const w, _ = e.dims();
    const kp = @as(f32, @floatFromInt(e.pw)) / w;
    return kp < 0.999 and s * ctx.io.*.DisplayFramebufferScale.x > kp * 1.15;
}

/// O pedaço da imagem que aparece na tela, em pixels inteiros dela.
fn visivel(e: *const Editor, tela: d.Rect, vv: Vista) ?ie.Ret {
    const w, const h = e.dims();
    const x0 = std.math.clamp(@floor((@max(tela.x, vv.r.x) - vv.r.x) / vv.s) - 1, 0, w);
    const y0 = std.math.clamp(@floor((@max(tela.y, vv.r.y) - vv.r.y) / vv.s) - 1, 0, h);
    const x1 = std.math.clamp(@ceil((@min(tela.right(), vv.r.right()) - vv.r.x) / vv.s) + 1, 0, w);
    const y1 = std.math.clamp(@ceil((@min(tela.bottom(), vv.r.bottom()) - vv.r.y) / vv.s) + 1, 0, h);
    if (x1 - x0 < 1 or y1 - y0 < 1) return null;
    return .{ .x = @intFromFloat(x0), .y = @intFromFloat(y0), .w = @intFromFloat(x1 - x0), .h = @intFromFloat(y1 - y0) };
}

/// A lupa: com o zoom além do que a prévia mostra, o pedaço da tela com os pixels da
/// imagem inteira, feito quando a vista para de mudar. No começo do quadro.
fn lupaQuadro(ctx: *d.Ctx, e: *Editor, tela: d.Rect, vv: Vista) void {
    if (!precisaLupa(ctx, e, vv.s)) return;
    const r = visivel(e, tela, vv) orelse return;
    const fb = ctx.io.*.DisplayFramebufferScale.x;
    const fw: f32 = @floatFromInt(r.w);
    const fh: f32 = @floatFromInt(r.h);
    const kd = @min(@min(1, vv.s * fb), @min(@as(f32, @floatFromInt(lado_lupa)) / fw, @as(f32, @floatFromInt(lado_lupa)) / fh));
    const lw: u32 = std.math.clamp(@as(u32, @intFromFloat(@round(fw * kd))), 1, r.w);
    const lh: u32 = std.math.clamp(@as(u32, @intFromFloat(@round(fh * kd))), 1, r.h);
    const l = &e.lupa;
    if (l.ok and l.versao == e.doc.versao and l.r.eql(r) and l.tw == lw and l.th == lh) return;
    // Esperando o zoom ou o arrasto da vista parar.
    if (ctx.now_ms - e.vista_ms < 120) return;
    if (e.arrasto) |a| if (a.tipo == .vista) return;
    const n = @as(usize, lw) * lh * 4;
    if (l.px.len < n) {
        if (l.px.len > 0) alloc.free(l.px);
        l.px = alloc.alloc(u8, n) catch {
            l.px = &.{};
            l.ok = false;
            return;
        };
    }
    ie.amostrar(e.px, e.w, e.h, e.doc.pos.exif(), r, l.px, lw, lh);
    const kx = @as(f32, @floatFromInt(lw)) / fw;
    const ky = @as(f32, @floatFromInt(lh)) / fh;
    for (e.doc.areas.items) |a| ie.esconder(l.px[0..n], lw, lh, a, r.x, r.y, kx, ky);
    if (l.tex) |t| if (l.tw != lw or l.th != lh) {
        c.SDL_DestroyTexture(t);
        l.tex = null;
    };
    if (l.tex == null) {
        l.tex = c.SDL_CreateTexture(ctx.images.renderer, c.SDL_PIXELFORMAT_RGBA32, c.SDL_TEXTUREACCESS_STATIC, @intCast(lw), @intCast(lh));
        if (l.tex) |t| {
            _ = c.SDL_SetTextureBlendMode(t, c.SDL_BLENDMODE_BLEND);
            _ = c.SDL_SetTextureScaleMode(t, if (l.nitida) c.SDL_SCALEMODE_NEAREST else c.SDL_SCALEMODE_LINEAR);
        }
    }
    const t = l.tex orelse {
        l.ok = false;
        return;
    };
    _ = c.SDL_UpdateTexture(t, null, l.px.ptr, @intCast(lw * 4));
    l.tw = lw;
    l.th = lh;
    l.r = r;
    l.versao = e.doc.versao;
    l.ok = true;
    ctx.images.texture_changed = true;
}

// --- Editar ------------------------------------------------------------------------

/// No meio de um arrasto, desfazer e refazer esperam: o arrasto mexe no corte (ou num
/// objeto) direto e, ao soltar, volta ao de antes dele; um giro desfeito no meio deixaria
/// esse "antes" fora da imagem e estragaria a história.
fn desfazer(ctx: *d.Ctx, e: *Editor) void {
    if (e.arrasto != null) return;
    fecharTexto(ctx, e, true);
    _ = e.doc.desfazer(alloc) catch return semMemoria(ctx);
    validarSel(e);
}

fn refazer(ctx: *d.Ctx, e: *Editor) void {
    if (e.arrasto != null) return;
    fecharTexto(ctx, e, true);
    _ = e.doc.refazer(alloc) catch return semMemoria(ctx);
    validarSel(e);
}

fn validarSel(e: *Editor) void {
    if (e.sel) |i| if (i >= e.doc.objs.items.len) {
        e.sel = null;
    };
}

fn recomecar(ctx: *d.Ctx, e: *Editor) void {
    cancelarArrasto(e);
    fecharTexto(ctx, e, false);
    e.sel = null;
    e.doc.recomecar(alloc) catch return semMemoria(ctx);
    ajustar(ctx, e);
}

fn girar(ctx: *d.Ctx, e: *Editor, g: ie.Giro) void {
    // (Um botão clicado enquanto o do meio move a vista.)
    cancelarArrasto(e);
    fecharTexto(ctx, e, true);
    e.doc.girar(alloc, g) catch return semMemoria(ctx);
    ajustar(ctx, e);
}

fn apagarEscolhido(ctx: *d.Ctx, e: *Editor) void {
    const i = e.sel orelse return;
    e.sel = null;
    if (i >= e.doc.objs.items.len) return;
    e.doc.apagar(alloc, i) catch return semMemoria(ctx);
}

fn escolher(ctx: *d.Ctx, e: *Editor, f: Ferramenta) void {
    if (e.ferramenta == f) return;
    fecharTexto(ctx, e, true);
    e.ferramenta = f;
    if (e.sel) |i| {
        const texto = i < e.doc.objs.items.len and e.doc.objs.items[i].tipo == .texto;
        if (f != .selecionar and !(f == .texto and texto)) e.sel = null;
    }
}

/// A espessura do traço do nível `n` para o tipo `t`, em pixels da imagem.
fn espessura(e: *const Editor, n: u2, t: an.Tipo) f32 {
    const k: f32 = if (t == .marca_texto) 3.5 else 1;
    return espessuras[n] * e.fator() * k;
}

fn tamanho(e: *const Editor, n: u2) f32 {
    return @round(tamanhos[n] * e.fator());
}

/// A cor, o nível, o preenchimento e o estilo da barra passam a ser os da anotação.
fn copiarEstilo(e: *Editor, o: *const an.Objeto) void {
    e.cor = o.cor;
    if (o.tipo == .texto) {
        e.nivel_texto = o.nivel;
        e.estilo = o.estilo;
    } else e.nivel = o.nivel;
    if (o.tipo == .retangulo or o.tipo == .elipse) e.cheio = o.cheio;
}

const Mudanca = enum { cor, nivel, cheio, estilo };

/// O que mudou na barra vale para a anotação escolhida (um passo da história).
fn aplicarEstilo(ctx: *d.Ctx, e: *Editor, m: Mudanca) void {
    const i = e.sel orelse return;
    if (i >= e.doc.objs.items.len or e.edicao != null) return;
    const o = e.doc.objs.items[i];
    var n = o.clonar(alloc) catch return semMemoria(ctx);
    switch (m) {
        .cor => n.cor = e.cor,
        .nivel => if (o.tipo == .texto) {
            n.nivel = e.nivel_texto;
            n.tam = tamanho(e, e.nivel_texto);
            n.caixa = medirTexto(ctx, n.texto, n.tam, e.escala);
        } else {
            n.nivel = e.nivel;
            n.esp = espessura(e, e.nivel, o.tipo);
        },
        .cheio => {
            if (o.tipo != .retangulo and o.tipo != .elipse) return n.deinit(alloc);
            n.cheio = e.cheio;
        },
        .estilo => {
            if (o.tipo != .texto) return n.deinit(alloc);
            n.estilo = e.estilo;
        },
    }
    if (std.mem.eql(u8, &n.cor, &o.cor) and n.nivel == o.nivel and n.cheio == o.cheio and n.estilo == o.estilo) return n.deinit(alloc);
    e.doc.trocar(alloc, i, n) catch return semMemoria(ctx);
}

fn usarCor(ctx: *d.Ctx, e: *Editor, cor: dw.Cor) void {
    e.cor = cor;
    if (e.edicao) |*x| x.cor = cor;
    aplicarEstilo(ctx, e, .cor);
}

/// "foto.jpg" → "foto.png" (o nome que vai para o Discord).
fn nomePng(buf: []u8, nome: []const u8) []const u8 {
    if (nome.len == 0) return "imagem.png";
    const ponto_ = std.mem.lastIndexOfScalar(u8, nome, '.') orelse nome.len;
    // Sem nada antes do ponto (".png"), o nome inteiro fica.
    const raiz = d.utf8Prefix(nome[0..if (ponto_ == 0) nome.len else ponto_], buf.len - 8);
    return std.fmt.bufPrint(buf, "{s}.png", .{raiz}) catch "imagem.png";
}

/// Pronto: o recorte com os pedaços escondidos e as anotações vira um PNG novo, que
/// entra na bandeja.
fn concluir(ctx: *d.Ctx, e: *Editor, index: u8) void {
    fecharTexto(ctx, e, true);
    if (!e.doc.mudou()) return popup.close(ctx);
    e.doc.prender();
    const corte = e.doc.corte;
    const out = ie.recortar(alloc, e.px, e.w, e.h, e.doc.pos.exif(), corte, e.doc.areas.items) catch return semMemoria(ctx);
    defer alloc.free(out);
    rasterizar(ctx, e, .{ .px = out, .w = corte.w, .h = corte.h }) catch return semMemoria(ctx);
    const png = png_escrita.codificar(alloc, out, corte.w, corte.h, @as(usize, corte.w) * 4) catch return semMemoria(ctx);
    defer alloc.free(png);
    // Uma foto grande em PNG pode passar do limite: a pessoa corta menos e tenta de novo.
    // Com a compressão ligada ele entra assim mesmo, e a janela dela abre.
    if (png.len > ctx.st.limite_anexo and !@import("comprimir.zig").ligado(ctx.st)) {
        var lb: [32]u8 = undefined;
        return ctx.st.showToast(ctx.now_ms, true, "a imagem editada passou de {s}; corte um pedaço menor", "the edited image is over {s}; crop a smaller part", .{@import("attachments.zig").formatSize(&lb, ctx.st.limite_anexo)});
    }
    var nb: [256]u8 = undefined;
    const nome = nomePng(&nb, std.fs.path.basename(e.caminho));
    var pb: [1100]u8 = undefined;
    const salvo = blk: {
        const path = temporarios.novo(&pb, nome) orelse break :blk null;
        if (!c.SDL_SaveFile(path.ptr, png.ptr, png.len)) {
            temporarios.apagar(path);
            break :blk null;
        }
        break :blk alloc.dupeSentinel(u8, path, 0) catch {
            temporarios.apagar(path);
            break :blk null;
        };
    } orelse return ctx.st.showToast(ctx.now_ms, true, "não consegui salvar a imagem editada", "couldn't save the edited image", .{});
    ctx.act(.{ .replace_upload = .{ .index = index, .path = salvo, .size = png.len, .width = @intCast(@min(corte.w, 65535)), .height = @intCast(@min(corte.h, 65535)) } });
    popup.close(ctx);
}

// --- O texto no arquivo -------------------------------------------------------------

const GlifoC = extern struct { w: c_int, h: c_int, pitch: c_int, bgra: c_int, buf: ?[*]const u8, x0: f32, y0: f32, avanco: f32, escala: f32 };
extern fn larper_glifo(font: *c.ImFont, probe: f32, cp: c_uint, px: f32, ascent: f32, out: *GlifoC) bool;
extern fn larper_glifo_ascent(font: *c.ImFont, px: f32) f32;
extern fn larper_glifo_fim() void;

/// As letras do FreeType para `desenho.escrever`, no tamanho do arquivo.
const FonteArquivo = struct {
    font: *c.ImFont,
    probe: f32,
    px: f32,
    ascent: f32,
    buf: std.ArrayList(u8) = .empty,
    escalada: ?[]u8 = null,

    fn deinit(f: *FonteArquivo) void {
        f.buf.deinit(alloc);
        if (f.escalada) |x| alloc.free(x);
    }

    fn glifo(ctx: *anyopaque, cp: u21) ?dw.Glifo {
        const f: *FonteArquivo = @ptrCast(@alignCast(ctx));
        var g: GlifoC = undefined;
        if (!larper_glifo(f.font, f.probe, cp, f.px, f.ascent, &g)) return null;
        const vazio: dw.Glifo = .{ .px = &.{}, .w = 0, .h = 0, .x0 = 0, .y0 = 0, .avanco = g.avanco };
        const src = g.buf orelse return vazio;
        if (g.w <= 0 or g.h <= 0) return vazio;
        const w: u32 = @intCast(g.w);
        const h: u32 = @intCast(g.h);
        f.buf.resize(alloc, @as(usize, w) * h * 4) catch return null;
        dw.glifoRgba(f.buf.items, src, w, h, @abs(g.pitch), g.bgra != 0);
        var px: []const u8 = f.buf.items;
        var gw = w;
        var gh = h;
        // Uma fonte só de imagens (o emoji) vem no tamanho dela.
        if (@abs(g.escala - 1) > 0.01) {
            gw = @max(1, @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(w)) * g.escala))));
            gh = @max(1, @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(h)) * g.escala))));
            if (f.escalada) |x| alloc.free(x);
            f.escalada = dw.escalar(alloc, f.buf.items, w, h, gw, gh) catch null;
            px = f.escalada orelse return null;
        }
        return .{ .px = px, .w = gw, .h = gh, .x0 = g.x0, .y0 = g.y0, .avanco = g.avanco, .colorida = g.bgra != 0 };
    }
};

/// As anotações no recorte `img`, no tamanho de verdade.
fn rasterizar(ctx: *d.Ctx, e: *Editor, img: dw.Imagem) !void {
    const ox: f32 = @floatFromInt(e.doc.corte.x);
    const oy: f32 = @floatFromInt(e.doc.corte.y);
    defer larper_glifo_fim();
    const font = ctx.ui.get(.bold);
    for (e.doc.objs.items) |*o| {
        if (o.tipo != .texto) {
            try o.rasterizar(alloc, img, ox, oy);
            continue;
        }
        var fa: FonteArquivo = .{ .font = font, .probe = tamLetraTela(o.tam * e.escala), .px = o.tam, .ascent = larper_glifo_ascent(font, o.tam) };
        defer fa.deinit();
        const t = bidi.visual(o.texto) orelse o.texto;
        try dw.escrever(alloc, img, t, o.a.x - ox, o.a.y - oy, o.cor, o.estilo, o.tam, .{ .ctx = &fa, .glifo = FonteArquivo.glifo, .linha = o.tam });
    }
}

/// O tamanho em que o ImGui desenha um texto de `sz` pontos na tela (ver `max_letra_tela`).
fn tamLetraTela(sz: f32) f32 {
    return std.math.clamp(@round(sz), 6, max_letra_tela);
}

/// A largura e a altura de `texto` em pixels da imagem, medidas como a tela mostra.
fn medirTexto(ctx: *const d.Ctx, texto: []const u8, tam: f32, s: f32) dw.P {
    if (texto.len == 0) return .{ .x = tam * 0.3, .y = tam };
    const sz = @max(tam * s, 1);
    const fs = tamLetraTela(sz);
    const t = bidi.visual(texto) orelse texto;
    const b: [*]const u8 = t.ptr;
    const m = c.ImFont_CalcTextSizeAEx(ctx.ui.get(.bold), fs, std.math.floatMax(f32), 0, b, b + t.len, null);
    const k = sz / fs / s;
    return .{ .x = m.x * k, .y = @max(m.y, fs) * k };
}

// --- O texto sendo escrito -----------------------------------------------------------

fn abrirTexto(ctx: *d.Ctx, e: *Editor, i: ?usize, pos: dw.P) void {
    fecharTexto(ctx, e, true);
    var x: Edicao = .{ .i = i, .pos = pos, .cor = e.cor, .nivel = e.nivel_texto, .estilo = e.estilo };
    if (i) |k| {
        const o = &e.doc.objs.items[k];
        const n = @min(o.texto.len, max_texto);
        @memcpy(x.buf[0..n], o.texto[0..n]);
        x.pos = o.a;
        x.cor = o.cor;
        x.nivel = o.nivel;
        x.estilo = o.estilo;
    }
    e.edicao = x;
    e.sel = i;
}

/// Fecha o texto sendo escrito: com `salvar`, ele entra (ou muda, ou sai, se ficou vazio).
fn fecharTexto(ctx: *d.Ctx, e: *Editor, salvar: bool) void {
    const x = e.edicao orelse return;
    e.edicao = null;
    e.fechou_texto = true;
    if (!salvar) return;
    const t = std.mem.trimEnd(u8, std.mem.sliceTo(&x.buf, 0), " \t\r\n");
    const tam = tamanho(e, x.nivel);
    if (x.i) |k| {
        if (k >= e.doc.objs.items.len) return;
        if (t.len == 0) return apagarEscolhido(ctx, e);
        const o = &e.doc.objs.items[k];
        if (std.mem.eql(u8, o.texto, t) and std.mem.eql(u8, &o.cor, &x.cor) and o.nivel == x.nivel and o.estilo == x.estilo) return;
    } else if (t.len == 0) return;
    const texto = alloc.dupe(u8, t) catch return semMemoria(ctx);
    const o: an.Objeto = .{ .tipo = .texto, .a = x.pos, .texto = texto, .tam = tam, .cor = x.cor, .nivel = x.nivel, .estilo = x.estilo, .caixa = medirTexto(ctx, t, tam, e.escala) };
    if (x.i) |k| {
        e.doc.trocar(alloc, k, o) catch return semMemoria(ctx);
        e.sel = k;
    } else {
        e.sel = e.doc.novo(alloc, o) catch return semMemoria(ctx);
    }
}

/// O campo do texto sendo escrito, no lugar dele, com a letra do tamanho que vai ficar.
fn campoTexto(ctx: *d.Ctx, e: *Editor, dl: *c.ImDrawList, v: d.Rect, s: f32) void {
    const x: *Edicao = if (e.edicao) |*y| y else return;
    const tam = tamanho(e, x.nivel);
    // Sem esticar: o campo do ImGui desenha as letras no tamanho dele.
    const fs = tamLetraTela(tam * s);
    const ks = fs / (tam * s);
    const p = d.v(v.x + x.pos.x * s, v.y + x.pos.y * s);
    const atual = std.mem.sliceTo(&x.buf, 0);
    // O fundo do texto (contorno ou sombra) por baixo do que o campo desenha.
    desenharTexto(dl, ctx.ui.get(.bold), atual, p, tam, s, x.cor, x.estilo, false, false);
    const m = medirTexto(ctx, if (atual.len == 0) "M" else atual, tam, s);
    const r: d.Rect = .{ .x = p.x, .y = p.y, .w = m.x * s * ks + fs, .h = m.y * s * ks + fs * 0.4 };
    qa.mark(r, "editor-texto", .{});
    d.border(dl, r.inset(-3, -3), ctx.col(.accent).alpha(0.8), 2, 1);
    c.ImGui_PushFontFloat(ctx.ui.get(.bold), fs);
    c.ImGui_PushStyleVarImVec2(c.ImGuiStyleVar_FramePadding, d.v(0, 0));
    c.ImGui_PushStyleColor(c.ImGuiCol_FrameBg, 0);
    c.ImGui_PushStyleColor(c.ImGuiCol_Text, rgba(x.cor, 1).u());
    c.ImGui_SetCursorScreenPos(p);
    if (x.focar > 0 and !x.ativo) {
        c.ImGui_SetKeyboardFocusHere();
        x.focar -= 1;
    }
    // Enter termina; Shift+Enter (ou Ctrl+Enter) quebra a linha, como na caixa de texto.
    const enter = c.ImGui_InputTextMultilineEx("##editor-texto", &x.buf, max_texto + 1, d.v(r.w, r.h), c.ImGuiInputTextFlags_EnterReturnsTrue | c.ImGuiInputTextFlags_CtrlEnterForNewLine | c.ImGuiInputTextFlags_NoHorizontalScroll, null, null);
    const ativo = c.ImGui_IsItemActive();
    c.ImGui_PopStyleColor();
    c.ImGui_PopStyleColor();
    c.ImGui_PopStyleVar();
    c.ImGui_PopFont();
    if (ativo) x.ativo = true;
    // Enter, um clique fora (o campo solta o teclado) ou o foco que nunca chegou.
    if (enter or (x.ativo and !ativo) or (x.focar == 0 and !x.ativo)) fecharTexto(ctx, e, true);
}

// --- Tela --------------------------------------------------------------------------

const alt_topo: f32 = 44;
const alt_opcoes: f32 = 40;
const lado: f32 = 30;
const vao: f32 = 14;

const Medidas = struct {
    painel: d.Rect,
    topo: d.Rect,
    opcoes: d.Rect,
    tela: d.Rect,
    base: d.Rect,
    titulo: d.Rect,
    ferr: d.Rect,
    giros: d.Rect,
    zoom: d.Rect,
    cores: d.Rect,
    niveis: d.Rect,
    extra: d.Rect,
    /// Janela estreita: o tamanho e a dica numa linha em cima dos botões.
    empilhada: bool,
};

const Contexto = enum { traco, forma, texto };

/// Para que a barra de opções está valendo: o texto sendo escrito, a anotação escolhida
/// ou a ferramenta.
fn contexto(e: *const Editor) Contexto {
    if (e.edicao != null) return .texto;
    if (e.sel) |i| if (i < e.doc.objs.items.len) return switch (e.doc.objs.items[i].tipo) {
        .texto => .texto,
        .retangulo, .elipse => .forma,
        else => .traco,
    };
    return switch (e.ferramenta) {
        .texto => .texto,
        .retangulo, .elipse => .forma,
        else => .traco,
    };
}

fn larguraFerr() f32 {
    return @as(f32, ferramentas.len) * lado + 2 * 8 + 6;
}

fn larguraPct(ctx: *const d.Ctx) f32 {
    return d.width(ctx.ui.get(.semibold), 12.5, "8888%") + 12;
}

/// Põe os grupos da esquerda para a direita, descendo uma linha quando não cabem.
fn fluxo(x0: f32, y0: f32, w: f32, alt: f32, larguras: []const f32, out: []d.Rect) f32 {
    var x = x0;
    var y = y0;
    for (larguras, out) |lw, *r| {
        if (lw <= 0) {
            r.* = .{ .x = x, .y = y, .w = 0, .h = alt };
            continue;
        }
        if (x > x0 and x + lw > x0 + w) {
            x = x0;
            y += alt;
        }
        r.* = .{ .x = x, .y = y, .w = lw, .h = alt };
        x += lw + vao;
    }
    return y + alt;
}

fn medidas(ctx: *const d.Ctx, e: ?*const Editor) Medidas {
    const mg: f32 = 16;
    const painel: d.Rect = .{ .x = ctx.win.x + mg, .y = ctx.win.y + mg, .w = @max(ctx.win.w - 2 * mg, 200), .h = @max(ctx.win.h - 2 * mg, 200) };
    const cx = painel.x + 16;
    const cw = painel.w - 32;
    var topo_r: [4]d.Rect = undefined;
    const tw = [4]f32{ d.width(ctx.ui.get(.bold), 17, i18n.tr("Editar imagem", "Edit image")) + 4, larguraFerr(), 4 * lado + 6, 3 * lado + larguraPct(ctx) + 6 };
    const topo_fim = fluxo(cx, painel.y + 6, cw, alt_topo, &tw, &topo_r);
    // O zoom vai para a direita da linha dele.
    topo_r[3].x = @max(topo_r[3].x, cx + cw - topo_r[3].w);
    const ctxo: Contexto = if (e) |x| contexto(x) else .traco;
    const hex: f32 = if (e) |x| (if (x.hex_aberto) 96 else 0) else 0;
    const ow = [3]f32{ @as(f32, paleta.len + 1) * 26 + 4 + hex, 4 * lado + 6, switch (ctxo) {
        .traco => 0,
        .forma => lado + 6,
        .texto => 2 * lado + 6,
    } };
    var op_r: [3]d.Rect = undefined;
    const op_fim = fluxo(cx, topo_fim, cw, alt_opcoes, &ow, &op_r);
    const topo: d.Rect = .{ .x = painel.x, .y = painel.y, .w = painel.w, .h = topo_fim - painel.y };
    const opcoes: d.Rect = .{ .x = painel.x, .y = topo_fim, .w = painel.w, .h = op_fim - topo_fim };
    // Os botões de baixo: desfazer, refazer, Recomeçar, Cancelar, Pronto.
    const botoes = 20 + d.width(ctx.ui.get(.semibold), 13.5, i18n.tr("Pronto", "Done")) + 36 + 10 + inbox.buttonWidth(ctx, i18n.tr("Cancelar", "Cancel")) + 22 + inbox.buttonWidth(ctx, i18n.tr("Recomeçar", "Reset")) + 12 + 2 * lado + 4;
    const empilhada = painel.w - botoes - 40 < 170;
    const bh: f32 = if (empilhada) 98 else 60;
    const base: d.Rect = .{ .x = painel.x, .y = painel.bottom() - bh, .w = painel.w, .h = bh };
    return .{
        .painel = painel,
        .topo = topo,
        .opcoes = opcoes,
        .base = base,
        .tela = .{ .x = cx, .y = op_fim + 2, .w = cw, .h = @max(base.y - op_fim - 2, 40) },
        .titulo = topo_r[0],
        .ferr = topo_r[1],
        .giros = topo_r[2],
        .zoom = topo_r[3],
        .cores = op_r[0],
        .niveis = op_r[1],
        .extra = op_r[2],
        .empilhada = empilhada,
    };
}

const Vista = struct { r: d.Rect, s: f32, ajuste: f32 };

/// Onde a imagem aparece dentro da `tela`: no zoom 1 cabe inteira (uma pequena cresce
/// até 3 vezes, para dar onde segurar), centrada.
fn vista(e: *const Editor, tela: d.Rect) Vista {
    const w, const h = e.dims();
    const ajuste = @max(@min(3, @min((tela.w - 16) / w, (tela.h - 16) / h)), 1e-4);
    const s = ajuste * e.zoom;
    const centro = e.centro orelse dw.P{ .x = w / 2, .y = h / 2 };
    const cx = tela.x + tela.w / 2;
    const cy = tela.y + tela.h / 2;
    return .{ .r = .{ .x = cx - centro.x * s, .y = cy - centro.y * s, .w = w * s, .h = h * s }, .s = s, .ajuste = ajuste };
}

fn centroAtual(e: *const Editor) dw.P {
    const w, const h = e.dims();
    return e.centro orelse .{ .x = w / 2, .y = h / 2 };
}

fn prenderCentro(e: *const Editor, p: dw.P) dw.P {
    const w, const h = e.dims();
    return .{ .x = std.math.clamp(p.x, 0, w), .y = std.math.clamp(p.y, 0, h) };
}

/// O zoom `z` com o ponto da imagem sob (`mx`, `my`) parado ali.
fn zoomEm(ctx: *const d.Ctx, e: *Editor, tela: d.Rect, mx: f32, my: f32, z: f32) void {
    const vv = vista(e, tela);
    const p: dw.P = .{ .x = (mx - vv.r.x) / vv.s, .y = (my - vv.r.y) / vv.s };
    e.zoom = std.math.clamp(z, 0.5, @max(1, 32 / vv.ajuste));
    const s2 = vv.ajuste * e.zoom;
    e.centro = prenderCentro(e, .{ .x = p.x - (mx - (tela.x + tela.w / 2)) / s2, .y = p.y - (my - (tela.y + tela.h / 2)) / s2 });
    e.vista_ms = ctx.now_ms;
}

fn ajustar(ctx: *const d.Ctx, e: *Editor) void {
    e.zoom = 1;
    e.centro = null;
    e.vista_ms = ctx.now_ms;
}

/// Tamanho real: um pixel da imagem num pixel da tela.
fn tamanhoReal(ctx: *const d.Ctx, e: *Editor, tela: d.Rect) void {
    const vv = vista(e, tela);
    const fb = ctx.io.*.DisplayFramebufferScale.x;
    zoomEm(ctx, e, tela, tela.x + tela.w / 2, tela.y + tela.h / 2, 1 / (fb * vv.ajuste));
}

fn naTela(r: ie.Ret, v: d.Rect, s: f32) d.Rect {
    return .{ .x = v.x + @as(f32, @floatFromInt(r.x)) * s, .y = v.y + @as(f32, @floatFromInt(r.y)) * s, .w = @as(f32, @floatFromInt(r.w)) * s, .h = @as(f32, @floatFromInt(r.h)) * s };
}

fn ponto(v: d.Rect, s: f32, p: dw.P) c.ImVec2 {
    return d.v(v.x + p.x * s, v.y + p.y * s);
}

/// O ponto do mouse em pixels da imagem (preso dentro dela, também com o mouse fora da
/// janela).
fn pontoImagem(e: *const Editor, ctx: *const d.Ctx, v: d.Rect, s: f32) [2]i64 {
    const w, const h = e.doc.dims();
    return .{ ie.pixelDaTela(ctx.mouse.x, v.x, s, w), ie.pixelDaTela(ctx.mouse.y, v.y, s, h) };
}

/// O ponto do mouse em pixels da imagem, sem prender.
fn pontoF(ctx: *const d.Ctx, v: d.Rect, s: f32) dw.P {
    return .{ .x = (ctx.mouse.x - v.x) / s, .y = (ctx.mouse.y - v.y) / s };
}

fn retDe(x0: i64, y0: i64, x1: i64, y1: i64) ie.Ret {
    return .{ .x = @intCast(@min(x0, x1)), .y = @intCast(@min(y0, y1)), .w = @intCast(@abs(x1 - x0)), .h = @intCast(@abs(y1 - y0)) };
}

/// Os oito pontos de segurar do corte, na tela.
fn alcas(r: d.Rect) [8][2]f32 {
    const cx = r.x + r.w / 2;
    const cy = r.y + r.h / 2;
    return .{ .{ r.x, r.y }, .{ cx, r.y }, .{ r.right(), r.y }, .{ r.right(), cy }, .{ r.right(), r.bottom() }, .{ cx, r.bottom() }, .{ r.x, r.bottom() }, .{ r.x, cy } };
}

fn alcaSob(ctx: *const d.Ctx, r: d.Rect) ?u8 {
    for (alcas(r), 0..) |p, i| {
        if (@abs(ctx.mouse.x - p[0]) <= 9 and @abs(ctx.mouse.y - p[1]) <= 9) return @intCast(i);
    }
    return if (r.contains(ctx.mouse.x, ctx.mouse.y)) 8 else null;
}

fn cursorDe(alca: u8) c_int {
    return switch (alca) {
        0, 4 => c.ImGuiMouseCursor_ResizeNWSE,
        2, 6 => c.ImGuiMouseCursor_ResizeNESW,
        1, 5 => c.ImGuiMouseCursor_ResizeNS,
        3, 7 => c.ImGuiMouseCursor_ResizeEW,
        else => c.ImGuiMouseCursor_ResizeAll,
    };
}

/// O corte enquanto uma alça é arrastada até (`mx`, `my`).
fn moverAlca(e: *const Editor, a: Arrasto, mx: i64, my: i64) ie.Ret {
    const w, const h = e.doc.dims();
    const r = a.antes;
    if (a.alca == 8) {
        const nx = std.math.clamp(@as(i64, r.x) + mx - a.x0, 0, @as(i64, w) - r.w);
        const ny = std.math.clamp(@as(i64, r.y) + my - a.y0, 0, @as(i64, h) - r.h);
        return .{ .x = @intCast(nx), .y = @intCast(ny), .w = r.w, .h = r.h };
    }
    var l: i64 = r.x;
    var t: i64 = r.y;
    var rr: i64 = r.right();
    var b: i64 = r.bottom();
    switch (a.alca) {
        0 => {
            l = mx;
            t = my;
        },
        1 => t = my,
        2 => {
            rr = mx;
            t = my;
        },
        3 => rr = mx,
        4 => {
            rr = mx;
            b = my;
        },
        5 => b = my,
        6 => {
            l = mx;
            b = my;
        },
        else => l = mx,
    }
    return retDe(l, t, rr, b);
}

// --- Botões e ícones ------------------------------------------------------------------

fn arco(dl: *c.ImDrawList, cx: f32, cy: f32, r: f32, a0: f32, a1: f32, col: u32, th: f32) void {
    c.ImDrawList_PathClear(dl);
    c.ImDrawList_PathArcTo(dl, d.v(cx, cy), r, a0, a1, 0);
    c.ImDrawList_PathStroke(dl, col, th, 0);
}

fn linhas(dl: *c.ImDrawList, pts: []const c.ImVec2, col: u32, th: f32, fechado: bool) void {
    c.ImDrawList_AddPolyline(dl, pts.ptr, @intCast(pts.len), col, th, if (fechado) c.ImDrawFlags_Closed else 0);
}

/// Os ícones da barra, num quadrado de uns 16 pontos em volta de (`cx`, `cy`).
fn icone(dl: *c.ImDrawList, i: Icone, cx: f32, cy: f32, col: d.Rgba) void {
    const u = col.u();
    const th: f32 = 1.6;
    const pi: f32 = std.math.pi;
    switch (i) {
        .selecionar => linhas(dl, &.{ d.v(cx - 4, cy - 7), d.v(cx - 4, cy + 5), d.v(cx - 1, cy + 2.5), d.v(cx + 1.5, cy + 7), d.v(cx + 3.5, cy + 6), d.v(cx + 1, cy + 1.5), d.v(cx + 5, cy + 1.5) }, u, th, true),
        .cortar => {
            linhas(dl, &.{ d.v(cx - 7, cy - 4), d.v(cx + 4, cy - 4), d.v(cx + 4, cy + 7) }, u, th, false);
            linhas(dl, &.{ d.v(cx - 4, cy - 7), d.v(cx - 4, cy + 4), d.v(cx + 7, cy + 4) }, u, th, false);
        },
        .caneta => icons.pencil(dl, cx, cy, 0.7, u),
        .marca_texto => {
            d.rect(dl, .{ .x = cx - 8, .y = cy + 4.5, .w = 16, .h = 3.5 }, col.alpha(0.45), 1);
            linhas(dl, &.{ d.v(cx + 1, cy - 8), d.v(cx + 6, cy - 3), d.v(cx - 1, cy + 3), d.v(cx - 6, cy - 2) }, u, th, true);
            d.line(dl, cx - 6, cy - 2, cx - 6.5, cy + 2.5, col, th);
        },
        .seta => {
            d.line(dl, cx - 6, cy + 6, cx + 2.5, cy - 2.5, col, 1.8);
            c.ImDrawList_AddTriangleFilled(dl, d.v(cx + 7, cy - 7), d.v(cx - 0.5, cy - 5), d.v(cx + 5, cy + 0.5), u);
        },
        .retangulo => c.ImDrawList_AddRectEx(dl, d.v(cx - 7, cy - 5), d.v(cx + 7, cy + 5), u, 0, th, 0),
        .elipse => c.ImDrawList_AddEllipseEx(dl, d.v(cx, cy), d.v(7.5, 5.5), u, 0, 0, th, 0),
        .texto => {
            d.line(dl, cx - 6, cy - 6, cx + 6, cy - 6, col, 2.2);
            d.line(dl, cx, cy - 6, cx, cy + 7, col, 2.2);
        },
        .blocos => for (0..3) |y| for (0..3) |x| {
            const k: f32 = if ((x + y) % 2 == 0) 1 else 0.45;
            d.rect(dl, .{ .x = cx - 7 + @as(f32, @floatFromInt(x)) * 5, .y = cy - 7 + @as(f32, @floatFromInt(y)) * 5, .w = 4, .h = 4 }, col.alpha(k), 0);
        },
        .desfoque => {
            d.circle(dl, cx, cy, 7.5, col.alpha(0.22));
            d.circle(dl, cx, cy, 5, col.alpha(0.45));
            d.circle(dl, cx, cy, 2.5, col);
        },
        .tarja => d.rect(dl, .{ .x = cx - 8, .y = cy - 3.5, .w = 16, .h = 7 }, col, 1),
        .girar_esq => {
            arco(dl, cx, cy + 1, 6, -pi / 2, pi, u, th);
            c.ImDrawList_AddTriangleFilled(dl, d.v(cx - 4, cy - 5), d.v(cx + 0.5, cy - 8.5), d.v(cx + 0.5, cy - 1.5), u);
        },
        .girar_dir => {
            arco(dl, cx, cy + 1, 6, 0, 1.5 * pi, u, th);
            c.ImDrawList_AddTriangleFilled(dl, d.v(cx + 4, cy - 5), d.v(cx - 0.5, cy - 8.5), d.v(cx - 0.5, cy - 1.5), u);
        },
        .espelhar_h => {
            var y = cy - 8;
            while (y < cy + 8) : (y += 3) d.line(dl, cx, y, cx, y + 1.5, col, 1);
            c.ImDrawList_AddTriangleFilled(dl, d.v(cx - 2, cy - 6), d.v(cx - 2, cy + 6), d.v(cx - 8, cy + 6), u);
            linhas(dl, &.{ d.v(cx + 2, cy - 6), d.v(cx + 2, cy + 6), d.v(cx + 8, cy + 6) }, u, 1.3, true);
        },
        .espelhar_v => {
            var x = cx - 8;
            while (x < cx + 8) : (x += 3) d.line(dl, x, cy, x + 1.5, cy, col, 1);
            c.ImDrawList_AddTriangleFilled(dl, d.v(cx - 6, cy - 2), d.v(cx + 6, cy - 2), d.v(cx + 6, cy - 8), u);
            linhas(dl, &.{ d.v(cx - 6, cy + 2), d.v(cx + 6, cy + 2), d.v(cx + 6, cy + 8) }, u, 1.3, true);
        },
        .menos => d.line(dl, cx - 5.5, cy, cx + 5.5, cy, col, 2),
        .mais => icons.plus(dl, cx, cy, 5.5, u),
        .ajustar => {
            linhas(dl, &.{ d.v(cx - 7, cy - 3), d.v(cx - 7, cy - 6), d.v(cx - 4, cy - 6) }, u, th, false);
            linhas(dl, &.{ d.v(cx + 4, cy - 6), d.v(cx + 7, cy - 6), d.v(cx + 7, cy - 3) }, u, th, false);
            linhas(dl, &.{ d.v(cx + 7, cy + 3), d.v(cx + 7, cy + 6), d.v(cx + 4, cy + 6) }, u, th, false);
            linhas(dl, &.{ d.v(cx - 4, cy + 6), d.v(cx - 7, cy + 6), d.v(cx - 7, cy + 3) }, u, th, false);
            d.rect(dl, .{ .x = cx - 3, .y = cy - 2, .w = 6, .h = 4 }, col.alpha(0.6), 1);
        },
        .desfazer => {
            arco(dl, cx + 1, cy + 1, 5.5, -pi / 2, pi / 2, u, th);
            d.line(dl, cx + 1, cy + 6.5, cx - 4, cy + 6.5, col, th);
            c.ImDrawList_AddTriangleFilled(dl, d.v(cx - 5, cy - 4.5), d.v(cx + 1, cy - 8.5), d.v(cx + 1, cy - 0.5), u);
        },
        .refazer => {
            arco(dl, cx - 1, cy + 1, 5.5, pi / 2, 1.5 * pi, u, th);
            d.line(dl, cx - 1, cy + 6.5, cx + 4, cy + 6.5, col, th);
            c.ImDrawList_AddTriangleFilled(dl, d.v(cx + 5, cy - 4.5), d.v(cx - 1, cy - 8.5), d.v(cx - 1, cy - 0.5), u);
        },
        .cheio => {
            d.rect(dl, .{ .x = cx - 7, .y = cy - 5, .w = 14, .h = 10 }, col.alpha(0.45), 0);
            c.ImDrawList_AddRectEx(dl, d.v(cx - 7, cy - 5), d.v(cx + 7, cy + 5), u, 0, th, 0);
        },
        .apagar => {
            d.line(dl, cx - 4, cy - 4, cx + 4, cy + 4, col, 1.8);
            d.line(dl, cx - 4, cy + 4, cx + 4, cy - 4, col, 1.8);
        },
    }
}

/// Um botão quadrado com ícone, aceso quando `on`; apagado (sem clique) sem `ativo`.
fn botaoIcone(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, r: d.Rect, i: Icone, on: bool, ativo: bool, dica: []const u8) bool {
    const hb = d.hit(ctx, id, r);
    const radius = @max(ctx.th.radius, 2);
    if (on) {
        d.rect(dl, r, ctx.col(.accent), radius);
    } else if (hb.hovered and ativo) d.rect(dl, r, ctx.col(.hover), radius);
    const col = if (on) ctx.col(.accent_text) else ctx.col(.text).alpha(if (ativo) 1 else 0.35);
    icone(dl, i, @round(r.x + r.w / 2), @round(r.y + r.h / 2), col);
    d.tip(ctx, r, dica, hb.hovered);
    return ativo and hb.clicked;
}

/// O fundo de um grupo de botões, no estilo do tema.
fn fundoGrupo(ctx: *d.Ctx, dl: *c.ImDrawList, g: d.Rect) void {
    const r: d.Rect = .{ .x = g.x, .y = g.y + (g.h - lado - 6) / 2, .w = g.w, .h = lado + 6 };
    d.rect(dl, r, ctx.col(.rail).mix(ctx.col(.surface), 0.35), @max(ctx.th.radius, 2) + 2);
}

fn dicaTecla(buf: []u8, nome: []const u8, tecla: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "{s} ({s})", .{ nome, tecla }) catch nome;
}

fn iconeDe(f: Ferramenta) Icone {
    return switch (f) {
        .selecionar => .selecionar,
        .cortar => .cortar,
        .caneta => .caneta,
        .marca_texto => .marca_texto,
        .seta => .seta,
        .retangulo => .retangulo,
        .elipse => .elipse,
        .texto => .texto,
        .blocos => .blocos,
        .desfoque => .desfoque,
        .tarja => .tarja,
    };
}

/// O título, as ferramentas, girar e espelhar, e o zoom.
fn barraTopo(ctx: *d.Ctx, e: *Editor, dl: *c.ImDrawList, m: Medidas) void {
    const fam = ctx.ui;
    const titulo = i18n.tr("Editar imagem", "Edit image");
    d.text(dl, fam.get(.bold), 17, m.titulo.x, d.centerY(m.titulo, 17), ctx.col(.text), titulo);
    var tb: [128]u8 = undefined;
    // As ferramentas, em três grupos.
    {
        const g = m.ferr;
        fundoGrupo(ctx, dl, g);
        var x = g.x + 3;
        var grupo: u2 = 0;
        for (ferramentas, 0..) |t, i| {
            if (t.grupo != grupo) {
                grupo = t.grupo;
                d.line(dl, x + 3.5, g.y + g.h / 2 - 8, x + 3.5, g.y + g.h / 2 + 8, ctx.col(.border), 1);
                x += 8;
            }
            const r: d.Rect = .{ .x = x, .y = g.y + (g.h - lado) / 2, .w = lado, .h = lado };
            x += lado;
            qa.mark(r, "editor:{s}", .{t.pt});
            const letra = [1]u8{t.letra};
            if (botaoIcone(ctx, dl, 0x7600 + i, r, iconeDe(t.f), e.ferramenta == t.f, true, dicaTecla(&tb, i18n.tr(t.pt, t.en), &letra))) escolher(ctx, e, t.f);
        }
    }
    // Girar e espelhar.
    {
        const g = m.giros;
        fundoGrupo(ctx, dl, g);
        const giros = [_]struct { g: ie.Giro, i: Icone, pt: []const u8, en: []const u8 }{
            .{ .g = .esquerda, .i = .girar_esq, .pt = "Girar à esquerda", .en = "Rotate left" },
            .{ .g = .direita, .i = .girar_dir, .pt = "Girar à direita", .en = "Rotate right" },
            .{ .g = .horizontal, .i = .espelhar_h, .pt = "Espelhar na horizontal", .en = "Flip horizontally" },
            .{ .g = .vertical, .i = .espelhar_v, .pt = "Espelhar na vertical", .en = "Flip vertically" },
        };
        for (giros, 0..) |t, i| {
            const r: d.Rect = .{ .x = g.x + 3 + @as(f32, @floatFromInt(i)) * lado, .y = g.y + (g.h - lado) / 2, .w = lado, .h = lado };
            qa.mark(r, "editor:{s}", .{t.pt});
            if (botaoIcone(ctx, dl, 0x7620 + i, r, t.i, false, true, i18n.tr(t.pt, t.en))) girar(ctx, e, t.g);
        }
    }
    // O zoom: menos, a porcentagem (clicar: tamanho real), mais, ajustar.
    {
        const g = m.zoom;
        fundoGrupo(ctx, dl, g);
        const y = g.y + (g.h - lado) / 2;
        const tela = m.tela;
        const meio_x = tela.x + tela.w / 2;
        const meio_y = tela.y + tela.h / 2;
        const r_menos: d.Rect = .{ .x = g.x + 3, .y = y, .w = lado, .h = lado };
        if (botaoIcone(ctx, dl, 0x7630, r_menos, .menos, false, true, i18n.tr("Diminuir o zoom", "Zoom out"))) zoomEm(ctx, e, tela, meio_x, meio_y, e.zoom / 1.25);
        const r_pct: d.Rect = .{ .x = r_menos.right(), .y = y, .w = larguraPct(ctx), .h = lado };
        const hb = d.hit(ctx, 0x7631, r_pct);
        qa.mark(r_pct, "editor:Tamanho real", .{});
        if (hb.hovered) d.rect(dl, r_pct, ctx.col(.hover), @max(ctx.th.radius, 2));
        var pb: [16]u8 = undefined;
        const s = vista(e, tela).s;
        const pct = std.fmt.bufPrint(&pb, "{d}%", .{@as(u32, @intFromFloat(@round(@min(s * ctx.io.*.DisplayFramebufferScale.x * 100, 99999))))}) catch "";
        const f = fam.get(.semibold);
        d.text(dl, f, 12.5, r_pct.x + (r_pct.w - d.width(f, 12.5, pct)) / 2, d.centerY(r_pct, 12.5), ctx.col(.text), pct);
        d.tip(ctx, r_pct, dicaTecla(&tb, i18n.tr("Tamanho real", "Actual size"), "Ctrl+1"), hb.hovered);
        if (hb.clicked) tamanhoReal(ctx, e, tela);
        const r_mais: d.Rect = .{ .x = r_pct.right(), .y = y, .w = lado, .h = lado };
        if (botaoIcone(ctx, dl, 0x7632, r_mais, .mais, false, true, i18n.tr("Aumentar o zoom", "Zoom in"))) zoomEm(ctx, e, tela, meio_x, meio_y, e.zoom * 1.25);
        const r_aj: d.Rect = .{ .x = r_mais.right(), .y = y, .w = lado, .h = lado };
        qa.mark(r_aj, "editor:Ajustar", .{});
        if (botaoIcone(ctx, dl, 0x7633, r_aj, .ajustar, false, true, i18n.tr("Ajustar à tela (Ctrl+0). A roda do mouse dá zoom; o botão do meio, ou Espaço e arrastar, move a vista.", "Fit to screen (Ctrl+0). The mouse wheel zooms; the middle button, or Space and drag, moves the view."))) ajustar(ctx, e);
    }
}

/// A cor, a espessura (ou o tamanho do texto), o preenchimento e o fundo do texto.
fn barraOpcoes(ctx: *d.Ctx, e: *Editor, dl: *c.ImDrawList, m: Medidas) void {
    const ctxo = contexto(e);
    // O que a barra mostra: o texto sendo escrito, a anotação escolhida ou o que vale
    // para a próxima.
    var cor = e.cor;
    var nivel = if (ctxo == .texto) e.nivel_texto else e.nivel;
    var cheio = e.cheio;
    var estilo = e.estilo;
    if (e.edicao) |x| {
        cor = x.cor;
        nivel = x.nivel;
        estilo = x.estilo;
    } else if (e.sel) |i| if (i < e.doc.objs.items.len) {
        const o = &e.doc.objs.items[i];
        cor = o.cor;
        nivel = o.nivel;
        cheio = o.cheio;
        estilo = o.estilo;
    };
    // As cores.
    {
        const g = m.cores;
        const cy = g.y + g.h / 2;
        var x = g.x + 2;
        for (paleta, 0..) |p, i| {
            const r: d.Rect = .{ .x = x, .y = cy - 12, .w = 24, .h = 24 };
            x += 26;
            const val = corDe(p.cor);
            const hb = d.hit(ctx, 0x7640 + i, r);
            qa.mark(r, "editor-cor:{d}", .{i});
            d.circle(dl, r.x + 12, cy, 8.5, rgba(val, 1));
            c.ImDrawList_AddCircleEx(dl, d.v(r.x + 12, cy), 8.5, ctx.col(.border).u(), 0, 1, 0);
            const on = std.mem.eql(u8, &val, &cor);
            if (on or hb.hovered) c.ImDrawList_AddCircleEx(dl, d.v(r.x + 12, cy), 11.5, (if (on) ctx.col(.text) else ctx.col(.muted)).u(), 0, 1.6, 0);
            d.tip(ctx, r, i18n.tr(p.pt, p.en), hb.hovered);
            if (hb.clicked) usarCor(ctx, e, val);
        }
        // A cor escolhida pelo código.
        const r: d.Rect = .{ .x = x, .y = cy - 12, .w = 24, .h = 24 };
        x += 26;
        const hb = d.hit(ctx, 0x7650, r);
        qa.mark(r, "editor-cor-propria", .{});
        if (e.cor_propria) |cp| {
            d.circle(dl, r.x + 12, cy, 8.5, rgba(cp, 1));
            c.ImDrawList_AddCircleEx(dl, d.v(r.x + 12, cy), 8.5, ctx.col(.border).u(), 0, 1, 0);
        } else {
            c.ImDrawList_AddCircleEx(dl, d.v(r.x + 12, cy), 8.5, ctx.col(.muted).u(), 0, 1.4, 0);
            icons.plus(dl, r.x + 12, cy, 4, ctx.col(.muted).u());
        }
        const on = if (e.cor_propria) |cp| std.mem.eql(u8, &cp, &cor) else false;
        if (on or hb.hovered or e.hex_aberto) c.ImDrawList_AddCircleEx(dl, d.v(r.x + 12, cy), 11.5, (if (on) ctx.col(.text) else ctx.col(.muted)).u(), 0, 1.6, 0);
        d.tip(ctx, r, i18n.tr("Outra cor (código RRGGBB)", "Other color (RRGGBB code)"), hb.hovered);
        if (hb.clicked) {
            e.hex_aberto = !e.hex_aberto;
            e.hex_focar = if (e.hex_aberto) 6 else 0;
            if (e.cor_propria) |cp| usarCor(ctx, e, cp);
            if (e.hex_aberto and e.hex[0] == 0) _ = std.fmt.bufPrint(&e.hex, "{X:0>2}{X:0>2}{X:0>2}", .{ cor[0], cor[1], cor[2] }) catch {};
        }
        if (e.hex_aberto) {
            const hr: d.Rect = .{ .x = x + 4, .y = cy - 11, .w = 86, .h = 22 };
            d.rect(dl, hr, ctx.col(.rail).mix(ctx.col(.surface), 0.35), @max(ctx.th.radius, 2));
            d.text(dl, ctx.ui.get(.medium), 13, hr.x + 6, d.centerY(hr, 13), ctx.col(.faint), "#");
            c.ImGui_PushFontFloat(ctx.ui.get(.regular), 13);
            c.ImGui_SetCursorScreenPos(d.v(hr.x + 16, hr.y + 3));
            c.ImGui_SetNextItemWidth(hr.w - 20);
            c.ImGui_PushStyleColor(c.ImGuiCol_FrameBg, 0);
            // Recém-aberto: o teclado vai para o campo, com o código todo escolhido.
            if (e.hex_focar > 0) {
                c.ImGui_SetKeyboardFocusHere();
                e.hex_focar -= 1;
            }
            if (c.ImGui_InputTextWithHint("##editor-hex", "RRGGBB", &e.hex, 7, c.ImGuiInputTextFlags_CharsHexadecimal | c.ImGuiInputTextFlags_CharsUppercase | c.ImGuiInputTextFlags_AutoSelectAll)) {
                if (pastas.parseHex(std.mem.sliceTo(&e.hex, 0))) |val| {
                    e.cor_propria = corDe(val);
                    usarCor(ctx, e, e.cor_propria.?);
                }
            }
            if (c.ImGui_IsItemActive()) e.hex_focar = 0;
            if (c.ImGui_IsItemDeactivated() and (c.ImGui_IsKeyPressed(c.ImGuiKey_Enter) or c.ImGui_IsKeyPressed(c.ImGuiKey_KeypadEnter))) e.hex_aberto = false;
            c.ImGui_PopStyleColor();
            c.ImGui_PopFont();
            qa.mark(hr, "editor-hex", .{});
        }
    }
    // Espessura ou tamanho do texto.
    {
        const g = m.niveis;
        fundoGrupo(ctx, dl, g);
        for (0..4) |i| {
            const r: d.Rect = .{ .x = g.x + 3 + @as(f32, @floatFromInt(i)) * lado, .y = g.y + (g.h - lado) / 2, .w = lado, .h = lado };
            const n: u2 = @intCast(i);
            const on = nivel == n;
            const hb = d.hit(ctx, 0x7660 + i, r);
            qa.mark(r, "editor-nivel:{d}", .{i});
            const radius = @max(ctx.th.radius, 2);
            if (on) d.rect(dl, r, ctx.col(.accent), radius) else if (hb.hovered) d.rect(dl, r, ctx.col(.hover), radius);
            const col = if (on) ctx.col(.accent_text) else ctx.col(.text);
            const cx = r.x + r.w / 2;
            const cy = r.y + r.h / 2;
            if (ctxo == .texto) {
                const fs: f32 = 9 + @as(f32, @floatFromInt(i)) * 3;
                const f = ctx.ui.get(.bold);
                d.text(dl, f, fs, cx - d.width(f, fs, "A") / 2, cy - d.fontPx(fs) / 2 - 1, col, "A");
                d.tip(ctx, r, i18n.tr(nomes_tamanho[i].pt, nomes_tamanho[i].en), hb.hovered);
            } else {
                const t = [4]f32{ 1.5, 3, 5, 7.5 };
                d.line(dl, cx - 7, cy, cx + 7, cy, col, t[i]);
                d.tip(ctx, r, i18n.tr(nomes_espessura[i].pt, nomes_espessura[i].en), hb.hovered);
            }
            if (hb.clicked) {
                if (ctxo == .texto) {
                    e.nivel_texto = n;
                    if (e.edicao) |*x| x.nivel = n;
                } else e.nivel = n;
                aplicarEstilo(ctx, e, .nivel);
            }
        }
    }
    // O preenchimento das formas, ou o fundo do texto.
    const g = m.extra;
    if (g.w <= 0) return;
    fundoGrupo(ctx, dl, g);
    const y = g.y + (g.h - lado) / 2;
    if (ctxo == .forma) {
        const r: d.Rect = .{ .x = g.x + 3, .y = y, .w = lado, .h = lado };
        qa.mark(r, "editor-cheio", .{});
        if (botaoIcone(ctx, dl, 0x7670, r, .cheio, cheio, true, i18n.tr("Preencher a forma", "Fill the shape"))) {
            e.cheio = !cheio;
            aplicarEstilo(ctx, e, .cheio);
        }
        return;
    }
    const estilos = [_]struct { s: dw.EstiloTexto, pt: []const u8, en: []const u8 }{
        .{ .s = .contorno, .pt = "Texto com contorno", .en = "Outlined text" },
        .{ .s = .sombra, .pt = "Texto com sombra", .en = "Text with a shadow" },
    };
    for (estilos, 0..) |t, i| {
        const r: d.Rect = .{ .x = g.x + 3 + @as(f32, @floatFromInt(i)) * lado, .y = y, .w = lado, .h = lado };
        const on = estilo == t.s;
        const hb = d.hit(ctx, 0x7671 + i, r);
        qa.mark(r, "editor-estilo:{d}", .{i});
        const radius = @max(ctx.th.radius, 2);
        if (on) d.rect(dl, r, ctx.col(.accent), radius) else if (hb.hovered) d.rect(dl, r, ctx.col(.hover), radius);
        const col = if (on) ctx.col(.accent_text) else ctx.col(.text);
        const fundo = if (on) ctx.col(.accent) else ctx.col(.rail);
        const f = ctx.ui.get(.bold);
        const fs: f32 = 16;
        const tx = r.x + (r.w - d.width(f, fs, "A")) / 2;
        const ty = r.y + (r.h - d.fontPx(fs)) / 2;
        if (t.s == .contorno) {
            for ([_][2]f32{ .{ -1, 0 }, .{ 1, 0 }, .{ 0, -1 }, .{ 0, 1 } }) |o| d.text(dl, f, fs, tx + o[0], ty + o[1], col, "A");
            d.text(dl, f, fs, tx, ty, fundo, "A");
        } else {
            d.text(dl, f, fs, tx + 1.5, ty + 1.5, col.alpha(0.45), "A");
            d.text(dl, f, fs, tx, ty, col, "A");
        }
        d.tip(ctx, r, i18n.tr(t.pt, t.en), hb.hovered);
        if (hb.clicked) {
            e.estilo = t.s;
            if (e.edicao) |*x| x.estilo = t.s;
            aplicarEstilo(ctx, e, .estilo);
        }
    }
}

/// Um retângulo com o tamanho em pixels ("640 × 360") em cima de `r`.
fn etiqueta(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, w: u32, h: u32, limite: d.Rect) void {
    var b: [40]u8 = undefined;
    const t = std.fmt.bufPrint(&b, "{d} × {d}", .{ w, h }) catch return;
    const f = ctx.ui.get(.semibold);
    const tw = d.width(f, 12, t) + 14;
    var x = r.x;
    var y = r.y - 24;
    // Sem espaço em cima: dentro, no canto.
    if (y < limite.y + 2) y = r.y + 4;
    x = std.math.clamp(x, limite.x + 2, @max(limite.x + 2, limite.right() - tw - 2));
    const er: d.Rect = .{ .x = x, .y = y, .w = tw, .h = 20 };
    d.rect(dl, er, d.Rgba.black.alpha(0.72), 10);
    d.text(dl, f, 12, er.x + 7, d.centerY(er, 12), d.Rgba.white, t);
}

/// Um texto anotado na tela em `p`, com a letra de `tam` pixels da imagem e o fundo
/// (contorno ou sombra); `letras` falso desenha só o fundo (o campo do texto sendo
/// escrito desenha as letras). `esticar`: acima de `max_letra_tela`, crescer os vértices.
fn desenharTexto(dl: *c.ImDrawList, font: *c.ImFont, texto: []const u8, p: c.ImVec2, tam: f32, s: f32, cor: dw.Cor, estilo: dw.EstiloTexto, letras: bool, esticar: bool) void {
    if (texto.len == 0) return;
    const t = bidi.visual(texto) orelse texto;
    const sz = @max(tam * s, 1);
    const fs = tamLetraTela(sz);
    const k = sz / fs;
    const b: [*]const u8 = t.ptr;
    const inicio = dl.*.VtxBuffer.Size;
    const fundo = dw.corFundo(cor);
    // Os desvios no tamanho em que as letras saem do ImGui.
    switch (estilo) {
        .contorno => {
            const r = dw.raioContorno(tam) * s / k;
            const n: usize = if (r <= 1.5) 8 else 16;
            for (0..n) |i| {
                const a = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n)) * 2 * std.math.pi;
                c.ImDrawList_AddTextImFontPtrEx(dl, font, fs, d.v(p.x + @cos(a) * r, p.y + @sin(a) * r), rgba(fundo, 1).u(), b, b + t.len, 0, null);
            }
        },
        .sombra => {
            const dv = dw.desvioSombra(tam) * s / k;
            c.ImDrawList_AddTextImFontPtrEx(dl, font, fs, d.v(p.x + dv * 1.6, p.y + dv * 1.6), rgba(fundo, 0.3).u(), b, b + t.len, 0, null);
            c.ImDrawList_AddTextImFontPtrEx(dl, font, fs, d.v(p.x + dv, p.y + dv), rgba(fundo, 0.6).u(), b, b + t.len, 0, null);
        },
    }
    if (letras) c.ImDrawList_AddTextImFontPtrEx(dl, font, fs, p, rgba(cor, 1).u(), b, b + t.len, 0, null);
    if (esticar and k > 1.001) d.transformVertsXY(dl, inicio, p, k, 0, 0, 1);
}

/// Uma anotação na tela, por cima da prévia.
fn desenharObjeto(ctx: *d.Ctx, e: *Editor, dl: *c.ImDrawList, o: *const an.Objeto, v: d.Rect, s: f32) void {
    switch (o.tipo) {
        .caneta, .marca_texto => {
            const marca = o.tipo == .marca_texto;
            const col = rgba(o.cor, if (marca) alfa(an.alfa_marca) else 1);
            const esp = @max(o.esp * s, 1);
            if (o.pts.len == 0) return;
            if (o.pts.len == 1) {
                const q = ponto(v, s, o.pts[0]);
                return d.circle(dl, q.x, q.y, esp / 2, col);
            }
            e.pontos.clearRetainingCapacity();
            for (o.pts) |p| e.pontos.append(alloc, ponto(v, s, p)) catch return;
            linhas(dl, e.pontos.items, col.u(), esp, false);
            // As pontas redondas (no marca-texto translúcido, a cor passaria duas vezes).
            if (!marca) for ([_]dw.P{ o.pts[0], o.pts[o.pts.len - 1] }) |p| {
                const q = ponto(v, s, p);
                d.circle(dl, q.x, q.y, esp / 2, col);
            };
        },
        .seta => {
            const sp = dw.pontaSeta(o.a, o.b, o.esp);
            const a = ponto(v, s, o.a);
            const bs = ponto(v, s, sp.base);
            const col = rgba(o.cor, 1);
            d.line(dl, a.x, a.y, bs.x, bs.y, col, @max(o.esp * s, 1));
            c.ImDrawList_AddTriangleFilled(dl, ponto(v, s, sp.tri[0]), ponto(v, s, sp.tri[1]), ponto(v, s, sp.tri[2]), col.u());
        },
        .retangulo => {
            const p0 = ponto(v, s, .{ .x = @min(o.a.x, o.b.x), .y = @min(o.a.y, o.b.y) });
            const p1 = ponto(v, s, .{ .x = @max(o.a.x, o.b.x), .y = @max(o.a.y, o.b.y) });
            if (o.cheio) c.ImDrawList_AddRectFilledEx(dl, p0, p1, rgba(o.cor, alfa(an.alfa_cheio)).u(), 0, 0);
            c.ImDrawList_AddRectEx(dl, p0, p1, rgba(o.cor, 1).u(), 0, @max(o.esp * s, 1), 0);
        },
        .elipse => {
            const ce = ponto(v, s, o.a.mais(o.b).vezes(0.5));
            const r = d.v(@abs(o.b.x - o.a.x) / 2 * s, @abs(o.b.y - o.a.y) / 2 * s);
            if (o.cheio) c.ImDrawList_AddEllipseFilledEx(dl, ce, r, rgba(o.cor, alfa(an.alfa_cheio)).u(), 0, 0);
            c.ImDrawList_AddEllipseEx(dl, ce, r, rgba(o.cor, 1).u(), 0, 0, @max(o.esp * s, 1), 0);
        },
        .texto => desenharTexto(dl, ctx.ui.get(.bold), o.texto, ponto(v, s, o.a), o.tam, s, o.cor, o.estilo, true, true),
    }
}

var apagar_dica: [64]u8 = undefined;

pub fn draw(ctx: *d.Ctx, index: u8) void {
    const e: *Editor = if (ed) |*x| x else return popup.close(ctx);
    // O arquivo saiu da bandeja (ou outro tomou o lugar): nada a editar.
    const ups = ctx.st.uploads.items;
    if (index >= ups.len or !std.mem.eql(u8, ups[index].path, e.caminho)) return popup.close(ctx);
    e.fechou_texto = false;
    // No começo do quadro: as texturas de antes ainda não estão na lista de desenho dele.
    if (e.doc.versao != e.versao_previa) refazerPrevia(ctx, e);
    const m = medidas(ctx, e);
    const vv = vista(e, m.tela);
    e.escala = vv.s;
    lupaQuadro(ctx, e, m.tela, vv);
    const dl = popup.beginWindow("##editor-imagem", ctx.win);
    defer c.ImGui_End();
    ctx.dl = dl;
    d.rect(dl, ctx.win, d.Rgba.black.alpha(0.55), 0);
    inbox.panelFrame(ctx, dl, m.painel);
    qa.mark(m.painel, "editor-painel", .{});

    barraTopo(ctx, e, dl, m);
    barraOpcoes(ctx, e, dl, m);

    // A imagem e o que está por cima dela.
    const v = vv.r;
    const s = vv.s;
    d.rect(dl, m.tela, ctx.col(.rail), @max(ctx.th.radius, 2));
    c.ImDrawList_PushClipRect(dl, d.v(m.tela.x, m.tela.y), d.v(m.tela.right(), m.tela.bottom()), true);
    const fb = ctx.io.*.DisplayFramebufferScale.x;
    // Ampliada, sem suavizar: os blocos aparecem com a borda que vão ter no arquivo.
    const nitida = v.w * fb > @as(f32, @floatFromInt(e.pw)) + 0.5;
    if (nitida != e.nitida) {
        e.nitida = nitida;
        if (e.tex) |t| _ = c.SDL_SetTextureScaleMode(t, if (nitida) c.SDL_SCALEMODE_NEAREST else c.SDL_SCALEMODE_LINEAR);
        ctx.images.texture_changed = true;
    }
    if (textura(ctx, e)) |t| {
        const ref: c.ImTextureRef = .{ ._TexData = null, ._TexID = @intFromPtr(t) };
        c.ImDrawList_AddImage(dl, ref, d.v(v.x, v.y), d.v(v.right(), v.bottom()));
    }
    // A lupa por cima, no pedaço dela, enquanto o zoom pede.
    const l = &e.lupa;
    e.lupa_na_tela = false;
    if (l.ok and l.versao == e.doc.versao and precisaLupa(ctx, e, s)) if (l.tex) |t| {
        e.lupa_na_tela = true;
        const lr = naTela(l.r, v, s);
        const lnit = lr.w * fb > @as(f32, @floatFromInt(l.tw)) + 0.5;
        if (lnit != l.nitida) {
            l.nitida = lnit;
            _ = c.SDL_SetTextureScaleMode(t, if (lnit) c.SDL_SCALEMODE_NEAREST else c.SDL_SCALEMODE_LINEAR);
            ctx.images.texture_changed = true;
        }
        const ref: c.ImTextureRef = .{ ._TexData = null, ._TexID = @intFromPtr(t) };
        c.ImDrawList_AddImage(dl, ref, d.v(lr.x, lr.y), d.v(lr.right(), lr.bottom()));
    };
    // As anotações (o texto sendo escrito aparece no campo dele).
    for (e.doc.objs.items, 0..) |*o, i| {
        if (e.edicao) |x| if (x.i == i) continue;
        desenharObjeto(ctx, e, dl, o, v, s);
    }
    if (e.novo) |*o| desenharObjeto(ctx, e, dl, o, v, s);
    const cr = naTela(e.doc.corte, v, s);
    if (!e.doc.corte.eql(e.inteira()) or e.ferramenta == .cortar) {
        // Fora do corte fica escuro.
        const veu = d.Rgba.black.alpha(0.6);
        d.rect(dl, .{ .x = v.x, .y = v.y, .w = v.w, .h = cr.y - v.y }, veu, 0);
        d.rect(dl, .{ .x = v.x, .y = cr.bottom(), .w = v.w, .h = v.bottom() - cr.bottom() }, veu, 0);
        d.rect(dl, .{ .x = v.x, .y = cr.y, .w = cr.x - v.x, .h = cr.h }, veu, 0);
        d.rect(dl, .{ .x = cr.right(), .y = cr.y, .w = v.right() - cr.right(), .h = cr.h }, veu, 0);
        d.border(dl, cr.inset(-1, -1), d.Rgba.black.alpha(0.5), 0, 3);
        d.border(dl, cr, d.Rgba.white, 0, 1.5);
        if (e.ferramenta == .cortar) for (alcas(cr), 0..) |p, i| {
            const q: d.Rect = .{ .x = p[0] - 4.5, .y = p[1] - 4.5, .w = 9, .h = 9 };
            d.rect(dl, q.inset(-1, -1), d.Rgba.black.alpha(0.6), 2);
            d.rect(dl, q, d.Rgba.white, 2);
            qa.mark(q, "editor-alca:{d}", .{i});
        };
        etiqueta(ctx, dl, cr, e.doc.corte.w, e.doc.corte.h, m.tela);
    }
    if (e.arrasto) |a| if (a.tipo == .area and a.atual.w > 0 and a.atual.h > 0) {
        const ar = naTela(a.atual, v, s);
        switch (e.ferramenta) {
            .tarja => d.rect(dl, ar, d.Rgba.black.alpha(0.85), 0),
            .desfoque => d.rect(dl, ar, d.Rgba.white.alpha(0.35), 0),
            else => d.rect(dl, ar, ctx.col(.accent).alpha(0.25), 0),
        }
        d.border(dl, ar, ctx.col(.accent), 0, 1.5);
        etiqueta(ctx, dl, ar, a.atual.w, a.atual.h, m.tela);
    };
    // A anotação escolhida: a caixa e o botão de apagar.
    var apagar_r: ?d.Rect = null;
    if (e.sel) |i| if (i < e.doc.objs.items.len and e.edicao == null) {
        const b = e.doc.objs.items[i].limites();
        const sr: d.Rect = .{ .x = v.x + b[0] * s - 4, .y = v.y + b[1] * s - 4, .w = (b[2] - b[0]) * s + 8, .h = (b[3] - b[1]) * s + 8 };
        d.border(dl, sr.inset(-1, -1), d.Rgba.black.alpha(0.45), 2, 3);
        d.border(dl, sr, ctx.col(.accent), 2, 1.5);
        qa.mark(sr, "editor-sel", .{});
        apagar_r = .{ .x = sr.right() - 9, .y = sr.y - 9, .w = 18, .h = 18 };
    };
    campoTexto(ctx, e, dl, v, s);
    c.ImDrawList_PopClipRect(dl);
    if (apagar_r) |r| {
        const hb = d.hit(ctx, 0x7680, r);
        qa.mark(r, "editor-apagar", .{});
        d.circle(dl, r.x + 9, r.y + 9, 9, if (hb.hovered) ctx.col(.danger) else ctx.col(.overlay));
        c.ImDrawList_AddCircleEx(dl, d.v(r.x + 9, r.y + 9), 9, ctx.col(.border).u(), 0, 1, 0);
        icone(dl, .apagar, r.x + 9, r.y + 9, if (hb.hovered) d.Rgba.white else ctx.col(.text));
        d.tip(ctx, r, dicaTecla(&apagar_dica, i18n.tr("Apagar", "Delete"), "Delete"), hb.hovered);
        if (hb.clicked) apagarEscolhido(ctx, e);
    }
    qa.mark(v, "editor-imagem", .{});
    interagir(ctx, e, m.tela, v, s);

    barraBase(ctx, e, dl, m, index);
    if (ctx.st.popup != .editar_imagem or e.edicao != null) return;
    teclas(ctx, e, m, index);
}

/// Embaixo: o tamanho que vai sair, a dica e os botões.
fn barraBase(ctx: *d.Ctx, e: *Editor, dl: *c.ImDrawList, m: Medidas, index: u8) void {
    const fam = ctx.ui;
    const by = m.base.bottom() - 47;
    const pronto = i18n.tr("Pronto", "Done");
    const cancelar = i18n.tr("Cancelar", "Cancel");
    const recomeco = i18n.tr("Recomeçar", "Reset");
    const pw_ = d.width(fam.get(.semibold), 13.5, pronto) + 36;
    const pr: d.Rect = .{ .x = m.base.right() - 20 - pw_, .y = by, .w = pw_, .h = 34 };
    qa.mark(pr, "editor:Pronto", .{});
    const cr2: d.Rect = .{ .x = pr.x - 10 - inbox.buttonWidth(ctx, cancelar), .y = by + 3, .w = inbox.buttonWidth(ctx, cancelar), .h = 28 };
    qa.mark(cr2, "editor:Cancelar", .{});
    const rr: d.Rect = .{ .x = cr2.x - 22 - inbox.buttonWidth(ctx, recomeco), .y = by + 3, .w = inbox.buttonWidth(ctx, recomeco), .h = 28 };
    qa.mark(rr, "editor:Recomeçar", .{});
    const fr: d.Rect = .{ .x = rr.x - 12 - lado, .y = by + 2, .w = lado, .h = lado };
    qa.mark(fr, "editor:Refazer", .{});
    const ur: d.Rect = .{ .x = fr.x - 4 - lado, .y = by + 2, .w = lado, .h = lado };
    qa.mark(ur, "editor:Desfazer", .{});
    {
        var sb: [96]u8 = undefined;
        const tam = i18n.fmt(&sb, "Imagem final: {d} × {d}", "Result: {d} × {d}", .{ e.doc.corte.w, e.doc.corte.h });
        const tx = m.base.x + 20;
        const ty = if (m.empilhada) m.base.y + 4 else by - 1;
        const livre = if (m.empilhada) m.base.w - 40 else ur.x - m.base.x - 40;
        _ = d.textClipped(dl, fam.get(.semibold), 13.5, tx, ty, ctx.col(.text), tam, livre);
        const dica = switch (e.ferramenta) {
            .selecionar => i18n.tr("Clique numa anotação para escolher; arraste para mover, Delete apaga, clique duplo num texto para editar.", "Click an annotation to pick it; drag to move it, Delete removes it, double-click a text to edit it."),
            .cortar => i18n.tr("Arraste para cortar; os cantos e as bordas ajustam.", "Drag to crop; the corners and edges adjust it."),
            .caneta => i18n.tr("Arraste para desenhar à mão livre.", "Drag to draw freehand."),
            .marca_texto => i18n.tr("Arraste por cima do que quer destacar.", "Drag over what you want to highlight."),
            .seta => i18n.tr("Arraste do começo até a ponta; com Shift, em ângulos de 45°.", "Drag from the start to the tip; hold Shift for 45° angles."),
            .retangulo => i18n.tr("Arraste para desenhar; com Shift, um quadrado.", "Drag to draw; hold Shift for a square."),
            .elipse => i18n.tr("Arraste para desenhar; com Shift, um círculo.", "Drag to draw; hold Shift for a circle."),
            .texto => i18n.tr("Clique onde o texto vai e escreva; Enter termina, Shift+Enter quebra a linha. Arraste um texto para mover.", "Click where the text goes and type; Enter finishes, Shift+Enter starts a new line. Drag a text to move it."),
            .blocos => i18n.tr("Arraste sobre o que quer esconder: vira blocos grandes, sem volta.", "Drag over what you want to hide: it turns into big blocks, for good."),
            .desfoque => i18n.tr("Arraste sobre o que quer esconder: vira um borrão forte, sem volta.", "Drag over what you want to hide: it turns into a heavy blur, for good."),
            .tarja => i18n.tr("Arraste sobre o que quer esconder: vira uma tarja preta.", "Drag over what you want to hide: it turns into a black bar."),
        };
        _ = d.textClipped(dl, fam.get(.regular), 12.5, tx, ty + 20, ctx.col(.muted), dica, livre);
    }
    const hu = botaoIcone(ctx, dl, 0x7610, ur, .desfazer, false, e.doc.podeDesfazer(), i18n.tr("Desfazer (Ctrl+Z)", "Undo (Ctrl+Z)"));
    const hf = botaoIcone(ctx, dl, 0x7614, fr, .refazer, false, e.doc.podeRefazer(), i18n.tr("Refazer (Ctrl+Shift+Z)", "Redo (Ctrl+Shift+Z)"));
    const hr = botao(ctx, dl, 0x7611, rr, recomeco, e.doc.mudou());
    const hc = botao(ctx, dl, 0x7612, cr2, cancelar, true);
    d.tip(ctx, cr2, "Esc", ctx.hovering(cr2));
    const hp = forum.primary(ctx, dl, fam, 0x7613, pr, pronto, true);
    d.tip(ctx, pr, "Enter", ctx.hovering(pr));
    if (hu) desfazer(ctx, e);
    if (hf) refazer(ctx, e);
    if (hr) recomecar(ctx, e);
    if (hc) return popup.close(ctx);
    if (hp) concluir(ctx, e, index);
}

/// Botão em pílula como o de inbox.button, que pode estar apagado (nada a recomeçar).
fn botao(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, r: d.Rect, label: []const u8, on: bool) bool {
    const hb = d.hit(ctx, id, r);
    const quente = on and hb.hovered;
    d.rect(dl, r, if (quente) ctx.col(.accent) else ctx.col(.hover), r.h / 2);
    const tc = if (quente) ctx.col(.accent_text) else ctx.col(.text).alpha(if (on) 1 else 0.4);
    d.text(dl, ctx.ui.get(.semibold), 13, r.x + 12, d.centerY(r, 13), tc, label);
    return on and hb.clicked;
}

/// As teclas, com nenhum campo de texto pegando o teclado.
fn teclas(ctx: *d.Ctx, e: *Editor, m: Medidas, index: u8) void {
    const io = ctx.io;
    if (io.*.WantTextInput or e.fechou_texto) return;
    if (io.*.KeyCtrl) {
        if (c.ImGui_IsKeyPressed(c.ImGuiKey_Z)) {
            if (io.*.KeyShift) refazer(ctx, e) else desfazer(ctx, e);
        }
        if (c.ImGui_IsKeyPressed(c.ImGuiKey_Y)) refazer(ctx, e);
        if (c.ImGui_IsKeyPressed(c.ImGuiKey_0) or c.ImGui_IsKeyPressed(c.ImGuiKey_Keypad0)) ajustar(ctx, e);
        if (c.ImGui_IsKeyPressed(c.ImGuiKey_1) or c.ImGui_IsKeyPressed(c.ImGuiKey_Keypad1)) tamanhoReal(ctx, e, m.tela);
        return;
    }
    if (io.*.KeyAlt) return;
    if (c.ImGui_IsKeyPressed(c.ImGuiKey_Escape)) {
        if (e.arrasto != null) return cancelarArrasto(e);
        if (e.hex_aberto) {
            e.hex_aberto = false;
            e.hex_focar = 0;
            return;
        }
        e.sel = null;
        return;
    }
    if (e.arrasto != null) return;
    if (!io.*.KeyShift) for (ferramentas) |t| {
        if (c.ImGui_IsKeyPressedEx(t.tecla, false)) escolher(ctx, e, t.f);
    };
    if (c.ImGui_IsKeyPressed(c.ImGuiKey_Delete) or c.ImGui_IsKeyPressed(c.ImGuiKey_Backspace)) apagarEscolhido(ctx, e);
    if (c.ImGui_IsKeyPressed(c.ImGuiKey_Enter) or c.ImGui_IsKeyPressed(c.ImGuiKey_KeypadEnter)) concluir(ctx, e, index);
}

/// Esc no meio de um arrasto: tudo volta a como estava.
fn cancelarArrasto(e: *Editor) void {
    const a = e.arrasto orelse return;
    e.arrasto = null;
    switch (a.tipo) {
        .corte_novo, .alca => e.doc.corte = a.antes,
        .mover => if (a.i < e.doc.objs.items.len) e.doc.objs.items[a.i].mover(-a.dx, -a.dy),
        .desenho => {
            // A caneta aponta para o `traco`; as formas não têm memória própria.
            e.novo = null;
            e.traco.clearRetainingCapacity();
        },
        .area, .vista => {},
    }
}

/// O ruído dos blocos e do desfoque de um pedaço: ninguém de fora sabe de antemão (o
/// relógio fino e o sorteio do SDL, misturados).
fn semente() u64 {
    const bits: [2]u64 = .{ c.SDL_GetPerformanceCounter(), c.SDL_rand_bits() };
    return std.hash.Wyhash.hash(@intFromPtr(&bits), std.mem.asBytes(&bits));
}

/// Com Shift: a seta em ângulos de 45°, o retângulo e a elipse com os lados iguais.
fn restringir(t: an.Tipo, a: dw.P, b: dw.P) dw.P {
    const dx = b.x - a.x;
    const dy = b.y - a.y;
    if (t == .seta) {
        const l = @sqrt(dx * dx + dy * dy);
        const passo = std.math.pi / 4.0;
        const ang = @round(std.math.atan2(dy, dx) / passo) * passo;
        return .{ .x = a.x + @cos(ang) * l, .y = a.y + @sin(ang) * l };
    }
    const q = @max(@abs(dx), @abs(dy));
    return .{ .x = a.x + std.math.copysign(q, dx), .y = a.y + std.math.copysign(q, dy) };
}

/// O texto sob o ponto (para a ferramenta Texto).
fn textoEm(e: *const Editor, p: dw.P, s: f32) ?usize {
    const i = e.doc.objetoEm(p, 4 / s) orelse return null;
    return if (e.doc.objs.items[i].tipo == .texto) i else null;
}

/// O mouse na imagem: começar, seguir e terminar um arrasto.
fn interagir(ctx: *d.Ctx, e: *Editor, tela: d.Rect, v: d.Rect, s: f32) void {
    const io = ctx.io;
    const sobre = tela.contains(ctx.mouse.x, ctx.mouse.y) and c.ImGui_IsWindowHovered(0) and !c.ImGui_IsAnyItemHovered();
    const pf = pontoF(ctx, v, s);
    const pi = pontoImagem(e, ctx, v, s);
    const cr = naTela(e.doc.corte, v, s);
    // A roda: zoom onde está o cursor.
    const parado = if (e.arrasto) |a| a.tipo == .vista else true;
    if (sobre and io.*.MouseWheel != 0 and parado)
        zoomEm(ctx, e, tela, ctx.mouse.x, ctx.mouse.y, e.zoom * std.math.pow(f32, 1.2, io.*.MouseWheel));
    const espaco = !io.*.WantTextInput and c.ImGui_IsKeyDown(c.ImGuiKey_Space);
    if (e.arrasto == null and sobre and !e.fechou_texto) {
        const meio = c.ImGui_IsMouseClicked(2);
        if (meio or (espaco and c.ImGui_IsMouseClicked(0))) {
            e.arrasto = .{ .tipo = .vista, .m0 = ctx.mouse, .centro0 = centroAtual(e), .botao = if (meio) 2 else 0 };
        } else {
            // O cursor diz o que o arrasto vai fazer.
            if (espaco) {
                c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_ResizeAll);
            } else switch (e.ferramenta) {
                .cortar => if (alcaSob(ctx, cr)) |a| {
                    if (a < 8 or !e.doc.corte.eql(e.inteira())) c.ImGui_SetMouseCursor(cursorDe(a));
                },
                .selecionar => if (e.doc.objetoEm(pf, 6 / s) != null) c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_ResizeAll),
                .texto => c.ImGui_SetMouseCursor(if (textoEm(e, pf, s) != null) c.ImGuiMouseCursor_ResizeAll else c.ImGuiMouseCursor_TextInput),
                else => {},
            }
            if (c.ImGui_IsMouseClicked(0)) comecar(ctx, e, cr, pf, pi, s);
        }
    }
    const a: *Arrasto = if (e.arrasto) |*x| x else return;
    switch (a.tipo) {
        .corte_novo => e.doc.corte = retDe(a.x0, a.y0, pi[0], pi[1]),
        .alca => {
            e.doc.corte = moverAlca(e, a.*, pi[0], pi[1]);
            c.ImGui_SetMouseCursor(cursorDe(a.alca));
        },
        .area => a.atual = retDe(a.x0, a.y0, pi[0], pi[1]),
        .desenho => if (e.novo) |*o| switch (o.tipo) {
            .caneta, .marca_texto => {
                const ult = e.traco.items[e.traco.items.len - 1];
                if (pf.menos(ult).comprimento() * s >= 1.5) {
                    e.traco.append(alloc, pf) catch {};
                    o.pts = e.traco.items;
                }
            },
            else => o.b = if (io.*.KeyShift) restringir(o.tipo, o.a, pf) else pf,
        },
        .mover => if (a.i < e.doc.objs.items.len) {
            const dx = pf.x - a.p0.x;
            const dy = pf.y - a.p0.y;
            e.doc.objs.items[a.i].mover(dx - a.dx, dy - a.dy);
            a.dx = dx;
            a.dy = dy;
            c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_ResizeAll);
        },
        .vista => {
            e.centro = prenderCentro(e, .{ .x = a.centro0.x - (ctx.mouse.x - a.m0.x) / s, .y = a.centro0.y - (ctx.mouse.y - a.m0.y) / s });
            e.vista_ms = ctx.now_ms;
            c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_ResizeAll);
        },
    }
    if (c.ImGui_IsMouseDown(a.botao)) return;
    // Soltou.
    const fim = a.*;
    e.arrasto = null;
    switch (fim.tipo) {
        .vista => {},
        .corte_novo, .alca => {
            const novo = e.doc.corte;
            e.doc.corte = fim.antes;
            // Um clique (ou um corte de nada) não muda o corte.
            if (novo.w >= 4 and novo.h >= 4) e.doc.cortar(alloc, novo) catch semMemoria(ctx);
        },
        .area => {
            if (fim.atual.w < 2 or fim.atual.h < 2) return;
            const w, const h = e.doc.dims();
            const modo: ie.Modo = switch (e.ferramenta) {
                .tarja => .tarja,
                .desfoque => .desfoque,
                else => .blocos,
            };
            const k = if (modo == .desfoque) ie.raioDesfoque(fim.atual.w, fim.atual.h, w, h) else ie.ladoBloco(fim.atual.w, fim.atual.h, w, h);
            e.doc.esconder(alloc, .{ .r = fim.atual, .modo = modo, .bloco = k, .semente = semente() }) catch semMemoria(ctx);
        },
        .desenho => {
            var o = e.novo orelse return;
            e.novo = null;
            if (o.tipo == .caneta or o.tipo == .marca_texto) {
                o.pts = e.traco.toOwnedSlice(alloc) catch {
                    e.traco.clearRetainingCapacity();
                    return semMemoria(ctx);
                };
            } else if (o.b.menos(o.a).comprimento() * s < 4) return;
            _ = e.doc.novo(alloc, o) catch return semMemoria(ctx);
        },
        .mover => {
            if (fim.i >= e.doc.objs.items.len) return;
            // Volta para onde estava e anda de uma vez, num passo da história.
            e.doc.objs.items[fim.i].mover(-fim.dx, -fim.dy);
            if (@abs(fim.dx) * s >= 1 or @abs(fim.dy) * s >= 1) {
                e.doc.mover(alloc, fim.i, fim.dx, fim.dy) catch semMemoria(ctx);
            } else if (fim.editar) abrirTexto(ctx, e, fim.i, e.doc.objs.items[fim.i].a);
        },
    }
}

fn comecar(ctx: *d.Ctx, e: *Editor, cr: d.Rect, pf: dw.P, pi: [2]i64, s: f32) void {
    switch (e.ferramenta) {
        .selecionar => {
            const i = e.doc.objetoEm(pf, 6 / s) orelse {
                e.sel = null;
                return;
            };
            e.sel = i;
            const o = &e.doc.objs.items[i];
            copiarEstilo(e, o);
            if (c.ImGui_IsMouseDoubleClicked(0) and o.tipo == .texto) return abrirTexto(ctx, e, i, o.a);
            e.arrasto = .{ .tipo = .mover, .i = i, .p0 = pf };
        },
        .cortar => {
            // As alças valem sempre; o meio só move um corte que não é a imagem inteira.
            const alca = alcaSob(ctx, cr);
            if (alca != null and (alca.? < 8 or !e.doc.corte.eql(e.inteira()))) {
                e.arrasto = .{ .tipo = .alca, .alca = alca.?, .x0 = pi[0], .y0 = pi[1], .antes = e.doc.corte };
            } else e.arrasto = .{ .tipo = .corte_novo, .x0 = pi[0], .y0 = pi[1], .antes = e.doc.corte };
        },
        .caneta, .marca_texto => {
            const t: an.Tipo = if (e.ferramenta == .caneta) .caneta else .marca_texto;
            e.sel = null;
            e.traco.clearRetainingCapacity();
            e.traco.append(alloc, pf) catch return semMemoria(ctx);
            e.novo = .{ .tipo = t, .cor = e.cor, .nivel = e.nivel, .esp = espessura(e, e.nivel, t), .pts = e.traco.items };
            e.arrasto = .{ .tipo = .desenho, .p0 = pf };
        },
        .seta, .retangulo, .elipse => {
            const t: an.Tipo = switch (e.ferramenta) {
                .seta => .seta,
                .retangulo => .retangulo,
                else => .elipse,
            };
            e.sel = null;
            e.novo = .{ .tipo = t, .cor = e.cor, .nivel = e.nivel, .esp = espessura(e, e.nivel, t), .cheio = e.cheio and t != .seta, .a = pf, .b = pf };
            e.arrasto = .{ .tipo = .desenho, .p0 = pf };
        },
        .texto => {
            if (textoEm(e, pf, s)) |i| {
                e.sel = i;
                copiarEstilo(e, &e.doc.objs.items[i]);
                e.arrasto = .{ .tipo = .mover, .i = i, .p0 = pf, .editar = true };
                return;
            }
            // O clique fica no meio da primeira linha.
            const tam = tamanho(e, e.nivel_texto);
            abrirTexto(ctx, e, null, .{ .x = pf.x, .y = pf.y - tam / 2 });
        },
        .blocos, .desfoque, .tarja => {
            e.sel = null;
            e.arrasto = .{ .tipo = .area, .x0 = pi[0], .y0 = pi[1], .antes = e.doc.corte };
        },
    }
}
