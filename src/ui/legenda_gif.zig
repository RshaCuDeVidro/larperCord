//! Legenda nos GIFs: o botão "Aa" de cada GIF do seletor (ui/gif_picker.zig) abre esta
//! janela. A legenda vai numa barra branca em cima do GIF, com o texto preto centrado numa
//! fonte condensada e pesada (a do sistema: Impact, Anton, Oswald… ou a sans condensada em
//! negrito; ui/fonts.zig `legendaFontes`), quebrado na largura e no maior tamanho que cabe;
//! ou num balão de fala branco no alto, com a ponta para onde a pessoa clicar no GIF. As
//! contas (quebra, tamanho, balão, junção) são de core/legenda_gif.zig; as letras, do
//! FreeType (src/ui/font_metrics.cpp), no tamanho do GIF que sai.
//!
//! O GIF vem do site dos GIFs pelo caminho das imagens (domínios permitidos, proxy, a opção
//! "Animar GIFs do Tenor e do Giphy"): o GIF ou o WebP inteiro quando o site manda um (o
//! `gif_src`), senão o que anima no seletor. Só em MP4 (um favorito antigo, por exemplo),
//! precisa do FFmpeg do sistema; sem ele, a janela diz e Enviar fica apagado.
//!
//! Enviar faz um GIF de verdade (core/gif_escrita.zig), que toca em qualquer lugar, numa
//! thread só (nunca na da interface), com o andamento na janela; Cancelar para. Passando
//! do limite de envio (10 MB, o de quem não tem Nitro), diminui a imagem e depois perde
//! quadros, e o aviso diz o que mudou. O arquivo vai para a pasta temporária nossa e sobe
//! pelo envio comum de anexos (app.zig `pumpCaptionGif`), no canal aberto, como resposta se
//! a caixa estava respondendo; o seletor fecha como quando se escolhe um GIF.
//!
//! A prévia é o GIF animado do seletor (o cache das imagens) com a legenda por cima, na
//! textura dela, desenhada como vai sair. Um GIF que só existe em vídeo mostra o primeiro
//! quadro.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const popup = @import("popup.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const images = @import("images.zig");
const state = @import("state.zig");
const fonts = @import("fonts.zig");
const anim = @import("anim.zig");
const sys = @import("../platform/sys.zig");
const platform = @import("../platform/window.zig");
const temporarios = @import("../platform/temporarios.zig");
const ffmpeg = @import("../platform/ffmpeg.zig");
const media_url = @import("../net/media_url.zig");
const lc = @import("../core/legenda_gif.zig");
const ge = @import("../core/gif_escrita.zig");
const envio = @import("../core/envio.zig");
const resample = @import("../core/resample.zig");
const types = @import("../core/types.zig");
const Id = types.Id;

const alloc = std.heap.c_allocator;

/// O limite de envio de um arquivo (o mesmo das outras partes do app).
pub const limite: u64 = envio.max_upload;

/// Dá para legendar aqui (no navegador não há threads nem o download dos GIFs).
pub fn disponivel() bool {
    return !sys.web;
}

// --- As letras (FreeType, src/ui/font_metrics.cpp) ------------------------------------------

extern fn larper_tt_novo() ?*anyopaque;
extern fn larper_tt_fim(t: ?*anyopaque) void;
extern fn larper_tt_face(t: *anyopaque, data: *const anyopaque, size: c_long, index: c_int, engrossar: bool) c_int;
extern fn larper_tt_tamanho(t: *anyopaque, px: f32) void;
extern fn larper_tt_letra(t: *anyopaque, cp: c_uint, gid: *c_uint) c_int;
extern fn larper_tt_avanco(t: *anyopaque, f: c_int, gid: c_uint) f32;
extern fn larper_tt_kern(t: *anyopaque, f: c_int, a: c_uint, b: c_uint) f32;
extern fn larper_tt_linha(t: *anyopaque, asc: *f32, desc: *f32) void;
extern fn larper_tt_desenha(t: *anyopaque, f: c_int, gid: c_uint, x: f32, base: f32, alfa: [*]u8, w: c_int, h: c_int) bool;

const max_fontes = 16;

/// As fontes da legenda (dados mapeados por ui/fonts.zig, que duram até o app fechar).
const Fontes = struct {
    lista: [max_fontes]fonts.FonteLegenda = undefined,
    n: usize = 0,
};

/// Uma biblioteca do FreeType com as faces, só para quem abriu (cada thread a sua).
const Letras = struct {
    tt: *anyopaque,

    fn abrir(fs: *const Fontes) ?Letras {
        const tt = larper_tt_novo() orelse return null;
        var ok = false;
        for (fs.lista[0..fs.n]) |f| {
            if (larper_tt_face(tt, f.data.ptr, @intCast(f.data.len), f.index, f.engrossar) >= 0) ok = true;
        }
        if (!ok) {
            larper_tt_fim(tt);
            return null;
        }
        return .{ .tt = tt };
    }

    fn fechar(l: Letras) void {
        larper_tt_fim(l.tt);
    }

    /// Passa por cada letra que alguma fonte tem: a face, o número dela e onde ela começa.
    fn cada(tt: *anyopaque, texto: []const u8, px: f32, ctx: anytype, comptime f: fn (@TypeOf(ctx), c_int, c_uint, f32) void) f32 {
        larper_tt_tamanho(tt, px);
        var x: f32 = 0;
        var prev_f: c_int = -1;
        var prev_g: c_uint = 0;
        var it = std.unicode.Utf8View.initUnchecked(texto).iterator();
        while (it.nextCodepoint()) |cp| {
            var g: c_uint = 0;
            const face = larper_tt_letra(tt, cp, &g);
            if (face < 0) {
                prev_f = -1;
                continue;
            }
            if (prev_f == face) x += larper_tt_kern(tt, face, prev_g, g);
            f(ctx, face, g, x);
            x += larper_tt_avanco(tt, face, g);
            prev_f = face;
            prev_g = g;
        }
        return x;
    }

    fn largura(ctx: *anyopaque, texto: []const u8, px: f32) f32 {
        const Nada = struct {
            fn f(_: void, _: c_int, _: c_uint, _: f32) void {}
        };
        return cada(ctx, texto, px, {}, Nada.f);
    }

    fn medidor(l: Letras) lc.Medidor {
        return .{ .ctx = l.tt, .largura = largura };
    }

    /// Uma linha com o começo em `x0` e a linha de base em `base`, na cobertura `alfa`.
    fn linha(l: Letras, texto: []const u8, px: f32, x0: f32, base: f32, alfa: []u8, w: u32, h: u32) void {
        const Alvo = struct {
            tt: *anyopaque,
            x0: f32,
            base: f32,
            alfa: []u8,
            w: u32,
            h: u32,
            fn f(a: *const @This(), face: c_int, g: c_uint, x: f32) void {
                _ = larper_tt_desenha(a.tt, face, g, a.x0 + x, a.base, a.alfa.ptr, @intCast(a.w), @intCast(a.h));
            }
        };
        const alvo: Alvo = .{ .tt = l.tt, .x0 = x0, .base = base, .alfa = alfa, .w = w, .h = h };
        _ = cada(l.tt, texto, px, &alvo, Alvo.f);
    }

    /// A linha de base de uma linha que começa em `topo` e tem `linha_h` de altura: o texto
    /// (da subida à descida da fonte) centrado nela.
    fn baseDaLinha(l: Letras, topo: f32, linha_h: f32, px: f32) f32 {
        larper_tt_tamanho(l.tt, px);
        var asc: f32 = 0;
        var desc: f32 = 0;
        larper_tt_linha(l.tt, &asc, &desc);
        return topo + (linha_h - (asc - desc)) / 2 + asc;
    }
};

// --- A legenda desenhada --------------------------------------------------------------------

/// A legenda pronta para juntar com cada quadro: no meme, a barra (w × barra, opaca); no
/// balão, a camada do tamanho do GIF (alfa direto) e quais pixels ela cobre inteiros.
const Camada = struct {
    px: []u8,
    w: u32,
    h: u32,
    barra: u32,
    mascara: []u8 = &.{},

    fn deinit(cm: Camada) void {
        alloc.free(cm.px);
        if (cm.mascara.len > 0) alloc.free(cm.mascara);
    }
};

/// A legenda para um GIF w×h. `ponta`: para onde o balão aponta, de 0 a 1 em cada eixo.
/// null: sem fonte, sem memória ou sem texto.
fn fazerCamada(fs: *const Fontes, modo: lc.Modo, texto: []const u8, w: u32, h: u32, ponta: [2]f32) ?Camada {
    const l = Letras.abrir(fs) orelse return null;
    defer l.fechar();
    const m = l.medidor();
    switch (modo) {
        .meme => {
            const b = lc.barra(w, h, texto, m);
            if (b.altura == 0 or lc.maisLarga(texto, &b.ajuste, m) <= 0) return null;
            const n = @as(usize, w) * b.altura;
            const px = alloc.alloc(u8, n * 4) catch return null;
            @memset(px, 255);
            const alfa = alloc.alloc(u8, n) catch {
                alloc.free(px);
                return null;
            };
            defer alloc.free(alfa);
            @memset(alfa, 0);
            const a = &b.ajuste;
            for (a.quebra.slice(), 0..) |ln, i| {
                const t = texto[ln.ini..ln.fim];
                const lw = Letras.largura(l.tt, t, a.px);
                const topo = b.topo + @as(f32, @floatFromInt(i)) * b.linha_h;
                l.linha(t, a.px, (@as(f32, @floatFromInt(w)) - lw) / 2, l.baseDaLinha(topo, b.linha_h, a.px), alfa, w, b.altura);
            }
            lc.pintarTexto(px, alfa);
            return .{ .px = px, .w = w, .h = b.altura, .barra = b.altura };
        },
        .balao => {
            const alvo: lc.Ponto = .{ .x = ponta[0] * @as(f32, @floatFromInt(w)), .y = ponta[1] * @as(f32, @floatFromInt(h)) };
            const b = lc.balao(w, h, texto, alvo, m);
            if (b.ajuste.quebra.n == 0 or lc.maisLarga(texto, &b.ajuste, m) <= 0) return null;
            const n = @as(usize, w) * h;
            const px = alloc.alloc(u8, n * 4) catch return null;
            @memset(px, 0);
            const alfa = alloc.alloc(u8, n) catch {
                alloc.free(px);
                return null;
            };
            defer alloc.free(alfa);
            @memset(alfa, 0);
            lc.pintarBalao(px, w, h, &b);
            const a = &b.ajuste;
            for (a.quebra.slice(), 0..) |ln, i| {
                const t = texto[ln.ini..ln.fim];
                const lw = Letras.largura(l.tt, t, a.px);
                const topo = b.topo + @as(f32, @floatFromInt(i)) * b.linha_h;
                l.linha(t, a.px, b.caixa.cx() - lw / 2, l.baseDaLinha(topo, b.linha_h, a.px), alfa, w, h);
            }
            lc.pintarTexto(px, alfa);
            const mascara = alloc.alloc(u8, n) catch {
                alloc.free(px);
                return null;
            };
            for (mascara, 0..) |*o, i| o.* = @intFromBool(px[i * 4 + 3] == 255);
            return .{ .px = px, .w = w, .h = h, .barra = 0, .mascara = mascara };
        },
    }
}

// --- Os quadros do original -------------------------------------------------------------------

/// Quem recebe cada quadro do original (RGBA sw×sh, a memória é de quem decodifica) e quanto
/// ele dura. false = parar.
const Receptor = struct {
    ctx: *anyopaque,
    f: *const fn (ctx: *anyopaque, rgba: []const u8, sw: usize, sh: usize, ms: u32) bool,
};

/// Decodifica `bytes` (GIF, WebP, outra imagem, ou o vídeo com o FFmpeg) quadro a quadro,
/// sem o limite de tempo das imagens da conversa (quem recebe codifica enquanto isso).
/// Quantos quadros passaram.
fn porQuadros(bytes: []const u8, url: []const u8, video: bool, r: Receptor) u32 {
    var n: u32 = 0;
    if (std.mem.startsWith(u8, url, "demo:")) {
        const px = images.demoFrames(url, lc.lado_max, &stopping);
        defer px.deinit();
        for (px.frames) |f| {
            n += 1;
            if (!r.f(r.ctx, f.data, px.w, px.h, f.delay_ms)) break;
        }
        return n;
    }
    if (bytes.len < 12 or bytes.len > std.math.maxInt(c_int)) return 0;
    if (std.mem.startsWith(u8, bytes, "GIF8")) {
        if (!media_url.gifSizeAllowed(bytes)) return 0;
        const it = c.larper_gif_open(bytes.ptr, @intCast(bytes.len)) orelse return 0;
        defer c.larper_gif_close(it);
        var w: c_int = 0;
        var h: c_int = 0;
        var ms: c_int = 0;
        while (c.larper_gif_next(it, &w, &h, &ms)) |p| {
            if (stopping.load(.acquire) or w <= 0 or h <= 0) break;
            const sw: usize = @intCast(w);
            const sh: usize = @intCast(h);
            n += 1;
            if (!r.f(r.ctx, p[0 .. sw * sh * 4], sw, sh, images.gifDelay(ms))) break;
        }
        return n;
    }
    if (std.mem.eql(u8, bytes[0..4], "RIFF") and std.mem.eql(u8, bytes[8..12], "WEBP")) return webp(bytes, r);
    if (ffmpeg.looksLikeVideo(bytes)) {
        if (!video) return 0;
        const Ponte = struct {
            r: Receptor,
            n: u32 = 0,
            fn f(ctx: *anyopaque, rgba: []const u8, sw: usize, sh: usize, ms: u32) bool {
                const p: *@This() = @ptrCast(@alignCast(ctx));
                p.n += 1;
                return p.r.f(p.r.ctx, rgba, sw, sh, ms);
            }
        };
        var ponte: Ponte = .{ .r = r };
        const tap: images.Tap = .{ .ctx = &ponte, .frame = Ponte.f, .sem_prazo = true };
        const px = images.decodeFrames(bytes, lc.lado_max, &stopping, true, &tap);
        px.deinit();
        return ponte.n;
    }
    // Uma imagem parada (a prévia que sobrou): um quadro só.
    var w: c_int = 0;
    var h: c_int = 0;
    var comp: c_int = 0;
    if (c.stbi_info_from_memory(bytes.ptr, @intCast(bytes.len), &w, &h, &comp) == 0 or w <= 0 or h <= 0 or w > 8192 or h > 8192) return 0;
    const p = c.stbi_load_from_memory(bytes.ptr, @intCast(bytes.len), &w, &h, &comp, 4) orelse return 0;
    defer c.stbi_image_free(p);
    const sw: usize = @intCast(w);
    const sh: usize = @intCast(h);
    _ = r.f(r.ctx, p[0 .. sw * sh * 4], sw, sh, 1000);
    return 1;
}

fn webp(bytes: []const u8, r: Receptor) u32 {
    var feat: c.WebPBitstreamFeatures = undefined;
    if (c.WebPGetFeatures(bytes.ptr, bytes.len, &feat) != c.VP8_STATUS_OK) return 0;
    if (feat.width <= 0 or feat.height <= 0 or feat.width > 4096 or feat.height > 4096) return 0;
    if (feat.has_animation == 0) {
        var w: c_int = 0;
        var h: c_int = 0;
        const p = c.WebPDecodeRGBA(bytes.ptr, bytes.len, &w, &h) orelse return 0;
        defer c.WebPFree(p);
        const sw: usize = @intCast(w);
        const sh: usize = @intCast(h);
        _ = r.f(r.ctx, p[0 .. sw * sh * 4], sw, sh, 1000);
        return 1;
    }
    var opts: c.WebPAnimDecoderOptions = undefined;
    if (c.WebPAnimDecoderOptionsInit(&opts) == 0) return 0;
    opts.color_mode = c.MODE_RGBA;
    opts.use_threads = 0;
    const wd: c.WebPData = .{ .bytes = bytes.ptr, .size = bytes.len };
    const dec = c.WebPAnimDecoderNew(&wd, &opts) orelse return 0;
    defer c.WebPAnimDecoderDelete(dec);
    var info: c.WebPAnimInfo = undefined;
    if (c.WebPAnimDecoderGetInfo(dec, &info) == 0) return 0;
    if (info.canvas_width == 0 or info.canvas_height == 0 or info.canvas_width > 4096 or info.canvas_height > 4096) return 0;
    const cw: usize = info.canvas_width;
    const ch: usize = info.canvas_height;
    var n: u32 = 0;
    var last: c_int = 0;
    while (c.WebPAnimDecoderHasMoreFrames(dec) != 0) {
        if (stopping.load(.acquire)) break;
        var buf: [*c]u8 = null;
        var ts: c_int = 0;
        if (c.WebPAnimDecoderGetNext(dec, &buf, &ts) == 0 or buf == null) break;
        defer last = ts;
        n += 1;
        if (!r.f(r.ctx, buf[0 .. cw * ch * 4], cw, ch, images.gifDelay(ts -% last))) break;
    }
    return n;
}

/// Reduz (ou copia) um quadro para o tamanho do GIF que sai.
fn reduzir(src: []const u8, sw: usize, sh: usize, dst: []u8, dw: usize, dh: usize) void {
    if (sw == dw and sh == dh) {
        @memcpy(dst[0 .. dw * dh * 4], src[0 .. sw * sh * 4]);
        return;
    }
    resample.bicubic(alloc, src[0 .. sw * sh * 4], sw, sh, dst[0 .. dw * dh * 4], dw, dh) catch images.resize(src[0 .. sw * sh * 4], sw, sh, dst, dw, dh);
}

// --- A thread -----------------------------------------------------------------------------

var wake_type: u32 = 0;

pub fn init(wake: u32) void {
    wake_type = wake;
}

const Abrir = struct {
    url: []u8,
    /// Só em vídeo (pela extensão): precisa do FFmpeg e de vir de um site conhecido.
    video: bool,
};

const Fazer = struct {
    /// O endereço do original (a demonstração gera os quadros por ele).
    url: []u8,
    modo: lc.Modo,
    texto: []u8,
    ponta: [2]f32,
    fontes: Fontes,
    base: [2]u32,
    total: u32,
    gif: bool,
    nome: [48]u8,
    nome_len: usize,
};

const Job = union(enum) { abrir: Abrir, fazer: Fazer };

/// O que a thread achou do original.
const Aberto = struct {
    ok: bool = false,
    sem_ffmpeg: bool = false,
    w: u32 = 0,
    h: u32 = 0,
    total: u32 = 0,
    cortado: bool = false,
    /// O primeiro quadro no tamanho base (RGBA), para a prévia de um vídeo.
    primeiro: ?[]u8 = null,
    base: [2]u32 = .{ 0, 0 },
    /// GIF de verdade (as cores dele não variam parado; WebP e vídeo variam um pouco).
    gif: bool = false,
};

const Feito = struct {
    path: ?[:0]u8 = null,
    size: u64 = 0,
    w: u32 = 0,
    h: u32 = 0,
    plano: lc.Plano = .{},
    grande: bool = false,
};

// A thread lê `job` e escreve o resultado antes de `done`; a da interface só mexe neles
// depois de `done` (e `fonte` fica com a thread enquanto ela roda).
var thread: ?*c.SDL_Thread = null;
var job: Job = undefined;
var done: std.atomic.Value(bool) = .init(false);
var stopping: std.atomic.Value(bool) = .init(false);
/// Andamento da passada de agora (0 a 1000) e qual passada (0 = a primeira).
var progresso: std.atomic.Value(u32) = .init(0);
var passada: std.atomic.Value(u32) = .init(0);
var res_aberto: Aberto = .{};
var res_feito: Feito = .{};
/// O arquivo do original, baixado uma vez (a thread que abre escreve; a que faz lê).
var fonte: std.ArrayList(u8) = .empty;
var fonte_video = false;

fn start(j: Job) bool {
    if (thread != null) return false;
    job = j;
    done.store(false, .release);
    stopping.store(false, .release);
    progresso.store(0, .release);
    passada.store(0, .release);
    thread = c.SDL_CreateThread(work, "legenda-gif", null);
    if (thread == null) {
        std.log.warn("não consegui criar a thread da legenda dos GIFs", .{});
        freeJob();
        return false;
    }
    return true;
}

fn freeJob() void {
    switch (job) {
        .abrir => |a| alloc.free(a.url),
        .fazer => |f| {
            alloc.free(f.texto);
            alloc.free(f.url);
        },
    }
    job = .{ .abrir = .{ .url = &.{}, .video = false } };
}

/// Para a thread e espera (o diálogo fechou, o app vai fechar). O que ela fez vai embora.
fn parar() void {
    const t = thread orelse return;
    stopping.store(true, .release);
    c.SDL_WaitThread(t, null);
    thread = null;
    freeJob();
    limparResultados();
}

fn limparResultados() void {
    if (res_aberto.primeiro) |p| alloc.free(p);
    res_aberto = .{};
    if (res_feito.path) |p| {
        temporarios.apagar(p);
        alloc.free(p);
    }
    res_feito = .{};
}

fn work(_: ?*anyopaque) callconv(.c) c_int {
    // Nunca disputa a CPU com a interface.
    _ = c.SDL_SetCurrentThreadPriority(c.SDL_THREAD_PRIORITY_LOW);
    switch (job) {
        .abrir => |a| res_aberto = abrirFonte(a),
        .fazer => |f| res_feito = fazerGif(&f),
    }
    done.store(true, .release);
    platform.Window.wake(wake_type, .media);
    return 0;
}

/// Baixa o original e passa por ele uma vez: o tamanho, quantos quadros entram e o
/// primeiro (a prévia de um vídeo e a conta do andamento).
fn abrirFonte(a: Abrir) Aberto {
    fonte.clearRetainingCapacity();
    fonte_video = false;
    const demo = std.mem.startsWith(u8, a.url, "demo:");
    if (!demo) {
        var allow_video = a.video;
        if (a.video) {
            if (!lc.videoPermitido(a.url)) return .{};
            if (!(ffmpeg.known() orelse ffmpeg.tem())) return .{ .sem_ffmpeg = true };
        }
        var curl: ?*c.CURL = null;
        defer if (curl) |h| c.curl_easy_cleanup(h);
        if (!images.cachedSource(a.url, &fonte)) {
            fonte.clearRetainingCapacity();
            if (!images.downloadSource(&curl, a.url, lc.lado_max, &fonte, &stopping, &allow_video)) return .{};
        }
        if (ffmpeg.looksLikeVideo(fonte.items)) {
            // A página antiga do Tenor só tinha o MP4 (allow_video veio de lá), ou o
            // endereço era de vídeo mesmo.
            if (!allow_video and !lc.videoPermitido(a.url)) return .{};
            if (!(ffmpeg.known() orelse ffmpeg.tem())) return .{ .sem_ffmpeg = true };
            fonte_video = true;
        }
    }
    const Conta = struct {
        r: Aberto = .{},
        ms: u64 = 0,
        fn f(ctx: *anyopaque, rgba: []const u8, sw: usize, sh: usize, ms: u32) bool {
            const k: *@This() = @ptrCast(@alignCast(ctx));
            if (k.r.total == 0) {
                k.r.w = @intCast(sw);
                k.r.h = @intCast(sh);
                k.r.base = lc.tamanhoBase(k.r.w, k.r.h);
                const bw: usize = k.r.base[0];
                const bh: usize = k.r.base[1];
                if (alloc.alloc(u8, bw * bh * 4)) |p| {
                    reduzir(rgba, sw, sh, p, bw, bh);
                    k.r.primeiro = p;
                } else |_| {}
            }
            if (k.r.total >= lc.quadros_max or k.ms >= lc.duracao_max_ms) {
                k.r.cortado = true;
                return false;
            }
            k.r.total += 1;
            k.ms += ms;
            return !stopping.load(.acquire);
        }
    };
    var conta: Conta = .{};
    _ = porQuadros(fonte.items, a.url, fonte_video, .{ .ctx = &conta, .f = Conta.f });
    if (conta.r.total == 0 or stopping.load(.acquire)) {
        if (conta.r.primeiro) |p| alloc.free(p);
        return .{};
    }
    conta.r.ok = true;
    conta.r.gif = std.mem.startsWith(u8, fonte.items, "GIF8") or demo;
    return conta.r;
}

/// Uma passada: cada quadro reduzido, com a legenda, no escritor.
const Passada = struct {
    esc: *ge.Escritor,
    camada: *const Camada,
    w: u32,
    h: u32,
    saltos: lc.Saltos,
    total: u32,
    /// O quadro que entrou e ainda espera o tempo dos que ficaram de fora.
    pend: []u8,
    pend_ms: u32 = 0,
    tem_pend: bool = false,
    reduzido: []u8,
    vistos: u32 = 0,
    ms: u64 = 0,
    passou: bool = false,
    falhou: bool = false,

    fn protecao(p: *const Passada) ge.Protecao {
        return if (p.camada.barra > 0) .{ .linhas = p.camada.barra } else .{ .mascara = p.camada.mascara };
    }

    fn escreve(p: *Passada) bool {
        if (!p.tem_pend) return true;
        p.esc.quadro(p.pend, p.pend_ms, p.protecao()) catch {
            p.falhou = true;
            return false;
        };
        p.tem_pend = false;
        if (p.esc.tamanho() > limite) {
            p.passou = true;
            return false;
        }
        return true;
    }

    fn f(ctx: *anyopaque, rgba: []const u8, sw: usize, sh: usize, ms: u32) bool {
        const p: *Passada = @ptrCast(@alignCast(ctx));
        if (stopping.load(.acquire)) return false;
        if (p.vistos >= p.total or p.ms >= lc.duracao_max_ms) return false;
        p.vistos += 1;
        p.ms += ms;
        progresso.store(@intCast(@min(1000, @as(u64, p.vistos) * 1000 / @max(p.total, 1))), .release);
        if (!p.saltos.entra()) {
            p.pend_ms +|= ms;
            return true;
        }
        if (!p.escreve()) return false;
        reduzir(rgba, sw, sh, p.reduzido, p.w, p.h);
        lc.compor(p.pend, p.reduzido, p.w, p.h, if (p.camada.barra > 0) p.camada.px else &.{}, p.camada.barra, if (p.camada.barra > 0) null else p.camada.px);
        p.pend_ms = ms;
        p.tem_pend = true;
        return true;
    }
};

/// Faz o GIF com a legenda, diminuindo até caber no limite, e grava na pasta temporária.
fn fazerGif(fz: *const Fazer) Feito {
    var plano: lc.Plano = .{};
    var tentativa: u32 = 0;
    while (tentativa < 8 and !stopping.load(.acquire)) : (tentativa += 1) {
        passada.store(tentativa, .release);
        progresso.store(0, .release);
        const dims = lc.escalar(fz.base, plano.escala);
        const w = dims[0];
        const h = dims[1];
        const camada = fazerCamada(&fz.fontes, fz.modo, fz.texto, w, h, fz.ponta) orelse return .{};
        defer camada.deinit();
        const out_h = h + camada.barra;
        if (w > 65535 or out_h > 65535) return .{};
        var esc = ge.Escritor.init(alloc, @intCast(w), @intCast(out_h), .{ .tolerancia = if (fz.gif) 0 else 3 }) catch return .{};
        defer esc.deinit();
        const pend = alloc.alloc(u8, @as(usize, w) * out_h * 4) catch return .{};
        defer alloc.free(pend);
        const red = alloc.alloc(u8, @as(usize, w) * h * 4) catch return .{};
        defer alloc.free(red);
        var p: Passada = .{
            .esc = &esc,
            .camada = &camada,
            .w = w,
            .h = h,
            .saltos = .{ .passo = plano.passo },
            .total = fz.total,
            .pend = pend,
            .reduzido = red,
        };
        _ = porQuadros(fonte.items, fz.url, fonte_video, .{ .ctx = &p, .f = Passada.f });
        if (stopping.load(.acquire) or p.falhou) return .{};
        if (!p.passou) _ = p.escreve();
        if (p.falhou) return .{};
        var bytes: u64 = esc.tamanho();
        if (p.passou) bytes = lc.estimar(bytes, p.vistos, fz.total);
        if (!p.passou and esc.quadros > 0) {
            const gif = esc.fim() catch return .{};
            defer alloc.free(gif);
            if (gif.len <= limite) return gravar(fz, gif, w, out_h, plano);
            bytes = gif.len;
        }
        switch (lc.proximo(plano, bytes, limite, @max(fz.base[0], fz.base[1]))) {
            // (Sem quadro nenhum: nada a fazer.)
            .coube => return .{},
            .tentar => |np| plano = np,
            .desistir => return .{ .grande = true },
        }
    }
    return .{};
}

fn gravar(fz: *const Fazer, gif: []const u8, w: u32, h: u32, plano: lc.Plano) Feito {
    var pb: [1100]u8 = undefined;
    const path = temporarios.novo(&pb, fz.nome[0..fz.nome_len]) orelse return .{};
    if (!c.SDL_SaveFile(path.ptr, gif.ptr, gif.len)) {
        temporarios.apagar(path);
        return .{};
    }
    const owned = alloc.dupeSentinel(u8, path, 0) catch {
        temporarios.apagar(path);
        return .{};
    };
    return .{ .path = owned, .size = gif.len, .w = w, .h = h, .plano = plano };
}

// --- A janela -------------------------------------------------------------------------------

const Fase = enum {
    /// Sem a opção dos GIFs de fora: explica e deixa ligar.
    sem_previas,
    baixando,
    pronto,
    sem_ffmpeg,
    falhou,
    fazendo,
};

const Dialogo = struct {
    titulo: []u8,
    /// O que a prévia anima (o do seletor) e o parado, se for imagem.
    mostra: []u8,
    fonte_url: []u8,
    video: bool,
    /// Tamanho que o site disse (0 = não disse).
    gif_w: u32,
    gif_h: u32,
    /// Onde o seletor estava (Cancelar volta para ele).
    picker_x: f32,
    picker_y: f32,
    fase: Fase,
    aberto: Aberto = .{},
    primeiro_tex: ?*c.SDL_Texture = null,
    modo: lc.Modo = .meme,
    texto: [lc.max_texto + 1]u8 = @splat(0),
    ponta: [2]f32 = .{ 0.3, 0.85 },
    fontes: Fontes = .{},
    camada: ?Camada = null,
    camada_sig: u64 = 0,
    camada_tex: ?*c.SDL_Texture = null,
    sem_fonte: bool = false,
    /// Nenhuma fonte tem as letras do texto (todas ficariam de fora).
    sem_letras: bool = false,
    /// Letras já procuradas no sistema (cada uma uma vez só).
    procuradas: [48]u21 = undefined,
    n_procuradas: usize = 0,
    grande: bool = false,
    erro_fazer: bool = false,
    canal: Id = 0,
    conta: Id = 0,
};

var dlg: ?Dialogo = null;
/// Texturas que saem no começo do próximo quadro (a deste quadro ainda pode desenhá-las).
var lixo: [4]?*c.SDL_Texture = @splat(null);

fn jogarFora(t: ?*c.SDL_Texture) void {
    const tex = t orelse return;
    for (&lixo) |*s| if (s.* == null) {
        s.* = tex;
        return;
    };
    // Sem lugar (não acontece: no máximo duas por quadro): sai já.
    c.SDL_DestroyTexture(tex);
}

fn esvaziarLixo() void {
    for (&lixo) |*s| if (s.*) |t| {
        c.SDL_DestroyTexture(t);
        s.* = null;
    };
}

/// O popup fechou (Esc, outro popup, Enviar): solta tudo antes de qualquer desenho do quadro.
pub fn varrer(st: *const state.State) void {
    esvaziarLixo();
    if (dlg != null and st.popup != .legenda_gif) fechar();
}

/// Solta a janela, a thread e as texturas. Só fora do desenho dela.
pub fn fechar() void {
    parar();
    const g: *Dialogo = if (dlg) |*x| x else return;
    if (g.primeiro_tex) |t| c.SDL_DestroyTexture(t);
    if (g.camada_tex) |t| c.SDL_DestroyTexture(t);
    if (g.camada) |cm| cm.deinit();
    if (g.aberto.primeiro) |p| alloc.free(p);
    alloc.free(g.titulo);
    alloc.free(g.mostra);
    alloc.free(g.fonte_url);
    dlg = null;
    fonte.clearAndFree(alloc);
}

/// O renderizador vai embora (a janela na bandeja): as texturas são refeitas no próximo
/// desenho, dos pixels guardados.
pub fn dropTexture() void {
    esvaziarLixo();
    const g: *Dialogo = if (dlg) |*x| x else return;
    if (g.primeiro_tex) |t| c.SDL_DestroyTexture(t);
    if (g.camada_tex) |t| c.SDL_DestroyTexture(t);
    g.primeiro_tex = null;
    g.camada_tex = null;
}

/// Ao fechar o app (antes da pasta temporária e do libcurl saírem).
pub fn shutdown() void {
    fechar();
    esvaziarLixo();
}

/// O GIF da `url` vem de fora (não do Discord nem da demonstração).
fn externo(url: []const u8) bool {
    return url.len > 0 and !std.mem.startsWith(u8, url, "demo:") and !std.mem.startsWith(u8, url, "file://") and !media_url.discordHost(url);
}

/// Abre a janela para o GIF `g` do seletor (que estava em x, y).
pub fn abrir(ctx: *d.Ctx, g: types.Gif, x: f32, y: f32) void {
    fechar();
    const f = lc.fonte(g.full, g.src) orelse return;
    const titulo = alloc.dupe(u8, if (g.title.len > 0) g.title else g.url) catch return;
    const mostra = alloc.dupe(u8, if (!media_url.isVideo(g.src)) g.src else if (g.preview.len > 0 and !media_url.isVideo(g.preview)) g.preview else "") catch {
        alloc.free(titulo);
        return;
    };
    const fonte_url = alloc.dupe(u8, f.url) catch {
        alloc.free(titulo);
        alloc.free(mostra);
        return;
    };
    dlg = .{
        .titulo = titulo,
        .mostra = mostra,
        .fonte_url = fonte_url,
        .video = f.video,
        .gif_w = g.width,
        .gif_h = g.height,
        .picker_x = x,
        .picker_y = y,
        .fase = .baixando,
    };
    const dg = &dlg.?;
    dg.fontes.n = ctx.fonts.legendaFontes(ctx.ui.name, &dg.fontes.lista);
    dg.sem_fonte = dg.fontes.n == 0;
    if (!ctx.st.settings.gif_hosts and externo(f.url)) dg.fase = .sem_previas else comecarAbrir(dg);
    ctx.popup(.legenda_gif);
}

fn comecarAbrir(g: *Dialogo) void {
    const url = alloc.dupe(u8, g.fonte_url) catch {
        g.fase = .falhou;
        return;
    };
    g.fase = .baixando;
    if (!start(.{ .abrir = .{ .url = url, .video = g.video } })) {
        alloc.free(url);
        g.fase = .falhou;
    }
}

/// Volta ao seletor (Cancelar, Esc, clique fora).
pub fn cancelar(ctx: *d.Ctx) void {
    const g = dlg orelse return popup.close(ctx);
    @import("gif_picker.zig").voltar(ctx, g.picker_x, g.picker_y);
}

/// O GIF pronto para subir (app.zig): o arquivo (c_allocator, passa para quem envia), o
/// canal e a conta de quando Enviar foi clicado, e o que mudou para caber no limite.
pub const Pronto = struct {
    path: [:0]u8,
    size: u64,
    w: u16,
    h: u16,
    canal: Id,
    conta: Id,
    plano: lc.Plano,
};

/// A thread terminou algo desde a última pergunta (a janela muda).
var atualizou = false;

pub fn mudou() bool {
    defer atualizou = false;
    return atualizou;
}

/// Thread da interface, a cada volta do laço: o que a thread terminou. Volta o GIF pronto
/// para enviar (a janela fecha), ou null.
pub fn pump(st: *state.State) ?Pronto {
    if (thread == null or !done.load(.acquire)) return null;
    c.SDL_WaitThread(thread, null);
    thread = null;
    atualizou = true;
    defer freeJob();
    const g: *Dialogo = if (dlg) |*x| x else {
        limparResultados();
        return null;
    };
    switch (job) {
        .abrir => {
            const a = res_aberto;
            res_aberto = .{};
            if (g.aberto.primeiro) |p| alloc.free(p);
            g.aberto = a;
            g.fase = if (a.ok) .pronto else if (a.sem_ffmpeg) .sem_ffmpeg else .falhou;
            return null;
        },
        .fazer => {
            const r = res_feito;
            res_feito = .{};
            g.fase = .pronto;
            const path = r.path orelse {
                g.grande = r.grande;
                g.erro_fazer = !r.grande;
                return null;
            };
            const out: Pronto = .{ .path = path, .size = r.size, .w = @intCast(@min(r.w, 65535)), .h = @intCast(@min(r.h, 65535)), .canal = g.canal, .conta = g.conta, .plano = r.plano };
            // Como escolher um GIF: o seletor fecha (a janela sai no próximo quadro).
            if (st.popup == .legenda_gif) {
                st.popup = .none;
                st.focus_input = true;
            }
            return out;
        },
    }
}

/// O tamanho base do GIF que sai (o que a thread achou, ou o que o site disse).
fn baseDe(g: *const Dialogo) [2]u32 {
    if (g.aberto.ok) return g.aberto.base;
    if (g.gif_w > 0 and g.gif_h > 0) return lc.tamanhoBase(g.gif_w, g.gif_h);
    return .{ 480, 270 };
}

fn textoDe(g: *const Dialogo) []const u8 {
    return std.mem.trim(u8, std.mem.sliceTo(&g.texto, 0), " \t\r\n");
}

/// A legenda da prévia, refeita quando o texto, o jeito, a ponta ou o tamanho mudam.
fn atualizarCamada(ctx: *d.Ctx, g: *Dialogo) void {
    const base = baseDe(g);
    const texto = textoDe(g);
    var hs = std.hash.Wyhash.init(@intFromEnum(g.modo));
    hs.update(texto);
    hs.update(std.mem.asBytes(&base));
    if (g.modo == .balao) hs.update(std.mem.asBytes(&g.ponta));
    const sig = hs.final() | 1;
    if (sig == g.camada_sig and (g.camada == null or g.camada_tex != null)) return;
    const outra = sig != g.camada_sig;
    g.camada_sig = sig;
    if (outra) {
        if (g.camada) |cm| cm.deinit();
        g.sem_letras = false;
        if (texto.len > 0 and !g.sem_fonte) completarFontes(ctx, g, texto);
        g.camada = if (texto.len == 0 or g.sem_fonte) null else fazerCamada(&g.fontes, g.modo, texto, base[0], base[1], g.ponta);
        if (texto.len > 0 and g.camada == null and !g.sem_fonte) {
            if (Letras.abrir(&g.fontes)) |l| {
                l.fechar();
                g.sem_letras = true;
            } else g.sem_fonte = true;
        }
    }
    const cm = g.camada orelse {
        jogarFora(g.camada_tex);
        g.camada_tex = null;
        return;
    };
    // Mesmo tamanho: só os pixels; outro tamanho: outra textura (a de antes sai depois).
    if (g.camada_tex) |t| {
        var tw: f32 = 0;
        var th: f32 = 0;
        _ = c.SDL_GetTextureSize(t, &tw, &th);
        if (@as(u32, @intFromFloat(tw)) != cm.w or @as(u32, @intFromFloat(th)) != cm.h) {
            jogarFora(t);
            g.camada_tex = null;
        }
    }
    if (g.camada_tex == null) g.camada_tex = novaTextura(ctx, cm.w, cm.h);
    if (g.camada_tex) |t| _ = c.SDL_UpdateTexture(t, null, cm.px.ptr, @intCast(cm.w * 4));
    ctx.images.texture_changed = true;
}

/// As letras do texto que nenhuma fonte da lista tem (japonês digitado com uma fonte só de
/// latim, por exemplo): procura no sistema uma que tenha, cada letra uma vez só e no máximo
/// algumas por vez (o fontconfig ordena todas as fontes a cada pergunta).
fn completarFontes(ctx: *d.Ctx, g: *Dialogo, texto: []const u8) void {
    if (g.fontes.n >= max_fontes or g.n_procuradas >= g.procuradas.len) return;
    const l = Letras.abrir(&g.fontes) orelse return;
    defer l.fechar();
    var novas: usize = 0;
    var it = std.unicode.Utf8View.initUnchecked(texto).iterator();
    while (it.nextCodepoint()) |cp| {
        if (cp <= ' ' or (cp >= 0x7F and cp < 0xA0)) continue;
        var gid: c_uint = 0;
        if (larper_tt_letra(l.tt, cp, &gid) >= 0) continue;
        if (std.mem.indexOfScalar(u21, g.procuradas[0..g.n_procuradas], cp) != null) continue;
        if (novas >= 4 or g.n_procuradas >= g.procuradas.len or g.fontes.n >= max_fontes) break;
        g.procuradas[g.n_procuradas] = cp;
        g.n_procuradas += 1;
        novas += 1;
        const fl = fonts.legendaFonteDe(ctx.fonts, cp) orelse continue;
        const ja = for (g.fontes.lista[0..g.fontes.n]) |e| {
            if (e.data.ptr == fl.data.ptr and e.index == fl.index) break true;
        } else false;
        if (ja) continue;
        g.fontes.lista[g.fontes.n] = fl;
        g.fontes.n += 1;
        _ = larper_tt_face(l.tt, fl.data.ptr, @intCast(fl.data.len), fl.index, fl.engrossar);
    }
}

fn novaTextura(ctx: *d.Ctx, w: u32, h: u32) ?*c.SDL_Texture {
    const r = ctx.images.renderer orelse return null;
    const t = c.SDL_CreateTexture(r, c.SDL_PIXELFORMAT_RGBA32, c.SDL_TEXTUREACCESS_STATIC, @intCast(w), @intCast(h)) orelse return null;
    _ = c.SDL_SetTextureScaleMode(t, c.SDL_SCALEMODE_LINEAR);
    _ = c.SDL_SetTextureBlendMode(t, c.SDL_BLENDMODE_BLEND);
    return t;
}

fn imagem(dl: *c.ImDrawList, t: *c.SDL_Texture, r: d.Rect) void {
    const ref: c.ImTextureRef = .{ ._TexData = null, ._TexID = @intFromPtr(t) };
    c.ImDrawList_AddImage(dl, ref, d.v(r.x, r.y), d.v(r.right(), r.bottom()));
}

/// Começa a fazer o GIF (Enviar).
fn enviar(ctx: *d.Ctx, g: *Dialogo) void {
    if (thread != null or !g.aberto.ok) return;
    const texto = alloc.dupe(u8, textoDe(g)) catch return;
    const url = alloc.dupe(u8, g.fonte_url) catch {
        alloc.free(texto);
        return;
    };
    var fz: Fazer = .{
        .url = url,
        .modo = g.modo,
        .texto = texto,
        .ponta = g.ponta,
        .fontes = g.fontes,
        .base = g.aberto.base,
        .total = g.aberto.total,
        .gif = g.aberto.gif,
        .nome = undefined,
        .nome_len = 0,
    };
    fz.nome_len = lc.nomeArquivo(&fz.nome, g.titulo).len;
    g.canal = ctx.st.activeChannel() orelse 0;
    g.conta = ctx.store.me;
    g.grande = false;
    g.erro_fazer = false;
    if (!start(.{ .fazer = fz })) {
        alloc.free(texto);
        alloc.free(url);
        g.erro_fazer = true;
        return;
    }
    g.fase = .fazendo;
}

// IDs das áreas clicáveis.
const id_modo: usize = 0x7C00;
const id_previa: usize = 0x7C10;
const id_enviar: usize = 0x7C11;
const id_cancelar: usize = 0x7C12;
const id_previas: usize = 0x7C13;

fn segmento(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, r: d.Rect, label: []const u8, on: bool) bool {
    const hb = d.hit(ctx, id, r);
    const radius = @max(ctx.th.radius, 2);
    if (on) {
        d.rect(dl, r, ctx.col(.accent), radius);
    } else if (hb.hovered) d.rect(dl, r, ctx.col(.hover), radius);
    const f = ctx.ui.get(.semibold);
    _ = d.textClipped(dl, f, 13, r.x + @max(6, (r.w - d.width(f, 13, label)) / 2), d.centerY(r, 13), if (on) ctx.col(.accent_text) else ctx.col(.text), label, r.w - 12);
    return hb.clicked;
}

/// O texto de estado embaixo da prévia (null = nenhum) e se é um problema.
fn estado(buf: []u8, g: *const Dialogo) ?struct { texto: []const u8, ruim: bool } {
    const mb = limite / (1024 * 1024);
    return switch (g.fase) {
        .sem_previas => null,
        .baixando => .{ .texto = i18n.tr("Baixando o GIF…", "Downloading the GIF…"), .ruim = false },
        .falhou => .{ .texto = i18n.tr("Não deu para abrir este GIF.", "Couldn't open this GIF."), .ruim = true },
        .sem_ffmpeg => .{ .texto = i18n.tr("Este GIF só existe em vídeo (MP4), e abrir vídeo precisa do FFmpeg, que não foi encontrado. Ele pode ser escolhido em Configurações → Chat → Vídeos.", "This GIF only exists as a video (MP4), and opening video needs FFmpeg, which wasn't found. You can pick it in Settings → Chat → Videos."), .ruim = true },
        .fazendo => blk: {
            const pct = progresso.load(.acquire) / 10;
            break :blk .{ .texto = if (passada.load(.acquire) == 0)
                i18n.fmt(buf, "Fazendo o GIF… {d}%", "Making the GIF… {d}%", .{pct})
            else
                i18n.fmt(buf, "Passou de {d} MB: fazendo menor… {d}%", "Over {d} MB: making it smaller… {d}%", .{ mb, pct }), .ruim = false };
        },
        .pronto => if (g.sem_fonte)
            .{ .texto = i18n.tr("Nenhuma fonte do sistema serve para a legenda.", "No system font works for the caption."), .ruim = true }
        else if (g.sem_letras)
            .{ .texto = i18n.tr("Nenhuma fonte do sistema tem as letras desta legenda.", "No system font has the letters in this caption."), .ruim = true }
        else if (g.grande)
            .{ .texto = i18n.fmt(buf, "Nem menor e com menos quadros o GIF coube em {d} MB.", "Even smaller and with fewer frames, the GIF didn't fit in {d} MB.", .{mb}), .ruim = true }
        else if (g.erro_fazer)
            .{ .texto = i18n.tr("Não deu para fazer o GIF.", "Couldn't make the GIF."), .ruim = true }
        else if (g.aberto.cortado)
            .{ .texto = i18n.fmt(buf, "Só os primeiros {d} s do GIF entram.", "Only the first {d} s of the GIF go in.", .{lc.duracao_max_ms / 1000}), .ruim = false }
        else
            null,
    };
}

pub fn draw(ctx: *d.Ctx) void {
    const g: *Dialogo = if (dlg) |*x| x else return popup.close(ctx);
    if (!ctx.st.settings.gif_caption) return cancelar(ctx);
    const fam = ctx.ui;
    const scale = ctx.io.*.DisplayFramebufferScale.x;
    // A opção ligada aqui mesmo: agora dá para baixar.
    if (g.fase == .sem_previas and ctx.st.settings.gif_hosts) {
        // (O app passa a opção para as threads no fim do quadro: a desta já sai com ela.)
        media_url.allow_gif_hosts.store(true, .release);
        comecarAbrir(g);
    }
    if (g.fase == .fazendo or g.fase == .baixando) anim.at(ctx.now_ms + 120);
    atualizarCamada(ctx, g);

    const base = baseDe(g);
    const barra: u32 = if (g.camada) |cm| cm.barra else 0;
    const bw: f32 = @floatFromInt(base[0]);
    const bh: f32 = @floatFromInt(base[1] + barra);
    const wd_want: f32 = 540;
    const iw_want = wd_want - 36;
    // A prévia cabe em até 340 de altura (menos numa janela baixa).
    const prev_max_h = std.math.clamp(ctx.win.h - 300, 120, 340);
    const k = @min(iw_want / bw, prev_max_h / bh);
    const pw = bw * k;
    const ph = bh * k;
    var sb: [200]u8 = undefined;
    const est = estado(&sb, g);
    const est_h: f32 = if (est) |e| inbox.wrapText(null, fam.get(.regular), 12.5, 0, 0, iw_want, e.texto, 4, ctx.col(.faint)) + 8 else 0;
    const dica_h: f32 = if (g.modo == .balao) 20 else 0;
    const previas_h: f32 = if (g.fase == .sem_previas) 64 else 0;
    const h: f32 = 50 + 38 + 44 + ph + 10 + dica_h + previas_h + est_h + 62;
    const r = forum.dialogRect(ctx, wd_want, h);
    const dl = popup.beginWindow("##legenda-gif", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "gif-caption-dialog", .{});
    const x = r.x + 18;
    const iw = r.w - 36;
    _ = d.textClipped(dl, fam.get(.bold), 17, x, r.y + 16, ctx.col(.text), i18n.tr("Legenda no GIF", "Caption GIF"), iw);
    var y = r.y + 50;

    // O jeito: a barra do meme ou o balão.
    const modos = [_]struct { m: lc.Modo, pt: []const u8, en: []const u8 }{
        .{ .m = .meme, .pt = "Barra de meme", .en = "Meme caption" },
        .{ .m = .balao, .pt = "Balão de fala", .en = "Speech bubble" },
    };
    const seg_w = @min(180, (iw - 6) / 2);
    const fundo: d.Rect = .{ .x = x - 3, .y = y - 3, .w = seg_w * 2 + 6, .h = 34 };
    d.rect(dl, fundo, ctx.col(.rail).mix(ctx.col(.surface), 0.35), @max(ctx.th.radius, 2) + 2);
    for (modos, 0..) |m, i| {
        const sr: d.Rect = .{ .x = x + @as(f32, @floatFromInt(i)) * seg_w, .y = y, .w = seg_w, .h = 28 };
        qa.mark(sr, "gif-caption-mode:{s}", .{@tagName(m.m)});
        if (segmento(ctx, dl, id_modo + i, sr, i18n.tr(m.pt, m.en), g.modo == m.m) and g.fase != .fazendo) g.modo = m.m;
    }
    y += 38;

    // O texto.
    const ir: d.Rect = .{ .x = x, .y = y, .w = iw, .h = 36 };
    qa.mark(ir, "gif-caption-text", .{});
    if (popup.appearing) c.ImGui_SetKeyboardFocusHere();
    const enter = forum.textInput(ctx, dl, ir, "##legenda-gif-texto", i18n.trZ("Escreva a legenda", "Write the caption").ptr, &g.texto, c.ImGuiInputTextFlags_EnterReturnsTrue);
    y += 44;

    // A prévia: o GIF animado do seletor (ou o primeiro quadro) com a legenda por cima.
    const pr: d.Rect = .{ .x = r.x + (r.w - pw) / 2, .y = y, .w = pw, .h = ph };
    const bar_h = @as(f32, @floatFromInt(barra)) * k;
    const img: d.Rect = .{ .x = pr.x, .y = pr.y + bar_h, .w = pw, .h = ph - bar_h };
    qa.mark(img, "gif-caption-preview", .{});
    d.rect(dl, pr, ctx.col(.rail), 0);
    var desenhou = false;
    const pode_ver = g.mostra.len > 0 and (ctx.st.settings.gif_hosts or !externo(g.mostra));
    if (pode_ver) switch (ctx.images.getEx(g.mostra, img.w * scale, img.h * scale, ctx.st.window_focused)) {
        .ready => |t| {
            c.ImDrawList_AddImage(dl, t.ref, d.v(img.x, img.y), d.v(img.right(), img.bottom()));
            desenhou = true;
        },
        else => {},
    };
    if (!desenhou) if (g.aberto.primeiro) |p| {
        if (g.primeiro_tex == null) {
            g.primeiro_tex = novaTextura(ctx, g.aberto.base[0], g.aberto.base[1]);
            if (g.primeiro_tex) |t| _ = c.SDL_UpdateTexture(t, null, p.ptr, @intCast(g.aberto.base[0] * 4));
        }
        if (g.primeiro_tex) |t| {
            imagem(dl, t, img);
            desenhou = true;
        }
    };
    if (!desenhou) {
        const f = fam.get(.medium);
        _ = d.textClipped(dl, f, 12, img.x + 8, d.centerY(img, 12), ctx.col(.muted), g.titulo, img.w - 16);
    }
    if (g.camada_tex) |t| imagem(dl, t, if (barra > 0) .{ .x = pr.x, .y = pr.y, .w = pw, .h = bar_h } else img);
    // No balão, o clique (ou o arrasto) na imagem escolhe para onde a ponta aponta.
    if (g.modo == .balao and g.fase != .fazendo) {
        const hb = d.hit(ctx, id_previa, img);
        if (hb.held or hb.clicked) {
            g.ponta = .{
                std.math.clamp((ctx.mouse.x - img.x) / @max(img.w, 1), 0, 1),
                std.math.clamp((ctx.mouse.y - img.y) / @max(img.h, 1), 0, 1),
            };
        }
        if (hb.hovered) c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_Hand);
    }
    y += ph + 10;
    if (g.modo == .balao) {
        _ = d.textClipped(dl, fam.get(.regular), 12.5, x, y, ctx.col(.faint), i18n.tr("Clique no GIF onde a ponta do balão deve apontar.", "Click the GIF where the bubble's tail should point."), iw);
        y += dica_h;
    }

    // Sem a opção dos GIFs de fora: o porquê e o botão de ligar.
    if (g.fase == .sem_previas) {
        const br: d.Rect = .{ .x = x, .y = y, .w = iw, .h = 56 };
        d.rect(dl, br, ctx.col(.elevated), 6);
        _ = d.textClipped(dl, fam.get(.regular), 12, br.x + 10, br.y + 9, ctx.col(.text), i18n.tr("Para legendar, o app baixa o GIF do site dos GIFs (KLIPY ou Tenor), que vê o seu IP.", "To caption it, the app downloads the GIF from the GIF site (KLIPY or Tenor), which sees your IP."), br.w - 20);
        const label = i18n.tr("Ligar prévias", "Turn on previews");
        const bf = fam.get(.semibold);
        const bb: d.Rect = .{ .x = br.x + 10, .y = br.y + 27, .w = d.width(bf, 12, label) + 18, .h = 22 };
        const bh2 = d.hit(ctx, id_previas, bb);
        qa.mark(bb, "gif-caption-previews-on", .{});
        d.rect(dl, bb, if (bh2.hovered) ctx.col(.accent).mix(d.Rgba.white, 0.12) else ctx.col(.accent), 5);
        d.text(dl, bf, 12, bb.x + 9, d.centerY(bb, 12), ctx.col(.accent_text), label);
        if (bh2.clicked) ctx.st.settings.gif_hosts = true;
        y += previas_h;
    }

    // O andamento, ou o que deu errado.
    if (est) |e| {
        if (g.fase == .fazendo) {
            const bar: d.Rect = .{ .x = x, .y = y + 2, .w = iw, .h = 4 };
            d.rect(dl, bar, ctx.col(.rail), 2);
            const frac = @as(f32, @floatFromInt(progresso.load(.acquire))) / 1000;
            d.rect(dl, .{ .x = bar.x, .y = bar.y, .w = @max(4, bar.w * frac), .h = bar.h }, ctx.col(.accent), 2);
            qa.mark(bar, "gif-caption-progress", .{});
            y += 10;
        }
        _ = inbox.wrapText(dl, fam.get(.regular), 12.5, x, y, iw, e.texto, 4, if (e.ruim) ctx.col(.danger) else ctx.col(.faint));
        qa.mark(.{ .x = x, .y = y, .w = iw, .h = 16 }, "gif-caption-status:{s}", .{@tagName(g.fase)});
    }

    // Enviar (faz o GIF e manda) e Cancelar (para e volta ao seletor).
    const pode = g.fase == .pronto and g.aberto.ok and textoDe(g).len > 0 and g.camada != null and ctx.st.activeChannel() != null;
    const lbl = i18n.tr("Enviar", "Send");
    const bwd = d.width(fam.get(.semibold), 13.5, lbl) + 36;
    const br: d.Rect = .{ .x = r.right() - 18 - bwd, .y = r.bottom() - 50, .w = bwd, .h = 34 };
    qa.mark(br, "gif-caption-send", .{});
    const go = forum.primary(ctx, dl, fam, id_enviar, br, lbl, pode);
    const cancel = i18n.tr("Cancelar", "Cancel");
    const cw = inbox.buttonWidth(ctx, cancel);
    const cr: d.Rect = .{ .x = br.x - cw - 10, .y = br.y + 3, .w = cw, .h = 28 };
    qa.mark(cr, "gif-caption-cancel", .{});
    if (inbox.button(ctx, dl, id_cancelar, cr, cancel, false)) return cancelar(ctx);
    if ((go or enter) and pode) enviar(ctx, g);
}
