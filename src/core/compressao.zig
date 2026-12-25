//! Comprimir um anexo que passou do limite do Discord (ui/comprimir.zig): as contas, sem
//! desenhar, sem ler arquivo e sem abrir processo. O limite de verdade de cada conta e
//! servidor, o tamanho a mirar, o tipo do arquivo pelos primeiros bytes, a taxa, a
//! resolução e os argumentos do FFmpeg para um vídeo, a leitura do que o FFmpeg responde e
//! a procura da qualidade de uma imagem.
//!
//! O arquivo é entrada hostil: o tipo sai do conteúdo (nunca do nome), todo número lido do
//! texto do FFmpeg tem teto, e os argumentos são uma lista (nunca uma linha de shell), com
//! o caminho sempre como `file:/caminho/inteiro`, que não vira opção nem endereço de rede.
const std = @import("std");

pub const MiB: u64 = 1024 * 1024;

// --- O limite ------------------------------------------------------------------------------

/// O de qualquer conta, sem Nitro: 20 MiB (documentação do Discord para desenvolvedores,
/// "Uploading Files": "The default limit is 20 MiB for all users"; eram 10 até agosto de 2026).
pub const limite_base: u64 = 20 * MiB;

/// Pelo `premium_type` da conta: 1 Nitro Classic e 3 Nitro Basic, 50 MB; 2 Nitro, 500 MB (há
/// notícia de 1 GB, sem confirmação na documentação: fica o menor). Um número que não
/// conhecemos vale como sem Nitro.
pub fn limiteDaConta(premium_type: u8) u64 {
    return switch (premium_type) {
        1, 3 => 50 * MiB,
        2 => 500 * MiB,
        else => limite_base,
    };
}

/// Pelo nível de impulso do servidor (`premium_tier`): 2 dá 50 MB, 3 dá 100 MB.
pub fn limiteDoServidor(nivel: u8) u64 {
    return switch (nivel) {
        2 => 50 * MiB,
        3 => 100 * MiB,
        else => limite_base,
    };
}

/// O limite de cada arquivo numa conversa: o maior entre o da conta e o do servidor (`null`:
/// numa DM).
pub fn limite(premium_type: u8, nivel: ?u8) u64 {
    return @max(limiteDaConta(premium_type), limiteDoServidor(nivel orelse 0));
}

/// O tamanho a mirar para caber em `lim`, com folga (2%, ao menos 64 KB).
pub fn alvoPara(lim: u64) u64 {
    return lim -| @max(lim / 50, 64 * 1024);
}

/// O menor alvo que se escolhe.
pub const alvo_min: u64 = 100 * 1024;

/// O alvo com que a janela abre: caber no limite; num arquivo que já cabe, a metade dele.
pub fn alvoInicial(tamanho: u64, lim: u64) u64 {
    if (tamanho > lim) return alvoPara(lim);
    return @max(tamanho / 2, @min(alvo_min, tamanho));
}

/// O maior alvo que faz sentido: nunca acima do limite nem do próprio arquivo.
pub fn alvoMax(tamanho: u64, lim: u64) u64 {
    return @max(@min(alvoPara(lim), tamanho), 1);
}

// --- O tipo pelo conteúdo ------------------------------------------------------------------

pub const Tipo = enum {
    jpeg,
    png,
    /// PNG animado: não sabemos diminuir sem perder a animação.
    png_animado,
    bmp,
    webp,
    webp_animado,
    gif,
    video,
    outro,

    pub fn imagem(t: Tipo) bool {
        return switch (t) {
            .jpeg, .png, .bmp, .webp => true,
            else => false,
        };
    }

    /// A janela sabe diminuir este tipo.
    pub fn comprime(t: Tipo) bool {
        return t.imagem() or t == .gif or t == .video;
    }
};

/// Quantos bytes do começo bastam para `tipoDe`.
pub const bytes_do_tipo: usize = 64 * 1024;

pub fn tipoDe(b: []const u8) Tipo {
    if (b.len < 12) return .outro;
    const ini = std.mem.startsWith;
    if (ini(u8, b, "\xFF\xD8\xFF")) return .jpeg;
    if (ini(u8, b, "\x89PNG\r\n\x1a\n")) return if (pngAnimado(b)) .png_animado else .png;
    if (ini(u8, b, "GIF87a") or ini(u8, b, "GIF89a")) return .gif;
    if (ini(u8, b, "RIFF")) {
        if (std.mem.eql(u8, b[8..12], "WEBP"))
            // No VP8X, o bit 1 diz que é animado.
            return if (b.len > 20 and std.mem.eql(u8, b[12..16], "VP8X") and b[20] & 2 != 0) .webp_animado else .webp;
        if (std.mem.eql(u8, b[8..12], "AVI ")) return .video;
        return .outro;
    }
    // "BM" sozinho é pouco: o tamanho do cabeçalho seguinte confirma.
    if (ini(u8, b, "BM") and b.len >= 18) {
        const cab = std.mem.readInt(u32, b[14..18], .little);
        return if (cab >= 12 and cab <= 124) .bmp else .outro;
    }
    if (ini(u8, b, "\x1A\x45\xDF\xA3") or ini(u8, b, "FLV\x01") or ini(u8, b, "\x30\x26\xB2\x75\x8E\x66\xCF\x11") or ini(u8, b, "\x00\x00\x01\xBA")) return .video;
    const caixa = b[4..8];
    if (std.mem.eql(u8, caixa, "ftyp")) {
        // HEIC, AVIF e áudio usam a mesma caixa do MP4.
        for ([_][]const u8{ "heic", "heix", "heif", "hevc", "hevx", "mif1", "msf1", "avif", "avis", "M4A ", "M4B " }) |m| {
            if (std.mem.eql(u8, b[8..12], m)) return .outro;
        }
        return .video;
    }
    for ([_][]const u8{ "moov", "mdat", "wide", "free", "skip" }) |m| if (std.mem.eql(u8, caixa, m)) return .video;
    // MPEG-TS: um 0x47 a cada 188 bytes.
    if (b.len > 188 * 3 and b[0] == 0x47 and b[188] == 0x47 and b[376] == 0x47 and b[564] == 0x47) return .video;
    return .outro;
}

fn pngAnimado(b: []const u8) bool {
    var i: usize = 8;
    while (i + 12 <= b.len) {
        const n = std.mem.readInt(u32, b[i..][0..4], .big);
        const t = b[i + 4 .. i + 8];
        if (std.mem.eql(u8, t, "acTL")) return true;
        if (std.mem.eql(u8, t, "IDAT") or n > b.len - i - 12) return false;
        i += 12 + n;
    }
    return false;
}

// --- O nome --------------------------------------------------------------------------------

/// O nome do anexo com a extensão `ext` (sem ponto): o resto fica igual. Serve de nome de
/// arquivo na nossa pasta, então barras e controles viram "_".
pub fn nomeCom(buf: []u8, nome: []const u8, ext: []const u8) []const u8 {
    const base = if (std.mem.lastIndexOfAny(u8, nome, "/\\")) |i| nome[i + 1 ..] else nome;
    const ponto = std.mem.lastIndexOfScalar(u8, base, '.') orelse base.len;
    var raiz = if (ponto == 0) base else base[0..ponto];
    const cabe = @min(buf.len -| (ext.len + 1), 200);
    if (raiz.len > cabe) {
        var n = cabe;
        // Sem cortar uma letra de vários bytes no meio.
        while (n > 0 and raiz[n] & 0xC0 == 0x80) n -= 1;
        raiz = raiz[0..n];
    }
    if (raiz.len == 0 or std.mem.eql(u8, raiz, ".") or std.mem.eql(u8, raiz, "..")) raiz = "arquivo";
    for (raiz, 0..) |ch, i| buf[i] = if (ch < 0x20 or std.mem.indexOfScalar(u8, "/\\:*?\"<>|", ch) != null) '_' else ch;
    buf[raiz.len] = '.';
    @memcpy(buf[raiz.len + 1 ..][0..ext.len], ext);
    return buf[0 .. raiz.len + 1 + ext.len];
}

// --- Imagem --------------------------------------------------------------------------------

pub const Formato = enum(u8) {
    /// WebP com transparência, JPEG sem.
    automatico,
    jpeg,
    webp,
    png,

    pub fn ext(f: Formato) []const u8 {
        return switch (f) {
            .automatico, .jpeg => "jpg",
            .webp => "webp",
            .png => "png",
        };
    }

    pub fn resolver(f: Formato, alfa: bool) Formato {
        return if (f != .automatico) f else if (alfa) .webp else .jpeg;
    }
};

/// Os lados maiores que a janela oferece (0 = o da imagem).
pub const lados_imagem = [_]u32{ 0, 4096, 2560, 1920, 1280, 800 };
pub const lados_gif = [_]u32{ 0, 800, 640, 480, 320, 200 };

/// O lado menor que ainda tentamos, e a qualidade em que preferimos diminuir a imagem a
/// borrar mais.
pub const lado_piso: u32 = 64;
pub const qualidade_piso: u8 = 55;
pub const qualidade_teto: u8 = 92;
/// O maior lado que o WebP guarda.
pub const lado_webp: u32 = 16383;

/// `w`×`h` com o lado maior em `lado` no máximo (nunca aumenta; 0 = como está).
pub fn caberNoLado(w: u32, h: u32, lado: u32) [2]u32 {
    const m = @max(w, h);
    if (lado == 0 or m <= lado) return .{ @max(w, 1), @max(h, 1) };
    return .{
        @max(1, @as(u32, @intCast((@as(u64, w) * lado + m / 2) / m))),
        @max(1, @as(u32, @intCast((@as(u64, h) * lado + m / 2) / m))),
    };
}

/// A melhor qualidade em `[piso, teto]` que cabe, em poucas tentativas. `tentar(ctx, q)` faz
/// o arquivo e diz se coube (null = parar). null: nem no piso coube, ou parou.
pub fn procurarQualidade(ctx: anytype, comptime tentar: fn (@TypeOf(ctx), u8) ?bool, piso: u8, teto: u8) ?u8 {
    if (tentar(ctx, teto) orelse return null) return teto;
    if (piso >= teto) return null;
    if (!(tentar(ctx, piso) orelse return null)) return null;
    var bom = piso;
    var ruim = teto;
    var n: u8 = 0;
    while (ruim - bom > 3 and n < 4) : (n += 1) {
        const q = bom + (ruim - bom) / 2;
        if (tentar(ctx, q) orelse return null) bom = q else ruim = q;
    }
    return bom;
}

/// Saiu com `bytes` num lado de `lado`: o próximo lado a tentar para `alvo` (a área vai com
/// os bytes, com 5% de folga). null = já está pequena demais.
pub fn proximoLado(lado: u32, bytes: u64, alvo: u64) ?u32 {
    if (lado <= lado_piso) return null;
    const r = @sqrt(@as(f64, @floatFromInt(@max(alvo, 1))) / @as(f64, @floatFromInt(@max(bytes, 1)))) * 0.95;
    const novo: u32 = @intFromFloat(@as(f64, @floatFromInt(lado)) * std.math.clamp(r, 0.2, 0.9));
    return @max(novo, lado_piso);
}

pub fn temAlfa(px: []const u8) bool {
    var i: usize = 3;
    while (i < px.len) : (i += 4) if (px[i] != 255) return true;
    return false;
}

/// O JPEG não tem transparência: a imagem por cima do branco.
pub fn sobreBranco(px: []u8) void {
    var i: usize = 0;
    while (i + 4 <= px.len) : (i += 4) {
        const a: u32 = px[i + 3];
        if (a == 255) continue;
        for (px[i..][0..3]) |*v| v.* = @intCast((@as(u32, v.*) * a + 255 * (255 - a) + 127) / 255);
        px[i + 3] = 255;
    }
}

/// Diminui `src` (RGBA) para `dst` pela média da área que cada pixel cobre, com as cores
/// pesadas pelo alfa (o que é transparente não suja a borda). Uma linha por vez: a memória
/// extra é a de duas linhas, também numa foto de 100 megapixels.
pub fn reduzir(gpa: std.mem.Allocator, src: []const u8, sw: usize, sh: usize, dst: []u8, dw: usize, dh: usize) !void {
    std.debug.assert(dw > 0 and dh > 0 and dw <= sw and dh <= sh and src.len >= sw * sh * 4 and dst.len >= dw * dh * 4);
    if (sw == dw and sh == dh) return @memcpy(dst[0 .. dw * dh * 4], src[0 .. sw * sh * 4]);
    const soma = try gpa.alloc([4]f32, dw);
    defer gpa.free(soma);
    const kx = @as(f64, @floatFromInt(sw)) / @as(f64, @floatFromInt(dw));
    const ky = @as(f64, @floatFromInt(sh)) / @as(f64, @floatFromInt(dh));
    for (0..dh) |y| {
        @memset(soma, @splat(0));
        const y0 = @as(f64, @floatFromInt(y)) * ky;
        const y1 = @min(y0 + ky, @as(f64, @floatFromInt(sh)));
        var sy: usize = @min(@as(usize, @intFromFloat(y0)), sh - 1);
        while (sy < sh and @as(f64, @floatFromInt(sy)) < y1) : (sy += 1) {
            const syf: f64 = @floatFromInt(sy);
            const py: f32 = @floatCast(@min(syf + 1, y1) - @max(syf, y0));
            if (py <= 0) continue;
            const linha = src[sy * sw * 4 ..][0 .. sw * 4];
            for (soma, 0..) |*s, x| {
                const x0 = @as(f64, @floatFromInt(x)) * kx;
                const x1 = @min(x0 + kx, @as(f64, @floatFromInt(sw)));
                var sx: usize = @min(@as(usize, @intFromFloat(x0)), sw - 1);
                while (sx < sw and @as(f64, @floatFromInt(sx)) < x1) : (sx += 1) {
                    const sxf: f64 = @floatFromInt(sx);
                    const p: f32 = @as(f32, @floatCast(@min(sxf + 1, x1) - @max(sxf, x0))) * py;
                    if (p <= 0) continue;
                    const o = linha[sx * 4 ..][0..4];
                    const a = @as(f32, @floatFromInt(o[3])) * p;
                    s[0] += @as(f32, @floatFromInt(o[0])) * a;
                    s[1] += @as(f32, @floatFromInt(o[1])) * a;
                    s[2] += @as(f32, @floatFromInt(o[2])) * a;
                    s[3] += a;
                }
            }
        }
        const area: f32 = @floatCast(@max((y1 - y0) * kx, 1e-6));
        for (soma, 0..) |s, x| {
            const o = dst[(y * dw + x) * 4 ..][0..4];
            if (s[3] <= 0) {
                o.* = .{ 0, 0, 0, 0 };
                continue;
            }
            for (0..3) |k| o[k] = @intFromFloat(std.math.clamp(@round(s[k] / s[3]), 0, 255));
            o[3] = @intFromFloat(std.math.clamp(@round(s[3] / area), 0, 255));
        }
    }
}

// --- Vídeo ---------------------------------------------------------------------------------

pub const InfoVideo = struct {
    /// Como se vê (girado e com o pixel quadrado).
    w: u32 = 0,
    h: u32 = 0,
    fps: f32 = 0,
    dur_ms: u64 = 0,
    audio: bool = false,
};

/// Os lados menores ("1080p") que a janela oferece (0 = automática).
pub const lados_video = [_]u16{ 0, 1080, 720, 480, 360 };
pub const quadros_video = [_]u8{ 0, 60, 30, 24, 15 };

pub const OpVideo = struct {
    alvo: u64,
    /// O lado menor (720 = "720p"); 0 = escolhido pela taxa.
    lado: u16 = 0,
    /// Quadros por segundo; 0 = escolhido.
    fps: u8 = 0,
    ini_ms: u64 = 0,
    /// 0 = até o fim.
    fim_ms: u64 = 0,
    som: bool = true,
};

pub const PlanoVideo = struct {
    w: u32,
    h: u32,
    /// 0 = os do original.
    fps: f32 = 0,
    video_bps: u32,
    audio_bps: u32,
    ini_ms: u64,
    dur_ms: u64,
    estimado: u64,
};

pub const Conta = union(enum) {
    ok: PlanoVideo,
    /// Nem na pior qualidade cabe: quantos segundos caberiam.
    longo: u32,
    /// Sem vídeo ou sem duração.
    nada,
};

/// Menos que isto, o vídeo vira borrão.
const video_min_bps: u64 = 60_000;
const audio_min_bps: u64 = 48_000;
/// O pedaço mais curto que se corta.
pub const corte_min_ms: u64 = 500;

/// Onde o corte começa e quanto dura, dentro do vídeo.
pub fn trecho(dur_ms: u64, op: OpVideo) [2]u64 {
    const fim = if (op.fim_ms == 0 or op.fim_ms > dur_ms) dur_ms else op.fim_ms;
    const ini = @min(op.ini_ms, fim -| @min(corte_min_ms, dur_ms));
    return .{ ini, fim - ini };
}

fn par(v: f64) u32 {
    const n: u32 = @intFromFloat(std.math.clamp(@round(v / 2), 1, 4096));
    return n * 2;
}

fn noLadoMenor(info: InfoVideo, lado: u32) [2]u32 {
    const menor = @min(info.w, info.h);
    const maior = @max(info.w, info.h);
    var k: f64 = @min(1.0, @as(f64, @floatFromInt(lado)) / @as(f64, @floatFromInt(@max(menor, 1))));
    // O H.264 comum para em 4096 de lado.
    k = @min(k, 4096.0 / @as(f64, @floatFromInt(@max(maior, 1))));
    return .{ par(@as(f64, @floatFromInt(info.w)) * k), par(@as(f64, @floatFromInt(info.h)) * k) };
}

/// A taxa e a resolução para o pedaço escolhido caber em `op.alvo`. `tamanho`: o arquivo
/// original (nunca gastamos mais bits por segundo que ele). `fator`: abaixo de 1 nas
/// tentativas depois de uma que passou.
pub fn planejar(info: InfoVideo, tamanho: u64, op: OpVideo, fator: f64) Conta {
    if (info.w == 0 or info.h == 0 or info.dur_ms == 0) return .nada;
    const t = trecho(info.dur_ms, op);
    const dur_s = @as(f64, @floatFromInt(@max(t[1], 1))) / 1000;
    // 4% para o contêiner e a variação do codificador.
    const bits = @as(f64, @floatFromInt(op.alvo)) * 8 * 0.96 * std.math.clamp(fator, 0.05, 1);
    const total = bits / dur_s;
    const com_som = op.som and info.audio;
    const audio: f64 = if (!com_som) 0 else if (total >= 1_500_000) 128_000 else if (total >= 600_000) 96_000 else if (total >= 250_000) 64_000 else audio_min_bps;
    if (total < @as(f64, @floatFromInt(video_min_bps)) + audio) {
        const min_bps = video_min_bps + if (com_som) audio_min_bps else 0;
        return .{ .longo = @intFromFloat(std.math.clamp(bits / @as(f64, @floatFromInt(min_bps)), 0, 4_000_000)) };
    }
    const orig_bps = @as(f64, @floatFromInt(tamanho)) * 8000 / @as(f64, @floatFromInt(info.dur_ms));
    var video = @max(@min(total - audio, orig_bps), @as(f64, @floatFromInt(video_min_bps)));

    const fps_orig: f64 = if (info.fps >= 1 and info.fps <= 1000) info.fps else 0;
    var fps: f64 = 0;
    if (op.fps != 0) {
        if (fps_orig == 0 or fps_orig > @as(f64, @floatFromInt(op.fps)) + 0.5) fps = @floatFromInt(op.fps);
    } else if (fps_orig == 0) {
        fps = 30;
    } else if (fps_orig > 61) {
        fps = if (video < 4_000_000) 30 else 60;
    } else if (fps_orig > 32 and video < 4_000_000) fps = 30;
    const fps_sai = if (fps > 0) fps else fps_orig;

    const menor = @min(info.w, info.h);
    const dims = if (op.lado != 0) noLadoMenor(info, op.lado) else blk: {
        // A maior em que cada pixel ainda recebe bits que bastem.
        for ([_]u32{ menor, 1440, 1080, 720, 480, 360 }) |lado| {
            if (lado > menor) continue;
            const dm = noLadoMenor(info, lado);
            const por_s = @as(f64, @floatFromInt(@as(u64, dm[0]) * dm[1])) * fps_sai;
            if (video / por_s >= 0.05) break :blk dm;
        }
        break :blk noLadoMenor(info, 240);
    };
    // Bits que não melhorariam nada que se veja.
    video = @min(video, @max(@as(f64, @floatFromInt(@as(u64, dims[0]) * dims[1])) * fps_sai * 0.25, @as(f64, @floatFromInt(video_min_bps))));
    video = @min(video, 80_000_000);
    return .{ .ok = .{
        .w = dims[0],
        .h = dims[1],
        .fps = @floatCast(fps),
        .video_bps = @intFromFloat(video),
        .audio_bps = @intFromFloat(audio),
        .ini_ms = t[0],
        .dur_ms = t[1],
        .estimado = @min(op.alvo, @as(u64, @intFromFloat((video + audio) * dur_s / 8 * 1.01)) + 16 * 1024),
    } };
}

/// Na ordem em que tentamos: os de programa primeiro (saem iguais em qualquer máquina),
/// depois o do Windows e os das placas de vídeo.
pub const Codificador = enum { libx264, libopenh264, h264_mf, h264_nvenc, h264_qsv, h264_amf };

/// Os codificadores H.264 na resposta de `ffmpeg -encoders`.
pub fn lerCodificadores(texto: []const u8) std.EnumSet(Codificador) {
    var out: std.EnumSet(Codificador) = .empty;
    var linhas = std.mem.tokenizeAny(u8, texto, "\r\n");
    while (linhas.next()) |l| {
        var p = std.mem.tokenizeScalar(u8, l, ' ');
        const marcas = p.next() orelse continue;
        if (marcas[0] != 'V') continue;
        if (std.meta.stringToEnum(Codificador, p.next() orelse continue)) |x| out.insert(x);
    }
    return out;
}

/// Os contêineres que o FFmpeg pode abrir: sem as listas (HLS, concat, DASH), que leem
/// outros arquivos e endereços a partir de um texto.
pub const formatos_aceitos = "mov,mp4,m4a,3gp,3g2,mj2,matroska,webm,avi,mpegts,mpeg,flv,asf";

const Args = struct {
    ar: std.mem.Allocator,
    l: std.ArrayList([:0]const u8) = .empty,

    fn por(a: *Args, itens: []const []const u8) !void {
        for (itens) |i| try a.l.append(a.ar, try a.ar.dupeSentinel(u8, i, 0));
    }
    fn fmt(a: *Args, comptime f: []const u8, v: anytype) !void {
        try a.l.append(a.ar, try std.fmt.allocPrintSentinel(a.ar, f, v, 0));
    }
};

/// O começo de todo comando: calado, sem teclado, com teto de memória por pedido, só
/// arquivos do disco e só os contêineres da lista.
fn comeco(a: *Args, exe: []const u8, log: []const u8) !void {
    try a.por(&.{ exe, "-hide_banner", "-nostdin", "-loglevel", log, "-max_alloc", "536870912" });
}

fn entrada(a: *Args, path: []const u8) !void {
    try a.por(&.{ "-protocol_whitelist", "file", "-format_whitelist", formatos_aceitos, "-i" });
    try a.fmt("file:{s}", .{path});
}

fn segundos(a: *Args, ms: u64) !void {
    try a.fmt("{d}.{d:0>3}", .{ ms / 1000, ms % 1000 });
}

pub fn argsCodificadores(ar: std.mem.Allocator, exe: []const u8) ![]const [:0]const u8 {
    var a: Args = .{ .ar = ar };
    try a.por(&.{ exe, "-hide_banner", "-nostdin", "-encoders" });
    return a.l.items;
}

/// Só abre e descreve (sai com erro, por não ter saída: é o esperado).
pub fn argsInfo(ar: std.mem.Allocator, exe: []const u8, path: []const u8) ![]const [:0]const u8 {
    var a: Args = .{ .ar = ar };
    try comeco(&a, exe, "info");
    try entrada(&a, path);
    return a.l.items;
}

/// Passa pelos pacotes sem decodificar: a duração de uma gravação que não a guarda.
pub fn argsDuracao(ar: std.mem.Allocator, exe: []const u8, path: []const u8) ![]const [:0]const u8 {
    var a: Args = .{ .ar = ar };
    try comeco(&a, exe, "error");
    try entrada(&a, path);
    try a.por(&.{ "-map", "0:V:0", "-c", "copy", "-progress", "pipe:1", "-nostats", "-f", "null", "-" });
    return a.l.items;
}

/// Um quadro em RGBA `w`×`h` na saída padrão.
pub fn argsQuadro(ar: std.mem.Allocator, exe: []const u8, path: []const u8, em_ms: u64, w: u32, h: u32) ![]const [:0]const u8 {
    var a: Args = .{ .ar = ar };
    try comeco(&a, exe, "error");
    try a.por(&.{"-ss"});
    try segundos(&a, em_ms);
    try entrada(&a, path);
    try a.por(&.{ "-map", "0:V:0", "-frames:v", "1", "-vf" });
    try a.fmt("scale={d}:{d}", .{ w, h });
    try a.por(&.{ "-f", "rawvideo", "-pix_fmt", "rgba", "pipe:1" });
    return a.l.items;
}

/// A conversão: H.264 e AAC num MP4 que começa a tocar antes de baixar inteiro, sem
/// metadados, capítulos nem legendas. Para de gravar em `teto` bytes (quem chama confere o
/// tamanho e tenta de novo com menos).
pub fn argsVideo(ar: std.mem.Allocator, exe: []const u8, path: []const u8, saida: []const u8, p: PlanoVideo, cod: Codificador, threads: u32, teto: u64) ![]const [:0]const u8 {
    var a: Args = .{ .ar = ar };
    try comeco(&a, exe, "error");
    try a.por(&.{"-y"});
    if (p.ini_ms > 0) {
        try a.por(&.{"-ss"});
        try segundos(&a, p.ini_ms);
    }
    try entrada(&a, path);
    try a.por(&.{"-t"});
    try segundos(&a, p.dur_ms);
    try a.por(&.{ "-map", "0:V:0" });
    if (p.audio_bps > 0) try a.por(&.{ "-map", "0:a:0?" });
    try a.por(&.{ "-sn", "-dn", "-map_metadata", "-1", "-map_chapters", "-1", "-vf" });
    if (p.fps > 0)
        try a.fmt("fps={d:.3},scale={d}:{d}:flags=bicubic,setsar=1", .{ p.fps, p.w, p.h })
    else
        try a.fmt("scale={d}:{d}:flags=bicubic,setsar=1", .{ p.w, p.h });
    try a.por(&.{ "-c:v", @tagName(cod), "-b:v" });
    try a.fmt("{d}", .{p.video_bps});
    switch (cod) {
        .libx264 => {
            try a.por(&.{ "-preset", "fast", "-maxrate" });
            try a.fmt("{d}", .{@as(u64, p.video_bps) * 3 / 2});
            try a.por(&.{"-bufsize"});
            try a.fmt("{d}", .{@as(u64, p.video_bps) * 2});
        },
        .libopenh264 => try a.por(&.{ "-rc_mode", "bitrate" }),
        else => {},
    }
    try a.por(&.{ "-pix_fmt", if (cod == .h264_qsv) "nv12" else "yuv420p", "-threads" });
    try a.fmt("{d}", .{threads});
    if (p.audio_bps > 0) {
        try a.por(&.{ "-c:a", "aac", "-ac", "2", "-b:a" });
        try a.fmt("{d}", .{p.audio_bps});
    }
    try a.por(&.{ "-max_muxing_queue_size", "4096", "-movflags", "+faststart", "-fs" });
    try a.fmt("{d}", .{teto});
    try a.por(&.{ "-progress", "pipe:1", "-nostats", "-f", "mp4" });
    try a.fmt("file:{s}", .{saida});
    return a.l.items;
}

/// Mais que isto não é um vídeo de verdade (100 horas).
const dur_max_ms: u64 = 100 * 3600 * 1000;

/// O que `ffmpeg -i` escreveu sobre o arquivo.
pub fn lerInfo(texto: []const u8) InfoVideo {
    var out: InfoVideo = .{};
    var achou = false;
    var girar = false;
    var linhas = std.mem.tokenizeAny(u8, texto, "\r\n");
    while (linhas.next()) |crua| {
        const l = std.mem.trim(u8, crua, " \t");
        if (std.mem.startsWith(u8, l, "Duration: ")) {
            if (out.dur_ms == 0) out.dur_ms = lerRelogio(l["Duration: ".len..]) orelse 0;
        } else if (std.mem.startsWith(u8, l, "Stream #0:")) {
            if (std.mem.indexOf(u8, l, ": Audio: ") != null) {
                out.audio = true;
            } else if (std.mem.indexOf(u8, l, ": Video: ")) |i| {
                // A capa de um disco também é "vídeo".
                if (achou or std.mem.indexOf(u8, l, "(attached pic)") != null) continue;
                achou = lerFluxo(l[i + ": Video: ".len ..], &out);
            }
        } else if (achou and std.mem.startsWith(u8, l, "displaymatrix: rotation of ")) {
            const g = std.fmt.parseFloat(f32, primeiro(l["displaymatrix: rotation of ".len..])) catch 0;
            girar = @abs(@abs(g) - 90) < 45 or @abs(@abs(g) - 270) < 45;
        }
    }
    if (girar) std.mem.swap(u32, &out.w, &out.h);
    return out;
}

fn primeiro(s: []const u8) []const u8 {
    return s[0 .. std.mem.indexOfAny(u8, s, " ,)]") orelse s.len];
}

/// "00:01:02.35" em milissegundos.
fn lerRelogio(s: []const u8) ?u64 {
    var p = std.mem.splitScalar(u8, primeiro(s), ':');
    const h = std.fmt.parseInt(u32, p.next() orelse return null, 10) catch return null;
    const m = std.fmt.parseInt(u32, p.next() orelse return null, 10) catch return null;
    const seg = std.fmt.parseFloat(f64, p.next() orelse return null) catch return null;
    if (h > 1000 or m > 59 or !(seg >= 0 and seg < 61)) return null;
    return @min((@as(u64, h) * 60 + m) * 60_000 + @as(u64, @intFromFloat(seg * 1000)), dur_max_ms);
}

/// "h264 (High) (avc1 / 0x31637661), yuv420p, 1920x1080 [SAR 1:1 DAR 16:9], 30 fps, …"
fn lerFluxo(s: []const u8, out: *InfoVideo) bool {
    var tbr: f32 = 0;
    var partes = std.mem.splitSequence(u8, s, ", ");
    while (partes.next()) |p| {
        if (out.w == 0) if (std.mem.indexOfScalar(u8, primeiro(p), 'x')) |x| {
            const wh = primeiro(p);
            const w = std.fmt.parseInt(u32, wh[0..x], 10) catch continue;
            const h = std.fmt.parseInt(u32, wh[x + 1 ..], 10) catch continue;
            if (w == 0 or h == 0 or w > 32768 or h > 32768) continue;
            out.w = w;
            out.h = h;
            if (std.mem.indexOf(u8, p, "SAR ")) |i| {
                const sar = primeiro(p[i + 4 ..]);
                const dp = std.mem.indexOfScalar(u8, sar, ':') orelse continue;
                const a = std.fmt.parseInt(u32, sar[0..dp], 10) catch continue;
                const b = std.fmt.parseInt(u32, sar[dp + 1 ..], 10) catch continue;
                if (a == 0 or b == 0 or a > b * 8 or b > a * 8) continue;
                out.w = @intCast(std.math.clamp(@as(u64, w) * a / b, 1, 32768));
            }
            continue;
        };
        if (numeroDe(p, " fps")) |v| out.fps = v;
        if (numeroDe(p, " tbr")) |v| tbr = v;
    }
    if (out.fps == 0 and tbr <= 120) out.fps = tbr;
    return out.w != 0;
}

fn numeroDe(p: []const u8, comptime unidade: []const u8) ?f32 {
    const i = std.mem.indexOf(u8, p, unidade) orelse return null;
    const v = std.fmt.parseFloat(f32, std.mem.trim(u8, p[0..i], " ")) catch return null;
    return if (v > 0 and v <= 1000) v else null;
}

/// O andamento que o FFmpeg escreve (`-progress pipe:1`), aos pedaços.
pub const Andamento = struct {
    linha: [96]u8 = undefined,
    n: usize = 0,
    /// Até onde do vídeo que sai (ms).
    ms: u64 = 0,
    acabou: bool = false,

    pub fn comer(a: *Andamento, dados: []const u8) void {
        for (dados) |ch| {
            if (ch == '\n') {
                a.lida(std.mem.trim(u8, a.linha[0..@min(a.n, a.linha.len)], " \r"));
                a.n = 0;
            } else {
                if (a.n < a.linha.len) a.linha[a.n] = ch;
                a.n +|= 1;
            }
        }
    }

    fn lida(a: *Andamento, l: []const u8) void {
        if (std.mem.startsWith(u8, l, "out_time_us=")) {
            const us = std.fmt.parseInt(i64, l["out_time_us=".len..], 10) catch return;
            if (us > 0) a.ms = @max(a.ms, @min(@as(u64, @intCast(us)) / 1000, dur_max_ms));
        } else if (std.mem.eql(u8, l, "progress=end")) a.acabou = true;
    }
};

/// Saiu com `bytes` (passou de `alvo`) com `fator`: o próximo.
pub fn proximoFator(fator: f64, bytes: u64, alvo: u64) f64 {
    const r = @as(f64, @floatFromInt(alvo)) / @as(f64, @floatFromInt(@max(bytes, 1)));
    return fator * std.math.clamp(r * 0.95, 0.4, 0.92);
}

// --- Testes --------------------------------------------------------------------------------

const t_ = std.testing;

test "comprimir: o limite por Nitro e por impulso, e vale o maior" {
    try t_.expectEqual(20 * MiB, limite(0, null));
    try t_.expectEqual(50 * MiB, limite(3, null));
    try t_.expectEqual(50 * MiB, limite(1, null));
    try t_.expectEqual(500 * MiB, limite(2, null));
    try t_.expectEqual(20 * MiB, limite(0, 0));
    try t_.expectEqual(20 * MiB, limite(0, 1));
    try t_.expectEqual(50 * MiB, limite(0, 2));
    try t_.expectEqual(100 * MiB, limite(0, 3));
    try t_.expectEqual(100 * MiB, limite(3, 3));
    try t_.expectEqual(500 * MiB, limite(2, 3));
    // Número desconhecido: o menor.
    try t_.expectEqual(20 * MiB, limite(9, 200));
}

test "comprimir: o alvo tem folga e nunca passa do limite nem do arquivo" {
    for ([_]u64{ 20 * MiB, 50 * MiB, 100 * MiB, 500 * MiB }) |l| {
        try t_.expect(alvoPara(l) < l and alvoPara(l) > l * 97 / 100);
        try t_.expectEqual(alvoPara(l), alvoInicial(l + 1, l));
        try t_.expectEqual(alvoPara(l), alvoMax(l * 3, l));
    }
    try t_.expectEqual(3 * MiB, alvoInicial(6 * MiB, 20 * MiB));
    try t_.expectEqual(6 * MiB, alvoMax(6 * MiB, 20 * MiB));
    try t_.expectEqual(@as(u64, 500), alvoInicial(500, 20 * MiB));
}

test "comprimir: o tipo sai do conteúdo" {
    const z: [600]u8 = @splat(0);
    try t_.expectEqual(Tipo.jpeg, tipoDe("\xFF\xD8\xFF\xE0" ++ z[0..20].*));
    try t_.expectEqual(Tipo.gif, tipoDe("GIF89a" ++ z[0..20].*));
    try t_.expectEqual(Tipo.webp, tipoDe("RIFF\x00\x00\x00\x00WEBPVP8 " ++ z[0..20].*));
    try t_.expectEqual(Tipo.webp_animado, tipoDe("RIFF\x00\x00\x00\x00WEBPVP8X\x0A\x00\x00\x00\x02" ++ z[0..20].*));
    try t_.expectEqual(Tipo.video, tipoDe("\x00\x00\x00\x20ftypisom" ++ z[0..20].*));
    try t_.expectEqual(Tipo.outro, tipoDe("\x00\x00\x00\x20ftypheic" ++ z[0..20].*));
    try t_.expectEqual(Tipo.video, tipoDe("\x1A\x45\xDF\xA3" ++ z[0..20].*));
    try t_.expectEqual(Tipo.bmp, tipoDe("BM" ++ z[0..12].* ++ "\x28\x00\x00\x00" ++ z[0..8].*));
    try t_.expectEqual(Tipo.outro, tipoDe("BMW é um carro, não uma imagem"));
    try t_.expectEqual(Tipo.outro, tipoDe("#EXTM3U\nhttp://x/a.ts\n"));
    try t_.expectEqual(Tipo.outro, tipoDe("ffconcat version 1.0\nfile /etc/passwd\n"));
    const png = "\x89PNG\r\n\x1a\n" ++ "\x00\x00\x00\x0DIHDR" ++ z[0..17].*;
    try t_.expectEqual(Tipo.png, tipoDe(png ++ "\x00\x00\x00\x00IDAT\x00\x00\x00\x00"));
    try t_.expectEqual(Tipo.png_animado, tipoDe(png ++ "\x00\x00\x00\x08acTL" ++ z[0..12].*));
    // Um tamanho de bloco mentiroso não lê fora.
    try t_.expectEqual(Tipo.png, tipoDe("\x89PNG\r\n\x1a\n" ++ "\xFF\xFF\xFF\xFFabcd\x00\x00\x00\x00"));
    try t_.expectEqual(Tipo.outro, tipoDe("oi"));
}

test "comprimir: o nome fica, só a extensão muda" {
    var b: [256]u8 = undefined;
    try t_.expectEqualStrings("férias 2026.jpg", nomeCom(&b, "férias 2026.png", "jpg"));
    try t_.expectEqualStrings("a.b.mp4", nomeCom(&b, "/tmp/x/a.b.mkv", "mp4"));
    try t_.expectEqualStrings("sem extensão.mp4", nomeCom(&b, "sem extensão", "mp4"));
    try t_.expectEqualStrings(".oculto.png", nomeCom(&b, ".oculto", "png"));
    try t_.expectEqualStrings("-i.mp4", nomeCom(&b, "-i.mov", "mp4"));
    try t_.expectEqualStrings("a_b_.mp4", nomeCom(&b, "a:b\n.mov", "mp4"));
    try t_.expectEqualStrings("arquivo.mp4", nomeCom(&b, "", "mp4"));
    try t_.expectEqualStrings("arquivo.mp4", nomeCom(&b, "...mov", "mp4"));
    // Longo: corta entre letras.
    var muito: [304]u8 = undefined;
    for (0..150) |i| muito[i * 2 ..][0..2].* = "é".*;
    muito[300..].* = ".mov".*;
    const longo = nomeCom(&b, &muito, "mp4");
    try t_.expect(longo.len <= 204 and std.unicode.utf8ValidateSlice(longo));
}

test "comprimir: a procura da qualidade acha a maior que cabe" {
    const F = struct {
        max: u8,
        n: u8 = 0,
        fn f(s: *@This(), q: u8) ?bool {
            s.n += 1;
            return q <= s.max;
        }
    };
    var a: F = .{ .max = 100 };
    try t_.expectEqual(@as(?u8, 92), procurarQualidade(&a, F.f, 55, 92));
    try t_.expectEqual(@as(u8, 1), a.n);
    var b: F = .{ .max = 70 };
    const q = procurarQualidade(&b, F.f, 55, 92).?;
    try t_.expect(q <= 70 and q >= 66 and b.n <= 6);
    var nada: F = .{ .max = 10 };
    try t_.expectEqual(@as(?u8, null), procurarQualidade(&nada, F.f, 55, 92));
    try t_.expectEqual([2]u32{ 1920, 1080 }, caberNoLado(3840, 2160, 1920));
    try t_.expectEqual([2]u32{ 100, 50 }, caberNoLado(100, 50, 1920));
    try t_.expectEqual([2]u32{ 1, 800 }, caberNoLado(1, 100_000, 800));
    try t_.expect(proximoLado(4000, 40 * MiB, 10 * MiB).? < 2000);
    try t_.expectEqual(@as(?u32, null), proximoLado(lado_piso, 100, 10));
}

test "comprimir: reduzir pesa as cores pelo alfa e guarda a média" {
    // Vermelho opaco ao lado de verde transparente: sai vermelho pela metade.
    const src = [_]u8{ 255, 0, 0, 255, 0, 255, 0, 0 };
    var dst: [4]u8 = undefined;
    try reduzir(t_.allocator, &src, 2, 1, &dst, 1, 1);
    try t_.expectEqualSlices(u8, &.{ 255, 0, 0, 128 }, &dst);
    // Uma cor lisa continua lisa numa razão quebrada.
    var liso: [7 * 5 * 4]u8 = undefined;
    for (0..35) |i| liso[i * 4 ..][0..4].* = .{ 10, 200, 90, 255 };
    var out: [3 * 2 * 4]u8 = undefined;
    try reduzir(t_.allocator, &liso, 7, 5, &out, 3, 2);
    for (0..6) |i| try t_.expectEqualSlices(u8, &.{ 10, 200, 90, 255 }, out[i * 4 ..][0..4]);
    try t_.expect(!temAlfa(&out));
    var meio = [_]u8{ 0, 0, 0, 0 };
    try t_.expect(temAlfa(&meio));
    sobreBranco(&meio);
    try t_.expectEqualSlices(u8, &.{ 255, 255, 255, 255 }, &meio);
}

test "comprimir: a taxa do vídeo cabe no alvo e a resolução desce com ela" {
    const info: InfoVideo = .{ .w = 1920, .h = 1080, .fps = 60, .dur_ms = 60_000, .audio = true };
    const alvo = alvoPara(20 * MiB);
    const p = planejar(info, 200 * MiB, .{ .alvo = alvo }, 1).ok;
    try t_.expect((@as(u64, p.video_bps) + p.audio_bps) * 60 / 8 <= alvo);
    try t_.expect(p.estimado <= alvo and p.w % 2 == 0 and p.h % 2 == 0 and p.h < 1080 and p.fps == 30);
    // Mais curto: fica maior.
    const curto = planejar(info, 200 * MiB, .{ .alvo = alvo, .ini_ms = 10_000, .fim_ms = 15_000 }, 1).ok;
    try t_.expectEqual(@as(u32, 1080), curto.h);
    try t_.expectEqual(@as(u64, 5000), curto.dur_ms);
    try t_.expectEqual(@as(u64, 10_000), curto.ini_ms);
    // Sem som, a taxa dele vai para a imagem.
    try t_.expectEqual(@as(u32, 0), planejar(info, 200 * MiB, .{ .alvo = alvo, .som = false }, 1).ok.audio_bps);
    // Longo demais: diz quanto cabe, e esse tanto cabe mesmo.
    var filme = info;
    filme.dur_ms = 10 * 3600 * 1000;
    const cabem = planejar(filme, 9000 * MiB, .{ .alvo = alvo }, 1).longo;
    try t_.expect(cabem > 600 and planejar(filme, 9000 * MiB, .{ .alvo = alvo, .fim_ms = @as(u64, cabem) * 1000 - 1000 }, 1) == .ok);
    // De pé: o lado menor é a largura. Nunca aumenta.
    const pe = planejar(.{ .w = 1080, .h = 1920, .fps = 30, .dur_ms = 5000 }, 90 * MiB, .{ .alvo = alvo, .lado = 720 }, 1).ok;
    try t_.expectEqual([2]u32{ 720, 1280 }, .{ pe.w, pe.h });
    const pequeno = planejar(.{ .w = 320, .h = 241, .fps = 30, .dur_ms = 5000 }, 90 * MiB, .{ .alvo = alvo, .lado = 1080 }, 1).ok;
    try t_.expect(pequeno.w == 320 and pequeno.h <= 242);
    try t_.expect(planejar(.{}, 1, .{ .alvo = alvo }, 1) == .nada);
    try t_.expect(proximoFator(1, 22 * MiB, 20 * MiB) < 0.92);
}

test "comprimir: os argumentos do FFmpeg são uma lista, sem rede nem listas de arquivos" {
    var arena = std.heap.ArenaAllocator.init(t_.allocator);
    defer arena.deinit();
    const p: PlanoVideo = .{ .w = 1280, .h = 720, .fps = 30, .video_bps = 1_000_000, .audio_bps = 96_000, .ini_ms = 1500, .dur_ms = 20_050, .estimado = 0 };
    const a = try argsVideo(arena.allocator(), "/usr/bin/ffmpeg", "/tmp/-i $(rm -rf ~).mov", "/tmp/s/-y.mp4", p, .libx264, 4, 123);
    const Em = struct {
        fn f(l: []const [:0]const u8, x: []const u8) ?usize {
            for (l, 0..) |i, k| if (std.mem.eql(u8, i, x)) return k;
            return null;
        }
    };
    const i = Em.f(a, "-i").?;
    try t_.expectEqualStrings("file:/tmp/-i $(rm -rf ~).mov", a[i + 1]);
    try t_.expect(Em.f(a, "-protocol_whitelist").? < i and Em.f(a, "-format_whitelist").? < i);
    try t_.expectEqualStrings("file", a[Em.f(a, "-protocol_whitelist").? + 1]);
    for ([_][]const u8{ "hls", "concat", "dash", "http" }) |x| try t_.expect(std.mem.indexOf(u8, formatos_aceitos, x) == null);
    try t_.expectEqualStrings("1.500", a[Em.f(a, "-ss").? + 1]);
    try t_.expectEqualStrings("20.050", a[Em.f(a, "-t").? + 1]);
    try t_.expectEqualStrings("-1", a[Em.f(a, "-map_metadata").? + 1]);
    try t_.expectEqualStrings("+faststart", a[Em.f(a, "-movflags").? + 1]);
    try t_.expectEqualStrings("file:/tmp/s/-y.mp4", a[a.len - 1]);
}

test "comprimir: lê o que o FFmpeg diz do arquivo" {
    const texto =
        \\Input #0, mov,mp4,m4a,3gp,3g2,mj2, from 'file:a.mov':
        \\  Duration: 00:01:02.35, start: 0.000000, bitrate: 1205 kb/s
        \\  Stream #0:0[0x1](und): Video: h264 (High) (avc1 / 0x31637661), yuv420p(tv, bt709, progressive), 1920x1080 [SAR 1:1 DAR 16:9], 4000 kb/s, 29.97 fps, 30 tbr, 15360 tbn (default)
        \\      Side data:
        \\        displaymatrix: rotation of -90.00 degrees
        \\  Stream #0:1[0x2](und): Audio: aac (LC) (mp4a / 0x6134706D), 44100 Hz, stereo, fltp, 128 kb/s (default)
        \\At least one output file must be specified
    ;
    const v = lerInfo(texto);
    try t_.expectEqual([2]u32{ 1080, 1920 }, .{ v.w, v.h });
    try t_.expectEqual(@as(u64, 62_350), v.dur_ms);
    try t_.expect(v.audio and @abs(v.fps - 29.97) < 0.01);
    // Gravação sem duração nem fps, e um pixel que não é quadrado.
    const g = lerInfo("  Duration: N/A, start: 0\n  Stream #0:0: Video: vp8, yuv420p, 720x576 [SAR 16:15 DAR 4:3], 1k tbr, 1k tbn\n");
    try t_.expectEqual(@as(u64, 0), g.dur_ms);
    try t_.expectEqual(@as(u32, 768), g.w);
    try t_.expectEqual(@as(f32, 0), g.fps);
    // A capa não é vídeo; números absurdos não entram.
    try t_.expectEqual(@as(u32, 0), lerInfo("Stream #0:1: Video: mjpeg, yuvj420p, 500x500, 90k tbr (attached pic)").w);
    try t_.expectEqual(@as(u32, 0), lerInfo("Stream #0:0: Video: h264, 99999999x99999999, 1 fps").w);
    try t_.expectEqual(@as(u64, 0), lerInfo("Duration: 99999:99:99.99").dur_ms);
    const e = lerCodificadores(" V....D libx264              libx264 H.264\n V..... h264_mf  x\n A....D aac  AAC\n V..... = Video\n");
    try t_.expect(e.contains(.libx264) and e.contains(.h264_mf) and !e.contains(.libopenh264));
    var an: Andamento = .{};
    an.comer("frame=1\nout_time_us=N/A\nout_time_us=15");
    an.comer("00000\nprogress=continue\n");
    try t_.expect(an.ms == 1500 and !an.acabou);
    const longa: [300]u8 = @splat('x');
    an.comer(&longa);
    an.comer("\nout_time_us=-5\nprogress=end\n");
    try t_.expect(an.ms == 1500 and an.acabou);
}
