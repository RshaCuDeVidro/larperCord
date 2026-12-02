//! Os jogos que o Discord reconhece sozinho (GET /applications/detectable), para o
//! "Jogando …" sem a pessoa pôr o jogo na lista, como o Discord do computador. A
//! lista do Discord tem alguns MB de JSON e dezenas de milhares de aplicações; aqui
//! fica só o que achar um processo precisa: o id e o nome de cada jogo e os
//! executáveis dele (o fim do caminho, como "win64/cs2.exe", às vezes com um pedaço
//! que a linha de comando tem de ter). Os inicializadores (`is_launcher`) ficam de
//! fora, como no cliente oficial: eles continuam abertos depois que o jogo fecha.
//!
//! Achar um processo: o caminho dele, do fim para o começo, contra as chaves da
//! lista; vale o pedaço mais comprido que alguma chave tem. Um nome que dois jogos
//! diferentes reclamam (o "launcher.exe" de muitos) não escolhe nenhum: mostrar um
//! jogo que a pessoa não está jogando é pior que não mostrar nada.
//!
//! Lógica pura: quem baixa e guarda no disco é net/detectaveis_net.zig, quem varre os
//! processos é platform/processos.zig e quem decide o que vai para o status é
//! app_presenca.zig (a lista de jogos da pessoa vence esta, e o Rich Presence de um
//! jogo vence as duas).
const std = @import("std");
const jogos = @import("jogos.zig");
const Allocator = std.mem.Allocator;

/// Resposta maior que isto não é a lista (hoje ela tem uns 10 MB).
pub const max_body = 48 * 1024 * 1024;
pub const max_apps = 100_000;
const max_exes_per_app = 32;
/// Em bytes, como o nome da atividade (core/jogos.zig `name_max`).
pub const name_max = 128;
pub const key_max = 255;
pub const args_max = 255;
/// Quantos pedaços do fim do caminho entram na comparação.
const max_depth = 10;

pub const os_win: u8 = 1;
pub const os_linux: u8 = 2;

/// Quais executáveis servem neste sistema: no Windows, os do Windows; no Linux, os
/// do Linux e os do Windows (um jogo pelo Wine ou pelo Proton aparece pelo .exe).
pub fn osMask(os: jogos.Os) u8 {
    return switch (os) {
        .windows => os_win,
        .linux => os_win | os_linux,
    };
}

pub const App = struct {
    id: u64,
    name_off: u32,
    name_len: u8,
};

pub const Exe = struct {
    key_off: u32,
    args_off: u32,
    /// Índice em `Catalog.apps`.
    app: u32,
    key_len: u8,
    /// Onde começa o nome do arquivo dentro da chave ("win64/cs2.exe" → 6).
    base: u8,
    args_len: u8,
    os: u8,
};

/// A lista reduzida. Tudo numa alocação por campo; os textos moram em `text`.
pub const Catalog = struct {
    text: []u8 = &.{},
    apps: []App = &.{},
    /// Em ordem de chave (e de jogo, na mesma chave).
    exes: []Exe = &.{},
    /// Índices de `exes` em ordem do nome do arquivo.
    by_base: []u32 = &.{},

    pub fn deinit(cat: *Catalog, gpa: Allocator) void {
        gpa.free(cat.text);
        gpa.free(cat.apps);
        gpa.free(cat.exes);
        gpa.free(cat.by_base);
        cat.* = .{};
    }

    pub fn appName(cat: *const Catalog, i: u32) []const u8 {
        const a = cat.apps[i];
        return cat.text[a.name_off..][0..a.name_len];
    }

    pub fn key(cat: *const Catalog, e: Exe) []const u8 {
        return cat.text[e.key_off..][0..e.key_len];
    }

    fn baseOf(cat: *const Catalog, e: Exe) []const u8 {
        return cat.key(e)[e.base..];
    }

    fn argsOf(cat: *const Catalog, e: Exe) []const u8 {
        return cat.text[e.args_off..][0..e.args_len];
    }

    /// Quanto a lista ocupa na memória (o registro e o QA olham).
    pub fn bytes(cat: *const Catalog) usize {
        return cat.text.len + cat.apps.len * @sizeOf(App) + cat.exes.len * @sizeOf(Exe) + cat.by_base.len * @sizeOf(u32);
    }

    fn lowerBound(cat: *const Catalog, k: []const u8) usize {
        var lo: usize = 0;
        var hi: usize = cat.exes.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (std.mem.order(u8, cat.key(cat.exes[mid]), k) == .lt) lo = mid + 1 else hi = mid;
        }
        return lo;
    }

    /// Os executáveis com esta chave (já normalizada).
    fn keyRange(cat: *const Catalog, k: []const u8) []const Exe {
        const lo = cat.lowerBound(k);
        var hi = lo;
        while (hi < cat.exes.len and std.mem.eql(u8, cat.key(cat.exes[hi]), k)) hi += 1;
        return cat.exes[lo..hi];
    }

    /// Os executáveis com este nome de arquivo (já normalizado), como índices de `exes`.
    fn baseRange(cat: *const Catalog, base: []const u8) []const u32 {
        var lo: usize = 0;
        var hi: usize = cat.by_base.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (std.mem.order(u8, cat.baseOf(cat.exes[cat.by_base[mid]]), base) == .lt) lo = mid + 1 else hi = mid;
        }
        var end = lo;
        while (end < cat.by_base.len and std.mem.eql(u8, cat.baseOf(cat.exes[cat.by_base[end]]), base)) end += 1;
        return cat.by_base[lo..end];
    }

    /// Algum jogo da lista tem um executável com este nome de arquivo? A varredura só
    /// olha mais de perto (o caminho, a linha de comando) quem passa por aqui.
    pub fn hasBase(cat: *const Catalog, name: []const u8) bool {
        var b: [key_max]u8 = undefined;
        const n = lowered(&b, name) orelse return false;
        return cat.baseRange(n).len > 0;
    }

    /// E algum deles só vale com um pedaço da linha de comando (o Java de um jogo)?
    pub fn needsArgs(cat: *const Catalog, name: []const u8) bool {
        var b: [key_max]u8 = undefined;
        const n = lowered(&b, name) orelse return false;
        for (cat.baseRange(n)) |i| if (cat.exes[i].args_len > 0) return true;
        return false;
    }

    /// O jogo (índice em `apps`) deste processo: o caminho inteiro, ou só o nome do
    /// arquivo quando o caminho não deu para ler; `args`, a linha de comando ("" =
    /// não se sabe). null = nenhum, ou mais de um jogo reclama o mesmo arquivo.
    pub fn find(cat: *const Catalog, path: []const u8, args: []const u8, os: jogos.Os) ?u32 {
        const mask = osMask(os);
        var buf: [1024]u8 = undefined;
        const norm = normPath(&buf, path);
        if (norm.len == 0) return null;
        // Onde começa cada pedaço, do último para trás.
        var starts: [max_depth]usize = undefined;
        var n: usize = 0;
        var i = norm.len;
        while (n < max_depth) {
            const slash = std.mem.lastIndexOfScalar(u8, norm[0..i], '/');
            starts[n] = if (slash) |s| s + 1 else 0;
            n += 1;
            i = slash orelse break;
        }
        // Só o nome do arquivo (o Windows não deixou ler o caminho): os executáveis com
        // esse nome em qualquer pasta, desde que de um jogo só.
        if (n == 1) {
            var best: Pick = .{};
            for (cat.baseRange(norm)) |k| best.consider(cat, cat.exes[k], args, mask);
            return best.result();
        }
        // Do pedaço mais comprido para o mais curto: "win64/cs2.exe" antes de "cs2.exe".
        var k = n;
        while (k > 0) : (k -= 1) {
            const suffix = norm[starts[k - 1]..];
            if (suffix.len > key_max) continue;
            const range = cat.keyRange(suffix);
            if (range.len == 0) continue;
            var best: Pick = .{};
            for (range) |e| best.consider(cat, e, args, mask);
            // Um pedaço que dois jogos reclamam: um mais curto seria de outro programa.
            if (best.ambiguous()) return null;
            if (best.result()) |a| return a;
        }
        return null;
    }

    pub fn findProc(cat: *const Catalog, p: jogos.Proc, os: jogos.Os) ?u32 {
        return cat.find(if (p.path.len > 0) p.path else p.name, p.args, os);
    }
};

/// Quem ganha entre os executáveis de uma mesma chave: os que pedem um pedaço da
/// linha de comando (e a linha tem) vêm antes dos que não pedem nada.
const Pick = struct {
    strict: ?u32 = null,
    strict_many: bool = false,
    loose: ?u32 = null,
    loose_many: bool = false,

    fn consider(p: *Pick, cat: *const Catalog, e: Exe, args: []const u8, mask: u8) void {
        if (e.os & mask == 0) return;
        if (e.args_len > 0) {
            if (containsIgnoreCase(args, cat.argsOf(e))) add(&p.strict, &p.strict_many, e.app);
        } else add(&p.loose, &p.loose_many, e.app);
    }

    fn add(slot: *?u32, many: *bool, app: u32) void {
        if (slot.*) |a| {
            if (a != app) many.* = true;
        } else slot.* = app;
    }

    fn ambiguous(p: *const Pick) bool {
        if (p.strict != null) return p.strict_many;
        return p.loose_many;
    }

    fn result(p: *const Pick) ?u32 {
        if (p.strict) |a| return if (p.strict_many) null else a;
        if (p.loose) |a| return if (p.loose_many) null else a;
        return null;
    }
};

fn containsIgnoreCase(hay: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    return std.ascii.findIgnoreCase(hay, needle) != null;
}

/// Minúsculas (só ASCII, dos dois lados) para comparar. null = comprido demais.
fn lowered(buf: []u8, s: []const u8) ?[]const u8 {
    if (s.len > buf.len) return null;
    for (s, 0..) |ch, i| buf[i] = std.ascii.toLower(ch);
    return buf[0..s.len];
}

/// O caminho de um processo na forma das chaves: minúsculas, "/" no lugar de "\",
/// sem barras repetidas nem nas pontas. Comprido demais, fica o fim (o que importa).
fn normPath(buf: []u8, path: []const u8) []const u8 {
    var src = path;
    if (src.len > buf.len) {
        src = src[src.len - buf.len ..];
        // Cortou no meio de um pedaço: ele não vale.
        const cut = std.mem.indexOfAny(u8, src, "/\\") orelse return "";
        src = src[cut..];
    }
    var n: usize = 0;
    for (src) |ch0| {
        const ch = if (ch0 == '\\') '/' else std.ascii.toLower(ch0);
        if (ch == '/' and (n == 0 or buf[n - 1] == '/')) continue;
        buf[n] = ch;
        n += 1;
    }
    while (n > 0 and buf[n - 1] == '/') n -= 1;
    return buf[0..n];
}

/// O nome de um executável da lista como chave: sem o ">" do começo, minúsculas,
/// "/" no lugar de "\", sem barras nas pontas. null = vazio, comprido ou com
/// caractere de controle.
pub fn normalize(buf: *[key_max]u8, raw: []const u8) ?[]const u8 {
    const t = std.mem.trimStart(u8, std.mem.trim(u8, raw, " \t"), ">");
    if (t.len == 0 or t.len > key_max) return null;
    for (t) |ch| if (ch < 0x20 or ch == 0x7f) return null;
    const n = normPath(buf, t);
    return if (n.len == 0) null else n;
}

/// Nome de jogo que dá para mostrar: 2 a `name_max` bytes de UTF-8, sem controle.
fn validName(s: []const u8) bool {
    if (s.len < 2 or s.len > name_max or !std.unicode.utf8ValidateSlice(s)) return false;
    for (s) |ch| if (ch < 0x20 or ch == 0x7f) return false;
    return true;
}

fn validArgs(s: []const u8) bool {
    if (s.len > args_max) return false;
    for (s) |ch| if (ch < 0x20 or ch == 0x7f) return false;
    return true;
}

/// Um executável antes de entrar na lista (do JSON ou do arquivo do cache).
const Pending = struct {
    name: []const u8,
    /// `os_win`/`os_linux` (0 = de outro sistema).
    os: u8,
    args: []const u8 = "",
    launcher: bool = false,
};

/// O `os` da lista do Discord (sem ele, vale em qualquer sistema).
fn osBits(v: []const u8) u8 {
    if (std.mem.eql(u8, v, "win32")) return os_win;
    if (std.mem.eql(u8, v, "linux")) return os_linux;
    return 0;
}

const Builder = struct {
    gpa: Allocator,
    mask: u8,
    text: std.ArrayList(u8) = .empty,
    apps: std.ArrayList(App) = .empty,
    exes: std.ArrayList(Exe) = .empty,

    fn deinit(b: *Builder) void {
        b.text.deinit(b.gpa);
        b.apps.deinit(b.gpa);
        b.exes.deinit(b.gpa);
    }

    fn put(b: *Builder, s: []const u8) !u32 {
        if (b.text.items.len + s.len > std.math.maxInt(u32)) return error.TooBig;
        const off: u32 = @intCast(b.text.items.len);
        try b.text.appendSlice(b.gpa, s);
        return off;
    }

    /// Um jogo e os executáveis dele. Sem nenhum executável que sirva aqui, nem entra.
    fn addApp(b: *Builder, id: u64, raw_name: []const u8, list: []const Pending) !void {
        if (id == 0 or b.apps.items.len >= max_apps) return;
        const name = std.mem.trim(u8, raw_name, " \t");
        if (!validName(name)) return;
        const text_mark = b.text.items.len;
        const exe_mark = b.exes.items.len;
        const index: u32 = @intCast(b.apps.items.len);
        for (list) |p| {
            if (p.launcher or p.os & b.mask == 0) continue;
            var kb: [key_max]u8 = undefined;
            const k = normalize(&kb, p.name) orelse continue;
            const args = std.mem.trim(u8, p.args, " \t");
            if (!validArgs(args)) continue;
            // O mesmo executável duas vezes (um por sistema): vira um só.
            var dup = false;
            for (b.exes.items[exe_mark..]) |*e| if (std.mem.eql(u8, b.text.items[e.key_off..][0..e.key_len], k) and std.mem.eql(u8, b.text.items[e.args_off..][0..e.args_len], args)) {
                e.os |= p.os;
                dup = true;
            };
            if (dup) continue;
            const base = if (std.mem.lastIndexOfScalar(u8, k, '/')) |s| s + 1 else 0;
            const key_off = try b.put(k);
            const args_off = if (args.len > 0) try b.put(args) else 0;
            try b.exes.append(b.gpa, .{ .key_off = key_off, .args_off = args_off, .app = index, .key_len = @intCast(k.len), .base = @intCast(base), .args_len = @intCast(args.len), .os = p.os & b.mask });
        }
        if (b.exes.items.len == exe_mark) {
            b.text.shrinkRetainingCapacity(text_mark);
            return;
        }
        const name_off = try b.put(name);
        try b.apps.append(b.gpa, .{ .id = id, .name_off = name_off, .name_len = @intCast(name.len) });
    }

    fn finish(b: *Builder) !Catalog {
        if (b.apps.items.len == 0) return error.Empty;
        const text = b.text.items;
        const ByKey = struct {
            t: []const u8,
            fn less(ctx: @This(), x: Exe, y: Exe) bool {
                return switch (std.mem.order(u8, ctx.t[x.key_off..][0..x.key_len], ctx.t[y.key_off..][0..y.key_len])) {
                    .lt => true,
                    .gt => false,
                    .eq => x.app < y.app,
                };
            }
        };
        std.mem.sort(Exe, b.exes.items, ByKey{ .t = text }, ByKey.less);
        const by_base = try b.gpa.alloc(u32, b.exes.items.len);
        errdefer b.gpa.free(by_base);
        for (by_base, 0..) |*x, i| x.* = @intCast(i);
        const ByBase = struct {
            t: []const u8,
            exes: []const Exe,
            fn less(ctx: @This(), x: u32, y: u32) bool {
                const ex = ctx.exes[x];
                const ey = ctx.exes[y];
                const bx = ctx.t[ex.key_off..][0..ex.key_len][ex.base..];
                const by = ctx.t[ey.key_off..][0..ey.key_len][ey.base..];
                return switch (std.mem.order(u8, bx, by)) {
                    .lt => true,
                    .gt => false,
                    .eq => x < y,
                };
            }
        };
        std.mem.sort(u32, by_base, ByBase{ .t = text, .exes = b.exes.items }, ByBase.less);
        const exes = try b.exes.toOwnedSlice(b.gpa);
        errdefer b.gpa.free(exes);
        const apps = try b.apps.toOwnedSlice(b.gpa);
        errdefer b.gpa.free(apps);
        const owned_text = try b.text.toOwnedSlice(b.gpa);
        return .{ .text = owned_text, .apps = apps, .exes = exes, .by_base = by_base };
    }
};

// --- A resposta do Discord -----------------------------------------------------------

const Scanner = std.json.Scanner;

/// Um texto, ou null (e pula o valor) se ele vier de outro tipo.
fn readStr(sc: *Scanner, a: Allocator) !?[]const u8 {
    if (try sc.peekNextTokenType() != .string) {
        try sc.skipValue();
        return null;
    }
    return switch (try sc.nextAlloc(a, .alloc_if_needed)) {
        .string => |s| s,
        .allocated_string => |s| s,
        else => error.SyntaxError,
    };
}

/// Um texto que pode faltar: null ou ausente é `none`, outro tipo é `bad`.
const Opt = union(enum) { none, str: []const u8, bad };

fn readOpt(sc: *Scanner, a: Allocator) !Opt {
    switch (try sc.peekNextTokenType()) {
        .null => {
            _ = try sc.next();
            return .none;
        },
        .string => return .{ .str = (try readStr(sc, a)).? },
        else => {
            try sc.skipValue();
            return .bad;
        },
    }
}

fn readBool(sc: *Scanner) !?bool {
    switch (try sc.peekNextTokenType()) {
        .true, .false => return try sc.next() == .true,
        else => {
            try sc.skipValue();
            return null;
        },
    }
}

/// O id vem como texto (snowflake); um número também serve.
fn readId(sc: *Scanner, a: Allocator) !u64 {
    switch (try sc.peekNextTokenType()) {
        .string, .number => {},
        else => {
            try sc.skipValue();
            return 0;
        },
    }
    const s = switch (try sc.nextAlloc(a, .alloc_if_needed)) {
        .string, .number => |s| s,
        .allocated_string, .allocated_number => |s| s,
        else => return error.SyntaxError,
    };
    return std.fmt.parseInt(u64, s, 10) catch 0;
}

/// A próxima chave do objeto, ou null no fim dele.
fn readKey(sc: *Scanner, a: Allocator) !?[]const u8 {
    return switch (try sc.nextAlloc(a, .alloc_if_needed)) {
        .string => |s| s,
        .allocated_string => |s| s,
        .object_end => null,
        else => error.SyntaxError,
    };
}

fn readExes(sc: *Scanner, a: Allocator, out: *[max_exes_per_app]Pending) !usize {
    if (try sc.peekNextTokenType() != .array_begin) {
        try sc.skipValue();
        return 0;
    }
    _ = try sc.next();
    var n: usize = 0;
    while (true) {
        switch (try sc.peekNextTokenType()) {
            .array_end => {
                _ = try sc.next();
                return n;
            },
            .object_begin => {},
            else => {
                try sc.skipValue();
                continue;
            },
        }
        _ = try sc.next();
        var p: Pending = .{ .name = "", .os = 0 };
        var os: Opt = .none;
        while (try readKey(sc, a)) |k| {
            if (std.mem.eql(u8, k, "name")) {
                p.name = try readStr(sc, a) orelse "";
            } else if (std.mem.eql(u8, k, "os")) {
                os = try readOpt(sc, a);
            } else if (std.mem.eql(u8, k, "is_launcher")) {
                p.launcher = try readBool(sc) orelse false;
            } else if (std.mem.eql(u8, k, "arguments")) {
                p.args = switch (try readOpt(sc, a)) {
                    .none => "",
                    .str => |s| s,
                    // Um pedaço da linha de comando que não dá para ler não deixa
                    // adivinhar: o executável fica de fora (o controle não passa).
                    .bad => "\x00",
                };
            } else try sc.skipValue();
        }
        p.os = switch (os) {
            .none => os_win | os_linux,
            .str => |s| osBits(s),
            .bad => 0,
        };
        if (p.name.len > 0 and n < out.len) {
            out[n] = p;
            n += 1;
        }
    }
}

/// A lista de GET /applications/detectable, só com o que serve em `os`.
pub fn parseJson(gpa: Allocator, body: []const u8, os: jogos.Os) !Catalog {
    if (body.len > max_body) return error.TooBig;
    var b: Builder = .{ .gpa = gpa, .mask = osMask(os) };
    defer b.deinit();
    var sc = Scanner.initCompleteInput(gpa, body);
    defer sc.deinit();
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    if (try sc.next() != .array_begin) return error.SyntaxError;
    var pend: [max_exes_per_app]Pending = undefined;
    while (true) {
        _ = arena.reset(.retain_capacity);
        const a = arena.allocator();
        switch (try sc.peekNextTokenType()) {
            .array_end => break,
            .object_begin => {},
            else => {
                try sc.skipValue();
                continue;
            },
        }
        _ = try sc.next();
        var id: u64 = 0;
        var name: []const u8 = "";
        var n: usize = 0;
        while (try readKey(&sc, a)) |k| {
            if (std.mem.eql(u8, k, "id")) {
                id = try readId(&sc, a);
            } else if (std.mem.eql(u8, k, "name")) {
                name = try readStr(&sc, a) orelse "";
            } else if (std.mem.eql(u8, k, "executables")) {
                n = try readExes(&sc, a, &pend);
            } else try sc.skipValue();
        }
        try b.addApp(id, name, pend[0..n]);
    }
    return b.finish();
}

// --- O arquivo do cache --------------------------------------------------------------

const cache_head = "larpercord detectaveis 1\n";

/// A lista reduzida em texto, para o disco: uma linha por jogo e uma por
/// executável logo embaixo (`A\t<id>\t<nome>`, `E\t<os>\t<chave>\t<pedaço da linha
/// de comando>`). Bem menor que a resposta do Discord e lida sem JSON.
pub fn writeCache(cat: *const Catalog, gpa: Allocator, out: *std.ArrayList(u8)) !void {
    // Os executáveis de cada jogo juntos: em ordem de jogo.
    const order = try gpa.alloc(u32, cat.exes.len);
    defer gpa.free(order);
    for (order, 0..) |*x, i| x.* = @intCast(i);
    const ByApp = struct {
        exes: []const Exe,
        fn less(ctx: @This(), x: u32, y: u32) bool {
            const ax = ctx.exes[x].app;
            const ay = ctx.exes[y].app;
            return if (ax != ay) ax < ay else x < y;
        }
    };
    std.mem.sort(u32, order, ByApp{ .exes = cat.exes }, ByApp.less);
    try out.appendSlice(gpa, cache_head);
    var last: ?u32 = null;
    for (order) |i| {
        const e = cat.exes[i];
        if (last == null or last.? != e.app) {
            last = e.app;
            try out.print(gpa, "A\t{d}\t{s}\n", .{ cat.apps[e.app].id, cat.appName(e.app) });
        }
        try out.print(gpa, "E\t{d}\t{s}\t{s}\n", .{ e.os, cat.key(e), cat.argsOf(e) });
    }
}

/// O arquivo do cache de volta, conferido como uma resposta nova.
pub fn readCache(gpa: Allocator, data: []const u8, os: jogos.Os) !Catalog {
    if (data.len > max_body or !std.mem.startsWith(u8, data, cache_head)) return error.SyntaxError;
    var b: Builder = .{ .gpa = gpa, .mask = osMask(os) };
    defer b.deinit();
    var pend: [max_exes_per_app]Pending = undefined;
    var n: usize = 0;
    var id: u64 = 0;
    var name: []const u8 = "";
    var lines = std.mem.splitScalar(u8, data[cache_head.len..], '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        var f = std.mem.splitScalar(u8, line, '\t');
        const kind = f.next() orelse continue;
        if (std.mem.eql(u8, kind, "A")) {
            try b.addApp(id, name, pend[0..n]);
            id = std.fmt.parseInt(u64, f.next() orelse "", 10) catch 0;
            name = f.next() orelse "";
            n = 0;
        } else if (std.mem.eql(u8, kind, "E")) {
            const bits = std.fmt.parseInt(u8, f.next() orelse "", 10) catch 0;
            const k = f.next() orelse continue;
            const args = f.next() orelse "";
            if (n < pend.len) {
                pend[n] = .{ .name = k, .os = bits, .args = args };
                n += 1;
            }
        } else return error.SyntaxError;
    }
    try b.addApp(id, name, pend[0..n]);
    return b.finish();
}

/// Quando a lista veio e com que ETag (o pedido seguinte pergunta se mudou).
pub const Meta = struct {
    etag_buf: [200]u8 = undefined,
    etag_len: u8 = 0,
    /// ms Unix da última vez que o Discord respondeu (lista nova ou "não mudou").
    fetched_ms: i64 = 0,

    pub fn etag(m: *const Meta) []const u8 {
        return m.etag_buf[0..m.etag_len];
    }

    pub fn setEtag(m: *Meta, s: []const u8) void {
        const t = std.mem.trim(u8, s, " \t\r\n");
        // Comprida ou com quebra de linha: melhor sem ETag (baixa a lista inteira).
        if (t.len > m.etag_buf.len or std.mem.indexOfAny(u8, t, "\r\n\t") != null) {
            m.etag_len = 0;
            return;
        }
        @memcpy(m.etag_buf[0..t.len], t);
        m.etag_len = @intCast(t.len);
    }

    /// `<ms>\t<etag>\n`
    pub fn write(m: *const Meta, buf: []u8) []const u8 {
        return std.fmt.bufPrint(buf, "{d}\t{s}\n", .{ m.fetched_ms, m.etag() }) catch "";
    }

    pub fn parse(data: []const u8) Meta {
        var m: Meta = .{};
        const line = std.mem.trimEnd(u8, data[0 .. std.mem.indexOfScalar(u8, data, '\n') orelse data.len], "\r");
        var f = std.mem.splitScalar(u8, line, '\t');
        m.fetched_ms = std.fmt.parseInt(i64, f.next() orelse "", 10) catch 0;
        m.setEtag(f.next() orelse "");
        return m;
    }
};

/// A lista muda devagar: no máximo uma pergunta por dia ao Discord.
pub const refresh_ms: i64 = 24 * 60 * 60 * 1000;
/// Depois de uma falha, a próxima tentativa.
pub const retry_ms: i64 = 60 * 60 * 1000;

/// Hora de perguntar de novo? (O relógio que voltou para trás também conta.)
pub fn stale(m: Meta, now_ms: i64) bool {
    return m.fetched_ms == 0 or now_ms - m.fetched_ms >= refresh_ms or m.fetched_ms > now_ms + retry_ms;
}

/// Qual jogo da lista do Discord mostrar entre os processos abertos. Um processo que
/// é de um jogo da lista da pessoa (ligado ou não) fica de fora: ela já decidiu sobre
/// ele. O jogo de antes, se continua aberto, continua (dois jogos abertos não ficam
/// trocando a cada varredura).
pub fn pick(cat: *const Catalog, procs: []const jogos.Proc, mine: []const jogos.Entry, prev_app: u64, os: jogos.Os) ?u32 {
    var first: ?u32 = null;
    for (procs) |p| {
        var claimed = false;
        for (mine) |*e| if (jogos.matches(e, p, os)) {
            claimed = true;
        };
        if (claimed) continue;
        const a = cat.findProc(p, os) orelse continue;
        if (prev_app != 0 and cat.apps[a].id == prev_app) return a;
        if (first == null) first = a;
    }
    return first;
}

// --- Testes -----------------------------------------------------------------------

const testing = std.testing;

const sample =
    \\[
    \\ {"id":"1158877933042143272","name":"Counter-Strike 2","aliases":[],"hook":true,
    \\  "executables":[{"is_launcher":false,"name":"win64/cs2.exe","os":"win32"},
    \\                 {"is_launcher":false,"name":"linuxsteamrt64/cs2","os":"linux"},
    \\                 {"is_launcher":false,"name":"cs2.app","os":"darwin"}],
    \\  "overlay":true,"themes":["Shooter"]},
    \\ {"id":"7","name":"Total War: A","executables":[{"name":"total war a/launcher.exe","os":"win32"}]},
    \\ {"id":"8","name":"Total War: B","executables":[{"name":"total war b/launcher.exe","os":"win32"},
    \\                 {"name":"twb_launcher.exe","os":"win32","is_launcher":true}]},
    \\ {"id":"9","name":"Minecraft","executables":[{"name":"javaw.exe","os":"win32","arguments":"net.minecraft.client.main.Main"},
    \\                 {"name":"minecraft.exe","os":"win32"},{"name":">MinecraftLauncher.exe","os":"win32","is_launcher":true}]},
    \\ {"id":"10","name":"Só no Mac","executables":[{"name":"mac.app","os":"darwin"}]},
    \\ {"id":"11","name":"Sem executável"},
    \\ {"id":"12","name":"Dota 2","executables":[{"name":"win64\\dota2.exe","os":"win32"},{"name":"dota2.exe","os":"win32"},{"name":"WIN64/dota2.exe","os":"win32"},
    \\                 {"name":"\u0064ota2/linux64/dota2","os":"linux"}],"extra":{"deep":[1,{"x":null}]}},
    \\ {"id":13,"name":"Número no id","executables":[{"name":"numerico.exe"}]},
    \\ {"id":"14","name":"Q","executables":[{"name":"curto.exe"}]},
    \\ {"id":"15","name":"Nome\u0007ruim","executables":[{"name":"ruim.exe"}]},
    \\ {"id":"16","name":"Tipos errados","executables":[{"name":42,"os":"win32"},{"name":"certo.exe","is_launcher":"talvez","os":null}]},
    \\ "não é objeto",
    \\ {"id":"17","name":"Java genérico","executables":[{"name":"javaw.exe","os":"win32"}]}
    \\]
;

test "lista do Discord: só o que serve aqui, sem os inicializadores e sem o que não dá para ler" {
    var win = try parseJson(testing.allocator, sample, .windows);
    defer win.deinit(testing.allocator);
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(testing.allocator);
    for (0..win.apps.len) |i| try names.append(testing.allocator, win.appName(@intCast(i)));
    // Fora: só no Mac, sem executável, nome curto, nome com controle.
    const want = [_][]const u8{ "Counter-Strike 2", "Total War: A", "Total War: B", "Minecraft", "Dota 2", "Número no id", "Tipos errados", "Java genérico" };
    try testing.expectEqual(want.len, names.items.len);
    for (want, names.items) |w, got| try testing.expectEqualStrings(w, got);
    try testing.expectEqual(@as(u64, 13), win.apps[5].id);
    // No Windows, o do Linux não entra; o inicializador também não.
    try testing.expect(win.hasBase("CS2.EXE"));
    try testing.expect(!win.hasBase("cs2"));
    try testing.expect(!win.hasBase("twb_launcher.exe"));
    try testing.expect(!win.hasBase("minecraftlauncher.exe"));
    // "os":null e um is_launcher estranho: vale em qualquer sistema, não é inicializador.
    try testing.expect(win.hasBase("certo.exe"));
    try testing.expect(win.needsArgs("javaw.exe") and !win.needsArgs("minecraft.exe"));

    // No Linux, os do Windows ficam (Wine e Proton) e os do Linux também.
    var lin = try parseJson(testing.allocator, sample, .linux);
    defer lin.deinit(testing.allocator);
    try testing.expect(lin.hasBase("cs2") and lin.hasBase("cs2.exe") and lin.hasBase("dota2"));
    // O mesmo executável duas vezes no mesmo jogo vira um só ("win64\dota2.exe" e "WIN64/dota2.exe").
    var dota: usize = 0;
    for (lin.exes) |e| if (std.mem.endsWith(u8, lin.key(e), "dota2.exe")) {
        dota += 1;
    };
    try testing.expectEqual(@as(usize, 2), dota);

    // Respostas que não são a lista.
    try testing.expectError(error.Empty, parseJson(testing.allocator, "[]", .linux));
    try testing.expectError(error.SyntaxError, parseJson(testing.allocator, "{}", .linux));
    try testing.expect(std.meta.isError(parseJson(testing.allocator, "[{\"id\":\"1\",", .linux)));
}

test "achar o jogo pelo caminho: o pedaço mais comprido, e nunca um palpite" {
    var cat = try parseJson(testing.allocator, sample, .windows);
    defer cat.deinit(testing.allocator);
    const name = struct {
        fn f(c: *const Catalog, path: []const u8, args: []const u8) ?[]const u8 {
            return if (c.find(path, args, .windows)) |a| c.appName(a) else null;
        }
    }.f;
    try testing.expectEqualStrings("Counter-Strike 2", name(&cat, "C:\\Steam\\steamapps\\common\\Counter-Strike Global Offensive\\game\\bin\\win64\\cs2.exe", "").?);
    try testing.expectEqualStrings("Counter-Strike 2", name(&cat, "D:/Jogos//CS/WIN64/CS2.EXE/", "").?);
    // O mesmo arquivo em outra pasta é outro programa.
    try testing.expect(name(&cat, "C:\\Tools\\cs2.exe", "") == null);
    // Só o nome (o Windows não deixou ler o caminho): vale se for de um jogo só.
    try testing.expectEqualStrings("Counter-Strike 2", name(&cat, "cs2.exe", "").?);
    // "launcher.exe" de dois jogos: pelo nome sozinho, nenhum; pelo caminho, o certo.
    try testing.expect(name(&cat, "launcher.exe", "") == null);
    try testing.expectEqualStrings("Total War: B", name(&cat, "C:\\Games\\Total War B\\launcher.exe", "").?);
    try testing.expect(name(&cat, "C:\\Games\\Outro\\launcher.exe", "") == null);
    // O pedaço da linha de comando: com ele, o Minecraft; sem, o Java genérico.
    try testing.expectEqualStrings("Minecraft", name(&cat, "C:\\Java\\bin\\javaw.exe", "-Xmx2G net.minecraft.client.main.Main --username x").?);
    try testing.expectEqualStrings("Java genérico", name(&cat, "C:\\Java\\bin\\javaw.exe", "-jar ferramenta.jar").?);
    try testing.expectEqualStrings("Java genérico", name(&cat, "javaw.exe", "").?);
    try testing.expectEqualStrings("Minecraft", name(&cat, "javaw.exe", "NET.MINECRAFT.CLIENT.MAIN.MAIN").?);
    // Nada a ver, vazio, só barras.
    try testing.expect(name(&cat, "/usr/bin/bash", "") == null);
    try testing.expect(name(&cat, "", "") == null);
    try testing.expect(name(&cat, "////", "") == null);
    // Caminho enorme: o fim é o que vale.
    var long: [3000]u8 = undefined;
    @memset(&long, 'x');
    const tail = "\\win64\\cs2.exe";
    @memcpy(long[long.len - tail.len ..], tail);
    long[100] = '\\';
    try testing.expectEqualStrings("Counter-Strike 2", name(&cat, &long, "").?);
}

test "um pedaço que dois jogos reclamam não cai para um mais curto" {
    const body =
        \\[{"id":"1","name":"Primeiro","executables":[{"name":"x/game.exe"}]},
        \\ {"id":"2","name":"Segundo","executables":[{"name":"x/game.exe"}]},
        \\ {"id":"3","name":"Terceiro","executables":[{"name":"game.exe"}]},
        \\ {"id":"4","name":"Dois caminhos","executables":[{"name":"um/shared.exe"},{"name":"dois/shared.exe"}]}]
    ;
    var cat = try parseJson(testing.allocator, body, .linux);
    defer cat.deinit(testing.allocator);
    try testing.expect(cat.find("C:\\Games\\x\\game.exe", "", .windows) == null);
    try testing.expectEqualStrings("Terceiro", cat.appName(cat.find("C:\\Games\\Terceiro\\game.exe", "", .windows).?));
    // Pelo nome sozinho, três jogos têm "game.exe".
    try testing.expect(cat.find("game.exe", "", .windows) == null);
    // Um jogo com dois caminhos para o mesmo arquivo não é ambíguo.
    try testing.expectEqualStrings("Dois caminhos", cat.appName(cat.find("shared.exe", "", .windows).?));
}

test "Proton no Linux: o .exe pelo caminho de lá; o executável do Linux também" {
    var cat = try parseJson(testing.allocator, sample, .linux);
    defer cat.deinit(testing.allocator);
    try testing.expectEqualStrings("Counter-Strike 2", cat.appName(cat.find("/home/u/.steam/steam/steamapps/common/Counter-Strike Global Offensive/game/bin/win64/cs2.exe", "", .linux).?));
    try testing.expectEqualStrings("Counter-Strike 2", cat.appName(cat.find("/home/u/.steam/steam/steamapps/common/Counter-Strike Global Offensive/game/bin/linuxsteamrt64/cs2", "", .linux).?));
    try testing.expectEqualStrings("Dota 2", cat.appName(cat.find("/home/u/.steam/steam/steamapps/common/dota 2 beta/game/dota2/linux64/dota2", "", .linux).?));
    // No Windows, o executável do Linux nem foi guardado.
    var win = try parseJson(testing.allocator, sample, .windows);
    defer win.deinit(testing.allocator);
    try testing.expect(win.find("/x/linuxsteamrt64/cs2", "", .linux) == null);
}

test "o cache em disco volta igual, e um arquivo estragado não passa" {
    var cat = try parseJson(testing.allocator, sample, .linux);
    defer cat.deinit(testing.allocator);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    try writeCache(&cat, testing.allocator, &out);
    var back = try readCache(testing.allocator, out.items, .linux);
    defer back.deinit(testing.allocator);
    try testing.expectEqual(cat.apps.len, back.apps.len);
    try testing.expectEqual(cat.exes.len, back.exes.len);
    for (cat.apps, back.apps, 0..) |a, b, i| {
        try testing.expectEqual(a.id, b.id);
        try testing.expectEqualStrings(cat.appName(@intCast(i)), back.appName(@intCast(i)));
    }
    for (cat.exes, back.exes) |a, b| {
        try testing.expectEqualStrings(cat.key(a), back.key(b));
        try testing.expectEqualStrings(cat.argsOf(a), back.argsOf(b));
        try testing.expectEqual(a.os, b.os);
        try testing.expectEqual(a.app, b.app);
    }
    try testing.expectEqualStrings("Minecraft", back.appName(back.find("/opt/java/javaw.exe", "net.minecraft.client.main.Main", .linux).?));
    // Lido no Windows, o que é só do Linux sai.
    var win = try readCache(testing.allocator, out.items, .windows);
    defer win.deinit(testing.allocator);
    try testing.expect(!win.hasBase("cs2") and win.hasBase("cs2.exe"));
    // Sem o cabeçalho, outra linha, vazio.
    try testing.expectError(error.SyntaxError, readCache(testing.allocator, out.items[1..], .linux));
    try testing.expectError(error.SyntaxError, readCache(testing.allocator, cache_head ++ "X\t1\n", .linux));
    try testing.expectError(error.Empty, readCache(testing.allocator, cache_head, .linux));
    // A lista do cache tem bem menos que a resposta (que tem bem mais campos que estes).
    try testing.expect(cat.bytes() > 0 and out.items.len < sample.len);
}

test "ETag e hora da lista: vão e voltam, e uma vez por dia no máximo" {
    var m: Meta = .{ .fetched_ms = 1_700_000_000_000 };
    m.setEtag("  W/\"abc123\"\r\n");
    var b: [256]u8 = undefined;
    const back = Meta.parse(m.write(&b));
    try testing.expectEqualStrings("W/\"abc123\"", back.etag());
    try testing.expectEqual(m.fetched_ms, back.fetched_ms);
    try testing.expectEqual(@as(i64, 0), Meta.parse("lixo").fetched_ms);
    var long: [300]u8 = undefined;
    @memset(&long, 'e');
    m.setEtag(&long);
    try testing.expectEqualStrings("", m.etag());
    m.setEtag("a\tb");
    try testing.expectEqualStrings("", m.etag());
    try testing.expect(stale(.{}, 5));
    try testing.expect(!stale(m, m.fetched_ms + refresh_ms - 1));
    try testing.expect(stale(m, m.fetched_ms + refresh_ms));
    // O relógio voltou: pergunta de novo em vez de esperar dias.
    try testing.expect(stale(m, m.fetched_ms - retry_ms - 1));
}

test "entre os abertos: a lista da pessoa decide sobre os dela, o jogo de antes fica" {
    var cat = try parseJson(testing.allocator, sample, .windows);
    defer cat.deinit(testing.allocator);
    const procs = [_]jogos.Proc{
        .{ .name = "explorer.exe", .path = "C:\\Windows\\explorer.exe" },
        .{ .name = "cs2.exe", .path = "C:\\Steam\\game\\bin\\win64\\cs2.exe" },
        .{ .name = "dota2.exe", .path = "C:\\Steam\\dota 2 beta\\game\\bin\\win64\\dota2.exe" },
    };
    try testing.expectEqualStrings("Counter-Strike 2", cat.appName(pick(&cat, &procs, &.{}, 0, .windows).?));
    // O Dota já estava sendo mostrado e continua aberto: continua.
    try testing.expectEqualStrings("Dota 2", cat.appName(pick(&cat, &procs, &.{}, 12, .windows).?));
    // A pessoa tem o cs2.exe na lista dela (desligado): a lista do Discord não o mostra.
    var mine: jogos.Lista = .{};
    _ = mine.add("cs2.exe", "", .windows);
    mine.items[0].on = false;
    try testing.expectEqualStrings("Dota 2", cat.appName(pick(&cat, &procs, mine.slice(), 0, .windows).?));
    try testing.expect(pick(&cat, procs[0..1], &.{}, 0, .windows) == null);
}
