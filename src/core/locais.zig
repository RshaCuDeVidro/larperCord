//! Escolhas de pessoas e servidores que ficam só neste computador, no settings.kdl ao
//! lado da cor de cada servidor (ui/guild_color.zig), e nunca vão para o Discord:
//!
//!   - as DMs e grupos fixados no topo da lista, por conta, na ordem em que foram
//!     fixados (core/dm_order.zig `Pins`):
//!
//!         dm-pins "<conta>" "<dm>" "<dm>" …
//!
//!   - "Esconder canais silenciados" de cada servidor, como no app oficial: some da
//!     lista o canal silenciado (por ele ou pela categoria) sem menção não lida:
//!
//!         guild-hide-muted "<servidor>"
//!
//! (Os IDs vão como texto: um número no KDL viraria f64 e perderia dígitos.)
const std = @import("std");
const kdl = @import("../theme/kdl.zig");
const dm_order = @import("dm_order.zig");
const Id = @import("types.zig").Id;

pub const Locais = struct {
    /// Conta → as conversas fixadas dela.
    pins: std.AutoHashMapUnmanaged(Id, dm_order.Pins) = .empty,
    /// Servidores com "Esconder canais silenciados".
    hide_muted: std.AutoHashMapUnmanaged(Id, void) = .empty,

    pub fn deinit(l: *Locais, gpa: std.mem.Allocator) void {
        l.pins.deinit(gpa);
        l.hide_muted.deinit(gpa);
    }

    /// As fixadas da conta, de cima para baixo.
    pub fn pinsOf(l: *const Locais, account: Id) []const Id {
        const p = l.pins.getPtr(account) orelse return &.{};
        return p.slice();
    }

    pub fn isPinned(l: *const Locais, account: Id, ch: Id) bool {
        const p = l.pins.getPtr(account) orelse return false;
        return p.has(ch);
    }

    /// Fixa no fim das fixadas, ou tira. Devolve se mudou (para gravar só então).
    pub fn setPinned(l: *Locais, gpa: std.mem.Allocator, account: Id, ch: Id, on: bool) bool {
        if (account == 0 or ch == 0) return false;
        if (!on) {
            const p = l.pins.getPtr(account) orelse return false;
            const changed = p.unpin(ch);
            if (p.n == 0) _ = l.pins.remove(account);
            return changed;
        }
        const gop = l.pins.getOrPut(gpa, account) catch return false;
        if (!gop.found_existing) gop.value_ptr.* = .{};
        return gop.value_ptr.pin(ch);
    }

    pub fn hidesMuted(l: *const Locais, guild: Id) bool {
        return l.hide_muted.contains(guild);
    }

    pub fn setHideMuted(l: *Locais, gpa: std.mem.Allocator, guild: Id, on: bool) bool {
        if (guild == 0) return false;
        if (!on) return l.hide_muted.remove(guild);
        const gop = l.hide_muted.getOrPut(gpa, guild) catch return false;
        return !gop.found_existing;
    }

    pub fn write(l: *const Locais, out: *std.ArrayList(u8), gpa: std.mem.Allocator) !void {
        var it = l.pins.iterator();
        while (it.next()) |e| {
            if (e.value_ptr.n == 0) continue;
            try out.print(gpa, "dm-pins \"{d}\"", .{e.key_ptr.*});
            for (e.value_ptr.slice()) |ch| try out.print(gpa, " \"{d}\"", .{ch});
            try out.append(gpa, '\n');
        }
        var hit = l.hide_muted.keyIterator();
        while (hit.next()) |g| try out.print(gpa, "guild-hide-muted \"{d}\"\n", .{g.*});
    }

    /// Lê um nó do settings.kdl. Retorna false se não é nosso.
    pub fn applyNode(l: *Locais, gpa: std.mem.Allocator, n: *const kdl.Node) bool {
        if (std.mem.eql(u8, n.name, "guild-hide-muted")) {
            if (idArg(n, 0)) |g| _ = l.setHideMuted(gpa, g, true);
            return true;
        }
        if (!std.mem.eql(u8, n.name, "dm-pins")) return false;
        const account = idArg(n, 0) orelse return true;
        for (1..n.args.len) |i| if (idArg(n, i)) |ch| {
            _ = l.setPinned(gpa, account, ch, true);
        };
        return true;
    }

    fn idArg(n: *const kdl.Node, i: usize) ?Id {
        const s = (n.arg(i) orelse return null).asString() orelse return null;
        const id = std.fmt.parseInt(Id, s, 10) catch return null;
        return if (id == 0) null else id;
    }
};

// --- Esconder canais silenciados ------------------------------------------------------

/// O canal conta como silenciado para esconder? Com o servidor inteiro silenciado
/// (a lista de silenciados ganha todos os canais dele), só o que foi silenciado no
/// próprio canal ou na categoria: silenciar o servidor não esvazia a lista, como no app
/// oficial. `listed`: está na lista de silenciados do app.
pub fn mutedForHiding(listed: bool, guild_muted: bool, own: bool, category: bool) bool {
    if (!listed) return false;
    if (!guild_muted) return true;
    return own or category;
}

/// O canal some da lista: o servidor pede, ele está silenciado e não tem menção não
/// lida. `keep`: o canal aberto, a call em que estamos e o pai da thread aberta, que
/// nunca somem (a pessoa não perde onde está).
pub fn hidesChannel(on: bool, muted: bool, pings: u16, keep: bool) bool {
    return on and muted and pings == 0 and !keep;
}

/// A categoria some quando está silenciada e nenhum canal dela ficou à vista (um com
/// menção não lida a mantém, com só ele embaixo).
pub fn hidesCategory(on: bool, muted: bool, any_shown: bool) bool {
    return on and muted and !any_shown;
}

// --- Testes ---------------------------------------------------------------------------

test "esconder silenciados: menção não lida e o canal aberto continuam à vista" {
    try std.testing.expect(hidesChannel(true, true, 0, false));
    try std.testing.expect(!hidesChannel(false, true, 0, false));
    try std.testing.expect(!hidesChannel(true, false, 0, false));
    try std.testing.expect(!hidesChannel(true, true, 2, false));
    try std.testing.expect(!hidesChannel(true, true, 0, true));
    try std.testing.expect(hidesCategory(true, true, false));
    try std.testing.expect(!hidesCategory(true, true, true));
    try std.testing.expect(!hidesCategory(true, false, false));
    try std.testing.expect(!hidesCategory(false, true, false));
    // Servidor silenciado inteiro: só o que foi silenciado no canal ou na categoria.
    try std.testing.expect(mutedForHiding(true, false, false, false));
    try std.testing.expect(!mutedForHiding(true, true, false, false));
    try std.testing.expect(mutedForHiding(true, true, true, false));
    try std.testing.expect(mutedForHiding(true, true, false, true));
    try std.testing.expect(!mutedForHiding(false, false, true, true));
}

test "esconder silenciados: o servidor vai e volta pelo KDL" {
    const gpa = std.testing.allocator;
    var l: Locais = .{};
    defer l.deinit(gpa);
    try std.testing.expect(l.setHideMuted(gpa, 444555666777888999, true));
    try std.testing.expect(!l.setHideMuted(gpa, 444555666777888999, true));
    try std.testing.expect(!l.setHideMuted(gpa, 0, true));
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try l.write(&out, gpa);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const nodes = try kdl.parse(arena.allocator(), out.items, null);
    var back: Locais = .{};
    defer back.deinit(gpa);
    for (nodes) |*n| try std.testing.expect(back.applyNode(gpa, n));
    try std.testing.expect(back.hidesMuted(444555666777888999));
    try std.testing.expect(!back.hidesMuted(1));
    // Desligado, a linha sai.
    try std.testing.expect(back.setHideMuted(gpa, 444555666777888999, false));
    out.clearRetainingCapacity();
    try back.write(&out, gpa);
    try std.testing.expect(std.mem.indexOf(u8, out.items, "guild-hide-muted") == null);
}

test "fixadas: por conta, na ordem, vão e voltam pelo KDL" {
    const gpa = std.testing.allocator;
    var l: Locais = .{};
    defer l.deinit(gpa);
    const conta: Id = 1234567890123456789;
    try std.testing.expect(l.setPinned(gpa, conta, 987654321098765432, true));
    try std.testing.expect(l.setPinned(gpa, conta, 55, true));
    try std.testing.expect(!l.setPinned(gpa, conta, 55, true));
    try std.testing.expect(l.setPinned(gpa, 77, 9, true));
    try std.testing.expect(!l.setPinned(gpa, 0, 9, true));
    // Cada conta tem as suas.
    try std.testing.expectEqualSlices(Id, &.{ 987654321098765432, 55 }, l.pinsOf(conta));
    try std.testing.expectEqualSlices(Id, &.{9}, l.pinsOf(77));
    try std.testing.expect(!l.isPinned(77, 55));

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try l.write(&out, gpa);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const nodes = try kdl.parse(arena.allocator(), out.items, null);
    var back: Locais = .{};
    defer back.deinit(gpa);
    for (nodes) |*n| try std.testing.expect(back.applyNode(gpa, n));
    try std.testing.expectEqualSlices(Id, &.{ 987654321098765432, 55 }, back.pinsOf(conta));
    try std.testing.expectEqualSlices(Id, &.{9}, back.pinsOf(77));

    // Tirar a última fixada de uma conta tira a linha dela.
    try std.testing.expect(back.setPinned(gpa, 77, 9, false));
    try std.testing.expect(!back.setPinned(gpa, 77, 9, false));
    out.clearRetainingCapacity();
    try back.write(&out, gpa);
    try std.testing.expect(std.mem.indexOf(u8, out.items, "\"77\"") == null);
    // Nó de outro dono não é nosso.
    const other = try kdl.parse(arena.allocator(), "guild-color \"5\" color=\"#ffffff\"", null);
    try std.testing.expect(!back.applyNode(gpa, &other[0]));
}
