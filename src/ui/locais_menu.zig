//! Entradas dos menus de contexto que mexem nas escolhas locais de pessoas e servidores
//! (core/locais.zig): "Fixar no topo" e "Desafixar" numa DM ou grupo, e "Esconder canais
//! silenciados" no servidor. Nada disso vai para o Discord: grava no settings.kdl.
//! ui/popup.zig desenha; aqui fica o que entra e o que cada uma faz.
const std = @import("std");
const d = @import("draw.zig");
const state = @import("state.zig");
const types = @import("../core/types.zig");
const Item = @import("popup.zig").Item;
const Id = types.Id;

/// Fora dos 160+ da moderação, dos 170+ do servidor e dos 180 a 186 dos menus de
/// canal e mensagem (os outros do popup.zig e do ui/conta_menu.zig não usam estes).
pub const id_pin_dm: u8 = 195;
pub const id_hide_muted: u8 = 196;

/// A conversa dá para fixar: DM ou grupo que está na lista (não um pedido de mensagem).
fn pinnable(ctx: *const d.Ctx, ch: Id) bool {
    const cs = ctx.store.channel(ch) orelse return false;
    return cs.info.guild == 0 and cs.info.thread == null and cs.info.request == .none;
}

fn pinItem(ctx: *const d.Ctx, ch: Id, sep: bool) Item {
    return if (ctx.st.locais.isPinned(ctx.store.me, ch))
        .{ .label = "Desafixar", .en = "Unpin", .id = id_pin_dm, .sep = sep, .grupo = .mais }
    else
        .{ .label = "Fixar no topo", .en = "Pin to Top", .id = id_pin_dm, .sep = sep, .grupo = .mais };
}

/// No menu de alguém, nas mensagens diretas (a lista de DMs abre este menu): a DM com
/// a pessoa, se já existe.
pub fn userItem(ctx: *const d.Ctx, dm: ?Id) ?Item {
    if (ctx.st.guild != 0) return null;
    const ch = dm orelse return null;
    if (!pinnable(ctx, ch)) return null;
    return pinItem(ctx, ch, false);
}

/// No menu de um grupo.
pub fn channelItem(ctx: *const d.Ctx, ch: Id) ?Item {
    const cs = ctx.store.channel(ch) orelse return null;
    if (!cs.info.group or !pinnable(ctx, ch)) return null;
    return pinItem(ctx, ch, true);
}

/// No menu do servidor, com o visto quando ligado.
pub fn guildItem(ctx: *const d.Ctx, guild: Id) Item {
    return .{ .label = "Esconder canais silenciados", .en = "Hide Muted Channels", .id = id_hide_muted, .on = ctx.st.locais.hidesMuted(guild), .grupo = .notificacoes };
}

/// `dm`: a conversa do menu (a DM da pessoa, no menu de alguém). true = era nossa.
pub fn choose(ctx: *d.Ctx, kind: state.MenuKind, id: Id, dm: ?Id, item: u8) bool {
    const st = ctx.st;
    switch (item) {
        id_pin_dm => {
            const ch = if (kind == .user) dm orelse return true else id;
            const on = !st.locais.isPinned(ctx.store.me, ch);
            if (st.locais.setPinned(st.gpa, ctx.store.me, ch, on)) ctx.act(.save_settings);
            return true;
        },
        id_hide_muted => {
            if (kind != .guild) return false;
            if (st.locais.setHideMuted(st.gpa, id, !st.locais.hidesMuted(id))) ctx.act(.save_settings);
            return true;
        },
        else => return false,
    }
}
