//! A câmera, do lado que não toca no aparelho (testável): qual modo pedir (formato,
//! tamanho e quadros por segundo) entre os que a câmera oferece, o tamanho em que o vídeo
//! sai, a taxa de cada resolução, as conversões para o I420 que o codificador recebe (YUYV,
//! NV12 e os planos que o decodificador de MJPEG devolve), a redução de tamanho, a imagem
//! RGBA da prévia e o padrão de teste da câmera de mentira (demonstração e testes).
//!
//! I420: o plano Y (w×h) seguido do U e do V (w/2 × h/2 cada), w e h pares.
const std = @import("std");

pub const Formato = enum(u8) {
    nv12,
    yuyv,
    mjpeg,

    pub fn fourcc(f: Formato) u32 {
        return switch (f) {
            .nv12 => cc("NV12"),
            .yuyv => cc("YUYV"),
            .mjpeg => cc("MJPG"),
        };
    }

    pub fn deFourcc(v: u32) ?Formato {
        for (std.enums.values(Formato)) |x| if (x.fourcc() == v) return x;
        return null;
    }
};

pub fn cc(comptime s: *const [4]u8) u32 {
    return @as(u32, s[0]) | @as(u32, s[1]) << 8 | @as(u32, s[2]) << 16 | @as(u32, s[3]) << 24;
}

pub const Modo = struct { formato: Formato, w: u16, h: u16, fps: u8 };
pub const Alvo = struct { w: u16, h: u16, fps: u8 };

/// Configurações → Voz → Vídeo: 0 = 480p, 1 = 720p; 0 = 15 qps, 1 = 30 qps.
pub fn alvo(resolucao: u8, qps: u8) Alvo {
    return .{
        .w = if (resolucao == 0) 640 else 1280,
        .h = if (resolucao == 0) 480 else 720,
        .fps = if (qps == 0) 15 else 30,
    };
}

/// A nota de um modo (menor é melhor): chegar aos quadros por segundo vem antes de tudo,
/// depois a altura (acima do alvo se reduz; abaixo perde qualidade, conta o dobro), a
/// largura, quadros a mais e, por último, o formato (sem compressão gasta menos processador).
fn nota(m: Modo, a: Alvo) u64 {
    const fps_falta: u64 = if (m.fps >= a.fps) 0 else a.fps - m.fps;
    const fps_sobra: u64 = if (m.fps >= a.fps) m.fps - a.fps else 0;
    const dh: u64 = if (m.h >= a.h) m.h - a.h else (@as(u64, a.h) - m.h) * 2;
    const dw: u64 = if (m.w >= a.w) m.w - a.w else a.w - m.w;
    const fmt: u64 = @intFromEnum(m.formato);
    return fps_falta << 48 | @as(u64, @min(dh, 0xFFFF)) << 32 | @as(u64, @min(dw, 0xFFFF)) << 16 | @as(u64, @min(fps_sobra, 0xFF)) << 8 | fmt;
}

/// O melhor modo para o alvo. null: nenhum (lista vazia, ou nada que dê para usar).
pub fn escolhe(modos: []const Modo, a: Alvo) ?Modo {
    var melhor: ?Modo = null;
    var nm: u64 = std.math.maxInt(u64);
    for (modos) |m| {
        if (m.w < 16 or m.h < 16 or m.fps == 0 or m.w > 4096 or m.h > 4096) continue;
        const n = nota(m, a);
        if (n < nm) {
            nm = n;
            melhor = m;
        }
    }
    return melhor;
}

/// O tamanho em que o vídeo sai: o da câmera, reduzido até a altura do alvo (sem
/// distorcer), sempre par.
pub fn tamanhoSaida(m: Modo, a: Alvo) [2]u16 {
    var w: u32 = m.w;
    var h: u32 = m.h;
    if (h > a.h) {
        w = (w * a.h + h / 2) / h;
        h = a.h;
    }
    return .{ @intCast(@max(2, w & ~@as(u32, 1))), @intCast(@max(2, h & ~@as(u32, 1))) };
}

/// A taxa do codificador para o tamanho e os quadros por segundo (como o cliente oficial,
/// mais ou menos): 480p30 1 Mbps, 720p30 2,5 Mbps; a 15 qps, dois terços.
pub fn taxa(w: u32, h: u32, fps: u32) u32 {
    const px = @as(u64, w) * h;
    const base: u64 = if (px >= 1280 * 720) 2_500_000 else if (px >= 640 * 480) 1_000_000 else 600_000;
    return @intCast(if (fps <= 15) base * 2 / 3 else base);
}

pub fn tamanhoI420(w: u32, h: u32) usize {
    return @as(usize, w) * h + 2 * (@as(usize, w / 2) * (h / 2));
}

pub const Planos = struct { y: []u8, u: []u8, v: []u8 };

pub fn planos(buf: []u8, w: u32, h: u32) Planos {
    const ys = @as(usize, w) * h;
    const cs = @as(usize, w / 2) * (h / 2);
    return .{ .y = buf[0..ys], .u = buf[ys..][0..cs], .v = buf[ys + cs ..][0..cs] };
}

/// YUYV (Y0 U Y1 V a cada dois pixels) para I420: o croma de duas linhas vira um.
pub fn yuyvParaI420(src: []const u8, stride: usize, w: u32, h: u32, dst: []u8) void {
    const p = planos(dst, w, h);
    const cw = w / 2;
    for (0..h) |y| {
        const linha = src[y * stride ..][0 .. w * 2];
        for (0..w) |x| p.y[y * w + x] = linha[x * 2];
        if (y % 2 == 1) {
            const cima = src[(y - 1) * stride ..][0 .. w * 2];
            const cy = y / 2;
            for (0..cw) |x| {
                p.u[cy * cw + x] = media(cima[x * 4 + 1], linha[x * 4 + 1]);
                p.v[cy * cw + x] = media(cima[x * 4 + 3], linha[x * 4 + 3]);
            }
        }
    }
}

fn media(a: u8, b: u8) u8 {
    return @intCast((@as(u16, a) + b + 1) / 2);
}

/// NV12 (o plano Y e o UV intercalado) para I420.
pub fn nv12ParaI420(y_src: []const u8, y_stride: usize, uv_src: []const u8, uv_stride: usize, w: u32, h: u32, dst: []u8) void {
    const p = planos(dst, w, h);
    for (0..h) |y| @memcpy(p.y[y * w ..][0..w], y_src[y * y_stride ..][0..w]);
    const cw = w / 2;
    for (0..h / 2) |y| {
        const l = uv_src[y * uv_stride ..][0 .. cw * 2];
        for (0..cw) |x| {
            p.u[y * cw + x] = l[x * 2];
            p.v[y * cw + x] = l[x * 2 + 1];
        }
    }
}

/// Planos separados (o MJPEG decodificado: 4:2:0, 4:2:2 ou 4:4:4) para I420.
/// `sx`/`sy`: o croma tem 1/2^sx da largura e 1/2^sy da altura.
pub fn planarParaI420(ys: []const u8, ystride: usize, us: []const u8, vs: []const u8, cstride: usize, sx: u1, sy: u1, w: u32, h: u32, dst: []u8) void {
    const p = planos(dst, w, h);
    for (0..h) |y| @memcpy(p.y[y * w ..][0..w], ys[y * ystride ..][0..w]);
    const cw = w / 2;
    for (0..h / 2) |y| {
        const l0 = (y * 2) >> sy;
        const l1 = @min((y * 2 + 1) >> sy, ((h - 1) >> sy));
        for (0..cw) |x| {
            const cx = (x * 2) >> sx;
            p.u[y * cw + x] = media(us[l0 * cstride + cx], us[l1 * cstride + cx]);
            p.v[y * cw + x] = media(vs[l0 * cstride + cx], vs[l1 * cstride + cx]);
        }
    }
}

/// I420 para NV12 (o que a placa de vídeo quer).
pub fn i420ParaNv12(src: []const u8, w: u32, h: u32, dst: []u8) void {
    const ys = @as(usize, w) * h;
    @memcpy(dst[0..ys], src[0..ys]);
    const p = planos(@constCast(src), w, h);
    const cs = p.u.len;
    for (0..cs) |i| {
        dst[ys + i * 2] = p.u[i];
        dst[ys + i * 2 + 1] = p.v[i];
    }
}

/// Reduz um I420 de sw×sh para dw×dh (o pixel mais perto; serve para descer de 1080p ou de
/// 960p para o alvo).
pub fn reduzI420(src: []const u8, sw: u32, sh: u32, dst: []u8, dw: u32, dh: u32) void {
    const s = planos(@constCast(src), sw, sh);
    const d = planos(dst, dw, dh);
    amostra(s.y, sw, sh, d.y, dw, dh);
    amostra(s.u, sw / 2, sh / 2, d.u, dw / 2, dh / 2);
    amostra(s.v, sw / 2, sh / 2, d.v, dw / 2, dh / 2);
}

fn amostra(src: []const u8, sw: u32, sh: u32, dst: []u8, dw: u32, dh: u32) void {
    if (dw == 0 or dh == 0) return;
    for (0..dh) |y| {
        const sy = @min(sh - 1, @as(u32, @intCast((y * sh + sh / 2) / dh)));
        for (0..dw) |x| {
            const sx = @min(sw - 1, @as(u32, @intCast((x * sw + sw / 2) / dw)));
            dst[y * dw + x] = src[@as(usize, sy) * sw + sx];
        }
    }
}

/// I420 (BT.601, faixa limitada) para RGBA num tamanho dw×dh (a prévia na tela).
pub fn i420ParaRgba(src: []const u8, w: u32, h: u32, dst: []u8, dw: u32, dh: u32) void {
    const p = planos(@constCast(src), w, h);
    const cw = w / 2;
    for (0..dh) |y| {
        const sy: usize = @min(h - 1, @as(u32, @intCast((y * h) / dh)));
        for (0..dw) |x| {
            const sx: usize = @min(w - 1, @as(u32, @intCast((x * w) / dw)));
            const yy: i32 = @as(i32, p.y[sy * w + sx]) - 16;
            const u: i32 = @as(i32, p.u[(sy / 2) * cw + sx / 2]) - 128;
            const v: i32 = @as(i32, p.v[(sy / 2) * cw + sx / 2]) - 128;
            const c = 298 * yy;
            const o = (y * dw + x) * 4;
            dst[o] = sat((c + 409 * v + 128) >> 8);
            dst[o + 1] = sat((c - 100 * u - 208 * v + 128) >> 8);
            dst[o + 2] = sat((c + 516 * u + 128) >> 8);
            dst[o + 3] = 255;
        }
    }
}

fn sat(v: i32) u8 {
    return @intCast(std.math.clamp(v, 0, 255));
}

/// RGB para YUV (BT.601, faixa limitada).
pub fn yuv(r: u8, g: u8, b: u8) [3]u8 {
    const R: i32 = r;
    const G: i32 = g;
    const B: i32 = b;
    return .{
        sat(((66 * R + 129 * G + 25 * B + 128) >> 8) + 16),
        sat(((-38 * R - 74 * G + 112 * B + 128) >> 8) + 128),
        sat(((112 * R - 94 * G - 18 * B + 128) >> 8) + 128),
    };
}

/// O padrão de teste da câmera de mentira: as barras coloridas em cima, uma faixa escura
/// com um quadrado claro que anda (um vai e vem a cada 2 s em 30 qps) e, embaixo, o
/// número do quadro em 16 quadradinhos (claro = 1). Dá para ver que o vídeo anda, que as
/// cores chegam e quantos quadros passaram.
pub fn padrao(dst: []u8, w: u32, h: u32, n: u32) void {
    const p = planos(dst, w, h);
    const barras = [_][3]u8{ .{ 235, 235, 235 }, .{ 235, 235, 16 }, .{ 16, 235, 235 }, .{ 16, 235, 16 }, .{ 235, 16, 235 }, .{ 235, 16, 16 }, .{ 16, 16, 235 } };
    var cores: [barras.len][3]u8 = undefined;
    for (barras, 0..) |b, i| cores[i] = yuv(b[0], b[1], b[2]);
    const escuro = yuv(28, 30, 40);
    const claro = yuv(250, 250, 250);
    const corte = h * 2 / 3;
    const faixa = h * 5 / 6;
    // A posição do quadrado: vai e volta.
    const lado = @max(h / 8, 4);
    const curso = w - lado;
    const fase = n % 60;
    const qx: u32 = if (curso == 0) 0 else (if (fase < 30) fase * curso / 30 else (60 - fase) * curso / 30);
    const qy = corte + (faixa - corte - @min(lado, faixa - corte)) / 2;
    for (0..h) |yi| {
        const y: u32 = @intCast(yi);
        for (0..w) |xi| {
            const x: u32 = @intCast(xi);
            var c = escuro;
            if (y < corte) {
                c = cores[@min(barras.len - 1, x * barras.len / w)];
            } else if (y < faixa) {
                if (x >= qx and x < qx + lado and y >= qy and y < qy + lado) c = claro;
            } else {
                // 16 bits do número do quadro, do mais alto para o mais baixo.
                const bit = x * 16 / w;
                const meio = (x * 16) % w;
                if ((n >> @intCast(15 - bit)) & 1 == 1 and meio > w / 64 and meio < w - w / 64) c = claro;
            }
            p.y[yi * w + xi] = c[0];
            if (y % 2 == 0 and x % 2 == 0) {
                p.u[(yi / 2) * (w / 2) + xi / 2] = c[1];
                p.v[(yi / 2) * (w / 2) + xi / 2] = c[2];
            }
        }
    }
}

// --- Testes --------------------------------------------------------------------------

const t = std.testing;

test "câmera: escolher o modo pelo alvo (quadros por segundo, altura, largura, formato)" {
    const modos = [_]Modo{
        .{ .formato = .yuyv, .w = 1280, .h = 720, .fps = 10 },
        .{ .formato = .mjpeg, .w = 1280, .h = 720, .fps = 30 },
        .{ .formato = .yuyv, .w = 640, .h = 480, .fps = 30 },
        .{ .formato = .mjpeg, .w = 640, .h = 480, .fps = 30 },
        .{ .formato = .mjpeg, .w = 1920, .h = 1080, .fps = 30 },
        .{ .formato = .mjpeg, .w = 960, .h = 720, .fps = 30 },
        .{ .formato = .yuyv, .w = 320, .h = 240, .fps = 30 },
    };
    // 720p30: o MJPEG, porque o YUYV não passa de 10 qps nesse tamanho; o 16:9 antes do 4:3.
    try t.expectEqual(Modo{ .formato = .mjpeg, .w = 1280, .h = 720, .fps = 30 }, escolhe(&modos, alvo(1, 1)).?);
    // 480p30: o YUYV ganha do MJPEG no mesmo tamanho (sem descompactar).
    try t.expectEqual(Modo{ .formato = .yuyv, .w = 640, .h = 480, .fps = 30 }, escolhe(&modos, alvo(0, 1)).?);
    // 720p15: o YUYV de 10 qps ainda não chega; continua o MJPEG.
    try t.expectEqual(Formato.mjpeg, escolhe(&modos, alvo(1, 0)).?.formato);
    // Só tamanhos maiores: o mais perto acima, e o vídeo sai reduzido sem distorcer.
    const grandes = [_]Modo{ .{ .formato = .mjpeg, .w = 1920, .h = 1080, .fps = 30 }, .{ .formato = .mjpeg, .w = 2560, .h = 1440, .fps = 30 } };
    const g = escolhe(&grandes, alvo(1, 1)).?;
    try t.expectEqual(@as(u16, 1080), g.h);
    try t.expectEqual([2]u16{ 1280, 720 }, tamanhoSaida(g, alvo(1, 1)));
    try t.expectEqual([2]u16{ 640, 480 }, tamanhoSaida(.{ .formato = .nv12, .w = 640, .h = 480, .fps = 30 }, alvo(1, 1)));
    // Só um modo lento: ainda é escolhido (melhor que nada).
    const lento = [_]Modo{.{ .formato = .yuyv, .w = 1280, .h = 720, .fps = 5 }};
    try t.expectEqual(@as(u8, 5), escolhe(&lento, alvo(1, 1)).?.fps);
    // Nada que preste.
    try t.expect(escolhe(&.{}, alvo(1, 1)) == null);
    try t.expect(escolhe(&.{.{ .formato = .yuyv, .w = 0, .h = 0, .fps = 30 }}, alvo(1, 1)) == null);
    try t.expectEqual(Formato.mjpeg, Formato.deFourcc(0x47504a4d).?);
    try t.expectEqual(@as(u32, 0x56595559), Formato.yuyv.fourcc());
    try t.expect(Formato.deFourcc(0x12345678) == null);
    try t.expectEqual(@as(u32, 2_500_000), taxa(1280, 720, 30));
    try t.expectEqual(@as(u32, 666_666), taxa(640, 480, 15));
}

test "câmera: YUYV, NV12 e 4:2:2 viram o mesmo I420" {
    const gpa = t.allocator;
    const w = 8;
    const h = 4;
    // Um I420 de referência com Y = x + 10y, U = 100 + x, V = 200 - y por bloco 2×2.
    var ref: [tamanhoI420(w, h)]u8 = undefined;
    const r = planos(&ref, w, h);
    for (0..h) |y| for (0..w) |x| {
        r.y[y * w + x] = @intCast(x + 10 * y);
    };
    for (0..h / 2) |y| for (0..w / 2) |x| {
        r.u[y * (w / 2) + x] = @intCast(100 + x);
        r.v[y * (w / 2) + x] = @intCast(200 - y);
    };
    // YUYV com o mesmo croma nas duas linhas de cada bloco e uma folga no fim da linha.
    const stride = w * 2 + 6;
    var yuyv: [stride * h]u8 = @splat(0xEE);
    for (0..h) |y| for (0..w / 2) |x| {
        yuyv[y * stride + x * 4 + 0] = r.y[y * w + x * 2];
        yuyv[y * stride + x * 4 + 1] = r.u[(y / 2) * (w / 2) + x];
        yuyv[y * stride + x * 4 + 2] = r.y[y * w + x * 2 + 1];
        yuyv[y * stride + x * 4 + 3] = r.v[(y / 2) * (w / 2) + x];
    };
    var out: [tamanhoI420(w, h)]u8 = undefined;
    yuyvParaI420(&yuyv, stride, w, h, &out);
    try t.expectEqualSlices(u8, &ref, &out);
    // NV12, com o stride maior que a largura.
    var nv: [(w + 4) * h + (w + 4) * (h / 2)]u8 = @splat(0xEE);
    for (0..h) |y| @memcpy(nv[y * (w + 4) ..][0..w], r.y[y * w ..][0..w]);
    const uv = nv[(w + 4) * h ..];
    for (0..h / 2) |y| for (0..w / 2) |x| {
        uv[y * (w + 4) + x * 2] = r.u[y * (w / 2) + x];
        uv[y * (w + 4) + x * 2 + 1] = r.v[y * (w / 2) + x];
    };
    @memset(&out, 0);
    nv12ParaI420(&nv, w + 4, uv, w + 4, w, h, &out);
    try t.expectEqualSlices(u8, &ref, &out);
    // 4:2:2 planar (o croma com a altura inteira), como o MJPEG costuma vir.
    var u_meio: [(w / 2) * h]u8 = undefined;
    var v_meio: [(w / 2) * h]u8 = undefined;
    for (0..h) |y| for (0..w / 2) |x| {
        u_meio[y * (w / 2) + x] = r.u[(y / 2) * (w / 2) + x];
        v_meio[y * (w / 2) + x] = r.v[(y / 2) * (w / 2) + x];
    };
    @memset(&out, 0);
    planarParaI420(r.y, w, &u_meio, &v_meio, w / 2, 1, 0, w, h, &out);
    try t.expectEqualSlices(u8, &ref, &out);
    // E de volta para NV12.
    var nv2: [tamanhoI420(w, h)]u8 = undefined;
    i420ParaNv12(&ref, w, h, &nv2);
    try t.expectEqual(r.u[1], nv2[w * h + 2]);
    try t.expectEqual(r.v[1], nv2[w * h + 3]);
    // Reduzir pela metade pega um pixel de cada 2×2.
    var meio: [tamanhoI420(w / 2, h / 2)]u8 = undefined;
    reduzI420(&ref, w, h, &meio, w / 2, h / 2);
    try t.expectEqual(r.y[1 * w + 1], meio[0]);
    _ = gpa;
}

test "câmera: o padrão de teste anda, tem cores e vira RGBA" {
    const w = 64;
    const h = 48;
    var a: [tamanhoI420(w, h)]u8 = undefined;
    var b: [tamanhoI420(w, h)]u8 = undefined;
    padrao(&a, w, h, 0);
    padrao(&b, w, h, 7);
    try t.expect(!std.mem.eql(u8, &a, &b));
    // A primeira barra é branca e a última azul.
    var rgba: [w * h * 4]u8 = undefined;
    i420ParaRgba(&a, w, h, &rgba, w, h);
    try t.expect(rgba[0] > 220 and rgba[1] > 220 and rgba[2] > 220);
    const o = (w - 1) * 4;
    try t.expect(rgba[o + 2] > 200 and rgba[o] < 60 and rgba[o + 1] < 60);
    try t.expectEqual(@as(u8, 255), rgba[3]);
    // Menor que o vídeo: só amostra.
    var pequeno: [16 * 12 * 4]u8 = undefined;
    i420ParaRgba(&a, w, h, &pequeno, 16, 12);
    try t.expect(pequeno[0] > 220);
}
