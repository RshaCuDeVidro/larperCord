//! As imagens dos enfeites da demonstração (net/fake_enfeites.zig), desenhadas na hora
//! pelo carregador de imagens como as outras "demo:…": a arte da plaquinha
//! ("demo:np:N", 16:3, transparente à esquerda), a decoração do avatar ("demo:deco:N",
//! um aro com o meio vazio), o emblema da tag ("demo:tag:N") e o efeito do perfil
//! ("demo:fx:N" animado, "demo:fxs:N" parado), na tela de 450×880 do Discord.
const std = @import("std");
const images = @import("images.zig");

const alloc = std.heap.c_allocator;
const Pixels = images.Pixels;
const PixFrame = images.PixFrame;

/// Cabendo em max_w×max_h, sem passar do tamanho de base.
fn caber(bw: usize, bh: usize, max_w: u16, max_h: u16) [2]usize {
    const k = @min(1.0, @min(@as(f32, @floatFromInt(max_w)) / @as(f32, @floatFromInt(bw)), @as(f32, @floatFromInt(max_h)) / @as(f32, @floatFromInt(bh))));
    return .{ @max(1, @as(usize, @intFromFloat(@round(@as(f32, @floatFromInt(bw)) * k)))), @max(1, @as(usize, @intFromFloat(@round(@as(f32, @floatFromInt(bh)) * k)))) };
}

/// Pinta `col` com opacidade `a` por cima do pixel (alfa não pré-multiplicado).
fn sobre(o: []u8, col: [3]f32, a_in: f32) void {
    const a = std.math.clamp(a_in, 0, 1);
    if (a <= 0) return;
    const da = @as(f32, @floatFromInt(o[3])) / 255;
    const oa = a + da * (1 - a);
    if (oa <= 0) return;
    for (0..3) |i| {
        const dc = @as(f32, @floatFromInt(o[i])) / 255;
        const v = (col[i] * a + dc * da * (1 - a)) / oa;
        o[i] = @intFromFloat(std.math.clamp(v, 0, 1) * 255 + 0.5);
    }
    o[3] = @intFromFloat(std.math.clamp(oa, 0, 1) * 255 + 0.5);
}

fn hsv(h: f32, s: f32, v: f32) [3]f32 {
    const k = [3]f32{ 5, 3, 1 };
    var out: [3]f32 = undefined;
    for (0..3) |i| {
        const t = @mod(k[i] + h * 6, 6);
        out[i] = v - v * s * std.math.clamp(@min(t, 4 - t), 0, 1);
    }
    return out;
}

fn suave(e0: f32, e1: f32, x: f32) f32 {
    const t = std.math.clamp((x - e0) / (e1 - e0), 0, 1);
    return t * t * (3 - 2 * t);
}

/// Uma bolinha macia de raio `r` (em pixels) centrada em (cx, cy).
fn bolinha(px: []u8, w: usize, h: usize, cx: f32, cy: f32, r: f32, col: [3]f32, a: f32) void {
    const x0: usize = @intFromFloat(std.math.clamp(cx - r - 1, 0, @as(f32, @floatFromInt(w))));
    const x1: usize = @intFromFloat(std.math.clamp(cx + r + 2, 0, @as(f32, @floatFromInt(w))));
    const y0: usize = @intFromFloat(std.math.clamp(cy - r - 1, 0, @as(f32, @floatFromInt(h))));
    const y1: usize = @intFromFloat(std.math.clamp(cy + r + 2, 0, @as(f32, @floatFromInt(h))));
    for (y0..y1) |y| for (x0..x1) |x| {
        const dx = @as(f32, @floatFromInt(x)) + 0.5 - cx;
        const dy = @as(f32, @floatFromInt(y)) + 0.5 - cy;
        const d = @sqrt(dx * dx + dy * dy);
        sobre(px[(y * w + x) * 4 ..][0..4], col, a * (1 - suave(r * 0.6, r, d)));
    };
}

/// Uma estrelinha de quatro pontas (o brilho do efeito).
fn estrela(px: []u8, w: usize, h: usize, cx: f32, cy: f32, r: f32, col: [3]f32, a: f32) void {
    if (a <= 0.01 or r < 0.5) return;
    const x0: usize = @intFromFloat(std.math.clamp(cx - r - 1, 0, @as(f32, @floatFromInt(w))));
    const x1: usize = @intFromFloat(std.math.clamp(cx + r + 2, 0, @as(f32, @floatFromInt(w))));
    const y0: usize = @intFromFloat(std.math.clamp(cy - r - 1, 0, @as(f32, @floatFromInt(h))));
    const y1: usize = @intFromFloat(std.math.clamp(cy + r + 2, 0, @as(f32, @floatFromInt(h))));
    for (y0..y1) |y| for (x0..x1) |x| {
        const dx = @abs(@as(f32, @floatFromInt(x)) + 0.5 - cx) / r;
        const dy = @abs(@as(f32, @floatFromInt(y)) + 0.5 - cy) / r;
        // Duas hastes finas e um miolo redondo.
        const haste = @max(1 - suave(0.0, 0.18, @min(dx, dy) * (1 + 2 * @max(dx, dy))) , 0) * (1 - suave(0.7, 1, @max(dx, dy)));
        const miolo = 1 - suave(0.1, 0.35, @sqrt(dx * dx + dy * dy));
        sobre(px[(y * w + x) * 4 ..][0..4], col, a * @max(haste, miolo));
    };
}

/// A arte da plaquinha: algodão-doce (1), céu estrelado (2) ou floresta (3), aparecendo
/// da metade para a direita.
pub fn plaquinha(n: u64, max_w: u16, max_h: u16) Pixels {
    const dims = caber(640, 120, max_w, max_h);
    const w = dims[0];
    const h = dims[1];
    const out = alloc.alloc(u8, w * h * 4) catch return .{};
    @memset(out, 0);
    const fw: f32 = @floatFromInt(w);
    const fh: f32 = @floatFromInt(h);
    var prng = std.Random.DefaultPrng.init(n *% 0x9E37 +% 11);
    const r = prng.random();
    for (0..h) |y| for (0..w) |x| {
        const u = @as(f32, @floatFromInt(x)) / fw;
        const v = @as(f32, @floatFromInt(y)) / fh;
        const ramp = suave(0.32, 0.85, u);
        const o = out[(y * w + x) * 4 ..][0..4];
        switch (n) {
            2 => sobre(o, hsv(0.58 - 0.06 * v, 0.7, 0.55 + 0.3 * (1 - v)), ramp * 0.85),
            3 => {
                const morro = 0.55 + 0.16 * @sin(u * 13 + 1.3) + 0.08 * @sin(u * 31);
                if (v > morro) sobre(o, hsv(0.3 + 0.04 * @sin(u * 9), 0.65, 0.45 + 0.15 * (v - morro)), ramp);
                const atras = 0.42 + 0.12 * @sin(u * 7 + 0.4);
                if (v > atras and v <= morro) sobre(o, hsv(0.36, 0.45, 0.32), ramp * 0.7);
            },
            else => sobre(o, hsv(0.9 - 0.08 * u, 0.35, 1), ramp * 0.35),
        }
    };
    // Nuvens (1), estrelas (2) ou folhinhas (3) espalhadas do lado direito.
    for (0..18) |_| {
        const cx = fw * (0.5 + 0.5 * r.float(f32));
        const cy = fh * r.float(f32);
        const k = suave(0.45, 0.85, cx / fw);
        switch (n) {
            2 => estrela(out, w, h, cx, cy, fh * (0.05 + 0.08 * r.float(f32)), .{ 1, 1, 0.9 }, k),
            3 => bolinha(out, w, h, cx, cy, fh * (0.04 + 0.05 * r.float(f32)), hsv(0.22 + 0.1 * r.float(f32), 0.7, 0.8), k * 0.9),
            else => bolinha(out, w, h, cx, cy, fh * (0.12 + 0.2 * r.float(f32)), hsv(0.85 + 0.1 * r.float(f32), 0.45, 1), k * 0.6),
        }
    }
    return single(out, w, h);
}

/// A decoração do avatar: uma auréola dourada (1) ou uma coroa de folhas (2), com o meio
/// vazio para a foto aparecer.
pub fn decoracao(n: u64, max_w: u16, max_h: u16) Pixels {
    const dims = caber(240, 240, max_w, max_h);
    const s = @min(dims[0], dims[1]);
    const out = alloc.alloc(u8, s * s * 4) catch return .{};
    @memset(out, 0);
    const fs: f32 = @floatFromInt(s);
    if (n == 2) {
        // Folhas em volta da metade de cima.
        var i: usize = 0;
        while (i < 13) : (i += 1) {
            const ang = std.math.pi * (1.05 + 0.9 * @as(f32, @floatFromInt(i)) / 12);
            const cx = fs * (0.5 + 0.43 * @cos(ang));
            const cy = fs * (0.5 + 0.43 * @sin(ang));
            bolinha(out, s, s, cx, cy, fs * 0.06, hsv(0.27 + 0.03 * @as(f32, @floatFromInt(i % 3)), 0.7, 0.75), 1);
            bolinha(out, s, s, cx, cy - fs * 0.015, fs * 0.03, hsv(0.25, 0.4, 0.95), 0.8);
        }
        bolinha(out, s, s, fs * 0.5, fs * 0.08, fs * 0.05, .{ 0.95, 0.35, 0.45 }, 1);
    } else {
        // A auréola: uma elipse dourada sobre a cabeça e um brilho em volta.
        for (0..s) |y| for (0..s) |x| {
            const u = (@as(f32, @floatFromInt(x)) + 0.5) / fs - 0.5;
            const v = (@as(f32, @floatFromInt(y)) + 0.5) / fs - 0.1;
            const e = @sqrt((u / 0.3) * (u / 0.3) + (v / 0.07) * (v / 0.07));
            const aro = 1 - suave(0.1, 0.32, @abs(e - 1));
            const brilho = (1 - suave(0, 0.9, @abs(e - 1))) * 0.35;
            sobre(out[(y * s + x) * 4 ..][0..4], .{ 1, 0.84, 0.35 }, @max(aro, brilho));
        };
        for (0..6) |i| {
            const ang = std.math.tau * @as(f32, @floatFromInt(i)) / 6 + 0.4;
            estrela(out, s, s, fs * (0.5 + 0.46 * @cos(ang)), fs * (0.5 + 0.46 * @sin(ang)), fs * 0.06, .{ 1, 0.95, 0.7 }, 0.9);
        }
    }
    return single(out, s, s);
}

/// O emblema da tag do servidor: um losango com a cor de cada um.
pub fn emblema(n: u64, max_w: u16, max_h: u16) Pixels {
    const dims = caber(64, 64, max_w, max_h);
    const s = @min(dims[0], dims[1]);
    const out = alloc.alloc(u8, s * s * 4) catch return .{};
    @memset(out, 0);
    const fs: f32 = @floatFromInt(s);
    const hue: f32 = switch (n) {
        1 => 0.08,
        2 => 0.33,
        else => 0.78,
    };
    for (0..s) |y| for (0..s) |x| {
        const u = (@as(f32, @floatFromInt(x)) + 0.5) / fs - 0.5;
        const v = (@as(f32, @floatFromInt(y)) + 0.5) / fs - 0.5;
        const dd = @abs(u) + @abs(v);
        const a = 1 - suave(0.42, 0.47, dd);
        const col = hsv(hue, 0.75, 0.95 - 0.35 * (v + 0.5));
        const o = out[(y * s + x) * 4 ..][0..4];
        sobre(o, col, a);
        sobre(o, .{ 1, 1, 1 }, (1 - suave(0.08, 0.14, @sqrt(u * u + v * v))) * 0.9);
    };
    return single(out, s, s);
}

/// O efeito do perfil: estrelinhas que piscam e somem (1, toca uma vez) ou pétalas
/// caindo (2, em volta). `parado`: um quadro só, para "Reduzir movimento".
pub fn efeito(n: u64, max_w: u16, max_h: u16, stop: *std.atomic.Value(bool), parado: bool) Pixels {
    const dims = caber(450, 880, @min(max_w, 360), @min(max_h, 704));
    const w = dims[0];
    const h = dims[1];
    const total: usize = if (parado) 1 else 16;
    const frames = alloc.alloc(PixFrame, total) catch return .{};
    const fw: f32 = @floatFromInt(w);
    const fh: f32 = @floatFromInt(h);
    for (0..total) |f| {
        const out = (if (stop.load(.acquire)) null else alloc.alloc(u8, w * h * 4) catch null) orelse {
            for (frames[0..f]) |fr| alloc.free(fr.data);
            alloc.free(frames);
            return .{};
        };
        @memset(out, 0);
        // O parado é o quadro do meio.
        const t = if (parado) @as(f32, 0.4) else @as(f32, @floatFromInt(f)) / @as(f32, @floatFromInt(total));
        var prng = std.Random.DefaultPrng.init(n *% 0x51ED +% 3);
        const r = prng.random();
        if (n == 2) {
            for (0..26) |_| {
                const x0 = r.float(f32);
                const y0 = r.float(f32);
                const fase = r.float(f32) * std.math.tau;
                const y = @mod(y0 + t * 0.35, 1.0);
                const x = x0 + 0.03 * @sin(fase + t * std.math.tau);
                const raio = fw * (0.012 + 0.012 * r.float(f32));
                bolinha(out, w, h, x * fw, y * fh, raio, hsv(0.93 + 0.05 * r.float(f32), 0.35, 1), 0.85);
                bolinha(out, w, h, x * fw + raio * 0.6, y * fh, raio * 0.7, hsv(0.95, 0.25, 1), 0.7);
            }
        } else {
            // Mais estrelas em cima (em volta do banner) e nas bordas; some no fim.
            const fim = 1 - suave(0.7, 1.0, t);
            for (0..34) |i| {
                const x0 = r.float(f32);
                const y0 = std.math.pow(f32, r.float(f32), 1.8);
                const fase = r.float(f32);
                const pisca = @max(0, @sin((t * 2 + fase) * std.math.tau));
                const borda = if (x0 < 0.15 or x0 > 0.85 or y0 < 0.3) @as(f32, 1) else 0.45;
                const col: [3]f32 = switch (i % 3) {
                    0 => .{ 1, 1, 1 },
                    1 => .{ 1, 0.8, 0.95 },
                    else => .{ 1, 0.9, 0.6 },
                };
                estrela(out, w, h, x0 * fw, y0 * fh, fw * (0.018 + 0.03 * r.float(f32)) * (0.6 + 0.4 * pisca), col, pisca * borda * (if (parado) 1 else fim));
            }
        }
        frames[f] = .{ .data = out, .delay_ms = 120 };
    }
    return .{ .frames = frames, .w = @intCast(w), .h = @intCast(h) };
}

fn single(data: []u8, w: usize, h: usize) Pixels {
    const fr = alloc.alloc(PixFrame, 1) catch {
        alloc.free(data);
        return .{};
    };
    fr[0] = .{ .data = data, .delay_ms = 0 };
    return .{ .frames = fr, .w = @intCast(w), .h = @intCast(h) };
}
