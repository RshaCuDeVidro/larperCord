//! Configurações → Conexões: as contas de outros serviços ligadas à sua (Steam, GitHub,
//! Spotify…), com "Mostrar no perfil", "Mostrar como atividade" e "Remover" (um segundo
//! clique confirma). Conectar uma nova abre a página do serviço no navegador (o link que
//! o Discord manda): a autorização termina lá, com o Discord aberto no navegador, e
//! "Atualizar" traz a conexão nova.
const std = @import("std");
const d = @import("draw.zig");
const i18n = @import("i18n.zig");
const seg = @import("../core/seguranca.zig");
const servidor_ui = @import("servidor.zig");

/// A conexão esperando o segundo clique de "Remover" (o índice na lista + 1).
var confirmar: usize = 0;

pub fn page(p: anytype) void {
    const ctx = p.ctx;
    const s = &ctx.st.seguranca;
    p.title(i18n.tr("Conexões", "Connections"));
    p.note(i18n.tr("Contas de outros serviços ligadas à sua conta do Discord.", "Accounts from other services linked to your Discord account."));
    if (ctx.store.demo) return p.note(i18n.tr("Na demonstração não há conta no Discord: as conexões aparecem com uma conta de verdade.", "The demo has no Discord account: connections show up with a real account."));
    if (s.conexoes_carga == .nada) ctx.act(.{ .seguranca = .conexoes });
    const carregando = s.indo.contains(.conexoes);
    if (p.buttonSoft(if (carregando) i18n.tr("Atualizando…", "Refreshing…") else i18n.tr("Atualizar", "Refresh")) and !carregando) ctx.act(.{ .seguranca = .conexoes });
    switch (s.conexoes_carga) {
        .nada, .carregando => p.note(i18n.tr("Carregando as conexões…", "Loading connections…")),
        .falhou => {
            var b: [300]u8 = undefined;
            p.note(if (s.erroDe(.conexoes)) |why| i18n.fmt(&b, "Não deu para ver as conexões: {s}", "Couldn't load the connections: {s}", .{why}) else i18n.tr("Não deu para ver as conexões.", "Couldn't load the connections."));
        },
        .ok => lista(p),
    }
    novas(p);
}

fn lista(p: anytype) void {
    const ctx = p.ctx;
    const s = &ctx.st.seguranca;
    if (s.conexoes.len == 0) return p.note(i18n.tr("Nenhuma conexão.", "No connections."));
    const mudando = s.indo.contains(.conexao_mudar) or s.indo.contains(.conexao_remover);
    for (s.conexoes, 0..) |*cx, i| {
        p.heading(seg.nomeTipo(cx.tipo.slice()));
        const nome = cx.nome.slice();
        var nb: [160]u8 = undefined;
        const linha = if (cx.revogada)
            i18n.fmt(&nb, "{s} (desconectada pelo serviço: conecte de novo)", "{s} (revoked by the service: connect it again)", .{nome})
        else if (cx.verificada)
            i18n.fmt(&nb, "{s} ✓", "{s} ✓", .{nome})
        else
            nome;
        p.line(.semibold, 15, if (cx.revogada) ctx.col(.danger) else ctx.col(.text), linha, 28);
        var vis = cx.visivel;
        p.toggleIf(i18n.tr("Mostrar no perfil", "Display on profile"), "", &vis, !mudando);
        if (vis != cx.visivel) ctx.act(.{ .seguranca = .{ .conexao_mudar = .{ .tipo = cx.tipo, .id = cx.id, .campo = .visivel, .valor = vis } } });
        var atv = cx.atividade;
        p.toggleIf(i18n.tr("Mostrar como atividade", "Display as activity"), "", &atv, !mudando);
        if (atv != cx.atividade) ctx.act(.{ .seguranca = .{ .conexao_mudar = .{ .tipo = cx.tipo, .id = cx.id, .campo = .atividade, .valor = atv } } });
        const conf = confirmar == i + 1;
        if (p.button(if (conf) i18n.tr("Clique de novo para remover", "Click again to remove") else i18n.tr("Remover", "Remove"), true) and !mudando) {
            if (!conf) confirmar = i + 1 else {
                confirmar = 0;
                ctx.act(.{ .seguranca = .{ .conexao_remover = .{ .tipo = cx.tipo, .id = cx.id } } });
            }
        }
    }
    p.note(i18n.tr("Remover uma conexão também tira você dos servidores em que entrou por ela.", "Removing a connection also removes you from servers you joined through it."));
}

/// Os serviços que dá para conectar daqui: cada um abre a página dele no navegador.
fn novas(p: anytype) void {
    const ctx = p.ctx;
    const s = &ctx.st.seguranca;
    p.heading(i18n.tr("Conectar uma conta", "Add a connection"));
    p.note(i18n.tr("A página do serviço abre no navegador. Termine lá com o Discord aberto nesse navegador e depois toque em Atualizar.", "The service's page opens in your browser. Finish there while signed in to Discord in that browser, then press Refresh."));
    const indo = s.indo.contains(.conexao_autorizar);
    var x = p.x;
    const fam = p.font(.semibold);
    for (seg.tipos_conectaveis) |tp| {
        const lbl = seg.nomeTipo(tp);
        const bw = d.width(fam, 14, lbl) + 28;
        if (x + bw > p.x + p.w and x > p.x) {
            x = p.x;
            p.y += 38;
        }
        const br: d.Rect = .{ .x = x, .y = p.y, .w = bw, .h = 30 };
        if (servidor_ui.botaoEm(ctx, p.dl, p.id(), br, lbl, .suave, !indo))
            ctx.act(.{ .seguranca = .{ .conexao_autorizar = .init(tp) } });
        x += bw + 8;
    }
    p.y += 46;
}
