//! A cor de um quadro do FFmpeg (core/video_cor.zig), para os dois decodificadores do app:
//! o das calls (platform/ffmpeg_video.zig) e o dos vídeos das mensagens
//! (platform/ffmpeg.zig). `api` é a tabela de funções de cada um.
const cor = @import("../core/video_cor.zig");

/// Os formatos que sobem para a placa como estão (os números mudam entre as versões).
pub const Formatos = struct {
    i420: c_int,
    /// O mesmo, com a faixa cheia no nome do formato.
    i420j: c_int,
    nv12: c_int,

    pub fn acha(api: anytype) Formatos {
        return .{ .i420 = api.av_get_pix_fmt("yuv420p"), .i420j = api.av_get_pix_fmt("yuvj420p"), .nv12 = api.av_get_pix_fmt("nv12") };
    }
};

/// A cor que o decodificador anuncia. Pelas opções do AVCodecContext, e não pelos campos do
/// AVFrame: o nome é o mesmo em todas as versões, o lugar do campo não. null: uma matriz
/// que a placa não faz aqui.
fn corDe(api: anytype, ctx: *anyopaque, yuvj: bool) ?cor.Cor {
    var espaco: i64 = 2;
    var faixa: i64 = 0;
    if (api.av_opt_get_int(ctx, "colorspace", 0, &espaco) < 0) espaco = 2;
    if (api.av_opt_get_int(ctx, "color_range", 0, &faixa) < 0) faixa = 0;
    return .{ .matriz = cor.matriz(espaco) orelse return null, .cheia = cor.cheia(yuvj, faixa) };
}

/// Os planos do quadro, já conferidos, se ele pode subir para a placa como está. null: vai
/// pelo RGBA.
pub fn planos(api: anytype, f: Formatos, ctx: *anyopaque, fmt: c_int, w: c_int, h: c_int, data: *const [8]?[*]u8, passo: *const [8]c_int) ?cor.Planos {
    if (fmt < 0 or w <= 0 or h <= 0) return null;
    const formato: cor.Formato = if (fmt == f.i420 or fmt == f.i420j) .i420 else if (fmt == f.nv12) .nv12 else return null;
    const p: cor.Planos = .{
        .formato = formato,
        .cor = corDe(api, ctx, fmt == f.i420j) orelse return null,
        .w = @intCast(w),
        .h = @intCast(h),
        .data = .{ data[0], data[1], data[2] },
        .passo = .{ passo[0], passo[1], passo[2] },
    };
    return if (cor.valido(p)) p else null;
}

/// A cor para o swscale: o sws_getContext supõe a 601 limitada para tudo, e o mesmo vídeo
/// mudaria de cor ao passar da placa para o RGBA (saindo da tela cheia, por exemplo).
/// Fora dos três formatos fica como sempre foi.
pub fn corSws(api: anytype, f: Formatos, ctx: *anyopaque, fmt: c_int) cor.Cor {
    if (fmt < 0 or (fmt != f.i420 and fmt != f.i420j and fmt != f.nv12)) return .{};
    return corDe(api, ctx, fmt == f.i420j) orelse .{};
}

/// Aplica `corSws` num conversor novo.
pub fn ajustaSws(api: anytype, sws: anytype, x: cor.Cor) void {
    if (x.eql(.{})) return; // O que o sws_getContext já fez.
    // SWS_CS_ITU709 = 1, SWS_CS_ITU601 = 5; 1 << 16 é o 1 do contraste e da saturação.
    const de = api.sws_getCoefficients(if (x.matriz == .bt709) 1 else 5);
    _ = api.sws_setColorspaceDetails(sws, de, @intFromBool(x.cheia), api.sws_getCoefficients(5), 0, 0, 1 << 16, 1 << 16);
}
