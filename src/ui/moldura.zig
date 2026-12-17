//! A moldura de todo popup, num lugar só: a caixa (fundo, borda, cantos, sombra e a seta
//! que aponta para quem abriu), o cabeçalho (ícone, título, subtítulo e o X de fechar), o
//! divisor, o rodapé com os botões alinhados à direita, os botões e o estado vazio.
//!
//! O tema muda tudo pelas partes `popup`, `popup.header`, `popup.icon`, `popup.close`,
//! `popup.footer` e `popup.button` (theme/parts.zig); sem elas, as cores vêm dos tokens
//! (`overlay`, `border`, `accent`, `text`, `muted`, `hover`, `shadow`) e os cantos do
//! `metrics radius=`. Nos temas de texto (a fonte da interface é a mesma do `mono`, como nos
//! de terminal) a moldura sai como numa interface de texto: cantos retos, a sombra dura de
//! um caractere, `[x]` para fechar e `[ OK ]` nos botões, sem o selo do ícone.
//!
//! Todas as medidas estão em pontos da interface: a escala ("Tamanho da interface" vezes a
//! do sistema) vale para tudo, e o texto segue o "Tamanho do texto".
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const icons = @import("icons.zig");
const pt = @import("parts.zig");
const anim = @import("anim.zig");
const lugar = @import("popup_lugar.zig");

/// Das bordas da caixa até o conteúdo.
pub const pad: f32 = 16;
/// Altura do cabeçalho (com subtítulo) e do rodapé.
pub const cab_h: f32 = 60;
pub const cab_h_simples: f32 = 52;
pub const rodape_h: f32 = 62;
/// Altura dos botões do rodapé.
pub const botao_h: f32 = 34;

/// Tema de texto: a fonte da interface é a monoespaçada (terminal, subsolo).
pub fn tty(ctx: *const d.Ctx) bool {
    return std.mem.eql(u8, ctx.th.font_ui, ctx.th.font_mono);
}

pub const Tipo = enum {
    /// Diálogos, painéis e cartões (o mixer, a mesa de som, a caixa de entrada…).
    dialogo,
    /// Menus e seletores (botão direito, emoji, GIFs, dispositivos): cantos menores.
    menu,
};

/// Os cantos da caixa: os da parte `popup`, ou um pouco mais redondos que os do tema.
pub fn raio(ctx: *const d.Ctx, tipo: Tipo) f32 {
    if (pt.look(ctx, .popup, .{}).radius) |r| return r;
    if (tty(ctx) or ctx.th.radius < 1) return 0;
    return switch (tipo) {
        .dialogo => @min(ctx.th.radius * 1.5 + 4, 16),
        .menu => @min(ctx.th.radius + 4, 10),
    };
}

/// O fundo de dentro da caixa (para quem desenha por cima e precisa da mesma cor).
pub fn corFundo(ctx: *const d.Ctx) d.Rgba {
    return pt.colorOr(ctx, pt.look(ctx, .popup, .{}).bg, ctx.col(.overlay));
}

fn corBorda(ctx: *const d.Ctx) d.Rgba {
    return pt.colorOr(ctx, pt.look(ctx, .popup, .{}).border, ctx.col(.border).mix(ctx.col(.text), 0.06));
}

/// Desenha fora do recorte da janela do popup (a sombra e a seta passam da caixa).
fn semRecorte(ctx: *const d.Ctx, dl: *c.ImDrawList) void {
    c.ImDrawList_PushClipRect(dl, d.v(ctx.win.x, ctx.win.y), d.v(ctx.win.right(), ctx.win.bottom()), false);
}

/// A caixa: sombra, fundo, borda e, se o popup abriu encostado num botão
/// (`popup.lugar`), a seta apontando para ele.
pub fn caixa(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, tipo: Tipo) void {
    caixaRaio(ctx, dl, r, raio(ctx, tipo));
}

/// A caixa com outros cantos (a fileira de reações da call é uma pílula). O `radius` da
/// parte `popup` e os temas de texto continuam valendo.
pub fn caixaRaio(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, rad_in: f32) void {
    const l = pt.look(ctx, .popup, .{});
    const rad = l.radius orelse if (tty(ctx)) 0 else rad_in;
    const bg = corFundo(ctx);
    const bc = corBorda(ctx);
    const bw = if (l.border != null) l.border_width else 1;
    semRecorte(ctx, dl);
    defer c.ImDrawList_PopClipRect(dl);
    if (tty(ctx)) {
        // A sombra de uma janela de texto: um bloco deslocado, sem desfoque.
        d.rect(dl, .{ .x = r.x + 6, .y = r.y + 6, .w = r.w, .h = r.h }, ctx.col(.shadow).alpha(@min(ctx.col(.shadow).a * 1.4, 0.85)), 0);
    } else {
        // Duas sombras: uma larga e suave (a altura) e uma curta (o contato com o fundo).
        d.shadow(dl, r, rad, 26, ctx.col(.shadow).alpha(@min(ctx.col(.shadow).a * 1.3, 0.7)));
        d.shadow(dl, r, rad, 7, ctx.col(.shadow).alpha(@min(ctx.col(.shadow).a * 0.9, 0.5)));
    }
    d.rect(dl, r, bg, rad);
    d.border(dl, r, bc, rad, bw);
    if (encostado(r)) |e| seta(ctx, dl, r, e, bg, bc, bw);
}

/// O lugar de agora, se é desta caixa (o popup pode desenhar outras janelas, como o submenu).
fn encostado(r: d.Rect) ?lugar.Lugar {
    const e = @import("popup.zig").encosto() orelse return null;
    if (!e.tem_seta or @abs(e.r.x - r.x) > 0.5 or @abs(e.r.y - r.y) > 0.5) return null;
    return e;
}

/// O triângulo pequeno na beirada virada para o botão, da cor da caixa, com a borda só
/// nos dois lados de fora.
fn seta(ctx: *const d.Ctx, dl: *c.ImDrawList, r: d.Rect, e: lugar.Lugar, bg: d.Rgba, bc: d.Rgba, bw: f32) void {
    if (tty(ctx)) return;
    const s: f32 = 7;
    const m = e.seta;
    const pts: [3]c.ImVec2 = switch (e.lado) {
        .acima => .{ d.v(m - s, r.bottom() - bw), d.v(m, r.bottom() + s - 1), d.v(m + s, r.bottom() - bw) },
        .abaixo => .{ d.v(m - s, r.y + bw), d.v(m, r.y - s + 1), d.v(m + s, r.y + bw) },
        .esquerda => .{ d.v(r.right() - bw, m - s), d.v(r.right() + s - 1, m), d.v(r.right() - bw, m + s) },
        .direita => .{ d.v(r.x + bw, m - s), d.v(r.x - s + 1, m), d.v(r.x + bw, m + s) },
    };
    c.ImDrawList_AddTriangleFilled(dl, pts[0], pts[1], pts[2], bg.u());
    d.line(dl, pts[0].x, pts[0].y, pts[1].x, pts[1].y, bc, bw);
    d.line(dl, pts[1].x, pts[1].y, pts[2].x, pts[2].y, bc, bw);
}

// --- Ícones do cabeçalho --------------------------------------------------------------

pub const Icone = enum {
    mixer,
    mesa,
    sons,
    reacao,
    tela,
    tempo,
    caixa,
    salvo,
    lembrete,
    agendada,
    pino,
    thread,
    forum,
    convite,
    editar,
    escudo,
    denuncia,
    enquete,
    pessoas,
    cadeado,
    arquivo,
    imagem,
    mensagem,
    pasta,
    evento,
    palco,
    config,
    abas,
    busca,
    status,
    plugin,
};

/// O desenho do ícone, centrado em (cx, cy), cabendo num quadrado de ~20 pontos.
pub fn icone(dl: *c.ImDrawList, ic: Icone, cx: f32, cy: f32, col: d.Rgba) void {
    const u = col.u();
    switch (ic) {
        .mixer => icons.faders(dl, cx, cy, u),
        .mesa => icons.pads(dl, cx, cy, u),
        .sons => icons.speaker(dl, cx + 2, cy, u),
        .reacao, .status => icons.smile(dl, cx, cy, u),
        .tela => icons.screen(dl, cx, cy, u),
        .tempo, .lembrete => icons.alarm(dl, cx, cy, u),
        .agendada => icons.clock(dl, cx, cy, u),
        .caixa => icons.inbox(dl, cx, cy, u),
        .salvo => icons.bookmark(dl, cx, cy, u, false),
        .pino => icons.pin(dl, cx, cy, u),
        .thread => icons.thread(dl, cx, cy, u),
        .forum => icons.forum(dl, cx, cy, u),
        .convite => icons.addFriend(dl, cx, cy, u),
        .editar => icons.pencil(dl, cx, cy, 0.75, u),
        .escudo => icons.shield(dl, cx, cy, u),
        .denuncia => icons.flag(dl, cx, cy, u),
        .enquete => icons.poll(dl, cx, cy, 0.75, u),
        .pessoas => icons.members(dl, cx, cy, u),
        .cadeado => icons.lock(dl, cx, cy - 2, u),
        .arquivo => icons.file(dl, cx, cy, 0.75, u),
        .imagem => icons.picture(dl, cx, cy, 0.75, u),
        .mensagem => icons.message(dl, cx, cy, u),
        .pasta => icons.folder(dl, cx, cy, u),
        .evento => icons.calendar(dl, cx, cy, u),
        .palco => icons.voice(dl, cx, cy, 0.75, u),
        .config => icons.gear(dl, cx, cy, u),
        .abas => icons.tabSet(dl, cx, cy, u),
        .busca => icons.search(dl, cx, cy, u),
        .plugin => icons.puzzle(dl, cx, cy, u),
    }
}

// --- Cabeçalho ---------------------------------------------------------------------------

pub const Fechar = struct { id: usize, marca: []const u8 };

pub const Cabecalho = struct {
    titulo: []const u8,
    sub: []const u8 = "",
    /// Cor do subtítulo (o aviso em vermelho de "desligada", por exemplo); null = `muted`.
    sub_cor: ?d.Rgba = null,
    icone: ?Icone = null,
    /// O X de fechar: o id do clique e a marca do QA (null = sem X).
    fechar: ?Fechar = null,
    /// Espaço reservado à direita do título, antes do X (botões a mais do cabeçalho).
    direita: f32 = 0,
    /// O título em vermelho (excluir, desativar…).
    perigo: bool = false,
};

pub const Topo = struct {
    /// Onde o corpo começa (já com o respiro depois do divisor).
    y: f32,
    /// A faixa do cabeçalho.
    faixa: d.Rect,
    /// O X foi clicado (quem chama fecha: `popup.close`).
    fechou: bool = false,
    /// Onde terminam o título e o subtítulo (para o que vai ao lado, dentro de `direita`).
    fim_texto: f32,
};

/// A altura do cabeçalho de `h` (com ou sem subtítulo).
pub fn alturaCabecalho(h: Cabecalho) f32 {
    return if (h.sub.len > 0) cab_h else cab_h_simples;
}

/// O cabeçalho no topo de `r`: o selo do ícone, o título, o subtítulo, o X e o divisor.
pub fn cabecalho(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, h: Cabecalho) Topo {
    const t = tty(ctx);
    const hh = alturaCabecalho(h);
    const faixa: d.Rect = .{ .x = r.x, .y = r.y, .w = r.w, .h = hh };
    const lh = pt.look(ctx, .popup_header, .{});
    const rad = raio(ctx, .dialogo);
    if (lh.bg) |e| d.rectFlags(dl, .{ .x = r.x + 1, .y = r.y + 1, .w = r.w - 2, .h = hh - 1 }, e.eval(ctx.th.tokenValues()), @max(rad - 1, 0), c.ImDrawFlags_RoundCornersTop);
    var x = r.x + pad;
    const cy = r.y + hh / 2;
    // O selo: o ícone em cima de um quadradinho na cor de destaque, bem clarinho.
    if (h.icone) |ic| {
        const li = pt.look(ctx, .popup_icon, .{});
        if (li.opacity > 0.01) {
            const fade = pt.Fade.begin(dl, li);
            const s: f32 = 32;
            const br: d.Rect = .{ .x = x, .y = cy - s / 2, .w = s, .h = s };
            const tinta = pt.colorOr(ctx, li.color, if (h.perigo) ctx.col(.danger) else ctx.col(.accent));
            if (!t) d.rect(dl, br, pt.colorOr(ctx, li.bg, tinta.alpha(0.15)), li.radius orelse @min(rad, 9));
            icone(dl, ic, br.x + s / 2, br.y + s / 2, tinta);
            fade.end();
            x += s + 12;
        }
    }
    const fecha_w: f32 = if (h.fechar != null) 30 + 8 else 0;
    const max_w = @max(r.right() - pad - fecha_w - h.direita - x, 24);
    const tf = ctx.ui.get(pt.weightOr(lh, if (t) .bold else .bold));
    const ts: f32 = 15.5;
    const ss: f32 = 12.5;
    const tcol = pt.colorOr(ctx, lh.color, if (h.perigo) ctx.col(.danger) else if (t) ctx.col(.accent) else ctx.col(.text));
    var fim = x;
    if (h.sub.len > 0) {
        const bloco = d.fontPx(ts) * 1.2 + 2 + d.fontPx(ss) * 1.2;
        const y0 = cy - bloco / 2;
        fim = @max(fim, x + d.textClipped(dl, tf, ts, x, y0, tcol, h.titulo, max_w));
        const sr: d.Rect = .{ .x = x, .y = y0 + d.fontPx(ts) * 1.2 + 2, .w = max_w, .h = d.fontPx(ss) * 1.2 };
        const sw = d.textClipped(dl, ctx.ui.get(.regular), ss, sr.x, sr.y, h.sub_cor orelse ctx.col(.muted), h.sub, max_w);
        fim = @max(fim, x + sw);
        // Cortado: a frase inteira na dica.
        if (d.width(ctx.ui.get(.regular), ss, h.sub) > max_w) d.tip(ctx, sr, h.sub, ctx.hovering(sr));
    } else {
        fim = x + d.textClipped(dl, tf, ts, x, cy - d.fontPx(ts) * 0.62, tcol, h.titulo, max_w);
    }
    var fechou = false;
    if (h.fechar) |f| {
        const xr: d.Rect = .{ .x = r.right() - pad + 6 - 30, .y = cy - 15, .w = 30, .h = 30 };
        fechou = botaoFechar(ctx, dl, xr, f);
    }
    // O divisor: a borda do cabeçalho, ou a da caixa bem suave.
    const div = pt.colorOr(ctx, lh.border, ctx.col(.border));
    const dw = if (lh.border != null) lh.border_width else 1;
    d.rect(dl, .{ .x = r.x + (if (t) @as(f32, 0) else 1), .y = r.y + hh - dw, .w = r.w - (if (t) @as(f32, 0) else 2), .h = dw }, div, 0);
    return .{ .y = r.y + hh + 12, .faixa = faixa, .fechou = fechou, .fim_texto = fim };
}

/// O X de fechar (ou `[x]` nos temas de texto), com o destaque do mouse e a dica do Esc.
pub fn botaoFechar(ctx: *d.Ctx, dl: *c.ImDrawList, xr: d.Rect, f: Fechar) bool {
    const hb = d.hit(ctx, f.id, xr);
    qa.mark(xr, "{s}", .{f.marca});
    const l = pt.look(ctx, .popup_close, .{ .hover = hb.hovered });
    const k = anim.to(anim.id("moldura-x", f.id), if (hb.hovered) 1 else 0, 26);
    const ink = pt.colorOr(ctx, l.color, ctx.col(.muted).mix(ctx.col(.text), k));
    if (tty(ctx)) {
        const font = ctx.mono.get(.bold);
        const fs = ctx.th.font_size - 1;
        const s = "[x]";
        if (hb.hovered) d.rect(dl, xr, pt.colorOr(ctx, l.bg, ctx.col(.accent)), 0);
        d.text(dl, font, fs, xr.x + (xr.w - d.width(font, fs, s)) / 2, d.centerY(xr, fs), if (hb.hovered and l.color == null) ctx.col(.accent_text) else ink, s);
    } else {
        const fundo = pt.colorOr(ctx, l.bg, ctx.col(.hover).mix(ctx.col(.text), 0.04));
        if (k > 0.01) d.rect(dl, xr, fundo.alpha(fundo.a * k), l.radius orelse @min(raio(ctx, .dialogo), 8));
        const cx = xr.x + xr.w / 2;
        const cy = xr.y + xr.h / 2;
        d.line(dl, cx - 4.5, cy - 4.5, cx + 4.5, cy + 4.5, ink, 1.7);
        d.line(dl, cx + 4.5, cy - 4.5, cx - 4.5, cy + 4.5, ink, 1.7);
    }
    d.tip(ctx, xr, i18n.tr("Fechar (Esc)", "Close (Esc)"), hb.hovered);
    return hb.clicked;
}

/// Caixa e cabeçalho de uma vez (o jeito mais comum).
pub fn dialogo(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, h: Cabecalho) Topo {
    caixa(ctx, dl, r, .dialogo);
    return cabecalho(ctx, dl, r, h);
}

// --- Botões --------------------------------------------------------------------------------

pub const Botao = enum {
    /// A ação principal (Salvar, Criar, Enviar): cheio na cor de destaque.
    primario,
    /// As outras (Cancelar, Fechar): discretas.
    secundario,
    /// Excluir, banir, sair: cheio em vermelho.
    perigo,
};

const botao_fs: f32 = 13.5;

/// A largura de um botão com `label` (os temas de texto põem os colchetes).
pub fn larguraBotao(ctx: *const d.Ctx, label: []const u8) f32 {
    if (tty(ctx)) return d.width(ctx.mono.get(.bold), ctx.th.font_size - 1, label) + d.width(ctx.mono.get(.bold), ctx.th.font_size - 1, "[  ]") + 8;
    return @max(d.width(ctx.ui.get(.semibold), botao_fs, label) + 32, 72);
}

/// Um botão. Apagado (`on` false) não reage. true: clicou.
pub fn botao(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, r: d.Rect, label: []const u8, tipo: Botao, on: bool) bool {
    const hb = d.hit(ctx, id, r);
    const hov = hb.hovered and on;
    const k = anim.to(anim.id("moldura-botao", id), if (hov) 1 else 0, 26);
    if (tty(ctx)) {
        // `[ Salvar ]`: o principal em destaque; com o mouse, invertido.
        const font = ctx.mono.get(.bold);
        const fs = ctx.th.font_size - 1;
        var buf: [96]u8 = undefined;
        const s = std.fmt.bufPrint(&buf, "[ {s} ]", .{d.utf8Prefix(label, 88)}) catch label;
        const base = switch (tipo) {
            .primario => ctx.col(.accent),
            .perigo => ctx.col(.danger),
            .secundario => ctx.col(.muted),
        };
        if (hov) d.rect(dl, r, base, 0);
        const ink = if (!on) ctx.col(.faint) else if (hov) (if (tipo == .secundario) ctx.col(.bg) else ctx.col(.accent_text)) else base;
        d.text(dl, font, fs, r.x + (r.w - d.width(font, fs, s)) / 2, d.centerY(r, fs), ink, s);
        return on and hb.clicked;
    }
    const rad = @min(raio(ctx, .dialogo), 9);
    const font = ctx.ui.get(.semibold);
    switch (tipo) {
        .primario => {
            const l = pt.look(ctx, .popup_button, .{ .hover = hov });
            const base = pt.colorOr(ctx, l.bg, ctx.col(.accent));
            const fill = if (!on) ctx.col(.hover).mix(ctx.col(.text), 0.03) else if (l.bg != null) base else base.mix(d.Rgba.white, 0.1 * k);
            d.rect(dl, r, fill, l.radius orelse rad);
            if (l.border) |e| d.border(dl, r, e.eval(ctx.th.tokenValues()), l.radius orelse rad, l.border_width);
            const ink = if (!on) ctx.col(.faint) else pt.colorOr(ctx, l.color, ctx.col(.accent_text));
            const f = ctx.ui.get(pt.weightOr(l, .semibold));
            d.text(dl, f, botao_fs, r.x + (r.w - d.width(f, botao_fs, label)) / 2, d.centerY(r, botao_fs), ink, label);
        },
        .perigo => {
            const base = ctx.col(.danger);
            d.rect(dl, r, if (!on) ctx.col(.hover) else base.mix(d.Rgba.black, 0.12 * k), rad);
            d.text(dl, font, botao_fs, r.x + (r.w - d.width(font, botao_fs, label)) / 2, d.centerY(r, botao_fs), if (on) d.Rgba.white else ctx.col(.faint), label);
        },
        .secundario => {
            const fill = ctx.col(.hover).mix(ctx.col(.text), 0.03 + 0.05 * k);
            d.rect(dl, r, fill, rad);
            d.border(dl, r, ctx.col(.border), rad, 1);
            d.text(dl, font, botao_fs, r.x + (r.w - d.width(font, botao_fs, label)) / 2, d.centerY(r, botao_fs), if (on) ctx.col(.text) else ctx.col(.faint), label);
        },
    }
    return on and hb.clicked;
}

// --- Rodapé ----------------------------------------------------------------------------------

/// O rodapé: a faixa de baixo com o divisor; os botões entram da direita para a esquerda
/// (o principal na ponta, como em todo diálogo do app).
pub const Rodape = struct {
    ctx: *d.Ctx,
    dl: *c.ImDrawList,
    faixa: d.Rect,
    /// Até onde os botões já ocuparam (da direita).
    x: f32,

    /// O próximo botão, à esquerda dos que já estão. true: clicou.
    pub fn botao(f: *Rodape, id: usize, marca: []const u8, label: []const u8, tipo: Botao, on: bool) bool {
        const bw = larguraBotao(f.ctx, label);
        const br: d.Rect = .{ .x = f.x - bw, .y = f.faixa.y + (f.faixa.h - botao_h) / 2, .w = bw, .h = botao_h };
        f.x = br.x - 8;
        qa.mark(br, "{s}", .{marca});
        return @This().desenha(f, id, br, label, tipo, on);
    }

    fn desenha(f: *Rodape, id: usize, br: d.Rect, label: []const u8, tipo: Botao, on: bool) bool {
        return @import("moldura.zig").botao(f.ctx, f.dl, id, br, label, tipo, on);
    }

    /// O que sobra à esquerda dos botões (um aviso, uma opção).
    pub fn sobra(f: *const Rodape) d.Rect {
        return .{ .x = f.faixa.x + pad, .y = f.faixa.y, .w = @max(f.x - f.faixa.x - pad - 4, 0), .h = f.faixa.h };
    }
};

/// O rodapé no pé de `r`, com `h` de altura (`rodape_h` para uma fileira de botões).
pub fn rodape(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, h: f32) Rodape {
    const faixa: d.Rect = .{ .x = r.x, .y = r.bottom() - h, .w = r.w, .h = h };
    const l = pt.look(ctx, .popup_footer, .{});
    const rad = raio(ctx, .dialogo);
    const t = tty(ctx);
    const bg = pt.colorOr(ctx, l.bg, if (t) d.Rgba.black.alpha(0) else ctx.col(.text).alpha(if (ctx.th.mode == .light) 0.025 else 0.03));
    d.rectFlags(dl, .{ .x = faixa.x + 1, .y = faixa.y, .w = faixa.w - 2, .h = faixa.h - 1 }, bg, @max(rad - 1, 0), c.ImDrawFlags_RoundCornersBottom);
    const lw = if (l.border != null) l.border_width else 1;
    d.rect(dl, .{ .x = faixa.x + 1, .y = faixa.y, .w = faixa.w - 2, .h = lw }, pt.colorOr(ctx, l.border, ctx.col(.border)), 0);
    return .{ .ctx = ctx, .dl = dl, .faixa = faixa, .x = faixa.right() - pad };
}

// --- Estado vazio --------------------------------------------------------------------------

pub const Acao = struct { id: usize, marca: []const u8, label: []const u8 };

pub const Vazio = struct {
    icone: ?Icone = null,
    titulo: []const u8,
    texto: []const u8 = "",
    /// Um botão que resolve (só se ele funciona de verdade).
    acao: ?Acao = null,
};

/// Quanto o estado vazio ocupa na largura `w`.
pub fn alturaVazio(ctx: *const d.Ctx, w: f32, v: Vazio) f32 {
    var h: f32 = 0;
    if (v.icone != null) h += 48 + 12;
    h += d.fontPx(14.5) * 1.3;
    if (v.texto.len > 0) h += 4 + linhas(ctx, w - 2 * pad, v.texto, null, 0, 0) * d.fontPx(12.5) * 1.4;
    if (v.acao != null) h += 14 + 32;
    return h + 8;
}

/// O vazio desenhado com cuidado no meio de `area`: o ícone num círculo suave, a frase, a
/// explicação centrada e, se houver, o botão que resolve. true: clicou nele.
pub fn vazio(ctx: *d.Ctx, dl: *c.ImDrawList, area: d.Rect, v: Vazio) bool {
    const t = tty(ctx);
    const h = alturaVazio(ctx, area.w, v);
    var y = area.y + @max((area.h - h) / 2, 0);
    const cx = area.x + area.w / 2;
    if (v.icone) |ic| {
        if (!t) d.circle(dl, cx, y + 24, 24, ctx.col(.accent).alpha(0.12));
        // Um pouco maior que o do cabeçalho: desenhado duas vezes mais grosso não fica bom,
        // então vai do tamanho de sempre no meio do círculo.
        icone(dl, ic, cx, y + 24, if (t) ctx.col(.muted) else ctx.col(.accent));
        y += 48 + 12;
    }
    const tf = ctx.ui.get(.semibold);
    const tw = @min(d.width(tf, 14.5, v.titulo), area.w - 2 * pad);
    _ = d.textClipped(dl, tf, 14.5, cx - tw / 2, y, ctx.col(.text), v.titulo, area.w - 2 * pad);
    y += d.fontPx(14.5) * 1.3;
    if (v.texto.len > 0) {
        y += 4;
        y += linhas(ctx, area.w - 2 * pad, v.texto, dl, cx, y) * d.fontPx(12.5) * 1.4;
    }
    if (v.acao) |a| {
        y += 14;
        const bw = larguraBotao(ctx, a.label);
        const br: d.Rect = .{ .x = cx - bw / 2, .y = y, .w = bw, .h = 32 };
        qa.mark(br, "{s}", .{a.marca});
        return botao(ctx, dl, a.id, br, a.label, .secundario, true);
    }
    return false;
}

/// A explicação quebrada por palavra e centrada, no máximo 3 linhas. Com `dl` null só conta
/// as linhas.
fn linhas(ctx: *const d.Ctx, max_w: f32, texto: []const u8, dl: ?*c.ImDrawList, cx: f32, y: f32) f32 {
    const font = ctx.ui.get(.regular);
    const fs: f32 = 12.5;
    const lh = d.fontPx(fs) * 1.4;
    const space = d.width(font, fs, " ");
    var n: f32 = 0;
    var start: ?usize = null;
    var end: usize = 0;
    var cur: f32 = 0;
    var it = std.mem.tokenizeAny(u8, texto, " \n");
    while (it.next()) |word| {
        const off = @intFromPtr(word.ptr) - @intFromPtr(texto.ptr);
        const ww = d.width(font, fs, word);
        if (start != null and cur + space + ww <= max_w) {
            end = off + word.len;
            cur += space + ww;
            continue;
        }
        if (start) |s| {
            if (n == 2) {
                // A terceira linha leva o resto, cortado.
                if (dl) |l| _ = d.textClipped(l, font, fs, cx - @min(d.width(font, fs, texto[s..]), max_w) / 2, y + n * lh, ctx.col(.muted), texto[s..], max_w);
                return 3;
            }
            if (dl) |l| _ = d.textClipped(l, font, fs, cx - @min(cur, max_w) / 2, y + n * lh, ctx.col(.muted), texto[s..end], max_w);
            n += 1;
        }
        start = off;
        end = off + word.len;
        cur = ww;
    }
    if (start) |s| {
        if (dl) |l| _ = d.textClipped(l, font, fs, cx - @min(cur, max_w) / 2, y + n * lh, ctx.col(.muted), texto[s..end], max_w);
        n += 1;
    }
    return n;
}
