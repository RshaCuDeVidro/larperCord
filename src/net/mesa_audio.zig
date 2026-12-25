//! A mesa de som entre as threads (core/mesa_som.zig tem a lista e o mixer).
//!
//!   interface (ui/mesa_som.zig, `larpercord ctl`) ── pedido ──▶ thread que decodifica
//!   (net/voz_audio.zig `decoderMain`): lê o arquivo e decodifica só o trecho que toca ──
//!   PCM ──▶ numa call, a thread de voz (net/voice.zig) mistura no microfone a cada quadro;
//!   fora dela, a thread dos sons (net/voz_audio.zig) toca só para você.
//!
//! Nem a thread de voz nem a que toca para você leem arquivo ou decodificam: só somam PCM
//! pronto (decodificar um MP3 longo na thread que alimenta a saída fazia o som estalar).
//! Sem som tocando, nada roda: nenhuma thread sobe e o quadro da call só lê um número.
//!
//! Tudo vai pelo lugar fixo de cada som (core/mesa_som.zig `Sound.id`): o que toca, o
//! andamento, a duração descoberta e o "parar este som". Reordenar a lista não mexe no que
//! toca, e tirar um som só para ele.
const std = @import("std");
const c = @import("c");
const mesa = @import("../core/mesa_som.zig");
const efeitos = @import("../core/mesa_efeitos.zig");
const fsutil = @import("../platform/fsutil.zig");

const alloc = std.heap.c_allocator;
const Atomic = std.atomic.Value;

pub const max_reqs = 8;

/// Tocar o arquivo `path` (ou `bytes` já na memória, para tocar direto de Buscar sons na
/// call) com o ganho, o lugar fixo, se toca por cima, se segue a velocidade da mesa, loop e
/// recorte.
pub const Req = struct {
    path_buf: [600]u8 = undefined,
    path_len: usize = 0,
    /// Bytes já em memória (c_allocator; quem decodifica solta). Quando != null, ignora `path`.
    bytes: ?[]u8 = null,
    gain: f32 = 1,
    loop: bool = false,
    /// Segue a velocidade/pitch da mesa (`velocidade`), também enquanto toca.
    fx: bool = true,
    local_only: bool = false,
    /// Só na call (o "tocar direto na call" de Buscar sons): chegando fora dela, não toca.
    call_only: bool = false,
    trim_start_ms: u32 = 0,
    trim_end_ms: u32 = 0,
    slot: u8 = 0,
    /// A vez do lugar quando o som foi pedido (`vezDoLugar`): a duração descoberta só fica
    /// se o lugar não passou para outro som enquanto isso.
    gen: u32 = 0,
    overlap: bool = false,
    fila: bool = false,
    recomeca: bool = false,
    /// O que quem decodifica faz com o som antes de entregar (core/mesa_efeitos.zig).
    aj: efeitos.Ajustes = .{},

    pub fn path(r: *const Req) [:0]const u8 {
        return r.path_buf[0..r.path_len :0];
    }

    pub fn setPath(r: *Req, p: []const u8) bool {
        if (p.len >= r.path_buf.len) return false;
        @memcpy(r.path_buf[0..p.len], p);
        r.path_buf[p.len] = 0;
        r.path_len = p.len;
        return true;
    }
};

/// Um som decodificado esperando quem toca (a thread de voz, ou a dos sons fora da call).
pub const Clip = struct {
    pcm: []i16,
    gain: f32,
    loop: bool = false,
    fx: bool = true,
    slot: u8,
    overlap: bool,
    fila: bool = false,
    recomeca: bool = false,
    at_ms: i64,

    pub fn opcoes(cl: *const Clip) mesa.Opcoes {
        return .{ .gain = cl.gain, .slot = cl.slot, .overlap = cl.overlap, .loop = cl.loop, .fx = cl.fx, .fila = cl.fila, .recomeca = cl.recomeca };
    }
};

/// Máscara atômica de 128 bits (dois `Atomic(u64)`), sem depender de atômico de 128 bits.
pub const AtomicMask = struct {
    lo: Atomic(u64) = .init(0),
    hi: Atomic(u64) = .init(0),

    pub fn load(a: *const AtomicMask, comptime order: std.builtin.AtomicOrder) mesa.Mask {
        return .{ .lo = a.lo.load(order), .hi = a.hi.load(order) };
    }

    pub fn store(a: *AtomicMask, m: mesa.Mask, comptime order: std.builtin.AtomicOrder) void {
        a.lo.store(m.lo, order);
        a.hi.store(m.hi, order);
    }

    pub fn setBit(a: *AtomicMask, slot: usize) void {
        if (slot < 64) _ = a.lo.fetchOr(@as(u64, 1) << @intCast(slot), .acq_rel) else if (slot < 128) _ = a.hi.fetchOr(@as(u64, 1) << @intCast(slot - 64), .acq_rel);
    }

    pub fn clearBit(a: *AtomicMask, slot: usize) void {
        if (slot < 64) _ = a.lo.fetchAnd(~(@as(u64, 1) << @intCast(slot)), .acq_rel) else if (slot < 128) _ = a.hi.fetchAnd(~(@as(u64, 1) << @intCast(slot - 64)), .acq_rel);
    }
};

var lock: c.SDL_SpinLock = 0;
var reqs: [max_reqs]Req = undefined;
var n_reqs: usize = 0;
/// Para a thread de voz (na call) e para a thread dos sons (só para você).
var clips: [max_reqs]Clip = undefined;
var n_clips: usize = 0;
var locais: [max_reqs]Clip = undefined;
var n_locais: usize = 0;
/// Pedidos que a thread que decodifica pegou e ainda não entregou: a thread dos sons fica
/// de pé esperando por eles.
var decodificando: usize = 0;

/// Sobe a cada "Parar tudo": quem mistura confere e para, e o que estava sendo decodificado
/// antes dele não toca depois.
pub var stop_gen: Atomic(u32) = .init(0);
/// O que está tocando agora, um bit por lugar: na call e fora dela.
pub var call_playing: AtomicMask = .{};
pub var local_playing: AtomicMask = .{};
/// O que está tocando em loop (o cartão, o botão da faixa de voz e o atalho do som).
pub var call_looping: AtomicMask = .{};
pub var local_looping: AtomicMask = .{};
/// O que espera a vez na fila.
pub var call_fila: AtomicMask = .{};
pub var local_fila: AtomicMask = .{};
/// Quanto do microfone fica enquanto um som toca na call (1 = todo).
pub var mic_com_som: Atomic(f32) = .init(1);
/// "Tocar também para mim" (Configurações → Voz), aplicado pela interface a cada quadro.
pub var monitor: Atomic(bool) = .init(true);
/// O último som que não abriu: o lugar + 1 (0 = nenhum) e o motivo, para o aviso.
pub var failed: Atomic(u32) = .init(0);
/// Quantos sons já foram para a call e para a saída local (o QA e as medidas).
pub var played_call: Atomic(u32) = .init(0);
pub var played_local: Atomic(u32) = .init(0);
/// O volume geral (core/mesa_som.zig `Ganhos`): o que vai para o microfone e o que você
/// ouve (o "ouvir também", o som fora da call e a prévia). A interface põe a cada quadro.
pub var ganho_mic: Atomic(f32) = .init(1);
pub var ganho_ouvir: Atomic(f32) = .init(1);
/// A velocidade/pitch da mesa (0,5 a 2), que a interface põe a cada quadro: quem mistura
/// lê a cada bloco (`mesa.Mixer.rate`), então mexer nela muda também o que já toca.
pub var velocidade: Atomic(f32) = .init(1);
/// Quanto de cada som já tocou, em milésimos, pelo lugar dele (a prévia em `previa_slot`):
/// quem mistura escreve enquanto o som toca; a interface só lê com o bit em `playingMask`.
pub var progresso: [mesa.max_slots]Atomic(u16) = @splat(.init(0));
/// A duração (ms) que quem decodifica acabou de descobrir, pelo lugar, com a vez do lugar
/// nos 32 bits de cima (`tomarDuracao`; 0 = nada novo).
var duracao: [mesa.max_sounds]Atomic(u64) = @splat(.init(0));
/// Sobe quando o som de um lugar sai da lista (`esquecerLugar`).
var lugar_gen: [mesa.max_sounds]Atomic(u32) = @splat(.init(0));
/// Os sons que a pessoa mandou parar, um bit por lugar (o botão de tocar vira parar):
/// quem mistura para o que toca nesses lugares a cada passo, e o que estava sendo
/// decodificado para eles não toca. O bit sai quando o som é pedido de novo
/// (`liberarLugar`, antes do pedido), então o novo toca.
pub var parar_lugares: AtomicMask = .{};

pub fn pararLugar(slot: usize) void {
    parar_lugares.setBit(slot);
}

pub fn liberarLugar(slot: usize) void {
    parar_lugares.clearBit(slot);
}

/// O som do lugar `slot` saiu da lista: o que toca nele para, e o que ainda estava sendo
/// decodificado para ele não deixa a duração para o próximo som que ganhar o lugar.
pub fn esquecerLugar(slot: usize) void {
    if (slot >= mesa.max_sounds) return;
    _ = lugar_gen[slot].fetchAdd(1, .acq_rel);
    duracao[slot].store(0, .release);
    pararLugar(slot);
}

pub fn vezDoLugar(slot: usize) u32 {
    return if (slot < mesa.max_sounds) lugar_gen[slot].load(.acquire) else 0;
}

/// Quem decodifica guarda a duração do arquivo inteiro, com a vez do pedido.
pub fn notarDuracao(slot: u8, gen: u32, ms: u32) void {
    if (slot >= mesa.max_sounds) return;
    duracao[slot].store(@as(u64, gen) << 32 | @max(ms, 1), .release);
}

/// A duração nova do lugar `slot` (a interface guarda no som). null: nada novo, ou era de
/// um som que já saiu dali.
pub fn tomarDuracao(slot: usize) ?u32 {
    if (slot >= mesa.max_sounds) return null;
    const v = duracao[slot].swap(0, .acq_rel);
    if (v == 0) return null;
    if (@as(u32, @truncate(v >> 32)) != lugar_gen[slot].load(.acquire)) return null;
    return @truncate(v);
}

/// O motivo em `failed` e `previa_falhou` quando não há saída de som para tocar.
pub const falha_saida: u8 = 8;
/// O motivo em `failed` quando o "tocar direto na call" de Buscar sons chegou depois de a
/// pessoa sair da call (ele não toca só para ela).
pub const falha_fora_call: u8 = 9;

pub fn ganhos() mesa.Ganhos {
    return .{ .mic = ganho_mic.load(.monotonic), .ouvir = ganho_ouvir.load(.monotonic) };
}

/// Quem mistura publica o andamento de cada som que está tocando.
pub fn publicarProgresso(m: *const mesa.Mixer) void {
    var lo = m.playingMask().lo;
    while (lo != 0) : (lo &= lo - 1) {
        const slot: u8 = @intCast(@ctz(lo));
        const k = m.progresso(slot) orelse continue;
        progresso[slot].store(@intFromFloat(std.math.clamp(k, 0, 1) * 1000), .monotonic);
    }
    var hi = m.playingMask().hi;
    while (hi != 0) : (hi &= hi - 1) {
        const slot: u8 = @intCast(64 + @ctz(hi));
        const k = m.progresso(slot) orelse continue;
        progresso[slot].store(@intFromFloat(std.math.clamp(k, 0, 1) * 1000), .monotonic);
    }
}

/// Quanto do som no lugar `slot` já tocou (0 a 1), se está tocando.
pub fn progressoDe(slot: usize) ?f32 {
    if (slot >= progresso.len or !playingMask().has(slot)) return null;
    return @as(f32, @floatFromInt(progresso[slot].load(.monotonic))) / 1000;
}

/// Um som pedido e ainda não pego por quem decodifica.
pub fn pending() bool {
    return @atomicLoad(usize, &n_reqs, .acquire) > 0;
}

/// Quem decodifica está com pedidos na mão.
pub fn ocupado() bool {
    return @atomicLoad(usize, &decodificando, .acquire) > 0;
}

/// A interface pede (quem chama acorda as threads: `voz_audio.wakeBoard`). false: fila cheia.
pub fn request(r: Req) bool {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    if (n_reqs == max_reqs) return false;
    reqs[n_reqs] = r;
    @atomicStore(usize, &n_reqs, n_reqs + 1, .release);
    return true;
}

/// Parar tudo: o que tocava, o que ia tocar e o que está sendo decodificado (que não
/// toca quando ficar pronto: `entregar` confere o número).
pub fn stopAll() void {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    for (reqs[0..n_reqs]) |r| if (r.bytes) |b| alloc.free(b);
    @atomicStore(usize, &n_reqs, 0, .release);
    for (clips[0..n_clips]) |cl| alloc.free(cl.pcm);
    @atomicStore(usize, &n_clips, 0, .release);
    for (locais[0..n_locais]) |cl| alloc.free(cl.pcm);
    @atomicStore(usize, &n_locais, 0, .release);
    _ = stop_gen.fetchAdd(1, .acq_rel);
}

/// Os pedidos que quem decodifica pegou, e o "Parar tudo" de quando os pegou.
pub const Pegos = struct { n: usize, gen: u32 };

pub fn takeRequests(out: *[max_reqs]Req) Pegos {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    const n = n_reqs;
    @memcpy(out[0..n], reqs[0..n]);
    @atomicStore(usize, &n_reqs, 0, .release);
    @atomicStore(usize, &decodificando, decodificando + n, .release);
    return .{ .n = n, .gen = stop_gen.load(.acquire) };
}

pub const Destino = enum { call, local };

/// Quem decodifica entrega um som pronto: para a thread de voz ou para tocar só para você.
/// Se alguém parou tudo desde que ele foi pego (`gen`), ou parou o lugar dele, ele não toca
/// (e o PCM é solto aqui). false: não entrou.
pub fn entregar(cl: Clip, para: Destino, gen: u32) bool {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    @atomicStore(usize, &decodificando, decodificando -| 1, .release);
    const fila: *[max_reqs]Clip = if (para == .call) &clips else &locais;
    const n: *usize = if (para == .call) &n_clips else &n_locais;
    if (stop_gen.load(.acquire) != gen or parar_lugares.load(.acquire).has(cl.slot) or n.* == max_reqs) {
        alloc.free(cl.pcm);
        return false;
    }
    fila[n.*] = cl;
    @atomicStore(usize, n, n.* + 1, .release);
    return true;
}

/// Um pedido que não virou som (não abriu, chegou fora da call): só conta que acabou.
pub fn descartar() void {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    @atomicStore(usize, &decodificando, decodificando -| 1, .release);
}

/// A thread de voz pega o que chegou (uma leitura atômica quando não há nada).
pub fn takeCall(out: *[max_reqs]Clip) usize {
    if (@atomicLoad(usize, &n_clips, .acquire) == 0) return 0;
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    const n = n_clips;
    @memcpy(out[0..n], clips[0..n]);
    @atomicStore(usize, &n_clips, 0, .release);
    return n;
}

/// Fora da call: o que ficou esperando uma thread de voz que acabou sai.
pub fn dropCall() void {
    if (@atomicLoad(usize, &n_clips, .acquire) == 0) return;
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    for (clips[0..n_clips]) |cl| alloc.free(cl.pcm);
    @atomicStore(usize, &n_clips, 0, .release);
}

/// Há som pronto esperando a thread dos sons.
pub fn temLocais() bool {
    return @atomicLoad(usize, &n_locais, .acquire) > 0;
}

/// A thread dos sons pega o que chegou para tocar só para você.
pub fn takeLocal(out: *[max_reqs]Clip) usize {
    if (!temLocais()) return 0;
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    const n = n_locais;
    @memcpy(out[0..n], locais[0..n]);
    @atomicStore(usize, &n_locais, 0, .release);
    return n;
}

/// Tocando agora, na call ou só para você.
pub fn playingMask() mesa.Mask {
    return call_playing.load(.monotonic).orWith(local_playing.load(.monotonic));
}

/// Em loop agora, na call ou só para você.
pub fn loopingMask() mesa.Mask {
    return call_looping.load(.monotonic).orWith(local_looping.load(.monotonic));
}

pub fn filaMask() mesa.Mask {
    return call_fila.load(.monotonic).orWith(local_fila.load(.monotonic));
}

// --- A forma de onda do editor ------------------------------------------------------------

pub const onda_n = 480;

/// O contorno do arquivo inteiro de um som. `nome`: o arquivo na pasta da mesa.
pub const Onda = struct {
    nome_buf: [mesa.file_max]u8 = undefined,
    nome_len: u8 = 0,
    picos: [onda_n]u8 = @splat(0),
    ms: u32 = 0,
    falhou: bool = false,

    pub fn nome(o: *const Onda) []const u8 {
        return o.nome_buf[0..o.nome_len];
    }
};

/// Pedida (só o nome vale) e pronta: uma de cada, a nova no lugar da velha.
var onda_pedida: ?Onda = null;
var onda_pronta: ?Onda = null;

/// A interface pede a do arquivo `nome` (quem chama acorda quem decodifica).
pub fn pedirOnda(nome: []const u8) void {
    if (nome.len > mesa.file_max) return;
    var o: Onda = .{ .nome_len = @intCast(nome.len) };
    @memcpy(o.nome_buf[0..nome.len], nome);
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    onda_pedida = o;
}

pub fn takeOnda() ?Onda {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    defer onda_pedida = null;
    return onda_pedida;
}

pub fn entregarOnda(o: Onda) void {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    onda_pronta = o;
}

pub fn colherOnda() ?Onda {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    defer onda_pronta = null;
    return onda_pronta;
}

// --- A prévia de Buscar sons ------------------------------------------------------------

/// O lugar da prévia no mixer de fora da call (longe dos `mesa.max_sounds` da lista). Ela
/// toca sempre só para você, também numa call: nunca vai para a thread de voz.
pub const previa_slot: u8 = mesa.slot_previa;
/// O lugar de um som tocado direto de "Buscar sons" para a call sem salvar na lista.
pub const busca_call_slot: u8 = 126;
/// O arquivo inteiro esperando quem decodifica (uma prévia por vez: a nova solta a velha).
var previa_bytes: ?[]u8 = null;
/// A prévia já decodificada esperando a thread dos sons, e a vez dela.
var previa_pcm: ?[]i16 = null;
var previa_pcm_gen: u32 = 0;
/// Pedida e ainda não começou a tocar (sendo baixada pela thread que decodifica, ou pronta).
var previa_tem: Atomic(bool) = .init(false);
/// 0: nada; 1: esperando; 2: tocando.
pub var previa_estado: Atomic(u8) = .init(0);
/// Por que a última prévia não tocou (`errorCode` ou `falha_saida`; 0 = tocou ou nada pedido).
pub var previa_falhou: Atomic(u8) = .init(0);
/// Sobe a cada prévia nova e a cada "parar a prévia": quem decodificava uma descarta. Sobe
/// sob a mesma trava que guarda os bytes, e quem decodifica leva o número junto com eles
/// (`takePrevia`): a prévia que começa a ser decodificada não é jogada fora por engano.
pub var previa_parar: Atomic(u32) = .init(0);

/// A prévia que quem decodifica pegou e o número da vez dela.
pub const PreviaPedida = struct { bytes: []u8, gen: u32 };
/// A prévia decodificada que a thread dos sons pegou e o número da vez dela.
pub const PreviaPronta = struct { pcm: []i16, gen: u32 };

/// Toca `bytes` (o arquivo inteiro, do c_allocator; quem decodifica solta) só para você,
/// no lugar da prévia que estava tocando. Quem chama acorda as threads.
pub fn previa(bytes: []u8) void {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    if (previa_bytes) |old| alloc.free(old);
    if (previa_pcm) |old| alloc.free(old);
    previa_bytes = bytes;
    previa_pcm = null;
    _ = previa_parar.fetchAdd(1, .acq_rel);
    previa_tem.store(true, .release);
    previa_falhou.store(0, .release);
    previa_estado.store(1, .release);
}

/// O mesmo com o som já decodificado (o estúdio): `pcm` é do c_allocator, e quem toca solta.
pub fn previaPcm(pcm: []i16) void {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    if (previa_bytes) |old| alloc.free(old);
    if (previa_pcm) |old| alloc.free(old);
    previa_bytes = null;
    previa_pcm = pcm;
    previa_pcm_gen = previa_parar.fetchAdd(1, .acq_rel) +% 1;
    previa_tem.store(true, .release);
    previa_falhou.store(0, .release);
    previa_estado.store(1, .release);
}

/// Para a prévia (a que toca e a que ia tocar); os sons da lista continuam.
pub fn pararPrevia() void {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    if (previa_bytes) |old| alloc.free(old);
    if (previa_pcm) |old| alloc.free(old);
    previa_bytes = null;
    previa_pcm = null;
    _ = previa_parar.fetchAdd(1, .acq_rel);
    previa_tem.store(false, .release);
    previa_estado.store(0, .release);
}

pub fn previaPendente() bool {
    return previa_tem.load(.acquire);
}

/// Há trabalho para quem decodifica: um pedido ou uma prévia ainda não pegos.
pub fn paraDecodificar() bool {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    return n_reqs > 0 or previa_bytes != null or onda_pedida != null;
}

/// Quem decodifica pega a prévia pedida (e fica dona dos bytes), com o número da vez dela.
pub fn takePrevia() ?PreviaPedida {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    const b = previa_bytes orelse return null;
    previa_bytes = null;
    return .{ .bytes = b, .gen = previa_parar.load(.acquire) };
}

/// Quem decodifica entrega a prévia pronta. Trocaram ou pararam enquanto isso: sai.
pub fn previaPronta(pcm: []i16, gen: u32) void {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    if (previa_parar.load(.acquire) != gen) return alloc.free(pcm);
    if (previa_pcm) |old| alloc.free(old);
    previa_pcm = pcm;
    previa_pcm_gen = gen;
}

/// A prévia da vez `gen` não decodificou (`code` como em `errorCode`).
pub fn previaFalhou(gen: u32, code: u8) void {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    if (previa_parar.load(.acquire) != gen) return;
    previa_falhou.store(code, .release);
    previa_tem.store(false, .release);
}

/// A thread dos sons pega a prévia pronta para tocar.
pub fn takePreviaPronta() ?PreviaPronta {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    const pcm = previa_pcm orelse return null;
    previa_pcm = null;
    if (previa_pcm_gen == previa_parar.load(.acquire)) previa_tem.store(false, .release);
    return .{ .pcm = pcm, .gen = previa_pcm_gen };
}

/// Sem saída de som: a prévia pedida não toca, e quem pediu fica sabendo por quê.
pub fn previaSemSaida() void {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    if (previa_bytes) |old| alloc.free(old);
    if (previa_pcm) |old| alloc.free(old);
    previa_bytes = null;
    previa_pcm = null;
    if (previa_tem.load(.acquire)) previa_falhou.store(falha_saida, .release);
    previa_tem.store(false, .release);
    previa_estado.store(0, .release);
}

// --- Os arquivos ------------------------------------------------------------------------

/// No QA e nos prints, as cópias ficam em qa-out/mesa (nunca na pasta de configurações).
pub var qa_dir = false;

/// Onde fica a cópia `name` (só o nome, como no settings.kdl): <config>/larpercord/mesa/.
pub fn soundPath(buf: []u8, name: []const u8) ?[:0]const u8 {
    if (!mesa.safeName(name)) return null;
    if (qa_dir) return std.fmt.bufPrintSentinel(buf, "qa-out/mesa/{s}", .{name}, 0) catch null;
    var nb: [160]u8 = undefined;
    const rel = std.fmt.bufPrint(&nb, "mesa/{s}", .{name}) catch return null;
    return fsutil.configPath(buf, rel);
}

pub const LoadError = mesa.Error || error{Read};

/// O arquivo inteiro, se é um arquivo comum de até `mesa.max_bytes` (quem chama solta
/// com SDL_free).
pub fn readFile(path: [:0]const u8) LoadError![]const u8 {
    var info: c.SDL_PathInfo = undefined;
    if (!c.SDL_GetPathInfo(path.ptr, &info) or info.type != c.SDL_PATHTYPE_FILE) return error.Read;
    if (info.size > mesa.max_bytes) return error.TooBig;
    var size: usize = 0;
    const data = c.SDL_LoadFile(path.ptr, &size) orelse return error.Read;
    return @as([*]const u8, @ptrCast(data))[0..size];
}

/// O motivo, no número de `failed` (o lugar fica nos bits de cima; `falha_saida` é o 8).
pub fn errorCode(e: LoadError) u8 {
    return switch (e) {
        error.TooBig => 1,
        error.TooLong => 2,
        error.Unsupported => 3,
        error.Corrupt => 4,
        error.Empty => 5,
        error.Read => 6,
        error.OutOfMemory => 7,
    };
}

pub fn noteFailure(slot: u8, e: LoadError) void {
    noteCode(slot, errorCode(e));
}

pub fn noteCode(slot: u8, code: u8) void {
    failed.store((@as(u32, slot) + 1) << 8 | code, .release);
}
