//! As imagens do vídeo das calls, entre a rede e a tela. A thread de voz (net/voice.zig,
//! por net/video_recebe.zig) entrega cada quadro já montado e sem o DAVE; uma thread por
//! vídeo decodifica com o FFmpeg (platform/ffmpeg_video.zig) e deixa a última imagem com os
//! planos YUV como vieram (a placa converte e reduz) ou, quando a placa não aceita ou o
//! vídeo é bem maior que o lugar dele (core/video_cor.zig), em RGBA no tamanho em que a
//! tela desenha; a tela (ui/video_chamada.zig) sobe essa imagem para uma textura.
//!
//! Só decodifica o que aparece: a tela marca cada quadro de vídeo que desenhou (`ver`), e
//! o que ficou um tempo sem ser desenhado (outra conversa aberta, a janela minimizada ou
//! na bandeja, o quadro rolado para fora) para de receber da rede e a thread dorme e
//! depois sai, soltando o decodificador e o uso do FFmpeg (platform/ffmpeg.zig solta as
//! bibliotecas depois de um tempo sem ninguém). Ninguém com vídeo: nenhuma vaga ocupada,
//! nenhuma thread, nada carregado.
const std = @import("std");
const c = @import("c");
const rtp = @import("../core/video_rtp.zig");
const video_cor = @import("../core/video_cor.zig");
const ffv = @import("../platform/ffmpeg_video.zig");
const ffmpeg = @import("../platform/ffmpeg.zig");
const Id = @import("../core/types.zig").Id;
const Atomic = std.atomic.Value;

const alloc = std.heap.c_allocator;
const nowMs = @import("fake_gateway.zig").nowMs;

/// De onde vem o vídeo: a câmera de alguém na call, a transmissão que estamos vendo, ou a
/// nossa (a prévia, ou na demonstração o que voltou pelo caminho inteiro).
pub const Origem = enum(u8) { camera, tela, nossa_tela };
pub const Chave = struct {
    origem: Origem,
    user: Id,

    fn eql(a: Chave, b: Chave) bool {
        return a.origem == b.origem and a.user == b.user;
    }
};

pub const Status = enum(u8) {
    /// Ainda sem imagem (esperando o primeiro quadro-chave).
    esperando,
    tocando,
    /// Sem FFmpeg (ou sem decodificador para o codec que chegou).
    sem_ffmpeg,
    falhou,
};

/// O que a interface escolheu (Configurações → Voz → Vídeo), lido pelas threads.
pub const Cfg = struct {
    cameras: Atomic(bool) = .init(true),
    hw: Atomic(bool) = .init(true),
};
pub var cfg: Cfg = .{};

/// Sem desenho por mais que isso, o vídeo não está na tela.
pub const visto_ms: i64 = 800;
/// A thread sem quadro nenhum por mais que isso sai e solta o decodificador.
const ocioso_ms: i64 = 5000;
/// A vaga sem desenho nem quadro por mais que isso é esquecida.
const esquece_ms: i64 = 30_000;
const max_vagas = 16;
const max_fila = 6;

const Codificado = struct { dados: []u8, codec: rtp.Codec, chave: bool };

const Vaga = struct {
    usada: bool = false,
    chave: Chave = .{ .origem = .camera, .user = 0 },
    /// A tela desenhou agora (ms) e no tamanho de agora, em pixels (w << 32 | h).
    visto: Atomic(i64) = .init(0),
    caixa: Atomic(u64) = .init(0),
    /// Quando a caixa mudou: o mesmo vídeo em duas janelas fica com a maior das duas.
    caixa_ms: i64 = 0,
    /// O decodificador pediu um quadro-chave (errou, ou a fila encheu).
    quer_chave: Atomic(bool) = .init(false),
    // O resto, sob `mutex`.
    fila: [max_fila]Codificado = undefined,
    n: usize = 0,
    thread: ?*c.SDL_Thread = null,
    parar: bool = false,
    /// A última imagem pronta, o formato e o tamanho dela; `gen` sobe a cada uma.
    px: []u8 = &.{},
    formato: video_cor.Formato = .rgba,
    cor: video_cor.Cor = .{},
    w: u32 = 0,
    h: u32 = 0,
    gen: u32 = 0,
    /// O tamanho do vídeo de verdade.
    src_w: u32 = 0,
    src_h: u32 = 0,
    status: Status = .esperando,
    hw: bool = false,
    imagens: u32 = 0,
    ultimo_quadro: i64 = 0,
};

var vagas: [max_vagas]Vaga = @splat(.{});
var mutex: ?*c.SDL_Mutex = null;
var cond: ?*c.SDL_Condition = null;
/// O tipo do evento que acorda a interface (ctx.images.wake_type), da primeira vez que ela desenha.
var wake_type: Atomic(u32) = .init(0);
/// Sobe quando uma imagem nova fica pronta (a interface confere uma vez por quadro).
pub var mudou: Atomic(u32) = .init(0);

fn lock() void {
    if (mutex == null) {
        // Só a thread da interface e as de voz chegam aqui; a primeira cria.
        initLock();
    }
    c.SDL_LockMutex(mutex);
}

var init_flag: Atomic(bool) = .init(false);
fn initLock() void {
    while (init_flag.swap(true, .acquire)) std.atomic.spinLoopHint();
    defer init_flag.store(false, .release);
    if (mutex == null) {
        cond = c.SDL_CreateCondition();
        mutex = c.SDL_CreateMutex();
    }
}

fn unlock() void {
    c.SDL_UnlockMutex(mutex);
}

fn achar(k: Chave) ?*Vaga {
    for (&vagas) |*v| if (v.usada and v.chave.eql(k)) return v;
    return null;
}

/// A vaga de `k`, ou uma livre (sob o lock).
fn vagaDe(k: Chave) ?*Vaga {
    if (achar(k)) |v| return v;
    for (&vagas) |*v| if (!v.usada and v.thread == null) {
        v.* = .{ .usada = true, .chave = k };
        return v;
    };
    return null;
}

// --- A interface ---------------------------------------------------------------

/// A tela desenhou o vídeo de `k` agora, numa caixa de `w`×`h` pixels.
pub fn ver(k: Chave, w: u32, h: u32, wake: u32) void {
    if (wake != 0) wake_type.store(wake, .monotonic);
    lock();
    defer unlock();
    const v = vagaDe(k) orelse return;
    const agora = nowMs();
    v.visto.store(agora, .monotonic);
    const antes = v.caixa.load(.monotonic);
    const aw: u32 = @intCast(antes >> 32);
    const ah: u32 = @intCast(antes & 0xFFFF_FFFF);
    // Pedida há pouco num tamanho maior (o mesmo vídeo noutra janela): fica a maior. A
    // maior se renova a cada desenho; uma caixa menor só vale depois que a maior parou.
    if (@as(u64, aw) * ah > @as(u64, w) * h and agora - v.caixa_ms < 300) return;
    v.caixa_ms = agora;
    v.caixa.store(@as(u64, w) << 32 | h, .monotonic);
}

pub const Info = struct { status: Status = .esperando, src_w: u32 = 0, src_h: u32 = 0, imagens: u32 = 0, hw: bool = false };

pub fn info(k: Chave) Info {
    lock();
    defer unlock();
    const v = achar(k) orelse return .{};
    return .{ .status = v.status, .src_w = v.src_w, .src_h = v.src_h, .imagens = v.imagens, .hw = v.hw };
}

/// Chama `f(ctx, imagem)` com a imagem de `k`, se ela mudou desde `gen` (sob o lock: `f`
/// só copia). Devolve a geração de agora.
pub fn comImagem(k: Chave, gen: u32, ctx: anytype, comptime f: fn (@TypeOf(ctx), video_cor.Imagem) void) u32 {
    lock();
    defer unlock();
    const v = achar(k) orelse return gen;
    if (v.gen == gen or v.px.len == 0 or v.w == 0) return v.gen;
    f(ctx, .{ .px = v.px, .w = v.w, .h = v.h, .formato = v.formato, .cor = v.cor });
    return v.gen;
}

/// Quantas imagens já saíram de todos os vídeos (o print da demonstração espera a primeira).
pub fn totalImagens() u32 {
    lock();
    defer unlock();
    var n: u32 = 0;
    for (&vagas) |*v| if (v.usada) {
        n +|= v.imagens;
    };
    return n;
}

// --- A rede --------------------------------------------------------------------

/// Vale receber o vídeo de `k`? (Está na tela, e a câmera dos outros está ligada.)
pub fn quer(k: Chave) bool {
    if (k.origem == .camera and !cfg.cameras.load(.monotonic)) return false;
    lock();
    defer unlock();
    const v = achar(k) orelse return false;
    return nowMs() - v.visto.load(.monotonic) <= visto_ms;
}

/// Algum vídeo desta origem está na tela? (O op 15 da conexão.)
pub fn querAlgum(o: Origem) bool {
    if (o == .camera and !cfg.cameras.load(.monotonic)) return false;
    lock();
    defer unlock();
    const agora = nowMs();
    for (&vagas) |*v| if (v.usada and v.chave.origem == o and agora - v.visto.load(.monotonic) <= visto_ms) return true;
    return false;
}

/// O decodificador de `k` pediu um quadro-chave desde a última vez?
pub fn pedeChave(k: Chave) bool {
    lock();
    defer unlock();
    const v = achar(k) orelse return false;
    return v.quer_chave.swap(false, .monotonic);
}

/// Um quadro inteiro de `k` para decodificar (copiado). false: a fila encheu ou não há
/// vaga; quem chama pede um quadro-chave e espera por ele.
pub fn entregar(k: Chave, codec: rtp.Codec, dados: []const u8, chave: bool) bool {
    const copia = alloc.dupe(u8, dados) catch return false;
    lock();
    defer unlock();
    const v = vagaDe(k) orelse {
        alloc.free(copia);
        return false;
    };
    if (v.n == max_fila) {
        // Atrasado demais: joga tudo fora e recomeça do próximo quadro-chave.
        for (v.fila[0..v.n]) |q| alloc.free(q.dados);
        v.n = 0;
        alloc.free(copia);
        return false;
    }
    v.fila[v.n] = .{ .dados = copia, .codec = codec, .chave = chave };
    v.n += 1;
    v.ultimo_quadro = nowMs();
    if (v.thread == null) {
        v.parar = false;
        v.thread = c.SDL_CreateThread(threadMain, "video", v);
        if (v.thread == null) {
            v.status = .falhou;
            return false;
        }
    }
    c.SDL_BroadcastCondition(cond);
    return true;
}

/// A caixa (em pixels) em que a tela desenha `k` agora, se desenha (a prévia da nossa
/// câmera só converte quando alguém olha, e no tamanho em que olha).
pub fn caixaVisivel(k: Chave) ?[2]u32 {
    lock();
    defer unlock();
    const v = achar(k) orelse return null;
    if (nowMs() - v.visto.load(.monotonic) > visto_ms) return null;
    const cx = v.caixa.load(.monotonic);
    return .{ @intCast(cx >> 32), @intCast(cx & 0xFFFF_FFFF) };
}

/// Uma imagem RGBA pronta para `k`, sem decodificar (a prévia da nossa câmera, da thread
/// dela). `src_w`×`src_h`: o tamanho do vídeo que sai.
pub fn publicar(k: Chave, px: []const u8, w: u32, h: u32, src_w: u32, src_h: u32) void {
    if (w == 0 or h == 0 or px.len < @as(usize, w) * h * 4) return;
    lock();
    const v = vagaDe(k) orelse {
        unlock();
        return;
    };
    const need = ffv.rgbaSize(w, h);
    if (v.px.len != need) {
        if (v.px.len > 0) alloc.free(v.px);
        v.px = alloc.alloc(u8, need) catch &.{};
    }
    if (v.px.len == need) {
        @memcpy(v.px[0 .. @as(usize, w) * h * 4], px[0 .. @as(usize, w) * h * 4]);
        v.formato = .rgba;
        v.w = w;
        v.h = h;
        v.src_w = src_w;
        v.src_h = src_h;
        v.gen +%= 1;
        v.status = .tocando;
        v.imagens +|= 1;
        v.ultimo_quadro = nowMs();
    }
    unlock();
    _ = mudou.fetchAdd(1, .release);
    const wt = wake_type.load(.monotonic);
    if (wt != 0) @import("../platform/window.zig").Window.wake(wt, .media);
}

/// O vídeo de `k` acabou (a câmera desligou, a pessoa saiu, a conexão fechou).
pub fn soltar(k: Chave) void {
    lock();
    const v = achar(k) orelse {
        unlock();
        return;
    };
    pararVaga(v);
}

/// Todo vídeo de uma origem (saímos da call, paramos de assistir).
pub fn soltarOrigem(o: Origem) void {
    for (&vagas) |*v| {
        lock();
        if (v.usada and v.chave.origem == o) pararVaga(v) else unlock();
    }
}

/// Chamado com o lock; sai sem ele. Espera a thread acabar e solta tudo da vaga.
fn pararVaga(v: *Vaga) void {
    v.parar = true;
    v.usada = false;
    const th = v.thread;
    c.SDL_BroadcastCondition(cond);
    unlock();
    if (th) |t| c.SDL_WaitThread(t, null);
    lock();
    v.thread = null;
    limpa(v);
    unlock();
}

fn limpa(v: *Vaga) void {
    for (v.fila[0..v.n]) |q| alloc.free(q.dados);
    v.n = 0;
    if (v.px.len > 0) alloc.free(v.px);
    v.* = .{};
}

/// Esquece as vagas velhas (sem desenho nem quadro há muito tempo) e recolhe as threads
/// que saíram sozinhas. A interface chama de vez em quando.
pub fn arrumar() void {
    const agora = nowMs();
    for (&vagas) |*v| {
        lock();
        if (v.usada and v.thread == null and agora - v.visto.load(.monotonic) > esquece_ms and agora - v.ultimo_quadro > esquece_ms) {
            limpa(v);
        }
        unlock();
    }
}

pub fn shutdown() void {
    soltarOrigem(.camera);
    soltarOrigem(.tela);
    soltarOrigem(.nossa_tela);
}

// --- A thread de cada vídeo ----------------------------------------------------

fn threadMain(data: ?*anyopaque) callconv(.c) c_int {
    const v: *Vaga = @ptrCast(@alignCast(data.?));
    var t: Decodificando = .{ .v = v };
    t.run();
    t.deinit();
    return 0;
}

const Decodificando = struct {
    v: *Vaga,
    dec: ?ffv.Decoder = null,
    /// O FFmpeg carregado enquanto o decodificador existe.
    uso: ffmpeg.Uso = .{},
    codec: rtp.Codec = .h264,
    /// Com que escolha de hardware o decodificador abriu (mudou nas Configurações, o vídeo
    /// passou de 720p, ou a caixa cresceu no driver da NVIDIA: abre de novo no próximo
    /// quadro-chave; ver `ffv.usaPlaca`).
    hw_aberto: bool = false,
    /// Largura × altura da última imagem (0: nenhuma ainda).
    src_px: u64 = 0,
    /// Depois de um erro: só a partir do próximo quadro-chave.
    espera_chave: bool = true,
    back: []u8 = &.{},

    fn deinit(t: *Decodificando) void {
        if (t.dec) |*d| d.close();
        t.dec = null;
        // Só depois de fechar: sem uso, o FFmpeg pode sair da memória.
        t.uso.solta();
        if (t.back.len > 0) alloc.free(t.back);
    }

    fn run(t: *Decodificando) void {
        const v = t.v;
        // Decodificar não pode atrapalhar o áudio da call.
        _ = c.SDL_SetCurrentThreadPriority(c.SDL_THREAD_PRIORITY_LOW);
        while (true) {
            lock();
            while (v.n == 0 and !v.parar) {
                const ocioso = nowMs() - v.ultimo_quadro > ocioso_ms;
                if (ocioso and nowMs() - v.visto.load(.monotonic) > visto_ms) {
                    // Sem nada para fazer: sai e devolve a memória (o `deinit` solta o uso do
                    // FFmpeg). A próxima entrega cria outra.
                    if (t.dec) |*d| d.close();
                    t.dec = null;
                    // A thread se solta sozinha (ninguém vai esperar por ela).
                    if (v.thread) |th| c.SDL_DetachThread(th);
                    v.thread = null;
                    unlock();
                    return;
                }
                _ = c.SDL_WaitConditionTimeout(cond, mutex, 1000);
            }
            if (v.parar) {
                unlock();
                return;
            }
            const q = v.fila[0];
            std.mem.copyForwards(Codificado, v.fila[0 .. v.n - 1], v.fila[1..v.n]);
            v.n -= 1;
            const mais = v.n > 0;
            unlock();
            defer alloc.free(q.dados);
            t.um(q, mais);
        }
    }

    fn falha(t: *Decodificando, s: Status) void {
        lock();
        t.v.status = s;
        unlock();
    }

    fn um(t: *Decodificando, q: Codificado, mais: bool) void {
        const v = t.v;
        const cx0 = v.caixa.load(.monotonic);
        const hw = ffv.usaPlaca(.{
            .ligada = cfg.hw.load(.monotonic),
            .codec = q.codec,
            .src_px = t.src_px,
            .caixa_w = @intCast(cx0 >> 32),
            .caixa_h = @intCast(cx0 & 0xFFFF_FFFF),
            .nvidia = ffmpeg.vaNvidia(),
            .na_placa = t.dec != null and t.hw_aberto and t.codec == q.codec,
        });
        // A placa de vídeo entrando ou saindo: só num quadro-chave (pede um).
        if (t.dec != null and t.codec == q.codec and t.hw_aberto != hw and !q.chave) v.quer_chave.store(true, .monotonic);
        if (t.dec == null or t.codec != q.codec or (t.hw_aberto != hw and q.chave)) {
            if (t.dec) |*d| d.close();
            t.dec = null;
            const api = ffmpeg.videoApi(&t.uso) orelse return t.falha(.sem_ffmpeg);
            t.dec = ffv.Decoder.open(api, alloc, q.codec, .{ .hw = hw }) catch |err| {
                return t.falha(if (err == error.SemDecodificador) .sem_ffmpeg else .falhou);
            };
            t.codec = q.codec;
            t.hw_aberto = hw;
            t.espera_chave = true;
            // Qual driver respondeu pela placa (uma vez, no registro de depuração).
            if (t.dec.?.hw) |dev| ffmpeg.vaConfere(dev);
        }
        const d = &t.dec.?;
        if (t.espera_chave and !q.chave) {
            v.quer_chave.store(true, .monotonic);
            return;
        }
        t.espera_chave = false;
        const nova = d.decode(q.dados) catch {
            d.flush();
            t.espera_chave = true;
            v.quer_chave.store(true, .monotonic);
            return;
        };
        if (!nova) return;
        const src = d.size();
        t.src_px = @as(u64, src[0]) * src[1];
        // Fora da tela, ou já atrasado (vem outro na fila): decodifica e não converte.
        const agora = nowMs();
        const visivel = agora - v.visto.load(.monotonic) <= visto_ms;
        if (!visivel or mais) {
            lock();
            v.src_w = src[0];
            v.src_h = src[1];
            unlock();
            return;
        }
        const cx = v.caixa.load(.monotonic);
        var out = ffv.caber(src[0], src[1], @intCast(cx >> 32), @intCast(cx & 0xFFFF_FFFF));
        if (out[0] == 0) return;
        // Os planos como vieram, se a placa aceita: uma cópia, sem converter nem reduzir.
        const planos = if (video_cor.na_placa.load(.monotonic) and video_cor.direto(src[0], src[1], out[0], out[1])) d.planos() else null;
        if (planos != null) out = video_cor.par(src[0], src[1]);
        const formato: video_cor.Formato = if (planos) |p| p.formato else .rgba;
        const need = video_cor.bytes(formato, out[0], out[1]);
        if (t.back.len != need) {
            if (t.back.len > 0) alloc.free(t.back);
            t.back = alloc.alloc(u8, need) catch {
                t.back = &.{};
                return;
            };
        }
        if (planos) |p| {
            if (!video_cor.copia(t.back, p)) return;
        } else if (!d.toRgba(t.back, out[0], out[1])) return;
        lock();
        // Troca: a imagem nova vai para a vaga, a velha volta para ser reescrita.
        const velha = v.px;
        v.px = t.back;
        t.back = if (velha.len == need) velha else blk: {
            if (velha.len > 0) alloc.free(velha);
            break :blk &.{};
        };
        v.formato = formato;
        v.cor = if (planos) |p| p.cor else .{};
        v.w = out[0];
        v.h = out[1];
        v.src_w = src[0];
        v.src_h = src[1];
        v.gen +%= 1;
        v.status = .tocando;
        v.hw = d.noHardware();
        v.imagens +|= 1;
        unlock();
        _ = mudou.fetchAdd(1, .release);
        const wt = wake_type.load(.monotonic);
        if (wt != 0) @import("../platform/window.zig").Window.wake(wt, .media);
    }
};
