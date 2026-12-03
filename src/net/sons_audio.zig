//! Os sons da mesa de sons do Discord tocando aqui (core/sons_discord.zig). Quando chega
//! um VOICE_CHANNEL_EFFECT_SEND com som na call em que estamos (de quem for, nós
//! também), o app pede aqui com o ganho já calculado (o volume do som vezes o das
//! Configurações):
//!
//!   app ── pedido ──▶ thread daqui: o arquivo do cache, ou baixado do CDN
//!   (soundboard-sounds/{id}) e guardado; decodificado a 48 kHz estéreo pelo mesmo
//!   caminho da mesa de som do app (core/mesa_som.zig) ── PCM ──▶ a thread de voz
//!   (net/voice.zig) põe num stream ligado à saída da call: o SDL soma com a call.
//!
//! Nunca entra no microfone. Surdo, o que estava tocando para e o que chega não toca.
//! A thread só existe enquanto há pedido; parada, nada aqui custa nada.
const std = @import("std");
const c = @import("c");
const types = @import("../core/types.zig");
const sons = @import("../core/sons_discord.zig");
const mesa = @import("../core/mesa_som.zig");
const voz_audio = @import("voz_audio.zig");
const images = @import("../ui/images.zig");
const sys = @import("../platform/sys.zig");
const fsutil = @import("../platform/fsutil.zig");
const nowMs = @import("fake_gateway.zig").nowMs;
const Id = types.Id;

const alloc = std.heap.c_allocator;

pub const max_reqs = 8;
/// Um som que demorou mais que isso para baixar não toca mais (já passou a hora).
const velho_ms: i64 = 6000;

pub const Req = struct { id: Id, ganho: f32, at_ms: i64 };
pub const Clip = struct { pcm: []i16, ganho: f32, at_ms: i64 };

var lock: c.SDL_SpinLock = 0;
var reqs: [max_reqs]Req = undefined;
var n_reqs: usize = 0;
var clips: [max_reqs]Clip = undefined;
var n_clips: usize = 0;
var running = false;

/// Demonstração e QA: nada é baixado (o CDN do Discord fica de fora).
pub var sem_rede = false;
/// Quantos sons chegaram à saída da call (as medidas e o QA).
pub var tocados: std.atomic.Value(u32) = .init(0);

var dir_buf: [600]u8 = undefined;
var dir_len: usize = 0;

/// A pasta do cache (no QA, qa-out/soundboard).
pub fn init(qa: bool) void {
    sem_rede = qa;
    if (sys.web) return;
    const r: []const u8 = if (qa)
        std.fmt.bufPrint(&dir_buf, "qa-out/soundboard", .{}) catch ""
    else blk: {
        var hb: [400]u8 = undefined;
        const base = sys.cacheHome(&hb) orelse break :blk "";
        break :blk std.fmt.bufPrint(&dir_buf, "{s}/larpercord/soundboard", .{base}) catch "";
    };
    dir_len = r.len;
}

/// Toca o som `id` na saída da call. false: fila cheia, sem rede ou sem pasta.
pub fn tocar(id: Id, ganho: f32) bool {
    if (sem_rede or sys.web or id == 0 or ganho <= 0) return false;
    c.SDL_LockSpinlock(&lock);
    if (n_reqs == max_reqs) {
        // O mais velho dá lugar (o novo é o que a pessoa acabou de ouvir chegar).
        std.mem.copyForwards(Req, reqs[0 .. max_reqs - 1], reqs[1..max_reqs]);
        n_reqs -= 1;
    }
    reqs[n_reqs] = .{ .id = id, .ganho = ganho, .at_ms = nowMs() };
    n_reqs += 1;
    const start = !running;
    if (start) running = true;
    c.SDL_UnlockSpinlock(&lock);
    if (start) {
        const th = c.SDL_CreateThread(threadMain, "sons-discord", null) orelse {
            c.SDL_LockSpinlock(&lock);
            running = false;
            n_reqs = 0;
            c.SDL_UnlockSpinlock(&lock);
            return false;
        };
        c.SDL_DetachThread(th);
    }
    return true;
}

/// Saímos da call: o que esperava a thread de voz sai.
pub fn limpar() void {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    for (clips[0..n_clips]) |cl| alloc.free(cl.pcm);
    n_clips = 0;
    n_reqs = 0;
}

/// A thread de voz pega o que está pronto (uma leitura atômica quando não há nada).
pub fn takeClips(out: *[max_reqs]Clip) usize {
    if (@atomicLoad(usize, &n_clips, .acquire) == 0) return 0;
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    const n = n_clips;
    @memcpy(out[0..n], clips[0..n]);
    @atomicStore(usize, &n_clips, 0, .release);
    return n;
}

fn pushClip(cl: Clip) void {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    if (n_clips == max_reqs) {
        alloc.free(cl.pcm);
        return;
    }
    clips[n_clips] = cl;
    @atomicStore(usize, &n_clips, n_clips + 1, .release);
}

fn takeReq() ?Req {
    c.SDL_LockSpinlock(&lock);
    defer c.SDL_UnlockSpinlock(&lock);
    if (n_reqs == 0) {
        running = false;
        return null;
    }
    const r = reqs[0];
    std.mem.copyForwards(Req, reqs[0 .. n_reqs - 1], reqs[1..n_reqs]);
    n_reqs -= 1;
    return r;
}

fn threadMain(_: ?*anyopaque) callconv(.c) c_int {
    var curl: ?*c.CURL = null;
    defer if (curl) |h| c.curl_easy_cleanup(h);
    var stop = std.atomic.Value(bool).init(false);
    while (takeReq()) |r| {
        const bytes = carregar(&curl, &stop, r.id) orelse continue;
        defer alloc.free(bytes);
        const pcm = mesa.decodeBytes(alloc, bytes, sons.max_ms, voz_audio.OpusDec) catch continue;
        if (nowMs() - r.at_ms > velho_ms) {
            alloc.free(pcm);
            continue;
        }
        pushClip(.{ .pcm = pcm, .ganho = r.ganho, .at_ms = r.at_ms });
    }
    return 0;
}

const ListSink = struct {
    list: std.ArrayList(u8) = .empty,

    fn write(ctx: *anyopaque, chunk: []const u8, _: i64) bool {
        const s: *ListSink = @ptrCast(@alignCast(ctx));
        if (s.list.items.len + chunk.len > sons.max_bytes) return false;
        s.list.appendSlice(alloc, chunk) catch return false;
        return true;
    }
};

/// O arquivo do som: do cache, ou do CDN (e aí guardado). Quem chama solta.
fn carregar(curl: *?*c.CURL, stop: *std.atomic.Value(bool), id: Id) ?[]u8 {
    var pb: [700]u8 = undefined;
    const path: ?[:0]const u8 = if (dir_len > 0) std.fmt.bufPrintSentinel(&pb, "{s}/{d}", .{ dir_buf[0..dir_len], id }, 0) catch null else null;
    if (path) |p| {
        var size: usize = 0;
        if (c.SDL_LoadFile(p.ptr, &size)) |raw| {
            defer c.SDL_free(raw);
            if (size > 0 and size <= sons.max_bytes) return alloc.dupe(u8, @as([*]const u8, @ptrCast(raw))[0..size]) catch null;
        }
    }
    var ub: [128]u8 = undefined;
    const url = sons.cdnUrl(&ub, id) orelse return null;
    var sink: ListSink = .{};
    if (!images.fetch(curl, url, .{ .ctx = &sink, .write = ListSink.write }, stop, 20) or sink.list.items.len == 0) {
        sink.list.deinit(alloc);
        return null;
    }
    const data = sink.list.toOwnedSlice(alloc) catch {
        sink.list.deinit(alloc);
        return null;
    };
    // Só guarda o que o decodificador reconhece (não uma página de erro).
    if (path) |p| if (mesa.sniff(data) != null) {
        _ = fsutil.writePrivate(p, data);
    };
    return data;
}

// --- Na thread de voz ---------------------------------------------------------------------

/// Os sons tocando na saída da call: um stream por som (o SDL soma com a call e entre
/// eles), cada um com o seu ganho. Sem som, `step` só lê um número.
pub const Saida = struct {
    streams: [4]?*c.SDL_AudioStream = @splat(null),

    pub fn step(s: *Saida, dev: c.SDL_AudioDeviceID, surdo: bool) void {
        var list: [max_reqs]Clip = undefined;
        const n = takeClips(&list);
        for (list[0..n]) |cl| {
            defer alloc.free(cl.pcm);
            if (surdo or dev == 0) continue;
            s.start(dev, cl);
        }
        // Os que já tocaram até o fim saem.
        for (&s.streams) |*slot| if (slot.*) |st| {
            if (c.SDL_GetAudioStreamQueued(st) <= 0) {
                c.SDL_DestroyAudioStream(st);
                slot.* = null;
            }
        };
    }

    fn start(s: *Saida, dev: c.SDL_AudioDeviceID, cl: Clip) void {
        const spec = voz_audio.spec;
        // Sem vaga: o que está há mais tempo tocando dá lugar.
        var slot: usize = 0;
        for (s.streams, 0..) |st, i| if (st == null) {
            slot = i;
            break;
        };
        if (s.streams[slot]) |old| c.SDL_DestroyAudioStream(old);
        const st = c.SDL_CreateAudioStream(&spec, &spec) orelse {
            s.streams[slot] = null;
            return;
        };
        _ = c.SDL_SetAudioStreamGain(st, std.math.clamp(cl.ganho, 0, 1));
        _ = c.SDL_PutAudioStreamData(st, cl.pcm.ptr, @intCast(cl.pcm.len * @sizeOf(i16)));
        _ = c.SDL_FlushAudioStream(st);
        _ = c.SDL_BindAudioStream(dev, st);
        s.streams[slot] = st;
        _ = tocados.fetchAdd(1, .monotonic);
    }

    /// A saída da call mudou de dispositivo.
    pub fn rebind(s: *Saida, dev: c.SDL_AudioDeviceID) void {
        for (s.streams) |slot| if (slot) |st| voz_audio.Output.rebind(dev, st);
    }

    /// Ensurdeceu: para o que tocava.
    pub fn clear(s: *Saida) void {
        for (&s.streams) |*slot| if (slot.*) |st| {
            c.SDL_DestroyAudioStream(st);
            slot.* = null;
        };
    }

    pub fn deinit(s: *Saida) void {
        s.clear();
    }
};
