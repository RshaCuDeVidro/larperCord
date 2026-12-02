//! O que mudou numa mensagem editada, palavra por palavra: o texto de antes e o de
//! depois viram pedaços (palavras, espaços, cada sinal de pontuação, cada ideograma ou
//! kana, cada emoji), o começo e o fim iguais saem da conta e o meio passa pela maior
//! subsequência comum (LCS). Quem desenha (ui/edicoes.zig) risca de vermelho o que saiu
//! e sublinha de verde o que entrou.
//!
//! Com teto: um meio grande demais (uma mensagem de 4000 caracteres reescrita inteira)
//! não vira uma tabela de milhões de células; vira "saiu tudo isto, entrou tudo aquilo",
//! que é a verdade nesse caso. Puro e testado no `zig build test`.
const std = @import("std");

pub const Tipo = enum { igual, saiu, entrou };

/// Um trecho do resultado: `texto` aponta para dentro do texto de antes (`igual` e
/// `saiu`) ou do de depois (`entrou`).
pub const Op = struct { tipo: Tipo, texto: []const u8 };

/// Pedaços por lado depois de tirar o começo e o fim iguais; e células da tabela.
pub const max_pedacos = 2000;
pub const max_celulas: usize = 250_000;

const Pedaco = []const u8;

const Classe = enum { espaco, palavra, sozinho };

/// A classe de um caractere: letras, números (de qualquer alfabeto com espaço entre as
/// palavras) e o resto de uma palavra juntam; espaço junta com espaço; pontuação,
/// ideogramas, kana e emoji ficam um por pedaço (japonês e chinês não têm espaço entre
/// as palavras, então cada caractere conta).
fn classe(cp: u21) Classe {
    if (cp == ' ' or cp == '\t' or cp == '\n' or cp == '\r' or cp == 0xA0 or cp == 0x3000) return .espaco;
    if (cp < 0x80) {
        if (std.ascii.isAlphanumeric(@intCast(cp)) or cp == '_' or cp == '\'') return .palavra;
        return .sozinho;
    }
    // Pontuação geral, símbolos, setas, caixas, CJK e emoji.
    if (cp >= 0x2000 and cp <= 0x2BFF) return .sozinho;
    if (cp >= 0x2E80 and cp <= 0x9FFF) return .sozinho;
    if (cp >= 0xF900 and cp <= 0xFAFF) return .sozinho;
    if (cp >= 0xFE30 and cp <= 0xFE4F) return .sozinho;
    if (cp >= 0xFF00 and cp <= 0xFF65) return .sozinho;
    if (cp >= 0x1F000) return .sozinho;
    if (cp == 0xA1 or cp == 0xBF or cp == 0xAB or cp == 0xBB or cp == 0xB7) return .sozinho;
    return .palavra;
}

/// O próximo pedaço de `s` a partir de `i` (devolve onde ele termina). Byte que não é
/// UTF-8 válido: um pedaço só dele.
fn proximo(s: []const u8, i: usize) usize {
    const first = cpAt(s, i) orelse return i + 1;
    const k = classe(first.cp);
    var e = i + first.len;
    if (k == .sozinho) {
        // O seletor de variação e o "zero width joiner" grudam no emoji de antes.
        while (cpAt(s, e)) |nx| {
            if (nx.cp != 0xFE0F and nx.cp != 0x200D and !(nx.cp >= 0x1F3FB and nx.cp <= 0x1F3FF)) break;
            e += nx.len;
            if (nx.cp == 0x200D) if (cpAt(s, e)) |after| {
                e += after.len;
            };
        }
        return e;
    }
    while (cpAt(s, e)) |nx| {
        // Acento combinando (U+0300…U+036F) gruda na letra.
        const nk = if (nx.cp >= 0x300 and nx.cp <= 0x36F) k else classe(nx.cp);
        if (nk != k) break;
        e += nx.len;
    }
    return e;
}

const Cp = struct { cp: u21, len: usize };

fn cpAt(s: []const u8, i: usize) ?Cp {
    if (i >= s.len) return null;
    const n = std.unicode.utf8ByteSequenceLength(s[i]) catch return null;
    if (i + n > s.len) return null;
    const cp = std.unicode.utf8Decode(s[i .. i + n]) catch return null;
    return .{ .cp = cp, .len = n };
}

/// Os pedaços de `s`, em ordem; juntos, são `s` inteiro.
pub fn pedacos(gpa: std.mem.Allocator, s: []const u8) ![]Pedaco {
    var out: std.ArrayList(Pedaco) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < s.len) {
        const e = proximo(s, i);
        try out.append(gpa, s[i..e]);
        i = e;
    }
    return out.toOwnedSlice(gpa);
}

/// O que mudou de `antes` para `depois`, em `out` (os trechos seguidos do mesmo tipo
/// já juntos). Juntando `igual` e `saiu` dá `antes`; juntando `igual` e `entrou` dá
/// `depois`.
pub fn diff(gpa: std.mem.Allocator, antes: []const u8, depois: []const u8, out: *std.ArrayList(Op)) !void {
    out.clearRetainingCapacity();
    const a = try pedacos(gpa, antes);
    defer gpa.free(a);
    const b = try pedacos(gpa, depois);
    defer gpa.free(b);
    // O começo e o fim iguais.
    var pre: usize = 0;
    while (pre < a.len and pre < b.len and std.mem.eql(u8, a[pre], b[pre])) pre += 1;
    var suf: usize = 0;
    while (suf < a.len - pre and suf < b.len - pre and std.mem.eql(u8, a[a.len - 1 - suf], b[b.len - 1 - suf])) suf += 1;
    for (a[0..pre]) |p| try push(gpa, out, .igual, p);
    const am = a[pre .. a.len - suf];
    const bm = b[pre .. b.len - suf];
    if (am.len > max_pedacos or bm.len > max_pedacos or am.len * bm.len > max_celulas) {
        for (am) |p| try push(gpa, out, .saiu, p);
        for (bm) |p| try push(gpa, out, .entrou, p);
    } else try lcs(gpa, am, bm, out);
    for (a[a.len - suf ..]) |p| try push(gpa, out, .igual, p);
}

/// A tabela da maior subsequência comum, de trás para frente: `t[i][j]` é o tamanho
/// dela entre `a[i..]` e `b[j..]`. Daí sai o caminho da frente para trás.
fn lcs(gpa: std.mem.Allocator, a: []const Pedaco, b: []const Pedaco, out: *std.ArrayList(Op)) !void {
    const w = b.len + 1;
    const t = try gpa.alloc(u16, (a.len + 1) * w);
    defer gpa.free(t);
    @memset(t, 0);
    var i = a.len;
    while (i > 0) {
        i -= 1;
        var jj = b.len;
        while (jj > 0) {
            jj -= 1;
            t[i * w + jj] = if (std.mem.eql(u8, a[i], b[jj])) t[(i + 1) * w + jj + 1] + 1 else @max(t[(i + 1) * w + jj], t[i * w + jj + 1]);
        }
    }
    var x: usize = 0;
    var y: usize = 0;
    while (x < a.len or y < b.len) {
        if (x < a.len and y < b.len and std.mem.eql(u8, a[x], b[y])) {
            try push(gpa, out, .igual, a[x]);
            x += 1;
            y += 1;
        } else if (y < b.len and (x == a.len or t[x * w + y + 1] >= t[(x + 1) * w + y])) {
            // Empate: o que saiu antes do que entrou, na leitura ("velho novo").
            if (x < a.len and t[x * w + y + 1] == t[(x + 1) * w + y]) {
                try push(gpa, out, .saiu, a[x]);
                x += 1;
            } else {
                try push(gpa, out, .entrou, b[y]);
                y += 1;
            }
        } else {
            try push(gpa, out, .saiu, a[x]);
            x += 1;
        }
    }
}

/// Junta com o trecho de antes quando é do mesmo tipo e vem logo depois dele no mesmo
/// texto (os pedaços são fatias seguidas da mesma string).
fn push(gpa: std.mem.Allocator, out: *std.ArrayList(Op), tipo: Tipo, p: []const u8) !void {
    if (p.len == 0) return;
    if (out.items.len > 0) {
        const last = &out.items[out.items.len - 1];
        if (last.tipo == tipo and last.texto.ptr + last.texto.len == p.ptr) {
            last.texto = last.texto.ptr[0 .. last.texto.len + p.len];
            return;
        }
    }
    try out.append(gpa, .{ .tipo = tipo, .texto = p });
}

/// Quantos caracteres saíram e entraram (o resumo "−3 +5" do "(editado)").
pub fn contagem(ops: []const Op) struct { saiu: usize, entrou: usize } {
    var s: usize = 0;
    var e: usize = 0;
    for (ops) |o| switch (o.tipo) {
        .igual => {},
        .saiu => s += std.unicode.utf8CountCodepoints(o.texto) catch o.texto.len,
        .entrou => e += std.unicode.utf8CountCodepoints(o.texto) catch o.texto.len,
    };
    return .{ .saiu = s, .entrou = e };
}

// --- Testes ---------------------------------------------------------------------------

const tt = std.testing;

/// Junta os trechos de um lado (`igual` mais o tipo pedido).
fn junta(buf: *std.ArrayList(u8), ops: []const Op, lado: Tipo) ![]const u8 {
    buf.clearRetainingCapacity();
    for (ops) |o| if (o.tipo == .igual or o.tipo == lado) try buf.appendSlice(tt.allocator, o.texto);
    return buf.items;
}

/// Confere as duas reconstruções e devolve o resultado em texto: "[=x][-y][+z]".
fn roda(antes: []const u8, depois: []const u8, buf: []u8) ![]const u8 {
    var ops: std.ArrayList(Op) = .empty;
    defer ops.deinit(tt.allocator);
    try diff(tt.allocator, antes, depois, &ops);
    var tmp: std.ArrayList(u8) = .empty;
    defer tmp.deinit(tt.allocator);
    try tt.expectEqualStrings(antes, try junta(&tmp, ops.items, .saiu));
    try tt.expectEqualStrings(depois, try junta(&tmp, ops.items, .entrou));
    // Nunca dois trechos seguidos do mesmo tipo.
    if (ops.items.len > 1) for (ops.items[1..], 0..) |o, i| try tt.expect(o.tipo != ops.items[i].tipo);
    var w = std.Io.Writer.fixed(buf);
    for (ops.items) |o| {
        try w.print("[{c}{s}]", .{ @as(u8, switch (o.tipo) {
            .igual => '=',
            .saiu => '-',
            .entrou => '+',
        }), o.texto });
    }
    return w.buffered();
}

test "diff: igual, vazio e só um lado" {
    var b: [256]u8 = undefined;
    try tt.expectEqualStrings("[=oi tudo bem]", try roda("oi tudo bem", "oi tudo bem", &b));
    try tt.expectEqualStrings("", try roda("", "", &b));
    try tt.expectEqualStrings("[+oi]", try roda("", "oi", &b));
    try tt.expectEqualStrings("[-oi]", try roda("oi", "", &b));
}

test "diff: troca de palavra, no meio, no começo e no fim" {
    var b: [256]u8 = undefined;
    try tt.expectEqualStrings("[=vou na ][-segunda][+terça][= de manhã]", try roda("vou na segunda de manhã", "vou na terça de manhã", &b));
    try tt.expectEqualStrings("[-Oi][+Olá][= pessoal]", try roda("Oi pessoal", "Olá pessoal", &b));
    try tt.expectEqualStrings("[=até ][-amanhã][+logo]", try roda("até amanhã", "até logo", &b));
    // Palavra a mais e a menos.
    try tt.expectEqualStrings("[=o gato ][+preto ][=dorme]", try roda("o gato dorme", "o gato preto dorme", &b));
    try tt.expectEqualStrings("[=o gato ][-preto ][=dorme]", try roda("o gato preto dorme", "o gato dorme", &b));
}

test "diff: pontuação é um pedaço à parte" {
    var b: [256]u8 = undefined;
    try tt.expectEqualStrings("[=olá][+,][= mundo][-.][+!]", try roda("olá mundo.", "olá, mundo!", &b));
    try tt.expectEqualStrings("[=isso ][+não ][=é :)]", try roda("isso é :)", "isso não é :)", &b));
    // A palavra com apóstrofo fica inteira.
    try tt.expectEqualStrings("[-don't][+do][= stop]", try roda("don't stop", "do stop", &b));
}

test "diff: acentos, outros alfabetos, japonês e emoji" {
    var b: [512]u8 = undefined;
    try tt.expectEqualStrings("[-ação][+acao][= rápida]", try roda("ação rápida", "acao rápida", &b));
    try tt.expectEqualStrings("[=привет ][-мир][+друг]", try roda("привет мир", "привет друг", &b));
    // Japonês sem espaços: cada caractere conta.
    try tt.expectEqualStrings("[=日本][-語][+人][=です]", try roda("日本語です", "日本人です", &b));
    // Emoji com tom de pele e com o "zero width joiner" são um pedaço só.
    try tt.expectEqualStrings("[=valeu ][-👍🏽][+👨‍👩‍👧]", try roda("valeu 👍🏽", "valeu 👨‍👩‍👧", &b));
    // Acento combinando fica na letra.
    try tt.expectEqualStrings("[-cafe\xcc\x81][+cha][= quente]", try roda("cafe\xcc\x81 quente", "cha quente", &b));
    // UTF-8 estragado não derruba: cada byte ruim é um pedaço.
    try tt.expectEqualStrings("[=a\xff ][-b][+c]", try roda("a\xff b", "a\xff c", &b));
}

test "diff: quebra de linha e espaços contam" {
    var b: [256]u8 = undefined;
    try tt.expectEqualStrings("[=linha um][-\n][+ ][=dois]", try roda("linha um\ndois", "linha um dois", &b));
    try tt.expectEqualStrings("[=a][-  ][+ ][=b]", try roda("a  b", "a b", &b));
}

test "diff: texto longo com teto: o meio inteiro sai e entra" {
    const gpa = tt.allocator;
    var a: std.ArrayList(u8) = .empty;
    defer a.deinit(gpa);
    var c: std.ArrayList(u8) = .empty;
    defer c.deinit(gpa);
    // Começo e fim iguais, o meio todo diferente e grande demais para a tabela.
    try a.appendSlice(gpa, "INICIO ");
    try c.appendSlice(gpa, "INICIO ");
    for (0..700) |i| {
        try a.print(gpa, "a{d} ", .{i});
        try c.print(gpa, "b{d} ", .{i});
    }
    try a.appendSlice(gpa, "FIM");
    try c.appendSlice(gpa, "FIM");
    var ops: std.ArrayList(Op) = .empty;
    defer ops.deinit(gpa);
    try diff(gpa, a.items, c.items, &ops);
    try tt.expectEqual(@as(usize, 4), ops.items.len);
    try tt.expectEqual(Tipo.igual, ops.items[0].tipo);
    try tt.expectEqualStrings("INICIO ", ops.items[0].texto);
    try tt.expectEqual(Tipo.saiu, ops.items[1].tipo);
    try tt.expect(std.mem.startsWith(u8, ops.items[1].texto, "a0 a1"));
    try tt.expectEqual(Tipo.entrou, ops.items[2].tipo);
    try tt.expectEqual(Tipo.igual, ops.items[3].tipo);
    try tt.expectEqualStrings(" FIM", ops.items[3].texto);
    // Longo mas com uma troca só no meio: a tabela nem é montada (começo e fim iguais).
    var d2: std.ArrayList(u8) = .empty;
    defer d2.deinit(gpa);
    try d2.appendSlice(gpa, a.items);
    const at = std.mem.indexOf(u8, d2.items, "a350").?;
    d2.items[at] = 'z';
    try diff(gpa, a.items, d2.items, &ops);
    const n = contagem(ops.items);
    try tt.expectEqual(@as(usize, 4), n.saiu);
    try tt.expectEqual(@as(usize, 4), n.entrou);
}

test "diff: reconstrói os dois lados em textos variados" {
    var b: [4096]u8 = undefined;
    const casos = [_][2][]const u8{
        .{ "a b c d e f", "a c e g" },
        .{ "the quick brown fox", "the slow brown dog jumps" },
        .{ "**negrito** e `código`", "*itálico* e `código`!" },
        .{ "1, 2, 3", "1 2 3 4" },
        .{ "mesma mesma mesma", "mesma" },
        .{ "x", "y" },
        .{ "  ", "" },
    };
    for (casos) |cs| _ = try roda(cs[0], cs[1], &b);
}
