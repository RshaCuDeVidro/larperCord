//! A nossa tela (Go Live), da captura ao quadro codificado, numa thread própria que só existe
//! enquanto a tela é compartilhada: sem ela, nenhum portal, nenhum PipeWire, nenhuma captura,
//! nenhum codificador, nada carregado.
//!
//! A thread abre a captura (platform/tela.zig: no Linux, o portal mostra a escolha do
//! sistema primeiro) e leva cada quadro novo até o codificador (platform/codificador.zig):
//!  - com a placa de vídeo no mesmo tamanho da tela, o quadro vai como veio (BGRX), e a
//!    placa converte a cor;
//!  - com a NVIDIA e a tela maior que a qualidade, sobe para a placa e é reduzido lá
//!    (platform/hwenc.zig `Cuda`): reduzir 1440p no processador custava mais que codificar;
//!  - senão, vira I420 do tamanho da qualidade (o swscale do FFmpeg,
//!    platform/ffmpeg_tela.zig; sem ele, core/tela_formato.zig) para o processador.
//! O FFmpeg só carrega quando o swscale ou o codificador do processador é preciso. A prévia
//! sai direto do quadro da captura (só quando a tela desenha a nossa transmissão, no tamanho
//! em que desenha). Quando a conexão da transmissão pede um codec, codifica e deixa o quadro
//! numa fila de 4 para ela. Tela parada não manda quadro: o último vai de novo a cada segundo
//! (e quando pedem um quadro-chave), para quem chega ver alguma coisa.
//!
//! O som (com "compartilhar o som"): a captura de platform/tela.zig põe na fila de
//! core/tela_audio.zig, e a conexão tira 20 ms por vez (`pegaSom`). De quem é o som: no
//! Windows, o programa da janela compartilhada; no Linux, o programa escolhido no painel
//! (`Opcoes.som_app`); como abriu vai para o painel (`somModo`), e no Linux, com um programa,
//! se ele está tocando (`somApp`). Quando não abre, o porquê (o passo e o código,
//! core/tela_som.zig) vai para o registro de depuração e para o painel (`somEstado`,
//! `somMotivo`); quando para no meio (a saída padrão trocou), fecha e abre de novo, no máximo
//! a cada 2 s, e desiste depois de 3 falhas seguidas. A cada 5 s, com o registro ligado, os
//! contadores do som, do sistema até o pacote (`contaSom`).
//!
//! A conexão (net/video_envia.zig, a fonte `tela`) pede o codec, um quadro-chave e a taxa,
//! e pega os quadros numerados (como os da câmera, net/camera_envia.zig). Nada daqui olha a
//! interface: entra a fonte e a qualidade (`liga`), os pedidos (`pedeCodec`, `pedeChave`,
//! `pedeTaxa`, `pausar`); sai o quadro codificado (`pega`), o som (`pegaSom`), a prévia
//! (net/video_quadros.zig) e o estado (`situacao`, `saida`, `codificador`, `naPlaca`).
//!
//! A miniatura da transmissão (core/miniatura.zig): `pedeMiniatura` faz o próximo quadro da
//! captura sair também reduzido para caber em 512×288, em RGBA, e `pegaMiniatura` entrega.
const std = @import("std");
const c = @import("c");
const rtp = @import("../core/video_rtp.zig");
const fmt = @import("../core/camera_formato.zig");
const tf = @import("../core/tela_formato.zig");
const tela_audio = @import("../core/tela_audio.zig");
const tela_som = @import("../core/tela_som.zig");
const som_app = @import("../core/som_app.zig");
const envio = @import("../core/video_envio.zig");
const tela = @import("../platform/tela.zig");
const ffmpeg = @import("../platform/ffmpeg.zig");
const ffc = @import("../platform/ffmpeg_codifica.zig");
const fft = @import("../platform/ffmpeg_tela.zig");
const hwenc = @import("../platform/hwenc.zig");
const codificador = @import("../platform/codificador.zig");
const vigia = @import("../core/tela_vigia.zig");
const tela_auto = @import("../core/tela_auto.zig");
const mini = @import("../core/miniatura.zig");
const camera = @import("camera_envia.zig");
const quadros = @import("video_quadros.zig");
const Id = @import("../core/types.zig").Id;
const Atomic = std.atomic.Value;

const alloc = std.heap.c_allocator;
const nowMs = @import("fake_gateway.zig").nowMs;

pub const Quadro = camera.Quadro;

pub const Situacao = enum(u8) {
    desligada,
    /// A captura está abrindo (no Linux, a escolha do sistema na tela).
    escolhendo,
    ligada,
    /// A pessoa fechou a escolha do sistema.
    cancelou,
    sem_ffmpeg,
    sem_codificador,
    /// Sem o portal da tela (xdg-desktop-portal) ou sem o D-Bus.
    sem_portal,
    sem_pipewire,
    falhou_captura,
    falhou_codificador,
    /// Parou pelo sistema (o botão de parar do compositor, a janela fechou).
    acabou,
};

pub const Opcoes = struct {
    origem: tela.Item = .{},
    /// Com `auto`, a resolução de verdade sai na thread (`placaAbre`): 1080p com a placa.
    qualidade: tf.Qualidade = .{},
    som: bool = false,
    /// O som de um programa só (Configurações → Recursos). Desligado, como na 0.8.3: no
    /// Windows 11 tudo menos o larperCord mesmo numa janela, e no Linux todo o som.
    som_por_app: bool = true,
    /// Linux: o programa cujo som vai (o application.name escolhido no painel); vazio, todo
    /// o som. No Windows o programa sai da janela compartilhada (`origem`).
    som_app: tela_som.Nome = .{},
    /// Codificar com: automático, só a placa, só o processador (a escolha do painel de
    /// compartilhar; a da câmera é outra).
    codificar: codificador.Modo = .auto,
    /// O cursor na imagem (no Linux, pedido ao portal).
    cursor: bool = true,
    /// A qualidade automática: sem dar conta, 60 q/s caem para 30 e depois a resolução desce.
    auto_q: bool = true,
    eu: Id = 0,
    /// A demonstração: sem prévia local (o que a tela mostra voltou pelo caminho inteiro).
    sem_previa: bool = false,
    token: [256]u8 = @splat(0),
    token_len: usize = 0,

    pub fn tokenSlice(o: *const Opcoes) []const u8 {
        return o.token[0..o.token_len];
    }
};

const max_fila = 4;
/// Tela parada: o último quadro vai de novo depois disso.
const repete_ms: i64 = 1000;

const Estado = struct {
    mutex: ?*c.SDL_Mutex = null,
    thread: ?*c.SDL_Thread = null,
    parar: Atomic(bool) = .init(false),
    situacao: Atomic(Situacao) = .init(.desligada),
    opcoes: Opcoes = .{},
    codec: Atomic(u8) = .init(0),
    chave: Atomic(bool) = .init(true),
    taxa: Atomic(u32) = .init(0),
    pausada: Atomic(bool) = .init(false),
    saida: Atomic(u64) = .init(0),
    /// O som está saindo da captura (a de som abriu).
    som_ativo: Atomic(bool) = .init(false),
    /// O codificador aberto é o da placa de vídeo.
    na_placa: Atomic(bool) = .init(false),
    nome_cod: [32]u8 = @splat(0),
    // Sob `mutex`.
    fila: [max_fila]Quadro = @splat(.{}),
    n: usize = 0,
    numero: u64 = 0,
    token: [256]u8 = undefined,
    token_len: usize = 0,
    token_novo: bool = false,
    // O som, sob a trava dele.
    som: tela_audio.Fila = .{},
    som_trava: tela_audio.Trava = .{},
    /// O som visto da interface, e o porquê quando ele não está saindo (sob `som_trava`).
    som_estado: Atomic(tela_som.Estado) = .init(.desligado),
    som_motivo: tela_som.Motivo = .{},
    /// Como o som abriu (sob `som_trava`), e, no Linux com um programa, se ele está tocando
    /// (0: nada a dizer; senão, o `som_app.AppEstado` + 1).
    som_modo: tela_som.Modo = .{},
    som_app_estado: Atomic(u8) = .init(0),
    /// Windows, compartilhando uma janela: por que o som não é só o do programa dela (sob
    /// `som_trava`; `.nenhum` sem). O painel avisa em vez de dizer só "tudo menos o larperCord".
    som_recusa: tela_som.Motivo = .{},
    /// Do sistema até o pacote, para o registro (somam a captura, esta thread e a de voz).
    som_cont: tela_som.Contagem = .{},
    /// Pediram a miniatura: o próximo quadro sai reduzido em `mini_px` (sob `mutex`).
    mini_pedida: Atomic(bool) = .init(false),
    mini_px: []u8 = &.{},
    mini_w: u32 = 0,
    mini_h: u32 = 0,
    mini_pronta: bool = false,
};

var e: Estado = .{};

fn lock() void {
    if (e.mutex == null) e.mutex = c.SDL_CreateMutex();
    c.SDL_LockMutex(e.mutex);
}

fn unlock() void {
    c.SDL_UnlockMutex(e.mutex);
}

// --- A interface ---------------------------------------------------------------------

/// Começa a compartilhar (da thread da interface). Já ligada: abre de novo com as opções.
pub fn liga(o: Opcoes) void {
    if (e.thread != null) desliga();
    e.opcoes = o;
    e.parar.store(false, .release);
    e.chave.store(true, .release);
    e.pausada.store(false, .release);
    e.som_ativo.store(false, .release);
    e.som_estado.store(.desligado, .release);
    e.som_trava.lock();
    e.som.limpa();
    e.som.perdidas = 0;
    e.som_motivo = .{};
    e.som_modo = .{};
    e.som_recusa = .{};
    e.som_trava.unlock();
    e.som_app_estado.store(0, .release);
    _ = e.som_cont.tira();
    e.situacao.store(.escolhendo, .release);
    e.thread = c.SDL_CreateThread(threadMain, "tela", null);
    if (e.thread == null) e.situacao.store(.falhou_captura, .release);
}

/// Para e espera a thread sair (fecha a captura, o portal e o codificador).
pub fn desliga() void {
    const th = e.thread orelse {
        e.situacao.store(.desligada, .release);
        return;
    };
    e.parar.store(true, .release);
    c.SDL_WaitThread(th, null);
    e.thread = null;
    lock();
    for (&e.fila) |*q| q.deinit();
    e.fila = @splat(.{});
    e.n = 0;
    if (e.mini_px.len > 0) alloc.free(e.mini_px);
    e.mini_px = &.{};
    e.mini_pronta = false;
    unlock();
    e.mini_pedida.store(false, .release);
    e.situacao.store(.desligada, .release);
    e.codec.store(0, .release);
    e.som_ativo.store(false, .release);
    e.som_estado.store(.desligado, .release);
    quadros.soltar(.{ .origem = .nossa_tela, .user = e.opcoes.eu });
}

pub fn ligada() bool {
    return e.thread != null;
}

pub fn situacao() Situacao {
    return e.situacao.load(.acquire);
}

pub fn opcoes() *const Opcoes {
    return &e.opcoes;
}

/// Pausar (op 22): a captura e o codificador param de trabalhar; voltar pede um quadro-chave.
pub fn pausar(on: bool) void {
    if (!on and e.pausada.load(.acquire)) e.chave.store(true, .release);
    e.pausada.store(on, .release);
}

pub fn pausada() bool {
    return e.pausada.load(.acquire);
}

pub fn somAtivo() bool {
    return e.som_ativo.load(.acquire);
}

/// O som visto da interface (`desligado` sem o "compartilhar o som").
pub fn somEstado() tela_som.Estado {
    return e.som_estado.load(.acquire);
}

/// Por que o som não está saindo, técnico (o passo e o código: "GetNextPacketSize 0x88890004
/// AUDCLNT_E_DEVICE_INVALIDATED"); "" sem motivo.
pub fn somMotivo(buf: []u8) []const u8 {
    e.som_trava.lock();
    const m = e.som_motivo;
    e.som_trava.unlock();
    return if (m.algum()) m.texto(buf) else "";
}

/// Um contador do som para o registro (core/tela_som.zig `Campo`), de qualquer thread.
pub fn contaSom(campo: tela_som.Campo) void {
    e.som_cont.um(campo);
}

/// Como o som abriu (o tipo e, de um programa só, o nome dele): o painel diz o que está indo.
/// `tipo == .nenhum`: não abriu (ou não foi pedido).
pub fn somModo() tela_som.Modo {
    e.som_trava.lock();
    defer e.som_trava.unlock();
    return e.som_modo;
}

/// Windows, compartilhando uma janela cujo programa não foi sozinho: o porquê (o passo e o
/// código: "IAudioClient::Initialize 0x…", "ApplicationFrameHost without the app window");
/// `.nenhum`: foi o som do programa, uma tela inteira, ou outro sistema.
pub fn somRecusa() tela_som.Motivo {
    e.som_trava.lock();
    defer e.som_trava.unlock();
    return e.som_recusa;
}

/// Linux, com um programa escolhido: se ele está tocando, parou ou não tem stream (null:
/// nada a dizer).
pub fn somApp() ?som_app.AppEstado {
    const v = e.som_app_estado.load(.acquire);
    return if (v == 0) null else @enumFromInt(v - 1);
}

fn guardaMotivo(m: tela_som.Motivo) void {
    e.som_trava.lock();
    e.som_motivo = m;
    e.som_trava.unlock();
}

/// O nome do codificador em uso ("" antes de abrir): "NVENC", "VA-API (Intel)", "libx264"…
pub fn codificadorNome() []const u8 {
    return std.mem.sliceTo(&e.nome_cod, 0);
}

/// O codificador em uso é o da placa de vídeo.
pub fn naPlaca() bool {
    return e.na_placa.load(.acquire);
}

/// A miniatura da transmissão: o próximo quadro da captura também sai reduzido.
pub fn pedeMiniatura() void {
    if (e.mutex == null) return;
    lock();
    e.mini_pronta = false;
    unlock();
    e.mini_pedida.store(true, .release);
}

/// A miniatura pedida, se já saiu: os pixels RGBA em `out` e o tamanho (uma vez).
pub fn pegaMiniatura(gpa: std.mem.Allocator, out: *std.ArrayList(u8)) ?[2]u32 {
    if (e.mutex == null) return null;
    lock();
    defer unlock();
    if (!e.mini_pronta) return null;
    e.mini_pronta = false;
    const n = @as(usize, e.mini_w) * e.mini_h * 4;
    out.clearRetainingCapacity();
    out.appendSlice(gpa, e.mini_px[0..n]) catch return null;
    return .{ e.mini_w, e.mini_h };
}

/// Na thread da captura: o quadro reduzido para a miniatura, se foi pedida.
fn guardaMiniatura(q: tf.Quadro) void {
    if (!e.mini_pedida.load(.acquire)) return;
    const sz = @import("../platform/ffmpeg_video.zig").caber(q.w, q.h, mini.largura, mini.altura);
    if (sz[0] == 0) return;
    const n = @as(usize, sz[0]) * sz[1] * 4;
    lock();
    defer unlock();
    if (e.mini_px.len < n) {
        if (e.mini_px.len > 0) alloc.free(e.mini_px);
        e.mini_px = alloc.alloc(u8, n) catch &.{};
        if (e.mini_px.len == 0) return;
    }
    if (!tf.previaRgba(q, e.mini_px[0..n], sz[0], sz[1])) return;
    e.mini_w = sz[0];
    e.mini_h = sz[1];
    e.mini_pronta = true;
    e.mini_pedida.store(false, .release);
}

/// O token novo da escolha lembrada (uma vez; null: nenhum novo).
pub fn tokenNovo(buf: *[256]u8) ?[]const u8 {
    if (e.mutex == null) return null;
    lock();
    defer unlock();
    if (!e.token_novo) return null;
    e.token_novo = false;
    @memcpy(buf[0..e.token_len], e.token[0..e.token_len]);
    return buf[0..e.token_len];
}

// --- A conexão da transmissão -----------------------------------------------------------

pub fn pedeCodec(codec: ?rtp.Codec) void {
    e.codec.store(if (codec) |x| @as(u8, @intFromEnum(x)) + 1 else 0, .release);
}

pub fn pedeChave() void {
    e.chave.store(true, .release);
}

pub fn pedeTaxa(bps: u32) void {
    e.taxa.store(bps, .release);
}

pub fn saida() camera.Saida {
    const v = e.saida.load(.acquire);
    return .{ .w = @truncate(v >> 32), .h = @truncate(v >> 16), .fps = @truncate(v) };
}

/// A taxa do tamanho e dos qps que saem (o teto; a banda baixa daí). Antes do primeiro
/// quadro, a do tamanho máximo da qualidade.
pub fn taxaAlvo() u32 {
    const s = saida();
    if (s.w != 0 and s.h != 0) return tf.taxa(s.w, s.h, if (s.fps != 0) s.fps else 30);
    return tf.taxaDa(e.opcoes.qualidade);
}

pub fn pega(out: *Quadro) bool {
    if (e.mutex == null) return false;
    lock();
    defer unlock();
    if (e.n == 0) return false;
    std.mem.swap(Quadro, out, &e.fila[0]);
    const velho = e.fila[0];
    std.mem.copyForwards(Quadro, e.fila[0 .. e.n - 1], e.fila[1..e.n]);
    e.fila[e.n - 1] = velho;
    e.n -= 1;
    return true;
}

/// 20 ms do som da tela (false: não tem agora).
pub fn pegaSom(out: *[tela_audio.quadro_len]i16) bool {
    if (!e.som_ativo.load(.acquire)) {
        e.som_cont.um(.sem_captura);
        return false;
    }
    e.som_trava.lock();
    const ok = e.som.tira(out);
    e.som_trava.unlock();
    e.som_cont.um(if (ok) .tirados else .fila_vazia);
    return ok;
}

// --- A thread --------------------------------------------------------------------------

fn threadMain(_: ?*anyopaque) callconv(.c) c_int {
    var t: Trabalho = .{ .o = e.opcoes, .cv = tf.Conversor.init(alloc), .modo = modoDe(e.opcoes) };
    t.run();
    t.deinit();
    return 0;
}

fn modoDe(o: Opcoes) codificador.Modo {
    return o.codificar;
}

/// O que os buffers do último quadro guardam (o que o codificador vai ler).
const Caminho = enum(u8) {
    nenhum,
    /// I420 do tamanho que sai (`yuv`): o processador, ou a placa sem o CUDA.
    i420,
    /// O quadro da captura copiado como veio (`bgrx`): a placa, no mesmo tamanho.
    bgrx,
    /// Na memória da placa da NVIDIA, já reduzido (`cuda`).
    cuda,
    /// Um slot da captura na placa (Windows, monitor): ponteiro CUDA ou textura NV12.
    placa,

    pub fn nome(cm: Caminho) []const u8 {
        return switch (cm) {
            .nenhum => "-",
            .i420 => "I420",
            .bgrx => "BGRX",
            .cuda => "CUDA",
            .placa => "DXGI na placa",
        };
    }
};

const Trabalho = struct {
    o: Opcoes,
    modo: codificador.Modo,
    cap: ?tela.Captura = null,
    som: ?tela.Som = null,
    cv: tf.Conversor,
    esc: ?fft.Escala = null,
    esc_sem: bool = false,
    cod: ?codificador.Codificador = null,
    /// O FFmpeg (o swscale e o codificador do processador), carregado só quando um dos dois
    /// é preciso e solto no fim: com a placa no mesmo tamanho ele nem carrega.
    uso: ffmpeg.Uso = .{},
    ff_sem: bool = false,
    /// A placa da NVIDIA reduzindo a tela (quando o tamanho que sai é menor), e o contexto
    /// do caminho pela placa da captura do Windows.
    cuda: ?hwenc.Cuda = null,
    cuda_falhou: bool = false,
    /// O caminho pela placa da captura (Windows, monitor): ligado e por onde.
    placa_capt: enum { nenhum, cuda, d3d } = .nenhum,
    placa_tentou: bool = false,
    d3d: ?*anyopaque = null,
    /// O último quadro da placa (o slot preso) e o vigia.
    placa_q: ?tela.QuadroPlaca = null,
    vagas: vigia.Vagas = .{},
    vig: vigia.Vigia = .{},
    fonte_antes: c_int = 0,
    capturados_vigia: u32 = 0,
    /// A qualidade automática: o que ela decidiu, o tempo de converter e codificar um
    /// quadro (média, µs) e a altura sem o teto dela.
    aq: tela_auto.AutoQuality = .{},
    carga_us: u64 = 0,
    h_livre: u32 = 0,
    /// Os qps valendo agora (a automática pode descer para 30).
    fps: u32 = 30,
    /// O H.264 pela placa abre (decidido antes do primeiro quadro, com o automático).
    placa_prevista: bool = false,
    /// Erros seguidos da placa no meio: dois e o automático vai para o processador.
    erros_placa: u8 = 0,
    cod_codec: ?rtp.Codec = null,
    cod_falhou_ms: i64 = 0,
    taxa_aplicada: u32 = 0,
    caminho: Caminho = .nenhum,
    formato: tf.Pixel = .bgrx,
    /// O I420 ou o BGRX do tamanho que sai (0: nenhum quadro ainda).
    yuv: []u8 = &.{},
    bgrx: []u8 = &.{},
    w: u32 = 0,
    h: u32 = 0,
    rgba: []u8 = &.{},
    agora: i64 = 0,
    proximo_ms: i64 = 0,
    codificado_ms: i64 = 0,
    previa_ms: i64 = 0,
    /// Um quadro convertido desde a última codificação.
    novo: bool = false,
    erro_conversao: bool = false,
    // Para o registro de depuração (a cada 5 s).
    capturados: u32 = 0,
    codificados: u32 = 0,
    bytes: u64 = 0,
    stats_ms: i64 = 0,
    /// Abrir o som de novo depois de parar no meio (core/tela_som.zig `Reabre`), como ele
    /// abriu (para o registro) e as perdidas da fila na última conta.
    reabre: tela_som.Reabre = .{},
    som_modo: tela_som.Modo = .{},
    som_perdidas: u64 = 0,
    /// Quando o som abriu, e o estado do programa escolhido que o registro já anotou.
    som_aberto_ms: i64 = 0,
    app_visto: ?som_app.AppEstado = null,

    fn deinit(t: *Trabalho) void {
        if (t.cod) |*x| x.fecha();
        if (t.som) |*x| x.fecha();
        if (t.vagas.solta()) |sl| if (t.cap) |*x| x.soltaPlaca(sl);
        // A captura antes do CUDA: os buffers da placa dela são do contexto dele.
        if (t.cap) |*x| x.fecha();
        if (t.cuda) |*x| x.fecha();
        if (t.esc) |*x| x.fecha();
        t.uso.solta();
        t.cv.deinit();
        if (t.yuv.len > 0) alloc.free(t.yuv);
        if (t.bgrx.len > 0) alloc.free(t.bgrx);
        if (t.rgba.len > 0) alloc.free(t.rgba);
        e.saida.store(0, .release);
        e.na_placa.store(false, .release);
    }

    fn falha(_: *Trabalho, s: Situacao) void {
        e.situacao.store(s, .release);
    }

    /// As funções do codificador do FFmpeg (carrega na primeira vez; null: sem FFmpeg).
    fn ffApi(t: *Trabalho) ?*const ffc.Api {
        if (t.ff_sem) return null;
        ffmpeg.ligaAutotestePlaca();
        return ffmpeg.codificaApi(&t.uso) orelse {
            t.ff_sem = true;
            return null;
        };
    }

    /// O swscale (null: sem FFmpeg; a conversão daqui serve).
    fn escala(t: *Trabalho) ?*fft.Escala {
        if (t.esc == null and !t.esc_sem) {
            if (ffmpeg.telaApi(&t.uso)) |api| t.esc = fft.Escala.init(api) else t.esc_sem = true;
        }
        return if (t.esc) |*x| x else null;
    }

    fn run(t: *Trabalho) void {
        const q = t.o.qualidade;
        t.fps = q.qps();
        rect_qual = t.o.qualidade;
        rect_teto = 0;
        t.cap = tela.Captura.abre(alloc, t.o.origem, t.fps, t.o.tokenSlice(), &e.parar, t.o.cursor) catch |err| return t.falha(switch (err) {
            error.Cancelou, error.Parou => .cancelou,
            error.SemPortal, error.SemSuporte => .sem_portal,
            error.SemPipewire => .sem_pipewire,
            else => .falhou_captura,
        });
        // O token novo da escolha lembrada vai para a interface gravar.
        const tk = t.cap.?.token();
        if (tk.len > 0 and tk.len <= e.token.len) {
            lock();
            @memcpy(e.token[0..tk.len], tk);
            e.token_len = tk.len;
            e.token_novo = true;
            unlock();
        }
        ffmpeg.ligaAutotestePlaca();
        // Automática: 1080p se o H.264 da placa de vídeo abre (da primeira vez, abre um pequeno
        // para ver), senão 720p: no processador, 1080p pesa e o som dos outros falha.
        t.placa_prevista = t.modo != .processador and codificador.placaAbre(t.modo, ffmpeg.vaNvidia());
        if (t.o.qualidade.auto) t.o.qualidade.res = if (t.placa_prevista) .p1080 else .p720;
        rect_qual = t.o.qualidade;
        if (!t.placa_prevista and t.ffApi() == null) return t.falha(.sem_ffmpeg);
        if (t.o.som and tela.tem_som) {
            const ok = t.abreSom(false);
            t.reabre.tentou(nowMs(), ok);
            if (!ok) e.som_estado.store(.nao_abriu, .release);
        }
        e.situacao.store(.ligada, .release);
        t.stats_ms = nowMs();
        while (!e.parar.load(.acquire)) {
            const agora = nowMs();
            t.agora = agora;
            if (t.som) |*s| if (s.poll(agora)) |m| t.somParou(m, agora);
            t.olhaApp(agora);
            if (t.som == null and e.som_estado.load(.acquire) == .reabrindo) t.reabreSom(agora);
            if (t.cap.?.acabou()) return t.falha(.acabou);
            if (e.pausada.load(.acquire)) {
                c.SDL_Delay(20);
                continue;
            }
            if (agora >= t.proximo_ms) {
                const intervalo: i64 = @divTrunc(1000, @as(i64, t.fps));
                t.proximo_ms = @max(t.proximo_ms + intervalo, agora - intervalo);
                const c0 = relogioUs();
                var veio = false;
                if (t.cap.?.comQuadro(agora, t, converte, convertePlaca)) {
                    if (t.erro_conversao) return t.falha(.falhou_captura);
                    t.novo = true;
                    veio = true;
                }
                const repete = t.w != 0 and (e.chave.load(.acquire) or agora - t.codificado_ms >= repete_ms);
                if (t.novo or repete) t.codifica(agora, t.fps);
                // Converter e codificar um quadro novo: o que a qualidade automática mede.
                if (veio and t.codificado_ms == agora) {
                    const us: u64 = @intCast(@max(0, relogioUs() - c0));
                    t.carga_us = if (t.carga_us == 0) us else (t.carga_us * 7 + us) / 8;
                    t.autoQualidade(agora);
                }
            }
            t.vigiar(agora);
            t.estatisticas(agora);
            const falta = t.proximo_ms - nowMs();
            c.SDL_Delay(@intCast(std.math.clamp(falta, 1, 20)));
        }
    }

    /// Abre a captura do som (da primeira vez e depois de parar no meio): como abriu, ou o
    /// porquê, no registro; sem abrir, o porquê também no painel. true: abriu.
    fn abreSom(t: *Trabalho, de_novo: bool) bool {
        var ab: tela_som.Abertura = .{};
        var b1: [192]u8 = undefined;
        var b2: [192]u8 = undefined;
        // Desligado em Configurações → Recursos: nem a janela nem o programa (como na 0.8.3).
        const alvo = som_app.alvo(t.o.som_por_app, if (t.o.origem.tipo == .janela) t.o.origem.id else 0, t.o.som_app.slice());
        const r = tela.Som.abre(alloc, &e.som, &e.som_trava, &e.som_cont, &ab, alvo);
        if (ab.antes_app.algum()) std.log.info("tela: o som só do programa da janela não abriu ({s}): vai tudo menos o larperCord", .{ab.antes_app.texto(&b1)});
        if (ab.antes.algum()) std.log.info("tela: o loopback de processos não abriu ({s}): vai a saída padrão inteira, com a call junto", .{ab.antes.texto(&b1)});
        const s = r catch {
            std.log.warn("tela: o som {s}não abriu: {s}", .{ if (de_novo) "de novo " else "", ab.motivo.texto(&b2) });
            guardaMotivo(ab.motivo);
            e.som_trava.lock();
            e.som_modo = .{};
            e.som_recusa = .{};
            e.som_trava.unlock();
            return false;
        };
        t.som = s;
        t.som_modo = ab.modo;
        t.som_aberto_ms = nowMs();
        t.app_visto = null;
        e.som_app_estado.store(0, .release);
        e.som_trava.lock();
        e.som_modo = ab.modo;
        e.som_recusa = if (ab.modo.tipo == .processos or ab.modo.tipo == .saida_padrao) ab.antes_app else .{};
        e.som_trava.unlock();
        std.log.info("tela: som aberto{s}: {s}", .{ if (de_novo) " de novo" else "", ab.modo.texto(&b2) });
        e.som_ativo.store(true, .release);
        e.som_estado.store(.ativo, .release);
        return true;
    }

    /// Linux, com um programa escolhido: se ele está tocando vai para o painel, e cada mudança
    /// para o registro. No primeiro segundo e meio o registro do PipeWire ainda está
    /// mostrando os streams: nada a dizer ainda.
    fn olhaApp(t: *Trabalho, agora: i64) void {
        const s = if (t.som) |*x| x else return;
        const st = s.appEstado() orelse return;
        if (agora - t.som_aberto_ms < 1500) return;
        e.som_app_estado.store(@intFromEnum(st) + 1, .release);
        if (t.app_visto) |v| if (v == st) return;
        t.app_visto = st;
        const nome = t.som_modo.app.slice();
        switch (st) {
            .tocando => std.log.info("tela: {s} está tocando: o som dele vai", .{nome}),
            .sem_ligacao => std.log.warn("tela: {s} está tocando, mas nenhuma ligação dele na captura está de pé: o som não chega", .{nome}),
            .quieto => std.log.info("tela: {s} parou de tocar (os streams dele estão parados)", .{nome}),
            .sumiu => std.log.info("tela: {s} não tem stream de saída agora: vai quando ele tocar de novo", .{nome}),
        }
    }

    /// O som parou no meio (a saída padrão trocou, o PipeWire caiu): fecha, e abre de novo
    /// daqui a pouco (`reabreSom`), até desistir.
    fn somParou(t: *Trabalho, m: tela_som.Motivo, agora: i64) void {
        var b: [192]u8 = undefined;
        if (t.som) |*s| s.fecha();
        t.som = null;
        e.som_ativo.store(false, .release);
        e.som_app_estado.store(0, .release);
        e.som_trava.lock();
        e.som.limpa();
        e.som_motivo = m;
        e.som_modo = .{};
        e.som_recusa = .{};
        e.som_trava.unlock();
        t.reabre.parou(agora);
        if (t.reabre.desistiu) {
            std.log.warn("tela: o som parou de novo logo depois de abrir ({s}), {d} vezes seguidas: fica sem som até a próxima transmissão", .{ m.texto(&b), t.reabre.falhas });
            e.som_estado.store(.parou, .release);
            return;
        }
        std.log.warn("tela: o som parou ({s}): fecha e abre de novo", .{m.texto(&b)});
        e.som_estado.store(.reabrindo, .release);
    }

    /// Com o som parado no meio: uma tentativa de abrir, no máximo a cada 2 s.
    fn reabreSom(t: *Trabalho, agora: i64) void {
        if (!t.reabre.podeTentar(agora)) return;
        const ok = t.abreSom(true);
        t.reabre.tentou(agora, ok);
        if (ok) return;
        if (t.reabre.desistiu) {
            std.log.warn("tela: o som não abriu de novo {d} vezes seguidas: fica sem som até a próxima transmissão", .{t.reabre.falhas});
            e.som_estado.store(.nao_abriu, .release);
        } else std.log.info("tela: tenta abrir o som de novo em {d} s", .{@divTrunc(tela_som.Reabre.intervalo_ms, 1000)});
    }

    /// O som no registro, junto com a tela: do sistema até o pacote, e onde ele para. Os
    /// contadores zeram a cada conta, com o registro ligado ou não.
    fn estatisticasSom(t: *Trabalho, registra: bool) void {
        const r = e.som_cont.tira();
        e.som_trava.lock();
        const perdidas = e.som.perdidas;
        e.som_trava.unlock();
        const novas = perdidas -% t.som_perdidas;
        t.som_perdidas = perdidas;
        if (!registra or !t.o.som) return;
        var b: [192]u8 = undefined;
        if (t.som) |*so| if (so.contasApp()) |ca| std.log.info("tela: som de {s}: {d} streams de saída, {d} tocando, {d} ligações de pé na nossa entrada, {d} recusadas ou desfeitas", .{ t.som_modo.app.slice(), ca[0], ca[1], ca[2], ca[3] });
        const estado = e.som_estado.load(.acquire);
        const como = if (estado == .ativo) t.som_modo.texto(&b) else somMotivo(&b);
        std.log.info("tela: som ({s}: {s}): do sistema {d} quadros em {d} pacotes ({d} em silêncio), {d} amostras perdidas com a fila cheia, {d} de 20 ms tirados pela conexão; saíram {d} pacotes; não saíram: sem captura {d}, fila vazia {d}, sem Opus {d}, sem transporte ou DAVE pronto {d}, opus_encode {d}, DAVE {d}, grande demais {d}, sendto {d}", .{
            @tagName(estado),
            como,
            r.de(.quadros),
            r.de(.pacotes),
            r.de(.silenciosos),
            novas,
            r.de(.tirados),
            r.de(.enviados),
            r.de(.sem_captura),
            r.de(.fila_vazia),
            r.de(.sem_codificador),
            r.de(.sem_transporte),
            r.de(.opus_falhou),
            r.de(.dave_falhou),
            r.de(.grande_demais),
            r.de(.sendto_falhou),
        });
    }

    /// No registro de depuração, a cada 5 s: quantos quadros entraram e saíram e por onde.
    fn estatisticas(t: *Trabalho, agora: i64) void {
        if (agora - t.stats_ms < 5000) return;
        const s: f32 = @as(f32, @floatFromInt(agora - t.stats_ms)) / 1000;
        const registra = @import("../platform/debug_log.zig").isOn();
        if (registra) {
            std.log.info("tela: captura {d:.1} q/s, codificados {d:.1} q/s, {d} kbit/s, {d}x{d} por {s} ({s})", .{
                @as(f32, @floatFromInt(t.capturados)) / s,
                @as(f32, @floatFromInt(t.codificados)) / s,
                @as(u64, @intFromFloat(@as(f32, @floatFromInt(t.bytes * 8)) / s / 1000)),
                t.w,
                t.h,
                if (t.cod) |*x| x.nome() else "-",
                t.caminho.nome(),
            });
            if (t.placa_capt != .nenhum) t.registraSlots("tela");
        }
        t.estatisticasSom(registra);
        t.capturados = 0;
        t.codificados = 0;
        t.bytes = 0;
        t.stats_ms = agora;
    }

    /// O codificador é (ou vai ser) o da placa: o quadro da captura entra direto, sem I420.
    fn querPlaca(t: *const Trabalho) bool {
        if (t.cod) |*x| return x.naPlaca();
        return t.placa_prevista and t.modo != .processador;
    }

    fn garante(buf: *[]u8, n: usize) bool {
        if (buf.len >= n) return true;
        if (buf.len > 0) alloc.free(buf.*);
        buf.* = alloc.alloc(u8, n) catch {
            buf.* = &.{};
            return false;
        };
        return true;
    }

    /// A qualidade automática, depois de cada quadro novo codificado: os qps e o teto da
    /// altura mudam aqui (o codificador abre de novo no tamanho ou nos qps novos).
    fn autoQualidade(t: *Trabalho, agora: i64) void {
        if (!t.o.auto_q or t.h == 0) return;
        const pedido = t.o.qualidade.qps();
        const livre = if (t.h_livre != 0) t.h_livre else t.h;
        if (!t.aq.step(@intCast(agora * 1000), t.carga_us, t.fps, pedido == 60, t.h, livre, livre)) return;
        const fps: u32 = if (t.aq.fps30 and pedido == 60) 30 else pedido;
        std.log.info("tela: qualidade automática: {d}p a {d} q/s → teto {d}p, {d} q/s ({d:.1} ms por quadro){s}", .{
            t.h,
            t.fps,
            t.aq.cap,
            fps,
            @as(f32, @floatFromInt(t.carga_us)) / 1000,
            if (t.aq.reverted) " (descer não adiantou: volta)" else "",
        });
        if (fps != t.fps) {
            t.fps = fps;
            t.fechaCodificador();
            e.saida.store(@as(u64, t.w) << 32 | @as(u64, t.h) << 16 | t.fps, .release);
        }
        // O teto vale no próximo quadro (o tamanho muda e o codificador abre de novo).
        rect_teto = t.aq.cap;
        t.carga_us = 0;
    }

    /// O tamanho que sai para uma fonte `sw`×`sh`: o da qualidade e o teto da automática.
    fn saidaDe(t: *Trabalho, sw: u32, sh: u32) [2]u16 {
        const o = tf.tamanhoSaida(sw, sh, t.o.qualidade);
        t.h_livre = o[1];
        return tf.comTeto(o, rect_teto);
    }

    /// No registro: cada slot da placa (preso ou livre), o que seguramos e as faltas.
    fn registraSlots(t: *Trabalho, quem: []const u8) void {
        const st = t.cap.?.estadoPlaca();
        var b: [64]u8 = undefined;
        var n: usize = 0;
        for (st.held[0..@intCast(@max(0, @min(st.n_slots, 8)))]) |h| {
            if (n + 2 > b.len) break;
            b[n] = if (h != 0) '1' else '0';
            b[n + 1] = ' ';
            n += 2;
        }
        std.log.info("{s}: slots da placa [{s}] (1 = preso), seguramos {d}, faltou slot {d} vezes, refazer {d}, caminho {s}, placa {s}", .{
            quem,
            std.mem.trimEnd(u8, b[0..n], " "),
            t.vagas.segura(),
            st.starved,
            st.retry,
            @tagName(t.placa_capt),
            if (st.gpu_failed != 0) "falhou" else if (st.gpu_on != 0) "ligada" else "desligada",
        });
    }

    /// O vigia: ao vivo, a tela trazendo quadros e nada codificado por 2 s.
    fn vigiar(t: *Trabalho, agora: i64) void {
        const cap = if (t.cap) |*x| x else return;
        const st = cap.estadoPlaca();
        // Os quadros novos da fonte (no Windows, os da tela mesmo quando não viram quadro
        // para codificar: um slot preso aparece; no Linux, os que chegaram).
        const fonte: u32 = if (comptime tela.tem_tela and @import("builtin").os.tag == .windows) @intCast(@max(0, st.acquired -% t.fonte_antes)) else t.capturados_vigia;
        t.fonte_antes = st.acquired;
        t.capturados_vigia = 0;
        t.vig.capturou(fonte, agora);
        const ao_vivo = e.codec.load(.acquire) != 0 and !e.pausada.load(.acquire) and t.w != 0;
        const a = t.vig.confere(agora, ao_vivo);
        if (a == .nada) return;
        std.log.info("tela: ao vivo, a tela trazendo quadros e nenhum codificado por 2 s ({s}): {s}", .{
            if (t.cod) |*x| x.nome() else "sem codificador",
            if (a == .solta) "todo slot volta, o codificador abre de novo e sai um quadro-chave" else "de novo: a captura sai da placa",
        });
        t.registraSlots("tela (vigia)");
        if (t.vagas.solta()) |sl| cap.soltaPlaca(sl);
        cap.soltaTudo();
        t.placa_q = null;
        if (t.caminho == .placa) t.caminho = .nenhum;
        t.fechaCodificador();
        e.chave.store(true, .release);
        if (a == .sai_da_placa) {
            if (t.placa_capt != .nenhum) {
                cap.desligaPlaca();
                t.placa_capt = .nenhum;
                t.d3d = null;
            } else if (t.modo == .auto) {
                // Sem a captura pela placa (Linux, janela): o codificador vai para o processador.
                t.modo = .processador;
                t.placa_prevista = false;
            }
        }
    }

    /// Um quadro que já está na placa (Windows, monitor): o slot fica com a gente até o
    /// próximo chegar (é o que vai de novo com a tela parada).
    fn convertePlaca(t: *Trabalho, q: tela.QuadroPlaca) void {
        if (q.w != t.w or q.h != t.h) {
            t.w = q.w;
            t.h = q.h;
            if (t.cod) |*x| x.fecha();
            t.cod = null;
            e.na_placa.store(false, .release);
            e.saida.store(@as(u64, t.w) << 32 | @as(u64, t.h) << 16 | t.fps, .release);
        }
        t.capturados += 1;
        t.capturados_vigia += 1;
        if (t.vagas.novo(q.slot)) |velho| t.cap.?.soltaPlaca(velho);
        t.placa_q = q;
        t.caminho = .placa;
        if (!t.o.sem_previa) if (q.previa) |p| {
            if (t.agora - t.previa_ms >= 66) {
                t.previa_ms = t.agora;
                quadros.publicar(.{ .origem = .nossa_tela, .user = t.o.eu }, p, q.previa_w, q.previa_h, t.w, t.h);
            }
        };
        // A miniatura sai da prévia que a captura já reduziu (o quadro está na placa).
        if (q.previa) |p| guardaMiniatura(.{ .px = p, .w = q.previa_w, .h = q.previa_h, .passo = q.previa_w * 4, .formato = .rgba });
    }

    /// Windows, monitor: liga o caminho pela placa da captura para o codificador que abriu
    /// (o NVENC lê a memória da placa; o Media Foundation, a textura do D3D11).
    fn ligaPlacaCuda(t: *Trabalho) void {
        if (comptime @import("builtin").os.tag != .windows) return;
        if (t.placa_tentou or t.placa_capt != .nenhum) return;
        const cod = if (t.cod) |*x| x else return;
        if (!cod.aceitaCuda()) return;
        t.placa_tentou = true;
        if (t.cuda == null) t.cuda = hwenc.Cuda.abre();
        const cu = if (t.cuda) |*x| x else return;
        if (t.cap.?.ligaCuda(cu.g, rectDaQualidade)) {
            t.placa_capt = .cuda;
            std.log.info("tela: o quadro vai da tela ao NVENC sem passar pela CPU", .{});
        }
    }

    /// O quadro da captura (com o recorte) para o que o codificador lê: o BGRX copiado
    /// (placa, mesmo tamanho), a redução na placa da NVIDIA, ou o I420 do tamanho que sai.
    fn converte(t: *Trabalho, l: tf.Lido) void {
        const q = l.q.recortado(l.recorte);
        const o = t.saidaDe(q.w, q.h);
        if (o[0] != t.w or o[1] != t.h) {
            // A tela (ou a janela) mudou de tamanho: o codificador abre de novo.
            t.w = o[0];
            t.h = o[1];
            if (t.cod) |*x| x.fecha();
            t.cod = null;
            e.saida.store(@as(u64, t.w) << 32 | @as(u64, t.h) << 16 | t.fps, .release);
        }
        t.capturados += 1;
        t.capturados_vigia += 1;
        // Voltou a vir pela CPU (a placa falhou ou o vigia desligou): o slot que estava com a
        // gente volta para a captura.
        if (t.vagas.solta()) |sl| t.cap.?.soltaPlaca(sl);
        t.placa_q = null;
        if (!t.o.sem_previa) t.previa(q);
        guardaMiniatura(q);
        t.formato = q.formato;
        if (t.querPlaca()) {
            if (q.w == t.w and q.h == t.h) {
                if (garante(&t.bgrx, @as(usize, q.w) * q.h * 4) and tf.copia(q, t.bgrx)) {
                    t.caminho = .bgrx;
                    return;
                }
            } else if (!t.cuda_falhou and (t.cod == null or t.cod.?.aceitaCuda())) {
                if (t.cuda == null) t.cuda = hwenc.Cuda.abre();
                if (t.cuda) |*cu| if (cu.reduz(q.px, q.w, q.h, q.passo, t.w, t.h) != null) {
                    t.caminho = .cuda;
                    return;
                };
                std.log.info("tela: a redução na placa não deu, segue pelo processador", .{});
                t.cuda_falhou = true;
            }
        }
        t.caminho = .nenhum;
        if (!garante(&t.yuv, fmt.tamanhoI420(t.w, t.h))) {
            t.erro_conversao = true;
            return;
        }
        if (t.escala()) |x| if (x.converte(q, t.yuv, t.w, t.h)) {
            t.caminho = .i420;
            return;
        };
        t.cv.converte(q, t.yuv, t.w, t.h) catch {
            t.erro_conversao = true;
            return;
        };
        t.caminho = .i420;
    }

    /// A prévia da nossa transmissão, se a tela desenha ela (no máximo 15 por segundo), direto
    /// do quadro da captura.
    fn previa(t: *Trabalho, q: tf.Quadro) void {
        const k: quadros.Chave = .{ .origem = .nossa_tela, .user = t.o.eu };
        const cx = quadros.caixaVisivel(k) orelse {
            if (t.agora - t.previa_ms < 1000) return;
            t.previa_ms = t.agora;
            t.publica(k, q, 320, 180);
            return;
        };
        if (t.agora - t.previa_ms < 66) return;
        t.previa_ms = t.agora;
        t.publica(k, q, cx[0], cx[1]);
    }

    fn publica(t: *Trabalho, k: quadros.Chave, q: tf.Quadro, bw: u32, bh: u32) void {
        const ffv = @import("../platform/ffmpeg_video.zig");
        const sz = ffv.caber(t.w, t.h, @max(bw, 2), @max(bh, 2));
        if (sz[0] == 0) return;
        const need = @as(usize, sz[0]) * sz[1] * 4;
        if (!garante(&t.rgba, need)) return;
        if (!tf.previaRgba(q, t.rgba[0..need], sz[0], sz[1])) return;
        quadros.publicar(k, t.rgba[0..need], sz[0], sz[1], t.w, t.h);
    }

    fn fechaCodificador(t: *Trabalho) void {
        if (t.cod) |*x| x.fecha();
        t.cod = null;
        t.cod_codec = null;
        e.na_placa.store(false, .release);
    }

    fn codifica(t: *Trabalho, agora: i64, fps: u32) void {
        const pedido = e.codec.load(.acquire);
        if (pedido == 0 or t.w == 0) return t.fechaCodificador();
        const codec: rtp.Codec = @enumFromInt(pedido - 1);
        const teto = tf.taxa(t.w, t.h, fps);
        const pedida = e.taxa.load(.acquire);
        const taxa = if (pedida != 0) @min(pedida, teto) else teto;
        if (t.cod != null and t.cod_codec != codec) t.fechaCodificador();
        if (t.cod != null and diferente(taxa, t.taxa_aplicada)) {
            if (t.cod.?.mudaTaxa(taxa)) {
                t.taxa_aplicada = taxa;
            } else t.fechaCodificador();
        }
        if (t.cod == null) {
            if (t.cod_falhou_ms != 0 and agora - t.cod_falhou_ms < 5000) return;
            // Windows, Intel/AMD: o processador de vídeo do D3D11 liga antes, para o Media
            // Foundation abrir com o dispositivo dele.
            if (comptime @import("builtin").os.tag == .windows) {
                if (!t.placa_tentou and t.placa_prevista and codificador.tipoPlaca() == .mf and codec == .h264) {
                    t.placa_tentou = true;
                    t.d3d = t.cap.?.ligaD3d(rectDaQualidade);
                    if (t.d3d != null) t.placa_capt = .d3d;
                }
            }
            t.cod = codificador.Codificador.abrePegando(t, Trabalho.ffApi, .{ .codec = codec, .w = t.w, .h = t.h, .fps = fps, .taxa = taxa, .modo = t.modo, .tela = true, .va_nvidia = ffmpeg.vaNvidia(), .d3d = if (t.placa_capt == .d3d) t.d3d else null }) catch |err| {
                t.cod_falhou_ms = agora;
                t.falha(switch (err) {
                    error.SemFfmpeg => .sem_ffmpeg,
                    error.SemCodificador => .sem_codificador,
                    else => .falhou_codificador,
                });
                return;
            };
            t.cod_falhou_ms = 0;
            t.cod_codec = codec;
            t.taxa_aplicada = taxa;
            e.chave.store(true, .release);
            e.situacao.store(.ligada, .release);
            e.na_placa.store(t.cod.?.naPlaca(), .release);
            if (t.placa_capt == .d3d and !t.cod.?.aceitaD3d()) {
                // O encoder não aceitou a textura: tudo pela CPU, como antes.
                t.cap.?.desligaPlaca();
                t.placa_capt = .nenhum;
                t.d3d = null;
            }
            t.cap.?.limpaPlaca();
            t.ligaPlacaCuda();
            const nome = t.cod.?.nome();
            lock();
            @memset(&e.nome_cod, 0);
            const n = @min(nome.len, e.nome_cod.len - 1);
            @memcpy(e.nome_cod[0..n], nome[0..n]);
            unlock();
        }
        var cod = &t.cod.?;
        // O quadro guardado é para a placa, mas o codificador é o do processador (a placa não
        // abriu agora): o BGRX vira I420 aqui; o da placa da NVIDIA espera o próximo.
        if (!cod.aceitaBgrx() and t.caminho == .bgrx) {
            const q: tf.Quadro = .{ .px = t.bgrx, .w = t.w, .h = t.h, .passo = t.w * 4, .formato = t.formato };
            if (garante(&t.yuv, fmt.tamanhoI420(t.w, t.h)) and ((if (t.escala()) |x| x.converte(q, t.yuv, t.w, t.h) else false) or (if (t.cv.converte(q, t.yuv, t.w, t.h)) |_| true else |_| false))) {
                t.caminho = .i420;
            } else t.caminho = .nenhum;
        }
        if (t.caminho == .placa and !(cod.aceitaCuda() or cod.aceitaD3d())) {
            // O quadro está na placa, mas o codificador agora é o do processador: a captura
            // passa para a CPU (o próximo quadro já vem por lá).
            if (t.vagas.solta()) |sl| t.cap.?.soltaPlaca(sl);
            t.placa_q = null;
            t.cap.?.desligaPlaca();
            t.placa_capt = .nenhum;
            t.caminho = .nenhum;
        }
        if ((t.caminho == .cuda and !cod.aceitaCuda()) or t.caminho == .nenhum) {
            t.novo = false;
            return;
        }
        const chave = e.chave.swap(false, .acq_rel);
        var sink: Sink = .{ .codec = codec, .ts = envio.ts90(agora), .w = @intCast(t.w), .h = @intCast(t.h) };
        const r = switch (t.caminho) {
            .bgrx => cod.codificaQuadro(.{ .px = t.bgrx, .w = t.w, .h = t.h, .passo = t.w * 4, .formato = t.formato }, chave, agora, &sink),
            .cuda => cod.codificaDev(t.cuda.?.saida, t.cuda.?.saida_pitch, switch (t.formato) {
                .rgbx, .rgba => .rgbx,
                else => .bgrx,
            }, chave, agora, &sink),
            .i420 => cod.codificaI420(t.yuv, chave, agora, &sink),
            .placa => cod.codificaDev(t.placa_q.?.dev, t.placa_q.?.pitch, .bgrx, chave, agora, &sink),
            .nenhum => unreachable,
        };
        r catch {
            const era_placa = cod.naPlaca();
            std.log.info("tela: o codificador {s} falhou no meio", .{cod.nome()});
            t.fechaCodificador();
            e.chave.store(true, .release);
            if (era_placa) {
                t.erros_placa += 1;
                // Uma vez: abre de novo (um soluço do driver). Duas: no automático, o resto da
                // transmissão vai pelo processador.
                if (t.erros_placa >= 2 and t.modo == .auto) {
                    std.log.info("tela: a placa falhou duas vezes, o resto vai pelo processador", .{});
                    t.modo = .processador;
                    t.placa_prevista = false;
                }
                return;
            }
            t.cod_falhou_ms = agora;
            t.falha(.falhou_codificador);
            return;
        };
        t.erros_placa = 0;
        t.vig.codificou();
        t.novo = false;
        t.codificado_ms = agora;
        t.codificados += 1;
        t.bytes += sink.bytes;
    }
};

/// A qualidade da transmissão (e o teto da qualidade automática, 0: nenhum) para o
/// retângulo que a captura pela placa pede (a mesma thread: só a tela compartilha por vez).
var rect_qual: tf.Qualidade = .{};
var rect_teto: u32 = 0;

fn relogioUs() i64 {
    return @intCast(c.SDL_GetTicksNS() / 1000);
}

/// Do quadro inteiro (sem recorte) para o tamanho que sai (core/tela_formato.zig).
fn rectDaQualidade(fw: c_int, fh: c_int, crop: [*c]const f32, max_h: c_int, x: *c_int, y: *c_int, w: *c_int, h: *c_int, ow: *c_int, oh: *c_int) callconv(.c) void {
    _ = crop;
    _ = max_h;
    x.* = 0;
    y.* = 0;
    w.* = fw;
    h.* = fh;
    const o = tf.comTeto(tf.tamanhoSaida(@intCast(@max(fw, 2)), @intCast(@max(fh, 2)), rect_qual), rect_teto);
    ow.* = o[0];
    oh.* = o[1];
}

fn diferente(a: u32, b: u32) bool {
    const d = if (a > b) a - b else b - a;
    return @as(u64, d) * 10 > @as(u64, @max(b, 1));
}

/// Cada pacote do codificador vira um quadro na fila (cheia: o mais velho vai fora).
const Sink = struct {
    codec: rtp.Codec,
    ts: u32,
    w: u16,
    h: u16,
    bytes: usize = 0,

    pub fn pacote(s: *Sink, dados: []const u8, chave: bool) void {
        s.bytes += dados.len;
        lock();
        defer unlock();
        e.numero +%= 1;
        if (e.n == max_fila) {
            const velho = e.fila[0];
            std.mem.copyForwards(Quadro, e.fila[0 .. max_fila - 1], e.fila[1..max_fila]);
            e.fila[max_fila - 1] = velho;
            e.n -= 1;
        }
        const q = &e.fila[e.n];
        q.dados.clearRetainingCapacity();
        q.dados.appendSlice(alloc, dados) catch return;
        q.chave = chave;
        q.codec = s.codec;
        q.ts = s.ts;
        q.numero = e.numero;
        q.w = s.w;
        q.h = s.h;
        e.n += 1;
    }
};
