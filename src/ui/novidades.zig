//! O cartão "O que há de novo": aparece uma vez por versão, depois de entrar na conta
//! (core/novidades.zig decide quando e o que mostra), e abre de novo por Configurações →
//! Novidades. Um carrossel: em cima, o clipe da página tocando em loop, de ponta a ponta
//! (WebP animado do site do projeto, baixado só agora, net/novidades_net.zig); embaixo, de
//! onde ele vem ("Boas-vindas ao larperCord · Do seu jeito"), o título e uma legenda de
//! até duas linhas; no rodapé, "Ver tudo" (Configurações → Novidades), os pontinhos de
//! cada página, Voltar e Próxima. A página de changelog (as versões sem clipe) mostra a
//! lista da versão no lugar do clipe.
//!
//! O tamanho acompanha a janela: o clipe é gravado em 960×540 (tools/gravar_novidades.sh)
//! e aparece em 960×540 pontos quando cabe, menor quando não cabe, sempre 16:9. O cartão
//! não muda de altura de uma página para a outra (o lugar do texto é o da página com mais
//! texto).
//!
//! Sem conexão, só o texto, com o lugar do clipe dizendo por quê. Com "Reduzir
//! movimento", nada desliza e o clipe começa parado (um clique toca); as setas e o
//! teclado (← →, Esc) funcionam igual.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const inbox = @import("inbox.zig");
const moldura = @import("moldura.zig");
const mascote = @import("mascote.zig");
const settings_update = @import("settings_update.zig");
const nov = @import("../core/novidades.zig");
const net = @import("../net/novidades_net.zig");

// --- O arquivo embutido -----------------------------------------------------------------

var arena_state: std.heap.ArenaAllocator = undefined;
var lido: ?nov.Manifesto = null;
var tentou_ler = false;

/// O conteúdo de todas as versões (lido na primeira vez que alguém pede, e fica).
pub fn manifesto() ?*const nov.Manifesto {
    if (!tentou_ler) {
        tentou_ler = true;
        arena_state = std.heap.ArenaAllocator.init(std.heap.c_allocator);
        lido = nov.parse(arena_state.allocator(), nov.embutido) catch |e| blk: {
            std.log.err("novidades.kdl: {t}", .{e});
            break :blk null;
        };
    }
    if (lido) |*m| return m;
    return null;
}

// --- Estado -----------------------------------------------------------------------------

var aberto = false;
var aparecendo = false;
var modo: nov.Mostrar = .nada;
/// A versão do título ("O que há de novo na …").
var atual_buf: [32]u8 = undefined;
var atual_len: usize = 0;
/// A versão de onde vêm as páginas, os clipes e o changelog (a do passeio, no passeio).
var conteudo_buf: [32]u8 = undefined;
var conteudo_len: usize = 0;
var buf_paginas: [64]nov.Pagina = undefined;
var lista: []const nov.Pagina = &.{};
var pagina: usize = 0;
var anterior: usize = 0;
var mudou_ms: i64 = 0;
var abriu_ms: i64 = 0;
/// O clipe parado (a pessoa pausou, ou "Reduzir movimento" abriu assim).
var pausado = false;

pub fn isOpen() bool {
    return aberto;
}

fn copia(buf: []u8, len: *usize, s: []const u8) void {
    len.* = @min(s.len, buf.len);
    @memcpy(buf[0..len.*], s[0..len.*]);
}

/// Abre o cartão: `.tour` (o passeio pelo app) ou `.versao` (o que mudou em `atual`),
/// na página `inicio`. false: não há o que mostrar.
pub fn abrirEm(m_modo: nov.Mostrar, atual: []const u8, inicio: usize) bool {
    const m = manifesto() orelse return false;
    const ps = nov.paginas(m, m_modo, atual, &buf_paginas);
    if (ps.len == 0) return false;
    lista = ps;
    modo = m_modo;
    copia(&atual_buf, &atual_len, atual);
    const origem = if (m_modo == .tour) (if (m.tourVersao()) |v| v.nome else atual) else atual;
    copia(&conteudo_buf, &conteudo_len, origem);
    pagina = @min(inicio, ps.len - 1);
    anterior = pagina;
    mudou_ms = 0;
    aberto = true;
    aparecendo = true;
    return true;
}

pub fn abrir(m_modo: nov.Mostrar, atual: []const u8) void {
    _ = abrirEm(m_modo, atual, 0);
}

pub fn fechar() void {
    if (!aberto) return;
    aberto = false;
    net.fechou();
}

fn irPara(i: usize, now_ms: i64) void {
    if (i >= lista.len or i == pagina) return;
    anterior = pagina;
    pagina = i;
    mudou_ms = now_ms;
}

fn conteudo() []const u8 {
    return conteudo_buf[0..conteudo_len];
}

// --- Medidas ----------------------------------------------------------------------------

/// O tamanho em que os clipes são gravados (tools/gravar_novidades.sh), em pontos a 100%.
const clipe_w: f32 = 960;
const clipe_h: f32 = 540;
/// Do cartão até a beirada da janela, no mínimo.
const margem: f32 = 16;
/// Dos lados do texto e do rodapé.
const pad: f32 = 24;
const rotulo_fs: f32 = 12;
const titulo_fs: f32 = 21;
const legenda_fs: f32 = 14.5;
const botao_h: f32 = 38;
/// O mascote com o presente, à esquerda do rótulo e do título.
const icone_w: f32 = 52;

const Medidas = struct {
    card: d.Rect,
    video: d.Rect,
    titulo_h: f32,
    legenda_h: f32,
};

/// O texto de uma página no idioma da interface: o do arquivo (core/novidades.kdl traz
/// en, pt e ja); sem ele, a tradução do inglês no arquivo do idioma (i18n/ru.kdl…, com o
/// inglês do novidades.kdl como chave, como qualquer texto); sem ela, o inglês.
fn texto(tx: nov.Textos, lang: []const u8) []const u8 {
    if (tx.proprio(lang)) |s| return s;
    const par: struct { pt: []const u8, en: []const u8 } = .{ .pt = tx.em("pt"), .en = tx.em("en") };
    return i18n.tr(par.pt, par.en);
}

/// A altura do texto mais alto entre as páginas, na largura `w`: o título em até duas
/// linhas e a legenda em até duas (o cartão não pula de uma página para a outra).
fn alturasTexto(ctx: *d.Ctx, lang: []const u8, w: f32) [2]f32 {
    const tf = ctx.ui.get(.bold);
    const lf = ctx.ui.get(.regular);
    var th: f32 = 0;
    var lh: f32 = 0;
    for (lista) |p| {
        th = @max(th, inbox.wrapText(null, tf, titulo_fs, 0, 0, w, texto(p.titulo, lang), 2, ctx.col(.text)));
        lh = @max(lh, inbox.wrapText(null, lf, legenda_fs, 0, 0, w, texto(p.legenda, lang), 2, ctx.col(.text)));
    }
    return .{ th, lh };
}

/// O que fica em volta do clipe, de cima para baixo: o espaço até o rótulo, o rótulo, o
/// título, a legenda, o espaço até o rodapé, o rodapé e o espaço de baixo.
fn alturaResto(th: f32, lh: f32) f32 {
    return 18 + d.fontPx(rotulo_fs) * 1.38 + 4 + th + 4 + lh + 18 + botao_h + 20;
}

fn medidas(ctx: *d.Ctx, lang: []const u8) Medidas {
    const win = ctx.win;
    // A largura que a janela deixa, sem passar do tamanho do clipe…
    var vw = @min(clipe_w, win.w - margem * 2);
    var txt = alturasTexto(ctx, lang, vw - pad * 2 - icone_w);
    // …e a altura também (o texto mede de novo na largura nova).
    const cabe_h = win.h - margem * 2 - alturaResto(txt[0], txt[1]);
    if (vw * clipe_h / clipe_w > cabe_h) {
        vw = @max(cabe_h * clipe_w / clipe_h, 240);
        txt = alturasTexto(ctx, lang, vw - pad * 2 - icone_w);
    }
    vw = @round(vw);
    const vh = @round(vw * clipe_h / clipe_w);
    const card_h = vh + alturaResto(txt[0], txt[1]);
    const card: d.Rect = .{ .x = @round(win.x + (win.w - vw) / 2), .y = @round(win.y + @max((win.h - card_h) / 2, 4)), .w = vw, .h = card_h };
    return .{ .card = card, .video = .{ .x = card.x, .y = card.y, .w = vw, .h = vh }, .titulo_h = txt[0], .legenda_h = txt[1] };
}

// --- Desenho ----------------------------------------------------------------------------

pub fn draw(ctx: *d.Ctx) void {
    if (!aberto) return;
    const m = manifesto() orelse return fechar();
    if (lista.len == 0) return fechar();
    const win = ctx.win;
    const reduce = anim.instant or ctx.st.settings.reduce_motion;
    c.ImGui_SetNextWindowPos(d.v(win.x, win.y), 0);
    c.ImGui_SetNextWindowSize(d.v(win.w, win.h), 0);
    if (aparecendo) {
        c.ImGui_SetNextWindowFocus();
        abriu_ms = ctx.now_ms;
        pausado = reduce;
    }
    aparecendo = false;
    _ = c.ImGui_Begin("##novidades", null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoBackground |
        c.ImGuiWindowFlags_NoSavedSettings | c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoScrollWithMouse | c.ImGuiWindowFlags_NoScrollbar);
    defer c.ImGui_End();
    const dl = c.ImGui_GetWindowDrawList();
    const saved_dl = ctx.dl;
    ctx.dl = dl;
    defer ctx.dl = saved_dl;

    const lang = i18n.current();
    const k = anim.g(.popups).since(abriu_ms, 220);
    d.rect(dl, win, d.Rgba.black.alpha(0.6 * k), 0);
    const md = medidas(ctx, lang);
    var card = md.card;
    const sobe = (1 - k) * 14;
    card.y += sobe;
    var video = md.video;
    video.y += sobe;
    moldura.caixa(ctx, dl, card, .dialogo);
    qa.mark(card, "whats-new", .{});
    const p = lista[pagina];
    qa.mark(card, "whats-new-page:{s}", .{p.id});

    // A troca de página: o clipe acende, o texto desliza um pouco (parado com "Reduzir
    // movimento").
    const tk = if (mudou_ms == 0) 1 else anim.g(.popups).since(mudou_ms, 220);
    const dir: f32 = if (pagina >= anterior) 1 else -1;
    const dx = (1 - tk) * 24 * dir;
    const alpha = 0.25 + 0.75 * tk;

    // O clipe em cima, de ponta a ponta (dentro da borda), com os cantos de cima do cartão.
    const rad = @max(moldura.raio(ctx, .dialogo) - 1, 0);
    const vr: d.Rect = .{ .x = video.x + 1, .y = video.y + 1, .w = video.w - 2, .h = video.h - 1 };
    switch (p.tipo) {
        .clipe => clipe(ctx, dl, m, p, vr, alpha, lang, rad),
        .changelog => changelog(ctx, dl, vr, alpha, rad),
    }
    // O clipe da próxima página já vem vindo (só com o cartão aberto, um de cada vez).
    if (pagina + 1 < lista.len and lista[pagina + 1].clipe.len > 0) _ = net.pedir(m.site, conteudo(), lista[pagina + 1].clipe, lang);

    // O texto: o mascote com o presente, de onde vem a página, o título e a legenda.
    const fam = ctx.ui;
    const x = card.x + pad;
    const tx = x + icone_w;
    const tw = card.w - pad * 2 - icone_w;
    var y = video.bottom() + 18;
    presente(ctx, dl, x + 20, y + 22, 44);
    const xr: d.Rect = .{ .x = card.right() - pad - 30 + 6, .y = y - 6, .w = 30, .h = 30 };
    const fechou = moldura.botaoFechar(ctx, dl, xr, .{ .id = 0x6F100, .marca = "whats-new-close" });
    var tb: [96]u8 = undefined;
    var ub: [192]u8 = undefined;
    var rb: [256]u8 = undefined;
    // De onde vem a página: as novidades da versão dizem "O que há de novo na 0.8.1"; as do
    // passeio, "Boas-vindas" para quem acabou de instalar e "Conheça o larperCord" para quem
    // atualizou (o cartão da 0.8.1 é o passeio inteiro, e ninguém viu um antes).
    const versao_tour = if (m.tourVersao()) |tv| std.mem.eql(u8, tv.nome, conteudo()) else false;
    const titulo_cartao = if (p.novidade or p.tipo == .changelog or !versao_tour)
        i18n.fmt(&tb, "O que há de novo na {s}", "What's new in {s}", .{conteudo()})
    else if (modo == .tour)
        i18n.tr("Boas-vindas ao larperCord", "Welcome to larperCord")
    else
        i18n.tr("Conheça o larperCord", "Get to know larperCord");
    // (Nas novidades da versão, a seção repetiria o que o título do cartão já diz.)
    const secao_nome = if (p.novidade or p.tipo == .changelog) "" else if (m.secao(p.secao)) |s| texto(s.nome, lang) else "";
    const rotulo = if (secao_nome.len > 0) std.fmt.bufPrint(&rb, "{s}  ·  {s}", .{ titulo_cartao, secao_nome }) catch titulo_cartao else titulo_cartao;
    _ = d.textClipped(dl, fam.get(.bold), rotulo_fs, tx, y, ctx.col(.accent).mix(ctx.col(.text), 0.25), d.upper(&ub, rotulo), tw - 40);
    y += d.fontPx(rotulo_fs) * 1.38 + 4;
    const ty = y;
    c.ImDrawList_PushClipRect(dl, d.v(card.x + 1, ty - 2), d.v(card.right() - 1, ty + md.titulo_h + 4 + md.legenda_h + 4), true);
    _ = inbox.wrapText(dl, fam.get(.bold), titulo_fs, tx + dx, ty, tw, texto(p.titulo, lang), 2, ctx.col(.text).alpha(alpha));
    _ = inbox.wrapText(dl, fam.get(.regular), legenda_fs, tx + dx, ty + md.titulo_h + 4, tw, texto(p.legenda, lang), 2, ctx.col(.text).mix(ctx.col(.muted), 0.4).alpha(alpha));
    c.ImDrawList_PopClipRect(dl);
    qa.mark(.{ .x = tx, .y = ty, .w = tw, .h = md.titulo_h + 4 + md.legenda_h }, "whats-new-text", .{});

    // Rodapé: "Ver tudo", os pontinhos, Voltar e Próxima (Concluir na última).
    const fy = card.bottom() - 20 - botao_h;
    const all_lbl = i18n.tr("Ver tudo", "See everything");
    const all_r: d.Rect = .{ .x = x, .y = fy, .w = moldura.larguraBotao(ctx, all_lbl), .h = botao_h };
    qa.mark(all_r, "whats-new-all", .{});
    if (moldura.botao(ctx, dl, 0x6F101, all_r, all_lbl, .secundario, true)) {
        ctx.st.settings.page = .novidades;
        ctx.act(.open_settings);
        fechar();
        return;
    }
    const ultima = pagina + 1 == lista.len;
    const next_lbl = if (ultima) i18n.tr("Concluir", "Done") else i18n.tr("Próxima", "Next");
    const back_lbl = i18n.tr("Voltar", "Back");
    const next_w = @max(moldura.larguraBotao(ctx, next_lbl), moldura.larguraBotao(ctx, i18n.tr("Concluir", "Done")), 104);
    const back_w = moldura.larguraBotao(ctx, back_lbl);
    const next_r: d.Rect = .{ .x = card.right() - pad - next_w, .y = fy, .w = next_w, .h = botao_h };
    const back_r: d.Rect = .{ .x = next_r.x - 10 - back_w, .y = fy, .w = back_w, .h = botao_h };
    qa.mark(next_r, "whats-new-next", .{});
    var avancar = moldura.botao(ctx, dl, 0x6F102, next_r, next_lbl, .primario, true);
    var voltar = false;
    if (pagina > 0) {
        qa.mark(back_r, "whats-new-back", .{});
        voltar = moldura.botao(ctx, dl, 0x6F103, back_r, back_lbl, .secundario, true);
    }
    pontinhos(ctx, dl, all_r.right() + 16, back_r.x - 16, fy + botao_h / 2);

    // Teclado: as setas e o Esc (a seta na última página não fecha: só o botão).
    if (c.ImGui_IsKeyPressed(c.ImGuiKey_RightArrow) and !ultima) avancar = true;
    if (c.ImGui_IsKeyPressed(c.ImGuiKey_LeftArrow)) voltar = pagina > 0;
    if (fechou or c.ImGui_IsKeyPressed(c.ImGuiKey_Escape)) return fechar();
    if (avancar) {
        if (ultima) return fechar();
        irPara(pagina + 1, ctx.now_ms);
    } else if (voltar and pagina > 0) irPara(pagina - 1, ctx.now_ms);
}

/// Um pontinho por página entre `x0` e `x1` (clicar vai até ela); o da página aberta é
/// uma pílula. Sem espaço para todos: só "3 / 20".
fn pontinhos(ctx: *d.Ctx, dl: *c.ImDrawList, x0: f32, x1: f32, cy: f32) void {
    const n = lista.len;
    if (n < 2) return;
    const passo: f32 = 14;
    const pilula: f32 = 14;
    const total = passo * @as(f32, @floatFromInt(n)) + pilula;
    if (total > x1 - x0) {
        var b: [24]u8 = undefined;
        const s = std.fmt.bufPrint(&b, "{d} / {d}", .{ pagina + 1, n }) catch return;
        const f = ctx.ui.get(.semibold);
        const w = d.width(f, 13, s);
        if (w < x1 - x0) d.text(dl, f, 13, x0 + (x1 - x0 - w) / 2, cy - d.fontPx(13) / 2, ctx.col(.muted), s);
        return;
    }
    var px = x0 + (x1 - x0 - total) / 2;
    for (0..n) |i| {
        const on = anim.g(.hover).to(anim.id("novidades-ponto", i), if (i == pagina) 1 else 0, 20);
        const w = passo + pilula * on;
        const hr: d.Rect = .{ .x = px, .y = cy - 10, .w = w, .h = 20 };
        const hb = d.hit(ctx, 0x6F200 + i, hr);
        qa.mark(hr, "whats-new-dot:{d}", .{i});
        const col = ctx.col(.faint).mix(ctx.col(.accent), on).mix(ctx.col(.text), if (hb.hovered and i != pagina) @as(f32, 0.35) else 0);
        const pw = 7 + pilula * on;
        d.rect(dl, .{ .x = px + (w - pw) / 2, .y = cy - 3.5, .w = pw, .h = 7 }, col, 3.5);
        if (hb.clicked) irPara(i, ctx.now_ms);
        px += w;
    }
}

/// O fundo do lugar do clipe: escuro em todo tema (os clipes são do tema clássico escuro),
/// com os cantos de cima do cartão.
const fundo_clipe: d.Rgba = .{ .r = 0.055, .g = 0.058, .b = 0.066, .a = 1 };

/// O clipe da página ocupando o lugar todo; ou "carregando", ou o lugar dele sem conexão.
fn clipe(ctx: *d.Ctx, dl: *c.ImDrawList, m: *const nov.Manifesto, p: nov.Pagina, r: d.Rect, alpha: f32, lang: []const u8, rad: f32) void {
    d.rectFlags(dl, r, fundo_clipe, rad, c.ImDrawFlags_RoundCornersTop);
    const estado = net.pedir(m.site, conteudo(), p.clipe, lang);
    switch (estado) {
        .pronto => {
            var pb: [520]u8 = undefined;
            var ub: [540]u8 = undefined;
            const path = net.caminho(&pb, conteudo(), p.clipe, lang) orelse return semClipe(ctx, dl, r);
            const url = std.fmt.bufPrint(&ub, "file://{s}", .{path}) catch return semClipe(ctx, dl, r);
            const play = !pausado and ctx.st.window_focused;
            // Mostrado a 60% do tamanho gravado ou mais, o clipe vem inteiro e a placa de
            // vídeo reduz (fica mais nítido que reduzir antes); bem menor, já vem reduzido.
            const scale = ctx.io.*.DisplayFramebufferScale.x;
            const pedido_w: f32 = if (r.w * scale >= clipe_w * 0.6) 4096 else r.w * scale;
            const pedido_h: f32 = if (r.w * scale >= clipe_w * 0.6) 4096 else r.h * scale;
            switch (ctx.images.getClipEx(url, pedido_w, pedido_h, play)) {
                .ready => |t| imagem(ctx, dl, t, r, alpha, rad),
                .loading => carregando(ctx, dl, r),
                .failed => semClipe(ctx, dl, r),
            }
        },
        .na_fila, .baixando => carregando(ctx, dl, r),
        .falhou, .nada => semClipe(ctx, dl, r),
    }
}

/// O quadro do clipe no lugar dele, inteiro (com a mesma proporção, ocupa tudo). As
/// coordenadas da textura ficam meio pixel para dentro das bordas: com a filtragem
/// linear, a última linha nunca mistura com o que vem depois dela (a placa de vídeo
/// repetia a primeira linha na beirada de baixo quando a coordenada passava de 1).
fn imagem(ctx: *d.Ctx, dl: *c.ImDrawList, t: @import("images.zig").Tex, r: d.Rect, alpha: f32, rad: f32) void {
    const tw: f32 = @floatFromInt(@max(t.w, 1));
    const th: f32 = @floatFromInt(@max(t.h, 1));
    const k = @min(r.w / tw, r.h / th);
    const iw = @round(tw * k);
    const ih = @round(th * k);
    const ir: d.Rect = .{ .x = @round(r.x + (r.w - iw) / 2), .y = @round(r.y + (r.h - ih) / 2), .w = iw, .h = ih };
    const uv0 = d.v(0.5 / tw, 0.5 / th);
    const uv1 = d.v(1 - 0.5 / tw, 1 - 0.5 / th);
    // Os cantos de cima só quando o clipe encosta em cima (a mesma proporção do lugar).
    const cantos: c_int = if (ir.y - r.y < 1) c.ImDrawFlags_RoundCornersTop else c.ImDrawFlags_RoundCornersNone;
    c.ImDrawList_AddImageRounded(dl, t.ref, d.v(ir.x, ir.y), d.v(ir.right(), ir.bottom()), uv0, uv1, d.Rgba.white.col(alpha), rad, cantos);
    qa.mark(ir, "whats-new-clip:ready", .{});
    // Clicar pausa e toca; com o mouse em cima, o símbolo do que o clique faz num canto;
    // parado, um botão de tocar no meio.
    const hb = d.hit(ctx, 0x6F300, r);
    if (hb.clicked) pausado = !pausado;
    if (pausado) {
        tocar(dl, r, hb.hovered);
    } else {
        const kh = anim.to(anim.id("novidades-pausa", 0), if (hb.hovered) 1 else 0, 18);
        if (kh > 0.01) pausaCanto(dl, r, kh);
    }
}

fn tocar(dl: *c.ImDrawList, r: d.Rect, hovered: bool) void {
    const cx = r.x + r.w / 2;
    const cy = r.y + r.h / 2;
    d.circle(dl, cx, cy, 30, d.Rgba.black.alpha(if (hovered) 0.72 else 0.58));
    c.ImDrawList_AddTriangleFilled(dl, d.v(cx - 8, cy - 13), d.v(cx - 8, cy + 13), d.v(cx + 14, cy), d.Rgba.white.col(1));
}

/// O "pausar" pequeno no canto de baixo à esquerda, enquanto o mouse está em cima.
fn pausaCanto(dl: *c.ImDrawList, r: d.Rect, k: f32) void {
    const cx = r.x + 26;
    const cy = r.bottom() - 26;
    d.circle(dl, cx, cy, 16, d.Rgba.black.alpha(0.6 * k));
    d.rect(dl, .{ .x = cx - 5.5, .y = cy - 6.5, .w = 4, .h = 13 }, d.Rgba.white.alpha(k), 1);
    d.rect(dl, .{ .x = cx + 1.5, .y = cy - 6.5, .w = 4, .h = 13 }, d.Rgba.white.alpha(k), 1);
}

const tinta_clipe: d.Rgba = .{ .r = 0.62, .g = 0.64, .b = 0.68, .a = 1 };

fn carregando(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) void {
    const cx = r.x + r.w / 2;
    const cy = r.y + r.h / 2 - 10;
    const t = @as(f32, @floatFromInt(@mod(ctx.now_ms, 100_000))) / 1000.0;
    c.ImDrawList_PathArcTo(dl, d.v(cx, cy), 13, t * 5, t * 5 + 4.2, 24);
    c.ImDrawList_PathStroke(dl, tinta_clipe.u(), 2.4, 0);
    const s = i18n.tr("Carregando o clipe…", "Loading the clip…");
    const f = ctx.ui.get(.medium);
    d.text(dl, f, 13, cx - d.width(f, 13, s) / 2, cy + 24, tinta_clipe, s);
    qa.mark(r, "whats-new-clip:loading", .{});
    anim.every(50);
}

/// O lugar do clipe sem ele: um filme desenhado e o motivo.
fn semClipe(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) void {
    const cx = r.x + r.w / 2;
    const cy = r.y + r.h / 2 - 12;
    const ink = tinta_clipe.alpha(0.55);
    const fr: d.Rect = .{ .x = cx - 34, .y = cy - 24, .w = 68, .h = 48 };
    d.border(dl, fr, ink, 6, 2);
    var i: f32 = 0;
    while (i < 4) : (i += 1) {
        d.rect(dl, .{ .x = fr.x + 8 + i * 15, .y = fr.y + 5, .w = 7, .h = 5 }, ink, 1);
        d.rect(dl, .{ .x = fr.x + 8 + i * 15, .y = fr.bottom() - 10, .w = 7, .h = 5 }, ink, 1);
    }
    c.ImDrawList_AddTriangleFilled(dl, d.v(cx - 6, cy - 9), d.v(cx - 6, cy + 9), d.v(cx + 10, cy), ink.u());
    const s = i18n.tr("O clipe aparece quando houver conexão.", "The clip shows up when you're online.");
    const f = ctx.ui.get(.medium);
    const w = @min(d.width(f, 13, s), r.w - 24);
    _ = d.textClipped(dl, f, 13, cx - w / 2, fr.bottom() + 14, tinta_clipe, s, r.w - 24);
    qa.mark(r, "whats-new-clip:offline", .{});
}

/// A página do changelog: no lugar do clipe, a lista da versão rolando por dentro (a mesma
/// de Configurações → Novidades).
fn changelog(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, alpha: f32, rad: f32) void {
    d.rectFlags(dl, r, ctx.col(.bg).mix(ctx.col(.elevated), 0.4).alpha(alpha), rad, c.ImDrawFlags_RoundCornersTop);
    qa.mark(r, "whats-new-changelog", .{});
    const inner_w = r.w - 40;
    const h = settings_update.corpoVersao(ctx, null, conteudo(), 0, 0, inner_w) orelse {
        const s = i18n.tr("A lista completa está em Configurações → Novidades.", "The full list is in Settings → What's new.");
        _ = inbox.wrapText(dl, ctx.ui.get(.regular), 14, r.x + 20, r.y + 18, inner_w, s, 3, ctx.col(.muted).alpha(alpha));
        return;
    };
    const cdl = d.beginRegion(ctx, "##novidades-changelog", r.inset(2, 2), 0);
    const saved = ctx.dl;
    ctx.dl = cdl;
    defer ctx.dl = saved;
    const o = c.ImGui_GetCursorScreenPos();
    _ = settings_update.corpoVersao(ctx, cdl, conteudo(), o.x + 18, o.y + 16, inner_w);
    d.endRegion(ctx, o.y + 16 + h + 18, o.x);
}

/// O mascote escolhido segurando um presente.
fn presente(ctx: *d.Ctx, dl: *c.ImDrawList, cx: f32, cy: f32, s: f32) void {
    mascote.still(.of(ctx.st.settings.mascot), dl, cx - s * 0.08, cy - s * 0.1, s * 0.86);
    const bw = s * 0.5;
    const bh = s * 0.34;
    const bx = cx + s * 0.02;
    const by = cy + s * 0.12;
    const cor = ctx.col(.accent);
    const fita = ctx.col(.accent_text).alpha(0.9);
    const tampa: d.Rect = .{ .x = bx - 2, .y = by - bh * 0.3, .w = bw + 4, .h = bh * 0.34 };
    d.rect(dl, .{ .x = bx, .y = by, .w = bw, .h = bh }, cor, 2.5);
    d.rect(dl, tampa, cor.mix(d.Rgba.white, 0.18), 2.5);
    d.rect(dl, .{ .x = bx + bw / 2 - 2.5, .y = tampa.y, .w = 5, .h = by + bh - tampa.y }, fita, 0);
    c.ImDrawList_AddCircleEx(dl, d.v(bx + bw / 2 - 5, tampa.y - 3), 4, cor.mix(d.Rgba.white, 0.3).u(), 0, 2.2, 0);
    c.ImDrawList_AddCircleEx(dl, d.v(bx + bw / 2 + 5, tampa.y - 3), 4, cor.mix(d.Rgba.white, 0.3).u(), 0, 2.2, 0);
}
