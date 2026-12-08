//! O codificador da nossa tela e da nossa câmera: a placa de vídeo (platform/hwenc.zig: o
//! NVENC, o VA-API no Linux, o Media Foundation no Windows) ou o processador pelo FFmpeg
//! (platform/ffmpeg_codifica.zig: o libopenh264 ou o libx264; o VP8 pelo libvpx).
//!
//! "Codificar com" (`Modo`): automático (a placa, e o processador se ela não abrir), só a
//! placa, ou só o processador (a placa nem é aberta). A ordem é `ordem`, testada sem placa.
//!
//! O que sai é o mesmo para quem está do outro lado nos dois caminhos: H.264 em Annex B,
//! perfil Baseline, sem quadros B, SPS e PPS antes de todo quadro-chave e um quadro-chave a
//! cada `chave_ms` (3 s na tela, 4 s na câmera) e quando pedirem. Na placa, o quadro-chave
//! periódico é pedido daqui (os encoders dela abrem com GOP infinito); o FFmpeg faz sozinho.
//!
//! Sem o módulo `c` nem o SDL: o FFmpeg chega pronto (`Api`) de quem chama, e os testes
//! carregam o do sistema pelo dlopen.
const std = @import("std");
const builtin = @import("builtin");
const rtp = @import("../core/video_rtp.zig");
const tf = @import("../core/tela_formato.zig");
const hwenc = @import("hwenc.zig");
const ffc = @import("ffmpeg_codifica.zig");
const ffv = @import("ffmpeg_video.zig");

pub const Modo = enum(u8) {
    auto = 0,
    placa = 1,
    processador = 2,

    /// O valor das Configurações (um número estranho vira o automático).
    pub fn de(v: u8) Modo {
        return std.enums.fromInt(Modo, v) orelse .auto;
    }
};

pub const Backend = enum { nvenc, mf, vaapi, ffmpeg };

/// Quais tentar, na ordem. `va_nvidia`: o VA-API daqui é o driver da NVIDIA, que só
/// decodifica (abrir o dispositivo carregaria o CUDA à toa; o NVENC já foi tentado antes).
/// A placa só faz H.264: o VP8 vai sempre pelo processador.
pub fn ordem(modo: Modo, codec: rtp.Codec, os: std.Target.Os.Tag, va_nvidia: bool, buf: *[4]Backend) []const Backend {
    var n: usize = 0;
    const placa_ok = codec == .h264 and modo != .processador and (os == .linux or os == .windows);
    if (placa_ok) {
        buf[n] = .nvenc;
        n += 1;
        if (os == .windows) {
            buf[n] = .mf;
            n += 1;
        } else if (!va_nvidia) {
            buf[n] = .vaapi;
            n += 1;
        }
    }
    if (modo != .placa or !placa_ok) {
        buf[n] = .ffmpeg;
        n += 1;
    }
    return buf[0..n];
}

fn bits(lista: []const Backend) c_int {
    var b: c_int = 0;
    for (lista) |x| b |= switch (x) {
        .nvenc => hwenc.Tipo.nvenc.bit(),
        .mf => hwenc.Tipo.mf.bit(),
        .vaapi => hwenc.Tipo.vaapi.bit(),
        .ffmpeg => 0,
    };
    return b;
}

pub const Opcoes = struct {
    codec: rtp.Codec,
    w: u32,
    h: u32,
    fps: u32,
    taxa: u32,
    modo: Modo = .auto,
    /// A tela (texto: quadro-chave a cada 3 s), não a câmera.
    tela: bool = false,
    va_nvidia: bool = false,
    /// Windows: o dispositivo D3D11 da captura (o Media Foundation recebe as texturas dele).
    d3d: ?*anyopaque = null,
};

pub const Erro = error{ SemCodificador, SemFfmpeg, NaoAbriu, Codificar, SemMemoria };

/// O decodificador do autoteste do VA-API (o FFmpeg, carregado só durante o autoteste):
/// quem chama liga uma vez com o jeito de pegar e soltar as funções dele.
pub const Fornecedor = struct {
    pega: *const fn () ?*const ffv.Api,
    solta: *const fn () void,
};
var fornecedor: ?Fornecedor = null;
var fornecedor_ligado: std.atomic.Value(bool) = .init(false);

pub fn ligaAutoteste(f: Fornecedor) void {
    fornecedor = f;
    if (!fornecedor_ligado.swap(true, .acq_rel)) hwenc.ligaAutoteste(&dec_ops);
}

const dec_ops: hwenc.DecOps = .{ .open = autoAbre, .decode = autoDecodifica, .close = autoFecha };

fn autoAbre() callconv(.c) ?*anyopaque {
    const f = fornecedor orelse return null;
    const api = f.pega() orelse return null;
    const d = std.heap.c_allocator.create(ffv.Decoder) catch {
        f.solta();
        return null;
    };
    d.* = ffv.Decoder.open(api, std.heap.c_allocator, .h264, .{ .hw = false, .threads = 1 }) catch {
        std.heap.c_allocator.destroy(d);
        f.solta();
        return null;
    };
    return d;
}

fn autoDecodifica(p: ?*anyopaque, data: [*]const u8, len: c_int, y: *?[*]const u8, u: *?[*]const u8, v: *?[*]const u8, ys: *c_int, uvs: *c_int, w: *c_int, h: *c_int) callconv(.c) c_int {
    const d: *ffv.Decoder = @ptrCast(@alignCast(p orelse return -1));
    if (!(d.decode(data[0..@intCast(@max(len, 0))]) catch false)) return -1;
    const pl = d.planosI420() orelse return -1;
    y.* = pl.y;
    u.* = pl.u;
    v.* = pl.v;
    ys.* = @intCast(pl.ys);
    uvs.* = @intCast(pl.uvs);
    w.* = @intCast(pl.w);
    h.* = @intCast(pl.h);
    return 0;
}

fn autoFecha(p: ?*anyopaque) callconv(.c) void {
    const d: *ffv.Decoder = @ptrCast(@alignCast(p orelse return));
    d.close();
    std.heap.c_allocator.destroy(d);
    if (fornecedor) |f| f.solta();
}

/// O registro do código em C vai para o do app.
fn registro(linha: [*:0]const u8) callconv(.c) void {
    std.log.info("vídeo: {s}", .{std.mem.span(linha)});
}

var registro_ligado: std.atomic.Value(bool) = .init(false);

fn ligaRegistro() void {
    if (!registro_ligado.swap(true, .acq_rel)) hwenc.ligaRegistro(registro);
}

/// Qual encoder da placa abriu da última vez (0: nenhum ainda): a captura do Windows liga o
/// caminho pela placa certo antes de abrir (o processador de vídeo do D3D11 só serve ao
/// Media Foundation).
var tipo_placa: std.atomic.Value(c_int) = .init(0);

pub fn tipoPlaca() ?hwenc.Tipo {
    return std.enums.fromInt(hwenc.Tipo, tipo_placa.load(.acquire));
}

/// O H.264 pela placa abre neste computador? Da primeira vez (no automático), abre um
/// pequeno só para ver e fecha (a qualidade automática da tela escolhe o tamanho antes de
/// abrir o de verdade). Guardado em ffc.placa_h264, que o aviso de "pesado no processador"
/// também olha.
pub fn placaAbre(modo: Modo, va_nvidia: bool) bool {
    if (modo == .processador) return false;
    if (ffc.placaConhecida()) |k| return k;
    ligaRegistro();
    var buf: [4]Backend = undefined;
    const b = bits(ordem(modo, .h264, builtin.os.tag, va_nvidia, &buf));
    var motivo: [256]u8 = undefined;
    if (b != 0) if (hwenc.Placa.abre(b, 1280, 720, 30, 3_000_000, true, &motivo)) |p| {
        var x = p;
        std.log.info("vídeo: o H.264 pela placa abre ({s})", .{x.nome()});
        tipo_placa.store(@intFromEnum(x.tipo()), .release);
        x.fecha();
        ffc.placa_h264.store(2, .release);
        return true;
    };
    std.log.info("vídeo: nenhum H.264 pela placa abriu ({s}): a tela automática vai em 720p", .{std.mem.sliceTo(&motivo, 0)});
    ffc.placa_h264.store(1, .release);
    return false;
}

pub const Codificador = struct {
    placa: ?hwenc.Placa = null,
    ff: ?ffc.Codificador = null,
    o: Opcoes,
    /// Quando saiu o último quadro-chave da placa (o periódico sai daqui).
    ultimo_idr_ms: i64 = 0,
    teve_idr: bool = false,

    /// O primeiro que abrir na ordem do modo. `ffapi`: o FFmpeg (null: só a placa).
    pub fn abre(ffapi: ?*const ffc.Api, o: Opcoes) Erro!Codificador {
        return abrePegando(ffapi, mesmo, o);
    }

    fn mesmo(a: ?*const ffc.Api) ?*const ffc.Api {
        return a;
    }

    /// Como `abre`, mas o FFmpeg só é pedido (`pega(ctx)`, que pode carregar ele) se a placa
    /// não abrir: com a placa, ele nem carrega.
    pub fn abrePegando(ctx: anytype, comptime pega: fn (@TypeOf(ctx)) ?*const ffc.Api, o: Opcoes) Erro!Codificador {
        if (o.w < 16 or o.h < 16 or o.w % 2 != 0 or o.h % 2 != 0 or o.fps == 0) return error.NaoAbriu;
        ligaRegistro();
        var buf: [4]Backend = undefined;
        const lista = ordem(o.modo, o.codec, builtin.os.tag, o.va_nvidia, &buf);
        const b = bits(lista);
        if (b != 0) {
            var motivo: [256]u8 = undefined;
            if (hwenc.Placa.abreCom(o.d3d, b, o.w, o.h, o.fps, o.taxa, o.tela, &motivo)) |p| {
                var x = p;
                std.log.info("vídeo: codificador {s} na placa ({d}x{d}, {d} quadros/s, {d} bit/s)", .{ x.nome(), o.w, o.h, o.fps, o.taxa });
                tipo_placa.store(@intFromEnum(x.tipo()), .release);
                ffc.placa_h264.store(2, .release);
                return .{ .placa = p, .o = o };
            }
            std.log.info("vídeo: a placa não codificou ({s})", .{std.mem.sliceTo(&motivo, 0)});
            ffc.placa_h264.store(1, .release);
        }
        if (std.mem.indexOfScalar(Backend, lista, .ffmpeg) == null) return error.NaoAbriu;
        const api = pega(ctx) orelse return error.SemFfmpeg;
        const ff = ffc.Codificador.abre(api, .{ .codec = o.codec, .w = o.w, .h = o.h, .fps = o.fps, .taxa = o.taxa, .hw = false, .tela = o.tela, .va_nvidia = o.va_nvidia }) catch |e| return switch (e) {
            error.SemCodificador => error.SemCodificador,
            error.SemMemoria => error.SemMemoria,
            else => error.NaoAbriu,
        };
        return .{ .ff = ff, .o = o };
    }

    pub fn fecha(c: *Codificador) void {
        if (c.placa) |*p| p.fecha();
        if (c.ff) |*f| f.fecha();
        c.placa = null;
        c.ff = null;
    }

    pub fn nome(c: *const Codificador) []const u8 {
        if (c.placa) |*p| return p.nome();
        if (c.ff) |*f| return f.nome();
        return "";
    }

    /// Codifica na placa de vídeo?
    pub fn naPlaca(c: *const Codificador) bool {
        return c.placa != null;
    }

    /// Aceita o quadro da captura direto (BGRX/RGBX), sem passar para I420.
    pub fn aceitaBgrx(c: *const Codificador) bool {
        return c.placa != null;
    }

    /// Aceita um ponteiro da memória da placa (o NVENC).
    pub fn aceitaCuda(c: *const Codificador) bool {
        return if (c.placa) |*p| p.aceitaCuda() else false;
    }

    /// Windows: o Media Foundation recebe a textura NV12 da captura (aberto com `d3d`).
    pub fn aceitaD3d(c: *const Codificador) bool {
        return if (c.placa) |*p| p.aceitaD3d() else false;
    }

    /// Muda a taxa. false: este não muda no meio (quem chama abre de novo).
    pub fn mudaTaxa(c: *Codificador, bps: u32) bool {
        c.o.taxa = bps;
        if (c.placa) |*p| {
            p.mudaTaxa(bps);
            return true;
        }
        if (c.ff) |*f| return f.mudaTaxa(bps);
        return false;
    }

    fn chaveMs(c: *const Codificador) i64 {
        return @as(i64, if (c.o.tela) tf.chave_s else 4) * 1000;
    }

    /// Pede um quadro-chave agora? (pedido de fora, o primeiro, ou o periódico)
    pub fn querChave(c: *const Codificador, pedida: bool, agora_ms: i64) bool {
        return pedida or !c.teve_idr or agora_ms - c.ultimo_idr_ms >= c.chaveMs();
    }

    fn saiu(c: *Codificador, s: hwenc.Saida, agora_ms: i64, sink: anytype) void {
        if (s.idr) {
            c.teve_idr = true;
            c.ultimo_idr_ms = agora_ms;
        }
        if (s.dados.len > 0) sink.pacote(s.dados, s.idr);
    }

    /// Um quadro I420 do tamanho das opções. `sink.pacote(dados, chave)` recebe o que sair
    /// (os bytes valem só durante a chamada).
    pub fn codificaI420(c: *Codificador, img: []const u8, chave: bool, agora_ms: i64, sink: anytype) Erro!void {
        if (c.placa) |*p| {
            const s = p.codifica(img, c.o.w, .i420, c.querChave(chave, agora_ms)) catch return error.Codificar;
            return c.saiu(s, agora_ms, sink);
        }
        if (c.ff) |*f| return f.codifica(img, chave, sink) catch error.Codificar;
        return error.Codificar;
    }

    /// Um quadro da captura do tamanho das opções (só na placa: `aceitaBgrx`).
    pub fn codificaQuadro(c: *Codificador, q: tf.Quadro, chave: bool, agora_ms: i64, sink: anytype) Erro!void {
        const p = if (c.placa) |*x| x else return error.Codificar;
        if (q.w != c.o.w or q.h != c.o.h) return error.Codificar;
        const f: hwenc.Formato = switch (q.formato) {
            .bgrx, .bgra => .bgrx,
            .rgbx, .rgba => .rgbx,
        };
        const s = p.codifica(q.px, q.passo, f, c.querChave(chave, agora_ms)) catch return error.Codificar;
        c.saiu(s, agora_ms, sink);
    }

    /// Um quadro que já está na placa (`aceitaCuda`: ponteiro CUDA em BGRX).
    pub fn codificaDev(c: *Codificador, dev: u64, pitch: u32, f: hwenc.Formato, chave: bool, agora_ms: i64, sink: anytype) Erro!void {
        const p = if (c.placa) |*x| x else return error.Codificar;
        const s = p.codificaDev(dev, pitch, f, c.querChave(chave, agora_ms)) catch return error.Codificar;
        c.saiu(s, agora_ms, sink);
    }
};

// --- Testes ----------------------------------------------------------------------

const t = std.testing;
const fmt = @import("../core/camera_formato.zig");
const envio = @import("../core/video_envio.zig");
const fft = @import("ffmpeg_tela.zig");

test "codificador: a ordem de cada modo, sistema e codec" {
    var b: [4]Backend = undefined;
    try t.expectEqualSlices(Backend, &.{ .nvenc, .vaapi, .ffmpeg }, ordem(.auto, .h264, .linux, false, &b));
    // O VA-API da NVIDIA só decodifica: nem é tentado.
    try t.expectEqualSlices(Backend, &.{ .nvenc, .ffmpeg }, ordem(.auto, .h264, .linux, true, &b));
    try t.expectEqualSlices(Backend, &.{ .nvenc, .mf, .ffmpeg }, ordem(.auto, .h264, .windows, false, &b));
    // "Só a placa": o processador nunca entra.
    try t.expectEqualSlices(Backend, &.{ .nvenc, .vaapi }, ordem(.placa, .h264, .linux, false, &b));
    try t.expectEqualSlices(Backend, &.{ .nvenc, .mf }, ordem(.placa, .h264, .windows, true, &b));
    // "Só o processador": a placa nem é aberta.
    try t.expectEqualSlices(Backend, &.{.ffmpeg}, ordem(.processador, .h264, .linux, false, &b));
    try t.expectEqualSlices(Backend, &.{.ffmpeg}, ordem(.processador, .h264, .windows, false, &b));
    // O VP8 é do processador em qualquer modo, e outro sistema não tem a placa.
    try t.expectEqualSlices(Backend, &.{.ffmpeg}, ordem(.placa, .vp8, .linux, false, &b));
    try t.expectEqualSlices(Backend, &.{.ffmpeg}, ordem(.auto, .h264, .macos, false, &b));
    try t.expectEqual(@as(c_int, 1 | 4), bits(ordem(.auto, .h264, .linux, false, &b)));
    try t.expectEqual(@as(c_int, 0), bits(ordem(.processador, .h264, .windows, false, &b)));
    try t.expectEqual(Modo.auto, Modo.de(9));
    try t.expectEqual(Modo.processador, Modo.de(2));
}

test "codificador: o quadro-chave periódico da placa e o pedido" {
    var c: Codificador = .{ .o = .{ .codec = .h264, .w = 64, .h = 64, .fps = 30, .taxa = 1, .tela = true } };
    try t.expect(c.querChave(false, 0)); // o primeiro
    c.teve_idr = true;
    c.ultimo_idr_ms = 1000;
    try t.expect(!c.querChave(false, 3999));
    try t.expect(c.querChave(false, 4000)); // 3 s na tela
    try t.expect(c.querChave(true, 1001));
    c.o.tela = false;
    try t.expect(!c.querChave(false, 4999));
    try t.expect(c.querChave(false, 5000)); // 4 s na câmera
}

/// Os tipos de NAL de um quadro em Annex B, na ordem.
fn nals(dados: []const u8, out: []u8) []u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i + 3 < dados.len) : (i += 1) {
        if (dados[i] == 0 and dados[i + 1] == 0 and dados[i + 2] == 1) {
            if (n < out.len) {
                out[n] = dados[i + 3] & 0x1f;
                n += 1;
            }
            i += 2;
        }
    }
    return out[0..n];
}

/// O primeiro byte depois do cabeçalho do SPS: o profile_idc.
fn perfilSps(dados: []const u8) ?u8 {
    var i: usize = 0;
    while (i + 4 < dados.len) : (i += 1) {
        if (dados[i] == 0 and dados[i + 1] == 0 and dados[i + 2] == 1 and dados[i + 3] & 0x1f == 7) return dados[i + 4];
    }
    return null;
}

/// O caminho inteiro do que sai: confere o Annex B de cada quadro (SPS e PPS antes de todo
/// IDR, perfil Baseline), empacota, monta e decodifica com o FFmpeg.
const Volta = struct {
    gpa: std.mem.Allocator,
    dec: *ffv.Decoder,
    m: rtp.Montador,
    pedacos: envio.Pedacos = .{},
    seq: u16 = 7,
    ts: u32 = 0,
    saiu: u32 = 0,
    chaves: u32 = 0,
    sem_cabecalho: u32 = 0,
    perfil_errado: u32 = 0,
    imagens: u32 = 0,
    bytes: usize = 0,
    w: u32 = 0,
    h: u32 = 0,

    pub fn pacote(v: *Volta, dados: []const u8, chave: bool) void {
        v.saiu += 1;
        v.bytes += dados.len;
        var tipos_buf: [32]u8 = undefined;
        const tipos = nals(dados, &tipos_buf);
        const tem_idr = std.mem.indexOfScalar(u8, tipos, 5) != null;
        if (chave or tem_idr) {
            v.chaves += 1;
            // SPS (7) e PPS (8) antes do primeiro pedaço do IDR (5).
            const em_idr = std.mem.indexOfScalar(u8, tipos, 5) orelse tipos.len;
            const em_sps = std.mem.indexOfScalar(u8, tipos, 7) orelse tipos.len;
            const em_pps = std.mem.indexOfScalar(u8, tipos, 8) orelse tipos.len;
            if (!(em_sps < em_idr and em_pps < em_idr)) v.sem_cabecalho += 1;
            if ((perfilSps(dados) orelse 0) != 66) v.perfil_errado += 1;
        }
        envio.empacota(v.gpa, .h264, dados, envio.max_carga, 0, &v.pedacos) catch @panic("empacota");
        for (0..v.pedacos.lista.items.len) |i| {
            v.m.push(.{ .seq = v.seq, .ts = v.ts, .marker = v.pedacos.lista.items[i].marker, .dados = v.pedacos.carga(i) }, 0, v);
            v.seq +%= 1;
        }
        v.ts +%= 1500;
    }

    pub fn quadro(v: *Volta, q: []const u8, _: u32) void {
        if (v.dec.decode(q) catch false) {
            v.imagens += 1;
            const s = v.dec.size();
            v.w = s[0];
            v.h = s[1];
        }
    }

    pub fn perda(_: *Volta) void {}
};

fn cpuUs() u64 {
    var ru: std.c.rusage = undefined;
    _ = std.c.getrusage(0, &ru);
    const u: u64 = @intCast(ru.utime.sec * 1_000_000 + ru.utime.usec);
    const s: u64 = @intCast(ru.stime.sec * 1_000_000 + ru.stime.usec);
    return u + s;
}

fn relogioUs() u64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @intCast(@as(i64, ts.sec) * 1_000_000 + @divTrunc(ts.nsec, 1000));
}

/// Quantas bibliotecas do driver da NVIDIA continuam mapeadas (libcuda, libnvidia-*).
fn libsNvidia() u32 {
    var b: [1 << 16]u8 = undefined;
    const f = std.c.fopen("/proc/self/maps", "r") orelse return 0;
    defer _ = std.c.fclose(f);
    var n: u32 = 0;
    var visto: [8][64]u8 = undefined;
    var nv: usize = 0;
    while (true) {
        const lidos = std.c.fread(&b, 1, b.len, f);
        if (lidos == 0) break;
        var it = std.mem.tokenizeScalar(u8, b[0..lidos], '\n');
        while (it.next()) |linha| {
            const i = std.mem.indexOf(u8, linha, "libcuda") orelse std.mem.indexOf(u8, linha, "libnvidia-") orelse continue;
            const nome = linha[i..@min(linha.len, i + 63)];
            const ja = for (visto[0..nv]) |*v| {
                if (std.mem.startsWith(u8, v, nome)) break true;
            } else false;
            if (!ja and nv < visto.len) {
                @memcpy(visto[nv][0..nome.len], nome);
                visto[nv][nome.len] = 0;
                nv += 1;
                n += 1;
            }
        }
    }
    return n;
}

fn rssKb() u64 {
    var b: [256]u8 = undefined;
    const f = std.c.fopen("/proc/self/statm", "r") orelse return 0;
    defer _ = std.c.fclose(f);
    const n = std.c.fread(&b, 1, b.len, f);
    var it = std.mem.tokenizeScalar(u8, b[0..n], ' ');
    _ = it.next();
    const res = std.fmt.parseInt(u64, it.next() orelse return 0, 10) catch return 0;
    return res * 4;
}

const Medida = struct { cpu_ms: f64, relogio_ms: f64, kbps: f64 };

/// A tela de teste em 1920×1080 (texto, um relógio, cores) codificada `n` vezes, com um
/// quadro-chave pedido no meio. `placa`: pela placa, direto do BGRX (o que a tela faz);
/// senão o swscale para I420 e o libx264 (o caminho de antes). O processador gasto por
/// quadro conta a conversão também.
fn tela1080(libs: *ffc.Libs, placa: bool, n: u32) !?Medida {
    const capi = ffc.Api.fill(libs, ffc.Libs.lookup) orelse return error.SkipZigTest;
    const dapi = ffv.Api.fill(libs, ffc.Libs.lookup) orelse return error.SkipZigTest;
    const sapi = fft.Api.fill(libs, ffc.Libs.lookup) orelse return error.SkipZigTest;
    const gpa = t.allocator;
    const w = 1920;
    const h = 1080;
    const fps = 30;
    const taxa = tf.taxa(w, h, fps);
    var cod = Codificador.abre(&capi, .{ .codec = .h264, .w = w, .h = h, .fps = fps, .taxa = taxa, .modo = if (placa) .placa else .processador, .tela = true }) catch |e| switch (e) {
        error.NaoAbriu, error.SemCodificador => return null,
        else => return e,
    };
    defer cod.fecha();
    try t.expectEqual(placa, cod.naPlaca());
    var dec = try ffv.Decoder.open(&dapi, gpa, .h264, .{ .hw = false });
    defer dec.close();
    var v: Volta = .{ .gpa = gpa, .dec = &dec, .m = rtp.Montador.init(gpa, .h264) };
    defer {
        v.m.deinit();
        v.pedacos.deinit(gpa);
    }
    const tela = try gpa.alloc(u8, w * h * 4);
    defer gpa.free(tela);
    const yuv = try gpa.alloc(u8, fmt.tamanhoI420(w, h));
    defer gpa.free(yuv);
    var esc = fft.Escala.init(&sapi);
    defer esc.fecha();
    tf.padraoTela(tela, w, h, w * 4, 0, 0);
    var cpu: u64 = 0;
    var rel: u64 = 0;
    for (0..n) |i| {
        // O desenho da tela de teste fica fora da conta: só a conversão e o codificador.
        tf.atualizaTela(tela, w, h, w * 4, @intCast(i), @intCast(i * 1000 / fps));
        const q: tf.Quadro = .{ .px = tela, .w = w, .h = h, .passo = w * 4, .formato = .bgrx };
        const c0 = cpuUs();
        const r0 = relogioUs();
        const agora: i64 = @intCast(i * 1000 / fps);
        if (placa) {
            try cod.codificaQuadro(q, i == n / 2, agora, &v);
        } else {
            try t.expect(esc.converte(q, yuv, w, h));
            try cod.codificaI420(yuv, i == 0 or i == n / 2, agora, &v);
        }
        cpu += cpuUs() - c0;
        rel += relogioUs() - r0;
    }
    try t.expectEqual(n, v.saiu);
    try t.expect(v.chaves >= 2);
    try t.expectEqual(@as(u32, 0), v.sem_cabecalho);
    try t.expectEqual(@as(u32, 0), v.perfil_errado);
    try t.expectEqual(n, v.imagens);
    try t.expectEqual(@as(u32, w), v.w);
    try t.expectEqual(@as(u32, h), v.h);
    // A última imagem que voltou é a tela que entrou (o verde, 1 a cada 7 pixels).
    const rgba = try gpa.alloc(u8, ffv.rgbaSize(w, h));
    defer gpa.free(rgba);
    try t.expect(dec.toRgba(rgba, w, h));
    var dif: u64 = 0;
    var k: usize = 0;
    var cont: u64 = 0;
    while (k < w * h) : (k += 7) {
        dif += @abs(@as(i32, rgba[k * 4 + 1]) - tela[k * 4 + 1]);
        cont += 1;
    }
    try t.expect(dif / cont < 10);
    const nf: f64 = @floatFromInt(n);
    return .{
        .cpu_ms = @as(f64, @floatFromInt(cpu)) / 1000.0 / nf,
        .relogio_ms = @as(f64, @floatFromInt(rel)) / 1000.0 / nf,
        .kbps = @as(f64, @floatFromInt(v.bytes)) * 8.0 * fps / nf / 1000.0,
    };
}

test "codificador: a tela 1080p pela placa (direto do BGRX) e pelo libx264, decodificada de volta e medida" {
    var libs = ffc.Libs.abre() orelse return error.SkipZigTest;
    defer libs.fecha();
    const n = 90;
    const rss0 = rssKb();
    const placa = try tela1080(&libs, true, n);
    const rss1 = rssKb();
    const cpu = try tela1080(&libs, false, n);
    if (placa) |p| std.debug.print("\n[medida] placa (BGRX direto): {d:.2} ms de processador e {d:.2} ms de relógio por quadro, {d:.0} kbit/s; RSS {d} KB antes, {d} KB depois de fechar; bibliotecas da NVIDIA mapeadas depois de fechar: {d}\n", .{ p.cpu_ms, p.relogio_ms, p.kbps, rss0, rss1, libsNvidia() });
    if (cpu) |p| std.debug.print("[medida] libx264 (swscale + codificar): {d:.2} ms de processador e {d:.2} ms de relógio por quadro, {d:.0} kbit/s\n", .{ p.cpu_ms, p.relogio_ms, p.kbps });
    if (placa == null and cpu == null) return error.SkipZigTest;
}

test "codificador: a câmera em I420 pela placa, decodificada de volta" {
    var libs = ffc.Libs.abre() orelse return error.SkipZigTest;
    defer libs.fecha();
    const capi = ffc.Api.fill(&libs, ffc.Libs.lookup) orelse return error.SkipZigTest;
    const dapi = ffv.Api.fill(&libs, ffc.Libs.lookup) orelse return error.SkipZigTest;
    const gpa = t.allocator;
    const w = 640;
    const h = 480;
    var cod = Codificador.abre(&capi, .{ .codec = .h264, .w = w, .h = h, .fps = 30, .taxa = fmt.taxa(w, h, 30), .modo = .placa }) catch return error.SkipZigTest;
    defer cod.fecha();
    var dec = try ffv.Decoder.open(&dapi, gpa, .h264, .{ .hw = false });
    defer dec.close();
    var v: Volta = .{ .gpa = gpa, .dec = &dec, .m = rtp.Montador.init(gpa, .h264) };
    defer {
        v.m.deinit();
        v.pedacos.deinit(gpa);
    }
    const img = try gpa.alloc(u8, fmt.tamanhoI420(w, h));
    defer gpa.free(img);
    const n = 20;
    for (0..n) |i| {
        fmt.padrao(img, w, h, @intCast(i));
        try cod.codificaI420(img, i == 10, @intCast(i * 33), &v);
    }
    try t.expectEqual(@as(u32, n), v.saiu);
    try t.expect(v.chaves >= 2);
    try t.expectEqual(@as(u32, 0), v.sem_cabecalho);
    try t.expectEqual(@as(u32, n), v.imagens);
    try t.expectEqual(@as(u32, w), v.w);
    // O Y que voltou é o que entrou.
    const pl = dec.planosI420() orelse return error.SemPlanos;
    var dif: u64 = 0;
    for (0..h) |y| for (0..w) |x| {
        dif += @abs(@as(i32, pl.y[y * pl.ys + x]) - img[y * w + x]);
    };
    try t.expect(dif / (w * h) < 6);
    // A taxa muda no meio, sem abrir de novo.
    try t.expect(cod.mudaTaxa(400_000));
}

test "codificador: 1440p reduzido para 1080p na placa (CUDA) e codificado de lá" {
    var libs = ffc.Libs.abre() orelse return error.SkipZigTest;
    defer libs.fecha();
    const capi = ffc.Api.fill(&libs, ffc.Libs.lookup) orelse return error.SkipZigTest;
    const dapi = ffv.Api.fill(&libs, ffc.Libs.lookup) orelse return error.SkipZigTest;
    const gpa = t.allocator;
    const sw = 2560;
    const sh = 1440;
    const w = 1920;
    const h = 1080;
    var cod = Codificador.abre(&capi, .{ .codec = .h264, .w = w, .h = h, .fps = 30, .taxa = tf.taxa(w, h, 30), .modo = .placa, .tela = true }) catch return error.SkipZigTest;
    defer cod.fecha();
    if (!cod.aceitaCuda()) return error.SkipZigTest;
    var cu = hwenc.Cuda.abre() orelse return error.SkipZigTest;
    defer cu.fecha();
    var dec = try ffv.Decoder.open(&dapi, gpa, .h264, .{ .hw = false });
    defer dec.close();
    var v: Volta = .{ .gpa = gpa, .dec = &dec, .m = rtp.Montador.init(gpa, .h264) };
    defer {
        v.m.deinit();
        v.pedacos.deinit(gpa);
    }
    const tela = try gpa.alloc(u8, sw * sh * 4);
    defer gpa.free(tela);
    tf.padraoTela(tela, sw, sh, sw * 4, 0, 0);
    const n = 10;
    var cpu: u64 = 0;
    for (0..n) |i| {
        tf.atualizaTela(tela, sw, sh, sw * 4, @intCast(i), @intCast(i * 33));
        const c0 = cpuUs();
        const r = cu.reduz(tela, sw, sh, sw * 4, w, h) orelse return error.CudaFalhou;
        try cod.codificaDev(r.dev, r.pitch, .bgrx, false, @intCast(i * 33), &v);
        cpu += cpuUs() - c0;
    }
    try t.expectEqual(@as(u32, n), v.imagens);
    try t.expectEqual(@as(u32, 0), v.sem_cabecalho);
    try t.expectEqual(@as(u32, w), v.w);
    // A redução da placa é a da CPU (o verde médio de cada linha bate).
    const red = try gpa.alloc(u8, w * h * 4);
    defer gpa.free(red);
    try t.expect(cu.baixa(red));
    var cv = tf.Conversor.init(gpa);
    defer cv.deinit();
    const yuv = try gpa.alloc(u8, fmt.tamanhoI420(w, h));
    defer gpa.free(yuv);
    try cv.converte(.{ .px = tela, .w = sw, .h = sh, .passo = sw * 4, .formato = .bgrx }, yuv, w, h);
    var dif: u64 = 0;
    for (0..h) |y| {
        var a: u64 = 0;
        var b: u64 = 0;
        for (0..w) |x| {
            const px = red[(y * w + x) * 4 ..];
            a += fmt.yuv(px[2], px[1], px[0])[0];
            b += yuv[y * w + x];
        }
        dif += @abs(@as(i64, @intCast(a / w)) - @as(i64, @intCast(b / w)));
    }
    try t.expect(dif / h < 6);
    // O outro caminho: o swscale reduz para I420 na CPU e o NVENC lê o I420.
    const sapi = fft.Api.fill(&libs, ffc.Libs.lookup) orelse return error.SkipZigTest;
    var esc = fft.Escala.init(&sapi);
    defer esc.fecha();
    var cpu_sws: u64 = 0;
    for (0..n) |i| {
        tf.atualizaTela(tela, sw, sh, sw * 4, @intCast(i + n), @intCast((i + n) * 33));
        const c0 = cpuUs();
        try t.expect(esc.converte(.{ .px = tela, .w = sw, .h = sh, .passo = sw * 4, .formato = .bgrx }, yuv, w, h));
        try cod.codificaI420(yuv, false, @intCast((i + n) * 33), &v);
        cpu_sws += cpuUs() - c0;
    }
    try t.expectEqual(@as(u32, 2 * n), v.imagens);
    std.debug.print("\n[medida] 1440p→1080p: na placa (CUDA) + NVENC {d:.2} ms de processador por quadro; swscale para I420 + NVENC {d:.2} ms\n", .{ @as(f64, @floatFromInt(cpu)) / 1000.0 / n, @as(f64, @floatFromInt(cpu_sws)) / 1000.0 / n });
}

test "codificador: só o processador nunca abre a placa" {
    var libs = ffc.Libs.abre() orelse return error.SkipZigTest;
    defer libs.fecha();
    const capi = ffc.Api.fill(&libs, ffc.Libs.lookup) orelse return error.SkipZigTest;
    var cod = Codificador.abre(&capi, .{ .codec = .h264, .w = 320, .h = 240, .fps = 30, .taxa = 500_000, .modo = .processador }) catch |e| switch (e) {
        error.SemCodificador => return error.SkipZigTest,
        else => return e,
    };
    defer cod.fecha();
    try t.expect(!cod.naPlaca());
    try t.expect(!cod.aceitaBgrx());
    // Sem o FFmpeg, só a placa: o processador não tem como abrir.
    try t.expectError(error.SemFfmpeg, Codificador.abre(null, .{ .codec = .h264, .w = 320, .h = 240, .fps = 30, .taxa = 500_000, .modo = .processador }));
}
