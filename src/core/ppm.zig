//! A imagem que sai da jaula do PDF (platform/pdf_caixa.c): PPM binário (P6), e só o que o
//! pdftoppm escreve. Quem mandou pode ser um PDF que tomou o processo de lá, então nada aqui
//! confia no que chega: cabeçalho exato, lados com teto e o tamanho batendo byte a byte.
const std = @import("std");

/// O maior lado aceito (pedimos menos: ver platform/pdf.zig).
pub const max_lado: u32 = 4096;
/// O maior PPM que faz sentido ler.
pub const max_bytes: usize = 4096 * 4096 * 3 + 32;

pub const Imagem = struct { w: u32, h: u32, rgb: []const u8 };

pub fn ler(s: []const u8) ?Imagem {
    if (!std.mem.startsWith(u8, s, "P6\n")) return null;
    var i: usize = 3;
    const w = numero(s, &i, ' ') orelse return null;
    const h = numero(s, &i, '\n') orelse return null;
    const max = numero(s, &i, '\n') orelse return null;
    if (max != 255 or w == 0 or h == 0 or w > max_lado or h > max_lado) return null;
    if (s.len - i != @as(usize, w) * h * 3) return null;
    return .{ .w = w, .h = h, .rgb = s[i..] };
}

fn numero(s: []const u8, i: *usize, fim: u8) ?u32 {
    var n: u32 = 0;
    const ini = i.*;
    while (i.* < s.len and i.* - ini < 6) : (i.* += 1) {
        const ch = s[i.*];
        if (ch == fim and i.* > ini) {
            i.* += 1;
            return n;
        }
        if (!std.ascii.isDigit(ch)) return null;
        n = n * 10 + (ch - '0');
    }
    return null;
}

test "ppm: só o formato exato passa" {
    const bom = "P6\n2 1\n255\n\x01\x02\x03\x04\x05\x06";
    const im = ler(bom).?;
    try std.testing.expectEqual(@as(u32, 2), im.w);
    try std.testing.expectEqualSlices(u8, "\x01\x02\x03\x04\x05\x06", im.rgb);
    const ruins = [_][]const u8{
        "",                              "P6",                             "P6\n",               "P6\n2 1\n255\n\x01\x02\x03", bom ++ "x",
        "P5\n2 1\n255\n123456",          "P6\n0 1\n255\n",                "P6\n-2 1\n255\n12",  "P6\n4294967297 1\n255\n123", "P6\n99999 99999\n255\n1",
        "P6\n65536 65536\n255\n",        "P6\n2 1\n65535\n123456",        "P6\n 2 1\n255\n12",  "P6\n2  1\n255\n123456",      "P6\n#c\n2 1\n255\n123456",
        "P6\n5000 1\n255\n" ++ "\x00",
    };
    for (ruins) |r| try std.testing.expect(ler(r) == null);
    var prng = std.Random.DefaultPrng.init(7);
    for (0..20_000) |_| {
        var b = bom.*;
        b[prng.random().uintLessThan(usize, 11)] = prng.random().int(u8);
        if (ler(&b)) |x| try std.testing.expectEqual(@as(usize, x.w) * x.h * 3, x.rgb.len);
    }
}
