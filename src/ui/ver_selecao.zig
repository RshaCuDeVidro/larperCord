//! O que está escolhido com o mouse num arquivo aberto (ui/ver_arquivo.zig): só as contas, sem
//! desenho. Um lugar é a linha (ou o bloco do Markdown; 0 na página do PDF) e o byte nela; na
//! planilha, a linha e a coluna.
const std = @import("std");

pub const Pos = struct {
    i: u32 = 0,
    o: u32 = 0,

    fn antes(a: Pos, b: Pos) bool {
        return a.i < b.i or (a.i == b.i and a.o < b.o);
    }
};

pub const Selecao = struct {
    /// Onde começou e onde o mouse está (pode ser antes).
    a: Pos = .{},
    b: Pos = .{},
    arrasta: bool = false,
    /// Planilha: `a` e `b` são dois cantos de um quadro (uma célula só também vale).
    celulas: bool = false,
    /// Começou nos números: linhas inteiras a partir desta.
    ancora: ?u32 = null,

    pub fn tem(s: *const Selecao) bool {
        return s.celulas or !std.meta.eql(s.a, s.b);
    }

    pub fn ordem(s: *const Selecao) [2]Pos {
        return if (s.b.antes(s.a)) .{ s.b, s.a } else .{ s.a, s.b };
    }

    /// A parte escolhida da linha `i`, que tem `len` bytes.
    pub fn trecho(s: *const Selecao, i: u32, len: usize) [2]usize {
        const o = s.ordem();
        if (i < o[0].i or i > o[1].i) return .{ 0, 0 };
        const de = if (i == o[0].i) @min(o[0].o, len) else 0;
        const ate = if (i == o[1].i) @min(o[1].o, len) else len;
        return .{ de, @max(de, ate) };
    }

    /// A quebra depois da linha `i` está escolhida.
    pub fn passa(s: *const Selecao, i: u32) bool {
        const o = s.ordem();
        return i >= o[0].i and i < o[1].i;
    }

    /// Um clique: marca o começo; o segundo escolhe a palavra, e o terceiro, a linha. Com
    /// Shift, estica a que já existe.
    pub fn clique(s: *Selecao, p: Pos, texto: []const u8, vezes: u32, shift: bool, codigo: bool) void {
        if (vezes <= 1) {
            if (!shift) s.* = .{ .a = p };
            s.b = p;
            s.arrasta = true;
            return;
        }
        const r = if (vezes == 2) palavra(texto, p.o, codigo) else linha(texto, p.o);
        s.* = .{ .a = .{ .i = p.i, .o = r[0] }, .b = .{ .i = p.i, .o = r[1] } };
    }

    /// As linhas inteiras de `n` até `m`, em qualquer ordem.
    pub fn linhasDe(s: *Selecao, n: u32, m: u32, linhas: []const []const u8) void {
        const fim = @max(n, m);
        s.a = .{ .i = @min(n, m) };
        s.b = if (fim + 1 < linhas.len) .{ .i = fim + 1 } else .{ .i = fim, .o = @intCast(linhas[fim].len) };
    }

    pub fn quadro(s: *const Selecao) struct { l0: u32, l1: u32, c0: u32, c1: u32 } {
        return .{ .l0 = @min(s.a.i, s.b.i), .l1 = @max(s.a.i, s.b.i), .c0 = @min(s.a.o, s.b.o), .c1 = @max(s.a.o, s.b.o) };
    }

    pub fn temCelula(s: *const Selecao, l: usize, k: usize) bool {
        if (!s.celulas) return false;
        const q = s.quadro();
        return l >= q.l0 and l <= q.l1 and k >= q.c0 and k <= q.c1;
    }
};

const Classe = enum { espaco, letra, outro };

fn classe(ch: u8, codigo: bool) Classe {
    if (ch == ' ' or ch == '\t' or ch == '\n' or ch == '\r') return .espaco;
    if (!codigo or ch >= 0x80 or ch == '_' or std.ascii.isAlphanumeric(ch)) return .letra;
    return .outro;
}

/// A palavra em volta de `em`. No texto comum vai até os espaços (um link inteiro); em código,
/// é o nome da variável.
fn palavra(s: []const u8, em: u32, codigo: bool) [2]u32 {
    if (s.len == 0) return .{ 0, 0 };
    var a: usize = @min(em, s.len);
    // No fim da palavra, é a que acabou.
    const k = if (a == s.len or (a > 0 and classe(s[a], codigo) == .espaco and classe(s[a - 1], codigo) != .espaco)) classe(s[a - 1], codigo) else classe(s[a], codigo);
    var b = a;
    while (a > 0 and classe(s[a - 1], codigo) == k and s[a - 1] != '\n') a -= 1;
    while (b < s.len and classe(s[b], codigo) == k and s[b] != '\n') b += 1;
    return .{ @intCast(a), @intCast(b) };
}

fn linha(s: []const u8, em: u32) [2]u32 {
    const p = @min(em, s.len);
    const a = if (std.mem.lastIndexOfScalar(u8, s[0..p], '\n')) |x| x + 1 else 0;
    return .{ @intCast(a), @intCast(std.mem.indexOfScalarPos(u8, s, p, '\n') orelse s.len) };
}

const tst = std.testing;

test "ver: escolher de trás para a frente e por várias linhas" {
    var s: Selecao = .{};
    try tst.expect(!s.tem());
    s.clique(.{ .i = 3, .o = 4 }, "abcdefgh", 1, false, false);
    try tst.expect(!s.tem() and s.arrasta);
    s.b = .{ .i = 1, .o = 2 };
    try tst.expectEqual([2]usize{ 2, 9 }, s.trecho(1, 9));
    try tst.expectEqual([2]usize{ 0, 5 }, s.trecho(2, 5));
    try tst.expectEqual([2]usize{ 0, 4 }, s.trecho(3, 8));
    try tst.expectEqual([2]usize{ 0, 0 }, s.trecho(4, 8));
    try tst.expect(s.passa(1) and s.passa(2) and !s.passa(3) and !s.passa(0));
    // A linha encolheu (outro arquivo): nada passa do fim.
    try tst.expectEqual([2]usize{ 1, 1 }, s.trecho(1, 1));
}

test "ver: palavra, linha e linhas inteiras" {
    try tst.expectEqual([2]u32{ 4, 14 }, palavra("com ação_x()", 6, false));
    const cod = "a.nome_x(1)";
    for ([_]u32{ 2, 5 }) |p| try tst.expectEqual([2]u32{ 2, 8 }, palavra(cod, p, true));
    try tst.expectEqual([2]u32{ 0, cod.len }, palavra(cod, 5, false));
    try tst.expectEqual([2]u32{ 0, 0 }, palavra("", 0, true));
    try tst.expectEqual([2]u32{ 3, 5 }, linha("ab\ncd\nef", 4));
    try tst.expectEqual([2]u32{ 6, 8 }, linha("ab\ncd\nef", 99));
    var s: Selecao = .{};
    const ls = [_][]const u8{ "um", "dois", "tres" };
    s.linhasDe(1, 0, &ls);
    try tst.expectEqual(Pos{ .i = 2 }, s.b);
    s.linhasDe(1, 2, &ls);
    try tst.expectEqual(Pos{ .i = 2, .o = 4 }, s.b);
}

test "ver: quadro de células" {
    var s: Selecao = .{ .celulas = true, .a = .{ .i = 2, .o = 3 }, .b = .{ .i = 1, .o = 1 } };
    try tst.expect(s.tem() and s.temCelula(1, 2) and s.temCelula(2, 3) and !s.temCelula(0, 2) and !s.temCelula(1, 4));
    s.b = s.a;
    try tst.expect(s.tem());
}
