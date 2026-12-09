//! Contadores de pessoas e servidores na tela (as contas em core/contadores.zig):
//!   - embaixo do botão das mensagens diretas, na barra de servidores: quantos amigos
//!     estão online (clicar abre a aba Online dos amigos) e em quantos servidores você
//!     está. A parte `guild-bar.counter` do tema; Configurações → Aparência →
//!     "Contadores na barra de servidores" desliga;
//!   - no topo da lista de membros de um servidor: quantos estão online e quantos são
//!     ao todo (a parte `member.count`).
//! Só desenham o que já se sabe: nada é pedido ao Discord para contar.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const parts = @import("parts.zig");
const rail = @import("comp_rail.zig");
const core = @import("../core/contadores.zig");
const types = @import("../core/types.zig");

/// A conta dos amigos online, refeita só quando a presença ou os amigos mudam.
var cache: core.Cache = .{};

/// O número com o separador de milhar do idioma.
pub fn num(buf: []u8, n: u64) []const u8 {
    const sep = if (i18n.is("ru")) " " else if (i18n.en() or i18n.is("ja")) "," else ".";
    return core.grouped(buf, n, sep);
}

const Kind = enum { friends, servers };

fn shown(ctx: *const d.Ctx) bool {
    if (!ctx.st.settings.rail_counters or ctx.store.me == 0) return false;
    return parts.look(ctx, .guild_bar_counter, .{}).opacity > 0.01;
}

/// Os dois contadores, um embaixo do outro, centrados em `cx` (a barra vertical).
/// Devolve o y depois deles (o mesmo `y` quando desligados).
pub fn railStack(ctx: *d.Ctx, dl: *c.ImDrawList, cx: f32, y: f32, bar: d.Rect) f32 {
    if (!shown(ctx)) return y;
    const h: f32 = 18;
    entry(ctx, dl, .friends, .{ .x = bar.x + 4, .y = y, .w = bar.w - 8, .h = h }, cx, bar);
    entry(ctx, dl, .servers, .{ .x = bar.x + 4, .y = y + h, .w = bar.w - 8, .h = h }, cx, bar);
    return y + h * 2 + 6;
}

/// A altura da linha dos contadores na barra em lista (0 quando desligados).
const row_h: f32 = 20;
pub fn railRowHeight(ctx: *const d.Ctx) f32 {
    return if (shown(ctx)) row_h + 4 else 0;
}

/// Os dois lado a lado, a partir de `x` (a barra em lista). Devolve o y depois deles.
pub fn railRow(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, bar: d.Rect) f32 {
    if (!shown(ctx)) return y;
    const half = (bar.right() - 8 - x) / 2;
    entry(ctx, dl, .friends, .{ .x = x, .y = y, .w = half, .h = row_h }, null, bar);
    entry(ctx, dl, .servers, .{ .x = x + half, .y = y, .w = half, .h = row_h }, null, bar);
    return y + railRowHeight(ctx);
}

/// Um contador: o sinal (a bolinha verde dos amigos, o quadradinho dos servidores) e o
/// número. `cx`: centrado nele; null, encostado à esquerda de `r`.
fn entry(ctx: *d.Ctx, dl: *c.ImDrawList, kind: Kind, r: d.Rect, cx: ?f32, bar: d.Rect) void {
    const n: u32 = switch (kind) {
        .friends => cache.friendsOnline(ctx.store),
        .servers => @intCast(ctx.store.guilds.items.len),
    };
    var nb: [24]u8 = undefined;
    const t = num(&nb, n);
    // Os amigos abrem a aba Online; o número dos servidores é só para ver (sem clique,
    // só a dica com o mouse em cima, e não através de um menu aberto).
    var clicked = false;
    const hovered = switch (kind) {
        .friends => blk: {
            const hb = d.hit(ctx, 0x7f10, r);
            clicked = hb.clicked;
            break :blk hb.hovered;
        },
        .servers => ctx.hovering(r) and c.ImGui_IsWindowHovered(c.ImGuiHoveredFlags_RootAndChildWindows),
    };
    qa.mark(r, "rail-count:{s}:{d}", .{ @tagName(kind), n });
    const lit = hovered and kind == .friends;
    const look = parts.look(ctx, .guild_bar_counter, .{ .hover = lit });
    parts.mark(r, .guild_bar_counter, .{ .hover = lit });
    const fade = parts.Fade.begin(dl, look);
    defer fade.end();
    const font = ctx.ui.get(parts.weightOr(look, .semibold));
    const fs: f32 = 12;
    const tw = d.width(font, fs, t);
    const glyph_w: f32 = 12;
    const total = glyph_w + tw;
    const x0 = if (cx) |x| x - total / 2 else r.x + 4;
    const cy = r.y + r.h / 2;
    const ink = parts.colorOr(ctx, look.color, if (lit) ctx.col(.text) else ctx.col(.muted));
    switch (kind) {
        .friends => d.circle(dl, x0 + 4, cy, 3.5, ctx.col(.online)),
        .servers => d.border(dl, .{ .x = x0 + 0.5, .y = cy - 4, .w = 8, .h = 8 }, ink, 2.5, 1.4),
    }
    _ = d.textClipped(dl, font, fs, x0 + glyph_w, d.centerY(r, fs), ink, t, r.right() - x0 - glyph_w);
    var tb: [96]u8 = undefined;
    const tip = switch (kind) {
        .friends => i18n.plural(&tb, n, "{s} amigo online", "{s} amigos online", "{s} friend online", "{s} friends online", .{t}),
        .servers => i18n.plural(&tb, n, "{s} servidor", "{s} servidores", "{s} server", "{s} servers", .{t}),
    };
    const tip_id: usize = if (kind == .friends) 0x7f12 else 0x7f13;
    if (cx != null) {
        rail.tooltip(ctx, tip_id, bar.right() + 8, cy, tip, hovered);
    } else d.tip(ctx, r, tip, hovered);
    if (clicked) {
        // A aba Online da tela de amigos.
        ctx.st.friends_tab = 0;
        ctx.act(.open_friends);
    }
}

/// "34 online · 1.234 membros" no topo da lista de membros de um servidor (o que se
/// sabe: a lista do Discord ou o READY). Devolve o y depois da linha.
pub fn memberHeader(ctx: *d.Ctx, dl: *c.ImDrawList, fam: *d.Family, x: f32, y: f32, w: f32, guild: types.Id, tty: bool) f32 {
    const look = parts.look(ctx, .member_count, .{});
    if (look.opacity <= 0.01) return y;
    const ml = ctx.store.memberList(guild);
    const g = ctx.store.guild(guild);
    const m = core.members(if (ml) |l| l.online else 0, if (ml) |l| l.total else 0, if (g) |gg| gg.member_count else 0) orelse return y;
    var tb: [32]u8 = undefined;
    var ob: [32]u8 = undefined;
    var lb: [128]u8 = undefined;
    const total = num(&tb, m.total);
    const line = if (m.online) |on|
        i18n.plural(&lb, m.total, "{s} online · {s} membro", "{s} online · {s} membros", "{s} online · {s} member", "{s} online · {s} members", .{ num(&ob, on), total })
    else
        i18n.plural(&lb, m.total, "{s} membro", "{s} membros", "{s} member", "{s} members", .{total});
    const fade = parts.Fade.begin(dl, look);
    defer fade.end();
    const font = fam.get(parts.weightOr(look, .semibold));
    const fs: f32 = if (tty) ctx.th.font_size - 2 else 12;
    const ink = parts.colorOr(ctx, look.color, ctx.col(.faint).mix(ctx.col(.muted), 0.3));
    const dot: f32 = if (m.online != null and !tty) 11 else 0;
    if (dot > 0) d.circle(dl, x + 3.5, y + fs * 0.62, 3.5, ctx.col(.online));
    const tw = d.textClipped(dl, font, fs, x + dot, y, ink, line, w - dot);
    const r: d.Rect = .{ .x = x, .y = y, .w = dot + tw, .h = fs * 1.3 };
    parts.mark(r, .member_count, .{});
    // Não começa com "me": a varredura do QA clica em tudo que começa com "me" (o painel
    // do usuário), e esta linha só informa.
    qa.mark(r, "count-members:{d}", .{m.total});
    return y + (if (tty) @as(f32, 18) else 20);
}
