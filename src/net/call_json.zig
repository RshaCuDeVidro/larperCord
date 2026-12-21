//! Calls em DM e grupo: o que vai e o que vem do gateway, sem rede (testável).
//! Numa DM não há servidor: o op 4 manda `guild_id` null e o gateway de voz
//! recebe o próprio canal como `server_id`.
const std = @import("std");
const j = @import("jsonx.zig");
const ev = @import("../core/event.zig");
const Id = @import("../core/types.zig").Id;

fn flag(b: bool) []const u8 {
    return if (b) "true" else "false";
}

/// Op 4 do gateway principal: entra (`channel`) ou sai (null) da call.
/// `guild` 0 = DM ou grupo. `video`: a nossa câmera está ligada (`self_video`; só vai no
/// texto quando ligada, como antes da câmera existir).
pub fn voiceState(buf: []u8, guild: Id, channel: ?Id, mute: bool, deaf: bool, video: bool) ?[]const u8 {
    var gb: [24]u8 = undefined;
    const g = if (guild != 0) std.fmt.bufPrint(&gb, "\"{d}\"", .{guild}) catch return null else "null";
    var cb: [24]u8 = undefined;
    const ch = if (channel) |cid| std.fmt.bufPrint(&cb, "\"{d}\"", .{cid}) catch return null else "null";
    const vid = if (video and channel != null) ",\"self_video\":true" else "";
    return std.fmt.bufPrint(buf, "{{\"op\":4,\"d\":{{\"guild_id\":{s},\"channel_id\":{s},\"self_mute\":{s},\"self_deaf\":{s}{s}}}}}", .{ g, ch, flag(mute), flag(deaf), vid }) catch null;
}

/// Mudo e surdo no op 4.
pub const Flags = struct { mute: bool = false, deaf: bool = false };

/// O que o op 4 diz aos outros: o mudo/surdo de verdade com o falso por cima (o falso surdo
/// aparece mudo também, como o surdo de verdade). O som daqui (a thread de voz) segue só os
/// de verdade; o falso nunca passa disso.
pub fn noFio(mute: bool, deaf: bool, falso_mudo: bool, falso_surdo: bool) Flags {
    return .{ .mute = mute or falso_mudo or falso_surdo, .deaf = deaf or falso_surdo };
}

/// `server_id` do IDENTIFY e do RESUME da voz: o servidor, ou o canal numa DM.
pub fn serverId(guild: Id, channel: Id) Id {
    return if (guild != 0) guild else channel;
}

/// O vídeo de uma conexão de voz: nenhum; só receber (a transmissão que assistimos);
/// receber e poder mandar a nossa câmera (a call): o IDENTIFY pede uma camada (RID "100",
/// qualidade 100) e o READY dá o SSRC dela e o do RTX, mesmo que a câmera nunca ligue; ou a
/// nossa tela (a conexão da nossa transmissão): a camada é do tipo `screen` (o READY devolve
/// como `video`, diz a documentação).
pub const Video = enum { nenhum, recebe, camera, tela };

/// Op 0 do gateway de voz. O texto leva o token: quem chama apaga depois. Com vídeo, os
/// codecs vão no Select Protocol (net/video_json.zig).
pub fn writeIdentify(out: *std.ArrayList(u8), a: std.mem.Allocator, guild: Id, channel: Id, user: Id, session: []const u8, token: []const u8, max_dave: u16, video: Video) !void {
    try out.print(a, "{{\"op\":0,\"d\":{{\"server_id\":\"{d}\",\"user_id\":\"{d}\",\"session_id\":", .{ serverId(guild, channel), user });
    try j.writeString(out, a, session);
    try out.appendSlice(a, ",\"token\":");
    try j.writeString(out, a, token);
    try out.appendSlice(a, switch (video) {
        .nenhum => ",\"video\":false",
        .recebe => ",\"video\":true,\"streams\":[]",
        .camera => ",\"video\":true,\"streams\":[{\"type\":\"video\",\"rid\":\"100\",\"quality\":100}]",
        .tela => ",\"video\":true,\"streams\":[{\"type\":\"screen\",\"rid\":\"100\",\"quality\":100}]",
    });
    try out.print(a, ",\"max_dave_protocol_version\":{d}}}}}", .{max_dave});
}

/// Op 7: retoma a sessão de voz depois de uma queda.
pub fn writeResume(out: *std.ArrayList(u8), a: std.mem.Allocator, guild: Id, channel: Id, session: []const u8, token: []const u8, seq_ack: i64) !void {
    try out.print(a, "{{\"op\":7,\"d\":{{\"server_id\":\"{d}\",\"session_id\":", .{serverId(guild, channel)});
    try j.writeString(out, a, session);
    try out.appendSlice(a, ",\"token\":");
    try j.writeString(out, a, token);
    try out.print(a, ",\"seq_ack\":{d}}}}}", .{seq_ack});
}

/// POST /channels/{id}/call/ring: toca para todo mundo da conversa.
pub const ring_body = "{\"recipients\":null}";

/// POST /channels/{id}/call/stop-ringing: recusar (para de tocar só para nós).
pub fn stopRingingBody(buf: []u8, me: Id) ?[]const u8 {
    return std.fmt.bufPrint(buf, "{{\"recipients\":[\"{d}\"]}}", .{me}) catch null;
}

/// CALL_CREATE / CALL_UPDATE (`ended` = CALL_DELETE). null = sem canal.
pub fn parse(d: std.json.Value, me: Id, ended: bool) ?ev.Call {
    const ch = j.id(j.get(d, "channel_id")) orelse return null;
    var out: ev.Call = .{ .channel = ch, .ended = ended };
    if (ended) return out;
    for (j.array(j.get(d, "ringing"))) |u| {
        const uid = j.id(u) orelse continue;
        if (uid == me) out.ringing_me = true else out.ringing +|= 1;
    }
    return out;
}

// --- Testes ----------------------------------------------------------------

const t = std.testing;

test "op 4 numa DM: guild_id null e o canal da conversa" {
    var b: [256]u8 = undefined;
    try t.expectEqualStrings(
        "{\"op\":4,\"d\":{\"guild_id\":null,\"channel_id\":\"900001\",\"self_mute\":false,\"self_deaf\":true}}",
        voiceState(&b, 0, 900001, false, true, false).?,
    );
    // Sair da call da DM: os dois null.
    try t.expectEqualStrings(
        "{\"op\":4,\"d\":{\"guild_id\":null,\"channel_id\":null,\"self_mute\":true,\"self_deaf\":false}}",
        voiceState(&b, 0, null, true, false, true).?,
    );
}

test "op 4 num servidor continua com o guild_id" {
    var b: [256]u8 = undefined;
    try t.expectEqualStrings(
        "{\"op\":4,\"d\":{\"guild_id\":\"81384788765712384\",\"channel_id\":\"500014\",\"self_mute\":false,\"self_deaf\":false}}",
        voiceState(&b, 81384788765712384, 500014, false, false, false).?,
    );
    // Com a câmera ligada: `self_video` (saindo da call, não vai).
    try t.expectEqualStrings(
        "{\"op\":4,\"d\":{\"guild_id\":\"81384788765712384\",\"channel_id\":\"500014\",\"self_mute\":false,\"self_deaf\":false,\"self_video\":true}}",
        voiceState(&b, 81384788765712384, 500014, false, false, true).?,
    );
    // Sem espaço: não manda um JSON cortado.
    var tiny: [20]u8 = undefined;
    try t.expect(voiceState(&tiny, 1, 2, false, false, false) == null);
}

test "falso no op 4: por cima dos de verdade, sem tirar nenhum" {
    // Sem falso: o que é de verdade.
    try t.expectEqual(Flags{}, noFio(false, false, false, false));
    try t.expectEqual(Flags{ .mute = true }, noFio(true, false, false, false));
    try t.expectEqual(Flags{ .mute = true, .deaf = true }, noFio(true, true, false, false));
    // Falso mudo: aparece mudo, e o surdo de verdade continua.
    try t.expectEqual(Flags{ .mute = true }, noFio(false, false, true, false));
    try t.expectEqual(Flags{ .mute = true, .deaf = true }, noFio(false, true, true, false));
    // Falso surdo: aparece mudo e surdo.
    try t.expectEqual(Flags{ .mute = true, .deaf = true }, noFio(false, false, false, true));
    try t.expectEqual(Flags{ .mute = true, .deaf = true }, noFio(false, false, true, true));
}

test "IDENTIFY e RESUME da voz: server_id é o canal numa DM" {
    const a = t.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    try writeIdentify(&out, a, 0, 900001, 1000, "sess", "tk\"x", 1, .nenhum);
    try t.expectEqualStrings(
        "{\"op\":0,\"d\":{\"server_id\":\"900001\",\"user_id\":\"1000\",\"session_id\":\"sess\",\"token\":\"tk\\\"x\",\"video\":false,\"max_dave_protocol_version\":1}}",
        out.items,
    );
    out.clearRetainingCapacity();
    try writeIdentify(&out, a, 42, 500014, 1000, "s", "t", 1, .nenhum);
    try t.expect(std.mem.indexOf(u8, out.items, "\"server_id\":\"42\"") != null);
    // Recebendo vídeo: `video` true e nenhuma camada nossa.
    out.clearRetainingCapacity();
    try writeIdentify(&out, a, 42, 500014, 1000, "s", "t", 1, .recebe);
    try t.expect(std.mem.indexOf(u8, out.items, "\"video\":true,\"streams\":[],\"max_dave_protocol_version\":1}}") != null);
    // A call: pede a camada da nossa câmera.
    out.clearRetainingCapacity();
    try writeIdentify(&out, a, 42, 500014, 1000, "s", "t", 1, .camera);
    try t.expect(std.mem.indexOf(u8, out.items, "\"video\":true,\"streams\":[{\"type\":\"video\",\"rid\":\"100\",\"quality\":100}],\"max_dave_protocol_version\":1}}") != null);
    // A nossa transmissão: a camada de tela, no servidor da transmissão (o rtc_server_id).
    out.clearRetainingCapacity();
    try writeIdentify(&out, a, 30, 29, 1000, "s", "t", 1, .tela);
    try t.expect(std.mem.indexOf(u8, out.items, "\"server_id\":\"30\"") != null);
    try t.expect(std.mem.indexOf(u8, out.items, "\"video\":true,\"streams\":[{\"type\":\"screen\",\"rid\":\"100\",\"quality\":100}],\"max_dave_protocol_version\":1}}") != null);
    out.clearRetainingCapacity();
    try writeResume(&out, a, 0, 900001, "s", "t", 7);
    try t.expectEqualStrings("{\"op\":7,\"d\":{\"server_id\":\"900001\",\"session_id\":\"s\",\"token\":\"t\",\"seq_ack\":7}}", out.items);
    try t.expectEqual(@as(Id, 900001), serverId(0, 900001));
    try t.expectEqual(@as(Id, 42), serverId(42, 900001));
}

test "recusar: stop-ringing só com o nosso id" {
    var b: [64]u8 = undefined;
    try t.expectEqualStrings("{\"recipients\":[\"1000\"]}", stopRingingBody(&b, 1000).?);
    try t.expectEqualStrings("{\"recipients\":null}", ring_body);
}

test "CALL_CREATE / CALL_UPDATE / CALL_DELETE" {
    const a = t.allocator;
    const create =
        \\{"channel_id":"900001","message_id":"77","region":"brazil","ringing":["1000","1003"],"voice_states":[{"user_id":"1001","channel_id":"900001"}]}
    ;
    const p1 = try std.json.parseFromSlice(std.json.Value, a, create, .{});
    defer p1.deinit();
    const c1 = parse(p1.value, 1000, false).?;
    try t.expectEqual(@as(Id, 900001), c1.channel);
    try t.expect(c1.ringing_me and !c1.ended);
    try t.expectEqual(@as(u8, 1), c1.ringing);
    // Atendeu em outro aparelho (ou recusou): sai do `ringing`.
    const p2 = try std.json.parseFromSlice(std.json.Value, a, "{\"channel_id\":\"900001\",\"ringing\":[]}", .{});
    defer p2.deinit();
    const c2 = parse(p2.value, 1000, false).?;
    try t.expect(!c2.ringing_me and c2.ringing == 0);
    const p3 = try std.json.parseFromSlice(std.json.Value, a, "{\"channel_id\":\"900001\",\"unavailable\":false}", .{});
    defer p3.deinit();
    try t.expect(parse(p3.value, 1000, true).?.ended);
    // Sem canal não vale.
    const p4 = try std.json.parseFromSlice(std.json.Value, a, "{\"ringing\":[\"1000\"]}", .{});
    defer p4.deinit();
    try t.expect(parse(p4.value, 1000, false) == null);
}
