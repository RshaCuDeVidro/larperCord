//! A nossa tela (Go Live), do lado do app: o "Transmitir" do painel da barra da call abre a
//! captura (no Linux, a escolha do sistema aparece primeiro); só quando ela tem a tela é que
//! o op 18 sai (desistir na escolha não cria transmissão nenhuma). Pausar, voltar e
//! encerrar; a captura que para pelo sistema e a transmissão que o Discord encerra fecham
//! tudo, com o porquê; sair da call também. Nunca começa sozinha, e nada fica gravado além
//! da qualidade, do "compartilhar o som" e do token da escolha lembrada.
//!
//! Na demonstração, no QA e com a janela fora da tela, a tela é a de teste
//! (platform/tela.zig `so_teste`): nenhuma tela, portal, PipeWire ou saída de som de verdade.
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const ev = @import("core/event.zig");
const tf = @import("core/tela_formato.zig");
const tr = @import("core/transmissao.zig");
const tela = @import("platform/tela.zig");
const tela_envia = @import("net/tela_envia.zig");
const tela_ui = @import("ui/tela_ui.zig");
const nowMs = @import("net/fake_gateway.zig").nowMs;

const Fase = enum { nada, escolhendo, no_ar };
var fase: Fase = .nada;

fn soTeste(app: *const App) bool {
    if (app.store.demo or app.opts.qa or app.opts.shot != null) return true;
    const drv = c.SDL_GetCurrentVideoDriver() orelse return false;
    return std.mem.eql(u8, std.mem.span(drv), "offscreen");
}

/// Compartilhando ou escolhendo (a interface mostra o painel do jeito certo).
pub fn ativa() bool {
    return fase != .nada;
}

pub fn escolhendo() bool {
    return fase == .escolhendo;
}

pub fn handle(app: *App, a: ev.TelaAcao) void {
    switch (a) {
        .transmitir => comeca(app),
        .pausar => pausa(app, true),
        .voltar => pausa(app, false),
        .encerrar => encerra(app),
    }
}

fn comeca(app: *App) void {
    const st = &app.st;
    if (fase != .nada or st.voice == null or tela_ui.motivo(st) != null) return;
    tela.so_teste.store(soTeste(app), .release);
    const s = &st.settings;
    var o: tela_envia.Opcoes = .{
        .origem = tela_ui.escolhida(),
        // O automático decide na thread, com o codificador (1080p com a placa, senão 720p).
        .qualidade = tf.daConfig(s.tela_res, s.tela_qps, false),
        .som = s.tela_som and tela.tem_som,
        // O som de um programa só (Configurações → Recursos): no Windows o da janela, no
        // Linux o escolhido no painel (vazio: todo o som). Desligado, como na 0.8.3.
        .som_por_app = s.tela_som_app,
        .som_app = if (s.tela_som_app) .de(tela_ui.appEscolhido()) else .{},
        .codificar = @import("platform/codificador.zig").Modo.de(s.tela_codificar),
        .auto_q = s.tela_auto,
        .cursor = s.tela_cursor,
        .eu = app.store.me,
        // Na demonstração não há rede: a nossa tela mostra o que voltou pelo caminho inteiro.
        .sem_previa = app.store.demo,
    };
    const tk = s.tela_token.slice();
    o.token_len = @min(tk.len, o.token.len);
    @memcpy(o.token[0..o.token_len], tk[0..o.token_len]);
    tela_envia.liga(o);
    fase = .escolhendo;
}

fn alvo(app: *App) ?tr.Alvo {
    const ch = app.st.voice orelse return null;
    const cs = app.store.channel(ch) orelse return null;
    return .{ .guild = cs.info.guild, .channel = ch, .user = app.store.me };
}

fn pausa(app: *App, on: bool) void {
    if (fase != .no_ar or !app.store.tr.nossa.ativa()) return;
    tela_envia.pausar(on);
    app.store.tr.nossa.pausada = on;
    app.cmd(.{ .transmissao = .{ .pausar = on } });
}

fn encerra(app: *App) void {
    if (fase == .nada) return;
    if (fase == .no_ar) app.cmd(.{ .transmissao = .encerrar });
    tela_envia.desliga();
    app.store.tr.nossa.fechar();
    fase = .nada;
}

/// A captura parou antes de ir ao ar, ou deu errado: o porquê.
fn avisa(app: *App, s: tela_envia.Situacao) void {
    const st = &app.st;
    const now = nowMs();
    switch (s) {
        .cancelou => {},
        .sem_portal => st.showToast(now, true, "não achei o portal de compartilhar a tela (xdg-desktop-portal)", "couldn't find the screen sharing portal (xdg-desktop-portal)", .{}),
        .sem_pipewire => st.showToast(now, true, "compartilhar a tela precisa do PipeWire", "screen sharing needs PipeWire", .{}),
        .sem_ffmpeg => st.showToast(now, true, "compartilhar a tela precisa do FFmpeg (Configurações → Chat → Vídeos)", "screen sharing needs FFmpeg (Settings → Chat → Videos)", .{}),
        .sem_codificador => st.showToast(now, true, "o FFmpeg daqui não tem codificador de H.264 nem de VP8", "this FFmpeg has no H.264 or VP8 encoder", .{}),
        .falhou_codificador => st.showToast(now, true, "o codificador de vídeo não abriu", "the video encoder didn't open", .{}),
        .acabou => st.showToast(now, false, "a tela parou de ser compartilhada pelo sistema", "the system stopped sharing the screen", .{}),
        else => st.showToast(now, true, "não deu para capturar a tela", "couldn't capture the screen", .{}),
    }
}

/// A cada quadro: a captura que ficou pronta (o op 18 sai), o token novo para gravar, o fim
/// que veio da captura ou da rede.
pub fn manter(app: *App) void {
    // Antes de tudo (a lista do painel também lê): QA, demonstração e janela fora da tela
    // nunca chegam perto de uma tela de verdade.
    tela.so_teste.store(soTeste(app), .release);
    // A lista dos programas tocando som (a escolha do painel, no Linux) fecha quando o
    // painel para de pedir.
    tela.appsSolta(nowMs());
    if (fase == .nada) return;
    const s = tela_envia.situacao();
    var tb: [256]u8 = undefined;
    if (tela_envia.tokenNovo(&tb)) |tk| {
        app.st.settings.tela_token.set(tk);
        app.saveSettings();
    }
    switch (fase) {
        .nada => {},
        .escolhendo => switch (s) {
            .escolhendo => {},
            .ligada => {
                const a = alvo(app) orelse return encerra(app);
                app.store.tr.nossa.pedir(a);
                app.cmd(.{ .transmissao = .{ .transmitir = a } });
                fase = .no_ar;
                // Quem começa a transmitir vê o que está mostrando (Voltar à grade sai).
                app.st.tela_foco = true;
            },
            else => {
                avisa(app, s);
                tela_envia.desliga();
                fase = .nada;
            },
        },
        .no_ar => {
            switch (s) {
                .ligada, .escolhendo => {},
                else => {
                    avisa(app, s);
                    return encerra(app);
                },
            }
            // O Discord encerrou (ou a conexão caiu de vez): a captura para também.
            const n = &app.store.tr.nossa;
            if (n.situacao == .acabou or n.situacao == .nenhuma) {
                tela_envia.desliga();
                fase = .nada;
            }
        },
    }
}

/// Saímos (ou trocamos) da call: a transmissão acaba junto (a rede já sabe).
pub fn saiuDaCall() void {
    if (fase == .nada) return;
    tela_envia.desliga();
    fase = .nada;
}

pub fn shutdown() void {
    tela_envia.desliga();
    tela.appsFecha();
    fase = .nada;
}
