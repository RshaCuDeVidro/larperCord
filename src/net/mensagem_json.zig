//! Partes de uma mensagem do Discord que não precisam de rede (testadas no `zig build
//! test`): a mensagem respondida que vem junto (`referenced_message`), o que a prévia da
//! resposta mostra dela, os cartões especiais das mensagens de sistema (o resultado de uma
//! enquete, o alerta do AutoMod), a chamada de uma DM e o que os cartões (embeds) têm além
//! do texto: campos lado a lado, o ícone e o link do autor, o ícone do rodapé e o horário.
const std = @import("std");
const types = @import("../core/types.zig");
const reply_preview = @import("../core/reply_preview.zig");
const media_flags = @import("../core/media_flags.zig");
const media_url = @import("media_url.zig");
const j = @import("jsonx.zig");
const Value = std.json.Value;
const Id = types.Id;

// --- A mensagem respondida -----------------------------------------------------------------

pub const Ref = union(enum) {
    /// O campo não veio: o Discord nem tentou buscar (não se sabe como ela está).
    desconhecida,
    /// Veio nulo: a mensagem respondida foi apagada.
    apagada,
    veio: Value,
};

/// O `referenced_message` de uma resposta (topics: só vem em REPLY, THREAD_STARTER_MESSAGE
/// e CONTEXT_MENU_COMMAND).
pub fn referenced(m: Value) Ref {
    const r = j.get(m, "referenced_message") orelse return .desconhecida;
    return switch (r) {
        .null => .apagada,
        .object => .{ .veio = r },
        else => .desconhecida,
    };
}

/// O que a prévia mostra da mensagem respondida (as mesmas regras de
/// core/reply_preview.zig, direto do JSON). O texto é uma fatia do JSON.
pub fn previa(m: Value) reply_preview.Label {
    const content = j.str(j.get(m, "content")) orelse "";
    if (content.len > 0) return .{ .kind = .text, .text = content };
    if (media_flags.flagsValue(j.int(j.get(m, "flags"))) & media_flags.msg_voice != 0) return .{ .kind = .voice };
    const stickers = j.array(j.get(m, "sticker_items"));
    if (stickers.len > 0) return .{ .kind = .sticker, .text = j.str(j.get(stickers[0], "name")) orelse "" };
    var files: usize = 0;
    var first_file: []const u8 = "";
    var images: usize = 0;
    var videos: usize = 0;
    for (j.array(j.get(m, "attachments"))) |a| {
        const ctype = j.str(j.get(a, "content_type")) orelse "";
        const image = (j.int(j.get(a, "width")) orelse 0) > 0 and (j.int(j.get(a, "height")) orelse 0) > 0;
        if (image) {
            if (std.mem.startsWith(u8, ctype, "video/")) videos += 1 else images += 1;
        } else {
            if (files == 0) first_file = j.str(j.get(a, "filename")) orelse "";
            files += 1;
        }
    }
    if (images + videos > 0) return .{ .kind = if (images == 0) .video else .image };
    if (files == 1) return .{ .kind = .file, .text = first_file };
    if (files > 1) return .{ .kind = .files };
    if (j.get(m, "poll")) |p| if (p == .object) {
        const q = if (j.get(p, "question")) |qv| j.str(j.get(qv, "text")) orelse "" else "";
        return .{ .kind = .poll, .text = q };
    };
    for (j.array(j.get(m, "embeds"))) |e| {
        for ([_][]const u8{ "title", "description" }) |k| if (j.str(j.get(e, k))) |s| if (s.len > 0) return .{ .kind = .embed, .text = s };
        if (j.get(e, "author")) |a| if (j.str(j.get(a, "name"))) |s| if (s.len > 0) return .{ .kind = .embed, .text = s };
    }
    return .{ .kind = .empty };
}

/// Até `max` bytes de `s`, sem cortar um caractere no meio.
pub fn corte(s: []const u8, max: usize) []const u8 {
    if (s.len <= max) return s;
    var n = max;
    while (n > 0 and (s[n] & 0xC0) == 0x80) n -= 1;
    return s[0..n];
}

// --- Cartões das mensagens de sistema --------------------------------------------------------

/// Os campos de um cartão de sistema viram pares nome/valor em `fields` (todos texto).
fn campo(e: Value, nome: []const u8) ?[]const u8 {
    for (j.array(j.get(e, "fields"))) |f| {
        const n = j.str(j.get(f, "name")) orelse continue;
        if (std.mem.eql(u8, n, nome)) return j.str(j.get(f, "value"));
    }
    return null;
}

fn numero(s: ?[]const u8) u64 {
    return std.fmt.parseInt(u64, s orelse return 0, 10) catch 0;
}

/// O primeiro cartão do tipo `kind` (o `type` do embed).
pub fn cartao(m: Value, kind: []const u8) ?Value {
    for (j.array(j.get(m, "embeds"))) |e| if (std.mem.eql(u8, j.str(j.get(e, "type")) orelse "", kind)) return e;
    return null;
}

pub const ResultadoEnquete = struct {
    pergunta: []const u8 = "",
    total: u64 = 0,
    /// Vazio = sem vencedor decidido (empate ou ninguém votou).
    vencedora: []const u8 = "",
    /// O emoji da vencedora: o caractere (Unicode) ou o nome (personalizado, sem o `:`).
    emoji: []const u8 = "",
    emoji_custom: bool = false,
    votos: u64 = 0,
};

/// POLL_RESULT (tipo 46): o cartão `poll_result`.
pub fn resultadoEnquete(e: Value) ResultadoEnquete {
    var r: ResultadoEnquete = .{
        .pergunta = campo(e, "poll_question_text") orelse "",
        .total = numero(campo(e, "total_votes")),
        .vencedora = campo(e, "victor_answer_text") orelse "",
        .votos = numero(campo(e, "victor_answer_votes")),
    };
    if (campo(e, "victor_answer_emoji_name")) |n| {
        r.emoji = n;
        r.emoji_custom = numero(campo(e, "victor_answer_emoji_id")) != 0;
    }
    return r;
}

pub const AlertaAutoMod = struct {
    regra: []const u8 = "",
    palavra: []const u8 = "",
    canal: Id = 0,
    bloqueada: bool = false,
    /// O texto que disparou a regra (a descrição do cartão).
    conteudo: []const u8 = "",
};

/// AUTO_MODERATION_ACTION (tipo 24): o cartão `auto_moderation_message`.
pub fn alertaAutoMod(e: Value) AlertaAutoMod {
    return .{
        .regra = campo(e, "rule_name") orelse "",
        .palavra = campo(e, "keyword") orelse "",
        .canal = numero(campo(e, "channel_id")),
        .bloqueada = std.mem.eql(u8, campo(e, "decision_outcome") orelse "", "blocked"),
        .conteudo = j.str(j.get(e, "description")) orelse "",
    };
}

pub const Chamada = struct {
    /// A gente estava na chamada.
    participou: bool,
    /// Quanto durou (s); null = ainda não acabou (ou o Discord não disse).
    duracao_s: ?i64,
};

/// CALL (tipo 3): `call.participants` e `call.ended_timestamp`, a partir da hora da mensagem.
pub fn chamada(m: Value, me: Id) Chamada {
    const cv = j.get(m, "call") orelse return .{ .participou = true, .duracao_s = null };
    var participou = false;
    for (j.array(j.get(cv, "participants"))) |p| if (j.id(p) == me) {
        participou = true;
    };
    const fim = j.isoTime(j.str(j.get(cv, "ended_timestamp")) orelse "");
    const inicio = j.isoTime(j.str(j.get(m, "timestamp")) orelse "");
    const dur: ?i64 = if (fim > 0 and inicio > 0 and fim >= inicio) fim - inicio else null;
    return .{ .participou = participou, .duracao_s = dur };
}

// --- O resto dos cartões ---------------------------------------------------------------------

/// O ícone de um cartão (autor, rodapé): só pelo proxy de mídia do Discord, que é quem o
/// app baixa (a imagem de um site qualquer veria o IP de quem lê).
pub fn icone(obj: ?Value) []const u8 {
    const o = obj orelse return "";
    const u = j.str(j.get(o, "proxy_icon_url")) orelse return "";
    return if (media_url.discordHost(u)) u else "";
}

/// O link do nome do autor (http ou https; o resto não abre).
pub fn linkAutor(e: Value) []const u8 {
    const a = j.get(e, "author") orelse return "";
    const u = j.str(j.get(a, "url")) orelse return "";
    return if (std.ascii.startsWithIgnoreCase(u, "https://") or std.ascii.startsWithIgnoreCase(u, "http://")) u else "";
}

/// O `timestamp` do cartão (s Unix; 0 = não tem).
pub fn horario(e: Value) i64 {
    return j.isoTime(j.str(j.get(e, "timestamp")) orelse "");
}

/// Quando a mensagem foi editada (o `edited_timestamp`), em segundos desde 1970, para a
/// dica do "(editado)". Null: não veio (a atualização que só completa os embeds), veio nulo
/// (nunca editada) ou não deu para ler.
pub fn editadaEm(m: Value) ?u32 {
    const ts = j.isoTime(j.str(j.get(m, "edited_timestamp")) orelse return null);
    if (ts <= 0 or ts > std.math.maxInt(u32)) return null;
    return @intCast(ts);
}

/// Os campos (até 25), com o `inline`. Textos alocados com `gpa`.
pub fn campos(gpa: std.mem.Allocator, e: Value) ![]types.EmbedField {
    var out: std.ArrayList(types.EmbedField) = .empty;
    errdefer {
        for (out.items) |f| {
            gpa.free(f.name);
            gpa.free(f.value);
        }
        out.deinit(gpa);
    }
    for (j.array(j.get(e, "fields"))) |fv| {
        if (out.items.len >= 25) break;
        const name = try gpa.dupe(u8, j.str(j.get(fv, "name")) orelse "");
        errdefer gpa.free(name);
        const value = try gpa.dupe(u8, j.str(j.get(fv, "value")) orelse "");
        errdefer gpa.free(value);
        const inl = if (j.get(fv, "inline")) |b| b == .bool and b.bool else false;
        try out.append(gpa, .{ .name = name, .value = value, .inline_ = inl });
    }
    return out.toOwnedSlice(gpa);
}

// --- Link direto para um vídeo -----------------------------------------------------------

/// Um link que é o próprio arquivo de vídeo (um .mp4 no CDN do Discord ou num site
/// qualquer). O Discord manda um embed `video` sem quem publicou e sem texto, só com o
/// `video` (às vezes com a miniatura que ele mesmo tirou do arquivo), e o app oficial
/// mostra como um vídeo anexado. Aqui também: vira anexo de vídeo (`embedAttachments` em
/// net/discord.zig) em vez de cartão. Os textos são fatias do JSON ou de `buf`.
pub const VideoDireto = struct {
    /// O arquivo pelo proxy de mídia, que devolve um quadro parado (`proxiedUrl` em
    /// net/media_url.zig pede o WebP).
    quadro: []const u8,
    /// O arquivo que toca aqui e que se salva.
    link: []const u8,
    /// O nome do arquivo (o fim do caminho; "" se não tem).
    nome: []const u8,
    w: u16,
    h: u16,
};

const proxy_anexos = "https://media.discordapp.net/attachments/";

fn nomeNoFim(url: []const u8) []const u8 {
    const path = url[0 .. std.mem.indexOfAny(u8, url, "?#") orelse url.len];
    const barra = std.mem.lastIndexOfScalar(u8, path, '/') orelse return "";
    return path[barra + 1 ..];
}

fn texto(v: Value, obj: []const u8, chave: []const u8) []const u8 {
    return if (j.get(v, obj)) |o| j.str(j.get(o, chave)) orelse "" else "";
}

fn lado(v: ?Value, chave: []const u8) u16 {
    const o = v orelse return 0;
    return @intCast(std.math.clamp(j.int(j.get(o, chave)) orelse 0, 0, 65535));
}

/// O embed `e` é só um arquivo de vídeo? `video` sem `provider`, título, descrição,
/// autor nem campos, com o arquivo num servidor do Discord (o CDN ou o proxy de mídia, que
/// é por onde o de um site de fora passa). O cartão do YouTube e dos outros sites (quem
/// publicou, o título, a página em `video.url`) não é: continua cartão.
pub fn videoDireto(buf: []u8, e: Value) ?VideoDireto {
    if (!std.mem.eql(u8, j.str(j.get(e, "type")) orelse "", "video")) return null;
    if (texto(e, "provider", "name").len > 0 or texto(e, "author", "name").len > 0) return null;
    const titulo: []const u8 = j.str(j.get(e, "title")) orelse "";
    const descricao: []const u8 = j.str(j.get(e, "description")) orelse "";
    if (titulo.len > 0 or descricao.len > 0) return null;
    if (j.array(j.get(e, "fields")).len > 0) return null;
    const v = j.get(e, "video") orelse return null;
    if (v != .object) return null;
    const url = j.str(j.get(v, "url")) orelse "";
    const proxy = j.str(j.get(v, "proxy_url")) orelse "";
    // O quadro: o anexo pelo proxy, no caminho dos anexos (que dá para renovar quando o
    // link vence ou nem tem assinatura: core/media_refresh.zig); sem ele, o link do CDN
    // levado para o proxy, com a mesma assinatura; o de um site de fora, pelo proxy dele.
    const quadro = if (std.mem.startsWith(u8, proxy, proxy_anexos))
        proxy
    else if (media_url.videoStill(buf, url)) |q|
        q
    else if (media_url.discordHost(proxy)) proxy else return null;
    // O proxy só tira o quadro de um vídeo que ele reconhece pela extensão.
    if (!media_url.isVideo(quadro)) return null;
    // Toca e salva do Discord: o arquivo no CDN, ou o de fora pelo proxy.
    const link = if (media_url.discordHost(url)) url else if (media_url.discordHost(proxy)) proxy else return null;
    // O tamanho do vídeo; sem ele, o da miniatura; sem nenhum, 16:9 (o espaço reservado).
    var w = lado(v, "width");
    var h = lado(v, "height");
    if (w == 0 or h == 0) {
        w = lado(j.get(e, "thumbnail"), "width");
        h = lado(j.get(e, "thumbnail"), "height");
    }
    if (w == 0 or h == 0) {
        w = 400;
        h = 225;
    }
    return .{ .quadro = quadro, .link = link, .nome = nomeNoFim(link), .w = w, .h = h };
}

// --- Testes ---------------------------------------------------------------------------

const t = std.testing;

fn parse(a: std.mem.Allocator, s: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, a, s, .{});
}

test "resposta: referenced_message que veio, que foi apagada e que nem veio" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const veio = try parse(a, "{\"type\":19,\"message_reference\":{\"message_id\":\"5\"},\"referenced_message\":{\"id\":\"5\",\"content\":\"oi\",\"author\":{\"id\":\"9\"}}}");
    try t.expect(referenced(veio) == .veio);
    try t.expectEqualStrings("oi", previa(referenced(veio).veio).text);
    try t.expect(referenced(try parse(a, "{\"type\":19,\"referenced_message\":null}")) == .apagada);
    try t.expect(referenced(try parse(a, "{\"type\":19,\"message_reference\":{\"message_id\":\"5\"}}")) == .desconhecida);
}

test "resposta: a prévia da original sem texto, direto do JSON" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const P = struct {
        fn of(ar: std.mem.Allocator, s: []const u8) !reply_preview.Label {
            return previa(try parse(ar, s));
        }
    };
    try t.expectEqual(reply_preview.Kind.file, (try P.of(a, "{\"content\":\"\",\"attachments\":[{\"filename\":\"r.pdf\"}]}")).kind);
    try t.expectEqualStrings("r.pdf", (try P.of(a, "{\"content\":\"\",\"attachments\":[{\"filename\":\"r.pdf\"}]}")).text);
    try t.expectEqual(reply_preview.Kind.files, (try P.of(a, "{\"attachments\":[{\"filename\":\"a\"},{\"filename\":\"b\"}]}")).kind);
    try t.expectEqual(reply_preview.Kind.image, (try P.of(a, "{\"attachments\":[{\"filename\":\"a.png\",\"width\":4,\"height\":4,\"content_type\":\"image/png\"}]}")).kind);
    try t.expectEqual(reply_preview.Kind.video, (try P.of(a, "{\"attachments\":[{\"filename\":\"a.mp4\",\"width\":4,\"height\":4,\"content_type\":\"video/mp4\"}]}")).kind);
    try t.expectEqual(reply_preview.Kind.voice, (try P.of(a, "{\"flags\":8192,\"attachments\":[{\"filename\":\"voice-message.ogg\"}]}")).kind);
    try t.expectEqualStrings("bom dia", (try P.of(a, "{\"sticker_items\":[{\"id\":\"1\",\"name\":\"bom dia\"}]}")).text);
    try t.expectEqualStrings("Qual?", (try P.of(a, "{\"poll\":{\"question\":{\"text\":\"Qual?\"}}}")).text);
    try t.expectEqualStrings("Status", (try P.of(a, "{\"embeds\":[{\"title\":\"Status\"}]}")).text);
    try t.expectEqual(reply_preview.Kind.empty, (try P.of(a, "{\"content\":\"\"}")).kind);
}

test "mensagem de sistema: o resultado da enquete" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try parse(a,
        \\{"type":46,"embeds":[{"type":"poll_result","fields":[
        \\{"name":"poll_question_text","value":"aliens?","inline":false},
        \\{"name":"victor_answer_votes","value":"3","inline":false},
        \\{"name":"total_votes","value":"5","inline":false},
        \\{"name":"victor_answer_id","value":"1","inline":false},
        \\{"name":"victor_answer_text","value":"sim","inline":false},
        \\{"name":"victor_answer_emoji_name","value":"👽","inline":false}]}]}
    );
    const r = resultadoEnquete(cartao(m, "poll_result").?);
    try t.expectEqualStrings("aliens?", r.pergunta);
    try t.expectEqualStrings("sim", r.vencedora);
    try t.expectEqualStrings("👽", r.emoji);
    try t.expect(!r.emoji_custom);
    try t.expectEqual(@as(u64, 3), r.votos);
    try t.expectEqual(@as(u64, 5), r.total);
    // Sem vencedor decidido: os campos da vencedora não vêm.
    const empate = try parse(a, "{\"embeds\":[{\"type\":\"poll_result\",\"fields\":[{\"name\":\"poll_question_text\",\"value\":\"x\"},{\"name\":\"total_votes\",\"value\":\"2\"}]}]}");
    const e = resultadoEnquete(cartao(empate, "poll_result").?);
    try t.expectEqualStrings("", e.vencedora);
    try t.expectEqual(@as(u64, 2), e.total);
    try t.expect(cartao(empate, "auto_moderation_message") == null);
}

test "mensagem de sistema: o alerta do AutoMod" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try parse(a,
        \\{"type":24,"embeds":[{"type":"auto_moderation_message","description":"compra aqui","fields":[
        \\{"name":"rule_name","value":"Sem spam"},{"name":"channel_id","value":"77"},
        \\{"name":"decision_outcome","value":"blocked"},{"name":"keyword","value":"compra"},
        \\{"name":"keyword_matched_content","value":"compra"}]}]}
    );
    const al = alertaAutoMod(cartao(m, "auto_moderation_message").?);
    try t.expectEqualStrings("Sem spam", al.regra);
    try t.expectEqualStrings("compra", al.palavra);
    try t.expectEqual(@as(Id, 77), al.canal);
    try t.expect(al.bloqueada);
    try t.expectEqualStrings("compra aqui", al.conteudo);
}

test "mensagem de sistema: chamada perdida, encerrada e em andamento" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fim = try parse(a, "{\"type\":3,\"timestamp\":\"2026-01-01T10:00:00+00:00\",\"call\":{\"participants\":[\"1\",\"2\"],\"ended_timestamp\":\"2026-01-01T10:12:30+00:00\"}}");
    const c1 = chamada(fim, 2);
    try t.expect(c1.participou);
    try t.expectEqual(@as(?i64, 750), c1.duracao_s);
    const perdida = chamada(fim, 3);
    try t.expect(!perdida.participou);
    const agora = chamada(try parse(a, "{\"type\":3,\"timestamp\":\"2026-01-01T10:00:00+00:00\",\"call\":{\"participants\":[\"1\"],\"ended_timestamp\":null}}"), 1);
    try t.expect(agora.participou);
    try t.expect(agora.duracao_s == null);
}

test "cartão: campos inline, ícones, link do autor e horário" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const e = try parse(a,
        \\{"title":"x","timestamp":"2026-03-12T14:05:00.000Z",
        \\"author":{"name":"bot","url":"https://exemplo.com/bot","icon_url":"https://golpe.io/i.png","proxy_icon_url":"https://images-ext-1.discordapp.net/external/a/i.png"},
        \\"footer":{"text":"rodapé","proxy_icon_url":"https://golpe.io/f.png"},
        \\"fields":[{"name":"a","value":"1","inline":true},{"name":"b","value":"2","inline":true},
        \\{"name":"c","value":"3","inline":true},{"name":"d","value":"4","inline":true},
        \\{"name":"e","value":"5"},{"name":"f","value":"6","inline":true}]}
    );
    const fs = try campos(a, e);
    try t.expectEqual(@as(usize, 6), fs.len);
    try t.expect(fs[0].inline_ and !fs[4].inline_);
    try t.expectEqualStrings("d", fs[3].name);
    // Três por linha, o quarto na de baixo, o que não é inline sozinho.
    try t.expectEqual(@as(usize, 3), types.fieldRow(fs, 0, false));
    try t.expectEqual(@as(usize, 1), types.fieldRow(fs, 3, false));
    try t.expectEqual(@as(usize, 1), types.fieldRow(fs, 4, false));
    try t.expectEqual(@as(usize, 1), types.fieldRow(fs, 5, false));
    try t.expectEqual(@as(usize, 2), types.fieldRow(fs, 0, true));
    try t.expectEqual(@as(usize, 0), types.fieldRow(fs, 6, false));
    try t.expectEqualStrings("https://images-ext-1.discordapp.net/external/a/i.png", icone(j.get(e, "author")));
    // O ícone de fora do Discord não é baixado.
    try t.expectEqualStrings("", icone(j.get(e, "footer")));
    try t.expectEqualStrings("https://exemplo.com/bot", linkAutor(e));
    try t.expectEqual(@as(i64, 1773324300), horario(e));
    const js = try parse(a, "{\"author\":{\"name\":\"x\",\"url\":\"javascript:alert(1)\"}}");
    try t.expectEqualStrings("", linkAutor(js));
    try t.expectEqual(@as(i64, 0), horario(js));
}

test "editada em: o edited_timestamp em segundos, e nada quando não veio ou veio nulo" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ed = try parse(a,
        \\{"id":"1","content":"oi","edited_timestamp":"2026-12-21T14:32:07.123000+00:00"}
    );
    try t.expectEqual(@as(?u32, 1797863527), editadaEm(ed));
    try t.expectEqual(@as(?u32, null), editadaEm(try parse(a, "{\"id\":\"1\",\"edited_timestamp\":null}")));
    try t.expectEqual(@as(?u32, null), editadaEm(try parse(a, "{\"id\":\"1\"}")));
    try t.expectEqual(@as(?u32, null), editadaEm(try parse(a, "{\"edited_timestamp\":\"ontem\"}")));
}

test "resposta: corte sem partir um caractere" {
    try t.expectEqualStrings("ab", corte("abc", 2));
    try t.expectEqualStrings("a", corte("aé", 2));
    try t.expectEqualStrings("aé", corte("aé", 3));
}

const cdn_velho = "https://cdn.discordapp.com/attachments/100000000000000001/100000000000000002/VID-20200614-WA0007.mp4";
const proxy_velho = "https://media.discordapp.net/attachments/100000000000000001/100000000000000002/VID-20200614-WA0007.mp4";

test "vídeo de link direto: sem miniatura e com miniatura vira vídeo; o cartão do YouTube continua cartão" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b: [2048]u8 = undefined;
    // Link antigo (de antes das assinaturas), sem miniatura: o que deixava a mensagem só
    // com o texto do link.
    const velho = videoDireto(&b, try parse(a, "{\"type\":\"video\",\"url\":\"" ++ cdn_velho ++ "\",\"video\":{\"url\":\"" ++ cdn_velho ++
        "\",\"proxy_url\":\"" ++ proxy_velho ++ "\",\"width\":480,\"height\":848}}")).?;
    try t.expectEqualStrings(proxy_velho, velho.quadro);
    try t.expectEqualStrings(cdn_velho, velho.link);
    try t.expectEqualStrings("VID-20200614-WA0007.mp4", velho.nome);
    try t.expectEqual(@as(u16, 480), velho.w);
    try t.expectEqual(@as(u16, 848), velho.h);
    // Assinado e com a miniatura que o Discord tirou do arquivo: o quadro continua o do
    // vídeo pelo proxy (o mesmo caminho de um vídeo anexado), não a miniatura.
    const sig = "?ex=7fffffff&is=70000000&hm=ab12";
    const com = videoDireto(&b, try parse(a, "{\"type\":\"video\",\"url\":\"" ++ cdn_velho ++ sig ++ "\",\"content_scan_version\":1," ++
        "\"thumbnail\":{\"url\":\"" ++ cdn_velho ++ sig ++ "\",\"proxy_url\":\"https://images-ext-1.discordapp.net/external/q/https/cdn.discordapp.com/x.mp4\",\"width\":1280,\"height\":720}," ++
        "\"video\":{\"url\":\"" ++ cdn_velho ++ sig ++ "\",\"proxy_url\":\"" ++ proxy_velho ++ sig ++ "\",\"width\":1280,\"height\":720,\"placeholder_version\":1,\"flags\":0}}")).?;
    try t.expectEqualStrings(proxy_velho ++ sig, com.quadro);
    try t.expectEqualStrings(cdn_velho ++ sig, com.link);
    try t.expectEqual(@as(u16, 1280), com.w);
    // O arquivo do CDN com o proxy de fora no `proxy_url`: o quadro vem do caminho dos
    // anexos no proxy, com a assinatura do link (para dar para renovar).
    const ext = videoDireto(&b, try parse(a, "{\"type\":\"video\",\"video\":{\"url\":\"" ++ cdn_velho ++ sig ++
        "\",\"proxy_url\":\"https://images-ext-2.discordapp.net/external/z/https/cdn.discordapp.com/attachments/1/2/v.mp4\",\"width\":640,\"height\":360}}")).?;
    try t.expectEqualStrings(proxy_velho ++ sig, ext.quadro);
    try t.expectEqualStrings(cdn_velho ++ sig, ext.link);
    // Um .webm de um site de fora: pelo proxy do Discord (o quadro e o que toca), com o
    // tamanho da miniatura quando o vídeo não diz.
    const fora_proxy = "https://images-ext-1.discordapp.net/external/abc/https/example.com/clip.webm";
    const fora = videoDireto(&b, try parse(a, "{\"type\":\"video\",\"url\":\"https://example.com/clip.webm\",\"thumbnail\":{\"width\":320,\"height\":240}," ++
        "\"video\":{\"url\":\"https://example.com/clip.webm\",\"proxy_url\":\"" ++ fora_proxy ++ "\"}}")).?;
    try t.expectEqualStrings(fora_proxy, fora.quadro);
    try t.expectEqualStrings(fora_proxy, fora.link);
    try t.expectEqualStrings("clip.webm", fora.nome);
    try t.expectEqual(@as(u16, 320), fora.w);
    try t.expectEqual(@as(u16, 240), fora.h);
    // Sem tamanho nenhum: o espaço de um 16:9.
    const sem = videoDireto(&b, try parse(a, "{\"type\":\"video\",\"video\":{\"url\":\"" ++ cdn_velho ++ "\",\"proxy_url\":\"" ++ proxy_velho ++ "\"}}")).?;
    try t.expectEqual(@as(u16, 400), sem.w);
    try t.expectEqual(@as(u16, 225), sem.h);
    // O cartão do YouTube (quem publicou, título, a página do player): continua cartão.
    try t.expect(videoDireto(&b, try parse(a, "{\"type\":\"video\",\"url\":\"https://www.youtube.com/watch?v=x\",\"title\":\"Comptime\",\"provider\":{\"name\":\"YouTube\"}," ++
        "\"thumbnail\":{\"url\":\"https://i.ytimg.com/vi/x/hq.jpg\",\"proxy_url\":\"https://images-ext-1.discordapp.net/external/t/https/i.ytimg.com/vi/x/hq.jpg\",\"width\":480,\"height\":360}," ++
        "\"video\":{\"url\":\"https://www.youtube.com/embed/x\",\"width\":1280,\"height\":720}}")) == null);
    // Um site com o arquivo como og:video, mas com quem publicou: cartão também.
    try t.expect(videoDireto(&b, try parse(a, "{\"type\":\"video\",\"provider\":{\"name\":\"Site\"},\"video\":{\"url\":\"https://example.com/a.mp4\",\"proxy_url\":\"https://images-ext-1.discordapp.net/external/a/https/example.com/a.mp4\"}}")) == null);
    try t.expect(videoDireto(&b, try parse(a, "{\"type\":\"video\",\"title\":\"x\",\"video\":{\"url\":\"" ++ cdn_velho ++ "\",\"proxy_url\":\"" ++ proxy_velho ++ "\"}}")) == null);
    // Fora do Discord (sem o proxy) não baixa; sem extensão de vídeo o proxy não tira o quadro.
    try t.expect(videoDireto(&b, try parse(a, "{\"type\":\"video\",\"video\":{\"url\":\"https://example.com/a.mp4\"}}")) == null);
    try t.expect(videoDireto(&b, try parse(a, "{\"type\":\"video\",\"video\":{\"url\":\"https://cdn.discordapp.com/attachments/1/2/a.bin\",\"proxy_url\":\"https://media.discordapp.net/attachments/1/2/a.bin\"}}")) == null);
    // GIF de link (gifv) e cartão de bot (rich) não são isto.
    try t.expect(videoDireto(&b, try parse(a, "{\"type\":\"gifv\",\"video\":{\"url\":\"" ++ cdn_velho ++ "\",\"proxy_url\":\"" ++ proxy_velho ++ "\"}}")) == null);
    try t.expect(videoDireto(&b, try parse(a, "{\"type\":\"rich\",\"video\":{\"url\":\"" ++ cdn_velho ++ "\",\"proxy_url\":\"" ++ proxy_velho ++ "\"}}")) == null);
    try t.expect(videoDireto(&b, try parse(a, "{\"type\":\"video\"}")) == null);
}

test "vídeo de link direto antigo: o quadro e o arquivo sem assinatura passam pelo pedido de links novos" {
    const media_refresh = @import("../core/media_refresh.zig");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b: [2048]u8 = undefined;
    const v = videoDireto(&b, try parse(a, "{\"type\":\"video\",\"url\":\"" ++ cdn_velho ++ "\",\"video\":{\"url\":\"" ++ cdn_velho ++
        "\",\"proxy_url\":\"" ++ proxy_velho ++ "\",\"width\":480,\"height\":848}}")).?;
    const agora: i64 = 0x70000000;
    // Sem assinatura conta como vencido (o CDN e o proxy recusam).
    try t.expect(media_refresh.refreshable(v.quadro) and media_refresh.expired(v.quadro, agora));
    try t.expect(media_refresh.refreshable(v.link) and media_refresh.expired(v.link, agora));
    var s: media_refresh.State = .{};
    defer s.deinit();
    // O quadro falhou na tela: entra no pedido (o primeiro avisa o app).
    try t.expect(s.note(v.quadro, agora));
    // O clique no play com o arquivo sem assinatura: espera o link novo para tocar.
    const ro = s.requestOpen(v.link, agora);
    try t.expect(ro.pending and !ro.notify);
    const lote = s.takeBatch().?;
    defer {
        for (lote) |u| std.heap.c_allocator.free(u);
        std.heap.c_allocator.free(lote);
    }
    try t.expectEqual(@as(usize, 2), lote.len);
    try t.expectEqualStrings(proxy_velho, lote[0]);
    try t.expectEqualStrings(cdn_velho, lote[1]);
    const sig = "?ex=7fffffff&is=70000000&hm=cd34";
    s.deliver(try media_refresh.parse("{\"refreshed_urls\":[{\"original\":\"" ++ proxy_velho ++ "\",\"refreshed\":\"" ++ proxy_velho ++ sig ++ "\"}," ++
        "{\"original\":\"" ++ cdn_velho ++ "\",\"refreshed\":\"" ++ cdn_velho ++ sig ++ "\"}]}"));
    // O quadro carrega com o link novo e o vídeo toca dele.
    try t.expectEqualStrings(proxy_velho ++ sig, s.resolve(v.quadro));
    try t.expectEqualStrings(cdn_velho ++ sig, s.resolve(v.link));
    try t.expect(s.takeOpen(v.link));
    // Assinado e ainda valendo: nada a pedir. O vídeo de um site de fora (pelo proxy de
    // fora) não é anexo: sem pedido, só o quadro que não veio.
    try t.expect(!s.note(proxy_velho ++ "?ex=7fffffff&is=70000000&hm=ef56", agora));
    try t.expect(!media_refresh.refreshable("https://images-ext-1.discordapp.net/external/abc/https/example.com/clip.webm"));
}
