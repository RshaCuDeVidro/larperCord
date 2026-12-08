//! A nossa câmera, da captura ao quadro codificado, numa thread própria que só existe
//! enquanto a câmera está ligada (na call ou na prévia das Configurações): sem ela, nenhum
//! aparelho aberto, nenhuma thread, nada carregado.
//!
//! A thread abre a câmera (platform/camera.zig) no modo mais perto do escolhido, converte
//! cada quadro para I420 (core/camera_formato.zig; o MJPEG pelo decodificador do FFmpeg),
//! reduz ao tamanho de saída, publica a prévia (só quando a tela desenha o nosso quadro, e
//! no tamanho em que desenha, por net/video_quadros.zig) e, quando a conexão de voz pede um
//! codec, codifica (platform/codificador.zig: a placa de vídeo, ou o processador pelo FFmpeg)
//! e deixa o quadro numa fila de 4 para ela.
//!
//! A conexão de voz (net/video_envia.zig) pede o codec (o que o Discord escolheu), um
//! quadro-chave (PLI, alguém entrando, troca de chave do DAVE) e a taxa (banda); e pega os
//! quadros, cada um com um número: um número pulado é um quadro perdido na fila, e só um
//! quadro-chave recomeça.
const std = @import("std");
const c = @import("c");
const rtp = @import("../core/video_rtp.zig");
const fmt = @import("../core/camera_formato.zig");
const envio = @import("../core/video_envio.zig");
const camera = @import("../platform/camera.zig");
const ffmpeg = @import("../platform/ffmpeg.zig");
const ffc = @import("../platform/ffmpeg_codifica.zig");
const codif = @import("../platform/codificador.zig");
const quadros = @import("video_quadros.zig");
const Id = @import("../core/types.zig").Id;
const Atomic = std.atomic.Value;

const alloc = std.heap.c_allocator;
const nowMs = @import("fake_gateway.zig").nowMs;

/// Como está a câmera (lido pela interface a cada quadro).
pub const Situacao = enum(u8) {
    desligada,
    abrindo,
    ligada,
    /// Sem FFmpeg (a câmera em MJPEG precisa dele para a prévia; mandar sempre precisa).
    sem_ffmpeg,
    /// FFmpeg sem nenhum codificador de H.264 nem VP8.
    sem_codificador,
    sem_camera,
    /// A câmera existe mas não abriu (outro programa usando, sem permissão, sem modo).
    falhou_camera,
    /// O codificador não abriu (nenhum dos candidatos).
    falhou_codificador,
};

pub const Opcoes = struct {
    /// A câmera escolhida (vazio: a primeira).
    id: [256]u8 = @splat(0),
    id_len: usize = 0,
    resolucao: u8 = 1,
    qps: u8 = 1,
    hw: bool = true,
    /// Nós (a prévia vai para o nosso quadro).
    eu: Id = 0,
    /// A demonstração: sem prévia local; o que a tela mostra é o que voltou pelo caminho de
    /// verdade (codificado, empacotado, montado e decodificado).
    sem_previa: bool = false,

    pub fn idSlice(o: *const Opcoes) []const u8 {
        return o.id[0..o.id_len];
    }
};

/// Um quadro codificado para a conexão de voz.
pub const Quadro = struct {
    dados: std.ArrayList(u8) = .empty,
    chave: bool = false,
    codec: rtp.Codec = .h264,
    /// O relógio RTP (90 kHz) de quando foi capturado.
    ts: u32 = 0,
    /// Sobe de um em um; um número pulado é um quadro que ficou para trás.
    numero: u64 = 0,
    w: u16 = 0,
    h: u16 = 0,

    pub fn deinit(q: *Quadro) void {
        q.dados.deinit(alloc);
    }
};

const max_fila = 4;

const Estado = struct {
    mutex: ?*c.SDL_Mutex = null,
    thread: ?*c.SDL_Thread = null,
    parar: Atomic(bool) = .init(false),
    situacao: Atomic(Situacao) = .init(.desligada),
    opcoes: Opcoes = .{},
    /// Pedidos da conexão de voz (0 = nenhum codec; 1 + Codec).
    codec: Atomic(u8) = .init(0),
    chave: Atomic(bool) = .init(true),
    taxa: Atomic(u32) = .init(0),
    /// O tamanho e os qps que saem (para o op 12).
    saida: Atomic(u64) = .init(0),
    nome_cod: [32]u8 = @splat(0),
    // Sob `mutex`.
    fila: [max_fila]Quadro = @splat(.{}),
    n: usize = 0,
    numero: u64 = 0,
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

/// Liga (ou troca as opções: a câmera abre de novo). Da thread da interface.
pub fn liga(o: Opcoes) void {
    if (e.thread != null) {
        if (std.mem.eql(u8, o.idSlice(), e.opcoes.idSlice()) and o.resolucao == e.opcoes.resolucao and o.qps == e.opcoes.qps and o.hw == e.opcoes.hw and o.sem_previa == e.opcoes.sem_previa) {
            // Só voltou a ficar ligada depois de um erro: tenta de novo.
            const s = e.situacao.load(.acquire);
            if (s == .abrindo or s == .ligada) return;
        }
        desliga();
    }
    e.opcoes = o;
    e.parar.store(false, .release);
    e.chave.store(true, .release);
    e.situacao.store(.abrindo, .release);
    e.thread = c.SDL_CreateThread(threadMain, "camera", null);
    if (e.thread == null) e.situacao.store(.falhou_camera, .release);
}

/// Desliga e espera a thread sair (solta a câmera e o codificador).
pub fn desliga() void {
    const th = e.thread orelse {
        e.situacao.store(.desligada, .release);
        return;
    };
    e.parar.store(true, .release);
    c.SDL_WaitThread(th, null);
    e.thread = null;
    // Sob o lock: a conexão de voz pode estar trocando buffers com a fila agora mesmo.
    lock();
    for (&e.fila) |*q| q.deinit();
    e.fila = @splat(.{});
    e.n = 0;
    unlock();
    e.situacao.store(.desligada, .release);
    e.codec.store(0, .release);
    quadros.soltar(.{ .origem = .camera, .user = e.opcoes.eu });
}

pub fn ligada() bool {
    return e.thread != null;
}

pub fn situacao() Situacao {
    return e.situacao.load(.acquire);
}

/// O nome do codificador em uso ("" antes de abrir).
pub fn codificador() []const u8 {
    return std.mem.sliceTo(&e.nome_cod, 0);
}

// --- A conexão de voz -------------------------------------------------------------------

/// O codec que o Discord escolheu para nós (null: parar de codificar).
pub fn pedeCodec(codec: ?rtp.Codec) void {
    e.codec.store(if (codec) |x| @as(u8, @intFromEnum(x)) + 1 else 0, .release);
}

pub fn pedeChave() void {
    e.chave.store(true, .release);
}

pub fn pedeTaxa(bps: u32) void {
    e.taxa.store(bps, .release);
}

pub const Saida = struct { w: u16, h: u16, fps: u8 };

/// O tamanho e os qps que saem (0: a câmera ainda não abriu).
pub fn saida() Saida {
    const v = e.saida.load(.acquire);
    return .{ .w = @truncate(v >> 32), .h = @truncate(v >> 16), .fps = @truncate(v) };
}

/// O próximo quadro codificado (troca os buffers com `out`, sem copiar). false: nenhum.
pub fn pega(out: *Quadro) bool {
    if (e.mutex == null) return false;
    lock();
    defer unlock();
    if (e.n == 0) return false;
    std.mem.swap(Quadro, out, &e.fila[0]);
    // A vaga fica com o buffer velho de `out` (reaproveitado na próxima vez).
    const velho = e.fila[0];
    std.mem.copyForwards(Quadro, e.fila[0 .. e.n - 1], e.fila[1..e.n]);
    e.fila[e.n - 1] = velho;
    e.n -= 1;
    return true;
}

// --- A thread --------------------------------------------------------------------------

fn threadMain(_: ?*anyopaque) callconv(.c) c_int {
    var t: Trabalho = .{ .o = e.opcoes };
    t.run();
    t.deinit();
    return 0;
}

const Trabalho = struct {
    o: Opcoes,
    cap: ?camera.Captura = null,
    mjpeg: ?ffc.Mjpeg = null,
    cod: ?codif.Codificador = null,
    /// O FFmpeg carregado enquanto a câmera está ligada (solto no fim, depois de fechar).
    uso: ffmpeg.Uso = .{},
    cod_codec: ?rtp.Codec = null,
    /// Quando o codificador falhou ao abrir (tenta de novo depois de um tempo).
    cod_falhou_ms: i64 = 0,
    taxa_aplicada: u32 = 0,
    alvo: fmt.Alvo = undefined,
    /// O I420 do tamanho da câmera e o do tamanho de saída (o mesmo, sem redução).
    bruto: []u8 = &.{},
    saida: []u8 = &.{},
    w: u32 = 0,
    h: u32 = 0,
    rgba: []u8 = &.{},
    proximo_ms: i64 = 0,
    previa_ms: i64 = 0,
    n: u32 = 0,

    fn deinit(t: *Trabalho) void {
        if (t.cod) |*x| x.fecha();
        if (t.mjpeg) |*x| x.fecha();
        t.uso.solta();
        if (t.cap) |*x| x.fecha();
        if (t.saida.len > 0 and t.saida.ptr != t.bruto.ptr) alloc.free(t.saida);
        if (t.bruto.len > 0) alloc.free(t.bruto);
        if (t.rgba.len > 0) alloc.free(t.rgba);
        e.saida.store(0, .release);
    }

    fn falha(t: *Trabalho, s: Situacao) void {
        _ = t;
        e.situacao.store(s, .release);
    }

    /// As funções do codificador do FFmpeg (carrega se preciso; null: sem FFmpeg).
    fn ffApi(t: *Trabalho) ?*const ffc.Api {
        return ffmpeg.codificaApi(&t.uso);
    }

    fn run(t: *Trabalho) void {
        t.alvo = fmt.alvo(t.o.resolucao, t.o.qps);
        t.cap = camera.Captura.abre(t.o.idSlice(), t.alvo) catch |err| return t.falha(switch (err) {
            error.SemCamera => .sem_camera,
            else => .falhou_camera,
        });
        const modo = t.cap.?.modo;
        const out = fmt.tamanhoSaida(modo, t.alvo);
        t.w = out[0];
        t.h = out[1];
        const fps: u8 = @min(modo.fps, t.alvo.fps);
        e.saida.store(@as(u64, t.w) << 32 | @as(u64, t.h) << 16 | fps, .release);
        t.bruto = alloc.alloc(u8, fmt.tamanhoI420(modo.w, modo.h)) catch return t.falha(.falhou_camera);
        t.saida = if (modo.w == t.w and modo.h == t.h) t.bruto else alloc.alloc(u8, fmt.tamanhoI420(t.w, t.h)) catch return t.falha(.falhou_camera);
        if (modo.formato == .mjpeg) {
            const api = ffmpeg.codificaApi(&t.uso) orelse return t.falha(.sem_ffmpeg);
            t.mjpeg = ffc.Mjpeg.abre(api, alloc) catch return t.falha(.sem_ffmpeg);
        }
        e.situacao.store(.ligada, .release);
        const intervalo: i64 = @divTrunc(1000, @as(i64, fps));
        while (!e.parar.load(.acquire)) {
            const agora = nowMs();
            if (t.cap.?.teste()) |ts| {
                // A câmera de teste: o padrão, no ritmo dos qps.
                if (agora < t.proximo_ms) {
                    c.SDL_Delay(@intCast(@min(t.proximo_ms - agora, 20)));
                    continue;
                }
                t.proximo_ms = @max(t.proximo_ms + intervalo, agora - intervalo);
                fmt.padrao(t.saida, t.w, t.h, ts.n);
                ts.n +%= 1;
            } else {
                const q = (t.cap.?.quadro(100) catch return t.falha(.falhou_camera)) orelse continue;
                // Câmeras mandam mais quadros que o pedido às vezes: o ritmo é o nosso.
                if (agora + @divTrunc(intervalo, 4) < t.proximo_ms) continue;
                t.proximo_ms = @max(t.proximo_ms + intervalo, agora - intervalo);
                if (!t.converte(q, modo)) continue;
                if (t.saida.ptr != t.bruto.ptr) fmt.reduzI420(t.bruto, modo.w, modo.h, t.saida, t.w, t.h);
            }
            t.n +%= 1;
            if (!t.o.sem_previa) t.previa(agora);
            t.codifica(agora, fps);
        }
    }

    fn converte(t: *Trabalho, q: camera.Bruto, modo: fmt.Modo) bool {
        const w: u32 = modo.w;
        const h: u32 = modo.h;
        switch (q.formato) {
            .yuyv => {
                if (q.dados.len < @as(usize, q.passo) * h or q.passo < w * 2) return false;
                fmt.yuyvParaI420(q.dados, q.passo, w, h, t.bruto);
            },
            .nv12 => {
                const ys = @as(usize, q.passo) * h;
                if (q.passo < w or q.dados.len < ys + @as(usize, q.passo) * (h / 2)) return false;
                fmt.nv12ParaI420(q.dados[0..ys], q.passo, q.dados[ys..], q.passo, w, h, t.bruto);
            },
            .mjpeg => {
                const m = if (t.mjpeg) |*x| x else return false;
                if (!m.decodifica(q.dados, w, h, t.bruto)) return false;
            },
        }
        return true;
    }

    /// A prévia no nosso quadro, se a tela desenha ele (no máximo 30 por segundo).
    fn previa(t: *Trabalho, agora: i64) void {
        const k: quadros.Chave = .{ .origem = .camera, .user = t.o.eu };
        const cx = quadros.caixaVisivel(k) orelse {
            // Ainda ninguém olhando: uma imagem de vez em quando, para a primeira aparecer.
            if (agora - t.previa_ms < 500) return;
            t.previa_ms = agora;
            t.publica(k, 320, 240);
            return;
        };
        if (agora - t.previa_ms < 33) return;
        t.previa_ms = agora;
        t.publica(k, cx[0], cx[1]);
    }

    fn publica(t: *Trabalho, k: quadros.Chave, bw: u32, bh: u32) void {
        const ffv = @import("../platform/ffmpeg_video.zig");
        const sz = ffv.caber(t.w, t.h, @max(bw, 2), @max(bh, 2));
        if (sz[0] == 0) return;
        const need = @as(usize, sz[0]) * sz[1] * 4;
        if (t.rgba.len < need) {
            if (t.rgba.len > 0) alloc.free(t.rgba);
            t.rgba = alloc.alloc(u8, need) catch {
                t.rgba = &.{};
                return;
            };
        }
        fmt.i420ParaRgba(t.saida, t.w, t.h, t.rgba[0..need], sz[0], sz[1]);
        quadros.publicar(k, t.rgba[0..need], sz[0], sz[1], t.w, t.h);
    }

    fn codifica(t: *Trabalho, agora: i64, fps: u8) void {
        const pedido = e.codec.load(.acquire);
        if (pedido == 0) {
            if (t.cod) |*x| x.fecha();
            t.cod = null;
            t.cod_codec = null;
            return;
        }
        const codec: rtp.Codec = @enumFromInt(pedido - 1);
        const taxa_pedida = e.taxa.load(.acquire);
        const taxa = if (taxa_pedida != 0) taxa_pedida else fmt.taxa(t.w, t.h, fps);
        if (t.cod != null and t.cod_codec != codec) {
            t.cod.?.fecha();
            t.cod = null;
        }
        // A taxa mudou bastante: o x264 muda no meio, os outros abrem de novo (num quadro-chave).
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
            ffmpeg.ligaAutotestePlaca();
            // O FFmpeg só para o codificador do processador: com a placa, ele nem carrega.
            t.cod = codif.Codificador.abrePegando(t, Trabalho.ffApi, .{ .codec = codec, .w = t.w, .h = t.h, .fps = fps, .taxa = taxa, .modo = if (t.o.hw) .auto else .processador, .va_nvidia = ffmpeg.vaNvidia() }) catch |err| {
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
            const nome = t.cod.?.nome();
            @memset(&e.nome_cod, 0);
            @memcpy(e.nome_cod[0..@min(nome.len, e.nome_cod.len - 1)], nome[0..@min(nome.len, e.nome_cod.len - 1)]);
        }
        const chave = e.chave.swap(false, .acq_rel);
        var sink: Sink = .{ .codec = codec, .ts = envio.ts90(agora), .w = @intCast(t.w), .h = @intCast(t.h) };
        t.cod.?.codificaI420(t.saida, chave, agora, &sink) catch {
            t.cod.?.fecha();
            t.cod = null;
            t.cod_falhou_ms = agora;
            t.falha(.falhou_codificador);
        };
    }
};

fn diferente(a: u32, b: u32) bool {
    const d = if (a > b) a - b else b - a;
    return @as(u64, d) * 10 > @as(u64, @max(b, 1));
}

/// Cada pacote do codificador vira um quadro na fila (cheia: o mais velho vai fora, e o
/// número pulado avisa a conexão).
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
