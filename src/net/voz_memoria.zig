//! "Gravar vozes": a thread da voz deixa aqui cada pacote de quem fala (core/voz_memoria.zig), e
//! um pedido da tela vira um WAV na pasta da mesa de som, noutra thread. Desligado, é um
//! teste de um bool por pacote. Sair da call apaga tudo (ui/gravar_voz.zig).
const std = @import("std");
const c = @import("c");
const core = @import("../core/voz_memoria.zig");
const mesa = @import("../core/mesa_som.zig");
const mesa_audio = @import("mesa_audio.zig");
const fsutil = @import("../platform/fsutil.zig");
const Trava = @import("../core/tela_audio.zig").Trava;
const Id = @import("../core/types.zig").Id;

const gpa = std.heap.c_allocator;
pub const max_pessoas = 32;

pub var ligado: std.atomic.Value(bool) = .init(false);
var trava: Trava = .{};
const Pessoa = struct { user: Id = 0, m: core.Memoria = undefined };
var pessoas: [max_pessoas]Pessoa = @splat(.{});

/// Um pacote já decifrado de `user` (da thread da voz).
pub fn nota(user: Id, quadro: []const u8, ts: u32, ms: i64, db: f32) void {
    if (user == 0 or !ligado.load(.monotonic)) return;
    const dur = c.opus_packet_get_nb_samples(quadro.ptr, @intCast(quadro.len), core.rate);
    if (dur <= 0 or dur > 5760) return;
    trava.lock();
    defer trava.unlock();
    const p = achar(user) orelse nova(user) orelse return;
    p.m.por(quadro, @intCast(dur), ts, ms, core.nivelDe(db));
}

fn achar(user: Id) ?*Pessoa {
    for (&pessoas) |*p| if (p.user == user) return p;
    return null;
}

/// Uma vaga; cheio, a de quem está calado há mais tempo.
fn nova(user: Id) ?*Pessoa {
    var velha: *Pessoa = &pessoas[0];
    for (&pessoas) |*p| {
        if (p.user == 0) {
            p.m = core.Memoria.init(gpa) catch return null;
            p.user = user;
            return p;
        }
        if (p.m.em(p.m.n -| 1).ms < velha.m.em(velha.m.n -| 1).ms) velha = p;
    }
    velha.user = user;
    velha.m.n = 0;
    return velha;
}

pub fn limpar() void {
    trava.lock();
    defer trava.unlock();
    for (&pessoas) |*p| {
        if (p.user != 0) p.m.deinit(gpa);
        p.user = 0;
    }
}

/// Quem tem voz guardada.
pub fn quem(out: *[max_pessoas]Id) []Id {
    trava.lock();
    defer trava.unlock();
    var n: usize = 0;
    for (&pessoas) |*p| if (p.user != 0) {
        out[n] = p.user;
        n += 1;
    };
    return out[0..n];
}

/// Quanto há guardado de `user`, e a onda dos últimos `ms`.
pub fn ver(user: Id, ms: u32, onda: []u8) u32 {
    trava.lock();
    defer trava.unlock();
    const p = achar(user) orelse {
        @memset(onda, 0);
        return 0;
    };
    p.m.onda(ms, onda);
    return p.m.duracao(p.m.ultimos(core.max_ms));
}

pub const De = union(enum) { ultimos: u32, desde: i64 };

/// O pedido em andamento: um por vez.
const Pedido = struct {
    /// 0 livre, 1 trabalhando, 2 pronto.
    estado: std.atomic.Value(u8) = .init(0),
    pacotes: []core.Pacote = &.{},
    bytes: []u8 = &.{},
    arquivo_buf: [mesa.file_max]u8 = undefined,
    arquivo_len: usize = 0,
    ms: u32 = 0,
    ok: bool = false,
};
var ped: Pedido = .{};

pub const Erro = error{ Ocupado, Vazio, SemMemoria };

pub fn ocupado() bool {
    return ped.estado.load(.acquire) != 0;
}

/// Copia o trecho e começa a montar o WAV `arquivo` na pasta da mesa.
pub fn pedir(user: Id, de: De, arquivo: []const u8) Erro!void {
    if (ocupado()) return error.Ocupado;
    if (arquivo.len == 0 or arquivo.len > ped.arquivo_buf.len) return error.Vazio;
    {
        trava.lock();
        defer trava.unlock();
        const p = achar(user) orelse return error.Vazio;
        const ini = switch (de) {
            .ultimos => |ms| p.m.ultimos(ms),
            .desde => |ms| p.m.desde(ms),
        };
        if (ini >= p.m.n) return error.Vazio;
        const pk = gpa.alloc(core.Pacote, p.m.n - ini) catch return error.SemMemoria;
        var total: usize = 0;
        for (pk, ini..) |*o, i| {
            o.* = p.m.em(i).*;
            total += o.len;
        }
        const by = gpa.alloc(u8, total) catch {
            gpa.free(pk);
            return error.SemMemoria;
        };
        var a: usize = 0;
        for (pk) |*o| {
            @memcpy(by[a..][0..o.len], p.m.dados(o));
            o.pos = a;
            a += o.len;
        }
        ped.pacotes = pk;
        ped.bytes = by;
    }
    @memcpy(ped.arquivo_buf[0..arquivo.len], arquivo);
    ped.arquivo_len = arquivo.len;
    ped.ok = false;
    ped.estado.store(1, .release);
    if (c.SDL_CreateThread(montar, "grava-voz", null)) |t| c.SDL_DetachThread(t) else _ = montar(null);
}

fn montar(_: ?*anyopaque) callconv(.c) c_int {
    defer ped.estado.store(2, .release);
    defer {
        gpa.free(ped.pacotes);
        gpa.free(ped.bytes);
    }
    var pcm = decodificar(ped.pacotes, ped.bytes) orelse return 0;
    defer pcm.deinit(gpa);
    ped.ms = @intCast(pcm.items.len / (core.rate / 1000));
    if (ped.ms < 100) return 0;
    var pb: [600]u8 = undefined;
    const dst = mesa_audio.soundPath(&pb, ped.arquivo_buf[0..ped.arquivo_len]) orelse return 0;
    if (std.mem.lastIndexOfScalar(u8, dst, '/')) |s| _ = fsutil.ensureDir(dst[0..s]);
    const f = c.SDL_IOFromFile(dst.ptr, "wb") orelse return 0;
    const cab = core.wav(@intCast(pcm.items.len));
    const n = pcm.items.len * 2;
    // (O WAV é little-endian, como todo lugar em que o app roda.)
    const foi = c.SDL_WriteIO(f, &cab, cab.len) == cab.len and c.SDL_WriteIO(f, pcm.items.ptr, n) == n;
    ped.ok = c.SDL_CloseIO(f) and foi;
    if (!ped.ok) _ = c.SDL_RemovePath(dst.ptr);
    return 0;
}

/// Os pacotes para som mono, com a pausa entre eles; o que se perdeu, o Opus inventa.
fn decodificar(pacotes: []const core.Pacote, bytes: []const u8) ?std.ArrayList(i16) {
    var err: c_int = 0;
    const dec = c.opus_decoder_create(core.rate, 1, &err) orelse return null;
    defer c.opus_decoder_destroy(dec);
    const teto = @as(usize, core.max_ms) * (core.rate / 1000);
    var out: std.ArrayList(i16) = .empty;
    for (pacotes, 0..) |*p, i| {
        var falta: usize = if (i > 0) core.pausa(&pacotes[i - 1], p) else 0;
        // Um buraco curto é pacote perdido no meio da fala; um maior é pausa.
        while (falta > 0) {
            const parte = @min(falta, 960);
            const o = out.addManyAsSlice(gpa, parte) catch break;
            if (parte < 960 or falta > 960 * 3 or c.opus_decode(dec, null, 0, o.ptr, 960, 0) != 960) @memset(o, 0);
            falta -= parte;
        }
        var q: [5760]i16 = undefined;
        const n = c.opus_decode(dec, bytes[@intCast(p.pos)..].ptr, p.len, &q, q.len, 0);
        if (n > 0) out.appendSlice(gpa, q[0..@intCast(n)]) catch break;
        if (out.items.len >= teto) break;
    }
    if (out.items.len > teto) out.shrinkRetainingCapacity(teto);
    // Sem estalo nas pontas: 5 ms de subida e de descida.
    const r = @min(240, out.items.len / 2);
    for (0..r) |k| {
        const g = @as(f32, @floatFromInt(k)) / 240;
        for ([_]*i16{ &out.items[k], &out.items[out.items.len - 1 - k] }) |s| s.* = @trunc(@as(f32, @floatFromInt(s.*)) * g);
    }
    return out;
}

/// O pedido que acabou: a duração, ou 0 se não deu.
pub fn colher(arquivo: *[mesa.file_max]u8, ms: *u32) ?[]const u8 {
    if (ped.estado.load(.acquire) != 2) return null;
    ms.* = if (ped.ok) ped.ms else 0;
    @memcpy(arquivo[0..ped.arquivo_len], ped.arquivo_buf[0..ped.arquivo_len]);
    const n = ped.arquivo_len;
    ped.estado.store(0, .release);
    return arquivo[0..n];
}
