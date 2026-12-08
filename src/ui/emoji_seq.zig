//! Os emoji que são uma sequência e que o ImGui não sabe juntar: a tecla (um dígito, `#` ou
//! `*`, o seletor de variação U+FE0F opcional e o U+20E3), como 2️⃣, e a bandeira (duas
//! letras regionais, U+1F1E6 a U+1F1FF), como 🇧🇷. Desenhando letra por letra, a tecla saía
//! "2" e uma caixa vazia e a bandeira, duas letras. O desenho comum do texto (ui/draw.zig)
//! acha as sequências aqui e as desenha como um emoji só (ui/emoji_lig.zig).
//!
//! Aqui só bytes, sem fonte nem tela: achar as sequências num texto, não cortar uma no meio,
//! e achar na tabela GSUB da fonte de emoji a letra que a fonte desenha para a sequência.
const std = @import("std");

pub const Kind = enum(u8) { keycap, flag };

pub const Seq = struct {
    start: usize,
    len: usize,
    kind: Kind,
    /// A tecla: o caractere ('0'…'9', '#', '*'). A bandeira: a primeira letra (0 = A).
    a: u8,
    /// A bandeira: a segunda letra (0 = A). A tecla: 0.
    b: u8 = 0,

    /// Uma chave para o cache dos desenhos.
    pub fn key(q: Seq) u32 {
        return (@as(u32, @intFromEnum(q.kind)) << 16) | (@as(u32, q.a) << 8) | q.b;
    }

    /// Os caracteres da sequência, como a fonte os vê (com o FE0F da tecla).
    pub fn codepoints(q: Seq, out: *[3]u21) []const u21 {
        switch (q.kind) {
            .keycap => {
                out.* = .{ q.a, 0xFE0F, 0x20E3 };
                return out[0..3];
            },
            .flag => {
                out[0] = 0x1F1E6 + @as(u21, q.a);
                out[1] = 0x1F1E6 + @as(u21, q.b);
                return out[0..2];
            },
        }
    }

    /// O texto do desenho de reserva: o caractere da tecla, as duas letras da bandeira.
    pub fn label(q: Seq, buf: *[2]u8) []const u8 {
        switch (q.kind) {
            .keycap => {
                buf[0] = q.a;
                return buf[0..1];
            },
            .flag => {
                buf.* = .{ 'A' + q.a, 'A' + q.b };
                return buf[0..2];
            },
        }
    }
};

const keycap_mark = "\u{20E3}";
const vs16 = "\u{FE0F}";

/// Uma letra regional em `i` (os 4 bytes F0 9F 87 A6…BF): o número dela (0 = A).
fn riAt(s: []const u8, i: usize) ?u8 {
    if (i + 4 > s.len or s[i] != 0xF0 or s[i + 1] != 0x9F or s[i + 2] != 0x87) return null;
    const x = s[i + 3];
    if (x < 0xA6 or x > 0xBF) return null;
    return x - 0xA6;
}

fn keyBase(ch: u8) bool {
    return (ch >= '0' and ch <= '9') or ch == '#' or ch == '*';
}

/// O texto tem alguma sequência? O caminho de quase todo texto: duas buscas por um byte que
/// texto comum quase nunca tem (vetorizadas pela biblioteca), sem decodificar nada.
pub fn any(s: []const u8) bool {
    if (s.len < 4) return false;
    var i: usize = 0;
    while (std.mem.indexOfScalarPos(u8, s, i, 0xE2)) |k| {
        if (k > 0 and k + 2 < s.len and s[k + 1] == 0x83 and s[k + 2] == 0xA3) return true;
        i = k + 1;
    }
    i = 0;
    while (std.mem.indexOfScalarPos(u8, s, i, 0xF0)) |k| {
        if (riAt(s, k) != null and riAt(s, k + 4) != null) return true;
        i = k + 1;
    }
    return false;
}

/// A próxima sequência a partir de `from` (que precisa ser o começo de um caractere, e o
/// começo do texto ou o fim de uma sequência anterior, para as letras regionais parearem
/// do começo, como manda o Unicode).
pub fn next(s: []const u8, from: usize) ?Seq {
    var i = from;
    while (i < s.len) {
        const ch = s[i];
        if (ch == 0xF0) if (riAt(s, i)) |a| {
            if (riAt(s, i + 4)) |b| return .{ .start = i, .len = 8, .kind = .flag, .a = a, .b = b };
            // Letra sozinha: fica como está.
            i += 4;
            continue;
        };
        if (keyBase(ch)) {
            const rest = s[i + 1 ..];
            if (std.mem.startsWith(u8, rest, vs16 ++ keycap_mark)) return .{ .start = i, .len = 7, .kind = .keycap, .a = ch };
            if (std.mem.startsWith(u8, rest, keycap_mark)) return .{ .start = i, .len = 4, .kind = .keycap, .a = ch };
        }
        i += 1;
    }
    return null;
}

/// O texto é uma sequência só (o emoji do seletor, de uma reação).
pub fn single(s: []const u8) ?Seq {
    if (s.len < 4 or s.len > 8) return null;
    const q = next(s, 0) orelse return null;
    return if (q.start == 0 and q.len == s.len) q else null;
}

/// Cortar `s` em `at` sem partir uma sequência: se `at` cai dentro de uma, volta para o
/// começo dela (o "…" do texto que não cabe não deixa um "2" sem a tecla).
pub fn safeCut(s: []const u8, at: usize) usize {
    if (at == 0 or at >= s.len or !any(s)) return at;
    var i: usize = 0;
    while (next(s, i)) |q| {
        if (q.start >= at) break;
        if (at < q.start + q.len) return q.start;
        i = q.start + q.len;
    }
    return at;
}

// --- A tabela GSUB ---------------------------------------------------------------------------
// A fonte de emoji diz, numa ligadura (o tipo 4 da GSUB, às vezes dentro de uma extensão, o
// tipo 7), que as letras [2, FE0F, 20E3] viram a letra N. Quem shapeia o texto (o HarfBuzz)
// aplica isso; aqui só a busca: dada a sequência em números de letra, qual letra a fonte usa.
// Tudo com o limite conferido: tabela estragada é "não achou", nunca leitura fora.

fn be16(t: []const u8, off: usize) ?u16 {
    if (off + 2 > t.len) return null;
    return std.mem.readInt(u16, t[off..][0..2], .big);
}

fn be32(t: []const u8, off: usize) ?u32 {
    if (off + 4 > t.len) return null;
    return std.mem.readInt(u32, t[off..][0..4], .big);
}

/// A posição de `g` na cobertura em `off` (formato 1: a lista ordenada; 2: as faixas).
fn coverage(t: []const u8, off: usize, g: u16) ?usize {
    const fmt = be16(t, off) orelse return null;
    const n = be16(t, off + 2) orelse return null;
    switch (fmt) {
        1 => {
            var lo: usize = 0;
            var hi: usize = n;
            while (lo < hi) {
                const mid = lo + (hi - lo) / 2;
                const v = be16(t, off + 4 + mid * 2) orelse return null;
                if (v == g) return mid;
                if (v < g) lo = mid + 1 else hi = mid;
            }
            return null;
        },
        2 => for (0..n) |i| {
            const r = off + 4 + i * 6;
            const start = be16(t, r) orelse return null;
            const end = be16(t, r + 2) orelse return null;
            if (g >= start and g <= end) return @as(usize, be16(t, r + 4) orelse return null) + (g - start);
        },
        else => {},
    }
    return null;
}

/// Uma tabela de ligaduras (formato 1) em `st`: a letra de `glyphs`, se ela tiver.
fn ligaduraEm(t: []const u8, st: usize, glyphs: []const u16) ?u16 {
    if ((be16(t, st) orelse return null) != 1) return null;
    const cov = st + @as(usize, be16(t, st + 2) orelse return null);
    const idx = coverage(t, cov, glyphs[0]) orelse return null;
    const n_sets = be16(t, st + 4) orelse return null;
    if (idx >= n_sets) return null;
    const set = st + @as(usize, be16(t, st + 6 + idx * 2) orelse return null);
    const n = be16(t, set) orelse return null;
    for (0..n) |i| {
        const lg = set + @as(usize, be16(t, set + 2 + i * 2) orelse return null);
        const glyph = be16(t, lg) orelse continue;
        const comps = be16(t, lg + 2) orelse continue;
        if (comps != glyphs.len) continue;
        const ok = for (glyphs[1..], 0..) |g, k| {
            if ((be16(t, lg + 4 + k * 2) orelse break false) != g) break false;
        } else true;
        if (ok) return glyph;
    }
    return null;
}

/// A letra que a fonte desenha para a sequência `glyphs` (os números das letras de cada
/// caractere), procurando em todas as ligaduras da tabela GSUB `t`.
pub fn ligadura(t: []const u8, glyphs: []const u16) ?u16 {
    if (glyphs.len < 2) return null;
    for (glyphs) |g| if (g == 0) return null;
    const list: usize = be16(t, 8) orelse return null;
    if (list == 0) return null;
    const n = be16(t, list) orelse return null;
    for (0..n) |i| {
        const lo: usize = list + @as(usize, be16(t, list + 2 + i * 2) orelse return null);
        const kind = be16(t, lo) orelse continue;
        const subs = be16(t, lo + 4) orelse continue;
        for (0..subs) |j| {
            var st: usize = lo + @as(usize, be16(t, lo + 6 + j * 2) orelse break);
            var k = kind;
            if (k == 7) {
                // Extensão: o tipo de verdade e um deslocamento de 32 bits.
                if ((be16(t, st) orelse continue) != 1) continue;
                k = be16(t, st + 2) orelse continue;
                st += @as(usize, be32(t, st + 4) orelse continue);
            }
            if (k != 4) continue;
            if (ligaduraEm(t, st, glyphs)) |g| return g;
        }
    }
    return null;
}

// --- Testes ------------------------------------------------------------------------------

const testing = std.testing;

test "emoji seq: a tecla com e sem o FE0F, no meio do texto" {
    const s = "vai 2\u{FE0F}\u{20E3} e #\u{20E3}!";
    try testing.expect(any(s));
    const a = next(s, 0).?;
    try testing.expectEqual(Kind.keycap, a.kind);
    try testing.expectEqual(@as(u8, '2'), a.a);
    try testing.expectEqual(@as(usize, 4), a.start);
    try testing.expectEqual(@as(usize, 7), a.len);
    const b = next(s, a.start + a.len).?;
    try testing.expectEqual(@as(u8, '#'), b.a);
    try testing.expectEqual(@as(usize, 4), b.len);
    try testing.expect(next(s, b.start + b.len) == null);
}

test "emoji seq: dígito sem a tecla, o FE0F sozinho e texto comum não são sequência" {
    try testing.expect(!any("nada aqui 123 → … •"));
    try testing.expect(!any("1\u{FE0F} e ⚠\u{FE0F}"));
    try testing.expect(next("1\u{FE0F} x", 0) == null);
    try testing.expect(!any("😀🎉"));
}

test "emoji seq: bandeiras pareiam do começo e a letra sobrando fica" {
    const s = "\u{1F1E7}\u{1F1F7}\u{1F1FA}\u{1F1F8}\u{1F1EF}";
    try testing.expect(any(s));
    const br = next(s, 0).?;
    try testing.expectEqual(Kind.flag, br.kind);
    try testing.expectEqual(@as(u8, 'B' - 'A'), br.a);
    try testing.expectEqual(@as(u8, 'R' - 'A'), br.b);
    const us = next(s, 8).?;
    try testing.expectEqual(@as(u8, 'U' - 'A'), us.a);
    try testing.expectEqual(@as(u8, 'S' - 'A'), us.b);
    // A quinta letra, sozinha, não vira bandeira.
    try testing.expect(next(s, 16) == null);
    // Uma letra só não é sequência.
    try testing.expect(!any("\u{1F1E7} b"));
    var lb: [2]u8 = undefined;
    try testing.expectEqualStrings("BR", br.label(&lb));
}

test "emoji seq: sequência sozinha, chave e corte sem partir" {
    try testing.expect(single("2\u{FE0F}\u{20E3}") != null);
    try testing.expect(single("\u{1F1E7}\u{1F1F7}") != null);
    try testing.expect(single("a2\u{FE0F}\u{20E3}") == null);
    try testing.expect(single("2\u{FE0F}\u{20E3}2\u{FE0F}\u{20E3}") == null);
    const k1 = single("1\u{FE0F}\u{20E3}").?.key();
    const k2 = single("1\u{20E3}").?.key();
    try testing.expectEqual(k1, k2);
    try testing.expect(k1 != single("\u{1F1E7}\u{1F1F7}").?.key());
    const s = "ab3\u{FE0F}\u{20E3}cd";
    // Dentro da tecla volta para o começo dela; fora, fica.
    try testing.expectEqual(@as(usize, 2), safeCut(s, 3));
    try testing.expectEqual(@as(usize, 2), safeCut(s, 8));
    try testing.expectEqual(@as(usize, 9), safeCut(s, 9));
    try testing.expectEqual(@as(usize, 2), safeCut(s, 2));
    try testing.expectEqual(@as(usize, 1), safeCut("abc", 1));
    var cps: [3]u21 = undefined;
    try testing.expectEqualSlices(u21, &.{ '3', 0xFE0F, 0x20E3 }, single("3\u{20E3}").?.codepoints(&cps));
}

test "emoji seq: ligadura na GSUB, direta e numa extensão, cobertura 1 e 2" {
    // Cabeçalho, a lista com duas consultas (tipo 4 e tipo 7 → 4), duas tabelas de ligadura.
    const t = [_]u8{
        0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x0A, // 0: versão, script, feature, lookup=10
        0x00, 0x02, 0x00, 0x06, 0x00, 0x0E, // 10: 2 consultas, em 16 e 24
        0x00, 0x04, 0x00, 0x00, 0x00, 0x01, 0x00, 0x10, // 16: tipo 4, 1 tabela em 32
        0x00, 0x07, 0x00, 0x00, 0x00, 0x01, 0x00, 0x24, // 24: tipo 7, 1 tabela em 60
        0x00, 0x01, 0x00, 0x08, 0x00, 0x01, 0x00, 0x0E, // 32: formato 1, cobertura em 40, 1 conjunto em 46
        0x00, 0x01, 0x00, 0x01, 0x00, 0x05, // 40: cobertura 1: a letra 5
        0x00, 0x01, 0x00, 0x04, // 46: 1 ligadura, em 50
        0x01, 0xF4, 0x00, 0x03, 0x00, 0x06, 0x00, 0x07, 0x00, 0x00, // 50: letra 500 = [5, 6, 7] (e 2 de folga)
        0x00, 0x01, 0x00, 0x04, 0x00, 0x00, 0x00, 0x08, // 60: extensão do tipo 4, em 68
        0x00, 0x01, 0x00, 0x08, 0x00, 0x01, 0x00, 0x12, // 68: formato 1, cobertura em 76, conjunto em 86
        0x00, 0x02, 0x00, 0x01, 0x00, 0x0C, 0x00, 0x14, 0x00, 0x00, // 76: cobertura 2: 12…20 → 0…
        0x00, 0x01, 0x00, 0x04, // 86: 1 ligadura, em 90
        0x02, 0x58, 0x00, 0x02, 0x00, 0x0B, // 90: letra 600 = [12, 11]
    };
    try testing.expectEqual(@as(?u16, 500), ligadura(&t, &.{ 5, 6, 7 }));
    try testing.expectEqual(@as(?u16, 600), ligadura(&t, &.{ 12, 11 }));
    try testing.expectEqual(@as(?u16, null), ligadura(&t, &.{ 5, 6 }));
    try testing.expectEqual(@as(?u16, null), ligadura(&t, &.{ 13, 11 }));
    try testing.expectEqual(@as(?u16, null), ligadura(&t, &.{ 5, 0, 7 }));
    // Tabela cortada no meio: não acha, e não lê fora.
    try testing.expectEqual(@as(?u16, null), ligadura(t[0..55], &.{ 5, 6, 7 }));
    try testing.expectEqual(@as(?u16, null), ligadura(t[0..70], &.{ 12, 11 }));
    try testing.expectEqual(@as(?u16, null), ligadura(&.{}, &.{ 12, 11 }));
}
