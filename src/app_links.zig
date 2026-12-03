//! Os links discord:// que o sistema manda: o argumento de quem abriu o app (main.zig) ou o
//! link que um segundo larperCord passou para este (platform/instance.zig, Wake.link). A
//! janela aparece na hora e o link abre assim que a conta estiver pronta, pelo mesmo
//! caminho do clique num link da conversa: canal e mensagem aqui, convite no cartão de
//! entrar (sempre um clique de quem usa), perfil no perfil grande, e as páginas que o app
//! não tem (a loja, as configurações da conta…) no navegador (core/links.zig `Destino`).
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const links = @import("core/links.zig");
const types = @import("core/types.zig");
const Instance = @import("core/janela.zig").Instance;
const instance = @import("platform/instance.zig");
const platform = @import("platform/window.zig");
const att = @import("ui/attachments.zig");
const invites = @import("ui/invites.zig");
const app_iniciar = @import("app_iniciar.zig");
const nowMs = @import("net/fake_gateway.zig").nowMs;

/// O último link que chegou, esperando a conta ficar pronta.
var pend_buf: [Instance.link_max]u8 = undefined;
var pend_len: usize = 0;
var pendente = false;
/// O perfil de alguém que a conta ainda não conhece: pedido ao Discord, abre quando a
/// pessoa chegar (ou desiste em `perfil_espera_ms`).
var perfil: ?struct { id: types.Id, ate_ms: i64 } = null;
const perfil_espera_ms = 8000;
var wake_type: u32 = 0;

/// Um link para abrir: a janela vem para a frente já, o link quando der.
pub fn pedir(app: *App, url: []const u8) void {
    const n = @min(url.len, pend_buf.len);
    @memcpy(pend_buf[0..n], url[0..n]);
    pend_len = n;
    pendente = true;
    wake_type = app.win.wake_type;
    // Aberto escondido (início automático) e chegou um link: a janela aparece.
    app_iniciar.acabou();
    app.showWindow();
    app.gate.redraw();
    tick(app);
}

/// Wake.link: o link que o segundo larperCord mandou.
pub fn recebido(app: *App) void {
    var b: [Instance.link_max]u8 = undefined;
    const url = instance.takeLink(&b) orelse return app.showWindow();
    pedir(app, url);
}

/// A cada volta do laço; sem nada esperando, dois testes.
pub fn tick(app: *App) void {
    if (perfil) |p| {
        if (app.store.user(p.id) != null) {
            perfil = null;
            app.st.popup = .{ .profile_full = .{ .user = p.id } };
            app.gate.redraw();
        } else if (nowMs() >= p.ate_ms) {
            perfil = null;
            app.st.showToast(nowMs(), true, "não consegui abrir o perfil desse link", "couldn't open the profile from that link", .{});
            app.gate.redraw();
        }
    }
    if (!pendente) return;
    // Na tela de login ou ainda conectando: espera (o link fica guardado).
    if (!app.store.ready) return;
    pendente = false;
    abrir(app, pend_buf[0..pend_len]);
    app.gate.redraw();
}

fn abrir(app: *App, url: []const u8) void {
    const st = &app.st;
    var pb: [512]u8 = undefined;
    const dest = links.parseDestino(&pb, url) orelse
        return st.showToast(nowMs(), true, "o larperCord não abre esse tipo de link", "larperCord can't open this kind of link", .{});
    switch (dest) {
        .inicio => {},
        .canal => |l| {
            const cs = app.store.channel(l.channel) orelse {
                // Um canal que esta conta não vê: quem sabe o navegador, com outra conta.
                st.showToast(nowMs(), false, "esse canal não está nesta conta: abrindo no navegador", "that channel isn't on this account: opening in the browser", .{});
                return noNavegador(l);
            };
            if (!cs.info.hasChat()) return noNavegador(l);
            app.handle(.{ .open_message = .{ .channel = l.channel, .id = l.message } });
        },
        .servidor => |g| {
            if (app.store.guild(g) == null) return st.showToast(nowMs(), true, "você não está nesse servidor", "you're not in that server", .{});
            app.handle(.{ .select_guild = g });
        },
        // O cartão de entrar, com o servidor à vista: entrar continua sendo um clique.
        .convite => |code| invites.abrirCom(st, code.slice()),
        .usuario => |id| {
            if (app.store.user(id) != null) {
                st.popup = .{ .profile_full = .{ .user = id } };
                return;
            }
            app.handle(.{ .want_profile = .{ .user = id, .guild = 0 } });
            perfil = .{ .id = id, .ate_ms = nowMs() + perfil_espera_ms };
            // Sem resposta, nada acorda o laço: um alarme para desistir na hora.
            _ = c.SDL_AddTimer(perfil_espera_ms + 100, acordar, null);
        },
        .web => |path| {
            var ub: [300]u8 = undefined;
            att.openUrl(std.fmt.bufPrint(&ub, "https://discord.com/{s}", .{path}) catch return);
        },
    }
}

fn noNavegador(l: links.MessageLink) void {
    var gb: [24]u8 = undefined;
    var ub: [128]u8 = undefined;
    const g = if (l.guild == 0) "@me" else std.fmt.bufPrint(&gb, "{d}", .{l.guild}) catch return;
    const url = if (l.message != 0)
        std.fmt.bufPrint(&ub, "https://discord.com/channels/{s}/{d}/{d}", .{ g, l.channel, l.message }) catch return
    else
        std.fmt.bufPrint(&ub, "https://discord.com/channels/{s}/{d}", .{ g, l.channel }) catch return;
    att.openUrl(url);
}

fn acordar(_: ?*anyopaque, _: c.SDL_TimerID, _: u32) callconv(.c) u32 {
    platform.Window.wake(wake_type, .tick);
    return 0;
}
