//! O estúdio da mesa de som (o modo avançado, ui/estudio.zig): os sons da mesa em faixas numa
//! linha do tempo. Aqui ficam o projeto (faixas e clipes), as edições com desfazer e a mixagem
//! final. Nada depende de janela nem de áudio aberto.
//!
//! Um clipe aponta para um som da mesa pelo lugar fixo dele e diz que pedaço toca e onde. O som
//! original nunca muda.
const std = @import("std");
const efeitos = @import("mesa_efeitos.zig");
const mesa = @import("mesa_som.zig");

pub const max_faixas = 8;
pub const max_clipes = 64;
/// O maior som da mesa: o que sai daqui vira um.
pub const max_ms = mesa.max_ms;
/// O menor pedaço que um corte deixa.
pub const min_ms: u32 = 50;

pub const Clipe = struct {
    som: u8 = 0,
    faixa: u8 = 0,
    /// Onde começa na linha do tempo.
    pos: u32 = 0,
    /// O pedaço do som que toca.
    de: u32 = 0,
    ate: u32 = 0,

    pub fn dur(k: *const Clipe) u32 {
        return k.ate - k.de;
    }
    pub fn fim(k: *const Clipe) u32 {
        return k.pos + k.dur();
    }
};

pub const Faixa = struct {
    /// 0 a 200%.
    vol: u8 = 100,
    /// -100 (esquerda) a 100 (direita).
    pan: i8 = 0,
    mudo: bool = false,
    solo: bool = false,
    efeito: efeitos.Efeito = .nenhum,
};

pub const Projeto = struct {
    faixas: [max_faixas]Faixa = @splat(.{}),
    clipes: [max_clipes]Clipe = undefined,
    n: usize = 0,

    pub fn lista(p: *const Projeto) []const Clipe {
        return p.clipes[0..p.n];
    }

    pub fn dur(p: *const Projeto) u32 {
        var m: u32 = 0;
        for (p.lista()) |*k| m = @max(m, k.fim());
        return m;
    }

    /// Com alguma faixa em solo, só as em solo tocam.
    pub fn ouve(p: *const Projeto, f: usize) bool {
        if (p.faixas[f].mudo) return false;
        for (&p.faixas) |*x| if (x.solo) return p.faixas[f].solo;
        return true;
    }

    /// Põe um som inteiro (de `ms`) na faixa. O que passa do teto é cortado; sem lugar, null.
    pub fn por(p: *Projeto, som: u8, ms: u32, faixa: u8, pos: u32) ?usize {
        if (p.n == max_clipes or faixa >= max_faixas or ms < min_ms or pos > max_ms - min_ms) return null;
        p.clipes[p.n] = .{ .som = som, .faixa = faixa, .pos = pos, .de = 0, .ate = @min(ms, max_ms - pos) };
        p.n += 1;
        return p.n - 1;
    }

    pub fn tirar(p: *Projeto, i: usize) void {
        if (i >= p.n) return;
        std.mem.copyForwards(Clipe, p.clipes[i .. p.n - 1], p.clipes[i + 1 .. p.n]);
        p.n -= 1;
    }

    /// O som `som` saiu da mesa: os clipes dele também.
    pub fn tirarSom(p: *Projeto, som: u8) void {
        var i = p.n;
        while (i > 0) {
            i -= 1;
            if (p.clipes[i].som == som) p.tirar(i);
        }
    }

    pub fn mover(p: *Projeto, i: usize, faixa: usize, pos: i64) void {
        if (i >= p.n) return;
        const k = &p.clipes[i];
        k.faixa = @intCast(@min(faixa, max_faixas - 1));
        k.pos = @intCast(std.math.clamp(pos, 0, max_ms - k.dur()));
    }

    /// Puxar o começo: o som não anda, só aparece mais ou menos dele.
    pub fn puxarInicio(p: *Projeto, i: usize, pos: i64) void {
        if (i >= p.n) return;
        const k = &p.clipes[i];
        const menor = @as(i64, k.pos) - @min(k.pos, k.de);
        const nova: u32 = @intCast(std.math.clamp(pos, menor, @as(i64, k.fim()) - min_ms));
        k.de = k.de + nova - k.pos;
        k.pos = nova;
    }

    /// Puxar o fim, até o som acabar (`ms`).
    pub fn puxarFim(p: *Projeto, i: usize, fim: i64, ms: u32) void {
        if (i >= p.n) return;
        const k = &p.clipes[i];
        const maior = @min(@as(i64, k.pos) + @max(ms, k.ate) - k.de, max_ms);
        k.ate = k.de + @as(u32, @intCast(std.math.clamp(fim, @as(i64, k.pos) + min_ms, maior))) - k.pos;
    }

    /// Divide o clipe em `em` (na linha do tempo). Devolve o da direita.
    pub fn dividir(p: *Projeto, i: usize, em: u32) ?usize {
        if (i >= p.n or p.n == max_clipes) return null;
        const k = p.clipes[i];
        if (em < k.pos + min_ms or em + min_ms > k.fim()) return null;
        const meio = k.de + em - k.pos;
        p.clipes[i].ate = meio;
        p.clipes[p.n] = .{ .som = k.som, .faixa = k.faixa, .pos = em, .de = meio, .ate = k.ate };
        p.n += 1;
        return p.n - 1;
    }

    /// Uma cópia logo depois dele.
    pub fn duplicar(p: *Projeto, i: usize) ?usize {
        if (i >= p.n or p.n == max_clipes) return null;
        var k = p.clipes[i];
        if (k.fim() + k.dur() > max_ms) return null;
        k.pos = k.fim();
        p.clipes[p.n] = k;
        p.n += 1;
        return p.n - 1;
    }

    /// O ímã: a ponta mais perto de `t` (o começo, o cursor, as pontas dos outros clipes), se
    /// alguma está a menos de `raio`.
    pub fn ima(p: *const Projeto, t: i64, fora: usize, cursor: u32, raio: i64) i64 {
        var melhor = t;
        var perto = raio + 1;
        const V = struct {
            fn ver(alvo: u32, q: i64, m: *i64, d: *i64) void {
                const dist: i64 = @intCast(@abs(q - alvo));
                if (dist < d.*) {
                    d.* = dist;
                    m.* = alvo;
                }
            }
        };
        V.ver(0, t, &melhor, &perto);
        V.ver(cursor, t, &melhor, &perto);
        for (p.lista(), 0..) |*k, i| if (i != fora) {
            V.ver(k.pos, t, &melhor, &perto);
            V.ver(k.fim(), t, &melhor, &perto);
        };
        return melhor;
    }

    /// Para o settings: uma linha de números, `faixa vol pan mudo solo efeito` e os clipes.
    pub fn write(p: *const Projeto, out: *std.ArrayList(u8), gpa: std.mem.Allocator) !void {
        for (&p.faixas) |*f| try out.print(gpa, "f {d} {d} {d} {d} {d};", .{ f.vol, f.pan, @intFromBool(f.mudo), @intFromBool(f.solo), @intFromEnum(f.efeito) });
        for (p.lista()) |*k| try out.print(gpa, "c {d} {d} {d} {d} {d};", .{ k.som, k.faixa, k.pos, k.de, k.ate });
    }

    /// Lê o que `write` gravou. O que vier torto ou fora dos limites fica de fora.
    pub fn read(texto: []const u8) Projeto {
        var p: Projeto = .{};
        var nf: usize = 0;
        var linhas = std.mem.splitScalar(u8, texto, ';');
        while (linhas.next()) |l| {
            var it = std.mem.tokenizeScalar(u8, l, ' ');
            const tipo = it.next() orelse continue;
            const v = cinco(&it) orelse continue;
            if (tipo[0] == 'f') {
                if (nf == max_faixas) continue;
                p.faixas[nf] = .{
                    .vol = @intCast(std.math.clamp(v[0], 0, 200)),
                    .pan = @intCast(std.math.clamp(v[1], -100, 100)),
                    .mudo = v[2] != 0,
                    .solo = v[3] != 0,
                    .efeito = std.enums.fromInt(efeitos.Efeito, v[4]) orelse .nenhum,
                };
                nf += 1;
            } else if (tipo[0] == 'c' and p.n < max_clipes) {
                if (v[0] < 0 or v[0] >= mesa.max_sounds or v[1] < 0 or v[1] >= max_faixas) continue;
                if (v[2] < 0 or v[3] < 0 or v[4] < v[3] + min_ms or v[2] + v[4] - v[3] > max_ms) continue;
                p.clipes[p.n] = .{ .som = @intCast(v[0]), .faixa = @intCast(v[1]), .pos = @intCast(v[2]), .de = @intCast(v[3]), .ate = @intCast(v[4]) };
                p.n += 1;
            }
        }
        return p;
    }
};

fn cinco(it: anytype) ?[5]i64 {
    var v: [5]i64 = undefined;
    for (&v) |*x| x.* = std.fmt.parseInt(i32, it.next() orelse return null, 10) catch return null;
    return v;
}

/// Desfazer e refazer: o projeto inteiro de antes de cada edição (é pequeno).
pub const Historia = struct {
    antes: [40]Projeto = undefined,
    n: usize = 0,
    /// Quantos dá para refazer, logo depois de `n`.
    depois: usize = 0,

    /// Chamar antes de mudar.
    pub fn marcar(h: *Historia, p: *const Projeto) void {
        if (h.n == h.antes.len) {
            std.mem.copyForwards(Projeto, h.antes[0 .. h.antes.len - 1], h.antes[1..]);
            h.n -= 1;
        }
        h.antes[h.n] = p.*;
        h.n += 1;
        h.depois = 0;
    }

    pub fn desfazer(h: *Historia, p: *Projeto) bool {
        if (h.n == 0) return false;
        h.n -= 1;
        std.mem.swap(Projeto, p, &h.antes[h.n]);
        h.depois += 1;
        return true;
    }

    pub fn refazer(h: *Historia, p: *Projeto) bool {
        if (h.depois == 0) return false;
        std.mem.swap(Projeto, p, &h.antes[h.n]);
        h.n += 1;
        h.depois -= 1;
        return true;
    }
};

/// Amostras por ms (estéreo intercalado a 48 kHz).
const por_ms = mesa.rate / 1000 * mesa.channels;

/// A mixagem inteira. `sons[id]` é o som decodificado (null: não abriu, fica em silêncio).
pub fn mixar(gpa: std.mem.Allocator, p: *const Projeto, sons: *const [mesa.max_sounds]?[]const i16) error{OutOfMemory}![]i16 {
    // O eco e a caverna passam do fim do último clipe.
    var cauda: u32 = 0;
    for (p.lista()) |*k| cauda = @max(cauda, p.faixas[k.faixa].efeito.caudaMs());
    const total = @as(usize, @min(p.dur() + cauda, max_ms)) * por_ms;
    const soma = try gpa.alloc(f32, total);
    defer gpa.free(soma);
    @memset(soma, 0);
    const faixa = try gpa.alloc(f32, total);
    defer gpa.free(faixa);
    for (&p.faixas, 0..) |*f, fi| {
        if (!p.ouve(fi) or f.vol == 0) continue;
        @memset(faixa, 0);
        var tem = false;
        for (p.lista()) |*k| {
            if (k.faixa != fi) continue;
            const fonte = sons[k.som] orelse continue;
            const a = @min(@as(usize, k.de) * por_ms, fonte.len);
            const b = @min(@as(usize, k.ate) * por_ms, fonte.len);
            const em = @as(usize, k.pos) * por_ms;
            const pedaco = fonte[a..b];
            // 3 ms de rampa em cada corte, para não estalar.
            const rampa = @min(3 * por_ms, pedaco.len / 2);
            // Ao contrário é cada pedaço no lugar dele, não a faixa inteira de trás para a frente.
            const volta = f.efeito == .reverso;
            for (0..pedaco.len) |i| {
                const v = if (volta) pedaco[(pedaco.len - 1 - i) ^ 1] else pedaco[i];
                if (em + i >= faixa.len) break;
                var g: f32 = 1;
                if (i < rampa) g = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(rampa));
                const resta = pedaco.len - 1 - i;
                if (resta < rampa) g *= @as(f32, @floatFromInt(resta)) / @as(f32, @floatFromInt(rampa));
                faixa[em + i] += @as(f32, @floatFromInt(v)) * g;
            }
            tem = tem or pedaco.len > 0;
        }
        if (!tem) continue;
        const vol = @as(f32, @floatFromInt(f.vol)) / 100;
        const pan = @as(f32, @floatFromInt(f.pan)) / 100;
        const lado = [2]f32{ vol * @min(1 - pan, 1), vol * @min(1 + pan, 1) };
        if (f.efeito == .nenhum or f.efeito == .reverso) {
            for (soma, faixa, 0..) |*s, v, i| s.* += v * lado[i & 1];
            continue;
        }
        const pcm = try gpa.alloc(i16, total);
        for (pcm, faixa) |*o, v| o.* = mesa.softLimit(v);
        const pronto = efeitos.processar(gpa, pcm, .{ .efeito = f.efeito }) catch |e| {
            gpa.free(pcm);
            return e;
        };
        defer gpa.free(pronto);
        for (soma[0..@min(total, pronto.len)], pronto[0..@min(total, pronto.len)], 0..) |*s, v, i| s.* += @as(f32, @floatFromInt(v)) * lado[i & 1];
    }
    const out = try gpa.alloc(i16, total);
    for (out, soma) |*o, v| o.* = mesa.softLimit(v);
    return out;
}

const testing = std.testing;

test "estudio: mover, puxar e dividir não saem dos limites" {
    var p: Projeto = .{};
    const a = p.por(3, 2000, 0, 500).?;
    p.mover(a, 99, -50);
    try testing.expectEqual(0, p.clipes[a].pos);
    try testing.expectEqual(max_faixas - 1, p.clipes[a].faixa);
    p.mover(a, 0, max_ms * 2);
    try testing.expectEqual(max_ms, p.clipes[a].fim());
    p.mover(a, 0, 1000);
    p.puxarInicio(a, 1500);
    try testing.expectEqual(500, p.clipes[a].de);
    try testing.expectEqual(3000, p.clipes[a].fim());
    p.puxarInicio(a, 0);
    try testing.expectEqual(1000, p.clipes[a].pos);
    try testing.expectEqual(0, p.clipes[a].de);
    p.puxarInicio(a, 9000);
    try testing.expectEqual(min_ms, p.clipes[a].dur());
    p.puxarInicio(a, 1000);
    p.puxarFim(a, 9000, 2000);
    try testing.expectEqual(2000, p.clipes[a].dur());
    const b = p.dividir(a, 1700).?;
    try testing.expectEqual(700, p.clipes[a].dur());
    try testing.expectEqual(700, p.clipes[b].de);
    try testing.expectEqual(1300, p.clipes[b].dur());
    try testing.expect(p.dividir(a, 1010) == null);
    const k = p.duplicar(b).?;
    try testing.expectEqual(3000, p.clipes[k].pos);
    try testing.expectEqual(4300, p.dur());
    try testing.expectEqual(3000, p.ima(2980, b, 0, 40));
    try testing.expectEqual(2900, p.ima(2900, b, 0, 40));
    p.tirarSom(3);
    try testing.expectEqual(0, p.n);
    while (p.por(0, 100, 0, 0) != null) {}
    try testing.expectEqual(max_clipes, p.n);
}

test "estudio: desfazer e refazer" {
    var h: Historia = .{};
    var p: Projeto = .{};
    try testing.expect(!h.desfazer(&p));
    for (0..50) |_| {
        h.marcar(&p);
        _ = p.por(1, 100, 0, 0);
    }
    try testing.expectEqual(50, p.n);
    for (0..40) |_| try testing.expect(h.desfazer(&p));
    try testing.expect(!h.desfazer(&p));
    try testing.expectEqual(10, p.n);
    for (0..40) |_| try testing.expect(h.refazer(&p));
    try testing.expectEqual(50, p.n);
    _ = h.desfazer(&p);
    h.marcar(&p);
    try testing.expect(!h.refazer(&p));
}

test "estudio: a mixagem respeita mudo, solo, volume e lado" {
    const g = testing.allocator;
    const som = try g.alloc(i16, 1000 * por_ms);
    defer g.free(som);
    @memset(som, 8000);
    var sons: [mesa.max_sounds]?[]const i16 = @splat(null);
    sons[0] = som;
    var p: Projeto = .{};
    _ = p.por(0, 1000, 0, 0);
    _ = p.por(0, 1000, 1, 1000);
    _ = p.por(5, 1000, 2, 0); // Um som que não abriu.
    p.faixas[0].pan = 100;
    p.faixas[1].vol = 50;
    const meio = struct {
        fn de(o: []const i16, ms: usize) [2]i16 {
            return o[ms * por_ms ..][0..2].*;
        }
    }.de;
    {
        const o = try mixar(g, &p, &sons);
        defer g.free(o);
        try testing.expectEqual(2000 * por_ms, o.len);
        try testing.expectEqual(0, meio(o, 500)[0]);
        try testing.expectApproxEqAbs(8000, @as(f32, @floatFromInt(meio(o, 500)[1])), 40);
        try testing.expectApproxEqAbs(4000, @as(f32, @floatFromInt(meio(o, 1500)[0])), 40);
        try testing.expectEqual(0, o[0]);
    }
    som[0] = 1; // (Só para não ser tudo igual.)
    @memset(som[500 * por_ms ..], 0);
    p.faixas[1].solo = true;
    p.faixas[1].efeito = .reverso;
    {
        const o = try mixar(g, &p, &sons);
        defer g.free(o);
        try testing.expectEqual(0, meio(o, 1250)[0]);
        try testing.expect(meio(o, 1750)[0] > 3900);
    }
    @memset(som, 8000);
    p.faixas[1].efeito = .eco;
    const o = try mixar(g, &p, &sons);
    defer g.free(o);
    try testing.expectEqual(0, meio(o, 500)[1]);
    try testing.expect(o.len > 2000 * por_ms);
    try testing.expect(meio(o, 1500)[0] != 0);
}

test "estudio: gravar e reler, e arquivo mexido à mão" {
    const g = testing.allocator;
    var p: Projeto = .{};
    _ = p.por(7, 3000, 2, 1234);
    p.faixas[2] = .{ .vol = 130, .pan = -40, .solo = true, .efeito = .eco };
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(g);
    try p.write(&out, g);
    const q = Projeto.read(out.items);
    try testing.expectEqual(p.faixas, q.faixas);
    try testing.expectEqualSlices(Clipe, p.lista(), q.lista());
    for ([_][]const u8{ "", ";;;", "c", "c 1 2", "c 500 0 0 0 99", "c 1 0 0 99 0", "c 1 0 -5 0 900", "c 1 0 59999 0 900", "c 1 99 0 0 900", "c 1 0 0 0 99999999999999", "x 1 2 3 4 5", "f 999 -999 1 1 77" }) |t| {
        const r = Projeto.read(t);
        try testing.expectEqual(0, r.n);
        try testing.expect(r.faixas[0].vol <= 200);
    }
    var prng: std.Random.DefaultPrng = .init(3);
    var b: [60]u8 = undefined;
    for (0..20_000) |_| {
        for (&b) |*x| x.* = "cf0123456789 -;;  "[prng.random().uintLessThan(usize, 18)];
        const r = Projeto.read(&b);
        for (r.lista()) |*k| try testing.expect(k.fim() <= max_ms and k.som < mesa.max_sounds and k.faixa < max_faixas);
    }
}
