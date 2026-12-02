//! A parte da correção ortográfica que não depende do dicionário do sistema: quais
//! palavras da caixa de texto conferir (e quais pular: código, links, menções, emoji,
//! números), o cache de cada palavra já conferida, o dicionário pessoal (um arquivo de
//! texto, uma palavra por linha) e a escolha do dicionário pelo idioma.
//!
//! Quem confere de verdade é platform/corretor.zig (Hunspell no Linux, o corretor do
//! Windows); a tela é ui/corretor.zig.
const std = @import("std");

/// Um pedaço do texto: [start, end) em bytes.
pub const Range = struct { start: u32, end: u32 };

/// A maior palavra conferida (mais que isso não é palavra de verdade: um hash, um token).
pub const max_word = 48;

/// Letra para a correção: latim (com os acentos), grego e cirílico, e as marcas que se
/// juntam a uma letra. CJK, árabe, hebraico, emoji e o resto ficam de fora: o Hunspell
/// não lida com eles e o corretor nem tenta.
pub fn isLetter(cp: u21) bool {
    return switch (cp) {
        'a'...'z', 'A'...'Z' => true,
        0xC0...0xD6, 0xD8...0xF6, 0xF8...0x24F => true,
        0x300...0x36F => true,
        0x370...0x3FF => cp != 0x37E and cp != 0x387,
        0x400...0x52F => cp < 0x482 or cp > 0x489,
        0x1E00...0x1EFF => true,
        else => false,
    };
}

fn isDigit(cp: u21) bool {
    return cp >= '0' and cp <= '9';
}

fn decode(text: []const u8, i: usize) struct { cp: u21, len: usize } {
    const n = std.unicode.utf8ByteSequenceLength(text[i]) catch return .{ .cp = 0xFFFD, .len = 1 };
    if (i + n > text.len) return .{ .cp = 0xFFFD, .len = 1 };
    const cp = std.unicode.utf8Decode(text[i .. i + n]) catch return .{ .cp = 0xFFFD, .len = 1 };
    return .{ .cp = cp, .len = n };
}

/// Onde termina o que começa em `i` e não se confere (bloco de código, código, link,
/// menção, canal, emoji): o índice depois dele, ou null se ali não começa nada disso.
fn skipSpecial(text: []const u8, i: usize) ?usize {
    const rest = text[i..];
    // ```bloco``` (sem fechar: até o fim, como o Discord mostra enquanto se digita).
    if (std.mem.startsWith(u8, rest, "```")) {
        const close = std.mem.indexOfPos(u8, text, i + 3, "```") orelse return text.len;
        return close + 3;
    }
    if (rest[0] == '`') {
        const close = std.mem.indexOfScalarPos(u8, text, i + 1, '`') orelse return text.len;
        return close + 1;
    }
    // Links: até o próximo espaço.
    for ([_][]const u8{ "https://", "http://", "www.", "ftp://", "mailto:" }) |p| {
        if (std.ascii.startsWithIgnoreCase(rest, p)) return std.mem.indexOfAnyPos(u8, text, i, " \t\r\n") orelse text.len;
    }
    // <@id>, <@!id>, <@&id>, <#id>, <:nome:id>, <a:nome:id>, <t:123:R>, </comando:id>.
    if (rest[0] == '<' and rest.len > 1 and std.mem.indexOfScalar(u8, "@#:at/", rest[1]) != null) {
        if (std.mem.indexOfScalarPos(u8, text, i + 1, '>')) |close| {
            if (std.mem.indexOfAny(u8, text[i + 1 .. close], " \t\r\n") == null) return close + 1;
        }
    }
    // @nome, #canal e /comando: o nome que vem colado.
    if ((rest[0] == '@' or rest[0] == '#') and rest.len > 1) {
        var j = i + 1;
        while (j < text.len and std.mem.indexOfScalar(u8, " \t\r\n,;!?()[]{}<>\"'", text[j]) == null) j += 1;
        return j;
    }
    if (rest[0] == '/' and (i == 0 or text[i - 1] == '\n')) {
        var j = i + 1;
        while (j < text.len and text[j] != ' ' and text[j] != '\n') j += 1;
        return j;
    }
    // :emoji: (o nome colado, entre dois-pontos).
    if (rest[0] == ':' and rest.len > 2) {
        var j = i + 1;
        while (j < text.len and (std.ascii.isAlphanumeric(text[j]) or text[j] == '_' or text[j] == '-' or text[j] == '+')) j += 1;
        if (j > i + 1 and j < text.len and text[j] == ':') return j + 1;
    }
    return null;
}

/// Uma palavra que vale conferir: tem mais de uma letra, nenhum número, não é toda em
/// maiúsculas (sigla) e não é longa demais.
pub fn worthChecking(word: []const u8) bool {
    if (word.len > max_word) return false;
    var letters: usize = 0;
    var upper: usize = 0;
    var i: usize = 0;
    while (i < word.len) {
        const d = decode(word, i);
        i += d.len;
        if (isDigit(d.cp) or d.cp == '_') return false;
        if (isLetter(d.cp)) {
            letters += 1;
            if (d.cp < 0x80 and std.ascii.isUpper(@intCast(d.cp))) upper += 1;
        }
    }
    if (letters < 2) return false;
    if (upper == letters) return false;
    return true;
}

/// As palavras de `text` a conferir, em ordem. Pula o que não é texto corrido (código,
/// links, menções, emoji) e as palavras com número. Apóstrofo e hífen entre letras ficam
/// dentro da palavra ("don't", "guarda-chuva").
pub const Words = struct {
    text: []const u8,
    i: usize = 0,

    pub fn next(w: *Words) ?Range {
        const t = w.text;
        while (w.i < t.len) {
            if (skipSpecial(t, w.i)) |end| {
                w.i = @max(end, w.i + 1);
                continue;
            }
            const d = decode(t, w.i);
            if (!isLetter(d.cp) and !isDigit(d.cp) and d.cp != '_') {
                w.i += d.len;
                continue;
            }
            // Uma palavra: letras, números (que a descartam depois) e os ligadores.
            const start = w.i;
            var end = w.i;
            var j = w.i;
            while (j < t.len) {
                const e = decode(t, j);
                if (isLetter(e.cp) or isDigit(e.cp) or e.cp == '_') {
                    j += e.len;
                    end = j;
                    continue;
                }
                // ' ’ - entre letras.
                if (e.cp == '\'' or e.cp == 0x2019 or e.cp == '-') {
                    const after = j + e.len;
                    if (after < t.len and isLetter(decode(t, after).cp)) {
                        j = after;
                        continue;
                    }
                }
                break;
            }
            w.i = @max(j, start + 1);
            // Colada num link ou e-mail (fulano@x.com, a.b): fica de fora.
            if (end < t.len and (t[end] == '@' or (t[end] == '.' and end + 1 < t.len and std.ascii.isAlphanumeric(t[end + 1])))) {
                while (w.i < t.len and t[w.i] != ' ' and t[w.i] != '\n') w.i += 1;
                continue;
            }
            if (start > 0 and t[start - 1] == '@') continue;
            const word = t[start..end];
            if (!worthChecking(word)) continue;
            return .{ .start = @intCast(start), .end = @intCast(end) };
        }
        return null;
    }
};

/// A palavra em volta do byte `at` (o clique com o botão direito), se `at` cai numa das
/// palavras que se conferem.
pub fn wordAt(text: []const u8, at: usize) ?Range {
    var it: Words = .{ .text = text };
    while (it.next()) |r| {
        if (at >= r.start and at < r.end) return r;
        if (r.start > at) return null;
    }
    return null;
}

// --- Cache ---------------------------------------------------------------------------

/// O que já se sabe de cada palavra (certa ou errada), para não perguntar de novo ao
/// dicionário a cada mudança da caixa. Tamanho fixo: cheio, recomeça do zero (o
/// dicionário responde de novo o que voltar).
pub const Cache = struct {
    const slots = 1024;
    const Entry = struct { hash: u64 = 0, ok: bool = false, used: bool = false };
    entries: [slots]Entry = @splat(.{}),
    count: usize = 0,

    fn hashOf(word: []const u8) u64 {
        // Nunca 0 (é o vazio).
        return std.hash.Wyhash.hash(0x5eed, word) | 1;
    }

    pub fn get(c: *const Cache, word: []const u8) ?bool {
        const h = hashOf(word);
        var i: usize = @intCast(h % slots);
        var probes: usize = 0;
        while (probes < slots) : (probes += 1) {
            const e = &c.entries[i];
            if (!e.used) return null;
            if (e.hash == h) return e.ok;
            i = (i + 1) % slots;
        }
        return null;
    }

    pub fn put(c: *Cache, word: []const u8, ok: bool) void {
        // Três quartos cheio: recomeça (a sondagem linear fica lenta perto do fim).
        if (c.count * 4 >= slots * 3) c.clear();
        const h = hashOf(word);
        var i: usize = @intCast(h % slots);
        while (true) : (i = (i + 1) % slots) {
            const e = &c.entries[i];
            if (e.used and e.hash != h) continue;
            if (!e.used) c.count += 1;
            e.* = .{ .hash = h, .ok = ok, .used = true };
            return;
        }
    }

    pub fn clear(c: *Cache) void {
        c.entries = @splat(.{});
        c.count = 0;
    }
};

// --- Dicionário pessoal -------------------------------------------------------------------

/// As palavras que a pessoa adicionou ("Adicionar ao dicionário"), num arquivo de texto
/// na pasta de configurações: uma por linha, linhas vazias e com `#` no começo ignoradas.
pub const Pessoal = struct {
    words: std.ArrayList([]u8) = .empty,

    pub fn deinit(p: *Pessoal, gpa: std.mem.Allocator) void {
        for (p.words.items) |w| gpa.free(w);
        p.words.deinit(gpa);
    }

    pub fn has(p: *const Pessoal, word: []const u8) bool {
        for (p.words.items) |w| if (std.mem.eql(u8, w, word)) return true;
        return false;
    }

    /// Lê o arquivo inteiro (troca o que tinha).
    pub fn load(p: *Pessoal, gpa: std.mem.Allocator, text: []const u8) !void {
        for (p.words.items) |w| gpa.free(w);
        p.words.clearRetainingCapacity();
        var it = std.mem.splitScalar(u8, text, '\n');
        while (it.next()) |line_raw| {
            const line = std.mem.trim(u8, line_raw, " \t\r");
            if (line.len == 0 or line[0] == '#') continue;
            if (!validWord(line) or p.has(line)) continue;
            const own = try gpa.dupe(u8, line);
            p.words.append(gpa, own) catch |e| {
                gpa.free(own);
                return e;
            };
        }
    }

    /// Acrescenta (false: já estava ou não é uma palavra).
    pub fn add(p: *Pessoal, gpa: std.mem.Allocator, word: []const u8) !bool {
        if (!validWord(word) or p.has(word)) return false;
        const own = try gpa.dupe(u8, word);
        p.words.append(gpa, own) catch |e| {
            gpa.free(own);
            return e;
        };
        return true;
    }

    /// O arquivo, como fica no disco.
    pub fn write(p: *const Pessoal, w: *std.Io.Writer) !void {
        try w.writeAll("# larperCord: palavras do dicionário pessoal / personal dictionary words\n");
        for (p.words.items) |word| {
            try w.writeAll(word);
            try w.writeByte('\n');
        }
    }
};

/// Uma palavra que dá para guardar: UTF-8, sem espaço nem controle, curta.
pub fn validWord(word: []const u8) bool {
    if (word.len == 0 or word.len > max_word) return false;
    if (!std.unicode.utf8ValidateSlice(word)) return false;
    for (word) |ch| if (ch <= ' ' or ch == 0x7f) return false;
    return true;
}

// --- Escolher o dicionário ---------------------------------------------------------------

/// O país mais comum de cada idioma, para quando não se sabe qual (a interface em
/// português sem o sistema dizer o país: o pt_BR antes do pt_PT).
fn defaultCountry(lang: []const u8) []const u8 {
    const pairs = [_][2][]const u8{ .{ "pt", "BR" }, .{ "en", "US" }, .{ "es", "ES" }, .{ "fr", "FR" }, .{ "de", "DE" }, .{ "it", "IT" }, .{ "ru", "RU" }, .{ "nl", "NL" }, .{ "pl", "PL" }, .{ "uk", "UA" }, .{ "sv", "SE" } };
    for (pairs) |p| if (std.ascii.eqlIgnoreCase(p[0], lang)) return p[1];
    return "";
}

pub const Want = struct { lang: []const u8, country: []const u8 = "" };

/// As duas partes de um nome de dicionário ("pt_BR", "en-US", "de_DE_frami", "ru").
fn split(name: []const u8) struct { lang: []const u8, country: []const u8 } {
    const cut = std.mem.indexOfAny(u8, name, "_-") orelse return .{ .lang = name, .country = "" };
    const rest = name[cut + 1 ..];
    const end = std.mem.indexOfAny(u8, rest, "_-.") orelse rest.len;
    return .{ .lang = name[0..cut], .country = rest[0..end] };
}

/// O melhor dicionário de `available` (nomes como "pt_BR") para os idiomas em ordem de
/// preferência: o do mesmo país, senão o país de sempre do idioma, senão qualquer um dele.
/// null = nenhum dos idiomas tem dicionário.
pub fn pick(available: []const []const u8, wants: []const Want) ?usize {
    for (wants) |w| {
        if (w.lang.len == 0) continue;
        var exact: ?usize = null;
        var any: ?usize = null;
        var usual: ?usize = null;
        // Em cada grupo, o nome mais curto ganha ("de_DE" antes de "de_DE_frami").
        const shorter = struct {
            fn f(list: []const []const u8, cur: ?usize, i: usize) ?usize {
                return if (cur == null or list[i].len < list[cur.?].len) i else cur;
            }
        }.f;
        for (available, 0..) |name, i| {
            const s = split(name);
            if (!std.ascii.eqlIgnoreCase(s.lang, w.lang)) continue;
            if (w.country.len > 0 and std.ascii.eqlIgnoreCase(s.country, w.country)) exact = shorter(available, exact, i);
            if (std.ascii.eqlIgnoreCase(s.country, defaultCountry(w.lang))) usual = shorter(available, usual, i);
            any = shorter(available, any, i);
        }
        if (exact orelse usual orelse any) |i| return i;
    }
    return null;
}

/// O pacote do dicionário de cada idioma nas distribuições de sempre, para o aviso de
/// quando não há nenhum. O inglês para os idiomas que não estão aqui.
pub const Pacotes = struct { arch: []const u8, debian: []const u8, fedora: []const u8 };

pub fn pacotes(lang: []const u8) Pacotes {
    if (std.ascii.eqlIgnoreCase(lang, "pt")) return .{ .arch = "hunspell-pt-br (AUR)", .debian = "hunspell-pt-br", .fedora = "hunspell-pt" };
    if (std.ascii.eqlIgnoreCase(lang, "ru")) return .{ .arch = "hunspell-ru", .debian = "hunspell-ru", .fedora = "hunspell-ru" };
    if (std.ascii.eqlIgnoreCase(lang, "es")) return .{ .arch = "hunspell-es_any", .debian = "hunspell-es", .fedora = "hunspell-es" };
    if (std.ascii.eqlIgnoreCase(lang, "de")) return .{ .arch = "hunspell-de", .debian = "hunspell-de-de", .fedora = "hunspell-de" };
    if (std.ascii.eqlIgnoreCase(lang, "fr")) return .{ .arch = "hunspell-fr", .debian = "hunspell-fr", .fedora = "hunspell-fr" };
    return .{ .arch = "hunspell-en_us", .debian = "hunspell-en-us", .fedora = "hunspell-en-US" };
}

// --- Testes ------------------------------------------------------------------------------

const tt = std.testing;

fn collect(text: []const u8, out: [][]const u8) [][]const u8 {
    var it: Words = .{ .text = text };
    var n: usize = 0;
    while (it.next()) |r| {
        if (n == out.len) break;
        out[n] = text[r.start..r.end];
        n += 1;
    }
    return out[0..n];
}

fn expectWords(text: []const u8, want: []const []const u8) !void {
    var buf: [32][]const u8 = undefined;
    const got = collect(text, &buf);
    if (got.len != want.len) {
        std.debug.print("texto: {s}\nveio:", .{text});
        for (got) |g| std.debug.print(" [{s}]", .{g});
        std.debug.print("\n", .{});
    }
    try tt.expectEqual(want.len, got.len);
    for (want, got) |w, g| try tt.expectEqualStrings(w, g);
}

test "ortografia: as palavras do texto, com acento, apóstrofo e hífen" {
    try expectWords("Olá, mundo! Não é? guarda-chuva don't", &.{ "Olá", "mundo", "Não", "guarda-chuva", "don't" });
    try expectWords("uma palavra’s fim-", &.{ "uma", "palavra’s", "fim" });
    try expectWords("привет мир", &.{ "привет", "мир" });
    // Japonês e emoji não são palavras para o corretor.
    try expectWords("こんにちは 🎉 ok", &.{"ok"});
    try expectWords("", &.{});
}

test "ortografia: pula código, links, menções, emoji e palavras com número" {
    try expectWords("veja `codigo errdo` e ```\nmais codgo\n``` fim", &.{ "veja", "fim" });
    try expectWords("bloco ```aberto sem fechar", &.{"bloco"});
    try expectWords("olha https://exemplo.com/caminhu aqui www.siti.com", &.{ "olha", "aqui" });
    try expectWords("oi <@123> ou <#45> ou <:kekw:99> ou <a:dança:1> <t:1700000000:R>", &.{ "oi", "ou", "ou", "ou" });
    try expectWords("fala @fulaninho com #geral-chat agora", &.{ "fala", "com", "agora" });
    try expectWords("ri :joy: muito :thumbsup:", &.{ "ri", "muito" });
    try expectWords("ab12 x9 versao2 mp3 ok", &.{"ok"});
    try expectWords("/comando argumento\nnova linha", &.{ "argumento", "nova", "linha" });
    try expectWords("mande para fulano@exemplo.com hoje", &.{ "mande", "para", "hoje" });
    // Siglas e letras sozinhas.
    try expectWords("a NASA e o HTTP, e u", &.{});
}

test "ortografia: a palavra sob o clique" {
    const t = "corrija esta plavra `aqui`";
    const r = wordAt(t, 15).?;
    try tt.expectEqualStrings("plavra", t[r.start..r.end]);
    try tt.expectEqual(null, wordAt(t, 7));
    try tt.expectEqual(null, wordAt(t, 22));
    try tt.expectEqualStrings("corrija", t[wordAt(t, 0).?.start..wordAt(t, 0).?.end]);
}

test "ortografia: o cache lembra e recomeça quando enche" {
    var c: Cache = .{};
    try tt.expectEqual(null, c.get("casa"));
    c.put("casa", true);
    c.put("cassa", false);
    try tt.expectEqual(true, c.get("casa"));
    try tt.expectEqual(false, c.get("cassa"));
    // A mesma palavra de novo não ocupa outra vaga e troca a resposta.
    c.put("casa", false);
    try tt.expectEqual(false, c.get("casa"));
    try tt.expectEqual(@as(usize, 2), c.count);
    // Enchendo, recomeça antes de ficar sem lugar.
    var buf: [16]u8 = undefined;
    for (0..Cache.slots * 2) |i| c.put(std.fmt.bufPrint(&buf, "p{d}", .{i}) catch unreachable, true);
    try tt.expect(c.count < Cache.slots);
    try tt.expectEqual(true, c.get(std.fmt.bufPrint(&buf, "p{d}", .{Cache.slots * 2 - 1}) catch unreachable));
}

test "ortografia: o dicionário pessoal lê, acrescenta e grava" {
    const gpa = tt.allocator;
    var p: Pessoal = .{};
    defer p.deinit(gpa);
    try p.load(gpa, "# comentário\nlarperCord\n\n  zig  \nlarperCord\ncom espaço\n");
    try tt.expectEqual(@as(usize, 2), p.words.items.len);
    try tt.expect(p.has("larperCord") and p.has("zig"));
    try tt.expect(try p.add(gpa, "Discord"));
    try tt.expect(!try p.add(gpa, "Discord"));
    try tt.expect(!try p.add(gpa, "duas palavras"));
    try tt.expect(!try p.add(gpa, ""));
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try p.write(&out.writer);
    var q: Pessoal = .{};
    defer q.deinit(gpa);
    try q.load(gpa, out.written());
    try tt.expectEqual(@as(usize, 3), q.words.items.len);
    try tt.expectEqualStrings("Discord", q.words.items[2]);
}

test "ortografia: escolhe o dicionário pelo idioma e pelo país" {
    const avail = [_][]const u8{ "de_DE_frami", "de_DE", "en_GB", "en_US", "pt_PT", "pt_BR", "ru_RU" };
    try tt.expectEqualStrings("pt_BR", avail[pick(&avail, &.{.{ .lang = "pt" }}).?]);
    try tt.expectEqualStrings("pt_PT", avail[pick(&avail, &.{.{ .lang = "pt", .country = "PT" }}).?]);
    try tt.expectEqualStrings("en_GB", avail[pick(&avail, &.{.{ .lang = "en", .country = "GB" }}).?]);
    try tt.expectEqualStrings("en_US", avail[pick(&avail, &.{.{ .lang = "en", .country = "AU" }}).?]);
    try tt.expectEqualStrings("de_DE", avail[pick(&avail, &.{.{ .lang = "de" }}).?]);
    // Japonês não tem dicionário: vale o próximo da lista (o do sistema).
    try tt.expectEqualStrings("ru_RU", avail[pick(&avail, &.{ .{ .lang = "ja" }, .{ .lang = "ru", .country = "RU" } }).?]);
    try tt.expectEqual(null, pick(&avail, &.{ .{ .lang = "ja" }, .{ .lang = "" } }));
    try tt.expectEqual(null, pick(&.{}, &.{.{ .lang = "en" }}));
    const only_pt = [_][]const u8{"pt"};
    try tt.expectEqual(@as(?usize, 0), pick(&only_pt, &.{.{ .lang = "pt", .country = "BR" }}));
    try tt.expectEqualStrings("hunspell-pt", pacotes("pt").fedora);
    try tt.expectEqualStrings("hunspell-en_us", pacotes("ja").arch);
}
