//! O JSON do Discord para core/conta.zig: `user_guild_settings` (READY, com
//! ou sem o formato versionado `{entries}`, e USER_GUILD_SETTINGS_UPDATE), o
//! `user_ignored` das relações e o motivo de uma recusa no perfil. Separado do
//! gateway para testar sem rede.
const std = @import("std");
const types = @import("../core/types.zig");
const conta = @import("../core/conta.zig");
const j = @import("jsonx.zig");
const Value = std.json.Value;
const Id = types.Id;

fn boolOf(v: ?Value) bool {
    const x = v orelse return false;
    return x == .bool and x.bool;
}

/// `mute_config.end_time` em ms (0 = sem prazo) e `selected_time_window`.
fn muteConfig(v: Value) struct { end_ms: i64, window: i32 } {
    const cfg = j.get(v, "mute_config") orelse return .{ .end_ms = 0, .window = -1 };
    if (cfg != .object) return .{ .end_ms = 0, .window = -1 };
    const end = if (j.str(j.get(cfg, "end_time"))) |t| j.isoTime(t) * 1000 else 0;
    const win = std.math.clamp(j.int(j.get(cfg, "selected_time_window")) orelse -1, -1, std.math.maxInt(i32));
    return .{ .end_ms = @max(end, 0), .window = @intCast(win) };
}

fn level(v: ?Value) ?conta.Level {
    const n = j.int(v) orelse return null;
    return switch (n) {
        0 => .all,
        1 => .mentions,
        2 => .nothing,
        3 => .inherit,
        else => null,
    };
}

/// Limite de exceções por servidor (uma conta normal tem dezenas).
const max_overrides = 4096;

/// Um objeto de configurações de servidor. `overrides` com `gpa`.
pub fn one(gpa: std.mem.Allocator, v: Value) !?conta.GuildSettings {
    if (v != .object) return null;
    const mc = muteConfig(v);
    const lv = level(j.get(v, "message_notifications"));
    var gs: conta.GuildSettings = .{
        // `guild_id` null = as mensagens diretas.
        .guild = j.id(j.get(v, "guild_id")) orelse 0,
        .muted = boolOf(j.get(v, "muted")),
        .mute_end_ms = mc.end_ms,
        .mute_window = mc.window,
        .level = if (lv) |l| (if (l == .inherit) null else l) else null,
        .suppress_everyone = boolOf(j.get(v, "suppress_everyone")),
        .suppress_roles = boolOf(j.get(v, "suppress_roles")),
        .flags = flagsOf(j.get(v, "flags")),
    };
    // No objeto completo é uma lista; aceita também o mapa da forma parcial.
    const ov = j.get(v, "channel_overrides");
    var ovs: std.ArrayList(conta.Override) = .empty;
    errdefer ovs.deinit(gpa);
    if (ov) |o| switch (o) {
        .array => |arr| for (arr.items) |e| {
            if (ovs.items.len >= max_overrides) break;
            if (override(e, null)) |x| try ovs.append(gpa, x);
        },
        .object => |obj| {
            var it = obj.iterator();
            while (it.next()) |kv| {
                if (ovs.items.len >= max_overrides) break;
                const key = std.fmt.parseInt(Id, kv.key_ptr.*, 10) catch continue;
                if (override(kv.value_ptr.*, key)) |x| try ovs.append(gpa, x);
            }
        },
        else => {},
    };
    gs.overrides = try ovs.toOwnedSlice(gpa);
    return gs;
}

fn override(e: Value, key: ?Id) ?conta.Override {
    if (e != .object) return null;
    const ch = j.id(j.get(e, "channel_id")) orelse key orelse return null;
    const mc = muteConfig(e);
    return .{
        .channel = ch,
        .muted = boolOf(j.get(e, "muted")),
        .mute_end_ms = mc.end_ms,
        .mute_window = mc.window,
        .level = level(j.get(e, "message_notifications")) orelse .inherit,
        .collapsed = boolOf(j.get(e, "collapsed")),
        .flags = flagsOf(j.get(e, "flags")),
    };
}

/// `flags` (sem o campo, ou null: 0, como o Discord faz com o padrão).
fn flagsOf(v: ?Value) u32 {
    return @intCast(std.math.clamp(j.int(v) orelse 0, 0, std.math.maxInt(u32)));
}

/// `user_guild_settings` inteiro (lista ou `{entries}`).
pub fn list(gpa: std.mem.Allocator, ugs: Value) ![]conta.GuildSettings {
    var out: std.ArrayList(conta.GuildSettings) = .empty;
    errdefer {
        for (out.items) |gs| gpa.free(gs.overrides);
        out.deinit(gpa);
    }
    const items = if (ugs == .array) j.array(ugs) else j.array(j.get(ugs, "entries"));
    try out.ensureTotalCapacity(gpa, items.len);
    for (items) |e| if (try one(gpa, e)) |gs| out.appendAssumeCapacity(gs);
    return out.toOwnedSlice(gpa);
}

/// `user_ignored` de uma relação (null = o campo não veio).
pub fn ignored(rv: Value) ?bool {
    const v = j.get(rv, "user_ignored") orelse return null;
    return v == .bool and v.bool;
}

/// Quem está ignorado nas relações do READY.
pub fn ignoredIds(gpa: std.mem.Allocator, rels: []const Value) ![]Id {
    var out: std.ArrayList(Id) = .empty;
    errdefer out.deinit(gpa);
    for (rels) |rv| {
        if (!(ignored(rv) orelse false)) continue;
        const uid = j.id(j.get(rv, "user_id")) orelse j.id(j.get(rv, "id")) orelse continue;
        try out.append(gpa, uid);
    }
    return out.toOwnedSlice(gpa);
}

fn parse(arena: std.mem.Allocator, text: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, arena, text, .{});
}

/// O primeiro `_errors[].message` de um erro de formulário, procurando primeiro no campo
/// `prefer` (o banner, a foto...) e depois nos outros, até 4 níveis: é onde o Discord diz
/// por que recusou ("precisa do Nitro"), enquanto o `message` de cima só diz "Invalid
/// Form Body". null = não tem.
fn fieldMessage(errors: Value, prefer: []const u8, depth: u8) ?[]const u8 {
    if (errors != .object) return null;
    if (j.get(errors, "_errors")) |errs| if (errs == .array) for (errs.array.items) |e| {
        if (j.str(j.get(e, "message"))) |m| if (m.len > 0) return m;
    };
    if (depth >= 4) return null;
    if (prefer.len > 0) if (j.get(errors, prefer)) |f| if (fieldMessage(f, "", depth + 1)) |m| return m;
    var it = errors.object.iterator();
    var n: usize = 0;
    while (it.next()) |e| : (n += 1) {
        if (n >= 16) break;
        if (std.mem.eql(u8, e.key_ptr.*, "_errors")) continue;
        if (fieldMessage(e.value_ptr.*, "", depth + 1)) |m| return m;
    }
    return null;
}

/// Por que o Discord recusou um pedido do perfil: o erro do campo (`prefer` primeiro) ou,
/// sem ele, o `message` de cima. Os textos vivem na `arena`. null = a resposta não diz.
pub fn refusal(arena: std.mem.Allocator, body: []const u8, prefer: []const u8) ?[]const u8 {
    const v = std.json.parseFromSliceLeaky(Value, arena, body, .{}) catch return null;
    if (v != .object) return null;
    if (j.get(v, "errors")) |e| if (fieldMessage(e, prefer, 0)) |m| return m;
    const top = j.str(j.get(v, "message")) orelse return null;
    return if (top.len > 0) top else null;
}

/// O token novo do READY (`auth_token`, que vem com a capacidade AUTH_TOKEN_REFRESH do
/// IDENTIFY): o de antes deve ser jogado fora e este usado daqui em diante. null = não veio
/// (ou veio algo que não pode ser token: vazio, longo demais, com espaço ou quebra de linha,
/// que no cabeçalho Authorization viraria outro cabeçalho).
pub fn authToken(ready: Value) ?[]const u8 {
    const t = j.str(j.get(ready, "auth_token")) orelse return null;
    if (t.len == 0 or t.len > 200) return null;
    for (t) |ch| if (ch < 0x21 or ch > 0x7e) return null;
    return t;
}

test "READY auth_token: o token novo, e nada que não seja token" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("abc.def-ghi_jkl", authToken(try parse(a, "{\"v\":9,\"user\":{\"id\":\"1\"},\"auth_token\":\"abc.def-ghi_jkl\"}")).?);
    // Sem o campo (a maioria dos READY), nulo ou de outro tipo: fica o de antes.
    try std.testing.expect(authToken(try parse(a, "{\"v\":9,\"user\":{\"id\":\"1\"}}")) == null);
    try std.testing.expect(authToken(try parse(a, "{\"auth_token\":null}")) == null);
    try std.testing.expect(authToken(try parse(a, "{\"auth_token\":12}")) == null);
    try std.testing.expect(authToken(try parse(a, "{\"auth_token\":\"\"}")) == null);
    // Quebra de linha ou espaço viraria outro cabeçalho no pedido.
    try std.testing.expect(authToken(try parse(a, "{\"auth_token\":\"abc\\r\\nX-Evil: 1\"}")) == null);
    try std.testing.expect(authToken(try parse(a, "{\"auth_token\":\"abc def\"}")) == null);
}

test "user_guild_settings: os bits de \"Explorar canais\"" {
    var a = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer a.deinit();
    const ar = a.allocator();
    const gs = (try one(ar, try parse(ar,
        \\{"guild_id":"7","flags":18432,"channel_overrides":[{"channel_id":"70","flags":4096},{"channel_id":"71","muted":true,"flags":null}]}
    ))).?;
    try std.testing.expectEqual(@as(u32, 18432), gs.flags);
    try std.testing.expectEqual(@as(u32, 4096), gs.override(70).?.flags);
    try std.testing.expectEqual(@as(u32, 0), gs.override(71).?.flags);
}

test "user_guild_settings: servidor, DMs, prazos e exceções" {
    var a = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer a.deinit();
    const ar = a.allocator();
    const l = try list(ar, try parse(ar,
        \\{"version":3,"partial":false,"entries":[
        \\ {"guild_id":"1","muted":true,"mute_config":{"end_time":"2030-01-01T00:00:00+00:00","selected_time_window":3600},
        \\  "message_notifications":1,"suppress_everyone":true,"suppress_roles":false,"channel_overrides":[
        \\   {"channel_id":"10","muted":true,"mute_config":null,"message_notifications":3,"collapsed":true},
        \\   {"channel_id":"11","muted":false,"message_notifications":2}]},
        \\ {"guild_id":null,"muted":false,"message_notifications":3,"channel_overrides":[{"channel_id":"40","muted":true}]},
        \\ "lixo",
        \\ {"guild_id":"2","message_notifications":9}
        \\]}
    ));
    try std.testing.expectEqual(@as(usize, 3), l.len);
    try std.testing.expectEqual(@as(Id, 1), l[0].guild);
    try std.testing.expect(l[0].muted and l[0].suppress_everyone and !l[0].suppress_roles);
    try std.testing.expectEqual(@as(i64, 1893456000000), l[0].mute_end_ms);
    try std.testing.expectEqual(@as(i32, 3600), l[0].mute_window);
    try std.testing.expectEqual(@as(?conta.Level, .mentions), l[0].level);
    try std.testing.expectEqual(@as(usize, 2), l[0].overrides.len);
    try std.testing.expect(l[0].overrides[0].muted and l[0].overrides[0].collapsed and l[0].overrides[0].level == .inherit);
    try std.testing.expectEqual(conta.Level.nothing, l[0].overrides[1].level);
    try std.testing.expectEqual(@as(Id, 0), l[1].guild);
    try std.testing.expectEqual(@as(?conta.Level, null), l[1].level);
    try std.testing.expectEqual(@as(Id, 40), l[1].overrides[0].channel);
    try std.testing.expectEqual(@as(?conta.Level, null), l[2].level);
    // Forma antiga: lista direta; e a parcial com mapa de exceções.
    const old = try list(ar, try parse(ar,
        \\[{"guild_id":"5","muted":false,"channel_overrides":{"50":{"muted":true}}}]
    ));
    try std.testing.expectEqual(@as(Id, 50), old[0].overrides[0].channel);
    try std.testing.expect(old[0].overrides[0].muted);
}

test "user_ignored nas relações" {
    var a = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer a.deinit();
    const ar = a.allocator();
    const v = try parse(ar,
        \\[{"id":"1","type":1,"user_ignored":false},{"id":"2","type":0,"user_ignored":true},{"user_id":"3","type":2,"user_ignored":true},{"id":"4","type":1}]
    );
    const ids = try ignoredIds(ar, j.array(v));
    try std.testing.expectEqualSlices(Id, &.{ 2, 3 }, ids);
    try std.testing.expectEqual(@as(?bool, null), ignored(j.array(v)[3]));
    try std.testing.expectEqual(@as(?bool, false), ignored(j.array(v)[0]));
}

test "perfil: o motivo da recusa" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // O erro do campo vale mais que o "Invalid Form Body" de cima.
    const banner =
        \\{"message":"Invalid Form Body","code":50035,"errors":{"banner":{"_errors":[{"code":"BANNER_NEEDS_PREMIUM","message":"Precisa do Nitro para usar banner."}]}}}
    ;
    try std.testing.expectEqualStrings("Precisa do Nitro para usar banner.", refusal(a, banner, "banner").?);
    // Dois campos com erro: o pedido primeiro.
    const two =
        \\{"message":"Invalid Form Body","errors":{"bio":{"_errors":[{"message":"bio longa"}]},"avatar":{"_errors":[{"message":"foto ruim"}]}}}
    ;
    try std.testing.expectEqualStrings("foto ruim", refusal(a, two, "avatar").?);
    try std.testing.expectEqualStrings("bio longa", refusal(a, two, "bio").?);
    // Aninhado (um campo dentro de outro) e sem preferência.
    const deep =
        \\{"message":"Invalid Form Body","errors":{"collectibles":{"nameplate":{"_errors":[{"message":"fundo"}]}}}}
    ;
    try std.testing.expectEqualStrings("fundo", refusal(a, deep, "").?);
    // Sem erro de campo: o de cima.
    try std.testing.expectEqualStrings("Missing Permissions", refusal(a, "{\"message\":\"Missing Permissions\",\"code\":50013}", "nick").?);
    try std.testing.expect(refusal(a, "<html>rate limited</html>", "banner") == null);
    try std.testing.expect(refusal(a, "{\"code\":0}", "banner") == null);
    try std.testing.expect(refusal(a, "", "banner") == null);
}
