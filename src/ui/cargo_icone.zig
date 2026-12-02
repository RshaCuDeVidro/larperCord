//! O ícone do cargo (recurso ROLE_ICONS dos servidores de nível 2): uma imagem do CDN
//! (`role-icons/{cargo}/{hash}.png`, pelo cache de imagens de sempre) ou um emoji, ao
//! lado do nome no chat e na lista de membros e dentro da menção do cargo. Como no
//! Discord, o de uma pessoa é o do cargo mais alto dela que tem ícone.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const types = @import("../core/types.zig");
const Id = types.Id;

/// O cargo mais alto da pessoa no servidor que tem ícone (null = nenhum).
pub fn deMembro(ctx: *const d.Ctx, guild: Id, user: Id) ?types.Role {
    if (guild == 0) return null;
    const mi = ctx.store.memberInfo(guild, user) orelse return null;
    var best: ?types.Role = null;
    for (mi.roleSlice()) |rid| {
        const r = ctx.store.roles.get(rid) orelse continue;
        if (r.icon == null and r.emoji == null) continue;
        if (best == null or r.position > best.?.position) best = r;
    }
    return best;
}

/// O endereço da imagem do ícone (`size` em pixels). A demonstração e um arquivo
/// escolhido agora (antes de o Discord responder) já são o endereço.
pub fn url(buf: []u8, role: Id, hash: []const u8, size: u16) []const u8 {
    if (std.mem.startsWith(u8, hash, "demo:") or std.mem.startsWith(u8, hash, "file://") or std.mem.startsWith(u8, hash, "https://")) return hash;
    return std.fmt.bufPrint(buf, "https://cdn.discordapp.com/role-icons/{d}/{s}.png?size={d}", .{ role, hash, size }) catch "";
}

/// Quanto o ícone ocupa (com o espaço antes): 0 sem ícone.
pub fn largura(r: ?types.Role, size: f32) f32 {
    return if (r != null) size + 5 else 0;
}

/// Desenha o ícone com o canto esquerdo em `x` (depois de um espaço), centrado em `cy`.
/// Devolve a largura ocupada; com o mouse em cima, o nome do cargo.
pub fn desenhar(ctx: *d.Ctx, dl: *c.ImDrawList, r: types.Role, x: f32, cy: f32, size: f32, alpha: f32) f32 {
    const box: d.Rect = .{ .x = x + 4, .y = cy - size / 2, .w = size, .h = size };
    if (r.emoji) |e| {
        const pick = @import("emoji_picker.zig");
        const g = pick.drawable(e);
        _ = pick.drawCentered(dl, ctx.ui.get(.regular), g.slice(), size * 0.9, box, d.Rgba.white.alpha(alpha));
    } else if (r.icon) |h| {
        var ub: [192]u8 = undefined;
        const px = size * ctx.io.*.DisplayFramebufferScale.x;
        switch (ctx.images.getStill(url(&ub, r.id, h, 64), px, px)) {
            .ready => |t| @import("embeds.zig").imageCover(dl, t, box, alpha, 0, 0),
            else => {},
        }
    } else return 0;
    qa.mark(box, "role-icon:{d}", .{r.id});
    if (ctx.hovering(box)) d.tip(ctx, box, r.name, true);
    return size + 5;
}

/// O ícone de quem escreveu (ou está na lista), se o cargo mais alto com ícone tem.
pub fn deMembroDesenhar(ctx: *d.Ctx, dl: *c.ImDrawList, guild: Id, user: Id, x: f32, cy: f32, size: f32, alpha: f32) f32 {
    const r = deMembro(ctx, guild, user) orelse return 0;
    return desenhar(ctx, dl, r, x, cy, size, alpha);
}
