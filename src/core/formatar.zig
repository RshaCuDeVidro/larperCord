//! A barra de formatação da caixa de texto (ui/comp_messages.zig): com um trecho
//! selecionado, cada botão põe ou tira o Markdown do Discord em volta dele. O mesmo
//! botão desfaz: o marcador pode estar dentro da seleção (`**abc**` selecionado) ou
//! logo fora dela (`abc` selecionado em `**abc**`). Aqui só a conta, sem janela.
const std = @import("std");

pub const Op = enum { bold, italic, underline, strike, spoiler, code, block, quote, link };

/// O texto novo tem `len` bytes (em `out`), e a seleção vai de `sel_a` a `sel_b`.
pub const Result = struct { len: usize, sel_a: usize, sel_b: usize };

/// Escreve em `out` o texto com `op` aplicado em `text[a..b]`. null: não cabe em `out`
/// (ou a seleção não é um trecho de `text`).
pub fn apply(out: []u8, text: []const u8, a_in: usize, b_in: usize, op: Op) ?Result {
    if (a_in > b_in or b_in > text.len) return null;
    // A seleção nunca começa nem termina no meio de um caractere.
    var a = a_in;
    var b = b_in;
    while (a > 0 and a < text.len and text[a] & 0xC0 == 0x80) a -= 1;
    while (b < text.len and text[b] & 0xC0 == 0x80) b += 1;
    return switch (op) {
        .bold => symmetric(out, text, a, b, "**"),
        .italic => symmetric(out, text, a, b, "*"),
        .underline => symmetric(out, text, a, b, "__"),
        .strike => symmetric(out, text, a, b, "~~"),
        .spoiler => symmetric(out, text, a, b, "||"),
        .code => inlineCode(out, text, a, b),
        .block => codeBlock(out, text, a, b),
        .quote => quote(out, text, a, b),
        .link => link(out, text, a, b),
    };
}

/// Monta o texto novo aos pedaços, sem passar de `out`.
const Builder = struct {
    out: []u8,
    n: usize = 0,
    ok: bool = true,

    fn put(w: *Builder, s: []const u8) void {
        if (!w.ok) return;
        if (w.n + s.len > w.out.len) {
            w.ok = false;
            return;
        }
        @memcpy(w.out[w.n..][0..s.len], s);
        w.n += s.len;
    }
};

/// Quantos `ch` seguidos começam `s` (e terminam, com `from_end`).
fn run(s: []const u8, ch: u8, from_end: bool) usize {
    var n: usize = 0;
    if (from_end) {
        while (n < s.len and s[s.len - 1 - n] == ch) n += 1;
    } else {
        while (n < s.len and s[n] == ch) n += 1;
    }
    return n;
}

/// O marcador vale com esta quantidade de caracteres iguais seguidos? `***x***` é
/// negrito e itálico juntos: tem os dois; `**x**` não tem itálico.
fn markerIn(count: usize, m: []const u8) bool {
    if (m.len == 1) return count == 1 or count == 3;
    return count == 2 or count == 3;
}

fn symmetric(out: []u8, text: []const u8, a: usize, b: usize, m: []const u8) ?Result {
    const sel = text[a..b];
    const ch = m[0];
    var w: Builder = .{ .out = out };
    // Dentro da seleção: tira das pontas dela.
    if (sel.len >= m.len * 2 + 1 and markerIn(run(sel, ch, false), m) and markerIn(run(sel, ch, true), m)) {
        w.put(text[0..a]);
        w.put(sel[m.len .. sel.len - m.len]);
        w.put(text[b..]);
        return if (w.ok) .{ .len = w.n, .sel_a = a, .sel_b = b - 2 * m.len } else null;
    }
    // Logo fora: tira as duas pontas de fora.
    if (a >= m.len and b + m.len <= text.len and sel.len > 0 and
        markerIn(run(text[0..a], ch, true), m) and markerIn(run(text[b..], ch, false), m))
    {
        w.put(text[0 .. a - m.len]);
        w.put(sel);
        w.put(text[b + m.len ..]);
        return if (w.ok) .{ .len = w.n, .sel_a = a - m.len, .sel_b = b - m.len } else null;
    }
    w.put(text[0..a]);
    w.put(m);
    w.put(sel);
    w.put(m);
    w.put(text[b..]);
    return if (w.ok) .{ .len = w.n, .sel_a = a + m.len, .sel_b = b + m.len } else null;
}

/// `código`: com um acento grave dentro do trecho, o Discord pede ``  `` em volta.
fn inlineCode(out: []u8, text: []const u8, a: usize, b: usize) ?Result {
    const sel = text[a..b];
    var w: Builder = .{ .out = out };
    if (sel.len >= 6 and std.mem.startsWith(u8, sel, "`` ") and std.mem.endsWith(u8, sel, " ``")) {
        w.put(text[0..a]);
        w.put(sel[3 .. sel.len - 3]);
        w.put(text[b..]);
        return if (w.ok) .{ .len = w.n, .sel_a = a, .sel_b = b - 6 } else null;
    }
    if (a >= 3 and b + 3 <= text.len and std.mem.eql(u8, text[a - 3 .. a], "`` ") and std.mem.eql(u8, text[b .. b + 3], " ``")) {
        w.put(text[0 .. a - 3]);
        w.put(sel);
        w.put(text[b + 3 ..]);
        return if (w.ok) .{ .len = w.n, .sel_a = a - 3, .sel_b = b - 3 } else null;
    }
    if (std.mem.indexOf(u8, sel, "```") == null) {
        if (symmetricCode(text, a, b)) |r| return copyTo(out, text, r);
    }
    if (std.mem.indexOfScalar(u8, sel, '`') != null) {
        w.put(text[0..a]);
        w.put("`` ");
        w.put(sel);
        w.put(" ``");
        w.put(text[b..]);
        return if (w.ok) .{ .len = w.n, .sel_a = a + 3, .sel_b = b + 3 } else null;
    }
    return symmetric(out, text, a, b, "`");
}

/// Tirar `x` de `` `x` `` (dentro ou fora da seleção): o que cortar.
const Cut = struct { keep: [3][2]usize, sel_a: usize, sel_b: usize };

fn symmetricCode(text: []const u8, a: usize, b: usize) ?Cut {
    const sel = text[a..b];
    if (sel.len >= 3 and run(sel, '`', false) == 1 and run(sel, '`', true) == 1)
        return .{ .keep = .{ .{ 0, a }, .{ a + 1, b - 1 }, .{ b, text.len } }, .sel_a = a, .sel_b = b - 2 };
    if (a >= 1 and b + 1 <= text.len and sel.len > 0 and run(text[0..a], '`', true) == 1 and run(text[b..], '`', false) == 1)
        return .{ .keep = .{ .{ 0, a - 1 }, .{ a, b }, .{ b + 1, text.len } }, .sel_a = a - 1, .sel_b = b - 1 };
    return null;
}

fn copyTo(out: []u8, text: []const u8, r: Cut) ?Result {
    var w: Builder = .{ .out = out };
    for (r.keep) |k| w.put(text[k[0]..k[1]]);
    return if (w.ok) .{ .len = w.n, .sel_a = r.sel_a, .sel_b = r.sel_b } else null;
}

/// Bloco de código: ``` numa linha antes e numa depois (com quebras de linha se o trecho
/// não começa ou não termina numa).
fn codeBlock(out: []u8, text: []const u8, a: usize, b: usize) ?Result {
    const sel = text[a..b];
    var w: Builder = .{ .out = out };
    if (sel.len >= 6 and std.mem.startsWith(u8, sel, "```") and std.mem.endsWith(u8, sel, "```")) {
        // Tira a primeira linha (``` e a linguagem) e o ``` do fim.
        const first_nl = std.mem.indexOfScalar(u8, sel, '\n') orelse 3;
        var inner_from = @min(first_nl + 1, sel.len - 3);
        if (first_nl == 3 and sel.len > 3 and sel[3] != '\n') inner_from = 3;
        var inner_to = sel.len - 3;
        if (inner_to > inner_from and sel[inner_to - 1] == '\n') inner_to -= 1;
        if (inner_to < inner_from) inner_to = inner_from;
        w.put(text[0..a]);
        w.put(sel[inner_from..inner_to]);
        w.put(text[b..]);
        return if (w.ok) .{ .len = w.n, .sel_a = a, .sel_b = a + (inner_to - inner_from) } else null;
    }
    if (a >= 4 and b + 4 <= text.len and std.mem.eql(u8, text[a - 4 .. a], "```\n") and std.mem.eql(u8, text[b .. b + 4], "\n```")) {
        w.put(text[0 .. a - 4]);
        w.put(sel);
        w.put(text[b + 4 ..]);
        return if (w.ok) .{ .len = w.n, .sel_a = a - 4, .sel_b = b - 4 } else null;
    }
    const lead: []const u8 = if (a > 0 and text[a - 1] != '\n') "\n```\n" else "```\n";
    const tail: []const u8 = if (b < text.len and text[b] != '\n') "\n```\n" else "\n```";
    w.put(text[0..a]);
    w.put(lead);
    w.put(sel);
    w.put(tail);
    w.put(text[b..]);
    return if (w.ok) .{ .len = w.n, .sel_a = a + lead.len, .sel_b = b + lead.len } else null;
}

/// Citação: "> " no começo de cada linha do trecho (a primeira desde o começo dela).
/// Todas já citadas: tira.
fn quote(out: []u8, text: []const u8, a: usize, b_in: usize) ?Result {
    const start = if (std.mem.lastIndexOfScalar(u8, text[0..a], '\n')) |k| k + 1 else 0;
    // Seleção que termina logo depois de uma quebra de linha não leva a linha de baixo.
    const b = if (b_in > a and text[b_in - 1] == '\n') b_in - 1 else b_in;
    const lines = text[start..b];
    var all_quoted = true;
    var it = std.mem.splitScalar(u8, lines, '\n');
    while (it.next()) |ln| {
        if (!(std.mem.startsWith(u8, ln, "> ") or std.mem.eql(u8, ln, ">"))) all_quoted = false;
    }
    var w: Builder = .{ .out = out };
    w.put(text[0..start]);
    var first = true;
    var removed_before_a: usize = 0;
    var delta: isize = 0;
    it = std.mem.splitScalar(u8, lines, '\n');
    while (it.next()) |ln| {
        if (!first) w.put("\n");
        if (all_quoted) {
            const cut: usize = if (std.mem.startsWith(u8, ln, "> ")) 2 else 1;
            w.put(ln[cut..]);
            delta -= @intCast(cut);
            if (first) removed_before_a = @min(cut, a - start);
        } else {
            w.put("> ");
            w.put(ln);
            delta += 2;
        }
        first = false;
    }
    w.put(text[b..]);
    if (!w.ok) return null;
    const new_b: usize = @intCast(@as(isize, @intCast(b)) + delta);
    const new_a = if (all_quoted) a - removed_before_a else a + 2;
    return .{ .len = w.n, .sel_a = @min(new_a, new_b), .sel_b = new_b };
}

fn looksLikeUrl(s: []const u8) bool {
    if (!(std.mem.startsWith(u8, s, "https://") or std.mem.startsWith(u8, s, "http://"))) return false;
    return std.mem.indexOfAny(u8, s, " \t\n") == null;
}

/// Link com nome: `[texto](endereço)`. Trecho que já é um endereço: os colchetes vazios
/// antes dele, com o cursor lá dentro para o nome. Texto: o endereço para preencher,
/// selecionado. `[x](y)` inteiro selecionado volta a ser só `x`.
fn link(out: []u8, text: []const u8, a: usize, b: usize) ?Result {
    const sel = text[a..b];
    var w: Builder = .{ .out = out };
    if (sel.len >= 4 and sel[0] == '[' and sel[sel.len - 1] == ')') {
        if (std.mem.indexOf(u8, sel, "](")) |mid| {
            const label = sel[1..mid];
            w.put(text[0..a]);
            w.put(label);
            w.put(text[b..]);
            return if (w.ok) .{ .len = w.n, .sel_a = a, .sel_b = a + label.len } else null;
        }
    }
    if (looksLikeUrl(sel)) {
        w.put(text[0..a]);
        w.put("[](");
        w.put(sel);
        w.put(")");
        w.put(text[b..]);
        return if (w.ok) .{ .len = w.n, .sel_a = a + 1, .sel_b = a + 1 } else null;
    }
    const placeholder = "https://";
    w.put(text[0..a]);
    w.put("[");
    w.put(sel);
    w.put("](");
    w.put(placeholder);
    w.put(")");
    w.put(text[b..]);
    const at = a + 1 + sel.len + 2;
    return if (w.ok) .{ .len = w.n, .sel_a = at, .sel_b = at + placeholder.len } else null;
}

// --- Testes ---------------------------------------------------------------------------

const tt = std.testing;

fn expectApply(text: []const u8, a: usize, b: usize, op: Op, want: []const u8, want_sel: []const u8) !void {
    var buf: [256]u8 = undefined;
    const r = apply(&buf, text, a, b, op) orelse return error.NaoCoube;
    try tt.expectEqualStrings(want, buf[0..r.len]);
    try tt.expectEqualStrings(want_sel, buf[r.sel_a..r.sel_b]);
}

/// Aplicar duas vezes (na seleção que a primeira deixou) volta ao texto de antes.
fn expectToggle(text: []const u8, a: usize, b: usize, op: Op) !void {
    var b1: [256]u8 = undefined;
    var b2: [256]u8 = undefined;
    const r1 = apply(&b1, text, a, b, op) orelse return error.NaoCoube;
    const r2 = apply(&b2, b1[0..r1.len], r1.sel_a, r1.sel_b, op) orelse return error.NaoCoube;
    try tt.expectEqualStrings(text, b2[0..r2.len]);
    try tt.expectEqualStrings(text[a..b], b2[r2.sel_a..r2.sel_b]);
}

test "recursos: formatar põe o marcador em volta e deixa o trecho selecionado" {
    try expectApply("abcdefgh", 0, 3, .bold, "**abc**defgh", "abc");
    try expectApply("abcdefgh", 2, 5, .italic, "ab*cde*fgh", "cde");
    try expectApply("abcdefgh", 2, 5, .underline, "ab__cde__fgh", "cde");
    try expectApply("abcdefgh", 2, 5, .strike, "ab~~cde~~fgh", "cde");
    try expectApply("abcdefgh", 2, 5, .spoiler, "ab||cde||fgh", "cde");
    try expectApply("abcdefgh", 2, 5, .code, "ab`cde`fgh", "cde");
}

test "recursos: formatar o mesmo botão tira, com o marcador dentro ou fora da seleção" {
    for ([_]Op{ .bold, .italic, .underline, .strike, .spoiler, .code }) |op| {
        try expectToggle("um texto qualquer", 3, 8, op);
        try expectToggle("tudo", 0, 4, op);
    }
    // O marcador dentro da seleção também sai.
    try expectApply("x **abc** y", 2, 9, .bold, "x abc y", "abc");
    try expectApply("x ||abc|| y", 2, 9, .spoiler, "x abc y", "abc");
    try expectApply("x `abc` y", 2, 7, .code, "x abc y", "abc");
}

test "recursos: formatar não confunde itálico com negrito" {
    // Itálico num trecho em negrito: os dois juntos (***), e não tira um * do negrito.
    try expectApply("**abc**", 2, 5, .italic, "***abc***", "abc");
    try expectApply("***abc***", 3, 6, .italic, "**abc**", "abc");
    try expectApply("***abc***", 3, 6, .bold, "*abc*", "abc");
    try expectApply("*abc*", 1, 4, .bold, "***abc***", "abc");
}

test "recursos: formatar código com acento grave dentro usa as duas crases" {
    try expectApply("use a`b aqui", 4, 7, .code, "use `` a`b `` aqui", "a`b");
    try expectToggle("use a`b aqui", 4, 7, .code);
}

test "recursos: formatar bloco de código em linhas próprias" {
    try expectApply("antes meio depois", 6, 10, .block, "antes \n```\nmeio\n```\n depois", "meio");
    try expectApply("linha1\nlinha2", 0, 13, .block, "```\nlinha1\nlinha2\n```", "linha1\nlinha2");
    try expectToggle("linha1\nlinha2", 0, 13, .block);
    // O bloco inteiro selecionado, com a linguagem: sai a cerca toda.
    try expectApply("```zig\nconst a = 1;\n```", 0, 23, .block, "const a = 1;", "const a = 1;");
}

test "recursos: formatar citação em cada linha, e de novo tira" {
    try expectApply("um\ndois\ntrês", 0, 8, .quote, "> um\n> dois\ntrês", "um\n> dois");
    try expectApply("> um\n> dois", 2, 11, .quote, "um\ndois", "um\ndois");
    // A seleção no meio da linha cita a linha toda.
    try expectApply("ola mundo", 4, 9, .quote, "> ola mundo", "mundo");
}

test "recursos: formatar link com nome e endereço" {
    try expectApply("veja aqui hoje", 5, 9, .link, "veja [aqui](https://) hoje", "https://");
    var buf: [128]u8 = undefined;
    const r = apply(&buf, "site https://exemplo.com.br", 5, 27, .link).?;
    try tt.expectEqualStrings("site [](https://exemplo.com.br)", buf[0..r.len]);
    try tt.expectEqual(r.sel_a, r.sel_b);
    try tt.expectEqual(@as(usize, 6), r.sel_a);
    try expectApply("[nome](https://x.y)", 0, 19, .link, "nome", "nome");
}

test "recursos: formatar não passa do espaço da caixa nem corta um caractere" {
    var small: [10]u8 = undefined;
    try tt.expect(apply(&small, "abcdefgh", 0, 8, .bold) == null);
    try tt.expect(apply(&small, "abc", 2, 1, .bold) == null);
    // Seleção no meio de "ç": vai para a borda do caractere.
    var buf: [64]u8 = undefined;
    const r = apply(&buf, "ação", 2, 3, .bold).?;
    try tt.expect(std.unicode.utf8ValidateSlice(buf[0..r.len]));
}
