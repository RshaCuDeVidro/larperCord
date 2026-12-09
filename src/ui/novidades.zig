//! O cartão "O que há de novo": aparece uma vez por versão, depois de entrar na conta
//! (core/novidades.zig decide quando e o que mostra), e abre de novo por Configurações →
//! Novidades ou → Atualizações. Um carrossel: a seção e o título, uma legenda de uma
//! linha, o clipe da página tocando em loop (WebP animado do site do projeto, baixado só
//! agora, net/novidades_net.zig), as setas, os pontinhos, "Ver tudo" (Configurações →
//! Novidades) e Fechar. A última página do cartão de uma versão é o changelog dela.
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
const forum = @import("forum.zig");
const servidor = @import("servidor.zig");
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

// --- Desenho ----------------------------------------------------------------------------

const pad: f32 = 24;
const head_h: f32 = 58;
const foot_h: f32 = 38;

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

    const k = anim.g(.popups).since(abriu_ms, 220);
    d.rect(dl, win, d.Rgba.black.alpha(0.55 * k), 0);
    var r = forum.dialogRect(ctx, 780, 640);
    r.y += (1 - k) * 14;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "whats-new", .{});
    const p = lista[pagina];
    qa.mark(r, "whats-new-page:{s}", .{p.id});

    // Cabeçalho: o mascote com o presente, o título, a seção e onde está; o X.
    const fam = ctx.ui;
    const x = r.x + pad;
    const wd = r.w - pad * 2;
    presente(ctx, dl, x + 22, r.y + pad + 20, 46);
    var tb: [96]u8 = undefined;
    const titulo = if (modo == .tour) i18n.tr("Boas-vindas ao larperCord", "Welcome to larperCord") else i18n.fmt(&tb, "O que há de novo na {s}", "What's new in {s}", .{atual_buf[0..atual_len]});
    const tx = x + 60;
    _ = d.textClipped(dl, fam.get(.bold), 19, tx, r.y + pad - 1, ctx.col(.text), titulo, wd - 60 - 40);
    var sb: [160]u8 = undefined;
    var ub: [96]u8 = undefined;
    var cb: [32]u8 = undefined;
    const lang = i18n.current();
    const secao_nome = if (m.secao(p.secao)) |s| s.nome.em(lang) else "";
    const conta = i18n.fmt(&cb, "{d} de {d}", "{d} of {d}", .{ pagina + 1, lista.len });
    const sub = if (secao_nome.len > 0) std.fmt.bufPrint(&sb, "{s}  ·  {s}", .{ d.upper(&ub, secao_nome), conta }) catch conta else conta;
    _ = d.textClipped(dl, fam.get(.semibold), 12, tx, r.y + pad + 27, ctx.col(.accent).mix(ctx.col(.text), 0.3), sub, wd - 60 - 40);

    const xr: d.Rect = .{ .x = r.right() - 46, .y = r.y + 14, .w = 32, .h = 32 };
    const xh = d.hit(ctx, 0x6F100, xr);
    qa.mark(xr, "whats-new-close", .{});
    d.tip(ctx, xr, i18n.tr("Fechar", "Close"), xh.hovered);
    if (xh.hovered) d.circle(dl, xr.x + 16, xr.y + 16, 15, ctx.col(.hover));
    const xc = if (xh.hovered) ctx.col(.text) else ctx.col(.muted);
    d.line(dl, xr.x + 10, xr.y + 10, xr.x + 22, xr.y + 22, xc, 1.8);
    d.line(dl, xr.x + 22, xr.y + 10, xr.x + 10, xr.y + 22, xc, 1.8);

    // O miolo da página, deslizando um pouco na troca (parado com "Reduzir movimento").
    const body: d.Rect = .{ .x = x, .y = r.y + pad + head_h - 8, .w = wd, .h = r.bottom() - pad - foot_h - 16 - (r.y + pad + head_h - 8) };
    const tk = if (mudou_ms == 0) 1 else anim.g(.popups).since(mudou_ms, 200);
    const dir: f32 = if (pagina >= anterior) 1 else -1;
    const dx = (1 - tk) * 28 * dir;
    const alpha = 0.35 + 0.65 * tk;
    c.ImDrawList_PushClipRect(dl, d.v(r.x + 1, body.y - 4), d.v(r.right() - 1, body.bottom() + 4), true);
    switch (p.tipo) {
        .clipe => paginaClipe(ctx, dl, m, p, .{ .x = body.x + dx, .y = body.y, .w = body.w, .h = body.h }, alpha, lang),
        .changelog => paginaChangelog(ctx, dl, p, .{ .x = body.x + dx, .y = body.y, .w = body.w, .h = body.h }, alpha, lang),
    }
    c.ImDrawList_PopClipRect(dl);
    // O clipe da próxima página já vem vindo (só com o cartão aberto, um de cada vez).
    if (pagina + 1 < lista.len and lista[pagina + 1].clipe.len > 0) _ = net.pedir(m.site, conteudo(), lista[pagina + 1].clipe, lang);

    // Rodapé: "Ver tudo", os pontinhos, Voltar e Próxima (Concluir na última).
    const fy = r.bottom() - pad - foot_h;
    const all_lbl = i18n.tr("Ver tudo", "See everything");
    const all_w = d.width(fam.get(.semibold), 14, all_lbl) + 28;
    const all_r: d.Rect = .{ .x = x, .y = fy, .w = all_w, .h = foot_h };
    qa.mark(all_r, "whats-new-all", .{});
    if (servidor.botaoEm(ctx, dl, 0x6F101, all_r, all_lbl, .suave, true)) {
        ctx.st.settings.page = .novidades;
        ctx.act(.open_settings);
        fechar();
        return;
    }
    const ultima = pagina + 1 == lista.len;
    const next_lbl = if (ultima) i18n.tr("Concluir", "Done") else i18n.tr("Próxima", "Next");
    const back_lbl = i18n.tr("Voltar", "Back");
    const next_w = @max(d.width(fam.get(.semibold), 14, next_lbl) + 32, 96);
    const back_w = d.width(fam.get(.semibold), 14, back_lbl) + 28;
    const next_r: d.Rect = .{ .x = r.right() - pad - next_w, .y = fy, .w = next_w, .h = foot_h };
    const back_r: d.Rect = .{ .x = next_r.x - 10 - back_w, .y = fy, .w = back_w, .h = foot_h };
    qa.mark(next_r, "whats-new-next", .{});
    var avancar = servidor.botaoEm(ctx, dl, 0x6F102, next_r, next_lbl, .primario, true);
    var voltar = false;
    if (pagina > 0) {
        qa.mark(back_r, "whats-new-back", .{});
        voltar = servidor.botaoEm(ctx, dl, 0x6F103, back_r, back_lbl, .suave, true);
    }
    pontinhos(ctx, dl, all_r.right() + 16, back_r.x - 16, fy + foot_h / 2);

    // Teclado: as setas e o Esc.
    if (c.ImGui_IsKeyPressed(c.ImGuiKey_RightArrow)) avancar = !ultima;
    if (c.ImGui_IsKeyPressed(c.ImGuiKey_LeftArrow)) voltar = pagina > 0;
    if (xh.clicked or c.ImGui_IsKeyPressed(c.ImGuiKey_Escape)) return fechar();
    if (avancar) {
        if (ultima) return fechar();
        irPara(pagina + 1, ctx.now_ms);
    } else if (voltar and pagina > 0) irPara(pagina - 1, ctx.now_ms);
}

/// Um pontinho por página entre `x0` e `x1` (clicar vai até ela). Sem espaço para todos:
/// só "3 / 20".
fn pontinhos(ctx: *d.Ctx, dl: *c.ImDrawList, x0: f32, x1: f32, cy: f32) void {
    const n = lista.len;
    if (n < 2) return;
    const passo: f32 = 14;
    const total = passo * @as(f32, @floatFromInt(n));
    if (total > x1 - x0) {
        var b: [24]u8 = undefined;
        const s = std.fmt.bufPrint(&b, "{d} / {d}", .{ pagina + 1, n }) catch return;
        const f = ctx.ui.get(.semibold);
        const w = d.width(f, 13, s);
        if (w < x1 - x0) d.text(dl, f, 13, x0 + (x1 - x0 - w) / 2, cy - d.fontPx(13) / 2, ctx.col(.muted), s);
        return;
    }
    var dx = x0 + (x1 - x0 - total) / 2;
    for (0..n) |i| {
        const hr: d.Rect = .{ .x = dx, .y = cy - 9, .w = passo, .h = 18 };
        const hb = d.hit(ctx, 0x6F200 + i, hr);
        qa.mark(hr, "whats-new-dot:{d}", .{i});
        const on = anim.g(.hover).to(anim.id("novidades-ponto", i), if (i == pagina) 1 else 0, 20);
        const raio: f32 = 3 + on * 1.5;
        const col = ctx.col(.faint).mix(ctx.col(.accent), on).mix(ctx.col(.text), if (hb.hovered and i != pagina) @as(f32, 0.3) else 0);
        d.circle(dl, dx + passo / 2, cy, raio, col);
        if (hb.clicked) irPara(i, ctx.now_ms);
        dx += passo;
    }
}

fn paginaClipe(ctx: *d.Ctx, dl: *c.ImDrawList, m: *const nov.Manifesto, p: nov.Pagina, box: d.Rect, alpha: f32, lang: []const u8) void {
    const fam = ctx.ui;
    // O texto embaixo; o clipe fica com o resto da altura.
    const titulo = p.titulo.em(lang);
    const legenda = p.legenda.em(lang);
    const tf = fam.get(.bold);
    const lf = fam.get(.regular);
    const th = inbox.wrapText(null, tf, 19, 0, 0, box.w, titulo, 2, ctx.col(.text));
    const lh = inbox.wrapText(null, lf, 14.5, 0, 0, box.w, legenda, 3, ctx.col(.muted));
    const text_h = th + 6 + lh;
    const clip_r: d.Rect = .{ .x = box.x, .y = box.y, .w = box.w, .h = @max(box.h - text_h - 18, 60) };
    clipe(ctx, dl, m, p, clip_r, alpha, lang);
    const ty = clip_r.bottom() + 16;
    _ = inbox.wrapText(dl, tf, 19, box.x, ty, box.w, titulo, 2, ctx.col(.text).alpha(alpha));
    _ = inbox.wrapText(dl, lf, 14.5, box.x, ty + th + 6, box.w, legenda, 3, ctx.col(.text).mix(ctx.col(.muted), 0.35).alpha(alpha));
    qa.mark(.{ .x = box.x, .y = ty, .w = box.w, .h = text_h }, "whats-new-text", .{});
}

/// O clipe da página no retângulo, inteiro e centrado; ou "carregando", ou o lugar dele
/// sem conexão.
fn clipe(ctx: *d.Ctx, dl: *c.ImDrawList, m: *const nov.Manifesto, p: nov.Pagina, r: d.Rect, alpha: f32, lang: []const u8) void {
    const radius = @max(ctx.th.radius + 2, 6);
    d.rect(dl, r, ctx.col(.bg).mix(ctx.col(.elevated), 0.55).alpha(alpha), radius);
    const estado = net.pedir(m.site, conteudo(), p.clipe, lang);
    switch (estado) {
        .pronto => {
            var pb: [520]u8 = undefined;
            var ub: [540]u8 = undefined;
            const path = net.caminho(&pb, conteudo(), p.clipe, lang) orelse return semClipe(ctx, dl, r, alpha, .falhou);
            const url = std.fmt.bufPrint(&ub, "file://{s}", .{path}) catch return semClipe(ctx, dl, r, alpha, .falhou);
            const scale = ctx.io.*.DisplayFramebufferScale.x;
            const play = !pausado and ctx.st.window_focused;
            switch (ctx.images.getClipEx(url, r.w * scale, r.h * scale, play)) {
                .ready => |t| {
                    const tw: f32 = @floatFromInt(@max(t.w, 1));
                    const th: f32 = @floatFromInt(@max(t.h, 1));
                    const k = @min(r.w / tw, r.h / th);
                    const ir: d.Rect = .{ .x = r.x + (r.w - tw * k) / 2, .y = r.y + (r.h - th * k) / 2, .w = tw * k, .h = th * k };
                    c.ImDrawList_AddImageRounded(dl, t.ref, d.v(ir.x, ir.y), d.v(ir.right(), ir.bottom()), d.v(0, 0), d.v(1, 1), d.Rgba.white.col(alpha), radius, 0);
                    d.border(dl, ir, ctx.col(.border).alpha(alpha), radius, 1);
                    qa.mark(ir, "whats-new-clip:ready", .{});
                    // Clicar pausa e toca; parado, um botão de tocar no meio.
                    const hb = d.hit(ctx, 0x6F300, ir);
                    if (hb.clicked) pausado = !pausado;
                    if (pausado) tocar(dl, ir, hb.hovered, alpha);
                    d.tip(ctx, ir, if (pausado) i18n.tr("Tocar", "Play") else i18n.tr("Pausar", "Pause"), hb.hovered);
                },
                .loading => carregando(ctx, dl, r, alpha),
                .failed => semClipe(ctx, dl, r, alpha, .falhou),
            }
        },
        .na_fila, .baixando => carregando(ctx, dl, r, alpha),
        .falhou, .nada => semClipe(ctx, dl, r, alpha, estado),
    }
}

fn tocar(dl: *c.ImDrawList, r: d.Rect, hovered: bool, alpha: f32) void {
    const cx = r.x + r.w / 2;
    const cy = r.y + r.h / 2;
    d.circle(dl, cx, cy, 28, d.Rgba.black.alpha((if (hovered) @as(f32, 0.7) else 0.55) * alpha));
    c.ImDrawList_AddTriangleFilled(dl, d.v(cx - 8, cy - 12), d.v(cx - 8, cy + 12), d.v(cx + 13, cy), d.Rgba.white.col(alpha));
}

fn carregando(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, alpha: f32) void {
    const cx = r.x + r.w / 2;
    const cy = r.y + r.h / 2 - 10;
    const t = @as(f32, @floatFromInt(@mod(ctx.now_ms, 100_000))) / 1000.0;
    c.ImDrawList_PathArcTo(dl, d.v(cx, cy), 12, t * 5, t * 5 + 4.2, 24);
    c.ImDrawList_PathStroke(dl, ctx.col(.muted).alpha(alpha).u(), 2.4, 0);
    const s = i18n.tr("Carregando o clipe…", "Loading the clip…");
    const f = ctx.ui.get(.medium);
    d.text(dl, f, 13, cx - d.width(f, 13, s) / 2, cy + 22, ctx.col(.muted).alpha(alpha), s);
    qa.mark(r, "whats-new-clip:loading", .{});
    anim.every(50);
}

/// O lugar do clipe sem ele: um filme desenhado e o motivo.
fn semClipe(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, alpha: f32, estado: net.Estado) void {
    _ = estado;
    const cx = r.x + r.w / 2;
    const cy = r.y + r.h / 2 - 12;
    const ink = ctx.col(.faint).alpha(alpha);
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
    _ = d.textClipped(dl, f, 13, cx - w / 2, fr.bottom() + 14, ctx.col(.muted).alpha(alpha), s, r.w - 24);
    qa.mark(r, "whats-new-clip:offline", .{});
}

/// A página do changelog: o título e a legenda dela, e a lista da versão rolando por
/// dentro (a mesma de Configurações → Novidades).
fn paginaChangelog(ctx: *d.Ctx, dl: *c.ImDrawList, p: nov.Pagina, box: d.Rect, alpha: f32, lang: []const u8) void {
    const fam = ctx.ui;
    var tb: [96]u8 = undefined;
    const titulo = if (p.titulo.pares.len > 0) p.titulo.em(lang) else i18n.fmt(&tb, "O que há de novo na {s}", "What's new in {s}", .{conteudo()});
    const legenda = p.legenda.em(lang);
    var y = box.y;
    y += inbox.wrapText(dl, fam.get(.bold), 19, box.x, y, box.w, titulo, 2, ctx.col(.text).alpha(alpha));
    if (legenda.len > 0) y += 4 + inbox.wrapText(dl, fam.get(.regular), 14.5, box.x, y + 4, box.w, legenda, 2, ctx.col(.text).mix(ctx.col(.muted), 0.35).alpha(alpha));
    y += 12;
    const lr: d.Rect = .{ .x = box.x - 6, .y = y, .w = box.w + 12, .h = box.bottom() - y };
    d.rect(dl, lr, ctx.col(.bg).mix(ctx.col(.elevated), 0.4).alpha(alpha), @max(ctx.th.radius + 2, 6));
    qa.mark(lr, "whats-new-changelog", .{});
    const inner_w = lr.w - 36;
    const h = settings_update.corpoVersao(ctx, null, conteudo(), 0, 0, inner_w) orelse {
        const s = i18n.tr("A lista completa está em Configurações → Novidades.", "The full list is in Settings → What's new.");
        _ = inbox.wrapText(dl, fam.get(.regular), 14, lr.x + 18, lr.y + 16, inner_w, s, 3, ctx.col(.muted).alpha(alpha));
        return;
    };
    const cdl = d.beginRegion(ctx, "##novidades-changelog", lr.inset(2, 2), 0);
    const saved = ctx.dl;
    ctx.dl = cdl;
    defer ctx.dl = saved;
    const o = c.ImGui_GetCursorScreenPos();
    _ = settings_update.corpoVersao(ctx, cdl, conteudo(), o.x + 16, o.y + 14, inner_w);
    d.endRegion(ctx, o.y + 14 + h + 16, o.x);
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
