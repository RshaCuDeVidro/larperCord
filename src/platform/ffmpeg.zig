//! FFmpeg do sistema, carregado só quando algo precisa dele (um vídeo vai
//! tocar, um GIF do Tenor só existe em MP4): SDL_LoadObject, sem dependência
//! de build nem de execução. Sem FFmpeg instalado, vídeo abre no navegador.
//!
//! E solto de novo: quem usa pega um uso (`pega`/`solta`, ou um `Uso` para quem segura
//! por mais tempo) e, sem ninguém usando há `ocioso_ms`, o tique do app descarrega as
//! bibliotecas (`soltarSeOcioso`); o próximo uso carrega de novo. A conta é de
//! platform/ffmpeg_uso.zig. Os codecs que ele decodifica e codifica ficam guardados
//! (`codecsGuardados`): a call anuncia o vídeo sem carregar nada.
//!
//! Os protótipos estão declarados aqui à mão. As structs do FFmpeg são
//! opacas para nós; os poucos campos que lemos (o começo de AVFrame,
//! AVPacket, AVStream, AVFormatContext e AVIOContext) estão nos deslocamentos
//! das versões conhecidas abaixo, conferidas com avformat_version() e cia.
//! Versão desconhecida = recusa (melhor abrir no navegador do que ler lixo).
//! O resto vem de funções e de AVOptions ("ar", "ch_layout"), que não
//! dependem do layout.
//!
//! Onde procura: a pasta escolhida nas Configurações, a do "Baixar FFmpeg", a
//! busca do sistema pelo nome e, no Windows, cada pasta do PATH. Sem achar, o
//! `Diag` diz o que tinha em cada lugar (ver ffmpeg_busca.zig).
const std = @import("std");
const c = @import("c");

pub const Frame = opaque {};
pub const Packet = opaque {};
pub const FormatCtx = opaque {};
pub const CodecCtx = opaque {};
pub const Codec = opaque {};
pub const Stream = opaque {};
pub const IoCtx = opaque {};
pub const Sws = opaque {};
pub const Rational = extern struct { num: c_int, den: c_int };
/// AVChannelLayout (igual desde a libavutil 57).
pub const ChLayout = extern struct { order: c_int = 0, nb_channels: c_int = 0, u: u64 = 0, opaque_: ?*anyopaque = null };

pub const err_again: c_int = -11; // AVERROR(EAGAIN)
pub const err_eof: c_int = -@as(c_int, 'E' | @as(c_int, 'O') << 8 | @as(c_int, 'F') << 16 | @as(c_int, ' ') << 24);
pub const err_exit: c_int = -@as(c_int, 'E' | @as(c_int, 'X') << 8 | @as(c_int, 'I') << 16 | @as(c_int, 'T') << 24);
pub const err_io: c_int = -5; // AVERROR(EIO)
pub const nopts: i64 = std.math.minInt(i64);
pub const seek_size: c_int = 0x10000;
const seek_force: c_int = 0x20000;
const media_video: c_int = 0;
const media_audio: c_int = 1;
const sws_bilinear: c_int = 2;
const log_quiet: c_int = -8;
/// AVSampleFormat (valores fixos desde sempre).
const SampleFmt = enum(c_int) { s16 = 1, s32 = 2, flt = 3, s16p = 6, s32p = 7, fltp = 8, _ };

pub const ReadFn = *const fn (?*anyopaque, [*]u8, c_int) callconv(.c) c_int;
pub const SeekFn = *const fn (?*anyopaque, i64, c_int) callconv(.c) i64;

/// Funções que usamos (o nome do campo é o símbolo).
pub const Api = struct {
    avutil_version: *const fn () callconv(.c) c_uint,
    av_frame_alloc: *const fn () callconv(.c) ?*Frame,
    av_frame_free: *const fn (*?*Frame) callconv(.c) void,
    av_malloc: *const fn (usize) callconv(.c) ?*anyopaque,
    av_free: *const fn (?*anyopaque) callconv(.c) void,
    av_log_set_level: *const fn (c_int) callconv(.c) void,
    av_opt_set: *const fn (*anyopaque, [*:0]const u8, [*:0]const u8, c_int) callconv(.c) c_int,
    av_opt_set_int: *const fn (*anyopaque, [*:0]const u8, i64, c_int) callconv(.c) c_int,
    av_opt_get_int: *const fn (*anyopaque, [*:0]const u8, c_int, *i64) callconv(.c) c_int,
    av_opt_get_chlayout: *const fn (*anyopaque, [*:0]const u8, c_int, *ChLayout) callconv(.c) c_int,
    av_channel_layout_uninit: *const fn (*ChLayout) callconv(.c) void,
    av_get_pix_fmt: *const fn ([*:0]const u8) callconv(.c) c_int,

    avcodec_version: *const fn () callconv(.c) c_uint,
    avcodec_alloc_context3: *const fn (?*const Codec) callconv(.c) ?*CodecCtx,
    avcodec_free_context: *const fn (*?*CodecCtx) callconv(.c) void,
    avcodec_parameters_to_context: *const fn (*CodecCtx, *const anyopaque) callconv(.c) c_int,
    avcodec_open2: *const fn (*CodecCtx, ?*const Codec, ?*anyopaque) callconv(.c) c_int,
    avcodec_send_packet: *const fn (*CodecCtx, ?*const Packet) callconv(.c) c_int,
    avcodec_receive_frame: *const fn (*CodecCtx, *Frame) callconv(.c) c_int,
    avcodec_flush_buffers: *const fn (*CodecCtx) callconv(.c) void,
    av_packet_alloc: *const fn () callconv(.c) ?*Packet,
    av_packet_free: *const fn (*?*Packet) callconv(.c) void,
    av_packet_unref: *const fn (*Packet) callconv(.c) void,
    av_packet_move_ref: *const fn (*Packet, *Packet) callconv(.c) void,

    avformat_version: *const fn () callconv(.c) c_uint,
    avformat_alloc_context: *const fn () callconv(.c) ?*FormatCtx,
    avformat_open_input: *const fn (*?*FormatCtx, ?[*:0]const u8, ?*const anyopaque, ?*anyopaque) callconv(.c) c_int,
    avformat_find_stream_info: *const fn (*FormatCtx, ?*anyopaque) callconv(.c) c_int,
    avformat_close_input: *const fn (*?*FormatCtx) callconv(.c) void,
    avformat_free_context: *const fn (?*FormatCtx) callconv(.c) void,
    av_find_best_stream: *const fn (*FormatCtx, c_int, c_int, c_int, ?*?*const Codec, c_int) callconv(.c) c_int,
    av_read_frame: *const fn (*FormatCtx, *Packet) callconv(.c) c_int,
    av_seek_frame: *const fn (*FormatCtx, c_int, i64, c_int) callconv(.c) c_int,
    avio_alloc_context: *const fn ([*]u8, c_int, c_int, ?*anyopaque, ?ReadFn, ?*const anyopaque, ?SeekFn) callconv(.c) ?*IoCtx,
    avio_context_free: *const fn (*?*IoCtx) callconv(.c) void,

    sws_getCoefficients: *const fn (c_int) callconv(.c) [*c]const c_int,
    sws_setColorspaceDetails: *const fn (*Sws, [*c]const c_int, c_int, [*c]const c_int, c_int, c_int, c_int, c_int) callconv(.c) c_int,
    swscale_version: *const fn () callconv(.c) c_uint,
    sws_getContext: *const fn (c_int, c_int, c_int, c_int, c_int, c_int, c_int, ?*anyopaque, ?*anyopaque, ?*const f64) callconv(.c) ?*Sws,
    sws_scale: *const fn (*Sws, [*]const ?[*]const u8, [*]const c_int, c_int, c_int, [*]const ?[*]u8, [*]const c_int) callconv(.c) c_int,
    sws_freeContext: *const fn (?*Sws) callconv(.c) void,
};

/// Versões com o layout conferido (FFmpeg 9, 8 e 7, em ffmpeg_busca.zig). Os
/// campos que lemos estão no mesmo lugar nas três (o `duration` do
/// AVFormatContext só foi conferido na 63; nas outras não é lido).
const busca = @import("ffmpeg_busca.zig");
const Set = busca.Set;
const sets = busca.sets;

var api: Api = undefined;
var loaded: Set = undefined;
/// As bibliotecas carregadas (o vídeo das calls procura as funções dele nelas).
var loaded_libs: [4]*c.SDL_SharedObject = undefined;
/// O swresample de uma pasta fora do sistema (Linux), carregado antes das outras.
var loaded_extra: ?*c.SDL_SharedObject = null;
var rgba_fmt: c_int = -1;
const ffcor = @import("ffmpeg_cor.zig");
const video_cor = @import("../core/video_cor.zig");
var cor_fmts: ffcor.Formatos = .{ .i420 = -1, .i420j = -1, .nv12 = -1 };

const uso = @import("ffmpeg_uso.zig");
var carga: uso.Carga = .{};
/// Sem ninguém usando por isso, as bibliotecas saem da memória (o tique do app confere).
pub const ocioso_ms: i64 = 15_000;

fn agora() i64 {
    return @intCast(c.SDL_GetTicks());
}

fn esperaCarga() void {
    c.SDL_Delay(1);
}

fn carregaTudo(_: void) bool {
    const ok = loadAll();
    if (ok) std.log.info("ffmpeg: carregado (libavformat {d}, {t})", .{ loaded.lavf, source });
    return ok;
}

/// O FFmpeg carregado, contando um uso (de qualquer thread; carrega se preciso). Cada
/// `pega` que não voltou null tem um `solta` depois de fechar o que abriu com ele. null =
/// não tem (ou é de uma versão que não conhecemos).
pub fn pega() ?*const Api {
    return if (carga.pega(agora(), {}, carregaTudo, esperaCarga)) &api else null;
}

pub fn solta() void {
    carga.solta(agora());
}

const pegaUm = pega;
const soltaUm = solta;

/// Tem FFmpeg? Procura (e carrega) se ainda não sabe; não fica segurando nada.
pub fn tem() bool {
    if (pega() == null) return false;
    solta();
    return true;
}

/// Um uso que dura (um decodificador, um codificador, a captura da tela): `pega` uma vez,
/// `solta` no fim, depois de fechar o que abriu.
pub const Uso = struct {
    ativo: bool = false,

    pub fn pega(u: *Uso) ?*const Api {
        if (u.ativo) return &api;
        const a = pegaUm() orelse return null;
        u.ativo = true;
        return a;
    }

    pub fn solta(u: *Uso) void {
        if (!u.ativo) return;
        u.ativo = false;
        soltaUm();
    }
};

/// O tique do app (a cada poucos segundos, de qualquer thread): ninguém usou o FFmpeg nos
/// últimos `ocioso_ms` e ele sai da memória. true = soltou.
pub fn soltarSeOcioso() bool {
    return carga.soltaSeOcioso(agora(), ocioso_ms, false, descarregaTudo);
}

/// A call acabou: sem ninguém usando agora, sai já (sem esperar `ocioso_ms`).
pub fn soltarSemUso() bool {
    return carga.soltaSeOcioso(agora(), 0, true, descarregaTudo);
}

/// As bibliotecas estão na memória agora?
pub fn carregado() bool {
    return carga.carregado();
}

/// Ninguém tem um uso (garantido por `Carga`): as funções guardadas das outras partes
/// também deixam de valer, e o próximo uso procura tudo de novo.
fn descarregaTudo(fim_da_call: bool) void {
    video_state.store(0, .release);
    cod_state.store(0, .release);
    tela_state.store(0, .release);
    unload(&loaded_libs);
    if (loaded_extra) |l| c.SDL_UnloadObject(l);
    loaded_extra = null;
    if (fim_da_call) {
        std.log.info("ffmpeg: solto (a call acabou e ninguém usava)", .{});
    } else std.log.info("ffmpeg: solto (ninguém usou por {d} s)", .{@divTrunc(ocioso_ms, 1000)});
}

/// Onde o botão "Baixar FFmpeg" do Windows deixa as bibliotecas.
pub fn localDir(buf: []u8) ?[]const u8 {
    var hb: [400]u8 = undefined;
    const base = @import("sys.zig").cacheHome(&hb) orelse return null;
    return std.fmt.bufPrint(buf, "{s}/larpercord/ffmpeg", .{base}) catch null;
}

/// Windows: a pasta das DLLs entra na busca só enquanto elas carregam (as que elas pedem,
/// como o swresample que o avcodec carrega, saem de lá); fora isso, o LoadLibrary só olha a
/// System32 (platform/dll_pasta.zig).
var pasta_dll: @import("dll_pasta.zig").Pasta = .{};

/// Depois de instalar: se não tinha achado, procura de novo no próximo uso.
pub fn forget() void {
    carga.esquece();
    esqueceCodecs();
}

/// Já se sabe se tem FFmpeg? (null = ainda não tentou carregar). Carregado ou solto por
/// falta de uso, é true: o próximo uso carrega de novo.
pub fn known() ?bool {
    return carga.tem();
}

// --- A pasta escolhida -------------------------------------------------------------

/// A pasta escolhida em Configurações → Chat → Vídeos (vazia = nenhuma): vem antes
/// de todo outro lugar. Escrita pela interface, lida por quem carrega.
var dir_lock: std.atomic.Value(bool) = .init(false);
var dir_buf: [256]u8 = undefined;
var dir_len: usize = 0;

fn lockFlag(f: *std.atomic.Value(bool)) void {
    while (f.swap(true, .acquire)) std.atomic.spinLoopHint();
}

/// Barato se nada mudou (o app chama a cada quadro com o valor das configurações).
/// Vale na próxima procura: com o FFmpeg já carregado, só ao abrir o app de novo.
pub fn setDir(dir: []const u8) void {
    lockFlag(&dir_lock);
    defer dir_lock.store(false, .release);
    const n = @min(dir.len, dir_buf.len);
    if (n == dir_len and std.mem.eql(u8, dir_buf[0..n], dir[0..n])) return;
    @memcpy(dir_buf[0..n], dir[0..n]);
    dir_len = n;
    // Outra pasta pode ter outro FFmpeg: os codecs guardados não valem mais.
    esqueceCodecs();
}

pub fn chosenDir(out: *[256]u8) []const u8 {
    lockFlag(&dir_lock);
    defer dir_lock.store(false, .release);
    @memcpy(out[0..dir_len], dir_buf[0..dir_len]);
    return out[0..dir_len];
}

/// É um arquivo? (O SDL entende UTF-8 também nos caminhos do Windows.)
pub fn isFile(path: [:0]const u8) bool {
    var info: c.SDL_PathInfo = undefined;
    return c.SDL_GetPathInfo(path.ptr, &info) and info.type == c.SDL_PATHTYPE_FILE;
}

/// O que tem numa pasta (para conferir a escolhida antes de guardar).
pub fn checkDir(dir: []const u8) busca.Check {
    return busca.check(dir, busca.native, isFile);
}

// --- Diagnóstico -------------------------------------------------------------------

/// Um caminho ou uma mensagem do sistema (tamanho fixo: o diagnóstico é copiado inteiro).
pub const Note = struct {
    len: u16 = 0,
    buf: [320]u8 = undefined,

    pub fn slice(t: *const Note) []const u8 {
        return t.buf[0..t.len];
    }

    fn set(t: *Note, s: []const u8) void {
        const n = @min(s.len, t.buf.len);
        @memcpy(t.buf[0..n], s[0..n]);
        t.len = @intCast(n);
    }
};

/// Por que o FFmpeg não carregou: o que tem na pasta escolhida, no PATH e nas
/// pastas do sistema (mostrado em Configurações → Chat → Vídeos).
pub const Diag = struct {
    /// LARPER_NO_FFMPEG: nada carregou de propósito.
    disabled: bool = false,
    /// O que tem na pasta escolhida (null = nenhuma).
    chosen: ?busca.Check = null,
    /// A primeira pasta do PATH com o ffmpeg (vazia = nenhuma) e o que tem nela.
    exe_dir: Note = .{},
    exe_check: busca.Check = .nothing,
    /// Linux: o melhor achado nas pastas de bibliotecas do sistema, e onde.
    system: busca.Check = .nothing,
    system_dir: Note = .{},
    /// Uma versão que o app não conhece (major do libavformat; 0 = nenhuma) e onde.
    other: u32 = 0,
    other_dir: Note = .{},
    /// Uma biblioteca que existe e não carregou, e o motivo dado pelo sistema.
    failed_file: Note = .{},
    failed_why: Note = .{},
    /// Carregou, mas o libavformat diz outro número do que o nome do arquivo (0 = não).
    mismatch: u32 = 0,
};

var diag: Diag = .{};
var diag_lock: std.atomic.Value(bool) = .init(false);

/// O diagnóstico da última procura (copiado: outra procura pode começar enquanto a
/// tela lê). Achando, ele ainda diz por que a pasta escolhida não serviu.
pub fn diagnosis(out: *Diag) void {
    lockFlag(&diag_lock);
    defer diag_lock.store(false, .release);
    out.* = diag;
}

/// QA: com LARPER_NO_FFMPEG, o diagnóstico olha este PATH em vez de nenhum.
pub var qa_path: ?[]const u8 = null;

pub const Source = enum { system, chosen, path };
var source: Source = .system;
var source_dir: Note = .{};

/// De onde veio o FFmpeg carregado (só com `known() == true`).
pub fn loadedSource() Source {
    return source;
}

/// A pasta de onde ele veio (vazia: pelo nome, na busca do sistema).
pub fn loadedDir() []const u8 {
    return source_dir.slice();
}

/// A versão do FFmpeg carregado (7, 8, 9).
pub fn loadedVersion() u32 {
    return busca.ffmpegVersion(loaded.lavf);
}

// --- Procura -----------------------------------------------------------------------

fn loadAll() bool {
    var dg: Diag = .{};
    const ok = search(&dg);
    lockFlag(&diag_lock);
    defer diag_lock.store(false, .release);
    diag = dg;
    return ok;
}

/// Na ordem: a pasta escolhida; a do "Baixar FFmpeg" e a busca do sistema pelo nome;
/// no Windows, cada pasta do PATH com as DLLs. Não achando, anota o porquê.
fn search(dg: *Diag) bool {
    // LARPER_NO_FFMPEG=1 finge que não tem (para testar o caminho do navegador): nada
    // carrega, mas a pasta escolhida e o PATH do QA (`qa_path`) entram no diagnóstico.
    const off = c.SDL_getenv("LARPER_NO_FFMPEG") != null;
    dg.disabled = off;
    var cb: [256]u8 = undefined;
    const chosen = chosenDir(&cb);
    if (chosen.len > 0) {
        const ch = checkDir(chosen);
        dg.chosen = ch;
        switch (ch) {
            .ok => |s| if (!off and loadFrom(chosen, s, dg)) return done(s, .chosen, chosen),
            else => {},
        }
    }
    if (!off) {
        if (busca.native == .windows) {
            // Com a busca segura de DLLs (platform/dll_pasta.zig), o nome sozinho só acha a
            // System32: a pasta do "Baixar FFmpeg" e a do executável vão pelo caminho inteiro.
            var ub: [512]u8 = undefined;
            if (localDir(&ub)) |d| switch (checkDir(d)) {
                .ok => |s| if (loadFrom(d, s, dg)) return done(s, .system, ""),
                else => {},
            };
            if (c.SDL_GetBasePath()) |bp| {
                const d = std.mem.trimEnd(u8, std.mem.span(bp), "\\/");
                switch (checkDir(d)) {
                    .ok => |s| if (loadFrom(d, s, dg)) return done(s, .system, ""),
                    else => {},
                }
            }
        }
        for (sets) |s| if (loadSet(s, null, dg)) return done(s, .system, "");
    }
    const path_env: PathEnv = if (off) .{ .text = qa_path orelse "" } else .get();
    defer path_env.deinit();
    const scan = busca.scanPath(path_env.text, busca.native, isFile);
    // A busca do LoadLibrary pode não olhar o PATH (a busca segura de DLLs): cada
    // pasta dele com as DLLs vai pelo caminho inteiro.
    if (!off and busca.native == .windows) if (scan.libs_dir) |dir| if (loadFrom(dir, scan.libs, dg)) return done(scan.libs, .path, dir);
    if (scan.exe_dir) |e| {
        dg.exe_dir.set(e);
        dg.exe_check = scan.exe_check;
    }
    if (scan.other_dir) |o| {
        dg.other = scan.other;
        dg.other_dir.set(o);
    }
    if (!off and busca.native == .linux) systemLibs(dg);
    return false;
}

fn done(s: Set, src: Source, dir: []const u8) bool {
    loaded = s;
    source = src;
    source_dir.set(dir);
    rgba_fmt = api.av_get_pix_fmt("rgba");
    cor_fmts = .acha(&api);
    if (rgba_fmt < 0) return false;
    if (c.SDL_getenv("LARPER_DEBUG_MEDIA") == null and !@import("debug_log.zig").isOn()) {
        api.av_log_set_level(log_quiet);
    } else std.log.info("ffmpeg: libavformat {d} ({t})", .{ s.lavf, src });
    return true;
}

/// O PATH do processo. No Windows pela API, que não diferencia maiúsculas: lá o
/// nome costuma ser "Path".
pub const PathEnv = struct {
    text: []const u8,
    owned: ?[]u8 = null,

    pub fn get() PathEnv {
        const alloc = std.heap.c_allocator;
        if (busca.native == .windows) {
            const GetEnvironmentVariableW = @extern(*const fn ([*:0]const u16, ?[*]u16, u32) callconv(.winapi) u32, .{ .name = "GetEnvironmentVariableW", .library_name = "kernel32" });
            const name = std.unicode.utf8ToUtf16LeStringLiteral("PATH");
            const need = GetEnvironmentVariableW(name, null, 0);
            if (need == 0) return .{ .text = "" };
            const w = alloc.alloc(u16, need) catch return .{ .text = "" };
            defer alloc.free(w);
            const got = GetEnvironmentVariableW(name, w.ptr, need);
            if (got == 0 or got >= need) return .{ .text = "" };
            const s = std.unicode.wtf16LeToWtf8Alloc(alloc, w[0..got]) catch return .{ .text = "" };
            return .{ .text = s, .owned = s };
        }
        const p = c.SDL_getenv("PATH") orelse return .{ .text = "" };
        const s = alloc.dupe(u8, std.mem.span(p)) catch return .{ .text = "" };
        return .{ .text = s, .owned = s };
    }

    pub fn deinit(p: PathEnv) void {
        if (p.owned) |s| std.heap.c_allocator.free(s);
    }
};

/// Onde as distribuições põem as bibliotecas: só para dizer qual versão o sistema tem.
const triple = @tagName(@import("builtin").cpu.arch) ++ "-linux-gnu";
const lib_dirs = [_][]const u8{ "/usr/lib", "/usr/lib64", "/usr/lib/" ++ triple, "/lib/" ++ triple, "/usr/local/lib", "/lib64", "/lib" };

fn systemLibs(dg: *Diag) void {
    for (lib_dirs) |dir| {
        const ch = busca.check(dir, .linux, isFile);
        const better = switch (ch) {
            .ok => dg.system != .ok,
            .incomplete => dg.system != .ok and dg.system != .incomplete,
            else => false,
        };
        if (better) {
            dg.system = ch;
            dg.system_dir.set(dir);
        }
        if (ch == .unsupported and dg.other == 0) {
            dg.other = ch.unsupported;
            dg.other_dir.set(dir);
        }
    }
}

/// Uma pasta com um conjunto inteiro: cada biblioteca pelo caminho inteiro.
fn loadFrom(dir: []const u8, s: Set, dg: *Diag) bool {
    pasta_dll.usa(dir);
    defer pasta_dll.solta();
    // Linux: uma .so de fora das pastas do sistema só acha as irmãs que já estão
    // carregadas. O swresample, que o avcodec pede, vai antes (o mais novo da pasta).
    var extra: ?*c.SDL_SharedObject = null;
    if (busca.native == .linux) {
        var m: u32 = 12;
        while (m >= 3 and extra == null) : (m -= 1) {
            var nb: [48]u8 = undefined;
            var pb: [640]u8 = undefined;
            const name = busca.libFile(&nb, .linux, "swresample", m) orelse continue;
            const path = busca.join(&pb, dir, name) orelse continue;
            if (isFile(path)) extra = c.SDL_LoadObject(path.ptr);
        }
    }
    if (loadSet(s, dir, dg)) {
        loaded_extra = extra;
        return true;
    }
    if (extra) |l| c.SDL_UnloadObject(l);
    return false;
}

/// O que não carregou e por quê, se o arquivo existe. Pelo nome, no Windows não dá
/// para separar "não existe" de "falta uma DLL que ela pede" (é o mesmo erro 126).
fn noteFailure(dg: *Diag, name: []const u8, file: []const u8, from_dir: bool) void {
    if (dg.failed_file.len > 0) return;
    const err = std.mem.span(c.SDL_GetError());
    if (!from_dir and (busca.native == .windows or busca.loadErrorIsMissing(err, name))) return;
    dg.failed_file.set(file);
    // A mensagem do Windows vem com a quebra de linha do FormatMessage.
    dg.failed_why.set(std.mem.trim(u8, busca.loadErrorReason(err), " \t\r\n"));
}

fn unload(libs: []const *c.SDL_SharedObject) void {
    for (libs) |l| c.SDL_UnloadObject(l);
}

/// As quatro bibliotecas de `s`, pelo nome (a busca do sistema) ou de `dir`.
fn loadSet(s: Set, dir: ?[]const u8, dg: *Diag) bool {
    var libs: [4]*c.SDL_SharedObject = undefined;
    var n: usize = 0;
    // (Carregado fica até ninguém usar por `ocioso_ms`: ver `soltarSeOcioso`.)
    for (std.enums.values(busca.Lib)) |lib| {
        var nb: [48]u8 = undefined;
        var pb: [640]u8 = undefined;
        const name = busca.libFile(&nb, busca.native, @tagName(lib), busca.major(s, lib)).?;
        const file = if (dir) |dd| busca.join(&pb, dd, name) orelse {
            unload(libs[0..n]);
            return false;
        } else name;
        libs[n] = c.SDL_LoadObject(file.ptr) orelse {
            noteFailure(dg, name, file, dir != null);
            unload(libs[0..n]);
            return false;
        };
        n += 1;
    }
    var tmp: Api = undefined;
    const info = @typeInfo(Api).@"struct";
    inline for (info.field_names, info.field_types) |fname, ftype| {
        const sym: [*:0]const u8 = fname ++ "";
        const p = for (libs) |l| {
            if (c.SDL_LoadFunction(l, sym)) |f| break f;
        } else null;
        @field(tmp, fname) = @as(ftype, @ptrCast(p orelse {
            unload(&libs);
            return false;
        }));
    }
    // O soname bate, mas confere a versão de verdade.
    const ok = tmp.avformat_version() >> 16 == s.lavf and tmp.avcodec_version() >> 16 == s.lavc and
        tmp.avutil_version() >> 16 == s.lavu and tmp.swscale_version() >> 16 == s.sws;
    if (!ok) {
        if (dg.mismatch == 0) dg.mismatch = s.lavf;
        unload(&libs);
        return false;
    }
    api = tmp;
    loaded_libs = libs;
    return true;
}

// --- O vídeo das calls (platform/ffmpeg_video.zig) ---------------------------------

const ffv = @import("ffmpeg_video.zig");
var video_api: ffv.Api = undefined;
/// 0 = não tentou, 2 = pronto, 3 = falta alguma função.
var video_state: std.atomic.Value(u8) = .init(0);
var video_lock: std.atomic.Value(bool) = .init(false);

fn lookupSym(libs: *const [4]*c.SDL_SharedObject, name: [:0]const u8) ?*anyopaque {
    for (libs) |l| if (c.SDL_LoadFunction(l, name.ptr)) |f| return @ptrFromInt(@intFromPtr(f));
    return null;
}

/// As funções do vídeo das calls, carregando o FFmpeg se preciso (com um uso em `u`, solto
/// por quem chama). null: sem FFmpeg, ou um FFmpeg sem alguma delas.
pub fn videoApi(u: *Uso) ?*const ffv.Api {
    _ = u.pega() orelse return null;
    switch (video_state.load(.acquire)) {
        2 => return &video_api,
        3 => return null,
        else => {},
    }
    lockFlag(&video_lock);
    defer video_lock.store(false, .release);
    if (video_state.load(.acquire) == 0) {
        if (ffv.Api.fill(&loaded_libs, lookupSym)) |a| {
            video_api = a;
            video_state.store(2, .release);
        } else video_state.store(3, .release);
    }
    return if (video_state.load(.acquire) == 2) &video_api else null;
}

// --- O autoteste do VA-API (platform/codificador.zig) ------------------------------

var autoteste_ligado: std.atomic.Value(bool) = .init(false);

/// O decodificador que confere o primeiro H.264 do VA-API: um uso do FFmpeg só durante o
/// autoteste (solto em `autotesteSolta`).
fn autotestePega() ?*const ffv.Api {
    var u: Uso = .{};
    const a = videoApi(&u);
    if (a == null) u.solta();
    return a;
}

fn autotesteSolta() void {
    solta();
}

/// Liga o autoteste do encoder do VA-API ao decodificador do FFmpeg (uma vez; sem FFmpeg, o
/// autoteste confere só os NALs).
pub fn ligaAutotestePlaca() void {
    if (autoteste_ligado.swap(true, .acq_rel)) return;
    @import("codificador.zig").ligaAutoteste(.{ .pega = autotestePega, .solta = autotesteSolta });
}

// --- A nossa câmera (platform/ffmpeg_codifica.zig) ----------------------------------

const ffc = @import("ffmpeg_codifica.zig");
var cod_api: ffc.Api = undefined;
var cod_state: std.atomic.Value(u8) = .init(0);
var cod_lock: std.atomic.Value(bool) = .init(false);

/// As funções de codificar a câmera, carregando o FFmpeg se preciso (com um uso em `u`).
/// null: sem FFmpeg, ou um FFmpeg sem alguma delas.
pub fn codificaApi(u: *Uso) ?*const ffc.Api {
    _ = u.pega() orelse return null;
    switch (cod_state.load(.acquire)) {
        2 => return &cod_api,
        3 => return null,
        else => {},
    }
    lockFlag(&cod_lock);
    defer cod_lock.store(false, .release);
    if (cod_state.load(.acquire) == 0) {
        if (ffc.Api.fill(&loaded_libs, lookupSym)) |a| {
            cod_api = a;
            cod_state.store(2, .release);
        } else cod_state.store(3, .release);
    }
    return if (cod_state.load(.acquire) == 2) &cod_api else null;
}

// --- A nossa tela (platform/ffmpeg_tela.zig) ---------------------------------------

const fft = @import("ffmpeg_tela.zig");
var tela_api: fft.Api = undefined;
var tela_state: std.atomic.Value(u8) = .init(0);
var tela_lock: std.atomic.Value(bool) = .init(false);

/// O swscale da tela que compartilhamos, carregando o FFmpeg se preciso (com um uso em
/// `u`). null: sem FFmpeg.
pub fn telaApi(u: *Uso) ?*const fft.Api {
    _ = u.pega() orelse return null;
    switch (tela_state.load(.acquire)) {
        2 => return &tela_api,
        3 => return null,
        else => {},
    }
    lockFlag(&tela_lock);
    defer tela_lock.store(false, .release);
    if (tela_state.load(.acquire) == 0) {
        if (fft.Api.fill(&loaded_libs, lookupSym)) |a| {
            tela_api = a;
            tela_state.store(2, .release);
        } else tela_state.store(3, .release);
    }
    return if (tela_state.load(.acquire) == 2) &tela_api else null;
}

// --- Os codecs, guardados (o anúncio do vídeo nas calls) ---------------------------

/// O que este FFmpeg decodifica e codifica no vídeo das calls.
pub const Codecs = struct {
    h264: bool = false,
    vp8: bool = false,
    av1: bool = false,
    enc_h264: bool = false,
    enc_vp8: bool = false,
};

var codecs_lock: std.atomic.Value(bool) = .init(false);
var codecs_ok = false;
var codecs_val: Codecs = .{};

/// Os codecs da última vez que o FFmpeg carregou, sem carregar nada (null: ainda não se
/// sabe). A thread de voz só olha aqui: o dlopen não pode segurar o áudio.
pub fn codecsGuardados() ?Codecs {
    lockFlag(&codecs_lock);
    defer codecs_lock.store(false, .release);
    return if (codecs_ok) codecs_val else null;
}

fn esqueceCodecs() void {
    lockFlag(&codecs_lock);
    defer codecs_lock.store(false, .release);
    codecs_ok = false;
}

/// Os codecs, carregando o FFmpeg se ainda não se sabe (fora da thread de voz). Guardados,
/// ficam valendo com as bibliotecas soltas. null: sem FFmpeg (ou sem as funções do vídeo).
pub fn codecsVideo() ?Codecs {
    if (codecsGuardados()) |k| return k;
    var u: Uso = .{};
    defer u.solta();
    const va = videoApi(&u) orelse return null;
    const o = ffv.oferta(va);
    var k: Codecs = .{ .h264 = o.h264, .vp8 = o.vp8, .av1 = o.av1 };
    // O que dá para codificar (a nossa câmera): só procura os nomes, não abre nada.
    if (codificaApi(&u)) |ca| {
        const d = ffc.disponiveis(ca, vaNvidia());
        k.enc_h264 = d.h264;
        k.enc_vp8 = d.vp8;
    }
    lockFlag(&codecs_lock);
    defer codecs_lock.store(false, .release);
    codecs_val = k;
    codecs_ok = true;
    return k;
}

// --- A placa de vídeo (VA-API) -----------------------------------------------------

/// 0 = não olhou, 1 = não é, 2 = é.
var va_nvidia: std.atomic.Value(u8) = .init(0);

/// O VA-API deste computador vai pelo driver da NVIDIA (nvidia-vaapi-driver, com o CUDA
/// por baixo)? Abrir a placa ali carrega o CUDA e uns 50 MB que não saem mais da memória,
/// nem soltando o FFmpeg (medido numa GTX 1050 Ti, driver 580): o vídeo pequeno fica no
/// processador. Olha o LIBVA_DRIVER_NAME e o fabricante do primeiro nó de render, que é o
/// que o FFmpeg abre; sem carregar nada.
pub fn vaNvidia() bool {
    if (@import("builtin").os.tag != .linux) return false;
    switch (va_nvidia.load(.acquire)) {
        1 => return false,
        2 => return true,
        else => {},
    }
    const env: ?[]const u8 = if (c.SDL_getenv("LIBVA_DRIVER_NAME")) |e| std.mem.span(e) else null;
    var vb: [16]u8 = undefined;
    var n: u8 = 0;
    const vendor: ?[]const u8 = while (n < 8) : (n += 1) {
        var pb: [64]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&pb, "/sys/class/drm/renderD{d}/device/vendor", .{128 + @as(u32, n)}, 0) catch break null;
        var size: usize = 0;
        const data = c.SDL_LoadFile(path.ptr, &size) orelse continue;
        defer c.SDL_free(data);
        const k = @min(size, vb.len);
        @memcpy(vb[0..k], @as([*]const u8, @ptrCast(data))[0..k]);
        break vb[0..k];
    } else null;
    const sim = ffv.vaDaNvidia(env, vendor);
    va_nvidia.store(if (sim) 2 else 1, .release);
    return sim;
}

var fornecedor_dito = std.atomic.Value(bool).init(false);

/// Um decodificador abriu a placa pelo VA-API (`dev`, o AVBufferRef do dispositivo): diz no
/// registro qual driver respondeu (uma vez) e, se é o da NVIDIA que `vaNvidia` não previu,
/// passa a tratar como NVIDIA. Lê AVBufferRef.data (byte 8), AVHWDeviceContext.hwctx (16,
/// libavutil 59 a 61) e AVVAAPIDeviceContext.display (0), e pergunta ao libva.
pub fn vaConfere(dev: *anyopaque) void {
    if (@import("builtin").os.tag != .linux) return;
    if (fornecedor_dito.swap(true, .acq_rel)) return;
    if (loaded.lavu < 59 or loaded.lavu > 61) return;
    const lib = c.SDL_LoadObject("libva.so.2") orelse return;
    defer c.SDL_UnloadObject(lib);
    const f = c.SDL_LoadFunction(lib, "vaQueryVendorString") orelse return;
    const query: *const fn (?*anyopaque) callconv(.c) ?[*:0]const u8 = @ptrCast(f);
    const data = field(?*anyopaque, dev, 8).* orelse return;
    const hwctx = field(?*anyopaque, data, 16).* orelse return;
    const display = field(?*anyopaque, hwctx, 0).* orelse return;
    const s = std.mem.span(query(display) orelse return);
    std.log.info("vídeo: VA-API pelo driver \"{s}\"", .{s});
    if (ffv.fornecedorNvidia(s)) va_nvidia.store(2, .release);
}

// --- Campos lidos direto (deslocamentos das versões acima, 64 bits) ----------

fn field(comptime T: type, p: anytype, off: usize) *T {
    return @ptrFromInt(@intFromPtr(p) + off);
}

pub fn frameData(f: *Frame) *[8]?[*]u8 {
    return field([8]?[*]u8, f, 0);
}
pub fn frameLinesize(f: *Frame) *[8]c_int {
    return field([8]c_int, f, 64);
}
fn frameExtended(f: *Frame) [*]?[*]u8 {
    return field([*]?[*]u8, f, 96).*;
}
pub fn frameWidth(f: *Frame) c_int {
    return field(c_int, f, 104).*;
}
pub fn frameHeight(f: *Frame) c_int {
    return field(c_int, f, 108).*;
}
fn frameSamples(f: *Frame) c_int {
    return field(c_int, f, 112).*;
}
fn frameFormat(f: *Frame) c_int {
    return field(c_int, f, 116).*;
}
fn framePts(f: *Frame) i64 {
    return field(i64, f, 136).*;
}
fn packetStream(p: *Packet) c_int {
    return field(c_int, p, 36).*;
}
fn streamAt(fmt: *FormatCtx, i: c_int) ?*Stream {
    const n = field(c_uint, fmt, 44).*;
    if (i < 0 or @as(c_uint, @intCast(i)) >= n) return null;
    return field([*]*Stream, fmt, 48).*[@intCast(i)];
}
fn streamCodecpar(s: *Stream) *const anyopaque {
    return field(*const anyopaque, s, 16).*;
}
fn streamTimeBase(s: *Stream) Rational {
    return field(Rational, s, 32).*;
}
fn streamStart(s: *Stream) i64 {
    return field(i64, s, 40).*;
}
fn streamDuration(s: *Stream) i64 {
    return field(i64, s, 48).*;
}

// --- Uma mídia aberta ----------------------------------------------------------

/// De onde vêm os bytes (memória ou um download em andamento).
pub const Io = struct { ctx: *anyopaque, read: ReadFn, seek: SeekFn };

/// Só os formatos e codecs que aparecem no Discord: nada de HLS/concat (que
/// abririam outras URLs por conta própria, sem passar pelo allowedHost) nem
/// decodificadores exóticos.
const formats = "mov,mp4,m4a,3gp,3g2,mj2,matroska,webm";
const codecs = "h264,hevc,vp8,vp9,av1,mpeg4,aac,mp3,opus,vorbis,flac,pcm_s16le";
/// Anexos de áudio que o app não toca sozinho (ui/audio_fonte.zig): FLAC, Vorbis,
/// AAC/M4A, ALAC. Os nomes dos codecs são os dos decodificadores.
const audio_formats = "mov,mp4,m4a,3gp,3g2,mj2,matroska,webm,ogg,flac,aac,mp3,wav,aiff";
const audio_codecs = "aac,aac_fixed,alac,flac,mp3float,mp3,opus,libopus,vorbis,libvorbis,pcm_s16le,pcm_s24le,pcm_s32le,pcm_f32le,pcm_u8,pcm_s16be,pcm_s24be";

pub const Kind = enum { video, audio, skip, eof };

pub const Media = struct {
    api: *const Api,
    fmt: ?*FormatCtx = null,
    io: ?*IoCtx = null,
    vctx: ?*CodecCtx = null,
    actx: ?*CodecCtx = null,
    vi: c_int = -1,
    ai: c_int = -1,
    vtb: Rational = .{ .num = 1, .den = 1000 },
    atb: Rational = .{ .num = 1, .den = 1000 },
    /// Começo do vídeo (ms): vira o zero de tudo.
    start_ms: i64 = 0,
    duration_ms: i64 = 0,
    frame: ?*Frame = null,
    pkt: ?*Packet = null,
    sws: ?*Sws = null,
    sws_key: [5]c_int = @splat(0),
    sws_cor: video_cor.Cor = .{},
    rate: u32 = 0,
    channels: u32 = 0,
    /// Áudio convertido para f32 intercalado (reaproveitado).
    abuf: std.ArrayList(f32) = .empty,

    pub fn open(a: *const Api, io: Io, want_audio: bool, threads: i64) !Media {
        var m: Media = .{ .api = a };
        errdefer m.close();
        m.frame = a.av_frame_alloc() orelse return error.NoMem;
        m.pkt = a.av_packet_alloc() orelse return error.NoMem;
        const buf: [*]u8 = @ptrCast(a.av_malloc(64 * 1024) orelse return error.NoMem);
        m.io = a.avio_alloc_context(buf, 64 * 1024, 0, io.ctx, io.read, null, io.seek) orelse {
            a.av_free(buf);
            return error.NoMem;
        };
        var fmt: ?*FormatCtx = a.avformat_alloc_context() orelse return error.NoMem;
        field(?*IoCtx, fmt.?, 32).* = m.io; // AVFormatContext.pb
        _ = a.av_opt_set(fmt.?, "format_whitelist", formats, 0);
        _ = a.av_opt_set(fmt.?, "codec_whitelist", codecs, 0);
        // Em caso de erro o avformat_open_input já solta o contexto.
        if (a.avformat_open_input(&fmt, null, null, null) < 0) return error.Format;
        m.fmt = fmt;
        if (a.avformat_find_stream_info(fmt.?, null) < 0) return error.Format;
        var vcodec: ?*const Codec = null;
        m.vi = a.av_find_best_stream(fmt.?, media_video, -1, -1, &vcodec, 0);
        if (m.vi < 0 or vcodec == null) return error.NoVideo;
        const vs = streamAt(fmt.?, m.vi) orelse return error.NoVideo;
        m.vctx = try openCodec(a, vcodec.?, vs, threads);
        m.vtb = streamTimeBase(vs);
        if (m.vtb.num <= 0 or m.vtb.den <= 0) return error.Format;
        const st = streamStart(vs);
        m.start_ms = if (st == nopts) 0 else toMs(st, m.vtb);
        const dur = streamDuration(vs);
        if (dur != nopts and dur > 0) {
            m.duration_ms = toMs(dur, m.vtb);
        } else if (loaded.lavf == 63) {
            // WebM: a duração só vem no contêiner (AVFormatContext.duration, µs).
            const fd = field(i64, fmt.?, 104).*;
            if (fd > 0 and fd < 24 * 3600 * 1_000_000) m.duration_ms = @divTrunc(fd, 1000);
        }
        if (want_audio) m.openAudio();
        return m;
    }

    /// Só o áudio (um anexo .flac, .m4a, .ogg Vorbis…): sem vídeo nem swscale.
    pub fn openAudioOnly(a: *const Api, io: Io) !Media {
        var m: Media = .{ .api = a };
        errdefer m.close();
        m.frame = a.av_frame_alloc() orelse return error.NoMem;
        m.pkt = a.av_packet_alloc() orelse return error.NoMem;
        const buf: [*]u8 = @ptrCast(a.av_malloc(64 * 1024) orelse return error.NoMem);
        m.io = a.avio_alloc_context(buf, 64 * 1024, 0, io.ctx, io.read, null, io.seek) orelse {
            a.av_free(buf);
            return error.NoMem;
        };
        var fmt: ?*FormatCtx = a.avformat_alloc_context() orelse return error.NoMem;
        field(?*IoCtx, fmt.?, 32).* = m.io; // AVFormatContext.pb
        _ = a.av_opt_set(fmt.?, "format_whitelist", audio_formats, 0);
        _ = a.av_opt_set(fmt.?, "codec_whitelist", audio_codecs, 0);
        if (a.avformat_open_input(&fmt, null, null, null) < 0) return error.Format;
        m.fmt = fmt;
        if (a.avformat_find_stream_info(fmt.?, null) < 0) return error.Format;
        m.openAudioWith(audio_codecs);
        if (m.actx == null) return error.NoAudio;
        const as = streamAt(fmt.?, m.ai) orelse return error.NoAudio;
        const st = streamStart(as);
        m.start_ms = if (st == nopts) 0 else toMs(st, m.atb);
        const dur = streamDuration(as);
        if (dur != nopts and dur > 0) {
            m.duration_ms = toMs(dur, m.atb);
        } else if (loaded.lavf == 63) {
            const fd = field(i64, fmt.?, 104).*;
            if (fd > 0 and fd < 24 * 3600 * 1_000_000) m.duration_ms = @divTrunc(fd, 1000);
        }
        return m;
    }

    /// Volta (ou avança) o áudio para perto de `ms` (o pacote antes dele).
    pub fn seekAudio(m: *Media, ms: i64) void {
        const a = m.api;
        if (m.atb.num <= 0 or m.ai < 0) return;
        const ts: i64 = @intCast(std.math.clamp(@divTrunc(@as(i128, ms + m.start_ms) * m.atb.den, 1000 * @as(i128, m.atb.num)), std.math.minInt(i64), std.math.maxInt(i64)));
        _ = a.av_seek_frame(m.fmt.?, m.ai, ts, 1); // AVSEEK_FLAG_BACKWARD
        if (m.actx) |v| a.avcodec_flush_buffers(v);
    }

    /// No fim do arquivo: o que o decodificador ainda guarda sai para `sink`.
    pub fn drainAudio(m: *Media, sink: anytype) void {
        const a = m.api;
        const ctx = m.actx orelse return;
        if (a.avcodec_send_packet(ctx, null) < 0) return;
        m.receiveAudio(ctx, sink);
    }

    fn openAudio(m: *Media) void {
        m.openAudioWith(codecs);
    }

    fn openAudioWith(m: *Media, whitelist: [*:0]const u8) void {
        const a = m.api;
        var acodec: ?*const Codec = null;
        const ai = a.av_find_best_stream(m.fmt.?, media_audio, -1, m.vi, &acodec, 0);
        if (ai < 0 or acodec == null) return;
        const as = streamAt(m.fmt.?, ai) orelse return;
        const ctx = openCodecWith(a, acodec.?, as, 1, whitelist) catch return;
        var rate: i64 = 0;
        var layout: ChLayout = .{};
        const ok = a.av_opt_get_int(ctx, "ar", 0, &rate) >= 0 and a.av_opt_get_chlayout(ctx, "ch_layout", 0, &layout) >= 0;
        const ch = layout.nb_channels;
        a.av_channel_layout_uninit(&layout);
        if (!ok or rate < 8000 or rate > 192_000 or ch < 1 or ch > 8) {
            var tmp: ?*CodecCtx = ctx;
            a.avcodec_free_context(&tmp);
            return;
        }
        const tb = streamTimeBase(as);
        if (tb.num <= 0 or tb.den <= 0) {
            var tmp: ?*CodecCtx = ctx;
            a.avcodec_free_context(&tmp);
            return;
        }
        m.actx = ctx;
        m.ai = ai;
        m.atb = tb;
        m.rate = @intCast(rate);
        m.channels = @intCast(ch);
    }

    pub fn close(m: *Media) void {
        const a = m.api;
        if (m.vctx != null) a.avcodec_free_context(&m.vctx);
        if (m.actx != null) a.avcodec_free_context(&m.actx);
        if (m.fmt != null) a.avformat_close_input(&m.fmt);
        if (m.io) |io| {
            // O buffer pode ter sido trocado pelo FFmpeg: solta o atual.
            a.av_free(field(?*anyopaque, io, 8).*);
            a.avio_context_free(&m.io);
        }
        if (m.sws) |s| a.sws_freeContext(s);
        m.sws = null;
        if (m.frame != null) a.av_frame_free(&m.frame);
        if (m.pkt != null) a.av_packet_free(&m.pkt);
        m.abuf.deinit(std.heap.c_allocator);
    }

    pub fn hasAudio(m: *const Media) bool {
        return m.actx != null;
    }

    /// Lê o próximo pacote para `m.pkt` (o chamador solta com unref).
    pub fn read(m: *Media) Kind {
        const p = m.pkt.?;
        if (m.api.av_read_frame(m.fmt.?, p) < 0) return .eof;
        const si = packetStream(p);
        if (si == m.vi) return .video;
        if (si == m.ai and m.actx != null) return .audio;
        m.api.av_packet_unref(p);
        return .skip;
    }

    pub fn unref(m: *Media, p: *Packet) void {
        m.api.av_packet_unref(p);
    }

    /// Volta (ou avança) para perto de `ms`: o quadro-chave antes dele.
    pub fn seek(m: *Media, ms: i64) void {
        const a = m.api;
        // A base de tempo vem do arquivo: pode ser 0 ou absurda.
        if (m.vtb.num <= 0) return;
        const ts: i64 = @intCast(std.math.clamp(@divTrunc(@as(i128, ms + m.start_ms) * m.vtb.den, 1000 * @as(i128, m.vtb.num)), std.math.minInt(i64), std.math.maxInt(i64)));
        _ = a.av_seek_frame(m.fmt.?, m.vi, ts, 1); // AVSEEK_FLAG_BACKWARD
        if (m.vctx) |v| a.avcodec_flush_buffers(v);
        if (m.actx) |v| a.avcodec_flush_buffers(v);
    }

    /// Manda um pacote de vídeo (null = fim, solta os quadros guardados).
    pub fn sendVideo(m: *Media, p: ?*Packet) c_int {
        return m.api.avcodec_send_packet(m.vctx.?, p);
    }

    /// Próximo quadro de vídeo em `m.frame`: 0, err_again ou err_eof.
    pub fn receiveVideo(m: *Media) c_int {
        return m.api.avcodec_receive_frame(m.vctx.?, m.frame.?);
    }

    pub fn frameSize(m: *const Media) [2]u32 {
        const f = m.frame.?;
        return .{ @intCast(@max(0, frameWidth(f))), @intCast(@max(0, frameHeight(f))) };
    }

    /// Tempo do quadro em ms desde o começo (null = sem tempo).
    pub fn framePtsMs(m: *const Media, tb: Rational) ?i64 {
        const pts = framePts(m.frame.?);
        if (pts == nopts) return null;
        return toMs(pts, tb) - m.start_ms;
    }

    /// Os planos do quadro atual com a cor dele, para subir à placa sem converter. null:
    /// outro formato, que vai por `toRgba`. Valem até o próximo `receiveVideo`.
    pub fn planos(m: *Media) ?video_cor.Planos {
        const f = m.frame.?;
        return ffcor.planos(m.api, cor_fmts, m.vctx orelse return null, frameFormat(f), frameWidth(f), frameHeight(f), frameData(f), frameLinesize(f));
    }

    /// O quadro atual reduzido para dw×dh em RGBA. `dst` precisa de
    /// `rgbaSize(dw, dh)` bytes: as conversões em SIMD do swscale escrevem
    /// alguns pixels além do fim da linha quando a largura não é múltipla de 8.
    pub fn toRgba(m: *Media, dst: []u8, dw: u32, dh: u32) bool {
        const a = m.api;
        const f = m.frame.?;
        if (dst.len < rgbaSize(dw, dh)) return false;
        const key = [5]c_int{ frameWidth(f), frameHeight(f), frameFormat(f), @intCast(dw), @intCast(dh) };
        const x = ffcor.corSws(a, cor_fmts, m.vctx.?, key[2]);
        if (key[0] <= 0 or key[1] <= 0 or key[0] > 8192 or key[1] > 8192) return false;
        if (m.sws == null or !std.mem.eql(c_int, &key, &m.sws_key) or !x.eql(m.sws_cor)) {
            if (m.sws) |s| a.sws_freeContext(s);
            m.sws = a.sws_getContext(key[0], key[1], key[2], key[3], key[4], rgba_fmt, sws_bilinear, null, null, null);
            m.sws_key = key;
            m.sws_cor = x;
            if (m.sws) |s| ffcor.ajustaSws(a, s, x);
        }
        const s = m.sws orelse return false;
        const planes: [4]?[*]u8 = .{ dst.ptr, null, null, null };
        const strides: [4]c_int = .{ @intCast(dw * 4), 0, 0, 0 };
        const src: *const [8]?[*]const u8 = @ptrCast(frameData(f));
        return a.sws_scale(s, src, frameLinesize(f), 0, key[1], &planes, &strides) > 0;
    }

    /// Decodifica um pacote de áudio e entrega cada quadro como f32
    /// intercalado: `sink.audio(samples, pts_ms)`.
    pub fn decodeAudio(m: *Media, p: *Packet, sink: anytype) void {
        const a = m.api;
        const ctx = m.actx orelse return;
        if (a.avcodec_send_packet(ctx, p) < 0) return;
        m.receiveAudio(ctx, sink);
    }

    fn receiveAudio(m: *Media, ctx: *CodecCtx, sink: anytype) void {
        const a = m.api;
        const f = m.frame.?;
        while (a.avcodec_receive_frame(ctx, f) == 0) {
            const n: usize = @intCast(@max(0, frameSamples(f)));
            const ch: usize = m.channels;
            if (n == 0 or n > 1 << 20) continue;
            m.abuf.resize(std.heap.c_allocator, n * ch) catch return;
            if (!convertAudio(f, m.abuf.items, n, ch)) continue;
            const pts = framePts(f);
            sink.audio(m.abuf.items, if (pts == nopts) null else toMs(pts, m.atb) - m.start_ms);
        }
    }
};

/// Bytes de um quadro RGBA dw×dh com a folga que o swscale pede.
pub fn rgbaSize(dw: u32, dh: u32) usize {
    return @as(usize, dw) * dh * 4 + 256;
}

fn openCodec(a: *const Api, codec: *const Codec, s: *Stream, threads: i64) !*CodecCtx {
    return openCodecWith(a, codec, s, threads, codecs);
}

fn openCodecWith(a: *const Api, codec: *const Codec, s: *Stream, threads: i64, whitelist: [*:0]const u8) !*CodecCtx {
    var ctx: ?*CodecCtx = a.avcodec_alloc_context3(codec) orelse return error.NoMem;
    errdefer a.avcodec_free_context(&ctx);
    if (a.avcodec_parameters_to_context(ctx.?, streamCodecpar(s)) < 0) return error.Codec;
    _ = a.av_opt_set(ctx.?, "codec_whitelist", whitelist, 0);
    _ = a.av_opt_set_int(ctx.?, "threads", threads, 0);
    if (a.avcodec_open2(ctx.?, codec, null) < 0) return error.Codec;
    return ctx.?;
}

fn toMs(v: i64, tb: Rational) i64 {
    const num: i128 = tb.num;
    const den: i128 = tb.den;
    return @intCast(std.math.clamp(@divTrunc(@as(i128, v) * num * 1000, den), -(1 << 50), 1 << 50));
}

/// Qualquer formato de amostra comum para f32 intercalado.
fn convertAudio(f: *Frame, out: []f32, n: usize, ch: usize) bool {
    const fmt: SampleFmt = @fromBackingInt(@intCast(frameFormat(f)));
    const ext = frameExtended(f);
    switch (fmt) {
        .flt, .s16, .s32 => {
            const p = ext[0] orelse return false;
            for (0..n * ch) |i| out[i] = sample(fmt, p, i);
        },
        .fltp, .s16p, .s32p => {
            for (0..ch) |k| {
                const p = ext[k] orelse return false;
                for (0..n) |i| out[i * ch + k] = sample(fmt, p, i);
            }
        },
        else => return false,
    }
    return true;
}

fn sample(fmt: SampleFmt, p: [*]u8, i: usize) f32 {
    return switch (fmt) {
        .flt, .fltp => @as([*]const f32, @ptrCast(@alignCast(p)))[i],
        .s16, .s16p => @as(f32, @floatFromInt(@as([*]const i16, @ptrCast(@alignCast(p)))[i])) / 32768.0,
        .s32, .s32p => @as(f32, @floatFromInt(@as([*]const i32, @ptrCast(@alignCast(p)))[i])) / 2147483648.0,
        else => 0,
    };
}

// --- Bytes na memória (GIF em MP4) ---------------------------------------------

/// Leitor sobre um buffer já inteiro na memória.
pub const MemReader = struct {
    data: []const u8,
    pos: usize = 0,

    pub fn io(r: *MemReader) Io {
        return .{ .ctx = r, .read = readCb, .seek = seekCb };
    }

    fn readCb(ud: ?*anyopaque, buf: [*]u8, size: c_int) callconv(.c) c_int {
        const r: *MemReader = @ptrCast(@alignCast(ud.?));
        if (r.pos >= r.data.len) return err_eof;
        const n = @min(@as(usize, @intCast(@max(size, 0))), r.data.len - r.pos);
        @memcpy(buf[0..n], r.data[r.pos..][0..n]);
        r.pos += n;
        return @intCast(n);
    }

    fn seekCb(ud: ?*anyopaque, off: i64, whence_in: c_int) callconv(.c) i64 {
        const r: *MemReader = @ptrCast(@alignCast(ud.?));
        const len: i64 = @intCast(r.data.len);
        return seekTo(&r.pos, len, off, whence_in);
    }
};

/// SEEK_SET/CUR/END e AVSEEK_SIZE sobre algo de tamanho `len` (-1 = ainda
/// não se sabe).
pub fn seekTo(pos: *usize, len: i64, off: i64, whence_in: c_int) i64 {
    const whence = whence_in & ~seek_force;
    if (whence == seek_size) return len;
    const base: i64 = switch (whence) {
        0 => 0,
        1 => @intCast(pos.*),
        2 => if (len < 0) return -1 else len,
        else => return -1,
    };
    const np = base + off;
    if (np < 0) return -1;
    pos.* = @intCast(np);
    return np;
}

/// Parece MP4/MOV ("ftyp" no byte 4) ou Matroska/WebM (EBML)?
pub fn looksLikeVideo(data: []const u8) bool {
    if (data.len >= 12 and std.mem.eql(u8, data[4..8], "ftyp")) return true;
    return data.len >= 4 and std.mem.eql(u8, data[0..4], "\x1a\x45\xdf\xa3");
}
