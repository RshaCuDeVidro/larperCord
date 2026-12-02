//! O cartão que aparece com o mouse em cima de um servidor na barra (no lugar da dica
//! só com o nome): o nome, a descrição quando é curta, o dono, quando foi criado (está
//! no ID), quantos membros e quantos online (quando se sabe: a lista de membros aberta
//! ou o READY), quando você entrou e o nível de impulso. Só o que já está no app: nada
//! é pedido ao Discord para mostrar.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const anim = @import("anim.zig");
const qa = @import("qa.zig");
const w = @import("widgets.zig");
const i18n = @import("i18n.zig");
const contadores = @import("contadores.zig");
const core = @import("../core/contadores.zig");
const types = @import("../core/types.zig");

const max_lines = 6;
/// A descrição entra se couber numa linha do cartão.
const max_w: f32 = 300;

/// `n`: o id da animação (o mesmo da dica de antes); `x`: a ponta da setinha; `cy`: a
/// altura do ícone.
pub fn tip(ctx: *d.Ctx, n: usize, x: f32, cy: f32, g: *const types.Guild, show: bool) void {
    const k = anim.to(anim.id("tip", n), if (show) 1 else 0, 26);
    if (k < 0.02) return;
    const fg = ctx.fg;
    const title_f = ctx.ui.get(.semibold);
    const line_f = ctx.ui.get(.regular);
    const title_fs: f32 = 15;
    const fs: f32 = 13;

    var bufs: [max_lines][160]u8 = undefined;
    var lines: [max_lines][]const u8 = undefined;
    var nl: usize = 0;
    const add = struct {
        fn f(list: *[max_lines][]const u8, count: *usize, s: []const u8) void {
            if (s.len == 0 or count.* == max_lines) return;
            list[count.*] = s;
            count.* += 1;
        }
    }.f;
    // A descrição curta (a longa fica para as configurações do servidor).
    const desc = std.mem.trim(u8, g.description, " \n\t");
    if (desc.len > 0 and std.mem.indexOfScalar(u8, desc, '\n') == null and d.width(line_f, fs, desc) <= max_w) add(&lines, &nl, desc);
    const desc_lines = nl;
    if (g.owner != 0) {
        if (g.owner == ctx.store.me) {
            add(&lines, &nl, i18n.tr("Dono: você", "Owner: you"));
        } else if (ctx.store.user(g.owner)) |u| add(&lines, &nl, i18n.fmt(&bufs[0], "Dono: {s}", "Owner: {s}", .{d.utf8Prefix(u.name, 64)}));
    }
    var db: [64]u8 = undefined;
    add(&lines, &nl, i18n.fmt(&bufs[1], "Criado em {s}", "Created on {s}", .{w.dayLabel(&db, @divTrunc(core.createdMs(g.id), 1000))}));
    const ml = ctx.store.memberList(g.id);
    if (core.members(if (ml) |l| l.online else 0, if (ml) |l| l.total else 0, g.member_count)) |m| {
        var tb: [32]u8 = undefined;
        var ob: [32]u8 = undefined;
        const total = contadores.num(&tb, m.total);
        add(&lines, &nl, if (m.online) |on|
            i18n.plural(&bufs[2], m.total, "{s} online · {s} membro", "{s} online · {s} membros", "{s} online · {s} member", "{s} online · {s} members", .{ contadores.num(&ob, on), total })
        else
            i18n.plural(&bufs[2], m.total, "{s} membro", "{s} membros", "{s} member", "{s} members", .{total}));
    }
    if (g.joined_id != 0) {
        var jb: [64]u8 = undefined;
        add(&lines, &nl, i18n.fmt(&bufs[3], "Você entrou em {s}", "You joined on {s}", .{w.dayLabel(&jb, @divTrunc(types.snowflakeTime(g.joined_id), 1000))}));
    }
    if (g.boost_tier > 0) {
        add(&lines, &nl, i18n.plural(&bufs[4], g.boosts, "Nível {d} de impulso · {d} impulso", "Nível {d} de impulso · {d} impulsos", "Boost level {d} · {d} boost", "Boost level {d} · {d} boosts", .{ g.boost_tier, g.boosts }));
    } else if (g.boosts > 0) add(&lines, &nl, i18n.plural(&bufs[4], g.boosts, "{d} impulso", "{d} impulsos", "{d} boost", "{d} boosts", .{g.boosts}));

    // Tamanho: a linha mais larga, até `max_w`.
    var cw = @min(d.width(title_f, title_fs, g.name), max_w);
    for (lines[0..nl]) |l| cw = @max(cw, @min(d.width(line_f, fs, l), max_w));
    const pad: f32 = 12;
    const line_h: f32 = 19;
    const h = pad + title_fs + 6 + @as(f32, @floatFromInt(nl)) * line_h + (if (desc_lines > 0 and nl > desc_lines) @as(f32, 6) else 0) + pad - 2;
    const ox = x - (1 - k) * 8;
    const top = std.math.clamp(cy - h / 2, ctx.win.y + 6, @max(ctx.win.y + 6, ctx.win.bottom() - h - 6));
    const r: d.Rect = .{ .x = ox, .y = top, .w = cw + pad * 2, .h = h };
    d.shadow(fg, r, 8, 10, ctx.col(.shadow).alpha(k));
    d.rect(fg, r, ctx.col(.overlay).alpha(k), 8);
    d.border(fg, r, ctx.col(.border).alpha(k * 0.6), 8, 1);
    // A setinha aponta para o ícone, mesmo com o cartão empurrado pela borda da janela.
    const ay = std.math.clamp(cy, r.y + 10, r.bottom() - 10);
    c.ImDrawList_AddTriangleFilled(fg, d.v(ox - 5, ay), d.v(ox + 1, ay - 6), d.v(ox + 1, ay + 6), ctx.col(.overlay).col(k));
    var y = r.y + pad;
    _ = d.textClipped(fg, title_f, title_fs, r.x + pad, y, ctx.col(.text).alpha(k), g.name, cw);
    y += title_fs + 6;
    for (lines[0..nl], 0..) |l, i| {
        if (i == desc_lines and desc_lines > 0) {
            d.line(fg, r.x + pad, y + 1, r.right() - pad, y + 1, ctx.col(.border).alpha(k), 1);
            y += 6;
        }
        const ink = if (i < desc_lines) ctx.col(.text).mix(ctx.col(.muted), 0.3) else ctx.col(.muted);
        _ = d.textClipped(fg, line_f, fs, r.x + pad, y, ink.alpha(k), l, cw);
        y += line_h;
    }
    if (show) qa.mark(r, "guild-card:{d}", .{g.id});
}
