//! O mouse dos clipes gravados (app_cena.zig): o caminho até o alvo, o tempo dele, o
//! aperto do clique e a onda que sai dele. Lógica pura; quem desenha é a cena.
//!
//! O caminho é o de uma mão: sai devagar, acelera e chega devagar (o perfil de menor
//! solavanco, 10t³ − 15t⁴ + 6t⁵), numa curva leve (uma Bézier quadrática com o ponto de
//! controle um pouco para o lado), e leva mais tempo para ir longe (como a lei de Fitts,
//! sem exagero). Nada de teletransporte.
const std = @import("std");

pub const P = [2]f32;

/// Quanto leva para ir de `de` até `ate`, em ms: 260 ms + meio ms por ponto, entre
/// 300 e 900 ms.
pub fn duracaoMs(de: P, ate: P) f32 {
    const dist = distancia(de, ate);
    return std.math.clamp(260 + dist * 0.5, 300, 900);
}

pub fn distancia(a: P, b: P) f32 {
    const dx = b[0] - a[0];
    const dy = b[1] - a[1];
    return @sqrt(dx * dx + dy * dy);
}

/// O perfil de menor solavanco (0 → 1, parado nas duas pontas).
pub fn suave(x: f32) f32 {
    const t = std.math.clamp(x, 0, 1);
    return t * t * t * (t * (t * 6 - 15) + 10);
}

/// O ponto de controle da curva: o meio do caminho, deslocado para o lado em 10% do
/// comprimento (`lado`: 1 ou -1; os movimentos alternam o lado, como um braço). Um
/// caminho curto (até 40 pontos) vai reto.
pub fn controle(de: P, ate: P, lado: f32) P {
    const meio: P = .{ (de[0] + ate[0]) / 2, (de[1] + ate[1]) / 2 };
    const dist = distancia(de, ate);
    if (dist < 40) return meio;
    // A perpendicular ao caminho, de tamanho 1.
    const nx = -(ate[1] - de[1]) / dist;
    const ny = (ate[0] - de[0]) / dist;
    const k = dist * 0.10 * lado;
    return .{ meio[0] + nx * k, meio[1] + ny * k };
}

/// Onde o mouse está no instante `t` (0 → 1 do tempo do movimento).
pub fn ponto(de: P, ctl: P, ate: P, t: f32) P {
    const k = suave(t);
    const a = (1 - k) * (1 - k);
    const b = 2 * (1 - k) * k;
    const cc = k * k;
    return .{ a * de[0] + b * ctl[0] + cc * ate[0], a * de[1] + b * ctl[1] + cc * ate[1] };
}

/// O tamanho do cursor `ms` depois do clique: encolhe até 86% em 70 ms e volta em
/// 160 ms. Antes do clique (ms negativo) ou depois, 1.
pub fn aperto(ms: f32) f32 {
    if (ms < 0 or ms >= 230) return 1;
    if (ms < 70) return 1 - 0.14 * suave(ms / 70);
    return 0.86 + 0.14 * suave((ms - 70) / 160);
}

/// A onda do clique `ms` depois dele: o raio (pontos) e a opacidade, ou null depois de
/// 480 ms.
pub const Onda = struct { raio: f32, alfa: f32 };

pub fn onda(ms: f32) ?Onda {
    if (ms < 0 or ms >= 480) return null;
    const t = ms / 480;
    // Abre rápido e desacelera; some no fim.
    const abre = 1 - (1 - t) * (1 - t) * (1 - t);
    return .{ .raio = 5 + 19 * abre, .alfa = 0.55 * (1 - t) * (1 - t) };
}

/// A seta (a ponta em 0,0, 20 pontos de altura), no sentido dos ponteiros na tela (com o y
/// para baixo, como o ImGui quer o polígono cheio): na outra ordem, a borda macia do
/// preenchimento ia para dentro e o branco saía para fora do contorno, em pontas nas
/// quinas finas da cauda (uma mancha branca embaixo da seta).
pub const seta = [_]P{ .{ 0, 0 }, .{ 11.8, 11.5 }, .{ 6.8, 11.7 }, .{ 9.4, 17.7 }, .{ 6.6, 18.9 }, .{ 3.9, 12.7 }, .{ 0, 16.2 } };

const tt = std.testing;

test "cursor da cena: o tempo cresce com a distância, com teto e piso" {
    try tt.expectEqual(@as(f32, 300), duracaoMs(.{ 0, 0 }, .{ 10, 0 }));
    try tt.expectApproxEqAbs(@as(f32, 460), duracaoMs(.{ 0, 0 }, .{ 400, 0 }), 0.01);
    try tt.expectEqual(@as(f32, 900), duracaoMs(.{ 0, 0 }, .{ 3000, 0 }));
}

test "cursor da cena: o caminho sai e chega parado, pelas pontas, e curva para o lado" {
    try tt.expectEqual(@as(f32, 0), suave(0));
    try tt.expectEqual(@as(f32, 1), suave(1));
    try tt.expectApproxEqAbs(@as(f32, 0.5), suave(0.5), 0.0001);
    // Começa devagar: no primeiro décimo do tempo, anda menos de 1%.
    try tt.expect(suave(0.1) < 0.01);
    const de: P = .{ 100, 100 };
    const ate: P = .{ 500, 100 };
    const ctl = controle(de, ate, 1);
    try tt.expectApproxEqAbs(@as(f32, 300), ctl[0], 0.01);
    try tt.expectApproxEqAbs(@as(f32, 140), ctl[1], 0.01);
    try tt.expectEqual(de, ponto(de, ctl, ate, 0));
    const fim = ponto(de, ctl, ate, 1);
    try tt.expectApproxEqAbs(ate[0], fim[0], 0.001);
    try tt.expectApproxEqAbs(ate[1], fim[1], 0.001);
    // No meio, fora da linha reta (do lado pedido), sem passar do controle.
    const meio = ponto(de, ctl, ate, 0.5);
    try tt.expect(meio[1] > 105 and meio[1] < 140);
    // O outro lado.
    try tt.expect(controle(de, ate, -1)[1] < 100);
    // Curto: reto.
    try tt.expectEqual(P{ 105, 100 }, controle(.{ 100, 100 }, .{ 110, 100 }, 1));
}

test "cursor da cena: a seta no sentido dos ponteiros da tela (a borda macia sai para fora)" {
    // A área com sinal (y para baixo): positiva no sentido do ImGui, o de um retângulo
    // de cima à esquerda para a direita.
    var area: f32 = 0;
    for (seta, 0..) |a, i| {
        const b = seta[(i + 1) % seta.len];
        area += a[0] * b[1] - b[0] * a[1];
    }
    try tt.expect(area > 0);
}

test "cursor da cena: aperto e onda do clique" {
    try tt.expectEqual(@as(f32, 1), aperto(-5));
    try tt.expectApproxEqAbs(@as(f32, 0.86), aperto(70), 0.0001);
    try tt.expect(aperto(150) > 0.86 and aperto(150) < 1);
    try tt.expectEqual(@as(f32, 1), aperto(400));
    try tt.expect(onda(-1) == null);
    try tt.expect(onda(480) == null);
    const a = onda(0).?;
    const b = onda(240).?;
    try tt.expect(b.raio > a.raio and b.alfa < a.alfa);
}
