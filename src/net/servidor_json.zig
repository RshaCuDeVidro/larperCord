//! O JSON do Discord para as configurações do servidor (core/servidor.zig): os
//! convites, o registro de auditoria, os emojis e figurinhas com quem subiu, e o
//! que o editor de canal precisa. Separado da rede para testar sem ela.
const std = @import("std");
const types = @import("../core/types.zig");
const servidor = @import("../core/servidor.zig");
const InviteCode = @import("../core/links.zig").InviteCode;
const j = @import("jsonx.zig");
const Value = std.json.Value;
const Id = types.Id;

fn boolOf(v: ?Value) bool {
    const x = v orelse return false;
    return x == .bool and x.bool;
}

fn u32Of(v: ?Value) u32 {
    // Alguns números vêm como texto ("count": "3").
    if (j.str(v)) |s| return std.fmt.parseInt(u32, s, 10) catch 0;
    return @intCast(std.math.clamp(j.int(v) orelse 0, 0, std.math.maxInt(u32)));
}

/// O `code` de um erro do Discord (0 = não veio).
pub fn codeDe(body: []const u8) u32 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), body, .{}) catch return 0;
    return u32Of(j.get(v, "code"));
}

/// GET /channels/{id}: o tipo de verdade (anúncios é 5), NSFW, taxa de bits e limite.
pub fn canalInfo(v: Value) servidor.CanalInfo {
    return .{
        .tipo = @intCast(std.math.clamp(j.int(j.get(v, "type")) orelse 0, 0, 255)),
        .nsfw = boolOf(j.get(v, "nsfw")),
        .bitrate = if (j.int(j.get(v, "bitrate"))) |b| @intCast(std.math.clamp(b, 0, servidor.max_bitrate)) else 64_000,
        .limite = @intCast(std.math.clamp(j.int(j.get(v, "user_limit")) orelse 0, 0, std.math.maxInt(u16))),
    };
}

// --- Testes --------------------------------------------------------------------------

const t = std.testing;

fn parse(a: std.mem.Allocator, s: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, a, s, .{});
}

test "servidor json: canal e erro" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const cv = try parse(arena.allocator(), "{\"type\":2,\"nsfw\":true,\"bitrate\":96000,\"user_limit\":5}");
    const info = canalInfo(cv);
    try t.expect(info.nsfw and info.tipo == 2 and info.bitrate == 96000 and info.limite == 5);
    try t.expectEqual(@as(u32, 50013), codeDe("{\"message\":\"Missing Permissions\",\"code\":50013}"));
    try t.expectEqual(@as(u32, 0), codeDe("não é json"));
}
