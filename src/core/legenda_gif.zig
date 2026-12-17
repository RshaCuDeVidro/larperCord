//! Legenda nos GIFs, a parte sem dependências (testada no `zig build test`): onde o texto
//! quebra e de que tamanho ele sai (a barra branca em cima do GIF, como nos memes, ou o balão
//! de fala), a ponta do balão, o desenho do balão, a junção da legenda com cada quadro, o
//! tamanho do GIF que sai e o que fazer quando ele passa do limite de envio. Quem baixa,
//! decodifica, desenha as letras e envia é ui/legenda_gif.zig; quem escreve o GIF,
//! core/gif_escrita.zig.
const std = @import("std");
const media_url = @import("../net/media_url.zig");
const gif_clipe = @import("gif_clipe.zig");

pub const Modo = enum { meme, recorte, balao, impact };
pub const Alinhamento = enum { esquerda, centro, direita };
pub const Reproducao = enum { normal, reverso, vai_volta };
pub const TipoBalao = enum { quadrinho, pensamento, grito, moderno };
pub const FiltroCor = enum { nenhum, deepfry, pb, inverter, sepia, triggered };

/// As opções de estilo, tipografia e efeitos do GIF.
pub const Estilo = struct {
    cor_texto: u32 = 0x000000,
    cor_fundo: u32 = 0xFFFFFF,
    cor_borda: u32 = 0x000000,
    /// Opacidade do fundo da barra/balão (0 a 100%).
    opacidade_fundo: u8 = 100,
    /// Estilo da fonte: 0=Meme/Impact, 1=Sans, 2=Serif, 3=Mono, 4=Comic.
    fonte: u8 = 0,
    negrito: bool = true,
    /// Multiplicador do tamanho da fonte (0.5 a 2.0; 1.0 = automático).
    escala_fonte: f32 = 1.0,
    /// Espaçamento entre linhas (0.9 a 1.6).
    entrelinha: f32 = 1.12,
    /// Respiro vertical da barra/recorte (0.5 a 1.8).
    respiro: f32 = 1.0,
    alinhamento: Alinhamento = .centro,
    maiusculas: bool = false,
    /// No modo meme ou recorte, coloca embaixo do GIF em vez de em cima.
    barra_embaixo: bool = false,
    /// Espessura do contorno das letras em pixels (0 = sem contorno, até 8).
    contorno: u8 = 0,
    /// Sombra suave atrás do balão ou do texto.
    sombra: bool = true,
    sombra_texto: bool = false,
    tipo_balao: TipoBalao = .quadrinho,
    /// Velocidade da animação (0.25 a 4.0).
    velocidade: f32 = 1.0,
    reproducao: Reproducao = .normal,
    espelhar: bool = false,
    espelhar_v: bool = false,
    filtro: FiltroCor = .nenhum,
    /// Intensidade do tremor/chaotic shake (0 a 100).
    tremor: u8 = 0,

    pub fn padrao(m: Modo) Estilo {
        return switch (m) {
            .meme => .{ .cor_texto = 0x111116, .cor_fundo = 0xFFFFFF, .cor_borda = 0x000000 },
            .recorte => .{ .cor_texto = 0x111116, .cor_fundo = 0xFFFFFF, .cor_borda = 0x18181F },
            .balao => .{ .cor_texto = 0x111116, .cor_fundo = 0xFFFFFF, .cor_borda = 0x18181F, .sombra = true, .tipo_balao = .quadrinho },
            .impact => .{ .cor_texto = 0xFFFFFF, .cor_fundo = 0x000000, .cor_borda = 0x000000, .maiusculas = true, .contorno = 3, .sombra_texto = true },
        };
    }

    pub fn rgb(hex: u32) [3]u8 {
        return .{ @truncate(hex >> 16), @truncate(hex >> 8), @truncate(hex) };
    }
};

/// Lê uma cor hex `#RRGGBB` ou `RRGGBB`.
pub fn parseHex(raw: []const u8) ?u32 {
    var s = std.mem.trim(u8, raw, " \t\r\n");
    if (s.len > 0 and s[0] == '#') s = s[1..];
    if (s.len == 3) {
        const r = std.fmt.parseInt(u32, s[0..1], 16) catch return null;
        const g = std.fmt.parseInt(u32, s[1..2], 16) catch return null;
        const b = std.fmt.parseInt(u32, s[2..3], 16) catch return null;
        return (r * 0x11 << 16) | (g * 0x11 << 8) | (b * 0x11);
    }
    if (s.len != 6) return null;
    return std.fmt.parseInt(u32, s, 16) catch null;
}

/// Converte ASCII e acentos latinos comuns para maiúsculas (para o modo Impact / CAPS).
pub fn paraMaiusculas(out: []u8, src: []const u8) []const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < src.len and n < out.len) {
        const l = letra(src, i);
        i += l.n;
        const up: u21 = if (l.cp >= 'a' and l.cp <= 'z')
            l.cp - 32
        else if (l.cp >= 0xE0 and l.cp <= 0xFE and l.cp != 0xF7)
            l.cp - 32
        else if (l.cp >= 0x430 and l.cp <= 0x44F) // Cirílico minúsculo -> maiúsculo
            l.cp - 32
        else if (l.cp == 0x451) // ё -> Ё
            0x401
        else
            l.cp;
        var buf: [4]u8 = undefined;
        const ulen = std.unicode.utf8Encode(up, &buf) catch continue;
        if (n + ulen > out.len) break;
        @memcpy(out[n..][0..ulen], buf[0..ulen]);
        n += ulen;
    }
    return out[0..n];
}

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
                // Busca binária nos limites UTF-8 da palavra: evita O(N²) em textos compridos sem espaço.
                var offs: [max_texto + 1]u32 = undefined;
                var no: usize = 0;
                var p = i;
                while (p < ufim and no < offs.len - 1) {
                    offs[no] = @intCast(p);
                    no += 1;
                    p += letra(texto, p).n;
                }
                offs[no] = @intCast(ufim);
                var si: usize = 0;
                while (si < no) {
                    var lo: usize = si + 1;
                    var hi: usize = no;
                    var best: usize = si + 1;
                    while (lo <= hi) {
                        const mid = lo + (hi - lo) / 2;
                        if (m.medir(texto[offs[si]..offs[mid]], px) <= max_w) {
                            best = mid;
                            lo = mid + 1;
                        } else {
                            if (mid == 0) break;
                            hi = mid - 1;
                        }
                    }
                    if (best < no) {
                        if (!q.por(offs[si], offs[best])) return q;
                        si = best;
                    } else {
                        ls = offs[si];
                        le = ufim;
                        break;
                    }
                }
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
/// palavra. Nem no menor coube: fica o menor (a barra cresce). Busca binária: no máximo ~9
/// medições, sem travar a interface com textos compridos.
pub fn ajustar(texto: []const u8, max_w: f32, max_h: f32, px_min: f32, px_max: f32, entrelinha: f32, m: Medidor) Ajuste {
    const hi_init = @max(px_min, px_max);
    const q_hi = quebrar(texto, max_w, hi_init, m);
    const h_hi = @as(f32, @floatFromInt(q_hi.n)) * hi_init * entrelinha;
    if ((h_hi <= max_h and !q_hi.cortou) or hi_init <= px_min) return .{ .px = hi_init, .quebra = q_hi, .altura = h_hi };

    const q_lo = quebrar(texto, max_w, px_min, m);
    const h_lo = @as(f32, @floatFromInt(q_lo.n)) * px_min * entrelinha;
    if (h_lo > max_h or q_lo.cortou) return .{ .px = px_min, .quebra = q_lo, .altura = h_lo };

    var lo = px_min;
    var hi = hi_init;
    var best: Ajuste = .{ .px = px_min, .quebra = q_lo, .altura = h_lo };
    var step: u8 = 0;
    while (step < 8 and hi - lo > 0.5) : (step += 1) {
        const mid = (lo + hi) * 0.5;
        const q = quebrar(texto, max_w, mid, m);
        const h = @as(f32, @floatFromInt(q.n)) * mid * entrelinha;
        if (h <= max_h and !q.cortou) {
            best = .{ .px = mid, .quebra = q, .altura = h };
            lo = mid;
        } else hi = mid;
    }
    return best;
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

/// A barra branca em cima (ou embaixo) de um GIF w×h: o texto no maior tamanho que cabe em
/// até metade da altura do GIF (sem nunca ficar menor que dá para ler), com margem dos lados.
pub fn barra(w: u32, h: u32, texto: []const u8, m: Medidor) Barra {
    return barraComEscala(w, h, texto, 1.0, m);
}

pub fn barraComEstilo(w: u32, h: u32, texto: []const u8, est: Estilo, m: Medidor) Barra {
    const wf: f32 = @floatFromInt(w);
    const hf: f32 = @floatFromInt(h);
    const k = std.math.clamp(est.escala_fonte, 0.5, 2.0);
    const ent = std.math.clamp(est.entrelinha, 0.9, 1.6);
    const resp = std.math.clamp(est.respiro, 0.5, 1.8);
    const margem = @max(6, wf * 0.055);
    const px_max = std.math.clamp(wf / 7.5 * k, 12, 130);
    const px_min = @min(px_max, @max(10, wf / 26 * @min(k, 1.0)));
    const max_h = @max(hf * 0.5 * @max(k, 1.0), px_min * ent * 2);
    const a = ajustar(texto, wf - 2 * margem, max_h, px_min, px_max, ent, m);
    if (a.quebra.n == 0) return .{ .altura = 0, .ajuste = a, .topo = 0, .linha_h = 0 };
    const pad = @max(5, a.px * 0.42 * resp);
    return .{
        .altura = @intFromFloat(@ceil(a.altura + 2 * pad)),
        .ajuste = a,
        .topo = pad,
        .linha_h = a.px * ent,
    };
}

pub fn barraComEscala(w: u32, h: u32, texto: []const u8, escala: f32, m: Medidor) Barra {
    return barraComEstilo(w, h, texto, .{ .escala_fonte = escala }, m);
}

/// Posição X de uma linha de largura `lw` dentro de `[x0, x0 + w]` conforme o alinhamento.
pub fn alinharX(x0: f32, w: f32, lw: f32, al: Alinhamento) f32 {
    return switch (al) {
        .esquerda => x0,
        .centro => x0 + (w - lw) / 2,
        .direita => x0 + (w - lw),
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

/// O balão de fala em um GIF w×h, apontando para `ponta` (em pixels do GIF).
pub fn balao(w: u32, h: u32, texto: []const u8, ponta: Ponto, m: Medidor) Balao {
    return balaoEx(w, h, texto, ponta, null, 1.0, m);
}

/// Versão com posição opcional do balão (`centro_norm`, de 0 a 1) e escala da fonte.
pub fn balaoEx(w: u32, h: u32, texto: []const u8, ponta: Ponto, centro_norm: ?[2]f32, escala: f32, m: Medidor) Balao {
    const wf: f32 = @floatFromInt(w);
    const hf: f32 = @floatFromInt(h);
    const k = std.math.clamp(escala, 0.5, 2.0);
    const margem = @max(5, wf * 0.04);
    const larg_max = wf - 2 * margem;
    const pad_x = @max(8, larg_max * 0.065);
    const px_max = std.math.clamp(wf / 10 * k, 11, 90);
    const px_min = @min(px_max, @max(10, wf / 30 * @min(k, 1.0)));
    const a = ajustar(texto, larg_max - 2 * pad_x, @max(hf * 0.38 * @max(k, 1.0), px_min * entrelinha_balao), px_min, px_max, entrelinha_balao, m);
    const pad_y = @max(6, a.px * 0.48);
    const bw = std.math.clamp(maisLarga(texto, &a, m) + 2 * pad_x, @min(larg_max, wf * 0.28), larg_max);
    const bh = a.altura + 2 * pad_y;
    const bx = if (centro_norm) |cn|
        std.math.clamp(cn[0] * wf - bw / 2, margem, wf - margem - bw)
    else
        std.math.clamp(ponta.x - bw / 2, margem, wf - margem - bw);
    const by = if (centro_norm) |cn|
        std.math.clamp(cn[1] * hf - bh / 2, margem, @max(margem, hf - margem - bh))
    else
        margem;
    const caixa: Ret = .{ .x = bx, .y = by, .w = bw, .h = bh };
    const raio = @min(@min(bh * 0.46, bw * 0.35), a.px * 0.95 + pad_y);
    const base = std.math.clamp(bw * 0.16, a.px * 0.65, a.px * 1.8);
    return .{
        .caixa = caixa,
        .raio = raio,
        .cauda = cauda(caixa, raio, ponta, base, wf, hf),
        .borda = @max(2.0, wf / 150),
        .ajuste = a,
        .topo = by + pad_y,
        .linha_h = a.px * entrelinha_balao,
    };
}

/// Uma cauda curva de quadrinhos (Bézier quadrática com espessura afinando até a ponta):
/// muito mais suave e expressiva que um triângulo duro.
pub const CaudaCurva = struct {
    p0: Ponto,
    p1: Ponto,
    p2: Ponto,
    raio_base: f32,
};

fn caudaCurvaDe(c: [3]Ponto) CaudaCurva {
    const p0: Ponto = .{ .x = (c[0].x + c[1].x) * 0.5, .y = (c[0].y + c[1].y) * 0.5 };
    const p2 = c[2];
    const base_w = @abs(c[1].x - c[0].x);
    const dx = p2.x - p0.x;
    const dy = p2.y - p0.y;
    // Curvatura suave puxada na direção horizontal da ponta (ou um leve arco quando está reta).
    const curva = if (@abs(dx) > 4) -dx * 0.24 else @max(base_w * 0.45, dy * 0.12);
    const p1: Ponto = .{
        .x = p0.x + dx * 0.45 + curva,
        .y = p0.y + dy * 0.58,
    };
    return .{ .p0 = p0, .p1 = p1, .p2 = p2, .raio_base = @max(base_w * 0.48, 3.5) };
}

/// Distância com sinal até a cauda curva (amostrada em 7 segmentos afinando até a ponta).
pub fn distCaudaCurva(p: Ponto, cc: CaudaCurva) f32 {
    const segs = 7;
    var best = std.math.inf(f32);
    var ax = cc.p0.x;
    var ay = cc.p0.y;
    var ar = cc.raio_base;
    for (1..segs + 1) |i| {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(segs));
        const it = 1.0 - t;
        const bx = it * it * cc.p0.x + 2.0 * it * t * cc.p1.x + t * t * cc.p2.x;
        const by = it * it * cc.p0.y + 2.0 * it * t * cc.p1.y + t * t * cc.p2.y;
        const br = cc.raio_base * std.math.pow(f32, 1.0 - t, 1.25);
        const ex = bx - ax;
        const ey = by - ay;
        const wx = p.x - ax;
        const wy = p.y - ay;
        const len = ex * ex + ey * ey;
        const k = if (len > 0.0001) std.math.clamp((wx * ex + wy * ey) / len, 0, 1) else 0;
        const dx = wx - ex * k;
        const dy = wy - ey * k;
        const r = ar + (br - ar) * k;
        const d = @sqrt(dx * dx + dy * dy) - r;
        if (d < best) best = d;
        ax = bx;
        ay = by;
        ar = br;
    }
    return best;
}

/// União suave (polynomial smooth-min) para juntar a base da cauda ao balão sem quina seca.
fn smin(a: f32, b: f32, k: f32) f32 {
    if (k <= 0) return @min(a, b);
    const h = @max(k - @abs(a - b), 0) / k;
    return @min(a, b) - h * h * k * 0.25;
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

/// Bolinhas pré-calculadas do balão de pensamento (evita cos/sin por pixel).
const NuvemPre = struct {
    puffs: [15]struct { x: f32, y: f32, r: f32 } = undefined,
    n: usize = 0,
    inner: Ret = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    inner_r: f32 = 0,

    fn init(b: Ret, cc: CaudaCurva) NuvemPre {
        var np: NuvemPre = .{
            .inner = .{ .x = b.x + 4, .y = b.y + 4, .w = @max(b.w - 8, 4), .h = @max(b.h - 8, 4) },
            .inner_r = @min(b.h * 0.4, b.w * 0.3),
        };
        const cx = b.cx();
        const cy = b.y + b.h * 0.5;
        const rx = @max(b.w * 0.46, 6);
        const ry = @max(b.h * 0.44, 6);
        const puff_r = std.math.clamp(@min(b.w, b.h) * 0.24, 6, 26);
        for (0..12) |i| {
            const ang = @as(f32, @floatFromInt(i)) * std.math.tau / 12.0;
            np.puffs[np.n] = .{ .x = cx + @cos(ang) * rx, .y = cy + @sin(ang) * ry, .r = puff_r };
            np.n += 1;
        }
        const ts = [_]f32{ 0.28, 0.62, 0.92 };
        const rs = [_]f32{ @max(cc.raio_base * 0.55, 4.5), @max(cc.raio_base * 0.36, 3.2), @max(cc.raio_base * 0.22, 2.2) };
        for (ts, rs) |t, r| {
            const it = 1.0 - t;
            np.puffs[np.n] = .{
                .x = it * it * cc.p0.x + 2.0 * it * t * cc.p1.x + t * t * cc.p2.x,
                .y = it * it * cc.p0.y + 2.0 * it * t * cc.p1.y + t * t * cc.p2.y,
                .r = r,
            };
            np.n += 1;
        }
        return np;
    }

    fn dist(np: *const NuvemPre, p: Ponto) f32 {
        var best = distRet(p, np.inner, np.inner_r);
        for (np.puffs[0..12]) |c| {
            const dx = p.x - c.x;
            const dy = p.y - c.y;
            const d = @sqrt(dx * dx + dy * dy) - c.r;
            best = smin(best, d, 3.0);
        }
        for (np.puffs[12..15]) |c| {
            const dx = p.x - c.x;
            const dy = p.y - c.y;
            const d = @sqrt(dx * dx + dy * dy) - c.r;
            if (d < best) best = d;
        }
        return best;
    }
};

/// Distância com sinal até um balão de grito (pontudo / starburst de quadrinhos).
fn distGrito(p: Ponto, b: Ret, cc: CaudaCurva) f32 {
    const cx = b.cx();
    const cy = b.y + b.h * 0.5;
    const rx = @max(b.w * 0.54, 10);
    const ry = @max(b.h * 0.56, 10);
    const dx = (p.x - cx) / rx;
    const dy = (p.y - cy) / ry;
    const ang = std.math.atan2(dy, dx);
    // 14 pontas triangulares ao redor da elipse.
    const wave = @abs(@mod(ang * (14.0 / std.math.tau) + 14.0, 1.0) - 0.5) * 2.0; // 0..1 dente de serra
    const rad_scale = 0.88 + 0.24 * wave;
    const r_norm = @sqrt(dx * dx + dy * dy);
    const d_burst = (r_norm - rad_scale) * @min(rx, ry);
    const d_cauda = distCaudaCurva(p, cc);
    return @min(d_burst, d_cauda);
}

fn distBalaoForma(p: Ponto, b: *const Balao, cc: CaudaCurva, tipo: TipoBalao, nuvem: *const NuvemPre) f32 {
    return switch (tipo) {
        .quadrinho => smin(distRet(p, b.caixa, b.raio), distCaudaCurva(p, cc), @min(b.raio * 0.45, 7.0)),
        .pensamento => nuvem.dist(p),
        .grito => distGrito(p, b.caixa, cc),
        .moderno => smin(distRet(p, b.caixa, @min(b.raio, 14)), distCaudaCurva(p, cc), 4.0),
    };
}

/// Desenha o balão de fala no estilo escolhido (quadrinho, pensamento, grito ou pílula moderna).
pub fn pintarBalao(px: []u8, w: u32, h: u32, b: *const Balao) void {
    pintarBalaoEstilo(px, w, h, b, Estilo.padrao(.balao));
}

pub fn pintarBalaoEstilo(px: []u8, w: u32, h: u32, b: *const Balao, est: Estilo) void {
    const fill_op: f32 = @as(f32, @floatFromInt(@min(est.opacidade_fundo, 100))) / 100.0;
    if (fill_op <= 0.005) return;
    const t: f32 = if (est.tipo_balao == .moderno) @max(1.2, b.borda * 0.55) else b.borda;
    const cc = caudaCurvaDe(b.cauda);
    const nuvem = if (est.tipo_balao == .pensamento) NuvemPre.init(b.caixa, cc) else NuvemPre{};
    const fill = Estilo.rgb(est.cor_fundo);
    const brd = Estilo.rgb(est.cor_borda);
    const fill_a: u8 = @intFromFloat(std.math.clamp(@round(fill_op * 255.0), 0, 255));
    const sh_ox: f32 = if (est.sombra) @max(2, b.borda * 1.1) else 0;
    const sh_oy: f32 = if (est.sombra) @max(3, b.borda * 1.7) else 0;
    const extra_pad: f32 = switch (est.tipo_balao) {
        .pensamento => std.math.clamp(@min(b.caixa.w, b.caixa.h) * 0.28, 10, 32),
        .grito => std.math.clamp(@min(b.caixa.w, b.caixa.h) * 0.22, 10, 26),
        else => if (est.sombra) @as(f32, 9) else 3,
    };
    var x0 = b.caixa.x;
    var y0 = b.caixa.y;
    var x1 = b.caixa.right();
    var y1 = b.caixa.bottom();
    for ([_]Ponto{ cc.p0, cc.p1, cc.p2 }) |p| {
        x0 = @min(x0, p.x - cc.raio_base);
        y0 = @min(y0, p.y - cc.raio_base);
        x1 = @max(x1, p.x + cc.raio_base);
        y1 = @max(y1, p.y + cc.raio_base);
    }
    const wf: f32 = @floatFromInt(w);
    const hf: f32 = @floatFromInt(h);
    const ix0: usize = @intFromFloat(std.math.clamp(@floor(x0 - extra_pad), 0, wf));
    const iy0: usize = @intFromFloat(std.math.clamp(@floor(y0 - extra_pad), 0, hf));
    const ix1: usize = @intFromFloat(std.math.clamp(@ceil(x1 + extra_pad + sh_ox), 0, wf));
    const iy1: usize = @intFromFloat(std.math.clamp(@ceil(y1 + extra_pad + sh_oy), 0, hf));
    // Miolo seguro de preenchimento direto (pula toda a matemática SDF dentro da caixa).
    const fast_ok = est.tipo_balao == .quadrinho or est.tipo_balao == .moderno or est.tipo_balao == .pensamento;
    const fast_m = b.raio + t + 3.0;
    const fx0 = b.caixa.x + fast_m;
    const fx1 = b.caixa.right() - fast_m;
    const fy0 = b.caixa.y + fast_m;
    const fy1 = b.caixa.bottom() - fast_m;
    for (iy0..iy1) |y| {
        const py = @as(f32, @floatFromInt(y)) + 0.5;
        const fast_y = fast_ok and py > fy0 and py < fy1 and fx1 > fx0;
        for (ix0..ix1) |x| {
            const px_f = @as(f32, @floatFromInt(x)) + 0.5;
            if (fast_y and px_f > fx0 and px_f < fx1) {
                const o = px[(y * w + x) * 4 ..][0..4];
                if (o[3] == 0) {
                    o.* = .{ fill[0], fill[1], fill[2], fill_a };
                    continue;
                }
            }
            const p: Ponto = .{ .x = px_f, .y = py };
            const d = distBalaoForma(p, b, cc, est.tipo_balao, &nuvem);
            const forma = std.math.clamp(0.5 - d, 0, 1) * fill_op;

            var r_out: f32 = 0;
            var g_out: f32 = 0;
            var b_out: f32 = 0;
            var a_out: f32 = 0;

            if (est.sombra and forma < 1.0) {
                const ps: Ponto = .{ .x = p.x - sh_ox, .y = p.y - sh_oy };
                const ds = distBalaoForma(ps, b, cc, est.tipo_balao, &nuvem);
                const sa = std.math.clamp(1.0 - (ds + 1.0) / 5.5, 0, 1) * 0.34 * fill_op;
                if (sa > 0.004) a_out = sa;
            }
            if (forma > 0) {
                const miolo = std.math.clamp(0.5 - (d + t), 0, 1);
                const raw_f = std.math.clamp(0.5 - d, 0.0001, 1);
                const k = miolo / raw_f;
                const fr = @as(f32, @floatFromInt(brd[0])) * (1 - k) + @as(f32, @floatFromInt(fill[0])) * k;
                const fg = @as(f32, @floatFromInt(brd[1])) * (1 - k) + @as(f32, @floatFromInt(fill[1])) * k;
                const fb = @as(f32, @floatFromInt(brd[2])) * (1 - k) + @as(f32, @floatFromInt(fill[2])) * k;
                const na = forma + a_out * (1 - forma);
                if (na > 0) {
                    r_out = (fr * forma + r_out * a_out * (1 - forma)) / na;
                    g_out = (fg * forma + g_out * a_out * (1 - forma)) / na;
                    b_out = (fb * forma + b_out * a_out * (1 - forma)) / na;
                    a_out = na;
                }
            }
            if (a_out <= 0.002) continue;
            const o = px[(y * w + x) * 4 ..][0..4];
            const a_old: f32 = @as(f32, @floatFromInt(o[3])) / 255;
            const a_new = a_out + a_old * (1 - a_out);
            if (a_new <= 0) continue;
            const cols = [3]f32{ r_out, g_out, b_out };
            for (0..3) |k| {
                const old: f32 = @floatFromInt(o[k]);
                o[k] = @intFromFloat(std.math.clamp(@round((cols[k] * a_out + old * a_old * (1 - a_out)) / a_new), 0, 255));
            }
            o[3] = @intFromFloat(std.math.clamp(@round(a_new * 255), 0, 255));
        }
    }
}

// --- O balão de recorte no topo (estilo clássico de meme do Discord) -----------------------

pub const Recorte = struct {
    /// Altura máxima do arco no centro (onde a curva desce mais no topo do GIF).
    arco_h: f32,
    /// Profundidade da curva nos cantos (um arco suave de cima para baixo).
    canto_h: f32,
    cauda: CaudaCurva,
    borda: f32,
    ajuste: Ajuste,
    topo: f32,
    linha_h: f32,
    margem_x: f32,
};

/// O recorte de balão colado no topo do GIF (funciona sem texto, como o meme clássico,
/// ou com texto opcional dentro do recorte).
pub fn recorte(w: u32, h: u32, texto: []const u8, ponta: Ponto, escala: f32, m: Medidor) Recorte {
    const wf: f32 = @floatFromInt(w);
    const hf: f32 = @floatFromInt(h);
    const k = std.math.clamp(escala, 0.5, 2.0);
    const margem_x = @max(8, wf * 0.07);
    const px_max = std.math.clamp(wf / 10 * k, 12, 86);
    const px_min = @min(px_max, @max(10, wf / 30 * @min(k, 1.0)));
    const a: Ajuste = if (texto.len > 0)
        ajustar(texto, wf - 2 * margem_x, @max(hf * 0.30 * @max(k, 1.0), px_min * entrelinha_balao), px_min, px_max, entrelinha_balao, m)
    else
        .{ .px = px_min, .quebra = .{}, .altura = 0 };
    const pad_y = @max(6, a.px * 0.35);
    const arco_base = std.math.clamp(hf * 0.17, 22, 86);
    const arco_h = if (a.quebra.n > 0) @max(arco_base, a.altura + pad_y * 2 + 10) else arco_base;
    const canto_h = @max(0, arco_h - @min(arco_h * 0.65, hf * 0.12));

    const tip: Ponto = .{
        .x = std.math.clamp(ponta.x, wf * 0.04, wf * 0.96),
        .y = std.math.clamp(ponta.y, @min(arco_h + 18, hf * 0.95), hf * 0.96),
    };
    const base_w = std.math.clamp(wf * 0.12, 16, 56);
    const bx = std.math.clamp(wf * 0.5 + (tip.x - wf * 0.5) * 0.52, wf * 0.16, wf * 0.84);
    const t_norm = (bx - wf * 0.5) / @max(wf * 0.5, 1);
    const arc_at_bx = arco_h - (arco_h - canto_h) * (t_norm * t_norm);
    const by = @max(2, arc_at_bx - base_w * 0.35);
    const tri: [3]Ponto = .{ .{ .x = bx - base_w * 0.5, .y = by }, .{ .x = bx + base_w * 0.5, .y = by }, tip };

    return .{
        .arco_h = arco_h,
        .canto_h = canto_h,
        .cauda = caudaCurvaDe(tri),
        .borda = @max(2.0, wf / 155),
        .ajuste = a,
        .topo = pad_y,
        .linha_h = a.px * entrelinha_balao,
        .margem_x = margem_x,
    };
}

/// Desenha o recorte no topo (ou na base se `est.barra_embaixo`) do GIF com borda e cauda curva suaves.
pub fn pintarRecorte(px: []u8, w: u32, h: u32, rc: *const Recorte, est: Estilo) void {
    const fill_op: f32 = @as(f32, @floatFromInt(@min(est.opacidade_fundo, 100))) / 100.0;
    if (fill_op <= 0.005) return;
    const wf: f32 = @floatFromInt(w);
    const hf: f32 = @floatFromInt(h);
    const fill = Estilo.rgb(est.cor_fundo);
    const brd = Estilo.rgb(est.cor_borda);
    const t = rc.borda;
    const half_w = @max(wf * 0.5, 1);
    const max_y = @min(hf, @ceil(@max(rc.arco_h, rc.cauda.p2.y) + rc.cauda.raio_base + 8));
    const iy1: usize = @intFromFloat(std.math.clamp(max_y, 0, hf));
    const fill_a: u8 = @intFromFloat(std.math.clamp(@round(fill_op * 255.0), 0, 255));
    const fast_top_y = rc.canto_h - t - 2.0;
    const blend_k: f32 = 8.0;
    for (0..iy1) |y| {
        const py = @as(f32, @floatFromInt(y)) + 0.5;
        const out_y = if (est.barra_embaixo) h - 1 - y else y;
        if (py < fast_top_y) {
            for (0..w) |x| {
                px[(out_y * w + x) * 4 ..][0..4].* = .{ fill[0], fill[1], fill[2], fill_a };
            }
            continue;
        }
        for (0..w) |x| {
            const px_f = @as(f32, @floatFromInt(x)) + 0.5;
            const u = (px_f - half_w) / half_w;
            const curva_y = rc.arco_h - (rc.arco_h - rc.canto_h) * (u * u);
            const slope = -2.0 * (rc.arco_h - rc.canto_h) * u / half_w;
            const d_arco = (py - curva_y) / @sqrt(1.0 + slope * slope);
            const d_cauda = distCaudaCurva(.{ .x = px_f, .y = py }, rc.cauda);
            const d = smin(d_arco, d_cauda, blend_k);
            const raw_f = std.math.clamp(0.5 - d, 0, 1);
            if (raw_f <= 0) continue;
            const forma = raw_f * fill_op;
            const miolo = std.math.clamp(0.5 - (d + t), 0, 1);
            const k = miolo / raw_f;
            const o = px[(out_y * w + x) * 4 ..][0..4];
            for (0..3) |ci| {
                const v = @as(f32, @floatFromInt(brd[ci])) * (1 - k) + @as(f32, @floatFromInt(fill[ci])) * k;
                o[ci] = @intFromFloat(std.math.clamp(@round(v), 0, 255));
            }
            o[3] = @intFromFloat(std.math.clamp(@round(forma * 255), 0, 255));
        }
    }
}

/// Preto por cima de `px` (RGBA w×h) na cobertura `alfa` (um byte por pixel): as letras.
pub fn pintarTexto(px: []u8, alfa: []const u8) void {
    pintarTextoCorEx(px, alfa, 0, 0, .{ 0, 0, 0 }, .{ 0, 0, 0 }, 0, false);
}

/// Letras coloridas em `px` (RGBA w×h) com contorno circular opcional (`contorno` em pixels, 0..8).
pub fn pintarTextoCor(px: []u8, alfa: []const u8, w: u32, h: u32, cor: [3]u8, cor_borda: [3]u8, contorno: u8) void {
    pintarTextoCorEx(px, alfa, w, h, cor, cor_borda, contorno, false);
}

/// Letras coloridas com contorno circular opcional e sombra projetada opcional.
pub fn pintarTextoCorEx(px: []u8, alfa: []const u8, w: u32, h: u32, cor: [3]u8, cor_borda: [3]u8, contorno: u8, sombra: bool) void {
    if (sombra and w > 2 and h > 2) {
        const ox: usize = 2;
        const oy: usize = 3;
        for (0..h - oy) |y| {
            for (0..w - ox) |x| {
                const a = alfa[y * w + x];
                if (a == 0) continue;
                const sa: u8 = @intCast((@as(u32, a) * 145) / 255);
                comporPixel(px[((y + oy) * w + (x + ox)) * 4 ..][0..4], .{ 0, 0, 0 }, sa);
            }
        }
    }
    if (contorno > 0 and w > 0 and h > 0) {
        const rad: i32 = @min(@as(i32, contorno), 8);
        const r2 = rad * rad;
        const wi: i32 = @intCast(w);
        const hi: i32 = @intCast(h);
        // Faixa horizontal ativa por linha (pula toda área vazia sem texto — ~30-60x mais rápido).
        const max_rows = 2048;
        const use_spans = h <= max_rows;
        var row_x0: [max_rows]u32 = undefined;
        var row_x1: [max_rows]u32 = undefined;
        var gy0: usize = h;
        var gy1: usize = 0;
        if (use_spans) {
            for (0..h) |uy| {
                const row = uy * w;
                var rx0: u32 = w;
                var rx1: u32 = 0;
                for (0..w) |ux| {
                    if (alfa[row + ux] != 0) {
                        const ux32: u32 = @intCast(ux);
                        if (ux32 < rx0) rx0 = ux32;
                        rx1 = ux32 + 1;
                    }
                }
                row_x0[uy] = rx0;
                row_x1[uy] = rx1;
                if (rx1 > 0) {
                    if (uy < gy0) gy0 = uy;
                    gy1 = uy + 1;
                }
            }
        } else {
            gy0 = 0;
            gy1 = h;
        }
        if (gy0 < gy1) {
            // Metade da largura horizontal do disco para cada |dy|.
            var half_dx: [9]i32 = @splat(0);
            for (0..@as(usize, @intCast(rad + 1))) |ady| {
                const dy_i: i32 = @intCast(ady);
                var dx: i32 = rad;
                while (dx > 0 and dx * dx + dy_i * dy_i > r2) dx -= 1;
                half_dx[ady] = dx;
            }
            const y_ini: usize = if (gy0 > @as(usize, @intCast(rad))) gy0 - @as(usize, @intCast(rad)) else 0;
            const y_fim: usize = @min(h, gy1 + @as(usize, @intCast(rad)));
            for (y_ini..y_fim) |uy| {
                const y: i32 = @intCast(uy);
                var span_x0: usize = 0;
                var span_x1: usize = w;
                if (use_spans) {
                    var mx0: u32 = w;
                    var mx1: u32 = 0;
                    const ny_lo: usize = if (uy > @as(usize, @intCast(rad))) uy - @as(usize, @intCast(rad)) else 0;
                    const ny_hi: usize = @min(h, uy + @as(usize, @intCast(rad)) + 1);
                    for (ny_lo..ny_hi) |ny| {
                        if (row_x1[ny] == 0) continue;
                        if (row_x0[ny] < mx0) mx0 = row_x0[ny];
                        if (row_x1[ny] > mx1) mx1 = row_x1[ny];
                    }
                    if (mx1 == 0) continue;
                    span_x0 = if (mx0 > @as(u32, @intCast(rad))) mx0 - @as(u32, @intCast(rad)) else 0;
                    span_x1 = @min(w, @as(usize, mx1) + @as(usize, @intCast(rad)));
                }
                for (span_x0..span_x1) |ux| {
                    const idx = uy * w + ux;
                    if (alfa[idx] == 255) continue;
                    const x: i32 = @intCast(ux);
                    var best: u8 = 0;
                    var dy: i32 = -rad;
                    while (dy <= rad) : (dy += 1) {
                        const ny = y + dy;
                        if (ny < 0 or ny >= hi) continue;
                        const uny: usize = @intCast(ny);
                        const hdx = half_dx[@intCast(@abs(dy))];
                        if (use_spans) {
                            if (row_x1[uny] == 0) continue;
                            if (x + hdx < @as(i32, @intCast(row_x0[uny])) or x - hdx >= @as(i32, @intCast(row_x1[uny]))) continue;
                        }
                        const row = uny * w;
                        const nx_lo: usize = @intCast(@max(0, x - hdx));
                        const nx_hi: usize = @intCast(@min(wi - 1, x + hdx));
                        for (nx_lo..nx_hi + 1) |nx| {
                            const a = alfa[row + nx];
                            if (a > best) {
                                best = a;
                                if (best == 255) break;
                            }
                        }
                        if (best == 255) break;
                    }
                    if (best == 0) continue;
                    comporPixel(px[idx * 4 ..][0..4], cor_borda, best);
                }
            }
        }
    }
    for (alfa, 0..) |a, i| {
        if (a == 0) continue;
        comporPixel(px[i * 4 ..][0..4], cor, a);
    }
}

fn comporPixel(o: *[4]u8, cor: [3]u8, a: u8) void {
    if (o[3] == 255) {
        const k: u32 = 255 - a;
        const au: u32 = a;
        for (0..3) |c| o[c] = @intCast((@as(u32, cor[c]) * au + @as(u32, o[c]) * k + 127) / 255);
        return;
    }
    const fa = @as(f32, @floatFromInt(a)) / 255.0;
    const old_a = @as(f32, @floatFromInt(o[3])) / 255.0;
    const na = fa + old_a * (1.0 - fa);
    if (na <= 0) return;
    for (0..3) |c| {
        const sc = @as(f32, @floatFromInt(cor[c]));
        const oc = @as(f32, @floatFromInt(o[c]));
        o[c] = @intFromFloat(std.math.clamp(@round((sc * fa + oc * old_a * (1.0 - fa)) / na), 0, 255));
    }
    o[3] = @intFromFloat(std.math.clamp(@round(na * 255.0), 0, 255));
}

// --- Cada quadro com a legenda ------------------------------------------------------------

/// O quadro `quadro` (RGBA w×h) com a legenda em `out`: no meme, a barra (`barra_px`, w ×
/// `barra_h`, opaca) em cima e o quadro embaixo (`out` tem w × (barra_h + h)); no balão
/// (`barra_h` = 0), a `camada` (RGBA w×h, alfa direto) por cima. O transparente do original
/// vira branco (o GIF que sai não tem fundo transparente).
pub fn compor(out: []u8, quadro: []const u8, w: u32, h: u32, barra_px: []const u8, barra_h: u32, camada: ?[]const u8) void {
    comporEx(out, quadro, w, h, barra_px, barra_h, false, camada, false);
}

/// Versão completa: permite barra embaixo (`barra_embaixo`), espelhar H/V, filtro de cor e tremor.
pub fn comporEx(out: []u8, quadro: []const u8, w: u32, h: u32, barra_px: []const u8, barra_h: u32, barra_embaixo: bool, camada: ?[]const u8, espelhar: bool) void {
    comporQuadro(out, quadro, w, h, barra_px, barra_h, barra_embaixo, camada, .{ .espelhar = espelhar }, 0);
}

pub fn comporQuadro(out: []u8, quadro: []const u8, w: u32, h: u32, barra_px: []const u8, barra_h: u32, barra_embaixo: bool, camada: ?[]const u8, est: Estilo, frame_idx: u32) void {
    const n_barra = @as(usize, w) * barra_h * 4;
    const n = @as(usize, w) * h;
    const dst = if (barra_embaixo) out[0 .. n * 4] else out[n_barra..][0 .. n * 4];
    if (n_barra > 0) {
        if (barra_embaixo)
            @memcpy(out[n * 4 ..][0..n_barra], barra_px[0..n_barra])
        else
            @memcpy(out[0..n_barra], barra_px[0..n_barra]);
    }
    // Tremor determinístico por quadro (no filtro Triggered, já entra um tremor forte automático).
    const shake_pct: u32 = @max(@as(u32, est.tremor), if (est.filtro == .triggered) @as(u32, 48) else 0);
    var jx: i32 = 0;
    var jy: i32 = 0;
    if (shake_pct > 0) {
        const amp: i32 = @max(1, @as(i32, @intCast(@min(w, h) * shake_pct / 1800)));
        const h1 = (frame_idx *% 2654435761) ^ 0x9E3779B9;
        const h2 = (frame_idx *% 2246822519) ^ 0x85EBCA6B;
        jx = @as(i32, @intCast(h1 % @as(u32, @intCast(amp * 2 + 1)))) - amp;
        jy = @as(i32, @intCast(h2 % @as(u32, @intCast(amp * 2 + 1)))) - amp;
    }
    const wi: i32 = @intCast(w);
    const hi: i32 = @intCast(h);
    for (0..h) |y| {
        const sy_raw: i32 = @as(i32, @intCast(if (est.espelhar_v) h - 1 - y else y)) + jy;
        const sy: usize = @intCast(std.math.clamp(sy_raw, 0, hi - 1));
        const srow = sy * w;
        const drow = y * w;
        for (0..w) |x| {
            const sx_raw: i32 = @as(i32, @intCast(if (est.espelhar) w - 1 - x else x)) + jx;
            const sx: usize = @intCast(std.math.clamp(sx_raw, 0, wi - 1));
            const s = quadro[(srow + sx) * 4 ..][0..4];
            const o = dst[(drow + x) * 4 ..][0..4];
            const a: u32 = s[3];
            var rgb: [3]u8 = .{
                @intCast((@as(u32, s[0]) * a + 255 * (255 - a) + 127) / 255),
                @intCast((@as(u32, s[1]) * a + 255 * (255 - a) + 127) / 255),
                @intCast((@as(u32, s[2]) * a + 255 * (255 - a) + 127) / 255),
            };
            if (est.filtro != .nenhum) rgb = filtrarPixel(rgb, est.filtro);
            o[0] = rgb[0];
            o[1] = rgb[1];
            o[2] = rgb[2];
            o[3] = 255;
            if (camada) |cm| {
                const l = cm[(drow + x) * 4 ..][0..4];
                const la: u32 = l[3];
                if (la == 0) continue;
                for (0..3) |k| o[k] = @intCast((@as(u32, l[k]) * la + @as(u32, o[k]) * (255 - la) + 127) / 255);
            }
        }
    }
}

/// Aplica um filtro de cor meme em um pixel RGB.
pub fn filtrarPixel(rgb: [3]u8, f: FiltroCor) [3]u8 {
    const r: f32 = @floatFromInt(rgb[0]);
    const g: f32 = @floatFromInt(rgb[1]);
    const b: f32 = @floatFromInt(rgb[2]);
    return switch (f) {
        .nenhum => rgb,
        .pb => blk: {
            const l: u8 = @intFromFloat(std.math.clamp(r * 0.299 + g * 0.587 + b * 0.114, 0, 255));
            break :blk .{ l, l, l };
        },
        .inverter => .{ 255 - rgb[0], 255 - rgb[1], 255 - rgb[2] },
        .sepia => .{
            @intFromFloat(std.math.clamp(r * 0.393 + g * 0.769 + b * 0.189, 0, 255)),
            @intFromFloat(std.math.clamp(r * 0.349 + g * 0.686 + b * 0.168, 0, 255)),
            @intFromFloat(std.math.clamp(r * 0.272 + g * 0.534 + b * 0.131, 0, 255)),
        },
        .deepfry => blk: {
            // Alto contraste + supersaturação quente + posterização leve de meme frito.
            const lum = r * 0.299 + g * 0.587 + b * 0.114;
            const sr = lum + (r - lum) * 2.45;
            const sg = lum + (g - lum) * 2.15;
            const sb = lum + (b - lum) * 1.85;
            const cr = std.math.clamp((sr - 128.0) * 1.65 + 138.0, 0, 255);
            const cg = std.math.clamp((sg - 128.0) * 1.55 + 124.0, 0, 255);
            const cb = std.math.clamp((sb - 128.0) * 1.50 + 106.0, 0, 255);
            break :blk .{
                @as(u8, @intFromFloat(cr)) & 0xF0,
                @as(u8, @intFromFloat(cg)) & 0xF0,
                @as(u8, @intFromFloat(cb)) & 0xF0,
            };
        },
        .triggered => .{
            @intFromFloat(std.math.clamp(r * 1.35 + 68.0, 0, 255)),
            @intFromFloat(std.math.clamp(g * 0.52, 0, 255)),
            @intFromFloat(std.math.clamp(b * 0.48, 0, 255)),
        },
    };
}

/// Ajusta o atraso de um quadro pela velocidade escolhida (mínimo 20 ms, o teto prático dos GIFs).
pub fn escalarAtraso(ms: u32, velocidade: f32) u32 {
    const v = std.math.clamp(velocidade, 0.25, 4.0);
    const scaled: u32 = @intFromFloat(@round(@as(f32, @floatFromInt(@max(ms, 20))) / v));
    return std.math.clamp(scaled, 20, 65_535);
}

/// Cadenciador de quadros com erro fracionário acumulado: mantém 30 fps sem deriva e,
/// em velocidades altas (2x–4x) em que o atraso cairia abaixo do piso de 20 ms dos GIFs,
/// descarta quadros intermediários suavemente somando o tempo no quadro mantido.
pub const Ritmo = struct {
    velocidade: f32 = 1.0,
    acc_ms: f32 = 0,
    tem_pend: bool = false,

    /// Decide o que fazer quando chega um novo quadro de `ms`:
    /// - `.acumular`: o quadro pendente ainda está abaixo do piso de 20 ms; descarta o novo e soma o tempo.
    /// - `.emitir`: emite o quadro pendente com o atraso devolvido (em ms) e guarda o novo como pendente.
    /// - `.guardar`: primeiro quadro — apenas guarda como pendente.
    pub const Acao = union(enum) { guardar, acumular, emitir: u32 };

    pub fn proximo(r: *Ritmo, ms: u32) Acao {
        const v = std.math.clamp(r.velocidade, 0.25, 4.0);
        const dt = @as(f32, @floatFromInt(@max(ms, 20))) / v;
        if (!r.tem_pend) {
            r.tem_pend = true;
            r.acc_ms = dt;
            return .guardar;
        }
        if (r.acc_ms < 18.0) {
            r.acc_ms += dt;
            return .acumular;
        }
        const cs: u32 = @intFromFloat(std.math.clamp(@round(r.acc_ms / 10.0), 2.0, 65535.0));
        const emit_ms = cs * 10;
        r.acc_ms = (r.acc_ms - @as(f32, @floatFromInt(emit_ms))) + dt;
        return .{ .emitir = emit_ms };
    }

    /// Fecha o último quadro pendente, se houver.
    pub fn fechar(r: *Ritmo) ?u32 {
        if (!r.tem_pend) return null;
        r.tem_pend = false;
        const cs: u32 = @intFromFloat(std.math.clamp(@round(r.acc_ms / 10.0), 2.0, 65535.0));
        return cs * 10;
    }
};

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

test "legenda gif: recorte do topo, contorno nas letras, maiúsculas, espelhar e velocidade" {
    const gpa = std.testing.allocator;
    const m = Fixa.medidor();
    // Maiúsculas com acentos latinos e cirílico.
    var up: [128]u8 = undefined;
    try std.testing.expectEqualStrings("QUANDO O CÓDIGO É BOM", paraMaiusculas(&up, "quando o código é bom"));
    try std.testing.expectEqualStrings("ПРИВЕТ Ё", paraMaiusculas(&up, "привет ё"));

    // Palavra de 200 letras sem espaço: quebra rápido sem estourar.
    const longa: [200]u8 = @splat('a');
    const ql = quebrar(&longa, 40, 10, m);
    try std.testing.expect(ql.cortou and ql.n > 1);
    const al = ajustar(&longa, 40, 60, 8, 30, 1.1, m);
    try std.testing.expectEqual(@as(f32, 8), al.px);

    // Recorte no topo: funciona sem texto (meme clássico) e pinta o topo + ponta.
    const w: u32 = 200;
    const h: u32 = 160;
    const px = try gpa.alloc(u8, w * h * 4);
    defer gpa.free(px);
    @memset(px, 0);
    const rc = recorte(w, h, "", .{ .x = 90, .y = 120 }, 1.0, m);
    try std.testing.expect(rc.arco_h > 20);
    pintarRecorte(px, w, h, &rc, Estilo.padrao(.recorte));
    // Topo no centro: branco opaco.
    const top_c = px[(2 * w + w / 2) * 4 ..][0..4];
    try std.testing.expectEqualSlices(u8, &.{ 255, 255, 255, 255 }, top_c);
    // Longe embaixo: transparente.
    try std.testing.expectEqual(@as(u8, 0), px[((h - 4) * w + 4) * 4 + 3]);

    // Contorno nas letras: pixel vizinho ganha a cor da borda.
    var img: [9 * 4]u8 = @splat(0);
    var alfa: [9]u8 = @splat(0);
    alfa[4] = 255; // centro de 3×3
    pintarTextoCor(&img, &alfa, 3, 3, .{ 255, 255, 255 }, .{ 10, 20, 30 }, 1);
    try std.testing.expectEqualSlices(u8, &.{ 255, 255, 255, 255 }, img[4 * 4 ..][0..4]);
    try std.testing.expectEqualSlices(u8, &.{ 10, 20, 30, 255 }, img[1 * 4 ..][0..4]);

    // Compor com barra embaixo e espelhado.
    const bpx = [_]u8{ 9, 9, 9, 255, 8, 8, 8, 255 };
    const qdr = [_]u8{ 1, 2, 3, 255, 4, 5, 6, 255 };
    var out: [16]u8 = undefined;
    comporEx(&out, &qdr, 2, 1, &bpx, 1, true, null, true);
    try std.testing.expectEqualSlices(u8, &.{ 4, 5, 6, 255, 1, 2, 3, 255, 9, 9, 9, 255, 8, 8, 8, 255 }, &out);

    // Velocidade.
    try std.testing.expectEqual(@as(u32, 50), escalarAtraso(100, 2.0));
    try std.testing.expectEqual(@as(u32, 200), escalarAtraso(100, 0.5));
    try std.testing.expectEqual(@as(u32, 20), escalarAtraso(20, 3.0));

    // Hex parsing e filtros de cor.
    try std.testing.expectEqual(@as(?u32, 0xFF5500), parseHex("#ff5500"));
    try std.testing.expectEqual(@as(?u32, 0xFF5500), parseHex("f50"));
    try std.testing.expectEqual(@as(?u32, null), parseHex("zzzzzz"));
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 255 }, &filtrarPixel(.{ 0, 255, 0 }, .inverter));
    const pb = filtrarPixel(.{ 100, 100, 100 }, .pb);
    try std.testing.expectEqual(pb[0], pb[1]);
    const tr = filtrarPixel(.{ 100, 100, 100 }, .triggered);
    try std.testing.expect(tr[0] > tr[1] and tr[0] > tr[2]);

    // Cadenciador (Ritmo): 30 quadros de 33 ms em 1x (~990 ms) e 4x (~250 ms, sem travar no piso de 20 ms).
    var r1: Ritmo = .{ .velocidade = 1.0 };
    var tot1: u32 = 0;
    var n1: u32 = 0;
    for (0..30) |_| switch (r1.proximo(33)) {
        .emitir => |ms| {
            tot1 += ms;
            n1 += 1;
        },
        else => {},
    };
    if (r1.fechar()) |ms| {
        tot1 += ms;
        n1 += 1;
    }
    try std.testing.expectEqual(@as(u32, 30), n1);
    try std.testing.expect(tot1 >= 970 and tot1 <= 1010);

    var r4: Ritmo = .{ .velocidade = 4.0 };
    var tot4: u32 = 0;
    var n4: u32 = 0;
    for (0..30) |_| switch (r4.proximo(33)) {
        .emitir => |ms| {
            tot4 += ms;
            n4 += 1;
        },
        else => {},
    };
    if (r4.fechar()) |ms| {
        tot4 += ms;
        n4 += 1;
    }
    try std.testing.expect(n4 >= 10 and n4 <= 15);
    try std.testing.expect(tot4 >= 220 and tot4 <= 290);
}
