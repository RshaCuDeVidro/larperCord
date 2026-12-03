//! Configurações → Recursos: o catálogo do que dá para ligar e desligar, com busca,
//! em cartões por área (a lista é ui/recursos_lista.zig). O interruptor de cada cartão
//! é a própria configuração do recurso, a mesma da página dele: mudar aqui é mudar lá.
//! "Ajustar…" abre a página onde ficam as outras opções e faz a opção piscar.
//!
//! Nada aqui roda fora desta página: sem a página aberta, nem a busca existe.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const inbox = @import("inbox.zig");
const icons = @import("icons.zig");
const lista = @import("recursos_lista.zig");
const S = @import("settings_state.zig");
const version = @import("../core/version.zig");
const busca_imagem = @import("../core/busca_imagem.zig");
const iniciar = @import("../platform/iniciar.zig");

var query: [96:0]u8 = @splat(0);

/// Ids dos cliques desta página (fora da faixa do `Page.id`, que começa do 1 e vai
/// até uns poucos por página).
const id_base: usize = 0xD7000;

/// `p` é a página das configurações (settings.zig).
pub fn draw(p: anytype) void {
    const ctx = p.ctx;
    p.title(i18n.tr("Recursos", "Features"));
    para(p, i18n.tr(
        "Os recursos do app que dá para ligar e desligar, num lugar só. Cada interruptor é a mesma opção da página dele; Ajustar… abre essa página.",
        "The app's optional features in one place. Each switch is the same option as on its own page; Adjust… opens that page.",
    ), .muted);
    p.y += 4;
    searchBox(p);
    const q = std.mem.sliceTo(&query, 0);

    var shown: usize = 0;
    for (lista.areas) |a| {
        var any = false;
        for (lista.lista, 0..) |r, i| {
            if (r.area != a.area) continue;
            const name = i18n.tr(r.pt, r.en);
            const desc = i18n.tr(r.desc_pt, r.desc_en);
            if (!lista.matches(r, name, desc, q)) continue;
            if (!any) p.heading(i18n.tr(a.pt, a.en));
            any = true;
            card(p, r, i, name, desc);
            shown += 1;
        }
    }
    if (shown == 0) {
        var nb: [200]u8 = undefined;
        para(p, i18n.fmt(&nb, "Nenhum recurso com \"{s}\".", "No feature matches \"{s}\".", .{q}), .faint);
    }
    _ = ctx;
}

const Tone = enum { muted, faint };

fn para(p: anytype, text: []const u8, tone: Tone) void {
    const ctx = p.ctx;
    const h = inbox.wrapText(p.dl, p.font(.regular), 13.5, p.x, p.y, p.w, text, 6, if (tone == .muted) ctx.col(.muted) else ctx.col(.faint));
    p.markText(.{ .x = p.x, .y = p.y, .w = p.w, .h = h });
    p.y += h + 8;
}

fn searchBox(p: anytype) void {
    const ctx = p.ctx;
    const sb: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = 36 };
    qa.mark(sb, "features-search", .{});
    d.rect(p.dl, sb, ctx.col(.rail).mix(ctx.col(.elevated), 0.3), ctx.th.radius);
    d.border(p.dl, sb, ctx.col(.border), ctx.th.radius, 1);
    icons.search(p.dl, sb.x + 18, sb.y + 18, ctx.col(.faint).u());
    const fs: f32 = 14;
    c.ImGui_PushFontFloat(p.font(.regular), fs * d.text_scale);
    c.ImGui_PushStyleColorImVec4(c.ImGuiCol_FrameBg, .{ .x = 0, .y = 0, .z = 0, .w = 0 });
    c.ImGui_SetCursorScreenPos(d.v(sb.x + 32, sb.y + 7));
    c.ImGui_SetNextItemWidth(sb.w - 40);
    _ = c.ImGui_InputTextWithHint("##features-q", i18n.trZ("Buscar recursos", "Search features").ptr, &query, query.len, 0);
    c.ImGui_PopStyleColor();
    c.ImGui_PopFont();
    p.y += sb.h + 12;
}

fn card(p: anytype, r: lista.Recurso, i: usize, name: []const u8, desc: []const u8) void {
    const ctx = p.ctx;
    const s = &ctx.st.settings;
    const dl = p.dl;
    const pad: f32 = 14;
    const x = p.x + pad;
    const w = p.w - 2 * pad;
    const top = p.y;
    var y = top + 12;
    const on = if (r.externo) |e| externoOn(ctx, e) else lista.isOn(s, i);

    c.ImDrawList_ChannelsSplit(dl, 2);
    c.ImDrawList_ChannelsSetCurrent(dl, 1);

    // Linha de cima: nome, o selo de novo e o interruptor (ou "sempre ligado").
    const tem_chave = r.setting != null or r.externo != null;
    const right_w: f32 = if (tem_chave) 40 else @min(w * 0.4, d.width(p.font(.medium), 12.5, alwaysOn()) + 4);
    const sw_x = x + w - right_w;
    const title_room = sw_x - x - 12;
    var badge_w: f32 = 0;
    const new_label = i18n.tr("Novo", "New");
    if (lista.isNew(r, version.number)) badge_w = d.width(p.font(.bold), 11, new_label) + 14 + 8;
    const name_w = d.textClipped(dl, p.font(.semibold), 16, x, y, ctx.col(.text), name, @max(title_room - badge_w, 40));
    if (d.width(p.font(.semibold), 16, name) > title_room - badge_w) @import("settings.zig").noteOverflow(name);
    if (badge_w > 0) {
        const br: d.Rect = .{ .x = x + name_w + 8, .y = y + 1, .w = badge_w - 8, .h = 18 };
        d.rect(dl, br, ctx.col(.accent), 9);
        d.text(dl, p.font(.bold), 11, br.x + 7, d.centerY(br, 11), ctx.col(.accent_text), new_label);
        qa.mark(br, "feature-new:{s}", .{r.id});
    }
    if (tem_chave) {
        switchButton(p, sw_x, y, i, on);
    } else {
        const t = alwaysOn();
        _ = d.textClipped(dl, p.font(.medium), 12.5, sw_x, y + 3, ctx.col(.faint), t, right_w);
    }
    y += 26;

    // A frase.
    y += inbox.wrapText(dl, p.font(.regular), 13.5, x, y, w, desc, 4, ctx.col(.muted)) + 6;

    // Opções que moram no cartão: o site da busca de imagens.
    if (std.mem.eql(u8, r.id, "busca-imagem") and on) {
        const save_x = p.x;
        const save_w = p.w;
        p.x = x;
        p.w = w;
        p.y = y;
        p.segmented(&busca_imagem.names, &s.image_search_engine);
        y = p.y - 8;
        p.x = save_x;
        p.w = save_w;
    }

    // "Ajustar…": a página onde ficam as outras opções.
    if (r.page) |pg| {
        const label = i18n.tr("Ajustar…", "Adjust…");
        const lw = d.width(p.font(.medium), 13, label);
        const lr: d.Rect = .{ .x = x - 4, .y = y, .w = lw + 8, .h = 22 };
        const hb = d.hit(ctx, id_base + i * 8 + 1, lr);
        qa.mark(lr, "feature-adjust:{s}", .{r.id});
        const col = if (hb.hovered) ctx.col(.text) else ctx.col(.link);
        d.text(dl, p.font(.medium), 13, x, d.centerY(lr, 13), col, label);
        if (hb.hovered) d.line(dl, x, lr.bottom() - 3, x + lw, lr.bottom() - 3, col, 1);
        d.tip(ctx, lr, pageName(pg), hb.hovered);
        if (hb.clicked) @import("settings.zig").jumpTo(ctx, pg, lista.field_index[i]);
        y += 26;
    }

    const box: d.Rect = .{ .x = p.x, .y = top, .w = p.w, .h = y + 6 - top };
    c.ImDrawList_ChannelsSetCurrent(dl, 0);
    const rad = @max(ctx.th.radius, 6);
    d.rect(dl, box, ctx.col(.rail).mix(ctx.col(.elevated), 0.35).alpha(if (on) 0.8 else 0.45), rad);
    d.border(dl, box, ctx.col(.border), rad, 1);
    c.ImDrawList_ChannelsMerge(dl);
    qa.mark(box, "feature-card:{s}", .{r.id});
    p.y = box.bottom() + 10;
}

fn alwaysOn() []const u8 {
    return i18n.tr("Sempre ligado", "Always on");
}

fn switchButton(p: anytype, x: f32, y: f32, i: usize, on_now: bool) void {
    const ctx = p.ctx;
    const dl = p.dl;
    const sw: d.Rect = .{ .x = x, .y = y, .w = 40, .h = 24 };
    const id = id_base + i * 8;
    const hb = d.hit(ctx, id, sw);
    qa.mark(sw, "toggle:feature:{s}", .{lista.lista[i].id});
    const on = anim.to(anim.id("feature-sw", id), if (on_now) 1 else 0, 22);
    d.rect(dl, sw, ctx.col(.faint).mix(ctx.col(.accent), on), 12);
    const kx = sw.x + 12 + on * 16;
    d.circle(dl, kx, sw.y + 12, 9, d.Rgba.white);
    const ink = ctx.col(.faint).mix(ctx.col(.accent), on);
    if (on > 0.5) {
        d.line(dl, kx - 4, sw.y + 12, kx - 1, sw.y + 15, ink, 2);
        d.line(dl, kx - 1, sw.y + 15, kx + 4, sw.y + 9, ink, 2);
    } else {
        d.line(dl, kx - 3, sw.y + 9, kx + 3, sw.y + 15, ink, 2);
        d.line(dl, kx + 3, sw.y + 9, kx - 3, sw.y + 15, ink, 2);
    }
    d.tip(ctx, sw, if (on_now) i18n.tr("Desligar", "Turn off") else i18n.tr("Ligar", "Turn on"), hb.hovered);
    if (hb.clicked) {
        if (lista.lista[i].externo) |e| externoSet(ctx, e, !on_now) else lista.set(&ctx.st.settings, i, !on_now);
    }
}

/// Os recursos ligados fora das configurações: o estado de verdade, lido de onde ele mora.
fn externoOn(ctx: *d.Ctx, e: lista.Externo) bool {
    return switch (e) {
        .iniciar_com_sistema => iniciar.estado(ctx.now_ms).ligado,
    };
}

fn externoSet(ctx: *d.Ctx, e: lista.Externo, on: bool) void {
    switch (e) {
        .iniciar_com_sistema => @import("settings_sistema.zig").aplicar(ctx, .{ .ligado = on, .escondido = iniciar.estado(ctx.now_ms).escondido }),
    }
}

/// O nome da página de destino (a dica do "Ajustar…"), o mesmo do menu da esquerda.
fn pageName(pg: S.Page) []const u8 {
    for (@import("settings.zig").sections) |sec| for (sec.items) |it| {
        if (it.page == pg) return i18n.tr(it.label, it.label_en);
    };
    return "";
}
