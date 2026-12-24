//! Os últimos segundos da voz de uma pessoa da call, para virar um som da mesa ("Gravar vozes",
//! ui/gravar_voz.zig). Guarda os pacotes Opus como chegaram, e não o som: 30 s dão uns 240 KB.
//! Num anel de tamanho fixo, o mais velho sai sozinho. Só memória, nada vai para o disco daqui.
//! Quem recebe e quem decodifica é net/voz_memoria.zig.
const std = @import("std");

pub const rate = 48_000;
/// O maior som da mesa (core/mesa_som.zig `max_ms`) com uma folga.
pub const max_ms: u32 = 59_500;
/// Uma pausa na fala entra encurtada: "os últimos 15 s" são 15 s de voz.
pub const pausa_max: u32 = rate * 4 / 10;
/// Pacotes de 20 ms: um minuto de fala.
pub const max_pacotes = 3200;
pub const max_bytes = 512 * 1024;

pub const Pacote = struct {
    /// Onde começa, contando tudo o que já passou pelo anel.
    pos: u64 = 0,
    len: u16 = 0,
    /// Quantas amostras ele dá.
    dur: u16 = 0,
    /// O relógio de quem mandou.
    ts: u32 = 0,
    /// Quando chegou aqui.
    ms: i64 = 0,
    /// O volume (0 a 255), para a onda na tela.
    nivel: u8 = 0,
};

pub const Memoria = struct {
    bytes: []u8,
    pacotes: []Pacote,
    ini: usize = 0,
    n: usize = 0,
    /// Quantos bytes já passaram.
    fim: u64 = 0,

    pub fn init(gpa: std.mem.Allocator) !Memoria {
        const b = try gpa.alloc(u8, max_bytes);
        errdefer gpa.free(b);
        return .{ .bytes = b, .pacotes = try gpa.alloc(Pacote, max_pacotes) };
    }

    pub fn deinit(m: *Memoria, gpa: std.mem.Allocator) void {
        gpa.free(m.bytes);
        gpa.free(m.pacotes);
        m.* = undefined;
    }

    pub fn em(m: *const Memoria, i: usize) *const Pacote {
        return &m.pacotes[(m.ini + i) % m.pacotes.len];
    }

    pub fn dados(m: *const Memoria, p: *const Pacote) []const u8 {
        const a: usize = @intCast(p.pos % m.bytes.len);
        return m.bytes[a..][0..p.len];
    }

    pub fn por(m: *Memoria, quadro: []const u8, dur: u16, ts: u32, ms: i64, nivel: u8) void {
        // (O Opus não passa de 1275 bytes por quadro, 6 quadros por pacote.)
        if (quadro.len == 0 or quadro.len > 8000 or dur == 0) return;
        // Cada pacote fica inteiro: o que não cabe até o fim do anel começa no zero.
        const a: usize = @intCast(m.fim % m.bytes.len);
        if (a + quadro.len > m.bytes.len) m.fim += m.bytes.len - a;
        const pos = m.fim;
        m.fim += quadro.len;
        while (m.n > 0 and (m.n == m.pacotes.len or m.fim - m.em(0).pos > m.bytes.len)) {
            m.ini = (m.ini + 1) % m.pacotes.len;
            m.n -= 1;
        }
        @memcpy(m.bytes[@intCast(pos % m.bytes.len)..][0..quadro.len], quadro);
        m.pacotes[(m.ini + m.n) % m.pacotes.len] = .{ .pos = pos, .len = @intCast(quadro.len), .dur = dur, .ts = ts, .ms = ms, .nivel = nivel };
        m.n += 1;
    }

    /// O primeiro pacote dos últimos `ms` de voz.
    pub fn ultimos(m: *const Memoria, ms: u32) usize {
        const alvo = @as(u64, @min(ms, max_ms)) * (rate / 1000);
        var soma: u64 = 0;
        var i = m.n;
        while (i > 0) : (i -= 1) {
            soma += m.em(i - 1).dur;
            if (i < m.n) soma += pausa(m.em(i - 1), m.em(i));
            if (soma > alvo) return i;
        }
        return 0;
    }

    /// O primeiro pacote que chegou de `ms` em diante, sem passar do maior som.
    pub fn desde(m: *const Memoria, ms: i64) usize {
        var i = m.ultimos(max_ms);
        while (i < m.n and m.em(i).ms < ms) i += 1;
        return i;
    }

    /// Quanto som sai dos pacotes de `de` em diante.
    pub fn duracao(m: *const Memoria, de: usize) u32 {
        var soma: u64 = 0;
        var i = de;
        while (i < m.n) : (i += 1) {
            soma += m.em(i).dur;
            if (i > de) soma += pausa(m.em(i - 1), m.em(i));
        }
        return @intCast(soma / (rate / 1000));
    }

    /// A onda dos últimos `ms`, com o mais novo na direita.
    pub fn onda(m: *const Memoria, ms: u32, out: []u8) void {
        @memset(out, 0);
        const total = @as(u64, ms) * (rate / 1000);
        var atras: u64 = 0;
        var i = m.n;
        while (i > 0) : (i -= 1) {
            const p = m.em(i - 1);
            if (i < m.n) atras += pausa(p, m.em(i));
            const novo = atras;
            atras += p.dur;
            if (novo >= total) return;
            // Um pacote pode cobrir mais de uma barra.
            const a = novo * out.len / total;
            const b = @min((atras - 1) * out.len / total, out.len - 1);
            for (@intCast(a)..@as(usize, @intCast(b)) + 1) |k| {
                const o = &out[out.len - 1 - k];
                o.* = @max(o.*, p.nivel);
            }
        }
    }
};

/// O silêncio entre dois pacotes seguidos, em amostras. Fora de ordem (ou outra conexão, com
/// o relógio em outro lugar) não inventa pausa.
pub fn pausa(a: *const Pacote, b: *const Pacote) u32 {
    const dif = b.ts -% a.ts;
    if (dif > std.math.maxInt(i32)) return 0;
    return @min(dif -| a.dur, pausa_max);
}

/// dB (-60 a 0) para a altura da barra.
pub fn nivelDe(db: f32) u8 {
    if (std.math.isNan(db)) return 0;
    return @trunc(std.math.clamp((db + 55) / 50, 0, 1) * 255);
}

/// O cabeçalho de um WAV mono de 16 bits.
pub fn wav(amostras: u32) [44]u8 {
    var h: [44]u8 = undefined;
    const n = amostras * 2;
    @memcpy(h[0..4], "RIFF");
    std.mem.writeInt(u32, h[4..8], 36 + n, .little);
    @memcpy(h[8..16], "WAVEfmt ");
    std.mem.writeInt(u32, h[16..20], 16, .little);
    std.mem.writeInt(u16, h[20..22], 1, .little);
    std.mem.writeInt(u16, h[22..24], 1, .little);
    std.mem.writeInt(u32, h[24..28], rate, .little);
    std.mem.writeInt(u32, h[28..32], rate * 2, .little);
    std.mem.writeInt(u16, h[32..34], 2, .little);
    std.mem.writeInt(u16, h[34..36], 16, .little);
    @memcpy(h[36..40], "data");
    std.mem.writeInt(u32, h[40..44], n, .little);
    return h;
}

const testing = std.testing;

test "voz_memoria: os últimos segundos, com a pausa encurtada" {
    var m = try Memoria.init(testing.allocator);
    defer m.deinit(testing.allocator);
    // 2 s de fala, 10 s calado, 1 s de fala.
    var ts: u32 = 0xffff_0000; // Dá a volta no meio.
    for (0..100) |i| {
        m.por("abc", 960, ts, @intCast(i * 20), 100);
        ts +%= 960;
    }
    ts +%= 480_000;
    for (0..50) |i| {
        m.por("defg", 960, ts, @intCast(12_000 + i * 20), 200);
        ts +%= 960;
    }
    try testing.expectEqual(3400, m.duracao(0));
    try testing.expectEqual(100, m.ultimos(1000));
    try testing.expectEqual(1000, m.duracao(m.ultimos(1000)));
    try testing.expectEqual(0, m.ultimos(30_000));
    try testing.expectEqual(100, m.desde(5000));
    try testing.expectEqual(150, m.desde(99_000));
    try testing.expectEqual(0, m.duracao(150));
    try testing.expectEqualStrings("defg", m.dados(m.em(149)));
    var o: [34]u8 = undefined;
    m.onda(3400, &o);
    try testing.expectEqual(100, o[0]);
    try testing.expectEqual(0, o[22]);
    try testing.expectEqual(200, o[33]);
}

test "voz_memoria: o anel cheio perde só o mais velho, e nenhum pacote sai rasgado" {
    var m = try Memoria.init(testing.allocator);
    defer m.deinit(testing.allocator);
    var prng: std.Random.DefaultPrng = .init(7);
    var q: [1300]u8 = undefined;
    for (0..20_000) |i| {
        const len = prng.random().intRangeAtMost(usize, 1, q.len);
        @memset(q[0..len], @truncate(i));
        m.por(q[0..len], 960, @truncate(i * 960), @intCast(i), 1);
        // O último e o mais velho estão inteiros.
        for ([_]usize{ 0, m.n - 1 }) |k| {
            const p = m.em(k);
            for (m.dados(p)) |b| try testing.expectEqual(@as(u8, @truncate(@as(u64, @intCast(p.ms)))), b);
        }
    }
    try testing.expect(m.n > 300 and m.n <= max_pacotes);
    for (0..10_000) |i| m.por("x", 960, @truncate(i * 960), 0, 1);
    try testing.expectEqual(max_pacotes, m.n);
    try testing.expect(m.duracao(m.ultimos(max_ms)) <= max_ms);
}

test "voz_memoria: relógio torto e pacote impossível" {
    var m = try Memoria.init(testing.allocator);
    defer m.deinit(testing.allocator);
    m.por("", 960, 0, 0, 0);
    m.por("a", 0, 0, 0, 0);
    try testing.expectEqual(0, m.n);
    try testing.expectEqual(0, m.ultimos(5000));
    m.por("a", 960, 5000, 0, 0);
    m.por("b", 960, 100, 0, 0);
    try testing.expectEqual(40, m.duracao(0));
    try testing.expectEqual(0, nivelDe(-90));
    try testing.expectEqual(255, nivelDe(3));
    try testing.expectEqual(48, wav(2).len + 4);
}
