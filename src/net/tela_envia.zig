//! A nossa tela (Go Live), da captura ao quadro codificado, numa thread própria que só existe
//! enquanto a tela é compartilhada: sem ela, nenhum portal, nenhum PipeWire, nenhuma captura,
//! nada carregado.
//!
//! A thread abre a captura (platform/tela.zig: no Linux, o portal mostra a escolha do
//! sistema primeiro), converte cada quadro novo para I420 no tamanho da qualidade (o swscale
//! do FFmpeg, platform/ffmpeg_tela.zig; sem ele, core/tela_formato.zig), publica a prévia (só
//! quando a tela desenha a nossa transmissão, no tamanho em que desenha) e, quando a conexão
//! da transmissão pede um codec, codifica (platform/ffmpeg_codifica.zig, como tela) e deixa o
//! quadro numa fila de 4 para ela. Tela parada não manda quadro: o último vai de novo a cada
//! segundo (e quando pedem um quadro-chave), para quem chega ver alguma coisa.
//!
//! O som (com "compartilhar o som"): a captura de platform/tela.zig põe na fila de
//! core/tela_audio.zig, e a conexão tira 20 ms por vez (`pegaSom`).
//!
//! A conexão (net/video_envia.zig, a fonte `tela`) pede o codec, um quadro-chave e a taxa,
//! e pega os quadros numerados (como os da câmera, net/camera_envia.zig).
const std = @import("std");
const c = @import("c");
const rtp = @import("../core/video_rtp.zig");
const fmt = @import("../core/camera_formato.zig");
const tf = @import("../core/tela_formato.zig");
const tela_audio = @import("../core/tela_audio.zig");
const envio = @import("../core/video_envio.zig");
const tela = @import("../platform/tela.zig");
const ffmpeg = @import("../platform/ffmpeg.zig");
const ffc = @import("../platform/ffmpeg_codifica.zig");
const fft = @import("../platform/ffmpeg_tela.zig");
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
    hw: bool = true,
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
    e.som_trava.lock();
    e.som.limpa();
    e.som_trava.unlock();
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
    unlock();
    e.situacao.store(.desligada, .release);
    e.codec.store(0, .release);
    e.som_ativo.store(false, .release);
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

pub fn codificador() []const u8 {
    return std.mem.sliceTo(&e.nome_cod, 0);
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
    if (!e.som_ativo.load(.acquire)) return false;
    e.som_trava.lock();
    defer e.som_trava.unlock();
    return e.som.tira(out);
}

// --- A thread --------------------------------------------------------------------------

fn threadMain(_: ?*anyopaque) callconv(.c) c_int {
    var t: Trabalho = .{ .o = e.opcoes, .cv = tf.Conversor.init(alloc) };
    t.run();
    t.deinit();
    return 0;
}

const Trabalho = struct {
    o: Opcoes,
    cap: ?tela.Captura = null,
    som: ?tela.Som = null,
    cv: tf.Conversor,
    esc: ?fft.Escala = null,
    cod: ?ffc.Codificador = null,
    /// O FFmpeg carregado enquanto a tela vai (solto no fim, depois de fechar).
    uso: ffmpeg.Uso = .{},
    cod_codec: ?rtp.Codec = null,
    cod_falhou_ms: i64 = 0,
    taxa_aplicada: u32 = 0,
    /// O I420 do tamanho que sai (0: nenhum quadro ainda).
    yuv: []u8 = &.{},
    w: u32 = 0,
    h: u32 = 0,
    rgba: []u8 = &.{},
    proximo_ms: i64 = 0,
    codificado_ms: i64 = 0,
    previa_ms: i64 = 0,
    /// Um quadro convertido desde a última codificação.
    novo: bool = false,
    erro_conversao: bool = false,

    fn deinit(t: *Trabalho) void {
        if (t.cod) |*x| x.fecha();
        if (t.esc) |*x| x.fecha();
        t.uso.solta();
        if (t.som) |*x| x.fecha();
        if (t.cap) |*x| x.fecha();
        t.cv.deinit();
        if (t.yuv.len > 0) alloc.free(t.yuv);
        if (t.rgba.len > 0) alloc.free(t.rgba);
        e.saida.store(0, .release);
    }

    fn falha(_: *Trabalho, s: Situacao) void {
        e.situacao.store(s, .release);
    }

    fn run(t: *Trabalho) void {
        const q = t.o.qualidade;
        const fps: u32 = q.qps();
        t.cap = tela.Captura.abre(alloc, t.o.origem, fps, t.o.tokenSlice(), &e.parar) catch |err| return t.falha(switch (err) {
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
        const capi = ffmpeg.codificaApi(&t.uso) orelse return t.falha(.sem_ffmpeg);
        if (ffmpeg.telaApi(&t.uso)) |api| t.esc = fft.Escala.init(api);
        // Automática: 1080p se o H.264 da placa de vídeo abre (da primeira vez, abre um pequeno
        // para ver), senão 720p: no processador, 1080p pesa e o som dos outros falha.
        if (t.o.qualidade.auto) t.o.qualidade.res = if (t.o.hw and ffc.placaAbre(capi, ffmpeg.vaNvidia())) .p1080 else .p720;
        if (t.o.som and tela.tem_som) {
            if (tela.Som.abre(alloc, &e.som, &e.som_trava)) |s| {
                t.som = s;
                e.som_ativo.store(true, .release);
            } else |_| {}
        }
        e.situacao.store(.ligada, .release);
        const intervalo: i64 = @divTrunc(1000, @as(i64, fps));
        while (!e.parar.load(.acquire)) {
            const agora = nowMs();
            if (t.som) |*s| s.poll(agora);
            if (t.cap.?.acabou()) return t.falha(.acabou);
            if (e.pausada.load(.acquire)) {
                c.SDL_Delay(20);
                continue;
            }
            if (agora >= t.proximo_ms) {
                t.proximo_ms = @max(t.proximo_ms + intervalo, agora - intervalo);
                if (t.cap.?.comQuadro(agora, t, converte)) {
                    if (t.erro_conversao) return t.falha(.falhou_captura);
                    t.novo = true;
                    if (!t.o.sem_previa) t.previa(agora);
                }
                const repete = t.w != 0 and (e.chave.load(.acquire) or agora - t.codificado_ms >= repete_ms);
                if (t.novo or repete) t.codifica(agora, fps);
            }
            const falta = t.proximo_ms - nowMs();
            c.SDL_Delay(@intCast(std.math.clamp(falta, 1, 20)));
        }
    }

    /// O quadro da captura (com o recorte) para o I420 do tamanho da qualidade.
    fn converte(t: *Trabalho, l: tf.Lido) void {
        const q = l.q.recortado(l.recorte);
        const o = tf.tamanhoSaida(q.w, q.h, t.o.qualidade);
        if (o[0] != t.w or o[1] != t.h) {
            // A tela (ou a janela) mudou de tamanho: o codificador abre de novo.
            if (t.yuv.len > 0) alloc.free(t.yuv);
            t.yuv = alloc.alloc(u8, fmt.tamanhoI420(o[0], o[1])) catch {
                t.yuv = &.{};
                t.w = 0;
                t.h = 0;
                t.erro_conversao = true;
                return;
            };
            t.w = o[0];
            t.h = o[1];
            if (t.cod) |*x| x.fecha();
            t.cod = null;
            e.saida.store(@as(u64, t.w) << 32 | @as(u64, t.h) << 16 | t.o.qualidade.qps(), .release);
        }
        if (t.esc) |*x| if (x.converte(q, t.yuv, t.w, t.h)) return;
        t.cv.converte(q, t.yuv, t.w, t.h) catch {
            t.erro_conversao = true;
        };
    }

    /// A prévia da nossa transmissão, se a tela desenha ela (no máximo 15 por segundo).
    fn previa(t: *Trabalho, agora: i64) void {
        const k: quadros.Chave = .{ .origem = .nossa_tela, .user = t.o.eu };
        const cx = quadros.caixaVisivel(k) orelse {
            if (agora - t.previa_ms < 1000) return;
            t.previa_ms = agora;
            t.publica(k, 320, 180);
            return;
        };
        if (agora - t.previa_ms < 66) return;
        t.previa_ms = agora;
        t.publica(k, cx[0], cx[1]);
    }

    fn publica(t: *Trabalho, k: quadros.Chave, bw: u32, bh: u32) void {
        const ffv = @import("../platform/ffmpeg_video.zig");
        const sz = ffv.caber(t.w, t.h, @max(bw, 2), @max(bh, 2));
        if (sz[0] == 0 or t.yuv.len == 0) return;
        const need = @as(usize, sz[0]) * sz[1] * 4;
        if (t.rgba.len < need) {
            if (t.rgba.len > 0) alloc.free(t.rgba);
            t.rgba = alloc.alloc(u8, need) catch {
                t.rgba = &.{};
                return;
            };
        }
        fmt.i420ParaRgba(t.yuv, t.w, t.h, t.rgba[0..need], sz[0], sz[1]);
        quadros.publicar(k, t.rgba[0..need], sz[0], sz[1], t.w, t.h);
    }

    fn codifica(t: *Trabalho, agora: i64, fps: u32) void {
        const pedido = e.codec.load(.acquire);
        if (pedido == 0 or t.w == 0) {
            if (t.cod) |*x| x.fecha();
            t.cod = null;
            t.cod_codec = null;
            return;
        }
        const codec: rtp.Codec = @enumFromInt(pedido - 1);
        const teto = tf.taxa(t.w, t.h, fps);
        const pedida = e.taxa.load(.acquire);
        const taxa = if (pedida != 0) @min(pedida, teto) else teto;
        if (t.cod != null and t.cod_codec != codec) {
            t.cod.?.fecha();
            t.cod = null;
        }
        if (t.cod != null and diferente(taxa, t.taxa_aplicada)) {
            if (t.cod.?.mudaTaxa(taxa)) {
                t.taxa_aplicada = taxa;
            } else {
                t.cod.?.fecha();
                t.cod = null;
            }
        }
        if (t.cod == null) {
            if (t.cod_falhou_ms != 0 and agora - t.cod_falhou_ms < 5000) return;
            const api = ffmpeg.codificaApi(&t.uso) orelse return t.falha(.sem_ffmpeg);
            t.cod = ffc.Codificador.abre(api, .{ .codec = codec, .w = t.w, .h = t.h, .fps = fps, .taxa = taxa, .hw = t.o.hw, .tela = true, .va_nvidia = ffmpeg.vaNvidia() }) catch |err| {
                t.cod_falhou_ms = agora;
                t.falha(if (err == error.SemCodificador) .sem_codificador else .falhou_codificador);
                return;
            };
            t.cod_falhou_ms = 0;
            t.cod_codec = codec;
            t.taxa_aplicada = taxa;
            e.chave.store(true, .release);
            e.situacao.store(.ligada, .release);
            const nome = t.cod.?.nome();
            @memset(&e.nome_cod, 0);
            const n = @min(nome.len, e.nome_cod.len - 1);
            @memcpy(e.nome_cod[0..n], nome[0..n]);
        }
        const chave = e.chave.swap(false, .acq_rel);
        var sink: Sink = .{ .codec = codec, .ts = envio.ts90(agora), .w = @intCast(t.w), .h = @intCast(t.h) };
        t.cod.?.codifica(t.yuv, chave, &sink) catch {
            t.cod.?.fecha();
            t.cod = null;
            t.cod_falhou_ms = agora;
            t.falha(.falhou_codificador);
            return;
        };
        t.novo = false;
        t.codificado_ms = agora;
    }
};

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

    pub fn pacote(s: *Sink, dados: []const u8, chave: bool) void {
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
