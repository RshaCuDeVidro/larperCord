//! Expressões regulares pequenas para os gatilhos (core/gatilhos.zig): a pessoa escreve o
//! padrão e ele roda em cada mensagem que chega, na thread da interface. Por isso nada de
//! voltar atrás (um padrão como `(a+)+$` travaria o app): o padrão vira um programa curto
//! e a busca anda a mensagem uma vez só, com todas as possibilidades ao mesmo tempo (a
//! máquina de Pike). O tempo é o tamanho da mensagem vezes o do programa, que tem teto.
//!
//! O que entende: letras e o resto como são, `.`, `[...]` e `[^...]` com faixas, `\d \w
//! \s` (e `\D \W \S` fora das chaves), `\b \B`, `^ $`, grupos `( )` e `(?: )`, `|`, e
//! `* + ? {n} {n,} {n,m}` (o `?` de preguiça é aceito e não muda nada: aqui só importa se
//! bate). Por letra (UTF-8), sem diferenciar maiúsculas em ASCII, no Latin-1 e no
//! cirílico, como as palavras de alerta. Letra de qualquer outra escrita conta como
//! parte de palavra (o `\w` e o `\b`).
const std = @import("std");

pub const max_padrao = 256;
/// Teto do programa: uma repetição grande (`{50}` de um grupo) passa dele e o padrão é
/// recusado em vez de deixar cada mensagem cara.
pub const max_prog = 600;
const max_rep = 100;
const max_fundo = 32;

pub const Erro = error{ Sintaxe, Grande };

const Tipo = enum(u8) { letra, qualquer, classe, divide, pula, fim, comeco_linha, fim_linha, borda, nao_borda };

const Inst = struct {
    tipo: Tipo,
    /// `letra`: o caractere; `classe`: o índice em `classes`; `divide`/`pula`: o destino.
    a: u32 = 0,
    /// `divide`: o segundo destino.
    b: u32 = 0,
};

const Classe = struct { ini: u16, n: u16, nega: bool };

pub const Regex = struct {
    prog: []Inst,
    faixas: [][2]u21,
    classes: []Classe,
    sem_caixa: bool,

    pub fn compilar(gpa: std.mem.Allocator, padrao: []const u8, sem_caixa: bool) (Erro || error{OutOfMemory})!Regex {
        if (padrao.len > max_padrao) return error.Grande;
        if (!std.unicode.utf8ValidateSlice(padrao)) return error.Sintaxe;
        var p: Parser = .{ .gpa = gpa, .src = padrao, .sem_caixa = sem_caixa };
        defer p.nos.deinit(gpa);
        errdefer p.faixas.deinit(gpa);
        errdefer p.classes.deinit(gpa);
        const raiz = try p.alternativa(0);
        if (p.i != p.src.len) return error.Sintaxe;
        var c: Compilador = .{ .nos = p.nos.items };
        try c.emitir(raiz);
        try c.por(.{ .tipo = .fim });
        const prog = try gpa.dupe(Inst, c.prog[0..c.n]);
        errdefer gpa.free(prog);
        return .{ .prog = prog, .faixas = try p.faixas.toOwnedSlice(gpa), .classes = try p.classes.toOwnedSlice(gpa), .sem_caixa = sem_caixa };
    }

    pub fn deinit(r: *Regex, gpa: std.mem.Allocator) void {
        gpa.free(r.prog);
        gpa.free(r.faixas);
        gpa.free(r.classes);
        r.* = undefined;
    }

    /// O padrão aparece em algum lugar de `texto`? UTF-8 quebrado conta letra por byte.
    pub fn acha(r: *const Regex, texto: []const u8) bool {
        var ger: [max_prog]u32 = undefined;
        @memset(ger[0..r.prog.len], 0);
        var la: [max_prog]u16 = undefined;
        var lb: [max_prog]u16 = undefined;
        var atual: Lista = .{ .itens = &la };
        var prox: Lista = .{ .itens = &lb };
        var marca: u32 = 1;
        var i: usize = 0;
        var antes: ?u21 = null;
        while (true) {
            const agora = decodifica(texto, i);
            const depois: ?u21 = if (agora) |a| a.cp else null;
            // Sem âncora: uma tentativa nova começa em cada posição.
            r.juntar(&atual, &ger, marca, 0, antes, depois);
            for (atual.itens[0..atual.n]) |pc| if (r.prog[pc].tipo == .fim) return true;
            const a = agora orelse return false;
            marca += 1;
            prox.n = 0;
            const seguinte = decodifica(texto, i + a.len);
            const depois2: ?u21 = if (seguinte) |s| s.cp else null;
            for (atual.itens[0..atual.n]) |pc| {
                if (r.casa(r.prog[pc], a.cp)) r.juntar(&prox, &ger, marca, @intCast(pc + 1), a.cp, depois2);
            }
            std.mem.swap(Lista, &atual, &prox);
            antes = a.cp;
            i += a.len;
        }
    }

    const Lista = struct { itens: *[max_prog]u16, n: usize = 0 };

    /// Põe `pc0` na lista seguindo os saltos e as âncoras (que olham o caractere de antes
    /// e o de depois da posição), cada instrução uma vez por posição.
    fn juntar(r: *const Regex, l: *Lista, ger: *[max_prog]u32, marca: u32, pc0: u16, antes: ?u21, depois: ?u21) void {
        var pilha: [2 * max_prog + 2]u16 = undefined;
        var sp: usize = 1;
        pilha[0] = pc0;
        while (sp > 0) {
            sp -= 1;
            const pc = pilha[sp];
            if (ger[pc] == marca) continue;
            ger[pc] = marca;
            const in = r.prog[pc];
            switch (in.tipo) {
                .pula => {
                    pilha[sp] = @intCast(in.a);
                    sp += 1;
                },
                .divide => {
                    pilha[sp] = @intCast(in.b);
                    pilha[sp + 1] = @intCast(in.a);
                    sp += 2;
                },
                .comeco_linha, .fim_linha, .borda, .nao_borda => {
                    const ok = switch (in.tipo) {
                        .comeco_linha => antes == null or antes.? == '\n',
                        .fim_linha => depois == null or depois.? == '\n',
                        .borda => palavra(antes) != palavra(depois),
                        else => palavra(antes) == palavra(depois),
                    };
                    if (ok) {
                        pilha[sp] = pc + 1;
                        sp += 1;
                    }
                },
                .letra, .qualquer, .classe, .fim => {
                    l.itens[l.n] = pc;
                    l.n += 1;
                },
            }
        }
    }

    fn casa(r: *const Regex, in: Inst, cp0: u21) bool {
        const cp = if (r.sem_caixa) minuscula(cp0) else cp0;
        return switch (in.tipo) {
            .letra => cp == in.a,
            .qualquer => cp != '\n',
            // A letra como veio ou em minúscula: `[0-Z]` sem diferenciar pega o "A" também.
            .classe => blk: {
                const k = r.classes[in.a];
                const dentro = r.naFaixa(k, cp0) or (r.sem_caixa and r.naFaixa(k, cp));
                break :blk dentro != k.nega;
            },
            else => false,
        };
    }

    fn naFaixa(r: *const Regex, k: Classe, cp: u21) bool {
        for (r.faixas[k.ini..][0..k.n]) |f| if (cp >= f[0] and cp <= f[1]) return true;
        return false;
    }
};

const Letra = struct { cp: u21, len: usize };

fn decodifica(s: []const u8, i: usize) ?Letra {
    if (i >= s.len) return null;
    const n = std.unicode.utf8ByteSequenceLength(s[i]) catch return .{ .cp = s[i], .len = 1 };
    if (i + n > s.len) return .{ .cp = s[i], .len = 1 };
    const cp = std.unicode.utf8Decode(s[i..][0..n]) catch return .{ .cp = s[i], .len = 1 };
    return .{ .cp = cp, .len = n };
}

/// Letra de palavra: ASCII alfanumérico, `_` e qualquer letra fora do ASCII (acentos,
/// cirílico, japonês, emoji), como as palavras de alerta (core/filtros.zig).
fn palavra(cp: ?u21) bool {
    const x = cp orelse return false;
    return (x >= '0' and x <= '9') or (x >= 'a' and x <= 'z') or (x >= 'A' and x <= 'Z') or x == '_' or x >= 0x80;
}

/// Minúscula em ASCII, Latin-1 (À–Þ menos ×) e no cirílico básico (А–Я, Ѐ–Џ).
pub fn minuscula(cp: u21) u21 {
    if (cp >= 'A' and cp <= 'Z') return cp + 32;
    if (cp >= 0xC0 and cp <= 0xDE and cp != 0xD7) return cp + 32;
    if (cp >= 0x410 and cp <= 0x42F) return cp + 32;
    if (cp >= 0x400 and cp <= 0x40F) return cp + 80;
    return cp;
}

// --- Do texto para a árvore ---------------------------------------------------------

const No = union(enum) {
    vazio,
    letra: u21,
    qualquer,
    classe: u32,
    comeco_linha,
    fim_linha,
    borda,
    nao_borda,
    seq: [2]u32,
    ou: [2]u32,
    rep: struct { x: u32, min: u16, max: ?u16 },
};

const Parser = struct {
    gpa: std.mem.Allocator,
    src: []const u8,
    i: usize = 0,
    sem_caixa: bool,
    nos: std.ArrayList(No) = .empty,
    faixas: std.ArrayList([2]u21) = .empty,
    classes: std.ArrayList(Classe) = .empty,

    fn novo(p: *Parser, n: No) !u32 {
        if (p.nos.items.len >= 4 * max_prog) return error.Grande;
        try p.nos.append(p.gpa, n);
        return @intCast(p.nos.items.len - 1);
    }

    fn olha(p: *Parser) ?u8 {
        return if (p.i < p.src.len) p.src[p.i] else null;
    }

    fn alternativa(p: *Parser, fundo: usize) (Erro || error{OutOfMemory})!u32 {
        if (fundo > max_fundo) return error.Grande;
        var esq = try p.sequencia(fundo);
        while (p.olha() == '|') {
            p.i += 1;
            const dir = try p.sequencia(fundo);
            esq = try p.novo(.{ .ou = .{ esq, dir } });
        }
        return esq;
    }

    fn sequencia(p: *Parser, fundo: usize) (Erro || error{OutOfMemory})!u32 {
        var acc: ?u32 = null;
        while (p.olha()) |ch| {
            if (ch == '|' or ch == ')') break;
            const x = try p.repeticao(fundo);
            acc = if (acc) |a| try p.novo(.{ .seq = .{ a, x } }) else x;
        }
        return acc orelse try p.novo(.vazio);
    }

    /// Um átomo e no máximo uma repetição (`a**` é erro, como nos outros motores: o
    /// segundo `*` cai no `atomo`).
    fn repeticao(p: *Parser, fundo: usize) (Erro || error{OutOfMemory})!u32 {
        const x = try p.atomo(fundo);
        const ch = p.olha() orelse return x;
        var min: u16 = 0;
        var max: ?u16 = null;
        switch (ch) {
            '*' => p.i += 1,
            '+' => {
                p.i += 1;
                min = 1;
            },
            '?' => {
                p.i += 1;
                max = 1;
            },
            '{' => {
                const r = p.chaves() orelse return x;
                min = r.min;
                max = r.max;
            },
            else => return x,
        }
        // A preguiça não muda se bate ou não.
        if (p.olha() == '?') p.i += 1;
        switch (p.nos.items[x]) {
            .comeco_linha, .fim_linha, .borda, .nao_borda, .vazio => return error.Sintaxe,
            else => {},
        }
        return p.novo(.{ .rep = .{ .x = x, .min = min, .max = max } });
    }

    const Chaves = struct { min: u16, max: ?u16 };

    /// `{n}`, `{n,}` ou `{n,m}`; nulo (e `{` vira letra) se não é uma repetição.
    fn chaves(p: *Parser) ?Chaves {
        const ini = p.i;
        p.i += 1;
        const a = p.numero() orelse {
            p.i = ini;
            return null;
        };
        var b: ?u16 = a;
        if (p.olha() == ',') {
            p.i += 1;
            b = if (p.olha() == '}') null else p.numero() orelse {
                p.i = ini;
                return null;
            };
        }
        if (p.olha() != '}') {
            p.i = ini;
            return null;
        }
        p.i += 1;
        if (b) |m| if (m < a) {
            p.i = ini;
            return null;
        };
        return .{ .min = a, .max = b };
    }

    fn numero(p: *Parser) ?u16 {
        var v: u32 = 0;
        var n: usize = 0;
        while (p.olha()) |ch| {
            if (ch < '0' or ch > '9') break;
            v = v * 10 + (ch - '0');
            if (v > max_rep) return null;
            p.i += 1;
            n += 1;
        }
        return if (n == 0) null else @intCast(v);
    }

    fn atomo(p: *Parser, fundo: usize) (Erro || error{OutOfMemory})!u32 {
        const ch = p.olha() orelse return error.Sintaxe;
        switch (ch) {
            '(' => {
                p.i += 1;
                if (std.mem.startsWith(u8, p.src[p.i..], "?:")) p.i += 2;
                const x = try p.alternativa(fundo + 1);
                if (p.olha() != ')') return error.Sintaxe;
                p.i += 1;
                return x;
            },
            '[' => return p.classe(),
            '.' => {
                p.i += 1;
                return p.novo(.qualquer);
            },
            '^' => {
                p.i += 1;
                return p.novo(.comeco_linha);
            },
            '$' => {
                p.i += 1;
                return p.novo(.fim_linha);
            },
            '*', '+', '?' => return error.Sintaxe,
            '\\' => {
                p.i += 1;
                const e = p.olha() orelse return error.Sintaxe;
                p.i += 1;
                switch (e) {
                    'b' => return p.novo(.borda),
                    'B' => return p.novo(.nao_borda),
                    'd', 'w', 's', 'D', 'W', 'S' => {
                        const ini: u16 = @intCast(p.faixas.items.len);
                        try p.atalho(std.ascii.toLower(e));
                        try p.classes.append(p.gpa, .{ .ini = ini, .n = @intCast(p.faixas.items.len - ini), .nega = std.ascii.isUpper(e) });
                        return p.novo(.{ .classe = @intCast(p.classes.items.len - 1) });
                    },
                    else => return p.novo(.{ .letra = p.dobra(try escape(e)) }),
                }
            },
            else => {
                const l = decodifica(p.src, p.i) orelse return error.Sintaxe;
                p.i += l.len;
                return p.novo(.{ .letra = p.dobra(l.cp) });
            },
        }
    }

    fn dobra(p: *Parser, cp: u21) u21 {
        return if (p.sem_caixa) minuscula(cp) else cp;
    }

    /// As faixas de `\d`, `\w` e `\s`.
    fn atalho(p: *Parser, e: u8) !void {
        const g = p.gpa;
        switch (e) {
            'd' => try p.faixas.append(g, .{ '0', '9' }),
            'w' => {
                try p.faixas.append(g, .{ '0', '9' });
                try p.faixas.append(g, .{ 'a', 'z' });
                try p.faixas.append(g, .{ 'A', 'Z' });
                try p.faixas.append(g, .{ '_', '_' });
                try p.faixas.append(g, .{ 0x80, 0x10FFFF });
            },
            's' => {
                try p.faixas.append(g, .{ ' ', ' ' });
                try p.faixas.append(g, .{ '\t', '\r' });
                try p.faixas.append(g, .{ 0xA0, 0xA0 });
            },
            else => unreachable,
        }
    }

    fn classe(p: *Parser) (Erro || error{OutOfMemory})!u32 {
        p.i += 1;
        var nega = false;
        if (p.olha() == '^') {
            nega = true;
            p.i += 1;
        }
        const ini: u16 = @intCast(p.faixas.items.len);
        var primeiro = true;
        while (true) {
            const ch = p.olha() orelse return error.Sintaxe;
            if (ch == ']' and !primeiro) {
                p.i += 1;
                break;
            }
            primeiro = false;
            var a: u21 = undefined;
            if (ch == '\\') {
                p.i += 1;
                const e = p.olha() orelse return error.Sintaxe;
                p.i += 1;
                if (e == 'd' or e == 'w' or e == 's') {
                    try p.atalho(e);
                    continue;
                }
                if (e == 'D' or e == 'W' or e == 'S' or e == 'b' or e == 'B') return error.Sintaxe;
                a = try escape(e);
            } else {
                const l = decodifica(p.src, p.i) orelse return error.Sintaxe;
                p.i += l.len;
                a = l.cp;
            }
            var b = a;
            // Uma faixa (`a-z`); o `-` no fim é letra.
            if (p.olha() == '-' and p.i + 1 < p.src.len and p.src[p.i + 1] != ']') {
                p.i += 1;
                const l = decodifica(p.src, p.i) orelse return error.Sintaxe;
                if (p.src[p.i] == '\\') return error.Sintaxe;
                p.i += l.len;
                b = l.cp;
                if (b < a) return error.Sintaxe;
            }
            if (p.sem_caixa) {
                const fa = minuscula(a);
                const fb = minuscula(b);
                // `A-Z` vira `a-z`; uma faixa que mistura (`0-Z`) fica como está e a letra
                // do texto é conferida nas duas formas.
                if (fa != a and fb != b and fb >= fa) {
                    a = fa;
                    b = fb;
                }
            }
            if (p.faixas.items.len >= 512) return error.Grande;
            try p.faixas.append(p.gpa, .{ a, b });
        }
        try p.classes.append(p.gpa, .{ .ini = ini, .n = @intCast(p.faixas.items.len - ini), .nega = nega });
        return p.novo(.{ .classe = @intCast(p.classes.items.len - 1) });
    }
};

fn escape(e: u8) Erro!u21 {
    return switch (e) {
        'n' => '\n',
        't' => '\t',
        'r' => '\r',
        // Qualquer sinal com a barra é ele mesmo; letras e números sem sentido são erro.
        else => if (std.ascii.isAlphanumeric(e)) error.Sintaxe else e,
    };
}

// --- Da árvore para o programa ------------------------------------------------------

const Compilador = struct {
    nos: []const No,
    prog: [max_prog]Inst = undefined,
    n: usize = 0,

    fn por(c: *Compilador, in: Inst) Erro!void {
        if (c.n >= max_prog) return error.Grande;
        c.prog[c.n] = in;
        c.n += 1;
    }

    fn aqui(c: *const Compilador) u32 {
        return @intCast(c.n);
    }

    fn emitir(c: *Compilador, i: u32) Erro!void {
        switch (c.nos[i]) {
            .vazio => {},
            .letra => |cp| try c.por(.{ .tipo = .letra, .a = cp }),
            .qualquer => try c.por(.{ .tipo = .qualquer }),
            .classe => |k| try c.por(.{ .tipo = .classe, .a = k }),
            .comeco_linha => try c.por(.{ .tipo = .comeco_linha }),
            .fim_linha => try c.por(.{ .tipo = .fim_linha }),
            .borda => try c.por(.{ .tipo = .borda }),
            .nao_borda => try c.por(.{ .tipo = .nao_borda }),
            .seq => |s| {
                try c.emitir(s[0]);
                try c.emitir(s[1]);
            },
            .ou => |o| {
                const d = c.aqui();
                try c.por(.{ .tipo = .divide });
                c.prog[d].a = c.aqui();
                try c.emitir(o[0]);
                const salto = c.aqui();
                try c.por(.{ .tipo = .pula });
                c.prog[d].b = c.aqui();
                try c.emitir(o[1]);
                c.prog[salto].a = c.aqui();
            },
            .rep => |r| {
                for (0..r.min) |_| try c.emitir(r.x);
                if (r.max) |max| {
                    // Até `max - min` opcionais em sequência: cada um pode parar ali.
                    var abertos: [max_rep]u32 = undefined;
                    var k: usize = 0;
                    for (r.min..max) |_| {
                        abertos[k] = c.aqui();
                        k += 1;
                        try c.por(.{ .tipo = .divide });
                        c.prog[abertos[k - 1]].a = c.aqui();
                        try c.emitir(r.x);
                    }
                    for (abertos[0..k]) |d| c.prog[d].b = c.aqui();
                } else {
                    const laco = c.aqui();
                    try c.por(.{ .tipo = .divide });
                    c.prog[laco].a = c.aqui();
                    try c.emitir(r.x);
                    try c.por(.{ .tipo = .pula, .a = laco });
                    c.prog[laco].b = c.aqui();
                }
            },
        }
    }
};

// --- Testes ---------------------------------------------------------------------------

const t = std.testing;

fn bate(padrao: []const u8, texto: []const u8) !bool {
    var r = try Regex.compilar(t.allocator, padrao, true);
    defer r.deinit(t.allocator);
    return r.acha(texto);
}

test "regex: letras, ponto, âncoras e alternativas" {
    try t.expect(try bate("cs", "alguém quer jogar cs hoje?"));
    try t.expect(!try bate("cs", "alguém quer jogar valorant?"));
    try t.expect(try bate("^bom dia", "Bom dia pessoal"));
    try t.expect(!try bate("^dia", "bom dia"));
    try t.expect(try bate("dia$", "bom dia"));
    try t.expect(try bate("^b.m$", "bem"));
    try t.expect(!try bate("^b.m$", "b\nm"));
    try t.expect(try bate("gato|cachorro", "meu cachorro fugiu"));
    try t.expect(try bate("(?:re)?jogar", "rejogar"));
    try t.expect(try bate("", "qualquer coisa"));
    // Âncoras por linha.
    try t.expect(try bate("^linha", "primeira\nlinha dois"));
}

test "regex: repetições, classes e atalhos" {
    try t.expect(try bate("go+l", "goooool"));
    try t.expect(!try bate("go+l", "gl"));
    try t.expect(try bate("go*l", "gl"));
    try t.expect(try bate("^a{3}$", "aaa"));
    try t.expect(!try bate("^a{3}$", "aaaa"));
    try t.expect(try bate("^a{2,3}$", "aa"));
    try t.expect(!try bate("^a{2,3}$", "a"));
    try t.expect(try bate("^a{2,}$", "aaaaaaa"));
    try t.expect(try bate("[0-9]+ pessoas", "tem 12 pessoas"));
    try t.expect(try bate("\\d\\d:\\d\\d", "às 20:30"));
    try t.expect(!try bate("[^a-z]", "abc"));
    try t.expect(try bate("[^a-z]", "abc!"));
    try t.expect(try bate("\\bcs\\b", "cs 2?"));
    try t.expect(!try bate("\\bcs\\b", "docs"));
    try t.expect(try bate("\\Bcs", "docs"));
    try t.expect(try bate("a\\.b", "a.b"));
    try t.expect(!try bate("a\\.b", "axb"));
    try t.expect(try bate("x{y", "x{y"));
    try t.expect(try bate("[-a]", "-"));
    try t.expect(try bate("[a-]", "-"));
    try t.expect(try bate("\\s+fim", "o   fim"));
    try t.expect(!try bate("\\S", "   "));
}

test "regex: maiúsculas, acentos, cirílico e emoji" {
    try t.expect(try bate("pizza", "PIZZA hoje"));
    try t.expect(try bate("CAFÉ", "um café?"));
    try t.expect(try bate("ÁGUA", "água"));
    try t.expect(try bate("привет", "ПРИВЕТ всем"));
    try t.expect(try bate("[A-Z]+", "abc"));
    try t.expect(try bate("\\bação\\b", "uma ação boa"));
    try t.expect(try bate("🎉+", "parabéns 🎉🎉"));
    try t.expect(try bate("^.$", "日"));
    // Diferenciando maiúsculas.
    var r = try Regex.compilar(t.allocator, "Pizza", false);
    defer r.deinit(t.allocator);
    try t.expect(r.acha("a Pizza"));
    try t.expect(!r.acha("a pizza"));
    // UTF-8 quebrado no texto não derruba nada.
    try t.expect(try bate("a.c", "a\xffc"));
}

test "regex: padrões que travariam outros motores andam em tempo linear" {
    // `(a+)+$` contra "aaaa…b" volta atrás para sempre num motor comum.
    var texto: [4000]u8 = undefined;
    @memset(texto[0 .. texto.len - 1], 'a');
    texto[texto.len - 1] = 'b';
    try t.expect(!try bate("(a+)+$", &texto));
    try t.expect(!try bate("(a|aa)*c", &texto));
    try t.expect(try bate("(a*)*b", &texto));
}

test "regex: erros e limites" {
    const g = t.allocator;
    for ([_][]const u8{ "(", "a)", "[abc", "*a", "a**", "\\q", "[z-a]", "^*", "\\", "[\\W]", "\\b+" }) |p| {
        try t.expectError(error.Sintaxe, Regex.compilar(g, p, true));
    }
    try t.expectError(error.Grande, Regex.compilar(g, "(a{100}){100}", true));
    var longo: [max_padrao + 1]u8 = @splat('a');
    try t.expectError(error.Grande, Regex.compilar(g, &longo, true));
    var fundo: [80]u8 = undefined;
    @memset(fundo[0..40], '(');
    @memset(fundo[40..], ')');
    try t.expectError(error.Grande, Regex.compilar(g, &fundo, true));
    try t.expectError(error.Sintaxe, Regex.compilar(g, "a\xffb", true));
}
