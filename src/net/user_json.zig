//! Quem é quem no JSON do Discord: bots e autores de webhook (sem rede, para dar
//! para testar).
const std = @import("std");
const types = @import("../core/types.zig");
const j = @import("jsonx.zig");
const i18n = @import("../ui/i18n.zig");
const Id = types.Id;
const Value = std.json.Value;

pub fn isBot(u: Value) bool {
    const v = j.get(u, "bot") orelse return false;
    return v == .bool and v.bool;
}

/// O bit VERIFIED_BOT das `public_flags`.
pub fn isVerifiedBot(u: Value) bool {
    const f = j.int(j.get(u, "public_flags")) orelse return false;
    return f & (1 << 16) != 0;
}

/// Autor de uma mensagem. Num webhook de verdade (o autor tem o ID do próprio
/// webhook; resposta de comando tem `webhook_id` mas o autor é o bot), cada nome
/// e foto é uma "pessoa": mensagens com nomes diferentes não se juntam.
/// A outra pessoa da DM `channel` (tipo 1) numa lista de canais (a da busca em todas as
/// DMs); 0 = grupo, servidor ou não veio.
pub fn dmWith(channels: []const Value, channel: Id) Id {
    for (channels) |cv| {
        if ((j.id(j.get(cv, "id")) orelse continue) != channel) continue;
        if ((j.int(j.get(cv, "type")) orelse 0) != 1) return 0;
        for (j.array(j.get(cv, "recipients"))) |u| if (j.id(j.get(u, "id"))) |uid| return uid;
        for (j.array(j.get(cv, "recipient_ids"))) |v| if (j.id(v)) |uid| return uid;
        return 0;
    }
    return 0;
}

test "busca em todas as DMs: a outra pessoa de cada DM" {
    const json =
        \\[{"id":"10","type":1,"recipients":[{"id":"7","username":"ana"}]},
        \\ {"id":"11","type":3,"recipients":[{"id":"7"},{"id":"8"}]},
        \\ {"id":"12","type":1,"recipient_ids":["9"]},
        \\ {"id":"13","type":1}]
    ;
    const parsed = try std.json.parseFromSlice(Value, std.testing.allocator, json, .{});
    defer parsed.deinit();
    const list = j.array(parsed.value);
    try std.testing.expectEqual(@as(Id, 7), dmWith(list, 10));
    // Grupo, sem ninguém ou fora da lista: nenhuma.
    try std.testing.expectEqual(@as(Id, 0), dmWith(list, 11));
    try std.testing.expectEqual(@as(Id, 9), dmWith(list, 12));
    try std.testing.expectEqual(@as(Id, 0), dmWith(list, 13));
    try std.testing.expectEqual(@as(Id, 0), dmWith(list, 99));
}

pub fn authorId(m: Value) Id {
    const a = j.get(m, "author") orelse return 0;
    const id = j.id(j.get(a, "id")) orelse return 0;
    if (j.id(j.get(m, "webhook_id")) != id) return id;
    var h = std.hash.Wyhash.init(id);
    h.update(j.str(j.get(a, "username")) orelse "");
    h.update(j.str(j.get(a, "avatar")) orelse "");
    return h.final() | types.webhook_id_bit;
}

/// A foto de um webhook fica no ID dele, não no da "pessoa": vai a URL inteira.
pub fn webhookAvatar(buf: []u8, author: Value) ?[]const u8 {
    const hash = j.str(j.get(author, "avatar")) orelse return null;
    const hook = j.id(j.get(author, "id")) orelse return null;
    return std.fmt.bufPrint(buf, "https://cdn.discordapp.com/avatars/{d}/{s}.png?size=128", .{ hook, hash }) catch null;
}

/// "guilds/{servidor}/users/{pessoa}/{avatars|banners}/{hash}": onde o CDN guarda a
/// foto e o banner do perfil de um servidor. Hash estranho (vazio, comprido, com
/// algo além de letras, números e _) fica de fora.
pub fn guildPath(buf: []u8, guild: Id, user: Id, comptime kind: []const u8, hash: []const u8) ?[]const u8 {
    if (hash.len == 0 or hash.len > 64) return null;
    for (hash) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_') return null;
    return std.fmt.bufPrint(buf, "guilds/{d}/users/{d}/" ++ kind ++ "/{s}", .{ guild, user, hash }) catch null;
}

fn parseValue(arena: *std.heap.ArenaAllocator, text: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, arena.allocator(), text, .{});
}

/// O texto do status da call (atividade HANG, tipo 6), como o Discord mostra: o `state`
/// diz qual dos prontos (pode vir com `:variante` do ícone, como "chilling:illocons"), e o
/// `custom` usa o `details`. Vazio = nada a mostrar.
pub fn hangText(state: []const u8, details: []const u8) []const u8 {
    const base = state[0 .. std.mem.indexOfScalar(u8, state, ':') orelse state.len];
    if (std.mem.eql(u8, base, "custom")) return details;
    if (std.mem.eql(u8, base, "chilling")) return i18n.tr("Relaxando", "Chilling");
    if (std.mem.eql(u8, base, "gaming")) return i18n.tr("Jogando", "Gaming");
    if (std.mem.eql(u8, base, "focusing")) return i18n.tr("Focado", "Focusing");
    if (std.mem.eql(u8, base, "brb")) return i18n.tr("Já volto", "Be right back");
    if (std.mem.eql(u8, base, "watching")) return i18n.tr("Assistindo umas coisas", "Watching stuff");
    // Um que o app ainda não conhece: o texto de quem pôs, se tiver.
    return details;
}

test "status da call (HANG): os prontos, a variante do ícone e o personalizado" {
    i18n.set("en");
    defer i18n.set("pt");
    try std.testing.expectEqualStrings("Chilling", hangText("chilling", ""));
    try std.testing.expectEqualStrings("Chilling", hangText("chilling:illocons", ""));
    try std.testing.expectEqualStrings("Be right back", hangText("brb", "x"));
    try std.testing.expectEqualStrings("estudando cálculo", hangText("custom", "estudando cálculo"));
    try std.testing.expectEqualStrings("", hangText("custom", ""));
    try std.testing.expectEqualStrings("", hangText("", ""));
}

test "bot e bot verificado" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const verified = try parseValue(&arena, "{\"id\":\"1\",\"bot\":true,\"public_flags\":65536}");
    try std.testing.expect(isBot(verified) and isVerifiedBot(verified));
    const plain = try parseValue(&arena, "{\"id\":\"1\",\"bot\":true,\"public_flags\":0}");
    try std.testing.expect(isBot(plain) and !isVerifiedBot(plain));
    // Gente comum: o Discord nem manda o campo.
    const person = try parseValue(&arena, "{\"id\":\"1\",\"username\":\"ana\",\"public_flags\":64}");
    try std.testing.expect(!isBot(person) and !isVerifiedBot(person));
    const off = try parseValue(&arena, "{\"id\":\"1\",\"bot\":false}");
    try std.testing.expect(!isBot(off));
}

test "autor: pessoa, resposta de comando e webhook" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const person = try parseValue(&arena, "{\"author\":{\"id\":\"42\",\"username\":\"ana\"}}");
    try std.testing.expectEqual(@as(Id, 42), authorId(person));
    // Resposta de comando: `webhook_id` é o da aplicação, e o autor é o bot.
    const command = try parseValue(&arena, "{\"webhook_id\":\"7\",\"author\":{\"id\":\"42\",\"username\":\"bot\",\"bot\":true}}");
    try std.testing.expectEqual(@as(Id, 42), authorId(command));

    const a = try parseValue(&arena, "{\"webhook_id\":\"7\",\"author\":{\"id\":\"7\",\"username\":\"GitHub\",\"avatar\":\"abc\",\"bot\":true}}");
    const again = try parseValue(&arena, "{\"webhook_id\":\"7\",\"author\":{\"id\":\"7\",\"username\":\"GitHub\",\"avatar\":\"abc\",\"bot\":true}}");
    const other = try parseValue(&arena, "{\"webhook_id\":\"7\",\"author\":{\"id\":\"7\",\"username\":\"Sentry\",\"avatar\":\"abc\",\"bot\":true}}");
    // O mesmo nome e foto é sempre a mesma "pessoa"; outro nome, outra.
    try std.testing.expectEqual(authorId(a), authorId(again));
    try std.testing.expect(authorId(a) != authorId(other));
    try std.testing.expect(authorId(a) & types.webhook_id_bit != 0);
    try std.testing.expect(authorId(other) & types.webhook_id_bit != 0);

    var ub: [160]u8 = undefined;
    try std.testing.expectEqualStrings("https://cdn.discordapp.com/avatars/7/abc.png?size=128", webhookAvatar(&ub, j.get(a, "author").?).?);
    const no_pic = try parseValue(&arena, "{\"id\":\"7\",\"username\":\"x\",\"avatar\":null}");
    try std.testing.expect(webhookAvatar(&ub, no_pic) == null);
}

test "caminho do perfil do servidor no CDN" {
    var pb: [128]u8 = undefined;
    try std.testing.expectEqualStrings("guilds/5/users/7/avatars/a_0f", guildPath(&pb, 5, 7, "avatars", "a_0f").?);
    try std.testing.expectEqualStrings("guilds/5/users/7/banners/b1", guildPath(&pb, 5, 7, "banners", "b1").?);
    try std.testing.expect(guildPath(&pb, 5, 7, "avatars", "") == null);
    try std.testing.expect(guildPath(&pb, 5, 7, "avatars", "../x") == null);
}

test "mensagem sem autor" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqual(@as(Id, 0), authorId(try parseValue(&arena, "{\"id\":\"1\"}")));
}
