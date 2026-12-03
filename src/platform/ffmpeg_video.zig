//! Decodifica o vídeo das calls e das transmissões com o FFmpeg do sistema, carregado em
//! tempo de execução (platform/ffmpeg.zig acha as bibliotecas e preenche `Api`). Sem o
//! módulo `c` nem o SDL: os testes carregam as mesmas bibliotecas pelo dlopen e decodificam
//! as amostras de core/video_amostras.zig de verdade.
//!
//! Cada quadro chega inteiro (core/video_rtp.zig montou, o DAVE já saiu) e vai num pacote
//! sem contêiner nenhum: H.264 em Annex B, VP8 como veio, AV1 como OBUs com tamanho (ver
//! `video_rtp.av1ParaDecodificar`). Decodificadores com pouca espera (fatias em vez de
//! quadros em paralelo, um quadro de atraso no dav1d): numa call, chegar tarde é pior que
//! gastar um pouco mais.
//!
//! Hardware: com a opção ligada, H.264 e VP8 tentam o VA-API (Linux) ou o D3D11VA/DXVA2
//! (Windows). O dispositivo vai no campo `hw_device_ctx` do AVCodecContext, que fica no
//! byte 560 nas três versões que o app conhece (libavcodec 61, 62 e 63, conferido nos
//! cabeçalhos de cada uma); outra versão fica no software. Sem o dispositivo, ou se o
//! FFmpeg recusar o formato, o próprio FFmpeg cai no software. O AV1 vai sempre pelo
//! dav1d (ou libaom): o decodificador "av1" do FFmpeg só funciona com hardware.
const std = @import("std");
const builtin = @import("builtin");
const rtp = @import("../core/video_rtp.zig");

pub const Frame = opaque {};
pub const Packet = opaque {};
pub const CodecCtx = opaque {};
pub const Codec = opaque {};
pub const Sws = opaque {};
pub const BufferRef = opaque {};

const err_again: c_int = -11;
const sws_bilinear: c_int = 2;
/// AV_INPUT_BUFFER_PADDING_SIZE: o decodificador lê um pouco além do fim.
const padding = 64;
/// libavcodec com o `hw_device_ctx` no byte 560 (conferido nos cabeçalhos).
const hw_offset: usize = 560;
const hw_versions = [_]c_uint{ 61, 62, 63 };

/// As funções do FFmpeg que o vídeo das calls usa (o nome do campo é o símbolo).
pub const Api = struct {
    avcodec_version: *const fn () callconv(.c) c_uint,
    av_frame_alloc: *const fn () callconv(.c) ?*Frame,
    av_frame_free: *const fn (*?*Frame) callconv(.c) void,
    av_frame_unref: *const fn (*Frame) callconv(.c) void,
    av_packet_alloc: *const fn () callconv(.c) ?*Packet,
    av_packet_free: *const fn (*?*Packet) callconv(.c) void,
    avcodec_find_decoder_by_name: *const fn ([*:0]const u8) callconv(.c) ?*const Codec,
    avcodec_alloc_context3: *const fn (?*const Codec) callconv(.c) ?*CodecCtx,
    avcodec_free_context: *const fn (*?*CodecCtx) callconv(.c) void,
    avcodec_open2: *const fn (*CodecCtx, ?*const Codec, ?*anyopaque) callconv(.c) c_int,
    avcodec_send_packet: *const fn (*CodecCtx, ?*const Packet) callconv(.c) c_int,
    avcodec_receive_frame: *const fn (*CodecCtx, *Frame) callconv(.c) c_int,
    avcodec_flush_buffers: *const fn (*CodecCtx) callconv(.c) void,
    av_opt_set: *const fn (*anyopaque, [*:0]const u8, [*:0]const u8, c_int) callconv(.c) c_int,
    av_opt_set_int: *const fn (*anyopaque, [*:0]const u8, i64, c_int) callconv(.c) c_int,
    av_get_pix_fmt: *const fn ([*:0]const u8) callconv(.c) c_int,
    av_hwdevice_find_type_by_name: *const fn ([*:0]const u8) callconv(.c) c_int,
    av_hwdevice_ctx_create: *const fn (*?*BufferRef, c_int, ?[*:0]const u8, ?*anyopaque, c_int) callconv(.c) c_int,
    av_buffer_ref: *const fn (*BufferRef) callconv(.c) ?*BufferRef,
    av_buffer_unref: *const fn (*?*BufferRef) callconv(.c) void,
    av_hwframe_transfer_data: *const fn (*Frame, *const Frame, c_int) callconv(.c) c_int,
    sws_getContext: *const fn (c_int, c_int, c_int, c_int, c_int, c_int, c_int, ?*anyopaque, ?*anyopaque, ?*const f64) callconv(.c) ?*Sws,
    sws_scale: *const fn (*Sws, [*]const ?[*]const u8, [*]const c_int, c_int, c_int, [*]const ?[*]u8, [*]const c_int) callconv(.c) c_int,
    sws_freeContext: *const fn (?*Sws) callconv(.c) void,

    /// Preenche pelo `lookup(ctx, nome) ?*anyopaque` de quem carregou as bibliotecas.
    /// null: faltou alguma função (FFmpeg velho ou cortado).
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

/// Os decodificadores de cada codec, na ordem em que são tentados.
pub fn nomes(codec: rtp.Codec) []const [:0]const u8 {
    return switch (codec) {
        .h264 => &.{"h264"},
        .vp8 => &.{ "vp8", "libvpx" },
        .av1 => &.{ "libdav1d", "libaom-av1" },
    };
}

fn acha(api: *const Api, codec: rtp.Codec) ?*const Codec {
    for (nomes(codec)) |n| if (api.avcodec_find_decoder_by_name(n.ptr)) |c| return c;
    return null;
}

/// O que dá para decodificar com este FFmpeg.
pub fn oferta(api: *const Api) struct { h264: bool, vp8: bool, av1: bool } {
    return .{ .h264 = acha(api, .h264) != null, .vp8 = acha(api, .vp8) != null, .av1 = acha(api, .av1) != null };
}

fn field(comptime T: type, p: anytype, off: usize) *T {
    return @ptrFromInt(@intFromPtr(p) + off);
}

// AVFrame e AVPacket: os mesmos deslocamentos nas três versões (conferidos).
fn frameData(f: *Frame) *[8]?[*]u8 {
    return field([8]?[*]u8, f, 0);
}
fn frameLinesize(f: *Frame) *[8]c_int {
    return field([8]c_int, f, 64);
}
fn frameWidth(f: *Frame) c_int {
    return field(c_int, f, 104).*;
}
fn frameHeight(f: *Frame) c_int {
    return field(c_int, f, 108).*;
}
fn frameFormat(f: *Frame) c_int {
    return field(c_int, f, 116).*;
}
fn setPacket(p: *Packet, data: ?[*]u8, size: c_int) void {
    field(?[*]u8, p, 24).* = data;
    field(c_int, p, 32).* = size;
}

pub const Opcoes = struct {
    hw: bool = true,
    /// Threads de fatia (0 = o FFmpeg escolhe).
    threads: u8 = 2,
};

pub const Decoder = struct {
    api: *const Api,
    gpa: std.mem.Allocator,
    codec: rtp.Codec,
    ctx: *CodecCtx,
    frame: *Frame,
    /// Onde o próximo quadro chega: o avcodec_receive_frame esvazia o quadro que recebe
    /// mesmo quando não tem nada novo, e a última imagem precisa ficar.
    tmp: *Frame,
    /// O quadro do hardware trazido para a memória (NV12 em geral).
    sw: *Frame,
    pkt: *Packet,
    hw: ?*BufferRef = null,
    hw_fmt: c_int = -1,
    rgba_fmt: c_int,
    sws: ?*Sws = null,
    sws_key: [5]c_int = @splat(0),
    /// O quadro com a folga no fim (e o AV1 já arrumado).
    buf: std.ArrayList(u8) = .empty,
    av1: std.ArrayList(u8) = .empty,
    /// O último quadro decodificado está em `frame` (ou em `sw`, se veio do hardware).
    tem: bool = false,
    no_hw: bool = false,

    pub fn open(api: *const Api, gpa: std.mem.Allocator, codec: rtp.Codec, opts: Opcoes) !Decoder {
        const cd = acha(api, codec) orelse return error.SemDecodificador;
        const rgba = api.av_get_pix_fmt("rgba");
        if (rgba < 0) return error.SemRgba;
        var ctx: ?*CodecCtx = api.avcodec_alloc_context3(cd) orelse return error.NoMem;
        errdefer api.avcodec_free_context(&ctx);
        _ = api.av_opt_set(ctx.?, "flags", "+low_delay", 0);
        // Fatias, não quadros em paralelo: quadros em paralelo atrasam um quadro por thread.
        _ = api.av_opt_set(ctx.?, "thread_type", "slice", 0);
        _ = api.av_opt_set_int(ctx.?, "threads", opts.threads, 0);
        // dav1d: um quadro de atraso no máximo (o padrão espera vários). Opção dele (1 = dos filhos).
        if (codec == .av1) _ = api.av_opt_set_int(ctx.?, "max_frame_delay", 1, 1);
        var d: Decoder = .{ .api = api, .gpa = gpa, .codec = codec, .ctx = ctx.?, .frame = undefined, .tmp = undefined, .sw = undefined, .pkt = undefined, .rgba_fmt = rgba };
        if (opts.hw and codec != .av1) d.abreHw();
        if (api.avcodec_open2(ctx.?, cd, null) < 0) {
            if (d.hw != null) api.av_buffer_unref(&d.hw);
            return error.Codec;
        }
        var fr: ?*Frame = api.av_frame_alloc() orelse return error.NoMem;
        errdefer api.av_frame_free(&fr);
        var tmp: ?*Frame = api.av_frame_alloc() orelse return error.NoMem;
        errdefer api.av_frame_free(&tmp);
        var sw: ?*Frame = api.av_frame_alloc() orelse return error.NoMem;
        errdefer api.av_frame_free(&sw);
        const pkt = api.av_packet_alloc() orelse return error.NoMem;
        d.frame = fr.?;
        d.tmp = tmp.?;
        d.sw = sw.?;
        d.pkt = pkt;
        return d;
    }

    /// O dispositivo de hardware no contexto, antes de abrir (só nas versões conferidas).
    fn abreHw(d: *Decoder) void {
        const api = d.api;
        if (std.mem.indexOfScalar(c_uint, &hw_versions, api.avcodec_version() >> 16) == null) return;
        const Tentativa = struct { tipo: [:0]const u8, fmt: [:0]const u8 };
        const tentativas: []const Tentativa = if (builtin.os.tag == .windows)
            &.{ .{ .tipo = "d3d11va", .fmt = "d3d11" }, .{ .tipo = "dxva2", .fmt = "dxva2_vld" } }
        else
            &.{.{ .tipo = "vaapi", .fmt = "vaapi" }};
        for (tentativas) |tent| {
            const tipo = api.av_hwdevice_find_type_by_name(tent.tipo.ptr);
            if (tipo <= 0) continue;
            var dev: ?*BufferRef = null;
            if (api.av_hwdevice_ctx_create(&dev, tipo, null, null, 0) < 0 or dev == null) continue;
            const ref = api.av_buffer_ref(dev.?) orelse {
                api.av_buffer_unref(&dev);
                continue;
            };
            field(?*BufferRef, d.ctx, hw_offset).* = ref;
            d.hw = dev;
            d.hw_fmt = api.av_get_pix_fmt(tent.fmt.ptr);
            return;
        }
    }

    pub fn close(d: *Decoder) void {
        const api = d.api;
        var ctx: ?*CodecCtx = d.ctx;
        api.avcodec_free_context(&ctx);
        if (d.hw != null) api.av_buffer_unref(&d.hw);
        var f: ?*Frame = d.frame;
        api.av_frame_free(&f);
        var tmp: ?*Frame = d.tmp;
        api.av_frame_free(&tmp);
        var sw: ?*Frame = d.sw;
        api.av_frame_free(&sw);
        var p: ?*Packet = d.pkt;
        api.av_packet_free(&p);
        if (d.sws) |s| api.sws_freeContext(s);
        d.buf.deinit(d.gpa);
        d.av1.deinit(d.gpa);
    }

    /// Esquece as referências (depois de uma perda, antes do próximo quadro-chave).
    pub fn flush(d: *Decoder) void {
        d.api.avcodec_flush_buffers(d.ctx);
        d.tem = false;
    }

    /// Um quadro inteiro. true: saiu uma imagem nova (a última fica guardada).
    pub fn decode(d: *Decoder, quadro: []const u8) !bool {
        const api = d.api;
        var src = quadro;
        if (d.codec == .av1) {
            try rtp.av1ParaDecodificar(d.gpa, quadro, &d.av1);
            src = d.av1.items;
        }
        if (src.len == 0 or src.len > rtp.max_quadro) return false;
        d.buf.clearRetainingCapacity();
        try d.buf.ensureTotalCapacity(d.gpa, src.len + padding);
        d.buf.appendSliceAssumeCapacity(src);
        d.buf.appendNTimesAssumeCapacity(0, padding);
        setPacket(d.pkt, d.buf.items.ptr, @intCast(src.len));
        const rc = api.avcodec_send_packet(d.ctx, d.pkt);
        setPacket(d.pkt, null, 0);
        var nova = false;
        while (api.avcodec_receive_frame(d.ctx, d.tmp) == 0) {
            std.mem.swap(*Frame, &d.frame, &d.tmp);
            nova = true;
        }
        if (rc < 0 and rc != err_again) return error.Decodificar;
        if (!nova) return false;
        // Do hardware: traz para a memória antes de converter.
        if (d.hw_fmt >= 0 and frameFormat(d.frame) == d.hw_fmt) {
            api.av_frame_unref(d.sw);
            if (api.av_hwframe_transfer_data(d.sw, d.frame, 0) < 0) return false;
        } else d.no_hw = true;
        d.tem = true;
        return true;
    }

    fn atual(d: *Decoder) *Frame {
        return if (d.hw_fmt >= 0 and frameFormat(d.frame) == d.hw_fmt) d.sw else d.frame;
    }

    /// O tamanho da última imagem.
    pub fn size(d: *Decoder) [2]u32 {
        if (!d.tem) return .{ 0, 0 };
        const f = d.atual();
        return .{ @intCast(@max(0, frameWidth(f))), @intCast(@max(0, frameHeight(f))) };
    }

    /// A imagem passou pelo hardware?
    pub fn noHardware(d: *const Decoder) bool {
        return d.hw != null and !d.no_hw;
    }

    /// A última imagem em RGBA, reduzida (ou aumentada) para w×h. `dst` precisa de
    /// `rgbaSize(w, h)` bytes (o swscale escreve um pouco além do fim da linha).
    pub fn toRgba(d: *Decoder, dst: []u8, w: u32, h: u32) bool {
        if (!d.tem or dst.len < rgbaSize(w, h) or w == 0 or h == 0) return false;
        const api = d.api;
        const f = d.atual();
        const key = [5]c_int{ frameWidth(f), frameHeight(f), frameFormat(f), @intCast(w), @intCast(h) };
        if (key[0] <= 0 or key[1] <= 0 or key[0] > 8192 or key[1] > 8192) return false;
        if (d.sws == null or !std.mem.eql(c_int, &key, &d.sws_key)) {
            if (d.sws) |s| api.sws_freeContext(s);
            d.sws = api.sws_getContext(key[0], key[1], key[2], key[3], key[4], d.rgba_fmt, sws_bilinear, null, null, null);
            d.sws_key = key;
        }
        const s = d.sws orelse return false;
        const planes: [4]?[*]u8 = .{ dst.ptr, null, null, null };
        const strides: [4]c_int = .{ @intCast(w * 4), 0, 0, 0 };
        const src: *const [8]?[*]const u8 = @ptrCast(frameData(f));
        return api.sws_scale(s, src, frameLinesize(f), 0, key[1], &planes, &strides) > 0;
    }
};

/// Bytes de uma imagem RGBA w×h com a folga que o swscale pede.
pub fn rgbaSize(w: u32, h: u32) usize {
    return @as(usize, w) * h * 4 + 256;
}

/// O maior w×h que cabe em `box_w`×`box_h` sem distorcer (e sem passar do original).
pub fn caber(src_w: u32, src_h: u32, box_w: u32, box_h: u32) [2]u32 {
    if (src_w == 0 or src_h == 0 or box_w == 0 or box_h == 0) return .{ 0, 0 };
    const k = @min(@min(@as(f64, @floatFromInt(box_w)) / @as(f64, @floatFromInt(src_w)), @as(f64, @floatFromInt(box_h)) / @as(f64, @floatFromInt(src_h))), 1.0);
    // Par: o swscale e os formatos 4:2:0 gostam.
    const w: u32 = @max(2, @as(u32, @intFromFloat(@as(f64, @floatFromInt(src_w)) * k)) & ~@as(u32, 1));
    const h: u32 = @max(2, @as(u32, @intFromFloat(@as(f64, @floatFromInt(src_h)) * k)) & ~@as(u32, 1));
    return .{ w, h };
}

// --- Testes ----------------------------------------------------------------------

const t = std.testing;
const amostras = @import("../core/video_amostras.zig");

test "vídeo: caber reduz sem distorcer e nunca aumenta" {
    try t.expectEqual([2]u32{ 640, 360 }, caber(1280, 720, 640, 640));
    try t.expectEqual([2]u32{ 320, 180 }, caber(320, 180, 1920, 1080));
    try t.expectEqual([2]u32{ 0, 0 }, caber(0, 180, 100, 100));
    const r = caber(1921, 1081, 101, 1000);
    try t.expect(r[0] % 2 == 0 and r[1] % 2 == 0 and r[0] <= 101);
}

/// As bibliotecas do sistema pelo dlopen (só no Linux; sem elas, o teste é pulado).
const Libs = struct {
    libs: [3]std.DynLib = undefined,
    n: usize = 0,

    fn abre() ?Libs {
        if (comptime builtin.os.tag != .linux) return null;
        const sets = [_][3][:0]const u8{
            .{ "libavutil.so.61", "libswscale.so.10", "libavcodec.so.63" },
            .{ "libavutil.so.60", "libswscale.so.9", "libavcodec.so.62" },
            .{ "libavutil.so.59", "libswscale.so.8", "libavcodec.so.61" },
        };
        for (sets) |s| {
            var l: Libs = .{};
            for (s) |name| {
                l.libs[l.n] = std.DynLib.openZ(name.ptr) catch break;
                l.n += 1;
            }
            if (l.n == 3) return l;
            l.fecha();
        }
        return null;
    }

    fn fecha(l: *Libs) void {
        for (l.libs[0..l.n]) |*x| x.close();
        l.n = 0;
    }

    fn lookup(l: *Libs, name: [:0]const u8) ?*anyopaque {
        for (l.libs[0..l.n]) |*x| if (x.lookup(*anyopaque, name)) |p| return p;
        return null;
    }
};

/// Recebe os quadros montados e decodifica cada um.
const Decodifica = struct {
    dec: *Decoder,
    codec: rtp.Codec,
    quadros: u32 = 0,
    imagens: u32 = 0,
    chaves: u32 = 0,
    perdas: u32 = 0,
    w: u32 = 0,
    h: u32 = 0,

    pub fn quadro(s: *Decodifica, q: []const u8, ts: u32) void {
        _ = ts;
        s.quadros += 1;
        if (rtp.ehChave(s.codec, q)) s.chaves += 1;
        if (s.dec.decode(q) catch false) {
            s.imagens += 1;
            const sz = s.dec.size();
            s.w = sz[0];
            s.h = sz[1];
        }
    }

    pub fn perda(s: *Decodifica) void {
        s.perdas += 1;
    }
};

/// Amostra → pacotes RTP feitos à mão → montador → FFmpeg: quantos quadros e de que tamanho.
fn ida(codec: rtp.Codec, dados: []const u8, quadros: u32, w: u32, h: u32, embaralha: bool) !void {
    var libs = Libs.abre() orelse return error.SkipZigTest;
    defer libs.fecha();
    const api = Api.fill(&libs, Libs.lookup) orelse return error.SkipZigTest;
    if (!oferta(&api).h264 and codec == .h264) return error.SkipZigTest;
    if (codec == .av1 and !oferta(&api).av1) return error.SkipZigTest;
    if (codec == .vp8 and !oferta(&api).vp8) return error.SkipZigTest;
    const gpa = t.allocator;
    var dec = try Decoder.open(&api, gpa, codec, .{ .hw = false });
    defer dec.close();
    var s: Decodifica = .{ .dec = &dec, .codec = codec };
    var m = rtp.Montador.init(gpa, codec);
    defer m.deinit();
    var pacotes: std.ArrayList(amostras.Pacote) = .empty;
    defer amostras.liberaPacotes(gpa, &pacotes);
    try amostras.empacotaTudo(gpa, codec, dados, 900, 65500, &pacotes);
    // Fora de ordem: troca pares vizinhos (o montador espera e arruma). O primeiro pacote
    // fica: chegando depois do segundo, ele seria de antes do começo e iria fora.
    if (embaralha) {
        var i: usize = 2;
        while (i + 1 < pacotes.items.len) : (i += 3) std.mem.swap(amostras.Pacote, &pacotes.items[i], &pacotes.items[i + 1]);
    }
    for (pacotes.items) |p| m.push(.{ .seq = p.seq, .ts = p.ts, .marker = p.marker, .dados = p.dados }, 0, &s);
    try t.expectEqual(@as(u32, 0), s.perdas);
    try t.expectEqual(quadros, s.quadros);
    try t.expect(s.chaves >= 1);
    // O dav1d com um quadro de atraso ainda entrega todos até o último (menos no máximo um).
    try t.expect(s.imagens + 1 >= quadros);
    try t.expectEqual(w, s.w);
    try t.expectEqual(h, s.h);
    // E vira RGBA no tamanho pedido.
    const out = caber(s.w, s.h, 64, 64);
    const px = try gpa.alloc(u8, rgbaSize(out[0], out[1]));
    defer gpa.free(px);
    try t.expect(dec.toRgba(px, out[0], out[1]));
}

test "vídeo decodificado: H.264 da amostra pelo RTP (STAP-A, FU-A) e pelo FFmpeg" {
    try ida(.h264, amostras.camera_h264, 20, 320, 180, false);
}

test "vídeo decodificado: H.264 fora de ordem sai igual" {
    try ida(.h264, amostras.camera_h264, 20, 320, 180, true);
}

test "vídeo decodificado: VP8 da amostra pelo RTP e pelo FFmpeg" {
    try ida(.vp8, amostras.tela_vp8, 20, 640, 360, false);
}

test "vídeo decodificado: AV1 da amostra pelo RTP (OBUs sem tamanho) e pelo FFmpeg" {
    try ida(.av1, amostras.teste_av1, 6, 160, 90, false);
}
