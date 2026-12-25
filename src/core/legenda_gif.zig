//! Legenda nos GIFs, a parte sem dependências (testada no `zig build test`): onde o texto
//! quebra e de que tamanho ele sai (a barra branca em cima do GIF, como nos memes, ou o balão
//! de fala), a ponta do balão, o desenho do balão, a junção da legenda com cada quadro, o
//! tamanho do GIF que sai e o que fazer quando ele passa do limite de envio. Quem baixa,
//! decodifica, desenha as letras e envia é ui/legenda_gif.zig; quem escreve o GIF,
//! core/gif_escrita.zig.
const std = @import("std");
const media_url = @import("../net/media_url.zig");
const gif_clipe = @import("gif_clipe.zig");

/// `nenhum`: sem legenda principal, só os textos soltos (core/legenda_projeto.zig) por cima
/// da imagem, ou nenhum texto (só cortar, girar, mudar a velocidade…).
pub const Modo = enum { meme, recorte, balao, impact, nenhum };
pub const Alinhamento = enum { esquerda, centro, direita };
pub const Reproducao = enum { normal, reverso, vai_volta };
pub const TipoBalao = enum { quadrinho, pensamento, grito, moderno };
pub const FiltroCor = enum { nenhum, deepfry, pb, inverter, sepia, triggered };

pub const max_familia = 64;
/// O `Estilo.fonte` que usa a família escolhida do sistema.
pub const fonte_sistema: u8 = 5;

/// As opções de estilo, tipografia e efeitos do GIF.
pub const Estilo = struct {
    cor_texto: u32 = 0x000000,
    cor_fundo: u32 = 0xFFFFFF,
    cor_borda: u32 = 0x000000,
    /// Opacidade do fundo da barra/balão (0 a 100%).
    opacidade_fundo: u8 = 100,
    /// Estilo da fonte: 0=Meme/Impact, 1=Sans, 2=Serif, 3=Mono, 4=Comic, 5=uma família do
    /// sistema (`familia`).
    fonte: u8 = 0,
    /// O nome da família do sistema (com zeros no fim), quando `fonte` é 5.
    familia: [max_familia]u8 = @splat(0),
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
    /// Espessura do contorno das letras (0 = sem contorno, até 8), em pixels de um GIF de
    /// 480: num menor ou maior ele acompanha o tamanho (`contornoPx`).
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
            .recorte => .{ .cor_texto = 0x111116, .cor_fundo = 0xFFFFFF, .cor_borda = 0x18181F, .entrelinha = entrelinha_balao },
            .balao => .{ .cor_texto = 0x111116, .cor_fundo = 0xFFFFFF, .cor_borda = 0x18181F, .sombra = true, .tipo_balao = .quadrinho, .entrelinha = entrelinha_balao },
            .impact, .nenhum => .{ .cor_texto = 0xFFFFFF, .cor_fundo = 0x000000, .cor_borda = 0x000000, .maiusculas = true, .contorno = 3, .sombra_texto = true },
        };
    }

    pub fn nomeFamilia(e: *const Estilo) []const u8 {
        return std.mem.sliceTo(&e.familia, 0);
    }

    /// Escolhe a família `nome` do sistema. Um nome que não cabe fica como estava.
    pub fn porFamilia(e: *Estilo, nome: []const u8) void {
        if (nome.len == 0 or nome.len > max_familia) return;
        e.familia = @splat(0);
        @memcpy(e.familia[0..nome.len], nome);
        e.fonte = fonte_sistema;
    }

    pub fn rgb(hex: u32) [3]u8 {
        return .{ @truncate(hex >> 16), @truncate(hex >> 8), @truncate(hex) };
    }
};

/// Quais controles mudam o GIF em cada formato. O que não muda fica escondido (nada de
/// controle que não faz nada) e `efetivo` o tira do desenho.
pub const Controles = struct {
    /// A cor do fundo (barra, recorte, balão) e os presets com fundo. No Topo/Base o texto
    /// vai direto na imagem.
    fundo: bool,
    /// A opacidade do fundo: só onde ele fica por cima da imagem. A barra fica fora dela,
    /// sem nada atrás para aparecer, e sai sempre inteira.
    opacidade: bool,
    /// Negrito: as fontes de um peso só (Impact, Anton…) já são pesadas.
    negrito: bool,
};

pub fn controles(modo: Modo, peso_unico: bool) Controles {
    return .{
        .fundo = modo != .impact and modo != .nenhum,
        .opacidade = modo == .recorte or modo == .balao,
        .negrito = !peso_unico,
    };
}

/// O estilo que vale no desenho: o que só um controle escondido mudaria volta ao padrão do
/// formato. A prévia e o GIF saem iguais, e o que ficou escondido não refaz a legenda.
pub fn efetivo(modo: Modo, est: Estilo, peso_unico: bool) Estilo {
    var e = est;
    const k = controles(modo, peso_unico);
    const p = Estilo.padrao(modo);
    if (!k.fundo) e.cor_fundo = p.cor_fundo;
    if (!k.opacidade) e.opacidade_fundo = 100;
    if (!k.negrito) e.negrito = true;
    if (modo != .balao) {
        e.tipo_balao = p.tipo_balao;
        e.sombra = p.sombra;
    }
    if (modo != .meme and modo != .recorte) e.barra_embaixo = false;
    return e;
}

/// O alfa do fundo da legenda (0 a 255) no estilo `efetivo`.
pub fn alfaFundo(est: Estilo) u8 {
    return @intFromFloat(@round(@as(f32, @floatFromInt(@min(est.opacidade_fundo, 100))) * 2.55));
}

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

/// Aparece como emoji sem precisar do FE0F, fora do plano dos emoji (U+1F000 em diante).
const emoji_soltos = [_][2]u21{
    .{ 0x231A, 0x231B }, .{ 0x23E9, 0x23EC }, .{ 0x23F0, 0x23F0 }, .{ 0x23F3, 0x23F3 }, .{ 0x25FD, 0x25FE },
    .{ 0x2614, 0x2615 }, .{ 0x2648, 0x2653 }, .{ 0x267F, 0x267F }, .{ 0x2693, 0x2693 }, .{ 0x26A1, 0x26A1 },
    .{ 0x26AA, 0x26AB }, .{ 0x26BD, 0x26BE }, .{ 0x26C4, 0x26C5 }, .{ 0x26CE, 0x26CE }, .{ 0x26D4, 0x26D4 },
    .{ 0x26EA, 0x26EA }, .{ 0x26F2, 0x26F3 }, .{ 0x26F5, 0x26F5 }, .{ 0x26FA, 0x26FA }, .{ 0x26FD, 0x26FD },
    .{ 0x2705, 0x2705 }, .{ 0x270A, 0x270B }, .{ 0x2728, 0x2728 }, .{ 0x274C, 0x274C }, .{ 0x274E, 0x274E },
    .{ 0x2753, 0x2755 }, .{ 0x2757, 0x2757 }, .{ 0x2795, 0x2797 }, .{ 0x27B0, 0x27B0 }, .{ 0x27BF, 0x27BF },
    .{ 0x2B1B, 0x2B1C }, .{ 0x2B50, 0x2B50 }, .{ 0x2B55, 0x2B55 },
};

fn regional(cp: u21) bool {
    return cp >= 0x1F1E6 and cp <= 0x1F1FF;
}

fn tomDePele(cp: u21) bool {
    return cp >= 0x1F3FB and cp <= 0x1F3FF;
}

fn emojiBase(cp: u21, com_fe0f: bool) bool {
    if (cp >= 0x1F000 and cp <= 0x1FAFF) return true;
    // ©, ™, ❤, ☀…: letra comum sem o FE0F, emoji com ele.
    if (com_fe0f and (cp == 0xA9 or cp == 0xAE or (cp >= 0x203C and cp <= 0x2BFF) or cp == 0x3030 or cp == 0x303D or cp == 0x3297 or cp == 0x3299)) return true;
    for (emoji_soltos) |f| if (cp >= f[0] and cp <= f[1]) return true;
    return false;
}

/// Quantos bytes tem o emoji que começa em `i`, com tudo o que faz parte dele: o FE0F, o tom
/// de pele, o que vem ligado por U+200D (a família, a profissão), a bandeira (duas letras
/// regionais, ou a preta com as etiquetas) e a tecla (2️⃣). null = não é emoji.
pub fn emojiEm(texto: []const u8, i: usize) ?usize {
    if (i >= texto.len) return null;
    const l = letra(texto, i);
    var j = i + l.n;
    const prox = struct {
        fn f(t: []const u8, k: usize) u21 {
            return if (k < t.len) letra(t, k).cp else 0;
        }
    }.f;
    if ((l.cp >= '0' and l.cp <= '9') or l.cp == '#' or l.cp == '*') {
        if (prox(texto, j) == 0xFE0F) j += 3;
        return if (prox(texto, j) == 0x20E3) j + 3 - i else null;
    }
    if (regional(l.cp)) return if (regional(prox(texto, j))) j + 4 - i else l.n;
    if (!emojiBase(l.cp, prox(texto, j) == 0xFE0F)) return null;
    while (j < texto.len) {
        const k = letra(texto, j);
        if (k.cp == 0xFE0F or k.cp == 0x20E3 or tomDePele(k.cp) or (k.cp >= 0xE0020 and k.cp <= 0xE007F)) {
            j += k.n;
        } else if (k.cp == 0x200D and j + k.n < texto.len) {
            const z = letra(texto, j + k.n);
            if (!emojiBase(z.cp, true)) break;
            j += k.n + z.n;
        } else break;
    }
    return j - i;
}

/// O tamanho de um GIF com o lado maior de 480 é 1: os limites das letras, o contorno e as
/// sombras acompanham as imagens maiores (a prévia e o arquivo saem com as mesmas proporções).
pub fn fatorLado(w: u32, h: u32) f32 {
    return @as(f32, @floatFromInt(@max(w, h))) / 480.0;
}

/// O contorno de `c` (0 a 8, em pixels de um GIF de 480) numa imagem w×h, em pixels dela.
pub fn contornoPx(c: u8, w: u32, h: u32) u8 {
    if (c == 0) return 0;
    const v = @round(@as(f32, @floatFromInt(@min(c, 8))) * fatorLado(w, h));
    return @intFromFloat(std.math.clamp(v, 1, max_contorno));
}
pub const max_contorno = 40;

fn espaco(b: u8) bool {
    return b == ' ' or b == '\t' or b == '\r';
}

/// O fim da próxima unidade a partir de `i` (fora dos espaços): uma letra CJK sozinha ou uma
/// palavra até o próximo espaço, quebra de linha ou letra CJK.
fn fimUnidade(texto: []const u8, i: usize, fim: usize) usize {
    const l = letra(texto, i);
    if (cjk(l.cp)) return i + l.n;
    // Um emoji é uma unidade: a linha pode quebrar antes e depois dele, nunca no meio.
    if (emojiEm(texto, i)) |n| return @min(i + n, fim);
    var j = i;
    while (j < fim) {
        if (espaco(texto[j]) or texto[j] == '\n') break;
        const k = letra(texto, j);
        if (j > i and (cjk(k.cp) or emojiEm(texto, j) != null)) break;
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
            if (m.medir(texto[i..ufim], px) <= max_w or emojiEm(texto, i) != null) {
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
    const px_max = std.math.clamp(wf / 7.5 * k, 12, 130 * @max(1, fatorLado(w, h)));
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
    pub fn cy(r: Ret) f32 {
        return r.y + r.h / 2;
    }
};

pub const entrelinha_balao: f32 = 1.1;

pub const Balao = struct {
    caixa: Ret,
    raio: f32,
    /// A ponta: os dois cantos da base (no lado do balão virado para o alvo) e a ponta.
    cauda: [3]Ponto,
    borda: f32,
    ajuste: Ajuste,
    topo: f32,
    linha_h: f32,
    /// O respiro dos lados: as linhas vão de caixa.x + pad_x a caixa.right() - pad_x.
    pad_x: f32,
};

/// O balão de fala em um GIF w×h, apontando para `ponta` (em pixels do GIF).
pub fn balao(w: u32, h: u32, texto: []const u8, ponta: Ponto, m: Medidor) Balao {
    return balaoEx(w, h, texto, ponta, null, .{ .entrelinha = entrelinha_balao }, m);
}

/// Versão com posição opcional do balão (`centro_norm`, de 0 a 1) e o estilo (o tamanho da
/// fonte, a entrelinha e o respiro).
pub fn balaoEx(w: u32, h: u32, texto: []const u8, ponta: Ponto, centro_norm: ?[2]f32, est: Estilo, m: Medidor) Balao {
    const wf: f32 = @floatFromInt(w);
    const hf: f32 = @floatFromInt(h);
    const k = std.math.clamp(est.escala_fonte, 0.5, 2.0);
    const ent = std.math.clamp(est.entrelinha, 0.9, 1.6);
    const resp = std.math.clamp(est.respiro, 0.5, 1.8);
    const margem = @max(5, wf * 0.04);
    const larg_max = wf - 2 * margem;
    const pad_x = @max(8, larg_max * 0.065 * resp);
    const px_max = std.math.clamp(wf / 10 * k, 11, 90 * @max(1, fatorLado(w, h)));
    const px_min = @min(px_max, @max(10, wf / 30 * @min(k, 1.0)));
    const a = ajustar(texto, larg_max - 2 * pad_x, @max(hf * 0.38 * @max(k, 1.0), px_min * ent), px_min, px_max, ent, m);
    const pad_y = @max(6, a.px * 0.48 * resp);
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
        .linha_h = a.px * ent,
        .pad_x = pad_x,
    };
}

/// Os segmentos em que a cauda curva é amostrada.
const segs_cauda = 7;

/// Uma cauda curva de quadrinhos (Bézier quadrática com espessura afinando até a ponta):
/// muito mais suave e expressiva que um triângulo duro.
pub const CaudaCurva = struct {
    p0: Ponto,
    p1: Ponto,
    p2: Ponto,
    raio_base: f32,
    /// A curva amostrada e a espessura em cada ponto, feitas uma vez por cauda (a distância
    /// é pedida para cada pixel em volta do balão).
    pts: [segs_cauda + 1]Ponto = undefined,
    raios: [segs_cauda + 1]f32 = undefined,
};

/// A cauda curva de uma ponta [canto, canto, ponta]: a base pode estar em qualquer lado (a
/// curva sai perpendicular a ela, na direção da ponta).
fn caudaCurvaDe(c: [3]Ponto) CaudaCurva {
    const p0: Ponto = .{ .x = (c[0].x + c[1].x) * 0.5, .y = (c[0].y + c[1].y) * 0.5 };
    const p2 = c[2];
    const ex = c[1].x - c[0].x;
    const ey = c[1].y - c[0].y;
    const base_w = @sqrt(ex * ex + ey * ey);
    // T ao longo da base, N saindo dela para o lado da ponta.
    var tx: f32 = 1;
    var ty: f32 = 0;
    if (base_w > 0.0001) {
        tx = ex / base_w;
        ty = ey / base_w;
    }
    var nx = -ty;
    var ny = tx;
    const dx = p2.x - p0.x;
    const dy = p2.y - p0.y;
    if (nx * dx + ny * dy < 0) {
        nx = -nx;
        ny = -ny;
    }
    const dt = dx * tx + dy * ty;
    const dn = dx * nx + dy * ny;
    // Curvatura suave puxada contra o desvio da ponta ao longo da base (ou um leve arco
    // quando ela sai reta).
    const curva = if (@abs(dt) > 4) -dt * 0.24 else @max(base_w * 0.45, dn * 0.12);
    const at = dt * 0.45 + curva;
    const an = dn * 0.58;
    const p1: Ponto = .{ .x = p0.x + tx * at + nx * an, .y = p0.y + ty * at + ny * an };
    var cc: CaudaCurva = .{ .p0 = p0, .p1 = p1, .p2 = p2, .raio_base = @max(base_w * 0.48, 3.5) };
    for (0..segs_cauda + 1) |i| {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(segs_cauda));
        const it = 1.0 - t;
        cc.pts[i] = .{
            .x = it * it * p0.x + 2.0 * it * t * p1.x + t * t * p2.x,
            .y = it * it * p0.y + 2.0 * it * t * p1.y + t * t * p2.y,
        };
        cc.raios[i] = cc.raio_base * std.math.pow(f32, it, 1.25);
    }
    return cc;
}

/// Distância com sinal até a cauda curva (amostrada em 7 segmentos afinando até a ponta).
pub fn distCaudaCurva(p: Ponto, cc: CaudaCurva) f32 {
    var best = std.math.inf(f32);
    for (1..segs_cauda + 1) |i| {
        const a = cc.pts[i - 1];
        const b = cc.pts[i];
        const ar = cc.raios[i - 1];
        const br = cc.raios[i];
        const ex = b.x - a.x;
        const ey = b.y - a.y;
        const wx = p.x - a.x;
        const wy = p.y - a.y;
        const len = ex * ex + ey * ey;
        const k = if (len > 0.0001) std.math.clamp((wx * ex + wy * ey) / len, 0, 1) else 0;
        const dx = wx - ex * k;
        const dy = wy - ey * k;
        const r = ar + (br - ar) * k;
        const d = @sqrt(dx * dx + dy * dy) - r;
        if (d < best) best = d;
    }
    return best;
}

/// União suave (polynomial smooth-min) para juntar a base da cauda ao balão sem quina seca.
fn smin(a: f32, b: f32, k: f32) f32 {
    if (k <= 0) return @min(a, b);
    const h = @max(k - @abs(a - b), 0) / k;
    return @min(a, b) - h * h * k * 0.25;
}

/// O lado do balão de onde sai a ponta.
pub const Lado = enum { baixo, cima, esquerda, direita };

/// O lado de `b` virado para `alvo`: aquele de que o alvo está mais para fora. Com o alvo
/// dentro do balão, embaixo.
pub fn ladoDaPonta(b: Ret, alvo: Ponto) Lado {
    const fx = @max(b.x - alvo.x, alvo.x - b.right());
    const fy = @max(b.y - alvo.y, alvo.y - b.bottom());
    if (fx <= 0 and fy <= 0) return .baixo;
    if (fx > fy) return if (alvo.x < b.x) .esquerda else .direita;
    return if (alvo.y < b.y) .cima else .baixo;
}

/// O lado virado para o alvo, se entre ele e a borda do GIF cabe a ponta; senão o de cima
/// ou de baixo virado para o alvo; senão embaixo.
fn ladoComEspaco(b: Ret, alvo: Ponto, min_len: f32, lim_w: f32, lim_h: f32) Lado {
    const Esp = struct {
        fn de(l: Lado, r: Ret, w: f32, h: f32) f32 {
            return switch (l) {
                .baixo => h - r.bottom(),
                .cima => r.y,
                .esquerda => r.x,
                .direita => w - r.right(),
            };
        }
    };
    const precisa = min_len * 0.75;
    const l = ladoDaPonta(b, alvo);
    if (Esp.de(l, b, lim_w, lim_h) >= precisa) return l;
    if (l == .esquerda or l == .direita) {
        const v: Lado = if (alvo.y < b.cy()) .cima else .baixo;
        if (Esp.de(v, b, lim_w, lim_h) >= precisa) return v;
    }
    return .baixo;
}

/// A ponta do balão `b` (cantos arredondados de `raio`) apontando para `alvo`, com a base de
/// largura `base`. Ela sai do lado virado para o alvo (cima, baixo ou um dos lados), ao menos
/// um pouco para fora dele, e fica dentro do GIF (lim_w × lim_h); um clique dentro do balão
/// aponta para baixo. A base fica na parte reta daquele lado, puxada para o lado da ponta, e
/// entra um pouco no balão para os dois virarem um desenho só.
pub fn cauda(b: Ret, raio: f32, alvo: Ponto, base: f32, lim_w: f32, lim_h: f32) [3]Ponto {
    const min_len = @max(base * 0.9, b.h * 0.35);
    const entra = @max(1, base * 0.3);
    const lado = ladoComEspaco(b, alvo, min_len, lim_w, lim_h);
    switch (lado) {
        .baixo, .cima => {
            const ponta: Ponto = .{
                .x = std.math.clamp(alvo.x, 0, lim_w),
                .y = if (lado == .baixo)
                    std.math.clamp(alvo.y, @min(b.bottom() + min_len, lim_h), lim_h)
                else
                    std.math.clamp(alvo.y, 0, @max(b.y - min_len, 0)),
            };
            var lo = b.x + raio + base / 2;
            var hi = b.right() - raio - base / 2;
            if (lo > hi) {
                lo = b.cx();
                hi = lo;
            }
            const cx = std.math.clamp(b.cx() + (ponta.x - b.cx()) * 0.6, lo, hi);
            const by = if (lado == .baixo) b.bottom() - entra else b.y + entra;
            return .{ .{ .x = cx - base / 2, .y = by }, .{ .x = cx + base / 2, .y = by }, ponta };
        },
        .esquerda, .direita => {
            const ponta: Ponto = .{
                .x = if (lado == .direita)
                    std.math.clamp(alvo.x, @min(b.right() + min_len, lim_w), lim_w)
                else
                    std.math.clamp(alvo.x, 0, @max(b.x - min_len, 0)),
                .y = std.math.clamp(alvo.y, 0, lim_h),
            };
            var lo = b.y + raio + base / 2;
            var hi = b.bottom() - raio - base / 2;
            if (lo > hi) {
                lo = b.cy();
                hi = lo;
            }
            const cy = std.math.clamp(b.cy() + (ponta.y - b.cy()) * 0.6, lo, hi);
            const bx = if (lado == .direita) b.right() - entra else b.x + entra;
            return .{ .{ .x = bx, .y = cy - base / 2 }, .{ .x = bx, .y = cy + base / 2 }, ponta };
        },
    }
}

/// Arrastando o balão: o centro novo mantém a distância entre o centro e o ponto em que ele
/// foi pego (em vez de pular o centro para o cursor). Tudo de 0 a 1 na imagem.
pub fn arrastarCentro(centro0: [2]f32, mouse0: [2]f32, mouse: [2]f32) [2]f32 {
    return .{
        std.math.clamp(centro0[0] + (mouse[0] - mouse0[0]), 0, 1),
        std.math.clamp(centro0[1] + (mouse[1] - mouse0[1]), 0, 1),
    };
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

/// Até onde vão as pontas do grito (em raios da elipse).
const grito_pico: f32 = 1.12;

/// Os raios da elipse do grito em volta da caixa `b`.
fn gritoRaios(b: Ret) [2]f32 {
    return .{ @max(b.w * 0.54, 10), @max(b.h * 0.56, 10) };
}

/// Distância com sinal até um balão de grito (pontudo / starburst de quadrinhos).
fn distGrito(p: Ponto, b: Ret, cc: CaudaCurva) f32 {
    const cx = b.cx();
    const cy = b.cy();
    const r = gritoRaios(b);
    const dx = (p.x - cx) / r[0];
    const dy = (p.y - cy) / r[1];
    const ang = std.math.atan2(dy, dx);
    // 14 pontas triangulares ao redor da elipse.
    const wave = @abs(@mod(ang * (14.0 / std.math.tau) + 14.0, 1.0) - 0.5) * 2.0; // 0..1 dente de serra
    const rad_scale = (grito_pico - 0.24) + 0.24 * wave;
    const r_norm = @sqrt(dx * dx + dy * dy);
    // Em pixels: a diferença dividida pelo gradiente (a elipse achatada não estica a borda
    // nas pontas dos lados).
    const d_burst = if (r_norm < 0.0001) -rad_scale * @min(r[0], r[1]) else blk: {
        const gx = dx / r[0];
        const gy = dy / r[1];
        const g = @sqrt(gx * gx + gy * gy) / r_norm;
        break :blk (r_norm - rad_scale) / @max(g, 0.000001);
    };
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
    // Em volta da forma: a borda suave e o desfoque da sombra.
    const extra_pad: f32 = if (est.sombra) 9 else 3;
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
    // As formas que passam da caixa: as pontas do grito e as bolinhas da nuvem.
    switch (est.tipo_balao) {
        .grito => {
            const r = gritoRaios(b.caixa);
            x0 = @min(x0, b.caixa.cx() - r[0] * grito_pico);
            x1 = @max(x1, b.caixa.cx() + r[0] * grito_pico);
            y0 = @min(y0, b.caixa.cy() - r[1] * grito_pico);
            y1 = @max(y1, b.caixa.cy() + r[1] * grito_pico);
        },
        .pensamento => for (nuvem.puffs[0..nuvem.n]) |pf| {
            x0 = @min(x0, pf.x - pf.r);
            y0 = @min(y0, pf.y - pf.r);
            x1 = @max(x1, pf.x + pf.r);
            y1 = @max(y1, pf.y + pf.r);
        },
        else => {},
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
    return recorteEst(w, h, texto, ponta, .{ .escala_fonte = escala, .entrelinha = entrelinha_balao }, m);
}

/// O recorte com o estilo: o tamanho da fonte, a entrelinha e o respiro (o arco cresce com
/// ele). `ponta` em pixels do GIF sem virar (veja `alvoRecorte`).
pub fn recorteEst(w: u32, h: u32, texto: []const u8, ponta: Ponto, est: Estilo, m: Medidor) Recorte {
    const wf: f32 = @floatFromInt(w);
    const hf: f32 = @floatFromInt(h);
    const k = std.math.clamp(est.escala_fonte, 0.5, 2.0);
    const ent = std.math.clamp(est.entrelinha, 0.9, 1.6);
    const resp = std.math.clamp(est.respiro, 0.5, 1.8);
    const margem_x = @max(8, wf * 0.07);
    const px_max = std.math.clamp(wf / 10 * k, 12, 86 * @max(1, fatorLado(w, h)));
    const px_min = @min(px_max, @max(10, wf / 30 * @min(k, 1.0)));
    const a: Ajuste = if (texto.len > 0)
        ajustar(texto, wf - 2 * margem_x, @max(hf * 0.30 * @max(k, 1.0), px_min * ent), px_min, px_max, ent, m)
    else
        .{ .px = px_min, .quebra = .{}, .altura = 0 };
    const pad_y = @max(6, a.px * 0.35 * resp);
    const arco_base = std.math.clamp(hf * 0.17, 22, 86 * @max(1, fatorLado(w, h)));
    const arco_h = if (a.quebra.n > 0) @max(arco_base, a.altura + pad_y * 2 + 10) else arco_base;
    const canto_h = @max(0, arco_h - @min(arco_h * 0.65, hf * 0.12));

    const tip: Ponto = .{
        .x = std.math.clamp(ponta.x, wf * 0.04, wf * 0.96),
        .y = std.math.clamp(ponta.y, @min(arco_h + 18, hf * 0.95), hf * 0.96),
    };
    const base_w = std.math.clamp(wf * 0.12, 16, 56 * @max(1, fatorLado(w, h)));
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
        .linha_h = a.px * ent,
        .margem_x = margem_x,
    };
}

/// O alvo da ponta do recorte em pixels do GIF w×h a partir do ponto clicado (0 a 1, como se
/// vê). Embaixo, o recorte é feito no topo e virado de cabeça para baixo: o alvo vira junto.
pub fn alvoRecorte(ponta: [2]f32, w: u32, h: u32, embaixo: bool) Ponto {
    const wf: f32 = @floatFromInt(w);
    const hf: f32 = @floatFromInt(h);
    return .{ .x = ponta[0] * wf, .y = if (embaixo) (1.0 - ponta[1]) * hf else ponta[1] * hf };
}

/// Onde a ponta do recorte `rc` aparece no GIF w×h (0 a 1, como se vê): o contrário de
/// `alvoRecorte`, depois dos limites da ponta.
pub fn pontaRecorteNaTela(rc: *const Recorte, w: u32, h: u32, embaixo: bool) [2]f32 {
    const wf: f32 = @floatFromInt(@max(w, 1));
    const hf: f32 = @floatFromInt(@max(h, 1));
    const p = rc.cauda.p2;
    return .{ p.x / wf, if (embaixo) (hf - p.y) / hf else p.y / hf };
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
    pintarTextoLado(px, alfa, w, h, cor, cor_borda, contorno, if (sombra) .{ 2, 3 } else .{ 0, 0 });
}

/// Como `pintarTextoCorEx`, com a distância da sombra em pixels ({0, 0} = sem sombra).
pub fn pintarTextoLado(px: []u8, alfa: []const u8, w: u32, h: u32, cor: [3]u8, cor_borda: [3]u8, contorno: u8, sombra: [2]u32) void {
    if (sombra[1] > 0 and w > sombra[0] and h > sombra[1]) {
        const ox: usize = sombra[0];
        const oy: usize = sombra[1];
        for (0..h - oy) |y| {
            for (0..w - ox) |x| {
                const a = alfa[y * w + x];
                if (a == 0) continue;
                const sa: u8 = @intCast((@as(u32, a) * 145) / 255);
                sobrepor(px[((y + oy) * w + (x + ox)) * 4 ..][0..4], .{ 0, 0, 0 }, sa);
            }
        }
    }
    if (contorno > 0 and w > 0 and h > 0) {
        const rad: i32 = @min(@as(i32, contorno), max_contorno);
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
            var half_dx: [max_contorno + 1]i32 = @splat(0);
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
                    sobrepor(px[idx * 4 ..][0..4], cor_borda, best);
                }
            }
        }
    }
    for (alfa, 0..) |a, i| {
        if (a == 0) continue;
        sobrepor(px[i * 4 ..][0..4], cor, a);
    }
}

/// Uma cor com a cobertura `a` por cima de um pixel RGBA (alfa direto).
pub fn sobrepor(o: *[4]u8, cor: [3]u8, a: u8) void {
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
    comporQuadroBpp(out, quadro, 4, w, h, barra_px, barra_h, barra_embaixo, camada, est, frame_idx);
}

/// Um pixel RGBA por cima do branco (o GIF que sai não tem fundo transparente).
pub fn sobreBranco(s: [4]u8) [3]u8 {
    const a: u32 = s[3];
    return .{
        @intCast((@as(u32, s[0]) * a + 255 * (255 - a) + 127) / 255),
        @intCast((@as(u32, s[1]) * a + 255 * (255 - a) + 127) / 255),
        @intCast((@as(u32, s[2]) * a + 255 * (255 - a) + 127) / 255),
    };
}

/// Um quadro RGBA por cima do branco, no lugar (o alfa fica 255): a prévia mostra o
/// transparente como ele sai no GIF (e os filtros de cor pegam o branco, como na saída).
pub fn achatarSobreBranco(px: []u8) void {
    var i: usize = 0;
    while (i + 4 <= px.len) : (i += 4) {
        const rgb = sobreBranco(px[i..][0..4].*);
        px[i..][0..4].* = .{ rgb[0], rgb[1], rgb[2], 255 };
    }
}

/// RGBA (n pixels) para RGB por cima do branco: o que o reverso guarda de cada quadro.
pub fn rgbSobreBranco(dst: []u8, src: []const u8) void {
    const n = @min(dst.len / 3, src.len / 4);
    for (0..n) |i| dst[i * 3 ..][0..3].* = sobreBranco(src[i * 4 ..][0..4].*);
}

/// Como `comporQuadro`, com o quadro em RGBA (`bpp` 4, o transparente vira branco) ou já
/// em RGB por cima do branco (`bpp` 3, o que o reverso guarda).
pub fn comporQuadroBpp(out: []u8, quadro: []const u8, bpp: u8, w: u32, h: u32, barra_px: []const u8, barra_h: u32, barra_embaixo: bool, camada: ?[]const u8, est: Estilo, frame_idx: u32) void {
    std.debug.assert(bpp == 3 or bpp == 4);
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
            const o = dst[(drow + x) * 4 ..][0..4];
            var rgb: [3]u8 = if (bpp == 4) sobreBranco(quadro[(srow + sx) * 4 ..][0..4].*) else quadro[(srow + sx) * 3 ..][0..3].*;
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

/// No máximo tantas passadas (cada uma diminui a imagem ou perde quadros).
pub const max_tentativas: u32 = 8;

/// Como acabou uma passada: o GIF coube e foi gravado, deu erro (ou parou), ou saiu (ou,
/// pela conta, sairia) com `bytes`.
pub const Passo = union(enum) { pronto, falhou, bytes: u64 };
pub const Desfecho = enum { pronto, falhou, grande };

/// Faz passadas (`passar`, com o plano e o número dela) até o GIF caber em `limite`: cada
/// uma que passa diminui a imagem e depois perde quadros (`proximo`). Sem caber em nenhuma
/// das `max_tentativas`, ou sem mais o que tirar, é grande demais.
pub fn reduzirAteCaber(ctx: anytype, comptime passar: fn (@TypeOf(ctx), Plano, u32) Passo, limite: u64, lado_base: u32) Desfecho {
    var plano: Plano = .{};
    var t: u32 = 0;
    while (t < max_tentativas) : (t += 1) {
        switch (passar(ctx, plano, t)) {
            .pronto => return .pronto,
            .falhou => return .falhou,
            .bytes => |b| switch (proximo(plano, b, limite, lado_base)) {
                // Coube sem quadro nenhum: nada a fazer.
                .coube => return .falhou,
                .tentar => |np| plano = np,
                .desistir => return .grande,
            },
        }
    }
    return .grande;
}

/// Por que o original foi cortado ao abrir (o que entra no GIF): pelos `duracao_max_ms` ou
/// pelos `quadros_max`.
pub const Corte = enum { nenhum, tempo, quadros };

/// Chegando mais um quadro depois de `quadros` que somam `ms`: ele ainda entra?
pub fn corteEm(quadros: u32, ms: u64) Corte {
    if (ms >= duracao_max_ms) return .tempo;
    if (quadros >= quadros_max) return .quadros;
    return .nenhum;
}

/// Os quadros da prévia ao vivo, espalhados pelo GIF inteiro dentro de um teto (`cap`
/// quadros): enquanto cabem, entram todos; com a lista cheia, ela fica com 1 de cada 2 (o
/// tempo de quem sai soma no anterior) e dos que chegam passa a entrar 1 de cada 2, e assim
/// por diante. No fim os guardados cobrem o GIF todo, com o tempo certo. `Q` tem `ms: u32`.
pub fn AmostraPrevia(comptime Q: type) type {
    return struct {
        const Self = @This();
        lista: std.ArrayList(Q) = .empty,
        cap: usize,
        passo: u32 = 1,
        visto: u32 = 0,

        pub fn init(cap: usize) Self {
            // Par: depois de cada metade, os guardados são os múltiplos do passo novo.
            return .{ .cap = @max(2, cap & ~@as(usize, 1)) };
        }

        /// Chegou o quadro de `ms`: true = guardar (com `por`); false = o tempo dele já foi
        /// somado no último guardado. `soltar` solta quem sai da lista.
        pub fn chega(s: *Self, ms: u32, comptime soltar: fn (Q) void) bool {
            defer s.visto += 1;
            if (s.visto % s.passo != 0) {
                s.somar(ms);
                return false;
            }
            if (s.lista.items.len >= s.cap) {
                s.metade(soltar);
                if (s.visto % s.passo != 0) {
                    s.somar(ms);
                    return false;
                }
            }
            return true;
        }

        pub fn por(s: *Self, gpa: std.mem.Allocator, q: Q) !void {
            try s.lista.append(gpa, q);
        }

        /// O tempo de um quadro que não ficou vai no último guardado.
        pub fn somar(s: *Self, ms: u32) void {
            if (s.lista.items.len > 0) s.lista.items[s.lista.items.len - 1].ms +|= ms;
        }

        fn metade(s: *Self, comptime soltar: fn (Q) void) void {
            const it = s.lista.items;
            var n: usize = 0;
            var i: usize = 0;
            while (i < it.len) : (i += 2) {
                var q = it[i];
                if (i + 1 < it.len) {
                    q.ms +|= it[i + 1].ms;
                    soltar(it[i + 1]);
                }
                it[n] = q;
                n += 1;
            }
            s.lista.shrinkRetainingCapacity(n);
            s.passo *|= 2;
        }

        pub fn deinit(s: *Self, gpa: std.mem.Allocator, comptime soltar: fn (Q) void) void {
            for (s.lista.items) |q| soltar(q);
            s.lista.deinit(gpa);
        }
    };
}

/// Os quadros do reverso e do vai-e-volta, guardados pequenos: em RGB (por cima do branco),
/// sem a legenda (ela entra na escrita) e, do segundo em diante, só o que mudou do anterior
/// (o XOR dos dois, com as sequências de zeros puladas). Um quadro inteiro fica em `atual`,
/// e andar para trás ou para a frente é aplicar o XOR de cada passo. Um GIF de câmera parada
/// cabe inteiro em pouca memória; passando do `teto`, os quadros seguintes ficam de fora
/// (`cortou`).
pub const Filme = struct {
    gpa: std.mem.Allocator,
    /// Bytes de um quadro (w × h × 3).
    tam: usize,
    /// O quadro em que se está (`pos`), inteiro.
    atual: []u8,
    pos: usize = 0,
    /// As diferenças, uma atrás da outra; `quadros[i]` diz onde está a de i (do i-1 para o i).
    dados: std.ArrayList(u8) = .empty,
    quadros: std.ArrayList(Meta) = .empty,
    teto: usize,
    cortou: bool = false,

    pub const Meta = struct { ini: usize, fim: usize, ms: u32, idx: u32 };

    pub fn init(gpa: std.mem.Allocator, w: u32, h: u32, teto: usize) !Filme {
        const tam = @as(usize, w) * h * 3;
        return .{ .gpa = gpa, .tam = tam, .atual = try gpa.alloc(u8, tam), .teto = teto };
    }

    pub fn deinit(f: *Filme) void {
        f.gpa.free(f.atual);
        f.dados.deinit(f.gpa);
        f.quadros.deinit(f.gpa);
    }

    pub fn n(f: *const Filme) usize {
        return f.quadros.items.len;
    }

    /// A memória que os quadros guardados ocupam.
    pub fn bytes(f: *const Filme) usize {
        return f.tam + f.dados.items.len;
    }

    /// Mais um quadro (RGB, `tam` bytes) depois do último, durando `ms`; `idx` é o número
    /// dele no original. false = não coube no teto (fica de fora, e os próximos também).
    pub fn por(f: *Filme, rgb: []const u8, ms: u32, idx: u32) !bool {
        if (f.cortou) return false;
        std.debug.assert(rgb.len >= f.tam);
        if (f.quadros.items.len == 0) {
            if (f.tam > f.teto) {
                f.cortou = true;
                return false;
            }
            try f.quadros.append(f.gpa, .{ .ini = 0, .fim = 0, .ms = ms, .idx = idx });
            @memcpy(f.atual, rgb[0..f.tam]);
            f.pos = 0;
            return true;
        }
        // Sempre a partir do último (quem guarda vai em ordem).
        f.ir(f.quadros.items.len - 1);
        const ini = f.dados.items.len;
        try codificarXor(f.gpa, &f.dados, rgb[0..f.tam], f.atual);
        if (f.bytes() > f.teto) {
            f.dados.shrinkRetainingCapacity(ini);
            f.cortou = true;
            return false;
        }
        f.quadros.append(f.gpa, .{ .ini = ini, .fim = f.dados.items.len, .ms = ms, .idx = idx }) catch |e| {
            f.dados.shrinkRetainingCapacity(ini);
            return e;
        };
        @memcpy(f.atual, rgb[0..f.tam]);
        f.pos = f.quadros.items.len - 1;
        return true;
    }

    /// O tempo de um quadro que não entrou (o plano pulou) soma no último.
    pub fn somar(f: *Filme, ms: u32) void {
        if (f.quadros.items.len > 0) f.quadros.items[f.quadros.items.len - 1].ms +|= ms;
    }

    /// Leva `atual` até o quadro `i`.
    pub fn ir(f: *Filme, i: usize) void {
        while (f.pos > i) : (f.pos -= 1) aplicarXor(f.atual, f.dadosDe(f.pos));
        while (f.pos < i) {
            f.pos += 1;
            aplicarXor(f.atual, f.dadosDe(f.pos));
        }
    }

    fn dadosDe(f: *const Filme, i: usize) []const u8 {
        const q = f.quadros.items[i];
        return f.dados.items[q.ini..q.fim];
    }
};

fn porVarint(gpa: std.mem.Allocator, o: *std.ArrayList(u8), v: usize) !void {
    var x = v;
    while (x >= 0x80) : (x >>= 7) try o.append(gpa, @as(u8, @truncate(x)) | 0x80);
    try o.append(gpa, @truncate(x));
}

fn lerVarint(s: []const u8, i: *usize) usize {
    var v: usize = 0;
    var sh: usize = 0;
    while (i.* < s.len) {
        const b = s[i.*];
        i.* += 1;
        v |= std.math.shl(usize, b & 0x7F, sh);
        if (b < 0x80) break;
        sh += 7;
    }
    return v;
}

/// O XOR de `novo` com `velho` em `o`: pares (quantos zeros pular, quantos bytes vêm) e os
/// bytes. Uma sequência de menos de 8 zeros no meio dos bytes vai junto com eles; os zeros
/// do fim não vão.
fn codificarXor(gpa: std.mem.Allocator, o: *std.ArrayList(u8), novo: []const u8, velho: []const u8) !void {
    const n = novo.len;
    var i: usize = 0;
    while (i < n) {
        var j = i;
        while (j < n and novo[j] == velho[j]) j += 1;
        if (j >= n) break;
        const zeros = j - i;
        var k = j;
        while (k < n) {
            if (novo[k] != velho[k]) {
                k += 1;
                continue;
            }
            var z = k;
            while (z < n and z - k < 8 and novo[z] == velho[z]) z += 1;
            if (z - k >= 8 or z >= n) break;
            k = z;
        }
        try porVarint(gpa, o, zeros);
        try porVarint(gpa, o, k - j);
        const ini = o.items.len;
        try o.resize(gpa, ini + (k - j));
        for (o.items[ini..], novo[j..k], velho[j..k]) |*d, a, b| d.* = a ^ b;
        i = k;
    }
}

/// Aplica no lugar o XOR guardado por `codificarXor` (o mesmo para ir e para voltar).
fn aplicarXor(px: []u8, s: []const u8) void {
    var i: usize = 0;
    var o: usize = 0;
    while (i < s.len) {
        o += lerVarint(s, &i);
        const l = lerVarint(s, &i);
        for (px[o..][0..l], s[i..][0..l]) |*d, x| d.* ^= x;
        o += l;
        i += l;
    }
}

/// Os textos de um pedido à thread da legenda (o endereço do original e, para fazer o GIF,
/// as duas legendas), com um dono só: quem pede passa para a vaga da thread com `entregar`.
pub const Pedido = struct {
    url: []u8 = &.{},
    texto: []u8 = &.{},
    texto_baixo: []u8 = &.{},

    pub fn novo(gpa: std.mem.Allocator, url: []const u8, texto: []const u8, texto_baixo: []const u8) !Pedido {
        const u = try gpa.dupe(u8, url);
        errdefer gpa.free(u);
        const t = try gpa.dupe(u8, texto);
        errdefer gpa.free(t);
        const b = try gpa.dupe(u8, texto_baixo);
        return .{ .url = u, .texto = t, .texto_baixo = b };
    }

    pub fn soltar(p: *Pedido, gpa: std.mem.Allocator) void {
        gpa.free(p.url);
        gpa.free(p.texto);
        gpa.free(p.texto_baixo);
        p.* = .{};
    }
};

/// Passa o pedido `de` para a `vaga` da thread e cria a thread (`criar`). De todo jeito `de`
/// fica vazio e só a vaga é dona do pedido: com a vaga ocupada, ou se a thread não nasce, ele
/// é solto aqui (quem pediu não solta nada). true = a thread nasceu.
pub fn entregar(gpa: std.mem.Allocator, vaga: *Pedido, de: *Pedido, ocupada: bool, ctx: anytype, comptime criar: fn (@TypeOf(ctx)) bool) bool {
    var p = de.*;
    de.* = .{};
    if (ocupada) {
        p.soltar(gpa);
        return false;
    }
    vaga.* = p;
    if (criar(ctx)) return true;
    vaga.soltar(gpa);
    return false;
}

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
    return nomeArquivoExt(buf, titulo, ".gif");
}

/// O mesmo com a extensão `ext` (".gif" ou ".png"). Só letras e números ASCII e hífens: um
/// título com barra, ponto ou outra coisa nunca vira outro caminho.
pub fn nomeArquivoExt(buf: *[48]u8, titulo_ext: []const u8, ext: *const [4]u8) []const u8 {
    // A extensão que o título já trazia não vai para o nome.
    const titulo = if (std.mem.lastIndexOfScalar(u8, titulo_ext, '.')) |p| (if (p > 0 and titulo_ext.len - p <= 5 and std.mem.indexOfScalar(u8, titulo_ext[p..], ' ') == null) titulo_ext[0..p] else titulo_ext) else titulo_ext;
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
    @memcpy(buf[n..][0..4], ext);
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

test "legenda gif: o emoji inteiro é uma unidade só, e a letra comum não é emoji" {
    const casos = [_]struct { t: []const u8, n: ?usize }{
        .{ .t = "😀a", .n = 4 },
        .{ .t = "👍🏽!", .n = 8 },
        .{ .t = "👨‍👩‍👧 oi", .n = 18 },
        .{ .t = "🇧🇷🇯🇵", .n = 8 },
        .{ .t = "2️⃣", .n = 7 },
        .{ .t = "❤️ ", .n = 6 },
        .{ .t = "⚡", .n = 3 },
        .{ .t = "❤", .n = null },
        .{ .t = "2a", .n = null },
        .{ .t = "é", .n = null },
        .{ .t = "\u{200D}", .n = null },
        .{ .t = "😀\u{200D}", .n = 4 },
        .{ .t = "\xF0\x9F", .n = null },
        .{ .t = "", .n = null },
    };
    for (casos) |k| try std.testing.expectEqual(k.n, emojiEm(k.t, 0));
    // Uma fila sem espaço quebra entre os emoji, nunca no meio de um.
    const t = "👨‍👩‍👧👍🏽😀🇧🇷";
    const q = quebrar(t, 1, 10, Fixa.medidor());
    try std.testing.expect(q.n >= 4);
    var tb: [64]u8 = undefined;
    try std.testing.expectEqualStrings("AÇÃO 👍🏽", paraMaiusculas(&tb, "ação 👍🏽"));
}

test "legenda gif: o contorno acompanha o tamanho da imagem e o nome não leva a extensão velha" {
    try std.testing.expectEqual(@as(u8, 3), contornoPx(3, 480, 200));
    try std.testing.expectEqual(@as(u8, 7), contornoPx(3, 700, 1080));
    try std.testing.expectEqual(@as(u8, 1), contornoPx(3, 100, 90));
    try std.testing.expectEqual(@as(u8, 0), contornoPx(0, 1080, 1080));
    try std.testing.expectEqual(@as(u8, max_contorno), contornoPx(8, 8000, 8000));
    var b: [48]u8 = undefined;
    try std.testing.expectEqualStrings("minha-foto.png", nomeArquivoExt(&b, "Minha foto.JPEG", ".png"));
    try std.testing.expectEqualStrings("etc-passwd.gif", nomeArquivo(&b, "../../etc/passwd"));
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

test "legenda gif: o pedido à thread tem um dono só, mesmo quando ela não nasce" {
    const gpa = std.testing.allocator;
    const Criar = struct {
        fn nao(_: void) bool {
            return false;
        }
        fn sim(_: void) bool {
            return true;
        }
    };
    var vaga: Pedido = .{};
    // A thread não nasce: o pedido é solto na entrega. Quem pediu soltar o seu depois (como
    // antes) não solta de novo.
    var p = try Pedido.novo(gpa, "demo:gif", "quando compila", "");
    try std.testing.expect(!entregar(gpa, &vaga, &p, false, {}, Criar.nao));
    p.soltar(gpa);
    vaga.soltar(gpa);
    // A vaga ocupada: o mesmo.
    var q = try Pedido.novo(gpa, "demo:gif", "a", "b");
    try std.testing.expect(!entregar(gpa, &vaga, &q, true, {}, Criar.sim));
    q.soltar(gpa);
    // Nasceu: a vaga fica com os textos até a thread acabar.
    var r = try Pedido.novo(gpa, "demo:gif", "oi", "tchau");
    try std.testing.expect(entregar(gpa, &vaga, &r, false, {}, Criar.sim));
    try std.testing.expectEqual(@as(usize, 0), r.texto.len);
    try std.testing.expectEqualStrings("oi", vaga.texto);
    try std.testing.expectEqualStrings("tchau", vaga.texto_baixo);
    r.soltar(gpa);
    vaga.soltar(gpa);
}

test "legenda gif: o reverso guarda só o que muda e volta cada quadro exato" {
    const gpa = std.testing.allocator;
    const w: u32 = 200;
    const h: u32 = 120;
    const tam = @as(usize, w) * h * 3;
    const quadro = try gpa.alloc(u8, tam);
    defer gpa.free(quadro);
    const Desenho = struct {
        /// Fundo em degradê parado e um quadrado de 10×10 andando.
        fn f(px: []u8, i: usize) void {
            for (0..h) |y| for (0..w) |x| {
                const o = (y * w + x) * 3;
                px[o..][0..3].* = .{ @truncate(x), @truncate(y * 2), @truncate(x + y) };
            };
            const qx = (i * 3) % (w - 10);
            const qy = (i * 2) % (h - 10);
            for (qy..qy + 10) |y| for (qx..qx + 10) |x| {
                px[(y * w + x) * 3 ..][0..3].* = .{ 250, @truncate(i), 10 };
            };
        }
    };
    // 200 quadros crus dariam 14 MB; o teto é 4 MB e cabe tudo.
    const teto = 4 * 1024 * 1024;
    var f = try Filme.init(gpa, w, h, teto);
    defer f.deinit();
    for (0..200) |i| {
        Desenho.f(quadro, i);
        try std.testing.expect(try f.por(quadro, 40, @intCast(i)));
    }
    f.somar(20);
    try std.testing.expect(!f.cortou);
    try std.testing.expectEqual(@as(usize, 200), f.n());
    try std.testing.expect(f.bytes() < teto);
    try std.testing.expectEqual(@as(u32, 60), f.quadros.items[199].ms);
    // De trás para a frente, depois para a frente de novo: cada quadro igual ao original.
    var i: usize = 200;
    while (i > 0) {
        i -= 1;
        f.ir(i);
        Desenho.f(quadro, i);
        try std.testing.expectEqualSlices(u8, quadro, f.atual);
        try std.testing.expectEqual(@as(u32, @intCast(i)), f.quadros.items[i].idx);
    }
    for ([_]usize{ 7, 150, 3, 199 }) |k| {
        f.ir(k);
        Desenho.f(quadro, k);
        try std.testing.expectEqualSlices(u8, quadro, f.atual);
    }
    // Quadros que mudam inteiros não cabem: os de depois do teto ficam de fora, avisando.
    var g = try Filme.init(gpa, w, h, tam * 3);
    defer g.deinit();
    var guardados: usize = 0;
    for (0..10) |k| {
        for (quadro, 0..) |*b, j| b.* = @truncate(j *% 7 +% k *% 31 +% 1);
        if (try g.por(quadro, 40, @intCast(k))) guardados += 1 else break;
    }
    try std.testing.expect(g.cortou);
    try std.testing.expect(guardados >= 1 and guardados < 10);
    try std.testing.expectEqual(guardados, g.n());
    try std.testing.expect(!try g.por(quadro, 40, 99));
    // O último guardado continua inteiro depois do corte.
    g.ir(guardados - 1);
    for (quadro, 0..) |*b, j| b.* = @truncate(j *% 7 +% (guardados - 1) *% 31 +% 1);
    try std.testing.expectEqualSlices(u8, quadro, g.atual);
}

test "legenda gif: o que não muda o GIF fica escondido e fora do desenho" {
    // Na barra (fora da imagem) a opacidade não tem o que mostrar atrás: sai inteira.
    const meme = efetivo(.meme, .{ .opacidade_fundo = 40 }, false);
    try std.testing.expectEqual(@as(u8, 255), alfaFundo(meme));
    try std.testing.expect(!controles(.meme, false).opacidade);
    // No balão e no recorte ela vale.
    try std.testing.expectEqual(@as(u8, 102), alfaFundo(efetivo(.balao, .{ .opacidade_fundo = 40 }, false)));
    try std.testing.expect(controles(.recorte, false).opacidade);
    // Topo/Base não tem fundo: nem cor nem opacidade.
    const imp = efetivo(.impact, .{ .cor_fundo = 0x123456, .opacidade_fundo = 10 }, false);
    try std.testing.expectEqual(Estilo.padrao(.impact).cor_fundo, imp.cor_fundo);
    try std.testing.expectEqual(@as(u8, 100), imp.opacidade_fundo);
    try std.testing.expect(!controles(.impact, false).fundo and controles(.meme, false).fundo);
    // Negrito numa fonte de um peso só (Impact, Anton): escondido, e vale como ligado.
    try std.testing.expect(!controles(.meme, true).negrito and controles(.meme, false).negrito);
    try std.testing.expect(efetivo(.meme, .{ .negrito = false }, true).negrito);
    try std.testing.expect(!efetivo(.meme, .{ .negrito = false }, false).negrito);
    // O tipo e a sombra do balão só no balão; embaixo só na barra e no recorte.
    try std.testing.expectEqual(TipoBalao.quadrinho, efetivo(.meme, .{ .tipo_balao = .grito }, false).tipo_balao);
    try std.testing.expect(!efetivo(.balao, .{ .barra_embaixo = true }, false).barra_embaixo);
    try std.testing.expect(efetivo(.recorte, .{ .barra_embaixo = true }, false).barra_embaixo);
}

test "legenda gif: entrelinha e respiro mudam o balão e o recorte" {
    const m = Fixa.medidor();
    const t = "oi gente";
    const apertado = balaoEx(480, 360, t, .{ .x = 240, .y = 340 }, null, .{ .entrelinha = 0.9, .respiro = 0.5 }, m);
    const folgado = balaoEx(480, 360, t, .{ .x = 240, .y = 340 }, null, .{ .entrelinha = 1.6, .respiro = 1.8 }, m);
    try std.testing.expect(folgado.linha_h > apertado.linha_h);
    try std.testing.expect(folgado.pad_x > apertado.pad_x);
    try std.testing.expect(folgado.caixa.h > apertado.caixa.h + 10);
    // O texto começa depois do respiro de cima.
    try std.testing.expect(folgado.topo - folgado.caixa.y > apertado.topo - apertado.caixa.y);
    const rc0 = recorteEst(480, 360, t, .{ .x = 200, .y = 300 }, .{ .respiro = 0.5, .entrelinha = 0.9 }, m);
    const rc1 = recorteEst(480, 360, t, .{ .x = 200, .y = 300 }, .{ .respiro = 1.8, .entrelinha = 1.6 }, m);
    try std.testing.expect(rc1.linha_h > rc0.linha_h);
    try std.testing.expect(rc1.topo > rc0.topo);
    try std.testing.expect(rc1.arco_h > rc0.arco_h);
}

test "legenda gif: a ponta sai do lado do balão virado para o alvo" {
    const b: Ret = .{ .x = 100, .y = 80, .w = 160, .h = 60 };
    // À direita: a base na borda da direita, a ponta à direita dela.
    const d = cauda(b, 20, .{ .x = 380, .y = 115 }, 30, 480, 360);
    try std.testing.expectEqual(Lado.direita, ladoDaPonta(b, .{ .x = 380, .y = 115 }));
    try std.testing.expect(d[0].x > b.right() - 15 and d[0].x < b.right());
    try std.testing.expectEqual(d[0].x, d[1].x);
    try std.testing.expectApproxEqAbs(@as(f32, 30), d[1].y - d[0].y, 0.01);
    try std.testing.expectEqual(@as(f32, 380), d[2].x);
    try std.testing.expectEqual(@as(f32, 115), d[2].y);
    // À esquerda.
    const e = cauda(b, 20, .{ .x = 10, .y = 100 }, 30, 480, 360);
    try std.testing.expect(e[0].x > b.x and e[0].x < b.x + 15);
    try std.testing.expect(e[2].x <= b.x - 27);
    // Em cima: a base na borda de cima, a ponta acima do balão.
    const c = cauda(b, 20, .{ .x = 150, .y = 5 }, 30, 480, 360);
    try std.testing.expect(c[0].y > b.y and c[0].y < b.y + 15);
    try std.testing.expectEqual(c[0].y, c[1].y);
    try std.testing.expect(c[2].y <= b.y - 27 + 0.01);
    // Encostado na borda da direita do GIF: sem espaço do lado, sai de baixo.
    const sem: Ret = .{ .x = 300, .y = 80, .w = 175, .h = 60 };
    const s = cauda(sem, 20, .{ .x = 479, .y = 200 }, 30, 480, 360);
    try std.testing.expect(s[0].y > sem.bottom() - 15 and s[2].y > sem.bottom());
    // A curva sai perpendicular à base, para o lado da ponta.
    const cc = caudaCurvaDe(d);
    try std.testing.expect(cc.p1.x > cc.p0.x and cc.p2.x > cc.p1.x);
    try std.testing.expect(distCaudaCurva(.{ .x = (cc.p0.x + cc.p2.x) / 2, .y = (cc.p0.y + cc.p2.y) / 2 + 4 }, cc) < 6);
    // Arrastar: o centro anda o que o mouse andou, sem pular para o cursor.
    const nc = arrastarCentro(.{ 0.5, 0.2 }, .{ 0.6, 0.25 }, .{ 0.7, 0.35 });
    try std.testing.expectApproxEqAbs(@as(f32, 0.6), nc[0], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.3), nc[1], 0.0001);
}

test "legenda gif: a cauda curva amostrada uma vez dá a mesma distância de antes" {
    const cc = caudaCurvaDe(.{ .{ .x = 100, .y = 60 }, .{ .x = 130, .y = 60 }, .{ .x = 60, .y = 170 } });
    // A conta de antes: a curva e o pow para cada pixel.
    const Antes = struct {
        fn dist(p: Ponto, k: CaudaCurva) f32 {
            var best = std.math.inf(f32);
            var ax = k.p0.x;
            var ay = k.p0.y;
            var ar = k.raio_base;
            for (1..8) |i| {
                const t = @as(f32, @floatFromInt(i)) / 7.0;
                const it = 1.0 - t;
                const bx = it * it * k.p0.x + 2.0 * it * t * k.p1.x + t * t * k.p2.x;
                const by = it * it * k.p0.y + 2.0 * it * t * k.p1.y + t * t * k.p2.y;
                const br = k.raio_base * std.math.pow(f32, 1.0 - t, 1.25);
                const ex = bx - ax;
                const ey = by - ay;
                const wx = p.x - ax;
                const wy = p.y - ay;
                const len = ex * ex + ey * ey;
                const kk = if (len > 0.0001) std.math.clamp((wx * ex + wy * ey) / len, 0, 1) else 0;
                const dx = wx - ex * kk;
                const dy = wy - ey * kk;
                const d = @sqrt(dx * dx + dy * dy) - (ar + (br - ar) * kk);
                if (d < best) best = d;
                ax = bx;
                ay = by;
                ar = br;
            }
            return best;
        }
    };
    var y: f32 = 40;
    while (y < 190) : (y += 7) {
        var x: f32 = 40;
        while (x < 160) : (x += 7) {
            const p: Ponto = .{ .x = x, .y = y };
            try std.testing.expectApproxEqAbs(Antes.dist(p, cc), distCaudaCurva(p, cc), 0.001);
        }
    }
}

test "legenda gif: a prévia guarda quadros do GIF inteiro, com o tempo certo" {
    const gpa = std.testing.allocator;
    const Q = struct {
        id: u32,
        ms: u32,
        var soltos: u32 = 0;
        fn soltar(_: @This()) void {
            soltos += 1;
        }
    };
    var a = AmostraPrevia(Q).init(8);
    defer a.deinit(gpa, Q.soltar);
    var guardados: u32 = 0;
    for (0..100) |i| {
        if (a.chega(10, Q.soltar)) {
            try a.por(gpa, .{ .id = @intCast(i), .ms = 10 });
            guardados += 1;
        }
    }
    const l = a.lista.items;
    try std.testing.expect(l.len <= 8 and l.len >= 4);
    try std.testing.expectEqual(@as(u32, 0), l[0].id);
    // O último guardado é do fim do GIF, não do começo.
    try std.testing.expect(l[l.len - 1].id >= 80);
    // Espalhados por igual.
    for (l[1..], l[0 .. l.len - 1]) |b, c| try std.testing.expectEqual(l[1].id - l[0].id, b.id - c.id);
    // Nenhum tempo se perde: 100 × 10 ms.
    var tot: u32 = 0;
    for (l) |q| tot += q.ms;
    try std.testing.expectEqual(@as(u32, 1000), tot);
    // Quem saiu da lista foi solto.
    try std.testing.expectEqual(guardados - @as(u32, @intCast(l.len)), Q.soltos);
}

test "legenda gif: a marca da ponta do recorte fica onde a ponta aparece, em cima e embaixo" {
    const m = Fixa.medidor();
    const w: u32 = 300;
    const h: u32 = 200;
    for ([_]bool{ false, true }) |embaixo| {
        const clique: [2]f32 = if (embaixo) .{ 0.4, 0.3 } else .{ 0.4, 0.7 };
        const rc = recorte(w, h, "", alvoRecorte(clique, w, h, embaixo), 1.0, m);
        const na_tela = pontaRecorteNaTela(&rc, w, h, embaixo);
        try std.testing.expectApproxEqAbs(clique[0], na_tela[0], 0.001);
        try std.testing.expectApproxEqAbs(clique[1], na_tela[1], 0.001);
    }
    // Clique dentro do arco: a ponta fica abaixo dele (acima, embaixo), e a marca vai junto.
    const rc = recorte(w, h, "", alvoRecorte(.{ 0.5, 0.97 }, w, h, true), 1.0, m);
    const t = pontaRecorteNaTela(&rc, w, h, true);
    try std.testing.expect(t[1] < 1.0 - rc.arco_h / @as(f32, @floatFromInt(h)));
}

test "legenda gif: as pontas do grito não saem cortadas" {
    const gpa = std.testing.allocator;
    const w: u32 = 600;
    const h: u32 = 300;
    const px = try gpa.alloc(u8, w * h * 4);
    defer gpa.free(px);
    @memset(px, 0);
    // Uma caixa larga e baixa: as pontas dos lados passam bem da caixa.
    const caixa: Ret = .{ .x = 150, .y = 60, .w = 300, .h = 60 };
    const b: Balao = .{
        .caixa = caixa,
        .raio = 20,
        .cauda = cauda(caixa, 20, .{ .x = 280, .y = 250 }, 30, 600, 300),
        .borda = 3,
        .ajuste = .{ .px = 20, .quebra = .{}, .altura = 0 },
        .topo = 0,
        .linha_h = 0,
        .pad_x = 10,
    };
    var est = Estilo.padrao(.balao);
    est.tipo_balao = .grito;
    pintarBalaoEstilo(px, w, h, &b, est);
    // A ponta da direita (ângulo 0) chega a 1,12 raio: um pouco antes dela está pintado.
    const r = gritoRaios(caixa);
    const xs = [_]f32{ caixa.cx() + r[0] * 1.05, caixa.cx() - r[0] * 1.05 };
    for (xs) |x| {
        const i = (@as(usize, @intFromFloat(caixa.cy())) * w + @as(usize, @intFromFloat(x))) * 4;
        try std.testing.expect(px[i + 3] > 0);
    }
    // E longe de tudo, nada.
    try std.testing.expectEqual(@as(u8, 0), px[(5 * w + 5) * 4 + 3]);
}

test "legenda gif: o transparente aparece branco na prévia, como sai" {
    var q = [_]u8{ 10, 20, 30, 255, 0, 0, 0, 0, 0, 0, 0, 128 };
    achatarSobreBranco(&q);
    try std.testing.expectEqualSlices(u8, &.{ 10, 20, 30, 255, 255, 255, 255, 255, 127, 127, 127, 255 }, &q);
    const src = [_]u8{ 1, 2, 3, 255, 9, 9, 9, 0 };
    var rgb: [6]u8 = undefined;
    rgbSobreBranco(&rgb, &src);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3, 255, 255, 255 }, &rgb);
    // Compor um quadro já em RGB dá o mesmo que o RGBA.
    const quadro = [_]u8{ 10, 20, 30, 255, 0, 0, 0, 0 };
    var o4: [8]u8 = undefined;
    var o3: [8]u8 = undefined;
    var q3: [6]u8 = undefined;
    rgbSobreBranco(&q3, &quadro);
    comporQuadroBpp(&o4, &quadro, 4, 2, 1, &.{}, 0, false, null, .{ .filtro = .inverter }, 0);
    comporQuadroBpp(&o3, &q3, 3, 2, 1, &.{}, 0, false, null, .{ .filtro = .inverter }, 0);
    try std.testing.expectEqualSlices(u8, &o4, &o3);
}

test "legenda gif: o corte ao abrir diz se foi pelo tempo ou pelos quadros" {
    try std.testing.expectEqual(Corte.nenhum, corteEm(10, 1000));
    try std.testing.expectEqual(Corte.quadros, corteEm(quadros_max, 12_000));
    try std.testing.expectEqual(Corte.tempo, corteEm(300, duracao_max_ms));
}

test "legenda gif: sem caber em nenhuma tentativa, é grande demais (não erro)" {
    const mb = 1024 * 1024;
    const Sempre = struct {
        n: u32 = 0,
        fn grande(s: *@This(), _: Plano, t: u32) Passo {
            s.n += 1;
            std.debug.assert(t < max_tentativas);
            return .{ .bytes = 40 * mb };
        }
        fn coube(s: *@This(), p: Plano, _: u32) Passo {
            s.n += 1;
            return if (p.escala < 0.9) .pronto else .{ .bytes = 12 * mb };
        }
        fn erro(_: *@This(), _: Plano, _: u32) Passo {
            return .falhou;
        }
    };
    var s: Sempre = .{};
    // Lado grande: as 8 passadas diminuindo acabam antes de desistir.
    try std.testing.expectEqual(Desfecho.grande, reduzirAteCaber(&s, Sempre.grande, 10 * mb, 4000));
    try std.testing.expectEqual(max_tentativas, s.n);
    s.n = 0;
    try std.testing.expectEqual(Desfecho.grande, reduzirAteCaber(&s, Sempre.grande, 10 * mb, 480));
    s.n = 0;
    try std.testing.expectEqual(Desfecho.pronto, reduzirAteCaber(&s, Sempre.coube, 10 * mb, 480));
    try std.testing.expectEqual(@as(u32, 2), s.n);
    try std.testing.expectEqual(Desfecho.falhou, reduzirAteCaber(&s, Sempre.erro, 10 * mb, 480));
}
