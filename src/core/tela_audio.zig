//! O som que vai junto com a tela (o "compartilhar o som"), sem rede nem SDL (testável).
//!
//! A captura (o monitor da saída padrão no PipeWire, o loopback do WASAPI no Windows, o
//! tom de teste na demonstração) entrega pedaços de qualquer tamanho, em i16 ou f32, com
//! quantos canais e a frequência que o sistema tiver; `Fila` guarda em i16 estéreo a 48 kHz
//! e devolve um quadro de 20 ms por vez para o Opus (960 amostras por canal), no máximo
//! 100 ms guardados (o mais velho vai fora: atraso no som da tela é pior que um pulo).
//!
//! No RTP, o som da tela tem o mesmo relógio de 48 kHz da voz, anda de 960 a cada 20 ms
//! com som ou sem, e leva a extensão 9 (as flags de quem fala num byte) com a de som
//! compartilhado (SOUNDSHARE, 1 << 1, que na extensão sobe um bit: 0x04), como o op 5 que
//! anuncia esse SSRC com `speaking` 2.
const std = @import("std");

pub const taxa: u32 = 48000;
pub const canais: usize = 2;
/// Amostras de um quadro de 20 ms, por canal e no total.
pub const por_quadro: usize = 960;
pub const quadro_len: usize = por_quadro * canais;
/// No máximo 100 ms guardados.
pub const cabe: usize = quadro_len * 5;

/// O op 5 do som da tela: SOUNDSHARE.
pub const speaking_som: u8 = 2;

/// Uma trava curta entre a thread da captura e a de voz (o PipeWire chama de uma thread
/// dele; nada aqui pode dormir).
pub const Trava = struct {
    v: std.atomic.Value(bool) = .init(false),

    pub fn lock(tr: *Trava) void {
        while (tr.v.swap(true, .acquire)) std.atomic.spinLoopHint();
    }

    pub fn unlock(tr: *Trava) void {
        tr.v.store(false, .release);
    }
};

pub const Fila = struct {
    buf: [cabe]i16 = undefined,
    ini: usize = 0,
    n: usize = 0,
    /// Amostras jogadas fora por falta de lugar (diagnóstico).
    perdidas: u64 = 0,
    /// A reamostragem (quando o sistema não está em 48 kHz): a fração da próxima amostra.
    fase: f64 = 0,
    ultima: [2]f32 = .{ 0, 0 },

    pub fn limpa(f: *Fila) void {
        f.ini = 0;
        f.n = 0;
        f.fase = 0;
    }

    fn uma(f: *Fila, l: i16, r: i16) void {
        if (f.n == cabe) {
            // Cheia: a mais velha (um par) sai.
            f.ini = (f.ini + 2) % cabe;
            f.n -= 2;
            f.perdidas += 2;
        }
        const fim = (f.ini + f.n) % cabe;
        f.buf[fim] = l;
        f.buf[(fim + 1) % cabe] = r;
        f.n += 2;
    }

    /// i16 estéreo a 48 kHz (o que o PipeWire entrega com o formato que pedimos).
    pub fn poe(f: *Fila, pcm: []const i16) void {
        var i: usize = 0;
        while (i + 1 < pcm.len) : (i += 2) f.uma(pcm[i], pcm[i + 1]);
    }

    /// f32 de `ch` canais a `hz` (o que o WASAPI entrega): os dois da frente (mono vira os
    /// dois), e a reamostragem linear para 48 kHz.
    pub fn poeF32(f: *Fila, pcm: []const f32, ch: usize, hz: u32) void {
        if (ch == 0 or hz == 0) return;
        const passo: f64 = @as(f64, @floatFromInt(hz)) / @as(f64, @floatFromInt(taxa));
        var i: usize = 0;
        while (i + ch <= pcm.len) : (i += ch) {
            const l = pcm[i];
            const r = if (ch >= 2) pcm[i + 1] else l;
            if (hz == taxa) {
                f.uma(sat(l), sat(r));
                continue;
            }
            // Entre a amostra anterior e esta, as de 48 kHz que caem aqui.
            while (f.fase <= 1.0) {
                const k: f32 = @floatCast(f.fase);
                f.uma(sat(f.ultima[0] + (l - f.ultima[0]) * k), sat(f.ultima[1] + (r - f.ultima[1]) * k));
                f.fase += passo;
            }
            f.fase -= 1.0;
            f.ultima = .{ l, r };
        }
    }

    /// Um quadro de 20 ms (false: ainda não tem).
    pub fn tira(f: *Fila, out: *[quadro_len]i16) bool {
        if (f.n < quadro_len) return false;
        for (0..quadro_len) |k| out[k] = f.buf[(f.ini + k) % cabe];
        f.ini = (f.ini + quadro_len) % cabe;
        f.n -= quadro_len;
        return true;
    }

    pub fn quadros(f: *const Fila) usize {
        return f.n / quadro_len;
    }
};

fn sat(v: f32) i16 {
    if (!std.math.isFinite(v)) return 0;
    const x = std.math.clamp(v, -1.0, 1.0) * 32767.0;
    return @intFromFloat(@round(std.math.clamp(x, -32768.0, 32767.0)));
}

/// A sequência e o relógio do RTP do som da tela.
pub const Relogio = struct {
    seq: u16,
    ts: u32,
    /// O último quadro de 20 ms teve som (o primeiro depois de um silêncio leva o marcador).
    tocando: bool = false,

    pub const Saida = struct { seq: u16, ts: u32, marker: bool };

    /// Este quadro de 20 ms tem som: a sequência e o relógio dele (e anda).
    pub fn comSom(r: *Relogio) Saida {
        const s: Saida = .{ .seq = r.seq, .ts = r.ts, .marker = !r.tocando };
        r.seq +%= 1;
        r.ts +%= por_quadro;
        r.tocando = true;
        return s;
    }

    /// Este quadro de 20 ms ficou sem som: o relógio anda do mesmo jeito.
    pub fn semSom(r: *Relogio) void {
        r.ts +%= por_quadro;
        r.tocando = false;
    }
};

/// Os 4 bytes da extensão 9 (id 9, um byte de dado: SOUNDSHARE 0x04, e o enchimento),
/// que vão cifrados junto com a carga.
pub const ext_som = [4]u8{ 0x90, 0x04, 0x00, 0x00 };

/// O cabeçalho em claro de um pacote do som da tela: o RTP com a extensão (X), o Opus (120)
/// e o preâmbulo 0xBEDE de uma palavra.
pub fn cabecalho(cab: *[16]u8, s: Relogio.Saida, ssrc: u32) void {
    cab[0] = 0x90;
    cab[1] = 120 | (if (s.marker) @as(u8, 0x80) else 0);
    std.mem.writeInt(u16, cab[2..4], s.seq, .big);
    std.mem.writeInt(u32, cab[4..8], s.ts, .big);
    std.mem.writeInt(u32, cab[8..12], ssrc, .big);
    cab[12] = 0xBE;
    cab[13] = 0xDE;
    std.mem.writeInt(u16, cab[14..16], 1, .big);
}

/// O tom de teste da demonstração: um lá (440 Hz) baixinho, 20 ms por vez, contínuo entre
/// os quadros (`n` amostras já feitas).
pub fn tom(out: []i16, n: u64) void {
    var i: usize = 0;
    while (i + 1 < out.len) : (i += 2) {
        const k: f64 = @floatFromInt(n + i / 2);
        const v: i16 = @intFromFloat(@round(@sin(k * 2.0 * std.math.pi * 440.0 / @as(f64, taxa)) * 2000.0));
        out[i] = v;
        out[i + 1] = v;
    }
}

// --- Testes --------------------------------------------------------------------------

const t = std.testing;

test "som da tela: pedaços de 10 ms viram quadros de 20 ms no ritmo do Opus" {
    var f: Fila = .{};
    var pedaco: [480 * 2]i16 = undefined;
    for (&pedaco, 0..) |*v, i| v.* = @intCast(i % 1000);
    var q: [quadro_len]i16 = undefined;
    var r: Relogio = .{ .seq = 65535, .ts = 4_294_966_000 };
    var saidas: usize = 0;
    var tss: [5]u32 = undefined;
    // 100 ms em pedaços de 10 ms, um tique de 20 ms a cada dois pedaços.
    for (0..10) |k| {
        f.poe(&pedaco);
        if (k % 2 == 1) {
            try t.expect(f.tira(&q));
            const s = r.comSom();
            tss[saidas] = s.ts;
            try t.expectEqual(saidas == 0, s.marker);
            saidas += 1;
        } else try t.expect(!f.tira(&q));
    }
    try t.expectEqual(@as(usize, 5), saidas);
    // O relógio anda 960 por quadro e dá a volta sem quebrar.
    for (1..5) |k| try t.expectEqual(@as(u32, 960), tss[k] -% tss[k - 1]);
    try t.expectEqual(@as(u16, 4), r.seq);
    // As amostras saem na ordem em que entraram.
    try t.expectEqual(@as(i16, 959), q[959]);
    try t.expectEqual(@as(i16, 0), q[960]);
    // Um silêncio de 40 ms: o relógio anda, e o próximo som leva o marcador.
    r.semSom();
    r.semSom();
    const s = r.comSom();
    try t.expect(s.marker);
    try t.expectEqual(tss[4] +% 960 * 3, s.ts);
}

test "som da tela: 300 ms de uma vez ficam só os últimos 100 ms" {
    var f: Fila = .{};
    var muito: [quadro_len * 15]i16 = undefined;
    for (&muito, 0..) |*v, i| v.* = @intCast(i / quadro_len);
    f.poe(&muito);
    try t.expectEqual(@as(usize, 5), f.quadros());
    try t.expectEqual(@as(u64, quadro_len * 10), f.perdidas);
    var q: [quadro_len]i16 = undefined;
    try t.expect(f.tira(&q));
    // O primeiro que sobrou é o 11º quadro (índice 10).
    try t.expectEqual(@as(i16, 10), q[0]);
}

test "som da tela: f32 de outros canais e de 44,1 kHz" {
    var f: Fila = .{};
    // Mono: os dois lados iguais; 1.0 satura sem passar.
    f.poeF32(&.{ 1.0, -1.0, 0.5, std.math.nan(f32) }, 1, 48000);
    try t.expectEqual(@as(usize, 8), f.n);
    try t.expectEqual(@as(i16, 32767), f.buf[0]);
    try t.expectEqual(@as(i16, 32767), f.buf[1]);
    try t.expectEqual(@as(i16, -32767), f.buf[2]);
    try t.expectEqual(@as(i16, 0), f.buf[6]);
    // 5.1: só os da frente.
    f.limpa();
    f.poeF32(&.{ 0.25, -0.25, 0.9, 0.9, 0.9, 0.9 }, 6, 48000);
    try t.expectEqual(@as(usize, 2), f.n);
    try t.expectEqual(@as(i16, -8192), f.buf[1]);
    // 44,1 kHz: 441 amostras viram uns 480 (10 ms).
    f.limpa();
    var x: [441 * 2]f32 = @splat(0.1);
    f.poeF32(&x, 2, 44100);
    try t.expect(f.n / 2 >= 478 and f.n / 2 <= 481);
}

test "som da tela: o cabeçalho com a extensão 9 e o tom de teste" {
    var cab: [16]u8 = undefined;
    cabecalho(&cab, .{ .seq = 0x1234, .ts = 0xAABBCCDD, .marker = true }, 42);
    try t.expectEqualSlices(u8, &.{ 0x90, 0xF8, 0x12, 0x34, 0xAA, 0xBB, 0xCC, 0xDD, 0, 0, 0, 42, 0xBE, 0xDE, 0, 1 }, &cab);
    cabecalho(&cab, .{ .seq = 1, .ts = 2, .marker = false }, 42);
    try t.expectEqual(@as(u8, 120), cab[1]);
    // A extensão: id 9, um byte (len - 1 = 0), SOUNDSHARE na posição de cima.
    try t.expectEqual(@as(u8, 9), ext_som[0] >> 4);
    try t.expectEqual(@as(u8, speaking_som << 1), ext_som[1]);
    var a: [quadro_len]i16 = undefined;
    var b: [quadro_len]i16 = undefined;
    tom(&a, 0);
    tom(&b, por_quadro);
    try t.expect(a[0] == 0 and a[0] == a[1]);
    // Contínuo: a última de um e a primeira do outro estão perto.
    try t.expect(@abs(@as(i32, a[quadro_len - 2]) - b[0]) < 200);
}
