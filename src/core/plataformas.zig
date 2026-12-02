//! De onde alguém está conectado: o `client_status` da presença do Discord, com o
//! status de cada aparelho (`{"desktop":"online","mobile":"idle"}`). Aqui vira um
//! byte com um bit por plataforma ativa (computador, celular, navegador e console),
//! guardado em `User.platforms`; a interface desenha os ícones (ui/plataformas.zig).
const std = @import("std");

pub const Platform = enum(u2) { desktop, mobile, web, embedded };

/// Um bit por `Platform` (0 = nenhuma ativa, ou a presença não disse).
pub const Set = u8;

pub fn bit(p: Platform) Set {
    return @as(Set, 1) << @intFromEnum(p);
}

pub fn has(s: Set, p: Platform) bool {
    return s & bit(p) != 0;
}

pub fn count(s: Set) u8 {
    return @popCount(s & 0x0f);
}

/// Um aparelho conta quando o status dele é online, ausente ou não perturbe
/// ("offline" e o que não veio não contam).
pub fn active(status: ?[]const u8) bool {
    const s = status orelse return false;
    return std.mem.eql(u8, s, "online") or std.mem.eql(u8, s, "idle") or std.mem.eql(u8, s, "dnd");
}

/// O conjunto a partir do status de cada chave do `client_status`. `vr` (óculos) entra
/// junto com o console: os dois são o `embedded` do Discord para quem vê.
pub fn fromStatuses(desktop: ?[]const u8, mobile: ?[]const u8, web: ?[]const u8, embedded: ?[]const u8, vr: ?[]const u8) Set {
    var s: Set = 0;
    if (active(desktop)) s |= bit(.desktop);
    if (active(mobile)) s |= bit(.mobile);
    if (active(web)) s |= bit(.web);
    if (active(embedded) or active(vr)) s |= bit(.embedded);
    return s;
}

/// As ativas, na ordem dos ícones (computador, celular, navegador, console).
pub fn list(s: Set, out: *[4]Platform) []const Platform {
    var n: usize = 0;
    for (std.enums.values(Platform)) |p| if (has(s, p)) {
        out[n] = p;
        n += 1;
    };
    return out[0..n];
}

test "plataformas: só online, ausente e não perturbe contam" {
    try std.testing.expectEqual(@as(Set, 0), fromStatuses(null, null, null, null, null));
    const s = fromStatuses("online", "idle", "offline", null, null);
    try std.testing.expect(has(s, .desktop));
    try std.testing.expect(has(s, .mobile));
    try std.testing.expect(!has(s, .web));
    try std.testing.expect(!has(s, .embedded));
    try std.testing.expectEqual(@as(u8, 2), count(s));
    // Console e óculos são a mesma plataforma para quem vê.
    try std.testing.expectEqual(bit(.embedded), fromStatuses(null, null, null, null, "dnd"));
    try std.testing.expectEqual(bit(.embedded) | bit(.web), fromStatuses("", null, "dnd", "online", null));
    var buf: [4]Platform = undefined;
    const l = list(fromStatuses("dnd", null, "online", "idle", null), &buf);
    try std.testing.expectEqualSlices(Platform, &.{ .desktop, .web, .embedded }, l);
    try std.testing.expectEqual(@as(usize, 0), list(0, &buf).len);
}
