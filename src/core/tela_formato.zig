//! A tela que compartilhamos (Go Live), sem rede nem SDL (testável): as qualidades (720p,
//! 1080p, 1440p ou o tamanho da própria tela, a 15, 30 ou 60 qps, para qualquer conta), o
//! tamanho que sai (cabe na qualidade sem distorcer e sem aumentar), a taxa e o intervalo
//! dos quadros-chave de quem mostra texto,
//! e a conversão dos quadros da captura (BGRx, RGBx, BGRA ou RGBA, com o passo de cada
//! linha e o recorte) para o I420 do codificador, reduzindo pela média da área: cada pixel
//! que sai é a média de todos os que caem nele, e o texto continua legível (o vizinho mais
//! perto picota as letras).
//!
//! E a tela de teste: uma "área de trabalho" desenhada aqui (uma janela com texto, um
//! relógio, as barras de cor e um quadrado que anda), em BGRx como a captura de verdade, que
//! a demonstração, o QA e os testes usam no lugar da tela da pessoa.
const std = @import("std");
const camera_formato = @import("camera_formato.zig");

// --- Qualidades ------------------------------------------------------------------

/// O tamanho máximo do que sai (cabe na caixa sem distorcer; uma tela menor sai do tamanho
/// dela). `fonte`: o tamanho da própria tela, até 4K.
pub const Resolucao = enum(u8) {
    p720,
    p1080,
    p1440,
    fonte,

    pub fn caixa(r: Resolucao) [2]u16 {
        return switch (r) {
            .p720 => .{ 1280, 720 },
            .p1080 => .{ 1920, 1080 },
            .p1440 => .{ 2560, 1440 },
            .fonte => .{ 3840, 2160 },
        };
    }

    /// "720p"…; a `fonte` não tem número (quem mostra diz "Original" no idioma da pessoa).
    pub fn rotulo(r: Resolucao) ?[]const u8 {
        return switch (r) {
            .p720 => "720p",
            .p1080 => "1080p",
            .p1440 => "1440p",
            .fonte => null,
        };
    }
};

/// Os quadros por segundo que dá para escolher.
pub const qps_validos = [_]u8{ 15, 30, 60 };

pub const Qualidade = struct {
    res: Resolucao = .p720,
    qps_: u8 = 30,
    /// A resolução veio do automático: 1080p se o codificador da placa de vídeo abre, senão
    /// 720p (no processador, 1080p pesa e o som dos outros falha num processador fraco).
    auto: bool = false,

    pub fn largura(q: Qualidade) u16 {
        return q.res.caixa()[0];
    }

    pub fn altura(q: Qualidade) u16 {
        return q.res.caixa()[1];
    }

    pub fn qps(q: Qualidade) u8 {
        return q.qps_;
    }

    /// Passa de 1080p a 30 qps: no processador (sem o codificador da placa), avisa.
    pub fn pesada(q: Qualidade) bool {
        return @as(u64, q.largura()) * q.altura() * q.qps() > 1920 * 1080 * 30;
    }
};

/// O que fica nas Configurações: `tela_res` (0 = automático, 1 = 720p, 2 = 1080p, 3 = 1440p,
/// 4 = o tamanho da tela) e `tela_qps` (15, 30 ou 60). `placa`: o codificador da placa de
/// vídeo abre (o automático vai a 1080p). Um valor estranho vira o padrão.
pub fn daConfig(res: u8, qps: u8, placa: bool) Qualidade {
    const f: u8 = if (std.mem.indexOfScalar(u8, &qps_validos, qps) != null) qps else 30;
    if (res == 0 or res > 4) return .{ .res = if (placa) .p1080 else .p720, .qps_ = f, .auto = true };
    return .{ .res = @enumFromInt(res - 1), .qps_ = f };
}

/// O `tela_qualidade` de antes (0 = 720p 30, o padrão; 1 = 1080p 30; 2 = 1080p 60; acima de
/// 720p 30 só com Nitro) para `tela_res` e `tela_qps`. O 0 nunca foi escolha de verdade (era
/// o único sem Nitro): vira o automático.
pub fn migra(antigo: u8) struct { res: u8, qps: u8 } {
    return switch (antigo) {
        1 => .{ .res = 2, .qps = 30 },
        2 => .{ .res = 2, .qps = 60 },
        else => .{ .res = 0, .qps = 30 },
    };
}

/// A taxa do codificador para `w`×`h` a `fps`: 3 Mbit/s em 720p 30 (tela tem texto e bordas
/// finas, mais que a câmera do mesmo tamanho), crescendo com os pixels por segundo à
/// potência 0,75 (o dobro de pixels não pede o dobro de bits): ~5,5 em 1080p 30, ~9,3 em
/// 1080p 60, ~8,5 em 1440p 30. Entre 1 e 16 Mbit/s.
pub fn taxa(w: u32, h: u32, fps: u32) u32 {
    const px: f64 = @as(f64, @floatFromInt(w)) * @as(f64, @floatFromInt(h)) * @as(f64, @floatFromInt(@max(fps, 1)));
    const base: f64 = 1280.0 * 720.0 * 30.0;
    const bps = 3_000_000.0 * std.math.pow(f64, @max(px, 1) / base, 0.75);
    return @intFromFloat(std.math.clamp(bps, 1_000_000.0, 16_000_000.0));
}

/// A taxa do tamanho máximo da qualidade (antes de saber o da tela).
pub fn taxaDa(q: Qualidade) u32 {
    return taxa(q.largura(), q.altura(), q.qps());
}

/// Um quadro-chave a cada tantos segundos (e quando pedirem). Quem abre a transmissão no
/// meio só vê imagem a partir do próximo, e o app oficial nem sempre pede um (PLI) ao entrar:
/// com 8 s, a espera passava do que parece travado.
pub const chave_s: u32 = 3;

/// O tamanho que sai para uma tela `sw`×`sh`: cabe na caixa da qualidade sem distorcer,
/// nunca maior que a própria tela, com os dois lados pares (o I420 pede).
pub fn tamanhoSaida(sw: u32, sh: u32, q: Qualidade) [2]u16 {
    if (sw < 2 or sh < 2) return .{ 2, 2 };
    const bw: u64 = q.largura();
    const bh: u64 = q.altura();
    var w: u64 = sw;
    var h: u64 = sh;
    if (w > bw or h > bh) {
        // A caixa de 16:9 vale nos dois sentidos: uma tela em pé cabe pela altura.
        if (w * bh > h * bw) {
            h = h * bw / w;
            w = bw;
        } else {
            w = w * bh / h;
            h = bh;
        }
    }
    return .{ @intCast(@max(2, w & ~@as(u64, 1))), @intCast(@max(2, h & ~@as(u64, 1))) };
}

/// `o` (de `tamanhoSaida`) com a altura até `teto` (o da qualidade automática; 0: sem teto),
/// sem distorcer e com os dois lados pares.
pub fn comTeto(o: [2]u16, teto: u32) [2]u16 {
    if (teto == 0 or o[1] <= teto) return o;
    const h: u32 = @max(2, teto & ~@as(u32, 1));
    const w: u32 = @max(2, @as(u32, @intCast(@as(u64, o[0]) * h / @max(o[1], 1))) & ~@as(u32, 1));
    return .{ @intCast(w), @intCast(h) };
}

// --- Conversão --------------------------------------------------------------------

/// Como cada pixel vem da captura (o byte de enchimento ou alfa fica de fora).
pub const Pixel = enum(u8) {
    bgrx,
    rgbx,
    bgra,
    rgba,

    /// Onde estão o vermelho, o verde e o azul nos 4 bytes.
    fn rgb(p: Pixel) [3]u2 {
        return switch (p) {
            .bgrx, .bgra => .{ 2, 1, 0 },
            .rgbx, .rgba => .{ 0, 1, 2 },
        };
    }
};

pub const Recorte = struct { x: u32, y: u32, w: u32, h: u32 };

/// Um quadro como a captura entrega: `passo` bytes por linha (pode sobrar no fim de cada
/// uma), 4 bytes por pixel.
pub const Quadro = struct {
    px: []const u8,
    w: u32,
    h: u32,
    passo: u32,
    formato: Pixel,

    /// Cabe no buffer?
    pub fn valido(q: Quadro) bool {
        if (q.w < 2 or q.h < 2 or q.passo < q.w * 4) return false;
        return q.px.len >= @as(usize, q.passo) * (q.h - 1) + @as(usize, q.w) * 4;
    }

    /// Só a parte de `r` (a janela dentro da tela, o recorte que o compositor manda). Fora
    /// do quadro ou vazio: o quadro inteiro.
    pub fn recortado(q: Quadro, r: ?Recorte) Quadro {
        const c = r orelse return q;
        if (c.w < 2 or c.h < 2 or c.x >= q.w or c.y >= q.h) return q;
        const w = @min(c.w, q.w - c.x);
        const h = @min(c.h, q.h - c.y);
        if (w < 2 or h < 2) return q;
        const ini = @as(usize, c.y) * q.passo + @as(usize, c.x) * 4;
        return .{ .px = q.px[ini..], .w = w, .h = h, .passo = q.passo, .formato = q.formato };
    }
};

/// Um quadro lido da captura e o recorte que veio junto (a parte com conteúdo).
pub const Lido = struct { q: Quadro, recorte: ?Recorte };

/// A conversão para I420 com os buffers de trabalho guardados (um por captura).
pub const Conversor = struct {
    gpa: std.mem.Allocator,
    /// A coluna de saída de cada coluna de entrada.
    col: []u32 = &.{},
    col_sw: u32 = 0,
    col_dw: u32 = 0,
    /// As somas de uma linha de saída (r, g, b) e quantos pixels caíram em cada coluna.
    acc: []u32 = &.{},
    cnt: []u32 = &.{},
    /// Duas linhas de saída em RGB (o croma é a média de cada 2×2).
    rgb: []u8 = &.{},

    pub fn init(gpa: std.mem.Allocator) Conversor {
        return .{ .gpa = gpa };
    }

    pub fn deinit(cv: *Conversor) void {
        cv.gpa.free(cv.col);
        cv.gpa.free(cv.acc);
        cv.gpa.free(cv.cnt);
        cv.gpa.free(cv.rgb);
        cv.* = .{ .gpa = cv.gpa };
    }

    fn prepara(cv: *Conversor, sw: u32, dw: u32) !void {
        if (cv.acc.len < @as(usize, dw) * 3) {
            cv.gpa.free(cv.acc);
            cv.gpa.free(cv.cnt);
            cv.gpa.free(cv.rgb);
            cv.acc = &.{};
            cv.cnt = &.{};
            cv.rgb = &.{};
            cv.acc = try cv.gpa.alloc(u32, @as(usize, dw) * 3);
            cv.cnt = try cv.gpa.alloc(u32, dw);
            cv.rgb = try cv.gpa.alloc(u8, @as(usize, dw) * 6);
        }
        if (cv.col_sw != sw or cv.col_dw != dw) {
            if (cv.col.len < sw) {
                cv.gpa.free(cv.col);
                cv.col = &.{};
                cv.col = try cv.gpa.alloc(u32, sw);
            }
            for (0..sw) |sx| cv.col[sx] = @intCast(@min(dw - 1, @as(u64, sx) * dw / sw));
            cv.col_sw = sw;
            cv.col_dw = dw;
        }
    }

    /// `q` (já recortado) para I420 de `dw`×`dh` em `dst`. A saída não pode ser maior que a
    /// entrada (`tamanhoSaida` nunca aumenta); lados pares.
    pub fn converte(cv: *Conversor, q: Quadro, dst: []u8, dw: u32, dh: u32) !void {
        if (!q.valido() or dw < 2 or dh < 2 or dw % 2 != 0 or dh % 2 != 0) return error.Tamanho;
        if (dw > q.w or dh > q.h) return error.Tamanho;
        if (dst.len < camera_formato.tamanhoI420(dw, dh)) return error.Tamanho;
        try cv.prepara(q.w, dw);
        const ord = q.formato.rgb();
        const p = camera_formato.planos(dst, dw, dh);
        const cw = dw / 2;
        var y: u32 = 0;
        while (y < dh) : (y += 2) {
            for (0..2) |k| {
                const dy: u32 = y + @as(u32, @intCast(k));
                const sy0: u32 = @intCast(@as(u64, dy) * q.h / dh);
                const sy1: u32 = @intCast(@max(@as(u64, sy0) + 1, @as(u64, dy + 1) * q.h / dh));
                @memset(cv.acc[0 .. dw * 3], 0);
                @memset(cv.cnt[0..dw], 0);
                var sy = sy0;
                while (sy < sy1) : (sy += 1) {
                    const linha = q.px[@as(usize, sy) * q.passo ..][0 .. @as(usize, q.w) * 4];
                    for (0..q.w) |sx| {
                        const d: usize = cv.col[sx];
                        const s = linha[sx * 4 ..][0..4];
                        cv.acc[d * 3] += s[ord[0]];
                        cv.acc[d * 3 + 1] += s[ord[1]];
                        cv.acc[d * 3 + 2] += s[ord[2]];
                        cv.cnt[d] += 1;
                    }
                }
                const out = cv.rgb[k * dw * 3 ..][0 .. dw * 3];
                for (0..dw) |x| {
                    const n = @max(cv.cnt[x], 1);
                    for (0..3) |ch| out[x * 3 + ch] = @intCast((cv.acc[x * 3 + ch] + n / 2) / n);
                }
                for (0..dw) |x| {
                    const c = camera_formato.yuv(out[x * 3], out[x * 3 + 1], out[x * 3 + 2]);
                    p.y[@as(usize, dy) * dw + x] = c[0];
                }
            }
            // O croma: a média de cada 2×2 em RGB, depois a conversão.
            const a = cv.rgb[0 .. dw * 3];
            const b = cv.rgb[dw * 3 .. dw * 6];
            const cy = y / 2;
            for (0..cw) |x| {
                var m: [3]u8 = undefined;
                for (0..3) |ch| {
                    const s = @as(u32, a[x * 6 + ch]) + a[x * 6 + 3 + ch] + b[x * 6 + ch] + b[x * 6 + 3 + ch];
                    m[ch] = @intCast((s + 2) / 4);
                }
                const c = camera_formato.yuv(m[0], m[1], m[2]);
                p.u[@as(usize, cy) * cw + x] = c[1];
                p.v[@as(usize, cy) * cw + x] = c[2];
            }
        }
    }
};

/// A prévia da nossa tela direto do quadro da captura (com o codificador da placa a tela não
/// passa por I420): RGBA `dw`×`dh` em `dst`, cada pixel a média de um 2×2 em volta do ponto
/// que cai nele (pequena e a no máximo 15 por segundo, não precisa da média da área toda).
pub fn previaRgba(q: Quadro, dst: []u8, dw: u32, dh: u32) bool {
    if (!q.valido() or dw == 0 or dh == 0 or dst.len < @as(usize, dw) * dh * 4) return false;
    const ord = q.formato.rgb();
    for (0..dh) |y| {
        const sy0: usize = @min(q.h - 2, (y * 2 + 1) * q.h / (dh * 2));
        const l0 = q.px[sy0 * q.passo ..];
        const l1 = q.px[(sy0 + 1) * q.passo ..];
        for (0..dw) |x| {
            const sx: usize = @min(q.w - 2, (x * 2 + 1) * q.w / (dw * 2)) * 4;
            const o = dst[(y * dw + x) * 4 ..][0..4];
            inline for (0..3) |ch| {
                const k = ord[ch];
                const s = @as(u32, l0[sx + k]) + l0[sx + 4 + k] + l1[sx + k] + l1[sx + 4 + k];
                o[ch] = @intCast((s + 2) / 4);
            }
            o[3] = 255;
        }
    }
    return true;
}

/// Copia o quadro (já recortado) para `dst`, `q.w * 4` bytes por linha (o codificador da
/// placa lê depois, sem segurar o buffer da captura).
pub fn copia(q: Quadro, dst: []u8) bool {
    const linha = @as(usize, q.w) * 4;
    if (!q.valido() or dst.len < linha * q.h) return false;
    if (q.passo == linha) {
        @memcpy(dst[0 .. linha * q.h], q.px[0 .. linha * q.h]);
    } else for (0..q.h) |y| @memcpy(dst[y * linha ..][0..linha], q.px[y * q.passo ..][0..linha]);
    return true;
}

// --- A tela de teste ----------------------------------------------------------------

/// As letras de 5×7 da tela de teste (cada linha: 5 bits, o mais alto à esquerda).
const fonte = blk: {
    var tab: [128][7]u8 = @splat(@splat(0));
    const g = struct { c: u8, l: [7]u8 };
    const lista = [_]g{
        .{ .c = '0', .l = .{ 0x0E, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0E } },
        .{ .c = '1', .l = .{ 0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E } },
        .{ .c = '2', .l = .{ 0x0E, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1F } },
        .{ .c = '3', .l = .{ 0x1F, 0x02, 0x04, 0x02, 0x01, 0x11, 0x0E } },
        .{ .c = '4', .l = .{ 0x02, 0x06, 0x0A, 0x12, 0x1F, 0x02, 0x02 } },
        .{ .c = '5', .l = .{ 0x1F, 0x10, 0x1E, 0x01, 0x01, 0x11, 0x0E } },
        .{ .c = '6', .l = .{ 0x06, 0x08, 0x10, 0x1E, 0x11, 0x11, 0x0E } },
        .{ .c = '7', .l = .{ 0x1F, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08 } },
        .{ .c = '8', .l = .{ 0x0E, 0x11, 0x11, 0x0E, 0x11, 0x11, 0x0E } },
        .{ .c = '9', .l = .{ 0x0E, 0x11, 0x11, 0x0F, 0x01, 0x02, 0x0C } },
        .{ .c = 'A', .l = .{ 0x0E, 0x11, 0x11, 0x11, 0x1F, 0x11, 0x11 } },
        .{ .c = 'B', .l = .{ 0x1E, 0x11, 0x11, 0x1E, 0x11, 0x11, 0x1E } },
        .{ .c = 'C', .l = .{ 0x0E, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0E } },
        .{ .c = 'D', .l = .{ 0x1C, 0x12, 0x11, 0x11, 0x11, 0x12, 0x1C } },
        .{ .c = 'E', .l = .{ 0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x1F } },
        .{ .c = 'F', .l = .{ 0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x10 } },
        .{ .c = 'G', .l = .{ 0x0E, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0F } },
        .{ .c = 'H', .l = .{ 0x11, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11 } },
        .{ .c = 'I', .l = .{ 0x0E, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0E } },
        .{ .c = 'J', .l = .{ 0x07, 0x02, 0x02, 0x02, 0x02, 0x12, 0x0C } },
        .{ .c = 'K', .l = .{ 0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11 } },
        .{ .c = 'L', .l = .{ 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1F } },
        .{ .c = 'M', .l = .{ 0x11, 0x1B, 0x15, 0x15, 0x11, 0x11, 0x11 } },
        .{ .c = 'N', .l = .{ 0x11, 0x11, 0x19, 0x15, 0x13, 0x11, 0x11 } },
        .{ .c = 'O', .l = .{ 0x0E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E } },
        .{ .c = 'P', .l = .{ 0x1E, 0x11, 0x11, 0x1E, 0x10, 0x10, 0x10 } },
        .{ .c = 'Q', .l = .{ 0x0E, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0D } },
        .{ .c = 'R', .l = .{ 0x1E, 0x11, 0x11, 0x1E, 0x14, 0x12, 0x11 } },
        .{ .c = 'S', .l = .{ 0x0F, 0x10, 0x10, 0x0E, 0x01, 0x01, 0x1E } },
        .{ .c = 'T', .l = .{ 0x1F, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04 } },
        .{ .c = 'U', .l = .{ 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E } },
        .{ .c = 'V', .l = .{ 0x11, 0x11, 0x11, 0x11, 0x11, 0x0A, 0x04 } },
        .{ .c = 'W', .l = .{ 0x11, 0x11, 0x11, 0x15, 0x15, 0x15, 0x0A } },
        .{ .c = 'X', .l = .{ 0x11, 0x11, 0x0A, 0x04, 0x0A, 0x11, 0x11 } },
        .{ .c = 'Y', .l = .{ 0x11, 0x11, 0x11, 0x0A, 0x04, 0x04, 0x04 } },
        .{ .c = 'Z', .l = .{ 0x1F, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1F } },
        .{ .c = ':', .l = .{ 0x00, 0x0C, 0x0C, 0x00, 0x0C, 0x0C, 0x00 } },
        .{ .c = '.', .l = .{ 0x00, 0x00, 0x00, 0x00, 0x00, 0x0C, 0x0C } },
        .{ .c = '-', .l = .{ 0x00, 0x00, 0x00, 0x1F, 0x00, 0x00, 0x00 } },
        .{ .c = '/', .l = .{ 0x00, 0x01, 0x02, 0x04, 0x08, 0x10, 0x00 } },
    };
    for (lista) |x| tab[x.c] = x.l;
    break :blk tab;
};

const Tela = struct {
    px: []u8,
    w: u32,
    h: u32,
    passo: u32,

    fn ponto(s: Tela, x: u32, y: u32, r: u8, g: u8, b: u8) void {
        if (x >= s.w or y >= s.h) return;
        const o = @as(usize, y) * s.passo + @as(usize, x) * 4;
        s.px[o] = b;
        s.px[o + 1] = g;
        s.px[o + 2] = r;
        s.px[o + 3] = 255;
    }

    fn caixa(s: Tela, x: u32, y: u32, w: u32, h: u32, cor: [3]u8) void {
        var yy = y;
        while (yy < @min(y + h, s.h)) : (yy += 1) {
            var xx = x;
            while (xx < @min(x + w, s.w)) : (xx += 1) s.ponto(xx, yy, cor[0], cor[1], cor[2]);
        }
    }

    /// Texto em maiúsculas com as letras de 5×7, cada ponto `k`×`k` pixels.
    fn texto(s: Tela, x: u32, y: u32, k: u32, txt: []const u8, cor: [3]u8) void {
        var cx = x;
        for (txt) |ch0| {
            const ch = std.ascii.toUpper(ch0);
            const l = if (ch < 128) fonte[ch] else fonte[' '];
            for (l, 0..) |bits, ly| {
                for (0..5) |lx| {
                    if ((bits >> @intCast(4 - lx)) & 1 == 0) continue;
                    s.caixa(cx + @as(u32, @intCast(lx)) * k, y + @as(u32, @intCast(ly)) * k, k, k, cor);
                }
            }
            cx += 6 * k;
        }
    }
};

/// A largura de `t` em pixels na tela de teste (pontos de `k`).
pub fn larguraTexto(txt: []const u8, k: u32) u32 {
    return @as(u32, @intCast(txt.len)) * 6 * k;
}

/// Onde fica cada parte da tela de teste (o que muda a cada quadro tem o seu lugar).
const Partes = struct {
    k: u32,
    jx: u32,
    jy: u32,
    jw: u32,
    jh: u32,
    /// A faixa do quadrado que anda (só o fundo embaixo dela).
    faixa_y: u32,
    lado: u32,
    /// A caixa do número do quadro e do relógio, dentro da janela.
    texto_y: u32,
    texto_h: u32,

    fn de(w: u32, h: u32) Partes {
        const k = @max(1, h / 180);
        const lado = @max(h / 14, 4);
        return .{
            .k = k,
            .jx = w / 12,
            .jy = h / 10,
            .jw = w * 7 / 12,
            .jh = h * 6 / 10,
            .faixa_y = h * 3 / 4 - lado,
            .lado = lado,
            .texto_y = h / 10 + 40 * k,
            .texto_h = 34 * k,
        };
    }
};

fn fundo(s: Tela, y: u32) [3]u8 {
    const k: u32 = y * 40 / @max(s.h, 1);
    return .{ @intCast(18 + k / 2), @intCast(20 + k / 2), @intCast(34 + k) };
}

/// A "área de trabalho" de teste em BGRx (`passo` bytes por linha): o fundo, uma janela com
/// o nome, a tela de teste e o número do quadro, um relógio que anda (`ms`), as barras de cor
/// e um quadrado que vai e volta (`n`, o número do quadro).
pub fn padraoTela(px: []u8, w: u32, h: u32, passo: u32, n: u32, ms: i64) void {
    const s: Tela = .{ .px = px, .w = w, .h = h, .passo = passo };
    const p = Partes.de(w, h);
    for (0..h) |yi| {
        const y: u32 = @intCast(yi);
        const c = fundo(s, y);
        for (0..w) |xi| s.ponto(@intCast(xi), y, c[0], c[1], c[2]);
    }
    s.caixa(p.jx, p.jy, p.jw, p.jh, .{ 236, 238, 242 });
    s.caixa(p.jx, p.jy, p.jw, 12 * p.k, .{ 88, 101, 242 });
    s.texto(p.jx + 3 * p.k, p.jy + 3 * p.k, p.k, "LARPERCORD", .{ 255, 255, 255 });
    s.texto(p.jx + 6 * p.k, p.jy + 20 * p.k, p.k * 2, "GO LIVE TEST", .{ 30, 31, 34 });
    // As barras de cor embaixo.
    const barras = [_][3]u8{ .{ 235, 235, 235 }, .{ 235, 235, 16 }, .{ 16, 235, 235 }, .{ 16, 235, 16 }, .{ 235, 16, 235 }, .{ 235, 16, 16 }, .{ 16, 16, 235 } };
    const by = h * 13 / 16;
    const bh = h / 10;
    const nb: u32 = barras.len;
    for (barras, 0..) |cor, i| {
        const bx = @as(u32, @intCast(i)) * w / nb;
        s.caixa(bx, by, w / nb + 1, bh, cor);
    }
    atualizaTela(px, w, h, passo, n, ms);
}

/// Só o que muda de um quadro para o outro (o número, o relógio e o quadrado), por cima de
/// uma tela de teste já desenhada do mesmo tamanho: barato o bastante para 60 qps.
pub fn atualizaTela(px: []u8, w: u32, h: u32, passo: u32, n: u32, ms: i64) void {
    const s: Tela = .{ .px = px, .w = w, .h = h, .passo = passo };
    const p = Partes.de(w, h);
    s.caixa(p.jx + 6 * p.k, p.texto_y, p.jw - 12 * p.k, p.texto_h, .{ 236, 238, 242 });
    var b: [32]u8 = undefined;
    const quadro = std.fmt.bufPrint(&b, "FRAME {d:0>6}", .{n}) catch "FRAME";
    s.texto(p.jx + 6 * p.k, p.texto_y, p.k, quadro, .{ 70, 72, 80 });
    const tempo: u64 = @intCast(@max(ms, 0));
    const relogio = std.fmt.bufPrint(&b, "{d:0>2}:{d:0>2}.{d}", .{ (tempo / 60_000) % 100, (tempo / 1000) % 60, (tempo / 100) % 10 }) catch "00:00.0";
    s.texto(p.jx + 6 * p.k, p.texto_y + 12 * p.k, p.k * 3, relogio, .{ 237, 66, 69 });
    // A faixa do quadrado: o fundo de novo e o quadrado (vai e volta a cada 2 s em 30 qps).
    var y = p.faixa_y;
    while (y < @min(p.faixa_y + p.lado, h)) : (y += 1) {
        const c = fundo(s, y);
        s.caixa(0, y, w, 1, c);
    }
    const curso = if (w > p.lado) w - p.lado else 0;
    const fase = n % 60;
    const qx: u32 = if (curso == 0) 0 else (if (fase < 30) fase * curso / 30 else (60 - fase) * curso / 30);
    s.caixa(qx, p.faixa_y, p.lado, p.lado, .{ 250, 168, 26 });
}

// --- Testes --------------------------------------------------------------------------

const t = std.testing;

const q720: Qualidade = .{ .res = .p720 };
const q1080_30: Qualidade = .{ .res = .p1080 };
const q1080_60: Qualidade = .{ .res = .p1080, .qps_ = 60 };

test "tela: qualidade das Configurações, sem Nitro, com o automático pela placa de vídeo" {
    // Automático: 1080p 30 com a placa, 720p 30 sem.
    try t.expectEqual(Qualidade{ .res = .p1080, .qps_ = 30, .auto = true }, daConfig(0, 30, true));
    try t.expectEqual(Qualidade{ .res = .p720, .qps_ = 30, .auto = true }, daConfig(0, 30, false));
    // Escolhida: vale para qualquer conta, com ou sem a placa.
    try t.expectEqual(Qualidade{ .res = .p1440, .qps_ = 60 }, daConfig(3, 60, false));
    try t.expectEqual(Qualidade{ .res = .fonte, .qps_ = 15 }, daConfig(4, 15, true));
    try t.expectEqual(Qualidade{ .res = .p720, .qps_ = 60 }, daConfig(1, 60, false));
    // Valores estranhos: automático e 30 qps.
    try t.expectEqual(Qualidade{ .res = .p720, .qps_ = 30, .auto = true }, daConfig(77, 24, false));
    try t.expectEqual(@as(?[]const u8, null), Resolucao.fonte.rotulo());
    try t.expectEqualStrings("1440p", Resolucao.p1440.rotulo().?);
    // Pesada: acima de 1080p 30.
    try t.expect(!q1080_30.pesada());
    try t.expect(!q720.pesada());
    try t.expect(q1080_60.pesada());
    try t.expect((Qualidade{ .res = .p1440 }).pesada());
    try t.expect(!(Qualidade{ .res = .p720, .qps_ = 60 }).pesada());
}

test "tela: o tela_qualidade antigo vira resolução e qps" {
    // 0 era o padrão (e o único sem Nitro): automático.
    try t.expectEqual(@as(u8, 0), migra(0).res);
    try t.expectEqual(@as(u8, 30), migra(0).qps);
    try t.expectEqual(Qualidade{ .res = .p1080, .qps_ = 30 }, daConfig(migra(1).res, migra(1).qps, false));
    try t.expectEqual(Qualidade{ .res = .p1080, .qps_ = 60 }, daConfig(migra(2).res, migra(2).qps, false));
    try t.expectEqual(@as(u8, 0), migra(200).res);
}

test "tela: a taxa cresce com os pixels por segundo, entre os tetos" {
    const t720 = taxa(1280, 720, 30);
    try t.expectEqual(@as(u32, 3_000_000), t720);
    const t1080_30 = taxa(1920, 1080, 30);
    const t1080_60 = taxa(1920, 1080, 60);
    try t.expect(t1080_30 > 5_000_000 and t1080_30 < 6_000_000);
    try t.expect(t1080_60 >= 8_000_000 and t1080_60 <= 10_000_000);
    try t.expect(taxa(2560, 1440, 30) > t1080_30);
    try t.expect(taxa(2560, 1440, 60) > t1080_60);
    // 15 qps: menos que 30, mas não de graça.
    try t.expect(taxa(1280, 720, 15) < t720 and taxa(1280, 720, 15) >= 1_000_000);
    // Os tetos: 4K a 60 não passa de 16 Mbit/s; uma janela minúscula não fica abaixo de 1.
    try t.expectEqual(@as(u32, 16_000_000), taxa(3840, 2160, 60));
    try t.expectEqual(@as(u32, 1_000_000), taxa(64, 64, 15));
    try t.expectEqual(t1080_60, taxaDa(q1080_60));
}

test "tela: o tamanho que sai" {
    // 2560×1440 em 720p: 1280×720; em 1080p: 1920×1080; em 1440p e no original, o mesmo.
    try t.expectEqual([2]u16{ 1280, 720 }, tamanhoSaida(2560, 1440, q720));
    try t.expectEqual([2]u16{ 1920, 1080 }, tamanhoSaida(2560, 1440, q1080_60));
    try t.expectEqual([2]u16{ 2560, 1440 }, tamanhoSaida(2560, 1440, .{ .res = .p1440 }));
    try t.expectEqual([2]u16{ 2560, 1440 }, tamanhoSaida(2560, 1440, .{ .res = .fonte }));
    // O original para em 4K: uma tela 5K sai em 3840×2160.
    try t.expectEqual([2]u16{ 3840, 2160 }, tamanhoSaida(5120, 2880, .{ .res = .fonte }));
    // Ultrawide: pela largura. Em pé: pela altura. Menor que a caixa: o mesmo (par).
    try t.expectEqual([2]u16{ 1280, 534 }, tamanhoSaida(3440, 1440, q720));
    try t.expectEqual([2]u16{ 404, 720 }, tamanhoSaida(1080, 1920, q720));
    try t.expectEqual([2]u16{ 800, 600 }, tamanhoSaida(800, 601, q1080_30));
    try t.expectEqual([2]u16{ 2, 2 }, tamanhoSaida(1, 1, q720));
}

fn bgrx(buf: []u8, w: u32, h: u32, passo: u32, cor: fn (u32, u32) [3]u8, fmt: Pixel) void {
    for (0..h) |y| for (0..w) |x| {
        const c = cor(@intCast(x), @intCast(y));
        const o = y * passo + x * 4;
        const ord = fmt.rgb();
        buf[o + ord[0]] = c[0];
        buf[o + ord[1]] = c[1];
        buf[o + ord[2]] = c[2];
        buf[o + 3] = 0x5A;
    };
}

fn divisaCinco(x: u32, _: u32) [3]u8 {
    return if (x < 5) .{ 255, 0, 0 } else .{ 0, 255, 0 };
}

fn quatroCores(x: u32, y: u32) [3]u8 {
    // Quatro quadrantes de 8×4: vermelho, verde, azul e branco.
    if (y < 4) return if (x < 8) .{ 255, 0, 0 } else .{ 0, 255, 0 };
    return if (x < 8) .{ 0, 0, 255 } else .{ 255, 255, 255 };
}

test "tela: BGRx e RGBx com passo para I420, no mesmo tamanho, reduzido e recortado" {
    const gpa = t.allocator;
    var cv = Conversor.init(gpa);
    defer cv.deinit();
    // 16×8 com 8 bytes sobrando no fim de cada linha (o passo que o compositor manda).
    const passo: u32 = 16 * 4 + 8;
    var buf: [passo * 8]u8 = @splat(0xEE);
    var out: [camera_formato.tamanhoI420(16, 8)]u8 = undefined;
    for ([_]Pixel{ .bgrx, .rgbx, .bgra, .rgba }) |fmt| {
        bgrx(&buf, 16, 8, passo, quatroCores, fmt);
        const q: Quadro = .{ .px = &buf, .w = 16, .h = 8, .passo = passo, .formato = fmt };
        try cv.converte(q, &out, 16, 8);
        const p = camera_formato.planos(&out, 16, 8);
        const vermelho = camera_formato.yuv(255, 0, 0);
        const azul = camera_formato.yuv(0, 0, 255);
        try t.expectEqual(vermelho[0], p.y[0]);
        try t.expectEqual(azul[0], p.y[7 * 16]);
        try t.expectEqual(vermelho[1], p.u[0]);
        try t.expectEqual(vermelho[2], p.v[0]);
        try t.expectEqual(camera_formato.yuv(255, 255, 255)[0], p.y[7 * 16 + 15]);
    }
    // Reduzido a 8×4: cada pixel é a média de 2×2 (os quadrantes continuam inteiros).
    var meio: [camera_formato.tamanhoI420(8, 4)]u8 = undefined;
    bgrx(&buf, 16, 8, passo, quatroCores, .bgrx);
    const q: Quadro = .{ .px = &buf, .w = 16, .h = 8, .passo = passo, .formato = .bgrx };
    try cv.converte(q, &meio, 8, 4);
    const pm = camera_formato.planos(&meio, 8, 4);
    try t.expectEqual(camera_formato.yuv(0, 255, 0)[0], pm.y[7]);
    try t.expectEqual(camera_formato.yuv(0, 0, 255)[0], pm.y[3 * 8]);
    // Na divisa (a cor muda na coluna 5; 16 → 6 colunas, a segunda junta as colunas 3 a 5),
    // a média mistura as duas cores: nem uma nem outra.
    var div: [passo * 8]u8 = @splat(0);
    bgrx(&div, 16, 8, passo, divisaCinco, .bgrx);
    var seis: [camera_formato.tamanhoI420(6, 4)]u8 = undefined;
    try cv.converte(.{ .px = &div, .w = 16, .h = 8, .passo = passo, .formato = .bgrx }, &seis, 6, 4);
    const ps = camera_formato.planos(&seis, 6, 4);
    const yr = camera_formato.yuv(255, 0, 0)[0];
    const yg = camera_formato.yuv(0, 255, 0)[0];
    try t.expectEqual(yr, ps.y[0]);
    try t.expect(ps.y[1] != yr and ps.y[1] != yg);
    try t.expectEqual(yg, ps.y[3]);
    // Recortado: só o quadrante verde (8..16 × 0..4).
    const rq = q.recortado(.{ .x = 8, .y = 0, .w = 8, .h = 4 });
    try t.expectEqual(@as(u32, 8), rq.w);
    var verde: [camera_formato.tamanhoI420(8, 4)]u8 = undefined;
    try cv.converte(rq, &verde, 8, 4);
    const pv = camera_formato.planos(&verde, 8, 4);
    for (pv.y) |v| try t.expectEqual(yg, v);
    // Recorte fora do quadro: o quadro inteiro. Saída maior que a entrada ou ímpar: recusa.
    try t.expectEqual(@as(u32, 16), q.recortado(.{ .x = 40, .y = 0, .w = 8, .h = 8 }).w);
    try t.expectError(error.Tamanho, cv.converte(q, &out, 32, 16));
    try t.expectError(error.Tamanho, cv.converte(q, &out, 15, 8));
    // Buffer curto (o passo diz mais do que veio): recusa.
    const curto: Quadro = .{ .px = buf[0 .. passo * 7], .w = 16, .h = 8, .passo = passo, .formato = .bgrx };
    try t.expectError(error.Tamanho, cv.converte(curto, &out, 16, 8));
}

test "tela: o teto da qualidade automática na altura, sem distorcer" {
    try t.expectEqual([2]u16{ 1920, 1080 }, comTeto(.{ 1920, 1080 }, 0));
    try t.expectEqual([2]u16{ 1920, 1080 }, comTeto(.{ 1920, 1080 }, 1440));
    try t.expectEqual([2]u16{ 1600, 900 }, comTeto(.{ 1920, 1080 }, 900));
    try t.expectEqual([2]u16{ 1280, 720 }, comTeto(.{ 1920, 1080 }, 720));
    // Ultrawide e ímpar: pares.
    try t.expectEqual([2]u16{ 1720, 720 }, comTeto(.{ 3440, 1440 }, 720));
    try t.expectEqual([2]u16{ 638, 360 }, comTeto(.{ 1280, 722 }, 360));
}

test "tela: a prévia e a cópia direto do quadro da captura" {
    const passo: u32 = 16 * 4 + 8;
    var buf: [passo * 8]u8 = @splat(0xEE);
    for ([_]Pixel{ .bgrx, .rgba }) |fmt| {
        bgrx(&buf, 16, 8, passo, quatroCores, fmt);
        const q: Quadro = .{ .px = &buf, .w = 16, .h = 8, .passo = passo, .formato = fmt };
        // Metade do tamanho: cada quadrante continua da cor dele, em RGBA.
        var p: [8 * 4 * 4]u8 = undefined;
        try t.expect(previaRgba(q, &p, 8, 4));
        try t.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, p[0..4]);
        try t.expectEqualSlices(u8, &.{ 0, 255, 0, 255 }, p[7 * 4 ..][0..4]);
        try t.expectEqualSlices(u8, &.{ 0, 0, 255, 255 }, p[(3 * 8) * 4 ..][0..4]);
        try t.expectEqualSlices(u8, &.{ 255, 255, 255, 255 }, p[(3 * 8 + 7) * 4 ..][0..4]);
        // Pequeno demais para o destino: recusa.
        try t.expect(!previaRgba(q, p[0..10], 8, 4));
    }
    // A cópia tira o que sobra no fim de cada linha; a do quadrante recortado começa nele.
    bgrx(&buf, 16, 8, passo, quatroCores, .bgrx);
    const q: Quadro = .{ .px = &buf, .w = 16, .h = 8, .passo = passo, .formato = .bgrx };
    var c: [16 * 8 * 4]u8 = undefined;
    try t.expect(copia(q, &c));
    try t.expectEqualSlices(u8, buf[passo .. passo + 64], c[64..128]);
    const verde = q.recortado(.{ .x = 8, .y = 0, .w = 8, .h = 4 });
    var cv: [8 * 4 * 4]u8 = undefined;
    try t.expect(copia(verde, &cv));
    for (0..32) |i| try t.expectEqualSlices(u8, &.{ 0, 255, 0 }, cv[i * 4 ..][0..3]);
    try t.expect(!copia(q, c[0..100]));
}

test "tela: a tela de teste muda com o quadro e com o relógio" {
    const gpa = t.allocator;
    const w = 320;
    const h = 180;
    const a = try gpa.alloc(u8, w * h * 4);
    defer gpa.free(a);
    const b = try gpa.alloc(u8, w * h * 4);
    defer gpa.free(b);
    padraoTela(a, w, h, w * 4, 1, 1000);
    padraoTela(b, w, h, w * 4, 1, 1000);
    try t.expectEqualSlices(u8, a, b);
    padraoTela(b, w, h, w * 4, 2, 1100);
    try t.expect(!std.mem.eql(u8, a, b));
    // Só a parte que muda, por cima da de antes: a mesma tela inteira desenhada de novo.
    atualizaTela(a, w, h, w * 4, 2, 1100);
    try t.expectEqualSlices(u8, b, a);
    padraoTela(a, w, h, w * 4, 1, 1000);
    // Passa pela conversão como a captura de verdade.
    var cv = Conversor.init(gpa);
    defer cv.deinit();
    const o = tamanhoSaida(w, h, .{});
    const out = try gpa.alloc(u8, camera_formato.tamanhoI420(o[0], o[1]));
    defer gpa.free(out);
    try cv.converte(.{ .px = a, .w = w, .h = h, .passo = w * 4, .formato = .bgrx }, out, o[0], o[1]);
    try t.expectEqual(@as(u16, 320), o[0]);
}
