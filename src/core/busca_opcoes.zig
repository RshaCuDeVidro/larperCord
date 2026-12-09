//! A busca das Configurações (ui/settings_busca.zig), a parte que não sabe de janela:
//! o texto dobrado (minúsculas e sem acento, com a mesma tabela da busca local,
//! core/busca_indice.zig), a busca separada em palavras, a nota de cada opção e os
//! trechos que acendem na lista.
//!
//! Toda palavra precisa aparecer em algum lugar da opção: no nome, na descrição, no nome
//! da página ou da seção, ou nesses mesmos textos em inglês. "notificacao" acha
//! "Notificações": o acento sai ao dobrar, e uma palavra longa vale pelo começo quando só
//! o fim muda (singular e plural, "-ção" e "-ções"). Sem espaço entre as palavras
//! (japonês), a busca inteira é um pedaço do texto.
const std = @import("std");
const foldCp = @import("busca_indice.zig").foldCp;

pub const max_palavras = 8;

/// Um trecho do texto original (bytes), para acender.
pub const Faixa = struct { ini: u32, fim: u32 };

/// Próximo caractere: o código e quantos bytes ocupa (UTF-8 quebrado vira U+FFFD).
fn decode(s: []const u8, i: usize) struct { u21, usize } {
    const b = s[i];
    if (b < 0x80) return .{ b, 1 };
    const n = std.unicode.utf8ByteSequenceLength(b) catch return .{ 0xFFFD, 1 };
    if (i + n > s.len) return .{ 0xFFFD, 1 };
    const cp = std.unicode.utf8Decode(s[i .. i + n]) catch return .{ 0xFFFD, 1 };
    return .{ cp, n };
}

/// `s` dobrado em `out`. Com `mapa`, `mapa[i]` é onde começa, em `s`, o caractere que deu
/// o byte `i`, e `mapa[n]` (n = o tamanho devolvido) é onde o texto dobrado acaba em `s`.
/// Dobrar nunca aumenta o texto: `out` do tamanho de `s` e `mapa` com um a mais bastam; o
/// que não couber fica de fora.
pub fn dobrar(out: []u8, mapa: ?[]u32, s: []const u8) []const u8 {
    var i: usize = 0;
    var n: usize = 0;
    while (i < s.len) {
        const cp0, const len = decode(s, i);
        const cp = foldCp(cp0);
        if (cp != 0) {
            var tmp: [4]u8 = undefined;
            const k = std.unicode.utf8Encode(cp, &tmp) catch 0;
            if (n + k > out.len) break;
            if (mapa) |m| {
                if (n + k + 1 > m.len) break;
                for (0..k) |j| m[n + j] = @intCast(i);
            }
            @memcpy(out[n..][0..k], tmp[0..k]);
            n += k;
        }
        i += len;
    }
    if (mapa) |m| {
        if (n < m.len) m[n] = @intCast(i);
    }
    return out[0..n];
}

/// Separa palavras (num texto já dobrado): pontuação, espaços, símbolos e a pontuação do
/// japonês. Letras de qualquer escrita, números, kana e ideogramas não separam.
fn separa(cp: u21) bool {
    if (cp < 0x80) return !std.ascii.isAlphanumeric(@intCast(cp));
    return switch (cp) {
        0x80...0xBF, 0xD7, 0xF7 => true,
        0x2000...0x206F, 0x2190...0x2BFF, 0x3000...0x3004, 0x3008...0x303F => true,
        0xFE10...0xFE1F, 0xFE30...0xFE4F, 0xFF00...0xFF0F, 0xFF1A...0xFF20, 0xFF3B...0xFF40, 0xFF5B...0xFF65 => true,
        else => false,
    };
}

/// Começa uma palavra no byte `i` de `t`?
fn comecoDePalavra(t: []const u8, i: usize) bool {
    if (i == 0) return true;
    var k = i - 1;
    while (k > 0 and (t[k] & 0xC0) == 0x80) k -= 1;
    const cp, _ = decode(t, k);
    return separa(cp);
}

/// Onde acaba a palavra que passa pelo byte `i` de `t`.
fn fimDaPalavra(t: []const u8, i: usize) usize {
    var k = i;
    while (k < t.len) {
        const cp, const len = decode(t, k);
        if (separa(cp)) break;
        k += len;
    }
    return k;
}

fn contaLetras(s: []const u8) usize {
    return std.unicode.utf8CountCodepoints(s) catch s.len;
}

/// Kana, ideogramas e hangul: escritas sem espaço entre as palavras.
fn semEspacos(cp: u21) bool {
    return switch (cp) {
        0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0xFF66...0xFF9F, 0x20000...0x3FFFF => true,
        else => false,
    };
}

/// A palavra da busca vale no meio de uma palavra do texto? Numa escrita sem espaços,
/// sempre (não há onde a palavra comece); nas outras, só uma longa: "tema" no meio de
/// "sistema" ou "eco" no de "Decodificar" seriam barulho.
fn valeNoMeio(w: []const u8) bool {
    return temSemEspacos(w) or contaLetras(w) >= 6;
}

fn temSemEspacos(w: []const u8) bool {
    var i: usize = 0;
    while (i < w.len) {
        const cp, const len = decode(w, i);
        if (semEspacos(cp)) return true;
        i += len;
    }
    return false;
}

/// Uma palavra curta da busca (menos de 4 letras, fora das escritas sem espaço).
fn curta(w: []const u8) bool {
    return !temSemEspacos(w) and contaLetras(w) < 4;
}

/// Numa descrição (um parágrafo inteiro) e no texto em inglês de uma interface em outro
/// idioma, uma palavra curta da busca só vale inteira: "som" acharia todo "someone" e
/// "sometimes" do inglês. (O começo de palavra vale no nome no idioma da interface, onde
/// se digita aos poucos.)
fn soInteiraSeCurta(q: Qualidade, w: []const u8) u8 {
    if (q != .inteira and curta(w)) return 0;
    return @intFromEnum(q);
}

/// A busca, dobrada e em palavras. Fica num lugar fixo: as palavras apontam para `buf`.
pub const Consulta = struct {
    buf: [256]u8 = undefined,
    palavras: [max_palavras][]const u8 = undefined,
    n: usize = 0,
    /// A busca inteira dobrada, sem os separadores das pontas (o nome que começa com ela
    /// ganha mais).
    inteira: []const u8 = "",

    pub fn ler(c: *Consulta, q: []const u8) void {
        const t = dobrar(&c.buf, null, q[0..@min(q.len, c.buf.len)]);
        c.n = 0;
        c.inteira = "";
        var i: usize = 0;
        var primeira: ?usize = null;
        var fim: usize = 0;
        while (i < t.len) {
            const cp, const len = decode(t, i);
            if (separa(cp)) {
                i += len;
                continue;
            }
            const a = i;
            const b = fimDaPalavra(t, i);
            i = b;
            if (primeira == null) primeira = a;
            fim = b;
            const w = t[a..b];
            var repetida = false;
            for (c.palavras[0..c.n]) |o| repetida = repetida or std.mem.eql(u8, o, w);
            if (!repetida and c.n < max_palavras) {
                c.palavras[c.n] = w;
                c.n += 1;
            }
        }
        if (primeira) |a| c.inteira = t[a..fim];
    }

    pub fn vazia(c: *const Consulta) bool {
        return c.n == 0;
    }
};

/// Como uma palavra da busca apareceu num texto: a palavra inteira, o começo de uma
/// palavra, uma palavra que só muda no fim (plural), ou no meio de uma.
pub const Qualidade = enum(u8) { nada = 0, dentro = 1, quase = 2, comeco = 3, inteira = 4 };

pub const Achado = struct {
    q: Qualidade = .nada,
    /// O trecho achado no texto dobrado.
    ini: usize = 0,
    fim: usize = 0,
};

/// A melhor aparição de `w` em `t` (os dois dobrados).
pub fn achar(t: []const u8, w: []const u8) Achado {
    if (w.len == 0 or t.len == 0) return .{};
    var melhor: Achado = .{};
    const meio = valeNoMeio(w);
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, t, at, w)) |i| {
        const fim = i + w.len;
        if (comecoDePalavra(t, i)) {
            if (fimDaPalavra(t, fim) == fim) return .{ .q = .inteira, .ini = i, .fim = fim };
            if (@intFromEnum(melhor.q) < @intFromEnum(Qualidade.comeco)) melhor = .{ .q = .comeco, .ini = i, .fim = fim };
        } else if (meio and melhor.q == .nada) melhor = .{ .q = .dentro, .ini = i, .fim = fim };
        at = i + 1;
    }
    if (@intFromEnum(melhor.q) >= @intFromEnum(Qualidade.comeco)) return melhor;
    if (quase(t, w)) |a| return a;
    return melhor;
}

/// Uma palavra longa da busca que bate com o começo de uma palavra do texto e só muda no
/// fim: até 2 letras da busca e até 3 do texto ("notificacao" e "notificacoes",
/// "imagem" e "imagens"). Palavras curtas precisam aparecer como estão.
fn quase(t: []const u8, w: []const u8) ?Achado {
    const n = contaLetras(w);
    if (n < 5) return null;
    var i: usize = 0;
    while (i < t.len) {
        const cp, const len = decode(t, i);
        if (separa(cp) or !comecoDePalavra(t, i)) {
            i += len;
            continue;
        }
        const fim = fimDaPalavra(t, i);
        // O começo em comum, por caractere inteiro.
        var a: usize = 0;
        var comum: usize = 0;
        while (i + a < fim and a < w.len) {
            const x, const lx = decode(t, i + a);
            const y, const ly = decode(w, a);
            if (x != y or lx != ly) break;
            a += lx;
            comum += 1;
        }
        const sobra_texto = contaLetras(t[i + a .. fim]);
        if (comum >= 3 and comum + 2 >= n and sobra_texto <= 3) return .{ .q = .quase, .ini = i, .fim = fim };
        i = @max(fim, i + len);
    }
    return null;
}

/// Os textos de uma opção, já dobrados. `contexto`: o nome da página e o da seção.
pub const Campos = struct {
    rotulo: []const u8 = "",
    desc: []const u8 = "",
    rotulo_en: []const u8 = "",
    desc_en: []const u8 = "",
    contexto: []const u8 = "",
    contexto_en: []const u8 = "",
};

/// O que a linha de baixo do resultado mostra quando alguma palavra não está no nome.
pub const Linha = enum { nenhuma, desc, rotulo_en, desc_en, contexto };

pub const Nota = struct {
    pontos: i32,
    linha: Linha,
};

/// A nota de uma opção para a busca, ou null se alguma palavra não aparece nela (ou se
/// só o nome da página e da seção bate: isso a própria página já mostra).
pub fn pontuar(c: *const Consulta, f: Campos) ?Nota {
    if (c.n == 0) return null;
    var soma: i32 = 0;
    var propria = false;
    var no_rotulo: usize = 0;
    var no_rotulo_en: usize = 0;
    var linha: Linha = .nenhuma;
    for (c.palavras[0..c.n]) |w| {
        const r = @intFromEnum(achar(f.rotulo, w).q);
        const re = soInteiraSeCurta(achar(f.rotulo_en, w).q, w);
        const de = soInteiraSeCurta(achar(f.desc, w).q, w);
        const dee = soInteiraSeCurta(achar(f.desc_en, w).q, w);
        const x = @max(@intFromEnum(achar(f.contexto, w).q), @intFromEnum(achar(f.contexto_en, w).q));
        const melhor = @max(@max(10 * @as(i32, r), 9 * @as(i32, re)), @max(3 * @as(i32, x), 2 * @as(i32, @max(de, dee))));
        if (melhor == 0) return null;
        propria = propria or r + re + de + dee > 0;
        if (r > 0) no_rotulo += 1;
        if (re > 0) no_rotulo_en += 1;
        if (r == 0 and linha == .nenhuma) {
            linha = if (de > 0) .desc else if (re > 0) .rotulo_en else if (dee > 0) .desc_en else .contexto;
        }
        soma += melhor;
    }
    if (!propria) return null;
    if (no_rotulo == c.n) soma += 20 else if (no_rotulo_en == c.n) soma += 12;
    if (c.inteira.len > 0) {
        if (std.mem.eql(u8, f.rotulo, c.inteira)) soma += 40 else if (std.mem.startsWith(u8, f.rotulo, c.inteira)) soma += 25 else if (std.mem.eql(u8, f.rotulo_en, c.inteira)) soma += 30 else if (std.mem.startsWith(u8, f.rotulo_en, c.inteira)) soma += 18;
    }
    // Nomes curtos ganham por pouco ("Som" antes de "Som de mensagem nova").
    soma -= @intCast(@min(contaLetras(f.rotulo), 80) / 8);
    return .{ .pontos = soma, .linha = linha };
}

/// Os trechos de `texto` (o original, com acento) onde as palavras da busca aparecem, em
/// ordem e sem sobrepor. Devolve quantos couberam em `out`. Uma palavra que só bate pelo
/// começo acende a palavra inteira do texto.
pub fn realces(texto: []const u8, c: *const Consulta, out: []Faixa) usize {
    return realcesEm(texto, c, out, false);
}

/// Como `realces`, num texto onde a busca é mais estrita (`estrito`: uma descrição, o inglês
/// de outra interface): ali uma palavra curta só acende inteira, como em `pontuar`.
pub fn realcesEm(texto: []const u8, c: *const Consulta, out: []Faixa, estrito: bool) usize {
    if (c.n == 0 or out.len == 0) return 0;
    var fb: [1024]u8 = undefined;
    var mapa: [1025]u32 = undefined;
    const t = dobrar(&fb, &mapa, texto[0..@min(texto.len, fb.len)]);
    var todas: [32]Faixa = undefined;
    var n: usize = 0;
    for (c.palavras[0..c.n]) |w| {
        const meio = valeNoMeio(w);
        var at: usize = 0;
        var achou = false;
        const so_inteira = estrito and curta(w);
        while (std.mem.indexOfPos(u8, t, at, w)) |i| {
            // No meio de uma palavra, só onde a busca também vale assim (ver `achar`); e só a
            // palavra inteira onde ela é estrita.
            if ((!meio and !comecoDePalavra(t, i)) or (so_inteira and (!comecoDePalavra(t, i) or fimDaPalavra(t, i + w.len) != i + w.len))) {
                at = i + 1;
                continue;
            }
            achou = true;
            if (n < todas.len) {
                todas[n] = .{ .ini = mapa[i], .fim = mapa[i + w.len] };
                n += 1;
            }
            at = i + w.len;
        }
        if (!achou and !so_inteira) {
            if (quase(t, w)) |a| {
                if (n < todas.len) {
                    todas[n] = .{ .ini = mapa[a.ini], .fim = mapa[a.fim] };
                    n += 1;
                }
            }
        }
    }
    std.sort.pdq(Faixa, todas[0..n], {}, struct {
        fn lt(_: void, a: Faixa, b: Faixa) bool {
            return a.ini < b.ini;
        }
    }.lt);
    var k: usize = 0;
    for (todas[0..n]) |f| {
        if (f.fim <= f.ini) continue;
        if (k > 0 and f.ini <= out[k - 1].fim) {
            out[k - 1].fim = @max(out[k - 1].fim, f.fim);
            continue;
        }
        if (k == out.len) break;
        out[k] = f;
        k += 1;
    }
    return k;
}

/// De onde mostrar uma descrição longa para o trecho achado (em `pos`) caber na linha:
/// uns `antes` bytes antes dele, a partir do começo de uma palavra (0 se já está perto
/// do começo). Quem mostra põe "…" na frente.
pub fn inicioTrecho(texto: []const u8, pos: usize, antes: usize) usize {
    if (pos <= antes or pos > texto.len) return 0;
    var a = pos - antes;
    while (a > 0 and (texto[a] & 0xC0) == 0x80) a -= 1;
    // A palavra seguinte, se houver um espaço antes do trecho.
    if (std.mem.indexOfScalarPos(u8, texto[0..pos], a, ' ')) |sp| return sp + 1;
    return a;
}

/// Quanto tempo a opção achada fica acesa depois de a página rolar até ela.
pub const pulso_ms: i64 = 1800;

/// O quanto a moldura da opção achada aparece (0 a 1) `ms` depois de ela surgir: acende na
/// hora, pulsa duas vezes e some. `parado` ("Reduzir movimento"): inteira até o fim, e
/// some de uma vez.
pub fn pulso(ms: i64, parado: bool) f32 {
    if (ms < 0 or ms >= pulso_ms) return 0;
    if (parado) return 1;
    const t: f32 = @floatFromInt(ms);
    const total: f32 = @floatFromInt(pulso_ms);
    const batida = 0.65 + 0.35 * @cos(t / total * 2 * std.math.tau);
    const some: f32 = if (t < total * 0.65) 1 else 1 - (t - total * 0.65) / (total * 0.35);
    return std.math.clamp(batida * some, 0, 1);
}

// --- Testes ------------------------------------------------------------------------------

const tt = std.testing;

fn consulta(q: []const u8) Consulta {
    var c: Consulta = .{};
    c.ler(q);
    return c;
}

fn dobra(buf: []u8, s: []const u8) []const u8 {
    return dobrar(buf, null, s);
}

test "busca nas configurações: dobrar tira acento e maiúscula e guarda onde cada letra estava" {
    var out: [64]u8 = undefined;
    var mapa: [65]u32 = undefined;
    const t = dobrar(&out, &mapa, "Notificações");
    try tt.expectEqualStrings("notificacoes", t);
    // "ç" e "õ" ocupam 2 bytes no original e 1 dobrados.
    try tt.expectEqual(@as(u32, 8), mapa[8]);
    try tt.expectEqual(@as(u32, 10), mapa[9]);
    try tt.expectEqual(@as(u32, 12), mapa[10]);
    try tt.expectEqual(@as(u32, "Notificações".len), mapa[t.len]);
    try tt.expectEqualStrings("уведомления", dobra(&out, "Уведомления"));
    try tt.expectEqualStrings("ελληνικα", dobra(&out, "ΕΛΛΗΝΙΚΆ"));
    // Japonês fica como está; letras de largura cheia viram as comuns.
    try tt.expectEqualStrings("通知 abc", dobra(&out, "通知 ＡＢＣ"));
    // Acento combinante (e + ◌́) some.
    try tt.expectEqualStrings("cafe", dobra(&out, "cafe\u{301}"));
}

test "busca nas configurações: a busca vira palavras dobradas, sem repetir" {
    var c = consulta("  Notificação, SOM  som ");
    try tt.expectEqual(@as(usize, 2), c.n);
    try tt.expectEqualStrings("notificacao", c.palavras[0]);
    try tt.expectEqualStrings("som", c.palavras[1]);
    try tt.expectEqualStrings("notificacao, som  som", c.inteira);
    c.ler("通知");
    try tt.expectEqual(@as(usize, 1), c.n);
    c.ler("  -- ");
    try tt.expect(c.vazia());
}

test "busca nas configurações: sem acento, no singular e cada palavra em algum lugar" {
    var b1: [128]u8 = undefined;
    var b2: [256]u8 = undefined;
    var b3: [64]u8 = undefined;
    const c = consulta("notificacao");
    const rot = dobra(&b1, "Notificações na área de trabalho");
    try tt.expect(pontuar(&c, .{ .rotulo = rot }) != null);
    try tt.expectEqual(Qualidade.quase, achar(rot, "notificacao").q);
    // Palavras curtas não valem pelo começo: "conta" não acha "Conteúdo".
    try tt.expectEqual(Qualidade.nada, achar(dobra(&b3, "Conteúdo"), "conta").q);
    // Nem no meio de outra: "tema" não acha "Seguir o sistema", "eco" não acha "Decodificar".
    const ct = consulta("tema");
    try tt.expect(pontuar(&ct, .{ .rotulo = dobra(&b3, "Seguir o sistema") }) == null);
    try tt.expectEqual(Qualidade.nada, achar(dobra(&b3, "Decodificar"), "eco").q);
    try tt.expectEqual(Qualidade.comeco, achar(dobra(&b3, "Modo economia"), "eco").q);
    // Uma palavra longa vale no meio ("codific" em "Decodificar").
    try tt.expectEqual(Qualidade.dentro, achar(dobra(&b3, "Decodificar"), "codific").q);

    // Duas palavras: uma no nome, a outra na descrição.
    const c2 = consulta("som dm");
    const desc = dobra(&b2, "Um aviso curto com DM e menção");
    const n2 = pontuar(&c2, .{ .rotulo = dobra(&b1, "Som de mensagem nova"), .desc = desc }).?;
    try tt.expectEqual(Linha.desc, n2.linha);
    // Na descrição, uma palavra curta só vale inteira ("som" não acha "someone").
    const c6 = consulta("som");
    try tt.expect(pontuar(&c6, .{ .rotulo = dobra(&b1, "Explicar permissões"), .desc_en = dobra(&b2, "Why someone can see a channel") }) == null);
    try tt.expect(pontuar(&c6, .{ .rotulo = dobra(&b1, "Avisos dentro do app"), .desc = dobra(&b2, "Toca um som curto") }) != null);
    // No nome em inglês de outra interface, também só inteira; no nome daqui, pelo começo.
    try tt.expect(pontuar(&c6, .{ .rotulo = dobra(&b1, "Explicar permissões"), .rotulo_en = dobra(&b2, "Someone's profile") }) == null);
    try tt.expect(pontuar(&c6, .{ .rotulo = dobra(&b1, "Sombra") }) != null);
    try tt.expect(pontuar(&c6, .{ .rotulo = dobra(&b1, "Avisos"), .rotulo_en = dobra(&b2, "Message som") }) != null);
    // Uma que não aparece em lugar nenhum derruba.
    const c3 = consulta("som xyz");
    try tt.expect(pontuar(&c3, .{ .rotulo = dobra(&b1, "Som de mensagem nova"), .desc = desc }) == null);
    // Só o nome da página não basta (a página já aparece sozinha)...
    const c4 = consulta("voz");
    try tt.expect(pontuar(&c4, .{ .rotulo = dobra(&b1, "Cancelamento de eco"), .contexto = dobra(&b3, "voz") }) == null);
    // ...mas completa uma busca que também bate na opção.
    const c5 = consulta("voz eco");
    const n5 = pontuar(&c5, .{ .rotulo = dobra(&b1, "Cancelamento de eco"), .contexto = dobra(&b3, "voz") }).?;
    try tt.expectEqual(Linha.contexto, n5.linha);
}

test "busca nas configurações: o inglês também acha, e a ordem põe o melhor primeiro" {
    var b: [6][160]u8 = undefined;
    const c = consulta("notification");
    const n = pontuar(&c, .{ .rotulo = dobra(&b[0], "Notificações na área de trabalho"), .rotulo_en = dobra(&b[1], "Desktop notifications") }).?;
    try tt.expectEqual(Linha.rotulo_en, n.linha);

    // O nome igual à busca > começa com ela > tem a palavra > só na descrição.
    const q = consulta("som");
    const igual = pontuar(&q, .{ .rotulo = dobra(&b[2], "Som") }).?.pontos;
    const comeca = pontuar(&q, .{ .rotulo = dobra(&b[3], "Som de mensagem nova") }).?.pontos;
    const tem = pontuar(&q, .{ .rotulo = dobra(&b[4], "Pacote de som") }).?.pontos;
    const so_desc = pontuar(&q, .{ .rotulo = dobra(&b[5], "Avisos dentro do app"), .desc = dobra(&b[1], "Toca um som curto") }).?.pontos;
    try tt.expect(igual > comeca);
    try tt.expect(comeca > tem);
    try tt.expect(tem > so_desc);
    // A palavra inteira vale mais que um pedaço do meio.
    try tt.expect(@intFromEnum(achar("modo compacto", "modo").q) > @intFromEnum(achar("comodo", "modo").q));

    // Japonês: sem espaço, a busca é um pedaço do texto.
    const j = consulta("通知");
    try tt.expect(pontuar(&j, .{ .rotulo = dobra(&b[0], "デスクトップ通知") }) != null);
    try tt.expect(pontuar(&j, .{ .rotulo = dobra(&b[0], "メッセージ") }) == null);
}

test "busca nas configurações: os trechos acesos caem no texto com acento" {
    var f: [8]Faixa = undefined;
    const texto = "Notificações na área de trabalho";
    const c = consulta("area notificacao");
    const n = realces(texto, &c, &f);
    try tt.expectEqual(@as(usize, 2), n);
    // "notificacao" bate pelo começo: a palavra inteira acende.
    try tt.expectEqualStrings("Notificações", texto[f[0].ini..f[0].fim]);
    try tt.expectEqualStrings("área", texto[f[1].ini..f[1].fim]);

    // Aparições que se encostam viram uma só; todas as aparições acendem.
    const c2 = consulta("so som");
    const t2 = "Som de som";
    const n2 = realces(t2, &c2, &f);
    try tt.expectEqual(@as(usize, 2), n2);
    try tt.expectEqualStrings("Som", t2[f[0].ini..f[0].fim]);
    try tt.expectEqualStrings("som", t2[f[1].ini..f[1].fim]);

    // Cirílico e japonês.
    const c3 = consulta("звук");
    const t3 = "Звук сообщения";
    try tt.expectEqual(@as(usize, 1), realces(t3, &c3, &f));
    try tt.expectEqualStrings("Звук", t3[f[0].ini..f[0].fim]);
    const c4 = consulta("通知");
    const t4 = "デスクトップ通知";
    try tt.expectEqual(@as(usize, 1), realces(t4, &c4, &f));
    try tt.expectEqualStrings("通知", t4[f[0].ini..f[0].fim]);
    // Nada achado: nenhum trecho.
    try tt.expectEqual(@as(usize, 0), realces("Modo compacto", &c4, &f));
    // Num texto estrito (descrição, inglês), a palavra curta só acende inteira.
    const c7 = consulta("som");
    const t7 = "From someone's menu, a som";
    try tt.expectEqual(@as(usize, 1), realcesEm(t7, &c7, &f, true));
    try tt.expectEqualStrings("som", t7[f[0].ini..f[0].fim]);
    try tt.expectEqual(@as(u32, t7.len - 3), f[0].ini);
    try tt.expectEqual(@as(usize, 2), realcesEm(t7, &c7, &f, false));
    // O pedaço no meio de uma palavra não acende ("tema" em "sistema"), o começo sim.
    const c5 = consulta("tema");
    const t5 = "Seguir o sistema do tema";
    try tt.expectEqual(@as(usize, 1), realces(t5, &c5, &f));
    try tt.expectEqualStrings("tema", t5[f[0].ini..f[0].fim]);
    try tt.expectEqual(@as(u32, t5.len - 4), f[0].ini);
}

test "busca nas configurações: o trecho de uma descrição longa começa numa palavra" {
    const t = "Um aviso curto com mensagem direta e menção, também com a janela fora de foco ou na bandeja.";
    try tt.expectEqual(@as(usize, 0), inicioTrecho(t, 10, 30));
    const pos = std.mem.indexOf(u8, t, "bandeja").?;
    const a = inicioTrecho(t, pos, 30);
    try tt.expect(a > 0 and a <= pos);
    try tt.expect(t[a - 1] == ' ');
}

test "busca nas configurações: o pulso acende, pulsa, some e fica parado sem movimento" {
    try tt.expectEqual(@as(f32, 1), pulso(0, false));
    try tt.expectEqual(@as(f32, 0), pulso(pulso_ms, false));
    try tt.expectEqual(@as(f32, 0), pulso(-1, false));
    var ms: i64 = 0;
    var subiu = false;
    var anterior = pulso(0, false);
    while (ms < pulso_ms) : (ms += 20) {
        const k = pulso(ms, false);
        try tt.expect(k >= 0 and k <= 1);
        if (k > anterior + 0.01) subiu = true;
        anterior = k;
        // Sem movimento: o mesmo valor do começo ao fim.
        try tt.expectEqual(@as(f32, 1), pulso(ms, true));
    }
    try tt.expect(subiu);
    try tt.expectEqual(@as(f32, 0), pulso(pulso_ms, true));
}
