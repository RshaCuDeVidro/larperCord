//! Escrita de GIF animado, para a legenda nos GIFs (ui/legenda_gif.zig). Tudo puro: os testes
//! leem de volta com o decodificador do stb_image (o mesmo do app), que é outro código.
//!
//! Cada quadro leva a paleta dele (até 256 cores): com poucas cores, as cores exatas; com
//! mais, o corte pela mediana (num histograma de 5 bits por canal, com a média de verdade de
//! cada caixa) e, se ligado, o pontilhado ordenado (Bayer 8×8). Os pixels protegidos (a
//! legenda) não levam pontilhado e usam uma escala de 16 cinzas fixa da paleta: as letras
//! saem pretas e limpas, com o meio-tom das bordas. Depois o LZW do GIF (códigos de até 12
//! bits, a tabela recomeça quando enche), o tempo de cada quadro e a repetição sem fim
//! (o bloco NETSCAPE2.0).
//!
//! Para ficar pequeno, do segundo quadro em diante só vai o retângulo que mudou, e dentro
//! dele o pixel que não mudou fica transparente (o de antes continua na tela: descarte 1).
//! A legenda, igual em todos os quadros, vai uma vez só. "Não mudou" compara com o que foi
//! escrito daquele pixel da última vez (o erro não se acumula), com a tolerância das opções.
//! Quadro sem mudança nenhuma não vai: o tempo dele soma no anterior.
const std = @import("std");

pub const Opcoes = struct {
    /// Repete para sempre (NETSCAPE2.0 com 0 voltas).
    repetir: bool = true,
    /// Pontilhado ordenado quando a paleta não tem todas as cores do quadro.
    pontilhar: bool = true,
    /// Diferença por canal que ainda conta como "não mudou": o WebP e o vídeo variam um
    /// pouco de um quadro para o outro mesmo parados. 0 = só o igual.
    tolerancia: u8 = 0,
    /// O máximo de cores de cada quadro (32 a 256): menos cores, arquivo menor.
    cores: u16 = 256,
    /// O alfa dos quadros vale (menos da metade = transparente). Cada quadro vai inteiro e
    /// sai da tela antes do próximo (descarte 2): fica maior, mas o fundo continua vazado.
    transparente: bool = false,
};

/// Os pixels da legenda: sem pontilhado, na escala de cinza fixa.
pub const Protecao = union(enum) {
    nenhuma,
    /// As primeiras `n` linhas (a barra do meme).
    linhas: u32,
    /// Um byte por pixel, diferente de 0 = protegido (o balão).
    mascara: []const u8,
};

/// Cinzas fixos na paleta de um quadro com pixels protegidos.
pub const cinzas = 16;
/// Lado do histograma: 5 bits por canal.
const hist_n = 1 << 15;
/// O mapa cor → índice da paleta, em 6 bits por canal (preenchido sob demanda).
const mapa_n = 1 << 18;
const sem_indice: u16 = 0xFFFF;

/// O tempo de `ms` em centésimos, como o GIF guarda. Menos de 2 os navegadores trocam por
/// 10 (100 ms): fica 2.
pub fn centesimos(ms: u32) u16 {
    const cs = (ms + 5) / 10;
    return @intCast(std.math.clamp(cs, 2, 65535));
}

pub const Escritor = struct {
    gpa: std.mem.Allocator,
    out: std.ArrayList(u8) = .empty,
    w: u16,
    h: u16,
    opts: Opcoes,
    /// O RGB de cada pixel da última vez que ele foi escrito.
    antes: []u8,
    /// Mudou neste quadro (1 byte por pixel).
    mudou: []u8,
    indices: []u8,
    contagem: []u32,
    somas: []u32,
    /// As caixas do histograma usadas neste quadro (para zerar só elas).
    usadas: std.ArrayList(u16) = .empty,
    mapa: []u16,
    lzw: ?Lzw = null,
    quadros: u32 = 0,
    /// Onde está o tempo do último quadro escrito (um quadro igual soma nele).
    ultimo_tempo: usize = 0,

    pub fn init(gpa: std.mem.Allocator, w: u16, h: u16, opts: Opcoes) !Escritor {
        if (w == 0 or h == 0) return error.TamanhoInvalido;
        const n = @as(usize, w) * h;
        var e: Escritor = .{
            .gpa = gpa,
            .w = w,
            .h = h,
            .opts = opts,
            .antes = &.{},
            .mudou = &.{},
            .indices = &.{},
            .contagem = &.{},
            .somas = &.{},
            .mapa = &.{},
        };
        errdefer e.deinit();
        e.antes = try gpa.alloc(u8, n * 3);
        e.mudou = try gpa.alloc(u8, n);
        e.indices = try gpa.alloc(u8, n);
        e.contagem = try gpa.alloc(u32, hist_n);
        @memset(e.contagem, 0);
        e.somas = try gpa.alloc(u32, hist_n * 3);
        @memset(e.somas, 0);
        e.mapa = try gpa.alloc(u16, mapa_n);
        e.lzw = try Lzw.init(gpa);
        const o = &e.out;
        try o.appendSlice(gpa, "GIF89a");
        try le16(gpa, o, w);
        try le16(gpa, o, h);
        // Sem paleta global (cada quadro tem a sua), resolução de cor 8 bits, fundo 0.
        try o.appendSlice(gpa, &.{ 0x70, 0, 0 });
        if (opts.repetir) try o.appendSlice(gpa, "\x21\xFF\x0BNETSCAPE2.0\x03\x01\x00\x00\x00");
        return e;
    }

    pub fn deinit(e: *Escritor) void {
        e.out.deinit(e.gpa);
        e.usadas.deinit(e.gpa);
        e.gpa.free(e.antes);
        e.gpa.free(e.mudou);
        e.gpa.free(e.indices);
        e.gpa.free(e.contagem);
        e.gpa.free(e.somas);
        e.gpa.free(e.mapa);
        if (e.lzw) |*l| l.deinit(e.gpa);
        e.lzw = null;
        e.antes = &.{};
        e.mudou = &.{};
        e.indices = &.{};
        e.contagem = &.{};
        e.somas = &.{};
        e.mapa = &.{};
    }

    /// Bytes escritos até agora (sem o fim).
    pub fn tamanho(e: *const Escritor) usize {
        return e.out.items.len;
    }

    /// Mais um quadro: `px` RGBA w×h (o alfa é ignorado, menos com `transparente`: quem chama
    /// já juntou com o fundo), durando `ms`.
    pub fn quadro(e: *Escritor, px: []const u8, ms: u32, prot: Protecao) !void {
        const w: usize = e.w;
        const h: usize = e.h;
        std.debug.assert(px.len >= w * h * 4);
        const cs = centesimos(ms);
        // O que mudou e o retângulo em volta.
        var x0: usize = w;
        var y0: usize = h;
        var x1: usize = 0;
        var y1: usize = 0;
        const tol = e.opts.tolerancia;
        for (0..h) |y| for (0..w) |x| {
            const p = y * w + x;
            const s = px[p * 4 ..][0..3];
            const a = e.antes[p * 3 ..][0..3];
            const m = if (e.opts.transparente) px[p * 4 + 3] >= 128 else e.quadros == 0 or difere(s, a, tol);
            e.mudou[p] = @intFromBool(m);
            if (m) {
                x0 = @min(x0, x);
                y0 = @min(y0, y);
                x1 = @max(x1, x + 1);
                y1 = @max(y1, y + 1);
            }
        };
        if (x1 == 0 and e.opts.transparente) {
            // Um quadro todo vazado: um pixel transparente segura o tempo dele.
            x0 = 0;
            y0 = 0;
            x1 = 1;
            y1 = 1;
        } else if (x1 == 0) {
            // Nada mudou: o quadro de antes fica mais tempo na tela.
            const at = e.out.items[e.ultimo_tempo..][0..2];
            const soma = @as(u32, std.mem.readInt(u16, at, .little)) + cs;
            std.mem.writeInt(u16, at, @intCast(@min(soma, 65535)), .little);
            return;
        }
        const rw = x1 - x0;
        const rh = y1 - y0;
        // Transparência só quando algum pixel do retângulo não mudou.
        var transp = false;
        var tem_prot = false;
        var prot_cinza = true;
        for (y0..y1) |y| for (x0..x1) |x| {
            const p = y * w + x;
            if (e.mudou[p] == 0) {
                transp = true;
            } else if (protegido(prot, x, y, w)) {
                tem_prot = true;
                const s = px[p * 4 ..][0..3];
                if (s[0] != s[1] or s[1] != s[2]) prot_cinza = false;
            }
        };
        const cap: usize = std.math.clamp(@as(usize, e.opts.cores), 32, 256) - @as(usize, @intFromBool(transp));
        var paleta: [256][3]u8 = undefined;
        var n_cores: usize = 0;
        var exato = false;
        var base_cinza: usize = 0;
        var cores_exatas: CoresExatas = .{};
        // Poucas cores: todas, exatas, sem pontilhado.
        exato = blk: {
            for (y0..y1) |y| for (x0..x1) |x| {
                const p = y * w + x;
                if (e.mudou[p] == 0) continue;
                const s = px[p * 4 ..][0..3];
                if (cores_exatas.indice(s.*) == null) {
                    if (cores_exatas.n >= cap) break :blk false;
                    cores_exatas.por(s.*);
                }
            };
            break :blk true;
        };
        if (exato) {
            n_cores = cores_exatas.n;
            @memcpy(paleta[0..n_cores], cores_exatas.lista[0..n_cores]);
        } else {
            if (tem_prot) {
                if (prot_cinza) {
                    for (0..cinzas) |k| {
                        const v: u8 = @intCast(k * 255 / (cinzas - 1));
                        paleta[k] = .{ v, v, v };
                    }
                    n_cores = cinzas;
                } else {
                    // Legenda colorida: reserva até 48 cores reais dela antes do restante do quadro.
                    const prot_cap = @min(@as(usize, 48), cap / 2);
                    var prot_ex: CoresExatas = .{};
                    const coube = blk: {
                        for (y0..y1) |y| for (x0..x1) |x| {
                            const p = y * w + x;
                            if (e.mudou[p] == 0 or !protegido(prot, x, y, w)) continue;
                            const s = px[p * 4 ..][0..3];
                            if (prot_ex.indice(s.*) == null) {
                                if (prot_ex.n >= prot_cap) break :blk false;
                                prot_ex.por(s.*);
                            }
                        };
                        break :blk true;
                    };
                    if (coube and prot_ex.n > 0) {
                        n_cores = prot_ex.n;
                        @memcpy(paleta[0..n_cores], prot_ex.lista[0..n_cores]);
                    } else {
                        n_cores = e.medianaFiltro(px, prot, x0, y0, x1, y1, true, paleta[0..prot_cap]);
                    }
                }
            }
            base_cinza = 0;
            n_cores += e.medianaFiltro(px, prot, x0, y0, x1, y1, false, paleta[n_cores..cap]);
            if (n_cores == 0) {
                paleta[0] = .{ 0, 0, 0 };
                n_cores = 1;
            }
            @memset(e.mapa, sem_indice);
        }
        const t_idx: u8 = if (transp) @intCast(n_cores) else 0;
        // Os índices do retângulo.
        const idx = e.indices[0 .. rw * rh];
        for (y0..y1, 0..) |y, ry| for (x0..x1, 0..) |x, rx| {
            const p = y * w + x;
            const o = &idx[ry * rw + rx];
            if (e.mudou[p] == 0) {
                o.* = t_idx;
                continue;
            }
            const s = px[p * 4 ..][0..3];
            if (exato) {
                o.* = @intCast(cores_exatas.indice(s.*).?);
            } else if (tem_prot and protegido(prot, x, y, w)) {
                if (prot_cinza) {
                    // Luminância na escala de cinza.
                    const lum = (@as(u32, s[0]) * 77 + @as(u32, s[1]) * 150 + @as(u32, s[2]) * 29) >> 8;
                    o.* = @intCast(base_cinza + (lum * (cinzas - 1) + 127) / 255);
                } else {
                    // Cor exata/mais próxima sem pontilhado para manter texto e bordas nítidos.
                    o.* = e.maisPerto(s.*, paleta[0..n_cores]);
                }
            } else {
                // Com uma cor da paleta quase igual não há o que pontilhar (o chapado fica liso).
                o.* = e.maisPerto(s.*, paleta[0..n_cores]);
                if (e.opts.pontilhar and difere(s, &paleta[o.*], 3)) o.* = e.maisPerto(pontilhado(s.*, x, y), paleta[0..n_cores]);
            }
            @memcpy(e.antes[p * 3 ..][0..3], s);
        };
        // Tamanho da tabela: potência de 2, ao menos 2 entradas.
        const usados = n_cores + @intFromBool(transp);
        var bits: u4 = 1;
        while ((@as(usize, 1) << bits) < usados) bits += 1;
        const tabela = @as(usize, 1) << bits;
        const gpa = e.gpa;
        const o = &e.out;
        // Controle: descarte 1 (o quadro fica), o tempo, a transparência.
        try o.appendSlice(gpa, &.{ 0x21, 0xF9, 0x04, @as(u8, if (e.opts.transparente) 2 << 2 else 1 << 2) | @intFromBool(transp) });
        e.ultimo_tempo = o.items.len;
        try le16(gpa, o, cs);
        try o.appendSlice(gpa, &.{ if (transp) t_idx else 0, 0 });
        // O retângulo, com a paleta dele.
        try o.append(gpa, 0x2C);
        try le16(gpa, o, @intCast(x0));
        try le16(gpa, o, @intCast(y0));
        try le16(gpa, o, @intCast(rw));
        try le16(gpa, o, @intCast(rh));
        try o.append(gpa, 0x80 | @as(u8, bits - 1));
        for (0..tabela) |k| {
            const cor: [3]u8 = if (k < n_cores) paleta[k] else .{ 0, 0, 0 };
            try o.appendSlice(gpa, &cor);
        }
        const lzw = if (e.lzw) |*l| l else unreachable;
        try lzw.comprimir(gpa, o, idx, @max(2, bits));
        e.quadros += 1;
    }

    /// O GIF inteiro (o escritor fica vazio; ainda precisa do `deinit`).
    pub fn fim(e: *Escritor) ![]u8 {
        try e.out.append(e.gpa, 0x3B);
        return e.out.toOwnedSlice(e.gpa);
    }

    /// O corte pela mediana dos pixels que mudaram (protegidos se `somente_prot`, ou os demais): até `out.len` cores.
    fn medianaFiltro(e: *Escritor, px: []const u8, prot: Protecao, x0: usize, y0: usize, x1: usize, y1: usize, somente_prot: bool, out: [][3]u8) usize {
        if (out.len == 0) return 0;
        const w: usize = e.w;
        for (e.usadas.items) |b| {
            e.contagem[b] = 0;
            e.somas[@as(usize, b) * 3 ..][0..3].* = .{ 0, 0, 0 };
        }
        e.usadas.clearRetainingCapacity();
        for (y0..y1) |y| for (x0..x1) |x| {
            const p = y * w + x;
            if (e.mudou[p] == 0) continue;
            if (protegido(prot, x, y, w) != somente_prot) continue;
            const s = px[p * 4 ..][0..3];
            const b = caixa5(s.*);
            if (e.contagem[b] == 0) e.usadas.append(e.gpa, b) catch continue;
            e.contagem[b] += 1;
            const so = e.somas[@as(usize, b) * 3 ..][0..3];
            so[0] += s[0];
            so[1] += s[1];
            so[2] += s[2];
        };
        // Uma cor chapada (um pedaço grande do quadro) tem a entrada dela: dividindo a caixa
        // com as vizinhas ela saía deslocada e pontilhada.
        var total: usize = 0;
        for (e.usadas.items) |b| total += e.contagem[b];
        const minimo = @max(total / 64, 1);
        var n: usize = 0;
        var i: usize = 0;
        while (i < e.usadas.items.len and n < out.len / 4) {
            const b = e.usadas.items[i];
            const q = e.contagem[b];
            if (q < minimo) {
                i += 1;
                continue;
            }
            for (0..3) |k| out[n][k] = @intCast((e.somas[@as(usize, b) * 3 + k] + q / 2) / q);
            n += 1;
            // Fora da lista, a limpeza do próximo quadro não passa por ela: zera aqui.
            e.contagem[b] = 0;
            e.somas[@as(usize, b) * 3 ..][0..3].* = .{ 0, 0, 0 };
            _ = e.usadas.swapRemove(i);
        }
        if (e.usadas.items.len == 0) return n;
        return n + mediana(e.usadas.items, e.contagem, e.somas, out[n..]);
    }

    fn maisPerto(e: *Escritor, cor: [3]u8, paleta: []const [3]u8) u8 {
        const k = (@as(usize, cor[0] >> 2) << 12) | (@as(usize, cor[1] >> 2) << 6) | (cor[2] >> 2);
        if (e.mapa[k] != sem_indice) return @intCast(e.mapa[k]);
        // O centro da caixa de 6 bits.
        const c = [3]i32{ @as(i32, cor[0] & 0xFC) + 2, @as(i32, cor[1] & 0xFC) + 2, @as(i32, cor[2] & 0xFC) + 2 };
        var best: usize = 0;
        var best_d: i32 = std.math.maxInt(i32);
        for (paleta, 0..) |p, i| {
            const dr = c[0] - p[0];
            const dg = c[1] - p[1];
            const db = c[2] - p[2];
            // Peso perceptivo simples (o verde pesa mais).
            const dist = 2 * dr * dr + 4 * dg * dg + 3 * db * db;
            if (dist < best_d) {
                best_d = dist;
                best = i;
            }
        }
        e.mapa[k] = @intCast(best);
        return @intCast(best);
    }
};

fn le16(gpa: std.mem.Allocator, o: *std.ArrayList(u8), v: u16) !void {
    try o.appendSlice(gpa, &std.mem.toBytes(std.mem.nativeToLittle(u16, v)));
}

fn difere(a: *const [3]u8, b: *const [3]u8, tol: u8) bool {
    for (0..3) |i| {
        const d = @as(i16, a[i]) - b[i];
        if (@abs(d) > tol) return true;
    }
    return false;
}

fn protegido(prot: Protecao, x: usize, y: usize, w: usize) bool {
    return switch (prot) {
        .nenhuma => false,
        .linhas => |n| y < n,
        .mascara => |m| m[y * w + x] != 0,
    };
}

fn caixa5(c: [3]u8) u16 {
    return (@as(u16, c[0] >> 3) << 10) | (@as(u16, c[1] >> 3) << 5) | (c[2] >> 3);
}

/// Bayer 8×8, de 0 a 63.
const bayer = [8][8]u8{
    .{ 0, 32, 8, 40, 2, 34, 10, 42 },
    .{ 48, 16, 56, 24, 50, 18, 58, 26 },
    .{ 12, 44, 4, 36, 14, 46, 6, 38 },
    .{ 60, 28, 52, 20, 62, 30, 54, 22 },
    .{ 3, 35, 11, 43, 1, 33, 9, 41 },
    .{ 51, 19, 59, 27, 49, 17, 57, 25 },
    .{ 15, 47, 7, 39, 13, 45, 5, 37 },
    .{ 63, 31, 55, 23, 61, 29, 53, 21 },
};
/// Quanto o pontilhado empurra cada canal (de -espalhar/2 a +espalhar/2).
const espalhar: i32 = 24;

pub fn pontilhado(c: [3]u8, x: usize, y: usize) [3]u8 {
    const o = @divTrunc((@as(i32, bayer[y & 7][x & 7]) * 2 + 1 - 64) * espalhar, 128);
    var r: [3]u8 = undefined;
    for (0..3) |i| r[i] = @intCast(std.math.clamp(@as(i32, c[i]) + o, 0, 255));
    return r;
}

/// As cores exatas de um quadro com poucas (até 256): a lista e um índice por hash.
const CoresExatas = struct {
    lista: [256][3]u8 = undefined,
    n: usize = 0,
    /// Índice + 1 (0 = vazio), endereçado pela cor.
    tabela: [1024]u16 = @splat(0),

    fn chave(c: [3]u8) u32 {
        return (@as(u32, c[0]) << 16) | (@as(u32, c[1]) << 8) | c[2];
    }

    fn lugar(c: [3]u8) usize {
        return @intCast((chave(c) *% 2654435761) >> 22);
    }

    fn indice(t: *const CoresExatas, c: [3]u8) ?usize {
        var i = lugar(c);
        while (t.tabela[i] != 0) : (i = (i + 1) & 1023) {
            const k = t.tabela[i] - 1;
            if (std.mem.eql(u8, &t.lista[k], &c)) return k;
        }
        return null;
    }

    fn por(t: *CoresExatas, c: [3]u8) void {
        var i = lugar(c);
        while (t.tabela[i] != 0) i = (i + 1) & 1023;
        t.lista[t.n] = c;
        t.n += 1;
        t.tabela[i] = @intCast(t.n);
    }
};

/// Uma caixa do corte pela mediana: um pedaço da lista de caixas do histograma.
const Caixa = struct {
    ini: usize,
    fim: usize,
    lo: [3]u8,
    hi: [3]u8,
    n: u64,

    fn eixo(c: Caixa) usize {
        var best: usize = 0;
        for (1..3) |i| if (c.hi[i] - c.lo[i] > c.hi[best] - c.lo[best]) {
            best = i;
        };
        return best;
    }

    fn extensao(c: Caixa) u32 {
        const a = c.eixo();
        return c.hi[a] - c.lo[a];
    }
};

fn comp5(b: u16, eixo: usize) u8 {
    return @intCast((b >> @intCast(10 - eixo * 5)) & 31);
}

fn medir(bins: []const u16, contagem: []const u32, ini: usize, fim: usize) Caixa {
    var c: Caixa = .{ .ini = ini, .fim = fim, .lo = .{ 31, 31, 31 }, .hi = .{ 0, 0, 0 }, .n = 0 };
    for (bins[ini..fim]) |b| {
        for (0..3) |i| {
            const v = comp5(b, i);
            c.lo[i] = @min(c.lo[i], v);
            c.hi[i] = @max(c.hi[i], v);
        }
        c.n += contagem[b];
    }
    return c;
}

/// Corte pela mediana das caixas `bins` (que têm contagem > 0): até `out.len` cores, cada
/// uma a média de verdade dos pixels da caixa. Reordena `bins`.
pub fn mediana(bins: []u16, contagem: []const u32, somas: []const u32, out: [][3]u8) usize {
    if (bins.len == 0 or out.len == 0) return 0;
    var caixas: [256]Caixa = undefined;
    caixas[0] = medir(bins, contagem, 0, bins.len);
    var n: usize = 1;
    const limite = @min(out.len, caixas.len);
    while (n < limite) {
        // A caixa com mais pixels vezes a maior extensão, que ainda dá para cortar.
        var pick: ?usize = null;
        var best: u64 = 0;
        for (caixas[0..n], 0..) |cx, i| {
            if (cx.fim - cx.ini < 2) continue;
            const s = cx.n * (@as(u64, cx.extensao()) + 1);
            if (pick == null or s > best) {
                best = s;
                pick = i;
            }
        }
        const i = pick orelse break;
        const cx = caixas[i];
        const eixo = cx.eixo();
        const Ord = struct {
            e: usize,
            fn menor(o: @This(), a: u16, b: u16) bool {
                const va = comp5(a, o.e);
                const vb = comp5(b, o.e);
                return if (va != vb) va < vb else a < b;
            }
        };
        std.mem.sort(u16, bins[cx.ini..cx.fim], Ord{ .e = eixo }, Ord.menor);
        // A mediana pela contagem de pixels; os dois lados com ao menos uma caixa.
        var acc: u64 = 0;
        var corte = cx.ini + 1;
        for (bins[cx.ini..cx.fim], cx.ini..) |b, k| {
            acc += contagem[b];
            if (acc * 2 >= cx.n) {
                corte = k + 1;
                break;
            }
        }
        corte = std.math.clamp(corte, cx.ini + 1, cx.fim - 1);
        caixas[i] = medir(bins, contagem, cx.ini, corte);
        caixas[n] = medir(bins, contagem, corte, cx.fim);
        n += 1;
    }
    for (caixas[0..n], 0..) |cx, k| {
        var s: [3]u64 = .{ 0, 0, 0 };
        var t: u64 = 0;
        for (bins[cx.ini..cx.fim]) |b| {
            t += contagem[b];
            for (0..3) |i| s[i] += somas[@as(usize, b) * 3 + i];
        }
        for (0..3) |i| out[k][i] = @intCast(if (t == 0) 0 else (s[i] + t / 2) / t);
    }
    return n;
}

/// O LZW do GIF. O dicionário é um hash (prefixo, índice) → código, limpo de uma vez pela
/// geração (sem apagar a tabela a cada 4096 códigos).
const Lzw = struct {
    chaves: []u32,
    codigos: []u16,
    geracoes: []u32,
    geracao: u32 = 1,

    const tam = 1 << 14;

    fn init(gpa: std.mem.Allocator) !Lzw {
        const chaves = try gpa.alloc(u32, tam);
        errdefer gpa.free(chaves);
        const codigos = try gpa.alloc(u16, tam);
        errdefer gpa.free(codigos);
        const geracoes = try gpa.alloc(u32, tam);
        @memset(geracoes, 0);
        return .{ .chaves = chaves, .codigos = codigos, .geracoes = geracoes };
    }

    fn deinit(l: *Lzw, gpa: std.mem.Allocator) void {
        gpa.free(l.chaves);
        gpa.free(l.codigos);
        gpa.free(l.geracoes);
    }

    fn limpar(l: *Lzw) void {
        l.geracao +%= 1;
        if (l.geracao == 0) {
            @memset(l.geracoes, 0);
            l.geracao = 1;
        }
    }

    fn lugar(k: u32) usize {
        return @intCast((k *% 2654435761) >> 18);
    }

    fn achar(l: *const Lzw, k: u32) ?u16 {
        var i = lugar(k);
        while (l.geracoes[i] == l.geracao) : (i = (i + 1) & (tam - 1)) {
            if (l.chaves[i] == k) return l.codigos[i];
        }
        return null;
    }

    fn por(l: *Lzw, k: u32, code: u16) void {
        var i = lugar(k);
        while (l.geracoes[i] == l.geracao) i = (i + 1) & (tam - 1);
        l.geracoes[i] = l.geracao;
        l.chaves[i] = k;
        l.codigos[i] = code;
    }

    /// Os índices de um quadro, em sub-blocos de até 255 bytes e o 0 do fim.
    fn comprimir(l: *Lzw, gpa: std.mem.Allocator, o: *std.ArrayList(u8), idx: []const u8, min_bits: u4) !void {
        try o.append(gpa, @as(u8, min_bits));
        var b: Bits = .{ .gpa = gpa, .o = o };
        const limpa: u16 = @as(u16, 1) << min_bits;
        const fim_cod = limpa + 1;
        var bits: u4 = min_bits + 1;
        var maior: u16 = fim_cod;
        l.limpar();
        try b.escreve(limpa, bits);
        var atual: ?u16 = null;
        for (idx) |v| {
            const cur = atual orelse {
                atual = v;
                continue;
            };
            const k = (@as(u32, cur) << 8) | v;
            if (l.achar(k)) |code| {
                atual = code;
                continue;
            }
            try b.escreve(cur, bits);
            maior += 1;
            l.por(k, maior);
            if (maior >= (@as(u16, 1) << bits) and bits < 12) bits += 1;
            if (maior == 4095) {
                try b.escreve(limpa, bits);
                l.limpar();
                bits = min_bits + 1;
                maior = fim_cod;
            }
            atual = v;
        }
        if (atual) |cur| {
            try b.escreve(cur, bits);
            // Quem lê cria uma entrada depois deste último código, e cresce o tamanho se
            // ela chegar à próxima potência de 2: o fim vai no tamanho que ele espera.
            maior += 1;
            if (maior >= (@as(u16, 1) << bits) and bits < 12) bits += 1;
        }
        try b.escreve(fim_cod, bits);
        try b.fecha();
    }
};

/// Junta os códigos em bytes e os bytes em sub-blocos.
const Bits = struct {
    gpa: std.mem.Allocator,
    o: *std.ArrayList(u8),
    acc: u32 = 0,
    n: u5 = 0,
    bloco: [255]u8 = undefined,
    len: u8 = 0,

    fn byte(b: *Bits, v: u8) !void {
        b.bloco[b.len] = v;
        b.len += 1;
        if (b.len == 255) try b.despeja();
    }

    fn despeja(b: *Bits) !void {
        if (b.len == 0) return;
        try b.o.append(b.gpa, b.len);
        try b.o.appendSlice(b.gpa, b.bloco[0..b.len]);
        b.len = 0;
    }

    fn escreve(b: *Bits, code: u16, bits: u4) !void {
        b.acc |= @as(u32, code) << b.n;
        b.n += bits;
        while (b.n >= 8) {
            try b.byte(@truncate(b.acc));
            b.acc >>= 8;
            b.n -= 8;
        }
    }

    fn fecha(b: *Bits) !void {
        if (b.n > 0) try b.byte(@truncate(b.acc));
        b.acc = 0;
        b.n = 0;
        try b.despeja();
        try b.o.append(b.gpa, 0);
    }
};

// --- Testes ---------------------------------------------------------------------------

/// O decodificador de GIF do app (third_party/stb/stb_image.c, que build.zig compila junto
/// nos testes): lê de volta o que sai daqui.
const stb = struct {
    const Gif = opaque {};
    extern fn larper_gif_open(data: [*]const u8, len: c_int) ?*Gif;
    extern fn larper_gif_next(it: *Gif, w: *c_int, h: *c_int, delay_ms: *c_int) ?[*]const u8;
    extern fn larper_gif_close(it: *Gif) void;

    const Lido = struct {
        quadros: std.ArrayList([]u8) = .empty,
        tempos: std.ArrayList(u32) = .empty,
        w: usize = 0,
        h: usize = 0,

        fn deinit(l: *Lido, gpa: std.mem.Allocator) void {
            for (l.quadros.items) |q| gpa.free(q);
            l.quadros.deinit(gpa);
            l.tempos.deinit(gpa);
        }
    };

    fn ler(gpa: std.mem.Allocator, dados: []const u8) !Lido {
        const it = larper_gif_open(dados.ptr, @intCast(dados.len)) orelse return error.NaoAbriu;
        defer larper_gif_close(it);
        var l: Lido = .{};
        errdefer l.deinit(gpa);
        var w: c_int = 0;
        var h: c_int = 0;
        var ms: c_int = 0;
        while (larper_gif_next(it, &w, &h, &ms)) |p| {
            l.w = @intCast(w);
            l.h = @intCast(h);
            const n = l.w * l.h * 4;
            try l.quadros.append(gpa, try gpa.dupe(u8, p[0..n]));
            try l.tempos.append(gpa, @intCast(ms));
        }
        return l;
    }
};

const T = struct {
    fn quadroCor(gpa: std.mem.Allocator, w: usize, h: usize, f: *const fn (x: usize, y: usize) [3]u8) ![]u8 {
        const px = try gpa.alloc(u8, w * h * 4);
        for (0..h) |y| for (0..w) |x| {
            const c = f(x, y);
            px[(y * w + x) * 4 ..][0..4].* = .{ c[0], c[1], c[2], 255 };
        };
        return px;
    }

    fn igualRgb(a: []const u8, b: []const u8) bool {
        if (a.len != b.len) return false;
        var i: usize = 0;
        while (i < a.len) : (i += 4) if (!std.mem.eql(u8, a[i..][0..3], b[i..][0..3])) return false;
        return true;
    }
};

test "gif escrita: poucas cores saem exatas, com o tempo de cada quadro e a repetição" {
    const gpa = std.testing.allocator;
    const Q = struct {
        fn a(x: usize, y: usize) [3]u8 {
            return if ((x / 4 + y / 4) % 2 == 0) .{ 255, 0, 0 } else .{ 0, 0, 255 };
        }
        fn b(x: usize, y: usize) [3]u8 {
            // O mesmo, com um quadrado verde no meio.
            return if (x >= 10 and x < 16 and y >= 5 and y < 9) .{ 0, 200, 0 } else a(x, y);
        }
    };
    const fa = try T.quadroCor(gpa, 30, 20, Q.a);
    defer gpa.free(fa);
    const fb = try T.quadroCor(gpa, 30, 20, Q.b);
    defer gpa.free(fb);
    var e = try Escritor.init(gpa, 30, 20, .{});
    defer e.deinit();
    try e.quadro(fa, 40, .nenhuma);
    try e.quadro(fb, 120, .nenhuma);
    try e.quadro(fa, 70, .nenhuma);
    const gif = try e.fim();
    defer gpa.free(gif);
    try std.testing.expect(std.mem.startsWith(u8, gif, "GIF89a\x1e\x00\x14\x00"));
    try std.testing.expect(std.mem.indexOf(u8, gif, "NETSCAPE2.0\x03\x01\x00\x00\x00") != null);
    try std.testing.expectEqual(@as(u8, 0x3B), gif[gif.len - 1]);
    var l = try stb.ler(gpa, gif);
    defer l.deinit(gpa);
    try std.testing.expectEqual(3, l.quadros.items.len);
    try std.testing.expectEqual(30, l.w);
    try std.testing.expect(T.igualRgb(l.quadros.items[0], fa));
    try std.testing.expect(T.igualRgb(l.quadros.items[1], fb));
    try std.testing.expect(T.igualRgb(l.quadros.items[2], fa));
    try std.testing.expectEqualSlices(u32, &.{ 40, 120, 70 }, l.tempos.items);
    // O segundo quadro é só o retângulo do quadrado verde (6×4 em 10,5).
    const seg = std.mem.indexOfPos(u8, gif, std.mem.indexOf(u8, gif, "\x2C").? + 1, "\x2C\x0A\x00\x05\x00\x06\x00\x04\x00");
    try std.testing.expect(seg != null);
}

test "gif escrita: quadro igual não vai, o tempo soma no anterior; sem repetir, sem NETSCAPE" {
    const gpa = std.testing.allocator;
    const Q = struct {
        fn a(x: usize, y: usize) [3]u8 {
            return .{ @intCast(x * 20), @intCast(y * 30), 7 };
        }
        fn b(x: usize, y: usize) [3]u8 {
            return .{ @intCast(x * 20), @intCast(y * 30), 9 };
        }
    };
    const fa = try T.quadroCor(gpa, 8, 6, Q.a);
    defer gpa.free(fa);
    const fb = try T.quadroCor(gpa, 8, 6, Q.b);
    defer gpa.free(fb);
    var e = try Escritor.init(gpa, 8, 6, .{ .repetir = false });
    defer e.deinit();
    try e.quadro(fa, 50, .nenhuma);
    try e.quadro(fa, 30, .nenhuma);
    try e.quadro(fb, 20, .nenhuma);
    // Tempo pequeno demais vira 20 ms (os navegadores trocariam 0 e 10 por 100).
    try e.quadro(fa, 5, .nenhuma);
    const gif = try e.fim();
    defer gpa.free(gif);
    try std.testing.expect(std.mem.indexOf(u8, gif, "NETSCAPE") == null);
    try std.testing.expectEqual(3, e.quadros);
    var l = try stb.ler(gpa, gif);
    defer l.deinit(gpa);
    try std.testing.expectEqualSlices(u32, &.{ 80, 20, 20 }, l.tempos.items);
    try std.testing.expect(T.igualRgb(l.quadros.items[1], fb));
    try std.testing.expect(T.igualRgb(l.quadros.items[2], fa));
}

test "gif escrita: o LZW volta igual em todos os tamanhos (fim de tabela e limpeza)" {
    const gpa = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(42);
    const r = prng.random();
    // Faixas de pixels que cruzam cada potência de 2 dos códigos, e uma imagem que enche a
    // tabela várias vezes (4096 códigos).
    const larguras = [_]usize{ 1, 2, 3, 5, 7, 13, 61, 62, 63, 64, 65, 125, 126, 127, 253, 254, 255, 509, 510, 1021, 2045, 4093, 4094, 4095, 4096, 4097, 8000 };
    for (larguras) |w| for ([_]usize{ 2, 5, 16, 200 }) |ncores| {
        const px = try gpa.alloc(u8, w * 4);
        defer gpa.free(px);
        for (0..w) |x| {
            const k: u8 = @intCast(r.uintLessThan(usize, ncores));
            px[x * 4 ..][0..4].* = .{ k, k *% 37, 255 - k, 255 };
        }
        var e = try Escritor.init(gpa, @intCast(w), 1, .{});
        defer e.deinit();
        try e.quadro(px, 100, .nenhuma);
        const gif = try e.fim();
        defer gpa.free(gif);
        var l = try stb.ler(gpa, gif);
        defer l.deinit(gpa);
        if (l.quadros.items.len != 1 or !T.igualRgb(l.quadros.items[0], px)) std.debug.print("LZW: largura {d}, {d} cores, {d} quadros\n", .{ w, ncores, l.quadros.items.len });
        try std.testing.expectEqual(1, l.quadros.items.len);
        try std.testing.expect(T.igualRgb(l.quadros.items[0], px));
    };
}

test "gif escrita: muitas cores pela mediana, com pontilhado, perto do original" {
    const gpa = std.testing.allocator;
    const Q = struct {
        fn a(x: usize, y: usize) [3]u8 {
            return .{ @intCast(x * 255 / 159), @intCast(y * 255 / 119), @intCast((x + y) * 255 / 278) };
        }
    };
    const fa = try T.quadroCor(gpa, 160, 120, Q.a);
    defer gpa.free(fa);
    for ([_]bool{ false, true }) |pont| {
        var e = try Escritor.init(gpa, 160, 120, .{ .pontilhar = pont });
        defer e.deinit();
        try e.quadro(fa, 100, .nenhuma);
        const gif = try e.fim();
        defer gpa.free(gif);
        var l = try stb.ler(gpa, gif);
        defer l.deinit(gpa);
        var soma: u64 = 0;
        var pior: u32 = 0;
        const q = l.quadros.items[0];
        var i: usize = 0;
        while (i < q.len) : (i += 4) for (0..3) |k| {
            const d: u32 = @abs(@as(i32, q[i + k]) - fa[i + k]);
            soma += d;
            pior = @max(pior, d);
        };
        const media = @as(f64, @floatFromInt(soma)) / @as(f64, @floatFromInt(160 * 120 * 3));
        try std.testing.expect(media < 8);
        try std.testing.expect(pior < 48);
    }
}

test "gif escrita: a legenda protegida sai na escala de cinza, sem pontilhado" {
    const gpa = std.testing.allocator;
    const Q = struct {
        fn a(x: usize, y: usize) [3]u8 {
            // Barra de 10 linhas: branca, com "letras" pretas e cinza da borda.
            if (y < 10) return if (x % 7 == 3) .{ 0, 0, 0 } else if (x % 7 == 4) .{ 136, 136, 136 } else .{ 255, 255, 255 };
            return .{ @intCast((x * 13 + y * 7) & 255), @intCast((x * 3) & 255), @intCast((y * 11) & 255) };
        }
    };
    const fa = try T.quadroCor(gpa, 120, 50, Q.a);
    defer gpa.free(fa);
    var e = try Escritor.init(gpa, 120, 50, .{});
    defer e.deinit();
    try e.quadro(fa, 100, .{ .linhas = 10 });
    const gif = try e.fim();
    defer gpa.free(gif);
    var l = try stb.ler(gpa, gif);
    defer l.deinit(gpa);
    const q = l.quadros.items[0];
    // Preto e branco exatos; o cinza no degrau mais perto (17 em 17).
    for (0..10) |y| for (0..120) |x| {
        const p = q[(y * 120 + x) * 4 ..][0..3];
        const want: u8 = if (x % 7 == 3) 0 else if (x % 7 == 4) 136 else 255;
        try std.testing.expectEqualSlices(u8, &.{ want, want, want }, p);
    };
}

test "gif escrita: mediana corta onde há mais pixels e devolve a média de cada caixa" {
    const gpa = std.testing.allocator;
    const contagem = try gpa.alloc(u32, hist_n);
    defer gpa.free(contagem);
    @memset(contagem, 0);
    const somas = try gpa.alloc(u32, hist_n * 3);
    defer gpa.free(somas);
    @memset(somas, 0);
    var bins = [_]u16{ caixa5(.{ 0, 0, 0 }), caixa5(.{ 8, 0, 0 }), caixa5(.{ 248, 248, 248 }) };
    for (bins, [_][3]u8{ .{ 2, 2, 2 }, .{ 10, 4, 4 }, .{ 250, 250, 250 } }, [_]u32{ 10, 10, 1 }) |b, c, n| {
        contagem[b] = n;
        for (0..3) |i| somas[@as(usize, b) * 3 + i] = @as(u32, c[i]) * n;
    }
    var out: [2][3]u8 = undefined;
    try std.testing.expectEqual(2, mediana(&bins, contagem, somas, &out));
    // Os dois escuros juntos e o claro sozinho, cada um com a média de verdade.
    var achou_claro = false;
    var achou_escuro = false;
    for (out) |c| {
        if (std.mem.eql(u8, &c, &.{ 250, 250, 250 })) achou_claro = true;
        if (std.mem.eql(u8, &c, &.{ 6, 3, 3 })) achou_escuro = true;
    }
    try std.testing.expect(achou_claro and achou_escuro);
    // Uma cor só: uma caixa.
    var um = [_]u16{bins[0]};
    try std.testing.expectEqual(1, mediana(&um, contagem, somas, &out));
}

test "gif escrita: centésimos e pontilhado ordenado" {
    try std.testing.expectEqual(@as(u16, 4), centesimos(40));
    try std.testing.expectEqual(@as(u16, 2), centesimos(0));
    try std.testing.expectEqual(@as(u16, 7), centesimos(66));
    try std.testing.expectEqual(@as(u16, 65535), centesimos(std.math.maxInt(u32) / 2));
    // O pontilhado fica em volta da cor, nos dois sentidos, sem passar dos limites.
    var lo: i32 = 255;
    var hi: i32 = 0;
    for (0..8) |y| for (0..8) |x| {
        const v = pontilhado(.{ 128, 0, 255 }, x, y);
        lo = @min(lo, v[0]);
        hi = @max(hi, v[0]);
        try std.testing.expect(v[1] <= espalhar / 2 and v[2] >= 255 - espalhar / 2);
    };
    try std.testing.expect(lo < 128 and hi > 128 and hi - lo <= espalhar);
}

test "gif escrita: 256 cores sem transparência (ex. primeiro quadro ou reverso) não estoura u8" {
    const gpa = std.testing.allocator;
    // Quadro com > 256 cores distintas e todos os pixels mudando entre quadros (como reverso/tremor).
    const Q = struct {
        fn f1(x: usize, y: usize) [3]u8 {
            return .{ @intCast((x * 7) & 255), @intCast((y * 11) & 255), @intCast(((x + y) * 5) & 255) };
        }
        fn f2(x: usize, y: usize) [3]u8 {
            return .{ @intCast((x * 7 + 80) & 255), @intCast((y * 11 + 40) & 255), @intCast(((x * 3 + y) * 9) & 255) };
        }
    };
    const fa = try T.quadroCor(gpa, 96, 64, Q.f1);
    defer gpa.free(fa);
    const fb = try T.quadroCor(gpa, 96, 64, Q.f2);
    defer gpa.free(fb);
    var e = try Escritor.init(gpa, 96, 64, .{});
    defer e.deinit();
    try e.quadro(fa, 40, .nenhuma);
    try e.quadro(fb, 40, .nenhuma);
    try e.quadro(fa, 40, .nenhuma);
    const gif = try e.fim();
    defer gpa.free(gif);
    var l = try stb.ler(gpa, gif);
    defer l.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 3), l.quadros.items.len);
    try std.testing.expectEqualSlices(u32, &.{ 40, 40, 40 }, l.tempos.items);
}

test "gif escrita: num quadro com muitas cores, o chapado sai liso e na cor dele" {
    const gpa = std.testing.allocator;
    const Q = struct {
        fn a(x: usize, y: usize) [3]u8 {
            // Em cima, centenas de cores; embaixo, duas chapadas.
            if (y < 20) return .{ @intCast((x * 13 + y * 5) & 255), @intCast((x * 7) & 255), @intCast((y * 9) & 255) };
            return if (x < 60) .{ 0, 60, 200 } else .{ 84, 61, 37 };
        }
    };
    const fa = try T.quadroCor(gpa, 120, 60, Q.a);
    defer gpa.free(fa);
    var e = try Escritor.init(gpa, 120, 60, .{});
    defer e.deinit();
    try e.quadro(fa, 50, .nenhuma);
    const gif = try e.fim();
    defer gpa.free(gif);
    var l = try stb.ler(gpa, gif);
    defer l.deinit(gpa);
    const q = l.quadros.items[0];
    for (20..60) |y| for (0..120) |x| {
        const v = q[(y * 120 + x) * 4 ..][0..3];
        const w = Q.a(x, y);
        for (0..3) |k| try std.testing.expect(@abs(@as(i16, v[k]) - w[k]) <= 2);
    };
}

test "gif escrita: legenda colorida protegida mantém as cores reais sem virar cinza" {
    const gpa = std.testing.allocator;
    const Q = struct {
        fn a(x: usize, y: usize) [3]u8 {
            // Barra de 10 linhas roxa com texto amarelo.
            if (y < 10) return if (x % 6 < 2) .{ 255, 230, 0 } else .{ 88, 101, 242 };
            return .{ @intCast((x * 13 + y * 5) & 255), @intCast((x * 7) & 255), @intCast((y * 9) & 255) };
        }
    };
    const fa = try T.quadroCor(gpa, 120, 60, Q.a);
    defer gpa.free(fa);
    var e = try Escritor.init(gpa, 120, 60, .{});
    defer e.deinit();
    try e.quadro(fa, 50, .{ .linhas = 10 });
    const gif = try e.fim();
    defer gpa.free(gif);
    var l = try stb.ler(gpa, gif);
    defer l.deinit(gpa);
    const q = l.quadros.items[0];
    // Amarelo e roxo saem exatos na legenda.
    const py = q[(5 * 120 + 0) * 4 ..][0..3];
    const pb = q[(5 * 120 + 3) * 4 ..][0..3];
    try std.testing.expectEqualSlices(u8, &.{ 255, 230, 0 }, py);
    try std.testing.expectEqualSlices(u8, &.{ 88, 101, 242 }, pb);
}

test "gif escrita: com transparente, o fundo vazado continua vazado em todos os quadros" {
    const gpa = std.testing.allocator;
    const w = 12;
    const h = 8;
    // Um quadrado de 4×4 andando num fundo vazado, e um quadro sem nada.
    const quadro = struct {
        fn f(px: *[w * h * 4]u8, em: ?usize) void {
            @memset(px, 0);
            const x0 = em orelse return;
            for (2..6) |y| for (x0..x0 + 4) |x| {
                px[(y * w + x) * 4 ..][0..4].* = .{ 200, 30, 60, 255 };
            };
        }
    }.f;
    var e = try Escritor.init(gpa, w, h, .{ .transparente = true });
    defer e.deinit();
    const lugares = [_]?usize{ 0, 7, null, 3 };
    var px: [w * h * 4]u8 = undefined;
    for (lugares) |l| {
        quadro(&px, l);
        try e.quadro(&px, 50, .nenhuma);
    }
    const gif = try e.fim();
    defer gpa.free(gif);
    var l = try stb.ler(gpa, gif);
    defer l.deinit(gpa);
    try std.testing.expectEqual(lugares.len, l.quadros.items.len);
    for (lugares, l.quadros.items) |lugar, q| {
        quadro(&px, lugar);
        var i: usize = 0;
        while (i < px.len) : (i += 4) {
            try std.testing.expectEqual(px[i + 3], q[i + 3]);
            if (px[i + 3] == 255) try std.testing.expectEqualSlices(u8, px[i..][0..3], q[i..][0..3]);
        }
    }
}

test "gif escrita: ao abrir, o que o primeiro quadro não cobre é transparente, não a cor de fundo" {
    // 2×1 com fundo vermelho (índice 1) e um quadro 1×1 preto.
    const dados = "GIF89a\x02\x00\x01\x00\x80\x01\x00\x00\x00\x00\xFF\x00\x00\x2C\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02\x44\x01\x00\x3B";
    const it = stb.larper_gif_open(dados.ptr, dados.len) orelse return error.NaoAbriu;
    defer stb.larper_gif_close(it);
    var w: c_int = 0;
    var h: c_int = 0;
    var ms: c_int = 0;
    const p = stb.larper_gif_next(it, &w, &h, &ms) orelse return error.SemQuadro;
    try std.testing.expectEqual(@as(c_int, 2), w);
    try std.testing.expectEqual(@as(u8, 255), p[3]);
    try std.testing.expectEqual(@as(u8, 0), p[7]);
}
