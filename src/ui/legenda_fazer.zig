//! A legenda dos GIFs, o lado da thread (a janela é ui/legenda_gif.zig): baixa ou lê o
//! original, passa por ele quadro a quadro e faz o arquivo que sai: um GIF
//! (core/gif_escrita.zig), ou um PNG quando o original é uma imagem parada. É uma thread só,
//! de prioridade baixa, com um trabalho por vez: abrir o original (o tamanho, os tempos, os
//! quadros da prévia) ou fazer o arquivo. Fazer para a qualquer quadro (`pedirParada`).
//!
//! O original pode ser hostil (vem da internet ou do disco): o tamanho do arquivo, os lados, a
//! área, os quadros e a duração têm teto antes de qualquer memória ser pedida, e um arquivo
//! quebrado é só "não deu para abrir".
const std = @import("std");
const c = @import("c");
const images = @import("images.zig");
const lr = @import("legenda_render.zig");
const platform = @import("../platform/window.zig");
const temporarios = @import("../platform/temporarios.zig");
const ffmpeg = @import("../platform/ffmpeg.zig");
const media_url = @import("../net/media_url.zig");
const lc = @import("../core/legenda_gif.zig");
const pj = @import("../core/legenda_projeto.zig");
const ge = @import("../core/gif_escrita.zig");
const ie = @import("../core/imagem_edicao.zig");
const metadados = @import("../core/metadados.zig");
const png = @import("../core/png_escrita.zig");
const envio = @import("../core/envio.zig");
const resample = @import("../core/resample.zig");

const alloc = std.heap.c_allocator;

/// O limite de envio de um arquivo (o mesmo das outras partes do app).
pub const limite: u64 = envio.max_upload;
/// O maior arquivo do computador que abre aqui, e a maior imagem parada (em pixels).
pub const max_arquivo: u64 = 64 * 1024 * 1024;
const max_area: u64 = 40_000_000;
/// O lado em que um vídeo e as imagens da demonstração são decodificados (o maior GIF que sai).
const lado_video: u16 = 640;

/// Um arquivo do computador: "file://" e o caminho como o sistema dá, sem escapar nada.
pub const prefixo_arquivo = "file://";

// --- Os quadros do original -------------------------------------------------------------------

/// Quem recebe cada quadro do original (RGBA sw×sh, a memória é de quem decodifica) e quanto
/// ele dura. false = parar.
const Receptor = struct {
    ctx: *anyopaque,
    f: *const fn (ctx: *anyopaque, rgba: []const u8, sw: usize, sh: usize, ms: u32) bool,
};

/// Decodifica `bytes` (GIF, WebP, outra imagem, ou o vídeo com o FFmpeg) quadro a quadro,
/// sem o limite de tempo das imagens da conversa (quem recebe codifica enquanto isso).
fn porQuadros(bytes: []const u8, url: []const u8, video: bool, r: Receptor) void {
    if (std.mem.startsWith(u8, url, "demo:")) {
        const px = images.demoFrames(url, lado_video, &stopping);
        defer px.deinit();
        for (px.frames) |f| if (!r.f(r.ctx, f.data, px.w, px.h, f.delay_ms)) break;
        return;
    }
    if (bytes.len < 12 or bytes.len > std.math.maxInt(c_int)) return;
    if (std.mem.startsWith(u8, bytes, "GIF8")) {
        if (!media_url.gifSizeAllowed(bytes)) return;
        const it = c.larper_gif_open(bytes.ptr, @intCast(bytes.len)) orelse return;
        defer c.larper_gif_close(it);
        var w: c_int = 0;
        var h: c_int = 0;
        var ms: c_int = 0;
        while (c.larper_gif_next(it, &w, &h, &ms)) |p| {
            if (stopping.load(.acquire) or w <= 0 or h <= 0) break;
            const sw: usize = @intCast(w);
            const sh: usize = @intCast(h);
            if (!r.f(r.ctx, p[0 .. sw * sh * 4], sw, sh, images.gifDelay(ms))) break;
        }
        return;
    }
    if (std.mem.eql(u8, bytes[0..4], "RIFF") and std.mem.eql(u8, bytes[8..12], "WEBP")) {
        _ = webp(bytes, r);
        return;
    }
    if (ffmpeg.looksLikeVideo(bytes)) {
        if (!video) return;
        const Ponte = struct {
            r: Receptor,
            fn f(ctx: *anyopaque, rgba: []const u8, sw: usize, sh: usize, ms: u32) bool {
                const p: *@This() = @ptrCast(@alignCast(ctx));
                return p.r.f(p.r.ctx, rgba, sw, sh, ms);
            }
        };
        var ponte: Ponte = .{ .r = r };
        const tap: images.Tap = .{ .ctx = &ponte, .frame = Ponte.f, .sem_prazo = true };
        const px = images.decodeFrames(bytes, lado_video, &stopping, true, &tap);
        px.deinit();
        return;
    }
    // Uma imagem parada: um quadro só, já em pé (a foto do celular vem deitada com a orientação
    // no Exif).
    var w: c_int = 0;
    var h: c_int = 0;
    var comp: c_int = 0;
    if (c.stbi_info_from_memory(bytes.ptr, @intCast(bytes.len), &w, &h, &comp) == 0 or w <= 0 or h <= 0 or w > 16384 or h > 16384) return;
    if (@as(u64, @intCast(w)) * @as(u64, @intCast(h)) > max_area) return;
    const p = c.stbi_load_from_memory(bytes.ptr, @intCast(bytes.len), &w, &h, &comp, 4) orelse return;
    defer c.stbi_image_free(p);
    if (w <= 0 or h <= 0 or @as(u64, @intCast(w)) * @as(u64, @intCast(h)) > max_area) return;
    const sw: u32 = @intCast(w);
    const sh: u32 = @intCast(h);
    const n = @as(usize, sw) * sh * 4;
    const o = metadados.orientacao(bytes);
    if (o >= 2 and o <= 8) {
        const em_pe = alloc.alloc(u8, n) catch return;
        defer alloc.free(em_pe);
        ie.orientar(p[0..n], sw, sh, o, em_pe);
        const t = ie.tamanhoOrientado(sw, sh, o);
        _ = r.f(r.ctx, em_pe, t[0], t[1], 1000);
        return;
    }
    _ = r.f(r.ctx, p[0..n], sw, sh, 1000);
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

/// Corta, reduz, gira e espelha cada quadro. As memórias do meio do caminho ficam de um quadro
/// para o outro.
pub const Enquadrar = struct {
    recorte: std.ArrayList(u8) = .empty,
    meio: std.ArrayList(u8) = .empty,

    pub fn deinit(e: *Enquadrar) void {
        e.recorte.deinit(alloc);
        e.meio.deinit(alloc);
    }

    pub fn fazer(e: *Enquadrar, p: *const pj.Projeto, src_in: []const u8, sw: usize, sh: usize, dst: []u8, dw: u32, dh: u32) !void {
        var src = src_in;
        const r = pj.retOriginal(p, @intCast(sw), @intCast(sh));
        if (r[2] != sw or r[3] != sh) {
            const lin = @as(usize, r[2]) * 4;
            try e.recorte.resize(alloc, lin * r[3]);
            for (0..r[3]) |y| {
                const o = ((r[1] + y) * sw + r[0]) * 4;
                @memcpy(e.recorte.items[y * lin ..][0..lin], src[o..][0..lin]);
            }
            src = e.recorte.items;
        }
        const est = &p.estilo;
        if (p.giro == 0 and !est.espelhar and !est.espelhar_v) return reduzir(src, r[2], r[3], dst, dw, dh);
        const m = pj.orientado(dw, dh, p.giro);
        try e.meio.resize(alloc, @as(usize, dw) * dh * 4);
        reduzir(src, r[2], r[3], e.meio.items, m[0], m[1]);
        pj.orientar(e.meio.items, dst, dw, dh, p.giro, est.espelhar, est.espelhar_v);
    }
};

// --- A thread -----------------------------------------------------------------------------

pub const Fazer = struct {
    p: pj.Projeto,
    conj: lr.Conjunto,
    /// O original: o tamanho, quantos quadros entram e quanto duram.
    w: u32,
    h: u32,
    total: u32,
    total_ms: u32,
    /// GIF de verdade (as cores dele não variam parado; WebP e vídeo variam um pouco).
    gif: bool,
    nome: [48]u8 = undefined,
    nome_len: usize = 0,
};

const Job = union(enum) { abrir: bool, fazer };

/// Um quadro leve do original (até `prev_lado`) para a prévia tocar na hora qualquer trecho,
/// velocidade, ordem e filtro.
pub const PreviaQuadro = struct {
    rgba: []u8,
    ms: u32,
    /// Quando ele começa no original.
    t: u32 = 0,
};
const prev_lado: u32 = 480;
const prev_quadros: usize = 120;
const prev_bytes: usize = 64 * 1024 * 1024;
/// O primeiro quadro guardado inteiro: a imagem parada aparece nele.
const primeiro_lado: f32 = 1080;

/// O que a thread achou do original.
pub const Aberto = struct {
    ok: bool = false,
    sem_ffmpeg: bool = false,
    w: u32 = 0,
    h: u32 = 0,
    total: u32 = 0,
    total_ms: u32 = 0,
    /// O que ficou de fora do original (passou dos 30 s ou dos 900 quadros).
    corte: lc.Corte = .nenhum,
    primeiro: ?[]u8 = null,
    pri_w: u32 = 0,
    pri_h: u32 = 0,
    prev_w: u32 = 0,
    prev_h: u32 = 0,
    previa: []PreviaQuadro = &.{},
    gif: bool = false,

    pub fn parada(a: *const Aberto) bool {
        return a.total == 1;
    }

    pub fn free(a: *Aberto) void {
        if (a.primeiro) |p| alloc.free(p);
        for (a.previa) |q| alloc.free(q.rgba);
        if (a.previa.len > 0) alloc.free(a.previa);
        a.* = .{};
    }
};

pub const Feito = struct {
    path: ?[:0]u8 = null,
    size: u64 = 0,
    w: u32 = 0,
    h: u32 = 0,
    quadros: u32 = 0,
    plano: lc.Plano = .{},
    /// Nem menor e com menos quadros coube no limite.
    grande: bool = false,
    /// Nenhuma fonte serviu.
    sem_fonte: bool = false,
    /// Pararam no meio.
    parado: bool = false,
    /// No reverso e no vai-e-volta, até onde do original (ms) coube na memória, se não
    /// coube tudo.
    cortou_ms: ?u64 = null,

    /// Apaga o arquivo (ninguém vai usar).
    pub fn jogar(f: *Feito) void {
        if (f.path) |p| {
            temporarios.apagar(p);
            alloc.free(p);
        }
        f.* = .{};
    }
};

// A thread lê `job`, `pedido` e `tarefa` e escreve o resultado antes de `done`; a da interface
// só mexe neles depois de `done` (e `fonte` fica com a thread enquanto ela roda).
var wake_type: u32 = 0;
var thread: ?*c.SDL_Thread = null;
var job: Job = .{ .abrir = false };
var tarefa: Fazer = undefined;
/// O endereço do trabalho de agora: a vaga é a única dona (lc.entregar).
var pedido: lc.Pedido = .{};
var done: std.atomic.Value(bool) = .init(false);
var stopping: std.atomic.Value(bool) = .init(false);
/// Andamento da passada de agora (0 a 1000) e qual passada (0 = a primeira).
pub var progresso: std.atomic.Value(u32) = .init(0);
pub var passada: std.atomic.Value(u32) = .init(0);
/// O tamanho que o arquivo deve ter, pelo que já saiu (0 = ainda não dá para dizer).
pub var previsto: std.atomic.Value(u64) = .init(0);
var res_aberto: Aberto = .{};
var res_feito: Feito = .{};
/// O arquivo do original, baixado uma vez (a thread que abre escreve; a que faz lê).
var fonte: std.ArrayList(u8) = .empty;
var fonte_video = false;

pub fn init(wake: u32) void {
    wake_type = wake;
}

/// Começa o trabalho `j` no endereço `url`. false = já há um rodando, ou a thread não nasceu.
fn start(j: Job, url: []const u8) bool {
    const Criar = struct {
        fn f(_: void) bool {
            thread = c.SDL_CreateThread(work, "legenda-gif", null);
            if (thread == null) std.log.warn("não consegui criar a thread da legenda dos GIFs", .{});
            return thread != null;
        }
    };
    if (thread != null) return false;
    var p = lc.Pedido.novo(alloc, url, "", "") catch return false;
    job = j;
    done.store(false, .release);
    stopping.store(false, .release);
    progresso.store(0, .release);
    passada.store(0, .release);
    previsto.store(0, .release);
    return lc.entregar(alloc, &pedido, &p, false, {}, Criar.f);
}

/// Abre o original. `video`: só existe em vídeo (pela extensão).
pub fn abrir(url: []const u8, video: bool) bool {
    return start(.{ .abrir = video }, url);
}

pub fn fazer(f: *const Fazer, url: []const u8) bool {
    if (thread != null) return false;
    tarefa = f.*;
    return start(.fazer, url);
}

pub fn ocupada() bool {
    return thread != null;
}

/// Pede para a thread parar, sem esperar: o que ela fez vai embora quando ela sair (`colher`).
pub fn pedirParada() void {
    if (thread != null) stopping.store(true, .release);
}

/// Para a thread e espera (a janela fechou, o app vai fechar), e solta o original.
pub fn encerrar() void {
    if (thread) |t| {
        stopping.store(true, .release);
        c.SDL_WaitThread(t, null);
        thread = null;
        pedido.soltar(alloc);
        res_aberto.free();
        res_feito.jogar();
    }
    fonte.clearAndFree(alloc);
}

pub const Resultado = union(enum) { abriu: Aberto, fez: Feito };

/// Thread da interface: o que a thread terminou, uma vez só. Quem chama fica dono.
pub fn colher() ?Resultado {
    if (thread == null or !done.load(.acquire)) return null;
    c.SDL_WaitThread(thread, null);
    thread = null;
    pedido.soltar(alloc);
    switch (job) {
        .abrir => {
            defer res_aberto = .{};
            return .{ .abriu = res_aberto };
        },
        .fazer => {
            defer res_feito = .{};
            if (stopping.load(.acquire)) {
                res_feito.jogar();
                res_feito.parado = true;
            }
            return .{ .fez = res_feito };
        },
    }
}

/// Só o QA: segura a thread antes de começar a fazer o GIF (até soltar ou parar), para o
/// QA ver a janela fazendo e mexer nela nesse meio-tempo.
pub var qa_segurar: std.atomic.Value(bool) = .init(false);

fn work(_: ?*anyopaque) callconv(.c) c_int {
    // Nunca disputa a CPU com a interface.
    _ = c.SDL_SetCurrentThreadPriority(c.SDL_THREAD_PRIORITY_LOW);
    switch (job) {
        .abrir => |video| res_aberto = abrirFonte(pedido.url, video),
        .fazer => {
            while (qa_segurar.load(.acquire) and !stopping.load(.acquire)) c.SDL_Delay(5);
            res_feito = fazerArquivo(&tarefa);
        },
    }
    done.store(true, .release);
    platform.Window.wake(wake_type, .media);
    return 0;
}

/// Lê um arquivo do computador para `fonte`: só arquivo comum (nada de dispositivo ou pipe,
/// que não têm fim) e até `max_arquivo`.
fn lerArquivo(caminho: []const u8) bool {
    var pb: [4096]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&pb, "{s}", .{caminho}, 0) catch return false;
    var info: c.SDL_PathInfo = undefined;
    if (!c.SDL_GetPathInfo(z.ptr, &info) or info.type != c.SDL_PATHTYPE_FILE or info.size == 0 or info.size > max_arquivo) return false;
    const io = c.SDL_IOFromFile(z.ptr, "rb") orelse return false;
    defer _ = c.SDL_CloseIO(io);
    // O arquivo pode mudar de tamanho enquanto é lido: vale o que foi conferido.
    fonte.resize(alloc, @intCast(info.size)) catch return false;
    var n: usize = 0;
    while (n < fonte.items.len) {
        if (stopping.load(.acquire)) return false;
        const k = c.SDL_ReadIO(io, fonte.items.ptr + n, @min(fonte.items.len - n, 1 << 20));
        if (k == 0) break;
        n += k;
    }
    fonte.shrinkRetainingCapacity(n);
    return n > 0;
}

/// Baixa (ou lê) o original e passa por ele uma vez: o tamanho, os tempos, o primeiro quadro e
/// os da prévia.
fn abrirFonte(url: []const u8, video: bool) Aberto {
    fonte.clearRetainingCapacity();
    fonte_video = false;
    const demo = std.mem.startsWith(u8, url, "demo:");
    if (std.mem.startsWith(u8, url, prefixo_arquivo)) {
        if (!lerArquivo(url[prefixo_arquivo.len..])) return .{};
        if (ffmpeg.looksLikeVideo(fonte.items)) {
            if (!(ffmpeg.known() orelse ffmpeg.tem())) return .{ .sem_ffmpeg = true };
            fonte_video = true;
        }
    } else if (!demo) {
        var allow_video = video;
        if (video) {
            if (!lc.videoPermitido(url)) return .{};
            if (!(ffmpeg.known() orelse ffmpeg.tem())) return .{ .sem_ffmpeg = true };
        }
        var curl: ?*c.CURL = null;
        defer if (curl) |h| c.curl_easy_cleanup(h);
        // Do Discord, o guardado pode ser a cópia reduzida da conversa: só o original serve.
        const guardado = images.recentOriginal(url, &fonte) or (!media_url.discordHost(url) and images.cachedSource(url, &fonte));
        if (!guardado) {
            fonte.clearRetainingCapacity();
            if (!images.downloadSource(&curl, url, 2048, &fonte, &stopping, &allow_video)) return .{};
        }
        if (ffmpeg.looksLikeVideo(fonte.items)) {
            // A página antiga do Tenor só tinha o MP4 (allow_video veio de lá), ou o
            // endereço era de vídeo mesmo.
            if (!allow_video and !lc.videoPermitido(url)) return .{};
            if (!(ffmpeg.known() orelse ffmpeg.tem())) return .{ .sem_ffmpeg = true };
            fonte_video = true;
        }
    }
    var conta: Conta = .{};
    porQuadros(fonte.items, url, fonte_video, .{ .ctx = &conta, .f = Conta.f });
    if (conta.r.total == 0 or stopping.load(.acquire)) {
        conta.deinit();
        return .{};
    }
    conta.r.previa = conta.amostra.lista.toOwnedSlice(alloc) catch blk: {
        conta.amostra.deinit(alloc, Conta.soltar);
        break :blk &.{};
    };
    var t: u32 = 0;
    for (conta.r.previa) |*q| {
        q.t = t;
        t +|= q.ms;
    }
    conta.r.total_ms = @intCast(@min(conta.ms, std.math.maxInt(u32)));
    conta.r.ok = true;
    conta.r.gif = std.mem.startsWith(u8, fonte.items, "GIF8") or demo;
    return conta.r;
}

const Amostra = lc.AmostraPrevia(PreviaQuadro);
const Conta = struct {
    r: Aberto = .{},
    ms: u64 = 0,
    /// Os quadros da prévia espalhados pelo GIF inteiro (não só os primeiros).
    amostra: Amostra = Amostra.init(2),

    fn soltar(q: PreviaQuadro) void {
        alloc.free(q.rgba);
    }

    fn deinit(k: *Conta) void {
        k.amostra.deinit(alloc, soltar);
        if (k.r.primeiro) |p| alloc.free(p);
        k.r = .{};
    }

    fn f(ctx: *anyopaque, rgba: []const u8, sw: usize, sh: usize, ms: u32) bool {
        const k: *Conta = @ptrCast(@alignCast(ctx));
        if (k.r.total == 0) k.comecar(rgba, sw, sh);
        const corte = lc.corteEm(k.r.total, k.ms);
        if (corte != .nenhum) {
            k.r.corte = corte;
            return false;
        }
        const pw: usize = k.r.prev_w;
        const ph: usize = k.r.prev_h;
        const psz = pw * ph * 4;
        const dur = @max(ms, 20);
        if (psz > 0 and k.amostra.chega(dur, soltar)) {
            if (alloc.alloc(u8, psz)) |pb| {
                if (sw == pw and sh == ph) {
                    @memcpy(pb, rgba[0..psz]);
                } else {
                    images.resize(rgba[0 .. sw * sh * 4], sw, sh, pb, pw, ph);
                }
                lc.achatarSobreBranco(pb);
                k.amostra.por(alloc, .{ .rgba = pb, .ms = dur }) catch {
                    alloc.free(pb);
                    k.amostra.somar(dur);
                };
            } else |_| k.amostra.somar(dur);
        }
        k.r.total += 1;
        k.ms += dur;
        return !stopping.load(.acquire);
    }

    fn comecar(k: *Conta, rgba: []const u8, sw: usize, sh: usize) void {
        const r = &k.r;
        r.w = @intCast(sw);
        r.h = @intCast(sh);
        const lado: f32 = @floatFromInt(@max(sw, sh));
        const pri = lc.escalar(.{ r.w, r.h }, @min(1, primeiro_lado / lado));
        if (alloc.alloc(u8, @as(usize, pri[0]) * pri[1] * 4)) |p| {
            reduzir(rgba, sw, sh, p, pri[0], pri[1]);
            // O transparente como sai no GIF: branco.
            lc.achatarSobreBranco(p);
            r.primeiro = p;
            r.pri_w = pri[0];
            r.pri_h = pri[1];
        } else |_| {}
        const prev = lc.escalar(.{ r.w, r.h }, @min(1, @as(f32, prev_lado) / lado));
        r.prev_w = prev[0];
        r.prev_h = prev[1];
        k.amostra = Amostra.init(@min(prev_quadros, prev_bytes / @max(@as(usize, prev[0]) * prev[1] * 4, 1)));
    }
};

// --- Fazer o arquivo -------------------------------------------------------------------------

/// Onde os quadros viram GIF: cada um com os textos daquele instante (juntados na hora) e o
/// ritmo suave.
const Saida = struct {
    esc: *ge.Escritor,
    cena: *lr.Cena,
    ritmo: lc.Ritmo,
    estilo: *const lc.Estilo,
    /// O quadro pendente, já composto, esperando o tempo dele.
    pend: []u8,
    /// Quanto do trecho já passou e quanto há (ms), para a conta do tamanho.
    ms: u64 = 0,
    ms_total: u64,
    passou: bool = false,
    falhou: bool = false,

    /// Chegou um quadro de `ms`: true = ele vira o pendente (componha com `compor`), false =
    /// o tempo dele foi para o pendente, null = parar (passou do limite ou deu erro).
    fn chega(s: *Saida, ms: u32) ?bool {
        s.ms += ms;
        return switch (s.ritmo.proximo(ms)) {
            .acumular => false,
            .guardar => true,
            .emitir => |dms| if (s.escrever(dms)) true else null,
        };
    }

    fn compor(s: *Saida, px: []const u8, bpp: u8, idx: u32, vis: u8) void {
        s.cena.preparar(vis);
        s.cena.compor(s.pend, px, bpp, s.estilo, idx);
    }

    fn escrever(s: *Saida, dms: u32) bool {
        s.esc.quadro(s.pend, dms, .{ .mascara = s.cena.mascara }) catch {
            s.falhou = true;
            return false;
        };
        const n = s.esc.tamanho();
        // Com pouco andado a conta ainda pula muito.
        if (s.ms * 8 >= s.ms_total) previsto.store(s.estimado(), .release);
        if (n > limite) {
            s.passou = true;
            return false;
        }
        return true;
    }

    fn estimado(s: *const Saida) u64 {
        return lc.estimar(s.esc.tamanho(), @intCast(@min(s.ms, std.math.maxInt(u32))), @intCast(@min(s.ms_total, std.math.maxInt(u32))));
    }

    /// O último pendente.
    fn fechar(s: *Saida) void {
        if (s.passou or s.falhou) return;
        if (s.ritmo.fechar()) |dms| _ = s.escrever(dms);
    }
};

/// Anda pelo original: quais quadros caem no trecho e com quanto tempo.
const Trecho = struct {
    fz: *const Fazer,
    tr: [2]u32,
    vistos: u32 = 0,
    t: u64 = 0,

    const Quadro = struct { ms: u32, vis: u8 };

    fn acabou(k: *const Trecho) bool {
        return k.vistos >= k.fz.total or k.t >= k.tr[1];
    }

    /// Mais um quadro de `ms`: null = fica de fora.
    fn anda(k: *Trecho, ms_raw: u32) ?Quadro {
        const ms = @max(ms_raw, 20);
        const t0 = k.t;
        k.t += ms;
        k.vistos += 1;
        const d = pj.dentro(t0, ms, k.tr);
        if (d == 0) return null;
        return .{ .ms = d, .vis = pj.visiveis(&k.fz.p, @max(t0, k.tr[0]), k.fz.total_ms) };
    }

    /// Quanto do trecho já passou (0 a `max`).
    fn andamento(k: *const Trecho, max: u32) u32 {
        return @intCast(@min(max, @min(k.t, k.tr[1]) * max / @max(k.tr[1], 1)));
    }
};

/// Uma passada na ordem do original: cada quadro vai direto para a saída.
const Passada = struct {
    saida: *Saida,
    enq: Enquadrar = .{},
    pronto: []u8,
    saltos: lc.Saltos,
    k: Trecho,

    fn f(ctx: *anyopaque, rgba: []const u8, sw: usize, sh: usize, ms: u32) bool {
        const p: *Passada = @ptrCast(@alignCast(ctx));
        if (stopping.load(.acquire) or p.k.acabou()) return false;
        const q = p.k.anda(ms) orelse return !p.k.acabou();
        progresso.store(p.k.andamento(1000), .release);
        const s = p.saida;
        if (!p.saltos.entra()) {
            // Quadro pulado pelo plano de redução: soma o tempo dele no quadro pendente.
            s.ritmo.acc_ms += @as(f32, @floatFromInt(q.ms)) / std.math.clamp(s.ritmo.velocidade, 0.25, 4.0);
            s.ms += q.ms;
            return true;
        }
        const vai = s.chega(q.ms) orelse return false;
        if (vai) {
            p.enq.fazer(&p.k.fz.p, rgba, sw, sh, p.pronto, s.cena.w, s.cena.h) catch {
                s.falhou = true;
                return false;
            };
            s.compor(p.pronto, 4, p.k.vistos, q.vis);
        }
        return true;
    }
};

/// A memória dos quadros guardados para o reverso e o vai-e-volta (lc.Filme guarda só o
/// que muda de um para o outro: um GIF comum cabe inteiro).
const max_mem_reverso: usize = 128 * 1024 * 1024;

/// Guarda os quadros (já no tamanho, em RGB, sem a legenda) para tocar de trás para a frente.
const Coletor = struct {
    filme: *lc.Filme,
    /// Os textos que aparecem em cada quadro guardado.
    vis: std.ArrayList(u8) = .empty,
    enq: Enquadrar = .{},
    saltos: lc.Saltos,
    k: Trecho,
    w: u32,
    h: u32,
    pronto: []u8,
    rgb: []u8,
    /// Até onde do original (ms) vão os quadros guardados.
    ms_guardado: u64 = 0,
    falhou: bool = false,

    fn f(ctx: *anyopaque, rgba: []const u8, sw: usize, sh: usize, ms: u32) bool {
        const co: *Coletor = @ptrCast(@alignCast(ctx));
        if (stopping.load(.acquire) or co.k.acabou()) return false;
        const q = co.k.anda(ms) orelse return !co.k.acabou();
        progresso.store(co.k.andamento(450), .release);
        const coube = co.guardar(rgba, sw, sh, q) catch {
            co.falhou = true;
            return false;
        };
        // Não coube na memória: o resto do original fica de fora (o aviso diz até onde foi).
        if (!coube) return false;
        co.ms_guardado = co.k.t;
        return true;
    }

    fn guardar(co: *Coletor, rgba: []const u8, sw: usize, sh: usize, q: Trecho.Quadro) !bool {
        if (!co.saltos.entra()) {
            co.filme.somar(q.ms);
            return !co.filme.cortou;
        }
        try co.enq.fazer(&co.k.fz.p, rgba, sw, sh, co.pronto, co.w, co.h);
        lc.rgbSobreBranco(co.rgb, co.pronto);
        try co.vis.ensureUnusedCapacity(alloc, 1);
        if (!try co.filme.por(co.rgb, q.ms, co.k.vistos)) return false;
        co.vis.appendAssumeCapacity(q.vis);
        return true;
    }

    fn deinit(co: *Coletor) void {
        co.vis.deinit(alloc);
        co.enq.deinit();
    }
};

fn opcoesDe(q: pj.Qualidade, gif: bool) ge.Opcoes {
    const base: u8 = if (gif) 0 else 3;
    return switch (q) {
        .alta => .{ .tolerancia = base },
        .media => .{ .tolerancia = base + 5, .cores = 128 },
        .leve => .{ .tolerancia = base + 10, .cores = 64, .pontilhar = false },
    };
}

/// Faz o arquivo, diminuindo até caber no limite, e grava na pasta temporária.
fn fazerArquivo(fz: *const Fazer) Feito {
    var fazendo: Fazendo = .{ .fz = fz };
    const lado = if (fz.total == 1) fz.p.lado_img else fz.p.lado_gif;
    const base = pj.dims(&fz.p, fz.w, fz.h, lado);
    fazendo.base = base;
    return switch (lc.reduzirAteCaber(&fazendo, Fazendo.passar, limite, @max(base[0], base[1]))) {
        .pronto => fazendo.feito,
        .falhou => .{ .sem_fonte = fazendo.sem_fonte },
        .grande => .{ .grande = true },
    };
}

const Fazendo = struct {
    fz: *const Fazer,
    base: [2]u32 = .{ 1, 1 },
    feito: Feito = .{},
    sem_fonte: bool = false,

    fn passar(fd: *Fazendo, plano: lc.Plano, t: u32) lc.Passo {
        passada.store(t, .release);
        progresso.store(0, .release);
        previsto.store(0, .release);
        return fd.tentar(plano) catch |e| {
            if (e == error.SemFonte) fd.sem_fonte = true;
            return .falhou;
        };
    }

    /// Uma passada com o plano `plano`.
    fn tentar(fd: *Fazendo, plano: lc.Plano) !lc.Passo {
        if (stopping.load(.acquire)) return .falhou;
        const fz = fd.fz;
        const dims = lc.escalar(fd.base, plano.escala);
        const w = dims[0];
        const h = dims[1];
        var cena = try lr.Cena.montar(&fz.p, &fz.conj, w, h);
        defer cena.deinit();
        const out_h = cena.altura();
        if (w > 65535 or out_h > 65535) return .falhou;
        const pronto = try alloc.alloc(u8, @as(usize, w) * h * 4);
        defer alloc.free(pronto);
        const pend = try alloc.alloc(u8, @as(usize, w) * out_h * 4);
        defer alloc.free(pend);
        const est = &fz.p.estilo;
        const k: Trecho = .{ .fz = fz, .tr = fz.p.trecho(fz.total_ms) };
        if (fz.total == 1) return fd.parada(&cena, plano, pronto, pend);

        var esc = try ge.Escritor.init(alloc, @intCast(w), @intCast(out_h), opcoesDe(fz.p.qualidade, fz.gif));
        defer esc.deinit();
        const dur: u64 = k.tr[1] - k.tr[0];
        var s: Saida = .{ .esc = &esc, .cena = &cena, .ritmo = .{ .velocidade = est.velocidade }, .estilo = est, .pend = pend, .ms_total = dur };
        var cortou_ms: ?u64 = null;

        if (est.reproducao == .normal) {
            var p: Passada = .{ .saida = &s, .pronto = pronto, .saltos = .{ .passo = plano.passo }, .k = k };
            defer p.enq.deinit();
            porQuadros(fonte.items, pedido.url, fonte_video, .{ .ctx = &p, .f = Passada.f });
        } else {
            var filme = try lc.Filme.init(alloc, w, h, max_mem_reverso);
            defer filme.deinit();
            const rgb = try alloc.alloc(u8, @as(usize, w) * h * 3);
            defer alloc.free(rgb);
            var co: Coletor = .{ .filme = &filme, .w = w, .h = h, .saltos = .{ .passo = plano.passo }, .k = k, .pronto = pronto, .rgb = rgb };
            defer co.deinit();
            porQuadros(fonte.items, pedido.url, fonte_video, .{ .ctx = &co, .f = Coletor.f });
            if (stopping.load(.acquire) or co.falhou or filme.n() == 0) return .falhou;
            if (filme.cortou) cortou_ms = co.ms_guardado;
            tocarFilme(&s, &filme, co.vis.items, est.reproducao);
        }
        if (stopping.load(.acquire) or s.falhou) return .falhou;
        s.fechar();
        if (s.falhou) return .falhou;
        if (s.passou) return .{ .bytes = s.estimado() };
        if (esc.quadros == 0) return .falhou;
        const n = esc.quadros;
        const gif = try esc.fim();
        defer alloc.free(gif);
        if (gif.len > limite) return .{ .bytes = gif.len };
        fd.feito = try gravar(fz, gif, w, out_h, plano);
        fd.feito.quadros = n;
        fd.feito.cortou_ms = cortou_ms;
        return .pronto;
    }

    /// A imagem parada: um quadro só, em PNG (todas as cores).
    fn parada(fd: *Fazendo, cena: *lr.Cena, plano: lc.Plano, pronto: []u8, pend: []u8) !lc.Passo {
        const fz = fd.fz;
        const Um = struct {
            p: *const pj.Projeto,
            pronto: []u8,
            w: u32,
            h: u32,
            ok: bool = false,
            fn f(ctx: *anyopaque, rgba: []const u8, sw: usize, sh: usize, _: u32) bool {
                const u: *@This() = @ptrCast(@alignCast(ctx));
                var enq: Enquadrar = .{};
                defer enq.deinit();
                enq.fazer(u.p, rgba, sw, sh, u.pronto, u.w, u.h) catch return false;
                u.ok = true;
                return false;
            }
        };
        var um: Um = .{ .p = &fz.p, .pronto = pronto, .w = cena.w, .h = cena.h };
        porQuadros(fonte.items, pedido.url, fonte_video, .{ .ctx = &um, .f = Um.f });
        if (!um.ok or stopping.load(.acquire)) return .falhou;
        progresso.store(500, .release);
        cena.preparar(pj.visiveis(&fz.p, 0, fz.total_ms));
        // Uma foto não treme.
        var est = fz.p.estilo;
        est.tremor = 0;
        cena.compor(pend, pronto, 4, &est, 0);
        const w = cena.w;
        const h = cena.altura();
        const dados = try png.codificar(alloc, pend, w, h, @as(usize, w) * 4);
        defer alloc.free(dados);
        if (dados.len > limite) return .{ .bytes = dados.len };
        fd.feito = try gravar(fz, dados, w, h, plano);
        fd.feito.quadros = 1;
        return .pronto;
    }
};

/// Os quadros guardados na ordem da reprodução: de trás para a frente, ou 0..n-1 e n-2..1.
fn tocarFilme(s: *Saida, f: *lc.Filme, vis: []const u8, rep: lc.Reproducao) void {
    const n = f.n();
    const total: usize = if (rep == .vai_volta and n > 2) n * 2 - 2 else n;
    var ms: u64 = 0;
    for (0..total) |k| ms += f.quadros.items[ordem(k, n, rep)].ms;
    s.ms_total = ms;
    for (0..total) |k| {
        if (stopping.load(.acquire)) return;
        progresso.store(@intCast(450 + k * 550 / total), .release);
        const i = ordem(k, n, rep);
        const q = f.quadros.items[i];
        const vai = s.chega(q.ms) orelse return;
        if (vai) {
            f.ir(i);
            s.compor(f.atual, 3, q.idx, vis[i]);
        }
    }
}

/// O quadro do passo `k` de uma volta com `n` quadros (a prévia usa a mesma ordem).
pub fn ordem(k: usize, n: usize, rep: lc.Reproducao) usize {
    return switch (rep) {
        .normal => k % n,
        .reverso => n - 1 - (k % n),
        .vai_volta => if (n <= 2) k % n else blk: {
            const i = k % (n * 2 - 2);
            break :blk if (i < n) i else n * 2 - 2 - i;
        },
    };
}

fn gravar(fz: *const Fazer, dados: []const u8, w: u32, h: u32, plano: lc.Plano) !Feito {
    var pb: [1100]u8 = undefined;
    const path = temporarios.novo(&pb, fz.nome[0..fz.nome_len]) orelse return error.SemPasta;
    errdefer temporarios.apagar(path);
    if (!c.SDL_SaveFile(path.ptr, dados.ptr, dados.len)) return error.NaoGravou;
    const owned = try alloc.dupeSentinel(u8, path, 0);
    return .{ .path = owned, .size = dados.len, .w = w, .h = h, .plano = plano };
}
