//! Configurações → Privacidade → Históricos: o de nomes (core/historico_perfis.zig), o das
//! calls (core/historico_calls.zig) e o "Visto por último" (core/visto.zig), cada um com o
//! seu interruptor e o "Apagar", que pede um segundo clique. Quem guarda e apaga é
//! ui/historicos_dados.zig (o mapa do visto mora em ui/visto.zig).
const std = @import("std");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const dados = @import("historicos_dados.zig");
const visto = @import("visto.zig");
const msg_cache = @import("../net/msg_cache.zig");

/// O botão "Apagar" armado (o segundo clique em até 5 s apaga).
var armado: enum { nada, perfis, calls, visto } = .nada;
var armado_ms: i64 = 0;
const prazo_ms: i64 = 5000;

/// `p` é a página das configurações (settings.zig).
pub fn section(p: anytype) void {
    const ctx = p.ctx;
    const s = &ctx.st.settings;
    if (armado != .nada and ctx.now_ms - armado_ms > prazo_ms) armado = .nada;
    if (armado != .nada) anim.atClock(armado_ms + prazo_ms + 1);
    dados.pedirTamanhos(ctx.now_ms);
    const t = dados.tamanhos();
    p.divider();
    p.heading(i18n.tr("Históricos", "History"));
    p.note(i18n.tr("Guardados só neste computador, na pasta das configurações (o \"Apagar cache\" não leva). Só entra o que o Discord já manda para o app aberto: nada é pedido a mais por causa deles.", "Kept on this computer only, in the settings folder (\"Clear cache\" doesn't touch them). Only what Discord already sends to the open app goes in: nothing extra is requested for them."));
    p.toggle(i18n.tr("Histórico de nomes", "Name history"), i18n.tr("Os nomes de exibição, @usuários, apelidos e fotos que cada pessoa já usou, com as datas, no perfil dela (\"Nomes anteriores\"), e a busca \"Quem já se chamou…\" no perfil completo. A primeira vez que alguém aparece vale como ponto de partida; depois, só as mudanças. Desligado, nada é anotado nem lido.", "The display names, usernames, nicknames and pictures each person has used, with dates, in their profile (\"Previous names\"), and the \"Who used to be called…\" search in the full profile. The first time someone shows up is the starting point; after that, only changes. Off: nothing is recorded or read."), &s.profile_history);
    var sb: [24]u8 = undefined;
    var lb: [96]u8 = undefined;
    if (armado == .perfis) {
        if (p.button(i18n.tr("Clique de novo para apagar o histórico de nomes", "Click again to delete the name history"), true)) {
            dados.apagar(true, false, ctx.now_ms);
            armado = .nada;
            ctx.st.showToast(ctx.now_ms, false, "histórico de nomes apagado", "name history deleted", .{});
        }
    } else if (p.buttonSoft(i18n.fmt(&lb, "Apagar histórico de nomes ({s})", "Delete name history ({s})", .{msg_cache.formatSize(&sb, t.perfis, i18n.en())}))) {
        armado = .perfis;
        armado_ms = ctx.now_ms;
    }
    p.toggle(i18n.tr("Histórico das calls", "Call history"), i18n.tr("Quem entrou e saiu de cada canal de voz, quando e por quanto tempo (\"Histórico da call\" no menu do canal). Só o que o app viu enquanto estava aberto; quem ainda estava na call quando ele fechou fica marcado. Um arquivo por mês, os de mais de 90 dias saem.", "Who joined and left each voice channel, when and for how long (\"Call history\" in the channel's menu). Only what the app saw while it was open; anyone still in the call when it closed is marked. One file per month; months older than 90 days are removed."), &s.call_history);
    var sb2: [24]u8 = undefined;
    var lb2: [96]u8 = undefined;
    if (armado == .calls) {
        if (p.button(i18n.tr("Clique de novo para apagar o histórico das calls", "Click again to delete the call history"), true)) {
            dados.apagar(false, true, ctx.now_ms);
            armado = .nada;
            ctx.st.showToast(ctx.now_ms, false, "histórico das calls apagado", "call history deleted", .{});
        }
    } else if (p.buttonSoft(i18n.fmt(&lb2, "Apagar histórico das calls ({s})", "Delete call history ({s})", .{msg_cache.formatSize(&sb2, t.calls, i18n.en())}))) {
        armado = .calls;
        armado_ms = ctx.now_ms;
    }
    p.toggle(i18n.tr("Visto por último", "Last seen"), i18n.tr("Quando o app viu cada amigo (e cada pessoa de DM) online pela última vez, no perfil e no topo da DM quando a pessoa está offline. Só o que o app viu aberto: quem fica invisível parece offline. Um arquivo pequeno por conta; quem deixa de ser amigo e o visto há mais de 90 dias saem. Desligado, nada é anotado nem lido.", "When the app last saw each friend (and each DM partner) online, on their profile and in the DM header while they're offline. Only what the app saw while open: invisible people look offline. One small file per account; ex-friends and anything older than 90 days are removed. Off: nothing is recorded or read."), &s.last_seen);
    var sb3: [24]u8 = undefined;
    var lb3: [96]u8 = undefined;
    if (armado == .visto) {
        if (p.button(i18n.tr("Clique de novo para apagar o visto por último", "Click again to delete last seen"), true)) {
            visto.apagar();
            armado = .nada;
            ctx.st.showToast(ctx.now_ms, false, "visto por último apagado", "last seen deleted", .{});
        }
    } else if (p.buttonSoft(i18n.fmt(&lb3, "Apagar visto por último ({s})", "Delete last seen ({s})", .{msg_cache.formatSize(&sb3, visto.tamanho(), i18n.en())}))) {
        armado = .visto;
        armado_ms = ctx.now_ms;
    }
    if (dados.callsCheio()) p.note(i18n.tr("O histórico das calls deste mês chegou ao limite (8 MB): as próximas entram no mês que vem.", "This month's call history is full (8 MB): new calls go in from next month."));
}
