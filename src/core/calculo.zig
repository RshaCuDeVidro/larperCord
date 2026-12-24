//! A conta escrita na caixa de mensagem: "=350*12" e Tab vira 4200 (ui/caixa_ajudas.zig).
//! Só aritmética: + - * / ^, parênteses, porcentagem ("200+10%" é 220, "15% de 300" é 45),
//! raiz()/sqrt() e pi. O texto é de quem digita, mas nada aqui confia nele: a profundidade
//! tem limite, e conta sem sentido (divisão por zero, sobra de texto) não dá resultado.
const std = @import("std");

/// A conta no fim de `antes` (o texto até o cursor): do "=" em diante. O "=" abre a linha ou
/// vem depois de um espaço, e tem de haver uma operação ("=5" e "a=b" não são contas).
pub fn noFim(antes: []const u8) ?[]const u8 {
    const linha = antes[(if (std.mem.lastIndexOfScalar(u8, antes, '\n')) |n| n + 1 else 0)..];
    if (linha.len > 200) return null;
    const eq = std.mem.lastIndexOfScalar(u8, linha, '=') orelse return null;
    if (eq > 0 and linha[eq - 1] != ' ' and linha[eq - 1] != '\t') return null;
    const e = linha[eq + 1 ..];
    var digito = false;
    var opera = false;
    for (e, 0..) |ch, i| {
        if (std.ascii.isDigit(ch)) digito = true;
        if (std.mem.indexOfScalar(u8, "+*/^%(", ch) != null or ch >= 0x80 or ch == 'x') opera = true;
        if (ch == '-' and i > 0) opera = true;
    }
    return if (digito and opera) linha[eq..] else null;
}

const Erro = error{Conta};

const P = struct {
    s: []const u8,
    i: usize = 0,
    /// A vírgula é a casa decimal (português) ou o separador de milhar (inglês).
    pt: bool,
    nivel: u8 = 0,

    fn pula(p: *P) void {
        while (p.i < p.s.len and p.s[p.i] == ' ') p.i += 1;
    }

    fn come(p: *P, t: []const u8) bool {
        p.pula();
        if (!std.ascii.startsWithIgnoreCase(p.s[p.i..], t)) return false;
        p.i += t.len;
        return true;
    }

    fn soma(p: *P) Erro!f64 {
        p.nivel += 1;
        defer p.nivel -= 1;
        if (p.nivel > 32) return error.Conta;
        var v = (try p.produto()).v;
        while (true) {
            const mais = p.come("+");
            if (!mais and !p.come("-") and !p.come("−")) return v;
            const t = try p.produto();
            // "200 + 10%": dez por cento dos 200, como numa calculadora.
            const x = if (t.pct) v * t.v else t.v;
            v = if (mais) v + x else v - x;
        }
    }

    const Termo = struct { v: f64, pct: bool = false };

    fn produto(p: *P) Erro!Termo {
        var a = try p.sinal();
        while (true) {
            if (p.come("de ") or p.come("of ") or p.come("*") or p.come("×") or p.come("x")) {
                a = .{ .v = a.v * (try p.sinal()).v };
            } else if (p.come("/") or p.come("÷")) {
                const b = (try p.sinal()).v;
                if (b == 0) return error.Conta;
                a = .{ .v = a.v / b };
            } else return a;
        }
    }

    fn sinal(p: *P) Erro!Termo {
        p.nivel += 1;
        defer p.nivel -= 1;
        if (p.nivel > 32) return error.Conta;
        if (p.come("-") or p.come("−")) {
            const t = try p.sinal();
            return .{ .v = -t.v, .pct = t.pct };
        }
        if (p.come("+")) return p.sinal();
        const base = try p.atomo();
        if (p.come("^")) return .{ .v = std.math.pow(f64, base, (try p.sinal()).v) };
        if (p.come("%")) return .{ .v = base / 100, .pct = true };
        return .{ .v = base };
    }

    fn atomo(p: *P) Erro!f64 {
        const raiz = p.come("raiz") or p.come("sqrt") or p.come("√");
        if (p.come("(")) {
            const v = try p.soma();
            if (!p.come(")")) return error.Conta;
            if (raiz and v < 0) return error.Conta;
            return if (raiz) @sqrt(v) else v;
        }
        if (raiz) return error.Conta;
        if (p.come("pi")) return std.math.pi;
        return p.numero();
    }

    fn numero(p: *P) Erro!f64 {
        p.pula();
        const ini = p.i;
        while (p.i < p.s.len and (std.ascii.isDigit(p.s[p.i]) or p.s[p.i] == '.' or p.s[p.i] == ',')) p.i += 1;
        const s = p.s[ini..p.i];
        if (s.len == 0 or s.len > 40) return error.Conta;
        const milhar: u8 = if (p.pt) '.' else ',';
        const casa: u8 = if (p.pt) ',' else '.';
        // O separador de milhar do idioma só vale com grupos de três; fora disso ele é a casa
        // decimal ("12.5" em português também é doze e meio).
        const agrupa = gruposDeTres(s, milhar, casa);
        var b: [40]u8 = undefined;
        var n: usize = 0;
        for (s) |ch| {
            if (ch == milhar and agrupa) continue;
            b[n] = if (ch == ',' or ch == '.') '.' else ch;
            n += 1;
        }
        return std.fmt.parseFloat(f64, b[0..n]) catch error.Conta;
    }
};

fn gruposDeTres(s: []const u8, milhar: u8, casa: u8) bool {
    const inteiro = s[0 .. std.mem.indexOfScalar(u8, s, casa) orelse s.len];
    var it = std.mem.splitScalar(u8, inteiro, milhar);
    const primeiro = it.next().?;
    if (primeiro.len == 0 or primeiro.len > 3 or primeiro[0] == '0') return false;
    var algum = false;
    while (it.next()) |g| {
        if (g.len != 3) return false;
        algum = true;
    }
    return algum;
}

/// O resultado de `texto` (com ou sem o "=" na frente), escrito como se manda numa conversa:
/// sem separador de milhar, com até 6 casas. null = não é uma conta que dê para fazer.
pub fn resolver(buf: []u8, texto: []const u8, pt: bool) ?[]const u8 {
    var p: P = .{ .s = std.mem.trim(u8, if (texto.len > 0 and texto[0] == '=') texto[1..] else texto, " "), .pt = pt };
    const v = p.soma() catch return null;
    p.pula();
    if (p.i != p.s.len or !std.math.isFinite(v) or @abs(v) >= 1e15) return null;
    // 0,1 + 0,2 é 0,3 (e não 0,30000000000000004).
    const r = @round(v * 1e6) / 1e6;
    if (r == 0 and v != 0) return null;
    var s = std.fmt.bufPrint(buf, "{d:.6}", .{if (r == 0) 0 else r}) catch return null;
    while (s[s.len - 1] == '0') s = s[0 .. s.len - 1];
    if (s[s.len - 1] == '.') s = s[0 .. s.len - 1];
    if (pt) for (buf[0..s.len]) |*ch| {
        if (ch.* == '.') ch.* = ',';
    };
    return s;
}

fn da(e: []const u8, pt: bool, quer: ?[]const u8) !void {
    var b: [64]u8 = undefined;
    const r = resolver(&b, e, pt);
    if (quer) |q| {
        try std.testing.expect(r != null);
        try std.testing.expectEqualStrings(q, r.?);
    } else try std.testing.expect(r == null);
}

test "conta na caixa: operações, precedência e porcentagem" {
    try da("=350*12", true, "4200");
    try da("=2+3*4", true, "14");
    try da("=(2+3)*4", true, "20");
    try da("=-2^2", true, "-4");
    try da("=2^3^2", true, "512");
    try da("=10/4", true, "2,5");
    try da("=10/4", false, "2.5");
    try da("=200+10%", true, "220");
    try da("=200-10%", true, "180");
    try da("=15% de 300", true, "45");
    try da("=15% of 300", false, "45");
    try da("=0,1+0,2", true, "0,3");
    try da("=raiz(81)+1", true, "10");
    try da("=3x4", true, "12");
    try da("=6÷2×5", true, "15");
    try da("=5-5", true, "0");
}

test "conta na caixa: milhar e casa decimal em cada idioma" {
    try da("=1.500*2", true, "3000");
    try da("=1.500*2", false, "3");
    try da("=1,500*2", false, "3000");
    try da("=1,5*2", true, "3");
    try da("=12.5*2", true, "25");
    try da("=1.234.567,5+0", true, "1234567,5");
}

test "conta na caixa: o que não é conta não dá resultado" {
    try da("=1/0", true, null);
    try da("=2+", true, null);
    try da("=2+3)", true, null);
    try da("=(2+3", true, null);
    try da("=abc*2", true, null);
    try da("=raiz(-1)", true, null);
    try da("=9^9^9", true, null);
    try da("=1.2.3,4,5*2", true, null);
    try da("=" ++ @as([5000]u8, @splat('(')) ++ "1", true, null);
    try da("=" ++ @as([5000]u8, @splat('-')) ++ "1", true, null);
    try da("=", true, null);
}

test "conta na caixa: só depois de um = que abre a palavra" {
    try std.testing.expectEqualStrings("=350*12", noFim("fica =350*12").?);
    try std.testing.expectEqualStrings("=2+2", noFim("oi\n=2+2").?);
    try std.testing.expect(noFim("a=2+2") == null);
    try std.testing.expect(noFim("=5") == null);
    try std.testing.expect(noFim("=-5") == null);
    try std.testing.expect(noFim("oi") == null);
    try std.testing.expect(noFim("=2+2\noi") == null);
}
