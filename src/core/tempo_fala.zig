//! Tempo de fala na call: quanto cada pessoa (a gente também) falou, contado pelos
//! mesmos avisos que acendem o anel verde (o "começou a falar", repetido a cada segundo
//! enquanto a fala dura, e o "parou"). Fica só na memória e nunca sai do computador; ao
//! sair da call vira o resumo ("Call 47 min — Ana 18 min, você 12 min…").
//!
//! As contas: cada pessoa tem o total e, falando, desde quando. Duas falando ao mesmo
//! tempo contam as duas (é o tempo de cada uma, não o da call). Um "parou" que se perdeu
//! não conta para sempre: sem notícia por `sem_noticia_ms` (o mesmo prazo do anel verde),
//! a fala acabou na última notícia. Caiu a conexão de voz (reconexão), as falas abertas
//! fecham ali e a contagem continua na mesma call. Puro e testado no `zig build test`.
const std = @import("std");
const types = @import("types.zig");
const Id = types.Id;

pub const max_pessoas = 64;
/// O anel verde apaga depois disso sem notícia (Store.isSpeaking); aqui, a fala acaba.
pub const sem_noticia_ms: i64 = 4000;
/// Menos que isso de fala não entra no resumo.
pub const min_fala_ms: i64 = 1000;
/// Call mais curta que isso, e sem ninguém falando, não ganha resumo (entrou e saiu).
pub const min_call_ms: i64 = 30_000;

pub const Pessoa = struct {
    user: Id,
    total_ms: i64 = 0,
    /// Falando desde (0 = em silêncio) e a última notícia de que ainda fala.
    desde_ms: i64 = 0,
    visto_ms: i64 = 0,

    fn falando(p: *const Pessoa) bool {
        return p.desde_ms != 0;
    }

    /// Onde a fala aberta termina se `now` chegou sem o "parou": na última notícia mais
    /// o prazo do anel, ou agora, o que vier antes.
    fn fimAberto(p: *const Pessoa, now: i64) i64 {
        return @max(p.desde_ms, @min(now, p.visto_ms + sem_noticia_ms));
    }

    fn fechar(p: *Pessoa, now: i64) void {
        if (!p.falando()) return;
        p.total_ms += p.fimAberto(now) - p.desde_ms;
        p.desde_ms = 0;
    }
};

pub const Linha = struct { user: Id, ms: i64 };

pub const Contagem = struct {
    /// A call contada (0 = nenhuma).
    canal: Id = 0,
    inicio_ms: i64 = 0,
    /// Quando saímos (0 = ainda nela).
    fim_ms: i64 = 0,
    pessoas: [max_pessoas]Pessoa = undefined,
    n: usize = 0,

    /// Entramos numa call: começa do zero.
    pub fn comecar(c: *Contagem, canal: Id, now: i64) void {
        c.* = .{ .canal = canal, .inicio_ms = now };
    }

    pub fn ativa(c: *const Contagem) bool {
        return c.canal != 0 and c.fim_ms == 0;
    }

    fn achar(c: *Contagem, user: Id) ?*Pessoa {
        for (c.pessoas[0..c.n]) |*p| if (p.user == user) return p;
        return null;
    }

    /// O aviso do anel verde: `on` começou (ou ainda) fala; senão, parou.
    pub fn falando(c: *Contagem, user: Id, on: bool, now: i64) void {
        if (!c.ativa() or user == 0) return;
        const p = c.achar(user) orelse blk: {
            if (!on or c.n == max_pessoas) return;
            c.pessoas[c.n] = .{ .user = user };
            c.n += 1;
            break :blk &c.pessoas[c.n - 1];
        };
        if (!on) return p.fechar(now);
        if (p.falando() and now - p.visto_ms > sem_noticia_ms) {
            // Ficou sem notícia: aquela fala acabou lá atrás, e esta é outra.
            p.fechar(now);
        }
        if (!p.falando()) p.desde_ms = @max(now, 1);
        p.visto_ms = now;
    }

    /// Alguém saiu da call: a fala dele, se aberta, fecha agora (o total fica).
    pub fn saiu(c: *Contagem, user: Id, now: i64) void {
        if (!c.ativa()) return;
        if (c.achar(user)) |p| p.fechar(now);
    }

    /// A conexão de voz caiu (vai reconectar): as falas abertas fecham, a call continua.
    pub fn pausar(c: *Contagem, now: i64) void {
        if (!c.ativa()) return;
        for (c.pessoas[0..c.n]) |*p| p.fechar(now);
    }

    /// Saímos da call: tudo fecha e a duração fica.
    pub fn terminar(c: *Contagem, now: i64) void {
        if (!c.ativa()) return;
        c.pausar(now);
        c.fim_ms = @max(now, c.inicio_ms + 1);
    }

    /// Quanto tempo de call (até agora, ou até sairmos).
    pub fn duracao(c: *const Contagem, now: i64) i64 {
        if (c.canal == 0) return 0;
        return @max((if (c.fim_ms != 0) c.fim_ms else now) - c.inicio_ms, 0);
    }

    /// O total de alguém até agora, com a fala aberta.
    pub fn totalDe(c: *const Contagem, user: Id, now: i64) i64 {
        for (c.pessoas[0..c.n]) |*p| if (p.user == user) {
            return p.total_ms + if (p.falando()) p.fimAberto(now) - p.desde_ms else 0;
        };
        return 0;
    }

    /// Quem falou pelo menos `min_fala_ms`, de quem falou mais para quem falou menos.
    pub fn ordenados(c: *const Contagem, now: i64, out: []Linha) []Linha {
        var k: usize = 0;
        for (c.pessoas[0..c.n]) |*p| {
            if (k == out.len) break;
            const ms = c.totalDe(p.user, now);
            if (ms < min_fala_ms) continue;
            out[k] = .{ .user = p.user, .ms = ms };
            k += 1;
        }
        std.sort.insertion(Linha, out[0..k], {}, maior);
        return out[0..k];
    }

    fn maior(_: void, a: Linha, b: Linha) bool {
        return if (a.ms != b.ms) a.ms > b.ms else a.user < b.user;
    }

    /// Vale mostrar o resumo ao sair: a call durou ou alguém falou.
    pub fn valeResumo(c: *const Contagem, now: i64) bool {
        if (c.canal == 0) return false;
        if (c.duracao(now) >= min_call_ms) return true;
        var buf: [1]Linha = undefined;
        return c.ordenados(now, &buf).len > 0;
    }
};

/// Uma duração em horas, minutos e segundos (quem escreve escolhe o formato).
pub const Partes = struct { h: i64, min: i64, s: i64 };

pub fn partes(ms: i64) Partes {
    const s = @divFloor(@max(ms, 0), 1000);
    return .{ .h = @divFloor(s, 3600), .min = @divFloor(@mod(s, 3600), 60), .s = @mod(s, 60) };
}

// --- Testes ---------------------------------------------------------------------------

const tt = std.testing;

test "tempo de fala: falas, o eco de cada segundo e o parou" {
    var c: Contagem = .{};
    c.comecar(5, 1000);
    try tt.expect(c.ativa());
    // Ana fala de 2 s a 10 s, com o "ainda falando" a cada segundo.
    var t: i64 = 2000;
    while (t <= 9000) : (t += 1000) c.falando(1, true, t);
    c.falando(1, false, 10_000);
    try tt.expectEqual(@as(i64, 8000), c.totalDe(1, 20_000));
    // Fala aberta conta até agora.
    c.falando(1, true, 30_000);
    c.falando(1, true, 31_000);
    try tt.expectEqual(@as(i64, 8000 + 1500), c.totalDe(1, 31_500));
    c.falando(1, false, 32_000);
    try tt.expectEqual(@as(i64, 10_000), c.totalDe(1, 40_000));
    // Um "parou" de quem nem começou não cria ninguém.
    c.falando(99, false, 40_000);
    try tt.expectEqual(@as(usize, 1), c.n);
}

test "tempo de fala: duas pessoas ao mesmo tempo contam as duas" {
    var c: Contagem = .{};
    c.comecar(5, 0);
    c.falando(1, true, 1000);
    c.falando(2, true, 2000);
    c.falando(1, true, 3000);
    c.falando(2, true, 3000);
    c.falando(1, false, 4000);
    c.falando(2, false, 4000);
    try tt.expectEqual(@as(i64, 3000), c.totalDe(1, 5000));
    try tt.expectEqual(@as(i64, 2000), c.totalDe(2, 5000));
    var buf: [8]Linha = undefined;
    const l = c.ordenados(5000, &buf);
    try tt.expectEqual(@as(usize, 2), l.len);
    try tt.expectEqual(@as(Id, 1), l[0].user);
    try tt.expectEqual(@as(Id, 2), l[1].user);
}

test "tempo de fala: o parou que se perdeu não conta para sempre" {
    var c: Contagem = .{};
    c.comecar(5, 0);
    c.falando(1, true, 1000);
    c.falando(1, true, 2000);
    // Sem o "parou": vale até a última notícia mais o prazo do anel.
    try tt.expectEqual(@as(i64, 1000 + sem_noticia_ms), c.totalDe(1, 60_000));
    // Volta a falar muito depois: a fala velha fecha lá atrás e começa outra.
    c.falando(1, true, 100_000);
    c.falando(1, false, 103_000);
    try tt.expectEqual(@as(i64, 1000 + sem_noticia_ms + 3000), c.totalDe(1, 200_000));
}

test "tempo de fala: entrar, sair e reconectar" {
    var c: Contagem = .{};
    c.comecar(5, 0);
    // Bia entra depois e sai no meio da fala: o total dela fica.
    c.falando(2, true, 10_000);
    c.falando(2, true, 11_000);
    c.saiu(2, 11_500);
    try tt.expectEqual(@as(i64, 1500), c.totalDe(2, 50_000));
    // A conexão de voz caiu no meio de uma fala nossa: fecha ali, e a call continua.
    c.falando(7, true, 20_000);
    c.pausar(22_000);
    try tt.expectEqual(@as(i64, 2000), c.totalDe(7, 30_000));
    try tt.expect(c.ativa());
    // (O "ainda falando" vem a cada segundo; sem ele, a fala acabaria em 4 s.)
    var t: i64 = 40_000;
    while (t < 45_000) : (t += 1000) c.falando(7, true, t);
    c.falando(7, false, 45_000);
    try tt.expectEqual(@as(i64, 7000), c.totalDe(7, 50_000));
    // Saímos: tudo fecha, a duração para e nada mais conta.
    c.falando(2, true, 58_000);
    c.terminar(60_000);
    try tt.expect(!c.ativa());
    try tt.expectEqual(@as(i64, 60_000), c.duracao(999_999));
    c.falando(2, true, 70_000);
    c.falando(2, false, 80_000);
    try tt.expectEqual(@as(i64, 1500 + 2000), c.totalDe(2, 999_999));
    try tt.expect(c.valeResumo(999_999));
    // Outra call começa do zero.
    c.comecar(6, 100_000);
    try tt.expectEqual(@as(i64, 0), c.totalDe(2, 100_000));
    try tt.expectEqual(@as(usize, 0), c.n);
}

test "tempo de fala: resumo só quando vale, e o tempo em partes" {
    var c: Contagem = .{};
    try tt.expect(!c.valeResumo(0));
    c.comecar(5, 0);
    c.terminar(5000);
    // Entrou e saiu, ninguém falou.
    try tt.expect(!c.valeResumo(5000));
    c.comecar(5, 0);
    c.falando(1, true, 1000);
    c.falando(1, false, 3000);
    c.terminar(5000);
    try tt.expect(c.valeResumo(5000));
    // Menos de um segundo de fala fica de fora da lista.
    c.comecar(5, 0);
    c.falando(1, true, 1000);
    c.falando(1, false, 1500);
    var buf: [4]Linha = undefined;
    try tt.expectEqual(@as(usize, 0), c.ordenados(2000, &buf).len);
    try tt.expectEqual(Partes{ .h = 0, .min = 47, .s = 3 }, partes(47 * 60_000 + 3_400));
    try tt.expectEqual(Partes{ .h = 2, .min = 5, .s = 0 }, partes(2 * 3_600_000 + 5 * 60_000));
    try tt.expectEqual(Partes{ .h = 0, .min = 0, .s = 0 }, partes(-10));
}

test "tempo de fala: lotação" {
    var c: Contagem = .{};
    c.comecar(5, 0);
    for (0..max_pessoas + 10) |i| c.falando(@intCast(i + 1), true, 1000);
    try tt.expectEqual(@as(usize, max_pessoas), c.n);
    // Sem call, nada conta.
    var off: Contagem = .{};
    off.falando(1, true, 1000);
    try tt.expectEqual(@as(usize, 0), off.n);
}
