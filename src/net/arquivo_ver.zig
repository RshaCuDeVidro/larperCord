//! O trabalho em segundo plano de "Ver" num arquivo da conversa (ui/ver_arquivo.zig): baixa
//! (com teto, pelo mesmo caminho das imagens: domínios permitidos, sem login), interpreta numa
//! thread e entrega pronto. O PDF fica aqui na memória e cada página é pedida à jaula
//! (platform/pdf.zig) quando aparece.
const std = @import("std");
const c = @import("c");
const salvar = @import("../core/salvar.zig");
const images = @import("../ui/images.zig");
const planilha = @import("../core/planilha.zig");
const md_arquivo = @import("../core/md_arquivo.zig");
const pdf = @import("../platform/pdf.zig");
const pdf_texto = @import("../core/pdf_texto.zig");
const ocr = @import("../core/ocr.zig");
const ocr_imagens = @import("ocr_imagens.zig");
const tess = @import("../platform/tesseract.zig");

const alloc = std.heap.c_allocator;

pub const Tipo = @import("../ui/ver_arquivo_tipos.zig").Tipo;
pub const Falha = enum(u8) { nenhuma, rede, grande, estragado, binario, sem_jaula, sem_programa };
pub const Fase = enum(u8) { baixando, pronto, falhou };

/// Texto passa disto: só o começo aparece, com aviso.
pub const max_texto: u64 = 2 * 1024 * 1024;
pub const max_planilha: u64 = 20 * 1024 * 1024;
/// O que um .xlsx pode ocupar, já aberto, antes de o app recusar mais uma aba.
const max_memoria: usize = 256 * 1024 * 1024;
pub const max_pdf: u64 = 50 * 1024 * 1024;

pub const Trabalho = struct {
    tipo: Tipo,
    size: u64,
    url_buf: [2048]u8 = undefined,
    url_len: usize = 0,
    stop: std.atomic.Value(bool) = .init(false),
    fase: std.atomic.Value(Fase) = .init(.baixando),
    falha: Falha = .nenhuma,
    arena: std.heap.ArenaAllocator,
    wake: *const fn () void,
    thread: ?*c.SDL_Thread = null,
    acorda: *c.SDL_Semaphore,

    // Prontos com `fase == .pronto`, e daí em diante só a tela lê.
    dados: []const u8 = "",
    cortado: bool = false,
    linhas: []const []const u8 = &.{},
    blocos: []const []const u8 = &.{},
    abas: []const planilha.Aba = &.{},
    paginas: u32 = 0,

    // Pedidos depois disso: a aba da planilha ou a página do PDF. A thread faz, a tela pega.
    pedido: std.atomic.Value(u32) = .init(0),
    trava: *c.SDL_Mutex,
    feito: ?Feito = null,
    /// O texto da página do PDF, que chega depois da imagem.
    texto: ?TextoFeito = null,
    /// A página (a partir de 1) que a pessoa pediu para ler da imagem (não tinha texto).
    ler_imagem: std.atomic.Value(u32) = .init(0),

    pub const Feito = struct {
        n: u32,
        falha: Falha = .nenhuma,
        pagina: ?pdf.Pagina = null,
        tabela: planilha.Tabela = .{},
    };

    pub const TextoFeito = struct {
        n: u32,
        como: enum { do_pdf, da_imagem, sem_tesseract },
        t: pdf_texto.Texto = .{},
    };

    pub fn url(j: *const Trabalho) []const u8 {
        return j.url_buf[0..j.url_len];
    }

    /// Quer a página (a partir de 1) ou a aba (a partir de 1) `n`.
    pub fn pedir(j: *Trabalho, n: u32) void {
        if (j.pedido.swap(n, .acq_rel) != n) c.SDL_SignalSemaphore(j.acorda);
    }

    /// O que ficou pronto desde a última vez; a página passa a ser de quem pega.
    pub fn pegar(j: *Trabalho) ?Feito {
        c.SDL_LockMutex(j.trava);
        defer c.SDL_UnlockMutex(j.trava);
        const f = j.feito;
        j.feito = null;
        return f;
    }

    /// Quer o texto da página `n` lido da imagem dela (Tesseract).
    pub fn lerImagem(j: *Trabalho, n: u32) void {
        j.ler_imagem.store(n, .release);
        c.SDL_SignalSemaphore(j.acorda);
    }

    /// O texto que chegou desde a última vez; passa a ser de quem pega (c_allocator).
    pub fn pegarTexto(j: *Trabalho) ?TextoFeito {
        c.SDL_LockMutex(j.trava);
        defer c.SDL_UnlockMutex(j.trava);
        defer j.texto = null;
        return j.texto;
    }

    fn entregaTexto(j: *Trabalho, f: TextoFeito) void {
        c.SDL_LockMutex(j.trava);
        if (j.texto) |*v| v.t.deinit(alloc);
        j.texto = f;
        c.SDL_UnlockMutex(j.trava);
        j.wake();
    }

    pub fn destroy(j: *Trabalho) void {
        j.stop.store(true, .release);
        c.SDL_SignalSemaphore(j.acorda);
        if (j.thread) |t| c.SDL_WaitThread(t, null);
        j.libera();
    }

    fn libera(j: *Trabalho) void {
        if (j.feito) |f| if (f.pagina) |p| alloc.free(p.rgba);
        if (j.texto) |*v| v.t.deinit(alloc);
        c.SDL_DestroySemaphore(j.acorda);
        c.SDL_DestroyMutex(j.trava);
        j.arena.deinit();
        alloc.destroy(j);
    }
};

/// `bytes`: o arquivo já na mão (QA e demonstração), em vez de baixar.
pub fn abrir(tipo: Tipo, url: []const u8, size: u64, bytes: ?[]const u8, wake: *const fn () void) ?*Trabalho {
    if (url.len > 2048) return null;
    const j = alloc.create(Trabalho) catch return null;
    const sem = c.SDL_CreateSemaphore(0) orelse {
        alloc.destroy(j);
        return null;
    };
    const mt = c.SDL_CreateMutex() orelse {
        c.SDL_DestroySemaphore(sem);
        alloc.destroy(j);
        return null;
    };
    j.* = .{ .tipo = tipo, .size = size, .wake = wake, .arena = .init(alloc), .acorda = sem, .trava = mt };
    @memcpy(j.url_buf[0..url.len], url);
    j.url_len = url.len;
    if (bytes) |b| j.dados = j.arena.allocator().dupe(u8, b) catch {
        j.libera();
        return null;
    };
    j.thread = c.SDL_CreateThread(run, "ver-arquivo", j) orelse {
        j.libera();
        return null;
    };
    return j;
}

fn run(ud: ?*anyopaque) callconv(.c) c_int {
    const j: *Trabalho = @ptrCast(@alignCast(ud.?));
    _ = c.SDL_SetCurrentThreadPriority(c.SDL_THREAD_PRIORITY_LOW);
    var pasta: ?planilha.Pasta = null;
    j.falha = preparar(j, &pasta) catch .grande;
    j.fase.store(if (j.falha == .nenhuma) .pronto else .falhou, .release);
    j.wake();
    if (j.falha != .nenhuma or (j.tipo != .pdf and j.tipo != .xlsx)) return 0;
    var feito: u32 = 0;
    // A aba já lida fica pronta: ir e voltar entre elas não gasta memória de novo.
    var prontas: [planilha.max_abas]?planilha.Tabela = @splat(null);
    while (true) {
        c.SDL_WaitSemaphore(j.acorda);
        if (j.stop.load(.acquire)) return 0;
        const li = j.ler_imagem.swap(0, .acq_rel);
        if (li != 0 and li == j.pedido.load(.acquire)) j.entregaTexto(lerDaImagem(j, li));
        const n = j.pedido.load(.acquire);
        // Passou várias páginas de uma vez: só a última importa.
        if (n == 0 or n == feito) continue;
        feito = n;
        var f: Trabalho.Feito = .{ .n = n };
        if (j.tipo == .pdf) {
            f.pagina = pdf.pagina(j.dados, n, &j.stop) catch |e| blk: {
                f.falha = falhaPdf(e);
                break :blk null;
            };
        } else if (n > prontas.len) {
            f.falha = .estragado;
        } else if (prontas[n - 1]) |t| {
            f.tabela = t;
        } else if (j.arena.queryCapacity() > max_memoria) {
            // Um .xlsx pequeno que descomprime para centenas de MB.
            f.falha = .grande;
        } else f.tabela = pasta.?.aba(n - 1) catch |e| blk: {
            f.falha = if (e == error.NaoEPlanilha) .estragado else .grande;
            break :blk .{};
        };
        if (j.tipo == .xlsx and f.falha == .nenhuma) prontas[n - 1] = f.tabela;
        c.SDL_LockMutex(j.trava);
        if (j.feito) |v| if (v.pagina) |p| alloc.free(p.rgba);
        // (A imagem, depois daqui, já pode ser da tela.)
        const lados: ?[2]u32 = if (f.pagina) |p| .{ p.w, p.h } else null;
        j.feito = f;
        c.SDL_UnlockMutex(j.trava);
        j.wake();
        // As palavras vêm depois da imagem, e só se a pessoa continua nesta página. Sem elas a
        // página aparece do mesmo jeito.
        if (lados) |l| if (j.pedido.load(.acquire) == n)
            j.entregaTexto(.{ .n = n, .como = .do_pdf, .t = pdf.texto(j.dados, n, l[0], l[1], &j.stop) catch .{} });
    }
}

/// O texto de uma página que é só imagem (digitalizada): o Tesseract lê os pixels que saíram
/// da jaula.
fn lerDaImagem(j: *Trabalho, n: u32) Trabalho.TextoFeito {
    var r: Trabalho.TextoFeito = .{ .n = n, .como = .da_imagem };
    if (tess.load() == null or !tess.current().usable()) {
        r.como = .sem_tesseract;
        return r;
    }
    const p = pdf.pagina(j.dados, n, &j.stop) catch return r;
    defer alloc.free(p.rgba);
    var g = ocr.toGrey(alloc, p.rgba, p.w, p.h) catch return r;
    defer g.deinit(alloc);
    var lb: [64]u8 = undefined;
    var leitor = tess.Reader.open(ocr_imagens.langs(&lb)) orelse {
        r.como = .sem_tesseract;
        return r;
    };
    defer leitor.close();
    var ps = leitor.readWords(alloc, &g, 150) orelse return r;
    defer ps.deinit(alloc);
    r.t = pdf_texto.deImagem(alloc, ps.lista, g.w, g.h) catch .{};
    return r;
}

fn falhaPdf(e: pdf.Erro) Falha {
    return switch (e) {
        error.SemJaula => .sem_jaula,
        error.SemPrograma => .sem_programa,
        error.OutOfMemory => .grande,
        error.NaoAbriu, error.Parado => .estragado,
    };
}

fn preparar(j: *Trabalho, pasta: *?planilha.Pasta) error{OutOfMemory}!Falha {
    const a = j.arena.allocator();
    if (j.dados.len == 0) {
        const f = try baixar(j, a);
        if (f != .nenhuma) return f;
    }
    switch (j.tipo) {
        .texto, .markdown => {
            // Um executável com nome de .txt não vira uma parede de lixo.
            if (!std.mem.startsWith(u8, j.dados, "\xFF\xFE") and !std.mem.startsWith(u8, j.dados, "\xFE\xFF") and std.mem.indexOfScalar(u8, j.dados[0..@min(j.dados.len, 8192)], 0) != null) return .binario;
            var d = j.dados;
            // O corte do teto pode ter partido uma letra no meio.
            if (j.cortado) d = d[0 .. std.mem.lastIndexOfScalar(u8, d, '\n') orelse d.len];
            const s = try planilha.paraUtf8(a, d);
            j.dados = s;
            if (j.tipo == .markdown) {
                j.blocos = try md_arquivo.blocos(a, s);
                return .nenhuma;
            }
            var ls: std.ArrayList([]const u8) = .empty;
            var it = std.mem.splitScalar(u8, s, '\n');
            while (it.next()) |l| try ls.append(a, std.mem.trimEnd(u8, l, "\r"));
            if (ls.items.len > 1 and ls.items[ls.items.len - 1].len == 0) _ = ls.pop();
            j.linhas = ls.items;
        },
        .csv => {
            const t = planilha.csv(a, j.dados) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else .estragado;
            j.feito = .{ .n = 1, .tabela = t };
        },
        .xlsx => {
            pasta.* = planilha.Pasta.abrir(a, j.dados) catch |e| return switch (e) {
                error.NaoEPlanilha => .estragado,
                error.GrandeDemais => .grande,
                error.OutOfMemory => error.OutOfMemory,
            };
            j.abas = pasta.*.?.abas;
        },
        .pdf => {
            if (std.mem.indexOf(u8, j.dados[0..@min(j.dados.len, 1024)], "%PDF-") == null) return .estragado;
            j.paginas = pdf.paginas(j.dados, &j.stop) catch |e| return falhaPdf(e);
        },
    }
    return .nenhuma;
}

const Sink = struct {
    list: std.ArrayList(u8) = .empty,
    a: std.mem.Allocator,
    max: u64,

    fn write(ud: *anyopaque, chunk: []const u8, _: i64) bool {
        const s: *Sink = @ptrCast(@alignCast(ud));
        if (s.list.items.len + chunk.len > s.max) return false;
        s.list.appendSlice(s.a, chunk) catch return false;
        return true;
    }
};

fn baixar(j: *Trabalho, a: std.mem.Allocator) error{OutOfMemory}!Falha {
    if (j.size == 0 or !salvar.safeMediaUrl(j.url())) return .rede;
    const teto: u64 = switch (j.tipo) {
        .texto, .markdown, .csv => max_texto,
        .xlsx => max_planilha,
        .pdf => max_pdf,
    };
    const parcial = j.tipo == .texto or j.tipo == .markdown or j.tipo == .csv;
    if (j.size > teto and !parcial) return .grande;
    const n = @min(j.size, teto);
    j.cortado = n < j.size;
    var curl: ?*c.CURL = null;
    defer if (curl) |h| c.curl_easy_cleanup(h);
    var zb: [2049]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&zb, "{s}", .{j.url()}, 0) catch return .rede;
    var rb: [48]u8 = undefined;
    const range = std.fmt.bufPrintSentinel(&rb, "0-{d}", .{n - 1}, 0) catch return .rede;
    var s: Sink = .{ .a = a, .max = n };
    try s.list.ensureTotalCapacity(a, @intCast(n));
    var info: images.FetchInfo = .{};
    if (!images.fetchRange(&curl, z, .{ .ctx = &s, .write = Sink.write }, &j.stop, 120, range, &info)) return .rede;
    j.dados = s.list.items;
    return if (j.dados.len == 0) .rede else .nenhuma;
}
