//! Codifica a nossa câmera com o FFmpeg do sistema, carregado em tempo de execução
//! (platform/ffmpeg.zig acha as bibliotecas e preenche `Api`). Sem o módulo `c` nem o SDL:
//! os testes carregam o mesmo FFmpeg pelo dlopen, codificam o padrão de teste de verdade e
//! decodificam de volta.
//!
//! A ordem: com a placa de vídeo ligada nas Configurações, H.264 por hardware (VA-API,
//! NVENC e Quick Sync no Linux; Media Foundation, NVENC, Quick Sync e AMF no Windows);
//! depois o libopenh264 ou o libx264; o VP8 vai pelo libvpx. Um codificador que existe no
//! FFmpeg mas não abre (sem a placa, sem o driver) cai para o próximo.
//!
//! Tudo com pouca espera: sem quadros B, perfil Baseline restrito no H.264 (o mesmo que o
//! WebRTC manda), taxa quase constante (a taxa máxima e um buffer de meio segundo), um
//! quadro-chave a cada 4 s e quando pedirem (PLI, alguém entrando, perda). O H.264 sai em
//! Annex B, com o SPS e o PPS em todo quadro-chave (quem entra no meio só decodifica a
//! partir de um assim): pedido a cada codificador que tem a opção, e o que já faz sozinho
//! sem o cabeçalho global (que nunca pedimos) fica como está; o que escapar,
//! net/video_envia.zig completa com os guardados (core/h264_sps.zig `Cabecalhos`). O VP8,
//! como o libvpx entrega.
//!
//! Campos lidos e escritos direto (os mesmos deslocamentos nas libavcodec 61, 62 e 63,
//! conferidos nos cabeçalhos de cada uma): no AVFrame, os planos, o tamanho, o formato e o
//! pts; o pict_type fica no byte 124 na libavutil 59 e no 120 nas 60 e 61. No
//! AVCodecContext, o hw_frames_ctx do VA-API (byte 552). No AVHWFramesContext, o formato, o
//! formato da memória, o tamanho e a reserva de quadros. O resto vai por AVOptions.
//!
//! A tela que compartilhamos (`tela`) vai pelos mesmos codificadores, com o quadro-chave a
//! cada 3 s (core/tela_formato.zig `chave_s`) e o que cada um tem para conteúdo de tela:
//! menos filtro de bloco no x264 (o texto fica nítido), o modo de tela do libvpx e o
//! cenário de área de trabalho remota do Media Foundation.
//!
//! E o MJPEG das câmeras (`Mjpeg`): o decodificador do próprio FFmpeg, para os planos YUV.
const std = @import("std");
const builtin = @import("builtin");
const rtp = @import("../core/video_rtp.zig");
const fmt = @import("../core/camera_formato.zig");

pub const Frame = opaque {};
pub const Packet = opaque {};
pub const CodecCtx = opaque {};
pub const Codec = opaque {};
pub const BufferRef = opaque {};

const err_again: c_int = -11;
/// AV_PICTURE_TYPE_I
const pict_i: c_int = 1;
const pkt_key: c_int = 1;
const versoes = [_]c_uint{ 61, 62, 63 };

/// As funções do FFmpeg que a câmera usa (o nome do campo é o símbolo).
pub const Api = struct {
    avcodec_version: *const fn () callconv(.c) c_uint,
    avutil_version: *const fn () callconv(.c) c_uint,
    av_frame_alloc: *const fn () callconv(.c) ?*Frame,
    av_frame_free: *const fn (*?*Frame) callconv(.c) void,
    av_frame_get_buffer: *const fn (*Frame, c_int) callconv(.c) c_int,
    av_frame_make_writable: *const fn (*Frame) callconv(.c) c_int,
    av_frame_unref: *const fn (*Frame) callconv(.c) void,
    av_packet_alloc: *const fn () callconv(.c) ?*Packet,
    av_packet_free: *const fn (*?*Packet) callconv(.c) void,
    av_packet_unref: *const fn (*Packet) callconv(.c) void,
    avcodec_find_encoder_by_name: *const fn ([*:0]const u8) callconv(.c) ?*const Codec,
    avcodec_find_decoder_by_name: *const fn ([*:0]const u8) callconv(.c) ?*const Codec,
    avcodec_alloc_context3: *const fn (?*const Codec) callconv(.c) ?*CodecCtx,
    avcodec_free_context: *const fn (*?*CodecCtx) callconv(.c) void,
    avcodec_open2: *const fn (*CodecCtx, ?*const Codec, ?*anyopaque) callconv(.c) c_int,
    avcodec_send_frame: *const fn (*CodecCtx, ?*const Frame) callconv(.c) c_int,
    avcodec_receive_packet: *const fn (*CodecCtx, *Packet) callconv(.c) c_int,
    avcodec_send_packet: *const fn (*CodecCtx, ?*const Packet) callconv(.c) c_int,
    avcodec_receive_frame: *const fn (*CodecCtx, *Frame) callconv(.c) c_int,
    av_opt_set: *const fn (*anyopaque, [*:0]const u8, [*:0]const u8, c_int) callconv(.c) c_int,
    av_opt_set_int: *const fn (*anyopaque, [*:0]const u8, i64, c_int) callconv(.c) c_int,
    av_get_pix_fmt: *const fn ([*:0]const u8) callconv(.c) c_int,
    av_hwdevice_find_type_by_name: *const fn ([*:0]const u8) callconv(.c) c_int,
    av_hwdevice_ctx_create: *const fn (*?*BufferRef, c_int, ?[*:0]const u8, ?*anyopaque, c_int) callconv(.c) c_int,
    av_hwframe_ctx_alloc: *const fn (*BufferRef) callconv(.c) ?*BufferRef,
    av_hwframe_ctx_init: *const fn (*BufferRef) callconv(.c) c_int,
    av_hwframe_get_buffer: *const fn (*BufferRef, *Frame, c_int) callconv(.c) c_int,
    av_hwframe_transfer_data: *const fn (*Frame, *const Frame, c_int) callconv(.c) c_int,
    av_buffer_ref: *const fn (*BufferRef) callconv(.c) ?*BufferRef,
    av_buffer_unref: *const fn (*?*BufferRef) callconv(.c) void,

    /// Preenche pelo `lookup(ctx, nome) ?*anyopaque` de quem carregou as bibliotecas.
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

fn field(comptime T: type, p: anytype, off: usize) *T {
    return @ptrFromInt(@intFromPtr(p) + off);
}

fn frameData(f: *Frame) *[8]?[*]u8 {
    return field([8]?[*]u8, f, 0);
}
fn frameLinesize(f: *Frame) *[8]c_int {
    return field([8]c_int, f, 64);
}
fn frameFormat(f: *Frame) *c_int {
    return field(c_int, f, 116);
}
fn frameW(f: *Frame) *c_int {
    return field(c_int, f, 104);
}
fn frameH(f: *Frame) *c_int {
    return field(c_int, f, 108);
}
fn framePts(f: *Frame) *i64 {
    return field(i64, f, 136);
}
fn packetData(p: *Packet) ?[*]u8 {
    return field(?[*]u8, p, 24).*;
}
fn packetSize(p: *Packet) c_int {
    return field(c_int, p, 32).*;
}
fn packetFlags(p: *Packet) c_int {
    return field(c_int, p, 40).*;
}
fn setPacket(p: *Packet, data: ?[*]u8, size: c_int) void {
    field(?[*]u8, p, 24).* = data;
    field(c_int, p, 32).* = size;
}

/// O byte do pict_type no AVFrame desta libavutil (null: versão que não conferimos).
fn pictOff(api: *const Api) ?usize {
    return switch (api.avutil_version() >> 16) {
        59 => 124,
        60, 61 => 120,
        else => null,
    };
}

// --- Quais codificadores -------------------------------------------------------------

pub const Entrada = enum { i420, nv12, vaapi };

pub const Candidato = struct { nome: [:0]const u8, hw: bool, entrada: Entrada };

/// A ordem em que os codificadores de `codec` são tentados (`hw`: a placa de vídeo vale).
/// `va_nvidia`: o VA-API daqui é o driver da NVIDIA, que só decodifica; abrir o dispositivo
/// para tentar o h264_vaapi carregaria o CUDA à toa (o NVENC vem logo depois).
pub fn candidatos(codec: rtp.Codec, hw: bool, va_nvidia: bool) []const Candidato {
    const linux_hw = [_]Candidato{
        .{ .nome = "h264_vaapi", .hw = true, .entrada = .vaapi },
        .{ .nome = "h264_nvenc", .hw = true, .entrada = .i420 },
        .{ .nome = "h264_qsv", .hw = true, .entrada = .nv12 },
    };
    const win_hw = [_]Candidato{
        .{ .nome = "h264_mf", .hw = true, .entrada = .nv12 },
        .{ .nome = "h264_nvenc", .hw = true, .entrada = .i420 },
        .{ .nome = "h264_qsv", .hw = true, .entrada = .nv12 },
        .{ .nome = "h264_amf", .hw = true, .entrada = .nv12 },
    };
    const sw = [_]Candidato{
        .{ .nome = "libopenh264", .hw = false, .entrada = .i420 },
        .{ .nome = "libx264", .hw = false, .entrada = .i420 },
    };
    const todos_linux = linux_hw ++ sw;
    const todos_win = win_hw ++ sw;
    return switch (codec) {
        .h264 => if (!hw) &sw else if (builtin.os.tag == .windows) &todos_win else if (va_nvidia) (&todos_linux)[1..] else &todos_linux,
        .vp8 => &.{.{ .nome = "libvpx", .hw = false, .entrada = .i420 }},
        .av1 => &.{},
    };
}

pub const Disponiveis = struct { h264: bool = false, vp8: bool = false };

/// O que este FFmpeg codifica (sem abrir nada: só procura os nomes).
pub fn disponiveis(api: *const Api, va_nvidia: bool) Disponiveis {
    var r: Disponiveis = .{};
    for (candidatos(.h264, true, va_nvidia)) |cd| if (api.avcodec_find_encoder_by_name(cd.nome.ptr) != null) {
        r.h264 = true;
    };
    r.vp8 = api.avcodec_find_encoder_by_name("libvpx") != null;
    return r;
}

/// O H.264 pela placa de vídeo abre neste computador? 0 = ainda não se sabe, 1 = não (cai
/// no processador), 2 = sim. Anotado pelo primeiro codificador de H.264 que abrir com a
/// placa permitida (a câmera ou a tela); a qualidade automática da tela e o aviso de
/// "pesado no processador" olham aqui.
pub var placa_h264: std.atomic.Value(u8) = .init(0);

/// `placa_h264` como opcional.
pub fn placaConhecida() ?bool {
    return switch (placa_h264.load(.acquire)) {
        1 => false,
        2 => true,
        else => null,
    };
}

/// Ainda sem saber: tenta abrir um H.264 pequeno em cada codificador da placa, só para ver
/// se algum abre, e fecha (a qualidade automática da tela precisa saber antes de escolher o
/// tamanho). Os do processador nem são tentados.
pub fn placaAbre(api: *const Api, va_nvidia: bool) bool {
    if (placaConhecida()) |k| return k;
    const o: Opcoes = .{ .codec = .h264, .w = 1280, .h = 720, .fps = 30, .taxa = 3_000_000, .hw = true, .tela = true, .va_nvidia = va_nvidia };
    for (candidatos(.h264, true, va_nvidia)) |cd| {
        if (!cd.hw) break;
        const cdc = api.avcodec_find_encoder_by_name(cd.nome.ptr) orelse continue;
        var c = Codificador.abreUm(api, cdc, cd, o) catch continue;
        c.fecha();
        std.log.info("vídeo: o H.264 pela placa abre ({s})", .{cd.nome});
        placa_h264.store(2, .release);
        return true;
    }
    std.log.info("vídeo: nenhum H.264 pela placa abriu: a tela automática vai em 720p", .{});
    placa_h264.store(1, .release);
    return false;
}

pub const Opcoes = struct {
    codec: rtp.Codec,
    w: u32,
    h: u32,
    fps: u32,
    taxa: u32,
    hw: bool = true,
    /// A tela compartilhada (não a câmera): quadro-chave mais espaçado e o texto nítido.
    tela: bool = false,
    /// O VA-API daqui é o da NVIDIA (ver `candidatos`).
    va_nvidia: bool = false,
};

pub const Erro = error{ SemCodificador, SemMemoria, NaoAbriu, Codificar };

pub const Codificador = struct {
    api: *const Api,
    ctx: *CodecCtx,
    frame: *Frame,
    hw_frame: ?*Frame = null,
    pkt: *Packet,
    hw_dev: ?*BufferRef = null,
    hw_frames: ?*BufferRef = null,
    cand: Candidato,
    o: Opcoes,
    pts: i64 = 0,
    pict: ?usize,
    /// O libx264 muda a taxa no meio (os outros abrem de novo).
    taxa_viva: bool,

    pub fn nome(c: *const Codificador) []const u8 {
        return c.cand.nome;
    }

    /// O primeiro que abrir, na ordem de `candidatos`.
    pub fn abre(api: *const Api, o: Opcoes) Erro!Codificador {
        if (o.w < 16 or o.h < 16 or o.w % 2 != 0 or o.h % 2 != 0 or o.fps == 0) return error.NaoAbriu;
        var achou = false;
        for (candidatos(o.codec, o.hw, o.va_nvidia)) |cd| {
            const cdc = api.avcodec_find_encoder_by_name(cd.nome.ptr) orelse continue;
            achou = true;
            if (abreUm(api, cdc, cd, o)) |c| {
                // Qual codificador abriu (o da placa ou o do processador), para o registro.
                std.log.info("vídeo: codificador {s} ({d}x{d}, {d} quadros/s, {d} bit/s)", .{ cd.nome, o.w, o.h, o.fps, o.taxa });
                if (o.codec == .h264 and o.hw) placa_h264.store(if (cd.hw) 2 else 1, .release);
                return c;
            } else |e| std.log.info("vídeo: o codificador {s} não abriu ({s})", .{ cd.nome, @errorName(e) });
        }
        return if (achou) error.NaoAbriu else error.SemCodificador;
    }

    fn opt(api: *const Api, ctx: *CodecCtx, k: [*:0]const u8, v: [*:0]const u8) void {
        // 1 = procura também nas opções do codificador (o preset do x264, o rc do NVENC…).
        _ = api.av_opt_set(ctx, k, v, 1);
    }

    fn abreUm(api: *const Api, cdc: *const Codec, cd: Candidato, o: Opcoes) Erro!Codificador {
        var ctx_o: ?*CodecCtx = api.avcodec_alloc_context3(cdc) orelse return error.SemMemoria;
        errdefer api.avcodec_free_context(&ctx_o);
        const ctx = ctx_o.?;
        var b: [64]u8 = undefined;
        opt(api, ctx, "video_size", std.fmt.bufPrintSentinel(&b, "{d}x{d}", .{ o.w, o.h }, 0) catch return error.NaoAbriu);
        opt(api, ctx, "pixel_format", switch (cd.entrada) {
            .i420 => "yuv420p",
            .nv12 => "nv12",
            .vaapi => "vaapi",
        });
        opt(api, ctx, "time_base", std.fmt.bufPrintSentinel(&b, "1/{d}", .{o.fps}, 0) catch return error.NaoAbriu);
        _ = api.av_opt_set_int(ctx, "b", o.taxa, 0);
        _ = api.av_opt_set_int(ctx, "maxrate", o.taxa, 0);
        _ = api.av_opt_set_int(ctx, "bufsize", o.taxa / 2, 0);
        const gop = o.fps * (if (o.tela) @import("../core/tela_formato.zig").chave_s else 4);
        _ = api.av_opt_set_int(ctx, "g", gop, 0);
        _ = api.av_opt_set_int(ctx, "bf", 0, 0);
        if (!cd.hw) _ = api.av_opt_set_int(ctx, "threads", if (o.w * o.h >= 1280 * 720) 4 else 2, 0);
        const n = cd.nome;
        if (std.mem.eql(u8, n, "libx264")) {
            opt(api, ctx, "preset", "veryfast");
            opt(api, ctx, "tune", "zerolatency");
            opt(api, ctx, "profile", "baseline");
            opt(api, ctx, "forced-idr", "1");
            // O SPS e o PPS em todo quadro-chave. Tela: o filtro de bloco mais fraco deixa as
            // letras sem borrão.
            opt(api, ctx, "x264-params", if (o.tela) "repeat-headers=1:deblock=-1,-1" else "repeat-headers=1");
        } else if (std.mem.eql(u8, n, "libopenh264")) {
            // O SPS e o PPS já vão em todo IDR (e o quadro-chave pedido é IDR).
            opt(api, ctx, "profile", "constrained_baseline");
            opt(api, ctx, "allow_skip_frames", "1");
            opt(api, ctx, "rc_mode", "bitrate");
        } else if (std.mem.eql(u8, n, "libvpx")) {
            opt(api, ctx, "deadline", "realtime");
            opt(api, ctx, "cpu-used", "8");
            opt(api, ctx, "lag-in-frames", "0");
            opt(api, ctx, "auto-alt-ref", "0");
            opt(api, ctx, "error-resilient", "default");
            opt(api, ctx, "max-intra-rate", "300");
            if (o.tela) opt(api, ctx, "screen-content-mode", "1");
        } else if (std.mem.eql(u8, n, "h264_nvenc")) {
            opt(api, ctx, "preset", "p2");
            opt(api, ctx, "tune", "ull");
            opt(api, ctx, "zerolatency", "1");
            opt(api, ctx, "rc", "cbr");
            opt(api, ctx, "delay", "0");
            opt(api, ctx, "forced-idr", "1");
            opt(api, ctx, "profile", "baseline");
            // Sem opção para o SPS e o PPS: sem o cabeçalho global, o NVENC repete os dois em
            // todo IDR sozinho.
        } else if (std.mem.eql(u8, n, "h264_qsv")) {
            opt(api, ctx, "preset", "veryfast");
            opt(api, ctx, "async_depth", "1");
            opt(api, ctx, "look_ahead", "0");
            opt(api, ctx, "forced_idr", "1");
            // Todo I é IDR (que leva o SPS), e o PPS vai em todo quadro.
            opt(api, ctx, "idr_interval", "0");
            opt(api, ctx, "repeat_pps", "1");
            opt(api, ctx, "profile", "baseline");
        } else if (std.mem.eql(u8, n, "h264_amf")) {
            opt(api, ctx, "usage", "ultralowlatency");
            opt(api, ctx, "quality", "speed");
            opt(api, ctx, "rc", "cbr");
            opt(api, ctx, "profile", "constrained_baseline");
            // O quadro-chave pedido sai IDR com o SPS e o PPS, e os periódicos também.
            opt(api, ctx, "forced_idr", "1");
            var hb: [16]u8 = undefined;
            opt(api, ctx, "header_spacing", std.fmt.bufPrintSentinel(&hb, "{d}", .{@min(gop, 1000)}, 0) catch "-1");
        } else if (std.mem.eql(u8, n, "h264_mf")) {
            // O Media Foundation não tem opção para isso: o que vier sem, o envio completa.
            opt(api, ctx, "rate_control", "cbr");
            opt(api, ctx, "scenario", if (o.tela) "display_remoting" else "video_conference");
            opt(api, ctx, "hw_encoding", "1");
        } else if (std.mem.eql(u8, n, "h264_vaapi")) {
            // Sem opção para o SPS e o PPS: sem o cabeçalho global, vão em todo IDR.
            opt(api, ctx, "rc_mode", "CBR");
            opt(api, ctx, "profile", "constrained_baseline");
            opt(api, ctx, "async_depth", "1");
        }
        var c: Codificador = .{
            .api = api,
            .ctx = ctx,
            .frame = undefined,
            .pkt = undefined,
            .cand = cd,
            .o = o,
            .pict = pictOff(api),
            .taxa_viva = std.mem.eql(u8, n, "libx264"),
        };
        if (cd.entrada == .vaapi) try c.abreVaapi();
        errdefer {
            if (c.hw_frames != null) api.av_buffer_unref(&c.hw_frames);
            if (c.hw_dev != null) api.av_buffer_unref(&c.hw_dev);
        }
        if (api.avcodec_open2(ctx, cdc, null) < 0) return error.NaoAbriu;
        var fr: ?*Frame = api.av_frame_alloc() orelse return error.SemMemoria;
        errdefer api.av_frame_free(&fr);
        frameW(fr.?).* = @intCast(o.w);
        frameH(fr.?).* = @intCast(o.h);
        frameFormat(fr.?).* = api.av_get_pix_fmt(if (cd.entrada == .i420) "yuv420p" else "nv12");
        if (frameFormat(fr.?).* < 0 or api.av_frame_get_buffer(fr.?, 0) < 0) return error.SemMemoria;
        if (cd.entrada == .vaapi) c.hw_frame = api.av_frame_alloc() orelse return error.SemMemoria;
        c.frame = fr.?;
        c.pkt = api.av_packet_alloc() orelse return error.SemMemoria;
        return c;
    }

    /// O VA-API recebe quadros que já estão na placa: o dispositivo, a reserva de quadros
    /// (NV12 na memória) e o hw_frames_ctx no contexto, antes de abrir.
    fn abreVaapi(c: *Codificador) Erro!void {
        const api = c.api;
        if (std.mem.indexOfScalar(c_uint, &versoes, api.avcodec_version() >> 16) == null) return error.NaoAbriu;
        const tipo = api.av_hwdevice_find_type_by_name("vaapi");
        if (tipo <= 0) return error.NaoAbriu;
        if (api.av_hwdevice_ctx_create(&c.hw_dev, tipo, null, null, 0) < 0 or c.hw_dev == null) return error.NaoAbriu;
        c.hw_frames = api.av_hwframe_ctx_alloc(c.hw_dev.?) orelse return error.NaoAbriu;
        // O AVHWFramesContext fica no `data` do AVBufferRef (byte 8).
        const hfc = field(*anyopaque, c.hw_frames.?, 8).*;
        field(c_int, hfc, 56).* = 8;
        field(c_int, hfc, 60).* = api.av_get_pix_fmt("vaapi");
        field(c_int, hfc, 64).* = api.av_get_pix_fmt("nv12");
        field(c_int, hfc, 68).* = @intCast(c.o.w);
        field(c_int, hfc, 72).* = @intCast(c.o.h);
        if (api.av_hwframe_ctx_init(c.hw_frames.?) < 0) return error.NaoAbriu;
        const ref = api.av_buffer_ref(c.hw_frames.?) orelse return error.NaoAbriu;
        field(?*BufferRef, c.ctx, 552).* = ref;
    }

    pub fn fecha(c: *Codificador) void {
        const api = c.api;
        var ctx: ?*CodecCtx = c.ctx;
        api.avcodec_free_context(&ctx);
        var f: ?*Frame = c.frame;
        api.av_frame_free(&f);
        if (c.hw_frame != null) api.av_frame_free(&c.hw_frame);
        var p: ?*Packet = c.pkt;
        api.av_packet_free(&p);
        if (c.hw_frames != null) api.av_buffer_unref(&c.hw_frames);
        if (c.hw_dev != null) api.av_buffer_unref(&c.hw_dev);
    }

    /// Muda a taxa. false: este codificador não muda no meio (quem chama abre de novo).
    pub fn mudaTaxa(c: *Codificador, bps: u32) bool {
        c.o.taxa = bps;
        if (!c.taxa_viva) return false;
        _ = c.api.av_opt_set_int(c.ctx, "b", bps, 0);
        _ = c.api.av_opt_set_int(c.ctx, "maxrate", bps, 0);
        _ = c.api.av_opt_set_int(c.ctx, "bufsize", bps / 2, 0);
        return true;
    }

    /// Um quadro I420 (o tamanho das opções). `sink.pacote(dados, chave)` recebe o que sair
    /// (o H.264 em Annex B, o VP8 como veio; os bytes valem só durante a chamada).
    pub fn codifica(c: *Codificador, img: []const u8, chave: bool, sink: anytype) Erro!void {
        const api = c.api;
        const w = c.o.w;
        const h = c.o.h;
        if (img.len < fmt.tamanhoI420(w, h)) return error.Codificar;
        if (api.av_frame_make_writable(c.frame) < 0) return error.Codificar;
        const data = frameData(c.frame);
        const ls = frameLinesize(c.frame);
        const p = fmt.planos(@constCast(img), w, h);
        const ly: usize = @intCast(ls[0]);
        for (0..h) |y| @memcpy(data[0].?[y * ly ..][0..w], p.y[y * w ..][0..w]);
        const cw = w / 2;
        if (c.cand.entrada == .i420) {
            const lu: usize = @intCast(ls[1]);
            const lv: usize = @intCast(ls[2]);
            for (0..h / 2) |y| {
                @memcpy(data[1].?[y * lu ..][0..cw], p.u[y * cw ..][0..cw]);
                @memcpy(data[2].?[y * lv ..][0..cw], p.v[y * cw ..][0..cw]);
            }
        } else {
            const luv: usize = @intCast(ls[1]);
            for (0..h / 2) |y| {
                const l = data[1].?[y * luv ..][0 .. cw * 2];
                for (0..cw) |x| {
                    l[x * 2] = p.u[y * cw + x];
                    l[x * 2 + 1] = p.v[y * cw + x];
                }
            }
        }
        var envia = c.frame;
        if (c.cand.entrada == .vaapi) {
            const hf = c.hw_frame.?;
            api.av_frame_unref(hf);
            if (api.av_hwframe_get_buffer(c.hw_frames.?, hf, 0) < 0) return error.Codificar;
            if (api.av_hwframe_transfer_data(hf, c.frame, 0) < 0) return error.Codificar;
            envia = hf;
        }
        framePts(envia).* = c.pts;
        c.pts += 1;
        if (c.pict) |off| field(c_int, envia, off).* = if (chave) pict_i else 0;
        const rc = api.avcodec_send_frame(c.ctx, envia);
        if (rc < 0 and rc != err_again) return error.Codificar;
        while (api.avcodec_receive_packet(c.ctx, c.pkt) == 0) {
            defer api.av_packet_unref(c.pkt);
            const dp = packetData(c.pkt) orelse continue;
            const n: usize = @intCast(@max(packetSize(c.pkt), 0));
            if (n == 0) continue;
            sink.pacote(dp[0..n], packetFlags(c.pkt) & pkt_key != 0);
        }
    }
};

// --- MJPEG das câmeras ----------------------------------------------------------------

pub const Mjpeg = struct {
    api: *const Api,
    ctx: *CodecCtx,
    frame: *Frame,
    pkt: *Packet,
    buf: std.ArrayList(u8) = .empty,
    gpa: std.mem.Allocator,
    f420: [2]c_int,
    f422: [2]c_int,
    f444: [2]c_int,

    pub fn abre(api: *const Api, gpa: std.mem.Allocator) Erro!Mjpeg {
        const cd = api.avcodec_find_decoder_by_name("mjpeg") orelse return error.SemCodificador;
        var ctx: ?*CodecCtx = api.avcodec_alloc_context3(cd) orelse return error.SemMemoria;
        errdefer api.avcodec_free_context(&ctx);
        _ = api.av_opt_set_int(ctx.?, "threads", 2, 0);
        if (api.avcodec_open2(ctx.?, cd, null) < 0) return error.NaoAbriu;
        var fr: ?*Frame = api.av_frame_alloc() orelse return error.SemMemoria;
        errdefer api.av_frame_free(&fr);
        const pkt = api.av_packet_alloc() orelse return error.SemMemoria;
        return .{
            .api = api,
            .ctx = ctx.?,
            .frame = fr.?,
            .pkt = pkt,
            .gpa = gpa,
            .f420 = .{ api.av_get_pix_fmt("yuvj420p"), api.av_get_pix_fmt("yuv420p") },
            .f422 = .{ api.av_get_pix_fmt("yuvj422p"), api.av_get_pix_fmt("yuv422p") },
            .f444 = .{ api.av_get_pix_fmt("yuvj444p"), api.av_get_pix_fmt("yuv444p") },
        };
    }

    pub fn fecha(m: *Mjpeg) void {
        var ctx: ?*CodecCtx = m.ctx;
        m.api.avcodec_free_context(&ctx);
        var f: ?*Frame = m.frame;
        m.api.av_frame_free(&f);
        var p: ?*Packet = m.pkt;
        m.api.av_packet_free(&p);
        m.buf.deinit(m.gpa);
    }

    /// Um JPEG para I420 de w×h (o tamanho que a câmera disse). false: não decodificou.
    pub fn decodifica(m: *Mjpeg, jpeg: []const u8, w: u32, h: u32, dst: []u8) bool {
        const api = m.api;
        if (jpeg.len < 4 or jpeg.len > 16 << 20) return false;
        m.buf.clearRetainingCapacity();
        m.buf.ensureTotalCapacity(m.gpa, jpeg.len + 64) catch return false;
        m.buf.appendSliceAssumeCapacity(jpeg);
        m.buf.appendNTimesAssumeCapacity(0, 64);
        setPacket(m.pkt, m.buf.items.ptr, @intCast(jpeg.len));
        const rc = api.avcodec_send_packet(m.ctx, m.pkt);
        setPacket(m.pkt, null, 0);
        if (rc < 0) return false;
        if (api.avcodec_receive_frame(m.ctx, m.frame) != 0) return false;
        defer api.av_frame_unref(m.frame);
        if (frameW(m.frame).* != @as(c_int, @intCast(w)) or frameH(m.frame).* != @as(c_int, @intCast(h))) return false;
        const f = frameFormat(m.frame).*;
        const s: [2]u1 = if (f == m.f420[0] or f == m.f420[1]) .{ 1, 1 } else if (f == m.f422[0] or f == m.f422[1]) .{ 1, 0 } else if (f == m.f444[0] or f == m.f444[1]) .{ 0, 0 } else return false;
        const d = frameData(m.frame);
        const ls = frameLinesize(m.frame);
        if (ls[0] <= 0 or ls[1] <= 0 or ls[1] != ls[2]) return false;
        const ch = if (s[1] == 1) (h + 1) / 2 else h;
        const ys: usize = @intCast(ls[0]);
        const cs: usize = @intCast(ls[1]);
        fmt.planarParaI420(d[0].?[0 .. ys * h], ys, d[1].?[0 .. cs * ch], d[2].?[0 .. cs * ch], cs, s[0], s[1], w, h, dst);
        return true;
    }
};

// --- Testes ----------------------------------------------------------------------

const t = std.testing;
const ffv = @import("ffmpeg_video.zig");
const envio = @import("../core/video_envio.zig");

/// As bibliotecas do sistema pelo dlopen (só no Linux; sem elas, o teste é pulado). Também
/// para os testes da tela (platform/ffmpeg_tela.zig).
pub const Libs = struct {
    libs: [3]std.DynLib = undefined,
    n: usize = 0,

    pub fn abre() ?Libs {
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

    pub fn fecha(l: *Libs) void {
        for (l.libs[0..l.n]) |*x| x.close();
        l.n = 0;
    }

    pub fn lookup(l: *Libs, name: [:0]const u8) ?*anyopaque {
        for (l.libs[0..l.n]) |*x| if (x.lookup(*anyopaque, name)) |p| return p;
        return null;
    }
};

/// Junta o que o codificador soltou, empacota com core/video_envio.zig, monta com
/// core/video_rtp.zig e decodifica com platform/ffmpeg_video.zig.
const Volta = struct {
    gpa: std.mem.Allocator,
    codec: rtp.Codec,
    dec: *ffv.Decoder,
    m: rtp.Montador,
    pedacos: envio.Pedacos = .{},
    seq: u16 = 65000,
    ts: u32 = 0,
    pic: u15 = 0,
    saiu: u32 = 0,
    chaves: u32 = 0,
    imagens: u32 = 0,
    perdas: u32 = 0,
    w: u32 = 0,
    h: u32 = 0,
    sps_mudou: bool = false,
    tmp: std.ArrayList(u8) = .empty,

    pub fn pacote(v: *Volta, dados: []const u8, chave: bool) void {
        v.saiu += 1;
        if (chave) v.chaves += 1;
        var q = dados;
        if (v.codec == .h264) {
            // O SPS do libx264 sem quadros B já é o que o WebRTC aceita: nada muda.
            if (@import("../core/h264_sps.zig").normaliza(v.gpa, dados, &v.tmp) catch false) {
                v.sps_mudou = true;
                q = v.tmp.items;
            }
        }
        envio.empacota(v.gpa, v.codec, q, envio.max_carga, v.pic, &v.pedacos) catch @panic("empacota");
        v.pic +%= 1;
        for (0..v.pedacos.lista.items.len) |i| {
            const x = v.pedacos.lista.items[i];
            v.m.push(.{ .seq = v.seq, .ts = v.ts, .marker = x.marker, .dados = v.pedacos.carga(i) }, 0, v);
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

    pub fn perda(v: *Volta) void {
        v.perdas += 1;
    }
};

fn idaEVolta(codec: rtp.Codec, w: u32, h: u32, quadros: u32) !void {
    var libs = Libs.abre() orelse return error.SkipZigTest;
    defer libs.fecha();
    const api = Api.fill(&libs, Libs.lookup) orelse return error.SkipZigTest;
    const dapi = ffv.Api.fill(&libs, Libs.lookup) orelse return error.SkipZigTest;
    const gpa = t.allocator;
    // Só o software no teste (a placa de vídeo daqui não entra no CI).
    var cod = Codificador.abre(&api, .{ .codec = codec, .w = w, .h = h, .fps = 30, .taxa = fmt.taxa(w, h, 30), .hw = false }) catch |e| switch (e) {
        error.SemCodificador => return error.SkipZigTest,
        else => return e,
    };
    defer cod.fecha();
    var dec = try ffv.Decoder.open(&dapi, gpa, codec, .{ .hw = false });
    defer dec.close();
    var v: Volta = .{ .gpa = gpa, .codec = codec, .dec = &dec, .m = rtp.Montador.init(gpa, codec) };
    defer {
        v.m.deinit();
        v.pedacos.deinit(gpa);
        v.tmp.deinit(gpa);
    }
    const img = try gpa.alloc(u8, fmt.tamanhoI420(w, h));
    defer gpa.free(img);
    for (0..quadros) |i| {
        fmt.padrao(img, w, h, @intCast(i));
        // Um quadro-chave pedido no meio (como um PLI).
        try cod.codifica(img, i == 0 or i == quadros / 2, &v);
    }
    try t.expectEqual(quadros, v.saiu);
    // O primeiro e o pedido no meio, pelo menos.
    try t.expect(v.chaves >= 2);
    try t.expect(!v.sps_mudou);
    try t.expectEqual(@as(u32, 0), v.perdas);
    try t.expectEqual(quadros, v.imagens);
    try t.expectEqual(w, v.w);
    try t.expectEqual(h, v.h);
    // Muda a taxa: o x264 aceita no meio; o libvpx abre de novo.
    try t.expectEqual(codec == .h264 and std.mem.eql(u8, cod.nome(), "libx264"), cod.mudaTaxa(500_000));
}

test "câmera codificada: H.264 do padrão pelo FFmpeg, pelo empacotador, pelo montador e de volta" {
    try idaEVolta(.h264, 320, 240, 12);
}

test "câmera codificada: VP8 do padrão pelo libvpx, pelo empacotador, pelo montador e de volta" {
    try idaEVolta(.vp8, 320, 240, 12);
}

test "câmera codificada: a ordem dos codificadores e o que existe" {
    try t.expectEqualStrings("libx264", candidatos(.h264, false, false)[1].nome);
    try t.expectEqual(@as(usize, 2), candidatos(.h264, false, false).len);
    try t.expect(candidatos(.h264, true, false)[0].hw);
    try t.expectEqualStrings("libvpx", candidatos(.vp8, true, false)[0].nome);
    try t.expectEqual(@as(usize, 0), candidatos(.av1, true, false).len);
    // No VA-API da NVIDIA (só decodifica), o h264_vaapi nem é tentado: o NVENC vem primeiro.
    if (builtin.os.tag == .linux) {
        try t.expectEqualStrings("h264_vaapi", candidatos(.h264, true, false)[0].nome);
        const nv = candidatos(.h264, true, true);
        try t.expectEqualStrings("h264_nvenc", nv[0].nome);
        for (nv) |cd| try t.expect(!std.mem.eql(u8, cd.nome, "h264_vaapi"));
        try t.expectEqual(candidatos(.h264, true, false).len - 1, nv.len);
    }
    try t.expectEqual(@as(usize, 2), candidatos(.h264, false, true).len);
    var libs = Libs.abre() orelse return error.SkipZigTest;
    defer libs.fecha();
    const api = Api.fill(&libs, Libs.lookup) orelse return error.SkipZigTest;
    const d = disponiveis(&api, false);
    // O FFmpeg daqui tem o libx264 e o libvpx; o do CI pode não ter, e então não exige.
    _ = d;
    try t.expect(pictOff(&api) != null);
}
