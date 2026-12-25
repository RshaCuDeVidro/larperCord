//! `guild-bar`: a barra de servidores.
//!   orientation = vertical | horizontal   (padrão: pelo formato do espaço)
//!   shape       = circle | squircle | square | text
//!   size        = tamanho do ícone (48)
//!   labels      = mostra o nome ao lado do ícone (horizontal)
//!   home        = mostra o logo no começo (#true)
//!   icon-style  = fill | soft | outline   (como pintar o ícone do servidor)
const std = @import("std");
const c = @import("c");
const kdl = @import("../theme/kdl.zig");
const d = @import("draw.zig");
const mascote_pet = @import("mascote_pet.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const w = @import("widgets.zig");
const types = @import("../core/types.zig");
const i18n = @import("i18n.zig");
const icons = @import("icons.zig");
const pastas_ui = @import("pastas.zig");
const contadores = @import("contadores.zig");
const cartao_servidor = @import("cartao_servidor.zig");
const parts = @import("parts.zig");
const dm_order = @import("../core/dm_order.zig");
const dm_nao_lidas = @import("../core/dm_nao_lidas.zig");

pub fn draw(ctx: *d.Ctx, n: *const kdl.Node, r: d.Rect) void {
    icon_style = std.meta.stringToEnum(IconStyle, d.pstr(n, "icon-style", "fill")) orelse .fill;
    juntarDms(ctx);
    show_indicators = d.pflag(n, "indicators", true);
    const horizontal = if (n.str("orientation")) |o| std.mem.eql(u8, o, "horizontal") else r.w > r.h;
    const shape_s = d.pstr(n, "shape", "circle");
    if (std.mem.eql(u8, shape_s, "text")) return textTabs(ctx, n, r);
    const variant = d.pstr(n, "variant", "bar");
    if (std.mem.eql(u8, variant, "dock")) return dock(ctx, n, r, w.shapeOf(shape_s));
    if (std.mem.eql(u8, variant, "list")) return list(ctx, n, r, w.shapeOf(shape_s));
    if (horizontal) horizontalBar(ctx, n, r, w.shapeOf(shape_s)) else verticalBar(ctx, n, r, w.shapeOf(shape_s));
}

const Store = @import("../core/store.zig").Store;

// --- As DMs não lidas embaixo do botão das mensagens diretas ----------------------------
// Como no Discord: a foto de cada conversa não lida (a mais recente em cima), com o número
// dela, e o total no selo do botão. Clicar abre a conversa. A parte `guild-bar.dm` do tema
// esconde (opacity=0) ou põe um anel (border) nas fotos.

/// No máximo quantas aparecem: na barra em pé e na lista, e deitada (onde o espaço é dos
/// servidores).
const max_dm_pe = 5;
const max_dm_deitada = 3;
var dm_buf: [max_dm_pe]dm_nao_lidas.Entrada = undefined;
var dm_res: dm_nao_lidas.Resumo = .{};

/// As não lidas deste quadro (core/dm_nao_lidas.zig).
fn juntarDms(ctx: *d.Ctx) void {
    var p: dm_nao_lidas.Pilha = .{ .out = &dm_buf };
    for (ctx.store.channelsOf(0)) |id| {
        const cs = ctx.store.channel(id) orelse continue;
        if (!dm_order.isDm(&cs.info)) continue;
        p.add(.{
            .id = id,
            .unread = cs.info.unread,
            .pings = ctx.st.filtros.count(id),
            .muted = ctx.st.muted_channels.contains(id),
            .request = cs.info.request != .none,
            .last = cs.info.last_message,
        });
    }
    dm_res = p.r;
}

/// O selo do botão das mensagens diretas: a soma das não lidas.
fn dmTotal() u16 {
    return @intCast(@min(dm_res.total, 999));
}

/// As que aparecem na barra (nenhuma se o tema esconde a parte).
fn dmsNaBarra(ctx: *const d.Ctx, cap: usize) []const dm_nao_lidas.Entrada {
    if (parts.look(ctx, .guild_bar_dm, .{}).opacity <= 0.01) return &.{};
    return dm_buf[0..@min(dm_res.n, cap)];
}

/// O nome da conversa (o grupo, ou quem está do outro lado).
fn dmNome(ctx: *const d.Ctx, cs: anytype) []const u8 {
    if (cs.info.group) return cs.info.name;
    if (ctx.store.user(cs.info.recipient)) |u| return u.name;
    return "?";
}

/// Botão direito numa delas: o menu da conversa (do grupo, ou o da pessoa).
fn dmMenu(ctx: *d.Ctx, cs: anytype) void {
    if (cs.info.group)
        ctx.popup(.{ .menu = .{ .kind = .channel, .id = cs.info.id, .x = ctx.mouse.x, .y = ctx.mouse.y } })
    else
        ctx.popup(.{ .menu = .{ .kind = .user, .id = cs.info.recipient, .x = ctx.mouse.x, .y = ctx.mouse.y } });
}

/// A foto de uma conversa não lida em `ir` (quadrado), com o selo e a dica.
fn dmFace(ctx: *d.Ctx, dl: *c.ImDrawList, e: dm_nao_lidas.Entrada, ir: d.Rect, ind: Indicator) void {
    const cs = ctx.store.channel(e.id) orelse return;
    const hb = d.hit(ctx, @truncate(e.id *% 0x9E3779B1 +% 0x6D00), ir);
    qa.mark(ir, "rail-dm:{d}", .{e.id});
    const pst: parts.States = .{ .hover = hb.hovered };
    const l = parts.look(ctx, .guild_bar_dm, pst);
    parts.mark(ir, .guild_bar_dm, pst);
    if (hb.clicked) ctx.act(.{ .select_channel = e.id });
    if (hb.right) dmMenu(ctx, cs);
    const fade = parts.Fade.begin(dl, l);
    defer fade.end();
    // Sempre do mesmo tamanho: a foto é pedida num tamanho só (um tamanho novo a cada quadro
    // seria um pedido novo ao cache).
    const s = ir.w;
    const cx = ir.x + ir.w / 2;
    const cy = ir.y + ir.h / 2;
    if (cs.info.group) @import("comp_channels.zig").groupIcon(ctx, dl, &cs.info, cx, cy, s) else w.avatar(ctx, dl, cx, cy, s, cs.info.recipient, .circle, null, 1);
    if (hb.hovered and l.border == null) c.ImDrawList_AddCircleEx(dl, d.v(cx, cy), s / 2 + 2.5, ctx.col(.text).alpha(0.25).u(), 0, 1.5, 0);
    parts.border(ctx, dl, l, .{ .x = cx - s / 2, .y = cy - s / 2, .w = s, .h = s }, s / 2);
    badge(ctx, dl, ir.right() + 2, ir.bottom() - 16, e.count, anim.id("badge-dm", e.id));
    const name = dmNome(ctx, cs);
    switch (ind) {
        .left => tooltip(ctx, @truncate(e.id *% 0x85EBCA6B +% 0x6E00), ir.right() + 14, cy, name, hb.hovered),
        .bottom => d.tip(ctx, ir, name, hb.hovered),
    }
}

/// A pilha em pé, embaixo do botão. Devolve o y depois dela.
fn dmStack(ctx: *d.Ctx, dl: *c.ImDrawList, cx: f32, y_in: f32, size: f32, step: f32) f32 {
    var y = y_in;
    for (dmsNaBarra(ctx, max_dm_pe)) |e| {
        dmFace(ctx, dl, e, .{ .x = cx - size / 2, .y = y, .w = size, .h = size }, .left);
        y += step;
    }
    return y;
}

/// Servidores na ordem da barra, sem pastas (para os formatos que não as mostram).
fn flatOrder(ctx: *d.Ctx, out: []*types.Guild) []*types.Guild {
    var items: [256]Store.RailItem = undefined;
    var n: usize = 0;
    for (ctx.store.railOrder(&items)) |it| switch (it) {
        .guild => |g| if (n < out.len) {
            out[n] = g;
            n += 1;
        },
        .folder => |f| for (f.guilds) |gid| if (ctx.store.guild(gid)) |g| if (n < out.len) {
            out[n] = g;
            n += 1;
        },
    };
    return out[0..n];
}

/// Índice estável de um servidor (para os IDs de animação e clique).
fn indexOf(ctx: *d.Ctx, g: *const types.Guild) usize {
    return (@intFromPtr(g) - @intFromPtr(ctx.store.guilds.items.ptr)) / @sizeOf(types.Guild);
}

/// Pasta: fechada mostra os ícones em miniatura; aberta, os servidores
/// embaixo dela numa faixa com a cor da pasta.
fn folder(ctx: *d.Ctx, dl: *c.ImDrawList, f: *const types.GuildFolder, cx: f32, y_in: f32, size: f32, shape: w.Shape, bar: d.Rect, step: f32) f32 {
    var y = y_in;
    const open = ctx.st.open_folders.contains(f.id);
    const ir: d.Rect = .{ .x = cx - size / 2, .y = y, .w = size, .h = size };
    const hb = d.hit(ctx, @truncate(f.id *% 7 +% 5000), ir);
    qa.mark(ir, "folder:{d}", .{f.id});
    pastas_ui.slot(.{ .item = .{ .folder = f.id }, .rect = ir, .open = open }, hb);
    if (pastas_ui.clicked(hb)) {
        if (open) _ = ctx.st.open_folders.remove(f.id) else ctx.st.open_folders.put(ctx.st.gpa, f.id, {}) catch {};
    }
    if (hb.right) ctx.popup(.{ .menu = .{ .kind = .folder, .id = f.id, .x = ctx.mouse.x, .y = ctx.mouse.y } });
    const fcol = if (f.color != 0) d.Rgba.hex(f.color) else ctx.col(.accent);
    const radius = w.shapeRadius(shape, size);
    var mentions: u32 = 0;
    var unread = false;
    var selected = false;
    for (f.guilds) |gid| if (ctx.store.guild(gid)) |g| {
        mentions += g.mentions;
        unread = unread or g.unread;
        selected = selected or ctx.st.guild == g.id;
    };
    const k = anim.to(anim.id("folder", @truncate(f.id)), if (open) 1 else 0, 18);
    if (open or k > 0.01) {
        // Faixa atrás dos servidores da pasta aberta.
        var count: f32 = 0;
        for (f.guilds) |gid| {
            if (ctx.store.guild(gid) != null) count += 1;
        }
        const band: d.Rect = .{ .x = ir.x - 4, .y = ir.y - 4, .w = size + 8, .h = size + 8 + count * step * k };
        d.rect(dl, band, fcol.alpha(0.16 * k), radius + 4);
    }
    if (open) {
        d.rect(dl, ir, fcol.alpha(if (hb.hovered) 0.4 else 0.28), radius);
        folderGlyph(dl, cx, y + size / 2, size * 0.42, fcol.mix(d.Rgba.white, 0.2));
    } else {
        d.rect(dl, ir, fcol.alpha(if (hb.hovered) 0.32 else 0.2), radius);
        // Até 4 ícones pequenos, 2×2.
        const ms = size * 0.36;
        const off = ms / 2 + 2;
        for (f.guilds[0..@min(f.guilds.len, 4)], 0..) |gid, i| {
            const g = ctx.store.guild(gid) orelse continue;
            const mx = cx + (if (i % 2 == 0) -off else off);
            const my = y + size / 2 + (if (i / 2 == 0) -off else off);
            glyph(ctx, dl, g, mx, my, ms, shape, false);
        }
        badge(ctx, dl, ir.right() + 2, ir.bottom() - 16, @intCast(@min(mentions, 999)), anim.id("badge-f", f.id));
    }
    const pill: f32 = if (selected and !open) size * 0.83 else if (hb.hovered) size * 0.42 else if (unread and !open) 8 else 0;
    const pk = anim.g(.navegacao).glide(anim.id("f-pill", @truncate(f.id)), pill, 18);
    if (pk > 0.5) d.rectFlags(dl, .{ .x = bar.x, .y = y + size / 2 - pk / 2, .w = 4, .h = pk }, ctx.col(.text), 4, c.ImDrawFlags_RoundRight);
    if (isDragged(.{ .folder = f.id })) d.rect(dl, ir, ctx.col(.rail).alpha(0.6), radius);
    var lb: [128]u8 = undefined;
    tooltip(ctx, @truncate(f.id *% 13 +% 7000), ir.right() + 14, y + size / 2, pastas_ui.folderLabel(ctx, f, &lb), hb.hovered and pastas_ui.dragged() == null);
    y += step;
    if (open) for (f.guilds) |gid| if (ctx.store.guild(gid)) |g| {
        icon(ctx, dl, .{ .g = g, .i = indexOf(ctx, g), .parent = f.id }, cx, y, size, shape, .left, bar);
        y += step;
    };
    return y;
}

/// A coisa da barra que está sendo arrastada (fica apagada no lugar).
fn isDragged(it: @import("../core/pastas.zig").Item) bool {
    const dg = pastas_ui.dragged() orelse return false;
    return std.meta.eql(dg.item, it);
}

/// O que está sendo arrastado, junto do mouse, por cima de tudo.
fn dragGhost(ctx: *d.Ctx, size: f32, shape: w.Shape) void {
    const dg = pastas_ui.dragged() orelse return;
    const fg = ctx.fg;
    const s = size * 0.8;
    const cx = ctx.mouse.x + s * 0.3;
    const cy = ctx.mouse.y + s * 0.3;
    switch (dg.item) {
        .guild => |gid| if (ctx.store.guild(gid)) |g| glyph(ctx, fg, g, cx, cy, s, shape, true),
        .folder => |fid| if (ctx.store.folderById(fid)) |f| {
            const fcol = if (f.color != 0) d.Rgba.hex(f.color) else ctx.col(.accent);
            const r: d.Rect = .{ .x = cx - s / 2, .y = cy - s / 2, .w = s, .h = s };
            d.rect(fg, r, ctx.col(.elevated), w.shapeRadius(shape, s));
            d.rect(fg, r, fcol.alpha(0.35), w.shapeRadius(shape, s));
            folderGlyph(fg, cx, cy, s * 0.42, fcol.mix(d.Rgba.white, 0.2));
        },
    }
}

/// A pasta onde o servidor está (para as barras que não mostram pastas).
fn parentOf(ctx: *d.Ctx, g: *const types.Guild) u64 {
    return ctx.store.folderOf(g.id);
}

fn folderGlyph(dl: *c.ImDrawList, cx: f32, cy: f32, s: f32, col: d.Rgba) void {
    d.rect(dl, .{ .x = cx - s, .y = cy - s * 0.55, .w = s * 0.9, .h = s * 0.4 }, col, s * 0.15);
    d.rect(dl, .{ .x = cx - s, .y = cy - s * 0.35, .w = s * 2, .h = s * 1.2 }, col, s * 0.2);
}

/// Este quadro desenha também os servidores rolados para fora: arrastando (os lugares de
/// todos contam), e de tempos em tempos, para a imagem deles não ser solta por falta de uso
/// (images.idle_ms) e aparecer sem piscar quando a barra rolar.
var todos = true;
var todos_ms: i64 = std.math.minInt(i64) / 2;
const todos_cada_ms = @import("images.zig").idle_ms / 3;

fn verticalBar(ctx: *d.Ctx, n: *const kdl.Node, r: d.Rect, shape: w.Shape) void {
    todos = pastas_ui.dragged() != null or ctx.now_ms - todos_ms >= todos_cada_ms or ctx.now_ms < todos_ms;
    if (todos) todos_ms = ctx.now_ms;
    const size = d.pnum(n, "size", 48);
    const step = size + 8;
    const dl = d.beginRegion(ctx, "##guilds", r, c.ImGuiWindowFlags_NoScrollbar);
    const o = c.ImGui_GetCursorScreenPos();
    var y = o.y + 12;
    const cx = r.x + r.w / 2;
    pastas_ui.begin(.vertical, false, r);

    if (d.pflag(n, "home", true)) {
        icon(ctx, dl, null, cx, y, size, shape, .left, r);
        y += step;
        // As conversas não lidas, como no Discord, antes da linha dos servidores.
        y = dmStack(ctx, dl, cx, y, size, step);
        d.rect(dl, .{ .x = cx - size * 0.25, .y = y - 4, .w = size * 0.5, .h = 2 }, ctx.col(.text).alpha(0.08), 1);
        y += 6;
        // Amigos online e servidores, embaixo das mensagens diretas (ui/contadores.zig).
        y = contadores.railStack(ctx, dl, cx, y, r);
    }
    var items: [256]Store.RailItem = undefined;
    for (ctx.store.railOrder(&items)) |it| switch (it) {
        .guild => |g| {
            icon(ctx, dl, .{ .g = g, .i = indexOf(ctx, g) }, cx, y, size, shape, .left, r);
            y += step;
        },
        .folder => |f| y = folder(ctx, dl, f, cx, y, size, shape, r, step),
    };
    // Entrar em outro servidor, como no Discord.
    const add_r: d.Rect = .{ .x = cx - size / 2, .y = y, .w = size, .h = size };
    const add_h = d.hit(ctx, 0x7f00, add_r);
    qa.mark(add_r, "guild-join", .{});
    d.rect(dl, add_r, if (add_h.hovered) ctx.col(.accent) else ctx.col(.text).alpha(0.07), w.shapeRadius(shape, size));
    icons.plus(dl, cx, y + size / 2, size * 0.2, (if (add_h.hovered) ctx.col(.accent_text) else ctx.col(.muted)).u());
    tooltip(ctx, 0x7f01, add_r.right() + 14, y + size / 2, i18n.tr("Adicionar um servidor", "Add a Server"), add_h.hovered);
    // Criar o seu ou entrar por convite (ui/servidor_dialogos.zig).
    if (add_h.clicked) @import("servidor_dialogos.zig").abrir(ctx, .criar_servidor, 0);
    y += step;
    dragGhost(ctx, size, shape);
    pastas_ui.end(ctx);
    d.endRegion(ctx, y, r.x);
}

/// O que a barra desenha, em ordem: servidores soltos, pastas e, depois de uma pasta
/// aberta, os servidores dela.
const Visual = union(enum) {
    guild: struct { g: *types.Guild, parent: u64 = 0 },
    folder: *const types.GuildFolder,
};

fn visualOrder(ctx: *d.Ctx, out: []Visual) []Visual {
    var items: [256]Store.RailItem = undefined;
    var n: usize = 0;
    for (ctx.store.railOrder(&items)) |it| switch (it) {
        .guild => |g| if (n < out.len) {
            out[n] = .{ .guild = .{ .g = g } };
            n += 1;
        },
        .folder => |f| {
            if (n < out.len) {
                out[n] = .{ .folder = f };
                n += 1;
            }
            if (ctx.st.open_folders.contains(f.id)) for (f.guilds) |gid| if (ctx.store.guild(gid)) |g| if (n < out.len) {
                out[n] = .{ .guild = .{ .g = g, .parent = f.id } };
                n += 1;
            };
        },
    };
    return out[0..n];
}

fn toggleFolder(ctx: *d.Ctx, id: u64) void {
    if (ctx.st.open_folders.contains(id)) _ = ctx.st.open_folders.remove(id) else ctx.st.open_folders.put(ctx.st.gpa, id, {}) catch {};
}

/// Menções, não lidas e se o servidor aberto está numa pasta.
const FolderState = struct { mentions: u32 = 0, unread: bool = false, selected: bool = false, count: f32 = 0 };

fn folderState(ctx: *d.Ctx, f: *const types.GuildFolder) FolderState {
    var st: FolderState = .{};
    for (f.guilds) |gid| if (ctx.store.guild(gid)) |g| {
        st.mentions += g.mentions;
        st.unread = st.unread or g.unread;
        st.selected = st.selected or ctx.st.guild == g.id;
        st.count += 1;
    };
    return st;
}

/// O desenho da pasta num quadrado: fechada, até 4 ícones pequenos; aberta, o ícone de pasta.
fn folderFace(ctx: *d.Ctx, dl: *c.ImDrawList, f: *const types.GuildFolder, ir: d.Rect, shape: w.Shape, open: bool, hovered: bool) void {
    const fcol = if (f.color != 0) d.Rgba.hex(f.color) else ctx.col(.accent);
    const radius = w.shapeRadius(shape, ir.w);
    const cx = ir.x + ir.w / 2;
    const cy = ir.y + ir.h / 2;
    if (open) {
        d.rect(dl, ir, fcol.alpha(if (hovered) 0.4 else 0.28), radius);
        folderGlyph(dl, cx, cy, ir.w * 0.42, fcol.mix(d.Rgba.white, 0.2));
        return;
    }
    d.rect(dl, ir, fcol.alpha(if (hovered) 0.32 else 0.2), radius);
    const ms = ir.w * 0.36;
    const off = ms / 2 + 2;
    for (f.guilds[0..@min(f.guilds.len, 4)], 0..) |gid, i| {
        const g = ctx.store.guild(gid) orelse continue;
        glyph(ctx, dl, g, cx + (if (i % 2 == 0) -off else off), cy + (if (i / 2 == 0) -off else off), ms, shape, false);
    }
}

fn horizontalBar(ctx: *d.Ctx, n: *const kdl.Node, r: d.Rect, shape: w.Shape) void {
    // Deixa espaço para a barra de rolagem horizontal: uma barra de servidores
    // não pode simplesmente esconder o que passa da largura.
    const size = @min(d.pnum(n, "size", 36), r.h - 12);
    const labels = d.pflag(n, "labels", false);
    const font = ctx.ui.get(.semibold);
    const fs: f32 = 14;
    var vb: [320]Visual = undefined;
    const order = visualOrder(ctx, &vb);
    var lb: [128]u8 = undefined;
    var content_w: f32 = 10;
    const home = d.pflag(n, "home", true);
    const hdms: []const dm_nao_lidas.Entrada = if (home) dmsNaBarra(ctx, max_dm_deitada) else &.{};
    if (home) content_w += size + 12 + @as(f32, @floatFromInt(hdms.len)) * (size + 10);
    for (order) |it| content_w += hWidth(ctx, it, size, labels, font, fs, &lb);
    content_w += 10;

    c.ImGui_SetCursorScreenPos(d.v(r.x, r.y));
    c.ImGui_SetNextWindowContentSize(d.v(content_w, 0));
    _ = c.ImGui_BeginChild("##guilds-h", d.v(@max(r.w, 1), @max(r.h, 1)), 0, c.ImGuiWindowFlags_NoBackground | c.ImGuiWindowFlags_HorizontalScrollbar);
    defer c.ImGui_EndChild();
    const dl = c.ImGui_GetWindowDrawList();
    const sx = c.ImGui_GetScrollX();
    var x = r.x + 10 - sx;
    const cy = r.y + (r.h - 6) / 2;
    pastas_ui.begin(.horizontal, false, r);

    if (home) {
        icon(ctx, dl, null, x + size / 2, cy - size / 2, size, shape, .bottom, r);
        x += size + 12;
        for (hdms) |e| {
            dmFace(ctx, dl, e, .{ .x = x, .y = cy - size / 2, .w = size, .h = size }, .bottom);
            x += size + 10;
        }
    }
    for (order, 0..) |it, vi| {
        const step = hWidth(ctx, it, size, labels, font, fs, &lb);
        switch (it) {
            .folder => |f| {
                const open = ctx.st.open_folders.contains(f.id);
                const fst = folderState(ctx, f);
                const fcol = if (f.color != 0) d.Rgba.hex(f.color) else ctx.col(.accent);
                // Faixa atrás da pasta aberta e dos servidores dela.
                if (open) {
                    var band_w: f32 = step;
                    var k = vi + 1;
                    while (k < order.len and order[k] == .guild and order[k].guild.parent == f.id) : (k += 1) band_w += hWidth(ctx, order[k], size, labels, font, fs, &lb);
                    d.rect(dl, .{ .x = x - 4, .y = cy - size / 2 - 6, .w = band_w - 2, .h = size + 12 }, fcol.alpha(0.16), w.shapeRadius(shape, size) + 4);
                }
                const label = pastas_ui.folderLabel(ctx, f, &lb);
                const pr: d.Rect = if (labels) .{ .x = x, .y = cy - size / 2 - 3, .w = step - 8, .h = size + 6 } else .{ .x = x, .y = cy - size / 2, .w = size, .h = size };
                const hb = d.hit(ctx, @truncate(f.id *% 7 +% 5000), pr);
                qa.mark(pr, "folder:{d}", .{f.id});
                pastas_ui.slot(.{ .item = .{ .folder = f.id }, .rect = pr, .open = open }, hb);
                if (pastas_ui.clicked(hb)) toggleFolder(ctx, f.id);
                if (hb.right) ctx.popup(.{ .menu = .{ .kind = .folder, .id = f.id, .x = ctx.mouse.x, .y = ctx.mouse.y } });
                const face: d.Rect = if (labels) .{ .x = x + 3, .y = cy - size / 2, .w = size, .h = size } else pr;
                if (labels and hb.hovered) d.rect(dl, pr, fcol.alpha(0.12), pr.h / 2);
                folderFace(ctx, dl, f, face, shape, open, hb.hovered);
                if (labels) d.text(dl, font, fs, x + size + 12, d.centerY(pr, fs), if (fst.selected) ctx.col(.text) else ctx.col(.muted), label);
                badge(ctx, dl, pr.right() - 2, pr.y + 2, if (open) 0 else @intCast(@min(fst.mentions, 999)), anim.id("badge-hf", f.id));
                if (isDragged(.{ .folder = f.id })) d.rect(dl, pr, ctx.col(.rail).alpha(0.6), w.shapeRadius(shape, size));
                const pill: f32 = if (fst.selected and !open) size * 0.6 else if (fst.unread and !open) 8 else 0;
                const pk = anim.g(.navegacao).glide(anim.id("hf-pill", @truncate(f.id)), pill, 18);
                if (show_indicators and pk > 0.5) d.rectFlags(dl, .{ .x = face.x + face.w / 2 - pk / 2, .y = r.bottom() - 4, .w = pk, .h = 3 }, ctx.col(.accent), 3, c.ImDrawFlags_RoundTop);
                if (!labels and hb.hovered and pastas_ui.dragged() == null) d.tip(ctx, pr, label, true);
            },
            .guild => |gg| {
                const g = gg.g;
                const i = indexOf(ctx, g);
                if (!labels) {
                    icon(ctx, dl, .{ .g = g, .i = i, .parent = gg.parent }, x + size / 2, cy - size / 2, size, shape, .bottom, r);
                    x += step;
                    continue;
                }
                // Pílula com ícone + nome.
                const pr: d.Rect = .{ .x = x, .y = cy - size / 2 - 3, .w = step - 8, .h = size + 6 };
                const hb = d.hit(ctx, 1000 + i, pr);
                qa.mark(pr, "guild:{d}", .{g.id});
                pastas_ui.slot(.{ .item = .{ .guild = g.id }, .parent = gg.parent, .rect = pr }, hb);
                if (pastas_ui.clicked(hb)) ctx.act(.{ .select_guild = g.id });
                if (hb.right) ctx.popup(.{ .menu = .{ .kind = .guild, .id = g.id, .x = ctx.mouse.x, .y = ctx.mouse.y } });
                const sel = ctx.st.guild == g.id;
                const k = anim.to(anim.id("hpill", i), if (sel) 1 else if (hb.hovered) 0.45 else 0, 18);
                d.rect(dl, pr, ctx.col(.accent).alpha(0.16 * k), pr.h / 2);
                if (sel) d.border(dl, pr, ctx.col(.accent).alpha(0.5), pr.h / 2, 1.5);
                glyph(ctx, dl, g, x + 3 + size / 2, cy, size, shape, sel or hb.hovered);
                const tc = if (sel) ctx.col(.text) else ctx.col(.muted).mix(ctx.col(.text), k);
                d.text(dl, font, fs, x + size + 12, d.centerY(pr, fs), tc, g.name);
                badge(ctx, dl, pr.right() - 2, pr.y + 2, g.mentions, anim.id("badge-hg", g.id));
                if (isDragged(.{ .guild = g.id })) d.rect(dl, pr, ctx.col(.rail).alpha(0.6), pr.h / 2);
            },
        }
        x += step;
    }
    dragGhost(ctx, size, shape);
    pastas_ui.end(ctx);
    // Estabelece a largura do conteúdo para o ImGui criar a rolagem.
    c.ImGui_SetCursorScreenPos(d.v(r.x + content_w - sx, r.y + 1));
    c.ImGui_Dummy(d.v(1, @max(1, r.h - 8)));
}

/// Quanto cada coisa ocupa na barra horizontal (com o espaço até a próxima).
fn hWidth(ctx: *d.Ctx, it: Visual, size: f32, labels: bool, font: *c.ImFont, fs: f32, lb: []u8) f32 {
    if (!labels) return size + 10;
    const name = switch (it) {
        .guild => |gg| gg.g.name,
        .folder => |f| pastas_ui.folderLabel(ctx, f, lb),
    };
    return size + 10 + d.width(font, fs, name) + 16 + 8;
}

const Indicator = enum { left, bottom };

/// `parent`: a pasta onde ele está (0 = solto), para arrastar.
const GuildRef = struct { g: *types.Guild, i: usize, parent: u64 = 0 };

pub const IconStyle = enum { fill, soft, outline };

var icon_style: IconStyle = .fill;
var show_indicators = true;

/// Ícone do servidor (a imagem dele, se tiver e já tiver chegado), pedido sempre em
/// `request` px e desenhado em `r`. O clique encolhia `r` (o "apertado") e cada tamanho
/// novo era um pedido novo ao cache: depois de abrir o app, clicar num servidor mostrava a
/// sigla até aquele tamanho chegar. E a imagem que já apareceu fica enquanto outra carrega
/// (um hash novo, a textura que saiu da GPU): o ícone não volta para a sigla.
fn guildPicture(ctx: *d.Ctx, dl: *c.ImDrawList, g: *const types.Guild, r: d.Rect, radius: f32, request: f32) bool {
    const h = g.icon orelse return false;
    var ub: [160]u8 = undefined;
    return w.pictureKept(ctx, dl, g.id, w.cdnUrl(&ub, .guild, g.id, h), r, radius, 1, request);
}

fn glyph(ctx: *d.Ctx, dl: *c.ImDrawList, g: *const types.Guild, cx: f32, cy: f32, size: f32, shape: w.Shape, active: bool) void {
    const color = ctx.th.role(g.color);
    const ir: d.Rect = .{ .x = cx - size / 2, .y = cy - size / 2, .w = size, .h = size };
    const radius = w.shapeRadius(shape, size);
    if (guildPicture(ctx, dl, g, ir, radius, size)) {
        if (icon_style == .outline) d.border(dl, ir, color.alpha(if (active) 1 else 0.45), radius, if (active) 2 else 1.2);
        return;
    }
    const fs = size * (if (g.acronym.len >= 3) @as(f32, 0.3) else 0.36);
    const font = ctx.ui.get(.semibold);
    const tw = d.width(font, fs, g.acronym);
    const ink = switch (icon_style) {
        .fill => blk: {
            d.rect(dl, ir, if (active) color else color.mix(ctx.col(.elevated), 0.55), radius);
            break :blk d.Rgba.white.alpha(0.95);
        },
        .soft => blk: {
            d.rect(dl, ir, color.alpha(if (active) 0.32 else 0.18), radius);
            break :blk color.mix(ctx.col(.text), if (active) 0.25 else 0.45);
        },
        .outline => blk: {
            d.rect(dl, ir, ctx.col(.elevated), radius);
            d.border(dl, ir, color.alpha(if (active) 1 else 0.45), radius, if (active) 2 else 1.2);
            break :blk if (active) color.mix(ctx.col(.text), 0.2) else ctx.col(.muted);
        },
    };
    d.text(dl, font, fs, cx - tw / 2, cy - fs * 0.62, ink, g.acronym);
}

fn icon(ctx: *d.Ctx, dl: *c.ImDrawList, ref: ?GuildRef, cx: f32, y: f32, size: f32, shape: w.Shape, ind: Indicator, bar: d.Rect) void {
    const n: usize = if (ref) |gr| gr.i + 1 else 0;
    const ir: d.Rect = .{ .x = cx - size / 2, .y = y, .w = size, .h = size };
    if (ref != null and ind == .left and !todos and (ir.bottom() < bar.y - size or ir.y > bar.bottom() + size)) {
        // Rolado para fora da barra: só a marca do QA.
        return qa.mark(ir, "guild:{d}", .{ref.?.g.id});
    }
    const hb = d.hit(ctx, n, ir);
    qa.mark(ir, "guild:{d}", .{if (ref) |gr| gr.g.id else 0});
    if (ref) |gr| pastas_ui.slot(.{ .item = .{ .guild = gr.g.id }, .parent = gr.parent, .rect = ir }, hb);
    // O ícone das DMs: aonde o mascote do canto leva a cartinha.
    if (ref == null) mascote_pet.anchorIn(.dm_icon, ir, bar, ctx.now_ms);
    const selected = if (ref) |gr| ctx.st.guild == gr.g.id else ctx.st.guild == 0;
    const active = selected or hb.hovered;
    if (pastas_ui.clicked(hb)) ctx.act(.{ .select_guild = if (ref) |gr| gr.g.id else 0 });
    if (hb.right) {
        if (ref) |gr| ctx.popup(.{ .menu = .{ .kind = .guild, .id = gr.g.id, .x = ctx.mouse.x, .y = ctx.mouse.y } }) else homeMenu(ctx);
    }

    const base_r = w.shapeRadius(shape, size);
    // Com o mouse em cima ou escolhido, o círculo vira um quadrado de cantos redondos
    // (e o de cantos redondos fecha um pouco mais), na mola do tema; o quadrado fica.
    const morph_r = switch (shape) {
        .circle => size * 0.31,
        .squircle => size * 0.22,
        .square => base_r,
    };
    const radius = @max(0, anim.g(.hover).glide(anim.id("g-rad", n), if (active) morph_r else base_r, 20));
    const fill = anim.g(.hover).to(anim.id("g-fill", n), if (active) 1 else 0, 20);
    const press = anim.g(.hover).to(anim.id("g-press", n), if (hb.held) 1 else 0, 30) * 1.5;
    const dr = ir.inset(press, press);

    if (ref) |gr| {
        const g = gr.g;
        const color = ctx.th.role(g.color);
        const fs = size * (if (g.acronym.len >= 3) @as(f32, 0.29) else 0.355);
        const font = ctx.ui.get(.semibold);
        const tw = d.width(font, fs, g.acronym);
        const pic = guildPicture(ctx, dl, g, dr, radius, size);
        if (!pic) {
            const ink = switch (icon_style) {
                .fill => blk: {
                    d.rect(dl, dr, ctx.col(.elevated).mix(color.mix(ctx.col(.elevated), 0.15), fill), radius);
                    break :blk ctx.col(.text).mix(d.Rgba.white, fill);
                },
                .soft => blk: {
                    d.rect(dl, dr, ctx.col(.elevated).mix(color.alpha(0.35), fill), radius);
                    break :blk ctx.col(.muted).mix(color.mix(ctx.col(.text), 0.3), fill);
                },
                .outline => blk: {
                    d.rect(dl, dr, ctx.col(.elevated), radius);
                    d.border(dl, dr, ctx.col(.border).mix(color, fill), radius, 1 + fill);
                    break :blk ctx.col(.muted).mix(color.mix(ctx.col(.text), 0.2), fill);
                },
            };
            d.text(dl, font, fs, cx - tw / 2, y + size / 2 - fs * 0.62, ink, g.acronym);
        }
        badge(ctx, dl, ir.right() + 2, ir.bottom() - 16, g.mentions, anim.id("badge-g", g.id));
        if (isDragged(.{ .guild = g.id })) d.rect(dl, dr, ctx.col(.rail).alpha(0.6), radius);

        const target: f32 = if (selected) size * 0.83 else if (hb.hovered) size * 0.42 else if (g.unread) 8 else 0;
        const pill = anim.g(.navegacao).glide(anim.id("g-pill", n), target, 18);
        if (show_indicators and pill > 0.5) switch (ind) {
            .left => d.rectFlags(dl, .{ .x = bar.x, .y = y + size / 2 - pill / 2, .w = 4, .h = pill }, ctx.col(.text), 4, c.ImDrawFlags_RoundRight),
            .bottom => d.rectFlags(dl, .{ .x = cx - pill / 2, .y = bar.bottom() - 4, .w = pill, .h = 3 }, ctx.col(.accent), 3, c.ImDrawFlags_RoundTop),
        };
        // O cartão com o dono, a data, os membros e o impulso (ui/cartao_servidor.zig).
        if (ind == .left) cartao_servidor.tip(ctx, n, ir.right() + 14, y + size / 2, g, hb.hovered and pastas_ui.dragged() == null);
    } else {
        // Logo: balão de conversa.
        const bg = ctx.col(.elevated).mix(ctx.col(.accent), fill);
        d.rect(dl, dr, bg, radius);
        const ink = ctx.col(.accent).mix(ctx.col(.accent_text), fill);
        const s = size / 48;
        const cy = y + size / 2 - 1 * s;
        d.rect(dl, .{ .x = cx - 12 * s, .y = cy - 9 * s, .w = 24 * s, .h = 17 * s }, ink, 8 * s);
        c.ImDrawList_AddTriangleFilled(dl, d.v(cx - 7 * s, cy + 6 * s), d.v(cx - 1 * s, cy + 6 * s), d.v(cx - 9 * s, cy + 13 * s), ink.u());
        for ([_]f32{ -6, 0, 6 }) |dx| d.circle(dl, cx + dx * s, cy - 0.5 * s, 2 * s, bg);
        if (selected and ind == .left) d.rectFlags(dl, .{ .x = bar.x, .y = y + size / 2 - size * 0.42, .w = 4, .h = size * 0.83 }, ctx.col(.text), 4, c.ImDrawFlags_RoundRight);
        // O total das conversas não lidas, no selo vermelho.
        badge(ctx, dl, ir.right() + 2, ir.bottom() - 16, dmTotal(), anim.id("badge-home", 0));
        if (dmTotal() > 0) qa.mark(ir, "home-badge:{d}", .{dmTotal()});
        if (ind == .left) tooltip(ctx, n, ir.right() + 14, y + size / 2, i18n.tr("Mensagens diretas", "Direct Messages"), hb.hovered);
        if (ind == .bottom) d.tip(ctx, ir, i18n.tr("Mensagens diretas", "Direct Messages"), hb.hovered);
    }
}

/// Botão direito nas mensagens diretas (o ícone do começo da barra): "Marcar tudo como lido".
fn homeMenu(ctx: *d.Ctx) void {
    ctx.popup(.{ .menu = .{ .kind = .home, .id = 0, .x = ctx.mouse.x, .y = ctx.mouse.y } });
}

/// O número de menções no canto do ícone. Chamado também com 0 (sem desenhar nada): é
/// assim que a menção nova se vê chegando, e o selo dá um pulinho (`key`, anim.zig `changed`).
fn badge(ctx: *d.Ctx, dl: *c.ImDrawList, right: f32, top: f32, count: u16, key: u32) void {
    const ch = anim.g(.navegacao).changed(key, count, 260);
    if (count == 0) return;
    var buf: [8]u8 = undefined;
    const lbl = std.fmt.bufPrint(&buf, "{d}", .{count}) catch "!";
    const font = ctx.ui.get(.bold);
    const lw = d.width(font, 12, lbl);
    const bw = @max(16, lw + 9);
    const start = dl.*.VtxBuffer.Size;
    d.rect(dl, .{ .x = right - bw - 3, .y = top - 3, .w = bw + 6, .h = 22 }, ctx.col(.rail), 11);
    d.rect(dl, .{ .x = right - bw, .y = top, .w = bw, .h = 16 }, ctx.col(.danger), 8);
    d.text(dl, font, 12, right - bw / 2 - lw / 2, top + 0.5, d.Rgba.white, lbl);
    if (ch.t < 1 and @as(i64, count) > ch.prev) d.transformVerts(dl, start, d.v(right - bw / 2, top + 8), anim.pop(ch.t, 0.3), 0, 1);
}

pub fn tooltip(ctx: *d.Ctx, n: usize, x: f32, cy: f32, label: []const u8, show: bool) void {
    const k = anim.to(anim.id("tip", n), if (show) 1 else 0, 26);
    if (k < 0.02) return;
    const fg = ctx.fg;
    const fs: f32 = 15;
    const font = ctx.ui.get(.semibold);
    const tw = d.width(font, fs, label);
    const ox = x - (1 - k) * 8;
    const r: d.Rect = .{ .x = ox, .y = cy - 17, .w = tw + 24, .h = 34 };
    d.shadow(fg, r, 6, 8, ctx.col(.shadow).alpha(k));
    d.rect(fg, r, ctx.col(.overlay).alpha(k), 6);
    c.ImDrawList_AddTriangleFilled(fg, d.v(ox - 5, cy), d.v(ox + 1, cy - 6), d.v(ox + 1, cy + 6), ctx.col(.overlay).col(k));
    d.text(fg, font, fs, ox + 12, cy - 9.5, ctx.col(.text).alpha(k), label);
}

/// Estilo terminal: `[1:LC] 2:RH 3:Z ...`
fn textTabs(ctx: *d.Ctx, n: *const kdl.Node, r: d.Rect) void {
    const fam = ctx.familyFor(n);
    const font = fam.get(.regular);
    const bold = fam.get(.bold);
    const fs = d.pnum(n, "font-size", ctx.th.font_size - 1);
    var fb: [256]*types.Guild = undefined;
    const order = flatOrder(ctx, &fb);
    var content_w: f32 = 8;
    // " 0:DM(3) " com as não lidas, e cada conversa não lida numa aba " @ana(2) " depois.
    var dmb: [24]u8 = undefined;
    const dm_lbl = if (dmTotal() > 0) std.fmt.bufPrint(&dmb, " 0:DM({d}) ", .{dmTotal()}) catch " 0:DM " else " 0:DM ";
    const tdms = dmsNaBarra(ctx, max_dm_deitada);
    content_w += d.width(bold, fs, dm_lbl) + 2;
    for (tdms) |e| {
        var eb: [64]u8 = undefined;
        content_w += d.width(font, fs, dmTab(ctx, e, &eb)) + 2;
    }
    for (order, 0..) |g, i| {
        var buf: [64]u8 = undefined;
        const lbl = std.fmt.bufPrint(&buf, " {d}:{s} ", .{ i + 1, g.acronym }) catch continue;
        content_w += d.width(font, fs, lbl) + 2;
    }
    content_w += 8;

    c.ImGui_SetCursorScreenPos(d.v(r.x, r.y));
    c.ImGui_SetNextWindowContentSize(d.v(content_w, 0));
    _ = c.ImGui_BeginChild("##guilds-text", d.v(@max(r.w, 1), @max(r.h, 1)), 0, c.ImGuiWindowFlags_NoBackground | c.ImGuiWindowFlags_HorizontalScrollbar);
    defer c.ImGui_EndChild();
    const dl = c.ImGui_GetWindowDrawList();
    const sx = c.ImGui_GetScrollX();
    var x = r.x + 8 - sx;
    var buf: [64]u8 = undefined;
    pastas_ui.begin(.horizontal, true, r);
    // Primeiro as mensagens diretas, como a janela 0 do tmux.
    {
        const sel = ctx.st.guild == 0;
        const lbl = dm_lbl;
        const tw = d.width(if (sel) bold else font, fs, lbl);
        const tr: d.Rect = .{ .x = x, .y = r.y + 2, .w = tw, .h = r.h - 4 };
        const hb = d.hit(ctx, 1999, tr);
        qa.mark(tr, "guild:0", .{});
        mascote_pet.anchorIn(.dm_icon, tr, r, ctx.now_ms);
        if (hb.clicked) ctx.act(.{ .select_guild = 0 });
        if (hb.right) homeMenu(ctx);
        if (sel) d.rect(dl, tr, ctx.col(.accent), 0) else if (hb.hovered) d.rect(dl, tr, ctx.col(.hover), 0);
        d.text(dl, if (sel) bold else font, fs, x, d.centerY(tr, fs), if (sel) ctx.col(.accent_text) else if (dmTotal() > 0) ctx.col(.danger) else ctx.col(.text), lbl);
        if (dmTotal() > 0) qa.mark(tr, "home-badge:{d}", .{dmTotal()});
        d.tip(ctx, tr, i18n.tr("Mensagens diretas", "Direct Messages"), hb.hovered);
        x += tw + 2;
    }
    // As conversas não lidas, como janelas com atividade no tmux.
    for (tdms) |e| {
        const cs = ctx.store.channel(e.id) orelse continue;
        var eb: [64]u8 = undefined;
        const lbl = dmTab(ctx, e, &eb);
        const tw = d.width(font, fs, lbl);
        const tr: d.Rect = .{ .x = x, .y = r.y + 2, .w = tw, .h = r.h - 4 };
        const hb = d.hit(ctx, @truncate(e.id *% 0x9E3779B1 +% 0x6D00), tr);
        qa.mark(tr, "rail-dm:{d}", .{e.id});
        const pst: parts.States = .{ .hover = hb.hovered };
        const l = parts.look(ctx, .guild_bar_dm, pst);
        parts.mark(tr, .guild_bar_dm, pst);
        if (hb.clicked) ctx.act(.{ .select_channel = e.id });
        if (hb.right) dmMenu(ctx, cs);
        const fade = parts.Fade.begin(dl, l);
        if (hb.hovered) d.rect(dl, tr, ctx.col(.hover), 0);
        parts.border(ctx, dl, l, tr, 0);
        d.text(dl, font, fs, x, d.centerY(tr, fs), if (e.count > 0) ctx.col(.danger) else ctx.col(.text), lbl);
        fade.end();
        x += tw + 2;
    }
    for (order, 0..) |g, i| {
        const sel = ctx.st.guild == g.id;
        const lbl = std.fmt.bufPrint(&buf, " {d}:{s} ", .{ i + 1, g.acronym }) catch continue;
        const tw = d.width(if (sel) bold else font, fs, lbl);
        const tr: d.Rect = .{ .x = x, .y = r.y + 2, .w = tw, .h = r.h - 4 };
        const hb = d.hit(ctx, 2000 + i, tr);
        qa.mark(tr, "guild:{d}", .{g.id});
        pastas_ui.slot(.{ .item = .{ .guild = g.id }, .parent = parentOf(ctx, g), .rect = tr }, hb);
        if (pastas_ui.clicked(hb)) ctx.act(.{ .select_guild = g.id });
        if (hb.right) ctx.popup(.{ .menu = .{ .kind = .guild, .id = g.id, .x = ctx.mouse.x, .y = ctx.mouse.y } });
        if (sel) d.rect(dl, tr, ctx.col(.accent), 0) else if (hb.hovered) d.rect(dl, tr, ctx.col(.hover), 0);
        const tc = if (sel) ctx.col(.accent_text) else if (g.mentions > 0) ctx.col(.danger) else if (g.unread) ctx.col(.text) else ctx.col(.muted);
        d.text(dl, if (sel) bold else font, fs, x, d.centerY(tr, fs), tc, lbl);
        x += tw + 2;
    }
    if (pastas_ui.dragged()) |dg| if (dg.item == .guild) if (ctx.store.guild(dg.item.guild)) |g| {
        // O nome curto junto do mouse, no estilo das abas.
        const lbl = std.fmt.bufPrint(&buf, " {s} ", .{g.acronym}) catch "";
        const tw = d.width(bold, fs, lbl);
        const gr: d.Rect = .{ .x = ctx.mouse.x + 8, .y = ctx.mouse.y + 4, .w = tw, .h = fs + 6 };
        d.rect(ctx.fg, gr, ctx.col(.accent), 0);
        d.text(ctx.fg, bold, fs, gr.x, d.centerY(gr, fs), ctx.col(.accent_text), lbl);
    };
    pastas_ui.end(ctx);
    c.ImGui_SetCursorScreenPos(d.v(r.x + content_w - sx, r.y + 1));
    c.ImGui_Dummy(d.v(1, @max(1, r.h - 6)));
}

/// Dock no estilo do macOS: os ícones crescem perto do mouse.
fn dock(ctx: *d.Ctx, n: *const kdl.Node, r: d.Rect, shape: w.Shape) void {
    const base = @min(d.pnum(n, "size", 40), r.h - 12);
    var fb: [256]*types.Guild = undefined;
    const order = flatOrder(ctx, &fb);
    const count = order.len + 1;
    const gap: f32 = 10;
    const total = @as(f32, @floatFromInt(count)) * (base + gap) + gap;
    const x0 = r.x + (r.w - total) / 2;
    const near = ctx.mouse.y > r.y - 60 and ctx.mouse.y < r.bottom() and ctx.mouse.x > x0 - 40 and ctx.mouse.x < x0 + total + 40;
    // Fundo de vidro do dock.
    const bg: d.Rect = .{ .x = x0, .y = r.bottom() - base - 16, .w = total, .h = base + 14 };
    d.shadow(ctx.dl, bg, 18, 14, ctx.col(.shadow));
    d.rect(ctx.dl, bg, ctx.col(.elevated).alpha(0.85), 18);
    d.border(ctx.dl, bg, ctx.col(.border).mix(ctx.col(.accent), 0.3), 18, 1);

    // Por cima de tudo, menos das configurações (que cobrem a janela).
    const dl = if (ctx.st.settings.open) ctx.dl else ctx.fg;
    var x = x0 + gap;
    pastas_ui.begin(.horizontal, true, bg);
    for (0..count) |i| {
        const cx = x + base / 2;
        const dist = @abs(ctx.mouse.x - cx);
        const target: f32 = if (near) 1 + 0.65 * @max(0, 1 - dist / 140) else 1;
        const k = anim.to(anim.id("dock", i), target, 22);
        const size = base * k;
        const by = bg.bottom() - 7;
        const ir: d.Rect = .{ .x = cx - size / 2, .y = by - size, .w = size, .h = size };
        const hb = d.hit(ctx, 3000 + i, ir);
        qa.mark(ir, "guild:{d}", .{if (i == 0) @as(types.Id, 0) else order[i - 1].id});
        if (i == 0) mascote_pet.anchorIn(.dm_icon, ir, r, ctx.now_ms);
        const g: ?*types.Guild = if (i == 0) null else order[i - 1];
        const gid: types.Id = if (g) |x_| x_.id else 0;
        if (g) |gg| pastas_ui.slot(.{ .item = .{ .guild = gg.id }, .parent = parentOf(ctx, gg), .rect = ir }, hb);
        if (pastas_ui.clicked(hb)) ctx.act(.{ .select_guild = gid });
        if (hb.right) {
            if (g) |gg| ctx.popup(.{ .menu = .{ .kind = .guild, .id = gg.id, .x = ctx.mouse.x, .y = ctx.mouse.y } }) else homeMenu(ctx);
        }
        if (g) |gg| {
            glyph(ctx, dl, gg, cx, ir.y + size / 2, size, shape, true);
            badge(ctx, dl, ir.right() + 2, ir.y - 2, gg.mentions, anim.id("badge-dock", gg.id));
        } else {
            d.rect(dl, ir, ctx.col(.accent), w.shapeRadius(shape, size));
            const t = "DM";
            const fs = size * 0.34;
            const tw = d.width(ctx.ui.get(.bold), fs, t);
            d.text(dl, ctx.ui.get(.bold), fs, cx - tw / 2, ir.y + size / 2 - fs * 0.62, ctx.col(.accent_text), t);
            // O total das conversas não lidas (o dock não tem lugar para as fotos).
            badge(ctx, dl, ir.right() + 2, ir.y - 2, dmTotal(), anim.id("badge-home-dock", 0));
            if (dmTotal() > 0) qa.mark(ir, "home-badge:{d}", .{dmTotal()});
        }
        if (ctx.st.guild == gid) d.circle(dl, cx, bg.bottom() - 3, 2.5, ctx.col(.accent));
        if (hb.hovered and pastas_ui.dragged() == null) {
            const name = if (g) |gg| gg.name else i18n.tr("Mensagens diretas", "Direct Messages");
            const fs: f32 = 13;
            const tw = d.width(ctx.ui.get(.semibold), fs, name);
            const tr: d.Rect = .{ .x = cx - tw / 2 - 10, .y = ir.y - 34, .w = tw + 20, .h = 26 };
            d.rect(dl, tr, ctx.col(.overlay), 8);
            d.text(dl, ctx.ui.get(.semibold), fs, tr.x + 10, d.centerY(tr, fs), ctx.col(.text), name);
        }
        x += base + gap;
    }
    dragGhost(ctx, base, shape);
    pastas_ui.end(ctx);
}

/// Lista vertical com ícone + nome (estilo "workspaces" do Slack).
fn list(ctx: *d.Ctx, n: *const kdl.Node, r: d.Rect, shape: w.Shape) void {
    const fam = ctx.familyFor(n);
    const size = d.pnum(n, "size", 26);
    const row_h = size + 10;
    const dl = d.beginRegion(ctx, "##guildlist", r, c.ImGuiWindowFlags_NoScrollbar);
    const o = c.ImGui_GetCursorScreenPos();
    var y = o.y + 6;
    var vb: [320]Visual = undefined;
    const order = visualOrder(ctx, &vb);
    // As conversas não lidas só no espaço que os servidores deixam: numa lista curta (o
    // Índice do papel tem 206 px) elas empurravam os servidores e as pastas para fora da
    // vista, e o número no botão das mensagens diretas já diz quantas são.
    const dms = dmsNaBarra(ctx, dm_nao_lidas.cabemNaLista(r.h - 6 - contadores.railRowHeight(ctx), row_h, order.len + 1, max_dm_pe));
    pastas_ui.begin(.vertical, false, r);
    for (0..order.len + 1) |i| {
        const it: ?Visual = if (i == 0) null else order[i - 1];
        // Os servidores de uma pasta aberta, um pouco para dentro.
        const indent: f32 = if (it) |v| (if (v == .guild and v.guild.parent != 0) @as(f32, 14) else 0) else 0;
        const rr: d.Rect = .{ .x = r.x + 8 + indent, .y = y, .w = r.w - 16 - indent, .h = row_h - 2 };
        const cy = rr.y + rr.h / 2;
        if (it) |v| if (v == .folder) {
            const f = v.folder;
            const open = ctx.st.open_folders.contains(f.id);
            const fst = folderState(ctx, f);
            const hb = d.hit(ctx, @truncate(f.id *% 7 +% 5000), rr);
            qa.mark(rr, "folder:{d}", .{f.id});
            pastas_ui.slot(.{ .item = .{ .folder = f.id }, .rect = rr, .open = open }, hb);
            if (pastas_ui.clicked(hb)) toggleFolder(ctx, f.id);
            if (hb.right) ctx.popup(.{ .menu = .{ .kind = .folder, .id = f.id, .x = ctx.mouse.x, .y = ctx.mouse.y } });
            const k = anim.to(anim.id("glist-f", @truncate(f.id)), if (hb.hovered) 0.5 else 0, 22);
            if (k > 0.01) d.rect(dl, rr, ctx.col(.selected).alpha(k), ctx.th.radius);
            folderFace(ctx, dl, f, .{ .x = rr.x + 6, .y = cy - size / 2, .w = size, .h = size }, shape, open, hb.hovered);
            var lb: [128]u8 = undefined;
            _ = d.textClipped(dl, fam.get(if (fst.unread and !open) .semibold else .medium), 14, rr.x + size + 14, d.centerY(rr, 14), if (fst.selected and !open) ctx.col(.text) else ctx.col(.muted), pastas_ui.folderLabel(ctx, f, &lb), rr.w - size - 52);
            // Seta: aberta aponta para baixo.
            const ax = rr.right() - 14;
            const col = ctx.col(.faint);
            if (open) {
                d.line(dl, ax - 4, cy - 2, ax, cy + 2, col, 1.5);
                d.line(dl, ax, cy + 2, ax + 4, cy - 2, col, 1.5);
            } else {
                d.line(dl, ax - 2, cy - 4, ax + 2, cy, col, 1.5);
                d.line(dl, ax + 2, cy, ax - 2, cy + 4, col, 1.5);
            }
            if (fst.mentions > 0 and !open) mentionPill(fam, dl, rr, cy, @intCast(@min(fst.mentions, 999)), 22, ctx);
            if (isDragged(.{ .folder = f.id })) d.rect(dl, rr, ctx.col(.rail).alpha(0.6), ctx.th.radius);
            y += row_h;
            continue;
        };
        const g: ?*types.Guild = if (it) |v| v.guild.g else null;
        const parent: u64 = if (it) |v| v.guild.parent else 0;
        const gid: types.Id = if (g) |x| x.id else 0;
        const hb = d.hit(ctx, 4000 + (if (g) |gg| indexOf(ctx, gg) + 1 else 0), rr);
        qa.mark(rr, "guild:{d}", .{gid});
        // Na lista, o ícone é o quadradinho do começo da linha.
        if (gid == 0) mascote_pet.anchorIn(.dm_icon, .{ .x = rr.x, .y = rr.y, .w = rr.h, .h = rr.h }, r, ctx.now_ms);
        if (g) |gg| pastas_ui.slot(.{ .item = .{ .guild = gg.id }, .parent = parent, .rect = rr }, hb);
        if (pastas_ui.clicked(hb)) ctx.act(.{ .select_guild = gid });
        if (hb.right) {
            if (g) |gg| ctx.popup(.{ .menu = .{ .kind = .guild, .id = gg.id, .x = ctx.mouse.x, .y = ctx.mouse.y } }) else homeMenu(ctx);
        }
        const sel = ctx.st.guild == gid;
        const k = anim.to(anim.id("glist", if (g) |gg| indexOf(ctx, gg) + 1 else 0), if (sel) 1 else if (hb.hovered) 0.5 else 0, 22);
        if (k > 0.01) d.rect(dl, rr, ctx.col(.selected).alpha(k), ctx.th.radius);
        if (g) |gg| glyph(ctx, dl, gg, rr.x + 6 + size / 2, cy, size, shape, sel or hb.hovered) else {
            d.rect(dl, .{ .x = rr.x + 6, .y = cy - size / 2, .w = size, .h = size }, ctx.col(.accent), w.shapeRadius(shape, size));
        }
        const name = if (g) |gg| gg.name else i18n.tr("Mensagens diretas", "Direct Messages");
        const unread = if (g) |gg| gg.unread else false;
        _ = d.textClipped(dl, fam.get(if (sel or unread) .semibold else .medium), 14, rr.x + size + 14, d.centerY(rr, 14), if (sel) ctx.col(.text) else ctx.col(.muted), name, rr.w - size - 40);
        if (g) |gg| {
            if (gg.mentions > 0) mentionPill(fam, dl, rr, cy, gg.mentions, 0, ctx);
        } else if (dmTotal() > 0) {
            mentionPill(fam, dl, rr, cy, dmTotal(), 0, ctx);
            qa.mark(rr, "home-badge:{d}", .{dmTotal()});
        }
        if (g) |gg| if (isDragged(.{ .guild = gg.id })) d.rect(dl, rr, ctx.col(.rail).alpha(0.6), ctx.th.radius);
        y += row_h;
        // As conversas não lidas, uma linha cada, e os amigos online e os servidores
        // (ui/contadores.zig), embaixo das mensagens diretas.
        if (g == null) {
            for (dms) |e| y = dmListRow(ctx, dl, fam, e, r, y, size, row_h);
            y = contadores.railRow(ctx, dl, r.x + 12, y, r);
        }
    }
    dragGhost(ctx, size + 8, shape);
    pastas_ui.end(ctx);
    d.endRegion(ctx, y + 6, r.x);
}

/// O número de menções no fim da linha da lista (`right_pad`: espaço a mais à direita).
fn mentionPill(fam: *d.Family, dl: *c.ImDrawList, rr: d.Rect, cy: f32, count: u16, right_pad: f32, ctx: *d.Ctx) void {
    var buf: [8]u8 = undefined;
    const t = std.fmt.bufPrint(&buf, "{d}", .{count}) catch "";
    const tw = d.width(fam.get(.bold), 11, t);
    const br: d.Rect = .{ .x = rr.right() - tw - 16 - right_pad, .y = cy - 9, .w = tw + 10, .h = 18 };
    d.rect(dl, br, ctx.col(.danger), 9);
    d.text(dl, fam.get(.bold), 11, br.x + 5, d.centerY(br, 11), d.Rgba.white, t);
}

/// " @ana(2) " (ou " ⁂ grupo ") para a barra em texto.
fn dmTab(ctx: *const d.Ctx, e: dm_nao_lidas.Entrada, buf: []u8) []const u8 {
    const cs = ctx.store.channel(e.id) orelse return "";
    const name = d.utf8Prefix(dmNome(ctx, cs), 14);
    const sigil = if (cs.info.group) "⁂ " else "@";
    if (e.count > 0) return std.fmt.bufPrint(buf, " {s}{s}({d}) ", .{ sigil, name, e.count }) catch " ";
    return std.fmt.bufPrint(buf, " {s}{s} ", .{ sigil, name }) catch " ";
}

/// Uma conversa não lida na barra em lista: a foto, o nome e o número, um pouco para dentro.
fn dmListRow(ctx: *d.Ctx, dl: *c.ImDrawList, fam: *d.Family, e: dm_nao_lidas.Entrada, r: d.Rect, y: f32, size: f32, row_h: f32) f32 {
    const cs = ctx.store.channel(e.id) orelse return y;
    const indent: f32 = 14;
    const rr: d.Rect = .{ .x = r.x + 8 + indent, .y = y, .w = r.w - 16 - indent, .h = row_h - 2 };
    const cy = rr.y + rr.h / 2;
    const hb = d.hit(ctx, @truncate(e.id *% 0x9E3779B1 +% 0x6D00), rr);
    qa.mark(rr, "rail-dm:{d}", .{e.id});
    const pst: parts.States = .{ .hover = hb.hovered };
    const l = parts.look(ctx, .guild_bar_dm, pst);
    parts.mark(rr, .guild_bar_dm, pst);
    if (hb.clicked) ctx.act(.{ .select_channel = e.id });
    if (hb.right) dmMenu(ctx, cs);
    const fade = parts.Fade.begin(dl, l);
    defer fade.end();
    const k = anim.to(anim.id("glist-dm", e.id), if (hb.hovered) 0.5 else 0, 22);
    if (k > 0.01) d.rect(dl, rr, ctx.col(.selected).alpha(k), ctx.th.radius);
    const acx = rr.x + 6 + size / 2;
    if (cs.info.group) @import("comp_channels.zig").groupIcon(ctx, dl, &cs.info, acx, cy, size) else w.avatar(ctx, dl, acx, cy, size, cs.info.recipient, .circle, null, 1);
    parts.border(ctx, dl, l, .{ .x = acx - size / 2, .y = cy - size / 2, .w = size, .h = size }, size / 2);
    const pill_w: f32 = if (e.count > 0) 40 else 0;
    _ = d.textClipped(dl, fam.get(.semibold), 14, rr.x + size + 14, d.centerY(rr, 14), ctx.col(.text), dmNome(ctx, cs), rr.w - size - 20 - pill_w);
    if (e.count > 0) mentionPill(fam, dl, rr, cy, e.count, 0, ctx);
    return y + row_h;
}
