//! O vídeo nas mensagens dos dois gateways, sem rede (testável).
//!
//! Gateway de voz: o `video` e o `streams` do IDENTIFY, os codecs do Select Protocol (só os
//! que o FFmpeg carregado decodifica, cada um com o número de payload e o do RTX de
//! core/video_rtp.zig, `encode` false nesta fase), o op 12 que mandamos (o nosso áudio,
//! nenhum vídeo) e o que chega de cada pessoa (de quem é cada SSRC de vídeo e o RTX dele), e
//! o op 15 (Media Sink Wants: queremos ou não receber vídeo).
//!
//! Gateway principal (Go Live): a chave da transmissão, os ops 20 (assistir) e 19 (parar) e
//! o que vem em STREAM_CREATE, STREAM_SERVER_UPDATE, STREAM_UPDATE e STREAM_DELETE.
const std = @import("std");
const j = @import("jsonx.zig");
const rtp = @import("../core/video_rtp.zig");
const Id = @import("../core/types.zig").Id;
const Value = std.json.Value;

/// Os codecs que dá para decodificar agora (o FFmpeg carregado e os decodificadores dele).
pub const Oferta = packed struct(u8) {
    h264: bool = false,
    vp8: bool = false,
    av1: bool = false,
    _pad: u5 = 0,

    pub fn tem(o: Oferta, c: rtp.Codec) bool {
        return switch (c) {
            .h264 => o.h264,
            .vp8 => o.vp8,
            .av1 => o.av1,
        };
    }

    pub fn alguma(o: Oferta) bool {
        return o.h264 or o.vp8 or o.av1;
    }
};

/// A lista `codecs` do Select Protocol: o Opus de sempre (120) e, na ordem de preferência
/// de core/video_rtp.zig, cada vídeo que decodificamos, com `priority` 1000, 2000…
pub fn writeCodecs(out: *std.ArrayList(u8), a: std.mem.Allocator, o: Oferta) !void {
    try out.appendSlice(a, "[{\"name\":\"opus\",\"type\":\"audio\",\"priority\":1000,\"payload_type\":120}");
    var prio: u32 = 1000;
    for (rtp.tipos) |tp| {
        if (!o.tem(tp.codec)) continue;
        try out.print(a, ",{{\"name\":\"{s}\",\"type\":\"video\",\"priority\":{d},\"payload_type\":{d},\"rtx_payload_type\":{d},\"encode\":false,\"decode\":true}}", .{ tp.nome, prio, tp.pt, tp.rtx });
        prio += 1000;
    }
    try out.append(a, ']');
}

/// Op 1 (Select Protocol). Sem vídeo, igual ao de antes (sem `codecs`: o servidor fica no
/// Opus 120 e não manda vídeo).
pub fn writeSelectProtocol(out: *std.ArrayList(u8), a: std.mem.Allocator, ip: []const u8, port: u16, mode: []const u8, o: Oferta) !void {
    try out.appendSlice(a, "{\"op\":1,\"d\":{\"protocol\":\"udp\",\"data\":{\"address\":");
    try j.writeString(out, a, ip);
    try out.print(a, ",\"port\":{d},\"mode\":", .{port});
    try j.writeString(out, a, mode);
    try out.append(a, '}');
    if (o.alguma()) {
        try out.appendSlice(a, ",\"codecs\":");
        try writeCodecs(out, a, o);
    }
    try out.appendSlice(a, "}}");
}

/// Op 14 (Session Update) que mandamos: os codecs de novo, agora com os de vídeo. A call
/// abre sem carregar o FFmpeg; quando a primeira câmera aparece na tela, ele carrega e os
/// codecs vão por aqui (a documentação diz que dá para mudar a qualquer hora).
pub fn writeOp14(out: *std.ArrayList(u8), a: std.mem.Allocator, o: Oferta) !void {
    try out.appendSlice(a, "{\"op\":14,\"d\":{\"codecs\":");
    try writeCodecs(out, a, o);
    try out.appendSlice(a, "}}");
}

/// Op 12 que mandamos: o nosso SSRC de áudio e nenhum vídeo. Tem que sair antes de receber
/// vídeo (senão o Discord derruba por SSRC inválido).
pub fn op12SemVideo(buf: []u8, audio_ssrc: u32) ?[]const u8 {
    return std.fmt.bufPrint(buf, "{{\"op\":12,\"d\":{{\"audio_ssrc\":{d},\"video_ssrc\":0,\"rtx_ssrc\":0,\"streams\":[]}}}}", .{audio_ssrc}) catch null;
}

/// Op 15 (Media Sink Wants): `qualidade` 100 pede o melhor de todo vídeo; 0, nenhum.
pub fn op15(buf: []u8, qualidade: u8) ?[]const u8 {
    return std.fmt.bufPrint(buf, "{{\"op\":15,\"d\":{{\"any\":{d}}}}}", .{@min(qualidade, 100)}) catch null;
}

/// Um SSRC de vídeo de alguém e o do RTX dele (0 = sem).
pub const Fonte = struct { ssrc: u32, rtx: u32 = 0 };

/// O op 12 que chega: o vídeo de uma pessoa.
pub const Op12 = struct {
    user: Id,
    audio_ssrc: u32 = 0,
    fontes: [4]Fonte = undefined,
    n: usize = 0,
    /// Veio a lista `streams`: ela é o retrato inteiro (o que não está nela saiu).
    retrato: bool = false,
    /// `video_ssrc` 0 sem nenhuma camada: a pessoa desligou o vídeo.
    desligou: bool = false,

    pub fn slice(o: *const Op12) []const Fonte {
        return o.fontes[0..o.n];
    }

    fn add(o: *Op12, f: Fonte) void {
        for (o.fontes[0..o.n]) |*x| if (x.ssrc == f.ssrc) {
            if (f.rtx != 0) x.rtx = f.rtx;
            return;
        };
        if (o.n == o.fontes.len) return;
        o.fontes[o.n] = f;
        o.n += 1;
    }
};

fn ssrcOf(v: ?Value) ?u32 {
    const x = j.int(v) orelse return null;
    if (x < 0 or x > std.math.maxInt(u32)) return null;
    return @intCast(x);
}

pub fn parseOp12(d: Value) ?Op12 {
    const user = j.id(j.get(d, "user_id")) orelse return null;
    var o: Op12 = .{ .user = user, .audio_ssrc = ssrcOf(j.get(d, "audio_ssrc")) orelse 0 };
    const principal = ssrcOf(j.get(d, "video_ssrc"));
    if (principal) |v| if (v != 0) o.add(.{ .ssrc = v, .rtx = ssrcOf(j.get(d, "rtx_ssrc")) orelse 0 });
    if (j.get(d, "streams")) |streams| if (streams == .array) {
        o.retrato = true;
        for (streams.array.items) |s| {
            const tipo = j.str(j.get(s, "type")) orelse "video";
            if (!std.mem.eql(u8, tipo, "video") and !std.mem.eql(u8, tipo, "screen")) continue;
            const v = ssrcOf(j.get(s, "ssrc")) orelse continue;
            if (v == 0) continue;
            // Sem `rtx_ssrc` num vídeo negociado, o RTX é o seguinte (a documentação).
            o.add(.{ .ssrc = v, .rtx = ssrcOf(j.get(s, "rtx_ssrc")) orelse v +% 1 });
        }
    };
    o.desligou = o.n == 0 and principal != null and principal.? == 0;
    return o;
}

// --- Go Live ---------------------------------------------------------------------

pub const max_chave = 128;

/// De quem é a transmissão e onde: `guild:<servidor>:<canal>:<pessoa>` num servidor e
/// `call:<canal>:<pessoa>` numa DM ou grupo (`guild` 0).
pub const Alvo = struct { guild: Id = 0, channel: Id, user: Id };

pub fn chave(buf: []u8, alvo: Alvo) ?[]const u8 {
    if (alvo.guild != 0) return std.fmt.bufPrint(buf, "guild:{d}:{d}:{d}", .{ alvo.guild, alvo.channel, alvo.user }) catch null;
    return std.fmt.bufPrint(buf, "call:{d}:{d}", .{ alvo.channel, alvo.user }) catch null;
}

fn idDe(s: []const u8) ?Id {
    const v = std.fmt.parseInt(Id, s, 10) catch return null;
    return if (v == 0) null else v;
}

pub fn parseChave(k: []const u8) ?Alvo {
    if (k.len > max_chave) return null;
    var it = std.mem.splitScalar(u8, k, ':');
    const tipo = it.next() orelse return null;
    var alvo: Alvo = .{ .channel = 0, .user = 0 };
    if (std.mem.eql(u8, tipo, "guild")) {
        alvo.guild = idDe(it.next() orelse return null) orelse return null;
    } else if (!std.mem.eql(u8, tipo, "call")) return null;
    alvo.channel = idDe(it.next() orelse return null) orelse return null;
    alvo.user = idDe(it.next() orelse return null) orelse return null;
    if (it.next() != null) return null;
    return alvo;
}

/// Op 20 (assistir) e op 19 (parar de assistir; de quem transmite, encerra).
pub fn op20(buf: []u8, k: []const u8) ?[]const u8 {
    return opChave(buf, 20, k);
}

pub fn op19(buf: []u8, k: []const u8) ?[]const u8 {
    return opChave(buf, 19, k);
}

fn opChave(buf: []u8, op: u8, k: []const u8) ?[]const u8 {
    // A chave é nossa (números e dois-pontos), mas nada de aspas soltas no JSON.
    if (parseChave(k) == null) return null;
    return std.fmt.bufPrint(buf, "{{\"op\":{d},\"d\":{{\"stream_key\":\"{s}\"}}}}", .{ op, k }) catch null;
}

/// Uma chave guardada (cabe no maior formato).
pub const Chave = struct {
    buf: [max_chave]u8 = undefined,
    len: u8 = 0,

    pub fn de(k: []const u8) ?Chave {
        if (k.len == 0 or k.len > max_chave) return null;
        var c: Chave = .{ .len = @intCast(k.len) };
        @memcpy(c.buf[0..k.len], k);
        return c;
    }

    pub fn slice(c: *const Chave) []const u8 {
        return c.buf[0..c.len];
    }

    pub fn eql(c: *const Chave, k: []const u8) bool {
        return std.mem.eql(u8, c.slice(), k);
    }
};

/// STREAM_CREATE e STREAM_UPDATE.
pub const Criada = struct {
    chave: Chave,
    /// O `server_id` do IDENTIFY da conexão de voz da transmissão (só no CREATE; 0 no UPDATE).
    rtc_server: Id = 0,
    rtc_channel: Id = 0,
    espectadores: u16 = 0,
    pausada: bool = false,
};

pub fn parseCriada(d: Value) ?Criada {
    var c: Criada = .{ .chave = Chave.de(j.str(j.get(d, "stream_key")) orelse return null) orelse return null };
    if (parseChave(c.chave.slice()) == null) return null;
    c.rtc_server = j.id(j.get(d, "rtc_server_id")) orelse 0;
    c.rtc_channel = j.id(j.get(d, "rtc_channel_id")) orelse 0;
    c.espectadores = @intCast(@min(j.array(j.get(d, "viewer_ids")).len, std.math.maxInt(u16)));
    if (j.get(d, "paused")) |p| c.pausada = p == .bool and p.bool;
    return c;
}

/// STREAM_SERVER_UPDATE: o endereço e o token da conexão de voz da transmissão. Sem
/// endereço, o servidor foi embora e outro vem (desconecta e espera).
pub const Servidor = struct { chave: Chave, endpoint: ?[]const u8, token: []const u8 };

pub fn parseServidor(d: Value) ?Servidor {
    const k = Chave.de(j.str(j.get(d, "stream_key")) orelse return null) orelse return null;
    const token = j.str(j.get(d, "token")) orelse return null;
    if (token.len == 0 or token.len > 255) return null;
    const ep = j.str(j.get(d, "endpoint"));
    if (ep) |e| if (e.len == 0 or e.len > 255) return null;
    return .{ .chave = k, .endpoint = ep, .token = token };
}

/// Por que a transmissão acabou (STREAM_DELETE `reason`).
pub const Motivo = @import("../core/transmissao.zig").Motivo;

pub const Apagada = struct { chave: Chave, motivo: Motivo = .outro, fora_do_ar: bool = false };

pub fn parseApagada(d: Value) ?Apagada {
    var a: Apagada = .{ .chave = Chave.de(j.str(j.get(d, "stream_key")) orelse return null) orelse return null };
    const r = j.str(j.get(d, "reason")) orelse "";
    const tabela = [_]struct { []const u8, Motivo }{
        .{ "user_requested", .pedido },
        .{ "stream_ended", .acabou },
        .{ "stream_full", .cheia },
        .{ "unauthorized", .sem_permissao },
        .{ "safety_guild_rate_limited", .limite },
    };
    for (tabela) |x| if (std.mem.eql(u8, r, x[0])) {
        a.motivo = x[1];
    };
    if (j.get(d, "unavailable")) |u| a.fora_do_ar = u == .bool and u.bool;
    return a;
}

/// O grupo do DAVE da conexão da transmissão. O Discord não documenta; o que se vê nos
/// clientes é o `rtc_server_id` menos um. 0: não dá.
pub fn grupoDave(rtc_server: Id) Id {
    return if (rtc_server > 1) rtc_server - 1 else 0;
}

// --- Testes --------------------------------------------------------------------------

const t = std.testing;

fn parse(a: std.mem.Allocator, s: []const u8) !std.json.Parsed(Value) {
    return std.json.parseFromSlice(Value, a, s, .{});
}

test "vídeo: codecs do Select Protocol só com o que decodifica, na ordem da preferência" {
    const a = t.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    try writeSelectProtocol(&out, a, "1.2.3.4", 5000, "aead_xchacha20_poly1305_rtpsize", .{});
    // Sem vídeo, igual ao de antes.
    try t.expectEqualStrings("{\"op\":1,\"d\":{\"protocol\":\"udp\",\"data\":{\"address\":\"1.2.3.4\",\"port\":5000,\"mode\":\"aead_xchacha20_poly1305_rtpsize\"}}}", out.items);
    out.clearRetainingCapacity();
    try writeSelectProtocol(&out, a, "1.2.3.4", 5000, "aead_xchacha20_poly1305_rtpsize", .{ .h264 = true, .vp8 = true });
    try t.expectEqualStrings("{\"op\":1,\"d\":{\"protocol\":\"udp\",\"data\":{\"address\":\"1.2.3.4\",\"port\":5000,\"mode\":\"aead_xchacha20_poly1305_rtpsize\"},\"codecs\":[" ++
        "{\"name\":\"opus\",\"type\":\"audio\",\"priority\":1000,\"payload_type\":120}," ++
        "{\"name\":\"H264\",\"type\":\"video\",\"priority\":1000,\"payload_type\":101,\"rtx_payload_type\":102,\"encode\":false,\"decode\":true}," ++
        "{\"name\":\"VP8\",\"type\":\"video\",\"priority\":2000,\"payload_type\":103,\"rtx_payload_type\":104,\"encode\":false,\"decode\":true}]}}", out.items);
    out.clearRetainingCapacity();
    try writeCodecs(&out, a, .{ .h264 = true, .vp8 = true, .av1 = true });
    const p = try parse(a, out.items);
    defer p.deinit();
    const list = p.value.array.items;
    try t.expectEqual(@as(usize, 4), list.len);
    try t.expectEqualStrings("AV1", j.str(j.get(list[1], "name")).?);
    try t.expectEqual(@as(i64, 105), j.int(j.get(list[1], "payload_type")).?);
    try t.expectEqual(@as(i64, 1000), j.int(j.get(list[1], "priority")).?);
    try t.expectEqual(@as(i64, 3000), j.int(j.get(list[3], "priority")).?);
    // Cada payload aponta de volta para o codec certo.
    for (list[1..]) |cv| {
        const pt: u8 = @intCast(j.int(j.get(cv, "payload_type")).?);
        const rtx: u8 = @intCast(j.int(j.get(cv, "rtx_payload_type")).?);
        try t.expect(!rtp.doPt(pt).?.rtx and rtp.doPt(rtx).?.rtx);
        try t.expectEqual(rtp.doPt(pt).?.codec, rtp.doPt(rtx).?.codec);
    }
    try t.expect(!(Oferta{}).alguma());
}

test "vídeo: op 12, op 14 e op 15 que mandamos" {
    const a = t.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    try writeOp14(&out, a, .{ .vp8 = true });
    try t.expectEqualStrings("{\"op\":14,\"d\":{\"codecs\":[{\"name\":\"opus\",\"type\":\"audio\",\"priority\":1000,\"payload_type\":120},{\"name\":\"VP8\",\"type\":\"video\",\"priority\":1000,\"payload_type\":103,\"rtx_payload_type\":104,\"encode\":false,\"decode\":true}]}}", out.items);
    var b: [128]u8 = undefined;
    try t.expectEqualStrings("{\"op\":12,\"d\":{\"audio_ssrc\":4242,\"video_ssrc\":0,\"rtx_ssrc\":0,\"streams\":[]}}", op12SemVideo(&b, 4242).?);
    try t.expectEqualStrings("{\"op\":15,\"d\":{\"any\":100}}", op15(&b, 100).?);
    try t.expectEqualStrings("{\"op\":15,\"d\":{\"any\":0}}", op15(&b, 0).?);
    try t.expectEqualStrings("{\"op\":15,\"d\":{\"any\":100}}", op15(&b, 250).?);
}

test "vídeo: op 12 que chega diz de quem é cada SSRC de vídeo e o RTX" {
    const a = t.allocator;
    const p1 = try parse(a,
        \\{"user_id":"77","audio_ssrc":700,"video_ssrc":710,"rtx_ssrc":711,"streams":[{"type":"video","rid":"100","ssrc":710,"rtx_ssrc":711,"active":true,"quality":100},{"type":"video","rid":"50","ssrc":720,"active":true,"quality":50},{"type":"test","ssrc":730}]}
    );
    defer p1.deinit();
    const o = parseOp12(p1.value).?;
    try t.expectEqual(@as(Id, 77), o.user);
    try t.expectEqual(@as(u32, 700), o.audio_ssrc);
    try t.expect(o.retrato and !o.desligou);
    try t.expectEqual(@as(usize, 2), o.n);
    try t.expectEqual(Fonte{ .ssrc = 710, .rtx = 711 }, o.slice()[0]);
    // Sem rtx_ssrc: o seguinte.
    try t.expectEqual(Fonte{ .ssrc = 720, .rtx = 721 }, o.slice()[1]);
    // Desligou a câmera: video_ssrc 0 e a lista vazia.
    const p2 = try parse(a, "{\"user_id\":\"77\",\"audio_ssrc\":700,\"video_ssrc\":0,\"rtx_ssrc\":0,\"streams\":[]}");
    defer p2.deinit();
    const o2 = parseOp12(p2.value).?;
    try t.expect(o2.desligou and o2.retrato and o2.n == 0);
    // Só o áudio (sem dizer nada do vídeo): não desliga ninguém.
    const p3 = try parse(a, "{\"user_id\":\"77\",\"audio_ssrc\":700}");
    defer p3.deinit();
    const o3 = parseOp12(p3.value).?;
    try t.expect(!o3.desligou and !o3.retrato and o3.n == 0);
    // SSRC fora do u32 e sem pessoa: fora.
    const p4 = try parse(a, "{\"user_id\":\"77\",\"video_ssrc\":99999999999}");
    defer p4.deinit();
    try t.expectEqual(@as(usize, 0), parseOp12(p4.value).?.n);
    const p5 = try parse(a, "{\"video_ssrc\":5}");
    defer p5.deinit();
    try t.expect(parseOp12(p5.value) == null);
}

test "transmissão: a chave de um servidor e de uma call, e os ops 20 e 19" {
    var b: [160]u8 = undefined;
    const k1 = chave(&b, .{ .guild = 839502008108580904, .channel = 850360749460553769, .user = 852892297661906993 }).?;
    try t.expectEqualStrings("guild:839502008108580904:850360749460553769:852892297661906993", k1);
    const a1 = parseChave(k1).?;
    try t.expectEqual(@as(Id, 852892297661906993), a1.user);
    try t.expectEqual(@as(Id, 850360749460553769), a1.channel);
    var b2: [160]u8 = undefined;
    const k2 = chave(&b2, .{ .channel = 1110739331624210483, .user = 852892297661906993 }).?;
    try t.expectEqualStrings("call:1110739331624210483:852892297661906993", k2);
    try t.expectEqual(@as(Id, 0), parseChave(k2).?.guild);
    try t.expect(parseChave("test:852892297661906993") == null);
    try t.expect(parseChave("guild:1:2") == null);
    try t.expect(parseChave("call:1:2:3") == null);
    try t.expect(parseChave("call:0:2") == null);
    try t.expect(parseChave("call:1:x") == null);
    var ob: [200]u8 = undefined;
    try t.expectEqualStrings("{\"op\":20,\"d\":{\"stream_key\":\"call:1110739331624210483:852892297661906993\"}}", op20(&ob, k2).?);
    try t.expectEqualStrings("{\"op\":19,\"d\":{\"stream_key\":\"call:1110739331624210483:852892297661906993\"}}", op19(&ob, k2).?);
    try t.expect(op20(&ob, "call:1:2\",\"x\":\"") == null);
    try t.expectEqual(@as(Id, 29), grupoDave(30));
    try t.expectEqual(@as(Id, 0), grupoDave(0));
}

test "transmissão: STREAM_CREATE, SERVER_UPDATE, UPDATE e DELETE" {
    const a = t.allocator;
    const p1 = try parse(a,
        \\{"stream_key":"guild:10:20:2","rtc_server_id":"30","rtc_channel_id":"31","region":"brazil","viewer_ids":["5","6","7"],"paused":false}
    );
    defer p1.deinit();
    const c = parseCriada(p1.value).?;
    try t.expect(c.chave.eql("guild:10:20:2"));
    try t.expectEqual(@as(Id, 30), c.rtc_server);
    try t.expectEqual(@as(Id, 31), c.rtc_channel);
    try t.expectEqual(@as(u16, 3), c.espectadores);
    try t.expect(!c.pausada);
    const p2 = try parse(a, "{\"stream_key\":\"guild:10:20:2\",\"viewer_ids\":[],\"paused\":true}");
    defer p2.deinit();
    const u = parseCriada(p2.value).?;
    try t.expect(u.pausada and u.espectadores == 0 and u.rtc_server == 0);
    const p3 = try parse(a, "{\"stream_key\":\"guild:10:20:2\",\"endpoint\":\"brazil1234.discord.media:443\",\"token\":\"tk\",\"guild_id\":null}");
    defer p3.deinit();
    const s = parseServidor(p3.value).?;
    try t.expectEqualStrings("brazil1234.discord.media:443", s.endpoint.?);
    try t.expectEqualStrings("tk", s.token);
    const p4 = try parse(a, "{\"stream_key\":\"guild:10:20:2\",\"endpoint\":null,\"token\":\"tk\"}");
    defer p4.deinit();
    try t.expect(parseServidor(p4.value).?.endpoint == null);
    const p5 = try parse(a, "{\"stream_key\":\"guild:10:20:2\",\"reason\":\"stream_full\",\"unavailable\":true}");
    defer p5.deinit();
    const del = parseApagada(p5.value).?;
    try t.expectEqual(Motivo.cheia, del.motivo);
    try t.expect(del.fora_do_ar);
    const p6 = try parse(a, "{\"stream_key\":\"guild:10:20:2\",\"reason\":\"invalid_channel\"}");
    defer p6.deinit();
    try t.expectEqual(Motivo.outro, parseApagada(p6.value).?.motivo);
    const p7 = try parse(a, "{\"stream_key\":\"lixo\",\"rtc_server_id\":\"30\"}");
    defer p7.deinit();
    try t.expect(parseCriada(p7.value) == null);
}
