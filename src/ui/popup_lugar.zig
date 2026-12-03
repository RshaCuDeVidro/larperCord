//! Onde um popup aberto por um botão fica: encostado no botão (acima, abaixo ou de um
//! lado), com um vão pequeno, alinhado a ele, virando para o outro lado quando não cabe e
//! sempre dentro da janela. Só contas (o desenho fica em ui/moldura.zig e ui/popup.zig).
const std = @import("std");
const Rect = @import("../theme/layout.zig").Rect;

pub const Lado = enum {
    acima,
    abaixo,
    direita,
    esquerda,

    fn vertical(l: Lado) bool {
        return l == .acima or l == .abaixo;
    }

    fn oposto(l: Lado) Lado {
        return switch (l) {
            .acima => .abaixo,
            .abaixo => .acima,
            .direita => .esquerda,
            .esquerda => .direita,
        };
    }
};

/// Como o popup se alinha ao botão no eixo de lado: centrado nele, ou começando (ou
/// terminando) junto da beirada dele.
pub const Alinha = enum { centro, inicio, fim };

pub const Pedido = struct {
    /// A janela (o popup nunca sai dela).
    win: Rect,
    /// O botão (ou o que foi clicado) que abriu o popup.
    alvo: Rect,
    w: f32,
    h: f32,
    lado: Lado = .acima,
    alinha: Alinha = .centro,
    /// Entre o popup e o botão.
    vao: f32 = 8,
    /// Entre o popup e a beirada da janela.
    margem: f32 = 8,
    /// A seta não chega mais perto que isto dos cantos do popup.
    canto: f32 = 14,
};

pub const Lugar = struct {
    r: Rect,
    /// O lado do botão em que o popup ficou (`acima`: o popup está em cima do botão).
    lado: Lado,
    /// O meio da seta, na beirada do popup virada para o botão: o x (acima e abaixo) ou o
    /// y (direita e esquerda). É também de onde a animação de abrir cresce.
    seta: f32,
    /// A seta aponta para o botão (false quando o popup teve de cobrir o botão).
    tem_seta: bool,
};

/// Quanto cabe do lado `l` do botão.
fn espaco(p: Pedido, l: Lado) f32 {
    return switch (l) {
        .acima => p.alvo.y - p.vao - (p.win.y + p.margem),
        .abaixo => p.win.bottom() - p.margem - (p.alvo.bottom() + p.vao),
        .esquerda => p.alvo.x - p.vao - (p.win.x + p.margem),
        .direita => p.win.right() - p.margem - (p.alvo.right() + p.vao),
    };
}

fn preso(x: f32, lo: f32, hi: f32) f32 {
    // Maior que o espaço: fica preso no começo (o resto passa da beirada de baixo).
    return if (hi < lo) lo else std.math.clamp(x, lo, hi);
}

pub fn ancorar(p: Pedido) Lugar {
    const tam = if (p.lado.vertical()) p.h else p.w;
    // O lado pedido; sem espaço, o outro; sem espaço em nenhum, o maior.
    const lado = if (espaco(p, p.lado) >= tam)
        p.lado
    else if (espaco(p, p.lado.oposto()) >= tam)
        p.lado.oposto()
    else if (espaco(p, p.lado.oposto()) > espaco(p, p.lado)) p.lado.oposto() else p.lado;
    var r: Rect = .{ .x = 0, .y = 0, .w = p.w, .h = p.h };
    const lo_x = p.win.x + p.margem;
    const hi_x = p.win.right() - p.margem - p.w;
    const lo_y = p.win.y + p.margem;
    const hi_y = p.win.bottom() - p.margem - p.h;
    if (lado.vertical()) {
        r.y = if (lado == .acima) p.alvo.y - p.vao - p.h else p.alvo.bottom() + p.vao;
        r.x = switch (p.alinha) {
            .centro => p.alvo.x + p.alvo.w / 2 - p.w / 2,
            .inicio => p.alvo.x,
            .fim => p.alvo.right() - p.w,
        };
        r.x = preso(r.x, lo_x, hi_x);
        r.y = preso(r.y, lo_y, hi_y);
    } else {
        r.x = if (lado == .esquerda) p.alvo.x - p.vao - p.w else p.alvo.right() + p.vao;
        r.y = switch (p.alinha) {
            .centro => p.alvo.y + p.alvo.h / 2 - p.h / 2,
            .inicio => p.alvo.y,
            .fim => p.alvo.bottom() - p.h,
        };
        r.x = preso(r.x, lo_x, hi_x);
        r.y = preso(r.y, lo_y, hi_y);
    }
    // A seta: no meio do botão, sem sair dos cantos arredondados do popup.
    const meio = if (lado.vertical()) p.alvo.x + p.alvo.w / 2 else p.alvo.y + p.alvo.h / 2;
    const a = if (lado.vertical()) r.x + p.canto else r.y + p.canto;
    const b = if (lado.vertical()) r.right() - p.canto else r.bottom() - p.canto;
    const seta = preso(meio, a, b);
    // Preso pela janela, o popup pode ter subido por cima do botão: aí não há seta.
    const encosta = switch (lado) {
        .acima => r.bottom() <= p.alvo.y + 0.5,
        .abaixo => r.y >= p.alvo.bottom() - 0.5,
        .esquerda => r.right() <= p.alvo.x + 0.5,
        .direita => r.x >= p.alvo.right() - 0.5,
    };
    return .{ .r = r, .lado = lado, .seta = seta, .tem_seta = encosta and @abs(seta - meio) < 1 and b > a };
}

// --- Testes -----------------------------------------------------------------------------

const testing = std.testing;
const win: Rect = .{ .x = 0, .y = 0, .w = 1000, .h = 600 };

test "popup: encosta em cima do botão de baixo, centrado nele e com o vão" {
    // O botão da mesa de som na faixa de voz, embaixo à esquerda.
    const botao: Rect = .{ .x = 200, .y = 450, .w = 32, .h = 32 };
    const l = ancorar(.{ .win = win, .alvo = botao, .w = 300, .h = 200 });
    try testing.expectEqual(Lado.acima, l.lado);
    try testing.expectEqual(@as(f32, 450 - 8), l.r.bottom());
    try testing.expectEqual(@as(f32, 216 - 150), l.r.x);
    try testing.expectEqual(@as(f32, 216), l.seta);
    try testing.expect(l.tem_seta);
}

test "popup: sem espaço em cima, vira para baixo; sem nenhum, fica no maior e dentro da janela" {
    const topo: Rect = .{ .x = 500, .y = 40, .w = 30, .h = 30 };
    const l = ancorar(.{ .win = win, .alvo = topo, .w = 200, .h = 300 });
    try testing.expectEqual(Lado.abaixo, l.lado);
    try testing.expectEqual(@as(f32, 78), l.r.y);
    // Pede abaixo, perto do fundo: vai para cima.
    const fundo: Rect = .{ .x = 500, .y = 560, .w = 30, .h = 30 };
    try testing.expectEqual(Lado.acima, ancorar(.{ .win = win, .alvo = fundo, .w = 200, .h = 100, .lado = .abaixo }).lado);
    // Mais alto que os dois lados: o lado maior, preso na janela, sem seta (cobre o botão).
    const meio: Rect = .{ .x = 500, .y = 250, .w = 30, .h = 30 };
    const g = ancorar(.{ .win = win, .alvo = meio, .w = 200, .h = 500 });
    try testing.expect(g.r.y >= win.y + 8 and g.r.bottom() <= win.bottom() - 8);
    try testing.expect(!g.tem_seta);
}

test "popup: preso nas beiradas, a seta continua no botão e longe dos cantos" {
    const canto: Rect = .{ .x = 4, .y = 500, .w = 24, .h = 24 };
    const l = ancorar(.{ .win = win, .alvo = canto, .w = 320, .h = 200 });
    try testing.expectEqual(@as(f32, 8), l.r.x);
    try testing.expectEqual(@as(f32, 22), l.seta); // 8 + 14: o botão está antes do canto
    try testing.expect(!l.tem_seta);
    const meio: Rect = .{ .x = 40, .y = 500, .w = 24, .h = 24 };
    const m = ancorar(.{ .win = win, .alvo = meio, .w = 320, .h = 200 });
    try testing.expectEqual(@as(f32, 52), m.seta);
    try testing.expect(m.tem_seta);
    // Maior que a janela: preso no começo.
    const largo = ancorar(.{ .win = win, .alvo = meio, .w = 2000, .h = 100 });
    try testing.expectEqual(@as(f32, 8), largo.r.x);
}

test "popup: alinhamento e os lados de lá" {
    const b: Rect = .{ .x = 400, .y = 300, .w = 40, .h = 20 };
    try testing.expectEqual(@as(f32, 400), ancorar(.{ .win = win, .alvo = b, .w = 100, .h = 50, .alinha = .inicio }).r.x);
    try testing.expectEqual(@as(f32, 340), ancorar(.{ .win = win, .alvo = b, .w = 100, .h = 50, .alinha = .fim }).r.x);
    const d = ancorar(.{ .win = win, .alvo = b, .w = 100, .h = 50, .lado = .direita, .alinha = .inicio });
    try testing.expectEqual(Lado.direita, d.lado);
    try testing.expectEqual(@as(f32, 448), d.r.x);
    try testing.expectEqual(@as(f32, 300), d.r.y);
    // À direita sem espaço: à esquerda.
    const perto: Rect = .{ .x = 950, .y = 300, .w = 40, .h = 20 };
    const e = ancorar(.{ .win = win, .alvo = perto, .w = 100, .h = 50, .lado = .direita });
    try testing.expectEqual(Lado.esquerda, e.lado);
    try testing.expectEqual(@as(f32, 842), e.r.x);
}
