//! Presença do Spotify: o que está tocando no Spotify do computador vira a
//! nossa atividade ("Ouvindo Spotify"), sem aplicação nenhuma, num lugar só dela
//! na lista de atividades (net/rpc_proto.zig `Presence.setMusic`): o Rich Presence
//! de um jogo e o jogo aberto não a apagam, nem ela a eles. A detecção fica em
//! platform/spotify.zig (uma thread que olha de 3 s em 3 s e acorda a interface
//! quando muda); aqui é o colar: opção ligada, a faixa nova vai para a conta.
//! Desligada, a detecção para e a atividade limpa. No QA, a detecção é injetada
//! (não há thread: o Spotify de quem testa não entra no caminho).
const std = @import("std");
const App = @import("../app.zig").App;
const ev = @import("../core/event.zig");
const proto = @import("rpc_proto.zig");
const spotify = @import("../platform/spotify.zig");
const platform = @import("../platform/window.zig");
const nowMs = @import("fake_gateway.zig").nowMs;

/// A última atividade mandada era do Spotify (ao desligar, manda limpar).
var showing = false;

/// Uma vez por quadro: começa e para a detecção (o resto chega por `pump`).
pub fn frame(app: *App) void {
    const want = app.st.settings.spotify_presence and app.store.ready;
    if (!want) {
        if (spotify.running()) spotify.stop();
        if (showing) send(app, null);
        return;
    }
    // O QA injeta (spotify.qaInject): a thread de verdade encontraria o
    // Spotify de quem testa e disputaria com a injeção.
    if (!spotify.running() and !app.opts.qa) _ = spotify.start(.{ .ctx = app, .f = wake });
    pump(app);
}

/// A thread viu mudança: acorda a interface como a rede acorda (vale com a janela
/// na bandeja, sem quadro nenhum).
fn wake(ctx: *anyopaque) void {
    const app: *App = @ptrCast(@alignCast(ctx));
    if (!app.gw_signaled.swap(true, .acq_rel)) platform.Window.wake(app.win.wake_type, .gateway);
}

/// Junto com os eventos da rede (e a cada quadro): a faixa nova, se houver.
pub fn pump(app: *App) void {
    var novo: ?spotify.Track = null;
    if (!spotify.take(&novo)) return;
    if (!app.st.settings.spotify_presence or !app.store.ready) return;
    if (novo) |*t| {
        const copy = std.heap.c_allocator.create(proto.Activity) catch return;
        spotify.buildActivity(t, nowMs(), copy);
        send(app, copy);
    } else if (showing) send(app, null);
}

/// Para a conta conectada (null limpa).
fn send(app: *App, act: ?*proto.Activity) void {
    const command: ev.Command = .{ .set_music = act };
    switch (app.net) {
        .none => {
            if (act) |a| std.heap.c_allocator.destroy(a);
            showing = false;
            return;
        },
        .fake => |*g| g.commands.push(command),
        .real => |*g| g.commands.push(command),
    }
    showing = act != null;
}

/// Ao fechar o app: para a detecção (a atividade morre com a sessão).
pub fn shutdown() void {
    spotify.stop();
}
