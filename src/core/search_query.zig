//! Busca: interpreta a consulta, compara textos (busca local, Ctrl+F) e monta os parâmetros
//! da busca do Discord.
//!
//!   ziglang from:ana in:geral has:link before:2026-01-31 "frase com espaço"
//!
//! Sem diferença de maiúsculas nem de acentos ("nao" acha "não").
const std = @import("std");

pub const max_terms = 8;

/// A hora agora e os segundos a somar ao UTC para ter a hora local (quem usa atualiza):
/// "hoje" e as datas da consulta são dias locais.
pub var now_s: i64 = 0;
pub var tz_offset_s: i64 = 0;

pub const Filter = enum { none, from, mentions, in, has, before, after, during, pinned };

/// Em inglês, como no Discord, e em português.
pub fn filterOf(key: []const u8) Filter {
    const Name = struct { []const u8, Filter };
    const names = [_]Name{
        .{ "from", .from },         .{ "de", .from },
        .{ "mentions", .mentions }, .{ "menciona", .mentions },
        .{ "in", .in },             .{ "em", .in },
        .{ "has", .has },           .{ "tem", .has },
        .{ "before", .before },     .{ "antes", .before },
        .{ "after", .after },       .{ "depois", .after },
        .{ "during", .during },     .{ "durante", .during },
        .{ "pinned", .pinned },     .{ "fixada", .pinned },
    };
    for (names) |n| if (eqlFold(key, n[0])) return n[1];
    return .none;
}

/// Uma palavra (ou "frase entre aspas") da consulta, com o prefixo antes dos dois-pontos.
pub const Token = struct { key: []const u8, val: []const u8, start: usize, end: usize };

pub fn nextToken(src: []const u8, pos: *usize) ?Token {
    var i = pos.*;
    while (i < src.len and (src[i] == ' ' or src[i] == '\t')) i += 1;
    if (i >= src.len) {
        pos.* = i;
        return null;
    }
    var key: []const u8 = "";
    const start = i;
    while (i < src.len and src[i] != ' ' and src[i] != ':' and src[i] != '"') i += 1;
    if (i < src.len and src[i] == ':' and i > start) {
        key = src[start..i];
        i += 1;
    } else i = start;
    var val: []const u8 = undefined;
    if (i < src.len and src[i] == '"') {
        const v0 = i + 1;
        i = v0;
        while (i < src.len and src[i] != '"') i += 1;
        val = src[v0..i];
        if (i < src.len) i += 1;
    } else {
        const v0 = i;
        while (i < src.len and src[i] != ' ' and src[i] != '\t') i += 1;
        val = src[v0..i];
    }
    pos.* = i;
    return .{ .key = key, .val = val, .start = start, .end = i };
}

/// O último `f` da consulta com valor (é o que vale), com onde ele está no texto.
pub fn findFilter(src: []const u8, f: Filter) ?Token {
    var i: usize = 0;
    var found: ?Token = null;
    while (nextToken(src, &i)) |t| {
        if (t.val.len > 0 and filterOf(t.key) == f) found = t;
    }
    return found;
}

/// O que está sendo digitado no fim da consulta. Terminou em espaço: começa no fim, vazio.
pub fn lastToken(src: []const u8) Token {
    var i: usize = 0;
    var last: ?Token = null;
    while (nextToken(src, &i)) |t| last = t;
    if (last) |t| if (t.end == src.len) return t;
    return .{ .key = "", .val = "", .start = src.len, .end = src.len };
}

pub const Query = struct {
    terms_buf: [max_terms][64]u8 = undefined,
    terms_len: [max_terms]u8 = @splat(0),
    n_terms: usize = 0,
    from_buf: [64]u8 = undefined,
    from_len: u8 = 0,
    mentions_buf: [64]u8 = undefined,
    mentions_len: u8 = 0,
    in_buf: [64]u8 = undefined,
    in_len: u8 = 0,
    has_link: bool = false,
    has_image: bool = false,
    has_file: bool = false,
    has_video: bool = false,
    has_sound: bool = false,
    has_embed: bool = false,
    has_sticker: bool = false,
    pinned: ?bool = null,
    /// As datas viram uma faixa de IDs: o ID do Discord carrega a hora em que nasceu.
    min_id: u64 = 0,
    max_id: u64 = 0,
    /// O texto como foi digitado, sem os filtros (é o que vai para o Discord).
    content_buf: [256]u8 = undefined,
    content_len: u16 = 0,
    /// Um filtro com valor que não dá para entender ("before:ontemm").
    invalid_buf: [64]u8 = undefined,
    invalid_len: u8 = 0,

    pub fn term(q: *const Query, i: usize) []const u8 {
        return q.terms_buf[i][0..q.terms_len[i]];
    }
    pub fn from(q: *const Query) []const u8 {
        return q.from_buf[0..q.from_len];
    }
    pub fn mentions(q: *const Query) []const u8 {
        return q.mentions_buf[0..q.mentions_len];
    }
    pub fn in(q: *const Query) []const u8 {
        return q.in_buf[0..q.in_len];
    }
    pub fn content(q: *const Query) []const u8 {
        return q.content_buf[0..q.content_len];
    }
    pub fn invalid(q: *const Query) []const u8 {
        return q.invalid_buf[0..q.invalid_len];
    }

    /// Nada para procurar (nem texto nem filtro).
    pub fn empty(q: *const Query) bool {
        return q.n_terms == 0 and q.from_len == 0 and q.in_len == 0 and q.mentions_len == 0 and !q.has_link and !q.has_image and
            !q.has_file and !q.has_video and !q.has_sound and q.min_id == 0 and q.max_id == 0 and !q.serverOnly();
    }

    /// Filtros que a busca local não tem como aplicar: só o Discord sabe. O cache não
    /// guarda a prévia dos links nem as figurinhas, e fixar não muda a mensagem.
    pub fn serverOnly(q: *const Query) bool {
        return q.pinned != null or q.has_embed or q.has_sticker;
    }

    /// O ID está dentro das datas pedidas.
    pub fn idOk(q: *const Query, id: u64) bool {
        return (q.min_id == 0 or id > q.min_id) and (q.max_id == 0 or id < q.max_id);
    }

    fn setInvalid(q: *Query, t: Token, src: []const u8) void {
        if (q.invalid_len > 0) return;
        const s = src[t.start..t.end];
        const n = @min(s.len, q.invalid_buf.len);
        @memcpy(q.invalid_buf[0..n], s[0..n]);
        q.invalid_len = @intCast(n);
    }

    fn setHas(q: *Query, val: []const u8) bool {
        if (eqlFold(val, "link") or eqlFold(val, "url")) {
            q.has_link = true;
        } else if (eqlFold(val, "imagem") or eqlFold(val, "image") or eqlFold(val, "img") or eqlFold(val, "foto")) {
            q.has_image = true;
        } else if (eqlFold(val, "arquivo") or eqlFold(val, "file") or eqlFold(val, "anexo") or eqlFold(val, "attachment")) {
            q.has_file = true;
        } else if (eqlFold(val, "video") or eqlFold(val, "vídeo")) {
            q.has_video = true;
        } else if (eqlFold(val, "som") or eqlFold(val, "sound") or eqlFold(val, "audio") or eqlFold(val, "áudio")) {
            q.has_sound = true;
        } else if (eqlFold(val, "embed") or eqlFold(val, "previa") or eqlFold(val, "prévia")) {
            q.has_embed = true;
        } else if (eqlFold(val, "figurinha") or eqlFold(val, "sticker")) {
            q.has_sticker = true;
        } else return false;
        return true;
    }

    fn appendContent(q: *Query, s: []const u8) void {
        const sep: usize = if (q.content_len > 0) 1 else 0;
        if (q.content_len + sep + s.len > q.content_buf.len) return;
        if (sep == 1) q.content_buf[q.content_len] = ' ';
        @memcpy(q.content_buf[q.content_len + sep ..][0..s.len], s);
        q.content_len += @intCast(sep + s.len);
    }

    pub fn parse(src: []const u8) Query {
        return parseAt(src, now_s);
    }

    pub fn parseAt(src: []const u8, now: i64) Query {
        var q: Query = .{};
        var i: usize = 0;
        while (nextToken(src, &i)) |t| {
            const val = t.val;
            const f = filterOf(t.key);
            // Filtro ainda sem valor (está sendo digitado): não filtra nada.
            if (f != .none and val.len == 0) continue;
            switch (f) {
                .from => q.from_len = @intCast(foldInto(&q.from_buf, std.mem.trimStart(u8, val, "@")).len),
                .mentions => q.mentions_len = @intCast(foldInto(&q.mentions_buf, std.mem.trimStart(u8, val, "@")).len),
                // "in:#geral" também vale.
                .in => q.in_len = @intCast(foldInto(&q.in_buf, std.mem.trimStart(u8, val, "#@")).len),
                .has => if (!q.setHas(val)) q.setInvalid(t, src),
                .pinned => {
                    if (eqlFold(val, "true") or eqlFold(val, "sim") or eqlFold(val, "yes")) {
                        q.pinned = true;
                    } else if (eqlFold(val, "false") or eqlFold(val, "nao") or eqlFold(val, "não") or eqlFold(val, "no")) {
                        q.pinned = false;
                    } else q.setInvalid(t, src);
                },
                .before, .after, .during => {
                    const day = parseDay(val, now) orelse {
                        q.setInvalid(t, src);
                        continue;
                    };
                    if (f == .before or f == .during) {
                        const id = idOfDay(if (f == .during) day + 1 else day);
                        q.max_id = if (q.max_id == 0) id else @min(q.max_id, id);
                    }
                    if (f == .after or f == .during) {
                        const id = idOfDay(if (f == .after) day + 1 else day);
                        q.min_id = @max(q.min_id, id);
                    }
                },
                .none => {
                    // Prefixo desconhecido ("http:" de um link colado): é texto.
                    const whole = if (t.key.len > 0) src[t.start..t.end] else val;
                    if (whole.len == 0) continue;
                    q.appendContent(src[t.start..t.end]);
                    if (q.n_terms == max_terms) continue;
                    const folded = foldInto(&q.terms_buf[q.n_terms], std.mem.trim(u8, whole, "\""));
                    if (folded.len == 0) continue;
                    q.terms_len[q.n_terms] = @intCast(folded.len);
                    q.n_terms += 1;
                },
            }
        }
        return q;
    }
};

// --- Datas ------------------------------------------------------------------------------

fn daysFromCivil(y0: i64, m: i64, d: i64) i64 {
    const y = if (m <= 2) y0 - 1 else y0;
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const mp = @mod(m + 9, 12);
    const doy = @divFloor(153 * mp + 2, 5) + d - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

/// Dia local (dias desde 1970) de "hoje", "ontem", 2026-11-06 ou 06/11/2026.
pub fn parseDay(val: []const u8, now: i64) ?i64 {
    const today = @divFloor(now + tz_offset_s, 86400);
    if (eqlFold(val, "hoje") or eqlFold(val, "today")) return today;
    if (eqlFold(val, "ontem") or eqlFold(val, "yesterday")) return today - 1;
    const sep: u8 = if (std.mem.indexOfScalar(u8, val, '-') != null) '-' else '/';
    var it = std.mem.splitScalar(u8, val, sep);
    const a = std.fmt.parseInt(i64, it.next() orelse return null, 10) catch return null;
    const b = std.fmt.parseInt(i64, it.next() orelse return null, 10) catch return null;
    const e = std.fmt.parseInt(i64, it.next() orelse return null, 10) catch return null;
    if (it.next() != null) return null;
    const y, const m, const d = if (sep == '-') [3]i64{ a, b, e } else [3]i64{ e, b, a };
    if (y < 2015 or y > 9999 or m < 1 or m > 12 or d < 1 or d > 31) return null;
    return daysFromCivil(y, m, d);
}

/// O menor ID possível no começo desse dia local.
pub fn idOfDay(day: i64) u64 {
    const discord_epoch_ms: i64 = 1420070400000;
    const ms = (day * 86400 - tz_offset_s) * 1000 - discord_epoch_ms;
    return if (ms <= 0) 0 else @as(u64, @intCast(ms)) << 22;
}

// --- A busca do Discord -----------------------------------------------------------------

pub const Sort = enum { newest, oldest, relevance };
/// O que a interface resolveu a partir dos nomes (0 = sem o filtro).
pub const ApiIds = struct { author: u64 = 0, mentions: u64 = 0, channel: u64 = 0 };

const Out = struct {
    buf: []u8,
    n: usize = 0,
    overflow: bool = false,

    fn raw(o: *Out, s: []const u8) void {
        if (o.n + s.len > o.buf.len) {
            o.overflow = true;
            return;
        }
        @memcpy(o.buf[o.n..][0..s.len], s);
        o.n += s.len;
    }
    fn key(o: *Out, name: []const u8) void {
        if (o.n > 0) o.raw("&");
        o.raw(name);
        o.raw("=");
    }
    fn str(o: *Out, name: []const u8, val: []const u8) void {
        o.key(name);
        o.raw(val);
    }
    fn num(o: *Out, name: []const u8, val: u64) void {
        var b: [24]u8 = undefined;
        o.str(name, std.fmt.bufPrint(&b, "{d}", .{val}) catch "0");
    }
    fn encoded(o: *Out, name: []const u8, val: []const u8) void {
        o.key(name);
        const hex = "0123456789ABCDEF";
        for (val) |ch| {
            if (std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_' or ch == '.' or ch == '~') {
                o.raw(&.{ch});
            } else {
                o.raw(&.{ '%', hex[ch >> 4], hex[ch & 15] });
            }
        }
    }
};

/// A consulta como a API pede: `GET .../messages/search?<isto>`. Null: não coube em `buf`.
pub fn apiParams(buf: []u8, q: *const Query, ids: ApiIds, sort: Sort, offset: u32) ?[]const u8 {
    var o: Out = .{ .buf = buf };
    if (q.content_len > 0) o.encoded("content", q.content());
    if (ids.author != 0) o.num("author_id", ids.author);
    if (ids.mentions != 0) o.num("mentions", ids.mentions);
    if (ids.channel != 0) o.num("channel_id", ids.channel);
    if (q.has_link) o.str("has", "link");
    if (q.has_image) o.str("has", "image");
    if (q.has_file) o.str("has", "file");
    if (q.has_video) o.str("has", "video");
    if (q.has_sound) o.str("has", "sound");
    if (q.has_embed) o.str("has", "embed");
    if (q.has_sticker) o.str("has", "sticker");
    if (q.pinned) |p| o.str("pinned", if (p) "true" else "false");
    if (q.min_id != 0) o.num("min_id", q.min_id);
    if (q.max_id != 0) o.num("max_id", q.max_id);
    o.str("sort_by", if (sort == .relevance) "relevance" else "timestamp");
    o.str("sort_order", if (sort == .oldest) "asc" else "desc");
    o.num("offset", offset);
    return if (o.overflow) null else buf[0..o.n];
}

/// A busca em todas as DMs e grupos (POST /users/@me/messages/search/tabs): os mesmos
/// filtros de `apiParams`, num JSON com uma aba só, a de mensagens (as listas vão como
/// listas). O canal não entra: o Discord só aceita esse filtro dentro de um servidor.
pub fn tabsBody(b: *std.ArrayList(u8), a: std.mem.Allocator, q: *const Query, ids: ApiIds, sort: Sort, offset: u32) !void {
    try b.print(a, "{{\"tabs\":{{\"messages\":{{\"sort_by\":\"{s}\",\"sort_order\":\"{s}\",\"offset\":{d},\"limit\":25", .{
        if (sort == .relevance) "relevance" else "timestamp",
        if (sort == .oldest) "asc" else "desc",
        @min(offset, 9975),
    });
    if (q.content_len > 0) {
        try b.appendSlice(a, ",\"content\":");
        try @import("../net/jsonx.zig").writeString(b, a, q.content());
    }
    if (ids.author != 0) try b.print(a, ",\"author_id\":[\"{d}\"]", .{ids.author});
    if (ids.mentions != 0) try b.print(a, ",\"mentions\":[\"{d}\"]", .{ids.mentions});
    const has = [_]struct { bool, []const u8 }{
        .{ q.has_link, "link" },   .{ q.has_image, "image" }, .{ q.has_file, "file" },       .{ q.has_video, "video" },
        .{ q.has_sound, "sound" }, .{ q.has_embed, "embed" }, .{ q.has_sticker, "sticker" },
    };
    var n_has: usize = 0;
    for (has) |h| if (h[0]) {
        try b.appendSlice(a, if (n_has == 0) ",\"has\":[" else ",");
        try b.print(a, "\"{s}\"", .{h[1]});
        n_has += 1;
    };
    if (n_has > 0) try b.append(a, ']');
    if (q.pinned) |pin| try b.print(a, ",\"pinned\":{s}", .{if (pin) "true" else "false"});
    if (q.min_id != 0) try b.print(a, ",\"min_id\":\"{d}\"", .{q.min_id});
    if (q.max_id != 0) try b.print(a, ",\"max_id\":\"{d}\"", .{q.max_id});
    try b.appendSlice(a, "}},\"track_exact_total_hits\":false}");
}

/// A última palavra ainda está sendo digitada (a busca local acha pelo começo dela): sem
/// espaço nem aspas depois, e não é um filtro.
pub fn typingLast(raw: []const u8) bool {
    if (raw.len == 0) return false;
    const last = raw[raw.len - 1];
    if (last == ' ' or last == '\t' or last == '"') return false;
    const t = lastToken(raw);
    return t.end == raw.len and (t.val.len > 0 or t.key.len > 0) and filterOf(t.key) == .none;
}

/// Pontos de uma pessoa para o que foi digitado (`needle` já dobrado). 0 = não serve.
pub fn userScore(name: []const u8, needle: []const u8) u8 {
    var b: [64]u8 = undefined;
    const f = foldInto(&b, name);
    return if (std.mem.eql(u8, f, needle)) 6 else if (std.mem.startsWith(u8, f, needle)) 4 else if (std.mem.indexOf(u8, f, needle) != null) 2 else 0;
}

// --- Quem é o "de:" e o "menciona:" -------------------------------------------------------

/// Uma pessoa que pode ser a do filtro (a interface monta pelo que o Store conhece).
pub const Person = struct {
    id: u64,
    /// O nome que aparece (o global; ou o de usuário, de quem não tem).
    name: []const u8,
    /// O apelido no servidor aberto ("" = sem).
    nick: []const u8 = "",
    /// O @ ("" = o app não sabe).
    username: []const u8 = "",
    bot: bool = false,
    /// Membro do servidor aberto.
    member: bool = false,
};

fn tier(s: []const u8, needle: []const u8) u16 {
    if (s.len == 0) return 0;
    var b: [64]u8 = undefined;
    const f = foldInto(&b, s);
    return if (std.mem.eql(u8, f, needle)) 30 else if (std.mem.startsWith(u8, f, needle)) 20 else if (std.mem.indexOf(u8, f, needle) != null) 10 else 0;
}

/// Pontos de uma pessoa para o que foi digitado (`needle` já dobrado), em níveis: o @
/// exato de uma conta de gente (único no Discord; o de bot não é, ele ainda tem o #1234),
/// depois o nome ou o apelido exato, o começo de um deles e um pedaço. Membro do servidor
/// aberto ganha de quem não é, dentro do mesmo nível. 0 = não serve.
pub fn personScore(p: Person, needle: []const u8) u16 {
    if (needle.len == 0) return 0;
    const shown = @max(tier(p.name, needle), tier(p.nick, needle));
    const handle = tier(p.username, needle);
    const best = @max(shown, if (handle == 30 and !p.bot) 40 else handle);
    if (best == 0) return 0;
    return best + @intFromBool(p.member);
}

pub const max_tied = 8;

/// Quem o nome digitado escolhe, pessoa por pessoa (`offer`), sem depender da ordem: o
/// topo empatado não escolhe ninguém (a interface pergunta qual), nunca o primeiro achado.
pub const Pick = struct {
    needle: []const u8,
    /// A lista de membros do servidor aberto está inteira no app. Pela metade (um servidor
    /// grande, que só carrega quem aparece), "não é membro" não quer dizer nada: o bot
    /// carregado ganhava do dono não carregado, em silêncio. Sem ela, o membro não desempata
    /// e o empate pergunta.
    membros: bool = true,
    best: u16 = 0,
    /// Quantas ficaram no topo (as primeiras `max_tied` em `ids`).
    n: usize = 0,
    ids: [max_tied]u64 = undefined,

    pub fn offer(r: *Pick, p: Person) void {
        var pp = p;
        if (!r.membros) pp.member = false;
        const s = personScore(pp, r.needle);
        if (s == 0 or s < r.best) return;
        if (s > r.best) {
            r.best = s;
            r.n = 0;
        }
        if (r.n < max_tied) r.ids[r.n] = p.id;
        r.n += 1;
    }

    /// A pessoa, quando só uma ficou no topo.
    pub fn one(r: *const Pick) ?u64 {
        return if (r.n == 1) r.ids[0] else null;
    }

    pub fn tied(r: *const Pick) bool {
        return r.n > 1;
    }

    /// O topo é o nome, o apelido ou o @ inteiro, não só o começo ou um pedaço dele: a busca
    /// enquanto digita só pergunta com uma pessoa assim (ou escolhida na lista). "de:ka" a
    /// caminho de "de:kaique" não pode ir ao Discord como a única "ka…" que o app conhece.
    pub fn exato(r: *const Pick) bool {
        return r.best >= 30;
    }

    /// As do topo (até `max_tied`).
    pub fn top(r: *const Pick) []const u64 {
        return r.ids[0..@min(r.n, max_tied)];
    }
};

/// Buscar no Discord enquanto digita: quanto tempo parado antes de perguntar.
pub const auto_ms: i64 = 1000;

/// A busca enquanto digita levou um 429 (`seguidos`: quantos em seguida, contando este):
/// quanto tempo ela fica sem perguntar. O que o Discord pediu (pelo menos 1 s), dobrando a
/// cada 429 seguido, até 2 min.
pub fn autoPausa(retry_ms: u32, seguidos: u8) i64 {
    const base: i64 = @max(@as(i64, retry_ms), 1000);
    const vezes: u6 = @intCast(@min(@max(seguidos, 1) - 1, 7));
    return @min(base << vezes, 120_000);
}

/// A chave de uma pergunta ao Discord (a mesma pergunta não sai de novo, e a resposta
/// guardada volta): o servidor, a conversa e os parâmetros. Num servidor a busca é dele
/// inteiro, e o canal aberto não entra (o `in:` já está nos parâmetros): trocar de canal
/// no mesmo servidor é a mesma pergunta.
pub fn askKey(guild: u64, channel: u64, params: []const u8) u64 {
    var h = std.hash.Wyhash.init(0x5ea4c4);
    h.update(std.mem.asBytes(&guild));
    const ch: u64 = if (guild != 0) 0 else channel;
    h.update(std.mem.asBytes(&ch));
    h.update(params);
    return h.final() | 1;
}

/// A consulta vale uma pergunta ao Discord sozinha: 2 letras de texto, ou um filtro (o
/// "de:" e o "menciona:" a interface ainda confere se a pessoa está resolvida).
pub fn autoReady(q: *const Query) bool {
    if (q.invalid_len > 0 or q.empty()) return false;
    const letters = std.unicode.utf8CountCodepoints(std.mem.trim(u8, q.content(), " \"")) catch q.content_len;
    if (letters >= 2) return true;
    return q.from_len > 0 or q.mentions_len > 0 or q.in_len > 0 or q.has_link or q.has_image or q.has_file or q.has_video or
        q.has_sound or q.has_embed or q.has_sticker or q.pinned != null or q.min_id != 0 or q.max_id != 0;
}

// --- Comparar textos --------------------------------------------------------------------

/// Próximo caractere já "dobrado": minúsculo e sem acento (latinos comuns).
/// Outros caracteres UTF-8 passam byte a byte.
fn nextFold(s: []const u8, i: *usize) u8 {
    const b = s[i.*];
    if (b == 0xC3 and i.* + 1 < s.len) {
        const x = s[i.* + 1];
        const folded: u8 = switch (x | 0x20) {
            0xA0...0xA5 => 'a',
            0xA7 => 'c',
            0xA8...0xAB => 'e',
            0xAC...0xAF => 'i',
            0xB1 => 'n',
            0xB2...0xB6 => 'o',
            0xB9...0xBC => 'u',
            0xBD, 0xBF => 'y',
            else => 0,
        };
        if (folded != 0 and x >= 0x80 and x <= 0xBF and x != 0x97 and x != 0xB7 and x != 0x9F) {
            i.* += 2;
            return folded;
        }
    }
    i.* += 1;
    return std.ascii.toLower(b);
}

/// Copia `s` dobrado para `buf` (corta no tamanho do buffer).
pub fn foldInto(buf: []u8, s: []const u8) []const u8 {
    var i: usize = 0;
    var n: usize = 0;
    while (i < s.len and n < buf.len) {
        buf[n] = nextFold(s, &i);
        n += 1;
    }
    return buf[0..n];
}

fn eqlFold(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

/// Onde `needle` (já dobrado) aparece em `hay`: faixa de bytes em `hay`.
pub fn findFold(hay: []const u8, needle: []const u8) ?[2]usize {
    if (needle.len == 0) return .{ 0, 0 };
    var start: usize = 0;
    while (start < hay.len) {
        var i = start;
        var k: usize = 0;
        while (k < needle.len and i < hay.len) : (k += 1) {
            if (nextFold(hay, &i) != needle[k]) break;
        } else if (k == needle.len) return .{ start, i };
        // Avança um caractere inteiro (não para no meio de um UTF-8).
        start += 1;
        while (start < hay.len and (hay[start] & 0xC0) == 0x80) start += 1;
    }
    return null;
}

pub fn containsFold(hay: []const u8, needle: []const u8) bool {
    return findFold(hay, needle) != null;
}

pub fn hasLink(s: []const u8) bool {
    return std.mem.indexOf(u8, s, "https://") != null or std.mem.indexOf(u8, s, "http://") != null;
}

test "consulta com filtros, aspas e acentos" {
    const q = Query.parse("Não sei from:Ana.exe in:#geral has:link has:imagem \"meio termo\" http://x.y");
    try std.testing.expectEqual(@as(usize, 4), q.n_terms);
    try std.testing.expectEqualStrings("nao", q.term(0));
    try std.testing.expectEqualStrings("sei", q.term(1));
    try std.testing.expectEqualStrings("meio termo", q.term(2));
    try std.testing.expectEqualStrings("http://x.y", q.term(3));
    try std.testing.expectEqualStrings("ana.exe", q.from());
    try std.testing.expectEqualStrings("geral", q.in());
    try std.testing.expect(q.has_link and q.has_image and !q.has_file);
    try std.testing.expect(Query.parse("   ").empty());
    // O que vai para o Discord é o texto como foi digitado.
    try std.testing.expectEqualStrings("Não sei \"meio termo\" http://x.y", q.content());
}

test "comparação sem maiúsculas nem acentos" {
    try std.testing.expect(containsFold("Eu NÃO acredito", "nao acre"));
    try std.testing.expect(containsFold("Ação", "acao"));
    try std.testing.expect(!containsFold("abc", "abd"));
    const r = findFold("olá Mundo", "mundo").?;
    try std.testing.expectEqual(@as(usize, 5), r[0]);
    try std.testing.expectEqual(@as(usize, 10), r[1]);
    try std.testing.expect(hasLink("veja https://ziglang.org"));
}

test "datas viram faixa de IDs" {
    const saved = tz_offset_s;
    defer tz_offset_s = saved;
    tz_offset_s = 0;
    // 2015-01-01 00:00 UTC é o começo da contagem do Discord.
    try std.testing.expectEqual(@as(u64, 0), idOfDay(parseDay("2015-01-01", 0).?));
    try std.testing.expectEqual(@as(u64, 86400000) << 22, idOfDay(parseDay("02/01/2015", 0).?));
    try std.testing.expect(parseDay("2015-13-01", 0) == null);
    try std.testing.expect(parseDay("ontemm", 0) == null);

    const before = Query.parseAt("before:2026-01-02", 0);
    const during = Query.parseAt("during:2026-01-02", 0);
    const after = Query.parseAt("after:2026-01-02", 0);
    const day = idOfDay(parseDay("2026-01-02", 0).?);
    const next = idOfDay(parseDay("2026-01-03", 0).?);
    try std.testing.expectEqual(day, before.max_id);
    try std.testing.expectEqual(@as(u64, 0), before.min_id);
    try std.testing.expectEqual(day, during.min_id);
    try std.testing.expectEqual(next, during.max_id);
    try std.testing.expectEqual(next, after.min_id);
    try std.testing.expect(during.idOk(day + 1) and !during.idOk(next + 1) and !during.idOk(day - 1));
    try std.testing.expectEqualStrings("before:logo", Query.parseAt("before:logo", 0).invalid());
    // Um filtro ainda sendo digitado não conta nem atrapalha.
    try std.testing.expect(Query.parseAt("from:", 0).empty());
    try std.testing.expectEqual(@as(usize, 0), Query.parseAt("before:", 0).invalid().len);
}

test "o que só o Discord resolve e o que a busca local também resolve" {
    try std.testing.expect(!Query.parseAt("menciona:ana has:video has:som", 0).serverOnly());
    try std.testing.expect(!Query.parseAt("menciona:ana", 0).empty());
    try std.testing.expect(!Query.parseAt("has:audio", 0).empty());
    try std.testing.expect(Query.parseAt("has:embed", 0).serverOnly());
    try std.testing.expect(Query.parseAt("has:sticker", 0).serverOnly());
    try std.testing.expect(Query.parseAt("pinned:false", 0).serverOnly());
}

test "parâmetros da busca do Discord" {
    var buf: [512]u8 = undefined;
    const q = Query.parseAt("olá mundo has:image has:video pinned:true", 0);
    try std.testing.expect(q.serverOnly());
    const p = apiParams(&buf, &q, .{ .author = 11, .mentions = 22, .channel = 33 }, .newest, 25).?;
    try std.testing.expectEqualStrings("content=ol%C3%A1%20mundo&author_id=11&mentions=22&channel_id=33&has=image&has=video&pinned=true&sort_by=timestamp&sort_order=desc&offset=25", p);
    const r = apiParams(&buf, &Query.parseAt("oi", 0), .{}, .relevance, 0).?;
    try std.testing.expectEqualStrings("content=oi&sort_by=relevance&sort_order=desc&offset=0", r);
    const o = apiParams(&buf, &Query.parseAt("oi", 0), .{}, .oldest, 0).?;
    try std.testing.expectEqualStrings("content=oi&sort_by=timestamp&sort_order=asc&offset=0", o);
    var small: [8]u8 = undefined;
    try std.testing.expect(apiParams(&small, &q, .{}, .newest, 0) == null);
}

test "parâmetros da busca em todas as DMs" {
    const gpa = std.testing.allocator;
    var b: std.ArrayList(u8) = .empty;
    defer b.deinit(gpa);
    const q = Query.parseAt("olá mundo has:image has:link pinned:true", 0);
    try tabsBody(&b, gpa, &q, .{ .author = 11, .mentions = 22, .channel = 33 }, .newest, 25);
    try std.testing.expectEqualStrings("{\"tabs\":{\"messages\":{\"sort_by\":\"timestamp\",\"sort_order\":\"desc\",\"offset\":25,\"limit\":25,\"content\":\"olá mundo\",\"author_id\":[\"11\"],\"mentions\":[\"22\"],\"has\":[\"link\",\"image\"],\"pinned\":true}},\"track_exact_total_hits\":false}", b.items);
    const parsed = try std.json.parseFromSlice(std.json.Value, gpa, b.items, .{});
    parsed.deinit();
    // Só o texto, por relevância; o deslocamento para no máximo do Discord.
    b.clearRetainingCapacity();
    try tabsBody(&b, gpa, &Query.parseAt("oi", 0), .{}, .relevance, 20_000);
    try std.testing.expectEqualStrings("{\"tabs\":{\"messages\":{\"sort_by\":\"relevance\",\"sort_order\":\"desc\",\"offset\":9975,\"limit\":25,\"content\":\"oi\"}},\"track_exact_total_hits\":false}", b.items);
    // Datas viram a faixa de IDs, como texto.
    b.clearRetainingCapacity();
    const d = Query.parseAt("after:2026-11-06 oi", 0);
    try tabsBody(&b, gpa, &d, .{}, .oldest, 0);
    const pd = try std.json.parseFromSlice(std.json.Value, gpa, b.items, .{});
    defer pd.deinit();
    const tab = pd.value.object.get("tabs").?.object.get("messages").?;
    try std.testing.expectEqualStrings("asc", tab.object.get("sort_order").?.string);
    try std.testing.expect(tab.object.get("min_id") != null);
}

test "o que está sendo digitado" {
    const a = lastToken("oi from:an");
    try std.testing.expectEqualStrings("from", a.key);
    try std.testing.expectEqualStrings("an", a.val);
    try std.testing.expectEqual(@as(usize, 3), a.start);
    const b = lastToken("oi ");
    try std.testing.expectEqual(@as(usize, 3), b.start);
    try std.testing.expectEqual(@as(usize, 0), b.val.len);
    try std.testing.expectEqual(@as(u8, 6), userScore("Ana", "ana"));
    try std.testing.expectEqual(@as(u8, 4), userScore("Ana Clara", "an"));
    try std.testing.expectEqual(@as(u8, 2), userScore("Mariana", "ana"));
    try std.testing.expectEqual(@as(u8, 0), userScore("Bia", "ana"));
    const f = findFilter("zig from:Rsha has:link", .from).?;
    try std.testing.expectEqualStrings("Rsha", f.val);
    try std.testing.expectEqual(@as(usize, 4), f.start);
    try std.testing.expectEqual(@as(usize, 13), f.end);
    try std.testing.expect(findFilter("zig from:", .from) == null);
}

fn pickOf(needle: []const u8, people: []const Person) Pick {
    var r: Pick = .{ .needle = needle };
    for (people) |p| r.offer(p);
    return r;
}

test "de: com nomes iguais não chuta (a ordem não decide)" {
    // O dono e o bot dele, os dois "Rsha" no servidor: nenhum ganha, em qualquer ordem.
    const dono: Person = .{ .id = 1, .name = "Rsha", .username = "rshacudevidro", .member = true };
    const bot: Person = .{ .id = 2, .name = "Rsha", .username = "Rsha", .bot = true, .member = true };
    for ([_][2]Person{ .{ dono, bot }, .{ bot, dono } }) |par| {
        const r = pickOf("rsha", &par);
        try std.testing.expect(r.tied() and r.one() == null);
        try std.testing.expectEqual(@as(usize, 2), r.top().len);
    }
    // O @ exato de uma conta de gente é único: ganha do nome (o @ do bot não conta assim).
    try std.testing.expectEqual(@as(?u64, 1), pickOf("rshacudevidro", &.{ bot, dono }).one());
    const homonimo: Person = .{ .id = 3, .name = "kaio", .username = "rsha", .member = false };
    try std.testing.expectEqual(@as(?u64, 3), pickOf("rsha", &.{ dono, bot, homonimo }).one());
    try std.testing.expectEqual(@as(?u64, 3), pickOf("rsha", &.{ homonimo, bot, dono }).one());
    // Membro do servidor aberto ganha de quem não é, no mesmo nível.
    const fora: Person = .{ .id = 4, .name = "Ana" };
    const dentro: Person = .{ .id = 5, .name = "ana", .member = true };
    try std.testing.expectEqual(@as(?u64, 5), pickOf("ana", &.{ fora, dentro }).one());
    try std.testing.expectEqual(@as(?u64, 5), pickOf("ana", &.{ dentro, fora }).one());
    // O nome exato ganha do começo de outro, mesmo de quem é membro; o apelido vale como nome.
    const anabel: Person = .{ .id = 6, .name = "anabel", .member = true };
    try std.testing.expectEqual(@as(?u64, 4), pickOf("ana", &.{ anabel, fora }).one());
    const apelido: Person = .{ .id = 7, .name = "joão", .nick = "Ana", .member = true };
    try std.testing.expect(pickOf("ana", &.{ apelido, dentro }).tied());
    // Só o começo de dois: pergunta; ninguém: nada.
    try std.testing.expect(pickOf("an", &.{ anabel, dentro }).tied());
    const ninguem = pickOf("zz", &.{ dono, bot });
    try std.testing.expect(ninguem.n == 0 and ninguem.one() == null and !ninguem.tied());
    try std.testing.expectEqual(@as(u16, 0), personScore(dono, ""));
}

test "de: pela metade não escolhe ninguém em silêncio" {
    // O dono do servidor (lista de membros pela metade: o app não o carregou) e o bot dele,
    // carregado. Com a lista inteira, membro desempata; pela metade, não, e a lista pergunta.
    const dono: Person = .{ .id = 1, .name = "Rsha", .username = "rshacudevidro" };
    const bot: Person = .{ .id = 2, .name = "Rsha", .username = "rshabot", .bot = true, .member = true };
    var inteira: Pick = .{ .needle = "rsha" };
    for ([_]Person{ dono, bot }) |p| inteira.offer(p);
    try std.testing.expectEqual(@as(?u64, 2), inteira.one());
    for ([_][2]Person{ .{ dono, bot }, .{ bot, dono } }) |par| {
        var metade: Pick = .{ .needle = "rsha", .membros = false };
        for (par) |p| metade.offer(p);
        try std.testing.expect(metade.tied() and metade.one() == null);
    }
    // Só o começo de um nome: há uma pessoa, mas não exata; o nome inteiro, o apelido ou o
    // @ inteiro, sim.
    const kaique: Person = .{ .id = 3, .name = "kaique", .nick = "Kaká", .username = "kaiq" };
    const ka = pickOf("ka", &.{kaique});
    try std.testing.expect(ka.one() != null and !ka.exato());
    try std.testing.expect(pickOf("kaique", &.{kaique}).exato());
    try std.testing.expect(pickOf("kaka", &.{kaique}).exato());
    try std.testing.expect(pickOf("kaiq", &.{kaique}).exato());
    try std.testing.expect(!pickOf("aiq", &.{kaique}).exato());
}

test "a busca enquanto digita espera depois de um 429" {
    try std.testing.expectEqual(@as(i64, 5000), autoPausa(5000, 1));
    // Pelo menos 1 s, e dobra a cada 429 seguido, até 2 min.
    try std.testing.expectEqual(@as(i64, 1000), autoPausa(0, 0));
    try std.testing.expectEqual(@as(i64, 1000), autoPausa(200, 1));
    try std.testing.expectEqual(@as(i64, 4000), autoPausa(1000, 3));
    try std.testing.expectEqual(@as(i64, 120_000), autoPausa(30_000, 4));
    try std.testing.expectEqual(@as(i64, 120_000), autoPausa(1000, 255));
}

test "a pergunta de um servidor é a mesma em qualquer canal dele" {
    const p = "content=zig&";
    try std.testing.expectEqual(askKey(7, 70, p), askKey(7, 71, p));
    try std.testing.expect(askKey(7, 70, p) != askKey(8, 70, p));
    try std.testing.expect(askKey(7, 70, p) != askKey(7, 70, "content=zag&"));
    // Numa conversa direta, a conversa é a pergunta.
    try std.testing.expect(askKey(0, 70, p) != askKey(0, 71, p));
    try std.testing.expect(askKey(0, 0, p) != 0);
}

test "buscar no Discord enquanto digita: o que já vale uma pergunta" {
    try std.testing.expect(!autoReady(&Query.parseAt("z", 0)));
    try std.testing.expect(autoReady(&Query.parseAt("zi", 0)));
    // Letras, não bytes: um ideograma só ainda é pouco; dois já valem.
    try std.testing.expect(!autoReady(&Query.parseAt("語", 0)));
    try std.testing.expect(autoReady(&Query.parseAt("日本", 0)));
    try std.testing.expect(autoReady(&Query.parseAt("from:ana", 0)));
    try std.testing.expect(autoReady(&Query.parseAt("has:link", 0)));
    try std.testing.expect(autoReady(&Query.parseAt("a pinned:true", 0)));
    try std.testing.expect(!autoReady(&Query.parseAt("from:", 0)));
    try std.testing.expect(!autoReady(&Query.parseAt("zig before:logo", 0)));
    try std.testing.expect(!autoReady(&Query.parseAt("   ", 0)));
}

test "a última palavra está sendo digitada" {
    try std.testing.expect(typingLast("zig hypr"));
    try std.testing.expect(!typingLast("zig hypr "));
    try std.testing.expect(!typingLast("zig from:ana"));
    try std.testing.expect(!typingLast("\"meio termo\""));
    try std.testing.expect(typingLast("veja http:"));
    try std.testing.expect(!typingLast(""));
}
