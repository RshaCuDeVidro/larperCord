//! O trabalho pesado do estúdio (ui/estudio.zig), fora da thread da tela: decodificar os sons
//! da mesa, desenhar a onda de cada um, mixar (core/estudio.zig) para tocar ou para gravar um
//! Ogg Opus na pasta da mesa. Um trabalho por vez, e nada decodificado fica na memória depois.
const std = @import("std");
const c = @import("c");
const core = @import("../core/estudio.zig");
const mesa = @import("../core/mesa_som.zig");
const efeitos = @import("../core/mesa_efeitos.zig");
const ogg = @import("../core/ogg_opus.zig");
const mesa_audio = @import("mesa_audio.zig");
const OpusDec = @import("voz_audio.zig").OpusDec;

const gpa = std.heap.c_allocator;
pub const onda_n = 600;

/// Um som da mesa como ela o toca: o recorte, os ajustes e o volume dele.
pub const Fonte = struct {
    id: u8,
    arquivo_buf: [mesa.file_max]u8 = undefined,
    arquivo_len: usize = 0,
    ini: u32,
    fim: u32,
    aj: efeitos.Ajustes,
    ganho: f32,

    pub fn de(s: *const mesa.Sound) Fonte {
        var f: Fonte = .{ .id = s.id, .ini = s.trim_start_ms, .fim = s.trim_end_ms, .aj = s.aj, .ganho = s.gain() };
        f.arquivo_len = s.file().len;
        @memcpy(f.arquivo_buf[0..f.arquivo_len], s.file());
        return f;
    }

    /// Muda quando a onda precisa ser refeita.
    pub fn chave(f: *const Fonte) u64 {
        var h = std.hash.Wyhash.init(0);
        h.update(f.arquivo_buf[0..f.arquivo_len]);
        std.hash.autoHash(&h, .{ f.ini, f.fim, f.aj.igualar, f.aj.vel, f.aj.tom, f.aj.efeito, f.aj.fade_in_ms, f.aj.fade_out_ms });
        return h.final() | 1;
    }

    fn abrir(f: *const Fonte) ?[]i16 {
        var pb: [600]u8 = undefined;
        const path = mesa_audio.soundPath(&pb, f.arquivo_buf[0..f.arquivo_len]) orelse return null;
        const bytes = mesa_audio.readFile(path) catch return null;
        defer c.SDL_free(@constCast(bytes.ptr));
        const tr = mesa.decodeTrecho(gpa, bytes, mesa.max_ms, f.ini, f.fim, OpusDec) catch return null;
        const pcm = efeitos.processar(gpa, tr.pcm, f.aj) catch {
            gpa.free(tr.pcm);
            return null;
        };
        if (f.ganho != 1) for (pcm) |*v| {
            v.* = mesa.softLimit(@as(f32, @floatFromInt(v.*)) * f.ganho);
        };
        return pcm;
    }
};

pub const Onda = struct { id: u8 = 0, chave: u64 = 0, ms: u32 = 0, picos: [onda_n]u8 = undefined };
pub const Tipo = enum { onda, tocar, gravar };

var estado: std.atomic.Value(u8) = .init(0);
var tipo: Tipo = .onda;
var fontes: [mesa.max_sounds]Fonte = undefined;
var n_fontes: usize = 0;
var projeto: core.Projeto = .{};
var de_ms: u32 = 0;
var destino_buf: [mesa.file_max]u8 = undefined;
var destino_len: usize = 0;

pub const Resultado = union(enum) {
    onda: Onda,
    /// O som pronto (de quem recebe, c_allocator) e de onde ele começa.
    tocar: struct { pcm: []i16, de_ms: u32 },
    gravado: struct { arquivo: []const u8, ms: u32 },
    falhou: Tipo,
};
var saida: Resultado = undefined;

pub fn livre() bool {
    return estado.load(.acquire) == 0;
}

fn comecar(t: Tipo) void {
    tipo = t;
    estado.store(1, .release);
    if (c.SDL_CreateThread(rodar, "estudio", null)) |th| c.SDL_DetachThread(th) else _ = rodar(null);
}

/// As três só valem com `livre()`.
pub fn pedirOnda(f: Fonte) void {
    fontes[0] = f;
    n_fontes = 1;
    comecar(.onda);
}
pub fn pedirMix(p: *const core.Projeto, lista: []const Fonte, de: u32, arquivo: ?[]const u8) void {
    projeto = p.*;
    @memcpy(fontes[0..lista.len], lista);
    n_fontes = lista.len;
    de_ms = de;
    if (arquivo) |a| {
        @memcpy(destino_buf[0..a.len], a);
        destino_len = a.len;
    }
    comecar(if (arquivo != null) .gravar else .tocar);
}

/// O trabalho que acabou.
pub fn colher() ?Resultado {
    if (estado.load(.acquire) != 2) return null;
    const r = saida;
    estado.store(0, .release);
    return r;
}

fn rodar(_: ?*anyopaque) callconv(.c) c_int {
    saida = trabalhar() orelse .{ .falhou = tipo };
    estado.store(2, .release);
    return 0;
}

fn trabalhar() ?Resultado {
    if (tipo == .onda) {
        const f = &fontes[0];
        // O que não abre também ganha uma onda (vazia), para não ser pedido para sempre.
        var o: Onda = .{ .id = f.id, .chave = f.chave() };
        @memset(&o.picos, 0);
        const pcm = f.abrir() orelse return .{ .onda = o };
        defer gpa.free(pcm);
        mesa.picos(pcm, &o.picos);
        o.ms = @intCast(pcm.len / (mesa.rate / 1000 * mesa.channels));
        return .{ .onda = o };
    }
    var sons: [mesa.max_sounds]?[]const i16 = @splat(null);
    defer for (sons) |s| if (s) |x| gpa.free(@constCast(x));
    for (fontes[0..n_fontes]) |*f| {
        if (f.id < sons.len and sons[f.id] == null) sons[f.id] = f.abrir();
    }
    const tudo = core.mixar(gpa, &projeto, &sons) catch return null;
    if (tipo == .tocar) {
        const a = @min(@as(usize, de_ms) * (mesa.rate / 1000 * mesa.channels), tudo.len);
        defer gpa.free(tudo);
        if (tudo.len - a < 960) return null;
        return .{ .tocar = .{ .pcm = gpa.dupe(i16, tudo[a..]) catch return null, .de_ms = de_ms } };
    }
    defer gpa.free(tudo);
    if (tudo.len < 9600) return null;
    const arq = codificar(tudo) catch return null;
    defer gpa.free(arq);
    var pb: [600]u8 = undefined;
    const nome = destino_buf[0..destino_len];
    const path = mesa_audio.soundPath(&pb, nome) orelse return null;
    if (!c.SDL_SaveFile(path.ptr, arq.ptr, arq.len)) {
        _ = c.SDL_RemovePath(path.ptr);
        return null;
    }
    return .{ .gravado = .{ .arquivo = nome, .ms = @intCast(tudo.len / (mesa.rate / 1000 * mesa.channels)) } };
}

/// Ogg Opus estéreo a 160 kb/s: um minuto dá 1,2 MB.
fn codificar(pcm: []const i16) ![]u8 {
    var err: c_int = 0;
    const enc = c.opus_encoder_create(mesa.rate, 2, c.OPUS_APPLICATION_AUDIO, &err) orelse return error.Opus;
    defer c.opus_encoder_destroy(enc);
    _ = c.opus_encoder_ctl(enc, c.OPUS_SET_BITRATE_REQUEST, @as(c_int, 160_000));
    var w: ogg.Writer = .{ .gpa = gpa };
    errdefer w.out.deinit(gpa);
    const pre_skip: u16 = 312;
    var hb: [19]u8 = undefined;
    try w.packets(ogg.flag_bos, 0, &.{ogg.opusHead(&hb, 2, pre_skip)});
    try w.packets(0, 0, &.{"OpusTags\x0a\x00\x00\x00larperCord\x00\x00\x00\x00"});
    const amostras = pcm.len / 2;
    // O fim do som sai atrasado pelo pre_skip: um pouco de silêncio empurra ele.
    const quadros = (amostras + pre_skip + 959) / 960;
    var k: usize = 0;
    while (k < quadros) {
        var pk: [10][1500]u8 = undefined;
        var lista: [10][]const u8 = undefined;
        const n = @min(10, quadros - k);
        for (0..n) |j| {
            var q: [960 * 2]i16 = @splat(0);
            const a = @min((k + j) * 960 * 2, amostras * 2);
            const parte = pcm[a..@min(a + q.len, amostras * 2)];
            @memcpy(q[0..parte.len], parte);
            const len = c.opus_encode(enc, &q, 960, &pk[j], pk[j].len);
            if (len <= 0) return error.Opus;
            lista[j] = pk[j][0..@intCast(len)];
        }
        k += n;
        const fim = k == quadros;
        try w.packets(if (fim) ogg.flag_eos else 0, if (fim) amostras + pre_skip else k * 960, lista[0..n]);
    }
    return w.out.toOwnedSlice(gpa);
}
