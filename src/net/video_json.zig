//! O vídeo nas mensagens dos dois gateways, sem rede (testável).
//!
//! Gateway de voz: o `video` e o `streams` do IDENTIFY, os codecs do Select Protocol (os
//! que o FFmpeg carregado decodifica ou codifica, cada um com o número de payload e o do RTX
//! de core/video_rtp.zig e com `encode` e `decode` de verdade), o op 12 que mandamos (o
//! nosso áudio e, com a câmera ligada, o nosso vídeo), o que chega de cada pessoa (de quem é
//! cada SSRC de vídeo e o RTX dele), o op 15 (Media Sink Wants: queremos ou não receber
//! vídeo; o que chega diz se o servidor quer o nosso), os SSRCs que o READY dá para a nossa
//! câmera e o codec que o op 4 e o op 14 mandam usar.
//!
//! Gateway principal (Go Live): a chave da transmissão, os ops 20 (assistir) e 19 (parar),
//! os de quem transmite (18: criar; 22: pausar ou voltar; 19 também encerra), o op 5 do som
//! da tela (SOUNDSHARE) e o que vem em STREAM_CREATE, STREAM_SERVER_UPDATE, STREAM_UPDATE e
//! STREAM_DELETE.
const std = @import("std");
const j = @import("jsonx.zig");
const rtp = @import("../core/video_rtp.zig");
const Id = @import("../core/types.zig").Id;
const Value = std.json.Value;

/// Os codecs que dá para decodificar agora (o FFmpeg carregado e os decodificadores dele)
/// e os que dá para codificar (a nossa câmera; o AV1 nunca).
pub const Oferta = packed struct(u8) {
    h264: bool = false,
    vp8: bool = false,
    av1: bool = false,
    enc_h264: bool = false,
    enc_vp8: bool = false,
    _pad: u3 = 0,

    pub fn tem(o: Oferta, c: rtp.Codec) bool {
        return switch (c) {
            .h264 => o.h264,
            .vp8 => o.vp8,
            .av1 => o.av1,
        };
    }

    pub fn codifica(o: Oferta, c: rtp.Codec) bool {
        return switch (c) {
            .h264 => o.enc_h264,
            .vp8 => o.enc_vp8,
            .av1 => false,
        };
    }

    pub fn alguma(o: Oferta) bool {
        return o.h264 or o.vp8 or o.av1;
    }

    pub fn algumaCodifica(o: Oferta) bool {
        return o.enc_h264 or o.enc_vp8;
    }

    pub fn vazia(o: Oferta) bool {
        return !o.alguma() and !o.algumaCodifica();
    }
};

/// A oferta da conexão de uma transmissão que vamos assistir: só decodifica, H264 e VP8, e o
/// H264 sai primeiro. O AV1 fica de fora: o servidor escolhe o codec da transmissão entre os
/// que todos decodificam, e com ele na lista podia escolher o que montamos com menos
/// garantia (o rodapé do DAVE no último OBU).
pub fn ofertaAssistir(o: Oferta) Oferta {
    return .{ .h264 = o.h264, .vp8 = o.vp8 };
}

/// A oferta da conexão da nossa transmissão: só H264, com `encode` e `decode`, como o app
/// oficial oferece ali. Com o VP8 junto, o servidor podia ficar com ele e o app oficial
/// recebia só o som. Sem codificador de H264 nenhum, o VP8 sozinho (senão não haveria
/// transmissão). `local`: a demonstração, que decodifica o eco de verdade (só o que o
/// FFmpeg decodifica).
pub fn ofertaTransmitir(o: Oferta, local: bool) Oferta {
    if (o.enc_h264) return .{ .h264 = if (local) o.h264 else true, .enc_h264 = true };
    if (o.enc_vp8) return .{ .vp8 = if (local) o.vp8 else true, .enc_vp8 = true };
    return .{};
}

/// O codec que vamos mandar: o que o Discord escolheu (op 4, op 14), se dá para codificar;
/// senão o H.264 (o padrão dele) ou o VP8. null: nada que dê.
pub fn codecEnvio(sessao: ?rtp.Codec, o: Oferta) ?rtp.Codec {
    if (sessao) |s| if (o.codifica(s)) return s;
    if (o.enc_h264) return .h264;
    if (o.enc_vp8) return .vp8;
    return null;
}

/// A lista `codecs` do Select Protocol: o Opus de sempre (120) e, na ordem de preferência
/// de core/video_rtp.zig, cada vídeo que decodificamos, com `priority` 1000, 2000…
pub fn writeCodecs(out: *std.ArrayList(u8), a: std.mem.Allocator, o: Oferta) !void {
    try out.appendSlice(a, "[{\"name\":\"opus\",\"type\":\"audio\",\"priority\":1000,\"payload_type\":120}");
    var prio: u32 = 1000;
    for (rtp.tipos) |tp| {
        const dec = o.tem(tp.codec);
        const enc = o.codifica(tp.codec);
        if (!dec and !enc) continue;
        try out.print(a, ",{{\"name\":\"{s}\",\"type\":\"video\",\"priority\":{d},\"payload_type\":{d},\"rtx_payload_type\":{d},\"encode\":{s},\"decode\":{s}}}", .{ tp.nome, prio, tp.pt, tp.rtx, if (enc) "true" else "false", if (dec) "true" else "false" });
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
    if (!o.vazia()) {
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

/// A nossa câmera no op 12: o SSRC e o RTX que o READY deu, o tamanho, os qps e a taxa.
pub const Camada = struct { ssrc: u32, rtx: u32, w: u16, h: u16, fps: u8, taxa: u32 };

/// Op 12 com a nossa câmera ligada: o áudio, o vídeo e a camada (RID "100", ativa).
pub fn op12Camera(buf: []u8, audio_ssrc: u32, c: Camada) ?[]const u8 {
    return std.fmt.bufPrint(buf, "{{\"op\":12,\"d\":{{\"audio_ssrc\":{d},\"video_ssrc\":{d},\"rtx_ssrc\":{d},\"streams\":[{{\"type\":\"video\",\"rid\":\"100\",\"ssrc\":{d},\"rtx_ssrc\":{d},\"active\":true,\"quality\":100,\"max_bitrate\":{d},\"max_framerate\":{d},\"max_resolution\":{{\"type\":\"fixed\",\"width\":{d},\"height\":{d}}}}}]}}}}", .{ audio_ssrc, c.ssrc, c.rtx, c.ssrc, c.rtx, c.taxa, c.fps, c.w, c.h }) catch null;
}

/// Os SSRCs que o READY deu para a nossa camada de vídeo (a de RID "100" que o IDENTIFY
/// pediu). Sem `rtx_ssrc`, o seguinte. null: o servidor não deu (sem vídeo nesta conexão).
pub fn readyCamada(d: Value, audio_ssrc: u32) ?Fonte {
    for (j.array(j.get(d, "streams"))) |st| {
        const tipo = j.str(j.get(st, "type")) orelse "video";
        if (!std.mem.eql(u8, tipo, "video")) continue;
        if (j.str(j.get(st, "rid"))) |r| if (!std.mem.eql(u8, r, "100")) continue;
        const v = ssrcOf(j.get(st, "ssrc")) orelse continue;
        const r = ssrcOf(j.get(st, "rtx_ssrc")) orelse v +% 1;
        if (v == 0 or r == 0 or v == r or v == audio_ssrc or r == audio_ssrc) return null;
        return .{ .ssrc = v, .rtx = r };
    }
    return null;
}

/// O codec de vídeo pelo nome que o Discord usa ("H264", "VP8", "AV1").
pub fn codecDeNome(nome: []const u8) ?rtp.Codec {
    if (std.ascii.eqlIgnoreCase(nome, "H264")) return .h264;
    if (std.ascii.eqlIgnoreCase(nome, "VP8")) return .vp8;
    if (std.ascii.eqlIgnoreCase(nome, "AV1") or std.ascii.eqlIgnoreCase(nome, "AV1X")) return .av1;
    return null;
}

/// O `video_codec` do op 4 (Session Description) ou do op 14 que chega. null: não veio ou
/// é um que não conhecemos.
pub fn codecSessao(d: Value) ?rtp.Codec {
    return codecDeNome(j.str(j.get(d, "video_codec")) orelse return null);
}

/// O op 15 que chega: quanto o servidor quer do nosso vídeo (a chave do nosso SSRC, ou
/// `any`). null: nada sobre nós.
pub fn querNosso(d: Value, ssrc: u32) ?u8 {
    if (d != .object) return null;
    var b: [12]u8 = undefined;
    const k = std.fmt.bufPrint(&b, "{d}", .{ssrc}) catch return null;
    const v = j.int(d.object.get(k)) orelse j.int(j.get(d, "any")) orelse return null;
    return @intCast(std.math.clamp(v, 0, 100));
}

/// Um vídeo no op 15 e quanto queremos dele (0 a 100).
pub const Quer = struct { ssrc: u32, q: u8 };

/// Op 15 (Media Sink Wants): cada vídeo que conhecemos com o seu valor e `any` 100 no resto.
/// Um `{"any":0}` faz o servidor de voz parar de mandar tudo, a voz também (no teste real,
/// "recebido: 0 pacotes de 2 pessoas"), então ele nunca sai: zero só num SSRC nomeado (uma
/// câmera que ninguém está olhando). E querer de novo um vídeo diz o SSRC dele com 100: só o
/// `any` não desfaz o zero que o servidor guardou para aquele SSRC.
pub fn op15Videos(buf: []u8, videos: []const Quer) ?[]const u8 {
    var w: std.Io.Writer = .fixed(buf);
    w.writeAll("{\"op\":15,\"d\":{") catch return null;
    for (videos) |v| w.print("\"{d}\":{d},", .{ v.ssrc, @min(v.q, 100) }) catch return null;
    w.writeAll("\"any\":100}}") catch return null;
    return w.buffered();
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

/// Op 18 (Create Stream): a nossa tela na call (`guild` 0: DM ou grupo, `type` "call").
/// O servidor da transmissão o Discord escolhe (`preferred_region` null).
pub fn op18(buf: []u8, guild: Id, channel: Id) ?[]const u8 {
    if (channel == 0) return null;
    if (guild != 0) return std.fmt.bufPrint(buf, "{{\"op\":18,\"d\":{{\"type\":\"guild\",\"guild_id\":\"{d}\",\"channel_id\":\"{d}\",\"preferred_region\":null}}}}", .{ guild, channel }) catch null;
    return std.fmt.bufPrint(buf, "{{\"op\":18,\"d\":{{\"type\":\"call\",\"guild_id\":null,\"channel_id\":\"{d}\",\"preferred_region\":null}}}}", .{channel}) catch null;
}

/// Op 22 (Set Stream Paused): só quem transmite.
pub fn op22(buf: []u8, k: []const u8, pausada: bool) ?[]const u8 {
    if (parseChave(k) == null) return null;
    return std.fmt.bufPrint(buf, "{{\"op\":22,\"d\":{{\"stream_key\":\"{s}\",\"paused\":{s}}}}}", .{ k, if (pausada) "true" else "false" }) catch null;
}

/// Um pedido do gateway principal sobre transmissões (18, 19, 20, 22), esperando a vez (o
/// gateway pronto e o teto de envio, em net/transmissao_net.zig).
pub const Pedido = struct { op: u8, chave: Chave, pausada: bool = false };

/// A fila dos pedidos: são de um clique, então quatro bastam; cheia, o mais velho sai.
pub const Fila = struct {
    itens: [4]Pedido = undefined,
    n: usize = 0,

    pub fn poe(f: *Fila, p: Pedido) void {
        if (f.n == f.itens.len) f.tira();
        f.itens[f.n] = p;
        f.n += 1;
    }

    pub fn primeiro(f: *const Fila) ?Pedido {
        return if (f.n > 0) f.itens[0] else null;
    }

    pub fn tira(f: *Fila) void {
        if (f.n == 0) return;
        std.mem.copyForwards(Pedido, f.itens[0 .. f.n - 1], f.itens[1..f.n]);
        f.n -= 1;
    }

    /// Começar a nossa: o op 18 e, logo atrás, o op 22 sem pausa. Para o servidor a
    /// transmissão pode nascer pausada, e quem assiste uma pausada no app oficial fica só
    /// com o som.
    pub fn transmitir(f: *Fila, k: Chave) void {
        f.poe(.{ .op = 18, .chave = k });
        f.poe(.{ .op = 22, .chave = k, .pausada = false });
    }
};

/// O JSON de um pedido. null: a chave não serve (o pedido vai fora).
pub fn pedidoJson(buf: []u8, p: Pedido) ?[]const u8 {
    const k = p.chave.slice();
    return switch (p.op) {
        20 => op20(buf, k),
        22 => op22(buf, k, p.pausada),
        18 => if (parseChave(k)) |a| op18(buf, a.guild, a.channel) else null,
        else => op19(buf, k),
    };
}

/// Entre dois "despausar" sozinhos, no mínimo isso (o servidor teimando não vira um vaivém).
pub const despausa_intervalo_ms: i64 = 3000;

/// O STREAM_CREATE ou STREAM_UPDATE da nossa diz `paused` sem a gente ter pausado: manda o
/// op 22 sem pausa de novo (no máximo um a cada `despausa_intervalo_ms`).
pub fn despausar(pausada_servidor: bool, pausada_por_nos: bool, agora: i64, ultimo: i64) bool {
    return pausada_servidor and !pausada_por_nos and agora - ultimo >= despausa_intervalo_ms;
}

/// Op 5 do gateway de voz da transmissão: este SSRC manda o som da tela (SOUNDSHARE, sem o
/// anel de quem fala).
pub fn op5Som(buf: []u8, ssrc: u32) ?[]const u8 {
    return std.fmt.bufPrint(buf, "{{\"op\":5,\"d\":{{\"speaking\":2,\"delay\":0,\"ssrc\":{d}}}}}", .{ssrc}) catch null;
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
        "{\"name\":\"VP8\",\"type\":\"video\",\"priority\":2000,\"payload_type\":105,\"rtx_payload_type\":106,\"encode\":false,\"decode\":true}]}}", out.items);
    out.clearRetainingCapacity();
    try writeCodecs(&out, a, .{ .h264 = true, .vp8 = true, .av1 = true });
    const p = try parse(a, out.items);
    defer p.deinit();
    const list = p.value.array.items;
    try t.expectEqual(@as(usize, 4), list.len);
    try t.expectEqualStrings("AV1", j.str(j.get(list[1], "name")).?);
    try t.expectEqual(@as(i64, 107), j.int(j.get(list[1], "payload_type")).?);
    try t.expectEqual(@as(i64, 108), j.int(j.get(list[1], "rtx_payload_type")).?);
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
    try t.expectEqualStrings("{\"op\":14,\"d\":{\"codecs\":[{\"name\":\"opus\",\"type\":\"audio\",\"priority\":1000,\"payload_type\":120},{\"name\":\"VP8\",\"type\":\"video\",\"priority\":1000,\"payload_type\":105,\"rtx_payload_type\":106,\"encode\":false,\"decode\":true}]}}", out.items);
    var b: [128]u8 = undefined;
    try t.expectEqualStrings("{\"op\":12,\"d\":{\"audio_ssrc\":4242,\"video_ssrc\":0,\"rtx_ssrc\":0,\"streams\":[]}}", op12SemVideo(&b, 4242).?);
    // Sem vídeo conhecido: só o `any` 100 (o som e o resto).
    try t.expectEqualStrings("{\"op\":15,\"d\":{\"any\":100}}", op15Videos(&b, &.{}).?);
    // Na call: zero só na câmera que ninguém olha, nunca "any":0 (que corta a voz).
    var b2: [96]u8 = undefined;
    try t.expectEqualStrings("{\"op\":15,\"d\":{\"4321\":0,\"99\":0,\"any\":100}}", op15Videos(&b2, &.{ .{ .ssrc = 4321, .q = 0 }, .{ .ssrc = 99, .q = 0 } }).?);
    try t.expect(std.mem.indexOf(u8, op15Videos(&b2, &.{.{ .ssrc = 7, .q = 0 }}).?, "\"any\":0") == null);
    // Voltando a olhar: o SSRC vai nomeado com 100 (só o `any` não desfaz o zero de antes).
    try t.expectEqualStrings("{\"op\":15,\"d\":{\"4321\":100,\"99\":0,\"any\":100}}", op15Videos(&b2, &.{ .{ .ssrc = 4321, .q = 100 }, .{ .ssrc = 99, .q = 0 } }).?);
    // Assistindo a uma transmissão: o vídeo de quem transmite (e o de antes) sempre em 100.
    try t.expectEqualStrings("{\"op\":15,\"d\":{\"710\":100,\"720\":100,\"any\":100}}", op15Videos(&b2, &.{ .{ .ssrc = 710, .q = 100 }, .{ .ssrc = 720, .q = 100 } }).?);
    try t.expectEqualStrings("{\"op\":15,\"d\":{\"5\":100,\"any\":100}}", op15Videos(&b2, &.{.{ .ssrc = 5, .q = 250 }}).?);
    // Sem espaço: nada sai, em vez de um JSON cortado.
    var pouco: [20]u8 = undefined;
    try t.expect(op15Videos(&pouco, &.{ .{ .ssrc = 4321, .q = 0 }, .{ .ssrc = 99, .q = 0 } }) == null);
    // O pior caso da recepção (32 vídeos de SSRC enorme) cabe no buffer dela.
    var muitos: [32]Quer = undefined;
    for (&muitos, 0..) |*m, i| m.* = .{ .ssrc = std.math.maxInt(u32) - @as(u32, @intCast(i)), .q = 100 };
    var grande: [768]u8 = undefined;
    try t.expect(op15Videos(&grande, &muitos) != null);
}

test "vídeo envio: codecs com encode, o op 12 da câmera, o READY, o op 4 e o op 15" {
    const a = t.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    // Decodifica H.264 e VP8, codifica só H.264: o VP8 vai com encode false.
    try writeOp14(&out, a, .{ .h264 = true, .vp8 = true, .enc_h264 = true });
    try t.expectEqualStrings("{\"op\":14,\"d\":{\"codecs\":[{\"name\":\"opus\",\"type\":\"audio\",\"priority\":1000,\"payload_type\":120}," ++
        "{\"name\":\"H264\",\"type\":\"video\",\"priority\":1000,\"payload_type\":101,\"rtx_payload_type\":102,\"encode\":true,\"decode\":true}," ++
        "{\"name\":\"VP8\",\"type\":\"video\",\"priority\":2000,\"payload_type\":105,\"rtx_payload_type\":106,\"encode\":false,\"decode\":true}]}}", out.items);
    // Só codifica (sem decodificador nenhum): ainda entra, com decode false.
    out.clearRetainingCapacity();
    try writeSelectProtocol(&out, a, "1.2.3.4", 5000, "aead_xchacha20_poly1305_rtpsize", .{ .enc_vp8 = true });
    try t.expect(std.mem.indexOf(u8, out.items, "{\"name\":\"VP8\",\"type\":\"video\",\"priority\":1000,\"payload_type\":105,\"rtx_payload_type\":106,\"encode\":true,\"decode\":false}") != null);
    // O op 12 com a câmera: o vídeo, o RTX e a camada inteira.
    var b: [512]u8 = undefined;
    const op = op12Camera(&b, 4242, .{ .ssrc = 4243, .rtx = 4244, .w = 1280, .h = 720, .fps = 30, .taxa = 2_500_000 }).?;
    try t.expectEqualStrings("{\"op\":12,\"d\":{\"audio_ssrc\":4242,\"video_ssrc\":4243,\"rtx_ssrc\":4244,\"streams\":[{\"type\":\"video\",\"rid\":\"100\",\"ssrc\":4243,\"rtx_ssrc\":4244,\"active\":true,\"quality\":100,\"max_bitrate\":2500000,\"max_framerate\":30,\"max_resolution\":{\"type\":\"fixed\",\"width\":1280,\"height\":720}}]}}", op);
    // E o que volta pelo leitor do op 12 (como os outros vão ver) é o mesmo SSRC e RTX.
    const dj = try std.fmt.allocPrint(a, "{{\"user_id\":\"9\",{s}", .{op[std.mem.indexOf(u8, op, "{\"audio").? + 1 .. op.len - 1]});
    defer a.free(dj);
    const pj = try parse(a, dj);
    defer pj.deinit();
    const lido = parseOp12(pj.value).?;
    try t.expectEqual(Fonte{ .ssrc = 4243, .rtx = 4244 }, lido.slice()[0]);
    // Desligada: de volta ao op 12 sem vídeo.
    try t.expect(std.mem.indexOf(u8, op12SemVideo(&b, 4242).?, "\"video_ssrc\":0") != null);
    // READY: a camada de RID 100 (a de 50, que não pedimos, fica de fora); sem rtx_ssrc, o seguinte.
    const r1 = try parse(a,
        \\{"ssrc":1001,"ip":"203.0.113.10","port":50000,"modes":[],"streams":[{"type":"video","ssrc":1002,"rtx_ssrc":1003,"rid":"100","quality":100,"active":false}]}
    );
    defer r1.deinit();
    try t.expectEqual(Fonte{ .ssrc = 1002, .rtx = 1003 }, readyCamada(r1.value, 1001).?);
    const r2 = try parse(a, "{\"ssrc\":1001,\"streams\":[{\"type\":\"video\",\"rid\":\"50\",\"ssrc\":1004},{\"type\":\"video\",\"rid\":\"100\",\"ssrc\":1006}]}");
    defer r2.deinit();
    try t.expectEqual(Fonte{ .ssrc = 1006, .rtx = 1007 }, readyCamada(r2.value, 1001).?);
    const r3 = try parse(a, "{\"ssrc\":1001,\"streams\":[]}");
    defer r3.deinit();
    try t.expect(readyCamada(r3.value, 1001) == null);
    // O mesmo SSRC do áudio: recusa (nada de chutar).
    const r4 = try parse(a, "{\"ssrc\":1001,\"streams\":[{\"type\":\"video\",\"rid\":\"100\",\"ssrc\":1001}]}");
    defer r4.deinit();
    try t.expect(readyCamada(r4.value, 1001) == null);
    // O codec do op 4 e o que dá para mandar.
    const s4 = try parse(a, "{\"mode\":\"x\",\"video_codec\":\"VP8\",\"audio_codec\":\"opus\"}");
    defer s4.deinit();
    try t.expectEqual(rtp.Codec.vp8, codecSessao(s4.value).?);
    try t.expectEqual(rtp.Codec.vp8, codecEnvio(.vp8, .{ .enc_h264 = true, .enc_vp8 = true }).?);
    try t.expectEqual(rtp.Codec.h264, codecEnvio(.av1, .{ .enc_h264 = true, .enc_vp8 = true }).?);
    try t.expectEqual(rtp.Codec.vp8, codecEnvio(.h264, .{ .enc_vp8 = true }).?);
    try t.expect(codecEnvio(.h264, .{ .h264 = true }) == null);
    try t.expectEqual(rtp.Codec.av1, codecDeNome("av1x").?);
    // O op 15 que chega: a chave do nosso SSRC vale mais que o `any`.
    const q1 = try parse(a, "{\"any\":100,\"4243\":0}");
    defer q1.deinit();
    try t.expectEqual(@as(?u8, 0), querNosso(q1.value, 4243));
    try t.expectEqual(@as(?u8, 100), querNosso(q1.value, 1));
    const q2 = try parse(a, "{\"pixelCounts\":{}}");
    defer q2.deinit();
    try t.expect(querNosso(q2.value, 4243) == null);
}

test "vídeo: a oferta de quem assiste uma transmissão e a da nossa transmissão" {
    const a = t.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    const tudo: Oferta = .{ .h264 = true, .vp8 = true, .av1 = true, .enc_h264 = true, .enc_vp8 = true };
    // Assistindo: só decodifica, H264 primeiro e VP8; nem AV1 nem `encode`.
    try writeCodecs(&out, a, ofertaAssistir(tudo));
    try t.expectEqualStrings("[{\"name\":\"opus\",\"type\":\"audio\",\"priority\":1000,\"payload_type\":120}," ++
        "{\"name\":\"H264\",\"type\":\"video\",\"priority\":1000,\"payload_type\":101,\"rtx_payload_type\":102,\"encode\":false,\"decode\":true}," ++
        "{\"name\":\"VP8\",\"type\":\"video\",\"priority\":2000,\"payload_type\":105,\"rtx_payload_type\":106,\"encode\":false,\"decode\":true}]", out.items);
    try t.expect(!ofertaAssistir(.{ .av1 = true }).alguma());
    // A nossa transmissão: só H264, codifica e decodifica (mesmo sem o decodificador aqui).
    out.clearRetainingCapacity();
    try writeCodecs(&out, a, ofertaTransmitir(.{ .vp8 = true, .enc_h264 = true, .enc_vp8 = true }, false));
    try t.expectEqualStrings("[{\"name\":\"opus\",\"type\":\"audio\",\"priority\":1000,\"payload_type\":120}," ++
        "{\"name\":\"H264\",\"type\":\"video\",\"priority\":1000,\"payload_type\":101,\"rtx_payload_type\":102,\"encode\":true,\"decode\":true}]", out.items);
    try t.expectEqual(rtp.Codec.h264, codecEnvio(.vp8, ofertaTransmitir(tudo, false)).?);
    // Sem codificador de H264: o VP8 sozinho; sem nenhum, nada.
    const so_vp8 = ofertaTransmitir(.{ .enc_vp8 = true }, false);
    try t.expect(so_vp8.vp8 and so_vp8.enc_vp8 and !so_vp8.h264 and !so_vp8.enc_h264);
    try t.expect(ofertaTransmitir(.{ .h264 = true, .vp8 = true }, false).vazia());
    // A demonstração decodifica o eco de verdade: só o que o FFmpeg decodifica.
    try t.expect(!ofertaTransmitir(.{ .enc_h264 = true }, true).h264);
    try t.expect(ofertaTransmitir(.{ .h264 = true, .enc_h264 = true }, true).h264);
}

test "transmissão nossa: o op 22 sem pausa vai logo atrás do op 18, e o despausar sozinho" {
    var kb: [max_chave]u8 = undefined;
    const k = Chave.de(chave(&kb, .{ .guild = 10, .channel = 20, .user = 2 }).?).?;
    var f: Fila = .{};
    f.transmitir(k);
    try t.expectEqual(@as(usize, 2), f.n);
    var b: [200]u8 = undefined;
    try t.expectEqualStrings("{\"op\":18,\"d\":{\"type\":\"guild\",\"guild_id\":\"10\",\"channel_id\":\"20\",\"preferred_region\":null}}", pedidoJson(&b, f.primeiro().?).?);
    f.tira();
    try t.expectEqualStrings("{\"op\":22,\"d\":{\"stream_key\":\"guild:10:20:2\",\"paused\":false}}", pedidoJson(&b, f.primeiro().?).?);
    f.tira();
    try t.expect(f.primeiro() == null);
    // Numa DM: o op 18 de call, e o op 22 com a chave da call.
    const kc = Chave.de(chave(&kb, .{ .channel = 30, .user = 2 }).?).?;
    f.transmitir(kc);
    try t.expectEqualStrings("{\"op\":18,\"d\":{\"type\":\"call\",\"guild_id\":null,\"channel_id\":\"30\",\"preferred_region\":null}}", pedidoJson(&b, f.itens[0]).?);
    try t.expectEqualStrings("{\"op\":22,\"d\":{\"stream_key\":\"call:30:2\",\"paused\":false}}", pedidoJson(&b, f.itens[1]).?);
    // Cheia: o mais velho sai, a ordem fica.
    f.poe(.{ .op = 19, .chave = k });
    f.poe(.{ .op = 20, .chave = k });
    f.poe(.{ .op = 22, .chave = k, .pausada = true });
    try t.expectEqual(@as(usize, 4), f.n);
    try t.expectEqual(@as(u8, 22), f.itens[0].op);
    try t.expectEqual(@as(u8, 19), f.itens[1].op);
    try t.expect(f.itens[3].pausada);
    // Chave que não serve: nada sai.
    const ruim: Pedido = .{ .op = 22, .chave = Chave.de("lixo").? };
    try t.expect(pedidoJson(&b, ruim) == null);
    // Despausar: só a nossa pausada pelo servidor, sem pausa nossa, e não toda hora.
    try t.expect(despausar(true, false, 10_000, 0));
    try t.expect(!despausar(false, false, 10_000, 0));
    try t.expect(!despausar(true, true, 10_000, 0));
    try t.expect(!despausar(true, false, 10_000, 10_000 - despausa_intervalo_ms + 1));
    try t.expect(despausar(true, false, 10_000, 10_000 - despausa_intervalo_ms));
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

test "transmissão nossa: op 18, op 22, op 19 e o op 5 do som" {
    var b: [200]u8 = undefined;
    try t.expectEqualStrings("{\"op\":18,\"d\":{\"type\":\"guild\",\"guild_id\":\"839502008108580904\",\"channel_id\":\"850360749460553769\",\"preferred_region\":null}}", op18(&b, 839502008108580904, 850360749460553769).?);
    try t.expectEqualStrings("{\"op\":18,\"d\":{\"type\":\"call\",\"guild_id\":null,\"channel_id\":\"1142105002492575794\",\"preferred_region\":null}}", op18(&b, 0, 1142105002492575794).?);
    try t.expect(op18(&b, 1, 0) == null);
    // A chave nossa: a mesma forma das outras, com o nosso id.
    var kb: [max_chave]u8 = undefined;
    const k = chave(&kb, .{ .guild = 10, .channel = 20, .user = 2 }).?;
    try t.expectEqualStrings("{\"op\":22,\"d\":{\"stream_key\":\"guild:10:20:2\",\"paused\":true}}", op22(&b, k, true).?);
    try t.expectEqualStrings("{\"op\":22,\"d\":{\"stream_key\":\"guild:10:20:2\",\"paused\":false}}", op22(&b, k, false).?);
    try t.expect(op22(&b, "guild:1:2\"", true) == null);
    try t.expectEqualStrings("{\"op\":19,\"d\":{\"stream_key\":\"guild:10:20:2\"}}", op19(&b, k).?);
    try t.expectEqualStrings("{\"op\":5,\"d\":{\"speaking\":2,\"delay\":0,\"ssrc\":4242}}", op5Som(&b, 4242).?);
    // O STREAM_CREATE da nossa: o mesmo leitor (quem assiste conta pelo viewer_ids).
    const a = t.allocator;
    const p = try parse(a, "{\"stream_key\":\"guild:10:20:2\",\"rtc_server_id\":\"30\",\"viewer_ids\":[\"5\",\"6\"],\"paused\":false}");
    defer p.deinit();
    const c = parseCriada(p.value).?;
    try t.expect(c.chave.eql(k));
    try t.expectEqual(@as(u16, 2), c.espectadores);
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
