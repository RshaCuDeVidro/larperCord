//! A figurinha que só o Nitro mandaria, como imagem anexada (core/artwork.zig, com
//! "Emojis e figurinhas do Nitro como imagem" ligado): baixa a imagem dela do CDN do
//! Discord pelo caminho das imagens (domínios permitidos, redirecionamentos conferidos,
//! o proxy das configurações; nenhum token vai junto), e o APNG vira um WebP animado,
//! porque o Discord mostra um APNG anexado parado, no primeiro quadro. Tudo numa thread
//! só, uma figurinha por vez, nunca na da interface nem na da rede: a da rede só sobe o
//! arquivo pronto, pelo envio comum de anexos (a cópia pendente com a imagem, o modo
//! lento, o "tentar de novo").
//!
//! O arquivo fica na pasta temporária só nossa (platform/temporarios.zig) com o nome
//! `sticker-<id>.<ext>`, que é o nome do anexo no Discord; quem envia apaga depois de
//! enviado, e o que sobrar vai embora ao fechar o app. Até 160 px de lado (o tamanho em
//! que o Discord mostra uma figurinha); os limites estão em core/artwork.zig. Na
//! demonstração, a imagem sai do carregador dela (nada vem da rede).
const std = @import("std");
const c = @import("c");
const sys = @import("../platform/sys.zig");
const platform = @import("../platform/window.zig");
const temporarios = @import("../platform/temporarios.zig");
const fsutil = @import("../platform/fsutil.zig");
const images = @import("images.zig");
const apng = @import("apng.zig");
const media_url = @import("../net/media_url.zig");
const artwork = @import("../core/artwork.zig");
const stickers = @import("../core/stickers.zig");
const types = @import("../core/types.zig");
const Id = types.Id;

const alloc = std.heap.c_allocator;

/// Figurinhas esperando a vez (cliques seguidos); passou disso, o clique avisa e não entra.
const max_fila = 4;

pub const Pedido = struct {
    channel: Id,
    sticker: Id,
    format: u8,
    /// A conta que pediu: trocou de conta no meio, a figurinha não vai.
    conta: Id,
    demo: bool = false,
};

pub const Falha = enum { download, formato, gravar };

/// A figurinha pronta (ou não). `path` no c_allocator: passa para quem envia.
pub const Pronta = struct {
    pedido: Pedido,
    falha: ?Falha = null,
    path: ?[:0]u8 = null,
    size: u64 = 0,
    w: u16 = 0,
    h: u16 = 0,
};

const Result = struct {
    falha: ?Falha = null,
    path: ?[:0]u8 = null,
    size: u64 = 0,
    w: u16 = 0,
    h: u16 = 0,
};

var wake_type: u32 = 0;
/// O que falta fazer, na ordem (só a thread da interface mexe).
var fila: std.ArrayList(Pedido) = .empty;
// O trabalho em andamento: a thread lê `job` e escreve `result` antes de `done`; a da
// interface só mexe neles depois de `done`.
var thread: ?*c.SDL_Thread = null;
var job: Pedido = undefined;
var result: Result = .{};
var done: std.atomic.Value(bool) = .init(false);
var stopping: std.atomic.Value(bool) = .init(false);
/// A thread não abriu: a figurinha volta como falha na próxima volta do laço.
var sem_thread: ?Pedido = null;

pub fn init(wake: u32) void {
    wake_type = wake;
}

/// Põe na fila (thread da interface). false: fila cheia, ou no navegador (sem rede).
pub fn pedir(p: Pedido) bool {
    if (sys.web or fila.items.len >= max_fila) return false;
    fila.append(alloc, p) catch return false;
    return true;
}

/// Thread da interface, a cada volta do laço: a figurinha que ficou pronta (uma por
/// chamada) e começa a próxima da fila.
pub fn pump() ?Pronta {
    if (sys.web) return null;
    var out: ?Pronta = null;
    if (sem_thread) |p| {
        sem_thread = null;
        out = .{ .pedido = p, .falha = .download };
    } else if (thread != null and done.load(.acquire)) {
        c.SDL_WaitThread(thread, null);
        thread = null;
        const r = result;
        result = .{};
        out = .{ .pedido = job, .falha = r.falha, .path = r.path, .size = r.size, .w = r.w, .h = r.h };
    }
    if (thread == null and sem_thread == null and fila.items.len > 0) start();
    return out;
}

fn start() void {
    job = fila.orderedRemove(0);
    result = .{};
    done.store(false, .release);
    stopping.store(false, .release);
    thread = c.SDL_CreateThread(work, "figurinha", null);
    if (thread == null) {
        std.log.warn("não consegui criar a thread da figurinha como imagem", .{});
        sem_thread = job;
    }
}

/// Ao fechar o app (antes de apagar a pasta temporária e de soltar o libcurl): para o
/// download e espera a thread. A fila e o arquivo que ficou pronto vão embora.
pub fn deinit() void {
    if (thread) |t| {
        stopping.store(true, .release);
        c.SDL_WaitThread(t, null);
        thread = null;
        if (result.path) |p| {
            temporarios.apagar(p);
            alloc.free(p);
        }
        result = .{};
    }
    fila.deinit(alloc);
    fila = .empty;
    sem_thread = null;
}

// --- A thread que prepara a figurinha ---------------------------------------------------

fn work(_: ?*anyopaque) callconv(.c) c_int {
    // Nunca disputa a CPU com a interface.
    _ = c.SDL_SetCurrentThreadPriority(c.SDL_THREAD_PRIORITY_LOW);
    result = make(job);
    done.store(true, .release);
    platform.Window.wake(wake_type, .media);
    return 0;
}

fn make(p: Pedido) Result {
    // No navegador não há rede nem o codificador animado.
    if (sys.web) return .{ .falha = .download } else return prepare(p);
}

/// Junta o download na memória, até `artwork.max_baixada`.
const Limitada = struct {
    list: *std.ArrayList(u8),

    fn sink(s: *Limitada) images.Sink {
        return .{ .ctx = s, .write = write };
    }

    fn write(ud: *anyopaque, chunk: []const u8, total: i64) bool {
        const s: *Limitada = @ptrCast(@alignCast(ud));
        if (!artwork.cabeBaixada(s.list.items.len, chunk.len, total)) return false;
        s.list.appendSlice(alloc, chunk) catch return false;
        return true;
    }
};

fn prepare(p: Pedido) Result {
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(alloc);
    var ub: [200]u8 = undefined;
    if (p.demo) {
        const animated = p.format == stickers.format_apng or p.format == stickers.format_gif;
        const u = std.fmt.bufPrint(&ub, "demo:sticker:{d}:{d}", .{ p.sticker, @intFromBool(animated) }) catch return .{ .falha = .formato };
        if (!images.demoPng(u, @intCast(artwork.lado_figurinha), &bytes)) return .{ .falha = .download };
    } else {
        // O mesmo endereço do seletor (160 px; o APNG inteiro, para não perder a animação).
        const u = media_url.stickerUrl(&ub, p.sticker, p.format) orelse return .{ .falha = .formato };
        var zb: [208]u8 = undefined;
        const uz = std.fmt.bufPrintSentinel(&zb, "{s}", .{u}, 0) catch return .{ .falha = .formato };
        var curl: ?*c.CURL = null;
        defer if (curl) |h| c.curl_easy_cleanup(h);
        var sink: Limitada = .{ .list = &bytes };
        if (!images.fetch(&curl, uz, sink.sink(), &stopping, 20)) return .{ .falha = .download };
    }
    if (stopping.load(.acquire)) return .{ .falha = .download };
    const kind = artwork.tipo(bytes.items) orelse return .{ .falha = .formato };
    var webp: ?Webp = null;
    defer if (webp) |w| alloc.free(w.data);
    if (kind == .png and apng.isAnimated(bytes.items)) webp = paraWebp(bytes.items);
    if (stopping.load(.acquire)) return .{ .falha = .download };
    const data = if (webp) |w| w.data else bytes.items;
    const dims: [2]u32 = if (webp) |w| .{ w.w, w.h } else artwork.tamanho(bytes.items) orelse .{ 0, 0 };
    var nb: [48]u8 = undefined;
    const name = artwork.nomeArquivo(&nb, p.sticker, if (webp != null) artwork.Tipo.webp.ext() else kind.ext()) orelse return .{ .falha = .gravar };
    var pb: [1024]u8 = undefined;
    const path = temporarios.novo(&pb, name) orelse return .{ .falha = .gravar };
    if (!fsutil.replacePrivate(path, data)) {
        temporarios.apagar(path);
        return .{ .falha = .gravar };
    }
    const owned = alloc.dupeSentinel(u8, path, 0) catch {
        temporarios.apagar(path);
        return .{ .falha = .gravar };
    };
    return .{ .path = owned, .size = data.len, .w = @intCast(@min(dims[0], std.math.maxInt(u16))), .h = @intCast(@min(dims[1], std.math.maxInt(u16))) };
}

const Webp = struct { data: []u8, w: u32, h: u32 };

/// Um quadro já no tamanho do anexo e onde ele começa (ms).
const Quadro = struct { px: []u8, at: u32 };

/// Os quadros do APNG, reduzidos para caber em 160 px.
const Quadros = struct {
    list: std.ArrayList(Quadro) = .empty,
    w: u32 = 0,
    h: u32 = 0,
    /// Onde o próximo começa (a soma dos tempos até aqui).
    t: u32 = 0,
    demais: bool = false,
    falhou: bool = false,

    fn deinit(q: *Quadros) void {
        for (q.list.items) |k| alloc.free(k.px);
        q.list.deinit(alloc);
    }

    fn add(q: *Quadros, rgba: []const u8, sw: usize, sh: usize, ms: u32) bool {
        if (stopping.load(.acquire)) return false;
        if (q.list.items.len >= artwork.max_quadros) {
            q.demais = true;
            return false;
        }
        // Todos do tamanho do primeiro: o WebP animado tem uma tela só.
        if (q.list.items.len == 0) {
            const dims = artwork.caber(@intCast(sw), @intCast(sh), artwork.lado_figurinha);
            if (dims[0] == 0) {
                q.falhou = true;
                return false;
            }
            q.w = dims[0];
            q.h = dims[1];
        }
        if (rgba.len < sw * sh * 4) {
            q.falhou = true;
            return false;
        }
        const out = alloc.alloc(u8, @as(usize, q.w) * q.h * 4) catch {
            q.falhou = true;
            return false;
        };
        if (sw == q.w and sh == q.h) @memcpy(out, rgba[0..out.len]) else images.resize(rgba[0 .. sw * sh * 4], sw, sh, out, q.w, q.h);
        q.list.append(alloc, .{ .px = out, .at = q.t }) catch {
            alloc.free(out);
            q.falhou = true;
            return false;
        };
        q.t +|= @max(ms, 1);
        return true;
    }

    fn tap(ctx: *anyopaque, rgba: []const u8, sw: usize, sh: usize, ms: u32) bool {
        const q: *Quadros = @ptrCast(@alignCast(ctx));
        return q.add(rgba, sw, sh, ms);
    }
};

/// O APNG como WebP animado sem perda (libwebpmux, o mesmo dos clipes de GIF). null: não
/// era animação de verdade, passou dos limites ou o codificador falhou; vai o PNG.
fn paraWebp(png: []const u8) ?Webp {
    var q: Quadros = .{};
    defer q.deinit();
    const tap: images.Tap = .{ .ctx = &q, .frame = Quadros.tap };
    const px = images.decodeFrames(png, @intCast(artwork.lado_figurinha), &stopping, false, &tap);
    px.deinit();
    if (q.demais or q.falhou or stopping.load(.acquire)) return null;
    const n = q.list.items.len;
    if (n < 2) return null;
    const data = encode(&q) orelse return null;
    if (!artwork.usaWebp(data.len, n)) {
        alloc.free(data);
        return null;
    }
    return .{ .data = data, .w = q.w, .h = q.h };
}

fn encode(q: *const Quadros) ?[]u8 {
    var eo: c.WebPAnimEncoderOptions = undefined;
    if (c.WebPAnimEncoderOptionsInit(&eo) == 0) return null;
    eo.anim_params.loop_count = 0;
    eo.allow_mixed = 0;
    const enc = c.WebPAnimEncoderNew(@intCast(q.w), @intCast(q.h), &eo) orelse return null;
    defer c.WebPAnimEncoderDelete(enc);
    var cfg: c.WebPConfig = undefined;
    if (c.WebPConfigInit(&cfg) == 0) return null;
    // Sem perda: as cores e a transparência da figurinha ficam exatas.
    cfg.lossless = 1;
    cfg.quality = 75;
    cfg.method = 4;
    if (c.WebPValidateConfig(&cfg) == 0) return null;
    for (q.list.items) |k| {
        if (stopping.load(.acquire)) return null;
        var pic: c.WebPPicture = undefined;
        if (c.WebPPictureInit(&pic) == 0) return null;
        pic.use_argb = 1;
        pic.width = @intCast(q.w);
        pic.height = @intCast(q.h);
        if (c.WebPPictureImportRGBA(&pic, k.px.ptr, @intCast(q.w * 4)) == 0) {
            c.WebPPictureFree(&pic);
            return null;
        }
        const ok = c.WebPAnimEncoderAdd(enc, &pic, @intCast(k.at), &cfg);
        c.WebPPictureFree(&pic);
        if (ok == 0) return null;
    }
    // O último quadro dura o tempo dele.
    if (c.WebPAnimEncoderAdd(enc, null, @intCast(q.t), null) == 0) return null;
    var out: c.WebPData = undefined;
    c.WebPDataInit(&out);
    if (c.WebPAnimEncoderAssemble(enc, &out) == 0) return null;
    defer c.WebPDataClear(&out);
    if (out.bytes == null or out.size == 0) return null;
    return alloc.dupe(u8, out.bytes[0..out.size]) catch null;
}
