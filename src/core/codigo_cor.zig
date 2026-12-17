//! Códigos de cor no texto das mensagens: `#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`, `rgb(…)`,
//! `rgba(…)`, `hsl(…)` e `hsla(…)`. Onde cada um está e que cor ele é, para a amostra que
//! ui/rich.zig desenha antes dele. O core/markdown.zig procura uma vez, quando a mensagem
//! chega, e marca os trechos que têm algum; a interface só olha de novo dentro desses.
//!
//! Para não pintar o que não é cor:
//!   - `#123` e `#2024` (3 ou 4 dígitos, todos números) são número de issue ou ano: com 3 ou
//!     4 dígitos, precisa de uma letra de a a f. Com 6 ou 8, vale mesmo só com números;
//!   - o código não pode estar grudado numa palavra nem num endereço: `a#fff`, `#fffg`,
//!     `#bad-idea`, `x.com/#fff`, `pagina#abc`. CJK não separa palavras com espaço, então
//!     uma letra de lá encostada não conta como palavra (`色は#ff0000です` vale);
//!   - menções de canal (`<#123>`) e links já viraram outros trechos no markdown e nunca
//!     chegam aqui.
//! Nas funções, os números seguem o CSS: `rgb(255, 85, 0)`, `rgb(255 85 0 / 50%)`,
//! `rgba(100%, 50%, 0%, .5)`, `hsl(20deg 100% 50%)`; fora do intervalo não é cor.
const std = @import("std");

pub const Cor = struct {
    r: u8,
    g: u8,
    b: u8,
    a: u8 = 255,

    pub fn eql(x: Cor, y: Cor) bool {
        return x.r == y.r and x.g == y.g and x.b == y.b and x.a == y.a;
    }
};

pub const Achado = struct {
    /// Onde o código começa e quantos bytes ele ocupa.
    at: usize,
    len: usize,
    cor: Cor,
};

/// Um código de cor pode começar neste byte? (O resto da conta só roda nestes.)
pub fn podeComecar(b: u8) bool {
    return b == '#' or (b | 0x20) == 'r' or (b | 0x20) == 'h';
}

/// O próximo código de cor em `s`, a partir de `from` (null: nenhum).
pub fn proximo(s: []const u8, from: usize) ?Achado {
    var i = from;
    while (i < s.len) : (i += 1) {
        if (!podeComecar(s[i])) continue;
        if (em(s, i)) |a| return a;
    }
    return null;
}

/// Pode ter um código de cor (todo código tem `#` ou `(`)? Para não ler de novo o que nem tem.
pub fn talvez(s: []const u8) bool {
    return std.mem.indexOfAny(u8, s, "#(") != null;
}

/// Tem algum código de cor em `s`?
pub fn algum(s: []const u8) bool {
    return proximo(s, 0) != null;
}

/// Um código de cor começando exatamente em `s[i]`, olhando também o que vem antes e depois
/// dele em `s` (as bordas da palavra).
pub fn em(s: []const u8, i: usize) ?Achado {
    if (i >= s.len or !podeComecar(s[i]) or !antesOk(s, i)) return null;
    return if (s[i] == '#') hex(s, i) else funcao(s, i);
}

// --- As bordas -------------------------------------------------------------------------

/// Letra de uma escrita com espaço entre as palavras (latim, grego, cirílico, árabe…): grudada
/// no código, faz dele parte de uma palavra. Pontuação, símbolos, emoji e as escritas CJK
/// (sem espaço entre as palavras) não.
fn letra(cp: u21) bool {
    if (cp < 0x80) return std.ascii.isAlphanumeric(@intCast(cp));
    if (cp == 0xD7 or cp == 0xF7) return false; // × e ÷
    return cp >= 0xC0 and cp <= 0x1FFF;
}

/// O caractere que começa em `s[k]` é uma letra (ou um número) de palavra?
fn letraEm(s: []const u8, k: usize) bool {
    if (k >= s.len) return false;
    const b = s[k];
    if (b < 0x80) return std.ascii.isAlphanumeric(b);
    const n = std.unicode.utf8ByteSequenceLength(b) catch return true;
    if (k + n > s.len) return true;
    const cp = std.unicode.utf8Decode(s[k .. k + n]) catch return true;
    return letra(cp);
}

/// O caractere que termina logo antes de `s[k]` é uma letra de palavra?
fn letraAntes(s: []const u8, k: usize) bool {
    if (k == 0) return false;
    var j = k - 1;
    // Volta até o começo do caractere (no máximo 3 bytes de continuação).
    var back: usize = 0;
    while (j > 0 and back < 3 and s[j] & 0xC0 == 0x80) : (back += 1) j -= 1;
    return letraEm(s, j);
}

/// Pontuação que liga pedaços de uma palavra ou de um endereço (`#bad-idea`, `x.com/#fff`,
/// `#fff_x`): conta como palavra se do outro lado dela tem uma letra.
fn liga(b: u8) bool {
    return switch (b) {
        '-', '.', '_', '/', '@', '+' => true,
        else => false,
    };
}

fn antesOk(s: []const u8, i: usize) bool {
    if (i == 0) return true;
    const p = s[i - 1];
    if (p >= 0x80) return !letraAntes(s, i);
    if (std.ascii.isAlphanumeric(p)) return false;
    return switch (p) {
        // `&#123;`, `##fff`, `%#`, `$#`, `\#`.
        '#', '&', '%', '$', '\\' => false,
        else => if (liga(p)) !letraAntes(s, i - 1) else true,
    };
}

fn depoisOk(s: []const u8, k: usize) bool {
    if (k >= s.len) return true;
    const b = s[k];
    if (b >= 0x80) return !letraEm(s, k);
    if (std.ascii.isAlphanumeric(b)) return false;
    return switch (b) {
        '#', '&', '%', '$' => false,
        // `#fff.` no fim da frase vale; `#fff.com` não.
        else => if (liga(b) or b == ':') !letraEm(s, k + 1) else true,
    };
}

// --- #rrggbb ---------------------------------------------------------------------------

fn hexDigit(b: u8) u8 {
    return std.fmt.charToDigit(b, 16) catch 0;
}

fn hex(s: []const u8, i: usize) ?Achado {
    var k = i + 1;
    while (k < s.len and k - i - 1 < 9 and std.ascii.isHex(s[k])) k += 1;
    const d = s[i + 1 .. k];
    switch (d.len) {
        3, 4, 6, 8 => {},
        else => return null,
    }
    // Curto e só de números: issue ou ano, não cor.
    if (d.len <= 4) {
        for (d) |b| {
            if (std.ascii.isAlphabetic(b)) break;
        } else return null;
    }
    if (!depoisOk(s, k)) return null;
    var cor: Cor = undefined;
    if (d.len <= 4) {
        cor = .{ .r = hexDigit(d[0]) * 17, .g = hexDigit(d[1]) * 17, .b = hexDigit(d[2]) * 17 };
        if (d.len == 4) cor.a = hexDigit(d[3]) * 17;
    } else {
        cor = .{ .r = hexDigit(d[0]) * 16 + hexDigit(d[1]), .g = hexDigit(d[2]) * 16 + hexDigit(d[3]), .b = hexDigit(d[4]) * 16 + hexDigit(d[5]) };
        if (d.len == 8) cor.a = hexDigit(d[6]) * 16 + hexDigit(d[7]);
    }
    return .{ .at = i, .len = k - i, .cor = cor };
}

// --- rgb() e hsl() ---------------------------------------------------------------------

const Unidade = enum { nenhuma, pct, deg };
const Num = struct { v: f32, u: Unidade };

/// O mais comprido que uma função de cor escrita à mão costuma ter
/// (`rgba(100.0%, 100.0%, 100.0%, 0.555)` tem 36).
const max_funcao = 64;

fn funcao(s: []const u8, i: usize) ?Achado {
    const rest = s[i..@min(s.len, i + max_funcao)];
    const Tipo = enum { rgb, hsl };
    var tipo: Tipo = undefined;
    var nome: usize = 0;
    for ([_]struct { n: []const u8, t: Tipo }{ .{ .n = "rgba(", .t = .rgb }, .{ .n = "rgb(", .t = .rgb }, .{ .n = "hsla(", .t = .hsl }, .{ .n = "hsl(", .t = .hsl } }) |f| {
        if (rest.len >= f.n.len and std.ascii.eqlIgnoreCase(rest[0..f.n.len], f.n)) {
            tipo = f.t;
            nome = f.n.len;
            break;
        }
    } else return null;
    const close = std.mem.indexOfScalarPos(u8, rest, nome, ')') orelse return null;
    const dentro = rest[nome..close];
    if (std.mem.indexOfScalar(u8, dentro, '\n') != null) return null;
    var nums: [4]Num = undefined;
    const lidos = lerNumeros(dentro, &nums) orelse return null;
    if (!depoisOk(s, i + close + 1)) return null;
    const cor = switch (tipo) {
        .rgb => rgbDe(nums[0..lidos]),
        .hsl => hslDe(nums[0..lidos]),
    } orelse return null;
    return .{ .at = i, .len = close + 1, .cor = cor };
}

/// Os 3 ou 4 números de dentro dos parênteses: todos separados por vírgula
/// (`255, 85, 0, 0.5`) ou por espaço, com a transparência depois de uma barra
/// (`255 85 0 / 50%`). Outra mistura não é cor.
fn lerNumeros(t: []const u8, out: *[4]Num) ?usize {
    var n: usize = 0;
    var virgulas: usize = 0;
    var barra = false;
    var k: usize = 0;
    while (true) {
        const antes = k;
        while (k < t.len and t[k] == ' ') k += 1;
        if (k >= t.len) break;
        if (n > 0) {
            if (t[k] == ',') {
                virgulas += 1;
                k += 1;
            } else if (t[k] == '/') {
                if (barra or n != 3) return null;
                barra = true;
                k += 1;
            } else if (k == antes) return null; // números grudados ("255-85")
            while (k < t.len and t[k] == ' ') k += 1;
        }
        if (n == 4) return null;
        out[n] = lerNumero(t, &k) orelse return null;
        n += 1;
    }
    if (n < 3) return null;
    if (virgulas > 0) {
        if (barra or virgulas != n - 1) return null;
    } else if (n == 4 and !barra) return null;
    return n;
}

/// Um número com sinal e parte decimal opcionais e a unidade (`%` ou `deg`).
fn lerNumero(t: []const u8, k: *usize) ?Num {
    const start = k.*;
    var j = start;
    if (j < t.len and (t[j] == '-' or t[j] == '+')) j += 1;
    var digitos: usize = 0;
    while (j < t.len and std.ascii.isDigit(t[j])) : (j += 1) digitos += 1;
    if (j < t.len and t[j] == '.') {
        j += 1;
        while (j < t.len and std.ascii.isDigit(t[j])) : (j += 1) digitos += 1;
    }
    if (digitos == 0 or j - start > 12) return null;
    const v = std.fmt.parseFloat(f32, t[start..j]) catch return null;
    var u: Unidade = .nenhuma;
    if (j < t.len and t[j] == '%') {
        u = .pct;
        j += 1;
    } else if (j + 3 <= t.len and std.ascii.eqlIgnoreCase(t[j .. j + 3], "deg")) {
        u = .deg;
        j += 3;
    }
    k.* = j;
    return .{ .v = v, .u = u };
}

fn byte(v: f32) u8 {
    return @intFromFloat(@round(std.math.clamp(v, 0, 255)));
}

/// A transparência: de 0 a 1, ou de 0% a 100%.
fn alfa(n: Num) ?u8 {
    return switch (n.u) {
        .nenhuma => if (n.v >= 0 and n.v <= 1) byte(n.v * 255) else null,
        .pct => if (n.v >= 0 and n.v <= 100) byte(n.v * 2.55) else null,
        .deg => null,
    };
}

fn rgbDe(nums: []const Num) ?Cor {
    var c: [3]u8 = undefined;
    for (nums[0..3], &c) |n, *o| o.* = switch (n.u) {
        .nenhuma => if (n.v >= 0 and n.v <= 255) byte(n.v) else return null,
        .pct => if (n.v >= 0 and n.v <= 100) byte(n.v * 2.55) else return null,
        .deg => return null,
    };
    const a: u8 = if (nums.len == 4) (alfa(nums[3]) orelse return null) else 255;
    return .{ .r = c[0], .g = c[1], .b = c[2], .a = a };
}

fn hslDe(nums: []const Num) ?Cor {
    if (nums[0].u == .pct) return null;
    for (nums[1..3]) |n| if (n.u == .deg or n.v < 0 or n.v > 100) return null;
    const h = @mod(nums[0].v, 360) / 360;
    const sat = nums[1].v / 100;
    const lum = nums[2].v / 100;
    const q = if (lum < 0.5) lum * (1 + sat) else lum + sat - lum * sat;
    const p = 2 * lum - q;
    const a: u8 = if (nums.len == 4) (alfa(nums[3]) orelse return null) else 255;
    return .{
        .r = byte(canal(p, q, h + 1.0 / 3.0) * 255),
        .g = byte(canal(p, q, h) * 255),
        .b = byte(canal(p, q, h - 1.0 / 3.0) * 255),
        .a = a,
    };
}

fn canal(p: f32, q: f32, t_in: f32) f32 {
    var t = t_in;
    if (t < 0) t += 1;
    if (t > 1) t -= 1;
    if (t < 1.0 / 6.0) return p + (q - p) * 6 * t;
    if (t < 0.5) return q;
    if (t < 2.0 / 3.0) return p + (q - p) * (2.0 / 3.0 - t) * 6;
    return p;
}

// --- O que a dica mostra ----------------------------------------------------------------

/// "#ff5500 · rgb(255, 85, 0)", ou com a transparência: "#ff550080 · rgba(255, 85, 0, 0.5)".
pub fn descricao(buf: []u8, c: Cor) []const u8 {
    if (c.a == 255) return std.fmt.bufPrint(buf, "#{x:0>2}{x:0>2}{x:0>2} · rgb({d}, {d}, {d})", .{ c.r, c.g, c.b, c.r, c.g, c.b }) catch "";
    var ab: [8]u8 = undefined;
    return std.fmt.bufPrint(buf, "#{x:0>2}{x:0>2}{x:0>2}{x:0>2} · rgba({d}, {d}, {d}, {s})", .{ c.r, c.g, c.b, c.a, c.r, c.g, c.b, alfaTexto(&ab, c.a) }) catch "";
}

/// A transparência com até duas casas, sem zeros sobrando: 0.5, 0.25, 1, 0.
fn alfaTexto(buf: []u8, a: u8) []const u8 {
    const t = std.fmt.bufPrint(buf, "{d:.2}", .{@as(f32, @floatFromInt(a)) / 255}) catch return "?";
    var e = t.len;
    while (e > 0 and t[e - 1] == '0') e -= 1;
    if (e > 0 and t[e - 1] == '.') e -= 1;
    return t[0..e];
}

// --- Testes ------------------------------------------------------------------------------

const tt = std.testing;

fn cor1(s: []const u8) ?Cor {
    const a = proximo(s, 0) orelse return null;
    return a.cor;
}

fn achado(s: []const u8) ?[]const u8 {
    const a = proximo(s, 0) orelse return null;
    return s[a.at .. a.at + a.len];
}

test "codigo_cor: hex de 3, 4, 6 e 8 dígitos" {
    try tt.expect(cor1("#ff5500").?.eql(.{ .r = 255, .g = 85, .b = 0 }));
    try tt.expect(cor1("#FF5500").?.eql(.{ .r = 255, .g = 85, .b = 0 }));
    try tt.expect(cor1("#f50").?.eql(.{ .r = 255, .g = 85, .b = 0 }));
    try tt.expect(cor1("#f508").?.eql(.{ .r = 255, .g = 85, .b = 0, .a = 0x88 }));
    try tt.expect(cor1("#ff550080").?.eql(.{ .r = 255, .g = 85, .b = 0, .a = 128 }));
    // 6 e 8 dígitos valem mesmo só com números.
    try tt.expect(cor1("#123456").?.eql(.{ .r = 0x12, .g = 0x34, .b = 0x56 }));
    try tt.expect(cor1("#00000000").?.eql(.{ .r = 0, .g = 0, .b = 0, .a = 0 }));
    // Com 3 ou 4, uma letra basta.
    try tt.expectEqualStrings("#1a2", achado("cor #1a2 aqui").?);
    try tt.expectEqualStrings("#fff", achado("o fundo é #fff.").?);
}

test "codigo_cor: no meio do texto, da formatação e de outras escritas" {
    try tt.expectEqualStrings("#fff", achado("(#fff)").?);
    try tt.expectEqualStrings("#fff", achado("cor: #fff, borda #000000").?);
    try tt.expectEqualStrings("#fff", achado("color:#fff;").?);
    try tt.expectEqualStrings("#fff", achado("bg=#fff").?);
    try tt.expectEqualStrings("#abc", achado("**#abc**").?);
    try tt.expectEqualStrings("#abc", achado("__#abc__").?);
    try tt.expectEqualStrings("#abc", achado("||#abc||").?);
    try tt.expectEqualStrings("#abc", achado("\"#abc\"").?);
    try tt.expectEqualStrings("#ff0000", achado("色は#ff0000です").?);
    try tt.expectEqualStrings("#ff0000", achado("«#ff0000»").?);
    // Duas na mesma linha: a segunda vem depois da primeira.
    const s = "#fff e #000000";
    const a = proximo(s, 0).?;
    const b = proximo(s, a.at + a.len).?;
    try tt.expectEqualStrings("#000000", s[b.at .. b.at + b.len]);
    try tt.expect(proximo(s, b.at + b.len) == null);
}

test "codigo_cor: issue, ano, palavra, endereço e canal não são cor" {
    // 3 ou 4 dígitos só de números.
    try tt.expect(cor1("veja a #123") == null);
    try tt.expect(cor1("em #2024") == null);
    try tt.expect(cor1("#999") == null);
    // Tamanhos que não existem.
    try tt.expect(cor1("#12345") == null);
    try tt.expect(cor1("#abcde") == null);
    try tt.expect(cor1("#1234567") == null);
    try tt.expect(cor1("#123456789") == null);
    // Grudado numa palavra.
    try tt.expect(cor1("a#fff") == null);
    try tt.expect(cor1("#fffg") == null);
    try tt.expect(cor1("#fff_x") == null);
    try tt.expect(cor1("café#fff") == null);
    try tt.expect(cor1("#facebook") == null);
    try tt.expect(cor1("#deadline") == null);
    // Palavra de canal ou hashtag.
    try tt.expect(cor1("#general") == null);
    try tt.expect(cor1("#bad-ideas") == null);
    try tt.expect(cor1("#add-on") == null);
    // Endereço com #fragmento.
    try tt.expect(cor1("example.com/page#abc") == null);
    try tt.expect(cor1("example.com/#fff") == null);
    try tt.expect(cor1("docs.rs/foo#fade") == null);
    try tt.expect(cor1("#fff.com") == null);
    try tt.expect(cor1("&#123;") == null);
    try tt.expect(cor1("##fff") == null);
    try tt.expect(cor1("#fff#000") == null);
}

test "codigo_cor: rgb e rgba, com vírgula, espaço, barra e porcentagem" {
    try tt.expect(cor1("rgb(255, 85, 0)").?.eql(.{ .r = 255, .g = 85, .b = 0 }));
    try tt.expect(cor1("rgb(255,85,0)").?.eql(.{ .r = 255, .g = 85, .b = 0 }));
    try tt.expect(cor1("RGB(255, 85, 0)").?.eql(.{ .r = 255, .g = 85, .b = 0 }));
    try tt.expect(cor1("rgb(255 85 0)").?.eql(.{ .r = 255, .g = 85, .b = 0 }));
    try tt.expect(cor1("rgba(255, 85, 0, 0.5)").?.eql(.{ .r = 255, .g = 85, .b = 0, .a = 128 }));
    try tt.expect(cor1("rgba(255, 85, 0, .25)").?.eql(.{ .r = 255, .g = 85, .b = 0, .a = 64 }));
    try tt.expect(cor1("rgb(255 85 0 / 50%)").?.eql(.{ .r = 255, .g = 85, .b = 0, .a = 128 }));
    try tt.expect(cor1("rgb(100%, 50%, 0%)").?.eql(.{ .r = 255, .g = 128, .b = 0 }));
    // rgba com 3 e rgb com 4 (o CSS de hoje aceita os dois).
    try tt.expect(cor1("rgba(1, 2, 3)").?.eql(.{ .r = 1, .g = 2, .b = 3 }));
    try tt.expect(cor1("rgb(1, 2, 3, 1)").?.eql(.{ .r = 1, .g = 2, .b = 3 }));
    // O código inteiro, até o parêntese.
    try tt.expectEqualStrings("rgb(255, 85, 0)", achado("cor rgb(255, 85, 0); borda").?);
    try tt.expectEqualStrings("rgba(0 0 0 / 0.5)", achado("(rgba(0 0 0 / 0.5))").?);
}

test "codigo_cor: rgb que não é cor" {
    try tt.expect(cor1("rgb(256, 0, 0)") == null);
    try tt.expect(cor1("rgb(-1, 0, 0)") == null);
    try tt.expect(cor1("rgb(101%, 0%, 0%)") == null);
    try tt.expect(cor1("rgb(1, 2)") == null);
    try tt.expect(cor1("rgb(1, 2, 3, 4, 5)") == null);
    try tt.expect(cor1("rgb(1, 2, 3, 2)") == null);
    try tt.expect(cor1("rgb(1 2 3 4)") == null);
    try tt.expect(cor1("rgb(1, 2 3)") == null);
    try tt.expect(cor1("rgb(1, 2, 3 / 1)") == null);
    try tt.expect(cor1("rgb(a, b, c)") == null);
    try tt.expect(cor1("rgb(1,2,3") == null);
    try tt.expect(cor1("rgb (1, 2, 3)") == null);
    try tt.expect(cor1("rgb(1,\n2, 3)") == null);
    try tt.expect(cor1("argb(1, 2, 3)") == null);
    try tt.expect(cor1("rgb(1, 2, 3)x") == null);
    try tt.expect(cor1("rgb(10deg, 2, 3)") == null);
}

test "codigo_cor: hsl e hsla" {
    try tt.expect(cor1("hsl(0, 100%, 50%)").?.eql(.{ .r = 255, .g = 0, .b = 0 }));
    try tt.expect(cor1("hsl(120, 100%, 50%)").?.eql(.{ .r = 0, .g = 255, .b = 0 }));
    try tt.expect(cor1("hsl(240deg 100% 50%)").?.eql(.{ .r = 0, .g = 0, .b = 255 }));
    try tt.expect(cor1("hsl(20, 100%, 50%)").?.eql(.{ .r = 255, .g = 85, .b = 0 }));
    try tt.expect(cor1("hsl(0, 0%, 100%)").?.eql(.{ .r = 255, .g = 255, .b = 255 }));
    try tt.expect(cor1("hsl(-120, 100%, 50%)").?.eql(.{ .r = 0, .g = 0, .b = 255 }));
    try tt.expect(cor1("hsla(0, 100%, 50%, 0.5)").?.eql(.{ .r = 255, .g = 0, .b = 0, .a = 128 }));
    try tt.expect(cor1("hsl(0 100% 50% / 25%)").?.eql(.{ .r = 255, .g = 0, .b = 0, .a = 64 }));
    try tt.expect(cor1("hsl(0%, 100%, 50%)") == null);
    try tt.expect(cor1("hsl(0, 101%, 50%)") == null);
    try tt.expect(cor1("hsl(0, 100%)") == null);
}

test "codigo_cor: a dica com hex e rgb" {
    var b: [64]u8 = undefined;
    try tt.expectEqualStrings("#ff5500 · rgb(255, 85, 0)", descricao(&b, .{ .r = 255, .g = 85, .b = 0 }));
    try tt.expectEqualStrings("#ff550080 · rgba(255, 85, 0, 0.5)", descricao(&b, .{ .r = 255, .g = 85, .b = 0, .a = 128 }));
    try tt.expectEqualStrings("#00000000 · rgba(0, 0, 0, 0)", descricao(&b, .{ .r = 0, .g = 0, .b = 0, .a = 0 }));
    try tt.expectEqualStrings("#0a0b0c40 · rgba(10, 11, 12, 0.25)", descricao(&b, .{ .r = 10, .g = 11, .b = 12, .a = 64 }));
}
