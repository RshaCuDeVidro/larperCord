//! Quando o cartão "O que há de novo" (ui/novidades.zig) abre sozinho: uma vez por sessão,
//! com a conta já aberta (na instalação nova, depois de entrar pela primeira vez), se
//! core/novidades.zig diz que esta versão ainda não foi vista. A versão vista vai para as
//! configurações na hora em que o cartão abre (fechar o app no meio não o mostra de novo),
//! e vale para qualquer jeito de atualizar: pelo app, pelo pacman ou pelo AUR.
//!
//! O QA e os prints nunca abrem o cartão sozinhos (lá as configurações nem são lidas):
//! só com LARPER_NOVIDADES pedindo, "tour" ou uma versão ("0.8.1"), e ":<página>" para
//! começar numa página ("0.8.1:20"). A demonstração no navegador não guarda nada: lá ele
//! só abre pelas Configurações.
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const nov = @import("core/novidades.zig");
const card = @import("ui/novidades.zig");
const updater = @import("net/updater.zig");
const sys = @import("platform/sys.zig");

pub fn quadro(app: *App) void {
    if (app.novidades_decididas) return;
    if (!app.store.ready or app.login.visible()) return;
    app.novidades_decididas = true;
    if (c.SDL_getenv("LARPER_NOVIDADES")) |v| return pedido(std.mem.span(v));
    if (app.opts.qa or app.opts.shot != null or comptime sys.web) return;
    const set = &app.st.settings;
    // (Uma cópia: `vistaDepois` pode devolver a própria vista, e ela é sobrescrita.)
    var vb: [64]u8 = undefined;
    const n = @min(set.whats_new_seen.len, vb.len);
    const vista = vb[0..n];
    @memcpy(vista, set.whats_new_seen.slice()[0..n]);
    const modo = nov.decidir(vista, app.config_nova, updater.current);
    // Sem nada para mostrar (uma versão de antes do primeiro cartão) também conta como
    // vista: a próxima decide a partir dela.
    if (modo != .nada) _ = card.abrirEm(modo, updater.current, 0);
    const depois = nov.vistaDepois(vista, updater.current);
    if (!std.mem.eql(u8, depois, vista)) {
        set.whats_new_seen.set(depois);
        app.saveSettings();
    }
}

/// LARPER_NOVIDADES: "tour[:página]" ou "<versão>[:página]".
fn pedido(v: []const u8) void {
    var it = std.mem.splitScalar(u8, v, ':');
    const qual = it.next() orelse return;
    const pg = std.fmt.parseInt(usize, it.next() orelse "0", 10) catch 0;
    if (std.mem.eql(u8, qual, "tour")) {
        _ = card.abrirEm(.tour, updater.current, pg);
    } else if (nov.nomeSeguro(qual)) {
        _ = card.abrirEm(.versao, qual, pg);
    }
}
