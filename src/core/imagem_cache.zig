//! As contas do cache de imagens (ui/images.zig) que não dependem do SDL: a chave de cada
//! imagem, o teto de pixels antes de decodificar, a ordem em que as velhas saem e a redução
//! por média de área.
const std = @import("std");

/// A chave de uma imagem no cache: o tamanho pedido (já arredondado), se toca aos poucos e
/// o endereço. Calculada uma vez por pedido, sem montar texto.
pub fn chave(bw: u16, bh: u16, stream: bool, url: []const u8) u64 {
    var h = std.hash.Wyhash.init(0x1a6e5);
    var cab: [5]u8 = undefined;
    std.mem.writeInt(u16, cab[0..2], bw, .little);
    std.mem.writeInt(u16, cab[2..4], bh, .little);
    cab[4] = @intFromBool(stream);
    h.update(&cab);
    h.update(url);
    return h.final();
}

/// Só o endereço (para esquecer uma imagem em todos os tamanhos).
pub fn chaveUrl(url: []const u8) u64 {
    return std.hash.Wyhash.hash(0x1a6e5, url);
}

/// Acima disso uma imagem parada nem é decodificada (o stb_image decodifica inteira antes
/// de reduzir: 4 bytes por pixel, mais o PNG descomprimido; uma de 8000×6000 já passava de
/// 300 MB no pico). O tamanho vem do cabeçalho, sem decodificar nada.
pub const max_pixels: u64 = 50_000_000;

pub fn pixelsDemais(w: i64, h: i64) bool {
    if (w <= 0 or h <= 0) return true;
    return @as(u64, @intCast(w)) * @as(u64, @intCast(h)) > max_pixels;
}

/// Uma imagem que pode sair do cache.
pub const Candidata = struct { chave: u64, usada_ms: i64, bytes: usize };

/// Quantas saem, do começo de `cs` (ordenada aqui, da usada há mais tempo para a mais
/// recente): todas sem aparecer há `idle_ms`; e, com o cache passando de `limite`, as menos
/// usadas até caber (só as que não aparecem há mais de 1 s: as da tela ficam). Uma passada
/// só, em vez de varrer o mapa inteiro de novo a cada uma que sai.
pub fn vitimas(cs: []Candidata, desenhado_ms: i64, idle_ms: i64, bytes_agora: usize, limite: usize) usize {
    std.mem.sort(Candidata, cs, {}, struct {
        fn antes(_: void, a: Candidata, b: Candidata) bool {
            return a.usada_ms < b.usada_ms;
        }
    }.antes);
    var bytes = bytes_agora;
    var n: usize = 0;
    for (cs) |cd| {
        const parada = desenhado_ms - cd.usada_ms;
        // Da mais velha para a mais nova: a primeira que não sai fecha a conta.
        if (parada > idle_ms or (bytes > limite and parada > 1000)) {
            bytes -|= cd.bytes;
            n += 1;
        } else break;
    }
    return n;
}

/// Redução por média de área (sem serrilhado), com alpha pré-multiplicado para as bordas
/// transparentes não ficarem escuras. As somas são de 64 bits: numa redução grande (uma
/// foto de 16384 px para uma miniatura), cada pixel de saída soma centenas de milhares de
/// pixels de 255 × 255.
pub fn reduz(src: []const u8, sw: usize, sh: usize, dst: []u8, dw: usize, dh: usize) void {
    for (0..dh) |dy| {
        const y0 = dy * sh / dh;
        const y1 = @max(y0 + 1, (dy + 1) * sh / dh);
        for (0..dw) |dx| {
            const x0 = dx * sw / dw;
            const x1 = @max(x0 + 1, (dx + 1) * sw / dw);
            var acc: [4]u64 = .{ 0, 0, 0, 0 };
            for (y0..y1) |y| {
                const row = src[y * sw * 4 ..];
                for (x0..x1) |x| {
                    const p = row[x * 4 ..][0..4];
                    const a: u64 = p[3];
                    acc[0] += p[0] * a;
                    acc[1] += p[1] * a;
                    acc[2] += p[2] * a;
                    acc[3] += a;
                }
            }
            const n: u64 = @intCast((y1 - y0) * (x1 - x0));
            const o = dst[(dy * dw + dx) * 4 ..][0..4];
            if (acc[3] == 0) {
                o.* = .{ 0, 0, 0, 0 };
            } else {
                o[0] = @intCast(acc[0] / acc[3]);
                o[1] = @intCast(acc[1] / acc[3]);
                o[2] = @intCast(acc[2] / acc[3]);
                o[3] = @intCast(acc[3] / n);
            }
        }
    }
}

// --- Testes ----------------------------------------------------------------------

const t = std.testing;

test "imagem cache: a chave muda com o tamanho, o modo e o endereço, e só com eles" {
    const a = chave(320, 240, false, "https://cdn.discordapp.com/a.png");
    try t.expectEqual(a, chave(320, 240, false, "https://cdn.discordapp.com/a.png"));
    try t.expect(a != chave(240, 320, false, "https://cdn.discordapp.com/a.png"));
    try t.expect(a != chave(320, 240, true, "https://cdn.discordapp.com/a.png"));
    try t.expect(a != chave(320, 240, false, "https://cdn.discordapp.com/b.png"));
    // O tamanho não se mistura com o endereço ("32" + "0x…" contra "320" + "x…").
    try t.expect(chave(32, 0, false, "0x") != chave(320, 0, false, "x"));
    try t.expectEqual(chaveUrl("demo:1"), chaveUrl("demo:1"));
    try t.expect(chaveUrl("demo:1") != chaveUrl("demo:2"));
}

test "imagem cache: o teto de pixels antes de decodificar" {
    try t.expect(!pixelsDemais(8000, 6000));
    try t.expect(pixelsDemais(8192, 8192));
    try t.expect(pixelsDemais(16384, 16384));
    try t.expect(!pixelsDemais(1, 1));
    try t.expect(pixelsDemais(0, 100));
    try t.expect(pixelsDemais(100, -1));
    // Sem estouro na multiplicação.
    try t.expect(pixelsDemais(std.math.maxInt(i32), std.math.maxInt(i32)));
}

test "imagem cache: as paradas saem primeiro, depois as menos usadas até caber" {
    // Desenhado agora em 100 s; limite de 10 bytes, com 25 no cache.
    var cs = [_]Candidata{
        .{ .chave = 1, .usada_ms = 99_500, .bytes = 5 }, // na tela (0,5 s)
        .{ .chave = 2, .usada_ms = 30_000, .bytes = 5 }, // parada há 70 s
        .{ .chave = 3, .usada_ms = 95_000, .bytes = 5 }, // 5 s
        .{ .chave = 4, .usada_ms = 90_000, .bytes = 5 }, // 10 s
        .{ .chave = 5, .usada_ms = 98_000, .bytes = 5 }, // 2 s
    };
    const n = vitimas(&cs, 100_000, 60_000, 25, 10);
    // A parada há 70 s, depois as de 10 s e 5 s: 25 − 15 = 10 cabe.
    try t.expectEqual(@as(usize, 3), n);
    try t.expectEqual(@as(u64, 2), cs[0].chave);
    try t.expectEqual(@as(u64, 4), cs[1].chave);
    try t.expectEqual(@as(u64, 3), cs[2].chave);
    // Dentro do limite: só a que passou do tempo.
    var cs2 = [_]Candidata{
        .{ .chave = 7, .usada_ms = 10, .bytes = 1 },
        .{ .chave = 8, .usada_ms = 99_000, .bytes = 1 },
    };
    try t.expectEqual(@as(usize, 1), vitimas(&cs2, 100_000, 60_000, 2, 100));
    // Passando muito do limite, a que está na tela (menos de 1 s) fica.
    var cs3 = [_]Candidata{.{ .chave = 9, .usada_ms = 99_900, .bytes = 50 }};
    try t.expectEqual(@as(usize, 0), vitimas(&cs3, 100_000, 60_000, 50, 10));
    try t.expectEqual(@as(usize, 0), vitimas(cs3[0..0], 0, 60_000, 0, 0));
}

test "imagem cache: reduzir uma imagem enorme para um pixel não estoura a soma" {
    // 300×300 branco opaco num pixel: 90 000 × 255 × 255 passa de 2^32.
    const sw = 300;
    const src = try t.allocator.alloc(u8, sw * sw * 4);
    defer t.allocator.free(src);
    @memset(src, 255);
    var out: [4]u8 = undefined;
    reduz(src, sw, sw, &out, 1, 1);
    try t.expectEqualSlices(u8, &.{ 255, 255, 255, 255 }, &out);
    // Metade transparente: a cor não escurece, o alpha cai pela metade.
    for (0..sw * sw / 2) |i| src[i * 4 + 3] = 0;
    reduz(src, sw, sw, &out, 1, 1);
    try t.expectEqual(@as(u8, 255), out[0]);
    try t.expectEqual(@as(u8, 127), out[3]);
}
