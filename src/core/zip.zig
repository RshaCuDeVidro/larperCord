//! Olhar dentro de um .zip sem baixar ele (net/zip_rede.zig busca os pedaços, a tela é
//! ui/zip_ver.zig): o fim do arquivo tem o diretório central, a lista de tudo que está
//! dentro, com os tamanhos e onde cada um começa. Baixar um arquivo só é pedir aquele
//! pedaço (o cabeçalho local e os dados) e descomprimir.
//!
//! Vale o zip comum: guardado (método 0) e deflate (8). O resto é dito em vez de tentado:
//! zip64 (arquivos ou zips de mais de 4 GB, ou com mais de 65535 itens), criptografia e
//! outros métodos (bzip2, LZMA, zstd…). Aqui só a conta, sem rede nem disco.
const std = @import("std");

/// O fim do diretório central (EOCD): 22 bytes mais um comentário de até 65535.
pub const eocd_min = 22;
pub const tail_max = eocd_min + 0xFFFF;

const sig_eocd: u32 = 0x06054b50;
const sig_eocd64_locator: u32 = 0x07064b50;
const sig_central: u32 = 0x02014b50;
const sig_local: u32 = 0x04034b50;

/// O maior diretório central que o app pede (uns 100 mil arquivos).
pub const max_central: u32 = 16 * 1024 * 1024;
pub const max_entries = 100_000;

pub const Eocd = struct {
    entries: u32,
    cd_size: u32,
    cd_offset: u32,
};

pub const TailError = error{ NotZip, Zip64 };

/// Acha o EOCD nos últimos bytes do arquivo (`tail`, que termina no fim dele).
pub fn findEocd(tail: []const u8) TailError!Eocd {
    if (tail.len < eocd_min) return error.NotZip;
    var i = tail.len - eocd_min;
    while (true) : (i -= 1) {
        if (std.mem.readInt(u32, tail[i..][0..4], .little) == sig_eocd) {
            const comment_len = std.mem.readInt(u16, tail[i + 20 ..][0..2], .little);
            // O comentário vai até o fim: senão é um pedaço de dado com os mesmos bytes.
            if (i + eocd_min + comment_len == tail.len) {
                const e: Eocd = .{
                    .entries = std.mem.readInt(u16, tail[i + 10 ..][0..2], .little),
                    .cd_size = std.mem.readInt(u32, tail[i + 12 ..][0..4], .little),
                    .cd_offset = std.mem.readInt(u32, tail[i + 16 ..][0..4], .little),
                };
                const locator = i >= 20 and std.mem.readInt(u32, tail[i - 20 ..][0..4], .little) == sig_eocd64_locator;
                if (locator or e.entries == 0xFFFF or e.cd_size == 0xFFFF_FFFF or e.cd_offset == 0xFFFF_FFFF) return error.Zip64;
                return e;
            }
        }
        if (i == 0 or tail.len - i > tail_max) break;
    }
    return error.NotZip;
}

pub const Entry = struct {
    /// O caminho como está no zip ("pasta/arquivo.txt"; pasta termina em "/").
    name: []const u8,
    method: u16,
    flags: u16,
    crc: u32,
    comp: u32,
    size: u32,
    local_offset: u32,
    name_len: u16,
    extra_len: u16,
    zip64: bool,

    pub fn isDir(e: Entry) bool {
        return e.name.len > 0 and e.name[e.name.len - 1] == '/';
    }

    pub fn problem(e: Entry) Problem {
        if (e.zip64) return .zip64;
        if (e.flags & 1 != 0) return .encrypted;
        if (e.method != 0 and e.method != 8) return .method;
        return .none;
    }
};

pub const Problem = enum { none, zip64, encrypted, method };

/// O nome de um método que o app não abre (para dizer qual).
pub fn methodName(m: u16) []const u8 {
    return switch (m) {
        0 => "stored",
        8 => "deflate",
        9 => "deflate64",
        12 => "bzip2",
        14 => "LZMA",
        93 => "zstd",
        95 => "xz",
        98 => "PPMd",
        99 => "AES",
        else => "?",
    };
}

/// Lê o diretório central. Os nomes apontam para dentro de `cd` (quem chama guarda).
pub fn parseCentral(gpa: std.mem.Allocator, cd: []const u8, expected: u32) ![]Entry {
    var list: std.ArrayList(Entry) = .empty;
    errdefer list.deinit(gpa);
    try list.ensureTotalCapacity(gpa, @min(expected, max_entries));
    var i: usize = 0;
    while (i + 46 <= cd.len) {
        if (std.mem.readInt(u32, cd[i..][0..4], .little) != sig_central) break;
        const h = cd[i..];
        const name_len = std.mem.readInt(u16, h[28..30], .little);
        const extra_len = std.mem.readInt(u16, h[30..32], .little);
        const comment_len = std.mem.readInt(u16, h[32..34], .little);
        const total = 46 + @as(usize, name_len) + extra_len + comment_len;
        if (i + total > cd.len) return error.Truncated;
        const comp = std.mem.readInt(u32, h[20..24], .little);
        const size = std.mem.readInt(u32, h[24..28], .little);
        const off = std.mem.readInt(u32, h[42..46], .little);
        if (list.items.len >= max_entries) return error.TooMany;
        try list.append(gpa, .{
            .name = h[46..][0..name_len],
            .flags = std.mem.readInt(u16, h[8..10], .little),
            .method = std.mem.readInt(u16, h[10..12], .little),
            .crc = std.mem.readInt(u32, h[16..20], .little),
            .comp = comp,
            .size = size,
            .local_offset = off,
            .name_len = name_len,
            .extra_len = extra_len,
            .zip64 = comp == 0xFFFF_FFFF or size == 0xFFFF_FFFF or off == 0xFFFF_FFFF,
        });
        i += total;
    }
    if (list.items.len == 0 and expected > 0) return error.NotZip;
    return list.toOwnedSlice(gpa);
}

/// Onde os dados começam, contados do começo do cabeçalho local (que tem o próprio
/// tamanho do nome e do extra, nem sempre iguais aos do diretório central).
pub fn localDataStart(header: []const u8) ?usize {
    if (header.len < 30) return null;
    if (std.mem.readInt(u32, header[0..4], .little) != sig_local) return null;
    const n = std.mem.readInt(u16, header[26..28], .little);
    const m = std.mem.readInt(u16, header[28..30], .little);
    return 30 + @as(usize, n) + m;
}

/// Quanto pedir a partir do cabeçalho local para ter os dados num pedido só (o extra
/// local costuma ser o do diretório central; uma folga cobre o que mudar).
pub fn localSpan(e: Entry) u64 {
    return 30 + @as(u64, e.name_len) + e.extra_len + e.comp + 1024;
}

/// Para onde vão os bytes descomprimidos: false interrompe.
pub const Sink = struct {
    ctx: *anyopaque,
    write: *const fn (*anyopaque, []const u8) bool,
};

pub const InflateError = error{ Unsupported, Corrupt, BadCrc, TooBig, Stopped };

/// Descomprime `data` (os bytes do arquivo dentro do zip) para `sink`, conferindo o
/// tamanho e o CRC do diretório central. Devolve quantos bytes saíram.
pub fn extract(e: Entry, data: []const u8, sink: Sink, max: u64) InflateError!u64 {
    if (e.problem() != .none) return error.Unsupported;
    if (e.size > max) return error.TooBig;
    if (data.len < e.comp) return error.Corrupt;
    var crc = std.hash.Crc32.init();
    var total: u64 = 0;
    if (e.method == 0) {
        const body = data[0..e.comp];
        crc.update(body);
        if (!sink.write(sink.ctx, body)) return error.Stopped;
        total = body.len;
    } else {
        var in: std.Io.Reader = .fixed(data[0..e.comp]);
        var window: [std.compress.flate.max_window_len]u8 = undefined;
        var dec: std.compress.flate.Decompress = .init(&in, .raw, &window);
        var chunk: [16 * 1024]u8 = undefined;
        while (true) {
            const n = dec.reader.readSliceShort(&chunk) catch return error.Corrupt;
            if (n == 0) break;
            total += n;
            if (total > e.size or total > max) return error.Corrupt;
            crc.update(chunk[0..n]);
            if (!sink.write(sink.ctx, chunk[0..n])) return error.Stopped;
        }
    }
    if (total != e.size) return error.Corrupt;
    if (crc.final() != e.crc) return error.BadCrc;
    return total;
}

/// Uma linha da lista: uma pasta (as que só existem no caminho dos arquivos também)
/// ou um arquivo, na ordem dos caminhos, com a profundidade para recuar.
pub const Row = struct {
    path: []const u8,
    depth: u16,
    dir: bool,
    /// Índice em `entries` (null: pasta que o zip não lista sozinha).
    entry: ?u32,

    /// O último pedaço do caminho ("b/" de "a/b/", "c.txt" de "a/b/c.txt").
    pub fn label(r: Row) []const u8 {
        const p = if (r.dir and r.path.len > 0) r.path[0 .. r.path.len - 1] else r.path;
        const start = if (std.mem.lastIndexOfScalar(u8, p, '/')) |k| k + 1 else 0;
        return r.path[start..];
    }
};

/// A lista para mostrar, com as pastas que faltam. Os caminhos das pastas novas ficam
/// em `arena`.
pub fn rows(arena: std.mem.Allocator, entries: []const Entry) ![]Row {
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var list: std.ArrayList(Row) = .empty;
    for (entries, 0..) |e, i| {
        if (e.name.len == 0) continue;
        // As pastas do caminho, de cima para baixo.
        var k: usize = 0;
        while (std.mem.indexOfScalarPos(u8, e.name, k, '/')) |slash| : (k = slash + 1) {
            if (slash + 1 == e.name.len) break;
            const dir = e.name[0 .. slash + 1];
            const g = try seen.getOrPut(arena, dir);
            if (!g.found_existing) try list.append(arena, .{ .path = dir, .depth = depthOf(dir), .dir = true, .entry = null });
        }
        const g = try seen.getOrPut(arena, e.name);
        if (g.found_existing) {
            // Pasta listada depois de um arquivo dela: a linha já existe, ganha o índice.
            for (list.items) |*r| if (std.mem.eql(u8, r.path, e.name)) {
                r.entry = @intCast(i);
            };
            continue;
        }
        try list.append(arena, .{ .path = e.name, .depth = depthOf(e.name), .dir = e.isDir(), .entry = @intCast(i) });
    }
    std.mem.sort(Row, list.items, {}, struct {
        fn lt(_: void, a: Row, b: Row) bool {
            return pathLess(a.path, b.path);
        }
    }.lt);
    return list.items;
}

/// Ordem de pasta: "a/" vem antes de "a/b" e de "a-b" (a barra conta como o menor).
fn pathLess(a: []const u8, b: []const u8) bool {
    const n = @min(a.len, b.len);
    for (a[0..n], b[0..n]) |x, y| {
        if (x == y) continue;
        const kx: u16 = if (x == '/') 0 else @as(u16, std.ascii.toLower(x)) + 1;
        const ky: u16 = if (y == '/') 0 else @as(u16, std.ascii.toLower(y)) + 1;
        if (kx != ky) return kx < ky;
        return x < y;
    }
    return a.len < b.len;
}

fn depthOf(path: []const u8) u16 {
    const p = if (path.len > 0 and path[path.len - 1] == '/') path[0 .. path.len - 1] else path;
    return @intCast(@min(std.mem.count(u8, p, "/"), 64));
}

/// O nome para mostrar: zip antigo grava em CP437, e um byte que não é UTF-8 vira "?".
pub fn displayName(buf: []u8, name: []const u8) []const u8 {
    if (std.unicode.utf8ValidateSlice(name)) return name;
    const n = @min(name.len, buf.len);
    for (name[0..n], 0..) |ch, i| buf[i] = if (ch < 0x80 and ch >= 0x20) ch else '?';
    return buf[0..n];
}

// --- Testes ---------------------------------------------------------------------------

const tt = std.testing;

/// `s` repetido `n` vezes (o `**` de antes saiu da linguagem).
var rep_buf: [16 * 1024]u8 = undefined;
fn rep(s: []const u8, n: usize) []const u8 {
    for (0..n) |i| @memcpy(rep_buf[i * s.len ..][0..s.len], s);
    return rep_buf[0 .. s.len * n];
}

/// Um zip pequeno, montado aqui: cada arquivo guardado ou com deflate.
const TestFile = struct { name: []const u8, data: []const u8, deflate: bool = false, flags: u16 = 0, method: ?u16 = null };

fn buildZip(gpa: std.mem.Allocator, files: []const TestFile, comment: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var central: std.ArrayList(u8) = .empty;
    defer central.deinit(gpa);
    for (files) |f| {
        const off: u32 = @intCast(out.items.len);
        var comp_bytes: []const u8 = f.data;
        var owned: ?[]u8 = null;
        defer if (owned) |o| gpa.free(o);
        if (f.deflate) {
            var z: std.Io.Writer.Allocating = try .initCapacity(gpa, 64);
            defer z.deinit();
            const window = try gpa.alloc(u8, std.compress.flate.max_window_len);
            defer gpa.free(window);
            const comp = try gpa.create(std.compress.flate.Compress);
            defer gpa.destroy(comp);
            comp.* = try std.compress.flate.Compress.init(&z.writer, window, .raw, .default);
            try comp.writer.writeAll(f.data);
            try comp.finish();
            owned = try gpa.dupe(u8, z.written());
            comp_bytes = owned.?;
        }
        const method: u16 = f.method orelse if (f.deflate) 8 else 0;
        const crc = std.hash.Crc32.hash(f.data);
        // Cabeçalho local (com um extra de 4 bytes que o central não tem).
        var lh: [30]u8 = @splat(0);
        std.mem.writeInt(u32, lh[0..4], sig_local, .little);
        std.mem.writeInt(u16, lh[6..8], f.flags, .little);
        std.mem.writeInt(u16, lh[8..10], method, .little);
        std.mem.writeInt(u32, lh[14..18], crc, .little);
        std.mem.writeInt(u32, lh[18..22], @intCast(comp_bytes.len), .little);
        std.mem.writeInt(u32, lh[22..26], @intCast(f.data.len), .little);
        std.mem.writeInt(u16, lh[26..28], @intCast(f.name.len), .little);
        std.mem.writeInt(u16, lh[28..30], 4, .little);
        try out.appendSlice(gpa, &lh);
        try out.appendSlice(gpa, f.name);
        try out.appendSlice(gpa, "XXXX");
        try out.appendSlice(gpa, comp_bytes);
        var ch: [46]u8 = @splat(0);
        std.mem.writeInt(u32, ch[0..4], sig_central, .little);
        std.mem.writeInt(u16, ch[8..10], f.flags, .little);
        std.mem.writeInt(u16, ch[10..12], method, .little);
        std.mem.writeInt(u32, ch[16..20], crc, .little);
        std.mem.writeInt(u32, ch[20..24], @intCast(comp_bytes.len), .little);
        std.mem.writeInt(u32, ch[24..28], @intCast(f.data.len), .little);
        std.mem.writeInt(u16, ch[28..30], @intCast(f.name.len), .little);
        std.mem.writeInt(u32, ch[42..46], off, .little);
        try central.appendSlice(gpa, &ch);
        try central.appendSlice(gpa, f.name);
    }
    const cd_off: u32 = @intCast(out.items.len);
    try out.appendSlice(gpa, central.items);
    var e: [22]u8 = @splat(0);
    std.mem.writeInt(u32, e[0..4], sig_eocd, .little);
    std.mem.writeInt(u16, e[8..10], @intCast(files.len), .little);
    std.mem.writeInt(u16, e[10..12], @intCast(files.len), .little);
    std.mem.writeInt(u32, e[12..16], @intCast(central.items.len), .little);
    std.mem.writeInt(u32, e[16..20], cd_off, .little);
    std.mem.writeInt(u16, e[20..22], @intCast(comment.len), .little);
    try out.appendSlice(gpa, &e);
    try out.appendSlice(gpa, comment);
    return out.toOwnedSlice(gpa);
}

const ListSink = struct {
    list: std.ArrayList(u8) = .empty,
    fn sink(s: *ListSink) Sink {
        return .{ .ctx = s, .write = write };
    }
    fn write(ud: *anyopaque, b: []const u8) bool {
        const s: *ListSink = @ptrCast(@alignCast(ud));
        s.list.appendSlice(tt.allocator, b) catch return false;
        return true;
    }
};

/// Faz o que a rede faz: o fim, o diretório central e, para um arquivo, o pedaço dele.
fn readEntry(zip: []const u8, e: Entry, out: *ListSink) !u64 {
    const from = e.local_offset;
    const to = @min(zip.len, from + localSpan(e));
    const piece = zip[from..to];
    const start = localDataStart(piece) orelse return error.NotZip;
    return extract(e, piece[start..], out.sink(), 1 << 30);
}

test "recursos: zip acha o diretório central pelo fim, com e sem comentário" {
    const gpa = tt.allocator;
    const texto = rep("olá, zip! ", 50);
    const files = [_]TestFile{
        .{ .name = "leia-me.txt", .data = "conteúdo guardado" },
        .{ .name = "docs/", .data = "" },
        .{ .name = "docs/manual.txt", .data = texto, .deflate = true },
        .{ .name = "src/a/b/código.zig", .data = "const x = 1;\n", .deflate = true },
    };
    for ([_][]const u8{ "", "um comentário no fim do zip" }) |comment| {
        const zip = try buildZip(gpa, &files, comment);
        defer gpa.free(zip);
        // Só o fim do arquivo, como vem da rede.
        const tail = zip[zip.len - @min(zip.len, 64 + comment.len) ..];
        const e = try findEocd(tail);
        try tt.expectEqual(@as(u32, 4), e.entries);
        const cd = zip[e.cd_offset..][0..e.cd_size];
        const list = try parseCentral(gpa, cd, e.entries);
        defer gpa.free(list);
        try tt.expectEqual(@as(usize, 4), list.len);
        try tt.expectEqualStrings("docs/manual.txt", list[2].name);
        try tt.expectEqual(@as(u16, 8), list[2].method);
        try tt.expectEqual(@as(u32, @intCast(texto.len)), list[2].size);
        try tt.expect(list[1].isDir());
        try tt.expectEqual(Problem.none, list[3].problem());
    }
}

test "recursos: zip baixa um arquivo só: guardado e deflate, conferindo o CRC" {
    const gpa = tt.allocator;
    const texto = rep("linha que se repete bastante\n", 200);
    const files = [_]TestFile{
        .{ .name = "a.txt", .data = "sem compressão" },
        .{ .name = "b.txt", .data = texto, .deflate = true },
    };
    const zip = try buildZip(gpa, &files, "");
    defer gpa.free(zip);
    const e = try findEocd(zip);
    const list = try parseCentral(gpa, zip[e.cd_offset..][0..e.cd_size], e.entries);
    defer gpa.free(list);
    try tt.expect(list[1].comp < list[1].size);
    for (list, files) |en, f| {
        var out: ListSink = .{};
        defer out.list.deinit(gpa);
        try tt.expectEqual(@as(u64, f.data.len), try readEntry(zip, en, &out));
        try tt.expectEqualStrings(f.data, out.list.items);
    }
    // Um byte estragado nos dados: o CRC (ou o deflate) recusa.
    const bad = try gpa.dupe(u8, zip);
    defer gpa.free(bad);
    bad[list[0].local_offset + 30 + 5 + 4 + 2] ^= 0x20;
    var out: ListSink = .{};
    defer out.list.deinit(gpa);
    try tt.expectError(error.BadCrc, readEntry(bad, list[0], &out));
}

test "recursos: zip diz o que não abre: criptografia, outro método, zip64" {
    const gpa = tt.allocator;
    const files = [_]TestFile{
        .{ .name = "secreto.txt", .data = "x", .flags = 1 },
        .{ .name = "bz.txt", .data = "x", .method = 12 },
    };
    const zip = try buildZip(gpa, &files, "");
    defer gpa.free(zip);
    const e = try findEocd(zip);
    const list = try parseCentral(gpa, zip[e.cd_offset..][0..e.cd_size], e.entries);
    defer gpa.free(list);
    try tt.expectEqual(Problem.encrypted, list[0].problem());
    try tt.expectEqual(Problem.method, list[1].problem());
    try tt.expectEqualStrings("bzip2", methodName(list[1].method));
    var out: ListSink = .{};
    defer out.list.deinit(gpa);
    try tt.expectError(error.Unsupported, readEntry(zip, list[0], &out));
    // zip64: o EOCD com 0xFFFFFFFF no lugar do diretório central.
    const z64 = try gpa.dupe(u8, zip);
    defer gpa.free(z64);
    std.mem.writeInt(u32, z64[z64.len - 6 ..][0..4], 0xFFFF_FFFF, .little);
    try tt.expectError(error.Zip64, findEocd(z64));
    // Não é zip nenhum.
    try tt.expectError(error.NotZip, findEocd("isto é só um texto qualquer, sem zip nenhum"));
    try tt.expectError(error.NotZip, findEocd("PK"));
}

test "recursos: zip lista com as pastas que faltam, em ordem de pasta" {
    const gpa = tt.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const mk = struct {
        fn e(name: []const u8) Entry {
            return .{ .name = name, .method = 0, .flags = 0, .crc = 0, .comp = 0, .size = 0, .local_offset = 0, .name_len = @intCast(name.len), .extra_len = 0, .zip64 = false };
        }
    }.e;
    const entries = [_]Entry{ mk("z.txt"), mk("a/b/c.txt"), mk("a-b.txt"), mk("a/x.txt"), mk("a/") };
    const list = try rows(arena.allocator(), &entries);
    const want = [_][]const u8{ "a/", "a/b/", "a/b/c.txt", "a/x.txt", "a-b.txt", "z.txt" };
    try tt.expectEqual(want.len, list.len);
    for (list, want) |r, w| try tt.expectEqualStrings(w, r.path);
    try tt.expect(list[0].dir and list[0].entry != null);
    try tt.expect(list[1].dir and list[1].entry == null);
    try tt.expectEqual(@as(u16, 2), list[2].depth);
    try tt.expectEqualStrings("c.txt", list[2].label());
    try tt.expectEqualStrings("b/", list[1].label());
    var nb: [32]u8 = undefined;
    try tt.expectEqualStrings("caf?", displayName(&nb, "caf\x82"));
}

test "recursos: zip com diretório central cortado ou cabeçalho errado não estoura" {
    const gpa = tt.allocator;
    const files = [_]TestFile{.{ .name = "a.txt", .data = "abc" }};
    const zip = try buildZip(gpa, &files, "");
    defer gpa.free(zip);
    const e = try findEocd(zip);
    const cd = zip[e.cd_offset..][0..e.cd_size];
    try tt.expectError(error.Truncated, parseCentral(gpa, cd[0 .. cd.len - 2], 1));
    try tt.expectError(error.NotZip, parseCentral(gpa, "nada disso é um diretório central de zip nenhum mesmo", 1));
    try tt.expectEqual(@as(?usize, null), localDataStart("PK\x03"));
    try tt.expectEqual(@as(?usize, null), localDataStart(cd));
}
