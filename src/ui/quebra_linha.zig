//! Linha que não cabe na largura (a de um bloco de código, ou uma palavra comprida, um link,
//! um `código` maior que a linha): onde ela quebra na tela. O texto não muda: copiar (o botão
//! do bloco, a seleção) segue os bytes de sempre, sem quebra nenhuma no meio. Só se escolhe
//! onde cada fileira termina e onde a próxima começa, como o Discord faz nos blocos de
//! código: no último espaço ou pontuação que cabe, e no meio da palavra quando não há
//! nenhum. Fica fora do rich.zig (que depende do ImGui) para os testes alcançarem as contas.
const std = @import("std");

/// Uma quebra: a fileira é `s[0..fim]` e a próxima começa em `s[prox..]`. Os espaços entre
/// as duas ficam fora das duas (no navegador eles "penduram" no fim da linha, sem desenho).
pub const Quebra = struct {
    fim: usize,
    prox: usize,
};

fn branco(ch: u8) bool {
    return ch == ' ' or ch == '\t';
}

/// Depois destes dá para quebrar: vírgula, as barras de um endereço, o hífen, o fecha de um
/// parêntese... O abre não (a fileira não acaba num "(" sozinho), nem o ponto e os dois
/// pontos, que ficam no meio da palavra ("exemplo.com", "std::mem", "3.14"), como no navegador.
fn quebraDepois(ch: u8) bool {
    return switch (ch) {
        ',', ';', '/', '\\', '-', ')', ']', '}', '>', '?', '&', '=', '|' => true,
        else => false,
    };
}

/// Tem letra ou número entre o começo da palavra (o último espaço antes) e `p`? Depois de
/// um "./" ou "--" soltos no começo da palavra a fileira não termina.
fn letraAntes(s: []const u8, p: usize) bool {
    var k = p;
    while (k > 0 and !branco(s[k - 1])) {
        k -= 1;
        if (std.ascii.isAlphanumeric(s[k]) or s[k] >= 0x80) return true;
    }
    return false;
}

/// `cabe`: quantos bytes do começo de `s` cabem na largura (numa fronteira de caractere,
/// como o `d.fitBytes` devolve). Quebra no último espaço que cabe, ou depois da última
/// pontuação que cabe (não entre duas: "//", "->", "=>" ficam juntos; nem depois de uma que
/// abre a palavra, como "./"); sem nenhum dos dois, no meio da palavra. Sempre anda pelo
/// menos um caractere.
pub fn onde(s: []const u8, cabe_in: usize) Quebra {
    var cabe = cabe_in;
    if (cabe == 0 and s.len > 0) cabe = @min(std.unicode.utf8ByteSequenceLength(s[0]) catch 1, s.len);
    if (cabe >= s.len) return .{ .fim = s.len, .prox = s.len };
    // Caiu num espaço: a palavra de antes cabe inteira, e a próxima fileira começa depois dos
    // espaços. Só recuo antes (o começo de uma linha de código, mais largo que a coluna):
    // quebra no meio dele.
    if (branco(s[cabe])) {
        var fim = cabe;
        while (fim > 0 and branco(s[fim - 1])) fim -= 1;
        if (fim == 0) return .{ .fim = cabe, .prox = cabe };
        var prox = cabe;
        while (prox < s.len and branco(s[prox])) prox += 1;
        return .{ .fim = fim, .prox = prox };
    }
    // Do que cabe para trás: o último lugar onde dá para quebrar. Aqui `s[p]` nunca é espaço
    // (um espaço em `s[p]` teria parado o laço uma volta antes).
    var p = cabe;
    while (p > 0) : (p -= 1) {
        const antes = s[p - 1];
        if (branco(antes)) {
            var fim = p - 1;
            while (fim > 0 and branco(s[fim - 1])) fim -= 1;
            if (fim > 0) return .{ .fim = fim, .prox = p };
            break;
        }
        if (quebraDepois(antes) and !quebraDepois(s[p]) and letraAntes(s, p - 1)) return .{ .fim = p, .prox = p };
    }
    return .{ .fim = cabe, .prox = cabe };
}

/// Linha do bloco de código: o texto começa depois da margem, do recuo de 4 e da coluna dos
/// números (`gutter`); na fileira de continuação também, alinhado com o texto de cima.
pub fn codigoX(pad: f32, gutter: f32) f32 {
    return pad + 4 + gutter;
}

/// O que sobra para o texto numa linha do bloco de largura `w` (o corte do desenho fica a
/// `pad` da borda direita).
pub fn codigoEspaco(w: f32, pad: f32, gutter: f32) f32 {
    return w - pad - codigoX(pad, gutter);
}

/// Uma fileira na tela: os bytes `de..ate` da linha, e se ela continua a de cima (sem
/// número na coluna).
pub const Fileira = struct { de: usize, ate: usize, continua: bool };

/// As fileiras de uma linha, para quem mede com uma função própria (os testes; o rich.zig faz
/// o mesmo laço com as larguras do ImGui). `cabe(texto)`: quantos bytes do começo cabem.
pub fn Fileiras(comptime Cabe: type) type {
    return struct {
        linha: []const u8,
        cabe: Cabe,
        at: usize = 0,
        primeira: bool = true,

        pub fn next(it: *@This()) ?Fileira {
            if (!it.primeira and it.at >= it.linha.len) return null;
            const resto = it.linha[it.at..];
            const q = onde(resto, it.cabe.f(resto));
            const f: Fileira = .{ .de = it.at, .ate = it.at + q.fim, .continua = !it.primeira };
            it.primeira = false;
            it.at += q.prox;
            return f;
        }
    };
}

/// Para os testes: largura fixa por caractere (como numa fonte monoespaçada).
const Mono = struct {
    n: usize,
    fn f(m: Mono, s: []const u8) usize {
        var i: usize = 0;
        var k: usize = 0;
        while (i < s.len and k < m.n) : (k += 1) i += std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        return @min(i, s.len);
    }
};

fn fileiras(linha: []const u8, n: usize, out: [][]const u8) usize {
    var it: Fileiras(Mono) = .{ .linha = linha, .cabe = .{ .n = n } };
    var k: usize = 0;
    while (it.next()) |f| : (k += 1) out[k] = linha[f.de..f.ate];
    return k;
}

fn expectFileiras(linha: []const u8, n: usize, esperado: []const []const u8) !void {
    var out: [64][]const u8 = undefined;
    const k = fileiras(linha, n, &out);
    try std.testing.expectEqual(esperado.len, k);
    for (esperado, out[0..k]) |e, o| try std.testing.expectEqualStrings(e, o);
}

test "quebra de linha: no último espaço que cabe, sem os espaços nas pontas" {
    try std.testing.expectEqual(Quebra{ .fim = 3, .prox = 4 }, onde("foo bar baz", 6));
    // Cai bem no espaço: a palavra inteira fica, os espaços somem da quebra.
    try std.testing.expectEqual(Quebra{ .fim = 7, .prox = 10 }, onde("foo bar   baz", 8));
    try expectFileiras("    return soma(primeiro, segundo, terceiro);", 20, &.{ "    return", "soma(primeiro,", "segundo, terceiro);" });
    // O que cabe não quebra.
    try std.testing.expectEqual(Quebra{ .fim = 5, .prox = 5 }, onde("curto", 80));
    try expectFileiras("", 10, &.{""});
}

test "quebra de linha: pontuação e endereço, sem separar => nem //" {
    try expectFileiras("https://exemplo.com/um/caminho/bem/comprido", 16, &.{ "https://", "exemplo.com/um/", "caminho/bem/", "comprido" });
    try std.testing.expectEqual(Quebra{ .fim = 3, .prox = 3 }, onde("a->bcdef", 4));
    // Entre o "=" e o ">" não: volta até o espaço.
    try std.testing.expectEqual(Quebra{ .fim = 2, .prox = 3 }, onde("a, b=>c", 5));
    // Um "./" no começo da palavra fica com ela: volta até o espaço.
    try std.testing.expectEqual(Quebra{ .fim = 3, .prox = 4 }, onde("abc ./defgh", 7));
    // Ponto e dois pontos ficam no meio da palavra.
    try std.testing.expectEqual(Quebra{ .fim = 6, .prox = 6 }, onde("std::mem::copy", 6));
    // O abre parêntese não termina fileira.
    try std.testing.expectEqual(Quebra{ .fim = 5, .prox = 5 }, onde("(abcdefgh", 5));
}

test "quebra de linha: sem espaço nem pontuação, no meio da palavra (sem partir caractere)" {
    try expectFileiras("kkkkkkkkkkkk", 5, &.{ "kkkkk", "kkkkk", "kk" });
    try expectFileiras("ççççç", 2, &.{ "çç", "çç", "ç" });
    // Coluna estreitíssima: anda um caractere assim mesmo.
    try std.testing.expectEqual(Quebra{ .fim = 2, .prox = 2 }, onde("ção", 0));
    // O recuo não vira uma fileira só de espaços: a palavra longa quebra no meio, na linha dele.
    try expectFileiras("        tokenmuitocomprido", 12, &.{ "        toke", "nmuitocompri", "do" });
    // Espaço no fim da linha não vira fileira.
    try expectFileiras("abc def    ", 7, &.{"abc def"});
}

test "quebra de linha: continuação alinhada e o texto de sempre para copiar" {
    const linha = "const resposta = try cliente.enviar(.{ .canal = canal, .texto = \"uma linha bem comprida\" });";
    var it: Fileiras(Mono) = .{ .linha = linha, .cabe = .{ .n = 24 } };
    var junto: [256]u8 = undefined;
    var n: usize = 0;
    var prev_ate: usize = 0;
    var k: usize = 0;
    while (it.next()) |f| : (k += 1) {
        try std.testing.expectEqual(k > 0, f.continua);
        try std.testing.expect(f.ate - f.de <= 24);
        // Entre duas fileiras só ficam espaços: nada some do texto.
        for (linha[prev_ate..f.de]) |ch| try std.testing.expect(branco(ch));
        @memcpy(junto[n..][0 .. f.de - prev_ate], linha[prev_ate..f.de]);
        n += f.de - prev_ate;
        @memcpy(junto[n..][0 .. f.ate - f.de], linha[f.de..f.ate]);
        n += f.ate - f.de;
        prev_ate = f.ate;
    }
    try std.testing.expect(k > 3);
    try std.testing.expectEqualStrings(linha, junto[0..n]);
    // A continuação começa no mesmo x do texto de cima (depois da coluna dos números), e o
    // texto que cabe nunca passa do corte do desenho (a `pad` da borda direita).
    const pad: f32 = 5;
    const gutter: f32 = 22;
    try std.testing.expectEqual(@as(f32, 400 - pad), codigoX(pad, gutter) + codigoEspaco(400, pad, gutter));
    try std.testing.expectEqual(@as(f32, 400 - 2 * pad - 4), codigoEspaco(400, pad, 0));
}
