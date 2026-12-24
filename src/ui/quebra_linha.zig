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

/// A próxima linha com texto de um `código` a partir de `pos`: as quebras puladas antes dela e
/// onde ela fica. null = só sobraram quebras (ou nada).
pub fn linhaDeCodigo(s: []const u8, pos: usize) ?struct { ini: usize, fim: usize, quebras: u8 } {
    var i = pos;
    var quebras: u8 = 0;
    while (i < s.len and (s[i] == '\n' or s[i] == '\r')) : (i += 1) {
        if (s[i] == '\n') quebras +|= 1;
    }
    if (i >= s.len) return null;
    const nl = std.mem.indexOfScalarPos(u8, s, i, '\n') orelse s.len;
    return .{ .ini = i, .fim = if (nl > i and nl < s.len and s[nl - 1] == '\r') nl - 1 else nl, .quebras = quebras };
}

pub fn quebrasEm(s: []const u8) u8 {
    return @intCast(@min(std.mem.count(u8, s, "\n"), 255));
}

test "código com quebras de linha: uma linha por vez, contando as quebras" {
    const t = std.testing;
    const s = "\nDomain: x\n\nStatus: ok\r\nfim\n";
    const a = linhaDeCodigo(s, 0).?;
    try t.expectEqualStrings("Domain: x", s[a.ini..a.fim]);
    try t.expectEqual(@as(u8, 1), a.quebras);
    const b = linhaDeCodigo(s, a.fim).?;
    try t.expectEqualStrings("Status: ok", s[b.ini..b.fim]);
    try t.expectEqual(@as(u8, 2), b.quebras);
    const f = linhaDeCodigo(s, b.fim).?;
    try t.expectEqualStrings("fim", s[f.ini..f.fim]);
    try t.expectEqual(@as(u8, 1), f.quebras);
    try t.expect(linhaDeCodigo(s, f.fim) == null);
    try t.expectEqual(@as(u8, 1), quebrasEm(s[f.fim..]));
    // Sem quebra nenhuma: o trecho inteiro, de uma vez.
    const u = linhaDeCodigo("um dois", 0).?;
    try t.expectEqual(@as(usize, 7), u.fim);
    try t.expect(linhaDeCodigo("um dois", 7) == null);
    try t.expect(linhaDeCodigo("", 0) == null);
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

// --- Texto corrido quebrado por palavra -------------------------------------------------------

/// Uma linha de um texto corrido quebrado por palavra (`porPalavra`): os bytes `de..ate`, e
/// se sobra texto depois dela que não vai aparecer (quem desenha termina com "…").
pub const Linha = struct { de: usize, ate: usize, corta: bool };

/// O texto quebrado por palavra na largura `max_w`, com as quebras dele valendo: cada "\n"
/// começa outra linha (uma linha vazia no meio continua vazia; as do começo e do fim saem).
/// `medir(ctx, trecho)` é a largura de um trecho; `emitir(ctx, linha)` recebe cada uma, de
/// cima para baixo. No máximo `max_linhas`: a última leva o resto do parágrafo dela. Devolve
/// quantas linhas saíram (a altura é isso vezes a altura da linha). Antes, as quebras viravam
/// espaço na conta e continuavam no trecho desenhado: o ImGui pulava a linha no meio do
/// trecho, e as linhas de baixo caíam umas em cima das outras e passavam do fim da caixa.
pub fn porPalavra(s: []const u8, max_w: f32, max_linhas: usize, ctx: anytype, comptime medir: fn (@TypeOf(ctx), []const u8) f32, comptime emitir: fn (@TypeOf(ctx), Linha) void) usize {
    var a: usize = 0;
    var b = s.len;
    while (a < b and std.ascii.isWhitespace(s[a])) a += 1;
    while (b > a and std.ascii.isWhitespace(s[b - 1])) b -= 1;
    if (a == b or max_linhas == 0) return 0;
    const espaco = medir(ctx, " ");
    var n: usize = 0;
    var p = a;
    while (true) {
        const nl = std.mem.indexOfScalarPos(u8, s[0..b], p, '\n') orelse b;
        var pf = nl;
        while (pf > p and (s[pf - 1] == '\r' or branco(s[pf - 1]))) pf -= 1;
        const mais = nl < b;
        var de: ?usize = null;
        var ate: usize = p;
        var cur: f32 = 0;
        var i = p;
        while (i < pf) {
            while (i < pf and branco(s[i])) i += 1;
            if (i >= pf) break;
            const w0 = i;
            while (i < pf and !branco(s[i])) i += 1;
            const ww = medir(ctx, s[w0..i]);
            if (de == null) {
                de = w0;
                ate = i;
                cur = ww;
                continue;
            }
            if (cur + espaco + ww <= max_w) {
                ate = i;
                cur += espaco + ww;
                continue;
            }
            // Não coube. Na última linha permitida, o resto do parágrafo vai nela, cortado.
            if (n + 1 == max_linhas) {
                emitir(ctx, .{ .de = de.?, .ate = pf, .corta = true });
                return n + 1;
            }
            emitir(ctx, .{ .de = de.?, .ate = ate, .corta = false });
            n += 1;
            de = w0;
            ate = i;
            cur = ww;
        }
        // O fim do parágrafo (vazio: uma linha em branco).
        const ini = de orelse p;
        emitir(ctx, .{ .de = ini, .ate = if (de == null) ini else ate, .corta = mais and n + 1 == max_linhas });
        n += 1;
        if (!mais or n == max_linhas) return n;
        p = nl + 1;
    }
}

const PorByte = struct {
    linhas: [16][]const u8 = undefined,
    cortas: [16]bool = undefined,
    n: usize = 0,
    texto: []const u8,

    fn medir(_: *PorByte, s: []const u8) f32 {
        return @floatFromInt(s.len);
    }

    fn emitir(m: *PorByte, l: Linha) void {
        m.linhas[m.n] = m.texto[l.de..l.ate];
        m.cortas[m.n] = l.corta;
        m.n += 1;
    }
};

fn expectLinhas(s: []const u8, max_w: f32, max_linhas: usize, esperado: []const []const u8, ultima_corta: bool) !void {
    var m: PorByte = .{ .texto = s };
    const n = porPalavra(s, max_w, max_linhas, &m, PorByte.medir, PorByte.emitir);
    try std.testing.expectEqual(esperado.len, n);
    try std.testing.expectEqual(n, m.n);
    for (esperado, m.linhas[0..n]) |e, o| try std.testing.expectEqualStrings(e, o);
    for (m.cortas[0..n], 0..) |corta, i| try std.testing.expectEqual(i + 1 == n and ultima_corta, corta);
}

test "texto corrido: cada quebra começa outra linha, e a conta é a das linhas desenhadas" {
    // O texto lido de um pedaço da imagem: linhas curtas que cabiam lado a lado na largura.
    try expectLinhas("CUSTOMIZE\nLOOK\nStartled Angry", 40, 99, &.{ "CUSTOMIZE", "LOOK", "Startled Angry" }, false);
    try expectLinhas("ab\n\ncd", 40, 99, &.{ "ab", "", "cd" }, false);
    try expectLinhas("\n\n  ab \r\ncd\t\n\n", 40, 99, &.{ "ab", "cd" }, false);
    try expectLinhas("aaa bbb ccc", 7, 99, &.{ "aaa bbb", "ccc" }, false);
    try expectLinhas("aaa\tbbb  ccc\ndd", 7, 99, &.{ "aaa\tbbb", "ccc", "dd" }, false);
    // Palavra maior que a largura fica sozinha (quem desenha corta com "…").
    try expectLinhas("a palavragrande b", 5, 99, &.{ "a", "palavragrande", "b" }, false);
    try expectLinhas("", 40, 99, &.{}, false);
    try expectLinhas(" \n ", 40, 99, &.{}, false);
}

test "texto corrido: o teto de linhas corta no lugar certo e avisa que sobrou" {
    // A última linha leva o resto do parágrafo.
    try expectLinhas("aaa bbb ccc ddd", 7, 1, &.{"aaa bbb ccc ddd"}, true);
    try expectLinhas("aaa bbb ccc ddd", 7, 2, &.{ "aaa bbb", "ccc ddd" }, false);
    // Outro parágrafo depois da última linha: corta, mesmo cabendo.
    try expectLinhas("aa\nbb\ncc", 40, 2, &.{ "aa", "bb" }, true);
    try expectLinhas("aa\nbb", 40, 2, &.{ "aa", "bb" }, false);
    try expectLinhas("aa\n\nbb", 40, 2, &.{ "aa", "" }, true);
}
