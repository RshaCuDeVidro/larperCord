//! O H.264 pela placa de vídeo, em C (src/platform/video_c): o NVENC (NVIDIA, Linux e
//! Windows), o VA-API (Intel/AMD no Linux) e o Media Foundation (qualquer placa no
//! Windows). As bibliotecas do driver (libcuda, libnvidia-encode, libva; nvcuda.dll,
//! nvEncodeAPI64.dll, mfplat.dll, só da pasta do sistema) carregam quando um encoder abre e
//! saem quando ele fecha: sem nenhuma, nada abre e quem chama codifica no processador.
//!
//! Sem o módulo `c` nem o SDL: os testes usam direto. Quem escolhe a ordem e junta com o
//! FFmpeg é platform/codificador.zig.
const std = @import("std");
const builtin = @import("builtin");

const web = @hasDecl(@import("root"), "larper_web");
pub const linux = builtin.os.tag == .linux;
pub const windows = builtin.os.tag == .windows;
/// O código em C entra no build (build.zig addVideoC) só nestes sistemas.
pub const disponivel = !web and (linux or windows);

pub const Formato = enum(c_int) { bgrx = 0, rgbx = 1, i420 = 2 };

/// Qual encoder (os bits do hwenc_open).
pub const Tipo = enum(c_int) {
    nvenc = 1,
    mf = 2,
    vaapi = 4,

    pub fn bit(t: Tipo) c_int {
        return @intFromEnum(t);
    }
};

const H = opaque {};

pub const DecOps = extern struct {
    open: ?*const fn () callconv(.c) ?*anyopaque = null,
    decode: ?*const fn (?*anyopaque, [*]const u8, c_int, *?[*]const u8, *?[*]const u8, *?[*]const u8, *c_int, *c_int, *c_int, *c_int) callconv(.c) c_int = null,
    close: ?*const fn (?*anyopaque) callconv(.c) void = null,
};

const C = if (disponivel) struct {
    extern fn hwenc_open(which: c_int, w: c_int, h: c_int, fps: c_int, bitrate: c_int, screen: c_int, err: [*]u8, errlen: c_int) ?*H;
    extern fn hwenc_open_d3d(dev: ?*anyopaque, which: c_int, w: c_int, h: c_int, fps: c_int, bitrate: c_int, screen: c_int, err: [*]u8, errlen: c_int) ?*H;
    extern fn hwenc_encode(e: *H, px: [*]const u8, stride: c_int, format: c_int, idr: c_int, out: *?[*]const u8, out_len: *c_int, is_idr: *c_int) c_int;
    extern fn hwenc_encode_dev(e: *H, dev: u64, pitch: c_int, format: c_int, idr: c_int, out: *?[*]const u8, out_len: *c_int, is_idr: *c_int) c_int;
    extern fn hwenc_kind(e: *H) c_int;
    extern fn hwenc_accepts_cuda(e: *H) c_int;
    extern fn hwenc_accepts_d3d(e: *H) c_int;
    extern fn hwenc_is_va(e: *H) c_int;
    extern fn hwenc_set_bitrate(e: *H, bps: c_int) void;
    extern fn hwenc_set_fps(e: *H, fps: c_int) void;
    extern fn hwenc_set_effort(effort: c_int) void;
    extern fn hwenc_name(e: *H) [*:0]const u8;
    extern fn hwenc_close(e: *H) void;
    extern var hwenc_log_fn: ?*const fn ([*:0]const u8) callconv(.c) void;
} else struct {};

const Va = if (disponivel and linux) struct {
    extern fn hwva_set_dec_ops(ops: ?*const DecOps) void;
    extern fn hwva_test_headers(err: [*]u8, errlen: c_int) c_int;
} else struct {};

/// As mensagens do código em C (qual encoder abriu, por que um não abriu) vão para
/// `f` (null: para nenhum lugar).
pub fn ligaRegistro(f: ?*const fn ([*:0]const u8) callconv(.c) void) void {
    if (comptime disponivel) C.hwenc_log_fn = f;
}

/// O decodificador do autoteste do VA-API (null: o autoteste só confere os NALs).
pub fn ligaAutoteste(ops: ?*const DecOps) void {
    if (comptime disponivel and linux) Va.hwva_set_dec_ops(ops);
}

/// 0 = leve, 1 = equilibrado, 2 = qualidade (vale no próximo `abre`).
pub fn peso(p: u2) void {
    if (comptime disponivel) C.hwenc_set_effort(@min(p, 2));
}

pub const Erro = error{ NaoAbriu, Codificar };

pub const Saida = struct { dados: []const u8, idr: bool };

pub const Placa = struct {
    h: *H,
    w: u32,
    ht: u32,

    /// Abre o primeiro de `quais` (bits de `Tipo`) que abrir. null: nenhum (o motivo de
    /// cada um em `motivo`).
    pub fn abre(quais: c_int, w: u32, h: u32, fps: u32, taxa: u32, tela: bool, motivo: *[256]u8) ?Placa {
        return abreCom(null, quais, w, h, fps, taxa, tela, motivo);
    }

    /// Windows: o Media Foundation recebe as texturas do dispositivo D3D11 `dev` (o da
    /// captura); os outros, como `abre`.
    pub fn abreCom(dev: ?*anyopaque, quais: c_int, w: u32, h: u32, fps: u32, taxa: u32, tela: bool, motivo: *[256]u8) ?Placa {
        motivo.* = @splat(0);
        if (comptime !disponivel) return null;
        if (w < 16 or h < 16 or w % 2 != 0 or h % 2 != 0 or fps == 0) return null;
        const cw: c_int = @intCast(w);
        const ch: c_int = @intCast(h);
        const cf: c_int = @intCast(fps);
        const ct: c_int = @intCast(@min(taxa, std.math.maxInt(i32)));
        const ts: c_int = @intFromBool(tela);
        const e = (if (dev != null and windows)
            C.hwenc_open_d3d(dev, quais, cw, ch, cf, ct, ts, motivo, motivo.len)
        else
            C.hwenc_open(quais, cw, ch, cf, ct, ts, motivo, motivo.len)) orelse return null;
        return .{ .h = e, .w = w, .ht = h };
    }

    pub fn fecha(p: *Placa) void {
        if (comptime disponivel) C.hwenc_close(p.h);
    }

    pub fn tipo(p: *const Placa) Tipo {
        if (comptime !disponivel) unreachable;
        return @enumFromInt(C.hwenc_kind(p.h));
    }

    pub fn nome(p: *const Placa) []const u8 {
        if (comptime !disponivel) return "";
        return std.mem.span(C.hwenc_name(p.h));
    }

    /// Recebe um ponteiro da memória da placa (CUDA): só o NVENC.
    pub fn aceitaCuda(p: *const Placa) bool {
        if (comptime !disponivel) return false;
        return C.hwenc_accepts_cuda(p.h) != 0;
    }

    /// Windows: recebe a textura NV12 da captura (o Media Foundation aberto com `abreCom`).
    pub fn aceitaD3d(p: *const Placa) bool {
        if (comptime !disponivel) return false;
        return C.hwenc_accepts_d3d(p.h) != 0;
    }

    pub fn ehVa(p: *const Placa) bool {
        if (comptime !disponivel) return false;
        return C.hwenc_is_va(p.h) != 0;
    }

    pub fn mudaTaxa(p: *Placa, bps: u32) void {
        if (comptime disponivel) C.hwenc_set_bitrate(p.h, @intCast(@min(bps, std.math.maxInt(i32))));
    }

    /// O ritmo de verdade (tela parada: o controle de taxa dá mais bits a cada quadro).
    pub fn mudaQps(p: *Placa, fps: u32) void {
        if (comptime disponivel) C.hwenc_set_fps(p.h, @intCast(@max(fps, 1)));
    }

    /// Um quadro na memória: BGRX/RGBX com `passo` bytes por linha, ou I420 contínuo do
    /// tamanho do encoder. Os bytes de `Saida` valem até a próxima chamada.
    pub fn codifica(p: *Placa, px: []const u8, passo: u32, f: Formato, idr: bool) Erro!Saida {
        if (comptime !disponivel) return error.Codificar;
        const precisa: usize = if (f == .i420) @as(usize, p.w) * p.ht * 3 / 2 else @as(usize, passo) * (p.ht - 1) + @as(usize, p.w) * 4;
        if (px.len < precisa or (f != .i420 and passo < p.w * 4)) return error.Codificar;
        var out: ?[*]const u8 = null;
        var n: c_int = 0;
        var k: c_int = 0;
        const st: c_int = if (f == .i420) @intCast(p.w) else @intCast(passo);
        if (C.hwenc_encode(p.h, px.ptr, st, @intFromEnum(f), @intFromBool(idr), &out, &n, &k) != 0) return error.Codificar;
        return .{ .dados = if (out) |o| o[0..@intCast(@max(n, 0))] else &.{}, .idr = k != 0 };
    }

    /// Um quadro que já está na placa: ponteiro CUDA (BGRX/RGBX, `pitch`), superfície do
    /// VA-API ou textura D3D11.
    pub fn codificaDev(p: *Placa, dev: u64, pitch: u32, f: Formato, idr: bool) Erro!Saida {
        if (comptime !disponivel) return error.Codificar;
        var out: ?[*]const u8 = null;
        var n: c_int = 0;
        var k: c_int = 0;
        if (C.hwenc_encode_dev(p.h, dev, @intCast(pitch), @intFromEnum(f), @intFromBool(idr), &out, &n, &k) != 0) return error.Codificar;
        return .{ .dados = if (out) |o| o[0..@intCast(@max(n, 0))] else &.{}, .idr = k != 0 };
    }
};

/// O SPS/PPS que o encoder do VA-API escreve, lido de volta pelo leitor de cabeçalhos dele
/// (sem placa). null: certo; senão o motivo.
pub fn testaCabecalhosVa(buf: *[256]u8) ?[]const u8 {
    if (comptime !(disponivel and linux)) return null;
    buf.* = @splat(0);
    if (Va.hwva_test_headers(buf, buf.len) == 0) return null;
    return std.mem.sliceTo(buf, 0);
}

// --- O caminho pela placa: cudagl.c ------------------------------------------------------

const G = opaque {};

const Cg = if (disponivel) struct {
    extern fn cudagl_open() ?*G;
    extern fn cudagl_close(g: *G) void;
    extern fn cudagl_alloc(g: *G, width_bytes: c_int, height: c_int, pitch: *c_int) u64;
    extern fn cudagl_free(g: *G, ptr: u64) void;
    extern fn cudagl_host_to_dev(g: *G, src: [*]const u8, src_pitch: c_int, dst: u64, dst_pitch: c_int, width_bytes: c_int, height: c_int) c_int;
    extern fn cudagl_dev_to_host(g: *G, src: u64, src_pitch: c_int, dst: [*]u8, dst_pitch: c_int, width_bytes: c_int, height: c_int) c_int;
    extern fn cudagl_scale(g: *G, src: u64, src_pitch: c_int, cx: c_int, cy: c_int, cw: c_int, ch: c_int, dst: u64, dst_pitch: c_int, ow: c_int, oh: c_int) c_int;
} else struct {};

/// Memória da placa da NVIDIA (o contexto primário, o mesmo do NVENC): a tela capturada
/// pela CPU sobe inteira, é reduzida lá por um kernel (cuda_scale.c) e o NVENC lê dali.
/// Reduzir 1440p para 1080p na CPU custava mais que codificar.
pub const Cuda = struct {
    g: *G,
    cheia: u64 = 0,
    cheia_pitch: u32 = 0,
    cheia_w: u32 = 0,
    cheia_h: u32 = 0,
    saida: u64 = 0,
    saida_pitch: u32 = 0,
    saida_w: u32 = 0,
    saida_h: u32 = 0,

    pub fn abre() ?Cuda {
        if (comptime !disponivel) return null;
        return .{ .g = Cg.cudagl_open() orelse return null };
    }

    pub fn fecha(c: *Cuda) void {
        if (comptime !disponivel) return;
        if (c.cheia != 0) Cg.cudagl_free(c.g, c.cheia);
        if (c.saida != 0) Cg.cudagl_free(c.g, c.saida);
        Cg.cudagl_close(c.g);
    }

    fn garante(c: *Cuda, ptr: *u64, pitch: *u32, cw: *u32, ch: *u32, w: u32, h: u32) bool {
        if (ptr.* != 0 and cw.* == w and ch.* == h) return true;
        if (ptr.* != 0) Cg.cudagl_free(c.g, ptr.*);
        var p: c_int = 0;
        ptr.* = Cg.cudagl_alloc(c.g, @intCast(w * 4), @intCast(h), &p);
        pitch.* = @intCast(@max(p, 0));
        cw.* = w;
        ch.* = h;
        return ptr.* != 0;
    }

    /// Sobe `px` (w×h, `passo` bytes por linha, 4 por pixel) e reduz para ow×oh. O
    /// ponteiro e o pitch do resultado, ou null.
    pub fn reduz(c: *Cuda, px: []const u8, w: u32, h: u32, passo: u32, ow: u32, oh: u32) ?struct { dev: u64, pitch: u32 } {
        if (comptime !disponivel) return null;
        if (px.len < @as(usize, passo) * (h - 1) + @as(usize, w) * 4) return null;
        if (!c.garante(&c.cheia, &c.cheia_pitch, &c.cheia_w, &c.cheia_h, w, h)) return null;
        if (!c.garante(&c.saida, &c.saida_pitch, &c.saida_w, &c.saida_h, ow, oh)) return null;
        if (Cg.cudagl_host_to_dev(c.g, px.ptr, @intCast(passo), c.cheia, @intCast(c.cheia_pitch), @intCast(w * 4), @intCast(h)) != 0) return null;
        if (Cg.cudagl_scale(c.g, c.cheia, @intCast(c.cheia_pitch), 0, 0, @intCast(w), @intCast(h), c.saida, @intCast(c.saida_pitch), @intCast(ow), @intCast(oh)) != 0) return null;
        return .{ .dev = c.saida, .pitch = c.saida_pitch };
    }

    /// Traz o resultado de volta (os testes conferem a redução).
    pub fn baixa(c: *Cuda, dst: []u8) bool {
        if (comptime !disponivel) return false;
        if (c.saida == 0 or dst.len < @as(usize, c.saida_w) * c.saida_h * 4) return false;
        return Cg.cudagl_dev_to_host(c.g, c.saida, @intCast(c.saida_pitch), dst.ptr, @intCast(c.saida_w * 4), @intCast(c.saida_w * 4), @intCast(c.saida_h)) == 0;
    }
};

// --- Testes --------------------------------------------------------------------------

test "hwenc: o SPS e o PPS do VA-API lidos de volta batem com o que vai para o driver" {
    var b: [256]u8 = undefined;
    if (testaCabecalhosVa(&b)) |m| {
        std.debug.print("hwva_test_headers: {s}\n", .{m});
        return error.CabecalhoErrado;
    }
}
