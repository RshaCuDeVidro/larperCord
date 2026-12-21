//! Os pedidos pequenos de core/extras.zig, do lado do app: manda o clique para a rede e,
//! na demonstração, faz no Store o que o Discord mandaria de volta pelo gateway (a
//! mensagem sem os cartões, sem o arquivo tirado).
const std = @import("std");
const App = @import("app.zig").App;
const extras = @import("core/extras.zig");
const types = @import("core/types.zig");
const nowMs = @import("net/fake_gateway.zig").nowMs;

const ca = std.heap.c_allocator;

pub fn handle(app: *App, cmd: extras.Cmd) void {
    if (app.net == .none) return extras.freeCmd(ca, cmd);
    if (app.store.demo) demo(app, cmd) catch {};
    app.cmd(.{ .extras = cmd });
}

/// As respostas da rede: o cartão do presente (ui/presente.zig) e o do link de mensagem
/// (ui/link_mensagem.zig) ficam com elas.
pub fn onEvent(app: *App, e: extras.Event) void {
    switch (e) {
        .presente, .resgate => @import("ui/presente.zig").deliver(e),
        .origem_emoji => @import("ui/extras.zig").deliverOrigem(e.origem_emoji),
        .thread_notif => |t| app.store.setThreadNotif(t.thread, t.flags, t.mudo),
        .mensagem_link => |x| @import("ui/link_mensagem.zig").deliver(x),
    }
}

fn demo(app: *App, cmd: extras.Cmd) !void {
    switch (cmd) {
        .sem_cartoes => |x| {
            // Sem cartões e sem as imagens dos links; os arquivos de verdade ficam.
            const embeds = try ca.alloc(types.Embed, 0);
            const atts = try ca.alloc(types.Attachment, 0);
            try app.store.apply(.{ .message_update = .{ .channel = x.channel, .id = x.id, .content = null, .embeds = embeds, .attachments = atts, .flags = x.flags | extras.flag_sem_cartoes } }, nowMs());
        },
        .tirar_arquivo => |x| {
            const cs = app.store.channel(x.channel) orelse return;
            const m = app.store.find(cs, x.id) orelse return;
            var list: std.ArrayList(types.Attachment) = .empty;
            errdefer {
                for (list.items) |a| types.freeAttachment(ca, a);
                list.deinit(ca);
            }
            // Ficam os da lista e as imagens de links (essas a lista não cita).
            for (m.msg.attachments) |a| {
                const fica = a.embed or std.mem.indexOfScalar(types.Id, x.ficam, a.id) != null;
                if (fica) try list.append(ca, try copia(a));
            }
            try app.store.apply(.{ .message_update = .{ .channel = x.channel, .id = x.id, .content = null, .attachments = try list.toOwnedSlice(ca), .atts_full = true } }, nowMs());
        },
        // O gateway falso responde (net/fake_extras.zig).
        .presente, .resgatar => {},
        // O MESSAGE_REACTION_REMOVE (_EMOJI, _ALL) que o Discord mandaria.
        .tirar_reacao => |x| if (x.todas)
            try app.store.apply(.{ .reaction_clear = .{ .channel = x.channel, .id = x.id, .emoji = null } }, nowMs())
        else if (x.user == 0)
            try app.store.apply(.{ .reaction_clear = .{ .channel = x.channel, .id = x.id, .emoji = x.emoji } }, nowMs())
        else {
            var r = x.emoji;
            r.burst = if (x.emoji.burst > 0) 1 else 0;
            try app.store.apply(.{ .reaction = .{ .channel = x.channel, .id = x.id, .emoji = r, .user = x.user, .add = false } }, nowMs());
        },
        // Os CHANNEL_DELETE dos pedidos recusados.
        .recusar_pedidos => |ids| for (ids) |id| try app.store.apply(.{ .channel_delete = id }, nowMs()),
        // O gateway falso responde (net/fake_extras.zig).
        .thread_notif, .acenar, .origem_emoji, .entrar_servidor, .mensagem_link => {},
        // O RELATIONSHIP_UPDATE com o apelido novo.
        .apelido_amigo => |x| {
            const t = extras.apelidoLimpo(x.nome);
            try app.store.apply(.{ .relationship = .{ .user = x.user, .kind = app.store.relationship(x.user), .nickname = if (t.len > 0) try ca.dupe(u8, t) else null } }, nowMs());
        },
    }
}

fn copia(a: types.Attachment) !types.Attachment {
    var n = a;
    n.url = try ca.dupe(u8, a.url);
    errdefer ca.free(n.url);
    n.filename = try ca.dupe(u8, a.filename);
    errdefer ca.free(n.filename);
    n.still = if (a.still.len > 0) try ca.dupe(u8, a.still) else "";
    errdefer if (n.still.len > 0) ca.free(n.still);
    n.link = if (a.link.len > 0) try ca.dupe(u8, a.link) else "";
    return n;
}
