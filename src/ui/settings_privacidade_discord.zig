//! Configurações → Privacidade e segurança: a privacidade que mora na conta do Discord
//! (vale em todos os aparelhos), separada da página Privacidade, que é a do app. O filtro
//! de DMs que podem ser spam, a mídia sensível, as DMs de membros de servidores (o padrão
//! e cada servidor, também pela marca no menu do servidor), os pedidos de mensagem, quem
//! pode mandar pedido de amizade, mostrar a atividade como status e a miniatura das nossas
//! transmissões. Tudo vai pelas
//! configurações da conta (net/privacidade_proto.zig): a tela muda na hora, e a resposta
//! do Discord traz o que vale.
const std = @import("std");
const d = @import("draw.zig");
const i18n = @import("i18n.zig");
const popup = @import("popup.zig");
const seg = @import("../core/seguranca.zig");
const servidor_ui = @import("servidor.zig");
const Id = @import("../core/types.zig").Id;

/// "Permitir mensagens diretas" no menu do servidor (ui/popup.zig manda para cá).
pub const id_dms: u8 = 237;

fn mudar(ctx: *d.Ctx, m: seg.Mudanca) void {
    ctx.act(.{ .seguranca = .{ .privacidade = m } });
}

/// O rótulo de uma escolha, em cima dos botões.
fn rotulo(p: anytype, t: []const u8) void {
    p.line(.medium, 15, p.ctx.col(.text), t, 26);
}

/// Mostrar, borrar ou bloquear (o padrão do Discord não acende nenhum).
fn explicito(p: anytype, label: []const u8, atual: seg.Explicito, comptime campo: []const u8) void {
    rotulo(p, label);
    var v: u8 = switch (atual) {
        .mostrar => 0,
        .borrar => 1,
        .bloquear => 2,
        .padrao => 255,
    };
    const antes = v;
    p.segmented(&.{ i18n.tr("Mostrar", "Show"), i18n.tr("Borrar", "Blur"), i18n.tr("Bloquear", "Block") }, &v);
    if (v != antes) {
        const novo: seg.Explicito = switch (v) {
            0 => .mostrar,
            1 => .borrar,
            else => .bloquear,
        };
        mudar(p.ctx, @unionInit(seg.Mudanca, campo, novo));
    }
}

pub fn page(p: anytype) void {
    const ctx = p.ctx;
    const s = &ctx.st.seguranca;
    p.title(i18n.tr("Privacidade e segurança", "Privacy & Safety"));
    p.note(i18n.tr("Estas ficam na sua conta do Discord e valem em todos os aparelhos. As do próprio app estão na página Privacidade.", "These live in your Discord account and apply on every device. The app's own ones are on the Privacy page."));
    if (ctx.store.demo) return p.note(i18n.tr("Na demonstração não há conta no Discord: a privacidade da conta aparece com uma conta de verdade.", "The demo has no Discord account: the account's privacy shows up with a real account."));
    if (!s.priv.lida) return p.note(i18n.tr("As configurações da conta ainda não chegaram.", "The account's settings haven't arrived yet."));
    const pv = s.priv;

    p.heading(i18n.tr("Mensagens diretas", "Direct Messages"));
    rotulo(p, i18n.tr("Filtrar mensagens diretas que podem ser spam", "Filter direct messages that may be spam"));
    {
        var v: u8 = switch (pv.spam) {
            .todos => 0,
            .de_desconhecidos => 1,
            .desligado => 2,
            .padrao => 255,
        };
        const antes = v;
        p.segmented(&.{ i18n.tr("De todos", "From everyone"), i18n.tr("De quem não é amigo", "From non-friends"), i18n.tr("Não filtrar", "Don't filter") }, &v);
        if (v != antes) mudar(ctx, .{ .spam = switch (v) {
            0 => .todos,
            1 => .de_desconhecidos,
            else => .desligado,
        } });
    }
    var dm = pv.dms_servidores;
    p.toggle(i18n.tr("Permitir mensagens diretas de membros de servidores", "Allow direct messages from server members"), i18n.tr("Vale para os servidores em que você entrar daqui em diante. Cada servidor tem a sua marca, \"Permitir mensagens diretas\", no menu dele.", "Applies to servers you join from now on. Each server has its own \"Allow Direct Messages\" check in its menu."), &dm);
    if (dm != pv.dms_servidores) mudar(ctx, .{ .dms_servidores = dm });
    var pd = pv.pedidos;
    p.toggle(i18n.tr("Pedidos de mensagem", "Message requests"), i18n.tr("Mensagens de membros de servidores que você talvez não conheça vão para os pedidos, em vez de chegar direto.", "Messages from server members you may not know go to requests instead of straight in."), &pd);
    if (pd != pv.pedidos) mudar(ctx, .{ .pedidos = pd });

    p.heading(i18n.tr("Mídia sensível", "Sensitive Media"));
    p.note(i18n.tr("Imagens e vídeos que o Discord marca como sensíveis. Sem escolha na conta, nenhum botão fica aceso e vale o padrão do Discord.", "Images and videos Discord flags as sensitive. With nothing chosen on the account, no button is lit and Discord's default applies."));
    explicito(p, i18n.tr("Mensagens diretas de amigos", "Direct messages from friends"), pv.explicito_amigos, "explicito_amigos");
    explicito(p, i18n.tr("Mensagens diretas de outras pessoas", "Direct messages from others"), pv.explicito_outros, "explicito_outros");
    explicito(p, i18n.tr("Mensagens em servidores", "Messages in servers"), pv.explicito_servidores, "explicito_servidores");

    p.heading(i18n.tr("Quem pode mandar pedido de amizade", "Who can send you a friend request"));
    {
        const f = pv.amizade;
        const linhas = [_]struct { bit: u32, pt: []const u8, en: []const u8 }{
            .{ .bit = seg.qualquer_um, .pt = "Todos", .en = "Everyone" },
            .{ .bit = seg.amigos_de_amigos, .pt = "Amigos de amigos", .en = "Friends of friends" },
            .{ .bit = seg.membros_servidor, .pt = "Membros de servidores", .en = "Server members" },
        };
        for (linhas) |l| {
            var on = f & l.bit != 0;
            const antes = on;
            p.toggle(i18n.tr(l.pt, l.en), "", &on);
            if (on != antes) mudar(ctx, .{ .amizade = seg.amizadeCom(f, l.bit, on) });
        }
    }

    p.heading(i18n.tr("Atividade", "Activity"));
    var at = pv.atividade;
    p.toggle(i18n.tr("Mostrar a atividade atual como status", "Display current activity as a status message"), i18n.tr("Os outros veem o jogo ou o app que você está usando.", "Others see the game or app you're using."), &at);
    if (at != pv.atividade) mudar(ctx, .{ .atividade = at });
    var pr = pv.previas_tela;
    p.toggle(i18n.tr("Miniatura das suas transmissões", "Thumbnail of your streams"), i18n.tr("Quando você transmite a tela, uma foto dela vai para o Discord a cada 5 minutos, e quem passa o mouse no seu AO VIVO vê. Desligado, nenhuma foto sai, aqui e no app oficial.", "When you stream your screen, a picture of it goes to Discord every 5 minutes, and whoever hovers your LIVE badge sees it. Off, no picture is sent, here and in the official app."), &pr);
    if (pr != pv.previas_tela) mudar(ctx, .{ .previas_tela = pr });

    p.heading(i18n.tr("Servidores com as mensagens diretas fechadas", "Servers with direct messages off"));
    var n: usize = 0;
    for (pv.restritos) |gid| {
        const g = ctx.store.guild(gid) orelse continue;
        n += 1;
        const lbl = i18n.tr("Permitir", "Allow");
        const bw = d.width(p.font(.semibold), 14, lbl) + 28;
        const r: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = 36 };
        _ = d.textClipped(p.dl, p.font(.medium), 15, r.x, d.centerY(r, 15), ctx.col(.text), g.name, r.w - bw - 16);
        p.markText(.{ .x = r.x, .y = d.centerY(r, 15), .w = @min(d.width(p.font(.medium), 15, g.name), r.w - bw - 16), .h = 15 });
        const br: d.Rect = .{ .x = r.right() - bw, .y = r.y + 2, .w = bw, .h = 32 };
        if (servidor_ui.botaoEm(ctx, p.dl, p.id(), br, lbl, .suave, true)) mudar(ctx, .{ .servidor_dms = .{ .guild = gid, .permitir = true } });
        p.y += 42;
    }
    if (n == 0) p.note(i18n.tr("Nenhum: membros de todos os seus servidores podem mandar mensagens diretas.", "None: members of all your servers can send you direct messages."));
    p.y += 8;
}

/// A marca no menu do servidor: as DMs dos membros dele.
pub fn guildItems(ctx: *d.Ctx, gid: Id, out: []popup.Item) usize {
    const s = &ctx.st.seguranca;
    if (ctx.store.demo or !s.priv.lida or out.len == 0) return 0;
    out[0] = .{ .label = "Permitir mensagens diretas", .en = "Allow Direct Messages", .id = id_dms, .on = s.priv.dmsDe(gid), .grupo = .mais };
    return 1;
}

pub fn escolheu(ctx: *d.Ctx, gid: Id) void {
    const s = &ctx.st.seguranca;
    if (!s.priv.lida) return;
    mudar(ctx, .{ .servidor_dms = .{ .guild = gid, .permitir = !s.priv.dmsDe(gid) } });
}
