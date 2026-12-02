//! "Ausente" sozinho (core/ausente.zig) do lado da interface: conta o último toque na
//! janela (e, onde o sistema diz, em qualquer outra: platform/ocioso.zig), vê a janela
//! ir para a bandeja e manda para a conta conectada só quando o resultado muda. O
//! status escolhido não muda: a rede põe "ausente" no op 3 no lugar do "online"
//! (net/conta_net.zig) e manda `afk`/`since`.
//!
//! Custo: um toque é guardar um número; cada volta do laço compara três; o relógio
//! que acorda o app a cada minuto confere se passou do tempo (sem nenhum timer a
//! mais) e, só quando o app em si já está parado, pergunta ao sistema.
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const ausente = @import("core/ausente.zig");
const ocioso = @import("platform/ocioso.zig");
const nowMs = @import("net/fake_gateway.zig").nowMs;

var machine: ausente.Machine = .{};
/// O último mandado, e para qual sessão (o READY de outra conta, ou de novo, recomeça).
var sent: ?ausente.Away = null;
var sent_session: i64 = 0;

/// Um evento do SDL numa das janelas: teclado, mouse, roda, toque, caneta ou a
/// janela ganhando o foco contam como alguém mexendo.
pub fn sdlEvent(t: u32, now_ms: i64) void {
    switch (t) {
        c.SDL_EVENT_KEY_DOWN,
        c.SDL_EVENT_TEXT_INPUT,
        c.SDL_EVENT_MOUSE_MOTION,
        c.SDL_EVENT_MOUSE_BUTTON_DOWN,
        c.SDL_EVENT_MOUSE_WHEEL,
        c.SDL_EVENT_FINGER_DOWN,
        c.SDL_EVENT_FINGER_MOTION,
        c.SDL_EVENT_PEN_DOWN,
        c.SDL_EVENT_PEN_MOTION,
        c.SDL_EVENT_WINDOW_FOCUS_GAINED,
        => machine.input(now_ms),
        else => {},
    }
}

/// O tempo sem mexer até ficar ausente (null = nunca). O QA não mexe no mouse do
/// sistema: lá nunca fica ausente sozinho (a bandeja continua valendo).
fn afterMs(app: *const App) ?i64 {
    if (app.opts.qa) return null;
    const s = &app.st.settings;
    if (!s.auto_idle) return null;
    return @as(i64, std.math.clamp(s.idle_minutes, 1, 240)) * 60_000;
}

/// A cada volta do laço: só compara, e manda quando muda.
pub fn update(app: *App) void {
    if (!app.store.ready or app.net == .none) return;
    const a = machine.step(nowMs(), afterMs(app), app.in_tray);
    if (sent_session == app.ready_ms) if (sent) |x| if (x.eql(a)) return;
    sent = a;
    sent_session = app.ready_ms;
    app.cmd(.{ .set_away = a });
}

/// O último toque numa janela do app (o mesmo relógio de `nowMs`). 0: nenhum ainda.
pub fn lastInputMs() i64 {
    return machine.last_input_ms;
}

/// No relógio do minuto (o único que acorda o app parado): pergunta ao sistema se
/// alguém mexeu em outra janela, quando o app já está perto do tempo ou passou dele,
/// e confere.
pub fn tick(app: *App) void {
    if (afterMs(app)) |after| {
        const now = nowMs();
        // O relógio só passa de minuto em minuto: o próximo tique já seria tarde.
        if (now - machine.last_input_ms >= after - 61_000) {
            if (ocioso.idleMs()) |ms| machine.systemIdle(ms, now);
        }
    }
    update(app);
}
