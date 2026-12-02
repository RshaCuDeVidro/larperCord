//! Contas de pessoas e servidores: os amigos online e os servidores no topo da barra
//! de servidores, os membros (online / total) no topo da lista de membros e no cartão
//! do servidor, e quando um servidor foi criado. Só as contas: quem desenha fica em ui/.
const std = @import("std");
const types = @import("types.zig");
const store_mod = @import("store.zig");
const Store = store_mod.Store;
const Id = types.Id;

/// Amigos que não estão offline (invisível aparece como offline para os outros).
pub fn onlineFriends(s: *const Store) u32 {
    var n: u32 = 0;
    var it = s.relationships.iterator();
    while (it.next()) |e| {
        if (e.value_ptr.* != .friend) continue;
        const u = s.users.getPtr(e.key_ptr.*) orelse continue;
        if (u.status != .offline) n += 1;
    }
    return n;
}

/// A conta de `onlineFriends` guardada até a presença ou os amigos mudarem
/// (`Store.people_rev`): a barra desenha a cada quadro, a conta só roda quando muda.
pub const Cache = struct {
    rev: u32 = 0,
    valid: bool = false,
    friends: u32 = 0,

    pub fn friendsOnline(c: *Cache, s: *const Store) u32 {
        if (!c.valid or c.rev != s.people_rev) {
            c.friends = onlineFriends(s);
            c.rev = s.people_rev;
            c.valid = true;
        }
        return c.friends;
    }
};

/// Membros de um servidor, com o que se sabe: a lista de membros que o Discord manda
/// (o total e quantos estão online) ou o `member_count` do READY (só o total).
pub const Members = struct { total: u32, online: ?u32 = null };

/// null = não se sabe. Online 0 também é "não se sabe": quem pergunta já está online.
pub fn members(list_online: u32, list_total: u32, member_count: u32) ?Members {
    if (list_total > 0) return .{ .total = list_total, .online = if (list_online > 0) list_online else null };
    if (member_count > 0) return .{ .total = member_count };
    return null;
}

/// Quando o servidor foi criado (ms): está no próprio ID. Os IDs pequenos da
/// demonstração dariam 1º de janeiro de 2015 para todos: ganham uma data por ID.
pub fn createdMs(id: Id) i64 {
    if (id < 1 << 32) return (1_450_000_000 + @as(i64, @intCast(id % 997)) * 86400 * 3) * 1000;
    return types.snowflakeTime(id);
}

/// O número com o separador de milhar do idioma ("12.345", "12,345", "12 345").
pub fn grouped(buf: []u8, n: u64, sep: []const u8) []const u8 {
    var digits: [20]u8 = undefined;
    const d = std.fmt.bufPrint(&digits, "{d}", .{n}) catch return "";
    var w = std.Io.Writer.fixed(buf);
    for (d, 0..) |ch, i| {
        if (i > 0 and (d.len - i) % 3 == 0) w.writeAll(sep) catch return w.buffered();
        w.writeByte(ch) catch return w.buffered();
    }
    return w.buffered();
}

// --- Testes ---------------------------------------------------------------------------

test "contadores: data de criação no ID, com a demonstração à parte" {
    // Um ID de verdade: o mesmo instante do snowflake.
    const id = types.makeSnowflake(1_600_000_000_000, 5);
    try std.testing.expectEqual(@as(i64, 1_600_000_000_000), createdMs(id));
    // Os da demonstração: cada servidor com a sua data, depois de 2015.
    try std.testing.expect(createdMs(500_000) != createdMs(501_000));
    try std.testing.expect(createdMs(500_000) > 1_420_070_400_000);
}

test "contadores: membros do que se sabe, e o separador de milhar" {
    try std.testing.expectEqual(@as(?Members, null), members(0, 0, 0));
    try std.testing.expectEqual(@as(?Members, .{ .total = 900 }), members(0, 0, 900));
    // A lista do Discord ganha do READY e traz o online.
    try std.testing.expectEqual(@as(?Members, .{ .total = 1200, .online = 34 }), members(34, 1200, 900));
    try std.testing.expectEqual(@as(?Members, .{ .total = 1200 }), members(0, 1200, 900));
    var b: [32]u8 = undefined;
    try std.testing.expectEqualStrings("0", grouped(&b, 0, "."));
    try std.testing.expectEqualStrings("999", grouped(&b, 999, "."));
    try std.testing.expectEqualStrings("1.000", grouped(&b, 1000, "."));
    try std.testing.expectEqualStrings("12,345", grouped(&b, 12345, ","));
    try std.testing.expectEqualStrings("1\u{a0}234\u{a0}567", grouped(&b, 1234567, "\u{a0}"));
    // Sem espaço: corta, sem passar do buffer.
    var small: [4]u8 = undefined;
    try std.testing.expectEqualStrings("12.3", grouped(&small, 12345, "."));
}

test "contadores: amigos online contam só amigos que não estão offline" {
    const ca = std.heap.c_allocator;
    const gpa = std.testing.allocator;
    var s = Store.init(gpa);
    defer s.deinit();
    const users = try ca.alloc(types.User, 4);
    for (users, 0..) |*u, i| u.* = .{ .id = 10 + @as(Id, i), .name = try ca.dupe(u8, "x") };
    try s.apply(.{ .ready = .{ .me = 1, .users = users, .guilds = try ca.alloc(types.Guild, 0), .channels = try ca.alloc(types.Channel, 0), .voice = try ca.alloc([2]Id, 0) } }, 0);
    try s.apply(.{ .relationship = .{ .user = 10, .kind = .friend } }, 0);
    try s.apply(.{ .relationship = .{ .user = 11, .kind = .friend } }, 0);
    try s.apply(.{ .relationship = .{ .user = 12, .kind = .incoming } }, 0);
    var c: Cache = .{};
    try std.testing.expectEqual(@as(u32, 0), c.friendsOnline(&s));
    try s.apply(.{ .presence_update = .{ .user = 10, .status = .online } }, 0);
    try s.apply(.{ .presence_update = .{ .user = 11, .status = .dnd } }, 0);
    // Pedido de amizade e quem não é amigo não contam.
    try s.apply(.{ .presence_update = .{ .user = 12, .status = .online } }, 0);
    try s.apply(.{ .presence_update = .{ .user = 13, .status = .online } }, 0);
    try std.testing.expectEqual(@as(u32, 2), c.friendsOnline(&s));
    try s.apply(.{ .presence_update = .{ .user = 11, .status = .offline } }, 0);
    try std.testing.expectEqual(@as(u32, 1), c.friendsOnline(&s));
    // Desfez a amizade: sai da conta.
    try s.apply(.{ .relationship = .{ .user = 10, .kind = .none } }, 0);
    try std.testing.expectEqual(@as(u32, 0), c.friendsOnline(&s));
}
