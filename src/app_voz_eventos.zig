//! Voz e eventos do lado do app (core/voz_eventos.zig): manda os cliques para a rede,
//! marca o que já foi pedido (os sons, a lista dos eventos), mostra o interesse na hora,
//! toca o som da mesa do Discord que chega na nossa call (net/sons_audio.zig) e entrega
//! cada resposta à tela dela (ui/palco.zig, ui/status_voz.zig, ui/eventos.zig) ou vira
//! um aviso com o porquê que o Discord escreveu.
const std = @import("std");
const App = @import("app.zig").App;
const ev = @import("core/event.zig");
const types = @import("core/types.zig");
const ve = @import("core/voz_eventos.zig");
const sons = @import("core/sons_discord.zig");
const servidor = @import("core/servidor.zig");
const sons_audio = @import("net/sons_audio.zig");
const voz_audio = @import("net/voz_audio.zig");
const i18n = @import("ui/i18n.zig");
const nowMs = @import("net/fake_gateway.zig").nowMs;
const Id = types.Id;

const ca = std.heap.c_allocator;

/// O "Tenho interesse" que ainda não teve resposta (para voltar, se o Discord recusar).
const Interesse = struct { req: u32, evento: Id, on: bool };
var interesses: [8]Interesse = @splat(.{ .req = 0, .evento = 0, .on = false });

/// Os sons da mesa do Discord que pedimos e ainda não responderam: na resposta (204), o som
/// toca aqui também, se o eco do gateway ainda não tocou (core/sons_discord.zig `Proprios`).
const Tocar = struct { req: u32 = 0, channel: Id = 0, som: Id = 0, volume: f32 = 1 };
var tocando: [8]Tocar = @splat(.{});
var proprios: sons.Proprios = .{};

pub fn handle(app: *App, cmd: ve.Cmd) void {
    if (app.net == .none) return cmd.deinit();
    const s = &app.store.ve;
    switch (cmd) {
        .sons => |x| {
            if (x.padrao) s.sons_padrao = .pedido;
            for (x.guilds) |g| s.sons_pedidos.put(app.store.gpa, g, {}) catch {};
        },
        .eventos => |x| s.eventos_carga.put(app.store.gpa, x.guild, .pedido) catch {},
        .interesse => |x| {
            s.interesseLocal(x.evento, x.on);
            for (&interesses) |*it| if (it.req == 0) {
                it.* = .{ .req = x.req, .evento = x.evento, .on = x.on };
                break;
            };
        },
        .tocar => |x| {
            // Sem lugar vazio, o mais velho dá lugar (a resposta dele já devia ter vindo).
            var lugar: usize = 0;
            for (tocando, 0..) |it, i| if (it.req == 0) {
                lugar = i;
                break;
            };
            tocando[lugar] = .{ .req = x.req, .channel = x.channel, .som = x.som.id, .volume = x.som.volume };
        },
        else => {},
    }
    app.cmd(.{ .voz_eventos = cmd });
}

/// Antes do Store: tocar o som que chegou, tirar o status dos canais que não vieram na
/// lista inteira do servidor, e o que era de um servidor de que saímos.
pub fn antes(app: *App, e: ev.Event) void {
    switch (e) {
        .voz_eventos => |x| switch (x) {
            .efeito => |ef| if (ef.som != 0) tocarSe(app, ef),
            .statuses => |st| app.store.ve.statusFora(app.store.gpa, app.store.channelsOf(st.guild), st.lista),
            .feito => |f| feito(app, f),
            else => {},
        },
        .guild_delete => |gid| app.store.ve.semServidor(app.store.gpa, gid, app.store.channelsOf(gid)),
        else => {},
    }
}

/// Um som da mesa do Discord tocado na call em que estamos: toca aqui, na saída da call,
/// com o volume dele e o das Configurações. Ensurdecido ou desligado, não. O nosso próprio
/// toca uma vez só, no eco ou na resposta do POST, o que vier primeiro.
fn tocarSe(app: *App, ef: @import("core/efeitos_voz.zig").Efeito) void {
    if (ef.user != 0 and ef.user == app.store.me and !proprios.chegou(ef.som, ef.channel, .eco, nowMs())) return;
    tocarAqui(app, ef.channel, ef.som, ef.volume);
}

fn tocarAqui(app: *App, channel: Id, som: Id, volume: f32) void {
    const st = &app.st;
    const vc = st.voice orelse return;
    if (vc != channel) return;
    const surdo = st.deafened or voz_audio.sh.server_deaf.load(.acquire);
    if (!sons.toca(st.settings.discord_sounds, st.settings.discord_sounds_volume, surdo)) return;
    _ = sons_audio.tocar(som, sons.ganho(volume, st.settings.discord_sounds_volume));
}

fn feito(app: *App, f: ve.Feito) void {
    const st = &app.st;
    if (f.acao == .tocar) for (&tocando) |*it| if (it.req == f.req and it.req != 0) {
        const x = it.*;
        it.* = .{};
        // O Discord aceitou (204): toca para nós também, se o eco ainda não tocou.
        if (f.ok and proprios.chegou(x.som, x.channel, .resposta, nowMs())) tocarAqui(app, x.channel, x.som, x.volume);
        break;
    };
    // As telas com diálogo cuidam do que é delas.
    if (@import("ui/palco.zig").feito(st, f)) return;
    if (@import("ui/status_voz.zig").feito(st, f)) return;
    if (@import("ui/eventos.zig").feito(st, f)) return;
    if (f.acao == .interesse) {
        for (&interesses) |*it| if (it.req == f.req and it.req != 0) {
            // Recusou: o clique volta.
            if (!f.ok) app.store.ve.interesseLocal(it.evento, !it.on);
            it.req = 0;
            break;
        };
    }
    if (f.ok) return;
    const m = f.motivo.texto();
    const e = servidor.erro(f.status, f.code);
    const porque = if (m.len > 0) m else i18n.tr(e.pt, e.en);
    switch (f.acao) {
        .tocar => st.showToast(nowMs(), true, "o Discord não tocou o som: {s}", "Discord didn't play the sound: {s}", .{porque}),
        .efeito => st.showToast(nowMs(), true, "o Discord não mandou a reação: {s}", "Discord didn't send the reaction: {s}", .{porque}),
        .palco_voz => st.showToast(nowMs(), true, "o palco não mudou: {s}", "the stage didn't change: {s}", .{porque}),
        .interesse => st.showToast(nowMs(), true, "o interesse não foi marcado: {s}", "the interest wasn't saved: {s}", .{porque}),
        else => st.showToast(nowMs(), true, "o Discord recusou: {s}", "Discord refused: {s}", .{porque}),
    }
}

/// Mudou o nosso lugar num palco (o VOICE_STATE_UPDATE nosso, já no Store): o aviso.
pub fn meuPalco(app: *App, antes_f: ev.VoiceFlags, agora: ev.VoiceFlags) void {
    const palco = @import("core/palco.zig");
    const a = palco.lugar(antes_f);
    const b = palco.lugar(agora);
    if (a == b) return;
    const st = &app.st;
    switch (b) {
        .falando => st.showToast(nowMs(), false, "agora você está falando no palco", "you're now a speaker on the stage", .{}),
        .convidado => st.showToast(nowMs(), false, "você foi convidado para falar: aceite na barra da call", "you were invited to speak: accept it on the call bar", .{}),
        .plateia => if (a == .falando or a == .convidado) st.showToast(nowMs(), false, "você está na plateia", "you're in the audience", .{}),
        .mao => st.showToast(nowMs(), false, "mão levantada: os moderadores veem o pedido", "hand raised: the moderators see your request", .{}),
    }
}
