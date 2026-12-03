//! Aberto com --hidden (o que o início automático passa com "Começar minimizado na
//! bandeja"): a janela nasce escondida (platform/window.zig `start_hidden`) e fica assim,
//! só com o ícone na bandeja, quando dá para voltar por ele. Sem a bandeja, com a tela de
//! login ou sem painel depois da espera, ela aparece (core/iniciar.zig `inicioEscondido`).
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const platform = @import("platform/window.zig");
const tray = @import("platform/tray.zig");
const ini = @import("core/iniciar.zig");
const app_accounts = @import("app_accounts.zig");

var pendente = std.atomic.Value(bool).init(false);
var desde_ms: u64 = 0;
var timer: c.SDL_TimerID = 0;
var wake_type: u32 = 0;

/// Logo depois de criar o app. Sem --hidden, nada.
pub fn comecar(app: *App) void {
    if (!platform.start_hidden) return;
    pendente.store(true, .release);
    desde_ms = c.SDL_GetTicks();
    wake_type = app.win.wake_type;
    // Nada acorda o laço quando o painel do sistema aparece: um tique por segundo até
    // decidir (no máximo `ini.espera_max_ms`).
    timer = c.SDL_AddTimer(1000, tique, null);
}

fn tique(_: ?*anyopaque, _: c.SDL_TimerID, _: u32) callconv(.c) u32 {
    if (!pendente.load(.acquire)) return 0;
    platform.Window.wake(wake_type, .tick);
    return 1000;
}

/// A cada volta do laço; depois de decidir, só um teste.
pub fn tick(app: *App) void {
    if (!pendente.load(.acquire)) return;
    // A janela já apareceu por outro caminho (o clique no ícone, um segundo larperCord).
    if (app.win.flags() & c.SDL_WINDOW_HIDDEN == 0) return acabou();
    const what = ini.inicioEscondido(.{
        .procurando_conta = app_accounts.lookupRunning(),
        .pede_login = app.login.phase == .form,
        .fechar_para_bandeja = app.st.settings.close_to_tray,
        .painel = tray.hostAvailable(),
        .passou_ms = c.SDL_GetTicks() -| desde_ms,
    });
    switch (what) {
        .esperar => return,
        .bandeja => if (!app.startInTray()) app.showWindow(),
        .mostrar => app.showWindow(),
    }
    acabou();
    app.gate.redraw();
}

/// Mostrar a janela por outro caminho (um link discord:// que chegou) também encerra a
/// espera.
pub fn acabou() void {
    pendente.store(false, .release);
    if (timer != 0) _ = c.SDL_RemoveTimer(timer);
    timer = 0;
}
