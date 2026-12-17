//! Legenda nos GIFs, a parte sem dependências (testada no `zig build test`): onde o texto
//! quebra e de que tamanho ele sai (a barra branca em cima do GIF, como nos memes, ou o balão
//! de fala), a ponta do balão, o desenho do balão, a junção da legenda com cada quadro, o
//! tamanho do GIF que sai e o que fazer quando ele passa do limite de envio. Quem baixa,
//! decodifica, desenha as letras e envia é ui/legenda_gif.zig; quem escreve o GIF,
//! core/gif_escrita.zig.
const std = @import("std");
const media_url = @import("../net/media_url.zig");
const gif_clipe = @import("gif_clipe.zig");

pub const Modo = enum { meme, balao };

/// Mede a largura de um texto num tamanho (px do em). Quem desenha as letras é quem mede.
pub const Medidor = struct {
    ctx: *anyopaque,
    largura: *const fn (ctx: *anyopaque, texto: []const u8, px: f32) f32,

    pub fn medir(m: Medidor, texto: []const u8, px: f32) f32 {
        return m.largura(m.ctx, texto, px);
    }
};

/// Uma linha: o pedaço do texto (em bytes), sem os espaços das pontas.
pub const Linha = struct { ini: u32, fim: u32 };
pub const max_linhas = 24;
/// O maior texto da legenda (a caixa do diálogo).
pub const max_texto = 200;

pub const Quebra = struct {
    linhas: [max_linhas]Linha = undefined,
    n: usize = 0,
    /// Uma palavra (sem ser CJK) não coube numa linha e foi cortada no meio.
    cortou: bool = false,

    pub fn slice(q: *const Quebra) []const Linha {
        return q.linhas[0..q.n];
    }

    fn por(q: *Quebra, ini: usize, fim: usize) bool {
        if (q.n >= max_linhas) return false;
        q.linhas[q.n] = .{ .ini = @intCast(ini), .fim = @intCast(fim) };
        q.n += 1;
        return true;
    }
};

/// Letras que podem quebrar antes e depois de si mesmas (chinês, japonês e coreano não
/// separam as palavras com espaço).
pub fn cjk(cp: u21) bool {
    return (cp >= 0x1100 and cp <= 0x11FF) or (cp >= 0x2E80 and cp <= 0x9FFF) or
        (cp >= 0xAC00 and cp <= 0xD7FF) or (cp >= 0xF900 and cp <= 0xFAFF) or
        (cp >= 0xFF00 and cp <= 0xFFEF) or (cp >= 0x20000 and cp <= 0x3FFFF);
}

fn tamanhoUtf8(b: u8) usize {
    return std.unicode.utf8ByteSequenceLength(b) catch 1;
}

fn letra(texto: []const u8, i: usize) struct { cp: u21, n: usize } {
    const n = @min(tamanhoUtf8(texto[i]), texto.len - i);
    const cp = std.unicode.utf8Decode(texto[i .. i + n]) catch return .{ .cp = 0xFFFD, .n = 1 };
    return .{ .cp = cp, .n = n };
}

fn espaco(b: u8) bool {
    return b == ' ' or b == '\t' or b == '\r';
}

/// O fim da próxima unidade a partir de `i` (fora dos espaços): uma letra CJK sozinha ou uma
/// palavra até o próximo espaço, quebra de linha ou letra CJK.
fn fimUnidade(texto: []const u8, i: usize, fim: usize) usize {
    const l = letra(texto, i);
    if (cjk(l.cp)) return i + l.n;
    var j = i;
    while (j < fim) {
        if (espaco(texto[j]) or texto[j] == '\n') break;
        const k = letra(texto, j);
        if (j > i and cjk(k.cp)) break;
        j += k.n;
    }
    return @min(j, fim);
}

/// Quebra `texto` em linhas de até `max_w` (no tamanho `px`): entre palavras, entre letras
/// CJK e em cada `\n`. Uma palavra maior que a linha é cortada entre letras.
pub fn quebrar(texto: []const u8, max_w: f32, px: f32, m: Medidor) Quebra {
    var q: Quebra = .{};
    var p0: usize = 0;
    while (p0 <= texto.len) {
        const p1 = std.mem.indexOfScalarPos(u8, texto, p0, '\n') orelse texto.len;
        var ls: ?usize = null;
        var le: usize = p0;
        var i = p0;
        while (i < p1) {
            if (espaco(texto[i])) {
                i += 1;
                continue;
            }
            const ufim = fimUnidade(texto, i, p1);
            if (ls) |s| {
                if (m.medir(texto[s..ufim], px) <= max_w) {
                    le = ufim;
                    i = ufim;
                    continue;
                }
                if (!q.por(s, le)) return q;
                ls = null;
            }
            // A unidade começa uma linha; se nem sozinha ela cabe, vai cortada entre letras.
            if (m.medir(texto[i..ufim], px) <= max_w) {
                ls = i;
                le = ufim;
            } else {
                const l0 = letra(texto, i);
                if (!cjk(l0.cp)) q.cortou = true;
                var s = i;
                var j = i;
                while (j < ufim) {
                    const k = letra(texto, j);
                    if (j > s and m.medir(texto[s .. j + k.n], px) > max_w) {
                        if (!q.por(s, j)) return q;
                        s = j;
                    }
                    j += k.n;
                }
                ls = s;
                le = ufim;
            }
            i = ufim;
        }
        if (ls) |s| {
            if (!q.por(s, le)) return q;
        } else if (p1 < texto.len) {
            // Linha em branco no meio do texto.
            if (!q.por(p0, p0)) return q;
        }
        p0 = p1 + 1;
    }
    return q;
}

pub const Ajuste = struct {
    px: f32,
    quebra: Quebra,
    /// Altura do bloco de texto (linhas × px × entrelinha).
    altura: f32,
};

/// O maior tamanho de `px_min` a `px_max` em que `texto` cabe em `max_w` × `max_h` sem cortar
/// palavra. Nem no menor coube: fica o menor (a barra cresce).
pub fn ajustar(texto: []const u8, max_w: f32, max_h: f32, px_min: f32, px_max: f32, entrelinha: f32, m: Medidor) Ajuste {
    var px = @max(px_min, px_max);
    while (true) {
        const q = quebrar(texto, max_w, px, m);
        const h = @as(f32, @floatFromInt(q.n)) * px * entrelinha;
        if ((h <= max_h and !q.cortou) or px <= px_min) return .{ .px = px, .quebra = q, .altura = h };
        px = @max(px_min, px - @max(1, px * 0.06));
    }
}

/// A linha mais larga de um ajuste.
pub fn maisLarga(texto: []const u8, a: *const Ajuste, m: Medidor) f32 {
    var w: f32 = 0;
    for (a.quebra.slice()) |l| w = @max(w, m.medir(texto[l.ini..l.fim], a.px));
    return w;
}

// --- A barra do meme --------------------------------------------------------------------

pub const entrelinha_barra: f32 = 1.12;

pub const Barra = struct {
    /// Altura da barra em pixels (0 = sem texto).
    altura: u32,
    ajuste: Ajuste,
    /// Onde a primeira linha começa (o topo dela) e a altura de cada uma.
    topo: f32,
    linha_h: f32,
};

/// A barra branca em cima de um GIF w×h: o texto no maior tamanho que cabe em até metade da
/// altura do GIF (sem nunca ficar menor que dá para ler), com margem dos lados.
pub fn barra(w: u32, h: u32, texto: []const u8, m: Medidor) Barra {
    const wf: f32 = @floatFromInt(w);
    const hf: f32 = @floatFromInt(h);
    const margem = @max(4, wf * 0.05);
    const px_max = std.math.clamp(wf / 7, 14, 110);
    const px_min = @min(px_max, @max(11, wf / 26));
    const max_h = @max(hf * 0.5, px_min * entrelinha_barra * 2);
    const a = ajustar(texto, wf - 2 * margem, max_h, px_min, px_max, entrelinha_barra, m);
    if (a.quebra.n == 0) return .{ .altura = 0, .ajuste = a, .topo = 0, .linha_h = 0 };
    const pad = @max(4, a.px * 0.42);
    return .{
        .altura = @intFromFloat(@ceil(a.altura + 2 * pad)),
        .ajuste = a,
        .topo = pad,
        .linha_h = a.px * entrelinha_barra,
    };
}

// --- O balão de fala --------------------------------------------------------------------

pub const Ponto = struct { x: f32, y: f32 };
pub const Ret = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,

    pub fn right(r: Ret) f32 {
        return r.x + r.w;
    }
    pub fn bottom(r: Ret) f32 {
        return r.y + r.h;
    }
    pub fn cx(r: Ret) f32 {
        return r.x + r.w / 2;
    }
};

pub const entrelinha_balao: f32 = 1.1;

pub const Balao = struct {
    caixa: Ret,
    raio: f32,
    /// A ponta: os dois cantos da base (na borda de baixo) e a ponta.
    cauda: [3]Ponto,
    borda: f32,
    ajuste: Ajuste,
    topo: f32,
    linha_h: f32,
};

/// O balão no alto de um GIF w×h, apontando para `ponta` (em pixels do GIF): o texto no maior
/// tamanho que cabe em até 38% da altura; o balão com a largura do texto, puxado para o lado
/// da ponta.
pub fn balao(w: u32, h: u32, texto: []const u8, ponta: Ponto, m: Medidor) Balao {
    const wf: f32 = @floatFromInt(w);
    const hf: f32 = @floatFromInt(h);
    const margem = @max(3, wf * 0.04);
    const larg_max = wf - 2 * margem;
    const pad_x = @max(6, larg_max * 0.07);
    const px_max = std.math.clamp(wf / 10, 12, 80);
    const px_min = @min(px_max, @max(10, wf / 30));
    const a = ajustar(texto, larg_max - 2 * pad_x, @max(hf * 0.38, px_min * entrelinha_balao), px_min, px_max, entrelinha_balao, m);
    const pad_y = @max(4, a.px * 0.5);
    const bw = std.math.clamp(maisLarga(texto, &a, m) + 2 * pad_x, @min(larg_max, wf * 0.3), larg_max);
    const bh = a.altura + 2 * pad_y;
    const bx = std.math.clamp(ponta.x - bw / 2, margem, wf - margem - bw);
    const caixa: Ret = .{ .x = bx, .y = margem, .w = bw, .h = bh };
    const raio = @min(@min(bh / 2, bw / 2), a.px * 1.2 + pad_y);
    const base = std.math.clamp(bw * 0.16, a.px * 0.6, a.px * 1.6);
    return .{
        .caixa = caixa,
        .raio = raio,
        .cauda = cauda(caixa, raio, ponta, base, wf, hf),
        .borda = @max(1.5, wf / 170),
        .ajuste = a,
        .topo = margem + pad_y,
        .linha_h = a.px * entrelinha_balao,
    };
}

/// A ponta do balão `b` (cantos arredondados de `raio`) apontando para `alvo`, com a base de
/// largura `base`. A ponta fica dentro do GIF (lim_w × lim_h) e abaixo do balão (um clique
/// em cima dele aponta para baixo); a base fica na parte reta da borda de baixo, puxada para
/// o lado da ponta, e entra um pouco no balão para os dois virarem um desenho só.
pub fn cauda(b: Ret, raio: f32, alvo: Ponto, base: f32, lim_w: f32, lim_h: f32) [3]Ponto {
    const min_len = @max(base * 0.9, b.h * 0.35);
    const ponta: Ponto = .{
        .x = std.math.clamp(alvo.x, 0, lim_w),
        .y = std.math.clamp(alvo.y, @min(b.bottom() + min_len, lim_h), lim_h),
    };
    var lo = b.x + raio + base / 2;
    var hi = b.right() - raio - base / 2;
    if (lo > hi) {
        lo = b.cx();
        hi = lo;
    }
    const cx = std.math.clamp(b.cx() + (ponta.x - b.cx()) * 0.6, lo, hi);
    const by = b.bottom() - @max(1, base * 0.3);
    return .{ .{ .x = cx - base / 2, .y = by }, .{ .x = cx + base / 2, .y = by }, ponta };
}

/// Distância com sinal até a borda de um retângulo de cantos arredondados (negativa dentro).
pub fn distRet(p: Ponto, b: Ret, raio: f32) f32 {
    const hx = b.w / 2 - raio;
    const hy = b.h / 2 - raio;
    const qx = @abs(p.x - b.cx()) - hx;
    const qy = @abs(p.y - (b.y + b.h / 2)) - hy;
    const fora = @sqrt(@max(qx, 0) * @max(qx, 0) + @max(qy, 0) * @max(qy, 0));
    return fora + @min(@max(qx, qy), 0) - raio;
}

/// Distância com sinal até a borda de um triângulo (negativa dentro).
pub fn distTri(p: Ponto, t: [3]Ponto) f32 {
    const Seg = struct {
        fn d2(px: f32, py: f32, ax: f32, ay: f32, bx: f32, by: f32) f32 {
            const ex = bx - ax;
            const ey = by - ay;
            const wx = px - ax;
            const wy = py - ay;
            const len = ex * ex + ey * ey;
            const k = if (len > 0) std.math.clamp((wx * ex + wy * ey) / len, 0, 1) else 0;
            const dx = wx - ex * k;
            const dy = wy - ey * k;
            return dx * dx + dy * dy;
        }
        fn lado(px: f32, py: f32, ax: f32, ay: f32, bx: f32, by: f32) f32 {
            return (bx - ax) * (py - ay) - (by - ay) * (px - ax);
        }
    };
    var d = std.math.inf(f32);
    var neg: u8 = 0;
    var pos: u8 = 0;
    for (0..3) |i| {
        const a = t[i];
        const b = t[(i + 1) % 3];
        d = @min(d, Seg.d2(p.x, p.y, a.x, a.y, b.x, b.y));
        const s = Seg.lado(p.x, p.y, a.x, a.y, b.x, b.y);
        if (s < 0) neg += 1 else if (s > 0) pos += 1;
    }
    const dentro = neg == 0 or pos == 0;
    return if (dentro) -@sqrt(d) else @sqrt(d);
}

/// Desenha o balão (branco, com a borda preta, bordas suavizadas) em `px` (RGBA w×h, alfa
/// direto); o resto fica como está.
pub fn pintarBalao(px: []u8, w: u32, h: u32, b: *const Balao) void {
    const t = b.borda;
    var x0 = b.caixa.x;
    var y0 = b.caixa.y;
    var x1 = b.caixa.right();
    var y1 = b.caixa.bottom();
    for (b.cauda) |p| {
        x0 = @min(x0, p.x);
        y0 = @min(y0, p.y);
        x1 = @max(x1, p.x);
        y1 = @max(y1, p.y);
    }
    const ix0: usize = @intFromFloat(std.math.clamp(@floor(x0 - 2), 0, @as(f32, @floatFromInt(w))));
    const iy0: usize = @intFromFloat(std.math.clamp(@floor(y0 - 2), 0, @as(f32, @floatFromInt(h))));
    const ix1: usize = @intFromFloat(std.math.clamp(@ceil(x1 + 2), 0, @as(f32, @floatFromInt(w))));
    const iy1: usize = @intFromFloat(std.math.clamp(@ceil(y1 + 2), 0, @as(f32, @floatFromInt(h))));
    for (iy0..iy1) |y| for (ix0..ix1) |x| {
        const p: Ponto = .{ .x = @as(f32, @floatFromInt(x)) + 0.5, .y = @as(f32, @floatFromInt(y)) + 0.5 };
        const d = @min(distRet(p, b.caixa, b.raio), distTri(p, b.cauda));
        const forma = std.math.clamp(0.5 - d, 0, 1);
        if (forma <= 0) continue;
        const branco = std.math.clamp(0.5 - (d + t), 0, 1);
        const o = px[(y * w + x) * 4 ..][0..4];
        // A forma por cima do que já tinha (alfa direto).
        const a_old: f32 = @as(f32, @floatFromInt(o[3])) / 255;
        const v: f32 = branco / forma * 255;
        const a_new = forma + a_old * (1 - forma);
        if (a_new <= 0) continue;
        for (0..3) |k| {
            const old: f32 = @floatFromInt(o[k]);
            o[k] = @intFromFloat(@round((v * forma + old * a_old * (1 - forma)) / a_new));
        }
        o[3] = @intFromFloat(@round(a_new * 255));
    };
}

/// Preto por cima de `px` (RGBA w×h) na cobertura `alfa` (um byte por pixel): as letras.
pub fn pintarTexto(px: []u8, alfa: []const u8) void {
    for (alfa, 0..) |a, i| {
        if (a == 0) continue;
        const o = px[i * 4 ..][0..4];
        const k: u32 = 255 - a;
        for (0..3) |c| o[c] = @intCast((@as(u32, o[c]) * k + 127) / 255);
        o[3] = @max(o[3], a);
    }
}

// --- Cada quadro com a legenda ------------------------------------------------------------

/// O quadro `quadro` (RGBA w×h) com a legenda em `out`: no meme, a barra (`barra_px`, w ×
/// `barra_h`, opaca) em cima e o quadro embaixo (`out` tem w × (barra_h + h)); no balão
/// (`barra_h` = 0), a `camada` (RGBA w×h, alfa direto) por cima. O transparente do original
/// vira branco (o GIF que sai não tem fundo transparente).
pub fn compor(out: []u8, quadro: []const u8, w: u32, h: u32, barra_px: []const u8, barra_h: u32, camada: ?[]const u8) void {
    const n_barra = @as(usize, w) * barra_h * 4;
    @memcpy(out[0..n_barra], barra_px[0..n_barra]);
    const n = @as(usize, w) * h;
    const dst = out[n_barra..][0 .. n * 4];
    for (0..n) |i| {
        const s = quadro[i * 4 ..][0..4];
        const o = dst[i * 4 ..][0..4];
        const a: u32 = s[3];
        for (0..3) |k| o[k] = @intCast((@as(u32, s[k]) * a + 255 * (255 - a) + 127) / 255);
        o[3] = 255;
        if (camada) |cm| {
            const l = cm[i * 4 ..][0..4];
            const la: u32 = l[3];
            if (la == 0) continue;
            for (0..3) |k| o[k] = @intCast((@as(u32, l[k]) * la + @as(u32, o[k]) * (255 - la) + 127) / 255);
        }
    }
}

// --- O tamanho do GIF que sai -----------------------------------------------------------

/// O lado maior do GIF que sai (sem a barra): o tamanho em que os GIFs costumam circular.
pub const lado_max: u32 = 480;
/// Abaixo disso a imagem não diminui mais: passa a perder quadros.
pub const lado_min: u32 = 200;
/// No máximo 1 de cada 4 quadros.
pub const passo_max: u8 = 4;
/// Até onde do original entra (o resto fica de fora).
pub const duracao_max_ms: u64 = 30_000;
pub const quadros_max: u32 = 900;

/// O tamanho da imagem que sai para um original sw×sh: nunca aumenta, lado maior até
/// `lado_max`, mantendo a proporção.
pub fn tamanhoBase(sw: u32, sh: u32) [2]u32 {
    return escalar(.{ sw, sh }, @min(1.0, @as(f32, @floatFromInt(lado_max)) / @as(f32, @floatFromInt(@max(@max(sw, sh), 1)))));
}

pub fn escalar(base: [2]u32, k: f32) [2]u32 {
    return .{
        @max(1, @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(base[0])) * k)))),
        @max(1, @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(base[1])) * k)))),
    };
}

/// Como sai o GIF: a escala sobre o tamanho base e 1 de cada `passo` quadros.
pub const Plano = struct {
    escala: f32 = 1,
    passo: u8 = 1,

    pub fn reduziu(p: Plano) bool {
        return p.escala < 1 or p.passo > 1;
    }
};

pub const Proximo = union(enum) {
    coube,
    tentar: Plano,
    /// Nem com a imagem pequena e 1 de cada `passo_max` quadros.
    desistir,
};

/// Depois de uma passada que deu (ou, pela conta, daria) `bytes` com o limite `limite`: o
/// que tentar agora. Primeiro diminui a imagem (pela raiz da razão, com folga, até o lado
/// maior chegar a `lado_min`), depois perde quadros (metade, depois 1 de cada 4).
pub fn proximo(p: Plano, bytes: u64, limite: u64, lado_base: u32) Proximo {
    if (bytes <= limite) return .coube;
    const razao = @as(f32, @floatFromInt(limite)) * 0.9 / @as(f32, @floatFromInt(@max(bytes, 1)));
    const lado: f32 = @as(f32, @floatFromInt(lado_base)) * p.escala;
    const minimo: f32 = @floatFromInt(lado_min);
    if (lado > minimo + 1) {
        const k = std.math.clamp(@sqrt(razao), 0.5, 0.9);
        const escala = @max(p.escala * k, minimo / @as(f32, @floatFromInt(@max(lado_base, 1))));
        return .{ .tentar = .{ .escala = escala, .passo = p.passo } };
    }
    if (p.passo < passo_max) return .{ .tentar = .{ .escala = p.escala, .passo = p.passo * 2 } };
    return .desistir;
}

/// O tamanho do GIF inteiro pelo que saiu até parar: `bytes` depois de `feitos` de `total`
/// quadros (o começo e a legenda já pagos, o resto na média).
pub fn estimar(bytes: u64, feitos: u32, total: u32) u64 {
    if (feitos == 0 or feitos >= total) return bytes;
    return bytes * total / feitos;
}

/// Quais quadros entram com 1 de cada `passo`: o que fica de fora soma o tempo dele no
/// último que entrou.
pub const Saltos = struct {
    passo: u8,
    visto: u32 = 0,

    pub fn entra(s: *Saltos) bool {
        defer s.visto += 1;
        return s.visto % s.passo == 0;
    }
};

// --- De onde vem o GIF ------------------------------------------------------------------

pub const Fonte = struct {
    url: []const u8,
    /// Só existe em vídeo (MP4): precisa do FFmpeg.
    video: bool,
};

/// O que baixar para legendar: o GIF ou WebP inteiro (`full`) quando o site dos GIFs manda,
/// senão o que anima no seletor (`src`), que pode ser vídeo. null = nada.
pub fn fonte(full: []const u8, src: []const u8) ?Fonte {
    if (full.len > 0 and !media_url.isVideo(full)) return .{ .url = full, .video = false };
    if (src.len > 0) return .{ .url = src, .video = media_url.isVideo(src) };
    return null;
}

/// Vídeo que pode passar pelo FFmpeg do sistema: o dos sites de GIF e o anexo do Discord
/// guardado nos favoritos (o mesmo de core/gif_clipe.zig, e o MP4 do KLIPY).
pub fn videoPermitido(url: []const u8) bool {
    return gif_clipe.clipVideo(url) or (std.mem.startsWith(u8, url, "https://static.klipy.com/") and media_url.isVideo(url));
}

/// O nome do arquivo que vai para o Discord: o nome do GIF em letras simples, com hífens.
pub fn nomeArquivo(buf: *[48]u8, titulo: []const u8) []const u8 {
    var n: usize = 0;
    var hifen = false;
    for (titulo) |ch| {
        if (n >= 40) break;
        if (ch < 0x80 and std.ascii.isAlphanumeric(ch)) {
            if (hifen and n > 0) {
                buf[n] = '-';
                n += 1;
            }
            buf[n] = std.ascii.toLower(ch);
            n += 1;
            hifen = false;
        } else hifen = true;
    }
    if (n == 0) {
        @memcpy(buf[0..3], "gif");
        n = 3;
    }
    @memcpy(buf[n..][0..4], ".gif");
    return buf[0 .. n + 4];
}

// --- Testes -----------------------------------------------------------------------------

/// Uma fonte de mentira: cada letra tem 0,5 em, a CJK 1 em, o espaço 0,25 em.
const Fixa = struct {
    fn largura(_: *anyopaque, texto: []const u8, px: f32) f32 {
        var w: f32 = 0;
        var i: usize = 0;
        while (i < texto.len) {
            const l = letra(texto, i);
            w += if (l.cp == ' ') px * 0.25 else if (cjk(l.cp)) px else px * 0.5;
            i += l.n;
        }
        return w;
    }
    var dummy: u8 = 0;
    fn medidor() Medidor {
        return .{ .ctx = &dummy, .largura = largura };
    }
};

fn linhasDe(texto: []const u8, q: *const Quebra, out: [][]const u8) [][]const u8 {
    for (q.slice(), 0..) |l, i| out[i] = texto[l.ini..l.fim];
    return out[0..q.n];
}

test "legenda gif: quebra entre palavras, em cada \\n e entre letras CJK" {
    const m = Fixa.medidor();
    var buf: [max_linhas][]const u8 = undefined;
    // px 10: cada letra 5, espaço 2,5. 40 de largura = 8 letras.
    const t1 = "quando o codigo compila";
    const q1 = quebrar(t1, 40, 10, m);
    const l1 = linhasDe(t1, &q1, &buf);
    try std.testing.expectEqual(3, l1.len);
    try std.testing.expectEqualStrings("quando o", l1[0]);
    try std.testing.expectEqualStrings("codigo", l1[1]);
    try std.testing.expectEqualStrings("compila", l1[2]);
    try std.testing.expect(!q1.cortou);
    // \n força a quebra; espaços nas pontas não contam; linha em branco no meio fica.
    const t2 = "  oi \n\ntchau  ";
    const q2 = quebrar(t2, 100, 10, m);
    const l2 = linhasDe(t2, &q2, &buf);
    try std.testing.expectEqual(3, l2.len);
    try std.testing.expectEqualStrings("oi", l2[0]);
    try std.testing.expectEqualStrings("", l2[1]);
    try std.testing.expectEqualStrings("tchau", l2[2]);
    // Japonês sem espaços: quebra entre as letras, sem contar como palavra cortada.
    const t3 = "コードがコンパイルできた";
    const q3 = quebrar(t3, 40, 10, m);
    const l3 = linhasDe(t3, &q3, &buf);
    try std.testing.expectEqual(3, l3.len);
    try std.testing.expectEqualStrings("コードが", l3[0]);
    try std.testing.expect(!q3.cortou);
    // Palavra maior que a linha: cortada entre letras (e marcada).
    const t4 = "supercalifragilistico";
    const q4 = quebrar(t4, 40, 10, m);
    const l4 = linhasDe(t4, &q4, &buf);
    try std.testing.expectEqualStrings("supercal", l4[0]);
    try std.testing.expect(q4.cortou);
    // Vazio e só espaços: nenhuma linha.
    try std.testing.expectEqual(0, quebrar("", 40, 10, m).n);
    try std.testing.expectEqual(0, quebrar("   ", 40, 10, m).n);
}

test "legenda gif: o tamanho é o maior que cabe, sem cortar palavra" {
    const m = Fixa.medidor();
    // 24 letras e 3 espaços: em 100 de largura e 30 de altura.
    const t = "quando o codigo compila de primeira";
    const a = ajustar(t, 100, 30, 6, 40, 1, m);
    try std.testing.expect(a.altura <= 30);
    try std.testing.expect(!a.quebra.cortou);
    try std.testing.expectEqual(2, a.quebra.n);
    // Um pouco maior já não caberia (iria para 3 linhas).
    const maior = quebrar(t, 100, a.px * 1.1, m);
    try std.testing.expect(@as(f32, @floatFromInt(maior.n)) * a.px * 1.1 > 30);
    // Texto curto vai no tamanho máximo; nada cabe: fica o mínimo.
    try std.testing.expectEqual(@as(f32, 40), ajustar("oi", 100, 60, 6, 40, 1, m).px);
    try std.testing.expectEqual(@as(f32, 6), ajustar(t, 10, 5, 6, 40, 1, m).px);
    // A barra: margem, metade da altura do GIF e o espaço de cima e de baixo.
    const b = barra(480, 270, "quando o codigo compila de primeira", m);
    try std.testing.expect(b.altura > 0 and @as(f32, @floatFromInt(b.altura)) <= 270 * 0.5 + b.ajuste.px * 2);
    try std.testing.expect(maisLarga(t, &b.ajuste, m) <= 480 - 2 * 24);
    try std.testing.expectEqual(@as(u32, 0), barra(480, 270, "  ", m).altura);
}

test "legenda gif: a ponta do balão fica embaixo dele, na parte reta, dentro do GIF" {
    const b: Ret = .{ .x = 40, .y = 10, .w = 200, .h = 60 };
    // Apontando para baixo à esquerda.
    const t = cauda(b, 20, .{ .x = 30, .y = 200 }, 30, 300, 250);
    try std.testing.expectEqual(@as(f32, 30), t[2].x);
    try std.testing.expectEqual(@as(f32, 200), t[2].y);
    // A base na borda de baixo (um pouco para dentro), depois do canto arredondado.
    try std.testing.expect(t[0].y < b.bottom() and t[0].y > b.bottom() - 15);
    try std.testing.expect(t[0].x >= b.x + 20 and t[1].x <= b.right() - 20);
    try std.testing.expectApproxEqAbs(@as(f32, 30), t[1].x - t[0].x, 0.01);
    // Clique em cima do balão: a ponta desce até abaixo dele.
    const t2 = cauda(b, 20, .{ .x = 100, .y = 20 }, 30, 300, 250);
    try std.testing.expect(t2[2].y >= b.bottom() + 27);
    // Fora do GIF: volta para dentro.
    const t3 = cauda(b, 20, .{ .x = 900, .y = 900 }, 30, 300, 250);
    try std.testing.expectEqual(@as(f32, 300), t3[2].x);
    try std.testing.expectEqual(@as(f32, 250), t3[2].y);
    // Ponta no meio: base centrada.
    const t4 = cauda(b, 20, .{ .x = b.cx(), .y = 150 }, 30, 300, 250);
    try std.testing.expectApproxEqAbs(b.cx(), (t4[0].x + t4[1].x) / 2, 0.01);
    // Balão estreito demais para a base: fica no meio.
    const s: Ret = .{ .x = 0, .y = 0, .w = 40, .h = 30 };
    const t5 = cauda(s, 15, .{ .x = 0, .y = 100 }, 30, 300, 250);
    try std.testing.expectApproxEqAbs(s.cx(), (t5[0].x + t5[1].x) / 2, 0.01);
}

test "legenda gif: o balão desenhado tem fundo branco, borda preta e a ponta" {
    const gpa = std.testing.allocator;
    const m = Fixa.medidor();
    const w = 200;
    const h = 150;
    const px = try gpa.alloc(u8, w * h * 4);
    defer gpa.free(px);
    @memset(px, 0);
    const b = balao(w, h, "oi gente", .{ .x = 150, .y = 140 }, m);
    try std.testing.expect(b.caixa.x >= 0 and b.caixa.right() <= w);
    try std.testing.expect(b.cauda[2].y > b.caixa.bottom());
    pintarBalao(px, w, h, &b);
    const at = struct {
        fn f(p: []const u8, x: f32, y: f32) [4]u8 {
            const i = (@as(usize, @intFromFloat(y)) * w + @as(usize, @intFromFloat(x))) * 4;
            return p[i..][0..4].*;
        }
    }.f;
    // O meio: branco opaco.
    try std.testing.expectEqualSlices(u8, &.{ 255, 255, 255, 255 }, &at(px, b.caixa.cx(), b.caixa.y + b.caixa.h / 2));
    // A borda de cima, no meio: preta e opaca.
    const borda = at(px, b.caixa.cx(), b.caixa.y + 0.5);
    try std.testing.expect(borda[3] > 200 and borda[0] < 80);
    // Longe do balão: nada.
    try std.testing.expectEqual(@as(u8, 0), at(px, 2, h - 2)[3]);
    // Perto da ponta, por dentro: desenhado.
    const tip = b.cauda[2];
    try std.testing.expect(at(px, tip.x, tip.y - 8)[3] > 0);
    // As letras: preto na cobertura, sem mexer no resto.
    const alfa = try gpa.alloc(u8, w * h);
    defer gpa.free(alfa);
    @memset(alfa, 0);
    const meio = (@as(usize, @intFromFloat(b.caixa.y + b.caixa.h / 2)) * w + @as(usize, @intFromFloat(b.caixa.cx())));
    alfa[meio] = 255;
    alfa[meio + 1] = 128;
    pintarTexto(px, alfa);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 255 }, px[meio * 4 ..][0..4]);
    try std.testing.expectEqual(@as(u8, 127), px[(meio + 1) * 4]);
}

test "legenda gif: compor põe a barra em cima, a camada por cima e o transparente vira branco" {
    const barra_px = [_]u8{ 1, 2, 3, 255, 4, 5, 6, 255 };
    const quadro = [_]u8{ 10, 20, 30, 255, 0, 0, 0, 0 };
    var out: [16]u8 = undefined;
    compor(&out, &quadro, 2, 1, &barra_px, 1, null);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3, 255, 4, 5, 6, 255, 10, 20, 30, 255, 255, 255, 255, 255 }, &out);
    const camada = [_]u8{ 0, 0, 0, 255, 200, 200, 200, 0 };
    var out2: [8]u8 = undefined;
    compor(&out2, &quadro, 2, 1, &.{}, 0, &camada);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 255, 255, 255, 255, 255 }, &out2);
}

test "legenda gif: grande demais diminui a imagem primeiro, depois perde quadros" {
    const mb = 1024 * 1024;
    try std.testing.expectEqual(Proximo.coube, proximo(.{}, 9 * mb, 10 * mb, 480));
    // 20 MB numa imagem de 480: diminui pela raiz da razão (com folga), não os quadros.
    const a = proximo(.{}, 20 * mb, 10 * mb, 480).tentar;
    try std.testing.expectEqual(@as(u8, 1), a.passo);
    try std.testing.expect(a.escala < 0.71 and a.escala >= 0.5);
    // Muito acima: no máximo metade de cada vez, e nunca abaixo do lado mínimo.
    const b = proximo(.{}, 400 * mb, 10 * mb, 480).tentar;
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), b.escala, 0.001);
    const c = proximo(.{ .escala = 0.5 }, 400 * mb, 10 * mb, 480).tentar;
    try std.testing.expectApproxEqAbs(@as(f32, 200.0 / 480.0), c.escala, 0.001);
    // No lado mínimo: metade dos quadros, depois 1 de cada 4, depois desiste.
    const d = proximo(c, 30 * mb, 10 * mb, 480).tentar;
    try std.testing.expectEqual(@as(u8, 2), d.passo);
    try std.testing.expectEqual(c.escala, d.escala);
    try std.testing.expectEqual(@as(u8, 4), proximo(d, 30 * mb, 10 * mb, 480).tentar.passo);
    try std.testing.expectEqual(Proximo.desistir, proximo(.{ .escala = d.escala, .passo = 4 }, 30 * mb, 10 * mb, 480));
    // Imagem pequena desde o começo: já perde quadros.
    try std.testing.expectEqual(@as(u8, 2), proximo(.{}, 30 * mb, 10 * mb, 180).tentar.passo);
    try std.testing.expect(!(Plano{}).reduziu() and d.reduziu());
    // A conta do GIF inteiro pelo que saiu.
    try std.testing.expectEqual(@as(u64, 30 * mb), estimar(10 * mb, 30, 90));
    try std.testing.expectEqual(@as(u64, 5), estimar(5, 0, 90));
    // 1 de cada 2.
    var s: Saltos = .{ .passo = 2 };
    try std.testing.expect(s.entra() and !s.entra() and s.entra());
    // O tamanho base: nunca aumenta, lado maior até 480.
    try std.testing.expectEqual([2]u32{ 480, 270 }, tamanhoBase(498, 280));
    try std.testing.expectEqual([2]u32{ 220, 124 }, tamanhoBase(220, 124));
    try std.testing.expectEqual([2]u32{ 360, 480 }, tamanhoBase(720, 960));
}

test "legenda gif: a fonte prefere o GIF inteiro; o vídeo só dos sites conhecidos" {
    const a = fonte("https://media.tenor.com/xAAAAC/gato.gif", "https://media.tenor.com/xAAA1/gato.webp").?;
    try std.testing.expectEqualStrings("https://media.tenor.com/xAAAAC/gato.gif", a.url);
    try std.testing.expect(!a.video);
    const b = fonte("", "https://media.tenor.com/xAAPo/gato.mp4").?;
    try std.testing.expect(b.video);
    try std.testing.expect(fonte("", "") == null);
    try std.testing.expect(fonte("https://static.klipy.com/a.mp4", "https://static.klipy.com/b.webp").?.url[25] == 'b');
    try std.testing.expect(videoPermitido("https://media.tenor.com/xAAPo/gato.mp4"));
    try std.testing.expect(videoPermitido("https://static.klipy.com/ii/a/b.mp4"));
    try std.testing.expect(!videoPermitido("https://example.com/b.mp4"));
    var nb: [48]u8 = undefined;
    try std.testing.expectEqualStrings("happy-dance.gif", nomeArquivo(&nb, "Happy Dance!"));
    try std.testing.expectEqualStrings("gif.gif", nomeArquivo(&nb, "ぬこ"));
}
