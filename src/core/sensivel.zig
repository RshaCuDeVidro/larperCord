//! Dado sensível no texto que vai ser mandado: cartão, CPF, CNPJ, chave privada e token de
//! serviço. Quem pergunta "enviar mesmo assim?" é ui/caixa_ajudas.zig. Tudo só aqui no
//! computador, e nada do que foi achado vai para registro nenhum. Prefere deixar passar a
//! incomodar: cada tipo tem uma conferência (dígito verificador, prefixo e tamanho), e os ids
//! do Discord (17 a 19 dígitos seguidos) nunca contam como cartão.
const std = @import("std");

pub const Tipo = enum { cartao, cpf, cnpj, chave_privada, token };

pub const Achado = struct { tipo: Tipo, ini: usize, fim: usize };

pub fn achar(s: []const u8) ?Achado {
    if (std.mem.indexOf(u8, s, "PRIVATE KEY-----")) |i| {
        const ini = std.mem.lastIndexOf(u8, s[0..i], "-----BEGIN ") orelse i;
        return .{ .tipo = .chave_privada, .ini = ini, .fim = i + "PRIVATE KEY-----".len };
    }
    if (acharToken(s)) |a| return a;
    return acharNumero(s);
}

fn deToken(ch: u8) bool {
    return std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '-' or ch == '.';
}

/// O começo de cada token conhecido e quantos caracteres vêm depois dele, no mínimo.
const prefixos = [_]struct { p: []const u8, resto: usize }{
    .{ .p = "ghp_", .resto = 36 },     .{ .p = "gho_", .resto = 36 },   .{ .p = "ghs_", .resto = 36 },
    .{ .p = "github_pat_", .resto = 40 }, .{ .p = "glpat-", .resto = 20 }, .{ .p = "sk-", .resto = 32 },
    .{ .p = "sk_live_", .resto = 20 }, .{ .p = "rk_live_", .resto = 20 }, .{ .p = "AKIA", .resto = 16 },
    .{ .p = "ASIA", .resto = 16 },     .{ .p = "AIza", .resto = 35 },   .{ .p = "xoxb-", .resto = 20 },
    .{ .p = "xoxp-", .resto = 20 },    .{ .p = "npm_", .resto = 36 },   .{ .p = "mfa.", .resto = 60 },
};

fn acharToken(s: []const u8) ?Achado {
    var i: usize = 0;
    while (i < s.len) {
        if (!deToken(s[i])) {
            i += 1;
            continue;
        }
        const ini = i;
        while (i < s.len and deToken(s[i])) i += 1;
        const p = std.mem.trimEnd(u8, s[ini..i], ".-");
        // Dentro de um endereço não é token solto (o caminho de um site parece um), a não ser
        // o que vem depois de um "=".
        if (ini > 0 and s[ini - 1] == '/') continue;
        if (ehToken(p)) return .{ .tipo = .token, .ini = ini, .fim = ini + p.len };
    }
    return null;
}

fn ehToken(p: []const u8) bool {
    if (p.len < 20) return false;
    for (prefixos) |x| if (std.mem.startsWith(u8, p, x.p) and p.len >= x.p.len + x.resto and misturado(p[x.p.len..])) return true;
    // Três partes: um token do Discord (id, hora, assinatura) ou um JWT.
    var it = std.mem.splitScalar(u8, p, '.');
    const a = it.next().?;
    const b = it.next() orelse return false;
    const z = it.next() orelse return false;
    if (it.next() != null) return false;
    if (std.mem.startsWith(u8, a, "eyJ") and std.mem.startsWith(u8, b, "eyJ") and z.len >= 20) return true;
    return a.len >= 23 and a.len <= 28 and b.len >= 6 and b.len <= 7 and z.len >= 27 and z.len <= 45 and misturado(a) and misturado(z) and (a[0] == 'M' or a[0] == 'N' or a[0] == 'O');
}

/// Letras e números juntos ("sk-uma-frase-comprida-com-hifens" não é segredo).
fn misturado(p: []const u8) bool {
    var letra = false;
    var numero = false;
    for (p) |ch| {
        if (std.ascii.isAlphabetic(ch)) letra = true;
        if (std.ascii.isDigit(ch)) numero = true;
    }
    return letra and numero;
}

fn acharNumero(s: []const u8) ?Achado {
    var i: usize = 0;
    while (i < s.len) {
        if (!std.ascii.isDigit(s[i])) {
            i += 1;
            continue;
        }
        const ini = i;
        var dig: [20]u8 = undefined;
        var n: usize = 0;
        var seps: usize = 0;
        var fim = i;
        while (i < s.len) : (i += 1) {
            const ch = s[i];
            if (std.ascii.isDigit(ch)) {
                if (n < dig.len) dig[n] = ch - '0';
                n += 1;
                fim = i + 1;
            } else if ((ch == ' ' or ch == '-' or ch == '.' or ch == '/') and i + 1 < s.len and std.ascii.isDigit(s[i + 1])) {
                seps += 1;
            } else break;
        }
        // Colado numa letra ou numa menção, num link ou num caminho: faz parte de outra coisa.
        if (ini > 0 and (std.ascii.isAlphanumeric(s[ini - 1]) or std.mem.indexOfScalar(u8, "/#@&:_=!", s[ini - 1]) != null)) continue;
        if (fim < s.len and (std.ascii.isAlphanumeric(s[fim]) or s[fim] == '_' or s[fim] == '>')) continue;
        if (n > dig.len) continue;
        const t = s[ini..fim];
        const d = dig[0..n];
        if (n == 11 and cpf(d) and (formato(t, "000.000.000-00") or (seps == 0 and falaDe(s, "cpf")))) return .{ .tipo = .cpf, .ini = ini, .fim = fim };
        if (n == 14 and cnpj(d) and formato(t, "00.000.000/0000-00")) return .{ .tipo = .cnpj, .ini = ini, .fim = fim };
        if (cartao(d) and ((seps == 0 and n <= 16) or emGrupos(t))) return .{ .tipo = .cartao, .ini = ini, .fim = fim };
    }
    return null;
}

fn falaDe(s: []const u8, palavra: []const u8) bool {
    return std.ascii.findIgnoreCase(s, palavra) != null;
}

fn formato(t: []const u8, f: []const u8) bool {
    if (t.len != f.len) return false;
    for (t, f) |a, b| if (if (b == '0') !std.ascii.isDigit(a) else a != b) return false;
    return true;
}

/// Como um cartão é escrito: grupos de 4 (ou 4-6-5) com o mesmo espaço ou traço entre eles.
fn emGrupos(t: []const u8) bool {
    const sep: u8 = if (std.mem.indexOfScalar(u8, t, ' ') != null) ' ' else '-';
    var it = std.mem.splitScalar(u8, t, sep);
    var n: usize = 0;
    while (it.next()) |g| : (n += 1) {
        if (g.len < 3 or g.len > 6) return false;
        for (g) |ch| if (!std.ascii.isDigit(ch)) return false;
        if (n == 0 and g.len != 4) return false;
    }
    return n >= 3 and n <= 5;
}

fn cartao(d: []const u8) bool {
    if (d.len < 13 or d.len > 19 or d[0] < 3 or d[0] > 6) return false;
    // Bandeira: 34/37 e 36/38 (15 e 14 dígitos), 4, 51 a 55, 2221… fica de fora, 60 a 65.
    if (d[0] == 3 and d.len > 15) return false;
    if (d[0] == 5 and d.len != 16) return false;
    if (d[0] == 6 and d.len < 16) return false;
    var soma: u32 = 0;
    var iguais = true;
    for (0..d.len) |k| {
        const x: u32 = d[d.len - 1 - k];
        if (x != d[0]) iguais = false;
        soma += if (k % 2 == 0) x else if (x * 2 > 9) x * 2 - 9 else x * 2;
    }
    return soma % 10 == 0 and !iguais;
}

fn digito(d: []const u8, pesos: []const u8) u8 {
    var soma: u32 = 0;
    for (d[0..pesos.len], pesos) |x, p| soma += @as(u32, x) * p;
    const r = soma % 11;
    return if (r < 2) 0 else @intCast(11 - r);
}

fn cpf(d: []const u8) bool {
    if (std.mem.allEqual(u8, d, d[0])) return false;
    return digito(d, &.{ 10, 9, 8, 7, 6, 5, 4, 3, 2 }) == d[9] and digito(d, &.{ 11, 10, 9, 8, 7, 6, 5, 4, 3, 2 }) == d[10];
}

fn cnpj(d: []const u8) bool {
    if (std.mem.allEqual(u8, d, d[0])) return false;
    return digito(d, &.{ 5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2 }) == d[12] and digito(d, &.{ 6, 5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2 }) == d[13];
}

/// O achado para mostrar na pergunta: o começo e o fim, com o meio escondido.
pub fn disfarcar(buf: []u8, t: []const u8) []const u8 {
    if (t.len <= 8) return "••••";
    return std.fmt.bufPrint(buf, "{s}••••{s}", .{ t[0..4], t[t.len - 2 ..] }) catch "••••";
}

const tt = std.testing;

fn quer(s: []const u8, tipo: ?Tipo) !void {
    const a = achar(s);
    if (tipo) |k| {
        try tt.expect(a != null);
        try tt.expectEqual(k, a.?.tipo);
    } else try tt.expect(a == null);
}

test "sensível: cartão, CPF e CNPJ com o dígito conferido" {
    // Números de teste públicos das bandeiras.
    try quer("paga aí 4111 1111 1111 1111 val 10/30", .cartao);
    try quer("4111111111111111", .cartao);
    try quer("5555-5555-5555-4444", .cartao);
    try quer("3782 822463 10005", .cartao);
    try quer("4111 1111 1111 1112", null);
    try quer("529.982.247-25", .cpf);
    try quer("529.982.247-26", null);
    try quer("meu cpf é 52998224725", .cpf);
    try quer("52998224725", null);
    try quer("111.111.111-11", null);
    try quer("11.222.333/0001-81", .cnpj);
    try quer("11.222.333/0001-82", null);
}

test "sensível: ids, telefones, datas e links do Discord passam" {
    try quer("<@123456789012345678> vem cá", null);
    try quer("4111111111111111111", null);
    try quer("https://discord.com/channels/4111111111111111/4111111111111111", null);
    try quer("(11) 98765-4321", null);
    try quer("+55 11 98765-4321", null);
    try quer("24/12/2026 15:30", null);
    try quer("versão 1.2.3.4-5", null);
    try quer("0000 0000 0000 0000", null);
}

test "sensível: tokens e chaves" {
    try quer("-----BEGIN OPENSSH PRIVATE KEY-----\nabc", .chave_privada);
    try quer("-----BEGIN PUBLIC KEY-----\nabc", null);
    // Montados em pedaços: um texto inteiro com cara de token faria o GitHub recusar o commit.
    try quer("usa " ++ "gh" ++ "p_" ++ "a1B2c3D4e5F6" ++ "a1B2c3D4e5F6" ++ "a1B2c3D4e5F6" ++ " aí", .token);
    try quer("AK" ++ "IA" ++ "ABCD1234EFGH5678", .token);
    try quer("M" ++ "Tk4NjIyNDgzNDcxOTI1MjQ4" ++ "." ++ "Cl2FMQ" ++ "." ++ "ZnCjm1XVW7vRze4b7Cq4se7kKWs", .token);
    try quer("sk-uma-frase-bem-comprida-com-hifens-mesmo", null);
    try quer("eu.acho.que nao.tem.nada aqui.de.mais", null);
    try quer("https://site.com/ghp_naoeumtokendeverdade", null);
}

test "sensível: o disfarce não mostra o meio" {
    var b: [64]u8 = undefined;
    try tt.expectEqualStrings("4111••••11", disfarcar(&b, "4111 1111 1111 1111"));
    try tt.expectEqualStrings("••••", disfarcar(&b, "curto"));
}
