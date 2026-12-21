//! Desenho em pixels para as anotações do editor de imagem (core/anotacao.zig,
//! ui/editor_imagem.zig), em RGBA de 8 bits sem alfa pré-multiplicado: traço com
//! espessura e pontas redondas, polígono cheio, elipse cheia e retângulo cheio ou só a
//! borda, com a borda suavizada pela cobertura de cada pixel. E o texto: as letras (que
//! vêm de quem chama, ver `Fonte`) com contorno ou sombra, para ler em qualquer fundo.
//!
//! Cada pintura junta as formas numa máscara (a maior cobertura de cada pixel) e mistura a
//! cor uma vez só: onde a seta encontra a ponta, ou onde o marca-texto passa de novo por
//! cima de si mesmo, a cor translúcida não escurece. A máscara vai em faixas de até 1 MB,
//! então uma forma do tamanho de uma foto de 20 megapixels não pede 20 MB de uma vez.
const std = @import("std");

pub const P = struct {
    x: f32 = 0,
    y: f32 = 0,

    pub fn mais(a: P, b: P) P {
        return .{ .x = a.x + b.x, .y = a.y + b.y };
    }
    pub fn menos(a: P, b: P) P {
        return .{ .x = a.x - b.x, .y = a.y - b.y };
    }
    pub fn vezes(a: P, k: f32) P {
        return .{ .x = a.x * k, .y = a.y * k };
    }
    pub fn comprimento(a: P) f32 {
        return @sqrt(a.x * a.x + a.y * a.y);
    }
};

/// R, G, B e alfa.
pub const Cor = [4]u8;

pub const Imagem = struct {
    px: []u8,
    w: u32,
    h: u32,
};

/// Uma linha quebrada de espessura `esp`, com as pontas e as juntas redondas. Um ponto
/// só é um círculo. `retas`: as duas pontas cortadas retas no primeiro e no último ponto
/// (o marca-texto, como a tela desenha a linha dele).
pub const Traco = struct {
    pts: []const P,
    esp: f32,
    fechado: bool = false,
    retas: bool = false,
    /// O corte das pontas retas do traço inteiro, que `cobrir` passa a cada segmento.
    pontas: ?Pontas = null,
};

/// As pontas retas de um traço: no primeiro ponto (`a`) e no último (`b`), cada uma com a
/// direção para dentro do traço. Só valem perto da ponta (até `esp`/2 e um pouco): o
/// traço que volta e passa atrás do começo não é cortado.
pub const Pontas = struct {
    a: P,
    ua: P,
    b: P,
    ub: P,

    /// As pontas de `pts` (null: menos de dois pontos diferentes).
    fn de(pts: []const P) ?Pontas {
        if (pts.len < 2) return null;
        const a = pts[0];
        const b = pts[pts.len - 1];
        const ua = rumoAte(a, pts[1..]) orelse return null;
        var i = pts.len - 1;
        var ub: ?P = null;
        while (i > 0 and ub == null) {
            i -= 1;
            const d = pts[i].menos(b);
            const l = d.comprimento();
            if (l > 1e-4) ub = d.vezes(1 / l);
        }
        return .{ .a = a, .ua = ua, .b = b, .ub = ub orelse return null };
    }

    /// A direção de `a` até o primeiro ponto diferente dele.
    fn rumoAte(a: P, pts: []const P) ?P {
        for (pts) |p| {
            const d = p.menos(a);
            const l = d.comprimento();
            if (l > 1e-4) return d.vezes(1 / l);
        }
        return null;
    }

    /// Quanto do pixel de centro `p` fica do lado de dentro dos dois cortes (a borda
    /// suavizada em um pixel), num traço de raio `r`.
    fn fator(pp: Pontas, p: P, r: f32) f32 {
        const zona = r + 1.5;
        var f: f32 = 1;
        for ([_][2]P{ .{ pp.a, pp.ua }, .{ pp.b, pp.ub } }) |cu| {
            const d = p.menos(cu[0]);
            if (d.comprimento() > zona) continue;
            f *= std.math.clamp(d.x * cu[1].x + d.y * cu[1].y + 0.5, 0, 1);
        }
        return f;
    }
};

pub const Forma = union(enum) {
    traco: Traco,
    /// Cheio (a ponta da seta).
    poligono: []const P,
    elipse: struct { c: P, rx: f32, ry: f32 },
    /// Entre os cantos `a` e `b`: cheio com `esp` 0, senão só a borda, com a linha no
    /// meio dela (como o ImGui desenha na tela).
    retangulo: struct { a: P, b: P, esp: f32 = 0 },

    /// A caixa (x0, y0, x1, y1) com o que a borda suavizada alcança.
    fn limites(f: Forma) [4]f32 {
        var b: [4]f32 = .{ std.math.inf(f32), std.math.inf(f32), -std.math.inf(f32), -std.math.inf(f32) };
        const folga: f32 = 1;
        switch (f) {
            .traco => |t| {
                for (t.pts) |p| incluir(&b, p);
                return crescer(b, t.esp / 2 + folga);
            },
            .poligono => |pts| {
                for (pts) |p| incluir(&b, p);
                return crescer(b, folga);
            },
            .elipse => |e| return .{ e.c.x - e.rx - folga, e.c.y - e.ry - folga, e.c.x + e.rx + folga, e.c.y + e.ry + folga },
            .retangulo => |r| {
                incluir(&b, r.a);
                incluir(&b, r.b);
                return crescer(b, r.esp / 2 + folga);
            },
        }
    }
};

fn incluir(b: *[4]f32, p: P) void {
    b[0] = @min(b[0], p.x);
    b[1] = @min(b[1], p.y);
    b[2] = @max(b[2], p.x);
    b[3] = @max(b[3], p.y);
}

fn crescer(b: [4]f32, k: f32) [4]f32 {
    return .{ b[0] - k, b[1] - k, b[2] + k, b[3] + k };
}

/// A distância de `p` ao segmento `a`–`b`.
pub fn distSegmento(p: P, a: P, b: P) f32 {
    const ab = b.menos(a);
    const ap = p.menos(a);
    const l2 = ab.x * ab.x + ab.y * ab.y;
    const t = if (l2 <= 1e-12) 0 else std.math.clamp((ap.x * ab.x + ap.y * ab.y) / l2, 0, 1);
    return p.menos(a.mais(ab.vezes(t))).comprimento();
}

/// A distância de `p` à linha quebrada `pts` (fechada: o último ponto liga no primeiro).
pub fn distLinha(p: P, pts: []const P, fechado: bool) f32 {
    if (pts.len == 0) return std.math.inf(f32);
    if (pts.len == 1) return p.menos(pts[0]).comprimento();
    var d = std.math.inf(f32);
    for (0..pts.len - 1) |i| d = @min(d, distSegmento(p, pts[i], pts[i + 1]));
    if (fechado) d = @min(d, distSegmento(p, pts[pts.len - 1], pts[0]));
    return d;
}

/// `p` dentro do polígono (pela regra par-ímpar).
pub fn dentroPoligono(p: P, pts: []const P) bool {
    var dentro = false;
    var j = pts.len - 1;
    for (pts, 0..) |a, i| {
        const b = pts[j];
        if ((a.y > p.y) != (b.y > p.y) and p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x) dentro = !dentro;
        j = i;
    }
    return dentro;
}

/// A ponta de uma seta de `a` até `b` com a linha de espessura `esp`: o triângulo (a
/// ponta em `b`) e onde a linha termina, no meio da base. Numa seta curta a ponta
/// encolhe para caber.
pub fn pontaSeta(a: P, b: P, esp: f32) struct { tri: [3]P, base: P } {
    const d = b.menos(a);
    const l = d.comprimento();
    if (l < 1e-3) return .{ .tri = .{ b, b, b }, .base = b };
    const u = d.vezes(1 / l);
    const n: P = .{ .x = -u.y, .y = u.x };
    const comp = @min(@max(esp * 3.2, esp + 8), l * 0.6);
    const meia = @max(comp * 0.55, esp * 0.9);
    const base = b.menos(u.vezes(comp));
    return .{ .tri = .{ b, base.mais(n.vezes(meia)), base.menos(n.vezes(meia)) }, .base = base.mais(u.vezes(@min(comp * 0.3, esp * 0.5))) };
}

/// Os pontos de uma elipse em volta de `c` (para a borda como um traço fechado).
pub fn pontosElipse(c: P, rx: f32, ry: f32, out: []P) []P {
    const n = out.len;
    for (out, 0..) |*p, i| {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n)) * 2 * std.math.pi;
        p.* = .{ .x = c.x + rx * @cos(t), .y = c.y + ry * @sin(t) };
    }
    return out;
}

/// Quantos pontos uma elipse desse tamanho precisa para a borda não aparecer quebrada.
pub fn ladosElipse(rx: f32, ry: f32) usize {
    const perimetro = std.math.pi * (@abs(rx) + @abs(ry));
    return std.math.clamp(@as(usize, @intFromFloat(perimetro / 3)), 24, 720);
}

/// A cobertura (0..1) do pixel de centro `p` pela forma.
fn cobertura(f: Forma, p: P) f32 {
    switch (f) {
        .traco => |t| {
            const r = t.esp / 2;
            var k = std.math.clamp(r + 0.5 - distLinha(p, t.pts, t.fechado), 0, 1);
            if (t.pontas) |pp| k *= pp.fator(p, r);
            // Uma linha mais fina que um pixel cobre só uma parte dele.
            return k * @min(t.esp, 1);
        },
        .poligono => |pts| {
            if (pts.len < 3) return 0;
            var d = std.math.inf(f32);
            var j = pts.len - 1;
            for (pts, 0..) |a, i| {
                d = @min(d, distSegmento(p, pts[j], a));
                j = i;
            }
            return std.math.clamp(if (dentroPoligono(p, pts)) 0.5 + d else 0.5 - d, 0, 1);
        },
        .elipse => |e| {
            if (e.rx <= 0 or e.ry <= 0) return 0;
            const nx = (p.x - e.c.x) / e.rx;
            const ny = (p.y - e.c.y) / e.ry;
            const v = nx * nx + ny * ny - 1;
            const gx = 2 * nx / e.rx;
            const gy = 2 * ny / e.ry;
            const g = @sqrt(gx * gx + gy * gy);
            // A distância à borda, aproximada pelo gradiente.
            const d = if (g < 1e-6) -@min(e.rx, e.ry) else v / g;
            return std.math.clamp(0.5 - d, 0, 1);
        },
        .retangulo => |r| {
            const x0 = @min(r.a.x, r.b.x);
            const y0 = @min(r.a.y, r.b.y);
            const x1 = @max(r.a.x, r.b.x);
            const y1 = @max(r.a.y, r.b.y);
            if (r.esp <= 0) return area(p, x0, y0, x1, y1);
            const m = r.esp / 2;
            const fora = area(p, x0 - m, y0 - m, x1 + m, y1 + m);
            if (x1 - x0 <= r.esp or y1 - y0 <= r.esp) return fora;
            return std.math.clamp(fora - area(p, x0 + m, y0 + m, x1 - m, y1 - m), 0, 1);
        },
    }
}

/// Quanto do pixel de centro `p` (lado 1) fica dentro do retângulo.
fn area(p: P, x0: f32, y0: f32, x1: f32, y1: f32) f32 {
    const cx = std.math.clamp(@min(p.x + 0.5, x1) - @max(p.x - 0.5, x0), 0, 1);
    const cy = std.math.clamp(@min(p.y + 0.5, y1) - @max(p.y - 0.5, y0), 0, 1);
    return cx * cy;
}

/// Pinta a união das `formas` em `img` com `cor` (o alfa da cor vezes a cobertura).
pub fn pintar(gpa: std.mem.Allocator, img: Imagem, formas: []const Forma, cor: Cor) !void {
    if (cor[3] == 0 or formas.len == 0 or img.w == 0 or img.h == 0) return;
    var b: [4]f32 = .{ std.math.inf(f32), std.math.inf(f32), -std.math.inf(f32), -std.math.inf(f32) };
    for (formas) |f| {
        const l = f.limites();
        b = .{ @min(b[0], l[0]), @min(b[1], l[1]), @max(b[2], l[2]), @max(b[3], l[3]) };
    }
    const fw: f32 = @floatFromInt(img.w);
    const fh: f32 = @floatFromInt(img.h);
    if (!(b[0] < fw and b[1] < fh and b[2] > 0 and b[3] > 0)) return;
    const x0: u32 = @intFromFloat(@floor(@max(b[0], 0)));
    const y0: u32 = @intFromFloat(@floor(@max(b[1], 0)));
    const x1: u32 = @intFromFloat(@ceil(@min(b[2], fw)));
    const y1: u32 = @intFromFloat(@ceil(@min(b[3], fh)));
    if (x1 <= x0 or y1 <= y0) return;
    const mw = x1 - x0;
    const faixa: u32 = @max(1, @min(y1 - y0, (1 << 20) / mw));
    const mascara = try gpa.alloc(u8, @as(usize, mw) * faixa);
    defer gpa.free(mascara);
    var fy = y0;
    while (fy < y1) : (fy += faixa) {
        const fh_ = @min(faixa, y1 - fy);
        const m = mascara[0 .. @as(usize, mw) * fh_];
        @memset(m, 0);
        for (formas) |f| cobrir(f, m, x0, fy, mw, fh_);
        for (0..fh_) |yy| for (0..mw) |xx| {
            const k = m[yy * mw + xx];
            if (k == 0) continue;
            misturar(img.px[((fy + yy) * img.w + x0 + xx) * 4 ..][0..4], cor, k);
        };
    }
}

/// A cobertura da forma na faixa (`ox`, `oy`) `mw`×`mh` da máscara, ficando com a maior.
fn cobrir(f: Forma, m: []u8, ox: u32, oy: u32, mw: u32, mh: u32) void {
    switch (f) {
        // Cada segmento só olha a caixa dele: um traço comprido à mão livre custa o
        // tamanho do traço, não o da caixa dele inteira vezes os pontos.
        .traco => |t| {
            if (t.pts.len == 0) return;
            const n = if (t.pts.len == 1) 1 else if (t.fechado) t.pts.len else t.pts.len - 1;
            const pontas: ?Pontas = if (t.retas and !t.fechado) Pontas.de(t.pts) else null;
            for (0..n) |i| {
                const a = t.pts[i];
                const b = if (t.pts.len == 1) a else t.pts[(i + 1) % t.pts.len];
                const seg: Forma = .{ .traco = .{ .pts = &.{ a, b }, .esp = t.esp, .pontas = pontas } };
                cobrirCaixa(seg, m, ox, oy, mw, mh);
            }
        },
        else => cobrirCaixa(f, m, ox, oy, mw, mh),
    }
}

fn cobrirCaixa(f: Forma, m: []u8, ox: u32, oy: u32, mw: u32, mh: u32) void {
    const l = f.limites();
    const fx0: f32 = @floatFromInt(ox);
    const fy0: f32 = @floatFromInt(oy);
    const lx0 = @max(@floor(l[0]), fx0);
    const ly0 = @max(@floor(l[1]), fy0);
    const lx1 = @min(@ceil(l[2]), fx0 + @as(f32, @floatFromInt(mw)));
    const ly1 = @min(@ceil(l[3]), fy0 + @as(f32, @floatFromInt(mh)));
    if (lx1 <= lx0 or ly1 <= ly0) return;
    const x0: u32 = @intFromFloat(lx0);
    const y0: u32 = @intFromFloat(ly0);
    const x1: u32 = @intFromFloat(lx1);
    const y1: u32 = @intFromFloat(ly1);
    for (y0..y1) |y| for (x0..x1) |x| {
        const k = cobertura(f, .{ .x = @as(f32, @floatFromInt(x)) + 0.5, .y = @as(f32, @floatFromInt(y)) + 0.5 });
        if (k <= 0) continue;
        const v: u8 = @intFromFloat(@round(k * 255));
        const i = (y - oy) * mw + (x - ox);
        m[i] = @max(m[i], v);
    };
}

/// `cor` por cima do pixel `d` com a cobertura `cob` (0..255).
pub fn misturar(d: *[4]u8, cor: Cor, cob: u8) void {
    const sa = @as(f32, @floatFromInt(cor[3])) * @as(f32, @floatFromInt(cob)) / (255.0 * 255.0);
    if (sa <= 0) return;
    const da = @as(f32, @floatFromInt(d[3])) / 255;
    const oa = sa + da * (1 - sa);
    if (oa <= 0) return;
    for (0..3) |k| {
        const v = (@as(f32, @floatFromInt(cor[k])) * sa + @as(f32, @floatFromInt(d[k])) * da * (1 - sa)) / oa;
        d[k] = @intFromFloat(@round(std.math.clamp(v, 0, 255)));
    }
    d[3] = @intFromFloat(@round(std.math.clamp(oa * 255, 0, 255)));
}

/// A máscara `m` (`mw`×`mh`) pintada com `cor` em `img`, com o canto em (`x`, `y`).
pub fn pintarMascara(img: Imagem, m: []const u8, mw: u32, mh: u32, x: i64, y: i64, cor: Cor) void {
    for (0..mh) |my| {
        const iy = y + @as(i64, @intCast(my));
        if (iy < 0 or iy >= img.h) continue;
        for (0..mw) |mx| {
            const ix = x + @as(i64, @intCast(mx));
            if (ix < 0 or ix >= img.w) continue;
            const k = m[my * mw + mx];
            if (k == 0) continue;
            misturar(img.px[(@as(usize, @intCast(iy)) * img.w + @as(usize, @intCast(ix))) * 4 ..][0..4], cor, k);
        }
    }
}

/// Uma camada RGBA (`lw`×`lh`) por cima de `img`, com o canto em (`x`, `y`).
pub fn pintarCamada(img: Imagem, camada: []const u8, lw: u32, lh: u32, x: i64, y: i64) void {
    for (0..lh) |ly| {
        const iy = y + @as(i64, @intCast(ly));
        if (iy < 0 or iy >= img.h) continue;
        for (0..lw) |lx| {
            const ix = x + @as(i64, @intCast(lx));
            if (ix < 0 or ix >= img.w) continue;
            const p = camada[(ly * lw + lx) * 4 ..][0..4];
            if (p[3] == 0) continue;
            misturar(img.px[(@as(usize, @intCast(iy)) * img.w + @as(usize, @intCast(ix))) * 4 ..][0..4], .{ p[0], p[1], p[2], 255 }, p[3]);
        }
    }
}

/// O contorno de `raio` pixels em volta da máscara `m` (`w`×`h`), suavizado, numa
/// máscara nova: a distância de cada pixel até a letra, em duas passadas (horizontal e
/// vertical de 1, diagonal de √2), e a cobertura pela distância.
pub fn contorno(gpa: std.mem.Allocator, m: []const u8, w: u32, h: u32, raio: f32) ![]u8 {
    const n = @as(usize, w) * h;
    const dist = try gpa.alloc(f32, n);
    defer gpa.free(dist);
    const inf = std.math.inf(f32);
    for (m, dist) |v, *d| d.* = if (v >= 128) 0 else inf;
    const r2: f32 = std.math.sqrt2;
    for (0..h) |y| for (0..w) |x| {
        var d = dist[y * w + x];
        if (x > 0) d = @min(d, dist[y * w + x - 1] + 1);
        if (y > 0) {
            d = @min(d, dist[(y - 1) * w + x] + 1);
            if (x > 0) d = @min(d, dist[(y - 1) * w + x - 1] + r2);
            if (x + 1 < w) d = @min(d, dist[(y - 1) * w + x + 1] + r2);
        }
        dist[y * w + x] = d;
    };
    var y: usize = h;
    while (y > 0) {
        y -= 1;
        var x: usize = w;
        while (x > 0) {
            x -= 1;
            var d = dist[y * w + x];
            if (x + 1 < w) d = @min(d, dist[y * w + x + 1] + 1);
            if (y + 1 < h) {
                d = @min(d, dist[(y + 1) * w + x] + 1);
                if (x + 1 < w) d = @min(d, dist[(y + 1) * w + x + 1] + r2);
                if (x > 0) d = @min(d, dist[(y + 1) * w + x - 1] + r2);
            }
            dist[y * w + x] = d;
        }
    }
    const out = try gpa.alloc(u8, n);
    // A distância é de centro a centro: a borda da letra fica meio pixel antes.
    for (out, dist, m) |*o, d, v| {
        const k = std.math.clamp(raio + 1 - d, 0, 1);
        o.* = @max(v, @as(u8, @intFromFloat(@round(k * 255))));
    }
    return out;
}

/// A sombra da máscara `m`: a mesma, desfocada com o raio (três passadas de caixa).
pub fn sombra(gpa: std.mem.Allocator, m: []const u8, w: u32, h: u32, raio: u32) ![]u8 {
    const ie = @import("imagem_edicao.zig");
    const out = try gpa.dupe(u8, m);
    for (0..h) |y| for (0..3) |_| ie.caixa(1, out[y * w ..], w, 1, raio);
    for (0..w) |x| for (0..3) |_| ie.caixa(1, out[x..], h, w, raio);
    return out;
}

/// Uma imagem RGBA mudada de tamanho, no alfa pré-multiplicado (as bordas de uma letra
/// colorida não escurecem): média da área ao reduzir, bilinear ao aumentar.
pub fn escalar(gpa: std.mem.Allocator, src: []const u8, sw: u32, sh: u32, dw: u32, dh: u32) ![]u8 {
    const out = try gpa.alloc(u8, @as(usize, dw) * dh * 4);
    const kx = @as(f32, @floatFromInt(sw)) / @as(f32, @floatFromInt(dw));
    const ky = @as(f32, @floatFromInt(sh)) / @as(f32, @floatFromInt(dh));
    for (0..dh) |y| for (0..dw) |x| {
        var acc: [4]f32 = .{ 0, 0, 0, 0 };
        if (kx > 1 or ky > 1) {
            const x0: usize = @intFromFloat(@floor(@as(f32, @floatFromInt(x)) * kx));
            const y0: usize = @intFromFloat(@floor(@as(f32, @floatFromInt(y)) * ky));
            const x1 = @min(sw, @max(x0 + 1, @as(usize, @intFromFloat(@floor(@as(f32, @floatFromInt(x + 1)) * kx)))));
            const y1 = @min(sh, @max(y0 + 1, @as(usize, @intFromFloat(@floor(@as(f32, @floatFromInt(y + 1)) * ky)))));
            var n: f32 = 0;
            for (y0..y1) |sy| for (x0..x1) |sx| {
                somarPre(&acc, src[(sy * sw + sx) * 4 ..][0..4], 1);
                n += 1;
            };
            for (&acc) |*v| v.* /= @max(n, 1);
        } else {
            const fx = std.math.clamp((@as(f32, @floatFromInt(x)) + 0.5) * kx - 0.5, 0, @as(f32, @floatFromInt(sw - 1)));
            const fy = std.math.clamp((@as(f32, @floatFromInt(y)) + 0.5) * ky - 0.5, 0, @as(f32, @floatFromInt(sh - 1)));
            const ix: usize = @intFromFloat(@floor(fx));
            const iy: usize = @intFromFloat(@floor(fy));
            const tx = fx - @floor(fx);
            const ty = fy - @floor(fy);
            const ix1 = @min(ix + 1, sw - 1);
            const iy1 = @min(iy + 1, sh - 1);
            somarPre(&acc, src[(iy * sw + ix) * 4 ..][0..4], (1 - tx) * (1 - ty));
            somarPre(&acc, src[(iy * sw + ix1) * 4 ..][0..4], tx * (1 - ty));
            somarPre(&acc, src[(iy1 * sw + ix) * 4 ..][0..4], (1 - tx) * ty);
            somarPre(&acc, src[(iy1 * sw + ix1) * 4 ..][0..4], tx * ty);
        }
        const o = out[(y * dw + x) * 4 ..][0..4];
        const a = acc[3];
        o[3] = @intFromFloat(@round(std.math.clamp(a, 0, 255)));
        for (0..3) |k| o[k] = if (a <= 0.01) 0 else @intFromFloat(@round(std.math.clamp(acc[k] * 255 / a, 0, 255)));
    };
    return out;
}

fn somarPre(acc: *[4]f32, p: *const [4]u8, k: f32) void {
    const a = @as(f32, @floatFromInt(p[3]));
    for (0..3) |i| acc[i] += @as(f32, @floatFromInt(p[i])) * a / 255 * k;
    acc[3] += a * k;
}

/// Uma letra do FreeType em RGBA sem pré-multiplicar (`dst`, `w`×`h`): a cinza vira branco
/// com a cobertura no alfa (pinta com a cor do texto); a colorida (BGRA pré-multiplicado,
/// o emoji) fica com as cores dela.
pub fn glifoRgba(dst: []u8, src: [*]const u8, w: u32, h: u32, pitch: usize, bgra: bool) void {
    for (0..h) |y| {
        const linha = src + y * pitch;
        for (0..w) |x| {
            const o = dst[(y * w + x) * 4 ..][0..4];
            if (!bgra) {
                o.* = .{ 255, 255, 255, linha[x] };
                continue;
            }
            const p = linha[x * 4 ..][0..4];
            const a: u32 = p[3];
            if (a == 0) {
                o.* = .{ 0, 0, 0, 0 };
                continue;
            }
            o.* = .{ @intCast(@min(255, (@as(u32, p[2]) * 255 + a / 2) / a)), @intCast(@min(255, (@as(u32, p[1]) * 255 + a / 2) / a)), @intCast(@min(255, (@as(u32, p[0]) * 255 + a / 2) / a)), p[3] };
        }
    }
}

// --- Texto --------------------------------------------------------------------------

/// Uma letra pronta: RGBA sem pré-multiplicar (`w`×`h`), o canto do desenho em relação
/// à caneta (`x0` para a direita, `y0` para baixo do alto da linha) e quanto a caneta anda.
/// `colorida`: um emoji, que fica com as cores dele; as outras pintam com a cor do texto
/// (vale o alfa).
pub const Glifo = struct {
    px: []const u8,
    w: u32,
    h: u32,
    x0: f32,
    y0: f32,
    avanco: f32,
    colorida: bool = false,
};

/// De onde vêm as letras, no tamanho do texto. O desenho de uma letra vale até a
/// próxima chamada.
pub const Fonte = struct {
    ctx: *anyopaque,
    glifo: *const fn (ctx: *anyopaque, cp: u21) ?Glifo,
    /// A altura de cada linha.
    linha: f32,
};

pub const EstiloTexto = enum { contorno, sombra };

/// A cor do contorno ou da sombra: escura atrás de um texto claro, clara atrás de um escuro.
pub fn corFundo(cor: Cor) Cor {
    const l = 0.2126 * @as(f32, @floatFromInt(cor[0])) + 0.7152 * @as(f32, @floatFromInt(cor[1])) + 0.0722 * @as(f32, @floatFromInt(cor[2]));
    return if (l > 140) .{ 0, 0, 0, 255 } else .{ 255, 255, 255, 255 };
}

/// O raio do contorno e o deslocamento da sombra de um texto de `tam` pixels.
pub fn raioContorno(tam: f32) f32 {
    return @max(1, tam / 14);
}
pub fn desvioSombra(tam: f32) f32 {
    return @max(1, tam / 16);
}

/// Escreve `texto` (linhas separadas por \n, já na ordem da tela) em `img` com o canto de
/// cima à esquerda em (`x`, `y`), na cor `cor`, com contorno ou sombra.
pub fn escrever(gpa: std.mem.Allocator, img: Imagem, texto: []const u8, x: f32, y: f32, cor: Cor, estilo: EstiloTexto, tam: f32, fonte: Fonte) !void {
    // A caixa do desenho de todas as letras, com a caneta começando em (0, 0).
    var cx0 = std.math.inf(f32);
    var cy0 = std.math.inf(f32);
    var cx1 = -std.math.inf(f32);
    var cy1 = -std.math.inf(f32);
    var algum = false;
    {
        var it = Letras{ .s = texto };
        while (it.prox()) |l| {
            const g = fonte.glifo(fonte.ctx, l.cp) orelse continue;
            it.andar(g.avanco);
            if (g.w == 0 or g.h == 0) continue;
            const gx = l.x + g.x0;
            const gy = l.linha * fonte.linha + g.y0;
            cx0 = @min(cx0, gx);
            cy0 = @min(cy0, gy);
            cx1 = @max(cx1, gx + @as(f32, @floatFromInt(g.w)));
            cy1 = @max(cy1, gy + @as(f32, @floatFromInt(g.h)));
            algum = true;
        }
    }
    if (!algum) return;
    const borda: f32 = switch (estilo) {
        .contorno => raioContorno(tam) + 2,
        .sombra => desvioSombra(tam) + raioContorno(tam) * 3 + 2,
    };
    const ox = @floor(cx0 - borda);
    const oy = @floor(cy0 - borda);
    // A camada é só a parte da caixa que cai na imagem, com a borda em volta (o contorno
    // ou a sombra de uma letra logo fora dela ainda entra): um texto comprido que passa da
    // imagem não pede a memória da caixa inteira.
    const m: i64 = @intFromFloat(@ceil(borda));
    const jx = janela(x + ox, @ceil(cx1 + borda) - ox, img.w, m) orelse return;
    const jy = janela(y + oy, @ceil(cy1 + borda) - oy, img.h, m) orelse return;
    const lw = jx.n;
    const lh = jy.n;
    // Sem passar de 64 megapixels (a imagem do editor tem no máximo 20).
    if (@as(u64, lw) * lh > 64_000_000) return error.OutOfMemory;
    const n = @as(usize, lw) * lh;
    const mascara = try gpa.alloc(u8, n);
    defer gpa.free(mascara);
    @memset(mascara, 0);
    var cores: ?[]u8 = null;
    defer if (cores) |cs| gpa.free(cs);
    {
        var it = Letras{ .s = texto };
        while (it.prox()) |l| {
            const g = fonte.glifo(fonte.ctx, l.cp) orelse continue;
            it.andar(g.avanco);
            if (g.w == 0 or g.h == 0) continue;
            const gx: i64 = @as(i64, @intFromFloat(@round(l.x + g.x0 - ox))) - jx.pula;
            const gy: i64 = @as(i64, @intFromFloat(@round(l.linha * fonte.linha + g.y0 - oy))) - jy.pula;
            if (g.colorida and cores == null) {
                cores = try gpa.alloc(u8, n * 4);
                @memset(cores.?, 0);
            }
            for (0..g.h) |yy| {
                const ly = gy + @as(i64, @intCast(yy));
                if (ly < 0 or ly >= lh) continue;
                for (0..g.w) |xx| {
                    const lx = gx + @as(i64, @intCast(xx));
                    if (lx < 0 or lx >= lw) continue;
                    const p = g.px[(yy * g.w + xx) * 4 ..][0..4];
                    const i = @as(usize, @intCast(ly)) * lw + @as(usize, @intCast(lx));
                    if (g.colorida) {
                        misturar(cores.?[i * 4 ..][0..4], .{ p[0], p[1], p[2], 255 }, p[3]);
                    } else mascara[i] = @max(mascara[i], p[3]);
                }
            }
        }
    }
    // O fundo vale para as letras e para os emojis.
    const forma = try gpa.dupe(u8, mascara);
    defer gpa.free(forma);
    if (cores) |cs| for (forma, 0..) |*v, i| {
        v.* = @max(v.*, cs[i * 4 + 3]);
    };
    const fundo = corFundo(cor);
    const px = jx.ini;
    const py = jy.ini;
    switch (estilo) {
        .contorno => {
            const ct = try contorno(gpa, forma, lw, lh, raioContorno(tam));
            defer gpa.free(ct);
            pintarMascara(img, ct, lw, lh, px, py, fundo);
        },
        .sombra => {
            const sb = try sombra(gpa, forma, lw, lh, @intFromFloat(@round(raioContorno(tam))));
            defer gpa.free(sb);
            const dv: i64 = @intFromFloat(@round(desvioSombra(tam)));
            pintarMascara(img, sb, lw, lh, px + dv, py + dv, .{ fundo[0], fundo[1], fundo[2], 170 });
        },
    }
    pintarMascara(img, mascara, lw, lh, px, py, cor);
    if (cores) |cs| pintarCamada(img, cs, lw, lh, px, py);
}

/// A parte de uma faixa da camada do texto (`n` pixels, o primeiro na coordenada `ini` da
/// imagem, arredondada) que cai em 0..`lim` com `m` de folga dos dois lados: quantos
/// pixels do começo ficam de fora, quantos sobram e onde o primeiro deles cai na imagem.
/// Null: nada cai na imagem.
fn janela(ini: f32, n: f32, lim: u32, m: i64) ?struct { pula: i64, n: u32, ini: i64 } {
    // Longe demais para um texto de verdade (e para virar inteiro).
    if (!(@abs(ini) < 1e12 and n >= 0 and n < 1e12)) return null;
    const a: i64 = @intFromFloat(@round(ini));
    const b = a + @as(i64, @intFromFloat(n));
    const a2 = @max(a, -m);
    const b2 = @min(b, @as(i64, lim) + m);
    if (b2 <= a2) return null;
    return .{ .pula = a2 - a, .n = @intCast(b2 - a2), .ini = a2 };
}

/// As letras de um texto com a posição da caneta: \n começa outra linha.
const Letras = struct {
    s: []const u8,
    i: usize = 0,
    x: f32 = 0,
    linha: f32 = 0,

    const L = struct { cp: u21, x: f32, linha: f32 };

    fn prox(it: *Letras) ?L {
        while (it.i < it.s.len) {
            const n = std.unicode.utf8ByteSequenceLength(it.s[it.i]) catch 1;
            const fim = @min(it.i + n, it.s.len);
            const cp = std.unicode.utf8Decode(it.s[it.i..fim]) catch 0xFFFD;
            it.i = fim;
            if (cp == '\n') {
                it.x = 0;
                it.linha += 1;
                continue;
            }
            if (cp < 32) continue;
            return .{ .cp = cp, .x = it.x, .linha = it.linha };
        }
        return null;
    }

    fn andar(it: *Letras, avanco: f32) void {
        it.x += avanco;
    }
};

// --- Testes ------------------------------------------------------------------------

const testing = std.testing;

fn branca(gpa: std.mem.Allocator, w: u32, h: u32) !Imagem {
    const px = try gpa.alloc(u8, @as(usize, w) * h * 4);
    @memset(px, 255);
    return .{ .px = px, .w = w, .h = h };
}

fn em(img: Imagem, x: usize, y: usize) [4]u8 {
    return img.px[(y * img.w + x) * 4 ..][0..4].*;
}

test "desenho: traço com espessura, pontas redondas e borda suave" {
    const gpa = testing.allocator;
    const img = try branca(gpa, 40, 20);
    defer gpa.free(img.px);
    try pintar(gpa, img, &.{.{ .traco = .{ .pts = &.{ .{ .x = 5, .y = 10.5 }, .{ .x = 35, .y = 10.5 } }, .esp = 6 } }}, .{ 255, 0, 0, 255 });
    // No meio da linha, vermelho puro; a 3 pixels do centro (a borda), meio a meio; longe, branco.
    try testing.expectEqual([4]u8{ 255, 0, 0, 255 }, em(img, 20, 10));
    try testing.expectEqual([4]u8{ 255, 0, 0, 255 }, em(img, 20, 8));
    const borda = em(img, 20, 12);
    try testing.expectEqual([4]u8{ 255, 0, 0, 255 }, borda);
    const meio = em(img, 20, 13);
    try testing.expect(meio[1] > 90 and meio[1] < 170);
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img, 20, 15));
    // A ponta é redonda: passa do fim só até o raio, e o canto do quadrado fica de fora.
    try testing.expectEqual([4]u8{ 255, 0, 0, 255 }, em(img, 36, 10));
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img, 37, 7));
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img, 39, 10));
}

test "desenho: o traço de pontas retas para no primeiro e no último ponto" {
    const gpa = testing.allocator;
    const img = try branca(gpa, 40, 20);
    defer gpa.free(img.px);
    try pintar(gpa, img, &.{.{ .traco = .{ .pts = &.{ .{ .x = 5, .y = 10.5 }, .{ .x = 35, .y = 10.5 } }, .esp = 6, .retas = true } }}, .{ 255, 0, 0, 255 });
    try testing.expectEqual([4]u8{ 255, 0, 0, 255 }, em(img, 20, 10));
    try testing.expectEqual([4]u8{ 255, 0, 0, 255 }, em(img, 5, 10));
    try testing.expectEqual([4]u8{ 255, 0, 0, 255 }, em(img, 34, 10));
    // Onde a redonda passaria (ver o teste das pontas redondas), nada.
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img, 36, 10));
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img, 3, 10));
    // À mão livre, com pontos a cada 1,5 pixel: a junta redonda do segundo ponto também
    // não passa do começo; e o traço que volta por trás do começo, longe dele, fica.
    var pts: [40]P = undefined;
    var n: usize = 0;
    var xx: f32 = 6;
    while (xx <= 30) : (xx += 1.5) {
        pts[n] = .{ .x = xx, .y = 5.5 };
        n += 1;
    }
    pts[n] = .{ .x = 30, .y = 15.5 };
    pts[n + 1] = .{ .x = 1, .y = 15.5 };
    const img2 = try branca(gpa, 40, 20);
    defer gpa.free(img2.px);
    try pintar(gpa, img2, &.{.{ .traco = .{ .pts = pts[0 .. n + 2], .esp = 6, .retas = true } }}, .{ 0, 0, 255, 255 });
    try testing.expectEqual([4]u8{ 0, 0, 255, 255 }, em(img2, 15, 5));
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img2, 4, 5));
    try testing.expectEqual([4]u8{ 0, 0, 255, 255 }, em(img2, 3, 15));
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img2, 0, 15));
}

test "desenho: a linha quebrada e o ponto sozinho" {
    const gpa = testing.allocator;
    const img = try branca(gpa, 30, 30);
    defer gpa.free(img.px);
    const pts = [_]P{ .{ .x = 5, .y = 5 }, .{ .x = 25, .y = 5 }, .{ .x = 25, .y = 25 } };
    try pintar(gpa, img, &.{.{ .traco = .{ .pts = &pts, .esp = 2 } }}, .{ 0, 0, 255, 255 });
    try testing.expectEqual([4]u8{ 0, 0, 255, 255 }, em(img, 15, 4));
    try testing.expectEqual([4]u8{ 0, 0, 255, 255 }, em(img, 24, 15));
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img, 15, 15));
    // Fechada, o último liga no primeiro: a diagonal passa pelo meio.
    const img2 = try branca(gpa, 30, 30);
    defer gpa.free(img2.px);
    try pintar(gpa, img2, &.{.{ .traco = .{ .pts = &pts, .esp = 2, .fechado = true } }}, .{ 0, 0, 255, 255 });
    try testing.expectEqual([4]u8{ 0, 0, 255, 255 }, em(img2, 15, 15));
    // Um clique só: um círculo.
    const img3 = try branca(gpa, 20, 20);
    defer gpa.free(img3.px);
    try pintar(gpa, img3, &.{.{ .traco = .{ .pts = &.{.{ .x = 10, .y = 10 }}, .esp = 8 } }}, .{ 0, 0, 0, 255 });
    try testing.expectEqual([4]u8{ 0, 0, 0, 255 }, em(img3, 10, 10));
    try testing.expectEqual([4]u8{ 0, 0, 0, 255 }, em(img3, 7, 10));
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img3, 6, 6));
}

test "desenho: a ponta da seta e a união sem escurecer onde se cruzam" {
    const s = pontaSeta(.{ .x = 0, .y = 0 }, .{ .x = 100, .y = 0 }, 4);
    try testing.expectEqual(@as(f32, 100), s.tri[0].x);
    // A base: 12,8 pixels antes da ponta (3,2 vezes a espessura), com 7 para cada lado.
    try testing.expectApproxEqAbs(@as(f32, 87.2), s.tri[1].x, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 7.04), @abs(s.tri[1].y), 0.01);
    try testing.expectApproxEqAbs(-s.tri[1].y, s.tri[2].y, 0.01);
    try testing.expect(s.base.x > s.tri[1].x and s.base.x < 100);
    // Curta: a ponta encolhe para caber.
    const curta = pontaSeta(.{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, 4);
    try testing.expect(curta.tri[1].x >= 3.9);
    // Translúcida: onde a linha entra na ponta a cor é a mesma do resto.
    const gpa = testing.allocator;
    const img = try branca(gpa, 110, 30);
    defer gpa.free(img.px);
    const a: P = .{ .x = 5, .y = 15 };
    const b: P = .{ .x = 100, .y = 15 };
    const p = pontaSeta(a, b, 4);
    try pintar(gpa, img, &.{ .{ .traco = .{ .pts = &.{ a, p.base }, .esp = 4 } }, .{ .poligono = &p.tri } }, .{ 0, 0, 0, 128 });
    try testing.expectEqual(em(img, 50, 15), em(img, @intFromFloat(p.base.x - 1), 15));
    try testing.expectEqual(em(img, 50, 15), em(img, 95, 15));
    try testing.expect(em(img, 50, 15)[0] > 120 and em(img, 50, 15)[0] < 135);
}

test "desenho: elipse e retângulo, cheios e só a borda" {
    const gpa = testing.allocator;
    const img = try branca(gpa, 60, 40);
    defer gpa.free(img.px);
    try pintar(gpa, img, &.{.{ .elipse = .{ .c = .{ .x = 30, .y = 20 }, .rx = 20, .ry = 10 } }}, .{ 0, 128, 0, 255 });
    try testing.expectEqual([4]u8{ 0, 128, 0, 255 }, em(img, 30, 20));
    try testing.expectEqual([4]u8{ 0, 128, 0, 255 }, em(img, 47, 20));
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img, 51, 20));
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img, 45, 28));
    // A borda da elipse como um traço fechado.
    var buf: [720]P = undefined;
    const pts = pontosElipse(.{ .x = 30, .y = 20 }, 20, 10, buf[0..ladosElipse(20, 10)]);
    const img2 = try branca(gpa, 60, 40);
    defer gpa.free(img2.px);
    try pintar(gpa, img2, &.{.{ .traco = .{ .pts = pts, .esp = 2, .fechado = true } }}, .{ 0, 0, 0, 255 });
    try testing.expectEqual([4]u8{ 0, 0, 0, 255 }, em(img2, 49, 20));
    try testing.expectEqual([4]u8{ 0, 0, 0, 255 }, em(img2, 30, 10));
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img2, 30, 20));
    // Retângulo: cheio cobre o pixel inteiro; a borda tem a linha no meio dela.
    const img3 = try branca(gpa, 40, 40);
    defer gpa.free(img3.px);
    try pintar(gpa, img3, &.{.{ .retangulo = .{ .a = .{ .x = 10, .y = 10 }, .b = .{ .x = 30, .y = 30 }, .esp = 4 } }}, .{ 0, 0, 0, 255 });
    try testing.expectEqual([4]u8{ 0, 0, 0, 255 }, em(img3, 8, 20));
    try testing.expectEqual([4]u8{ 0, 0, 0, 255 }, em(img3, 11, 11));
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img3, 7, 20));
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img3, 20, 20));
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img3, 12, 20));
    const img4 = try branca(gpa, 40, 40);
    defer gpa.free(img4.px);
    try pintar(gpa, img4, &.{.{ .retangulo = .{ .a = .{ .x = 30, .y = 30 }, .b = .{ .x = 10, .y = 10 } } }}, .{ 0, 0, 0, 255 });
    try testing.expectEqual([4]u8{ 0, 0, 0, 255 }, em(img4, 20, 20));
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img4, 30, 20));
}

test "desenho: misturar com alfa, por cima de opaco e de transparente" {
    var d: [4]u8 = .{ 0, 0, 255, 255 };
    misturar(&d, .{ 255, 255, 0, 102 }, 255);
    // 40% de amarelo por cima do azul.
    try testing.expectEqual([4]u8{ 102, 102, 153, 255 }, d);
    var t: [4]u8 = .{ 0, 0, 0, 0 };
    misturar(&t, .{ 200, 100, 50, 128 }, 255);
    // Por cima do nada, a cor fica como é e o alfa é o dela.
    try testing.expectEqual([4]u8{ 200, 100, 50, 128 }, t);
    var m: [4]u8 = .{ 100, 100, 100, 255 };
    misturar(&m, .{ 200, 200, 200, 255 }, 128);
    try testing.expectEqual([4]u8{ 150, 150, 150, 255 }, m);
    // O marca-texto passando duas vezes no mesmo lugar, numa pintura só: uma vez só.
    const gpa = testing.allocator;
    const img = try branca(gpa, 30, 10);
    defer gpa.free(img.px);
    const ida = [_]P{ .{ .x = 2, .y = 5 }, .{ .x = 28, .y = 5 }, .{ .x = 2, .y = 5 } };
    try pintar(gpa, img, &.{.{ .traco = .{ .pts = &ida, .esp = 6 } }}, .{ 255, 230, 0, 102 });
    try testing.expectEqual([4]u8{ 255, 245, 153, 255 }, em(img, 15, 5));
}

test "desenho: escalar uma letra colorida sem escurecer a borda" {
    const gpa = testing.allocator;
    // 2×2: vermelho opaco e transparente (preto por baixo, que não pode aparecer).
    const src = [_]u8{ 255, 0, 0, 255, 0, 0, 0, 0, 255, 0, 0, 255, 0, 0, 0, 0 };
    const meio = try escalar(gpa, &src, 2, 2, 1, 1);
    defer gpa.free(meio);
    try testing.expectEqual([4]u8{ 255, 0, 0, 128 }, meio[0..4].*);
    const dobro = try escalar(gpa, &src, 2, 2, 4, 4);
    defer gpa.free(dobro);
    for (0..4) |y| for (0..4) |x| {
        const p = dobro[(y * 4 + x) * 4 ..][0..4];
        if (p[3] > 0) try testing.expectEqual(@as(u8, 255), p[0]);
    };
    try testing.expectEqual(@as(u8, 255), dobro[3]);
    try testing.expectEqual(@as(u8, 0), dobro[(3) * 4 + 3]);
}

/// Uma fonte de mentira: cada letra é um bloco cheio de 6×10, 8 de avanço; o espaço não
/// tem desenho; o "☺" é um emoji verde.
const FonteTeste = struct {
    cheio: [6 * 10 * 4]u8 = @splat(255),
    verde: [6 * 10 * 4]u8 = undefined,
    pedidas: usize = 0,

    fn glifo(ctx: *anyopaque, cp: u21) ?Glifo {
        const f: *FonteTeste = @ptrCast(@alignCast(ctx));
        f.pedidas += 1;
        if (cp == ' ') return .{ .px = &.{}, .w = 0, .h = 0, .x0 = 0, .y0 = 0, .avanco = 8 };
        if (cp == 0x263A) {
            for (0..60) |i| f.verde[i * 4 ..][0..4].* = .{ 0, 200, 0, 255 };
            return .{ .px = &f.verde, .w = 6, .h = 10, .x0 = 1, .y0 = 2, .avanco = 8, .colorida = true };
        }
        return .{ .px = &f.cheio, .w = 6, .h = 10, .x0 = 1, .y0 = 2, .avanco = 8 };
    }
};

test "desenho: texto com contorno, linhas e emoji" {
    const gpa = testing.allocator;
    const img = try branca(gpa, 60, 40);
    defer gpa.free(img.px);
    var ft: FonteTeste = .{};
    const fonte: Fonte = .{ .ctx = &ft, .glifo = FonteTeste.glifo, .linha = 14 };
    try escrever(gpa, img, "A B\nC☺", 10, 5, .{ 255, 255, 255, 255 }, .contorno, 14, fonte);
    // "A" em (11..17, 7..17): branco; em volta, o contorno preto (texto claro, fundo escuro).
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img, 13, 10));
    try testing.expectEqual([4]u8{ 0, 0, 0, 255 }, em(img, 10, 10));
    try testing.expectEqual([4]u8{ 0, 0, 0, 255 }, em(img, 17, 10));
    // O espaço: o "B" começa 16 pixels depois do "A", e entre eles fica o contorno e o fundo.
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img, 29, 10));
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img, 21, 10));
    // Segunda linha, 14 abaixo: o "C" e o emoji verde com as cores dele.
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img, 13, 24));
    try testing.expectEqual([4]u8{ 0, 200, 0, 255 }, em(img, 21, 24));
    try testing.expectEqual([4]u8{ 0, 0, 0, 255 }, em(img, 18, 24));
    // Sombra: escura para baixo e para a direita, nada em cima.
    const img2 = try branca(gpa, 40, 30);
    defer gpa.free(img2.px);
    try escrever(gpa, img2, "A", 10, 5, .{ 250, 250, 250, 255 }, .sombra, 16, fonte);
    try testing.expect(em(img2, 17, 16)[0] < 200);
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img2, 14, 4));
    try testing.expectEqual([4]u8{ 0, 0, 0, 255 }, corFundo(.{ 255, 255, 0, 255 }));
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, corFundo(.{ 0, 0, 120, 255 }));
}

/// Letras de 6×10 com um avanço enorme: "AB" tem 200 mil pixels de largura.
const FonteLonge = struct {
    cheio: [6 * 10 * 4]u8 = @splat(255),

    fn glifo(ctx: *anyopaque, _: u21) ?Glifo {
        const f: *FonteLonge = @ptrCast(@alignCast(ctx));
        return .{ .px = &f.cheio, .w = 6, .h = 10, .x0 = 1, .y0 = 2, .avanco = 200_000 };
    }
};

test "desenho: o texto que passa da imagem só pede a parte que cai nela" {
    const gpa = testing.allocator;
    const img = try branca(gpa, 60, 40);
    defer gpa.free(img.px);
    var fl: FonteLonge = .{};
    const fonte: Fonte = .{ .ctx = &fl, .glifo = FonteLonge.glifo, .linha = 1000 };
    // A caixa inteira teria 200 mil × 1000 pixels (mais que os 64 megapixels do teto).
    try escrever(gpa, img, "AB\nA", 10, 5, .{ 255, 255, 255, 255 }, .contorno, 14, fonte);
    // O "A" de cima aparece como antes, com o contorno.
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img, 13, 10));
    try testing.expectEqual([4]u8{ 0, 0, 0, 255 }, em(img, 10, 10));
    try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img, 40, 10));
    // A letra logo fora da imagem ainda põe o contorno dela na beirada.
    const img2 = try branca(gpa, 40, 30);
    defer gpa.free(img2.px);
    try escrever(gpa, img2, "A", -6.5, 5, .{ 255, 255, 255, 255 }, .contorno, 14, fonte);
    try testing.expectEqual([4]u8{ 0, 0, 0, 255 }, em(img2, 0, 10));
    // Todo fora: nada muda.
    const img3 = try branca(gpa, 20, 20);
    defer gpa.free(img3.px);
    try escrever(gpa, img3, "AB", -5000, -5000, .{ 0, 0, 0, 255 }, .sombra, 14, fonte);
    for (0..20) |y| for (0..20) |x| try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, em(img3, x, y));
}

test "desenho: a letra do FreeType, cinza e colorida" {
    var dst: [2 * 2 * 4]u8 = undefined;
    // Cinza: 2×2 com uma linha de 3 bytes (o FreeType alinha as linhas).
    const cinza = [_]u8{ 0, 128, 9, 255, 64, 9 };
    glifoRgba(&dst, &cinza, 2, 2, 3, false);
    try testing.expectEqualSlices(u8, &.{ 255, 255, 255, 0, 255, 255, 255, 128, 255, 255, 255, 255, 255, 255, 255, 64 }, &dst);
    // BGRA pré-multiplicado: azul cheio, vermelho pela metade, transparente.
    const cor = [_]u8{ 255, 0, 0, 255, 0, 0, 128, 128, 0, 0, 0, 0, 10, 20, 30, 0 };
    glifoRgba(&dst, &cor, 2, 2, 8, true);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 255, 255, 255, 0, 0, 128, 0, 0, 0, 0, 0, 0, 0, 0 }, &dst);
}
