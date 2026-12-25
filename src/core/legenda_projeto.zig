//! O que a janela da legenda guarda enquanto a pessoa mexe (ui/legenda_gif.zig), a parte sem
//! dependências: a legenda principal, os textos soltos, o corte, o giro, o trecho, o tamanho e
//! a qualidade do arquivo. É tudo um valor só (`Projeto`), sem ponteiros: desfazer e refazer
//! são cópias dele (`Historico`), e a thread que faz o arquivo recebe a cópia dela.
//!
//! O corte vive na imagem já girada e espelhada, como a pessoa a vê; `origem` faz a conta de
//! volta até o original, a mesma na prévia (coordenadas da textura) e no arquivo (pixels).
//! Os tempos são do original: mudar a velocidade ou tocar ao contrário não tira o texto do
//! momento em que ele foi posto.
const std = @import("std");
const lc = @import("legenda_gif.zig");

pub const Estilo = lc.Estilo;
pub const max_soltos = 6;
pub const Texto = [lc.max_texto + 1]u8;

pub const Qualidade = enum { alta, media, leve };

/// Um texto solto em cima da imagem.
pub const Solto = struct {
    texto: Texto = @splat(0),
    /// O centro, de 0 a 1 da imagem que sai.
    x: f32 = 0.5,
    y: f32 = 0.86,
    /// O tamanho da letra em fração do lado maior da imagem.
    tam: f32 = 0.085,
    /// Até que largura o texto vai antes de quebrar, em fração da largura da imagem.
    largura: f32 = 0.92,
    /// Uma caixa atrás do texto, na cor e na opacidade do fundo do estilo.
    fundo: bool = false,
    est: Estilo = estilo_solto,
    /// Quando aparece, em ms do original (`fim_ms` 0 = até o fim).
    ini_ms: u32 = 0,
    fim_ms: u32 = 0,
};

pub const estilo_solto: Estilo = .{ .cor_texto = 0xFFFFFF, .cor_fundo = 0x000000, .cor_borda = 0x000000, .fonte = 1, .negrito = true, .contorno = 3, .sombra_texto = false, .opacidade_fundo = 70 };

pub const tam_min: f32 = 0.03;
pub const tam_max: f32 = 0.4;

pub const Projeto = struct {
    modo: lc.Modo = .meme,
    /// O estilo da legenda principal e os efeitos do GIF inteiro (velocidade, reprodução,
    /// espelhar, filtro e tremor).
    estilo: Estilo = Estilo.padrao(.meme),
    texto: Texto = @splat(0),
    texto_baixo: Texto = @splat(0),
    ponta: [2]f32 = ponta_padrao,
    balao_pos: ?[2]f32 = null,
    leg_ini: u32 = 0,
    leg_fim: u32 = 0,
    soltos: [max_soltos]Solto = @splat(.{}),
    n: u8 = 0,
    /// Quartos de volta para a direita.
    giro: u2 = 0,
    /// x, y, largura e altura do que fica, de 0 a 1 da imagem girada e espelhada.
    corte: [4]f32 = corte_inteiro,
    /// O trecho do original que entra (`fim_ms` 0 = até o fim).
    ini_ms: u32 = 0,
    fim_ms: u32 = 0,
    lado_gif: u16 = 480,
    lado_img: u16 = 1080,
    qualidade: Qualidade = .alta,

    pub fn lista(p: *const Projeto) []const Solto {
        return p.soltos[0..@min(p.n, max_soltos)];
    }

    pub fn trecho(p: *const Projeto, total_ms: u32) [2]u32 {
        return janela(p.ini_ms, p.fim_ms, total_ms);
    }

    /// Cortou, girou, mudou o tempo ou pôs um efeito: há o que fazer mesmo sem texto.
    pub fn mudouImagem(p: *const Projeto) bool {
        const e = &p.estilo;
        return p.giro != 0 or !std.meta.eql(p.corte, corte_inteiro) or p.ini_ms != 0 or p.fim_ms != 0 or
            e.espelhar or e.espelhar_v or e.velocidade != 1 or e.reproducao != .normal or e.filtro != .nenhum or e.tremor > 0;
    }
};

pub const ponta_padrao = [2]f32{ 0.35, 0.72 };
pub const corte_inteiro = [4]f32{ 0, 0, 1, 1 };

pub fn sliceDe(t: *const Texto) []const u8 {
    return std.mem.trim(u8, std.mem.sliceTo(t, 0), " \t\r\n");
}

pub fn porTexto(t: *Texto, s: []const u8) void {
    var n = @min(s.len, lc.max_texto);
    // Nunca corta uma letra no meio.
    while (n < s.len and n > 0 and s[n] & 0xC0 == 0x80) n -= 1;
    t.* = @splat(0);
    @memcpy(t[0..n], s[0..n]);
}

/// Zera o que sobra depois do fim do texto (o campo do ImGui deixa restos): dois projetos com
/// o mesmo texto são iguais.
pub fn limparSobra(t: *Texto) void {
    const n = std.mem.indexOfScalar(u8, t, 0) orelse return;
    @memset(t[n..], 0);
}

// --- O tempo ----------------------------------------------------------------------------

/// [ini, fim) dentro de `total`, com ao menos 1 ms (`fim` 0 = até o fim).
pub fn janela(ini: u32, fim: u32, total: u32) [2]u32 {
    const f = if (fim == 0 or fim > total) total else fim;
    const i = @min(ini, f -| 1);
    return .{ i, @max(f, i + 1) };
}

/// Quanto do quadro que começa em `t0` e dura `ms` cai no trecho [ini, fim) (0 = fora).
pub fn dentro(t0: u64, ms: u32, tr: [2]u32) u32 {
    const a = @max(t0, tr[0]);
    const b = @min(t0 + ms, tr[1]);
    return if (b > a) @intCast(b - a) else 0;
}

/// Quais textos aparecem no instante `t` do original: o bit 0 é a legenda principal, o bit
/// i+1 o texto solto i.
pub fn visiveis(p: *const Projeto, t: u64, total: u32) u8 {
    var v: u8 = 0;
    const l = janela(p.leg_ini, p.leg_fim, total);
    if (t >= l[0] and t < l[1]) v |= 1;
    for (p.lista(), 0..) |*s, i| {
        const j = janela(s.ini_ms, s.fim_ms, total);
        if (t >= j[0] and t < j[1]) v |= @as(u8, 2) << @intCast(i);
    }
    return v;
}

/// Move uma das pontas do trecho (0 = começo, 1 = fim) para `t`, deixando ao menos `min` ms.
/// O fim encostado no fim do original volta a ser "até o fim" (0).
pub fn moverPonta(tr: [2]u32, qual: u1, t: u32, total: u32, min: u32) [2]u32 {
    const m = @min(min, total);
    if (qual == 0) return .{ @min(t, tr[1] -| m), if (tr[1] >= total) 0 else tr[1] };
    const f = std.math.clamp(t, @min(tr[0] + m, total), total);
    return .{ tr[0], if (f >= total) 0 else f };
}

// --- A geometria ------------------------------------------------------------------------

/// De onde do original (0 a 1) vem o ponto (u, v) da imagem girada e espelhada.
pub fn origem(giro: u2, eh: bool, ev: bool, p: [2]f32) [2]f32 {
    var u = if (eh) 1 - p[0] else p[0];
    var v = if (ev) 1 - p[1] else p[1];
    for (0..giro) |_| {
        const a = v;
        v = 1 - u;
        u = a;
    }
    return .{ u, v };
}

/// De onde do original vem o ponto (u, v) da imagem que sai (já com o corte).
pub fn origemDaSaida(p: *const Projeto, u: f32, v: f32) [2]f32 {
    const c = p.corte;
    return origem(p.giro, p.estilo.espelhar, p.estilo.espelhar_v, .{ c[0] + u * c[2], c[1] + v * c[3] });
}

/// O tamanho do original girado (os lados trocam nos quartos de volta ímpares).
pub fn orientado(sw: u32, sh: u32, giro: u2) [2]u32 {
    return if (giro & 1 == 1) .{ sh, sw } else .{ sw, sh };
}

/// O tamanho da imagem que sai de um original sw×sh, com o lado maior até `lado` (nunca
/// aumenta).
pub fn dims(p: *const Projeto, sw: u32, sh: u32, lado: u32) [2]u32 {
    const o = orientado(sw, sh, p.giro);
    const w = @max(1, @round(@as(f32, @floatFromInt(o[0])) * p.corte[2]));
    const h = @max(1, @round(@as(f32, @floatFromInt(o[1])) * p.corte[3]));
    const k = @min(1.0, @as(f32, @floatFromInt(lado)) / @max(w, h));
    return .{ @max(1, @as(u32, @intFromFloat(@round(w * k)))), @max(1, @as(u32, @intFromFloat(@round(h * k)))) };
}

/// O retângulo do original (x, y, w, h em pixels, dentro dele) que o corte deixa.
pub fn retOriginal(p: *const Projeto, sw: u32, sh: u32) [4]u32 {
    const a = origemDaSaida(p, 0, 0);
    const b = origemDaSaida(p, 1, 1);
    const W: f32 = @floatFromInt(sw);
    const H: f32 = @floatFromInt(sh);
    const x0: u32 = @intFromFloat(std.math.clamp(@round(@min(a[0], b[0]) * W), 0, W - 1));
    const y0: u32 = @intFromFloat(std.math.clamp(@round(@min(a[1], b[1]) * H), 0, H - 1));
    const x1: u32 = @intFromFloat(std.math.clamp(@round(@max(a[0], b[0]) * W), 0, W));
    const y1: u32 = @intFromFloat(std.math.clamp(@round(@max(a[1], b[1]) * H), 0, H));
    return .{ x0, y0, @max(x1, x0 + 1) - x0, @max(y1, y0 + 1) - y0 };
}

/// Gira e espelha `src` (RGBA; w×h, com os lados trocados se o giro é ímpar) em `dst` (w×h).
pub fn orientar(src: []const u8, dst: []u8, w: u32, h: u32, giro: u2, eh: bool, ev: bool) void {
    const n = @as(usize, w) * h * 4;
    std.debug.assert(src.len >= n and dst.len >= n);
    if (giro == 0 and !eh and !ev) return @memcpy(dst[0..n], src[0..n]);
    for (0..h) |y| for (0..w) |x| {
        var a = if (eh) w - 1 - x else x;
        var b = if (ev) h - 1 - y else y;
        var lw: usize = w;
        var lh: usize = h;
        for (0..giro) |_| {
            const na = b;
            b = lw - 1 - a;
            a = na;
            std.mem.swap(usize, &lw, &lh);
        }
        dst[(y * w + x) * 4 ..][0..4].* = src[(b * lw + a) * 4 ..][0..4].*;
    };
}

/// Um quarto de volta para a direita no que a pessoa está vendo (o espelho e o corte vão
/// junto, o que está na tela não muda de lugar na imagem).
pub fn girarDireita(p: *Projeto) void {
    p.giro +%= 1;
    std.mem.swap(bool, &p.estilo.espelhar, &p.estilo.espelhar_v);
    const c = p.corte;
    p.corte = .{ 1 - c[1] - c[3], c[0], c[3], c[2] };
    arrumarCorte(p);
}

pub fn girarEsquerda(p: *Projeto) void {
    for (0..3) |_| girarDireita(p);
}

pub fn espelharH(p: *Projeto) void {
    p.estilo.espelhar = !p.estilo.espelhar;
    p.corte[0] = 1 - p.corte[0] - p.corte[2];
    arrumarCorte(p);
}

pub fn espelharV(p: *Projeto) void {
    p.estilo.espelhar_v = !p.estilo.espelhar_v;
    p.corte[1] = 1 - p.corte[1] - p.corte[3];
    arrumarCorte(p);
}

/// O erro das contas não deixa o corte passar da imagem, e o quase inteiro é inteiro.
fn arrumarCorte(p: *Projeto) void {
    p.corte = corteValido(p.corte);
}

pub fn corteValido(c: [4]f32) [4]f32 {
    for (c) |v| if (!std.math.isFinite(v)) return corte_inteiro;
    const w = std.math.clamp(c[2], corte_min, 1);
    const h = std.math.clamp(c[3], corte_min, 1);
    const r: [4]f32 = .{ std.math.clamp(c[0], 0, 1 - w), std.math.clamp(c[1], 0, 1 - h), w, h };
    const e = 0.0005;
    if (r[2] > 1 - e and r[3] > 1 - e) return corte_inteiro;
    return r;
}

pub const corte_min: f32 = 0.05;
/// A primeira letra é a coluna (o, m, l), a segunda a linha (n, m, s); `mm` move tudo.
pub const Alca = enum { mm, on, mn, ln, lm, ls, ms, os, om };

/// O corte `c0` com a alça `a` arrastada (dx, dy). `prop` (largura/altura, na escala de 0 a 1
/// do corte) prende a proporção nas alças dos cantos.
pub fn moverCorte(c0: [4]f32, a: Alca, dx: f32, dy: f32, prop: ?f32) [4]f32 {
    var x0 = c0[0];
    var y0 = c0[1];
    var x1 = c0[0] + c0[2];
    var y1 = c0[1] + c0[3];
    if (a == .mm) {
        const nx = std.math.clamp(x0 + dx, 0, @max(0, 1 - c0[2]));
        const ny = std.math.clamp(y0 + dy, 0, @max(0, 1 - c0[3]));
        return .{ nx, ny, c0[2], c0[3] };
    }
    const o = a == .on or a == .om or a == .os;
    const l = a == .ln or a == .lm or a == .ls;
    const n = a == .on or a == .mn or a == .ln;
    const s = a == .os or a == .ms or a == .ls;
    if (o) x0 = std.math.clamp(x0 + dx, 0, x1 - corte_min);
    if (l) x1 = std.math.clamp(x1 + dx, x0 + corte_min, 1);
    if (n) y0 = std.math.clamp(y0 + dy, 0, y1 - corte_min);
    if (s) y1 = std.math.clamp(y1 + dy, y0 + corte_min, 1);
    if (prop) |k| if ((o or l) and (n or s) and k > 0) {
        // O canto oposto fica parado; o tamanho é o maior dos dois que ainda cabe.
        const cab_w = if (o) x1 else 1 - x0;
        const cab_h = if (n) y1 else 1 - y0;
        var w = @max(x1 - x0, (y1 - y0) * k);
        w = @min(w, @min(cab_w, cab_h * k));
        const h = w / k;
        if (o) x0 = x1 - w else x1 = x0 + w;
        if (n) y0 = y1 - h else y1 = y0 + h;
    };
    return .{ x0, y0, x1 - x0, y1 - y0 };
}

/// O maior corte com a proporção `prop` (como em `moverCorte`), no meio do corte de agora.
pub fn corteNaProporcao(c0: [4]f32, prop: f32) [4]f32 {
    const w = @min(1.0, prop);
    const h = w / prop;
    const cx = c0[0] + c0[2] / 2;
    const cy = c0[1] + c0[3] / 2;
    return corteValido(.{ std.math.clamp(cx - w / 2, 0, 1 - w), std.math.clamp(cy - h / 2, 0, 1 - h), w, h });
}

/// Arrastando, o centro perto do meio (até `tol`) gruda nele.
pub fn ima(v: f32, tol: f32) f32 {
    return if (@abs(v - 0.5) <= tol) 0.5 else v;
}

// --- Onde fica cada texto solto -----------------------------------------------------------

pub const Lugar = struct {
    px: f32,
    quebra: lc.Quebra,
    linha_h: f32,
    /// A caixa em volta do texto, em pixels da imagem (pode passar dela).
    caixa: lc.Ret,
    pad: [2]f32,
};

/// O texto solto `s` (já em maiúsculas, se for o caso) numa imagem w×h.
pub fn lugarSolto(s: *const Solto, texto: []const u8, w: u32, h: u32, m: lc.Medidor) Lugar {
    const wf: f32 = @floatFromInt(w);
    const hf: f32 = @floatFromInt(h);
    const px = @max(6, std.math.clamp(s.tam, tam_min, tam_max) * @max(wf, hf));
    const ent = std.math.clamp(s.est.entrelinha, 0.9, 1.6);
    const resp = std.math.clamp(s.est.respiro, 0.5, 1.8);
    const q = lc.quebrar(texto, @max(px, std.math.clamp(s.largura, 0.15, 1) * wf), px, m);
    const a: lc.Ajuste = .{ .px = px, .quebra = q, .altura = @as(f32, @floatFromInt(q.n)) * px * ent };
    const pad: [2]f32 = .{ px * 0.38 * resp, px * 0.2 * resp };
    const cw = lc.maisLarga(texto, &a, m) + 2 * pad[0];
    const ch = a.altura + 2 * pad[1];
    return .{
        .px = px,
        .quebra = q,
        .linha_h = px * ent,
        .caixa = .{ .x = s.x * wf - cw / 2, .y = s.y * hf - ch / 2, .w = cw, .h = ch },
        .pad = pad,
    };
}

/// Junta `cima` (RGBA direto, cw×ch) em (x, y) de `base` (RGBA direto, w×h), cortando o que
/// passa das bordas.
pub fn juntar(base: []u8, w: u32, h: u32, cima: []const u8, cw: u32, ch: u32, x: i32, y: i32) void {
    for (0..ch) |sy| {
        const ty = @as(i64, y) + @as(i64, @intCast(sy));
        if (ty < 0 or ty >= h) continue;
        for (0..cw) |sx| {
            const tx = @as(i64, x) + @as(i64, @intCast(sx));
            if (tx < 0 or tx >= w) continue;
            const s = cima[(sy * cw + sx) * 4 ..][0..4];
            if (s[3] == 0) continue;
            const o = base[(@as(usize, @intCast(ty)) * w + @as(usize, @intCast(tx))) * 4 ..][0..4];
            lc.sobrepor(o, s[0..3].*, s[3]);
        }
    }
}

/// Um retângulo de cantos redondos em `px` (RGBA direto, w×h), com a borda suave.
pub fn pintarCaixa(px: []u8, w: u32, h: u32, r: lc.Ret, raio: f32, cor: [3]u8, alfa: u8) void {
    if (alfa == 0) return;
    const wf: f32 = @floatFromInt(w);
    const hf: f32 = @floatFromInt(h);
    const x0: usize = @intFromFloat(std.math.clamp(@floor(r.x - 1), 0, wf));
    const y0: usize = @intFromFloat(std.math.clamp(@floor(r.y - 1), 0, hf));
    const x1: usize = @intFromFloat(std.math.clamp(@ceil(r.right() + 1), 0, wf));
    const y1: usize = @intFromFloat(std.math.clamp(@ceil(r.bottom() + 1), 0, hf));
    const af: f32 = @floatFromInt(alfa);
    for (y0..y1) |y| for (x0..x1) |x| {
        const d = lc.distRet(.{ .x = @as(f32, @floatFromInt(x)) + 0.5, .y = @as(f32, @floatFromInt(y)) + 0.5 }, r, raio);
        const k = std.math.clamp(0.5 - d, 0, 1);
        if (k <= 0) continue;
        lc.sobrepor(px[(y * w + x) * 4 ..][0..4], cor, @intFromFloat(@round(af * k)));
    };
}

// --- Os estilos prontos -------------------------------------------------------------------

pub const Pronto = struct {
    id: []const u8,
    pt: []const u8,
    en: []const u8,
    modo: lc.Modo,
    /// O estilo da legenda principal (o do texto solto vai em `solto`).
    est: Estilo = .{},
    solto: ?Solto = null,
};

fn principal(m: lc.Modo, est: anytype) Estilo {
    var e = Estilo.padrao(m);
    inline for (@typeInfo(@TypeOf(est)).@"struct".field_names) |n| @field(e, n) = @field(est, n);
    return e;
}

fn umSolto(s: anytype, est: anytype) Solto {
    var r: Solto = .{};
    inline for (@typeInfo(@TypeOf(s)).@"struct".field_names) |n| @field(r, n) = @field(s, n);
    inline for (@typeInfo(@TypeOf(est)).@"struct".field_names) |n| @field(r.est, n) = @field(est, n);
    return r;
}

pub const prontos = [_]Pronto{
    .{ .id = "barra-branca", .pt = "Barra branca", .en = "White bar", .modo = .meme, .est = principal(.meme, .{}) },
    .{ .id = "barra-preta", .pt = "Barra preta", .en = "Black bar", .modo = .meme, .est = principal(.meme, .{ .cor_texto = 0xFFFFFF, .cor_fundo = 0x111116 }) },
    .{ .id = "meme", .pt = "Meme clássico", .en = "Classic meme", .modo = .impact, .est = principal(.impact, .{}) },
    .{ .id = "meme-amarelo", .pt = "Meme amarelo", .en = "Yellow meme", .modo = .impact, .est = principal(.impact, .{ .cor_texto = 0xFFE600 }) },
    .{ .id = "fala", .pt = "Balão de fala", .en = "Speech bubble", .modo = .balao, .est = principal(.balao, .{ .fonte = 4 }) },
    .{ .id = "pensamento", .pt = "Pensamento", .en = "Thought", .modo = .balao, .est = principal(.balao, .{ .fonte = 4, .tipo_balao = .pensamento }) },
    .{ .id = "grito", .pt = "Grito", .en = "Shout", .modo = .balao, .est = principal(.balao, .{ .tipo_balao = .grito, .maiusculas = true, .cor_texto = 0xD0021B }) },
    .{ .id = "conversa", .pt = "Mensagem", .en = "Chat message", .modo = .balao, .est = principal(.balao, .{ .fonte = 1, .negrito = false, .tipo_balao = .moderno, .cor_texto = 0xFFFFFF, .cor_fundo = 0x5865F2, .cor_borda = 0x5865F2 }) },
    .{ .id = "recorte", .pt = "Recorte", .en = "Cutout", .modo = .recorte, .est = principal(.recorte, .{}) },
    .{ .id = "filme", .pt = "Legenda de filme", .en = "Movie subtitle", .modo = .nenhum, .solto = umSolto(.{ .tam = 0.062, .y = 0.89 }, .{ .cor_texto = 0xFFFFFF, .contorno = 2, .sombra_texto = true }) },
    .{ .id = "filme-amarela", .pt = "Filme antigo", .en = "Old movie", .modo = .nenhum, .solto = umSolto(.{ .tam = 0.062, .y = 0.89 }, .{ .cor_texto = 0xFFE14D, .contorno = 2 }) },
    .{ .id = "caixa", .pt = "Texto na caixa", .en = "Boxed text", .modo = .nenhum, .solto = umSolto(.{ .tam = 0.062, .y = 0.87, .fundo = true }, .{ .contorno = 0, .opacidade_fundo = 72, .negrito = false }) },
    .{ .id = "etiqueta", .pt = "Etiqueta", .en = "Label", .modo = .nenhum, .solto = umSolto(.{ .tam = 0.075, .y = 0.16, .fundo = true }, .{ .contorno = 0, .opacidade_fundo = 100, .cor_texto = 0x111116, .cor_fundo = 0xFFE600 }) },
    .{ .id = "neon", .pt = "Néon", .en = "Neon", .modo = .nenhum, .solto = umSolto(.{ .tam = 0.11, .y = 0.5 }, .{ .fonte = 0, .cor_texto = 0x00F5FF, .cor_borda = 0xFF2A85, .contorno = 3, .maiusculas = true }) },
    .{ .id = "terminal", .pt = "Terminal", .en = "Terminal", .modo = .nenhum, .solto = umSolto(.{ .tam = 0.055, .y = 0.87, .fundo = true }, .{ .fonte = 3, .contorno = 0, .cor_texto = 0x39FF14, .cor_fundo = 0x050805, .opacidade_fundo = 90 }) },
};

/// Os efeitos do GIF (o que não é da aparência do texto) de `de` para `para`.
pub fn copiarEfeitos(para: *Estilo, de: *const Estilo) void {
    para.velocidade = de.velocidade;
    para.reproducao = de.reproducao;
    para.espelhar = de.espelhar;
    para.espelhar_v = de.espelhar_v;
    para.filtro = de.filtro;
    para.tremor = de.tremor;
}

/// Quem está sendo editado: a legenda principal ou um texto solto.
pub const Alvo = union(enum) { principal, solto: u8 };

/// Aplica o estilo pronto `k`. Nada do que foi escrito se perde: numa barra ou num balão, o
/// texto é o da legenda (ou o do texto solto em edição, que vira ela, se ela estava vazia); num
/// estilo de texto solto, muda o texto solto em edição, ou a legenda vira um. Volta quem fica
/// em edição.
pub fn aplicarPronto(p: *Projeto, k: *const Pronto, alvo: Alvo) Alvo {
    if (k.solto) |novo| {
        const i: u8 = switch (alvo) {
            .solto => |i| if (i < p.n) i else return alvo,
            .principal => blk: {
                if (p.n >= max_soltos) return alvo;
                const i = p.n;
                p.n += 1;
                p.soltos[i] = .{ .ini_ms = p.leg_ini, .fim_ms = p.leg_fim };
                p.soltos[i].texto = p.texto;
                // No meme eram dois textos: o de baixo continua, como outro solto.
                if (p.modo == .impact and sliceDe(&p.texto_baixo).len > 0) {
                    if (sliceDe(&p.texto).len == 0) {
                        p.soltos[i].texto = p.texto_baixo;
                    } else if (p.n < max_soltos) {
                        p.soltos[p.n] = novo;
                        p.soltos[p.n].texto = p.texto_baixo;
                        p.n += 1;
                    } else break :blk i;
                    p.texto_baixo = @splat(0);
                }
                p.texto = @splat(0);
                p.modo = .nenhum;
                break :blk i;
            },
        };
        const s = &p.soltos[i];
        const guardado = s.*;
        s.* = novo;
        s.texto = guardado.texto;
        s.ini_ms = guardado.ini_ms;
        s.fim_ms = guardado.fim_ms;
        // Dois soltos vindos do meme não ficam um em cima do outro.
        if (alvo == .principal and p.n == i + 2) s.y = 0.12;
        return .{ .solto = i };
    }
    const antes = p.estilo;
    if (sliceDe(&p.texto).len == 0) switch (alvo) {
        .solto => |i| if (i < p.n) {
            p.texto = p.soltos[i].texto;
            p.leg_ini = p.soltos[i].ini_ms;
            p.leg_fim = p.soltos[i].fim_ms;
            tirarSolto(p, i);
        },
        .principal => {},
    };
    if (p.modo != k.modo) p.balao_pos = null;
    p.modo = k.modo;
    p.estilo = k.est;
    copiarEfeitos(&p.estilo, &antes);
    return .principal;
}

/// O pronto que está em uso no alvo (só a aparência, sem os efeitos), se algum está.
pub fn prontoAtual(p: *const Projeto, alvo: Alvo) ?usize {
    for (&prontos, 0..) |*k, i| {
        if (k.solto) |*ks| {
            const j = switch (alvo) {
                .solto => |j| j,
                .principal => continue,
            };
            if (j >= p.n) continue;
            const s = &p.soltos[j];
            if (s.fundo == ks.fundo and std.meta.eql(s.est, ks.est)) return i;
        } else {
            if (alvo != .principal or p.modo != k.modo) continue;
            var e = k.est;
            copiarEfeitos(&e, &p.estilo);
            if (std.meta.eql(e, p.estilo)) return i;
        }
    }
    return null;
}

pub fn tirarSolto(p: *Projeto, i: u8) void {
    if (i >= p.n) return;
    var k: usize = i;
    while (k + 1 < p.n) : (k += 1) p.soltos[k] = p.soltos[k + 1];
    p.n -= 1;
    p.soltos[p.n] = .{};
}

/// Mais um texto solto, com a aparência do último (ou a padrão) e num lugar livre. null = já
/// são `max_soltos`.
pub fn maisSolto(p: *Projeto) ?u8 {
    if (p.n >= max_soltos) return null;
    var s: Solto = if (p.n > 0) p.soltos[p.n - 1] else .{};
    s.texto = @splat(0);
    s.ini_ms = 0;
    s.fim_ms = 0;
    const lugares = [_]f32{ 0.86, 0.5, 0.14, 0.68, 0.32, 0.95 };
    s.x = 0.5;
    s.y = for (lugares) |y| {
        const livre = for (p.lista()) |*o| {
            if (@abs(o.y - y) < 0.1) break false;
        } else true;
        if (livre) break y;
    } else 0.5;
    p.soltos[p.n] = s;
    p.n += 1;
    return p.n - 1;
}

// --- Desfazer e refazer -------------------------------------------------------------------

/// As últimas `max` versões de um valor (cópias). `v` é a versão de agora, guardada.
pub fn Historico(comptime T: type, comptime max: usize) type {
    return struct {
        const Self = @This();
        itens: std.ArrayList(T) = .empty,
        pos: usize = 0,

        pub fn deinit(h: *Self, gpa: std.mem.Allocator) void {
            h.itens.deinit(gpa);
            h.* = .{};
        }

        /// Guarda `v` se ele mudou desde a última versão. Depois de desfazer, uma mudança nova
        /// joga fora o que dava para refazer. true = guardou.
        pub fn guardar(h: *Self, gpa: std.mem.Allocator, v: *const T) !bool {
            if (h.itens.items.len > 0 and std.meta.eql(h.itens.items[h.pos], v.*)) return false;
            if (h.itens.items.len > 0) h.itens.shrinkRetainingCapacity(h.pos + 1);
            if (h.itens.items.len >= max) _ = h.itens.orderedRemove(0);
            try h.itens.append(gpa, v.*);
            h.pos = h.itens.items.len - 1;
            return true;
        }

        pub fn mudou(h: *const Self, v: *const T) bool {
            return h.itens.items.len == 0 or !std.meta.eql(h.itens.items[h.pos], v.*);
        }

        pub fn podeDesfazer(h: *const Self) bool {
            return h.pos > 0;
        }
        pub fn podeRefazer(h: *const Self) bool {
            return h.pos + 1 < h.itens.items.len;
        }

        pub fn desfazer(h: *Self) ?*const T {
            if (!h.podeDesfazer()) return null;
            h.pos -= 1;
            return &h.itens.items[h.pos];
        }
        pub fn refazer(h: *Self) ?*const T {
            if (!h.podeRefazer()) return null;
            h.pos += 1;
            return &h.itens.items[h.pos];
        }
    };
}

// --- Os últimos ajustes, nas Configurações --------------------------------------------------

/// A aparência da legenda e a saída num texto curto (as Configurações guardam até 255 bytes).
/// Os efeitos do GIF, os textos e o corte são daquela vez só e não vão.
pub fn escreverAjustes(buf: []u8, p: *const Projeto) ?[]const u8 {
    const e = &p.estilo;
    return std.fmt.bufPrint(buf, "1 {t} {x} {x} {x} {d} {d} {d} {d} {d} {d} {t} {d} {d} {d} {d} {d} {t} {d} {d} {t} {s}", .{
        p.modo,                          e.cor_texto,                   e.cor_fundo,                 e.cor_borda,
        e.opacidade_fundo,               e.fonte,                       @intFromBool(e.negrito),     @as(u32, @intFromFloat(@round(e.escala_fonte * 100))),
        @as(u32, @intFromFloat(@round(e.entrelinha * 100))), @as(u32, @intFromFloat(@round(e.respiro * 100))), e.alinhamento, @intFromBool(e.maiusculas),
        @intFromBool(e.barra_embaixo),   e.contorno,                    @intFromBool(e.sombra),      @intFromBool(e.sombra_texto),
        e.tipo_balao,                    p.lado_gif,                    p.lado_img,                  p.qualidade,
        e.nomeFamilia(),
    }) catch null;
}

/// O contrário de `escreverAjustes`. Um texto estragado (o arquivo é editável) não muda nada.
pub fn lerAjustes(s: []const u8, p: *Projeto) bool {
    var it = std.mem.splitScalar(u8, s, ' ');
    const L = struct {
        it: *std.mem.SplitIterator(u8, .scalar),
        fn num(l: @This(), base: u8, min: u32, max: u32) !u32 {
            const v = try std.fmt.parseInt(u32, l.it.next() orelse return error.Faltou, base);
            return if (v < min or v > max) error.Fora else v;
        }
        fn bit(l: @This()) !bool {
            return (try l.num(10, 0, 1)) == 1;
        }
        fn cento(l: @This(), min: u32, max: u32) !f32 {
            return @as(f32, @floatFromInt(try l.num(10, min, max))) / 100;
        }
        fn nome(l: @This(), comptime E: type) !E {
            return std.meta.stringToEnum(E, l.it.next() orelse return error.Faltou) orelse error.Fora;
        }
        fn ler(l: @This(), q: *Projeto) !void {
            if (try l.num(10, 0, 99) != 1) return error.Versao;
            q.modo = try l.nome(lc.Modo);
            const e = &q.estilo;
            e.cor_texto = try l.num(16, 0, 0xFFFFFF);
            e.cor_fundo = try l.num(16, 0, 0xFFFFFF);
            e.cor_borda = try l.num(16, 0, 0xFFFFFF);
            e.opacidade_fundo = @intCast(try l.num(10, 0, 100));
            e.fonte = @intCast(try l.num(10, 0, lc.fonte_sistema));
            e.negrito = try l.bit();
            e.escala_fonte = try l.cento(50, 200);
            e.entrelinha = try l.cento(90, 160);
            e.respiro = try l.cento(50, 180);
            e.alinhamento = try l.nome(lc.Alinhamento);
            e.maiusculas = try l.bit();
            e.barra_embaixo = try l.bit();
            e.contorno = @intCast(try l.num(10, 0, 8));
            e.sombra = try l.bit();
            e.sombra_texto = try l.bit();
            e.tipo_balao = try l.nome(lc.TipoBalao);
            q.lado_gif = @intCast(try l.num(10, 120, 640));
            q.lado_img = @intCast(try l.num(10, 120, 2048));
            q.qualidade = try l.nome(Qualidade);
            const fam = l.it.rest();
            if (fam.len > lc.max_familia or !std.unicode.utf8ValidateSlice(fam)) return error.Fora;
            e.familia = @splat(0);
            @memcpy(e.familia[0..fam.len], fam);
            if (e.fonte == lc.fonte_sistema and fam.len == 0) e.fonte = 0;
        }
    };
    var q = p.*;
    (L{ .it = &it }).ler(&q) catch return false;
    // "Só textos" é de um projeto; a janela nova abre com uma legenda para escrever.
    if (q.modo == .nenhum) {
        q.modo = .meme;
        q.estilo = Estilo.padrao(.meme);
    }
    p.* = q;
    return true;
}

// --- Testes -------------------------------------------------------------------------------

const tt = std.testing;

const Fixa = struct {
    fn largura(_: *anyopaque, texto: []const u8, px: f32) f32 {
        return @as(f32, @floatFromInt(std.unicode.utf8CountCodepoints(texto) catch texto.len)) * px * 0.5;
    }
    var nada: u8 = 0;
    const m: lc.Medidor = .{ .ctx = &nada, .largura = largura };
};

test "legenda projeto: girar, espelhar e cortar levam cada pixel para o lugar que a pessoa vê" {
    // 3×2, cada pixel com o número dele.
    var src: [3 * 2 * 4]u8 = undefined;
    for (0..6) |i| src[i * 4 ..][0..4].* = .{ @intCast(i), 0, 0, 255 };
    var p: Projeto = .{};
    girarDireita(&p);
    var dst: [24]u8 = undefined;
    orientar(&src, &dst, 2, 3, p.giro, p.estilo.espelhar, p.estilo.espelhar_v);
    // 0 1 2        3 0
    // 3 4 5   →    4 1
    //              5 2
    for ([_]u8{ 3, 0, 4, 1, 5, 2 }, 0..) |v, i| try tt.expectEqual(v, dst[i * 4]);
    // `origem` (a prévia) e `orientar` (o arquivo) concordam em toda combinação.
    for (0..4) |g| for ([_]bool{ false, true }) |eh| for ([_]bool{ false, true }) |ev| {
        const giro: u2 = @intCast(g);
        const o = orientado(3, 2, giro);
        orientar(&src, &dst, o[0], o[1], giro, eh, ev);
        for (0..o[1]) |y| for (0..o[0]) |x| {
            const u = (@as(f32, @floatFromInt(x)) + 0.5) / @as(f32, @floatFromInt(o[0]));
            const v = (@as(f32, @floatFromInt(y)) + 0.5) / @as(f32, @floatFromInt(o[1]));
            const s = origem(giro, eh, ev, .{ u, v });
            const sx: usize = @intFromFloat(s[0] * 3);
            const sy: usize = @intFromFloat(s[1] * 2);
            try tt.expectEqual(@as(u8, @intCast(sy * 3 + sx)), dst[(y * o[0] + x) * 4]);
        };
    };
}

test "legenda projeto: girar com espelho e corte gira o que está na tela, e quatro voltas voltam" {
    var p: Projeto = .{};
    p.corte = .{ 0.1, 0.2, 0.5, 0.3 };
    espelharH(&p);
    try tt.expectApproxEqAbs(@as(f32, 0.4), p.corte[0], 1e-5);
    const antes = p;
    // O canto de cima à esquerda do que se vê vai para o de cima à direita.
    const a = origemDaSaida(&p, 0, 0);
    girarDireita(&p);
    const b = origemDaSaida(&p, 1, 0);
    try tt.expectApproxEqAbs(a[0], b[0], 1e-5);
    try tt.expectApproxEqAbs(a[1], b[1], 1e-5);
    girarEsquerda(&p);
    for (0..4) |_| girarDireita(&p);
    try tt.expectEqual(antes.giro, p.giro);
    try tt.expectEqual(antes.estilo.espelhar, p.estilo.espelhar);
    for (antes.corte, p.corte) |x, y| try tt.expectApproxEqAbs(x, y, 1e-5);
}

test "legenda projeto: o tamanho que sai segue o corte e o giro, nunca aumenta" {
    var p: Projeto = .{};
    try tt.expectEqual([2]u32{ 480, 270 }, dims(&p, 1920, 1080, 480));
    try tt.expectEqual([2]u32{ 200, 100 }, dims(&p, 200, 100, 480));
    p.giro = 1;
    try tt.expectEqual([2]u32{ 270, 480 }, dims(&p, 1920, 1080, 480));
    p.corte = .{ 0, 0, 1, 0.5 };
    try tt.expectEqual([2]u32{ 480, 427 }, dims(&p, 1920, 1080, 480));
    const r = retOriginal(&p, 1920, 1080);
    try tt.expectEqual([4]u32{ 0, 0, 960, 1080 }, r);
    // Um corte minúsculo numa imagem minúscula ainda tem um pixel.
    p.corte = .{ 0.95, 0.95, 0.05, 0.05 };
    const m = retOriginal(&p, 1, 1);
    try tt.expect(m[2] >= 1 and m[3] >= 1 and m[0] + m[2] <= 1 and m[1] + m[3] <= 1);
}

test "legenda projeto: as alças do corte ficam na imagem e prendem a proporção" {
    const c0: [4]f32 = .{ 0.2, 0.2, 0.4, 0.4 };
    for (std.enums.values(Alca)) |a| for ([_]?f32{ null, 1, 1.7, 0.4 }) |k| for ([_]f32{ -3, -0.1, 0.05, 3 }) |dx| for ([_]f32{ -3, 0.1, 3 }) |dy| {
        const r = moverCorte(c0, a, dx, dy, k);
        try tt.expect(r[0] >= -1e-5 and r[1] >= -1e-5 and r[0] + r[2] <= 1 + 1e-5 and r[1] + r[3] <= 1 + 1e-5);
        try tt.expect(r[2] > 0 and r[3] > 0);
    };
    const q = moverCorte(c0, .ls, 0.2, 0, 1);
    try tt.expectApproxEqAbs(q[2], q[3], 1e-5);
    try tt.expectApproxEqAbs(@as(f32, 0.6), q[2], 1e-5);
    const w = corteNaProporcao(corte_inteiro, 0.5);
    try tt.expectApproxEqAbs(@as(f32, 0.5), w[2], 1e-5);
    try tt.expectApproxEqAbs(@as(f32, 0.25), w[0], 1e-5);
    try tt.expectEqual(corte_inteiro, corteValido(.{ std.math.nan(f32), 0, 1, 1 }));
}

test "legenda projeto: o trecho, as pontas e quem aparece em cada instante" {
    try tt.expectEqual([2]u32{ 0, 1000 }, janela(0, 0, 1000));
    try tt.expectEqual([2]u32{ 999, 1000 }, janela(5000, 0, 1000));
    try tt.expectEqual([2]u32{ 100, 400 }, janela(100, 400, 1000));
    try tt.expectEqual([2]u32{ 399, 400 }, janela(700, 400, 1000));
    try tt.expectEqual(@as(u32, 0), dentro(0, 100, .{ 100, 200 }));
    try tt.expectEqual(@as(u32, 50), dentro(50, 100, .{ 100, 200 }));
    try tt.expectEqual(@as(u32, 100), dentro(100, 100, .{ 0, 1000 }));
    try tt.expectEqual([2]u32{ 900, 0 }, moverPonta(.{ 0, 1000 }, 0, 5000, 1000, 100));
    try tt.expectEqual([2]u32{ 300, 400 }, moverPonta(.{ 300, 1000 }, 1, 0, 1000, 100));
    try tt.expectEqual([2]u32{ 300, 0 }, moverPonta(.{ 300, 600 }, 1, 1000, 1000, 100));
    var p: Projeto = .{ .leg_ini = 500 };
    _ = maisSolto(&p);
    p.soltos[0].fim_ms = 300;
    try tt.expectEqual(@as(u8, 2), visiveis(&p, 0, 1000));
    try tt.expectEqual(@as(u8, 0), visiveis(&p, 300, 1000));
    try tt.expectEqual(@as(u8, 1), visiveis(&p, 500, 1000));
}

test "legenda projeto: trocar de estilo pronto nunca perde texto" {
    for (&prontos) |*a| for (&prontos) |*b| {
        var p: Projeto = .{ .modo = .impact };
        porTexto(&p.texto, "cima");
        porTexto(&p.texto_baixo, "baixo");
        p.estilo.velocidade = 2;
        var alvo = aplicarPronto(&p, a, .principal);
        alvo = aplicarPronto(&p, b, alvo);
        var cima = std.mem.eql(u8, sliceDe(&p.texto), "cima");
        var baixo = std.mem.eql(u8, sliceDe(&p.texto_baixo), "baixo");
        for (p.lista()) |*s| {
            if (std.mem.eql(u8, sliceDe(&s.texto), "cima")) cima = true;
            if (std.mem.eql(u8, sliceDe(&s.texto), "baixo")) baixo = true;
        }
        try tt.expect(cima and baixo);
        try tt.expectEqual(@as(f32, 2), p.estilo.velocidade);
        // A galeria marca o que acabou de ser escolhido.
        try tt.expect(std.meta.eql(b, &prontos[prontoAtual(&p, alvo).?]));
    };
}

test "legenda projeto: desfazer e refazer andam pelas versões, com teto" {
    var h: Historico(Projeto, 4) = .{};
    defer h.deinit(tt.allocator);
    var p: Projeto = .{};
    try tt.expect(try h.guardar(tt.allocator, &p));
    try tt.expect(!try h.guardar(tt.allocator, &p));
    for (1..7) |i| {
        p.giro = 0;
        p.ini_ms = @intCast(i);
        _ = try h.guardar(tt.allocator, &p);
    }
    var n: usize = 0;
    while (h.desfazer()) |v| : (n += 1) p = v.*;
    try tt.expectEqual(@as(usize, 3), n);
    try tt.expectEqual(@as(u32, 3), p.ini_ms);
    p = h.refazer().?.*;
    try tt.expectEqual(@as(u32, 4), p.ini_ms);
    p.ini_ms = 99;
    try tt.expect(h.mudou(&p));
    _ = try h.guardar(tt.allocator, &p);
    try tt.expect(!h.podeRefazer() and h.podeDesfazer());
}

test "legenda projeto: os ajustes vão e voltam, e o texto estragado não muda nada" {
    var p: Projeto = .{ .modo = .balao, .lado_gif = 320, .qualidade = .leve };
    p.estilo = prontos[7].est;
    p.estilo.escala_fonte = 1.25;
    p.estilo.porFamilia("Noto Sans Mono CJK JP");
    p.estilo.velocidade = 3;
    porTexto(&p.texto, "segredo");
    var b: [255]u8 = undefined;
    const s = escreverAjustes(&b, &p).?;
    try tt.expect(std.mem.indexOf(u8, s, "segredo") == null);
    var q: Projeto = .{};
    try tt.expect(lerAjustes(s, &q));
    try tt.expectEqual(@as(f32, 1), q.estilo.velocidade);
    q.estilo.velocidade = 3;
    try tt.expect(std.meta.eql(p.estilo, q.estilo));
    try tt.expectEqual(@as(u16, 320), q.lado_gif);
    try tt.expectEqual(Qualidade.leve, q.qualidade);
    // Cortado em qualquer ponto antes da família, ou com um número fora do limite: nada muda.
    const fam = std.mem.indexOf(u8, s, " Noto").?;
    for (0..fam) |i| {
        var r: Projeto = .{};
        if (lerAjustes(s[0..i], &r)) return error.AceitouCortado;
        try tt.expect(std.meta.eql(r, Projeto{}));
    }
    var r: Projeto = .{};
    try tt.expect(!lerAjustes("1 meme fffffff 0 0 100 0 1 100 112 100 centro 0 0 0 1 0 quadrinho 480 1080 alta ", &r));
    // A família mais comprida ainda cabe nas Configurações.
    p.estilo.familia = @splat('a');
    try tt.expect(escreverAjustes(&b, &p) != null);
}

test "legenda projeto: o texto solto fica centrado no ponto e acompanha o tamanho da imagem" {
    var s: Solto = .{ .x = 0.5, .y = 0.5, .tam = 0.1 };
    s.est.contorno = 0;
    const a = lugarSolto(&s, "oi gente", 480, 270, Fixa.m);
    try tt.expectApproxEqAbs(@as(f32, 240), a.caixa.cx(), 0.01);
    try tt.expectApproxEqAbs(@as(f32, 135), a.caixa.cy(), 0.01);
    const b = lugarSolto(&s, "oi gente", 960, 540, Fixa.m);
    try tt.expectApproxEqAbs(a.caixa.w * 2, b.caixa.w, 0.01);
    try tt.expectEqual(a.quebra.n, b.quebra.n);
}

test "legenda projeto: juntar corta nas bordas e a caixa tem a cor cheia no meio" {
    var base: [4 * 4 * 4]u8 = @splat(0);
    var cima: [2 * 2 * 4]u8 = @splat(255);
    for (0..4) |i| cima[i * 4 + 1] = 0;
    juntar(&base, 4, 4, &cima, 2, 2, -1, -1);
    juntar(&base, 4, 4, &cima, 2, 2, 3, 3);
    juntar(&base, 4, 4, &cima, 2, 2, 50, -90);
    var n: usize = 0;
    for (0..16) |i| n += @intFromBool(base[i * 4 + 3] == 255);
    try tt.expectEqual(@as(usize, 2), n);
    var px: [20 * 10 * 4]u8 = @splat(0);
    pintarCaixa(&px, 20, 10, .{ .x = 2, .y = 1, .w = 16, .h = 8 }, 3, .{ 9, 8, 7 }, 128);
    try tt.expectEqual([4]u8{ 9, 8, 7, 128 }, px[(5 * 20 + 10) * 4 ..][0..4].*);
    try tt.expectEqual(@as(u8, 0), px[3]);
}
