//! A tela que compartilhamos, do quadro da captura (BGRx, RGBx, BGRA ou RGBA, com o passo e
//! o recorte) ao I420 no tamanho da qualidade, pelo swscale do FFmpeg carregado na hora
//! (as conversões dele são em SIMD; a de core/tela_formato.zig fica para quando ele não
//! abre). Sem o módulo `c` nem o SDL: os testes carregam o mesmo FFmpeg pelo dlopen.
//!
//! E os testes da tela codificada com as qualidades de verdade: a tela de teste em 2560×1440
//! reduzida, codificada como tela (quadro-chave a cada 8 s, o texto mais nítido), empacotada,
//! montada, decodificada e comparada com o que entrou.
const std = @import("std");
const tf = @import("../core/tela_formato.zig");
const fmt = @import("../core/camera_formato.zig");

pub const Sws = opaque {};

pub const Api = struct {
    sws_getContext: *const fn (c_int, c_int, c_int, c_int, c_int, c_int, c_int, ?*anyopaque, ?*anyopaque, ?*const f64) callconv(.c) ?*Sws,
    sws_scale: *const fn (*Sws, [*]const ?[*]const u8, [*]const c_int, c_int, c_int, [*]const ?[*]u8, [*]const c_int) callconv(.c) c_int,
    sws_freeContext: *const fn (?*Sws) callconv(.c) void,
    av_get_pix_fmt: *const fn ([*:0]const u8) callconv(.c) c_int,

    pub fn fill(ctx: anytype, comptime lookup: anytype) ?Api {
        var api: Api = undefined;
        const info = @typeInfo(Api).@"struct";
        inline for (info.field_names, info.field_types) |name, T| {
            const p = lookup(ctx, name ++ "") orelse return null;
            @field(api, name) = @as(T, @ptrCast(p));
        }
        return api;
    }
};

/// SWS_BICUBIC: reduzir a tela sem borrar o texto.
const sws_bicubic: c_int = 4;

fn nome(p: tf.Pixel) [*:0]const u8 {
    return switch (p) {
        .bgrx => "bgr0",
        .rgbx => "rgb0",
        .bgra => "bgra",
        .rgba => "rgba",
    };
}

pub const Escala = struct {
    api: *const Api,
    ctx: ?*Sws = null,
    chave: [5]c_int = @splat(-1),
    yuv420: c_int,

    pub fn init(api: *const Api) Escala {
        return .{ .api = api, .yuv420 = api.av_get_pix_fmt("yuv420p") };
    }

    pub fn fecha(e: *Escala) void {
        if (e.ctx) |x| e.api.sws_freeContext(x);
        e.ctx = null;
    }

    /// `q` (já recortado) para I420 `dw`×`dh` em `dst`. false: o swscale não abriu (quem
    /// chama converte pelo caminho de core/tela_formato.zig).
    pub fn converte(e: *Escala, q: tf.Quadro, dst: []u8, dw: u32, dh: u32) bool {
        if (!q.valido() or dw < 2 or dh < 2 or dst.len < fmt.tamanhoI420(dw, dh) or e.yuv420 < 0) return false;
        const src_fmt = e.api.av_get_pix_fmt(nome(q.formato));
        if (src_fmt < 0) return false;
        const k = [5]c_int{ @intCast(q.w), @intCast(q.h), src_fmt, @intCast(dw), @intCast(dh) };
        if (e.ctx == null or !std.mem.eql(c_int, &k, &e.chave)) {
            e.fecha();
            e.ctx = e.api.sws_getContext(k[0], k[1], k[2], k[3], k[4], e.yuv420, sws_bicubic, null, null, null);
            e.chave = k;
        }
        const ctx = e.ctx orelse return false;
        const src = [4]?[*]const u8{ q.px.ptr, null, null, null };
        const src_ls = [4]c_int{ @intCast(q.passo), 0, 0, 0 };
        const p = fmt.planos(dst, dw, dh);
        const out = [4]?[*]u8{ p.y.ptr, p.u.ptr, p.v.ptr, null };
        const out_ls = [4]c_int{ @intCast(dw), @intCast(dw / 2), @intCast(dw / 2), 0 };
        return e.api.sws_scale(ctx, &src, &src_ls, 0, @intCast(q.h), &out, &out_ls) > 0;
    }
};

// --- Testes ----------------------------------------------------------------------

const t = std.testing;
const ffc = @import("ffmpeg_codifica.zig");
const ffv = @import("ffmpeg_video.zig");
const rtp = @import("../core/video_rtp.zig");
const envio = @import("../core/video_envio.zig");

/// O que voltou: empacota, monta e decodifica cada quadro, e guarda o último em RGBA.
const Volta = struct {
    gpa: std.mem.Allocator,
    dec: *ffv.Decoder,
    m: rtp.Montador,
    pedacos: envio.Pedacos = .{},
    seq: u16 = 100,
    ts: u32 = 0,
    saiu: u32 = 0,
    chaves: u32 = 0,
    imagens: u32 = 0,
    w: u32 = 0,
    h: u32 = 0,

    pub fn pacote(v: *Volta, dados: []const u8, chave: bool) void {
        v.saiu += 1;
        if (chave) v.chaves += 1;
        envio.empacota(v.gpa, .h264, dados, envio.max_carga, 0, &v.pedacos) catch @panic("empacota");
        for (0..v.pedacos.lista.items.len) |i| {
            v.m.push(.{ .seq = v.seq, .ts = v.ts, .marker = v.pedacos.lista.items[i].marker, .dados = v.pedacos.carga(i) }, 0, v);
            v.seq +%= 1;
        }
        v.ts +%= 3000;
    }

    pub fn quadro(v: *Volta, q: []const u8, _: u32) void {
        if (v.dec.decode(q) catch false) {
            v.imagens += 1;
            const s = v.dec.size();
            v.w = s[0];
            v.h = s[1];
        }
    }

    pub fn perda(_: *Volta) void {}
};

fn telaCodificada(q: tf.Qualidade) !void {
    var libs = ffc.Libs.abre() orelse return error.SkipZigTest;
    defer libs.fecha();
    const capi = ffc.Api.fill(&libs, ffc.Libs.lookup) orelse return error.SkipZigTest;
    const dapi = ffv.Api.fill(&libs, ffc.Libs.lookup) orelse return error.SkipZigTest;
    const sapi = Api.fill(&libs, ffc.Libs.lookup) orelse return error.SkipZigTest;
    const gpa = t.allocator;
    const sw = 2560;
    const sh = 1440;
    const o = tf.tamanhoSaida(sw, sh, q);
    const dw: u32 = o[0];
    const dh: u32 = o[1];
    try t.expectEqual(@as(u32, q.largura()), dw);
    var cod = ffc.Codificador.abre(&capi, .{ .codec = .h264, .w = dw, .h = dh, .fps = q.qps(), .taxa = tf.taxa(dw, dh, q.qps()), .hw = false, .tela = true }) catch |e| switch (e) {
        error.SemCodificador => return error.SkipZigTest,
        else => return e,
    };
    defer cod.fecha();
    var dec = try ffv.Decoder.open(&dapi, gpa, .h264, .{ .hw = false });
    defer dec.close();
    var v: Volta = .{ .gpa = gpa, .dec = &dec, .m = rtp.Montador.init(gpa, .h264) };
    defer {
        v.m.deinit();
        v.pedacos.deinit(gpa);
    }
    const tela = try gpa.alloc(u8, sw * sh * 4);
    defer gpa.free(tela);
    const yuv = try gpa.alloc(u8, fmt.tamanhoI420(dw, dh));
    defer gpa.free(yuv);
    const zig = try gpa.alloc(u8, fmt.tamanhoI420(dw, dh));
    defer gpa.free(zig);
    var cv = tf.Conversor.init(gpa);
    defer cv.deinit();
    var esc = Escala.init(&sapi);
    defer esc.fecha();
    const n = 6;
    for (0..n) |i| {
        tf.padraoTela(tela, sw, sh, sw * 4, @intCast(i), @intCast(i * 1000 / q.qps()));
        const quadro: tf.Quadro = .{ .px = tela, .w = sw, .h = sh, .passo = sw * 4, .formato = .bgrx };
        // O swscale e a conversão daqui dão quase a mesma imagem.
        try t.expect(esc.converte(quadro, yuv, dw, dh));
        try cv.converte(quadro, zig, dw, dh);
        var dif: u64 = 0;
        for (yuv[0 .. dw * dh], zig[0 .. dw * dh]) |a, b| dif += @abs(@as(i32, a) - b);
        try t.expect(dif / (dw * dh) < 6);
        try cod.codifica(yuv, i == 0 or i == n / 2, &v);
    }
    try t.expectEqual(@as(u32, n), v.saiu);
    try t.expect(v.chaves >= 2);
    try t.expectEqual(@as(u32, n), v.imagens);
    try t.expectEqual(dw, v.w);
    try t.expectEqual(dh, v.h);
    // A última imagem que voltou é a que entrou (o texto não virou borrão).
    const rgba = try gpa.alloc(u8, ffv.rgbaSize(dw, dh));
    defer gpa.free(rgba);
    try t.expect(dec.toRgba(rgba, dw, dh));
    const esperado = try gpa.alloc(u8, @as(usize, dw) * dh * 4);
    defer gpa.free(esperado);
    fmt.i420ParaRgba(yuv, dw, dh, esperado, dw, dh);
    var dif: u64 = 0;
    for (0..@as(usize, dw) * dh) |k| dif += @abs(@as(i32, rgba[k * 4 + 1]) - esperado[k * 4 + 1]);
    try t.expect(dif / (@as(u64, dw) * dh) < 8);
}

test "tela codificada: 720p 30 da tela de teste em 2560×1440, de ida e volta" {
    try telaCodificada(.{ .res = .p720 });
}

test "tela codificada: 1080p 60 da tela de teste em 2560×1440, de ida e volta" {
    try telaCodificada(.{ .res = .p1080, .qps_ = 60 });
}

test "tela codificada: 1440p 15 (sem Nitro, o tamanho da tela) de ida e volta" {
    try telaCodificada(.{ .res = .p1440, .qps_ = 15 });
}
