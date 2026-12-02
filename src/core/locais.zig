//! Escolhas de pessoas que ficam só neste computador, no settings.kdl ao
//! lado da cor de cada servidor (ui/guild_color.zig), e nunca vão para o Discord:
//!
//!   - as DMs e grupos fixados no topo da lista, por conta, na ordem em que foram
//!     fixados (core/dm_order.zig `Pins`):
//!
//!         dm-pins "<conta>" "<dm>" "<dm>" …
//!
//! (Os IDs vão como texto: um número no KDL viraria f64 e perderia dígitos.)
const std = @import("std");
const kdl = @import("../theme/kdl.zig");
const dm_order = @import("dm_order.zig");
const Id = @import("types.zig").Id;

pub const Locais = struct {
    /// Conta → as conversas fixadas dela.
    pins: std.AutoHashMapUnmanaged(Id, dm_order.Pins) = .empty,

    pub fn deinit(l: *Locais, gpa: std.mem.Allocator) void {
        l.pins.deinit(gpa);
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

    pub fn write(l: *const Locais, out: *std.ArrayList(u8), gpa: std.mem.Allocator) !void {
        var it = l.pins.iterator();
        while (it.next()) |e| {
            if (e.value_ptr.n == 0) continue;
            try out.print(gpa, "dm-pins \"{d}\"", .{e.key_ptr.*});
            for (e.value_ptr.slice()) |ch| try out.print(gpa, " \"{d}\"", .{ch});
            try out.append(gpa, '\n');
        }
    }

    /// Lê um nó do settings.kdl. Retorna false se não é nosso.
    pub fn applyNode(l: *Locais, gpa: std.mem.Allocator, n: *const kdl.Node) bool {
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

// --- Testes ---------------------------------------------------------------------------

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
