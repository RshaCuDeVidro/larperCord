//! O que cada som da mesa ganha antes de tocar: igualar o volume, a velocidade sem mudar o
//! tom (e o tom sem mudar a velocidade), um efeito, e o começo e o fim suaves. Só contas
//! sobre o PCM (testado em `zig build test`).
//!
//! Tudo roda na thread que decodifica (net/voz_audio.zig `decodeBoard`), uma vez, sobre o
//! trecho que vai tocar: a thread de voz e a que alimenta a saída recebem o som pronto e só
//! somam. Por isso um eco ou uma mudança de tom não pesam na call, por mais longo que o som
//! seja, e o que está no editor vale a partir da próxima vez que o som toca. (A velocidade
//! da mesa inteira continua no mixer, na hora: core/mesa_som.zig `Mixer.rate`.)
const std = @import("std");
const arq = @import("som_arquivo.zig");

const rate: f32 = 48_000;

/// Um efeito por som. Os nomes de `kdl` vão para o settings.kdl: não mudam.
pub const Efeito = enum(u8) {
    nenhum,
    eco,
    caverna,
    grave,
    radio,
    robo,
    reverso,

    pub fn kdl(e: Efeito) []const u8 {
        return switch (e) {
            .nenhum => "none",
            .eco => "echo",
            .caverna => "cave",
            .grave => "bass",
            .radio => "radio",
            .robo => "robot",
            .reverso => "reverse",
        };
    }

    pub fn deKdl(s: []const u8) ?Efeito {
        for (std.enums.values(Efeito)) |e| if (std.mem.eql(u8, e.kdl(), s)) return e;
        return null;
    }

    /// Quanto o efeito ainda soa depois do fim do som, em ms.
    pub fn caudaMs(e: Efeito) u32 {
        return switch (e) {
            .eco => 1400,
            .caverna => 1600,
            else => 0,
        };
    }
};

pub const vel_min: u16 = 50;
pub const vel_max: u16 = 200;
pub const tom_max: i8 = 12;
pub const fade_max: u16 = 5000;

pub const Ajustes = struct {
    /// Leva o som para o mesmo volume dos outros (o do arquivo varia muito).
    igualar: bool = false,
    /// A velocidade em % (o tom fica).
    vel: u16 = 100,
    /// O tom em semitons (a duração fica).
    tom: i8 = 0,
    efeito: Efeito = .nenhum,
    fade_in_ms: u16 = 0,
    fade_out_ms: u16 = 0,

    pub fn neutro(a: Ajustes) bool {
        return std.meta.eql(a, .{});
    }
};

/// Quanto `ms` de arquivo duram tocando com os ajustes, com a cauda do efeito.
pub fn duracaoMs(ms: u32, a: Ajustes) u32 {
    if (ms == 0) return 0;
    const v: u64 = std.math.clamp(a.vel, vel_min, vel_max);
    return @intCast((@as(u64, ms) * 100 + v / 2) / v + a.efeito.caudaMs());
}

/// Onde, no trecho do arquivo (0 a 1), está um som que já tocou `k` (0 a 1) do que o mixer
/// recebeu: tira a cauda do efeito, e o reverso anda do fim para o começo.
pub fn posicaoNoTrecho(k: f32, ms: u32, a: Ajustes) f32 {
    const total: f32 = @floatFromInt(duracaoMs(ms, a));
    const corpo = total - @as(f32, @floatFromInt(a.efeito.caudaMs()));
    if (corpo <= 0) return 0;
    const p = std.math.clamp(k * total / corpo, 0, 1);
    return if (a.efeito == .reverso) 1 - p else p;
}

/// O som com os ajustes. `pcm` é 48 kHz estéreo intercalado e do `gpa`: com sucesso ele é
/// solto (ou é o próprio que volta); num erro continua de quem chamou.
pub fn processar(gpa: std.mem.Allocator, pcm: []i16, a: Ajustes) error{OutOfMemory}![]i16 {
    if (a.neutro() or pcm.len < 2) return pcm;
    var atual = pcm;
    errdefer if (atual.ptr != pcm.ptr) gpa.free(atual);
    if (a.igualar) aplicarGanho(atual, ganhoIgual(atual));
    if (a.efeito == .reverso) inverter(atual);
    const vel = std.math.clamp(a.vel, vel_min, vel_max);
    const tom = std.math.clamp(a.tom, -tom_max, tom_max);
    if (vel != 100 or tom != 0) {
        const n = atual.len / 2;
        const alvo: usize = @max(n * 100 / vel, 1);
        if (tom != 0) {
            // Lido mais depressa (mais agudo e mais curto) ou mais devagar; a duração volta
            // logo abaixo.
            const r = std.math.pow(f64, 2, @as(f64, @floatFromInt(tom)) / 12);
            const taxa: u32 = @intFromFloat(@round(48_000 * r));
            const lido = try gpa.alloc(i16, arq.outFrames(n, taxa) * 2);
            const src: Fonte = .{ .pcm = atual };
            arq.resample(&src, n, taxa, lido);
            trocar(gpa, pcm, &atual, lido);
        }
        trocar(gpa, pcm, &atual, try esticar(gpa, atual, alvo));
    }
    switch (a.efeito) {
        .nenhum, .reverso => {},
        .eco => trocar(gpa, pcm, &atual, try eco(gpa, atual)),
        .caverna => trocar(gpa, pcm, &atual, try caverna(gpa, atual)),
        .grave => grave(atual),
        .radio => radio(atual),
        .robo => robo(atual),
    }
    fades(atual, a.fade_in_ms, a.fade_out_ms);
    if (atual.ptr != pcm.ptr) gpa.free(pcm);
    return atual;
}

/// `atual` passa a ser `novo`; o do meio do caminho sai (o de quem chamou, não).
fn trocar(gpa: std.mem.Allocator, original: []i16, atual: *[]i16, novo: []i16) void {
    if (atual.ptr != original.ptr) gpa.free(atual.*);
    atual.* = novo;
}

const Fonte = struct {
    pcm: []const i16,
    pub fn stereo(f: *const Fonte, i: usize) [2]f32 {
        return .{ @as(f32, @floatFromInt(f.pcm[i * 2])) / 32767, @as(f32, @floatFromInt(f.pcm[i * 2 + 1])) / 32767 };
    }
};

fn presa(v: f32) i16 {
    // O mesmo joelho do mixer: até 75% da escala passa igual, acima dobra sem estourar.
    const joelho: f32 = 24_576;
    const folga: f32 = 32_767 - joelho;
    const m = @abs(v);
    if (m <= joelho) return @intFromFloat(@round(v));
    const y = joelho + folga * std.math.tanh((m - joelho) / folga);
    return @intFromFloat(std.math.clamp(@round(if (v < 0) -y else y), -32_767, 32_767));
}

// --- Igualar ---------------------------------------------------------------------------

/// O nível (RMS) para onde vai um som igualado: por volta de -17 dB, o de uma voz normal.
const alvo_rms: f32 = 4600;

/// O ganho que leva o som ao nível de sempre. O nível é o dos pedaços de 50 ms que soam: o
/// silêncio do começo e do fim (e as pausas) não puxa a média para baixo. Nunca passa de
/// 12 dB, nem empurra o pico mais de 4 dB além da escala (o limitador segura o resto).
pub fn ganhoIgual(pcm: []const i16) f32 {
    const bloco = 2400 * 2;
    var pico: f32 = 0;
    for (pcm) |x| pico = @max(pico, @abs(@as(f32, @floatFromInt(x))));
    if (pico < 60) return 1;
    var maior: f64 = 0;
    var i: usize = 0;
    while (i < pcm.len) : (i += bloco) maior = @max(maior, energia(pcm[i..@min(i + bloco, pcm.len)]));
    // Entram na média os pedaços a até 20 dB do mais alto.
    const porta = maior / 100;
    var soma: f64 = 0;
    var n: f64 = 0;
    i = 0;
    while (i < pcm.len) : (i += bloco) {
        const e = energia(pcm[i..@min(i + bloco, pcm.len)]);
        if (e < porta) continue;
        soma += e;
        n += 1;
    }
    if (n == 0 or soma <= 0) return 1;
    const rms: f32 = @floatCast(@sqrt(soma / n));
    return std.math.clamp(@min(alvo_rms / rms, 32_767 * 1.6 / pico), 0.05, 4);
}

fn energia(pcm: []const i16) f64 {
    var s: f64 = 0;
    for (pcm) |x| {
        const v: f64 = @floatFromInt(x);
        s += v * v;
    }
    return if (pcm.len == 0) 0 else s / @as(f64, @floatFromInt(pcm.len));
}

fn aplicarGanho(pcm: []i16, g: f32) void {
    if (@abs(g - 1) < 0.001) return;
    for (pcm) |*x| x.* = presa(@as(f32, @floatFromInt(x.*)) * g);
}

fn inverter(pcm: []i16) void {
    const n = pcm.len / 2;
    for (0..n / 2) |i| {
        const j = n - 1 - i;
        std.mem.swap(i16, &pcm[i * 2], &pcm[j * 2]);
        std.mem.swap(i16, &pcm[i * 2 + 1], &pcm[j * 2 + 1]);
    }
}

/// O começo e o fim suaves. Os dois juntos nunca passam do som: num som curto cada um
/// encolhe na mesma proporção.
fn fades(pcm: []i16, ini_ms: u16, fim_ms: u16) void {
    const n = pcm.len / 2;
    var a: usize = @as(usize, @min(ini_ms, fade_max)) * 48;
    var b: usize = @as(usize, @min(fim_ms, fade_max)) * 48;
    if (a + b > n and a + b > 0) {
        const s = a + b;
        a = a * n / s;
        b = b * n / s;
    }
    for (0..a) |i| escalar(pcm, i, @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(a)));
    for (0..b) |i| escalar(pcm, n - 1 - i, @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(b)));
}

fn escalar(pcm: []i16, quadro: usize, k: f32) void {
    for (pcm[quadro * 2 ..][0..2]) |*x| x.* = @intFromFloat(@round(@as(f32, @floatFromInt(x.*)) * k));
}

// --- Velocidade sem mudar o tom -----------------------------------------------------------

/// Pedaços de 40 ms somados pela metade, cada um tirado do lugar que melhor continua o
/// anterior (até 10 ms para cada lado): a duração muda e a onda não pula.
const jan = 1920;
const meio = jan / 2;
const busca = 480;

/// `pcm` com `alvo` quadros, no mesmo tom.
fn esticar(gpa: std.mem.Allocator, pcm: []const i16, alvo: usize) error{OutOfMemory}![]i16 {
    const n = pcm.len / 2;
    const out = try gpa.alloc(i16, alvo * 2);
    errdefer gpa.free(out);
    // Do mesmo tamanho, ou curto demais para juntar pedaços: direto (o resto é silêncio).
    if (n == alvo or n < jan * 2) {
        const src: Fonte = .{ .pcm = pcm };
        const taxa: u32 = @intCast(std.math.clamp(@as(u64, n) * 48_000 / alvo, 1, 1 << 24));
        arq.resample(&src, n, taxa, out);
        return out;
    }
    // Só o lado esquerdo mais o direito, para comparar.
    const mono = try gpa.alloc(f32, n);
    defer gpa.free(mono);
    for (mono, 0..) |*m, i| m.* = @as(f32, @floatFromInt(pcm[i * 2])) + @as(f32, @floatFromInt(pcm[i * 2 + 1]));
    const passo = @as(f64, @floatFromInt(n)) / @as(f64, @floatFromInt(alvo));
    // A primeira metade: o começo do som como ele é.
    var de: usize = 0;
    var k: usize = 0;
    while (k * meio < alvo) : (k += 1) {
        const o = k * meio;
        const ideal: usize = @min(@as(usize, @intFromFloat(@as(f64, @floatFromInt(o)) * passo)), n - 1);
        const novo = if (k == 0) 0 else melhorLugar(mono, de + meio, ideal);
        for (0..@min(meio, alvo - o)) |i| {
            // Meio cosseno: o pedaço que sai mais o que entra somam sempre 1.
            const w: f32 = if (k == 0) 1 else 0.5 - 0.5 * @cos(std.math.pi * @as(f32, @floatFromInt(i)) / meio);
            for (0..2) |ch| {
                const entra = amostra(pcm, novo + i, ch);
                const sai = if (k == 0) 0 else amostra(pcm, de + meio + i, ch);
                out[(o + i) * 2 + ch] = presa(entra * w + sai * (1 - w));
            }
        }
        de = novo;
    }
    return out;
}

fn amostra(pcm: []const i16, quadro: usize, ch: usize) f32 {
    const i = quadro * 2 + ch;
    return if (i < pcm.len) @floatFromInt(pcm[i]) else 0;
}

/// Perto de `ideal`, o começo cujo pedaço mais se parece com o que viria depois do anterior
/// (`natural`): primeiro de 8 em 8 quadros, depois um a um em volta do melhor.
fn melhorLugar(mono: []const f32, natural: usize, ideal: usize) usize {
    if (natural + meio > mono.len or ideal + meio > mono.len) return ideal;
    const lo = ideal -| busca;
    const hi = @min(ideal + busca, mono.len - meio);
    var melhor = ideal;
    var nota: f32 = -std.math.inf(f32);
    var p = lo;
    while (p <= hi) : (p += 8) {
        const x = parecido(mono, natural, p, 8);
        if (x > nota) {
            nota = x;
            melhor = p;
        }
    }
    const centro = melhor;
    nota = -std.math.inf(f32);
    p = @max(centro -| 7, lo);
    while (p <= @min(centro + 7, hi)) : (p += 1) {
        const x = parecido(mono, natural, p, 3);
        if (x > nota) {
            nota = x;
            melhor = p;
        }
    }
    return melhor;
}

fn parecido(mono: []const f32, a: usize, b: usize, salto: usize) f32 {
    var s: f32 = 0;
    var e: f32 = 1;
    var i: usize = 0;
    while (i < meio) : (i += salto) {
        s += mono[a + i] * mono[b + i];
        e += mono[b + i] * mono[b + i];
    }
    return s / @sqrt(e);
}

// --- Efeitos ------------------------------------------------------------------------------

fn comCauda(gpa: std.mem.Allocator, pcm: []const i16, e: Efeito) error{OutOfMemory}![]i16 {
    const out = try gpa.alloc(i16, pcm.len + @as(usize, e.caudaMs()) * 48 * 2);
    @memcpy(out[0..pcm.len], pcm);
    @memset(out[pcm.len..], 0);
    return out;
}

/// O fim da cauda some aos poucos (cortada no meio, ela estalaria).
fn sumirCauda(out: []i16, e: Efeito) void {
    const q = @as(usize, e.caudaMs()) * 48 / 4;
    const n = out.len / 2;
    for (0..@min(q, n)) |i| escalar(out, n - 1 - i, @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(q)));
}

fn eco(gpa: std.mem.Allocator, pcm: []const i16) error{OutOfMemory}![]i16 {
    const out = try comCauda(gpa, pcm, .eco);
    const atraso = 270 * 48 * 2;
    var i: usize = atraso;
    while (i < out.len) : (i += 1) out[i] = presa(@as(f32, @floatFromInt(out[i])) + @as(f32, @floatFromInt(out[i - atraso])) * 0.42);
    sumirCauda(out, .eco);
    return out;
}

/// Uma sala grande: quatro ecos curtos em paralelo (com os agudos sumindo antes) e dois que
/// só espalham, por lado; o direito um pouco mais longo que o esquerdo, para abrir o som.
fn caverna(gpa: std.mem.Allocator, pcm: []const i16) error{OutOfMemory}![]i16 {
    const pentes = [_]usize{ 1687, 1789, 1931, 2053 };
    const passa = [_]usize{ 605, 241 };
    const maximo = 2200;
    const linhas = try gpa.alloc(f32, (pentes.len + passa.len) * maximo);
    defer gpa.free(linhas);
    const out = try comCauda(gpa, pcm, .caverna);
    const n = out.len / 2;
    for (0..2) |ch| {
        @memset(linhas, 0);
        var baixo: [pentes.len]f32 = @splat(0);
        const mais: usize = ch * 23;
        for (0..n) |q| {
            const seco: f32 = @floatFromInt(out[q * 2 + ch]);
            var soma: f32 = 0;
            for (pentes, 0..) |tam, k| {
                const l = linhas[k * maximo ..][0 .. tam + mais];
                const p = q % l.len;
                const y = l[p];
                baixo[k] = y * 0.72 + baixo[k] * 0.28;
                l[p] = seco + baixo[k] * 0.84;
                soma += y;
            }
            var m = soma * 0.25;
            for (passa, 0..) |tam, k| {
                const l = linhas[(pentes.len + k) * maximo ..][0 .. tam + mais];
                const p = q % l.len;
                const y = l[p];
                l[p] = m + y * 0.5;
                m = y - m * 0.5;
            }
            out[q * 2 + ch] = presa(seco * 0.8 + m * 0.75);
        }
    }
    sumirCauda(out, .caverna);
    return out;
}

/// Um filtro de segunda ordem (as contas de sempre do "Audio EQ Cookbook").
const Filtro = struct {
    b0: f32,
    b1: f32,
    b2: f32,
    a1: f32,
    a2: f32,
    z1: f32 = 0,
    z2: f32 = 0,

    fn de(b0: f32, b1: f32, b2: f32, a0: f32, a1: f32, a2: f32) Filtro {
        return .{ .b0 = b0 / a0, .b1 = b1 / a0, .b2 = b2 / a0, .a1 = a1 / a0, .a2 = a2 / a0 };
    }

    fn passaAltas(hz: f32) Filtro {
        const w = std.math.tau * hz / rate;
        const cs = @cos(w);
        const al = @sin(w) / (2 * 0.7071);
        return de((1 + cs) / 2, -(1 + cs), (1 + cs) / 2, 1 + al, -2 * cs, 1 - al);
    }

    fn passaBaixas(hz: f32) Filtro {
        const w = std.math.tau * hz / rate;
        const cs = @cos(w);
        const al = @sin(w) / (2 * 0.7071);
        return de((1 - cs) / 2, 1 - cs, (1 - cs) / 2, 1 + al, -2 * cs, 1 - al);
    }

    fn prateleiraGrave(hz: f32, db: f32) Filtro {
        const aa = std.math.pow(f32, 10, db / 40);
        const w = std.math.tau * hz / rate;
        const cs = @cos(w);
        const s = 2 * @sqrt(aa) * @sin(w) / 2 * @sqrt(2.0);
        return de(aa * ((aa + 1) - (aa - 1) * cs + s), 2 * aa * ((aa - 1) - (aa + 1) * cs), aa * ((aa + 1) - (aa - 1) * cs - s), (aa + 1) + (aa - 1) * cs + s, -2 * ((aa - 1) + (aa + 1) * cs), (aa + 1) + (aa - 1) * cs - s);
    }

    fn passo(f: *Filtro, x: f32) f32 {
        const y = f.b0 * x + f.z1;
        f.z1 = f.b1 * x - f.a1 * y + f.z2;
        f.z2 = f.b2 * x - f.a2 * y;
        return y;
    }
};

fn grave(pcm: []i16) void {
    for (0..2) |ch| {
        var f = Filtro.prateleiraGrave(140, 11);
        var i = ch;
        while (i < pcm.len) : (i += 2) pcm[i] = presa(f.passo(@floatFromInt(pcm[i])) * 0.85);
    }
}

/// Um radinho: só o meio da voz e um pouco de distorção, igual nos dois lados.
fn radio(pcm: []i16) void {
    var a = Filtro.passaAltas(420);
    var a2 = Filtro.passaAltas(420);
    var b = Filtro.passaBaixas(3000);
    var b2 = Filtro.passaBaixas(3000);
    var i: usize = 0;
    while (i + 1 < pcm.len) : (i += 2) {
        const m = (@as(f32, @floatFromInt(pcm[i])) + @as(f32, @floatFromInt(pcm[i + 1]))) / 2;
        const y = b2.passo(b.passo(a2.passo(a.passo(m)))) / 32_767;
        const z = presa(std.math.tanh(y * 3.2) * 17_000);
        pcm[i] = z;
        pcm[i + 1] = z;
    }
}

/// Voz de robô: o som vezes uma onda grave, com um pouco do som limpo para dar para entender.
fn robo(pcm: []i16) void {
    var i: usize = 0;
    while (i + 1 < pcm.len) : (i += 2) {
        // 62 Hz dá um número inteiro de voltas em 24 000 quadros: a conta não perde precisão
        // num som longo.
        const q: f32 = @floatFromInt((i / 2) % 24_000);
        const m = @sin(std.math.tau * 62 * q / rate);
        const k = 0.25 + 1.15 * m;
        pcm[i] = presa(@as(f32, @floatFromInt(pcm[i])) * k);
        pcm[i + 1] = presa(@as(f32, @floatFromInt(pcm[i + 1])) * k);
    }
}

// --- Testes ------------------------------------------------------------------------------

const t = std.testing;

fn seno(gpa: std.mem.Allocator, hz: f32, quadros: usize, amp: f32) ![]i16 {
    const p = try gpa.alloc(i16, quadros * 2);
    for (0..quadros) |i| {
        const v: i16 = @intFromFloat(amp * @sin(std.math.tau * hz * @as(f32, @floatFromInt(i % 48_000)) / rate));
        p[i * 2] = v;
        p[i * 2 + 1] = v;
    }
    return p;
}

/// A frequência pelo número de vezes que a onda cruza o zero, no miolo do som.
fn freq(pcm: []const i16) f32 {
    const n = pcm.len / 2;
    const a = n / 5;
    const b = n - n / 5;
    var z: f32 = 0;
    for (a + 1..b) |i| {
        if ((pcm[(i - 1) * 2] < 0) != (pcm[i * 2] < 0)) z += 1;
    }
    return z / 2 / (@as(f32, @floatFromInt(b - a)) / rate);
}

fn rmsDe(pcm: []const i16) f32 {
    return @floatCast(@sqrt(energia(pcm)));
}

test "mesa efeitos: sem ajuste nenhum, o som volta como é, sem cópia" {
    const gpa = t.allocator;
    const p = try seno(gpa, 440, 4800, 9000);
    defer gpa.free(p);
    const o = try processar(gpa, p, .{});
    try t.expectEqual(p.ptr, o.ptr);
}

test "mesa efeitos: a velocidade muda a duração e não o tom; o tom muda sem mudar a duração" {
    const gpa = t.allocator;
    for ([_]struct { a: Ajustes, quadros: usize, hz: f32 }{
        .{ .a = .{ .vel = 200 }, .quadros = 24_000, .hz = 440 },
        .{ .a = .{ .vel = 50 }, .quadros = 96_000, .hz = 440 },
        .{ .a = .{ .vel = 130 }, .quadros = 36_923, .hz = 440 },
        .{ .a = .{ .tom = 12 }, .quadros = 48_000, .hz = 880 },
        .{ .a = .{ .tom = -12 }, .quadros = 48_000, .hz = 220 },
        .{ .a = .{ .tom = 7, .vel = 150 }, .quadros = 32_000, .hz = 659.3 },
    }) |x| {
        const o = try processar(gpa, try seno(gpa, 440, 48_000, 9000), x.a);
        defer gpa.free(o);
        try t.expectEqual(x.quadros * 2, o.len);
        try t.expectApproxEqRel(x.hz, freq(o), 0.02);
        // Os pedaços se juntam em fase: o volume do miolo não cai.
        const m = o[o.len / 4 & ~@as(usize, 1) .. o.len / 2 & ~@as(usize, 1)];
        try t.expect(rmsDe(m) > @as(f32, 9000) / @sqrt(2.0) * 0.85);
        // E a onda não pula: um degrau maior que o da nota mais aguda seria um estalo.
        var degrau: i32 = 0;
        for (2..o.len / 2 - 2) |i| degrau = @max(degrau, @as(i32, @intCast(@abs(@as(i32, o[i * 2]) - o[(i - 1) * 2]))));
        try t.expect(@as(f32, @floatFromInt(degrau)) < 9000 * std.math.tau * x.hz / rate * 1.8);
    }
}

test "mesa efeitos: um som curtinho e o silêncio passam por tudo sem quebrar" {
    const gpa = t.allocator;
    for (std.enums.values(Efeito)) |e| for ([_]usize{ 1, 2, 47, 1919, 5000 }) |n| {
        const zero = try gpa.alloc(i16, n * 2);
        @memset(zero, 0);
        const a: Ajustes = .{ .igualar = true, .vel = 73, .tom = -5, .efeito = e, .fade_in_ms = 5000, .fade_out_ms = 5000 };
        const o = try processar(gpa, zero, a);
        defer gpa.free(o);
        for (o) |x| try t.expectEqual(@as(i16, 0), x);
        // O mesmo tamanho com um som no máximo: nada estoura (o teste roda com as conferências).
        const alto = try gpa.alloc(i16, n * 2);
        for (alto, 0..) |*x, i| x.* = if (i % 90 < 45) 32767 else -32768;
        const o2 = try processar(gpa, alto, a);
        defer gpa.free(o2);
    };
}

test "mesa efeitos: sem memória no meio do caminho, o som continua de quem chamou" {
    const a: Ajustes = .{ .vel = 150, .tom = 3, .efeito = .caverna };
    var falha: usize = 0;
    while (falha < 12) : (falha += 1) {
        var fa = t.FailingAllocator.init(t.allocator, .{ .fail_index = falha });
        const p = try seno(t.allocator, 300, 9600, 5000);
        const o = processar(fa.allocator(), p, a) catch {
            t.allocator.free(p);
            continue;
        };
        t.allocator.free(o);
        try t.expect(falha >= 5);
        break;
    } else return error.NuncaTerminou;
}

test "mesa efeitos: igualar leva um som baixo e um alto para o mesmo volume, sem contar o silêncio" {
    const gpa = t.allocator;
    const baixo = try processar(gpa, try seno(gpa, 440, 48_000, 2500), .{ .igualar = true });
    defer gpa.free(baixo);
    const alto = try processar(gpa, try seno(gpa, 440, 48_000, 30_000), .{ .igualar = true });
    defer gpa.free(alto);
    try t.expectApproxEqRel(alvo_rms, rmsDe(baixo), 0.03);
    try t.expectApproxEqRel(alvo_rms, rmsDe(alto), 0.03);
    // Meio segundo de som e dois e meio de silêncio: o ganho é o do som.
    const com_pausa = try gpa.alloc(i16, 144_000 * 2);
    defer gpa.free(com_pausa);
    @memset(com_pausa, 0);
    const s = try seno(gpa, 440, 24_000, 2500);
    defer gpa.free(s);
    @memcpy(com_pausa[0..s.len], s);
    try t.expectApproxEqRel(ganhoIgual(s), ganhoIgual(com_pausa), 0.02);
    // Chiado quase mudo não vira barulho: no máximo 4 vezes.
    const chiado = try seno(gpa, 440, 4800, 80);
    defer gpa.free(chiado);
    try t.expect(ganhoIgual(chiado) <= 4);
}

test "mesa efeitos: o começo e o fim suaves, e num som curto os dois cabem" {
    const gpa = t.allocator;
    const p = try gpa.alloc(i16, 48_000 * 2);
    @memset(p, 10_000);
    const o = try processar(gpa, p, .{ .fade_in_ms = 200, .fade_out_ms = 400 });
    defer gpa.free(o);
    try t.expectEqual(@as(i16, 0), o[0]);
    try t.expectApproxEqAbs(@as(f32, 5000), @as(f32, @floatFromInt(o[4800 * 2])), 5);
    try t.expectEqual(@as(i16, 10_000), o[20_000 * 2]);
    try t.expectApproxEqAbs(@as(f32, 5000), @as(f32, @floatFromInt(o[(48_000 - 9600) * 2])), 5);
    try t.expectEqual(@as(i16, 0), o[o.len - 1]);
    const c = try gpa.alloc(i16, 4800 * 2);
    @memset(c, 10_000);
    const oc = try processar(gpa, c, .{ .fade_in_ms = 300, .fade_out_ms = 100 });
    defer gpa.free(oc);
    // 100 ms de som para 400 de suavização: 75 entrando e 25 saindo, cheio no encontro.
    try t.expect(oc[3590 * 2] > 9900);
    try t.expectEqual(@as(i16, 0), oc[oc.len - 1]);
}

test "mesa efeitos: o reverso é o fim primeiro; eco e caverna deixam cauda e somem no fim" {
    const gpa = t.allocator;
    const p = try gpa.alloc(i16, 5 * 2);
    for (p, 0..) |*x, i| x.* = @intCast(i);
    const r = try processar(gpa, p, .{ .efeito = .reverso });
    defer gpa.free(r);
    try t.expectEqualSlices(i16, &.{ 8, 9, 6, 7, 4, 5, 2, 3, 0, 1 }, r);
    for ([_]Efeito{ .eco, .caverna }) |e| {
        const o = try processar(gpa, try seno(gpa, 440, 9600, 12_000), .{ .efeito = e });
        defer gpa.free(o);
        try t.expectEqual((9600 + @as(usize, e.caudaMs()) * 48) * 2, o.len);
        // Depois do fim do som ainda se ouve algo, e o último instante é silêncio.
        try t.expect(rmsDe(o[13_000 * 2 .. 22_000 * 2]) > 300);
        try t.expect(rmsDe(o[o.len - 960 ..]) < 60);
    }
}

test "mesa efeitos: o grave sobe os graves, o rádio só deixa o meio passar" {
    const gpa = t.allocator;
    const Medida = struct {
        fn f(hz: f32, e: Efeito) !f32 {
            const o = try processar(t.allocator, try seno(t.allocator, hz, 24_000, 4000), .{ .efeito = e });
            defer t.allocator.free(o);
            return rmsDe(o[8000..]) / (@as(f32, 4000) / @sqrt(2.0));
        }
    };
    _ = gpa;
    try t.expect(try Medida.f(60, .grave) > 2);
    try t.expectApproxEqAbs(@as(f32, 0.85), try Medida.f(3000, .grave), 0.08);
    const meio_radio = try Medida.f(1200, .radio);
    try t.expect(try Medida.f(80, .radio) < meio_radio * 0.05);
    try t.expect(try Medida.f(12_000, .radio) < meio_radio * 0.05);
}

test "mesa efeitos: a duração com os ajustes, onde está no arquivo e os nomes do settings.kdl" {
    try t.expectEqual(@as(u32, 5000), duracaoMs(10_000, .{ .vel = 200 }));
    try t.expectEqual(@as(u32, 11_400), duracaoMs(10_000, .{ .efeito = .eco }));
    try t.expectEqual(@as(u32, 0), duracaoMs(0, .{ .efeito = .eco }));
    try t.expectApproxEqAbs(@as(f32, 0.5), posicaoNoTrecho(0.5, 4000, .{ .vel = 80 }), 0.001);
    try t.expectApproxEqAbs(@as(f32, 0.75), posicaoNoTrecho(0.25, 4000, .{ .efeito = .reverso }), 0.001);
    // Na cauda do eco, o arquivo já acabou.
    try t.expectEqual(@as(f32, 1), posicaoNoTrecho(0.9, 1400, .{ .efeito = .eco }));
    for (std.enums.values(Efeito)) |e| try t.expectEqual(e, Efeito.deKdl(e.kdl()).?);
    try t.expect(Efeito.deKdl("xyz") == null);
}
