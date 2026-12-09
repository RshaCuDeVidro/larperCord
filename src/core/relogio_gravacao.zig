//! O relógio de mentira das gravações (LARPER_RECORD com uma cena, app_cena.zig): cada
//! volta do laço do app anda exatamente 1/fps de segundo, por mais que o quadro demore
//! para sair (fora da tela, sem GPU, salvando um BMP por quadro). Assim o clipe sai a
//! 30 quadros por segundo certinhos, sem quadro perdido nem tranco: as animações, o
//! mouse da cena, as pausas do roteiro e os GIFs andam no relógio daqui, e cada quadro
//! desenhado é um quadro do clipe.
//!
//! O de mentira nunca passa na frente do de verdade (o laço espera a diferença): o que
//! roda em outra thread (imagens decodificando, a call de demonstração conectando)
//! chega no clipe no tempo de verdade ou antes, nunca atrasado.
//!
//! O relógio do app (net/fake_gateway.zig `nowMs` e `monoMs`) pergunta aqui primeiro;
//! desligado, nada muda.
const std = @import("std");

pub const Relogio = struct {
    /// Quadros por segundo do clipe.
    fps: u32 = 30,
    /// Voltas do laço desde que ligou.
    quadros: u64 = 0,
    /// O relógio de parede e o monotônico de verdade quando ligou.
    base_parede_ms: i64 = 0,
    base_mono_ms: i64 = 0,

    /// Quanto o relógio andou desde que ligou, em milissegundos (1000·n/fps: 0, 33, 66,
    /// 100… a 30 qps, sem o erro somar).
    pub fn passadoMs(r: *const Relogio) i64 {
        return @intCast(r.quadros * 1000 / @max(r.fps, 1));
    }

    pub fn parede(r: *const Relogio) i64 {
        return r.base_parede_ms + r.passadoMs();
    }

    pub fn mono(r: *const Relogio) i64 {
        return r.base_mono_ms + r.passadoMs();
    }

    /// Mais uma volta do laço. `real_mono_ms`: o relógio monotônico de verdade agora.
    /// Devolve quantos milissegundos esperar para o de mentira não passar do de verdade.
    pub fn avancar(r: *Relogio, real_mono_ms: i64) u32 {
        r.quadros += 1;
        const frente = r.mono() - real_mono_ms;
        return if (frente > 0) @intCast(@min(frente, 1000)) else 0;
    }
};

var relogio: Relogio = .{};
var ligado = std.atomic.Value(bool).init(false);
// As outras threads (o gateway de demonstração) leem só estes dois.
var parede_ms = std.atomic.Value(i64).init(0);
var mono_ms = std.atomic.Value(i64).init(0);

/// Liga (uma vez, antes do primeiro quadro).
pub fn ligar(qps: u32, real_parede_ms: i64, real_mono_ms: i64) void {
    relogio = .{ .fps = std.math.clamp(qps, 1, 120), .base_parede_ms = real_parede_ms, .base_mono_ms = real_mono_ms };
    publicar();
    ligado.store(true, .release);
}

pub fn estaLigado() bool {
    return ligado.load(.acquire);
}

pub fn fps() u32 {
    return relogio.fps;
}

/// Uma volta do laço (só a thread principal). Devolve quanto esperar.
pub fn quadro(real_mono_ms: i64) u32 {
    if (!estaLigado()) return 0;
    const espera = relogio.avancar(real_mono_ms);
    publicar();
    return espera;
}

fn publicar() void {
    parede_ms.store(relogio.parede(), .release);
    mono_ms.store(relogio.mono(), .release);
}

/// O relógio de parede de mentira (ms desde 1970), ou null desligado.
pub fn parede() ?i64 {
    if (!estaLigado()) return null;
    return parede_ms.load(.acquire);
}

/// O monotônico de mentira (o SDL_GetTicks), ou null desligado.
pub fn mono() ?i64 {
    if (!estaLigado()) return null;
    return mono_ms.load(.acquire);
}

/// O passo de um quadro, em segundos (para o `dt` das animações e do ImGui).
pub fn dt() f32 {
    return 1.0 / @as(f32, @floatFromInt(@max(relogio.fps, 1)));
}

const t = std.testing;

test "relógio da gravação: 1/30 s por quadro, sem o erro somar" {
    var r: Relogio = .{ .fps = 30, .base_parede_ms = 1_000_000, .base_mono_ms = 500 };
    try t.expectEqual(@as(i64, 0), r.passadoMs());
    // O laço lento (100 ms por volta): o relógio anda 33 ms e não manda esperar.
    try t.expectEqual(@as(u32, 0), r.avancar(600));
    try t.expectEqual(@as(i64, 33), r.passadoMs());
    try t.expectEqual(@as(u32, 0), r.avancar(700));
    try t.expectEqual(@as(i64, 66), r.passadoMs());
    try t.expectEqual(@as(u32, 0), r.avancar(800));
    try t.expectEqual(@as(i64, 100), r.passadoMs());
    try t.expectEqual(@as(i64, 1_000_100), r.parede());
    try t.expectEqual(@as(i64, 600), r.mono());
    // Trinta voltas: um segundo exato.
    var x: Relogio = .{ .fps = 30 };
    for (0..30) |_| _ = x.avancar(std.math.maxInt(i32));
    try t.expectEqual(@as(i64, 1000), x.passadoMs());
    for (0..270) |_| _ = x.avancar(std.math.maxInt(i32));
    try t.expectEqual(@as(i64, 10_000), x.passadoMs());
}

test "relógio da gravação: nunca passa na frente do de verdade" {
    var r: Relogio = .{ .fps = 30, .base_mono_ms = 1000 };
    // O laço rápido (5 ms por volta): manda esperar o que falta para os 33 ms.
    try t.expectEqual(@as(u32, 28), r.avancar(1005));
    try t.expectEqual(@as(u32, 0), r.avancar(1100));
    // A espera tem teto (um relógio de verdade que voltou no tempo não trava o app).
    try t.expectEqual(@as(u32, 1000), r.avancar(-50_000));
}

test "relógio da gravação: desligado não responde" {
    try t.expect(parede() == null or estaLigado());
    try t.expectEqual(@as(u32, 0), if (estaLigado()) 0 else quadro(123));
}
