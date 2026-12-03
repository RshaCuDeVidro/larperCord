//! Mede o custo do supressor e do cancelamento de eco por quadro de 10 ms:
//! `zig build ruido-custo` (otimizado como o app; -Doptimize=small mede o outro modo).
//! Só para quem desenvolve; não entra no app.
const std = @import("std");
const voz = @import("voz.zig");
const ruido = @import("ruido.zig");
const eco = @import("eco.zig");

const Ts = extern struct { sec: i64, nsec: c_long };
extern fn timespec_get(ts: *Ts, base: c_int) c_int;

fn seconds() f64 {
    var t: Ts = undefined;
    _ = timespec_get(&t, 1);
    return @as(f64, @floatFromInt(t.sec)) + @as(f64, @floatFromInt(t.nsec)) * 1e-9;
}

fn fill(pcm: []i16, seed: *u32, amp: f32) void {
    var i: usize = 0;
    while (i < pcm.len) : (i += voz.channels) {
        seed.* = seed.* *% 1664525 +% 1013904223;
        const u = @as(f32, @floatFromInt(seed.* >> 8)) / (1 << 24);
        const v: i16 = @intFromFloat((u * 2 - 1) * amp);
        pcm[i] = v;
        pcm[i + 1] = v;
    }
}

/// O que roda a cada quadro: só o supressor, só o cancelamento de eco, ou a captura
/// inteira (volume, passa-altas, eco, supressor, nível e porta), que é o que a thread de
/// voz roda.
const Etapa = enum { supressor, eco, captura };

fn step(cap: *voz.Capture, pcm: []i16, far: []const i16, mode: ruido.Mode, eco_on: bool, etapa: Etapa) void {
    switch (etapa) {
        .supressor => _ = cap.ns.process(pcm, mode),
        .eco => _ = cap.aec.process(pcm, far, eco_on),
        .captura => _ = cap.process(pcm, .{ .gain = 1.2, .gate = true, .denoise = mode, .echo = eco_on, .far = far }),
    }
}

/// Pior e melhor de 5 rodadas de 10 s de áudio (a máquina pode estar ocupada:
/// a melhor é o custo do código; a pior, o que se viu com ela carregada). Com o eco, o
/// microfone ouve a referência 20 ms depois (`amp_longe` > 0: o outro lado falando).
fn measure(name: []const u8, mode: ruido.Mode, amp: f32, etapa: Etapa, eco_on: bool, amp_longe: f32) void {
    var cap: voz.Capture = .{};
    defer cap.release();
    var pcm: [voz.frame_len]i16 = undefined;
    var far: [voz.frame_samples]i16 = @splat(0);
    var far_old: [voz.frame_samples]i16 = @splat(0);
    var seed: u32 = 12345;
    var seed_far: u32 = 999;
    const quadro = struct {
        fn f(p: []i16, fa: []i16, old: []i16, s: *u32, sf: *u32, a: f32, al: f32) void {
            @memcpy(old, fa);
            var tmp: [voz.frame_len]i16 = undefined;
            fill(&tmp, sf, al);
            for (fa, 0..) |*v, i| v.* = tmp[i * voz.channels];
            fill(p, s, a);
            for (0..fa.len) |i| {
                const e: i32 = @divTrunc(@as(i32, old[i]), 2);
                const v: i16 = @intCast(std.math.clamp(@as(i32, p[i * voz.channels]) + e, -32768, 32767));
                p[i * voz.channels] = v;
                p[i * voz.channels + 1] = v;
            }
        }
    }.f;
    // Assenta antes de medir (no silêncio é aqui que a cauda decairia).
    for (0..500) |_| {
        quadro(&pcm, &far, &far_old, &seed, &seed_far, amp, amp_longe);
        step(&cap, &pcm, &far, mode, eco_on, etapa);
    }
    const frames = 500;
    var best: f64 = 1e9;
    var worst: f64 = 0;
    for (0..5) |_| {
        var spent: f64 = 0;
        for (0..frames) |_| {
            quadro(&pcm, &far, &far_old, &seed, &seed_far, amp, amp_longe);
            const t0 = seconds();
            step(&cap, &pcm, &far, mode, eco_on, etapa);
            spent += seconds() - t0;
        }
        const per10 = spent / (frames * voz.frame_ms / 10);
        best = @min(best, per10);
        worst = @max(worst, per10);
    }
    std.debug.print("{s}: {d:.1} us por 10 ms = {d:.2}% de um núcleo (pior rodada {d:.2}%)\n", .{ name, best * 1e6, best / 0.01 * 100, worst / 0.01 * 100 });
}

pub fn main() void {
    measure("RNNoise, ruído alto", .rnnoise, 3000, .supressor, false, 0);
    measure("RNNoise, ruído baixo", .rnnoise, 30, .supressor, false, 0);
    measure("RNNoise, quase nada (1 LSB)", .rnnoise, 2, .supressor, false, 0);
    measure("RNNoise, silêncio digital", .rnnoise, 0, .supressor, false, 0);
    measure("desligado", .off, 3000, .supressor, false, 0);
    std.debug.print("eco: SpeexDSP, blocos de {d} amostras, cauda de {d} ms\n", .{ eco.bloco, eco.cauda_ms });
    measure("eco, o outro lado falando e você também", .off, 3000, .eco, true, 6000);
    measure("eco, o outro lado calado", .off, 3000, .eco, true, 0);
    measure("eco, silêncio digital dos dois lados", .off, 0, .eco, true, 0);
    measure("eco desligado", .off, 3000, .eco, false, 6000);
    measure("captura inteira, com RNNoise", .rnnoise, 3000, .captura, false, 6000);
    measure("captura inteira, com eco e RNNoise", .rnnoise, 3000, .captura, true, 6000);
    measure("captura inteira, sem supressor nem eco", .off, 3000, .captura, false, 6000);
}
