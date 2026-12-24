//! Imagens dos anexos: threads de mídia baixam e decodificam (stb_image para
//! PNG/JPEG/GIF/BMP, libwebp para WebP, APNG em apng.zig), a thread
//! principal só cria a textura. Pede ao proxy de mídia do Discord a imagem
//! já no tamanho em que vai aparecer (menos rede e menos memória), guarda as
//! texturas num cache com limite e solta o que não é visto há um tempo.
//!
//! Só baixa de domínios do Discord: um link qualquer na conversa não faz o
//! app se conectar a outro servidor (o que vazaria o seu IP).
const std = @import("std");
const insp = @import("../inspect/registros.zig");
const c = @import("c");
const sys = @import("../platform/sys.zig");
const Queue = @import("../net/queue.zig").Queue;
const platform = @import("../platform/window.zig");
const media_url = @import("../net/media_url.zig");
const web_client = @import("../net/web_client.zig");
const allowedHost = media_url.allowedHost;
const proxiedUrl = media_url.proxiedUrl;
const apng = @import("apng.zig");
const ffmpeg = @import("../platform/ffmpeg.zig");
const proxy = @import("../net/proxy.zig");
const enderecos = @import("../net/enderecos.zig");
const rede_mudou = @import("../net/rede_mudou.zig");
const janela = @import("../core/janela.zig");
const quadros = @import("../core/gif_quadros.zig");
const gif_stream = @import("gif_stream.zig");
const ic = @import("../core/imagem_cache.zig");

const alloc = std.heap.c_allocator;

/// Tempo até soltar uma imagem fora da tela (com a janela aberta: ver `evict`).
pub const idle_ms: i64 = 60_000;
/// O QA adianta o relógio das imagens para conferir o `idle_ms` sem esperar um minuto
/// (como o `qa_skew_ms` dos lembretes). Fora do QA é sempre 0.
pub var qa_skew_ms: i64 = 0;

/// A hora do relógio das imagens (`Cache.now_ms` e `drawn_ms`) para a hora de agora.
pub fn clockMs(real_ms: i64) i64 {
    return real_ms + qa_skew_ms;
}
/// Maior arquivo que a gente baixa (o Discord aceita até 10 MB sem Nitro).
const max_download: usize = 32 * 1024 * 1024;
/// Limite de uma animação (GIF, WebP, APNG) já reduzida. Passando disso, GIF e WebP
/// tocam decodificando aos poucos (gif_stream.zig), com todos os quadros; o resto
/// pula quadros (o tempo total continua o mesmo, só fica menos fluido).
/// As threads de mídia leem o limite, que vem das Configurações → Desempenho.
pub var gif_limit_bytes: std.atomic.Value(usize) = .init(32 * 1024 * 1024);
const max_gif_frames: usize = 300;
/// O GIF longo da demonstração ("demo:longgif"): mais memória que o limite, para o QA
/// conferir que ele toca aos poucos com todos os quadros, 30 ms cada.
pub const demo_long_frames = 96;
/// Teto de quadros lidos e de tempo decodificando uma animação: um GIF feito
/// para isso (centenas de milhares de quadros) para aqui, com o que já tem.
const max_gif_seen: usize = 20_000;
const max_decode_ms: u64 = 10_000;
/// Tempo por quadro criando texturas: o resto fica para o próximo quadro.
const upload_budget_ns: u64 = 4 * std.time.ns_per_ms;
/// 4 baixando, mas só 2 decodificando ao mesmo tempo (é o pico de memória e
/// de CPU: cada animação passa por quadros em tamanho cheio).
const workers = 4;
var decode_slots: ?*c.SDL_Semaphore = null;

pub const Tex = struct {
    ref: c.ImTextureRef,
    w: u16,
    h: u16,
    /// Tem mais de um quadro (GIF, WebP ou PNG animado).
    animated: bool = false,
    /// Quando a textura ficou pronta (relógio do quadro, `anim.now_ms`); 0 = não se sabe.
    /// Quem desenha esmaece a imagem que acabou de chegar (ui/movimento.zig).
    ready_ms: i64 = 0,
};

pub const Lookup = union(enum) { loading, ready: Tex, failed };

const State = enum { loading, ready, failed };

const Frame = struct {
    tex: *c.SDL_Texture,
    /// Fim deste quadro, em ms desde o começo da animação.
    end_ms: u32,
};

pub const Entry = struct {
    /// "LxA url" (com um "s" depois do tamanho na que toca aos poucos): para o QA e o
    /// registro. O mapa usa a chave de `ic.chave`.
    name: []u8 = &.{},
    /// `ic.chaveUrl` do endereço (esquecer em todos os tamanhos).
    url_hash: u64 = 0,
    state: State = .loading,
    frames: []Frame = &.{},
    w: u16 = 0,
    h: u16 = 0,
    bytes: usize = 0,
    used_ms: i64 = 0,
    /// Animação longa demais para caber inteira: `frames` tem só o primeiro quadro
    /// (o parado) e ela toca por aqui.
    stream: ?*gif_stream.Stream = null,
    /// A cor dela por alto (`tintOf`), com o bit 24 ligado; 0 = não deu.
    tint: u32 = 0,
    /// Sem renderizador (a janela na bandeja, `Cache.detach`): a imagem parada em pixels
    /// (RGBA, w×h), no lugar da textura, até ser desenhada de novo (`unpark`).
    parked: []u8 = &.{},
    /// Quando ficou pronta (o relógio real, o de `Tex.ready_ms`).
    ready_ms: i64 = 0,

    fn free(e: *Entry) void {
        if (e.name.len > 0) alloc.free(e.name);
        e.name = &.{};
        for (e.frames) |f| c.SDL_DestroyTexture(f.tex);
        if (e.frames.len > 0) alloc.free(e.frames);
        e.frames = &.{};
        if (e.stream) |st| gif_stream.release(st);
        e.stream = null;
        if (e.parked.len > 0) alloc.free(e.parked);
        e.parked = &.{};
    }

    fn animated(e: *const Entry) bool {
        return e.frames.len > 1 or e.stream != null;
    }

    /// Quadros para a regra de `janela.keepsImageHidden` (a guardada em pixels é um).
    fn frameCount(e: *const Entry) usize {
        if (e.animated()) return 2;
        return if (e.parked.len > 0) 1 else e.frames.len;
    }

    /// Nunca 0 (é divisor): `add`, `halve` e `pump` somam saturando.
    fn total(e: *const Entry) u32 {
        return if (e.frames.len == 0) 1 else @max(e.frames[e.frames.len - 1].end_ms, 1);
    }
};

/// Uma cópia só, porque ela fica na memória enquanto estiver na área de transferência:
/// BMP no Windows, que é o formato de imagem dele, e PNG no resto.
const clip_is_bmp = @import("builtin").os.tag == .windows;
pub const clip_mime = if (clip_is_bmp) "image/bmp" else "image/png";

fn encoded(surface: *c.SDL_Surface) []u8 {
    const io = c.SDL_IOFromDynamicMem() orelse return &.{};
    defer _ = c.SDL_CloseIO(io);
    const ok = if (clip_is_bmp) c.SDL_SaveBMP_IO(surface, io, false) else c.SDL_SavePNG_IO(surface, io, false);
    if (!ok) return &.{};
    const size: usize = @intCast(@max(c.SDL_GetIOSize(io), 0));
    const data = c.SDL_GetPointerProperty(c.SDL_GetIOProperties(io), c.SDL_PROP_IOSTREAM_DYNAMIC_MEMORY_POINTER, null) orelse return &.{};
    return alloc.dupe(u8, @as([*]const u8, @ptrCast(data))[0..size]) catch &.{};
}

fn clipData(user: ?*anyopaque, _: [*c]const u8, size: [*c]usize) callconv(.c) ?*const anyopaque {
    const clip: *[]u8 = @ptrCast(@alignCast(user.?));
    size.* = clip.len;
    return clip.ptr;
}

fn clipCleanup(user: ?*anyopaque) callconv(.c) void {
    const clip: *[]u8 = @ptrCast(@alignCast(user.?));
    alloc.free(clip.*);
    alloc.destroy(clip);
}

const Job = struct {
    /// `ic.chave` da entrada (0 fora do cache).
    key: u64 = 0,
    /// Pedido de cópia para a área de transferência: anda pela mesma fila, mas não entra
    /// no cache.
    clip: bool = false,
    url: []u8,
    max_w: u16,
    max_h: u16,
    /// Animação que toca sempre decodificando aos poucos (os clipes dos favoritos,
    /// ui/gif_clips.zig): só o anel fica na memória, por menor que ela seja.
    stream: bool = false,
};

/// Quadros decodificados (RGBA, w×h cada), no c_allocator.
pub const Pixels = struct {
    frames: []PixFrame = &.{},
    w: u16 = 0,
    h: u16 = 0,
    /// Animação que vai tocar aos poucos: `frames` tem só o primeiro quadro.
    seed: ?gif_stream.Seed = null,

    pub fn deinit(p: Pixels) void {
        for (p.frames) |f| alloc.free(f.data);
        if (p.frames.len > 0) alloc.free(p.frames);
        if (p.seed) |sd| alloc.free(sd.data);
    }

    fn bytes(p: Pixels) usize {
        var n: usize = 0;
        for (p.frames) |f| n += f.data.len;
        return n;
    }

    /// Uma imagem só.
    fn single(data: []u8, w: usize, h: usize) Pixels {
        const fr = alloc.alloc(PixFrame, 1) catch {
            alloc.free(data);
            return .{};
        };
        fr[0] = .{ .data = data, .delay_ms = 0 };
        return .{ .frames = fr, .w = @intCast(w), .h = @intCast(h) };
    }
};

pub const PixFrame = struct { data: []u8, delay_ms: u32 };
const tintOf = @import("tint.zig").tintOf;

const Result = struct {
    key: u64,
    clip: bool = false,
    px: Pixels = .{},
};

/// Resultado virando texturas aos poucos (ver `pump`).
const Upload = struct {
    r: Result,
    frames: []Frame,
    n: usize = 0,
    end: u32 = 0,
};

const trim_after_bytes = 4 * 1024 * 1024;

pub const Cache = struct {
    /// Null com a janela na bandeja (`detach`/`attach`).
    renderer: ?*c.SDL_Renderer,
    wake_type: u32,
    map: std.AutoHashMapUnmanaged(u64, Entry) = .empty,
    jobs: Queue(Job),
    results: Queue(Result),
    /// Downloads em paralelo: com uma só, os avatares de uma lista de
    /// membros enfileiram e os ícones dos servidores demoram a aparecer.
    threads: [workers]?*c.SDL_Thread = @splat(null),
    stopping: std.atomic.Value(bool) = .init(false),
    bytes: usize = 0,
    now_ms: i64 = 0,
    /// Quando o próximo quadro de um GIF na tela vence (o laço do app acorda
    /// nessa hora em vez de redesenhar sem parar). Zerado a cada quadro.
    next_frame_ms: i64 = std.math.maxInt(i64),
    /// Um GIF que toca aos poucos pôs um quadro novo na textura dele neste quadro
    /// (ver `takeChanged`).
    texture_changed: bool = false,
    evicted_ms: i64 = 0,
    /// Hora do último quadro desenhado (o app marca). É contra ela que se mede
    /// o "não aparece há um tempo": depois de o app dormir mais de um minuto,
    /// o que está na tela não pode ser solto antes de o quadro novo pedir.
    drawn_ms: i64 = 0,
    /// Os resultados esperando virar textura; os de antes de `backlog_head` já foram.
    backlog: std.ArrayList(Result) = .empty,
    backlog_head: usize = 0,
    uploading: ?Upload = null,
    /// Modo economia (atualizado a cada quadro pelo app): o que ainda não
    /// está no cache só baixa depois de um clique (`allow`).
    data_saver: bool = false,
    allowed: std.StringHashMapUnmanaged(void) = .empty,
    /// Bytes de imagem soltos desde a última devolução ao sistema.
    freed_bytes: usize = 0,
    /// O app olha isto depois de `pump` e pede a devolução.
    trim_due: bool = false,
    copying: bool = false,
    copied: ?bool = null,
    /// Limite de memória das imagens (Configurações → Desempenho).
    budget_bytes: usize = 32 * 1024 * 1024,
    /// Imagens guardadas em pixels que voltaram para a GPU (o QA confere).
    unparked: u32 = 0,

    pub fn init(renderer: *c.SDL_Renderer, wake_type: u32) !Cache {
        if (curl_mutex == null) curl_mutex = c.SDL_CreateMutex() orelse return error.SdlMutex;
        if (recent_mutex == null) recent_mutex = c.SDL_CreateMutex() orelse return error.SdlMutex;
        // Navegador: sem threads, nem semáforo (o SDL de lá não cria um); decodifica no `pump`.
        if (decode_slots == null and !sys.web) decode_slots = c.SDL_CreateSemaphore(2) orelse return error.SdlSemaphore;
        try gif_stream.init(wake_type);
        return .{
            .renderer = renderer,
            .wake_type = wake_type,
            .jobs = try Queue(Job).init(alloc),
            .results = try Queue(Result).init(alloc),
        };
    }

    /// Só com a primeira imagem pedida: a tela de login não usa nenhuma thread.
    fn startWorkers(cache: *Cache) void {
        if (sys.web or cache.threads[0] != null) return;
        for (&cache.threads) |*t| {
            t.* = c.SDL_CreateThread(worker, "media", cache);
            if (t.* == null) std.log.warn("não consegui criar uma thread de imagens", .{});
        }
    }

    pub fn deinit(cache: *Cache) void {
        cache.stopping.store(true, .release);
        cache.jobs.stop();
        for (cache.threads) |th| if (th) |t| c.SDL_WaitThread(t, null);
        gif_stream.deinit();
        // Sem curl_global_cleanup: o app está saindo, e alguma thread solta (os sons, o
        // OCR, uma exportação) ainda pode estar dentro do curl; limpar por baixo dela
        // derrubava o app na saída. O sistema recolhe tudo com o processo.
        for (cache.jobs.items.items) |jb| freeJob(jb);
        var rest: std.ArrayList(Result) = .empty;
        defer rest.deinit(alloc);
        cache.results.drain(&rest);
        for (rest.items) |r| freeResult(r);
        for (cache.backlog.items[cache.backlog_head..]) |r| freeResult(r);
        cache.backlog.deinit(alloc);
        if (cache.uploading) |u| {
            for (u.frames[0..u.n]) |f| c.SDL_DestroyTexture(f.tex);
            alloc.free(u.frames);
            freeResult(u.r);
        }
        var it = cache.map.valueIterator();
        while (it.next()) |e| e.free();
        cache.map.deinit(alloc);
        var ait = cache.allowed.keyIterator();
        while (ait.next()) |k| alloc.free(k.*);
        cache.allowed.deinit(alloc);
        cache.jobs.deinit();
        cache.results.deinit();
    }

    /// A imagem de `url` cabendo em max_w×max_h. Pede se ainda não pediu.
    /// GIFs tocam sozinhos; `getStill` mostra o primeiro quadro.
    pub fn get(cache: *Cache, url: []const u8, max_w: f32, max_h: f32) Lookup {
        return cache.getEx(url, max_w, max_h, true);
    }

    pub fn getStill(cache: *Cache, url: []const u8, max_w: f32, max_h: f32) Lookup {
        return cache.getEx(url, max_w, max_h, false);
    }

    /// A chave da imagem de `url` cabendo em max_w×max_h (os tamanhos arredondados: quem
    /// pede 301 ou 330 de largura usa a mesma).
    fn keyOf(url: []const u8, max_w: f32, max_h: f32, stream: bool) u64 {
        return ic.chave(media_url.sizeBucket(max_w), media_url.sizeBucket(max_h), stream, url);
    }

    /// A cor de uma imagem já pronta nesse tamanho (0xRRGGBB; ver `tintOf`).
    pub fn tint(cache: *Cache, url: []const u8, max_w: f32, max_h: f32) ?u32 {
        const e = cache.map.getPtr(keyOf(url, max_w, max_h, false)) orelse return null;
        if (e.state != .ready or e.tint == 0) return null;
        return e.tint & 0xffffff;
    }

    /// No modo economia, `url` ainda espera um clique para baixar (quem
    /// desenha mostra um "clique para carregar" no lugar).
    pub fn blocked(cache: *const Cache, url: []const u8) bool {
        if (!cache.data_saver or std.mem.startsWith(u8, url, "file://")) return false;
        return !cache.allowed.contains(url);
    }

    /// Libera `url` no modo economia (o clique no lugar da imagem).
    pub fn allow(cache: *Cache, url: []const u8) void {
        if (url.len == 0 or cache.allowed.contains(url) or cache.allowed.count() >= 4096) return;
        const owned = alloc.dupe(u8, url) catch return;
        cache.allowed.put(alloc, owned, {}) catch alloc.free(owned);
    }

    pub fn getEx(cache: *Cache, url: []const u8, max_w: f32, max_h: f32, play: bool) Lookup {
        return cache.lookup(url, max_w, max_h, play, false);
    }

    /// Como `getStill`, sem pedir nada: só a imagem que já está pronta nesse tamanho (null
    /// se não está). Quem mostra a de antes enquanto a nova carrega (core/imagem_mostrada.zig)
    /// olha por aqui, e a de antes continua em uso, sem sair do cache.
    pub fn peekStill(cache: *Cache, url: []const u8, max_w: f32, max_h: f32) ?Tex {
        const e = cache.map.getPtr(keyOf(url, max_w, max_h, false)) orelse return null;
        if (e.state != .ready) return null;
        if (e.frames.len == 0 and !cache.unpark(e)) return null;
        e.used_ms = cache.now_ms;
        return .{ .ref = .{ ._TexData = null, ._TexID = @intFromPtr(cache.frameOf(e, false)) }, .w = e.w, .h = e.h, .animated = e.animated(), .ready_ms = e.ready_ms };
    }

    /// O quadro de quando a animação está em `t_ms` desde o começo, em vez do relógio de
    /// todos (o efeito do perfil toca uma vez a partir de quando o cartão abriu). Passado
    /// do fim, o último quadro. Não marca o próximo quadro: quem chama decide o ritmo
    /// (`anim.at`). A animação que toca aos poucos segue o relógio de todos.
    pub fn getAt(cache: *Cache, url: []const u8, max_w: f32, max_h: f32, t_ms: u32) Lookup {
        const key = keyOf(url, max_w, max_h, false);
        const l = cache.lookupKey(key, url, max_w, max_h, false, false);
        const t = switch (l) {
            .ready => |x| x,
            else => return l,
        };
        if (!t.animated) return l;
        const e = cache.map.getPtr(key) orelse return l;
        if (e.stream != null or e.frames.len < 2) return .{ .ready = .{ .ref = .{ ._TexData = null, ._TexID = @intFromPtr(cache.frameOf(e, true)) }, .w = t.w, .h = t.h, .animated = true, .ready_ms = t.ready_ms } };
        var tex = e.frames[e.frames.len - 1].tex;
        for (e.frames) |f| if (t_ms < f.end_ms) {
            tex = f.tex;
            break;
        };
        return .{ .ready = .{ .ref = .{ ._TexData = null, ._TexID = @intFromPtr(tex) }, .w = t.w, .h = t.h, .animated = true, .ready_ms = t.ready_ms } };
    }

    /// Quanto dura uma volta da animação já pronta (0 = parada, ainda não veio ou toca aos
    /// poucos).
    pub fn duration(cache: *Cache, url: []const u8, max_w: f32, max_h: f32) u32 {
        const e = cache.map.getPtr(keyOf(url, max_w, max_h, false)) orelse return 0;
        if (e.state != .ready or e.stream != null or e.frames.len < 2) return 0;
        return e.total();
    }

    /// O clipe de um GIF favorito (um arquivo local, ui/gif_clips.zig): anima sempre e toca
    /// decodificando aos poucos, então cada um ocupa só o anel, por mais clipes que a aba
    /// Favoritos mostre ao mesmo tempo.
    pub fn getClip(cache: *Cache, url: []const u8, max_w: f32, max_h: f32) Lookup {
        return cache.lookup(url, max_w, max_h, true, true);
    }

    /// Como `getClip`; `play` = false fica no primeiro quadro, sem decodificar os outros
    /// (o app sem foco, "Reduzir movimento").
    pub fn getClipEx(cache: *Cache, url: []const u8, max_w: f32, max_h: f32, play: bool) Lookup {
        return cache.lookup(url, max_w, max_h, play, true);
    }

    /// Esquece `url` em todos os tamanhos (o arquivo do clipe mudou ou saiu). O que ainda
    /// está carregando chega e sai na próxima vez que ninguém pedir.
    pub fn forget(cache: *Cache, url: []const u8) void {
        const uh = ic.chaveUrl(url);
        var gone: std.ArrayList(u64) = .empty;
        defer gone.deinit(alloc);
        var it = cache.map.iterator();
        while (it.next()) |e| {
            if (e.value_ptr.state != .loading and e.value_ptr.url_hash == uh) gone.append(alloc, e.key_ptr.*) catch break;
        }
        for (gone.items) |k| cache.drop(k);
    }

    fn lookup(cache: *Cache, url: []const u8, max_w: f32, max_h: f32, play: bool, stream: bool) Lookup {
        // A busca das Configurações lendo as páginas fora da tela (ui/coleta.zig) não baixa nada.
        if (@import("coleta.zig").ativa) return .loading;
        // (A que toca aos poucos é outra entrada.)
        return cache.lookupKey(keyOf(url, max_w, max_h, stream), url, max_w, max_h, play, stream);
    }

    fn lookupKey(cache: *Cache, key: u64, url: []const u8, max_w: f32, max_h: f32, play: bool, stream: bool) Lookup {
        if (cache.map.getPtr(key)) |e| {
            e.used_ms = cache.now_ms;
            if (e.state == .ready and e.frames.len == 0 and !cache.unpark(e)) {
                // Sem como voltar para a GPU: sai, e o próximo quadro pede de novo.
                if (cache.renderer != null) cache.drop(key);
                return .loading;
            }
            return switch (e.state) {
                .loading => .loading,
                .failed => .failed,
                .ready => .{ .ready = .{ .ref = .{ ._TexData = null, ._TexID = @intFromPtr(cache.frameOf(e, play)) }, .w = e.w, .h = e.h, .animated = e.animated(), .ready_ms = e.ready_ms } },
            };
        }
        // Modo economia: nada de rede até a pessoa pedir.
        if (cache.blocked(url)) return .failed;
        const bw = media_url.sizeBucket(max_w);
        const bh = media_url.sizeBucket(max_h);
        // O pedido primeiro: sem ele, a entrada ficaria "carregando" para sempre.
        const job: Job = .{
            .key = key,
            .url = alloc.dupe(u8, url) catch return .failed,
            .max_w = bw,
            .max_h = bh,
            .stream = stream,
        };
        const name = std.fmt.allocPrint(alloc, "{d}x{d}{s} {s}", .{ bw, bh, if (stream) "s" else "", url }) catch {
            freeJob(job);
            return .failed;
        };
        cache.map.put(alloc, key, .{ .name = name, .url_hash = ic.chaveUrl(url), .used_ms = cache.now_ms }) catch {
            alloc.free(name);
            freeJob(job);
            return .failed;
        };
        cache.startWorkers();
        if (!cache.jobs.tryPush(job)) {
            // A fila não cresceu: falha agora (fica como falhada, sem pedir de novo a cada quadro).
            freeJob(job);
            if (cache.map.getPtr(key)) |e| e.state = .failed;
            return .failed;
        }
        return .loading;
    }

    /// `tex` ainda é uma textura do cache (de uma imagem pronta ou do GIF que toca aos
    /// poucos)? O popup que fecha (ui/fantasma.zig) redesenha a cópia do último quadro e só
    /// pode usar textura que existe.
    pub fn hasTexture(cache: *const Cache, tex: *anyopaque) bool {
        var it = cache.map.valueIterator();
        while (it.next()) |e| {
            if (e.state != .ready) continue;
            for (e.frames) |f| if (@as(*anyopaque, f.tex) == tex) return true;
            if (e.stream) |st| if (@as(*anyopaque, st.tex) == tex) return true;
        }
        return false;
    }

    /// A imagem de alguma textura mudou sem o ID dela mudar (o GIF que toca aos poucos
    /// usa uma textura só). O desenho sai igual ao do quadro anterior, e o app manda
    /// este quadro para a tela mesmo assim. Uma vez por quadro, depois de desenhar.
    pub fn takeChanged(cache: *Cache) bool {
        defer cache.texture_changed = false;
        return cache.texture_changed;
    }

    /// O quadro de agora (todos os GIFs andam no mesmo relógio) e quando
    /// o próximo vence.
    fn frameOf(cache: *Cache, e: *const Entry, play: bool) *c.SDL_Texture {
        if (e.stream) |st| return if (play and st.frame(cache.now_ms, &cache.next_frame_ms, &cache.texture_changed)) st.tex else e.frames[0].tex;
        if (e.frames.len == 1 or !play) return e.frames[0].tex;
        const total = e.total();
        const t: u32 = @intCast(@mod(cache.now_ms, @as(i64, total)));
        for (e.frames) |f| if (t < f.end_ms) {
            cache.next_frame_ms = @min(cache.next_frame_ms, cache.now_ms + (f.end_ms - t));
            return f.tex;
        };
        return e.frames[0].tex;
    }

    /// Copia a imagem para a área de transferência: baixa e decodifica fora da thread da
    /// interface, e o resultado sai em `takeCopied`.
    pub fn copyImage(cache: *Cache, url: []const u8) void {
        if (cache.copying) return;
        const owned_url = alloc.dupe(u8, url) catch return;
        cache.startWorkers();
        const jb: Job = .{ .clip = true, .url = owned_url, .max_w = 4096, .max_h = 4096 };
        if (!cache.jobs.tryPush(jb)) {
            freeJob(jb);
            cache.copied = false;
            return;
        }
        cache.copying = true;
    }

    /// true/false quando uma cópia acabou de dar certo ou falhar.
    pub fn takeCopied(cache: *Cache) ?bool {
        const r = cache.copied;
        cache.copied = null;
        return r;
    }

    fn finishCopy(cache: *Cache, r: Result) void {
        defer freeResult(r);
        cache.copying = false;
        cache.copied = false;
        if (r.px.frames.len == 0) return;
        const first = r.px.frames[0];
        const surface = c.SDL_CreateSurfaceFrom(r.px.w, r.px.h, c.SDL_PIXELFORMAT_RGBA32, first.data.ptr, @as(c_int, r.px.w) * 4) orelse return;
        defer c.SDL_DestroySurface(surface);
        const data = encoded(surface);
        if (data.len == 0) return;
        const clip = alloc.create([]u8) catch return alloc.free(data);
        clip.* = data;
        var mimes = [_][*c]const u8{clip_mime};
        cache.copied = c.SDL_SetClipboardData(clipData, clipCleanup, @ptrCast(clip), &mimes, mimes.len);
    }

    /// Alguma imagem ainda está baixando (os prints esperam por isso).
    pub fn busy(cache: *const Cache) bool {
        var it = cache.map.valueIterator();
        while (it.next()) |e| if (e.state == .loading) return true;
        return false;
    }

    /// Thread principal: cria as texturas que chegaram e solta as velhas.
    /// Retorna true se chegou alguma imagem (precisa redesenhar). Um GIF inteiro
    /// (até 300 texturas) não trava o quadro: passou do orçamento, o resto fica
    /// para a próxima volta.
    pub fn pump(cache: *Cache) bool {
        if (sys.web) cache.loadInline();
        var batch: std.ArrayList(Result) = .empty;
        defer batch.deinit(alloc);
        cache.results.drain(&batch);
        for (batch.items) |r| {
            if (r.clip) {
                cache.finishCopy(r);
            } else if (cache.renderer == null) {
                // Na bandeja: o que ainda chega não vira textura nem fica em pixels
                // (é pedido de novo se aparecer quando a janela voltar).
                cache.forgetPending(r.key);
                cache.freed_bytes +|= r.px.bytes();
                freeResult(r);
            } else cache.backlog.append(alloc, r) catch freeResult(r);
        }
        const worked = cache.backlog.items.len > cache.backlog_head or cache.uploading != null;
        // Passou a rajada: bastante memória foi solta nas arenas das threads.
        if (!worked and cache.freed_bytes >= trim_after_bytes) {
            cache.freed_bytes = 0;
            cache.trim_due = true;
        }
        const t0 = c.SDL_GetTicksNS();
        while (cache.renderer != null) {
            if (cache.uploading == null) {
                if (cache.backlog_head >= cache.backlog.items.len) {
                    // Tudo já subiu: recomeça do começo (sem mover nada a cada um que sai).
                    cache.backlog.clearRetainingCapacity();
                    cache.backlog_head = 0;
                    break;
                }
                const r = cache.backlog.items[cache.backlog_head];
                cache.backlog_head += 1;
                cache.beginUpload(r);
                continue;
            }
            cache.stepUpload();
            if (c.SDL_GetTicksNS() - t0 >= upload_budget_ns) break;
        }
        // A varredura do cache não precisa ser a cada quadro.
        if (worked or cache.now_ms - cache.evicted_ms > 500) {
            cache.evicted_ms = cache.now_ms;
            cache.evict();
        }
        return worked;
    }

    fn freeResult(r: Result) void {
        r.px.deinit();
    }

    fn beginUpload(cache: *Cache, r: Result) void {
        const e = cache.map.getPtr(r.key) orelse return freeResult(r);
        // Pedida de novo depois de sair do cache com um pedido andando (a janela foi para
        // a bandeja: `detach`): o primeiro resultado que chega vale, o outro sai.
        if (e.state != .loading) return freeResult(r);
        if (r.px.frames.len == 0) {
            e.state = .failed;
            return freeResult(r);
        }
        const frames = alloc.alloc(Frame, r.px.frames.len) catch {
            e.state = .failed;
            return freeResult(r);
        };
        cache.uploading = .{ .r = r, .frames = frames };
    }

    /// Mais uma textura do resultado em andamento (ou o fim dele).
    fn stepUpload(cache: *Cache) void {
        const u = &cache.uploading.?;
        const px = u.r.px;
        if (u.n < px.frames.len) created: {
            const pf = px.frames[u.n];
            const tex = c.SDL_CreateTexture(cache.renderer.?, c.SDL_PIXELFORMAT_RGBA32, c.SDL_TEXTUREACCESS_STATIC, px.w, px.h) orelse break :created;
            _ = c.SDL_UpdateTexture(tex, null, pf.data.ptr, @as(c_int, px.w) * 4);
            _ = c.SDL_SetTextureScaleMode(tex, c.SDL_SCALEMODE_LINEAR);
            _ = c.SDL_SetTextureBlendMode(tex, c.SDL_BLENDMODE_BLEND);
            u.end +|= @max(pf.delay_ms, 1);
            u.frames[u.n] = .{ .tex = tex, .end_ms = u.end };
            u.n += 1;
            if (u.n < px.frames.len) return;
        }
        // Acabou (ou o SDL não criou mais: fica com o que deu).
        var done = u.*;
        cache.uploading = null;
        cache.freed_bytes +|= @as(usize, px.w) * @as(usize, px.h) * 4 * px.frames.len;
        // O arquivo da animação que toca aos poucos passa para ela (ou é solto aqui).
        var seed = done.r.px.seed;
        done.r.px.seed = null;
        defer if (seed) |sd| alloc.free(sd.data);
        defer freeResult(done.r);
        const e = cache.map.getPtr(done.r.key) orelse {
            for (done.frames[0..done.n]) |f| c.SDL_DestroyTexture(f.tex);
            alloc.free(done.frames);
            return;
        };
        if (e.state != .loading) {
            for (done.frames[0..done.n]) |f| c.SDL_DestroyTexture(f.tex);
            alloc.free(done.frames);
            return;
        }
        if (done.n == 0) {
            alloc.free(done.frames);
            e.state = .failed;
            return;
        }
        var bytes = @as(usize, px.w) * px.h * 4 * done.n;
        var stream: ?*gif_stream.Stream = null;
        if (seed) |sd| {
            seed = null;
            stream = gif_stream.create(cache.renderer.?, sd, px.w, px.h);
            if (stream) |st| bytes += st.bytes;
        }
        e.* = .{ .name = e.name, .url_hash = e.url_hash, .state = .ready, .frames = alloc.realloc(done.frames, done.n) catch done.frames[0..done.n], .w = px.w, .h = px.h, .bytes = bytes, .used_ms = cache.now_ms, .stream = stream, .tint = tintOf(px.frames[0].data, px.w, px.h), .ready_ms = cache.now_ms - qa_skew_ms };
        cache.bytes += bytes;
    }

    /// Solta o que não aparece há `idle_ms` e, se passar do limite, as menos
    /// usadas recentemente (nunca as que estão na tela agora).
    fn evict(cache: *Cache) void {
        // Uma passada: as que podem sair (nunca as que carregam nem as vistas há menos de
        // 1 s), da menos usada para a mais, e quantas do começo saem (`ic.vitimas`).
        var cs: std.ArrayList(ic.Candidata) = .empty;
        defer cs.deinit(alloc);
        var it = cache.map.iterator();
        while (it.next()) |e| {
            const v = e.value_ptr;
            if (v.state == .loading or cache.drawn_ms - v.used_ms <= 1000) continue;
            cs.append(alloc, .{ .chave = e.key_ptr.*, .usada_ms = v.used_ms, .bytes = v.bytes }) catch return;
        }
        const n = ic.vitimas(cs.items, cache.drawn_ms, idle_ms, cache.bytes, cache.budget_bytes);
        for (cs.items[0..n]) |cd| cache.drop(cd.chave);
        // O que saiu precisa voltar ao sistema, senão a RAM não desce.
        if (n > 0) cache.trim_due = true;
    }

    fn drop(cache: *Cache, key: u64) void {
        var kv = cache.map.fetchRemove(key) orelse return;
        kv.value.free();
        cache.bytes -= kv.value.bytes;
    }

    /// A janela está na bandeja ou minimizada há um tempo (ver janela.zig). Sem
    /// quadros, `evict` não solta nada: o relógio dele é o último quadro desenhado.
    /// Retorna true se soltou alguma coisa. O que ainda chega é solto na próxima vez.
    pub fn releaseHidden(cache: *Cache) bool {
        var gone: std.ArrayList(u64) = .empty;
        defer gone.deinit(alloc);
        var it = cache.map.iterator();
        while (it.next()) |e| {
            const v = e.value_ptr;
            if (v.state == .loading) continue;
            if (v.state == .ready and janela.keepsImageHidden(v.bytes, v.frameCount(), cache.drawn_ms - v.used_ms)) continue;
            gone.append(alloc, e.key_ptr.*) catch break;
        }
        for (gone.items) |k| cache.drop(k);
        return gone.items.len > 0;
    }

    /// Uma entrada que ainda não tem imagem sai do cache (o pedido dela foi descartado).
    fn forgetPending(cache: *Cache, key: u64) void {
        const e = cache.map.getPtr(key) orelse return;
        if (e.state == .loading) cache.drop(key);
    }

    /// O renderizador vai embora: a janela foi para a bandeja (App.releaseGpu). Toda
    /// textura das imagens sai (os quadros dos GIFs também). A imagem pequena que estava
    /// na tela (`janela.keepsImageHidden`, a regra de `releaseHidden`) fica em pixels na
    /// memória e volta para a GPU quando for desenhada de novo, sem baixar nada: a
    /// janela volta com os avatares e os ícones. O resto sai do cache e é pedido de novo
    /// quando aparecer. Os pedidos na fila e o que ainda não virou textura também saem:
    /// com a janela fechada, ninguém vai ver.
    pub fn detach(cache: *Cache) void {
        const r = cache.renderer orelse return;
        if (cache.uploading) |u| {
            for (u.frames[0..u.n]) |f| c.SDL_DestroyTexture(f.tex);
            alloc.free(u.frames);
            cache.uploading = null;
            cache.forgetPending(u.r.key);
            freeResult(u.r);
        }
        for (cache.backlog.items[cache.backlog_head..]) |res| {
            cache.forgetPending(res.key);
            freeResult(res);
        }
        cache.backlog.clearRetainingCapacity();
        cache.backlog_head = 0;
        // Os pedidos que nenhuma thread pegou ainda (a cópia para a área de transferência fica).
        var jobs: std.ArrayList(Job) = .empty;
        defer jobs.deinit(alloc);
        cache.jobs.drain(&jobs);
        for (jobs.items) |jb| {
            if (jb.clip) {
                if (!cache.jobs.tryPush(jb)) {
                    freeJob(jb);
                    cache.copying = false;
                    cache.copied = false;
                }
                continue;
            }
            cache.forgetPending(jb.key);
            freeJob(jb);
        }
        // As que ficam em pixels saem da GPU de uma vez, por uma textura de desenho só.
        var max_w: c_int = 0;
        var max_h: c_int = 0;
        var it = cache.map.iterator();
        while (it.next()) |e| if (parks(cache, e.value_ptr)) {
            max_w = @max(max_w, e.value_ptr.w);
            max_h = @max(max_h, e.value_ptr.h);
        };
        const target = if (max_w > 0) c.SDL_CreateTexture(r, c.SDL_PIXELFORMAT_RGBA32, c.SDL_TEXTUREACCESS_TARGET, max_w, max_h) else null;
        defer if (target) |t| c.SDL_DestroyTexture(t);
        var gone: std.ArrayList(u64) = .empty;
        defer gone.deinit(alloc);
        it = cache.map.iterator();
        while (it.next()) |e| {
            const v = e.value_ptr;
            switch (v.state) {
                // O pedido dele foi descartado acima, ou está numa thread e é solto ao chegar.
                .loading => gone.append(alloc, e.key_ptr.*) catch {},
                .failed => {},
                .ready => {
                    const px = if (parks(cache, v)) if (target) |t| readBack(r, t, v.frames[0].tex, v.w, v.h) else null else null;
                    if (px) |p| {
                        for (v.frames) |f| c.SDL_DestroyTexture(f.tex);
                        alloc.free(v.frames);
                        v.frames = &.{};
                        v.parked = p;
                    } else gone.append(alloc, e.key_ptr.*) catch {};
                },
            }
        }
        for (gone.items) |k| cache.drop(k);
        cache.renderer = null;
        cache.next_frame_ms = std.math.maxInt(i64);
        cache.trim_due = true;
    }

    /// O renderizador novo (a janela voltou da bandeja). As imagens em pixels voltam
    /// para a GPU quando forem desenhadas; as outras são pedidas de novo.
    pub fn attach(cache: *Cache, renderer: *c.SDL_Renderer) void {
        cache.renderer = renderer;
    }

    /// Fica em pixels na bandeja (`detach`).
    fn parks(cache: *const Cache, v: *const Entry) bool {
        return v.state == .ready and v.frames.len == 1 and v.stream == null and
            janela.keepsImageHidden(v.bytes, v.frameCount(), cache.drawn_ms - v.used_ms);
    }

    /// A guardada em pixels de volta numa textura. Falso sem renderizador ou se não deu.
    fn unpark(cache: *Cache, e: *Entry) bool {
        const r = cache.renderer orelse return false;
        if (e.parked.len == 0) return false;
        const frames = alloc.alloc(Frame, 1) catch return false;
        const tex = c.SDL_CreateTexture(r, c.SDL_PIXELFORMAT_RGBA32, c.SDL_TEXTUREACCESS_STATIC, e.w, e.h) orelse {
            alloc.free(frames);
            return false;
        };
        _ = c.SDL_UpdateTexture(tex, null, e.parked.ptr, @as(c_int, e.w) * 4);
        _ = c.SDL_SetTextureScaleMode(tex, c.SDL_SCALEMODE_LINEAR);
        _ = c.SDL_SetTextureBlendMode(tex, c.SDL_BLENDMODE_BLEND);
        frames[0] = .{ .tex = tex, .end_ms = 1 };
        alloc.free(e.parked);
        e.parked = &.{};
        e.frames = frames;
        cache.unparked +%= 1;
        return true;
    }

    /// Quantas estão guardadas em pixels, sem textura (o QA confere).
    pub fn parkedCount(cache: *const Cache) usize {
        var n: usize = 0;
        var it = cache.map.valueIterator();
        while (it.next()) |e| {
            if (e.parked.len > 0) n += 1;
        }
        return n;
    }

    /// Quantas texturas as imagens têm agora (os quadros dos GIFs contam; o QA confere).
    pub fn textureCount(cache: *const Cache) usize {
        var n: usize = 0;
        var it = cache.map.valueIterator();
        while (it.next()) |e| n += e.frames.len + @intFromBool(e.stream != null);
        return n;
    }

    /// Quantas imagens estão prontas (a página de Desempenho mostra).
    pub fn readyCount(cache: *const Cache) usize {
        var n: usize = 0;
        var it = cache.map.valueIterator();
        while (it.next()) |e| if (e.state == .ready) {
            n += 1;
        };
        return n;
    }

    fn freeJob(jb: Job) void {
        alloc.free(jb.url);
    }

    /// Os pixels de `tex` (w×h, RGBA) lidos de volta da GPU: desenhada sem mistura num
    /// canto de `target` (uma textura de desenho pelo menos desse tamanho), e lida dali.
    /// Null se não deu.
    fn readBack(r: *c.SDL_Renderer, target: *c.SDL_Texture, tex: *c.SDL_Texture, w: u16, h: u16) ?[]u8 {
        if (w == 0 or h == 0) return null;
        const prev = c.SDL_GetRenderTarget(r);
        defer _ = c.SDL_SetRenderTarget(r, prev);
        if (!c.SDL_SetRenderTarget(r, target)) return null;
        _ = c.SDL_SetRenderDrawColor(r, 0, 0, 0, 0);
        _ = c.SDL_RenderClear(r);
        // Cópia exata: sem mistura com o fundo e sem filtro (o tamanho é o mesmo).
        _ = c.SDL_SetTextureBlendMode(tex, c.SDL_BLENDMODE_NONE);
        _ = c.SDL_SetTextureScaleMode(tex, c.SDL_SCALEMODE_NEAREST);
        const fw: f32 = @floatFromInt(w);
        const fh: f32 = @floatFromInt(h);
        const dst: c.SDL_FRect = .{ .x = 0, .y = 0, .w = fw, .h = fh };
        if (!c.SDL_RenderTexture(r, tex, null, &dst)) return null;
        const area: c.SDL_Rect = .{ .x = 0, .y = 0, .w = w, .h = h };
        const read = c.SDL_RenderReadPixels(r, &area) orelse return null;
        defer c.SDL_DestroySurface(read);
        const rgba = if (read.*.format == c.SDL_PIXELFORMAT_RGBA32) read else c.SDL_ConvertSurface(read, c.SDL_PIXELFORMAT_RGBA32) orelse return null;
        defer if (rgba != read) c.SDL_DestroySurface(rgba);
        if (rgba.*.w != w or rgba.*.h != h) return null;
        const row = @as(usize, w) * 4;
        const out = alloc.alloc(u8, row * h) catch return null;
        const src: [*]const u8 = @ptrCast(rgba.*.pixels orelse {
            alloc.free(out);
            return null;
        });
        const pitch: usize = @intCast(rgba.*.pitch);
        for (0..h) |y| @memcpy(out[y * row ..][0..row], src[y * pitch ..][0..row]);
        return out;
    }

    /// Navegador: o trabalho das threads de mídia na thread da página, uns poucos
    /// pedidos por quadro (a demonstração gera as imagens, não baixa nada).
    fn loadInline(cache: *Cache) void {
        const t0 = c.SDL_GetTicksNS();
        while (c.SDL_GetTicksNS() - t0 < upload_budget_ns) {
            const jb = cache.jobs.waitPop(0) orelse return;
            defer freeJob(jb);
            var curl: ?*c.CURL = null;
            const res = load(&curl, jb, &cache.stopping);
            if (!cache.results.tryPush(.{ .key = jb.key, .clip = jb.clip, .px = res })) res.deinit();
        }
    }

    // --- Thread de mídia --------------------------------------------------------

    fn worker(data: ?*anyopaque) callconv(.c) c_int {
        const cache: *Cache = @ptrCast(@alignCast(data.?));
        // Mídia nunca disputa a CPU com a interface.
        _ = c.SDL_SetCurrentThreadPriority(c.SDL_THREAD_PRIORITY_LOW);
        var curl: ?*c.CURL = null;
        defer if (curl) |h| c.curl_easy_cleanup(h);
        while (!cache.stopping.load(.acquire)) {
            // O pedido mais novo primeiro: é o que está na tela agora. Sem pedido, dorme até
            // chegar um (ou até `deinit` parar a fila), sem acordar à toa.
            const jb = cache.jobs.waitPop(-1) orelse continue;
            defer freeJob(jb);
            const res = load(&curl, jb, &cache.stopping);
            if (cache.stopping.load(.acquire)) {
                // Encerrando: ninguém mais vai ler a fila de resultados.
                res.deinit();
                continue;
            }
            // Sem memória para pôr na fila: solta os pixels e tenta mandar só o resultado
            // vazio, que vira falha no `pump` (senão a entrada ficaria carregando).
            if (!cache.results.tryPush(.{ .key = jb.key, .clip = jb.clip, .px = res })) {
                res.deinit();
                _ = cache.results.tryPush(.{ .key = jb.key, .clip = jb.clip });
            }
            platform.Window.wake(cache.wake_type, .media);
        }
        return 0;
    }
};

/// Quem guarda as imagens para o texto dentro delas (net/ocr_imagens.zig `offer`); null
/// enquanto a opção nunca foi ligada. Chamado nas threads de mídia.
pub var ocr_tap: ?*const fn (url: []const u8, bytes: []const u8) void = null;

/// Os últimos arquivos pequenos baixados: a mesma foto em dois tamanhos (conversa e lista de
/// membros) não baixa duas vezes. 48 arquivos de até 96 KB; solta junto com as imagens.
const Recent = struct { url_hash: u64 = 0, data: []u8 = &.{} };
var recent: [48]Recent = @splat(.{});
var recent_next: usize = 0;
var recent_mutex: ?*c.SDL_Mutex = null;

fn recentGet(url: []const u8, out: *std.ArrayList(u8)) bool {
    const h = std.hash.Wyhash.hash(0, url);
    c.SDL_LockMutex(recent_mutex);
    defer c.SDL_UnlockMutex(recent_mutex);
    for (recent) |e| {
        if (e.url_hash == h and e.data.len > 0) {
            out.appendSlice(alloc, e.data) catch return false;
            return true;
        }
    }
    return false;
}

fn recentPut(url: []const u8, data: []const u8) void {
    if (data.len == 0 or data.len > 96 * 1024) return;
    const copy = alloc.dupe(u8, data) catch return;
    c.SDL_LockMutex(recent_mutex);
    defer c.SDL_UnlockMutex(recent_mutex);
    const slot = &recent[recent_next];
    if (slot.data.len > 0) alloc.free(slot.data);
    slot.* = .{ .url_hash = std.hash.Wyhash.hash(0, url), .data = copy };
    recent_next = (recent_next + 1) % recent.len;
}

pub fn recentClear() void {
    c.SDL_LockMutex(recent_mutex);
    defer c.SDL_UnlockMutex(recent_mutex);
    for (&recent) |*e| {
        if (e.data.len > 0) alloc.free(e.data);
        e.* = .{};
    }
    for (&anim_recent) |*e| {
        if (e.data.len > 0) alloc.free(e.data);
        e.* = .{};
    }
}

/// O vídeo que a página de cada GIF antigo do Tenor (só a página) disse, para a estrela
/// dele guardar a mídia (core/gif_favorites.zig `target`): só depois de a página abrir, e
/// só os últimos 64. Pequeno e sem dono: fica até o app fechar.
const TenorSeen = struct { page_hash: u64 = 0, len: u16 = 0, video: [256]u8 = undefined };
var tenor_seen: [64]TenorSeen = @splat(.{});
var tenor_next: usize = 0;

fn tenorNote(page: []const u8, video: []const u8) void {
    if (video.len == 0 or video.len > 256) return;
    const h = std.hash.Wyhash.hash(0, page);
    c.SDL_LockMutex(recent_mutex);
    defer c.SDL_UnlockMutex(recent_mutex);
    for (&tenor_seen) |*e| if (e.page_hash == h and e.len > 0) return;
    const slot = &tenor_seen[tenor_next];
    slot.page_hash = h;
    slot.len = @intCast(video.len);
    @memcpy(slot.video[0..video.len], video);
    tenor_next = (tenor_next + 1) % tenor_seen.len;
}

/// O vídeo da página `page` (tenor.com/view/…) de um GIF antigo do Tenor, se as imagens já
/// abriram a página (copiado em `buf`). null = ainda não.
pub fn tenorVideoOf(buf: []u8, page: []const u8) ?[]const u8 {
    const h = std.hash.Wyhash.hash(0, page);
    c.SDL_LockMutex(recent_mutex);
    defer c.SDL_UnlockMutex(recent_mutex);
    for (&tenor_seen) |*e| if (e.page_hash == h and e.len > 0 and e.len <= buf.len) {
        @memcpy(buf[0..e.len], e.video[0..e.len]);
        return buf[0..e.len];
    };
    return null;
}

/// As duas últimas animações baixadas que não cabem em `recent` (até 4 MB cada): a estrela
/// num GIF que acabou de tocar faz o clipe dele (ui/gif_clips.zig) com o arquivo que já
/// está aqui, sem baixar de novo. Soltas junto com as imagens.
var anim_recent: [2]Recent = @splat(.{});
var anim_next: usize = 0;
const anim_keep_max = 4 * 1024 * 1024;

fn animPut(url: []const u8, data: []const u8) void {
    if (data.len <= 96 * 1024 or data.len > anim_keep_max) return;
    const copy = alloc.dupe(u8, data) catch return;
    c.SDL_LockMutex(recent_mutex);
    defer c.SDL_UnlockMutex(recent_mutex);
    const slot = &anim_recent[anim_next];
    if (slot.data.len > 0) alloc.free(slot.data);
    slot.* = .{ .url_hash = std.hash.Wyhash.hash(0, url), .data = copy };
    anim_next = (anim_next + 1) % anim_recent.len;
}

/// O arquivo de `url` se as imagens acabaram de baixar (para o clipe da estrela). `out` no
/// c_allocator. Qualquer thread.
pub fn cachedSource(url: []const u8, out: *std.ArrayList(u8)) bool {
    if (recentGet(url, out)) return true;
    const h = std.hash.Wyhash.hash(0, url);
    c.SDL_LockMutex(recent_mutex);
    defer c.SDL_UnlockMutex(recent_mutex);
    for (anim_recent) |e| {
        if (e.url_hash == h and e.data.len > 0) {
            out.appendSlice(alloc, e.data) catch return false;
            return true;
        }
    }
    return false;
}

/// O arquivo de `url`, se as imagens já baixaram e ele é o original (para salvar e
/// exportar sem pedir de novo). Só endereço que vai sem redução: o do proxy de
/// mídia guardado aqui pode ser a cópia reduzida. Qualquer thread.
pub fn recentOriginal(url: []const u8, out: *std.ArrayList(u8)) bool {
    var b: [2048]u8 = undefined;
    const asked = proxiedUrl(&b, url, 64, 64) orelse return false;
    if (!std.mem.eql(u8, asked, url)) return false;
    return recentGet(url, out);
}

/// Uma imagem da demonstração ("demo:3", "demo:av:2") como PNG: é o "arquivo" dela
/// para salvar e exportar. Qualquer thread (só calcula).
pub fn demoPng(url: []const u8, side: u16, out: *std.ArrayList(u8)) bool {
    if (!std.mem.startsWith(u8, url, "demo:")) return false;
    var stop: std.atomic.Value(bool) = .init(false);
    const px = demo(.{ .url = @constCast(url), .max_w = side, .max_h = side }, &stop);
    defer px.deinit();
    if (px.frames.len == 0 or px.w == 0 or px.h == 0) return false;
    const surface = c.SDL_CreateSurfaceFrom(px.w, px.h, c.SDL_PIXELFORMAT_RGBA32, px.frames[0].data.ptr, @as(c_int, px.w) * 4) orelse return false;
    defer c.SDL_DestroySurface(surface);
    const io = c.SDL_IOFromDynamicMem() orelse return false;
    defer _ = c.SDL_CloseIO(io);
    if (!c.SDL_SavePNG_IO(surface, io, false)) return false;
    const size: usize = @intCast(@max(c.SDL_GetIOSize(io), 0));
    const data = c.SDL_GetPointerProperty(c.SDL_GetIOProperties(io), c.SDL_PROP_IOSTREAM_DYNAMIC_MEMORY_POINTER, null) orelse return false;
    out.appendSlice(alloc, @as([*]const u8, @ptrCast(data))[0..size]) catch return false;
    return true;
}

fn load(curl: *?*c.CURL, jb: Job, stop: *std.atomic.Value(bool)) Pixels {
    if (std.mem.startsWith(u8, jb.url, "demo:")) return demo(jb, stop);
    // Vídeo vira animação só no GIF antigo do Tenor. Em qualquer outro endereço
    // (um .mp4 renomeado para .gif, por exemplo), os decodificadores do sistema
    // não rodam em algo que a pessoa só passou o olho: vídeo é com um clique.
    var allow_video = false;
    // Baixado agora pelo endereço do proxy (não arquivo, Tenor nem guardado), pedido
    // sem tamanho, e o que o servidor disse do pedido (para o log).
    var from_net = false;
    var original = false;
    var info: FetchInfo = .{};
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(alloc);
    if (std.mem.startsWith(u8, jb.url, "file://")) {
        var pbuf: [1024]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&pbuf, "{s}", .{jb.url[7..]}, 0) catch return .{};
        var size: usize = 0;
        const data = c.SDL_LoadFile(path.ptr, &size) orelse {
            logFail(jb.url, "não abriu o arquivo", .{});
            return .{};
        };
        defer c.SDL_free(data);
        if (size > max_download) {
            logFail(jb.url, "grande demais ({d} bytes)", .{size});
            return .{};
        }
        bytes.appendSlice(alloc, @as([*]const u8, @ptrCast(data))[0..size]) catch return .{};
    } else if (std.mem.startsWith(u8, jb.url, media_url.tenor_page)) {
        if (!tenorPage(curl, jb, &bytes, stop, &allow_video)) return .{};
    } else if (!recentGet(jb.url, &bytes)) {
        from_net = true;
        var got = downloadAs(curl, jb, &bytes, stop, false, &info);
        // O proxy de mídia recusou a imagem reduzida: a original, que o cache reduz aqui.
        if (got != .ok and media_url.retryOriginal(jb.url, jb.max_w, jb.max_h, got)) {
            logFail(jb.url, "a reduzida falhou; pedindo a original", .{});
            bytes.clearRetainingCapacity();
            info = .{};
            got = downloadAs(curl, jb, &bytes, stop, true, &info);
            original = true;
        }
        if (got != .ok) return .{};
    }
    var px = decodeSlot(bytes.items, jb, stop, allow_video);
    if (px.frames.len == 0) {
        logUndecoded(jb.url, bytes.items, &info);
        // O proxy mandou o que não sabemos abrir (AVIF, uma página de erro): a original.
        if (from_net and !original and !allow_video and media_url.retryOriginal(jb.url, jb.max_w, jb.max_h, .undecodable)) {
            logFail(jb.url, "pedindo a original", .{});
            bytes.clearRetainingCapacity();
            info = .{};
            if (downloadAs(curl, jb, &bytes, stop, true, &info) != .ok) return px;
            px = decodeSlot(bytes.items, jb, stop, false);
            if (px.frames.len == 0) logUndecoded(jb.url, bytes.items, &info);
        }
    }
    // Só o que abriu fica guardado para o próximo tamanho.
    if (from_net and px.frames.len > 0) recentPut(jb.url, bytes.items);
    // Texto dentro das imagens (net/ocr_imagens.zig): com a opção ligada, uma cópia do
    // anexo parado que acabou de abrir, para ler com o app parado sem baixar de novo.
    if (ocr_tap) |tap| if (px.frames.len == 1 and px.seed == null and bytes.items.len > 0) tap(jb.url, bytes.items);
    // A animação também, por pouco tempo: a estrela faz o clipe dela sem baixar de novo.
    if (from_net and (px.frames.len > 1 or px.seed != null)) animPut(jb.url, bytes.items);
    return px;
}

/// GIF antigo do Tenor: a página diz o endereço novo do vídeo, e dele sai o WebP animado
/// (só com Configurações → Privacidade → GIFs ligado). Sem o WebP (os GIFs mais antigos só
/// existem em MP4): o próprio MP4, decodificado pelo FFmpeg do sistema, se tiver
/// (`allow_video` vira true).
fn tenorPage(curl: *?*c.CURL, jb: Job, bytes: *std.ArrayList(u8), stop: *std.atomic.Value(bool), allow_video: *bool) bool {
    var page: std.ArrayList(u8) = .empty;
    defer page.deinit(alloc);
    var pj = jb;
    pj.url = @constCast(jb.url[media_url.tenor_page.len..]);
    if (!download(curl, pj, &page, stop)) return false;
    var ub: [512]u8 = undefined;
    const video = media_url.tenorVideoFromPage(page.items) orelse {
        logFail(pj.url, "página do Tenor sem og:video", .{});
        return false;
    };
    tenorNote(pj.url, video);
    if (media_url.gifFromVideo(&ub, video)) |webp| {
        pj.url = @constCast(webp);
        if (download(curl, pj, bytes, stop)) return true;
    }
    // Já sabendo que tem (mesmo solto), nem carrega: quem decodifica carrega.
    if (!(ffmpeg.known() orelse ffmpeg.tem())) return false;
    bytes.clearRetainingCapacity();
    pj.url = @constCast(video);
    if (!download(curl, pj, bytes, stop)) return false;
    allow_video.* = true;
    return true;
}

/// Baixa o arquivo de `url` para fazer um clipe (ui/gif_clips.zig) pelo caminho das
/// imagens: só de domínios permitidos, com o proxy das configurações, pedindo ao proxy de
/// mídia do Discord o lado `side` (e a original, se ele recusar), e a página do GIF antigo
/// do Tenor virando o WebP ou o MP4 (`allow_video` = true: só abre com FFmpeg). `out` no
/// c_allocator. Qualquer thread menos a da interface.
pub fn downloadSource(curl: *?*c.CURL, url: []const u8, side: u16, out: *std.ArrayList(u8), stop: *std.atomic.Value(bool), allow_video: *bool) bool {
    const jb: Job = .{ .url = @constCast(url), .max_w = side, .max_h = side };
    if (std.mem.startsWith(u8, url, media_url.tenor_page)) return tenorPage(curl, jb, out, stop, allow_video);
    var info: FetchInfo = .{};
    var got = downloadAs(curl, jb, out, stop, false, &info);
    if (got != .ok and media_url.retryOriginal(url, side, side, got)) {
        out.clearRetainingCapacity();
        info = .{};
        got = downloadAs(curl, jb, out, stop, true, &info);
    }
    return got == .ok;
}

/// Como decodificar: vídeo só no GIF que só existe em MP4; `stream` toca sempre aos
/// poucos (o primeiro quadro fica como o parado); `tap` recebe os quadros um a um.
const Opts = struct {
    allow_video: bool = false,
    stream: bool = false,
    tap: ?*const Tap = null,
};

/// Quem recebe os quadros de uma animação um a um, no tamanho original (RGBA sw×sh, a
/// memória é do decodificador), com quanto cada um dura. false = parar. Nada fica guardado
/// na memória das imagens.
pub const Tap = struct {
    ctx: *anyopaque,
    frame: *const fn (ctx: *anyopaque, rgba: []const u8, sw: usize, sh: usize, ms: u32) bool,
    /// Sem o prazo de `max_decode_ms`: quem recebe gasta o tempo dele com cada quadro (a
    /// legenda dos GIFs codifica enquanto decodifica) e para pelo `stop`.
    sem_prazo: bool = false,
};

/// Decodifica `data` (GIF, WebP, APNG, ou o MP4 do Tenor com `allow_video` e FFmpeg)
/// passando cada quadro para `tap`, numa das vagas de decodificação. Imagem parada não
/// passa pelo `tap`: volta em Pixels, já reduzida a side×side. Qualquer thread menos a da
/// interface.
pub fn decodeFrames(data: []const u8, side: u16, stop: *std.atomic.Value(bool), allow_video: bool, tap: *const Tap) Pixels {
    if (decode_slots) |sem| c.SDL_WaitSemaphore(sem);
    defer if (decode_slots) |sem| c.SDL_SignalSemaphore(sem);
    return decode(data, side, side, stop, .{ .allow_video = allow_video, .tap = tap });
}

/// Os quadros de uma imagem da demonstração ("demo:gif") com lado `side` (só calcula:
/// qualquer thread).
pub fn demoFrames(url: []const u8, side: u16, stop: *std.atomic.Value(bool)) Pixels {
    if (!std.mem.startsWith(u8, url, "demo:")) return .{};
    return demo(.{ .url = @constCast(url), .max_w = side, .max_h = side }, stop);
}

/// Decodifica numa das vagas (no máximo 2 ao mesmo tempo).
fn decodeSlot(data: []const u8, jb: Job, stop: *std.atomic.Value(bool), allow_video: bool) Pixels {
    if (decode_slots) |sem| c.SDL_WaitSemaphore(sem);
    defer if (decode_slots) |sem| c.SDL_SignalSemaphore(sem);
    return decode(data, jb.max_w, jb.max_h, stop, .{ .allow_video = allow_video, .stream = jb.stream });
}

/// Os primeiros bytes e o tipo que o servidor disse: "ftypavif" é AVIF, "<!DO" é uma página.
fn logUndecoded(url: []const u8, data: []const u8, info: *const FetchInfo) void {
    logFail(url, "não decodificou ({d} bytes, tipo \"{s}\", começa com {x})", .{ data.len, info.contentType(), data[0..@min(12, data.len)] });
}

/// Com LARPER_DEBUG_MEDIA, diz no log por que uma imagem falhou. Só host e
/// caminho: a query das URLs do Discord leva assinaturas.
fn logFail(url: []const u8, comptime fmt: []const u8, args: anytype) void {
    if (c.SDL_getenv("LARPER_DEBUG_MEDIA") == null and !@import("../platform/debug_log.zig").isOn()) return;
    std.log.info("mídia {s}: " ++ fmt, .{media_url.logPart(url)} ++ args);
}

/// Para onde vão os bytes de um `fetch`: `write(ctx, pedaço, tamanho total
/// ou -1)`; false interrompe. Só recebe o corpo de uma resposta 200.
pub const Sink = struct {
    ctx: *anyopaque,
    write: *const fn (*anyopaque, []const u8, i64) bool,
};

/// `ok_status`: o código da resposta que leva o corpo para o `sink` (206 num pedaço).
const Transfer = struct { sink: Sink, h: *c.CURL, stopped: bool = false, ok_status: c_long = 200 };

fn writeCb(ptr: [*]const u8, size: usize, n: usize, ud: *anyopaque) callconv(.c) usize {
    const t: *Transfer = @ptrCast(@alignCast(ud));
    const len = size * n;
    var status: c_long = 0;
    _ = c.curl_easy_getinfo(t.h, c.CURLINFO_RESPONSE_CODE, &status);
    // O corpo de um redirecionamento (ou de um erro) não é a mídia.
    if (status != t.ok_status) return len;
    var total: c.curl_off_t = -1;
    _ = c.curl_easy_getinfo(t.h, c.CURLINFO_CONTENT_LENGTH_DOWNLOAD_T, &total);
    if (!t.sink.write(t.sink.ctx, ptr[0..len], total)) {
        t.stopped = true;
        return 0;
    }
    return len;
}

/// Tudo num ArrayList, até `max_download`.
const ListSink = struct {
    list: *std.ArrayList(u8),
    too_big: bool = false,

    fn sink(s: *ListSink) Sink {
        return .{ .ctx = s, .write = write };
    }

    fn write(ud: *anyopaque, chunk: []const u8, total: i64) bool {
        const s: *ListSink = @ptrCast(@alignCast(ud));
        if (s.list.items.len + chunk.len > max_download or total > @as(i64, max_download)) {
            s.too_big = true;
            return false;
        }
        s.list.appendSlice(alloc, chunk) catch return false;
        return true;
    }
};

fn abortCb(ud: ?*anyopaque, _: c.curl_off_t, _: c.curl_off_t, _: c.curl_off_t, _: c.curl_off_t) callconv(.c) c_int {
    const stop: *std.atomic.Value(bool) = @ptrCast(@alignCast(ud.?));
    return @intFromBool(stop.load(.acquire));
}

/// O libcurl só é iniciado quando a primeira imagem de verdade é pedida
/// (a demonstração não usa rede). Várias threads chegam aqui ao mesmo tempo.
var curl_mutex: ?*c.SDL_Mutex = null;
var curl_inited = false;

pub fn curlGlobalInit() void {
    c.SDL_LockMutex(curl_mutex);
    defer c.SDL_UnlockMutex(curl_mutex);
    if (curl_inited) return;
    // O curl aloca pelas funções que contam (platform/mem_contas.zig); no navegador não há curl.
    if (@import("builtin").os.tag == .emscripten) _ = c.curl_global_init(c.CURL_GLOBAL_DEFAULT) else @import("../platform/mem_contas.zig").curlInit();
    curl_inited = true;
}

fn download(curl: *?*c.CURL, jb: Job, out: *std.ArrayList(u8), stop: *std.atomic.Value(bool)) bool {
    var info: FetchInfo = .{};
    return downloadAs(curl, jb, out, stop, false, &info) == .ok;
}

/// Baixa a imagem de `jb` pedindo o tamanho ao proxy de mídia ou, com `original`, o
/// endereço como veio.
fn downloadAs(curl: *?*c.CURL, jb: Job, out: *std.ArrayList(u8), stop: *std.atomic.Value(bool), original: bool, info: *FetchInfo) media_url.Fetched {
    var ubuf: [2048]u8 = undefined;
    const url = (if (original) std.fmt.bufPrintSentinel(&ubuf, "{s}", .{jb.url}, 0) catch null else proxiedUrl(&ubuf, jb.url, jb.max_w, jb.max_h)) orelse return .network;
    var ls: ListSink = .{ .list = out };
    if (!fetchEx(curl, url, ls.sink(), stop, 25, info)) {
        if (ls.too_big) {
            logFail(jb.url, "grande demais (mais de {d} MB)", .{max_download / (1024 * 1024)});
            return .too_big;
        }
        if (stop.load(.acquire)) return .stopped;
        if (info.status < 300) return .network;
        // O que o app pôs no pedido (o resto do endereço já está no log do `fetchEx`).
        if (!original and url.len > jb.url.len) logFail(jb.url, "o pedido levou {s}", .{url[jb.url.len..]});
        return .http_error;
    }
    if (out.items.len == 0) {
        logFail(jb.url, "resposta vazia", .{});
        return .http_error;
    }
    return .ok;
}

/// O que a última resposta de um `fetchEx` disse (para o log e para saber se vale pedir
/// a imagem de outro jeito).
pub const FetchInfo = struct {
    /// Código HTTP da última resposta; 0 se não houve (erro de rede, domínio recusado).
    status: c_long = 0,
    ctype: [64]u8 = undefined,
    ctype_len: u8 = 0,

    pub fn contentType(f: *const FetchInfo) []const u8 {
        return f.ctype[0..f.ctype_len];
    }
};

/// Downloads de mídia começados no app inteiro (imagens, vídeo, voz, "Salvar"): o QA
/// confere que exportar uma conversa não começa nenhum.
pub var fetches: std.atomic.Value(u32) = .init(0);

/// Baixa `url` como está (sem pedir tamanho ao proxy de mídia) para `sink`.
/// Só de domínios permitidos, redirecionamentos conferidos um a um e com o
/// proxy das configurações. `timeout_s` = 0: sem limite total (vídeo), mas
/// desiste se ficar 20 s quase parado.
pub fn fetch(curl: *?*c.CURL, url: [:0]const u8, sink: Sink, stop: *std.atomic.Value(bool), timeout_s: c_long) bool {
    var info: FetchInfo = .{};
    return fetchEx(curl, url, sink, stop, timeout_s, &info);
}

pub fn fetchEx(curl: *?*c.CURL, url: [:0]const u8, sink: Sink, stop: *std.atomic.Value(bool), timeout_s: c_long, info: *FetchInfo) bool {
    return fetchCore(curl, url, sink, stop, timeout_s, info, null);
}

/// Só um pedaço do arquivo (`range`: "início-fim", em bytes, os dois inclusos), pelo
/// mesmo caminho do `fetch`: domínios permitidos, redirecionamentos conferidos, o proxy
/// das configurações. Vale só a resposta 206: um servidor que mandaria o arquivo
/// inteiro (200) não manda nada.
pub fn fetchRange(curl: *?*c.CURL, url: [:0]const u8, sink: Sink, stop: *std.atomic.Value(bool), timeout_s: c_long, range: [:0]const u8, info: *FetchInfo) bool {
    return fetchCore(curl, url, sink, stop, timeout_s, info, range);
}

fn fetchCore(curl: *?*c.CURL, url: [:0]const u8, sink: Sink, stop: *std.atomic.Value(bool), timeout_s: c_long, info: *FetchInfo, range: ?[:0]const u8) bool {
    if (!allowedHost(url)) {
        logFail(url, "domínio não permitido", .{});
        return false;
    }
    _ = fetches.fetchAdd(1, .monotonic);
    // A rede mudou (VPN) depois do último download deste handle: a conexão guardada nele morreu.
    const rede = rede_mudou.geracao.load(.acquire);
    if (curl.*) |velho| {
        var dele: ?*anyopaque = null;
        _ = c.curl_easy_getinfo(velho, c.CURLINFO_PRIVATE, &dele);
        if (@intFromPtr(dele) != rede) {
            c.curl_easy_cleanup(velho);
            curl.* = null;
        }
    }
    if (curl.* == null) {
        curlGlobalInit();
        curl.* = c.curl_easy_init();
        if (curl.*) |h| @import("../platform/sys.zig").curlTls(h);
    }
    const h = curl.* orelse return false;
    // Redirecionamentos seguidos à mão: cada destino passa pelo allowedHost
    // (o curl seguiria qualquer um e o app se conectaria a outro servidor).
    var cur: [2048]u8 = undefined;
    var cur_url: [:0]const u8 = url;
    var hops: u8 = 0;
    while (true) : (hops += 1) {
        var t: Transfer = .{ .sink = sink, .h = h, .ok_status = if (range != null) 206 else 200 };
        c.curl_easy_reset(h);
        _ = c.curl_easy_setopt(h, c.CURLOPT_PRIVATE, @as(?*anyopaque, @ptrFromInt(rede)));
        @import("../platform/sys.zig").curlTls(h);
        // No QA da conta grande o CDN é o Discord de mentira local (net/enderecos.zig).
        var local_buf: [2200]u8 = undefined;
        const go_url = enderecos.midiaLocal(&local_buf, cur_url) orelse cur_url;
        _ = c.curl_easy_setopt(h, c.CURLOPT_URL, go_url.ptr);
        _ = c.curl_easy_setopt(h, c.CURLOPT_NOSIGNAL, @as(c_long, 1));
        // No CDN do Discord, o mesmo UA do cliente web: um "larperCord/0.1"
        // aqui é um fingerprint de graça. Fora do Discord, o app se identifica.
        const ua: [*c]const u8 = if (media_url.discordHost(cur_url)) web_client.user_agent.ptr else "Mozilla/5.0 (X11; Linux x86_64) larperCord/0.1";
        _ = c.curl_easy_setopt(h, c.CURLOPT_USERAGENT, ua);
        _ = c.curl_easy_setopt(h, c.CURLOPT_WRITEFUNCTION, writeCb);
        _ = c.curl_easy_setopt(h, c.CURLOPT_WRITEDATA, &t);
        if (timeout_s > 0) {
            _ = c.curl_easy_setopt(h, c.CURLOPT_TIMEOUT, timeout_s);
        } else {
            _ = c.curl_easy_setopt(h, c.CURLOPT_CONNECTTIMEOUT, @as(c_long, 20));
            _ = c.curl_easy_setopt(h, c.CURLOPT_LOW_SPEED_LIMIT, @as(c_long, 1024));
            _ = c.curl_easy_setopt(h, c.CURLOPT_LOW_SPEED_TIME, @as(c_long, 20));
        }
        _ = c.curl_easy_setopt(h, c.CURLOPT_FOLLOWLOCATION, @as(c_long, 0));
        _ = c.curl_easy_setopt(h, c.CURLOPT_PROTOCOLS_STR, enderecos.protocolosMidia());
        // Um pedaço é de bytes do arquivo como está: sem compressão no caminho.
        if (range) |rg| {
            _ = c.curl_easy_setopt(h, c.CURLOPT_RANGE, rg.ptr);
        } else _ = c.curl_easy_setopt(h, c.CURLOPT_ACCEPT_ENCODING, @import("../platform/sys.zig").acceptEncoding());
        // Proxy das configurações (mídia de fora, ou tudo).
        var pbuf: proxy.Buf = undefined;
        if (proxy.forUrl(&pbuf, cur_url)) |p| _ = c.curl_easy_setopt(h, c.CURLOPT_PROXY, p.ptr);
        // Fechar o app interrompe o download na hora.
        _ = c.curl_easy_setopt(h, c.CURLOPT_NOPROGRESS, @as(c_long, 0));
        _ = c.curl_easy_setopt(h, c.CURLOPT_XFERINFOFUNCTION, abortCb);
        _ = c.curl_easy_setopt(h, c.CURLOPT_XFERINFODATA, stop);
        // A aba Rede do Inspetor (só gravando): o pedido, os cabeçalhos da resposta e o tamanho.
        var insp_h: std.ArrayList(u8) = .empty;
        defer insp_h.deinit(std.heap.c_allocator);
        const insp_id = if (insp.gravando()) blk: {
            var ua_line: [256]u8 = undefined;
            _ = c.curl_easy_setopt(h, c.CURLOPT_HEADERFUNCTION, inspHeaderCb);
            _ = c.curl_easy_setopt(h, c.CURLOPT_HEADERDATA, &insp_h);
            break :blk insp.net.begin(.media, "GET", cur_url, std.fmt.bufPrint(&ua_line, "User-Agent: {s}\n", .{std.mem.span(ua)}) catch "", null, "imagens");
        } else 0;
        const rc = c.curl_easy_perform(h);
        if (insp_id != 0) {
            var e: insp.NetLog.End = .{ .resp_headers = insp_h.items, .attempt = hops };
            @import("../inspect/curl_insp.zig").endInfo(h, &e);
            var got: c.curl_off_t = 0;
            if (c.curl_easy_getinfo(h, c.CURLINFO_SIZE_DOWNLOAD_T, &got) == c.CURLE_OK) e.resp_len = @intCast(@max(got, 0));
            if (rc != c.CURLE_OK) {
                e.failed = true;
                e.note = if (t.stopped or stop.load(.acquire)) "cancelado" else std.mem.span(c.curl_easy_strerror(rc));
            }
            insp.net.end(insp_id, e);
        }
        if (rc != c.CURLE_OK) {
            if (!t.stopped and !stop.load(.acquire)) logFail(url, "erro do curl: {s}", .{std.mem.span(c.curl_easy_strerror(rc))});
            return false;
        }
        var status: c_long = 0;
        _ = c.curl_easy_getinfo(h, c.CURLINFO_RESPONSE_CODE, &status);
        info.status = status;
        var ct: [*c]u8 = null;
        _ = c.curl_easy_getinfo(h, c.CURLINFO_CONTENT_TYPE, &ct);
        const ct_s: []const u8 = if (ct != null) std.mem.span(ct) else "";
        info.ctype_len = @intCast(@min(ct_s.len, info.ctype.len));
        @memcpy(info.ctype[0..info.ctype_len], ct_s[0..info.ctype_len]);
        if (status >= 300 and status < 400) {
            var loc: [*c]u8 = null;
            _ = c.curl_easy_getinfo(h, c.CURLINFO_REDIRECT_URL, &loc);
            if (loc == null or hops >= 3) {
                logFail(url, "redirecionamento sem destino ou demais", .{});
                return false;
            }
            const next = std.mem.span(loc);
            if (!allowedHost(next)) {
                const after = if (std.mem.indexOf(u8, next, "://")) |i| next[i + 3 ..] else next;
                logFail(url, "redirecionou para um domínio não permitido ({s})", .{after[0 .. std.mem.indexOfAny(u8, after, "/?#@") orelse after.len]});
                return false;
            }
            cur_url = std.fmt.bufPrintSentinel(&cur, "{s}", .{next}, 0) catch return false;
            continue;
        }
        if (status != t.ok_status) {
            logFail(url, "HTTP {d}", .{status});
            return false;
        }
        return true;
    }
}

fn inspHeaderCb(ptr: [*c]u8, size: usize, n: usize, user: ?*anyopaque) callconv(.c) usize {
    const out: *std.ArrayList(u8) = @ptrCast(@alignCast(user.?));
    @import("../inspect/curl_insp.zig").responseHeader(out, ptr[0 .. size * n]);
    return size * n;
}

/// Tamanho final de uma imagem sw×sh cabendo em max_w×max_h (nunca aumenta).
fn fit(sw: usize, sh: usize, max_w: u16, max_h: u16) [2]usize {
    const scale = @min(1.0, @min(@as(f32, @floatFromInt(max_w)) / @as(f32, @floatFromInt(sw)), @as(f32, @floatFromInt(max_h)) / @as(f32, @floatFromInt(sh))));
    return .{
        @max(1, @as(usize, @intFromFloat(@round(@as(f32, @floatFromInt(sw)) * scale)))),
        @max(1, @as(usize, @intFromFloat(@round(@as(f32, @floatFromInt(sh)) * scale)))),
    };
}

/// Decodifica e reduz para caber em max_w×max_h. Os pixels voltam no
/// c_allocator (RGBA, 4 bytes por pixel). GIF, WebP e PNG animados viram
/// vários quadros. O formato vem dos primeiros bytes, não da URL.
fn decode(data: []const u8, max_w: u16, max_h: u16, stop: *std.atomic.Value(bool), o: Opts) Pixels {
    if (data.len > std.math.maxInt(c_int)) return .{};
    if (isWebp(data)) return decodeWebp(data, max_w, max_h, stop, o);
    // GIF que só existe em MP4 (Tenor antigo): pelo FFmpeg, se tiver.
    if (ffmpeg.looksLikeVideo(data)) return if (o.allow_video) decodeVideo(data, max_w, max_h, stop, o) else .{};
    if (data.len > 6 and std.mem.startsWith(u8, data, "GIF8")) {
        // a tiny gif can allocate alot of memory
        // check the size first and skip if too big
        if (!media_url.gifSizeAllowed(data)) return .{};
        const anim_px = decodeGif(data, max_w, max_h, stop, o);
        // (Com `tap`, os quadros já foram: o primeiro não volta como imagem parada.)
        if (anim_px.frames.len > 0 or o.tap != null) return anim_px;
    }
    if (apng.isAnimated(data)) {
        const anim_px = decodeApng(data, max_w, max_h, stop, o);
        if (anim_px.frames.len > 0 or o.tap != null) return anim_px;
    }
    var w: c_int = 0;
    var h: c_int = 0;
    var comp: c_int = 0;
    // O tamanho pelo cabeçalho antes: o stb decodifica tudo em tamanho cheio antes de
    // reduzir, e uma foto enorme custaria centenas de MB (fica no lugar dela a falha).
    if (c.stbi_info_from_memory(data.ptr, @intCast(data.len), &w, &h, &comp) == 0) return .{};
    if (ic.pixelsDemais(w, h)) return .{};
    const px = c.stbi_load_from_memory(data.ptr, @intCast(data.len), &w, &h, &comp, 4) orelse return .{};
    defer c.stbi_image_free(px);
    return still(px, w, h, max_w, max_h);
}

/// Uma imagem só (RGBA w×h), copiada e reduzida.
fn still(px: [*]const u8, w: c_int, h: c_int, max_w: u16, max_h: u16) Pixels {
    if (w <= 0 or h <= 0 or w > 16384 or h > 16384) return .{};
    const sw: usize = @intCast(w);
    const sh: usize = @intCast(h);
    const dims = fit(sw, sh, max_w, max_h);
    const out = alloc.alloc(u8, dims[0] * dims[1] * 4) catch return .{};
    const src = px[0 .. sw * sh * 4];
    if (dims[0] == sw and dims[1] == sh) {
        @memcpy(out, src);
    } else if (sw * sh > 4 * 1024 * 1024) {
        // Foto enorme: o filtro melhor custaria caro e a redução já esconde a diferença.
        resize(src, sw, sh, out, dims[0], dims[1]);
    } else {
        @import("../core/resample.zig").bicubic(alloc, src, sw, sh, out, dims[0], dims[1]) catch resize(src, sw, sh, out, dims[0], dims[1]);
    }
    return Pixels.single(out, dims[0], dims[1]);
}

/// Maior arquivo de papel de parede (um PNG de 8K passa de 32 MB).
const max_wallpaper_bytes: usize = 96 * 1024 * 1024;

/// Uma imagem parada do disco, já reduzida (RGBA no c_allocator), e o tamanho da original.
pub const Still = struct { px: []u8, w: u32, h: u32, src_w: u32, src_h: u32 };

/// O papel de parede (ui/wallpaper.zig, numa thread): lê o arquivo, decodifica e
/// reduz para o tamanho que cobre `cover_w`×`cover_h` pixels sem aumentar nunca. A
/// original em tamanho cheio só existe dentro desta chamada. De um GIF ou WebP
/// animado, fica o primeiro quadro. null = não abriu (arquivo sumiu, formato que não
/// é imagem, maior que 8192 pixels de lado).
pub fn loadStill(path: [:0]const u8, cover_w: u32, cover_h: u32) ?Still {
    var size: usize = 0;
    const data = c.SDL_LoadFile(path.ptr, &size) orelse return null;
    defer c.SDL_free(data);
    if (size == 0 or size > max_wallpaper_bytes) return null;
    const bytes = @as([*]const u8, @ptrCast(data))[0..size];
    var sw: c_int = 0;
    var sh: c_int = 0;
    if (isWebp(bytes)) {
        if (c.WebPGetInfo(bytes.ptr, bytes.len, &sw, &sh) == 0) return null;
    } else {
        var comp: c_int = 0;
        if (c.stbi_info_from_memory(bytes.ptr, @intCast(bytes.len), &sw, &sh, &comp) == 0) return null;
    }
    // O mesmo limite do stb (STBI_MAX_DIMENSIONS) também para o WebP: é o que o aviso diz.
    if (sw <= 0 or sh <= 0 or sw > 8192 or sh > 8192) return null;
    const fw: f32 = @floatFromInt(sw);
    const fh: f32 = @floatFromInt(sh);
    const k = @min(1.0, @max(@as(f32, @floatFromInt(@max(cover_w, 1))) / fw, @as(f32, @floatFromInt(@max(cover_h, 1))) / fh));
    const mw: u16 = @intFromFloat(std.math.clamp(@ceil(fw * k), 1, 8192));
    const mh: u16 = @intFromFloat(std.math.clamp(@ceil(fh * k), 1, 8192));
    var stop = std.atomic.Value(bool).init(false);
    var px = decode(bytes, mw, mh, &stop, .{});
    if (px.frames.len == 0) return null;
    const first = px.frames[0].data;
    px.frames[0].data = &.{};
    const out: Still = .{ .px = first, .w = px.w, .h = px.h, .src_w = @intCast(sw), .src_h = @intCast(sh) };
    px.deinit();
    return out;
}

/// Navegadores tratam atraso < 20 ms de GIF como 100 ms; fazemos igual
/// (no WebP também, que quase sempre vem de um GIF).
pub fn gifDelay(ms: i64) u32 {
    return if (ms < 20) 100 else @intCast(@min(ms, 60_000));
}

/// Quadros de uma animação (GIF, WebP, APNG), já reduzidos e com limite de
/// memória.
const FrameSink = struct {
    max_w: u16,
    max_h: u16,
    stop: *std.atomic.Value(bool),
    deadline_ms: u64,
    frames: std.ArrayList(PixFrame) = .empty,
    w: usize = 0,
    h: usize = 0,
    /// Guarda 1 de cada `step` quadros (sobe quando passa do limite).
    step: usize = 1,
    seen: usize = 0,
    /// GIF e WebP podem tocar aos poucos em vez de pular quadros: o formato e o
    /// tamanho do arquivo (para saber se o anel cabe no limite).
    stream_kind: ?quadros.Kind = null,
    compressed_len: usize = 0,
    /// Passou do limite e vai tocar aos poucos: parou de juntar quadros.
    streaming: bool = false,
    src_w: usize = 0,
    src_h: usize = 0,
    /// Toca aos poucos de qualquer jeito (GIF e WebP): fica só o primeiro quadro.
    force_stream: bool = false,
    /// Os quadros vão para cá, um a um, e nada fica aqui.
    tap: ?*const Tap = null,

    fn bytes(g: *const FrameSink) usize {
        return g.frames.items.len * g.w * g.h * 4;
    }

    /// Junta os quadros dois a dois (somando o tempo) para caber no limite.
    fn halve(g: *FrameSink) void {
        var i: usize = 0;
        var o: usize = 0;
        while (i < g.frames.items.len) : (i += 2) {
            var f = g.frames.items[i];
            if (i + 1 < g.frames.items.len) {
                f.delay_ms +|= g.frames.items[i + 1].delay_ms;
                alloc.free(g.frames.items[i + 1].data);
            }
            g.frames.items[o] = f;
            o += 1;
        }
        g.frames.shrinkRetainingCapacity(o);
        g.step *= 2;
    }

    /// Mais um quadro RGBA sw×sh (todos do mesmo tamanho). false = parar.
    fn add(g: *FrameSink, rgba: []const u8, sw: usize, sh: usize, ms: u32) bool {
        // Mesmo pulando quadros, cada um custa decodificar: aqui é o único ponto
        // comum aos quatro formatos para desistir (e para o app poder fechar).
        if (g.seen >= max_gif_seen or g.stop.load(.acquire) or c.SDL_GetTicks() >= g.deadline_ms) return false;
        defer g.seen += 1;
        if (g.tap) |t| return t.frame(t.ctx, rgba[0 .. sw * sh * 4], sw, sh, ms);
        if (g.seen % g.step != 0) {
            if (g.frames.items.len > 0) g.frames.items[g.frames.items.len - 1].delay_ms +|= ms;
            return true;
        }
        const dims = fit(sw, sh, g.max_w, g.max_h);
        g.w = dims[0];
        g.h = dims[1];
        const out = alloc.alloc(u8, dims[0] * dims[1] * 4) catch return false;
        const src = rgba[0 .. sw * sh * 4];
        if (dims[0] == sw and dims[1] == sh) @memcpy(out, src) else resize(src, sw, sh, out, dims[0], dims[1]);
        g.frames.append(alloc, .{ .data = out, .delay_ms = ms }) catch {
            alloc.free(out);
            return false;
        };
        if (g.force_stream and g.stream_kind != null) {
            g.streaming = true;
            g.src_w = sw;
            g.src_h = sh;
            return false;
        }
        const limit = gif_limit_bytes.load(.monotonic);
        if (g.bytes() > limit or g.frames.items.len > max_gif_frames) {
            const sb: ?usize = if (g.stream_kind) |k| quadros.streamBytes(g.compressed_len, k, sw, sh, g.w, g.h) else null;
            switch (quadros.decide(g.bytes(), g.frames.items.len, limit, max_gif_frames, sb)) {
                .full => {},
                .stream => {
                    g.streaming = true;
                    g.src_w = sw;
                    g.src_h = sh;
                    return false;
                },
                .halve => g.halve(),
            }
        }
        return true;
    }

    /// Passou do limite: fica só o primeiro quadro (o parado), e o arquivo vai junto
    /// para tocar aos poucos. Sem memória para a cópia, fica com os quadros que já tem.
    fn seedFrom(g: *FrameSink, data: []const u8) Pixels {
        const copy = alloc.dupe(u8, data) catch return g.finish();
        for (g.frames.items[1..]) |f| alloc.free(f.data);
        g.frames.shrinkRetainingCapacity(1);
        var px = g.finish();
        if (px.frames.len == 0) {
            alloc.free(copy);
            return px;
        }
        px.seed = .{ .data = copy, .kind = g.stream_kind.?, .src_w = @intCast(g.src_w), .src_h = @intCast(g.src_h) };
        return px;
    }

    fn finish(g: *FrameSink) Pixels {
        if (g.frames.items.len == 0) return .{};
        const frames = g.frames.toOwnedSlice(alloc) catch {
            for (g.frames.items) |f| alloc.free(f.data);
            g.frames.deinit(alloc);
            return .{};
        };
        return .{ .frames = frames, .w = @intCast(g.w), .h = @intCast(g.h) };
    }

    fn gifCb(ud: ?*anyopaque, rgba: [*c]const u8, w: c_int, h: c_int, delay: c_int) callconv(.c) c_int {
        const g: *FrameSink = @ptrCast(@alignCast(ud.?));
        if (w <= 0 or h <= 0 or w > 4096 or h > 4096) return 0;
        const sw: usize = @intCast(w);
        const sh: usize = @intCast(h);
        return @intFromBool(g.add(rgba[0 .. sw * sh * 4], sw, sh, gifDelay(delay)));
    }
};

fn newSink(max_w: u16, max_h: u16, stop: *std.atomic.Value(bool), o: Opts) FrameSink {
    const sem_prazo = if (o.tap) |t| t.sem_prazo else false;
    return .{ .max_w = max_w, .max_h = max_h, .stop = stop, .deadline_ms = if (sem_prazo) std.math.maxInt(u64) else c.SDL_GetTicks() + max_decode_ms, .force_stream = o.stream, .tap = o.tap };
}

fn decodeGif(data: []const u8, max_w: u16, max_h: u16, stop: *std.atomic.Value(bool), o: Opts) Pixels {
    var sink = newSink(max_w, max_h, stop, o);
    sink.stream_kind = .gif;
    sink.compressed_len = data.len;
    _ = c.larper_gif_frames(data.ptr, @intCast(data.len), FrameSink.gifCb, &sink);
    return if (sink.streaming) sink.seedFrom(data) else sink.finish();
}

/// Um WebP parado decodificado direto no tamanho final: o libwebp reduz enquanto
/// decodifica (`use_scaling`), sem a imagem inteira na memória (uma de 8000×6000 cabia em
/// 15 MB em vez de 191 MB no pico).
fn webpStill(data: []const u8, w: c_int, h: c_int, max_w: u16, max_h: u16) Pixels {
    const dims = fit(@intCast(w), @intCast(h), max_w, max_h);
    var cfg: c.WebPDecoderConfig = undefined;
    if (c.WebPInitDecoderConfigInternal(&cfg, c.WEBP_DECODER_ABI_VERSION) == 0) return .{};
    const out = alloc.alloc(u8, dims[0] * dims[1] * 4) catch return .{};
    if (dims[0] != @as(usize, @intCast(w)) or dims[1] != @as(usize, @intCast(h))) {
        cfg.options.use_scaling = 1;
        cfg.options.scaled_width = @intCast(dims[0]);
        cfg.options.scaled_height = @intCast(dims[1]);
    }
    cfg.output.colorspace = c.MODE_RGBA;
    cfg.output.is_external_memory = 1;
    cfg.output.u.RGBA.rgba = out.ptr;
    cfg.output.u.RGBA.stride = @intCast(dims[0] * 4);
    cfg.output.u.RGBA.size = out.len;
    const st = c.WebPDecode(data.ptr, data.len, &cfg);
    // Com a memória nossa, isto só solta o que o libwebp guardou por dentro.
    c.WebPFreeDecBuffer(&cfg.output);
    if (st != c.VP8_STATUS_OK) {
        alloc.free(out);
        return .{};
    }
    return Pixels.single(out, dims[0], dims[1]);
}

/// "RIFF", tamanho, "WEBP".
fn isWebp(data: []const u8) bool {
    return data.len >= 12 and std.mem.eql(u8, data[0..4], "RIFF") and std.mem.eql(u8, data[8..12], "WEBP");
}

/// WebP parado vai direto; o animado passa pelo WebPAnimDecoder, que já
/// compõe cada quadro na tela cheia (os tempos dele são acumulados).
fn decodeWebp(data: []const u8, max_w: u16, max_h: u16, stop: *std.atomic.Value(bool), o: Opts) Pixels {
    var feat: c.WebPBitstreamFeatures = undefined;
    if (c.WebPGetFeatures(data.ptr, data.len, &feat) != c.VP8_STATUS_OK) return .{};
    // O tamanho vem no cabeçalho: recusa antes de alocar (mesmo limite do stb).
    if (feat.width <= 0 or feat.height <= 0 or feat.width > 8192 or feat.height > 8192) return .{};
    if (feat.has_animation == 0) return webpStill(data, feat.width, feat.height, max_w, max_h);
    var opts: c.WebPAnimDecoderOptions = undefined;
    if (c.WebPAnimDecoderOptionsInit(&opts) == 0) return .{};
    opts.color_mode = c.MODE_RGBA;
    opts.use_threads = 0;
    const wd: c.WebPData = .{ .bytes = data.ptr, .size = data.len };
    const dec = c.WebPAnimDecoderNew(&wd, &opts) orelse return .{};
    defer c.WebPAnimDecoderDelete(dec);
    var info: c.WebPAnimInfo = undefined;
    if (c.WebPAnimDecoderGetInfo(dec, &info) == 0) return .{};
    if (info.canvas_width == 0 or info.canvas_height == 0 or info.canvas_width > 4096 or info.canvas_height > 4096) return .{};
    const cw: usize = info.canvas_width;
    const ch: usize = info.canvas_height;
    var sink = newSink(max_w, max_h, stop, o);
    sink.stream_kind = .webp;
    sink.compressed_len = data.len;
    var last: c_int = 0;
    while (c.WebPAnimDecoderHasMoreFrames(dec) != 0) {
        var buf: [*c]u8 = null;
        var ts: c_int = 0;
        if (c.WebPAnimDecoderGetNext(dec, &buf, &ts) == 0 or buf == null) break;
        defer last = ts;
        // ts is a running total in a C int; wraps on long anim -% keeps the gap valid
        if (!sink.add(buf[0 .. cw * ch * 4], cw, ch, gifDelay(ts -% last))) break;
    }
    return if (sink.streaming) sink.seedFrom(data) else sink.finish();
}

/// Um vídeo curto virando animação (como um GIF): até 30 qps, 60 s e o
/// mesmo limite de memória das outras animações. O tempo de cada quadro é
/// a distância até o próximo.
fn decodeVideo(data: []const u8, max_w: u16, max_h: u16, stop: *std.atomic.Value(bool), o: Opts) Pixels {
    const a = ffmpeg.pega() orelse return .{};
    // Por último, depois de fechar (os `defer` de baixo rodam antes).
    defer ffmpeg.solta();
    var rd: ffmpeg.MemReader = .{ .data = data };
    var m = ffmpeg.Media.open(a, rd.io(), false, 1) catch return .{};
    defer m.close();
    var sink = newSink(max_w, max_h, stop, o);
    var prev: []u8 = &.{};
    defer if (prev.len > 0) alloc.free(prev);
    var dims: [2]usize = .{ 0, 0 };
    var prev_t: i64 = 0;
    var have = false;
    var done = false;
    var eof = false;
    while (!done) {
        if (!eof) switch (m.read()) {
            .video => {
                _ = m.sendVideo(m.pkt.?);
                m.unref(m.pkt.?);
            },
            .eof => {
                _ = m.sendVideo(null);
                eof = true;
            },
            else => continue,
        };
        while (m.receiveVideo() == 0) {
            const t = m.framePtsMs(m.vtb) orelse prev_t + 33;
            if (have and t < prev_t + 30) continue;
            if (t > 60_000) {
                done = true;
                break;
            }
            const src = m.frameSize();
            if (src[0] == 0 or src[1] == 0 or src[0] > 4096 or src[1] > 4096) continue;
            if (!have) {
                dims = fit(src[0], src[1], max_w, max_h);
                prev = alloc.alloc(u8, ffmpeg.rgbaSize(@intCast(dims[0]), @intCast(dims[1]))) catch return sink.finish();
            } else if (!sink.add(prev, dims[0], dims[1], @intCast(@max(t - prev_t, 1)))) {
                done = true;
                break;
            }
            if (!m.toRgba(prev, @intCast(dims[0]), @intCast(dims[1]))) {
                done = true;
                break;
            }
            prev_t = t;
            have = true;
        }
        if (eof) done = true;
    }
    if (have) {
        // O último quadro dura até o fim do vídeo, mas um vídeo cortado em 60 s
        // (ou com a duração errada no arquivo) não pode congelar nele.
        const end = if (m.duration_ms > prev_t) m.duration_ms else prev_t + 33;
        _ = sink.add(prev, dims[0], dims[1], @intCast(std.math.clamp(end - prev_t, 20, 5000)));
    }
    return sink.finish();
}

/// Cada quadro do APNG chega como um PNG avulso, que o stb_image decodifica.
const ApngCtx = struct {
    sink: *FrameSink,

    pub fn decode(_: *ApngCtx, png: []const u8, w: u32, h: u32, out: []u8) bool {
        var iw: c_int = 0;
        var ih: c_int = 0;
        var comp: c_int = 0;
        const px = c.stbi_load_from_memory(png.ptr, @intCast(png.len), &iw, &ih, &comp, 4) orelse return false;
        defer c.stbi_image_free(px);
        if (iw != w or ih != h) return false;
        @memcpy(out, px[0..out.len]);
        return true;
    }

    pub fn emit(x: *ApngCtx, rgba: []const u8, w: u32, h: u32, delay_ms: u32) bool {
        // O tempo do APNG é fracionário (1/60 s existe de verdade): só
        // ≤ 10 ms vira 100 ms, como nos navegadores.
        return x.sink.add(rgba, w, h, if (delay_ms <= 10) 100 else @min(delay_ms, 60_000));
    }
};

fn decodeApng(data: []const u8, max_w: u16, max_h: u16, stop: *std.atomic.Value(bool), o: Opts) Pixels {
    var sink = newSink(max_w, max_h, stop, o);
    var ctx: ApngCtx = .{ .sink = &sink };
    _ = apng.play(alloc, data, 4096, &ctx) catch {};
    return sink.finish();
}

/// Redução por média de área (sem serrilhado), com alpha pré-multiplicado
/// para as bordas transparentes não ficarem escuras (core/imagem_cache.zig).
pub const resize = ic.reduz;

// --- Imagens da demonstração (geradas, para não pesar no executável) -----------

fn demo(jb: Job, stop: *std.atomic.Value(bool)) Pixels {
    // "?ex=…": a assinatura de mentira dos links que vencem (core/media_refresh.zig).
    const spec = std.mem.sliceTo(jb.url[5..], '?');
    // O link vencido da demonstração falha como o do CDN.
    if (std.mem.startsWith(u8, spec, "expired:")) return .{};
    if (std.mem.startsWith(u8, spec, "av:")) return demoAvatar(std.fmt.parseInt(u64, spec[3..], 10) catch 0, jb, false);
    if (std.mem.startsWith(u8, spec, "icon:")) return demoAvatar(std.fmt.parseInt(u64, spec[5..], 10) catch 0, jb, true);
    if (std.mem.eql(u8, spec, "gif")) return demoGif(jb, stop);
    // GIF longo de verdade (passa pelo decodificador e toca aos poucos).
    if (std.mem.eql(u8, spec, "longgif")) {
        const data = quadros.demoGif(alloc, 400, 240, demo_long_frames, 3) catch return .{};
        defer alloc.free(data);
        c.SDL_WaitSemaphore(decode_slots);
        defer c.SDL_SignalSemaphore(decode_slots);
        return decode(data, jb.max_w, jb.max_h, stop, .{ .stream = jb.stream });
    }
    // "emoji:<id>:<0|1>" e "sticker:<id>:<0|1>": a carinha da demonstração.
    if (std.mem.startsWith(u8, spec, "emoji:") or std.mem.startsWith(u8, spec, "sticker:")) return demoEmoji(spec);
    // Os enfeites do perfil (ui/demo_enfeites.zig): plaquinha, decoração, emblema da tag
    // e o efeito do perfil, animado ("fx:") ou parado ("fxs:").
    {
        const de = @import("demo_enfeites.zig");
        const num = struct {
            fn f(t: []const u8) u64 {
                return std.fmt.parseInt(u64, t, 10) catch 1;
            }
        }.f;
        if (std.mem.startsWith(u8, spec, "np:")) return de.plaquinha(num(spec[3..]), jb.max_w, jb.max_h);
        if (std.mem.startsWith(u8, spec, "deco:")) return de.decoracao(num(spec[5..]), jb.max_w, jb.max_h);
        if (std.mem.startsWith(u8, spec, "tag:")) return de.emblema(num(spec[4..]), jb.max_w, jb.max_h);
        if (std.mem.startsWith(u8, spec, "fxs:")) return de.efeito(num(spec[4..]), jb.max_w, jb.max_h, stop, true);
        if (std.mem.startsWith(u8, spec, "fx:")) return de.efeito(num(spec[3..]), jb.max_w, jb.max_h, stop, false);
    }
    // "GIF em MP4" da demonstração: o vídeo embutido, pelo FFmpeg.
    if (std.mem.eql(u8, spec, "mp4")) {
        c.SDL_WaitSemaphore(decode_slots);
        defer c.SDL_SignalSemaphore(decode_slots);
        return decodeVideo(@import("video.zig").demo_mp4, jb.max_w, jb.max_h, stop, .{});
    }
    // O bilhete com texto (ler um pedaço da imagem, no visualizador).
    if (std.mem.eql(u8, spec, "texto")) return demoTexto(jb);
    const which = std.fmt.parseInt(u8, spec, 10) catch 1;
    const full: [2]f32 = switch (which) {
        2 => .{ 720, 720 },
        3 => .{ 960, 540 },
        else => .{ 900, 560 },
    };
    const scale = @min(1.0, @min(@as(f32, @floatFromInt(jb.max_w)) / full[0], @as(f32, @floatFromInt(jb.max_h)) / full[1]));
    const w: usize = @intFromFloat(@round(full[0] * scale));
    const h: usize = @intFromFloat(@round(full[1] * scale));
    const out = alloc.alloc(u8, w * h * 4) catch return .{};
    for (0..h) |y| for (0..w) |x| {
        const u = @as(f32, @floatFromInt(x)) / @as(f32, @floatFromInt(w));
        const v = @as(f32, @floatFromInt(y)) / @as(f32, @floatFromInt(h));
        const col = switch (which) {
            2 => synthwave(u, v),
            3 => aurora(u, v, @floatFromInt(x), @floatFromInt(y)),
            else => sunset(u, v),
        };
        const o = out[(y * w + x) * 4 ..][0..4];
        for (0..3) |i| o[i] = @intFromFloat(std.math.clamp(col[i], 0, 1) * 255);
        o[3] = 255;
    };
    return Pixels.single(out, w, h);
}

fn demoTexto(jb: Job) Pixels {
    const dt = @import("demo_texto.zig");
    const scale = @min(1.0, @min(@as(f32, @floatFromInt(jb.max_w)) / dt.largura, @as(f32, @floatFromInt(jb.max_h)) / dt.altura));
    const w: usize = @max(1, @as(usize, @intFromFloat(@round(dt.largura * scale))));
    const h: usize = @max(1, @as(usize, @intFromFloat(@round(dt.altura * scale))));
    const out = alloc.alloc(u8, w * h * 4) catch return .{};
    for (0..h) |y| for (0..w) |x| {
        put(out[(y * w + x) * 4 ..][0..4], dt.cor((@as(f32, @floatFromInt(x)) + 0.5) / scale, (@as(f32, @floatFromInt(y)) + 0.5) / scale));
    };
    return Pixels.single(out, w, h);
}

fn hsv(h: f32, sat: f32, v: f32) [3]f32 {
    const k = [3]f32{ 5, 3, 1 };
    var out: [3]f32 = undefined;
    for (0..3) |i| {
        const t = @mod(k[i] + h * 6, 6);
        out[i] = v - v * sat * std.math.clamp(@min(t, 4 - t), 0, 1);
    }
    return out;
}

fn put(o: []u8, col: [3]f32) void {
    for (0..3) |i| o[i] = @intFromFloat(std.math.clamp(col[i], 0, 1) * 255);
    o[3] = 255;
}

/// Avatar (ou ícone de servidor) da demonstração: degradê com uma forma,
/// diferente para cada semente.
fn demoAvatar(seed: u64, jb: Job, icon: bool) Pixels {
    const size: usize = @min(@min(jb.max_w, jb.max_h), 128);
    const out = alloc.alloc(u8, size * size * 4) catch return .{};
    var prng = std.Random.DefaultPrng.init(seed *% 0x9E3779B97F4A7C15 +% @intFromBool(icon));
    const r = prng.random();
    const h0 = r.float(f32);
    const h1 = h0 + 0.12 + r.float(f32) * 0.25;
    // Ícone de servidor nunca é o rostinho.
    const kind = if (icon) 1 + r.uintLessThan(u8, 2) else r.uintLessThan(u8, 3);
    const fs: f32 = @floatFromInt(size);
    for (0..size) |y| for (0..size) |x| {
        const u = @as(f32, @floatFromInt(x)) / fs;
        const v = @as(f32, @floatFromInt(y)) / fs;
        var col = mix3(hsv(h0, 0.55, 0.95), hsv(h1, 0.75, 0.55), (u + v) / 2);
        const dx = u - 0.5;
        const dy = v - 0.5;
        switch (kind) {
            // Rosto simples: cabeça e ombros.
            0 => {
                const head = (dx * dx + (dy + 0.08) * (dy + 0.08)) < 0.035;
                const body = ((dx * dx) / 0.09 + ((v - 0.95) * (v - 0.95)) / 0.06) < 1;
                if (head or body) col = mix3(col, .{ 1, 1, 1 }, 0.82);
            },
            // Anéis.
            1 => {
                const d = @sqrt(dx * dx + dy * dy);
                if (@mod(d * 9, 1) < 0.35) col = mix3(col, hsv(h1 + 0.4, 0.4, 1), 0.5);
            },
            // Losango.
            else => if (@abs(dx) + @abs(dy) < 0.3) {
                col = mix3(col, .{ 1, 1, 1 }, 0.75);
            },
        }
        put(out[(y * size + x) * 4 ..][0..4], col);
    };
    return Pixels.single(out, size, size);
}

/// Emoji ou figurinha da demonstração: uma carinha de fundo transparente, de
/// cor diferente para cada ID. A animada balança (8 quadros).
fn demoEmoji(spec: []const u8) Pixels {
    var it = std.mem.splitScalar(u8, spec, ':');
    const kind = it.next() orelse "";
    const seed = std.fmt.parseInt(u64, it.next() orelse "0", 10) catch 0;
    const animated = std.mem.eql(u8, it.next() orelse "0", "1");
    const size: usize = if (std.mem.eql(u8, kind, "sticker")) 160 else 64;
    const n: usize = if (animated) 8 else 1;
    var prng = std.Random.DefaultPrng.init(seed *% 0x9E3779B97F4A7C15);
    const hue = prng.random().float(f32);
    const smile = prng.random().boolean();
    const frames = alloc.alloc(PixFrame, n) catch return .{};
    for (0..n) |f| {
        const out = alloc.alloc(u8, size * size * 4) catch {
            for (frames[0..f]) |fr| alloc.free(fr.data);
            alloc.free(frames);
            return .{};
        };
        const wobble = @sin(@as(f32, @floatFromInt(f)) / @as(f32, @floatFromInt(n)) * std.math.tau) * (if (animated) @as(f32, 0.09) else 0);
        const fs: f32 = @floatFromInt(size);
        for (0..size) |y| for (0..size) |x| {
            const dx = (@as(f32, @floatFromInt(x)) + 0.5) / fs - 0.5 - wobble;
            const dy = (@as(f32, @floatFromInt(y)) + 0.5) / fs - 0.5;
            const o = out[(y * size + x) * 4 ..][0..4];
            const r = @sqrt(dx * dx + dy * dy);
            if (r > 0.44) {
                @memset(o, 0);
                continue;
            }
            var col = mix3(hsv(hue, 0.65, 1), hsv(hue + 0.08, 0.8, 0.8), dy + 0.5);
            const eye = @min((dx - 0.15) * (dx - 0.15), (dx + 0.15) * (dx + 0.15)) + (dy + 0.1) * (dy + 0.1) < 0.005;
            const curve = if (smile) dy - 0.08 - (0.09 - dx * dx * 1.1) else dy - 0.2 + (0.05 - dx * dx * 0.9);
            const mouth = @abs(curve) < 0.028 and @abs(dx) < 0.22;
            if (eye or mouth) col = .{ 0.1, 0.08, 0.12 };
            put(o, col);
        };
        frames[f] = .{ .data = out, .delay_ms = 90 };
    }
    return .{ .frames = frames, .w = @intCast(size), .h = @intCast(size) };
}

/// GIF da demonstração: uma bolinha dando a volta, 24 quadros.
fn demoGif(jb: Job, stop: *std.atomic.Value(bool)) Pixels {
    const n = 24;
    const dims = fit(480, 270, jb.max_w, jb.max_h);
    const w = dims[0];
    const h = dims[1];
    const frames = alloc.alloc(PixFrame, n) catch return .{};
    for (0..n) |f| {
        // Fechar o app não espera os quadros que faltam.
        const out = (if (stop.load(.acquire)) null else alloc.alloc(u8, w * h * 4) catch null) orelse {
            for (frames[0..f]) |fr| alloc.free(fr.data);
            alloc.free(frames);
            return .{};
        };
        const t = @as(f32, @floatFromInt(f)) / n * std.math.tau;
        for (0..h) |y| for (0..w) |x| {
            const u = @as(f32, @floatFromInt(x)) / @as(f32, @floatFromInt(w));
            const v = @as(f32, @floatFromInt(y)) / @as(f32, @floatFromInt(h));
            var col = mix3(.{ 0.12, 0.05, 0.25 }, .{ 0.02, 0.15, 0.3 }, v);
            for (0..5) |i| {
                const ph = t - @as(f32, @floatFromInt(i)) * 0.35;
                const bx = 0.5 + 0.28 * @cos(ph);
                const by = 0.5 + 0.36 * @sin(ph);
                const dx = (u - bx) * 1.78;
                const dy = v - by;
                const glow = @exp(-(dx * dx + dy * dy) * 260) * (1 - @as(f32, @floatFromInt(i)) * 0.18);
                col = mix3(col, hsv(0.78 + 0.05 * @as(f32, @floatFromInt(i)), 0.6, 1), std.math.clamp(glow, 0, 1));
            }
            put(out[(y * w + x) * 4 ..][0..4], col);
        };
        frames[f] = .{ .data = out, .delay_ms = 50 };
    }
    return .{ .frames = frames, .w = @intCast(w), .h = @intCast(h) };
}

fn mix3(a: [3]f32, b: [3]f32, k: f32) [3]f32 {
    return .{ a[0] + (b[0] - a[0]) * k, a[1] + (b[1] - a[1]) * k, a[2] + (b[2] - a[2]) * k };
}

fn hash2(x: f32, y: f32) f32 {
    const s = @sin(x * 12.9898 + y * 78.233) * 43758.5453;
    return s - @floor(s);
}

/// Pôr do sol com montanhas em camadas.
fn sunset(u: f32, v: f32) [3]f32 {
    var col = if (v < 0.6) mix3(.{ 0.28, 0.12, 0.45 }, .{ 1.0, 0.45, 0.35 }, v / 0.6) else mix3(.{ 1.0, 0.45, 0.35 }, .{ 1.0, 0.75, 0.45 }, (v - 0.6) / 0.4);
    const dx = (u - 0.5) * 1.6;
    const dy = v - 0.62;
    const r = @sqrt(dx * dx + dy * dy);
    if (r < 0.13) col = mix3(col, .{ 1.0, 0.93, 0.7 }, 1) else col = mix3(col, .{ 1.0, 0.85, 0.6 }, @max(0, 0.35 - r) * 1.2);
    const layers = [_]struct { base: f32, amp: f32, freq: f32, col: [3]f32 }{
        .{ .base = 0.66, .amp = 0.08, .freq = 7, .col = .{ 0.55, 0.22, 0.45 } },
        .{ .base = 0.74, .amp = 0.07, .freq = 11, .col = .{ 0.36, 0.13, 0.36 } },
        .{ .base = 0.84, .amp = 0.05, .freq = 17, .col = .{ 0.18, 0.06, 0.22 } },
    };
    for (layers) |l| {
        const ridge = l.base - l.amp * (@abs(@sin(u * l.freq)) * 0.7 + @abs(@sin(u * l.freq * 2.3 + 1)) * 0.3);
        if (v > ridge) col = l.col;
    }
    return col;
}

/// Grade synthwave com sol listrado.
fn synthwave(u: f32, v: f32) [3]f32 {
    var col = mix3(.{ 0.08, 0.02, 0.18 }, .{ 0.55, 0.1, 0.55 }, v / 0.55);
    const dx = u - 0.5;
    const dy = v - 0.42;
    if (@sqrt(dx * dx + dy * dy) < 0.24 and v < 0.55) {
        const stripe = @mod(v * 40, 2) < (v - 0.25) * 6;
        if (!stripe) col = mix3(.{ 1.0, 0.85, 0.3 }, .{ 1.0, 0.25, 0.6 }, (v - 0.18) / 0.37);
    }
    if (v >= 0.55) {
        const depth = (v - 0.55) / 0.45;
        col = mix3(.{ 0.1, 0.0, 0.18 }, .{ 0.03, 0.0, 0.08 }, depth);
        const z = 1 / (depth + 0.02);
        const gx = @abs(@mod((u - 0.5) * z * 3, 1) - 0.5);
        const gz = @abs(@mod(z * 0.6, 1) - 0.5);
        const line = @max(@as(f32, @floatCast(@max(0, 0.06 - gx * depth * 0.5))) * 16, @max(0, 0.04 - gz) * 25 * depth);
        col = mix3(col, .{ 1.0, 0.25, 0.85 }, std.math.clamp(line, 0, 1));
    }
    return col;
}

/// Aurora sobre céu estrelado.
fn aurora(u: f32, v: f32, x: f32, y: f32) [3]f32 {
    var col = mix3(.{ 0.01, 0.03, 0.08 }, .{ 0.03, 0.1, 0.18 }, v);
    if (hash2(x, y) > 0.9975) col = .{ 0.9, 0.95, 1 };
    for (0..3) |i| {
        const fi: f32 = @floatFromInt(i);
        const center = 0.35 + 0.12 * fi + 0.08 * @sin(u * (5 + fi * 2) + fi);
        const d = @abs(v - center);
        const band = @exp(-d * d * 160) * (0.6 + 0.4 * @sin(u * 30 + fi * 3));
        const tint: [3]f32 = if (i == 1) .{ 0.55, 0.3, 1.0 } else .{ 0.2, 1.0, 0.6 };
        col = mix3(col, tint, std.math.clamp(band * 0.8, 0, 1));
    }
    if (v > 0.86 - 0.03 * @sin(u * 9)) col = .{ 0.01, 0.02, 0.04 };
    return col;
}
