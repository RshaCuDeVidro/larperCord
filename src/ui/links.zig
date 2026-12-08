//! Clique em link no texto: o que é do Discord abre aqui; o resto, no navegador.
const d = @import("draw.zig");
const att = @import("attachments.zig");
const link_confirm = @import("link_confirm.zig");
const links = @import("../core/links.zig");
const types = @import("../core/types.zig");

pub fn open(ctx: *d.Ctx, url: []const u8) void {
    openFrom(ctx, url, url, false);
}

/// `texto`: o que o link mostrava (igual a `url` num link sem máscara); `de_cartao`: veio
/// de um cartão (embed). O que não é do Discord passa pela pergunta de ui/link_confirm.zig
/// quando engana ou vem de um cartão.
pub fn openFrom(ctx: *d.Ctx, url: []const u8, texto: []const u8, de_cartao: bool) void {
    const l = links.parseMessage(url) orelse return link_confirm.abrir(ctx, url, texto, de_cartao);
    const cs = ctx.store.channel(l.channel) orelse {
        // Canal que esta conta não vê (ou servidor em que não está): quem sabe
        // o navegador, com outra conta, abre.
        ctx.st.showToast(ctx.now_ms, false, "esse canal não está nesta conta: abrindo no navegador", "that channel isn't on this account: opening in the browser", .{});
        return att.openUrl(url);
    };
    if (!cs.info.hasChat()) return att.openUrl(url);
    ctx.act(.{ .open_message = .{ .channel = l.channel, .id = l.message } });
}
