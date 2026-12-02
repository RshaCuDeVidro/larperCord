//! Os ícones de onde alguém está conectado (core/plataformas.zig): um monitor, um
//! celular, um globo (navegador) e um controle (console), na cor do status, ao lado do
//! nome na lista de membros e na de DMs, e embaixo da foto no perfil. Com o mouse em
//! cima, a lista de todas. É a parte `member.platform` do tema (theme/parts.zig):
//! `color` troca a cor e `opacity=0` esconde. Configurações → Aparência → "Ícones de
//! plataforma" desliga em todo lugar.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const w = @import("widgets.zig");
const i18n = @import("i18n.zig");
const qa = @import("qa.zig");
const parts = @import("parts.zig");
const types = @import("../core/types.zig");
const pl = @import("../core/plataformas.zig");

/// Largura de cada ícone (com o espaço até o próximo), na escala da interface.
const step: f32 = 15;

fn v(x: f32, y: f32) c.ImVec2 {
    return .{ .x = x, .y = y };
}

/// Quanto os ícones de `u` ocupam (0 = nenhum, ou desligados).
pub fn width(ctx: *const d.Ctx, u: *const types.User) f32 {
    if (!shows(ctx, u)) return 0;
    return @as(f32, @floatFromInt(pl.count(u.platforms))) * step + 4;
}

fn shows(ctx: *const d.Ctx, u: *const types.User) bool {
    if (!ctx.st.settings.platform_icons or u.platforms == 0 or u.status == .offline or u.webhook) return false;
    return parts.look(ctx, .member_platform, .{}).opacity > 0.01;
}

/// Desenha a partir de `x` (centrados em `cy`) e devolve a largura. `hovered`: a linha
/// está com o mouse (o tooltip só aparece então, e só em cima dos ícones).
pub fn draw(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, cy: f32, u: *const types.User, hovered: bool) f32 {
    if (!shows(ctx, u)) return 0;
    const look = parts.look(ctx, .member_platform, .{});
    const col = parts.colorOr(ctx, look.color, w.statusColor(ctx, u.status)).alpha(look.opacity);
    var buf: [4]pl.Platform = undefined;
    const list = pl.list(u.platforms, &buf);
    var px = x + 2;
    for (list) |p| {
        icon(dl, p, px + step / 2 - 1, cy, col.u());
        px += step;
    }
    const r: d.Rect = .{ .x = x, .y = cy - 8, .w = px - x + 2, .h = 16 };
    parts.mark(r, .member_platform, .{});
    qa.mark(r, "platforms:{d}:{d}", .{ u.id, u.platforms });
    if (hovered and ctx.hovering(r)) {
        var tb: [128]u8 = undefined;
        d.tip(ctx, r, names(&tb, u.platforms), true);
    }
    return r.w + 2;
}

/// "Computador, Celular": todas as ativas, para o tooltip.
pub fn names(buf: []u8, set: pl.Set) []const u8 {
    var wr = std.Io.Writer.fixed(buf);
    var lb: [4]pl.Platform = undefined;
    for (pl.list(set, &lb), 0..) |p, i| {
        if (i > 0) wr.writeAll(", ") catch break;
        wr.writeAll(name(p)) catch break;
    }
    return wr.buffered();
}

pub fn name(p: pl.Platform) []const u8 {
    return switch (p) {
        .desktop => i18n.tr("Computador", "Desktop"),
        .mobile => i18n.tr("Celular", "Mobile"),
        .web => i18n.tr("Navegador", "Web"),
        .embedded => i18n.tr("Console", "Console"),
    };
}

/// Um ícone de ~12 pontos centrado em (cx, cy).
pub fn icon(dl: *c.ImDrawList, p: pl.Platform, cx: f32, cy: f32, col: u32) void {
    switch (p) {
        .desktop => {
            // Tela com o pezinho.
            c.ImDrawList_AddRectEx(dl, v(cx - 6, cy - 5.5), v(cx + 6, cy + 2.5), col, 1.5, 1.5, 0);
            c.ImDrawList_AddLineEx(dl, v(cx, cy + 2.5), v(cx, cy + 5), col, 1.5, 0);
            c.ImDrawList_AddLineEx(dl, v(cx - 3.5, cy + 5.5), v(cx + 3.5, cy + 5.5), col, 1.5, 0);
        },
        .mobile => {
            c.ImDrawList_AddRectEx(dl, v(cx - 3.8, cy - 6), v(cx + 3.8, cy + 6), col, 1.8, 1.5, 0);
            c.ImDrawList_AddCircleFilled(dl, v(cx, cy + 3.6), 0.9, col, 0);
        },
        .web => {
            c.ImDrawList_AddCircleEx(dl, v(cx, cy), 5.8, col, 0, 1.4, 0);
            c.ImDrawList_AddEllipseEx(dl, v(cx, cy), v(2.6, 5.8), col, 0, 0, 1.2, 0);
            c.ImDrawList_AddLineEx(dl, v(cx - 5.8, cy), v(cx + 5.8, cy), col, 1.2, 0);
        },
        .embedded => {
            // Controle: corpo arredondado com as duas alças embaixo, a cruz e dois botões.
            c.ImDrawList_AddRectEx(dl, v(cx - 6.5, cy - 4), v(cx + 6.5, cy + 2.5), col, 3, 1.5, 0);
            c.ImDrawList_AddCircleFilled(dl, v(cx - 4.4, cy + 3), 2, col, 0);
            c.ImDrawList_AddCircleFilled(dl, v(cx + 4.4, cy + 3), 2, col, 0);
            c.ImDrawList_AddLineEx(dl, v(cx - 4.6, cy - 1), v(cx - 1.4, cy - 1), col, 1.3, 0);
            c.ImDrawList_AddLineEx(dl, v(cx - 3, cy - 2.6), v(cx - 3, cy + 0.6), col, 1.3, 0);
            c.ImDrawList_AddCircleFilled(dl, v(cx + 2.4, cy - 0.2), 0.9, col, 0);
            c.ImDrawList_AddCircleFilled(dl, v(cx + 4.2, cy - 1.9), 0.9, col, 0);
        },
    }
}
