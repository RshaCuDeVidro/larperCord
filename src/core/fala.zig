//! Texto em voz alta (TTS), a parte que não depende do motor de voz: quando uma
//! mensagem é lida (as opções do Discord: em todos os canais, só no canal aberto ou
//! nunca), o texto limpo para ser falado (sem o Markdown, com as menções pelos nomes) e o
//! `/tts` da caixa de mensagem.
//!
//! Quem fala é platform/fala.zig (espeak-ng ou speech-dispatcher no Linux, SAPI no
//! Windows); quem decide e manda é o app (app.zig).
const std = @import("std");
const types = @import("types.zig");
const Id = types.Id;

/// "Ler mensagens com TTS" do Discord: nunca, só no canal aberto, em todos os canais.
pub const Quando = enum(u8) { nunca = 0, canal_aberto = 1, todos = 2 };

/// O que decide se uma mensagem que chegou é lida.
pub const Situacao = struct {
    /// Configurações → Acessibilidade → Texto em voz alta (o "Permitir /tts" do Discord).
    ligado: bool,
    quando: Quando,
    /// Ler também as nossas.
    proprias: bool,
    /// A mensagem veio com `tts: true`.
    tts: bool,
    /// É nossa.
    nossa: bool,
    /// O canal dela é o que está aberto na tela.
    no_canal_aberto: bool,
    /// Estamos ensurdecidos numa call.
    surdo: bool,
    /// Bloqueada, ignorada ou filtrada: não aparece, não é lida.
    escondida: bool = false,
};

pub fn deveLer(s: Situacao) bool {
    if (!s.ligado or !s.tts or s.surdo or s.escondida) return false;
    if (s.nossa and !s.proprias) return false;
    return switch (s.quando) {
        .nunca => false,
        .canal_aberto => s.no_canal_aberto,
        .todos => true,
    };
}

/// `/tts texto` no começo da caixa: o texto que vai (sem o comando). Só o comando, sem
/// texto, não manda nada (null também: vira uma mensagem comum, como no Discord).
pub fn stripTts(text: []const u8) ?[]const u8 {
    const t = std.mem.trimStart(u8, text, " \t");
    if (!std.ascii.startsWithIgnoreCase(t, "/tts")) return null;
    const rest = t[4..];
    if (rest.len == 0 or (rest[0] != ' ' and rest[0] != '\n' and rest[0] != '\t')) return null;
    const body = std.mem.trim(u8, rest, " \t\r\n");
    return if (body.len == 0) null else body;
}

/// Os nomes por trás das menções (quem chama sabe ler o Store).
pub const Nomes = struct {
    ctx: *const anyopaque,
    usuario: *const fn (*const anyopaque, Id) ?[]const u8,
    canal: *const fn (*const anyopaque, Id) ?[]const u8,
    cargo: *const fn (*const anyopaque, Id) ?[]const u8,
};

/// Palavras ditas no lugar do que não se lê (no idioma da interface).
pub const Palavras = struct {
    link: []const u8 = "link",
    codigo: []const u8 = "code",
    spoiler: []const u8 = "spoiler",
};

/// O maior texto lido de uma vez (o resto, numa mensagem enorme, não é lido).
pub const max_texto = 1200;

const Out = struct {
    buf: []u8,
    n: usize = 0,

    fn put(o: *Out, s: []const u8) void {
        for (s) |ch| o.byte(ch);
    }

    fn byte(o: *Out, ch: u8) void {
        if (o.n >= o.buf.len) return;
        // Um espaço só entre palavras (e nenhum no começo).
        if (ch == ' ' and (o.n == 0 or o.buf[o.n - 1] == ' ')) return;
        o.buf[o.n] = ch;
        o.n += 1;
    }

    fn space(o: *Out) void {
        o.byte(' ');
    }
};

fn digitsUntil(s: []const u8, i: usize, end_ch: u8) ?usize {
    var j = i;
    while (j < s.len and std.ascii.isDigit(s[j])) j += 1;
    if (j == i or j >= s.len or s[j] != end_ch) return null;
    return j;
}

/// O host de um link ("https://www.exemplo.com/x" → "exemplo.com").
fn hostOf(url: []const u8) []const u8 {
    var s = url;
    if (std.mem.indexOf(u8, s, "://")) |i| s = s[i + 3 ..];
    if (std.mem.startsWith(u8, s, "www.")) s = s[4..];
    const end = std.mem.indexOfAny(u8, s, "/?#:") orelse s.len;
    return s[0..end];
}

/// O texto da mensagem como se fala: sem Markdown (negrito, itálico, sublinhado, riscado,
/// títulos, citações, listas), código em bloco vira "code", spoiler vira "spoiler" (o que
/// está escondido não é lido), link vira "link exemplo.com", menções viram os nomes
/// (@ana, #geral, @moderação), emoji personalizado vira o nome e o carimbo de hora some.
pub fn limpar(out_buf: []u8, text_in: []const u8, nomes: Nomes, pal: Palavras) []const u8 {
    var o: Out = .{ .buf = out_buf };
    const text = text_in[0..@min(text_in.len, max_texto * 4)];
    var i: usize = 0;
    var line_start = true;
    while (i < text.len) {
        const rest = text[i..];
        // No começo da linha: título, citação, item de lista.
        if (line_start) {
            line_start = false;
            var j = i;
            if (std.mem.startsWith(u8, text[j..], "-# ")) j += 2;
            while (j < text.len and text[j] == '#') j += 1;
            if (j > i and j < text.len and text[j] == ' ') {
                i = j + 1;
                continue;
            }
            j = i;
            if (std.mem.startsWith(u8, text[j..], ">>> ")) {
                i = j + 4;
                continue;
            }
            if (std.mem.startsWith(u8, text[j..], "> ")) {
                i = j + 2;
                continue;
            }
            if ((text[j] == '-' or text[j] == '*') and j + 1 < text.len and text[j + 1] == ' ') {
                i = j + 2;
                continue;
            }
        }
        if (std.mem.startsWith(u8, rest, "```")) {
            const close = std.mem.indexOfPos(u8, text, i + 3, "```");
            o.space();
            o.put(pal.codigo);
            o.space();
            i = if (close) |cl| cl + 3 else text.len;
            continue;
        }
        if (std.mem.startsWith(u8, rest, "||")) {
            if (std.mem.indexOfPos(u8, text, i + 2, "||")) |close| {
                o.space();
                o.put(pal.spoiler);
                o.space();
                i = close + 2;
                continue;
            }
        }
        if (std.mem.startsWith(u8, rest, "**") or std.mem.startsWith(u8, rest, "__") or std.mem.startsWith(u8, rest, "~~")) {
            i += 2;
            continue;
        }
        if (rest[0] == '`') {
            i += 1;
            continue;
        }
        // * e _ de itálico: só colados numa palavra (o "5 * 3" fica).
        if (rest[0] == '*' or rest[0] == '_') {
            const before_space = i == 0 or text[i - 1] == ' ' or text[i - 1] == '\n';
            const after_space = rest.len == 1 or rest[1] == ' ' or rest[1] == '\n';
            if (before_space != after_space) {
                i += 1;
                continue;
            }
        }
        if (std.ascii.startsWithIgnoreCase(rest, "https://") or std.ascii.startsWithIgnoreCase(rest, "http://")) {
            const end = std.mem.indexOfAnyPos(u8, text, i, " \t\r\n>") orelse text.len;
            o.space();
            o.put(pal.link);
            o.space();
            o.put(hostOf(text[i..end]));
            o.space();
            i = end;
            continue;
        }
        if (rest[0] == '<') {
            // <@id>, <@!id>, <#id>, <@&id>, <:nome:id>, <a:nome:id>, <t:123:R>.
            if (std.mem.startsWith(u8, rest, "<@&")) if (digitsUntil(text, i + 3, '>')) |end| {
                const id = std.fmt.parseInt(Id, text[i + 3 .. end], 10) catch 0;
                o.byte('@');
                o.put(nomes.cargo(nomes.ctx, id) orelse "role");
                i = end + 1;
                continue;
            };
            if (std.mem.startsWith(u8, rest, "<@")) {
                const at = i + 2 + @as(usize, if (rest.len > 2 and rest[2] == '!') 1 else 0);
                if (digitsUntil(text, at, '>')) |end| {
                    const id = std.fmt.parseInt(Id, text[at..end], 10) catch 0;
                    o.byte('@');
                    o.put(nomes.usuario(nomes.ctx, id) orelse "user");
                    i = end + 1;
                    continue;
                }
            }
            if (std.mem.startsWith(u8, rest, "<#")) if (digitsUntil(text, i + 2, '>')) |end| {
                const id = std.fmt.parseInt(Id, text[i + 2 .. end], 10) catch 0;
                o.byte('#');
                o.put(nomes.canal(nomes.ctx, id) orelse "channel");
                i = end + 1;
                continue;
            };
            if (std.mem.startsWith(u8, rest, "<:") or std.mem.startsWith(u8, rest, "<a:")) {
                const name_at = i + (if (rest[1] == 'a') @as(usize, 3) else 2);
                if (std.mem.indexOfScalarPos(u8, text, name_at, ':')) |colon| if (digitsUntil(text, colon + 1, '>')) |end| {
                    o.space();
                    o.put(text[name_at..colon]);
                    o.space();
                    i = end + 1;
                    continue;
                };
            }
            if (std.mem.startsWith(u8, rest, "<t:")) if (std.mem.indexOfScalarPos(u8, text, i, '>')) |end| {
                i = end + 1;
                continue;
            };
        }
        if (rest[0] == '\n' or rest[0] == '\r' or rest[0] == '\t') {
            o.space();
            if (rest[0] == '\n') line_start = true;
            i += 1;
            continue;
        }
        o.byte(rest[0]);
        i += 1;
    }
    // Sem espaço sobrando no fim; e sem cortar um caractere ao meio.
    var n = o.n;
    while (n > 0 and o.buf[n - 1] == ' ') n -= 1;
    while (n > 0 and !std.unicode.utf8ValidateSlice(o.buf[0..n])) n -= 1;
    return o.buf[0..n];
}

// --- Testes ------------------------------------------------------------------------------

const tt = std.testing;

const Fake = struct {
    fn usuario(_: *const anyopaque, id: Id) ?[]const u8 {
        return if (id == 1) "ana" else null;
    }
    fn canal(_: *const anyopaque, id: Id) ?[]const u8 {
        return if (id == 2) "geral" else null;
    }
    fn cargo(_: *const anyopaque, id: Id) ?[]const u8 {
        return if (id == 3) "moderação" else null;
    }
};
const nomes_fake: Nomes = .{ .ctx = &nomes_fake, .usuario = Fake.usuario, .canal = Fake.canal, .cargo = Fake.cargo };

fn expectClean(text: []const u8, want: []const u8) !void {
    var b: [512]u8 = undefined;
    try tt.expectEqualStrings(want, limpar(&b, text, nomes_fake, .{}));
}

test "fala: tira o Markdown e deixa o texto" {
    try expectClean("**oi** __tudo__ ~~bem~~ *sim* _não_", "oi tudo bem sim não");
    try expectClean("# Título\n> citação\n- item\n-# pequeno", "Título citação item pequeno");
    try expectClean("5 * 3 = 15 e snake_case", "5 * 3 = 15 e snake_case");
    try expectClean("usa `zig build` aqui", "usa zig build aqui");
    try expectClean("olha:\n```zig\nconst x = 1;\n```\nfim", "olha: code fim");
    try expectClean("o fim é ||segredo|| viu", "o fim é spoiler viu");
    try expectClean("   ", "");
}

test "fala: menções viram nomes, links viram o site, emoji o nome" {
    try expectClean("oi <@1> e <@!1>, vai em <#2>, <@&3>", "oi @ana e @ana, vai em #geral, @moderação");
    try expectClean("quem é <@99>? e <#98>", "quem é @user? e #channel");
    try expectClean("veja https://www.exemplo.com/a/b?c=1 agora", "veja link exemplo.com agora");
    try expectClean("<:kekw:123> demais <a:dança:9>", "kekw demais dança");
    try expectClean("às <t:1700000000:R> chega", "às chega");
    // O que parece menção mas não é fica como está.
    try expectClean("<@abc> <#> <:x:>", "<@abc> <#> <:x:>");
}

test "fala: texto enorme é cortado sem partir um caractere" {
    var big: [max_texto * 6]u8 = undefined;
    var n: usize = 0;
    while (n + 2 <= big.len) : (n += 2) @memcpy(big[n..][0..2], "é");
    var b: [100]u8 = undefined;
    const out = limpar(&b, big[0..n], nomes_fake, .{});
    try tt.expect(out.len <= 100);
    try tt.expect(std.unicode.utf8ValidateSlice(out));
}

test "fala: /tts no começo, e só com texto" {
    try tt.expectEqualStrings("bom dia", stripTts("/tts bom dia").?);
    try tt.expectEqualStrings("bom dia", stripTts("  /TTS   bom dia  ").?);
    try tt.expectEqualStrings("a\nb", stripTts("/tts a\nb").?);
    try tt.expectEqual(null, stripTts("/tts"));
    try tt.expectEqual(null, stripTts("/tts   "));
    try tt.expectEqual(null, stripTts("/ttsx oi"));
    try tt.expectEqual(null, stripTts("oi /tts oi"));
}

test "fala: quando uma mensagem é lida" {
    const base: Situacao = .{ .ligado = true, .quando = .canal_aberto, .proprias = false, .tts = true, .nossa = false, .no_canal_aberto = true, .surdo = false };
    try tt.expect(deveLer(base));
    var s = base;
    s.no_canal_aberto = false;
    try tt.expect(!deveLer(s));
    s.quando = .todos;
    try tt.expect(deveLer(s));
    s.quando = .nunca;
    try tt.expect(!deveLer(s));
    // Sem o tts da mensagem, desligado, ensurdecido, escondida: não.
    inline for (.{ "tts", "ligado" }) |f| {
        var x = base;
        @field(x, f) = false;
        try tt.expect(!deveLer(x));
    }
    s = base;
    s.surdo = true;
    try tt.expect(!deveLer(s));
    s = base;
    s.escondida = true;
    try tt.expect(!deveLer(s));
    // As nossas só com "ler as minhas".
    s = base;
    s.nossa = true;
    try tt.expect(!deveLer(s));
    s.proprias = true;
    try tt.expect(deveLer(s));
}
