//! Código QR (ISO/IEC 18004) em modo byte, versões 1 a 10: o bastante para o link da
//! entrada pelo celular (ui/login.zig, net/remote_auth.zig), que tem 66 bytes. Sem
//! alocação: a matriz cabe numa estrutura fixa. Segue o passo a passo da norma: os
//! dados com o cabeçalho do modo, o enchimento, a correção de erros Reed-Solomon em
//! blocos intercalados, os padrões fixos, a máscara de menor penalidade e os bits de
//! formato e de versão.
const std = @import("std");

/// Nível de correção: L (7%), M (15%), Q (25%), H (30%).
pub const Ecl = enum(u2) {
    low,
    medium,
    quartile,
    high,

    /// Os 2 bits do formato (a ordem da norma não é a do enum).
    fn formatBits(e: Ecl) u32 {
        return switch (e) {
            .low => 1,
            .medium => 0,
            .quartile => 3,
            .high => 2,
        };
    }
};

pub const max_version = 10;
pub const max_size = max_version * 4 + 17;

/// Bytes de correção por bloco e número de blocos, por nível e versão (índice 0 sem uso).
const ecc_per_block = [4][max_version + 1]u8{
    .{ 0, 7, 10, 15, 20, 26, 18, 20, 24, 30, 18 },
    .{ 0, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26 },
    .{ 0, 13, 22, 18, 26, 18, 24, 18, 22, 20, 24 },
    .{ 0, 17, 28, 22, 16, 22, 28, 26, 26, 24, 28 },
};
const num_blocks = [4][max_version + 1]u8{
    .{ 0, 1, 1, 1, 1, 1, 2, 2, 2, 2, 4 },
    .{ 0, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5 },
    .{ 0, 1, 1, 2, 2, 4, 4, 6, 6, 8, 8 },
    .{ 0, 1, 1, 2, 4, 4, 4, 5, 6, 8, 8 },
};

/// Módulos de dados (fora os padrões fixos) de uma versão.
fn rawDataModules(ver: u32) u32 {
    var r: u32 = (16 * ver + 128) * ver + 64;
    if (ver >= 2) {
        const n = ver / 7 + 2;
        r -= (25 * n - 10) * n - 55;
        if (ver >= 7) r -= 36;
    }
    return r;
}

/// Bytes de dados (sem a correção) que cabem.
fn dataCodewords(ver: u32, ecl: Ecl) u32 {
    const e = @intFromEnum(ecl);
    return rawDataModules(ver) / 8 - @as(u32, ecc_per_block[e][ver]) * num_blocks[e][ver];
}

/// Bits do cabeçalho mais os dados no modo byte (o contador tem 8 bits até a versão 9).
fn bitsNeeded(ver: u32, len: usize) usize {
    return 4 + @as(usize, if (ver <= 9) 8 else 16) + len * 8;
}

pub const Error = error{TooLong};

pub const Code = struct {
    version: u8 = 0,
    size: u8 = 0,
    mask: u3 = 0,
    /// true = escuro. Só [0..size) de cada eixo vale.
    mods: [max_size][max_size]bool = undefined,
    /// Padrão fixo (não leva dados nem máscara).
    fixed: [max_size][max_size]bool = undefined,

    pub fn get(q: *const Code, x: usize, y: usize) bool {
        return q.mods[y][x];
    }

    fn set(q: *Code, x: usize, y: usize, dark: bool) void {
        q.mods[y][x] = dark;
        q.fixed[y][x] = true;
    }

    fn drawFinder(q: *Code, cx: i32, cy: i32) void {
        var dy: i32 = -4;
        while (dy <= 4) : (dy += 1) {
            var dx: i32 = -4;
            while (dx <= 4) : (dx += 1) {
                const dist = @max(@abs(dx), @abs(dy));
                const xx = cx + dx;
                const yy = cy + dy;
                if (xx >= 0 and xx < q.size and yy >= 0 and yy < q.size)
                    q.set(@intCast(xx), @intCast(yy), dist != 2 and dist != 4);
            }
        }
    }

    fn drawAlignment(q: *Code, cx: usize, cy: usize) void {
        for (0..5) |j| for (0..5) |i| {
            const dist = @max(@abs(@as(i32, @intCast(i)) - 2), @abs(@as(i32, @intCast(j)) - 2));
            q.set(cx - 2 + i, cy - 2 + j, dist != 1);
        };
    }

    /// Onde ficam os padrões de alinhamento (o mesmo vale para linhas e colunas).
    fn alignmentPositions(ver: u32, out: *[7]u8) []const u8 {
        if (ver == 1) return out[0..0];
        const n = ver / 7 + 2;
        const step: u32 = (ver * 4 + n * 2 + 1) / (n * 2 - 2) * 2;
        var pos: u32 = ver * 4 + 10;
        var i: u32 = n - 1;
        while (i >= 1) : (i -= 1) {
            out[i] = @intCast(pos);
            pos -= step;
        }
        out[0] = 6;
        return out[0..n];
    }

    fn drawFormat(q: *Code, ecl: Ecl, mask: u3) void {
        const data: u32 = ecl.formatBits() << 3 | mask;
        var rem = data;
        for (0..10) |_| rem = (rem << 1) ^ ((rem >> 9) * 0x537);
        const bits = (data << 10 | rem) ^ 0x5412;
        const sz = q.size;
        const bit = struct {
            fn f(b: u32, i: u5) bool {
                return (b >> i) & 1 != 0;
            }
        }.f;
        // Em volta do localizador de cima à esquerda.
        for (0..6) |i| q.set(8, i, bit(bits, @intCast(i)));
        q.set(8, 7, bit(bits, 6));
        q.set(8, 8, bit(bits, 7));
        q.set(7, 8, bit(bits, 8));
        for (9..15) |i| q.set(14 - i, 8, bit(bits, @intCast(i)));
        // A cópia, dividida entre os outros dois localizadores.
        for (0..8) |i| q.set(sz - 1 - i, 8, bit(bits, @intCast(i)));
        for (8..15) |i| q.set(8, sz - 15 + i, bit(bits, @intCast(i)));
        // O módulo escuro de sempre.
        q.set(8, sz - 8, true);
    }

    fn drawVersion(q: *Code) void {
        const ver: u32 = q.version;
        if (ver < 7) return;
        var rem = ver;
        for (0..12) |_| rem = (rem << 1) ^ ((rem >> 11) * 0x1F25);
        const bits = ver << 12 | rem;
        for (0..18) |i| {
            const dark = (bits >> @intCast(i)) & 1 != 0;
            const a = q.size - 11 + i % 3;
            const b = i / 3;
            q.set(a, b, dark);
            q.set(b, a, dark);
        }
    }

    fn drawFixed(q: *Code, ecl: Ecl) void {
        for (0..q.size) |y| for (0..q.size) |x| {
            q.mods[y][x] = false;
            q.fixed[y][x] = false;
        };
        for (0..q.size) |i| {
            q.set(6, i, i % 2 == 0);
            q.set(i, 6, i % 2 == 0);
        }
        const last: i32 = @as(i32, q.size) - 4;
        q.drawFinder(3, 3);
        q.drawFinder(last, 3);
        q.drawFinder(3, last);
        var pb: [7]u8 = undefined;
        const pos = alignmentPositions(q.version, &pb);
        for (pos, 0..) |py, j| for (pos, 0..) |px, i| {
            // Os cantos dos localizadores não levam alinhamento.
            if ((i == 0 and j == 0) or (i == 0 and j == pos.len - 1) or (i == pos.len - 1 and j == 0)) continue;
            q.drawAlignment(px, py);
        };
        // Reserva os bits de formato (a máscara de verdade entra depois).
        q.drawFormat(ecl, 0);
        q.drawVersion();
    }

    /// Os bytes em zigue-zague, de duas em duas colunas, de baixo para cima e de volta.
    fn drawCodewords(q: *Code, data: []const u8) void {
        var i: usize = 0;
        var right: usize = q.size - 1;
        while (right >= 1) {
            if (right == 6) right = 5;
            for (0..q.size) |vert| {
                for (0..2) |j| {
                    const x = right - j;
                    const upward = ((right + 1) & 2) == 0;
                    const y = if (upward) q.size - 1 - vert else vert;
                    if (!q.fixed[y][x] and i < data.len * 8) {
                        q.mods[y][x] = (data[i >> 3] >> @intCast(7 - (i & 7))) & 1 != 0;
                        i += 1;
                    }
                }
            }
            if (right < 2) break;
            right -= 2;
        }
    }

    /// Inverte os módulos de dados com a máscara (aplicar de novo desfaz).
    fn applyMask(q: *Code, mask: u3) void {
        for (0..q.size) |y| for (0..q.size) |x| {
            if (q.fixed[y][x]) continue;
            const invert = switch (mask) {
                0 => (x + y) % 2 == 0,
                1 => y % 2 == 0,
                2 => x % 3 == 0,
                3 => (x + y) % 3 == 0,
                4 => (x / 3 + y / 2) % 2 == 0,
                5 => x * y % 2 + x * y % 3 == 0,
                6 => (x * y % 2 + x * y % 3) % 2 == 0,
                7 => ((x + y) % 2 + x * y % 3) % 2 == 0,
            };
            if (invert) q.mods[y][x] = !q.mods[y][x];
        };
    }

    /// A penalidade da norma: corridas de 5+, blocos 2×2, padrões parecidos com o
    /// localizador e o equilíbrio entre claro e escuro.
    fn penalty(q: *const Code) u32 {
        var result: u32 = 0;
        const sz = q.size;
        // Linhas e colunas.
        for (0..2) |axis| {
            for (0..sz) |a| {
                var color = false;
                var run: u32 = 0;
                var hist: [7]u32 = @splat(0);
                for (0..sz) |b| {
                    const m = if (axis == 0) q.mods[a][b] else q.mods[b][a];
                    if (m == color) {
                        run += 1;
                        if (run == 5) result += 3 else if (run > 5) result += 1;
                    } else {
                        addHistory(run, &hist, sz);
                        if (!color) result += countPatterns(&hist) * 40;
                        color = m;
                        run = 1;
                    }
                }
                result += terminate(color, run, &hist, sz) * 40;
            }
        }
        // Blocos 2×2 da mesma cor.
        for (0..sz - 1) |y| for (0..sz - 1) |x| {
            const m = q.mods[y][x];
            if (m == q.mods[y][x + 1] and m == q.mods[y + 1][x] and m == q.mods[y + 1][x + 1]) result += 3;
        };
        // Equilíbrio: cada 5% longe de metade escuro custa 10.
        var dark: u32 = 0;
        for (0..sz) |y| for (0..sz) |x| {
            if (q.mods[y][x]) dark += 1;
        };
        const total: u32 = @as(u32, sz) * sz;
        const diff: u32 = @intCast(@abs(@as(i64, dark) * 20 - @as(i64, total) * 10));
        // (O lado é ímpar: metade exata nunca acontece e k nunca fica negativo.)
        const k = ((diff + total - 1) / total) -| 1;
        result += k * 10;
        return result;
    }

    fn addHistory(run_in: u32, hist: *[7]u32, sz: u32) void {
        var run = run_in;
        // A borda clara antes da primeira corrida.
        if (hist[0] == 0) run += sz;
        var i: usize = 6;
        while (i > 0) : (i -= 1) hist[i] = hist[i - 1];
        hist[0] = run;
    }

    fn countPatterns(hist: *const [7]u32) u32 {
        const n = hist[1];
        const core = n > 0 and hist[2] == n and hist[3] == n * 3 and hist[4] == n and hist[5] == n;
        return @as(u32, @intFromBool(core and hist[0] >= n * 4 and hist[6] >= n)) + @intFromBool(core and hist[6] >= n * 4 and hist[0] >= n);
    }

    fn terminate(color: bool, run_in: u32, hist: *[7]u32, sz: u32) u32 {
        var run = run_in;
        if (color) {
            addHistory(run, hist, sz);
            run = 0;
        }
        // A borda clara depois da última.
        run += sz;
        addHistory(run, hist, sz);
        return countPatterns(hist);
    }
};

/// Multiplicação no corpo de Galois GF(2^8) com o polinômio 0x11D.
fn gfMul(x: u8, y: u8) u8 {
    var z: u32 = 0;
    var i: u5 = 8;
    while (i > 0) {
        i -= 1;
        z = (z << 1) ^ ((z >> 7) * 0x11D);
        z ^= ((@as(u32, y) >> i) & 1) * x;
    }
    return @intCast(z & 0xFF);
}

/// O divisor de Reed-Solomon de grau `degree` (até 30).
fn rsDivisor(degree: usize, out: []u8) void {
    @memset(out[0..degree], 0);
    out[degree - 1] = 1;
    var root: u8 = 1;
    for (0..degree) |_| {
        for (0..degree) |j| {
            out[j] = gfMul(out[j], root);
            if (j + 1 < degree) out[j] ^= out[j + 1];
        }
        root = gfMul(root, 0x02);
    }
}

fn rsRemainder(data: []const u8, div: []const u8, out: []u8) void {
    @memset(out[0..div.len], 0);
    for (data) |b| {
        const factor = b ^ out[0];
        std.mem.copyForwards(u8, out[0 .. div.len - 1], out[1..div.len]);
        out[div.len - 1] = 0;
        for (div, 0..) |dv, i| out[i] ^= gfMul(dv, factor);
    }
}

/// O texto (bytes) num QR, no menor tamanho que cabe com o nível `ecl`. `mask` força
/// uma máscara (os testes); null escolhe a de menor penalidade.
pub fn encode(text: []const u8, ecl: Ecl, mask: ?u3, q: *Code) Error!void {
    var ver: u32 = 1;
    while (true) : (ver += 1) {
        if (ver > max_version) return error.TooLong;
        if (bitsNeeded(ver, text.len) <= dataCodewords(ver, ecl) * 8 and text.len <= 255) break;
    }
    const cap = dataCodewords(ver, ecl);

    // Os dados: modo byte (0100), o tamanho, os bytes, o fim, o enchimento.
    var data: [400]u8 = @splat(0);
    var nbits: usize = 0;
    const put = struct {
        fn f(buf: []u8, n: *usize, val: u32, len: u5) void {
            var i: u5 = len;
            while (i > 0) {
                i -= 1;
                if ((val >> i) & 1 != 0) buf[n.* >> 3] |= @as(u8, 0x80) >> @intCast(n.* & 7);
                n.* += 1;
            }
        }
    }.f;
    put(&data, &nbits, 0b0100, 4);
    put(&data, &nbits, @intCast(text.len), if (ver <= 9) 8 else 16);
    for (text) |b| put(&data, &nbits, b, 8);
    const cap_bits = cap * 8;
    put(&data, &nbits, 0, @intCast(@min(4, cap_bits - nbits)));
    nbits = (nbits + 7) / 8 * 8;
    var pad: u8 = 0xEC;
    while (nbits < cap_bits) : (nbits += 8) {
        data[nbits >> 3] = pad;
        pad ^= 0xEC ^ 0x11;
    }

    // A correção de erros, bloco a bloco, e os blocos intercalados.
    const e = @intFromEnum(ecl);
    const blocks: usize = num_blocks[e][ver];
    const ecc_len: usize = ecc_per_block[e][ver];
    const raw: usize = rawDataModules(ver) / 8;
    const short_blocks = blocks - raw % blocks;
    const short_len = raw / blocks;
    var div: [30]u8 = undefined;
    rsDivisor(ecc_len, &div);
    // Cada bloco com o tamanho do longo (o curto leva um byte vazio que não sai).
    var block_buf: [8][160]u8 = undefined;
    var k: usize = 0;
    for (0..blocks) |i| {
        const dat_len = short_len - ecc_len + @intFromBool(i >= short_blocks);
        const b = &block_buf[i];
        @memcpy(b[0..dat_len], data[k .. k + dat_len]);
        k += dat_len;
        var ecc: [30]u8 = undefined;
        rsRemainder(b[0..dat_len], div[0..ecc_len], &ecc);
        var at = dat_len;
        if (i < short_blocks) {
            b[at] = 0;
            at += 1;
        }
        @memcpy(b[at .. at + ecc_len], ecc[0..ecc_len]);
    }
    var all: [400]u8 = undefined;
    var n: usize = 0;
    for (0..short_len + 1) |i| for (0..blocks) |j| {
        if (i != short_len - ecc_len or j >= short_blocks) {
            all[n] = block_buf[j][i];
            n += 1;
        }
    };

    q.version = @intCast(ver);
    q.size = @intCast(ver * 4 + 17);
    q.drawFixed(ecl);
    q.drawCodewords(all[0..n]);

    const chosen: u3 = mask orelse blk: {
        var best: u3 = 0;
        var best_score: u32 = std.math.maxInt(u32);
        for (0..8) |mi| {
            const m: u3 = @intCast(mi);
            q.applyMask(m);
            q.drawFormat(ecl, m);
            const score = q.penalty();
            if (score < best_score) {
                best = m;
                best_score = score;
            }
            q.applyMask(m);
        }
        break :blk best;
    };
    q.mask = chosen;
    q.applyMask(chosen);
    q.drawFormat(ecl, chosen);
}

// --- Testes -------------------------------------------------------------------------

/// A matriz como linhas de '#' (escuro) e '.' (claro), para comparar com a saída do
/// qrencode.
fn rows(q: *const Code, out: []u8) []const u8 {
    var n: usize = 0;
    for (0..q.size) |y| {
        for (0..q.size) |x| {
            out[n] = if (q.get(x, y)) '#' else '.';
            n += 1;
        }
        out[n] = '\n';
        n += 1;
    }
    return out[0..n];
}

test "qr: tamanhos, tabelas e capacidade" {
    // Capacidades do modo byte da norma: 1-L 17, 1-M 14, 5-M 84, 10-L 271 bytes de dados.
    try std.testing.expectEqual(@as(u32, 19), dataCodewords(1, .low));
    try std.testing.expectEqual(@as(u32, 16), dataCodewords(1, .medium));
    try std.testing.expectEqual(@as(u32, 86), dataCodewords(5, .medium));
    try std.testing.expectEqual(@as(u32, 274), dataCodewords(10, .low));
    try std.testing.expectEqual(@as(u32, 208), rawDataModules(1));
    try std.testing.expectEqual(@as(u32, 1568), rawDataModules(7));
    var pb: [7]u8 = undefined;
    try std.testing.expectEqualSlices(u8, &.{ 6, 22, 38 }, Code.alignmentPositions(7, &pb));
    try std.testing.expectEqualSlices(u8, &.{ 6, 30 }, Code.alignmentPositions(5, &pb));
    var q: Code = .{};
    const long: [300]u8 = @splat('a');
    try std.testing.expectError(error.TooLong, encode(&long, .low, null, &q));
    try encode("oi", .medium, null, &q);
    try std.testing.expectEqual(@as(u8, 21), q.size);
}

test "qr: Reed-Solomon do exemplo da norma" {
    // O exemplo do anexo I da ISO/IEC 18004 (1-M, "01234567"): 10 bytes de correção.
    const data = [_]u8{ 0x10, 0x20, 0x0C, 0x56, 0x61, 0x80, 0xEC, 0x11, 0xEC, 0x11, 0xEC, 0x11, 0xEC, 0x11, 0xEC, 0x11 };
    var div: [30]u8 = undefined;
    rsDivisor(10, &div);
    var ecc: [30]u8 = undefined;
    rsRemainder(&data, div[0..10], &ecc);
    try std.testing.expectEqualSlices(u8, &.{ 0xA5, 0x24, 0xD4, 0xC1, 0xED, 0x36, 0xC7, 0x87, 0x2C, 0x55 }, ecc[0..10]);
}

test "qr: igual ao qrencode (byte, M, L e H)" {
    // `qrencode -8 -m 0 -l <nível> -t ASCII`, com a máscara que ele escolheu (lida dos
    // bits de formato): a mesma matriz, módulo a módulo.
    const link = "https://discord.com/ra/mZ1lQh2cE6vT0aBcDeFgHiJkLmNoPqRsTuVwXyZ0123";
    const cases = [_]struct { text: []const u8, ecl: Ecl, mask: u3, want: []const u8 }{
        .{ .text = link, .ecl = .medium, .mask = 1, .want =
        \\#######.#.#.#....#.##.##......#######
        \\#.....#.....#######.##.#.##...#.....#
        \\#.###.#.##.#....#######..##...#.###.#
        \\#.###.#..#.#..##..#.##.####...#.###.#
        \\#.###.#..#..##.#.....#.#.##.#.#.###.#
        \\#.....#.#.##..#..##.....###...#.....#
        \\#######.#.#.#.#.#.#.#.#.#.#.#.#######
        \\...........#.#...#.##.#.#.#.#........
        \\#.#...##..#...#..#.####.##.#...#..#.#
        \\##..#...##..##......#.#...#.##.#..###
        \\#..#..###......#.#..####..##..#...#.#
        \\...#.#..#..#.......##.##..#.#..###...
        \\#.#..##...#.#####.#....##..##.##.##.#
        \\.#.###.##.#.###.#.##.#.###.##.##.#..#
        \\.#....###...#..#.###...#.######..##.#
        \\####...#.##..##.#.#.##.##..#...###...
        \\###..###.#..#.######.#.....#..##...#.
        \\.##.#..##.#.#...#.#..#.#.#######..###
        \\#....###...#..#.####.#.##..###.#.#..#
        \\#.#.....#......##......#..#.##.###...
        \\##.##.##.#.#..#.#..###.##..#..##.#.#.
        \\..#.#.......#.####..#.##.#.####......
        \\..#.####.#.##.###..#.###.###.##..##.#
        \\##...#..##.##.#.##.#..#...####.###.##
        \\#.###.#####..#.#.#.#####.#....###...#
        \\...#.......#..#.....#.##.##.##.#..#.#
        \\###...#...#.####.##.####.#.#.##.#...#
        \\..#.....####......###.#...##.#####..#
        \\#####.#.#....#.###..#..##.###########
        \\........#...##..#..###.###..#...#...#
        \\#######.#.##.###.####..##.#.#.#.#...#
        \\#.....#..##..#.#..##.#.#...##...#...#
        \\#.###.#...##..######.#.#..#######...#
        \\#.###.#...###.#.#.#..#.#.#####..###..
        \\#.###.#.##..#...#.##.####..###.####.#
        \\#.....#..##.##.##.........###...##...
        \\#######.##..#...#..#..##....##.#.#..#
        ++ "\n" },
        .{ .text = link, .ecl = .low, .mask = 4, .want =
        \\#######.#.......####..#...#######
        \\#.....#.#..####.#.##....#.#.....#
        \\#.###.#.##..#....#.###.##.#.###.#
        \\#.###.#.###.####..#.......#.###.#
        \\#.###.#..##.#..####..#.#..#.###.#
        \\#.....#.###..##...###.....#.....#
        \\#######.#.#.#.#.#.#.#.#.#.#######
        \\..........##..#..#######.........
        \\##..###...#.##..#..###.....#.####
        \\#..###.#........####..####....#..
        \\.#.#####.##..#.#....#.##.####.##.
        \\##.....#.#..#..#.#..###...#.##...
        \\####..#....#..#.##.#####..#.##.##
        \\..#..#.####.##.####......#.#.....
        \\.###..###..##..##.....###..#.###.
        \\..#.#...##.#...#.##.##.#######...
        \\#.#.#.#.#.#.#.#.#..##.###.###...#
        \\.#.......##..#..####...#.#.#.#...
        \\#....##..##....#.##.##.####...##.
        \\..####...#..#.#.##.#.#..###..#...
        \\#.....#.#.##..#.##.###.##.#.#...#
        \\#.#..#..#.#.##.####...####.#.#...
        \\..#..####.####.####....####...##.
        \\.........###....####.###.#.##....
        \\##.##.##.#..#.#.#..####.#####..#.
        \\........##...#..####..#.#...####.
        \\#######......#.#..#.#...#.#.##.#.
        \\#.....#.###.#.####...##.#...#...#
        \\#.###.#.#.##.##.##.##.#.#####..##
        \\#.###.#..##.#.#####...#..##.#..##
        \\#.###.#...#######.#..#.#..#.#..#.
        \\#.....#.##.#.#.####..##.###......
        \\#######.#.#.##..#..#.#.##....#..#
        ++ "\n" },
        .{ .text = "larperCord", .ecl = .high, .mask = 2, .want =
        \\#######.###..#..#.#######
        \\#.....#.#.#.#.#.#.#.....#
        \\#.###.#.#..###..#.#.###.#
        \\#.###.#...#.##.#..#.###.#
        \\#.###.#...#...###.#.###.#
        \\#.....#.##......#.#.....#
        \\#######.#.#.#.#.#.#######
        \\........#...####.........
        \\..###.#.####.....###..###
        \\.#.#....#....###...#.#.#.
        \\..##.###..#..###.##.#####
        \\..##.#.#..###.###.#....##
        \\..#.####.#.#..###.###.#.#
        \\#..#.#..#...#..#..##.#...
        \\#.#########.#.####.###.##
        \\#....#....#...##...##...#
        \\#..#..#.#...############.
        \\........###...###...#....
        \\#######....#.#.##.#.#..##
        \\#.....#..#..#...#...#....
        \\#.###.#.###...#.#####.#..
        \\#.###.#.#####.####..##..#
        \\#.###.#.##.###..#.##.##.#
        \\#.....#...##......###...#
        \\#######..#...###.##..#.##
        ++ "\n" },
    };
    var buf: [max_size * (max_size + 1)]u8 = undefined;
    for (cases) |cs| {
        var q: Code = .{};
        try encode(cs.text, cs.ecl, cs.mask, &q);
        try std.testing.expectEqualStrings(cs.want, rows(&q, &buf));
        // A máscara escolhida sozinha também dá um código válido (formato e versão iguais).
        var a: Code = .{};
        try encode(cs.text, cs.ecl, null, &a);
        try std.testing.expectEqual(q.size, a.size);
    }
}
