//! Olhar dentro de um .zip da conversa sem baixar ele (core/zip.zig faz a conta, a tela é
//! ui/zip_ver.zig): pede ao CDN só o fim do arquivo (HTTP Range), onde fica a lista do
//! que tem dentro, e, para baixar um arquivo só, só o pedaço dele. Tudo pelo `fetch` das
//! imagens (ui/images.zig): os mesmos domínios permitidos, sem o cabeçalho de login (o
//! CDN não pede), pelo proxy das configurações, numa thread. Nada vai à API do Discord
//! (core/salvar.zig `safeMediaUrl` recusa antes).
const std = @import("std");
const c = @import("c");
const zip = @import("../core/zip.zig");
const salvar = @import("../core/salvar.zig");
const images = @import("../ui/images.zig");

const alloc = std.heap.c_allocator;

/// O que deu errado, para a tela dizer.
pub const Falha = enum(u8) {
    none,
    /// Sem conexão, ou o CDN recusou.
    network,
    /// O servidor não manda pedaços (respondeu com o arquivo inteiro).
    no_range,
    not_zip,
    zip64,
    too_big,
    /// Criptografado, outro método ou zip64 (no arquivo escolhido).
    unsupported,
    /// Os dados não batem (CRC, tamanho, deflate estragado).
    corrupt,
    /// Não deu para gravar o arquivo.
    disk,
    stopped,
};

pub const Phase = enum(u8) { running, done, failed };

/// O maior arquivo de dentro de um zip que dá para baixar sozinho (os dados comprimidos
/// ficam na memória enquanto descomprimem).
pub const max_comp_bytes: u64 = 200 * 1024 * 1024;

/// Pede `from..to` (inclusos) de `url` para `out` (em `gpa`), até `max` bytes.
fn piece(curl: *?*c.CURL, url: []const u8, from: u64, to: u64, out: *std.ArrayList(u8), gpa: std.mem.Allocator, max: u64, stop: *std.atomic.Value(bool)) Falha {
    if (!salvar.safeMediaUrl(url)) return .network;
    if (to < from) return .not_zip;
    if (to - from + 1 > max) return .too_big;
    var zb: [2048]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&zb, "{s}", .{url}, 0) catch return .network;
    var rb: [48]u8 = undefined;
    const range = std.fmt.bufPrintSentinel(&rb, "{d}-{d}", .{ from, to }, 0) catch return .network;
    var ls: Sink = .{ .list = out, .gpa = gpa, .max = max };
    var info: images.FetchInfo = .{};
    if (images.fetchRange(curl, z, ls.sink(), stop, 60, range, &info)) return .none;
    if (stop.load(.acquire)) return .stopped;
    if (ls.over) return .too_big;
    if (info.status == 200) return .no_range;
    return .network;
}

const Sink = struct {
    list: *std.ArrayList(u8),
    gpa: std.mem.Allocator,
    max: u64,
    over: bool = false,

    fn sink(s: *Sink) images.Sink {
        return .{ .ctx = s, .write = write };
    }

    fn write(ud: *anyopaque, chunk: []const u8, _: i64) bool {
        const s: *Sink = @ptrCast(@alignCast(ud));
        if (s.list.items.len + chunk.len > s.max) {
            s.over = true;
            return false;
        }
        s.list.appendSlice(s.gpa, chunk) catch return false;
        return true;
    }
};

// --- A lista ------------------------------------------------------------------------

pub const Lista = struct {
    url_buf: [2048]u8 = undefined,
    url_len: usize = 0,
    size: u64,
    stop: std.atomic.Value(bool) = .init(false),
    phase: std.atomic.Value(Phase) = .init(.running),
    falha: Falha = .none,
    /// O fim do arquivo e o diretório central (os nomes apontam para cá), as entradas e
    /// as linhas da tela. Só valem com `phase == .done`.
    arena: std.heap.ArenaAllocator,
    entries: []zip.Entry = &.{},
    rows: []zip.Row = &.{},
    thread: ?*c.SDL_Thread = null,
    wake: *const fn () void,

    pub fn url(j: *const Lista) []const u8 {
        return j.url_buf[0..j.url_len];
    }

    pub fn finished(j: *const Lista) bool {
        return j.phase.load(.acquire) != .running;
    }

    pub fn destroy(j: *Lista) void {
        j.stop.store(true, .release);
        if (j.thread) |t| c.SDL_WaitThread(t, null);
        j.arena.deinit();
        alloc.destroy(j);
    }
};

/// Começa a buscar a lista do zip em `url` (de `size` bytes) numa thread.
pub fn listar(url: []const u8, size: u64, wake: *const fn () void) ?*Lista {
    if (url.len > 2048 or size < zip.eocd_min) return null;
    const j = alloc.create(Lista) catch return null;
    j.* = .{ .size = size, .wake = wake, .arena = .init(alloc) };
    @memcpy(j.url_buf[0..url.len], url);
    j.url_len = url.len;
    j.thread = c.SDL_CreateThread(listRun, "zip", j) orelse {
        j.arena.deinit();
        alloc.destroy(j);
        return null;
    };
    return j;
}

fn listRun(ud: ?*anyopaque) callconv(.c) c_int {
    const j: *Lista = @ptrCast(@alignCast(ud.?));
    _ = c.SDL_SetCurrentThreadPriority(c.SDL_THREAD_PRIORITY_LOW);
    j.falha = listWork(j);
    j.phase.store(if (j.falha == .none) .done else .failed, .release);
    j.wake();
    return 0;
}

fn listWork(j: *Lista) Falha {
    var curl: ?*c.CURL = null;
    defer if (curl) |h| c.curl_easy_cleanup(h);
    // Tudo na arena da lista: os nomes das entradas apontam para os pedaços baixados.
    const a = j.arena.allocator();
    const size = j.size;
    const tail_len = @min(size, zip.tail_max);
    const from = size - tail_len;
    var tail: std.ArrayList(u8) = .empty;
    const f1 = piece(&curl, j.url(), from, size - 1, &tail, a, tail_len, &j.stop);
    if (f1 != .none) return f1;
    const e = zip.findEocd(tail.items) catch |err| return switch (err) {
        error.NotZip => .not_zip,
        error.Zip64 => .zip64,
    };
    if (e.cd_size > zip.max_central) return .too_big;
    const cd_end = @as(u64, e.cd_offset) + e.cd_size;
    if (cd_end > size) return .not_zip;
    // O diretório central costuma já ter vindo junto com o fim.
    const cd: []const u8 = if (e.cd_offset >= from) blk: {
        const at = e.cd_offset - from;
        if (at + e.cd_size > tail.items.len) return .not_zip;
        break :blk tail.items[at..][0..e.cd_size];
    } else blk: {
        var more: std.ArrayList(u8) = .empty;
        if (e.cd_size == 0) break :blk "";
        const f2 = piece(&curl, j.url(), e.cd_offset, cd_end - 1, &more, a, zip.max_central, &j.stop);
        if (f2 != .none) return f2;
        break :blk more.items;
    };
    j.entries = zip.parseCentral(a, cd, e.entries) catch |err| return switch (err) {
        error.TooMany, error.OutOfMemory => .too_big,
        else => .not_zip,
    };
    j.rows = zip.rows(a, j.entries) catch return .too_big;
    return .none;
}

// --- Um arquivo só ---------------------------------------------------------------------

/// Um arquivo de dentro do zip para gravar (o nome não vai junto: quem grava já tem o caminho).
pub const Peca = struct { entry: zip.Entry, file_size: u64 };

/// Baixa o pedaço do arquivo `p` do zip em `url` e grava descomprimido em `path` (num
/// .part, que só vira o arquivo no fim). `.none` = gravou.
pub fn extrair(curl: *?*c.CURL, url: []const u8, p: Peca, path: [:0]const u8, max: u64, stop: *std.atomic.Value(bool)) Falha {
    const e = p.entry;
    if (e.problem() != .none) return .unsupported;
    if (e.size > max) return .too_big;
    if (e.comp > max_comp_bytes) return .too_big;
    if (e.local_offset >= p.file_size) return .corrupt;
    var data: std.ArrayList(u8) = .empty;
    defer data.deinit(alloc);
    const span = @min(zip.localSpan(e), p.file_size - e.local_offset);
    const f1 = piece(curl, url, e.local_offset, e.local_offset + span - 1, &data, alloc, max_comp_bytes + 128 * 1024, stop);
    if (f1 != .none) return f1;
    const start = zip.localDataStart(data.items) orelse return .corrupt;
    var body: []const u8 = undefined;
    var exact: std.ArrayList(u8) = .empty;
    defer exact.deinit(alloc);
    if (start + e.comp <= data.items.len) {
        body = data.items[start..][0..e.comp];
    } else {
        // O extra local era maior que a folga: o pedaço exato.
        const from = @as(u64, e.local_offset) + start;
        if (e.comp == 0) {
            body = "";
        } else {
            const f2 = piece(curl, url, from, from + e.comp - 1, &exact, alloc, max_comp_bytes, stop);
            if (f2 != .none) return f2;
            body = exact.items;
        }
    }
    var pb: [1100]u8 = undefined;
    const part = std.fmt.bufPrintSentinel(&pb, "{s}.part", .{path}, 0) catch return .disk;
    const io = c.SDL_IOFromFile(part.ptr, "wb") orelse return .disk;
    var fs: FileSink = .{ .io = io };
    const got = zip.extract(e, body, fs.sink(), max);
    const closed = c.SDL_CloseIO(io);
    const result: Falha = if (got) |_| (if (!closed or fs.failed) .disk else .none) else |err| switch (err) {
        error.Unsupported => .unsupported,
        error.TooBig => .too_big,
        error.Stopped => if (fs.failed) .disk else .stopped,
        error.Corrupt, error.BadCrc => .corrupt,
    };
    if (result != .none) {
        _ = c.SDL_RemovePath(part.ptr);
        return result;
    }
    if (!c.SDL_RenamePath(part.ptr, path.ptr)) {
        _ = c.SDL_RemovePath(part.ptr);
        return .disk;
    }
    return .none;
}

const FileSink = struct {
    io: *c.SDL_IOStream,
    failed: bool = false,

    fn sink(f: *FileSink) zip.Sink {
        return .{ .ctx = f, .write = write };
    }

    fn write(ud: *anyopaque, bytes: []const u8) bool {
        const f: *FileSink = @ptrCast(@alignCast(ud));
        if (c.SDL_WriteIO(f.io, bytes.ptr, bytes.len) != bytes.len) {
            f.failed = true;
            return false;
        }
        return true;
    }
};
