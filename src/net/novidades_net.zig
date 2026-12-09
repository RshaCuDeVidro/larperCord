//! Os clipes do cartão "O que há de novo" (ui/novidades.zig): baixados do site do projeto
//! (core/novidades.zig diz o endereço e o caminho) pelo mesmo caminho HTTPS da
//! atualização (net/updater.zig `fetch`, com o proxy das configurações), e guardados em
//! <cache>/larpercord/novidades/<versão>/. Só baixa com o cartão aberto, a página que
//! está na tela e a seguinte; nada em segundo plano depois que ele fecha. Uma thread
//! só, um arquivo por vez. Nenhum dado da conta vai junto.
const std = @import("std");
const c = @import("c");
const sys = @import("../platform/sys.zig");
const fsutil = @import("../platform/fsutil.zig");
const updater = @import("updater.zig");
const nov = @import("../core/novidades.zig");

/// QA e prints: nada de rede (o que já está no cache aparece; o resto fica no lugar do
/// clipe, como sem conexão).
pub var offline = false;
/// Pasta de cache trocada (os prints da documentação usam uma pasta só deles).
pub var cache_override: ?[]const u8 = null;

/// Um clipe tem no máximo isto (os do 0.8.1 ficam entre 200 e 400 KB).
const max_bytes = 6 * 1024 * 1024;

pub const Estado = enum(u8) { nada, na_fila, baixando, pronto, falhou };

const Item = struct {
    url: [384]u8 = undefined,
    url_len: usize = 0,
    path: [512]u8 = undefined,
    path_len: usize = 0,
    estado: Estado = .nada,

    fn pathZ(it: *const Item) [:0]const u8 {
        return it.path[0..it.path_len :0];
    }
};

const max_itens = 64;
var itens: [max_itens]Item = @splat(.{});
var n_itens: usize = 0;
var mutex: ?*c.SDL_Mutex = null;
var rodando = std.atomic.Value(bool).init(false);
/// O cartão fechou: a thread para depois do arquivo que está baixando.
var parar = std.atomic.Value(bool).init(false);
var wake_fn: ?*const fn () void = null;

pub fn setup(wake: *const fn () void) void {
    wake_fn = wake;
    if (mutex == null) mutex = c.SDL_CreateMutex();
}

fn lock() void {
    if (mutex) |m| c.SDL_LockMutex(m);
}
fn unlock() void {
    if (mutex) |m| c.SDL_UnlockMutex(m);
}

/// A pasta de cache de todos ("" sem nenhuma).
pub fn cacheBase(buf: []u8) []const u8 {
    if (cache_override) |o| return o;
    return sys.cacheHome(buf) orelse "";
}

/// O caminho do clipe no disco (para tocar: "file://" + ele).
pub fn caminho(buf: []u8, versao: []const u8, clipe: []const u8, idioma: []const u8) ?[:0]const u8 {
    var hb: [400]u8 = undefined;
    return nov.caminho(buf, cacheBase(&hb), versao, clipe, idioma);
}

/// O clipe está no disco? Senão (e com o cartão aberto), pede: volta `.na_fila` ou
/// `.baixando` até chegar, e `.falhou` sem conexão (não tenta de novo nesta sessão).
pub fn pedir(site: []const u8, versao: []const u8, clipe: []const u8, idioma: []const u8) Estado {
    if (comptime sys.web) return .falhou;
    if (mutex == null) return .falhou;
    var pb: [512]u8 = undefined;
    const path = caminho(&pb, versao, clipe, idioma) orelse return .falhou;
    lock();
    defer unlock();
    for (itens[0..n_itens]) |*it| if (std.mem.eql(u8, it.path[0..it.path_len], path)) {
        // Saiu do disco ("Apagar cache"): pede de novo.
        if (it.estado == .pronto and !sys.exists(path.ptr)) it.estado = .nada;
        if (it.estado == .nada) return enfileirar(it);
        return it.estado;
    };
    if (n_itens == max_itens) return .falhou;
    const it = &itens[n_itens];
    it.* = .{};
    @memcpy(it.path[0..path.len], path);
    it.path[path.len] = 0;
    it.path_len = path.len;
    var ub: [384]u8 = undefined;
    const u = nov.url(&ub, site, versao, clipe, idioma) orelse return .falhou;
    @memcpy(it.url[0..u.len], u);
    it.url[u.len] = 0;
    it.url_len = u.len;
    n_itens += 1;
    if (sys.exists(path.ptr)) {
        it.estado = .pronto;
        return .pronto;
    }
    return enfileirar(it);
}

/// (Com o lock.)
fn enfileirar(it: *Item) Estado {
    if (offline) {
        it.estado = .falhou;
        return .falhou;
    }
    it.estado = .na_fila;
    parar.store(false, .release);
    if (!rodando.swap(true, .acq_rel)) {
        if (c.SDL_CreateThread(trabalho, "novidades", null)) |th| c.SDL_DetachThread(th) else {
            rodando.store(false, .release);
            it.estado = .falhou;
            return .falhou;
        }
    }
    return .na_fila;
}

/// O cartão fechou: nada novo começa a baixar (o que está no meio termina e fica no
/// cache), e o que estava na fila volta a ser pedido se ele abrir de novo.
pub fn fechou() void {
    parar.store(true, .release);
    lock();
    defer unlock();
    for (itens[0..n_itens]) |*it| if (it.estado == .na_fila) {
        it.estado = .nada;
    };
}

/// "Apagar cache": os clipes saem do disco (os caminhos que o arquivo conhece).
pub fn apagar(m: *const nov.Manifesto) void {
    if (comptime sys.web) return;
    for (m.versoes) |v| for (v.paginas) |p| {
        if (p.clipe.len == 0) continue;
        for ([_][]const u8{ "en", "pt" }) |lang| {
            var pb: [512]u8 = undefined;
            const path = caminho(&pb, v.nome, p.clipe, lang) orelse continue;
            _ = c.unlink(path.ptr);
        }
    };
    lock();
    defer unlock();
    for (itens[0..n_itens]) |*it| if (it.estado == .pronto or it.estado == .falhou) {
        it.estado = .nada;
    };
}

fn proximo() ?*Item {
    lock();
    defer unlock();
    if (parar.load(.acquire)) return null;
    for (itens[0..n_itens]) |*it| if (it.estado == .na_fila) {
        it.estado = .baixando;
        return it;
    };
    return null;
}

fn trabalho(_: ?*anyopaque) callconv(.c) c_int {
    while (true) {
        const it = proximo() orelse {
            rodando.store(false, .release);
            // Alguém pediu entre o `proximo` e agora: volta.
            lock();
            var resta = false;
            for (itens[0..n_itens]) |*x| resta = resta or x.estado == .na_fila;
            unlock();
            if (resta and !parar.load(.acquire) and !rodando.swap(true, .acq_rel)) continue;
            return 0;
        };
        // O item não muda de endereço nem de texto enquanto está `.baixando`.
        const ok = baixar(it);
        lock();
        it.estado = if (ok) .pronto else .falhou;
        unlock();
        if (wake_fn) |w| w();
    }
}

fn baixar(it: *Item) bool {
    var body: std.ArrayList(u8) = .empty;
    defer body.deinit(std.heap.c_allocator);
    updater.fetch(it.url[0..it.url_len :0], &body, max_bytes, null) catch return false;
    // Só um WebP vai para o disco (uma página de erro com 200 não).
    const b = body.items;
    if (b.len < 12 or !std.mem.eql(u8, b[0..4], "RIFF") or !std.mem.eql(u8, b[8..12], "WEBP")) return false;
    return fsutil.writePrivate(it.pathZ(), b);
}

/// Para o QA e os testes: esquece tudo o que foi pedido.
pub fn reset() void {
    lock();
    defer unlock();
    n_itens = 0;
}
