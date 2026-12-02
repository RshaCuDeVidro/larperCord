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

/// GET /guilds/{id}/invites. Quem convidou fica em `autor` (o usuário vai para o
/// Store à parte); a validade, de `expires_at` ou, sem ele, do `max_age`.
pub fn convites(gpa: std.mem.Allocator, v: Value) ![]servidor.Convite {
    const src = j.array(v);
    var out: std.ArrayList(servidor.Convite) = .empty;
    errdefer out.deinit(gpa);
    for (src[0..@min(src.len, 1000)]) |iv| {
        const code = j.str(j.get(iv, "code")) orelse continue;
        if (code.len == 0 or code.len > 31) continue;
        var vence: i64 = 0;
        if (j.str(j.get(iv, "expires_at"))) |s| vence = j.isoTime(s) else {
            const age = j.int(j.get(iv, "max_age")) orelse 0;
            if (age > 0) if (j.str(j.get(iv, "created_at"))) |s| {
                vence = j.isoTime(s) + age;
            };
        }
        try out.append(gpa, .{
            .code = InviteCode.init(code),
            .canal = if (j.get(iv, "channel")) |ch| j.id(j.get(ch, "id")) orelse 0 else 0,
            .autor = if (j.get(iv, "inviter")) |u| j.id(j.get(u, "id")) orelse 0 else 0,
            .usos = u32Of(j.get(iv, "uses")),
            .max_usos = u32Of(j.get(iv, "max_uses")),
            .vence_s = vence,
            .temporario = boolOf(j.get(iv, "temporary")),
        });
    }
    return out.toOwnedSlice(gpa);
}

// --- Testes --------------------------------------------------------------------------

const t = std.testing;

fn parse(a: std.mem.Allocator, s: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, a, s, .{});
}

test "servidor json: convites" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const v = try parse(arena.allocator(),
        \\[{"code":"abc123","channel":{"id":"10","name":"geral","type":0},"inviter":{"id":"7","username":"ana"},
        \\  "uses":3,"max_uses":10,"max_age":86400,"temporary":false,"created_at":"2026-11-01T00:00:00+00:00","expires_at":"2026-11-02T00:00:00+00:00"},
        \\ {"code":"semfim","channel":{"id":"11"},"uses":0,"max_uses":0,"max_age":0,"temporary":true,"created_at":"2026-11-01T00:00:00+00:00","expires_at":null},
        \\ {"code":"so-idade","channel":{"id":"12"},"max_age":3600,"created_at":"1970-01-01T00:00:00+00:00"},
        \\ {"channel":{"id":"13"}}]
    );
    const list = try convites(t.allocator, v);
    defer t.allocator.free(list);
    try t.expectEqual(@as(usize, 3), list.len);
    try t.expectEqualStrings("abc123", list[0].code.slice());
    try t.expectEqual(@as(Id, 10), list[0].canal);
    try t.expectEqual(@as(Id, 7), list[0].autor);
    try t.expectEqual(@as(u32, 3), list[0].usos);
    try t.expectEqual(@as(u32, 10), list[0].max_usos);
    try t.expectEqual(j.isoTime("2026-11-02T00:00:00+00:00"), list[0].vence_s);
    try t.expectEqual(@as(i64, 0), list[1].vence_s);
    try t.expect(list[1].temporario and list[1].autor == 0);
    // Sem expires_at: criado + max_age.
    try t.expectEqual(@as(i64, 3600), list[2].vence_s);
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
