//! O realce que desliza: numa lista (os canais, as DMs, o menu das Configurações e o das
//! Configurações do servidor e do canal) a linha escolhida tem um fundo só, que anda da
//! linha de antes até a nova quando a escolha muda, em vez de uma linha apagar e a outra
//! acender. Configurações → Animações → "Seleção" escolhe entre isso e o esmaecer de
//! antes; sem as animações de navegação (ou com "Reduzir movimento") ele pula direto.
//!
//! Cada lista guarda um `Realce`. A cada quadro: `quadro` (quem está escolhido e de qual
//! lista), `marca` na linha escolhida quando ela é desenhada, e `passo` no fim, que diz
//! onde desenhar o fundo. O y é o do conteúdo (a posição na tela menos o começo da lista):
//! rolar não move nada aqui. Só anda quando a escolha muda; a mesma linha que muda de
//! lugar (uma categoria recolhida em cima, a lista que mudou) vai direto para lá, e outra
//! lista (outro servidor) também. Parado, não pede quadro nenhum.
const std = @import("std");
const anim = @import("anim.zig");

pub const Ret = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,
};

/// A velocidade do deslize (a régua do `anim.step`).
const velocidade: f32 = 18;

pub const Realce = struct {
    /// Onde o fundo está agora (y do conteúdo).
    cur: Ret = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    /// Já está em algum lugar: sem isso, o próximo alvo é um pulo.
    posto: bool = false,
    /// Quem está escolhido e de qual lista.
    sel: u64 = 0,
    escopo: u64 = 0,
    /// A escolha mudou e o fundo ainda não saiu do lugar de antes.
    mudou: bool = false,
    /// Indo até o alvo (a escolha mudou há pouco).
    andando: bool = false,
    /// Onde a linha escolhida foi desenhada neste quadro (null = não apareceu).
    alvo: ?Ret = null,
    /// O quadro (do ImGui) em que a lista foi desenhada da última vez.
    ultimo: u64 = 0,

    /// O começo do quadro da lista: `escopo` é a lista (o servidor), `sel` a escolhida e
    /// `frame` o número do quadro. A lista que não apareceu no quadro anterior (estava
    /// escondida, ou era a de outro servidor) começa do zero: o fundo pula.
    pub fn quadro(r: *Realce, escopo: u64, sel: u64, frame: u64) void {
        r.alvo = null;
        const seguido = frame == r.ultimo +% 1;
        r.ultimo = frame;
        if (escopo != r.escopo or !seguido) {
            r.escopo = escopo;
            r.posto = false;
            r.andando = false;
        }
        if (sel != r.sel) {
            r.sel = sel;
            r.mudou = true;
        }
    }

    /// A linha escolhida, onde ela foi desenhada (y do conteúdo).
    pub fn marca(r: *Realce, ret: Ret) void {
        r.alvo = ret;
    }

    /// O fim do quadro: anda até a linha marcada e devolve onde desenhar o fundo (null =
    /// nada: a escolhida não apareceu). `desliza` falso pula direto (sem animação).
    pub fn passo(r: *Realce, desliza: bool) ?Ret {
        const alvo = r.alvo orelse {
            // A nova não apareceu (fora da tela, ou não está nesta lista): quando aparecer,
            // o fundo já está lá, sem atravessar a lista.
            if (r.mudou) {
                r.posto = false;
                r.andando = false;
                r.mudou = false;
            }
            return null;
        };
        if (!r.posto or !desliza) {
            r.cur = alvo;
            r.posto = true;
            r.mudou = false;
            r.andando = false;
            return r.cur;
        }
        if (r.mudou) {
            r.mudou = false;
            r.andando = true;
        }
        if (!r.andando) {
            r.cur = alvo;
            return r.cur;
        }
        r.cur = .{
            .x = anim.step(r.cur.x, alvo.x, velocidade),
            .y = anim.step(r.cur.y, alvo.y, velocidade),
            .w = anim.step(r.cur.w, alvo.w, velocidade),
            .h = anim.step(r.cur.h, alvo.h, velocidade),
        };
        if (std.meta.eql(r.cur, alvo)) r.andando = false;
        return r.cur;
    }

    /// Quanto do fundo cobre a linha em `ret` (0 a 1, na vertical), pelo lugar do quadro
    /// anterior: a cor do texto da linha acompanha o fundo que chega ou sai.
    pub fn cobre(r: *const Realce, ret: Ret) f32 {
        if (!r.posto or ret.h <= 0) return 0;
        const top = @max(r.cur.y, ret.y);
        const bottom = @min(r.cur.y + r.cur.h, ret.y + ret.h);
        return std.math.clamp((bottom - top) / ret.h, 0, 1);
    }
};

// --- Testes ------------------------------------------------------------------------------

fn testAnim() void {
    anim.dt = 1.0 / 60.0;
    anim.instant = false;
    anim.speed_mul = 1;
}

/// Um quadro depois do outro, como no app.
var test_frame: u64 = 100;
fn q(r: *Realce, escopo: u64, sel: u64) void {
    test_frame += 1;
    r.quadro(escopo, sel, test_frame);
}

test "realce: a primeira vez pula, a escolha nova desliza" {
    testAnim();
    var r: Realce = .{};
    q(&r, 1, 10);
    r.marca(.{ .x = 0, .y = 40, .w = 200, .h = 32 });
    try std.testing.expectEqual(@as(f32, 40), r.passo(true).?.y);
    // Outra escolha, mais embaixo: no primeiro quadro ainda está perto de onde estava.
    q(&r, 1, 11);
    r.marca(.{ .x = 0, .y = 200, .w = 200, .h = 32 });
    const y1 = r.passo(true).?.y;
    try std.testing.expect(y1 > 40 and y1 < 200);
    try std.testing.expect(r.andando);
    // Quadros depois, chega e para (não pede mais quadro).
    var n: usize = 0;
    while (r.andando and n < 400) : (n += 1) {
        q(&r, 1, 11);
        r.marca(.{ .x = 0, .y = 200, .w = 200, .h = 32 });
        _ = r.passo(true);
    }
    try std.testing.expect(!r.andando);
    try std.testing.expectEqual(@as(f32, 200), r.cur.y);
}

test "realce: outro servidor e a mesma linha em outro lugar pulam" {
    testAnim();
    var r: Realce = .{};
    q(&r, 1, 10);
    r.marca(.{ .x = 0, .y = 40, .w = 200, .h = 32 });
    _ = r.passo(true);
    // Outro servidor: a escolhida de lá aparece direto no lugar dela.
    q(&r, 2, 20);
    r.marca(.{ .x = 0, .y = 300, .w = 200, .h = 32 });
    try std.testing.expectEqual(@as(f32, 300), r.passo(true).?.y);
    // A mesma escolhida mais para cima (uma categoria recolheu): vai direto.
    q(&r, 2, 20);
    r.marca(.{ .x = 0, .y = 120, .w = 200, .h = 32 });
    try std.testing.expectEqual(@as(f32, 120), r.passo(true).?.y);
    try std.testing.expect(!r.andando);
}

test "realce: sem deslizar pula, e a escolhida fora da tela não desenha" {
    testAnim();
    var r: Realce = .{};
    q(&r, 1, 10);
    r.marca(.{ .x = 0, .y = 40, .w = 200, .h = 32 });
    _ = r.passo(false);
    q(&r, 1, 11);
    r.marca(.{ .x = 0, .y = 200, .w = 200, .h = 32 });
    try std.testing.expectEqual(@as(f32, 200), r.passo(false).?.y);
    // A nova não apareceu: nada, e quando aparecer o fundo já está nela.
    q(&r, 1, 12);
    try std.testing.expect(r.passo(true) == null);
    q(&r, 1, 12);
    r.marca(.{ .x = 0, .y = 900, .w = 200, .h = 32 });
    try std.testing.expectEqual(@as(f32, 900), r.passo(true).?.y);
    // A lista sumiu por uns quadros (outra tela) e voltou com outra escolhida: pula.
    test_frame += 5;
    q(&r, 1, 13);
    r.marca(.{ .x = 0, .y = 40, .w = 200, .h = 32 });
    try std.testing.expectEqual(@as(f32, 40), r.passo(true).?.y);
}

test "realce: quanto cobre a linha" {
    var r: Realce = .{ .cur = .{ .x = 0, .y = 100, .w = 200, .h = 40 }, .posto = true };
    try std.testing.expectEqual(@as(f32, 1), r.cobre(.{ .x = 0, .y = 100, .w = 200, .h = 40 }));
    try std.testing.expectEqual(@as(f32, 0.5), r.cobre(.{ .x = 0, .y = 120, .w = 200, .h = 40 }));
    try std.testing.expectEqual(@as(f32, 0), r.cobre(.{ .x = 0, .y = 200, .w = 200, .h = 40 }));
    r.posto = false;
    try std.testing.expectEqual(@as(f32, 0), r.cobre(.{ .x = 0, .y = 100, .w = 200, .h = 40 }));
}
