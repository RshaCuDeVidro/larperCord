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

/// Emojis ou figurinhas do servidor, com quem subiu (`user`, que o Discord só manda
/// a quem pode gerenciar). Até 500.
pub fn expressoes(gpa: std.mem.Allocator, v: Value, figurinhas: bool) ![]servidor.Expressao {
    const src = j.array(v);
    var out: std.ArrayList(servidor.Expressao) = .empty;
    errdefer {
        for (out.items) |e| e.deinit(gpa);
        out.deinit(gpa);
    }
    for (src[0..@min(src.len, 500)]) |ev| {
        const id = j.id(j.get(ev, "id")) orelse continue;
        const nome = try gpa.dupe(u8, j.str(j.get(ev, "name")) orelse "?");
        var e: servidor.Expressao = .{
            .id = id,
            .nome = nome,
            .autor = if (j.get(ev, "user")) |u| j.id(j.get(u, "id")) orelse 0 else 0,
            .animado = boolOf(j.get(ev, "animated")),
        };
        if (figurinhas) {
            e.formato = @intCast(std.math.clamp(j.int(j.get(ev, "format_type")) orelse 1, 0, 255));
            const dsc = j.str(j.get(ev, "description")) orelse "";
            const tags = j.str(j.get(ev, "tags")) orelse "";
            e.descricao = if (dsc.len > 0) gpa.dupe(u8, servidor.ateCaracteres(dsc, 100)) catch "" else "";
            e.tags = if (tags.len > 0) gpa.dupe(u8, servidor.ateCaracteres(tags, 200)) catch "" else "";
        }
        out.append(gpa, e) catch |err| {
            e.deinit(gpa);
            return err;
        };
    }
    return out.toOwnedSlice(gpa);
}

// --- Registro de auditoria ------------------------------------------------------------

/// Valores que nunca aparecem no resumo (o Discord não manda, mas por garantia).
fn sensivel(key: []const u8) bool {
    const keys = [_][]const u8{ "token", "secret", "password", "url", "avatar_hash", "icon_hash", "splash_hash", "banner_hash" };
    for (keys) |k| if (std.mem.indexOf(u8, key, k) != null) return true;
    return false;
}

/// Um valor curto: texto (até 40 caracteres), número, sim/não, ou os nomes de uma
/// lista de cargos (`$add` e `$remove`).
fn valor(w: *std.Io.Writer, v: Value) !void {
    switch (v) {
        .string => |s| {
            const cut = servidor.ateCaracteres(s, 40);
            try w.writeAll(cut);
            if (cut.len < s.len) try w.writeAll("…");
        },
        .integer => |n| try w.print("{d}", .{n}),
        .float => |f| try w.print("{d}", .{f}),
        .bool => |b| try w.writeAll(if (b) "✓" else "✗"),
        .null => try w.writeAll("—"),
        .array => |a| for (a.items[0..@min(a.items.len, 6)], 0..) |x, i| {
            if (i > 0) try w.writeAll(", ");
            if (j.str(j.get(x, "name"))) |n| try w.writeAll(servidor.ateCaracteres(n, 30)) else try valor(w, x);
        },
        else => try w.writeAll("…"),
    }
}

/// "nome: velho → novo; tópico: … → …" das mudanças, até onde couber em `buf`
/// (a última que não cabe some inteira). Cargos dados e tirados: "+Mod −Membro".
pub fn resumo(buf: []u8, changes: []const Value) []const u8 {
    var w = std.Io.Writer.fixed(buf);
    var ok: usize = 0;
    for (changes) |ch| {
        const key = j.str(j.get(ch, "key")) orelse continue;
        if (sensivel(key) or std.mem.eql(u8, key, "id") or std.mem.eql(u8, key, "guild_id")) continue;
        const start = w.end;
        const piece = blk: {
            if (ok > 0) w.writeAll("; ") catch break :blk false;
            if (std.mem.eql(u8, key, "$add") or std.mem.eql(u8, key, "$remove")) {
                const sinal = if (key[1] == 'a') "+" else "−";
                const list = j.array(j.get(ch, "new_value"));
                for (list[0..@min(list.len, 6)], 0..) |x, i| {
                    w.print("{s}{s}{s}", .{ if (i > 0) " " else "", sinal, servidor.ateCaracteres(j.str(j.get(x, "name")) orelse "?", 30) }) catch break :blk false;
                }
                break :blk true;
            }
            w.print("{s}: ", .{key}) catch break :blk false;
            if (j.get(ch, "old_value")) |old| {
                valor(&w, old) catch break :blk false;
                w.writeAll(" → ") catch break :blk false;
            }
            valor(&w, j.get(ch, "new_value") orelse .null) catch break :blk false;
            break :blk true;
        };
        if (!piece) {
            w.end = start;
            break;
        }
        ok += 1;
    }
    return w.buffered();
}

/// O nome do alvo que as mudanças trazem: `name` (o novo, ou o velho de algo
/// apagado), o `code` de um convite, ou o `role_name` de uma exceção de canal.
fn nomeDoAlvo(entry: Value) []const u8 {
    for (j.array(j.get(entry, "changes"))) |ch| {
        const key = j.str(j.get(ch, "key")) orelse continue;
        if (!std.mem.eql(u8, key, "name") and !std.mem.eql(u8, key, "code")) continue;
        if (j.str(j.get(ch, "new_value"))) |s| return s;
        if (j.str(j.get(ch, "old_value"))) |s| return s;
    }
    if (j.get(entry, "options")) |o| if (j.str(j.get(o, "role_name"))) |s| return s;
    return "";
}

/// `audit_log_entries` de uma página, da mais nova para a mais velha. Os nomes dos
/// webhooks (que não são pessoas) vêm de `webhooks`.
pub fn auditoria(gpa: std.mem.Allocator, v: Value) ![]servidor.Registro {
    const src = j.array(j.get(v, "audit_log_entries"));
    var out: std.ArrayList(servidor.Registro) = .empty;
    errdefer {
        for (out.items) |r| r.deinit(gpa);
        out.deinit(gpa);
    }
    const hooks = j.array(j.get(v, "webhooks"));
    for (src[0..@min(src.len, 100)]) |e| {
        const id = j.id(j.get(e, "id")) orelse continue;
        const tipo: u16 = @intCast(std.math.clamp(j.int(j.get(e, "action_type")) orelse 0, 0, std.math.maxInt(u16)));
        if (tipo == 0) continue;
        const alvo = j.id(j.get(e, "target_id")) orelse 0;
        var nome = nomeDoAlvo(e);
        if (nome.len == 0 and tipo >= 50 and tipo <= 52) for (hooks) |h| {
            if (j.id(j.get(h, "id")) == alvo) nome = j.str(j.get(h, "name")) orelse "";
        };
        const why = std.mem.trim(u8, j.str(j.get(e, "reason")) orelse "", " \t\r\n");
        var rb: [240]u8 = undefined;
        const res = resumo(&rb, j.array(j.get(e, "changes")));
        const opts = j.get(e, "options");
        var r: servidor.Registro = .{
            .id = id,
            .autor = j.id(j.get(e, "user_id")) orelse 0,
            .alvo = alvo,
            .tipo = tipo,
            .quantos = if (opts) |o| u32Of(j.get(o, "count")) else 0,
            .canal = if (opts) |o| j.id(j.get(o, "channel_id")) orelse 0 else 0,
        };
        errdefer r.deinit(gpa);
        if (why.len > 0) r.motivo = try gpa.dupe(u8, servidor.ateCaracteres(why, 512));
        if (nome.len > 0) r.alvo_nome = try gpa.dupe(u8, servidor.ateCaracteres(nome, 100));
        if (res.len > 0) r.resumo = try gpa.dupe(u8, res);
        try out.append(gpa, r);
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

test "servidor json: registro de auditoria" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const v = try parse(arena.allocator(),
        \\{"audit_log_entries":[
        \\  {"id":"900","user_id":"1","target_id":"2","action_type":22,"reason":"  spam de convites  "},
        \\  {"id":"899","user_id":"1","target_id":"30","action_type":12,"changes":[{"key":"name","old_value":"velho"},{"key":"type","old_value":0}]},
        \\  {"id":"898","user_id":"1","target_id":"2","action_type":25,"changes":[{"key":"$add","new_value":[{"id":"5","name":"Mod"}]},{"key":"$remove","new_value":[{"id":"6","name":"Membro"}]}]},
        \\  {"id":"897","user_id":"1","target_id":"40","action_type":31,"changes":[{"key":"name","old_value":"a","new_value":"b"},{"key":"hoist","old_value":false,"new_value":true}]},
        \\  {"id":"896","user_id":"1","target_id":"10","action_type":72,"options":{"channel_id":"10","count":"3"}},
        \\  {"id":"895","user_id":"1","target_id":"60","action_type":50},
        \\  {"id":"894","user_id":"1","target_id":"30","action_type":14,"options":{"id":"5","type":"0","role_name":"Mod"}},
        \\  {"id":"893","action_type":0},
        \\  {"id":"892","user_id":"1","action_type":40,"changes":[{"key":"code","new_value":"xyz"},{"key":"token","new_value":"nao-aparece"}]}
        \\],"users":[{"id":"1","username":"ana"}],"webhooks":[{"id":"60","name":"Avisos"}]}
    );
    const list = try auditoria(t.allocator, v);
    defer servidor.freeRegistros(t.allocator, list);
    try t.expectEqual(@as(usize, 8), list.len);
    try t.expectEqual(@as(u16, 22), list[0].tipo);
    try t.expectEqualStrings("spam de convites", list[0].motivo);
    try t.expectEqual(@as(Id, 2), list[0].alvo);
    // Canal apagado: o nome vem do valor velho.
    try t.expectEqualStrings("velho", list[1].alvo_nome);
    try t.expectEqualStrings("name: velho → —; type: 0 → —", list[1].resumo);
    try t.expectEqualStrings("+Mod; −Membro", list[2].resumo);
    try t.expectEqualStrings("b", list[3].alvo_nome);
    try t.expectEqualStrings("name: a → b; hoist: ✗ → ✓", list[3].resumo);
    try t.expectEqual(@as(u32, 3), list[4].quantos);
    try t.expectEqual(@as(Id, 10), list[4].canal);
    try t.expectEqualStrings("Avisos", list[5].alvo_nome);
    try t.expectEqualStrings("Mod", list[6].alvo_nome);
    // A linha sem tipo some; o token nunca vai para o resumo.
    try t.expectEqualStrings("xyz", list[7].alvo_nome);
    try t.expect(std.mem.indexOf(u8, list[7].resumo, "nao-aparece") == null);
}

test "servidor json: resumo corta inteiro" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const v = try parse(arena.allocator(),
        \\[{"key":"name","old_value":"aaaa","new_value":"bbbb"},{"key":"topic","old_value":"cccccccccc","new_value":"dddddddddd"}]
    );
    var b: [30]u8 = undefined;
    // A segunda não cabe: fica só a primeira, sem pedaço.
    try t.expectEqualStrings("name: aaaa → bbbb", resumo(&b, j.array(v)));
}

test "servidor json: expressões" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const em = try parse(arena.allocator(),
        \\[{"id":"1","name":"gato","animated":true,"user":{"id":"7"}},{"id":"2","name":"cao"},{"name":"sem-id"}]
    );
    const le = try expressoes(t.allocator, em, false);
    defer servidor.freeExpressoes(t.allocator, le);
    try t.expectEqual(@as(usize, 2), le.len);
    try t.expect(le[0].animado and le[0].autor == 7);
    try t.expectEqual(@as(Id, 0), le[1].autor);
    const st = try parse(arena.allocator(),
        \\[{"id":"3","name":"oi","description":"um aceno","tags":"wave","format_type":2,"user":{"id":"8"}}]
    );
    const ls = try expressoes(t.allocator, st, true);
    defer servidor.freeExpressoes(t.allocator, ls);
    try t.expectEqualStrings("um aceno", ls[0].descricao);
    try t.expectEqualStrings("wave", ls[0].tags);
    try t.expectEqual(@as(u8, 2), ls[0].formato);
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
