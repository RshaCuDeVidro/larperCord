//! Os "pods" do SPA (o formato binário com que o PipeWire negocia), sem a libspa: no C eles
//! saem de macros e funções inline dos cabeçalhos, que não existem na biblioteca carregada
//! na hora. Aqui, só o que a captura da tela e do som usa: escrever os formatos que
//! aceitamos (vídeo BGRx/RGBx/BGRA/RGBA de qualquer tamanho; áudio S16 48 kHz estéreo), os
//! buffers em memória comum (sem DMA-BUF) com o recorte, e ler o formato que o outro lado
//! escolheu. Os números são os de spa/param/*.h e spa/utils/type.h (PipeWire 1.x), e os
//! testes comparam byte a byte com o que o spa_pod_builder de verdade escreve.
//!
//! Um pod: tamanho (u32, sem o cabeçalho) e tipo (u32), o corpo, e enchimento até 8 bytes.
const std = @import("std");
const tela_formato = @import("tela_formato.zig");

pub const tipo = struct {
    pub const id: u32 = 3;
    pub const int: u32 = 4;
    pub const long: u32 = 5;
    pub const rect: u32 = 10;
    pub const frac: u32 = 11;
    pub const array: u32 = 13;
    pub const objeto: u32 = 15;
    pub const escolha: u32 = 19;
    pub const obj_formato: u32 = 0x40003;
    pub const obj_buffers: u32 = 0x40004;
    pub const obj_meta: u32 = 0x40005;
};

pub const param = struct {
    pub const enum_format: u32 = 3;
    pub const format: u32 = 4;
    pub const buffers: u32 = 5;
    pub const meta: u32 = 6;
};

pub const chave = struct {
    pub const media_type: u32 = 1;
    pub const media_subtype: u32 = 2;
    pub const video_format: u32 = 0x20001;
    pub const video_modifier: u32 = 0x20002;
    pub const video_size: u32 = 0x20003;
    pub const video_framerate: u32 = 0x20004;
    pub const video_max_framerate: u32 = 0x20005;
    pub const audio_format: u32 = 0x10001;
    pub const audio_rate: u32 = 0x10003;
    pub const audio_channels: u32 = 0x10004;
    pub const audio_position: u32 = 0x10005;
    pub const buffers_buffers: u32 = 1;
    pub const buffers_blocks: u32 = 2;
    pub const buffers_size: u32 = 3;
    pub const buffers_stride: u32 = 4;
    pub const buffers_data_type: u32 = 6;
    pub const meta_type: u32 = 1;
    pub const meta_size: u32 = 2;
};

pub const media_audio: u32 = 1;
pub const media_video: u32 = 2;
pub const subtype_raw: u32 = 1;
pub const escolha_range: u32 = 1;
pub const escolha_enum: u32 = 3;
pub const escolha_flags: u32 = 4;

/// SPA_VIDEO_FORMAT_*.
pub const video = struct {
    pub const rgbx: u32 = 7;
    pub const bgrx: u32 = 8;
    pub const rgba: u32 = 11;
    pub const bgra: u32 = 12;
};
pub const audio_s16le: u32 = 0x103;
pub const canal_fl: u32 = 3;
pub const canal_fr: u32 = 4;
/// SPA_DATA_MemPtr e SPA_DATA_MemFd (o DMA-BUF, 3, fica de fora).
pub const dado_memptr: u32 = 1;
pub const dado_memfd: u32 = 2;
/// SPA_META_VideoCrop e o tamanho da spa_meta_region.
pub const meta_recorte: u32 = 2;
pub const meta_recorte_bytes: u32 = 16;

/// Escreve pods num buffer fixo. Faltou espaço: `erro`, e `slice` devolve null.
pub const Escrita = struct {
    buf: []u8,
    n: usize = 0,
    erro: bool = false,

    fn u32_(e: *Escrita, v: u32) void {
        if (e.n + 4 > e.buf.len) {
            e.erro = true;
            return;
        }
        std.mem.writeInt(u32, e.buf[e.n..][0..4], v, .little);
        e.n += 4;
    }

    fn enche(e: *Escrita) void {
        while (e.n % 8 != 0) {
            if (e.n >= e.buf.len) {
                e.erro = true;
                return;
            }
            e.buf[e.n] = 0;
            e.n += 1;
        }
    }

    fn poe(e: *Escrita, ofs: usize, v: u32) void {
        if (e.erro or ofs + 4 > e.buf.len) return;
        std.mem.writeInt(u32, e.buf[ofs..][0..4], v, .little);
    }

    /// Abre um objeto; `fecha` com o que voltou escreve o tamanho.
    pub fn objeto(e: *Escrita, tp: u32, pid: u32) usize {
        const ini = e.n;
        e.u32_(0);
        e.u32_(tipo.objeto);
        e.u32_(tp);
        e.u32_(pid);
        return ini;
    }

    pub fn fecha(e: *Escrita, ini: usize) void {
        e.poe(ini, @intCast(e.n - ini - 8));
    }

    pub fn prop(e: *Escrita, k: u32) void {
        e.u32_(k);
        e.u32_(0);
    }

    fn simples(e: *Escrita, tp: u32, corpo: []const u32) void {
        e.u32_(@intCast(corpo.len * 4));
        e.u32_(tp);
        for (corpo) |v| e.u32_(v);
        e.enche();
    }

    pub fn id(e: *Escrita, v: u32) void {
        e.simples(tipo.id, &.{v});
    }
    pub fn int(e: *Escrita, v: u32) void {
        e.simples(tipo.int, &.{v});
    }
    pub fn rect(e: *Escrita, w: u32, h: u32) void {
        e.simples(tipo.rect, &.{ w, h });
    }
    pub fn frac(e: *Escrita, n: u32, d: u32) void {
        e.simples(tipo.frac, &.{ n, d });
    }

    /// Uma escolha (`tipo_escolha`: range, enum, flags) de valores de `filho` com
    /// `por_valor` u32 cada (1 no id e no int; 2 no retângulo e na fração).
    pub fn escolha(e: *Escrita, tipo_escolha: u32, filho: u32, por_valor: u32, vals: []const u32) void {
        e.u32_(@intCast(16 + vals.len * 4));
        e.u32_(tipo.escolha);
        e.u32_(tipo_escolha);
        e.u32_(0);
        e.u32_(por_valor * 4);
        e.u32_(filho);
        for (vals) |v| e.u32_(v);
        e.enche();
    }

    pub fn arrayIds(e: *Escrita, vals: []const u32) void {
        e.u32_(@intCast(8 + vals.len * 4));
        e.u32_(tipo.array);
        e.u32_(4);
        e.u32_(tipo.id);
        for (vals) |v| e.u32_(v);
        e.enche();
    }

    pub fn slice(e: *const Escrita) ?[]const u8 {
        return if (e.erro) null else e.buf[0..e.n];
    }
};

/// O formato de vídeo que aceitamos (EnumFormat): os quatro de 32 bits, qualquer tamanho,
/// qualquer ritmo (a captura de tela manda quando muda) até `qps` por segundo.
pub fn formatoVideo(buf: []u8, qps: u32) ?[]const u8 {
    var e: Escrita = .{ .buf = buf };
    const o = e.objeto(tipo.obj_formato, param.enum_format);
    e.prop(chave.media_type);
    e.id(media_video);
    e.prop(chave.media_subtype);
    e.id(subtype_raw);
    e.prop(chave.video_format);
    e.escolha(escolha_enum, tipo.id, 1, &.{ video.bgrx, video.bgrx, video.rgbx, video.bgra, video.rgba });
    e.prop(chave.video_size);
    e.escolha(escolha_range, tipo.rect, 2, &.{ 1920, 1080, 1, 1, 8192, 4320 });
    e.prop(chave.video_framerate);
    e.escolha(escolha_range, tipo.frac, 2, &.{ 0, 1, 0, 1, 1000, 1 });
    e.prop(chave.video_max_framerate);
    e.escolha(escolha_range, tipo.frac, 2, &.{ qps, 1, 1, 1, qps, 1 });
    e.fecha(o);
    return e.slice();
}

/// O formato de áudio que pedimos (o PipeWire converte o resto): S16 48 kHz estéreo.
pub fn formatoAudio(buf: []u8) ?[]const u8 {
    var e: Escrita = .{ .buf = buf };
    const o = e.objeto(tipo.obj_formato, param.enum_format);
    e.prop(chave.media_type);
    e.id(media_audio);
    e.prop(chave.media_subtype);
    e.id(subtype_raw);
    e.prop(chave.audio_format);
    e.id(audio_s16le);
    e.prop(chave.audio_rate);
    e.int(48000);
    e.prop(chave.audio_channels);
    e.int(2);
    e.prop(chave.audio_position);
    e.arrayIds(&.{ canal_fl, canal_fr });
    e.fecha(o);
    return e.slice();
}

/// Os buffers do vídeo negociado: um bloco em memória comum (ponteiro ou fd que o
/// PipeWire mapeia para nós), `passo` × `h` bytes.
pub fn buffersVideo(buf: []u8, passo: u32, h: u32) ?[]const u8 {
    var e: Escrita = .{ .buf = buf };
    const o = e.objeto(tipo.obj_buffers, param.buffers);
    e.prop(chave.buffers_buffers);
    e.escolha(escolha_range, tipo.int, 1, &.{ 8, 1, 32 });
    e.prop(chave.buffers_blocks);
    e.int(1);
    e.prop(chave.buffers_size);
    e.int(passo *% h);
    e.prop(chave.buffers_stride);
    e.int(passo);
    e.prop(chave.buffers_data_type);
    e.escolha(escolha_flags, tipo.int, 1, &.{(1 << dado_memptr) | (1 << dado_memfd)});
    e.fecha(o);
    return e.slice();
}

/// O recorte em cada buffer (a janela compartilhada dentro de um quadro maior).
pub fn metaRecorte(buf: []u8) ?[]const u8 {
    var e: Escrita = .{ .buf = buf };
    const o = e.objeto(tipo.obj_meta, param.meta);
    e.prop(chave.meta_type);
    e.id(meta_recorte);
    e.prop(chave.meta_size);
    e.int(meta_recorte_bytes);
    e.fecha(o);
    return e.slice();
}

// --- Ler -----------------------------------------------------------------------

/// Um pod que veio do PipeWire: os bytes do cabeçalho em diante (o tamanho diz até onde).
pub fn deMemoria(p: [*]const u8) []const u8 {
    const n = std.mem.readInt(u32, p[0..4], .little);
    return p[0 .. @as(usize, @min(n, 1 << 20)) + 8];
}

fn le(b: []const u8, i: usize) ?u32 {
    if (i + 4 > b.len) return null;
    return std.mem.readInt(u32, b[i..][0..4], .little);
}

const Valor = struct { t: u32, corpo: []const u8 };

/// O valor de `k` no objeto `b` (numa escolha, o primeiro: o valor padrão ou o escolhido).
fn valorDe(b: []const u8, k: u32) ?Valor {
    const total = le(b, 0) orelse return null;
    if (le(b, 4) != tipo.objeto) return null;
    const fim = @min(b.len, @as(usize, total) + 8);
    var i: usize = 16;
    while (i + 16 <= fim) {
        const key = le(b, i).?;
        const sz = le(b, i + 8).?;
        const tp = le(b, i + 12).?;
        const ini = i + 16;
        if (ini + sz > fim) return null;
        if (key == k) {
            const corpo = b[ini..][0..sz];
            if (tp != tipo.escolha) return .{ .t = tp, .corpo = corpo };
            // Escolha: o tipo e o tamanho do filho, e os valores.
            if (sz < 16) return null;
            const fsz = le(corpo, 8).?;
            const ft = le(corpo, 12).?;
            if (fsz == 0 or 16 + fsz > sz) return null;
            return .{ .t = ft, .corpo = corpo[16..][0..fsz] };
        }
        i = ini + ((@as(usize, sz) + 7) & ~@as(usize, 7));
    }
    return null;
}

fn u32De(v: ?Valor, tp: u32) ?u32 {
    const x = v orelse return null;
    if (x.t != tp or x.corpo.len < 4) return null;
    return le(x.corpo, 0);
}

fn parDe(v: ?Valor, tp: u32) ?[2]u32 {
    const x = v orelse return null;
    if (x.t != tp or x.corpo.len < 8) return null;
    return .{ le(x.corpo, 0).?, le(x.corpo, 4).? };
}

pub const Video = struct {
    formato: tela_formato.Pixel,
    w: u32,
    h: u32,
    /// Veio com modificador: o outro lado escolheu DMA-BUF (não pedimos; recusamos).
    dmabuf: bool = false,
};

/// O formato de vídeo que o compositor escolheu (param Format). null: não é vídeo cru, ou
/// é um formato que não convertemos.
pub fn leVideo(b: []const u8) ?Video {
    if (le(b, 8) != tipo.obj_formato) return null;
    if (u32De(valorDe(b, chave.media_type), tipo.id) != media_video) return null;
    if (u32De(valorDe(b, chave.media_subtype), tipo.id) != subtype_raw) return null;
    const f = u32De(valorDe(b, chave.video_format), tipo.id) orelse return null;
    const px: tela_formato.Pixel = switch (f) {
        video.bgrx => .bgrx,
        video.rgbx => .rgbx,
        video.bgra => .bgra,
        video.rgba => .rgba,
        else => return null,
    };
    const sz = parDe(valorDe(b, chave.video_size), tipo.rect) orelse return null;
    if (sz[0] < 2 or sz[1] < 2 or sz[0] > 16384 or sz[1] > 16384) return null;
    return .{ .formato = px, .w = sz[0], .h = sz[1], .dmabuf = valorDe(b, chave.video_modifier) != null };
}

pub const Audio = struct { formato: u32, rate: u32, canais: u32 };

pub fn leAudio(b: []const u8) ?Audio {
    if (le(b, 8) != tipo.obj_formato) return null;
    if (u32De(valorDe(b, chave.media_type), tipo.id) != media_audio) return null;
    return .{
        .formato = u32De(valorDe(b, chave.audio_format), tipo.id) orelse return null,
        .rate = u32De(valorDe(b, chave.audio_rate), tipo.int) orelse return null,
        .canais = u32De(valorDe(b, chave.audio_channels), tipo.int) orelse return null,
    };
}

// --- Testes --------------------------------------------------------------------------

const t = std.testing;

fn palavras(b: []const u8) []const u32 {
    return @as([*]const u32, @ptrCast(@alignCast(b.ptr)))[0 .. b.len / 4];
}

// O que o spa_pod_builder do PipeWire 1.6 escreve para os mesmos objetos (spa_pod_builder_add_object
// com SPA_POD_CHOICE_ENUM_Id, SPA_POD_CHOICE_RANGE_Rectangle/Fraction/Int, SPA_POD_CHOICE_FLAGS_Int e
// SPA_POD_Array), em palavras de 32 bits.
const ref_video = [_]u32{ 0x118, 0xf, 0x40003, 0x3, 0x1, 0x0, 0x4, 0x3, 0x2, 0x0, 0x2, 0x0, 0x4, 0x3, 0x1, 0x0, 0x20001, 0x0, 0x24, 0x13, 0x3, 0x0, 0x4, 0x3, 0x8, 0x8, 0x7, 0xc, 0xb, 0x0, 0x20003, 0x0, 0x28, 0x13, 0x1, 0x0, 0x8, 0xa, 0x780, 0x438, 0x1, 0x1, 0x2000, 0x10e0, 0x20004, 0x0, 0x28, 0x13, 0x1, 0x0, 0x8, 0xb, 0x0, 0x1, 0x0, 0x1, 0x3e8, 0x1, 0x20005, 0x0, 0x28, 0x13, 0x1, 0x0, 0x8, 0xb, 0x1e, 0x1, 0x1, 0x1, 0x1e, 0x1 };
const ref_audio = [_]u32{ 0xa0, 0xf, 0x40003, 0x3, 0x1, 0x0, 0x4, 0x3, 0x1, 0x0, 0x2, 0x0, 0x4, 0x3, 0x1, 0x0, 0x10001, 0x0, 0x4, 0x3, 0x103, 0x0, 0x10003, 0x0, 0x4, 0x4, 0xbb80, 0x0, 0x10004, 0x0, 0x4, 0x4, 0x2, 0x0, 0x10005, 0x0, 0x10, 0xd, 0x4, 0x3, 0x3, 0x4 };
const ref_buffers = [_]u32{ 0xa8, 0xf, 0x40004, 0x5, 0x1, 0x0, 0x1c, 0x13, 0x1, 0x0, 0x4, 0x4, 0x8, 0x1, 0x20, 0x0, 0x2, 0x0, 0x4, 0x4, 0x1, 0x0, 0x3, 0x0, 0x4, 0x4, 0x384000, 0x0, 0x4, 0x0, 0x4, 0x4, 0x1400, 0x0, 0x6, 0x0, 0x14, 0x13, 0x4, 0x0, 0x4, 0x4, 0x6, 0x0 };
const ref_meta = [_]u32{ 0x38, 0xf, 0x40005, 0x6, 0x1, 0x0, 0x4, 0x3, 0x2, 0x0, 0x2, 0x0, 0x4, 0x4, 0x10, 0x0 };
/// Um Format negociado como o compositor manda: BGRx 2560×1440, com modificador 0 (o
/// DMA-BUF linear), ritmo 0/1 e o máximo numa escolha.
const ref_format = [_]u32{ 0xd0, 0xf, 0x40003, 0x4, 0x1, 0x0, 0x4, 0x3, 0x2, 0x0, 0x2, 0x0, 0x4, 0x3, 0x1, 0x0, 0x20001, 0x0, 0x4, 0x3, 0x8, 0x0, 0x20002, 0x0, 0x8, 0x5, 0x0, 0x0, 0x20003, 0x0, 0x8, 0xa, 0xa00, 0x5a0, 0x20004, 0x0, 0x8, 0xb, 0x0, 0x1, 0x20005, 0x0, 0x28, 0x13, 0x1, 0x0, 0x8, 0xb, 0x3c, 0x1, 0x1, 0x1, 0x3c, 0x1 };

test "pipewire: os pods que escrevemos são os do spa_pod_builder" {
    var b: [512]u8 align(4) = undefined;
    try t.expectEqualSlices(u32, &ref_video, palavras(formatoVideo(&b, 30).?));
    try t.expectEqualSlices(u32, &ref_audio, palavras(formatoAudio(&b).?));
    try t.expectEqualSlices(u32, &ref_buffers, palavras(buffersVideo(&b, 1280 * 4, 720).?));
    try t.expectEqualSlices(u32, &ref_meta, palavras(metaRecorte(&b).?));
    // Sem espaço: nada pela metade.
    var pouco: [100]u8 = undefined;
    try t.expect(formatoVideo(&pouco, 30) == null);
}

test "pipewire: ler o formato negociado (vídeo e áudio)" {
    const fb = std.mem.sliceAsBytes(&ref_format);
    const v = leVideo(fb).?;
    try t.expectEqual(tela_formato.Pixel.bgrx, v.formato);
    try t.expectEqual(@as(u32, 2560), v.w);
    try t.expectEqual(@as(u32, 1440), v.h);
    try t.expect(v.dmabuf);
    // O nosso EnumFormat também lê (o primeiro de cada escolha), e sem modificador.
    var b: [512]u8 align(4) = undefined;
    const e = leVideo(formatoVideo(&b, 60).?).?;
    try t.expect(e.w == 1920 and e.h == 1080 and !e.dmabuf);
    // O de áudio não é vídeo, e vice-versa.
    const a = formatoAudio(&b).?;
    try t.expect(leVideo(a) == null);
    const au = leAudio(a).?;
    try t.expectEqual(Audio{ .formato = audio_s16le, .rate = 48000, .canais = 2 }, au);
    try t.expect(leAudio(fb) == null);
    // Cortado no meio: não lê fora.
    try t.expect(leVideo(fb[0..40]) == null);
    // Um formato que não convertemos (xRGB, 9).
    var x = ref_format;
    x[20] = 9;
    try t.expect(leVideo(std.mem.sliceAsBytes(&x)) == null);
    // deMemoria acha o tamanho pelo cabeçalho.
    try t.expectEqual(fb.len, deMemoria(fb.ptr).len);
}
