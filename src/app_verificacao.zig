//! A janelinha web do lado do app: o captcha que o Discord pede num pedido (convite,
//! amizade, o pedido guardado pela rede, a troca do QR) e a entrada com e-mail e senha na
//! página do próprio Discord. O processo é platform/webview_proc.zig; a janelinha,
//! platform/webview.zig; as regras, platform/webview_proto.zig e core/captcha.zig.
//!
//! Captcha: a rede manda `Event.captcha` no lugar do erro; aqui a janelinha abre e, com a
//! resposta, o mesmo pedido volta para a rede (`Command.captcha_retry`). Cancelada, sem o
//! WebKitGTK/WebView2 ou com erro, acontece o que acontecia antes (o convite abre no
//! navegador, o pedido de amizade explica) e a janela do app diz por quê.
//!
//! Entrada: o token que a janelinha devolve segue o caminho de um colado no campo
//! (`useToken`, o "Lembrar", o chaveiro ou o Gerenciador de Credenciais).
//!
//! Nunca no QA, na demonstração nem no navegador: lá a janelinha nem é oferecida e o
//! captcha segue como antes.
const std = @import("std");
const App = @import("app.zig").App;
const captcha = @import("core/captcha.zig");
const conta = @import("core/conta.zig");
const proto = @import("platform/webview_proto.zig");
const webview_proc = @import("platform/webview_proc.zig");
const sys = @import("platform/sys.zig");
const proxy = @import("net/proxy.zig");
const remote_auth = @import("net/remote_auth.zig");
const i18n = @import("ui/i18n.zig");
const nowMs = @import("net/fake_gateway.zig").nowMs;

const ca = std.heap.c_allocator;

/// Para quem é a janelinha aberta.
pub const Para = enum { convite, amizade, repetir, qr, login };

/// O que a janela do app (ou o cartão da entrada) mostra.
pub const Fase = enum {
    nada,
    /// A janelinha está aberta.
    aberta,
    /// Este sistema não tem o WebKitGTK (Linux) ou o WebView2 (Windows).
    sem_webview,
    /// Não abriu, ou a página falhou.
    falhou,
    /// A pessoa fechou a janelinha (só a entrada mostra).
    cancelada,
    /// Entrada: a pessoa entrou na página do Discord, mas o token não foi pego; a janelinha
    /// fechou mesmo assim (nunca fica o app do Discord rodando nela).
    nao_capturou,
};

pub const Estado = struct {
    fase: Fase = .nada,
    para: Para = .convite,
    /// Do `repetir`: o que era, pelo caminho do pedido.
    o_que: OQue = .outro,
};

pub const OQue = enum { mensagem, conversa, outro };

var estado: Estado = .{};
/// O pedido da rede esperando a resposta (o QR e a entrada não têm).
var pendente: ?captcha.Pedido = null;
/// O desafio do QR esperando a resposta.
var pendente_qr: ?captcha.Desafio = null;

pub fn snapshot() Estado {
    return estado;
}

/// Dá para abrir a janelinha aqui? (Nunca no QA, na demonstração nem no navegador.)
pub fn disponivel(app: *const App) bool {
    if (comptime sys.web) return false;
    return !app.opts.qa and !app.store.demo;
}

fn pedidoBase(app: *App, tipo: proto.Tipo, titulo: []const u8, proxy_buf: *proxy.Buf) proto.Pedido {
    return .{
        .tipo = tipo,
        .titulo = titulo,
        .escuro = app.themes.mode != .light,
        .proxy = if (proxy.forDiscord(proxy_buf)) |p| p else "",
    };
}

fn oQue(rota: []const u8) OQue {
    if (std.mem.endsWith(u8, rota, "/messages")) return .mensagem;
    if (std.mem.eql(u8, rota, "/users/@me/channels")) return .conversa;
    return .outro;
}

fn abrirCaptcha(app: *App, d: *const captcha.Desafio) bool {
    var pb: proxy.Buf = undefined;
    var p = pedidoBase(app, .captcha, i18n.tr("Verificação de segurança · larperCord", "Security check · larperCord"), &pb);
    p.sitekey = d.sitekey;
    p.rqdata = d.rqdata.slice();
    p.invisivel = d.invisivel;
    p.textos = .{
        .carregando = i18n.tr("Carregando a verificação…", "Loading the check…"),
        .instrucao = i18n.tr("Resolva o desafio abaixo para continuar.", "Complete the check below to continue."),
        .falhou = i18n.tr("A verificação não carregou. Feche esta janela e tente de novo.", "The check didn't load. Close this window and try again."),
        .pronto = i18n.tr("Pronto. Voltando para o larperCord…", "Done. Going back to larperCord…"),
        .botao = i18n.tr("Começar a verificação", "Start the check"),
    };
    return webview_proc.abrir(app.win.wake_type, p);
}

/// A rede mandou um captcha (o pedido passa a ser daqui).
pub fn pedido(app: *App, p: captcha.Pedido) void {
    const para: Para = switch (p.alvo) {
        .convite => .convite,
        .amizade, .amizade_nome => .amizade,
        .repetir, .seguranca => .repetir,
    };
    // Já tem uma aberta, ou aqui não dá: acontece o de antes.
    if (!disponivel(app) or webview_proc.ativo()) {
        desistir(app, p.alvo, false);
        return p.deinit(ca);
    }
    estado = .{ .fase = .aberta, .para = para, .o_que = oQue(p.rota) };
    if (!abrirCaptcha(app, &p.desafio)) {
        estado.fase = .falhou;
        desistir(app, p.alvo, false);
        p.deinit(ca);
        app.st.popup = .verificacao;
        return;
    }
    pendente = p;
    app.st.popup = .verificacao;
}

/// A troca do QR levou um captcha (net/remote_auth.zig acordou a tela).
pub fn qrAcordou(app: *App) void {
    const d = remote_auth.takeDesafio() orelse return;
    if (!disponivel(app) or webview_proc.ativo()) {
        d.deinit(ca);
        return remote_auth.desistirCaptcha(false);
    }
    estado = .{ .fase = .aberta, .para = .qr };
    if (!abrirCaptcha(app, &d)) {
        estado.fase = .falhou;
        d.deinit(ca);
        return remote_auth.desistirCaptcha(false);
    }
    pendente_qr = d;
}

/// "Entrar com e-mail e senha" na tela de entrada.
pub fn entrar(app: *App) void {
    if (!disponivel(app) or webview_proc.ativo()) return;
    var pb: proxy.Buf = undefined;
    const p = pedidoBase(app, .login, i18n.tr("Entrar no Discord · larperCord", "Sign in to Discord · larperCord"), &pb);
    estado = .{ .fase = .aberta, .para = .login };
    if (!webview_proc.abrir(app.win.wake_type, p)) estado.fase = .falhou;
}

/// O que estava aberto não vale mais (Cancelar, Voltar, Esc fora da janela do app).
pub fn cancelar() void {
    if (estado.fase != .aberta) {
        estado = .{};
        return;
    }
    webview_proc.cancel();
}

/// Cancela só se o que está aberto é de `para` (o QR e a entrada têm o próprio Voltar).
pub fn cancelarSe(para: Para) void {
    if (estado.para != para) return;
    if (estado.fase == .aberta) return webview_proc.cancel();
    estado = .{};
}

/// Esquece o que a janela do app mostrava (fechou o aviso de "não deu").
pub fn fecharAviso() void {
    if (estado.fase != .aberta) estado = .{};
}

/// Depois de cada quadro: a janela do app fechou com a janelinha aberta (Esc, clique
/// fora) é cancelar; e o resultado que chegou sem acordar ninguém.
pub fn quadro(app: *App) void {
    if (webview_proc.pronto()) return pump(app);
    if (estado.fase == .aberta and (estado.para == .convite or estado.para == .amizade or estado.para == .repetir) and app.st.popup != .verificacao) cancelar();
    if (estado.fase != .aberta and estado.fase != .nada and (estado.para == .convite or estado.para == .amizade or estado.para == .repetir) and app.st.popup != .verificacao) estado = .{};
}

/// O processo da janelinha terminou (`Wake.webview`).
pub fn pump(app: *App) void {
    var buf: [proto.max_linha]u8 = undefined;
    defer std.crypto.secureZero(u8, &buf);
    const f = webview_proc.colher(&buf) orelse return;
    const para = estado.para;
    const porque: proto.Porque = switch (f) {
        .veio => |r| switch (r) {
            .captcha => |k| if (para != .login) return resolvido(app, k) else .falhou,
            .token => |t| if (para == .login) return entrou(app, t) else .falhou,
            .nao => |why| why,
        },
        .cancelado, .prazo => .cancelado,
        .sumiu, .estragado => .falhou,
    };
    estado.fase = switch (porque) {
        .cancelado, .expirou => .cancelada,
        .sem_webview => .sem_webview,
        .falhou, .pedido => .falhou,
        .nao_capturou => .nao_capturou,
    };
    if (pendente) |p| {
        pendente = null;
        desistir(app, p.alvo, porque == .sem_webview);
        p.deinit(ca);
        // Cancelou: o erro de antes volta para a tela (o convite reabre com o motivo); a
        // janela do app fecha.
        if (estado.fase == .cancelada) {
            const era_convite = estado.para == .convite;
            estado = .{};
            if (app.st.popup == .verificacao or (era_convite and app.st.popup == .none)) app.st.popup = if (era_convite) .join_invite else .none;
        }
    }
    if (pendente_qr) |d| {
        pendente_qr = null;
        d.deinit(ca);
        remote_auth.desistirCaptcha(porque == .sem_webview);
        if (estado.fase == .cancelada) estado = .{};
    }
    // A entrada com e-mail fechada pela pessoa: o cartão volta ao formulário.
    if (para == .login and estado.fase == .cancelada) {
        estado = .{};
        app.login.web_open = false;
    }
}

/// A resposta do captcha: o mesmo pedido sai de novo.
fn resolvido(app: *App, chave: []const u8) void {
    estado = .{};
    if (pendente_qr) |d| {
        pendente_qr = null;
        d.deinit(ca);
        const k = captcha.Segredo.dupe(ca, chave) catch return remote_auth.desistirCaptcha(false);
        return remote_auth.responderCaptcha(k);
    }
    const p = pendente orelse return;
    pendente = null;
    const k = captcha.Segredo.dupe(ca, chave) catch {
        desistir(app, p.alvo, false);
        return p.deinit(ca);
    };
    if (p.rota.len > 0) ca.free(p.rota);
    const st = &app.st;
    switch (p.alvo) {
        // De volta ao convite, que mostra "Entrando…" até a resposta.
        .convite => {
            @import("ui/invites.zig").join_state = .joining;
            st.popup = .join_invite;
        },
        else => if (st.popup == .verificacao) {
            st.popup = .none;
        },
    }
    app.cmd(.{ .captcha_retry = .{ .alvo = p.alvo, .desafio = p.desafio, .chave = k } });
}

/// O token da página do Discord: daqui em diante, igual a um colado no campo.
fn entrou(app: *App, token: []const u8) void {
    estado = .{};
    app.loginWebToken(token);
}

/// O pedido fica com o erro de antes: o que aparecia quando o Discord pedia captcha.
/// `sem_webview`: o convite abre no navegador (sem janelinha, é o único jeito).
fn desistir(app: *App, alvo: captcha.Alvo, sem_webview: bool) void {
    switch (alvo) {
        .convite => |code| @import("ui/invites.zig").captchaFicou(code, sem_webview or !disponivel(app)),
        .amizade => |a| @import("app_conta.zig").onEvent(app, .{ .friend_request = .{ .user = a.user, .status = .captcha } }),
        .amizade_nome => @import("app_conta.zig").onEvent(app, .{ .friend_by_name = .captcha }),
        .repetir => |id| {
            app.cmd(.{ .captcha_retry = .{ .alvo = .{ .repetir = id }, .desafio = .{}, .chave = null } });
            app.st.showToast(nowMs(), true, "o Discord pediu uma verificação e ela não foi feita: o pedido não saiu", "Discord asked for a security check and it wasn't done: the request didn't go through", .{});
        },
        // A segurança da conta: a rede larga o pedido e a tela diz por quê.
        .seguranca => |id| app.cmd(.{ .captcha_retry = .{ .alvo = .{ .seguranca = id }, .desafio = .{}, .chave = null } }),
    }
}

/// O app está fechando.
pub fn encerrar() void {
    webview_proc.encerrar();
    if (pendente) |p| p.deinit(ca);
    pendente = null;
    if (pendente_qr) |d| d.deinit(ca);
    pendente_qr = null;
    estado = .{};
}

/// O que falta instalar para a janelinha abrir aqui.
pub fn faltaTexto() []const u8 {
    if (sys.windows) return i18n.tr("Isto precisa do WebView2 Runtime da Microsoft (vem com o Windows 10 e 11 atualizados).", "This needs Microsoft's WebView2 Runtime (it comes with up-to-date Windows 10 and 11).");
    return i18n.tr("Isto precisa do WebKitGTK: instale webkitgtk-6.0 (Arch), libwebkitgtk-6.0-4 (Debian e Ubuntu) ou webkitgtk6.0 (Fedora).", "This needs WebKitGTK: install webkitgtk-6.0 (Arch), libwebkitgtk-6.0-4 (Debian and Ubuntu) or webkitgtk6.0 (Fedora).");
}
