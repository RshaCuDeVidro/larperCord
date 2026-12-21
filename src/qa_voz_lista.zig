//! QA da lista de quem está em cada call, embaixo dos canais de voz: entrar, trocar de canal
//! clicando, ser movido por alguém (o nosso VOICE_STATE_UPDATE com outro canal, sem op 4
//! nosso) e uma call num canal em que o gateway não manda o estado de voz de ninguém, onde
//! quem está nela vem só da conexão de voz (os ops 11 e 13 do servidor de voz de mentira,
//! pela thread de voz da demonstração: net/voice.zig `demoOp`). Quem o app nunca viu vem no
//! op 8; mudo e surdo, só do gateway; o anel de quem fala, da conexão.
//!
//! `QA_SUITE=voz-lista` roda isto.
const std = @import("std");
const App = @import("app.zig").App;
const R = @import("qa_runner.zig");
const Op = R.Op;
const qa = @import("ui/qa.zig");
const gw = @import("net/fake_gateway.zig");
const types = @import("core/types.zig");
const ev = @import("core/event.zig");
const platform = @import("platform/window.zig");
const Id = types.Id;

fn s(name: []const u8) Op {
    return .{ .section = name };
}
fn click(k: []const u8) Op {
    return .{ .click = .{ .mark = k } };
}
fn expect(name: []const u8, f: *const fn (*App) bool) Op {
    return .{ .expect = .{ .name = name, .check = f } };
}
fn expectT(name: []const u8, f: *const fn (*App) bool, ms: u32) Op {
    return .{ .expect = .{ .name = name, .check = f, .timeout_ms = ms } };
}
fn run(f: *const fn (*App) void) Op {
    return .{ .run = f };
}

const me: Id = gw.me_id;
const g0: Id = gw.guildId(0);
const madrugada: Id = gw.channelId(0, 13);
const jogando: Id = gw.channelId(0, 14);
const afk: Id = gw.channelId(0, 15);
/// Dois da demonstração sem estado de voz nenhum, e alguém que o app nunca viu.
const caio: Id = 1004;
const lia: Id = 1006;
const visitante: Id = gw.visitante_voz;

fn mark(comptime fmt: []const u8, args: anytype) []const u8 {
    return comptime std.fmt.comptimePrint(fmt, args);
}

/// A linha de `user` embaixo do canal `ch` está na lista de canais.
fn naLinha(ch: Id, user: Id) bool {
    var b: [64]u8 = undefined;
    const k = std.fmt.bufPrint(&b, "voice-member:{d}:{d}", .{ ch, user }) catch return false;
    return qa.find(k) != null;
}

fn quantasVezes(app: *App, ch: Id, user: Id) usize {
    const cs = app.store.channel(ch) orelse return 0;
    var n: usize = 0;
    for (cs.voice_members.items) |u| {
        if (u == user) n += 1;
    }
    return n;
}

fn empurra(app: *App, e: ev.Event) void {
    app.events.push(e);
    platform.Window.wake(app.win.wake_type, .gateway);
}

/// O primeiro servidor, com as categorias de texto recolhidas: com a barra de voz conectada
/// embaixo, os três canais de voz e quem está neles cabem na tela.
fn openGuild0(app: *App) void {
    app.handle(.{ .select_guild = g0 });
    for ([_]Id{ gw.channelId(0, 0), gw.channelId(0, 3), gw.channelId(0, 8) }) |cat| {
        if (!app.st.collapsed.contains(cat)) app.handle(.{ .toggle_category = cat });
    }
}

/// Na call `ch` (o app e a lista concordam), conectado, e em nenhuma outra linha.
fn soEm(comptime ch: Id) fn (*App) bool {
    return struct {
        fn f(app: *App) bool {
            if (app.st.voice != ch or app.st.voice_status != .connected) return false;
            if (!naLinha(ch, me) or quantasVezes(app, ch, me) != 1) return false;
            for ([_]Id{ madrugada, jogando, afk }) |outro| if (outro != ch and (naLinha(outro, me) or quantasVezes(app, outro, me) != 0)) return false;
            return true;
        }
    }.f;
}

fn movidoPara(comptime ch: Id) fn (*App) void {
    return struct {
        fn f(app: *App) void {
            app.cmd(.{ .demo_voz = .{ .movido = ch } });
        }
    }.f;
}

fn opVoz(comptime op: u8, comptime users: [4]Id) fn (*App) void {
    return struct {
        fn f(app: *App) void {
            app.cmd(.{ .demo_voz = .{ .op = op, .users = users } });
        }
    }.f;
}

var op8_antes: u64 = 0;

fn guardaOp8(_: *App) void {
    op8_antes = gw.sent.member_requests.load(.acquire);
}

/// Os dois da demonstração aparecem embaixo do AFK, cada um uma vez, sem mudo nem surdo.
fn conexaoNaLista(app: *App) bool {
    if (!naLinha(afk, caio) or !naLinha(afk, lia) or !naLinha(afk, me)) return false;
    for ([_]Id{ caio, lia, visitante }) |u| if (quantasVezes(app, afk, u) != 1 or !app.store.voz_conexao.contains(u)) return false;
    return qa.find(mark("voice-flagged:{d}", .{caio})) == null and qa.find(mark("voice-flagged:{d}", .{lia})) == null;
}

/// O visitante não estava no READY: o op 8 saiu (pelo servidor da call) e trouxe o nome, a
/// foto e o apelido de lá.
fn visitanteComNome(app: *App) bool {
    if (gw.sent.member_requests.load(.acquire) <= op8_antes or gw.sent.member_guild.load(.acquire) != g0) return false;
    const u = app.store.user(visitante) orelse return false;
    if (!std.mem.eql(u8, u.name, "visitante")) return false;
    const nick = app.store.nameIn(g0, visitante) orelse return false;
    return std.mem.eql(u8, nick, "Visitante da call") and naLinha(afk, visitante);
}

fn caioFala(app: *App) void {
    empurra(app, .{ .voice_speaking = .{ .user = caio, .speaking = true } });
}

fn caioFalando(_: *App) bool {
    return qa.find(mark("voice-speaking:{d}", .{caio})) != null;
}

fn caioSaiu(app: *App) bool {
    return !naLinha(afk, caio) and quantasVezes(app, afk, caio) == 0 and !app.store.voz_conexao.contains(caio) and
        naLinha(afk, lia) and naLinha(afk, visitante) and qa.find(mark("voice-speaking:{d}", .{caio})) == null;
}

/// O gateway manda o estado de voz da Lia (mutada): ele vale, sem duplicar.
fn liaPeloGateway(app: *App) void {
    empurra(app, .{ .voice_state = .{ .channel = afk, .user = lia, .flags = .{ .self_mute = true }, .guild = g0 } });
}

fn liaUmaVezMutada(app: *App) bool {
    return quantasVezes(app, afk, lia) == 1 and !app.store.voz_conexao.contains(lia) and
        qa.find(mark("voice-flagged:{d}", .{lia})) != null and naLinha(afk, lia);
}

/// Movidos com a conexão de voz aberta: o Store esqueceu a call do AFK, e a conexão anuncia
/// de novo, com o canal novo, quem continua nela. O visitante (só a conexão sabe dele) vem
/// junto, uma vez; o AFK fica sem ele. Antes, a conexão achava que já tinha anunciado e ele
/// sumia da lista.
fn vieramJuntos(app: *App) bool {
    return soEm(madrugada)(app) and naLinha(madrugada, visitante) and quantasVezes(app, madrugada, visitante) == 1 and
        app.store.voz_conexao.contains(visitante) and !naLinha(afk, visitante) and quantasVezes(app, afk, visitante) == 0;
}

/// O servidor de voz diz que a Lia ficou para trás (op 13): ela volta para o AFK, onde o
/// gateway a deixou, uma vez e com o mudo dele.
fn liaFicouNoAfk(app: *App) bool {
    return soEm(madrugada)(app) and quantasVezes(app, afk, lia) == 1 and quantasVezes(app, madrugada, lia) == 0 and
        !app.store.voz_conexao.contains(lia) and naLinha(afk, lia) and qa.find(mark("voice-flagged:{d}", .{lia})) != null;
}

/// Saímos: quem só a conexão conhecia sai junto; a Lia (do gateway) fica no AFK.
fn saiuComTudo(app: *App) bool {
    return foraDeTudo(app) and quantasVezes(app, madrugada, visitante) == 0 and app.store.voz_conexao.count() == 0 and naLinha(afk, lia);
}

fn sair(app: *App) void {
    app.handle(.leave_voice);
}

fn foraDeTudo(app: *App) bool {
    if (app.st.voice != null) return false;
    for ([_]Id{ madrugada, jogando, afk }) |ch| if (naLinha(ch, me) or quantasVezes(app, ch, me) != 0) return false;
    return true;
}

pub const ops = [_]Op{
    s("lista da call: entrar e trocar de canal clicando"),
    run(openGuild0),
    expect("as linhas dos três canais de voz estão na tela", struct {
        fn f(_: *App) bool {
            return qa.find(mark("channel:{d}", .{madrugada})) != null and qa.find(mark("channel:{d}", .{jogando})) != null and qa.find(mark("channel:{d}", .{afk})) != null;
        }
    }.f),
    click(mark("channel:{d}", .{madrugada})),
    expect("clicar na Call da madrugada entra nela e a gente aparece embaixo dela", soEm(madrugada)),
    click(mark("channel:{d}", .{jogando})),
    expect("clicar em Jogando troca de call: a gente sai de uma linha e aparece na outra", soEm(jogando)),

    s("lista da call: movido por alguém"),
    run(movidoPara(madrugada)),
    expect("movido para a Call da madrugada (sem op 4 nosso): a gente aparece nela e sai de Jogando", soEm(madrugada)),
    run(movidoPara(jogando)),
    expect("movido de volta para Jogando: o mesmo", soEm(jogando)),

    s("lista da call: quem só a conexão de voz conhece"),
    run(guardaOp8),
    run(movidoPara(afk)),
    expect("movido para o AFK, onde o gateway não manda o estado de voz de ninguém", soEm(afk)),
    run(opVoz(11, .{ caio, lia, visitante, 0 })),
    expect("o op 11 do servidor de voz põe quem está na call embaixo do canal, uma vez cada, sem mudo nem surdo inventados", conexaoNaLista),
    expectT("quem o app nunca viu vai num op 8 e aparece com o nome e o apelido do servidor", visitanteComNome, 35000),
    run(caioFala),
    expect("o anel de quem fala vale para quem veio da conexão", caioFalando),
    run(opVoz(13, .{ caio, 0, 0, 0 })),
    expect("o op 13 tira da lista só quem saiu", caioSaiu),
    run(liaPeloGateway),
    expect("o estado de voz do gateway vale mais: a Lia continua uma vez só, agora com o mudo", liaUmaVezMutada),
    run(movidoPara(madrugada)),
    expect("movido para outra call com a conexão aberta: quem só ela conhecia vem junto e sai do AFK", vieramJuntos),
    run(opVoz(13, .{ lia, 0, 0, 0 })),
    expect("quem ficou para trás (op 13) volta para o canal em que o gateway a deixou, uma vez", liaFicouNoAfk),
    run(sair),
    expect("sair da call tira a gente e quem só a conexão conhecia da lista", saiuComTudo),
};
