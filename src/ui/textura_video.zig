//! A textura de um vídeo (as calls, ui/video_chamada.zig, e o player das mensagens,
//! ui/video.zig). Quando o renderizador aceita, os planos YUV sobem como o decodificador
//! entregou e a placa converte a cor e reduz (core/video_cor.zig diz quando); senão, RGBA.
const std = @import("std");
const c = @import("c");
const cor = @import("../core/video_cor.zig");

pub const Tex = struct {
    tex: ?*c.SDL_Texture = null,
    w: u32 = 0,
    h: u32 = 0,
    formato: cor.Formato = .rgba,
    cor: cor.Cor = .{},

    pub fn solta(t: *Tex) void {
        if (t.tex) |x| c.SDL_DestroyTexture(x);
        t.* = .{};
    }
};

/// LARPER_VIDEO_RGBA=1: tudo pelo processador, como antes (medir e comparar).
var so_rgba: ?bool = null;

/// Uma textura YUV que não deu para criar ou encher: dali em diante, só RGBA.
var recusou = false;

/// Os renderizadores que podem receber YUV (cada um ainda passa pela `prova`). O Vulkan fica de fora: no
/// SDL 3.4 cada textura YUV tem um pipeline só dela, e depois de destruir uma, a próxima
/// pode ser desenhada com o da que se foi (a cor de outra matriz, ou tudo verde). O
/// OpenGL ES 2 troca o vermelho e o azul do YUV num alvo ARGB (a janela flutuante). E o por
/// software: lá quem converteria é o processador, na thread da interface.
fn conhecido(nome: []const u8) bool {
    for ([_][]const u8{ "opengl", "gpu", "direct3d11", "direct3d" }) |n| if (std.mem.eql(u8, n, nome)) return true;
    return false;
}

fn aceita(renderer: ?*c.SDL_Renderer) bool {
    const r = renderer orelse return false;
    if (so_rgba == null) so_rgba = c.SDL_getenv("LARPER_VIDEO_RGBA") != null;
    if (recusou or so_rgba.?) return false;
    if (!conhecido(std.mem.span(c.SDL_GetRendererName(r) orelse return false))) return false;
    // Sem o formato na lista dele, o SDL faria a conversão no processador.
    const lista: [*]const c.SDL_PixelFormat = @ptrCast(@alignCast(c.SDL_GetPointerProperty(c.SDL_GetRendererProperties(r), c.SDL_PROP_RENDERER_TEXTURE_FORMATS_POINTER, null) orelse return false));
    var tem_i420 = false;
    var tem_nv12 = false;
    var i: usize = 0;
    while (i < 64 and lista[i] != c.SDL_PIXELFORMAT_UNKNOWN) : (i += 1) {
        if (lista[i] == c.SDL_PIXELFORMAT_IYUV) tem_i420 = true;
        if (lista[i] == c.SDL_PIXELFORMAT_NV12) tem_nv12 = true;
    }
    if (!tem_i420 or !tem_nv12) return false;
    if (provado_em != r) {
        provado = prova(r);
        provado_em = r;
        if (!provado) std.log.warn("vídeo: o renderizador não desenhou o YUV com a cor certa; convertendo no processador", .{});
    }
    return provado;
}

var provado_em: ?*c.SDL_Renderer = null;
var provado = false;

/// Desenha fora da tela um bloco de cor conhecida em cada formato, matriz e faixa e lê de
/// volta: um driver que erra a cor (ou não desenha) deixa o vídeo no RGBA de sempre, em vez
/// de verde ou preto. Uma vez por renderizador, no primeiro vídeo.
fn prova(r: *c.SDL_Renderer) bool {
    const lado = 32;
    // ARGB, como os alvos do app (a janela flutuante, ui/camada.zig).
    const alvo = c.SDL_CreateTexture(r, c.SDL_PIXELFORMAT_ARGB8888, c.SDL_TEXTUREACCESS_TARGET, lado, lado) orelse return false;
    defer c.SDL_DestroyTexture(alvo);
    const antes = c.SDL_GetRenderTarget(r);
    if (!c.SDL_SetRenderTarget(r, alvo)) return false;
    defer _ = c.SDL_SetRenderTarget(r, antes);
    const n = lado * lado;
    var px: [n * 3 / 2]u8 = undefined;
    for ([_]cor.Formato{ .i420, .nv12 }) |f| for ([_]cor.Matriz{ .bt601, .bt709 }) |m| for ([_]bool{ false, true }) |ch| {
        const x: cor.Cor = .{ .matriz = m, .cheia = ch };
        @memset(px[0..n], 150);
        if (f == .i420) {
            @memset(px[n..][0 .. n / 4], 90);
            @memset(px[n + n / 4 ..], 160);
        } else for (px[n..], 0..) |*b, i| {
            b.* = if (i % 2 == 0) 90 else 160;
        }
        var t: Tex = .{};
        defer t.solta();
        if (!troca(&t, r, f, x, lado, lado) or !enche(t.tex.?, .{ .px = &px, .w = lado, .h = lado, .formato = f, .cor = x })) return false;
        if (!c.SDL_RenderTexture(r, t.tex, null, null)) return false;
        const lido = c.SDL_RenderReadPixels(r, &c.SDL_Rect{ .x = lado / 2, .y = lado / 2, .w = 1, .h = 1 }) orelse return false;
        defer c.SDL_DestroySurface(lido);
        var v: [3]u8 = undefined;
        if (!c.SDL_ReadSurfacePixel(lido, 0, 0, &v[0], &v[1], &v[2], null)) return false;
        for (v, cor.rgb(x, 150, 90, 160)) |a, b| if (@abs(@as(i32, a) - b) > 6) return false;
    };
    return true;
}

fn enche(tex: *c.SDL_Texture, img: cor.Imagem) bool {
    const w: c_int = @intCast(img.w);
    const y = img.px.ptr;
    const n = @as(usize, img.w) * img.h;
    const uv = y + n;
    return switch (img.formato) {
        .rgba => c.SDL_UpdateTexture(tex, null, y, w * 4),
        .i420 => c.SDL_UpdateYUVTexture(tex, null, y, w, uv, @divExact(w, 2), uv + n / 4, @divExact(w, 2)),
        .nv12 => c.SDL_UpdateNVTexture(tex, null, y, w, uv, w),
    };
}

/// Diz às threads que decodificam se os planos podem vir como estão. Na thread da
/// interface, a cada desenho de um vídeo (o renderizador muda com a janela).
pub fn confere(renderer: ?*c.SDL_Renderer) void {
    cor.na_placa.store(aceita(renderer), .monotonic);
}

fn espaco(x: cor.Cor) c.SDL_Colorspace {
    return switch (x.matriz) {
        .bt601 => if (x.cheia) c.SDL_COLORSPACE_BT601_FULL else c.SDL_COLORSPACE_BT601_LIMITED,
        .bt709 => if (x.cheia) c.SDL_COLORSPACE_BT709_FULL else c.SDL_COLORSPACE_BT709_LIMITED,
    };
}

fn formatoSdl(f: cor.Formato) c.SDL_PixelFormat {
    return switch (f) {
        .rgba => c.SDL_PIXELFORMAT_RGBA32,
        .i420 => c.SDL_PIXELFORMAT_IYUV,
        .nv12 => c.SDL_PIXELFORMAT_NV12,
    };
}

fn cria(r: ?*c.SDL_Renderer, f: cor.Formato, x: cor.Cor, w: u32, h: u32) ?*c.SDL_Texture {
    const tex = if (f == .rgba)
        c.SDL_CreateTexture(r, c.SDL_PIXELFORMAT_RGBA32, c.SDL_TEXTUREACCESS_STREAMING, @intCast(w), @intCast(h)) orelse return null
    else blk: {
        const p = c.SDL_CreateProperties();
        if (p == 0) return null;
        defer c.SDL_DestroyProperties(p);
        _ = c.SDL_SetNumberProperty(p, c.SDL_PROP_TEXTURE_CREATE_FORMAT_NUMBER, @intCast(formatoSdl(f)));
        // Estática: sem a cópia que o SDL guarda na memória de uma de streaming.
        _ = c.SDL_SetNumberProperty(p, c.SDL_PROP_TEXTURE_CREATE_ACCESS_NUMBER, c.SDL_TEXTUREACCESS_STATIC);
        _ = c.SDL_SetNumberProperty(p, c.SDL_PROP_TEXTURE_CREATE_WIDTH_NUMBER, @intCast(w));
        _ = c.SDL_SetNumberProperty(p, c.SDL_PROP_TEXTURE_CREATE_HEIGHT_NUMBER, @intCast(h));
        _ = c.SDL_SetNumberProperty(p, c.SDL_PROP_TEXTURE_CREATE_COLORSPACE_NUMBER, @intCast(espaco(x)));
        break :blk c.SDL_CreateTextureWithProperties(r, p) orelse return null;
    };
    _ = c.SDL_SetTextureScaleMode(tex, c.SDL_SCALEMODE_LINEAR);
    // Um formato sem alfa nasce sem mistura: os cantos arredondados e a opacidade do ImGui
    // (que vêm na cor dos vértices) sairiam cheios.
    _ = c.SDL_SetTextureBlendMode(tex, c.SDL_BLENDMODE_BLEND);
    return tex;
}

fn troca(t: *Tex, r: ?*c.SDL_Renderer, f: cor.Formato, x: cor.Cor, w: u32, h: u32) bool {
    if (t.tex != null and t.w == w and t.h == h and t.formato == f and (f == .rgba or t.cor.eql(x))) return true;
    t.solta();
    t.tex = cria(r, f, x, w, h) orelse return false;
    t.w = w;
    t.h = h;
    t.formato = f;
    t.cor = x;
    return true;
}

/// Sobe a imagem para a textura, trocando-a se o tamanho, o formato ou a cor mudaram.
pub fn sobe(t: *Tex, r: ?*c.SDL_Renderer, img: cor.Imagem) void {
    if (img.w == 0 or img.h == 0 or img.w > 16384 or img.h > 16384 or img.px.len < cor.bytes(img.formato, img.w, img.h)) return;
    const w: c_int = @intCast(img.w);
    if (img.formato == .rgba) {
        if (troca(t, r, .rgba, .{}, img.w, img.h)) _ = enche(t.tex.?, img);
        return;
    }
    if (aceita(r)) {
        if (troca(t, r, img.formato, img.cor, img.w, img.h) and enche(t.tex.?, img)) return;
        std.log.warn("vídeo: textura YUV recusada ({s}); convertendo no processador", .{c.SDL_GetError()});
        recusou = true;
        cor.na_placa.store(false, .monotonic);
    }
    // O quadro já veio em YUV e o renderizador de agora não aceita (acabou de recusar, ou a
    // janela voltou com outro): este vira RGBA aqui; os próximos já chegam assim.
    if (!troca(t, r, .rgba, .{}, img.w, img.h)) return;
    var px: ?*anyopaque = null;
    var passo: c_int = 0;
    if (!c.SDL_LockTexture(t.tex, null, &px, &passo)) return;
    defer c.SDL_UnlockTexture(t.tex);
    if (!c.SDL_ConvertPixelsAndColorspace(w, @intCast(img.h), formatoSdl(img.formato), espaco(img.cor), 0, img.px.ptr, w, c.SDL_PIXELFORMAT_RGBA32, c.SDL_COLORSPACE_SRGB, 0, px, passo))
        @memset(@as([*]u8, @ptrCast(px.?))[0 .. @as(usize, @intCast(passo)) * img.h], 0);
}

/// O renderizador de agora recebe YUV? (O QA diz o que está conferindo.)
pub fn naPlaca(renderer: ?*c.SDL_Renderer) bool {
    return aceita(renderer);
}

/// Só do QA: finge que a placa recusou (a imagem YUV vira RGBA em `sobe`).
pub fn fingeRecusa(on: bool) void {
    recusou = on;
}
