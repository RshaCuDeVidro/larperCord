//! A nossa câmera, do lado do app: ligar e desligar na call (o botão da barra), a prévia
//! das Configurações, as opções em dia (trocar a câmera, a resolução, os qps ou a placa de
//! vídeo com ela ligada abre de novo) e desligar ao sair da call. Nunca liga sozinha: só o
//! clique da pessoa liga, e nada disso fica gravado.
//!
//! Na demonstração, no QA e com a janela fora da tela, a câmera é a de teste
//! (platform/camera.zig `so_teste`): nenhum aparelho de verdade é aberto nem listado.
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const ev = @import("core/event.zig");
const camera = @import("platform/camera.zig");
const camera_envia = @import("net/camera_envia.zig");
const camera_ui = @import("ui/camera_ui.zig");
const nowMs = @import("net/fake_gateway.zig").nowMs;

/// As opções com que a câmera ligou por último (trocar nas Configurações abre de novo).
var aplicadas: ?camera_envia.Opcoes = null;

/// A câmera de teste no lugar da de verdade?
fn soTeste(app: *const App) bool {
    if (app.store.demo or app.opts.qa or app.opts.shot != null) return true;
    const drv = c.SDL_GetCurrentVideoDriver() orelse return false;
    return std.mem.eql(u8, std.mem.span(drv), "offscreen");
}

fn opcoes(app: *const App) camera_envia.Opcoes {
    const s = &app.st.settings;
    var o: camera_envia.Opcoes = .{
        .resolucao = @min(s.video_res, 1),
        .qps = @min(s.video_fps, 1),
        .hw = s.video_hw_encode,
        .eu = app.store.me,
        // Na demonstração não há rede: o nosso quadro mostra o que volta pelo caminho de
        // verdade (codificado, empacotado, montado, decodificado), não a prévia local.
        .sem_previa = app.store.demo and app.st.camera,
    };
    const id = s.video_camera.slice();
    o.id_len = @min(id.len, o.id.len);
    @memcpy(o.id[0..o.id_len], id[0..o.id_len]);
    return o;
}

fn inicia(app: *App) void {
    camera.so_teste.store(soTeste(app), .release);
    const o = opcoes(app);
    camera_envia.liga(o);
    aplicadas = o;
}

fn para() void {
    camera_envia.desliga();
    aplicadas = null;
}

pub fn handle(app: *App, a: ev.CameraAcao) void {
    const st = &app.st;
    switch (a) {
        .alternar => if (st.camera) desliga(app) else liga(app),
        .desligar => desliga(app),
        .previa_abrir => {
            st.camera_previa = true;
            inicia(app);
        },
        .previa_fechar => {
            st.camera_previa = false;
            if (!st.camera) para();
        },
    }
}

fn liga(app: *App) void {
    const st = &app.st;
    if (st.voice == null or camera_ui.motivo(st) != null) return;
    st.camera = true;
    inicia(app);
    app.cmd(.{ .camera = true });
}

fn desliga(app: *App) void {
    const st = &app.st;
    if (!st.camera) return;
    st.camera = false;
    app.cmd(.{ .camera = false });
    if (st.camera_previa) inicia(app) else para();
}

/// Saímos (ou trocamos) da call: a câmera desliga junto. O op 4 de sair já vai sem ela.
pub fn saiuDaCall(app: *App) void {
    const st = &app.st;
    if (!st.camera) return;
    st.camera = false;
    if (st.camera_previa) inicia(app) else para();
}

/// A cada quadro: as opções das Configurações valendo (só abre de novo quando mudam) e a
/// prévia fechando quando a página dela some.
pub fn manter(app: *App) void {
    const st = &app.st;
    // Antes de tudo (a lista das Configurações também lê): QA, demonstração e janela fora
    // da tela nunca chegam perto de uma câmera de verdade.
    camera.so_teste.store(soTeste(app), .release);
    if (st.camera_previa and nowMs() - camera_ui.previa_vista_ms > 1500) {
        st.camera_previa = false;
        if (!st.camera) para();
    }
    if (!st.camera and !st.camera_previa) return;
    const o = opcoes(app);
    if (aplicadas) |x| if (std.mem.eql(u8, x.idSlice(), o.idSlice()) and x.resolucao == o.resolucao and x.qps == o.qps and x.hw == o.hw and x.sem_previa == o.sem_previa) return;
    inicia(app);
}

pub fn shutdown() void {
    para();
}
