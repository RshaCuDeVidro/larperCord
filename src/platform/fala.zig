//! O motor de texto em voz alta (TTS), carregado só quando algo vai ser lido: sem
//! dependência de build e nada empacotado, como o Tesseract (platform/tesseract.zig).
//!
//! Linux: o espeak-ng (`libespeak-ng.so.1`) com SDL_LoadObject, a fala sintetizada em
//! PCM e tocada pela saída de áudio do app (a mesma da call e dos sons, com o volume de
//! saída dela). Sem ele, o speech-dispatcher (`libspeechd.so.2`), que toca pela saída
//! dele. Windows: o SAPI (ISpVoice), em platform/fala_win.zig.
//!
//! Tudo numa thread só (a da fala), com uma fila curta: a interface põe o texto e segue.
//! `parar` corta o que está falando e esvazia a fila (ensurdecer, o botão das
//! Configurações).
const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const voz_audio = @import("../net/voz_audio.zig");
const win = if (builtin.os.tag == .windows) @import("fala_win.zig") else struct {};

pub const Motor = enum(u8) { nenhum, espeak, speechd, sapi };
pub const Estado = enum(u8) { parado, procurando, pronto, sem_motor };

pub const max_vozes = 160;

/// O que as Configurações mostram: o motor e as vozes dele.
pub const Info = struct {
    estado: Estado = .parado,
    motor: Motor = .nenhum,
    n_vozes: usize = 0,
    /// O nome de cada voz (o que se escolhe) e o idioma dela ("pt-br").
    nomes: [max_vozes][48]u8 = undefined,
    nome_lens: [max_vozes]u8 = @splat(0),
    langs: [max_vozes][12]u8 = undefined,
    lang_lens: [max_vozes]u8 = @splat(0),

    pub fn nome(i: *const Info, k: usize) []const u8 {
        return i.nomes[k][0..i.nome_lens[k]];
    }

    pub fn lang(i: *const Info, k: usize) []const u8 {
        return i.langs[k][0..i.lang_lens[k]];
    }
};

/// Como falar (copiado a cada pedido: a thread não lê as Configurações).
pub const Voz = struct {
    /// O nome escolhido nas Configurações (vazio = pelo idioma).
    nome: [48]u8 = undefined,
    nome_len: u8 = 0,
    /// O idioma da interface ("pt", "en", "ja", "ru"…), para a voz automática.
    lang: [12]u8 = undefined,
    lang_len: u8 = 0,
    /// 0 a 100 (50 = o normal do motor).
    velocidade: u8 = 50,
    /// 0 a 100.
    volume: u8 = 100,

    pub fn init(nome_s: []const u8, lang_s: []const u8, velocidade: u8, volume: u8) Voz {
        var v: Voz = .{ .velocidade = velocidade, .volume = volume };
        v.nome_len = @intCast(copy(&v.nome, nome_s));
        v.lang_len = @intCast(copy(&v.lang, lang_s));
        return v;
    }

    pub fn nomeS(v: *const Voz) []const u8 {
        return v.nome[0..v.nome_len];
    }

    pub fn langS(v: *const Voz) []const u8 {
        return v.lang[0..v.lang_len];
    }
};

fn copy(dst: []u8, src: []const u8) usize {
    var n = @min(dst.len, src.len);
    while (n > 0 and n < src.len and (src[n] & 0xC0) == 0x80) n -= 1;
    @memcpy(dst[0..n], src[0..n]);
    return n;
}

// --- A fila --------------------------------------------------------------------------------

const Pedido = struct { texto: []u8, voz: Voz };

var lock: c.SDL_SpinLock = 0;
var fila: [8]Pedido = undefined;
var n_fila: usize = 0;
var thread_on = false;
/// Acorda a thread quando chega um pedido (parada, ela dorme nele).
var sem: ?*c.SDL_Semaphore = null;
/// Sobe a cada `parar`: o que está falando corta, o que está na fila sai.
var stop_gen: std.atomic.Value(u32) = .init(0);
var falando: std.atomic.Value(bool) = .init(false);

var info_lock: std.atomic.Value(bool) = .init(false);
var shared: Info = .{};
var state: std.atomic.Value(Estado) = .init(.parado);

fn lockInfo() void {
    while (info_lock.swap(true, .acquire)) std.atomic.spinLoopHint();
}

pub fn info(out: *Info) void {
    lockInfo();
    defer info_lock.store(false, .release);
    out.* = shared;
}

pub fn estado() Estado {
    return state.load(.acquire);
}

/// Algo está sendo lido agora (ou esperando na fila).
pub fn ocupado() bool {
    return falando.load(.acquire) or n_fila > 0;
}

fn publish(i: *const Info) void {
    lockInfo();
    shared = i.*;
    info_lock.store(false, .release);
    state.store(i.estado, .release);
}

fn ensureThread() bool {
    if (thread_on) return true;
    if (state.load(.acquire) == .parado) state.store(.procurando, .release);
    sem = c.SDL_CreateSemaphore(0);
    const t = std.Thread.spawn(.{}, run, .{}) catch {
        var i: Info = .{ .estado = .sem_motor };
        publish(&i);
        return false;
    };
    t.detach();
    thread_on = true;
    return true;
}

/// Procura o motor (uma vez; não fala nada). As Configurações chamam para mostrar as vozes.
pub fn procurar() void {
    _ = ensureThread();
}

/// Lê `texto` com a voz `voz` (copia o texto). A fila guarda até 8: cheia, a mais velha sai.
pub fn falar(texto: []const u8, voz: Voz) void {
    if (texto.len == 0) return;
    if (!ensureThread()) return;
    if (state.load(.acquire) == .sem_motor) return;
    const own = std.heap.c_allocator.dupe(u8, texto) catch return;
    c.SDL_LockSpinlock(&lock);
    if (n_fila == fila.len) {
        std.heap.c_allocator.free(fila[0].texto);
        std.mem.copyForwards(Pedido, fila[0 .. fila.len - 1], fila[1..]);
        n_fila -= 1;
    }
    fila[n_fila] = .{ .texto = own, .voz = voz };
    n_fila += 1;
    c.SDL_UnlockSpinlock(&lock);
    if (sem) |x| c.SDL_SignalSemaphore(x);
}

/// Corta o que está falando e esvazia a fila.
pub fn parar() void {
    _ = stop_gen.fetchAdd(1, .acq_rel);
    c.SDL_LockSpinlock(&lock);
    for (fila[0..n_fila]) |p| std.heap.c_allocator.free(p.texto);
    n_fila = 0;
    c.SDL_UnlockSpinlock(&lock);
}

fn take() ?Pedido {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    if (n_fila == 0) return null;
    const p = fila[0];
    std.mem.copyForwards(Pedido, fila[0 .. n_fila - 1], fila[1..n_fila]);
    n_fila -= 1;
    return p;
}

fn run() void {
    var i: Info = .{ .estado = .procurando };
    probe(&i);
    publish(&i);
    if (i.estado != .pronto) return;
    while (true) {
        const p = take() orelse {
            // Parada: a saída fecha depois de uns segundos sem nada (o dispositivo solta).
            const x = sem orelse return;
            if (out_stream == null) {
                c.SDL_WaitSemaphore(x);
            } else if (!c.SDL_WaitSemaphoreTimeout(x, 4000)) closeOutput();
            continue;
        };
        defer std.heap.c_allocator.free(p.texto);
        falando.store(true, .release);
        defer falando.store(false, .release);
        speak(&i, p.texto, &p.voz);
    }
}

fn probe(i: *Info) void {
    if (c.SDL_getenv("LARPER_NO_TTS") != null) {
        i.estado = .sem_motor;
        return;
    }
    if (builtin.os.tag == .windows) {
        if (!win.open()) {
            i.estado = .sem_motor;
            return;
        }
        i.motor = .sapi;
        var names: [max_vozes][48]u8 = undefined;
        var lens: [max_vozes]u8 = undefined;
        i.n_vozes = win.voices(&names, &lens);
        for (0..i.n_vozes) |k| {
            i.nomes[k] = names[k];
            i.nome_lens[k] = lens[k];
            i.lang_lens[k] = 0;
        }
        i.estado = .pronto;
        return;
    }
    if (openEspeak()) {
        i.motor = .espeak;
        listEspeak(i);
        i.estado = .pronto;
        return;
    }
    if (openSpeechd()) {
        i.motor = .speechd;
        i.estado = .pronto;
        return;
    }
    i.estado = .sem_motor;
}

fn speak(i: *const Info, texto: []const u8, voz: *const Voz) void {
    const gen = stop_gen.load(.acquire);
    switch (i.motor) {
        .espeak => speakEspeak(texto, voz, gen),
        .speechd => speakSpeechd(texto, voz, gen),
        .sapi => if (builtin.os.tag == .windows) win.speak(texto, voz.nomeS(), voz.velocidade, voz.volume, &stop_gen, gen),
        .nenhum => {},
    }
}

// --- espeak-ng ------------------------------------------------------------------------------

const EspeakVoice = extern struct {
    name: ?[*:0]const u8,
    languages: ?[*]const u8,
    identifier: ?[*:0]const u8,
    gender: u8,
    age: u8,
    variant: u8,
    xx1: u8,
    score: c_int,
    spare: ?*anyopaque,
};

const SynthCb = *const fn (?[*]i16, c_int, ?*anyopaque) callconv(.c) c_int;

const Espeak = struct {
    espeak_Initialize: *const fn (c_int, c_int, ?[*:0]const u8, c_int) callconv(.c) c_int,
    espeak_SetSynthCallback: *const fn (SynthCb) callconv(.c) void,
    espeak_Synth: *const fn (*const anyopaque, usize, c_uint, c_int, c_uint, c_uint, ?*c_uint, ?*anyopaque) callconv(.c) c_int,
    espeak_SetParameter: *const fn (c_int, c_int, c_int) callconv(.c) c_int,
    espeak_SetVoiceByName: *const fn ([*:0]const u8) callconv(.c) c_int,
    espeak_SetVoiceByProperties: *const fn (*EspeakVoice) callconv(.c) c_int,
    espeak_ListVoices: *const fn (?*EspeakVoice) callconv(.c) ?[*]const ?*const EspeakVoice,
};

const audio_output_synchronous = 2;
const initialize_dont_exit = 0x8000;
const pos_character = 1;
const chars_utf8 = 1;
const end_pause = 0x1000;
const param_rate = 1;
const param_volume = 2;

var es: Espeak = undefined;
var es_lib: ?*c.SDL_SharedObject = null;
var es_rate: c_int = 22050;

fn loadApi(comptime T: type, out: *T, names: []const [:0]const u8) ?*c.SDL_SharedObject {
    for (names) |name| {
        const l = c.SDL_LoadObject(name.ptr) orelse continue;
        var tmp: T = undefined;
        var ok = true;
        inline for (@typeInfo(T).@"struct".field_names) |fname| {
            if (c.SDL_LoadFunction(l, fname)) |p| {
                @field(tmp, fname) = @ptrCast(p);
            } else ok = false;
        }
        if (!ok) {
            c.SDL_UnloadObject(l);
            continue;
        }
        out.* = tmp;
        return l;
    }
    return null;
}

fn openEspeak() bool {
    if (builtin.os.tag == .windows) return false;
    es_lib = loadApi(Espeak, &es, &.{ "libespeak-ng.so.1", "libespeak-ng.so" }) orelse return false;
    const rate = es.espeak_Initialize(audio_output_synchronous, 300, null, initialize_dont_exit);
    if (rate <= 0) return false;
    es_rate = rate;
    es.espeak_SetSynthCallback(&synthCb);
    return true;
}

/// As vozes do espeak-ng (as variantes de idioma: "Portuguese (Brazil)", pt-br…).
fn listEspeak(i: *Info) void {
    const list = es.espeak_ListVoices(null) orelse return;
    var k: usize = 0;
    while (list[k]) |v| : (k += 1) {
        if (i.n_vozes == max_vozes) break;
        const name = std.mem.span(v.name orelse continue);
        if (name.len == 0 or name.len > 48) continue;
        // A primeira língua da lista (depois do byte de prioridade).
        var lang: []const u8 = "";
        if (v.languages) |l| lang = std.mem.span(@as([*:0]const u8, @ptrCast(l + 1)));
        const n = i.n_vozes;
        i.nome_lens[n] = @intCast(copy(&i.nomes[n], name));
        i.lang_lens[n] = @intCast(copy(&i.langs[n], lang));
        i.n_vozes += 1;
    }
}

/// A saída de áudio da fala, aberta no primeiro pedido e fechada parada.
var out_stream: ?*c.SDL_AudioStream = null;
var cb_gen: u32 = 0;

fn openOutput(rate: c_int, gain: f32) ?*c.SDL_AudioStream {
    if (out_stream) |s| {
        _ = c.SDL_SetAudioStreamGain(s, gain);
        return s;
    }
    if (!voz_audio.acquire()) return null;
    const spec: c.SDL_AudioSpec = .{ .format = c.SDL_AUDIO_S16, .channels = 1, .freq = rate };
    const s = c.SDL_OpenAudioDeviceStream(voz_audio.outputDevice(), &spec, null, null) orelse
        c.SDL_OpenAudioDeviceStream(c.SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &spec, null, null) orelse {
        voz_audio.release();
        return null;
    };
    _ = c.SDL_SetAudioStreamGain(s, gain);
    _ = c.SDL_ResumeAudioStreamDevice(s);
    out_stream = s;
    return s;
}

fn closeOutput() void {
    const s = out_stream orelse return;
    c.SDL_DestroyAudioStream(s);
    out_stream = null;
    voz_audio.release();
}

fn synthCb(wav: ?[*]i16, n: c_int, _: ?*anyopaque) callconv(.c) c_int {
    if (stop_gen.load(.acquire) != cb_gen) return 1;
    const s = out_stream orelse return 1;
    if (wav) |w| if (n > 0) {
        _ = c.SDL_PutAudioStreamData(s, w, n * @sizeOf(i16));
    };
    return 0;
}

/// O nome do espeak-ng para o idioma da interface ("pt" → pt-br, "en" → en-us).
fn espeakLang(buf: []u8, lang: []const u8) [:0]const u8 {
    const l: []const u8 = if (std.ascii.eqlIgnoreCase(lang, "pt")) "pt-br" else if (std.ascii.eqlIgnoreCase(lang, "en")) "en-us" else lang;
    return std.fmt.bufPrintSentinel(buf, "{s}", .{l}, 0) catch "en";
}

fn speakEspeak(texto: []const u8, voz: *const Voz, gen: u32) void {
    const gain = voz_audio.sh.out_gain.load(.monotonic) * @as(f32, @floatFromInt(@min(voz.volume, 100))) / 100;
    const s = openOutput(es_rate, gain) orelse return;
    var nb: [56]u8 = undefined;
    var picked = false;
    if (voz.nome_len > 0) if (std.fmt.bufPrintSentinel(&nb, "{s}", .{voz.nomeS()}, 0)) |z| {
        picked = es.espeak_SetVoiceByName(z.ptr) == 0;
    } else |_| {};
    if (!picked) {
        var lb: [16]u8 = undefined;
        const lz = espeakLang(&lb, voz.langS());
        var spec: EspeakVoice = .{ .name = null, .languages = lz.ptr, .identifier = null, .gender = 0, .age = 0, .variant = 0, .xx1 = 0, .score = 0, .spare = null };
        if (es.espeak_SetVoiceByProperties(&spec) != 0) {
            var en: EspeakVoice = spec;
            en.languages = "en";
            _ = es.espeak_SetVoiceByProperties(&en);
        }
    }
    // 80 a 450 palavras por minuto; 50 = 175, o normal dele.
    const v: c_int = voz.velocidade;
    const wpm: c_int = if (v <= 50) 80 + @divTrunc(v * (175 - 80), 50) else 175 + @divTrunc((v - 50) * (450 - 175), 50);
    _ = es.espeak_SetParameter(param_rate, wpm, 0);
    _ = es.espeak_SetParameter(param_volume, 100, 0);
    cb_gen = gen;
    const z = std.heap.c_allocator.allocSentinel(u8, texto.len, 0) catch return;
    defer std.heap.c_allocator.free(z);
    @memcpy(z[0..texto.len], texto);
    _ = es.espeak_Synth(z.ptr, z.len + 1, 0, pos_character, 0, chars_utf8 | end_pause, null, null);
    _ = c.SDL_FlushAudioStream(s);
    // Espera tocar (ou o `parar`), para a próxima não atropelar.
    while (c.SDL_GetAudioStreamQueued(s) > 0) {
        if (stop_gen.load(.acquire) != gen) {
            _ = c.SDL_ClearAudioStream(s);
            break;
        }
        c.SDL_Delay(30);
    }
}

// --- speech-dispatcher ------------------------------------------------------------------------

const Speechd = struct {
    spd_open: *const fn ([*:0]const u8, [*:0]const u8, ?[*:0]const u8, c_int) callconv(.c) ?*anyopaque,
    spd_say: *const fn (*anyopaque, c_int, [*:0]const u8) callconv(.c) c_int,
    spd_cancel: *const fn (*anyopaque) callconv(.c) c_int,
    spd_set_voice_rate: *const fn (*anyopaque, c_int) callconv(.c) c_int,
    spd_set_volume: *const fn (*anyopaque, c_int) callconv(.c) c_int,
    spd_set_language: *const fn (*anyopaque, [*:0]const u8) callconv(.c) c_int,
};
var spd: Speechd = undefined;
var spd_conn: ?*anyopaque = null;
const spd_mode_single = 0;
const spd_message = 2;

fn openSpeechd() bool {
    if (builtin.os.tag == .windows) return false;
    _ = loadApi(Speechd, &spd, &.{ "libspeechd.so.2", "libspeechd.so" }) orelse return false;
    spd_conn = spd.spd_open("larpercord", "main", null, spd_mode_single);
    return spd_conn != null;
}

fn speakSpeechd(texto: []const u8, voz: *const Voz, gen: u32) void {
    const conn = spd_conn orelse return;
    var lb: [16]u8 = undefined;
    _ = spd.spd_set_language(conn, espeakLang(&lb, voz.langS()));
    _ = spd.spd_set_voice_rate(conn, @as(c_int, voz.velocidade) * 2 - 100);
    _ = spd.spd_set_volume(conn, @as(c_int, @min(voz.volume, 100)) * 2 - 100);
    const z = std.heap.c_allocator.allocSentinel(u8, texto.len, 0) catch return;
    defer std.heap.c_allocator.free(z);
    @memcpy(z[0..texto.len], texto);
    if (spd.spd_say(conn, spd_message, z.ptr) < 0) return;
    // O speech-dispatcher toca sozinho; aqui só se corta no `parar` que vier logo.
    var waited: u32 = 0;
    while (waited < 200) : (waited += 1) {
        if (stop_gen.load(.acquire) != gen) {
            _ = spd.spd_cancel(conn);
            return;
        }
        c.SDL_Delay(25);
        if (n_fila > 0) return;
    }
}
