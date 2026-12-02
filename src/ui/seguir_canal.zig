//! "Seguir canal…" de um canal de anúncios: escolher um canal nosso que vai receber as
//! publicações (o Discord cria um webhook nele). A lista tem só os canais em que dá
//! (Store.canFollowInto: texto comum, que vemos, com "Gerenciar webhooks"), agrupados
//! por servidor, com uma busca pelo nome.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const icons = @import("icons.zig");
const popup = @import("popup.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const types = @import("../core/types.zig");
const sq = @import("../core/search_query.zig");
const Id = types.Id;

var picked: Id = 0;
var filter: [65]u8 = @splat(0);

pub fn open(ctx: *d.Ctx, channel: Id) void {
    picked = 0;
    @memset(&filter, 0);
    ctx.st.popup = .{ .follow_channel = .{ .channel = channel } };
}

/// O canal passa na busca (pelo nome dele ou do servidor, sem acento nem caixa).
fn matches(needle: []const u8, ch: []const u8, guild: []const u8) bool {
    if (needle.len == 0) return true;
    return sq.containsFold(ch, needle) or sq.containsFold(guild, needle);
}

pub fn draw(ctx: *d.Ctx, channel: Id) void {
    const src = ctx.store.channel(channel) orelse return popup.close(ctx);
    if (!src.info.news) return popup.close(ctx);
    const r = forum.dialogRect(ctx, 480, 560);
    const dl = popup.beginWindow("##follow-channel", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    const fam = ctx.ui;
    icons.addFriend(dl, r.x + 26, r.y + 27, ctx.col(.text).u());
    var tb: [140]u8 = undefined;
    _ = d.textClipped(dl, fam.get(.bold), 17, r.x + 44, r.y + 16, ctx.col(.text), i18n.fmt(&tb, "Seguir #{s}", "Follow #{s}", .{src.info.name}), r.w - 60);
    _ = d.textClipped(dl, fam.get(.regular), 13, r.x + 18, r.y + 44, ctx.col(.muted), i18n.tr("As publicações deste canal vão chegar no canal que você escolher.", "Posts from this channel will arrive in the channel you pick."), r.w - 36);
    const fr: d.Rect = .{ .x = r.x + 18, .y = r.y + 70, .w = r.w - 36, .h = 34 };
    qa.mark(fr, "follow-filter", .{});
    if (popup.appearing) c.ImGui_SetKeyboardFocusHere();
    _ = forum.textInput(ctx, dl, fr, "##follow-filter", i18n.trZ("Buscar canal ou servidor", "Search channel or server").ptr, &filter, 0);
    var nb: [80]u8 = undefined;
    const needle = sq.foldInto(&nb, std.mem.sliceTo(&filter, 0));

    const footer_h: f32 = 62;
    const body: d.Rect = .{ .x = r.x + 1, .y = fr.bottom() + 10, .w = r.w - 2, .h = r.bottom() - footer_h - (fr.bottom() + 10) };
    const bdl = d.beginRegion(ctx, "##follow-list", body, 0);
    popup.track(bdl);
    ctx.dl = bdl;
    const x = body.x + 12;
    const wd = body.w - 24;
    var y = c.ImGui_GetCursorScreenPos().y + 2;
    var any = false;
    var still = false;
    for (ctx.store.guilds.items) |*g| {
        var header = false;
        for (ctx.store.channelsOf(g.id)) |id| {
            if (id == channel) continue;
            const cs = ctx.store.channel(id) orelse continue;
            if (!ctx.store.canFollowInto(&cs.info) or !matches(needle, cs.info.name, g.name)) continue;
            if (!header) {
                header = true;
                y += 6;
                _ = d.textClipped(bdl, fam.get(.semibold), 12, x + 4, y, ctx.col(.faint), g.name, wd - 8);
                y += 20;
            }
            any = true;
            if (id == picked) still = true;
            const rr: d.Rect = .{ .x = x, .y = y, .w = wd, .h = 32 };
            const h = d.hit(ctx, @truncate(id), rr);
            qa.mark(rr, "follow-target:{d}", .{id});
            const on = id == picked;
            if (on) qa.mark(rr, "follow-target-on:{d}", .{id});
            if (on) d.rect(bdl, rr, ctx.col(.accent), @max(ctx.th.radius - 2, 3)) else if (h.hovered) d.rect(bdl, rr, ctx.col(.hover), @max(ctx.th.radius - 2, 3));
            const ink = if (on) ctx.col(.accent_text) else ctx.col(.text);
            d.text(bdl, fam.get(.medium), 18, rr.x + 10, d.centerY(rr, 18), if (on) ink else ctx.col(.faint), "#");
            _ = d.textClipped(bdl, fam.get(.medium), 14, rr.x + 30, d.centerY(rr, 14), ink, cs.info.name, rr.w - 40);
            if (h.clicked) picked = id;
            y += 34;
        }
    }
    if (!any) {
        y += 10;
        const t = if (needle.len > 0)
            i18n.tr("Nenhum canal com esse nome.", "No channel with that name.")
        else
            i18n.tr("Nenhum servidor em que você possa gerenciar webhooks.", "No server where you can manage webhooks.");
        _ = d.textClipped(bdl, fam.get(.regular), 13.5, x + 4, y, ctx.col(.muted), t, wd - 8);
        y += 24;
    }
    // O escolhido saiu da lista (a busca mudou, a permissão caiu): não vale mais.
    if (!still) picked = 0;
    d.endRegion(ctx, y + 6, body.x);
    ctx.dl = dl;

    d.line(dl, r.x, r.bottom() - footer_h, r.right(), r.bottom() - footer_h, ctx.col(.border), 1);
    const lbl = i18n.tr("Seguir", "Follow");
    const bw = d.width(fam.get(.semibold), 13.5, lbl) + 36;
    const br: d.Rect = .{ .x = r.right() - 18 - bw, .y = r.bottom() - 48, .w = bw, .h = 34 };
    qa.mark(br, "follow-go", .{});
    const go = forum.primary(ctx, dl, fam, 90, br, lbl, picked != 0);
    const cancel = i18n.tr("Cancelar", "Cancel");
    const cw = inbox.buttonWidth(ctx, cancel);
    const cr: d.Rect = .{ .x = br.x - cw - 10, .y = br.y + 3, .w = cw, .h = 28 };
    qa.mark(cr, "follow-cancel", .{});
    if (inbox.button(ctx, dl, 91, cr, cancel, false)) return popup.close(ctx);
    if (go and picked != 0) {
        ctx.act(.{ .follow_channel = .{ .channel = channel, .target = picked } });
        popup.close(ctx);
    }
}
