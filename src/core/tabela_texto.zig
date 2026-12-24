//! Uma tabela copiada do Excel, do LibreOffice ou do Google Planilhas chega como texto com
//! Tab entre as células. Aqui ela vira um bloco de código com as colunas alinhadas, que é
//! como dá para ler uma tabela no Discord. Quem oferece é ui/caixa_ajudas.zig.
const std = @import("std");

pub const max_colunas = 24;
pub const max_linhas = 400;
/// Uma célula mais comprida é cortada com "…" (uma linha não pode passar da tela).
const max_celula = 40;

pub const Forma = struct { linhas: usize, colunas: usize };

/// O texto é uma tabela? Pelo menos duas linhas e duas colunas, com as mesmas colunas em
/// todas (código indentado com Tab não tem).
pub fn forma(s: []const u8) ?Forma {
    // Barato primeiro: quase nada do que se cola tem Tab.
    if (std.mem.indexOfScalar(u8, s, '\t') == null or !std.unicode.utf8ValidateSlice(s)) return null;
    var it = linhasDe(s);
    var n: usize = 0;
    var cols: usize = 0;
    while (it.next()) |l0| {
        const l = std.mem.trimEnd(u8, l0, "\r");
        const k = std.mem.count(u8, l, "\t") + 1;
        if (n == 0) cols = k else if (k != cols) return null;
        n += 1;
        if (n > max_linhas) return null;
    }
    if (n < 2 or cols < 2 or cols > max_colunas) return null;
    return .{ .linhas = n, .colunas = cols };
}

fn linhasDe(s: []const u8) std.mem.SplitIterator(u8, .scalar) {
    return std.mem.splitScalar(u8, std.mem.trimEnd(u8, s, "\r\n"), '\n');
}

/// A largura na fonte de largura fixa (as letras largas do chinês e do japonês e os emojis
/// ocupam duas colunas; os acentos soltos, nenhuma).
pub fn largura(s: []const u8) usize {
    var n: usize = 0;
    var it = std.unicode.Utf8Iterator{ .bytes = s, .i = 0 };
    while (it.nextCodepoint()) |cp| n += larguraDe(cp);
    return n;
}

fn larguraDe(cp: u21) usize {
    if ((cp >= 0x300 and cp <= 0x36F) or cp == 0x200D or (cp >= 0xFE00 and cp <= 0xFE0F)) return 0;
    if ((cp >= 0x1100 and cp <= 0x115F) or (cp >= 0x2E80 and cp <= 0xA4CF) or (cp >= 0xAC00 and cp <= 0xD7A3) or
        (cp >= 0xF900 and cp <= 0xFAFF) or (cp >= 0xFE30 and cp <= 0xFE6F) or (cp >= 0xFF00 and cp <= 0xFF60) or cp >= 0x1F300) return 2;
    return 1;
}

/// A célula como sai: sem as aspas que a planilha põe, numa linha só, sem fechar o bloco.
fn celula(buf: *[max_celula * 4 + 4]u8, bruta: []const u8) []const u8 {
    const s = std.mem.trim(u8, bruta, " \"\r");
    var n: usize = 0;
    var col: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const k = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        const fim = @min(i + k, s.len);
        const cp = std.unicode.utf8Decode(s[i..fim]) catch '?';
        const w = larguraDe(cp);
        if (col + w > max_celula - 1 and fim < s.len) {
            @memcpy(buf[n..][0..3], "…");
            return buf[0 .. n + 3];
        }
        if (n + (fim - i) > max_celula * 4) break;
        if (s[i] == '`') buf[n] = '\'' else @memcpy(buf[n..][0 .. fim - i], s[i..fim]);
        n += fim - i;
        col += w;
        i = fim;
    }
    return buf[0..n];
}

/// Número alinha à direita ("1.234,50", "R$ 10", "-3%").
fn numero(s: []const u8) bool {
    var dig = false;
    for (s) |ch| {
        if (std.ascii.isDigit(ch)) dig = true else if (std.mem.indexOfScalar(u8, "+-.,% R$", ch) == null) return false;
    }
    return dig;
}

/// `s` como um bloco de código alinhado, com um traço embaixo da primeira linha.
pub fn formatar(a: std.mem.Allocator, s: []const u8) !?[]u8 {
    const f = forma(s) orelse return null;
    var larg: [max_colunas]usize = @splat(0);
    var num: [max_colunas]bool = @splat(true);
    var cb: [max_celula * 4 + 4]u8 = undefined;
    var it = linhasDe(s);
    var li: usize = 0;
    while (it.next()) |l| : (li += 1) {
        var ci: usize = 0;
        var cs = std.mem.splitScalar(u8, l, '\t');
        while (cs.next()) |x| : (ci += 1) {
            const t = celula(&cb, x);
            larg[ci] = @max(larg[ci], largura(t));
            if (li > 0 and t.len > 0 and !numero(t)) num[ci] = false;
        }
    }
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    try out.appendSlice(a, "```\n");
    it = linhasDe(s);
    li = 0;
    while (it.next()) |l| : (li += 1) {
        var ci: usize = 0;
        var cs = std.mem.splitScalar(u8, l, '\t');
        while (cs.next()) |x| : (ci += 1) {
            const t = celula(&cb, x);
            const falta = larg[ci] - largura(t);
            if (ci > 0) try out.appendSlice(a, " │ ");
            if (num[ci]) try out.appendNTimes(a, ' ', falta);
            try out.appendSlice(a, t);
            if (!num[ci] and ci + 1 < f.colunas) try out.appendNTimes(a, ' ', falta);
        }
        try out.append(a, '\n');
        if (li == 0) {
            for (0..f.colunas) |k| {
                if (k > 0) try out.appendSlice(a, "─┼─");
                for (0..larg[k]) |_| try out.appendSlice(a, "─");
            }
            try out.append(a, '\n');
        }
    }
    try out.appendSlice(a, "```");
    return try out.toOwnedSlice(a);
}

const tt = std.testing;

test "tabela colada: vira bloco alinhado, com os números à direita" {
    const r = (try formatar(tt.allocator, "Nome\tQtd\r\nMaçã\t5\r\nPão\t120\r\n")).?;
    defer tt.allocator.free(r);
    try tt.expectEqualStrings(
        \\```
        \\Nome │ Qtd
        \\─────┼────
        \\Maçã │   5
        \\Pão  │ 120
        \\```
    , r);
}

test "tabela colada: texto comum e código com Tab não são tabela" {
    try tt.expect(forma("oi\ttudo bem") == null);
    try tt.expect(forma("um\ndois\ntrês") == null);
    try tt.expect(forma("if (x)\n\treturn;\n") == null);
    try tt.expect(forma("a\tb\nc\n") == null);
    try tt.expect(forma("") == null);
    try tt.expect(forma(@as([40]u8, @splat('\t')) ++ "\n" ++ @as([40]u8, @splat('\t'))) == null);
}

test "tabela colada: célula comprida é cortada e crase não fecha o bloco" {
    const r = (try formatar(tt.allocator, "a\t```x```\n" ++ @as([90]u8, @splat('w')) ++ "\tb")).?;
    defer tt.allocator.free(r);
    try tt.expect(std.mem.indexOf(u8, r[3 .. r.len - 3], "```") == null);
    try tt.expect(std.mem.indexOf(u8, r, "…") != null);
    try tt.expect(std.unicode.utf8ValidateSlice(r));
    const z = try formatar(tt.allocator, "\xff\xfe\t1\n\xe2\x82\t2");
    try tt.expect(z == null);
}
