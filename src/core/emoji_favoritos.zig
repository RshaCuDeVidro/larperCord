//! Emojis favoritos da conta, os mesmos do Discord em qualquer aparelho. Ficam em
//! FrecencyUserSettings (GET /users/@me/settings-proto/2, em base64), no campo 5
//! (`favorite_emojis`), uma lista de textos (`FavoriteEmojis.emojis`, campo 1): o ID de
//! um emoji personalizado ou o nome do Unicode (`skull_crossbones`), como os documentos
//! da comunidade descrevem o formato (que não é público).
//!
//! Como os GIFs favoritos (core/gif_favorites.zig): para escrever, só a lista muda; o
//! resto da mensagem sai como entrou, byte a byte, e o PATCH leva só o campo 5. Se alguma
//! parte não dá para ler inteira, nada é escrito.
const std = @import("std");

const favorite_emojis = 5; // FrecencyUserSettings.favorite_emojis
const emojis_list = 1; // FavoriteEmojis.emojis (repeated string)

/// O maior nome que a gente grava (um ID tem até 20 dígitos; um nome, bem menos).
pub const max_key = 64;

/// O que a interface pede à rede. `key` alocado com o c_allocator; quem executa libera.
pub const Cmd = union(enum) {
    /// Lê a lista (o seletor de emoji abriu pela primeira vez).
    fetch: u32,
    /// Liga ou desliga uma estrela: lê as configurações de novo, muda só a lista e grava.
    set: struct { req: u32, key: []const u8, add: bool },
};

/// A lista como está na conta, para o pedido `req`. Alocada com o c_allocator (os
/// nomes também); quem recebe libera com `freeLista`. `ok` falso: não deu para ler.
pub const Lista = struct { req: u32, ok: bool = true, keys: []const []const u8 = &.{} };

pub fn freeCmd(gpa: std.mem.Allocator, cmd: Cmd) void {
    switch (cmd) {
        .set => |s| gpa.free(s.key),
        .fetch => {},
    }
}

pub fn freeLista(gpa: std.mem.Allocator, l: Lista) void {
    for (l.keys) |k| gpa.free(k);
    if (l.keys.len > 0) gpa.free(l.keys);
}

/// O pedido de `cmd` (para a resposta de um comando que não vai sair).
pub fn reqOf(cmd: Cmd) u32 {
    return switch (cmd) {
        .fetch => |r| r,
        .set => |s| s.req,
    };
}

/// Os nomes de `data` copiados (para mandar à interface). Erro de leitura: `ok` falso.
pub fn listaOf(gpa: std.mem.Allocator, req: u32, data: []const u8) Lista {
    const keys = parse(gpa, data) catch return .{ .req = req, .ok = false };
    defer gpa.free(keys);
    const out = gpa.alloc([]const u8, keys.len) catch return .{ .req = req, .ok = false };
    var n: usize = 0;
    for (keys) |k| {
        out[n] = gpa.dupe(u8, k) catch {
            freeLista(gpa, .{ .req = req, .keys = out[0..n] });
            return .{ .req = req, .ok = false };
        };
        n += 1;
    }
    if (n == 0) {
        gpa.free(out);
        return .{ .req = req };
    }
    return .{ .req = req, .keys = out };
}

const Field = struct {
    num: u64,
    wire: u3,
    bytes: []const u8 = "",
    /// Onde o campo começa (a etiqueta), onde a etiqueta termina e onde ele acaba.
    start: usize = 0,
    tag_end: usize = 0,
    end: usize = 0,
};

/// Dados malformados terminam a leitura: o resto não dá para confiar.
const Reader = struct {
    data: []const u8,
    pos: usize = 0,

    fn varint(r: *Reader) ?u64 {
        var out: u64 = 0;
        var i: usize = 0;
        while (i < 10) : (i += 1) {
            if (r.pos >= r.data.len) return null;
            const b = r.data[r.pos];
            r.pos += 1;
            out |= @as(u64, b & 0x7f) << @intCast(i * 7);
            if (b & 0x80 == 0) return out;
        }
        return null;
    }

    fn skip(r: *Reader, n: u64) ?[]const u8 {
        if (n > r.data.len - r.pos) return null;
        const start = r.pos;
        r.pos += @intCast(n);
        return r.data[start..r.pos];
    }

    fn next(r: *Reader) error{Malformed}!?Field {
        if (r.pos >= r.data.len) return null;
        const start = r.pos;
        const tag = r.varint() orelse return error.Malformed;
        const num = tag >> 3;
        if (num == 0) return error.Malformed;
        var f: Field = .{ .num = num, .wire = @truncate(tag), .start = start, .tag_end = r.pos };
        switch (f.wire) {
            0 => _ = r.varint() orelse return error.Malformed,
            1 => _ = r.skip(8) orelse return error.Malformed,
            2 => f.bytes = r.skip(r.varint() orelse return error.Malformed) orelse return error.Malformed,
            5 => _ = r.skip(4) orelse return error.Malformed,
            else => return error.Malformed,
        }
        f.end = r.pos;
        return f;
    }
};

/// Um nome que dá para gravar: não vazio, curto e sem caracteres de controle.
pub fn validKey(key: []const u8) bool {
    if (key.len == 0 or key.len > max_key) return false;
    for (key) |ch| if (ch < 0x20 or ch == 0x7f) return false;
    return std.unicode.utf8ValidateSlice(key);
}

/// Os favoritos, na ordem em que estão na conta (os mais antigos primeiro). As fatias
/// apontam para `data`. Repetidos aparecem uma vez só.
pub fn parse(gpa: std.mem.Allocator, data: []const u8) ![][]const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    errdefer out.deinit(gpa);
    var top: Reader = .{ .data = data };
    while (try top.next()) |f| {
        if (f.num != favorite_emojis) continue;
        if (f.wire != 2) return error.Malformed;
        var fav: Reader = .{ .data = f.bytes };
        while (try fav.next()) |ef| {
            if (ef.num != emojis_list) continue;
            if (ef.wire != 2) return error.Malformed;
            if (!validKey(ef.bytes)) continue;
            for (out.items) |k| {
                if (std.mem.eql(u8, k, ef.bytes)) break;
            } else try out.append(gpa, ef.bytes);
        }
    }
    return out.toOwnedSlice(gpa);
}

pub const Change = union(enum) { add: []const u8, remove: []const u8 };

pub const EditError = error{ Malformed, BadKey, OutOfMemory };

fn putVarint(out: *std.ArrayList(u8), gpa: std.mem.Allocator, value: u64) !void {
    var x = value;
    while (x >= 0x80) : (x >>= 7) try out.append(gpa, @as(u8, @truncate(x)) | 0x80);
    try out.append(gpa, @truncate(x));
}

fn putBytes(out: *std.ArrayList(u8), gpa: std.mem.Allocator, num: u64, data: []const u8) !void {
    try putVarint(out, gpa, num << 3 | 2);
    try putVarint(out, gpa, data.len);
    try out.appendSlice(gpa, data);
}

/// Confere a mensagem inteira e diz se `key` está entre os favoritos e quantos campos 5 há.
fn scan(data: []const u8, key: []const u8) error{Malformed}!struct { found: bool, fields: usize } {
    var found = false;
    var fields: usize = 0;
    var top: Reader = .{ .data = data };
    while (try top.next()) |f| {
        if (f.num != favorite_emojis) continue;
        if (f.wire != 2) return error.Malformed;
        fields += 1;
        var fav: Reader = .{ .data = f.bytes };
        while (try fav.next()) |ef| {
            if (ef.num != emojis_list) continue;
            if (ef.wire != 2) return error.Malformed;
            if (std.mem.eql(u8, ef.bytes, key)) found = true;
        }
    }
    return .{ .found = found, .fields = fields };
}

/// A mensagem com o favorito no fim da lista (`add`) ou sem ele (`remove`, todas as
/// cópias). Fora da lista, tudo sai exatamente como entrou, no mesmo lugar; dentro dela,
/// os outros campos também. null = já estava assim (nada a gravar).
pub fn edit(gpa: std.mem.Allocator, data: []const u8, change: Change) EditError!?[]u8 {
    const key = switch (change) {
        .add, .remove => |k| k,
    };
    if (!validKey(key)) return error.BadKey;
    const info = try scan(data, key);
    switch (change) {
        .add => if (info.found) return null,
        .remove => if (!info.found) return null,
    }
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.ensureTotalCapacity(gpa, data.len + key.len + 8);
    var inner: std.ArrayList(u8) = .empty;
    defer inner.deinit(gpa);
    var seen: usize = 0;
    var top: Reader = .{ .data = data };
    while (try top.next()) |f| {
        if (f.num != favorite_emojis) {
            try out.appendSlice(gpa, data[f.start..f.end]);
            continue;
        }
        seen += 1;
        inner.clearRetainingCapacity();
        var fav: Reader = .{ .data = f.bytes };
        while (try fav.next()) |ef| {
            if (change == .remove and ef.num == emojis_list and std.mem.eql(u8, ef.bytes, key)) continue;
            try inner.appendSlice(gpa, f.bytes[ef.start..ef.end]);
        }
        // O novo vai no último campo 5 (o protobuf junta todos, na ordem).
        if (change == .add and seen == info.fields) try putBytes(&inner, gpa, emojis_list, key);
        try out.appendSlice(gpa, data[f.start..f.tag_end]);
        try putVarint(&out, gpa, inner.items.len);
        try out.appendSlice(gpa, inner.items);
    }
    if (change == .add and info.fields == 0) {
        try putBytes(&inner, gpa, emojis_list, key);
        try putBytes(&out, gpa, favorite_emojis, inner.items);
    }
    return try out.toOwnedSlice(gpa);
}

/// Várias estrelas seguidas, na ordem dos cliques; null = no fim nada mudou. Um nome
/// que não dá para gravar fica de fora sem estragar os outros.
pub fn editAll(gpa: std.mem.Allocator, data: []const u8, changes: []const Change) EditError!?[]u8 {
    var cur: ?[]u8 = null;
    errdefer if (cur) |x| gpa.free(x);
    for (changes) |ch| {
        const out = edit(gpa, cur orelse data, ch) catch |e| switch (e) {
            error.BadKey => continue,
            else => return e,
        } orelse continue;
        if (cur) |x| gpa.free(x);
        cur = out;
    }
    const out = cur orelse return null;
    if (std.mem.eql(u8, out, data)) {
        gpa.free(out);
        return null;
    }
    return out;
}

/// `{"settings":"<só o campo 5>","required_data_version":N}`: o Discord troca só os
/// campos de cima que vierem, e com a versão lida recusa (`out_of_date`) se outro
/// aparelho gravou no meio. Vazio também vai (tirar o último favorito).
pub fn patchBody(gpa: std.mem.Allocator, edited: []const u8, version: ?u32) error{ Malformed, OutOfMemory }![]u8 {
    var inner: std.ArrayList(u8) = .empty;
    defer inner.deinit(gpa);
    var top: Reader = .{ .data = edited };
    while (try top.next()) |f| if (f.num == favorite_emojis) {
        if (f.wire != 2) return error.Malformed;
        try inner.appendSlice(gpa, f.bytes);
    };
    var only: std.ArrayList(u8) = .empty;
    defer only.deinit(gpa);
    try putBytes(&only, gpa, favorite_emojis, inner.items);
    const enc = std.base64.standard.Encoder;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "{\"settings\":\"");
    const at = out.items.len;
    try out.resize(gpa, at + enc.calcSize(only.items.len));
    _ = enc.encode(out.items[at..], only.items);
    try out.append(gpa, '"');
    if (version) |v| try out.print(gpa, ",\"required_data_version\":{d}", .{v});
    try out.append(gpa, '}');
    return out.toOwnedSlice(gpa);
}

// --- Testes ------------------------------------------------------------------------------

const tt = std.testing;

fn str(comptime num: u8, comptime s: []const u8) []const u8 {
    return [_]u8{ num << 3 | 2, s.len } ++ s;
}

// Os favoritos com um campo desconhecido no meio; antes e depois, campos de outros tipos.
const sample_favs = str(1, "skull_crossbones") ++ "\x10\x01" ++ str(1, "123456789012345678");
const sample_head = "\x0a\x04\x08\x02\x10\x01" ++ "\x12\x02\x0a\x00";
const sample_tail = "\x32\x03\x0a\x01x" ++ "\xa2\x06\x02\x08\x01";
const sample = sample_head ++ [_]u8{ 5 << 3 | 2, sample_favs.len } ++ sample_favs ++ sample_tail;

test "emoji favorito: lê a lista na ordem, sem repetir, pulando o resto" {
    const got = try parse(tt.allocator, comptime sample ++ [_]u8{ 5 << 3 | 2, 18 } ++ str(1, "skull_crossbones"));
    defer tt.allocator.free(got);
    try tt.expectEqual(@as(usize, 2), got.len);
    try tt.expectEqualStrings("skull_crossbones", got[0]);
    try tt.expectEqualStrings("123456789012345678", got[1]);
    const none = try parse(tt.allocator, "");
    defer tt.allocator.free(none);
    try tt.expectEqual(@as(usize, 0), none.len);
    // Cortado ou com o tipo errado: erro, sem ler fora.
    try tt.expectError(error.Malformed, parse(tt.allocator, "\x2a\x05\x0a\x09ab"));
    try tt.expectError(error.Malformed, parse(tt.allocator, "\x28\x01"));
    try tt.expectError(error.Malformed, parse(tt.allocator, "\x2a"));
}

test "emoji favorito: pôr e tirar mexe só na lista, o resto fica igual byte a byte" {
    const gpa = tt.allocator;
    const added = (try edit(gpa, sample, .{ .add = "fire" })).?;
    defer gpa.free(added);
    try tt.expect(std.mem.startsWith(u8, added, sample_head));
    try tt.expect(std.mem.endsWith(u8, added, sample_tail));
    const got = try parse(gpa, added);
    defer gpa.free(got);
    try tt.expectEqual(@as(usize, 3), got.len);
    try tt.expectEqualStrings("fire", got[2]);
    // O campo desconhecido de dentro continua lá.
    try tt.expect(std.mem.indexOf(u8, added, comptime "\x10\x01" ++ str(1, "123456789012345678")) != null);
    // De novo: já está, nada a gravar.
    try tt.expectEqual(null, try edit(gpa, added, .{ .add = "fire" }));
    // Tirar volta exatamente ao começo.
    const back = (try edit(gpa, added, .{ .remove = "fire" })).?;
    defer gpa.free(back);
    try tt.expectEqualSlices(u8, sample, back);
    try tt.expectEqual(null, try edit(gpa, sample, .{ .remove = "fire" }));
    // Sem a lista ainda: o campo novo vai no fim.
    const fresh = (try edit(gpa, sample_head, .{ .add = "joy" })).?;
    defer gpa.free(fresh);
    try tt.expectEqualSlices(u8, sample_head, fresh[0..sample_head.len]);
    const f2 = try parse(gpa, fresh);
    defer gpa.free(f2);
    try tt.expectEqual(@as(usize, 1), f2.len);
}

test "emoji favorito: nome ruim ou arquivo torto nunca é escrito" {
    const gpa = tt.allocator;
    try tt.expectError(error.BadKey, edit(gpa, sample, .{ .add = "" }));
    try tt.expectError(error.BadKey, edit(gpa, sample, .{ .add = "a\nb" }));
    const long: [max_key + 1]u8 = @splat('a');
    try tt.expectError(error.BadKey, edit(gpa, sample, .{ .add = &long }));
    // Cortado em qualquer ponto que não seja o fim de um campo do topo: erro.
    var ok: usize = 0;
    for (0..sample.len) |n| {
        if (edit(gpa, sample[0..n], .{ .add = "fire" })) |res| {
            if (res) |o| gpa.free(o);
            ok += 1;
        } else |err| try tt.expectEqual(error.Malformed, err);
    }
    // Só os cortes entre campos: 0, depois de cada um dos 2 de cima, da lista e do 6.
    try tt.expectEqual(@as(usize, 5), ok);
}

test "emoji favorito: o PATCH leva só a lista e a versão" {
    const gpa = tt.allocator;
    const added = (try edit(gpa, sample, .{ .add = "fire" })).?;
    defer gpa.free(added);
    const body = try patchBody(gpa, added, 7);
    defer gpa.free(body);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const v = try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), body, .{});
    try tt.expectEqual(@as(i64, 7), v.object.get("required_data_version").?.integer);
    const b64 = v.object.get("settings").?.string;
    const dec = std.base64.standard.Decoder;
    const sent = try arena.allocator().alloc(u8, try dec.calcSizeForSlice(b64));
    try dec.decode(sent, b64);
    var top: Reader = .{ .data = sent };
    const f = (try top.next()).?;
    try tt.expectEqual(@as(u64, favorite_emojis), f.num);
    try tt.expect((try top.next()) == null);
    const got = try parse(gpa, sent);
    defer gpa.free(got);
    try tt.expectEqual(@as(usize, 3), got.len);
    // Sem nenhum favorito, o campo vai vazio (não some).
    const empty = try patchBody(gpa, sample_head, null);
    defer gpa.free(empty);
    try tt.expectEqualStrings("{\"settings\":\"KgA=\"}", empty);
}

test "emoji favorito: várias estrelas numa gravação, ou nenhuma se uma desfaz a outra" {
    const gpa = tt.allocator;
    const out = (try editAll(gpa, sample, &.{ .{ .add = "fire" }, .{ .remove = "skull_crossbones" }, .{ .add = "" } })).?;
    defer gpa.free(out);
    const got = try parse(gpa, out);
    defer gpa.free(got);
    try tt.expectEqual(@as(usize, 2), got.len);
    try tt.expectEqualStrings("123456789012345678", got[0]);
    try tt.expectEqualStrings("fire", got[1]);
    try tt.expectEqual(null, try editAll(gpa, sample, &.{ .{ .add = "fire" }, .{ .remove = "fire" } }));
}

test "emoji favorito: sem vazamento quando falta memória" {
    const run = struct {
        fn f(gpa: std.mem.Allocator) !void {
            const out = (try edit(gpa, sample, .{ .add = "fire" })).?;
            defer gpa.free(out);
            const body = try patchBody(gpa, out, 1);
            gpa.free(body);
            const got = try parse(gpa, out);
            gpa.free(got);
        }
    };
    try tt.checkAllAllocationFailures(tt.allocator, run.f, .{});
}
