//! QA da cor dos vídeos (QA_SUITE=video-cor): a imagem em YUV, convertida pela placa, tem
//! de sair igual à RGBA convertida no processador, nas duas matrizes e nas duas faixas, em
//! I420 e NV12, opaca e com meia opacidade; e quando a placa recusa, a mesma imagem vira
//! RGBA sem mudar de cor. No fim, um quadro de verdade da amostra VP8, pelo FFmpeg. Tudo
//! numa textura fora da tela, lida de volta com o renderizador do app.
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const Op = @import("qa_runner.zig").Op;
const cor = @import("core/video_cor.zig");
const amostras = @import("core/video_amostras.zig");
const ffmpeg = @import("platform/ffmpeg.zig");
const ffv = @import("platform/ffmpeg_video.zig");
const tv = @import("ui/textura_video.zig");

const alloc = std.heap.c_allocator;
const w = 640;
const h = 360;
const n = w * h;
const bloco = 40;

/// Desenha a textura como o ImGui (triângulos com a cor nos vértices) sobre preto e lê.
fn desenha(r: *c.SDL_Renderer, t: *const tv.Tex, alfa: f32) ?*c.SDL_Surface {
    const alvo = c.SDL_CreateTexture(r, c.SDL_PIXELFORMAT_ARGB8888, c.SDL_TEXTUREACCESS_TARGET, w, h) orelse return null;
    defer c.SDL_DestroyTexture(alvo);
    const antes = c.SDL_GetRenderTarget(r);
    if (!c.SDL_SetRenderTarget(r, alvo)) return null;
    defer _ = c.SDL_SetRenderTarget(r, antes);
    _ = c.SDL_SetRenderDrawColor(r, 0, 0, 0, 255);
    _ = c.SDL_RenderClear(r);
    const xy = [8]f32{ 0, 0, w, 0, w, h, 0, h };
    const uv = [8]f32{ 0, 0, 1, 0, 1, 1, 0, 1 };
    const cores: [4]c.SDL_FColor = @splat(.{ .r = 1, .g = 1, .b = 1, .a = alfa });
    const idx = [6]c_int{ 0, 1, 2, 0, 2, 3 };
    if (!c.SDL_RenderGeometryRaw(r, t.tex, &xy, 8, &cores, @sizeOf(c.SDL_FColor), &uv, 8, 4, &idx, 6, 4)) return null;
    const lido = c.SDL_RenderReadPixels(r, null) orelse return null;
    defer c.SDL_DestroySurface(lido);
    return c.SDL_ConvertSurface(lido, c.SDL_PIXELFORMAT_RGBA32);
}

fn pixel(s: *c.SDL_Surface, x: usize, y: usize) [3]u8 {
    const p: [*]const u8 = @ptrCast(s.pixels.?);
    return p[y * @as(usize, @intCast(s.pitch)) + x * 4 ..][0..3].*;
}

/// A maior diferença entre a imagem YUV e a RGBA de blocos de cor (no meio de cada um).
fn blocos(r: *c.SDL_Renderer, f: cor.Formato, x: cor.Cor, alfa: f32, espera: cor.Formato) !u32 {
    const yuv = try alloc.alloc(u8, cor.bytes(f, w, h));
    defer alloc.free(yuv);
    const rgba = try alloc.alloc(u8, cor.bytes(.rgba, w, h));
    defer alloc.free(rgba);
    for (0..h) |j| for (0..w) |i| {
        const b = j / bloco * (w / bloco) + i / bloco;
        const y: u8 = @intCast(16 + b * 37 % 220);
        const u: u8 = @intCast(if (b < 8) 128 else 60 + b * 53 % 136);
        const v: u8 = @intCast(if (b < 8) 128 else 60 + b * 91 % 136);
        yuv[j * w + i] = y;
        const k = j / 2 * (w / 2) + i / 2;
        if (f == .i420) {
            yuv[n + k] = u;
            yuv[n + n / 4 + k] = v;
        } else {
            yuv[n + k * 2] = u;
            yuv[n + k * 2 + 1] = v;
        }
        rgba[(j * w + i) * 4 ..][0..3].* = cor.rgb(x, y, u, v);
        rgba[(j * w + i) * 4 + 3] = 255;
    };
    var a: tv.Tex = .{};
    defer a.solta();
    var b: tv.Tex = .{};
    defer b.solta();
    tv.sobe(&a, r, .{ .px = yuv, .w = w, .h = h, .formato = f, .cor = x });
    tv.sobe(&b, r, .{ .px = rgba, .w = w, .h = h });
    if (a.tex == null or b.tex == null or a.formato != espera) return error.Textura;
    const sa = desenha(r, &a, alfa) orelse return error.Leitura;
    defer c.SDL_DestroySurface(sa);
    const sb = desenha(r, &b, alfa) orelse return error.Leitura;
    defer c.SDL_DestroySurface(sb);
    var pior: u32 = 0;
    var y: usize = bloco / 2;
    while (y < h) : (y += bloco) {
        var i: usize = bloco / 2;
        while (i < w) : (i += bloco) for (pixel(sa, i, y), pixel(sb, i, y)) |p, q| {
            pior = @max(pior, @abs(@as(i32, p) - q));
        };
    }
    return pior;
}

fn todas(app: *App, alfa: f32, placa: bool) bool {
    const r = app.win.renderer orelse return false;
    var pior: u32 = 0;
    for ([_]cor.Formato{ .i420, .nv12 }) |f| for ([_]cor.Matriz{ .bt601, .bt709 }) |m| for ([_]bool{ false, true }) |ch| {
        const d = blocos(r, f, .{ .matriz = m, .cheia = ch }, alfa, if (placa) f else .rgba) catch |e| {
            std.debug.print("       {t} {t} cheia={}: {t}\n", .{ f, m, ch, e });
            return false;
        };
        pior = @max(pior, d);
    };
    std.debug.print("       ({s}; maior diferença {d} de 255)\n", .{ if (placa) "na placa" else "RGBA no processador", pior });
    return pior <= 4;
}

fn opaca(app: *App) bool {
    return todas(app, 1, tv.naPlaca(app.win.renderer));
}
fn meia(app: *App) bool {
    return todas(app, 0.5, tv.naPlaca(app.win.renderer));
}
fn recusada(app: *App) bool {
    tv.fingeRecusa(true);
    defer tv.fingeRecusa(false);
    return !tv.naPlaca(app.win.renderer) and todas(app, 1, false);
}

fn amostra(app: *App) bool {
    if (!ffmpeg.tem()) return true;
    return amostraErro(app) catch |e| {
        std.debug.print("       {t}\n", .{e});
        return false;
    };
}
fn amostraErro(app: *App) !bool {
    const r = app.win.renderer orelse return false;
    var uso: ffmpeg.Uso = .{};
    defer uso.solta();
    const api = ffmpeg.videoApi(&uso) orelse return error.SemApi;
    var dec = try ffv.Decoder.open(api, alloc, .vp8, .{ .hw = false });
    defer dec.close();
    var qs = amostras.Quadros.init(.vp8, amostras.tela_vp8);
    if (!try dec.decode(qs.next() orelse return error.SemQuadro)) return error.SemImagem;
    const p = dec.planos() orelse return error.SemPlanos;
    const tam = cor.par(p.w, p.h);
    if (tam[0] != w or tam[1] != h) return error.Tamanho;
    const yuv = try alloc.alloc(u8, cor.bytes(p.formato, w, h));
    defer alloc.free(yuv);
    const rgba = try alloc.alloc(u8, cor.bytes(.rgba, w, h));
    defer alloc.free(rgba);
    if (!cor.copia(yuv, p) or !dec.toRgba(rgba, w, h)) return error.Conversao;
    var a: tv.Tex = .{};
    defer a.solta();
    tv.sobe(&a, r, .{ .px = yuv, .w = w, .h = h, .formato = p.formato, .cor = p.cor });
    const s = desenha(r, &a, 1) orelse return error.Leitura;
    defer c.SDL_DestroySurface(s);
    var soma: u64 = 0;
    for (0..h) |j| for (0..w) |i| for (pixel(s, i, j), rgba[(j * w + i) * 4 ..][0..3]) |x, y| {
        soma += @abs(@as(i32, x) - y);
    };
    const media = @as(f64, @floatFromInt(soma)) / (n * 3);
    std.debug.print("       (diferença média {d:.2} de 255)\n", .{media});
    return media <= 3;
}

fn expect(nome: []const u8, f: *const fn (*App) bool) Op {
    return .{ .expect = .{ .name = nome, .check = f } };
}

pub const ops = [_]Op{
    .{ .section = "a cor dos vídeos em YUV" },
    expect("601 e 709, limitada e cheia, I420 e NV12: a mesma cor do RGBA", opaca),
    expect("com meia opacidade também (os cantos arredondados dependem disso)", meia),
    expect("a placa recusou: a imagem vira RGBA sem mudar de cor", recusada),
    expect("um quadro de verdade do FFmpeg sai igual pelos dois caminhos", amostra),
};
