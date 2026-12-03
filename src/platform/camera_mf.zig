//! A câmera no Windows: Media Foundation. As interfaces COM são só os números das funções
//! nas tabelas (mfobjects.h, mfidl.h, mfreadwrite.h), declarados à mão; as DLLs (mfplat,
//! mf, mfreadwrite) carregam na hora, para o app abrir também no Windows sem Media
//! Foundation (as edições N): lá a câmera só diz que não dá.
//!
//! Listar: MFEnumDeviceSources com o tipo "captura de vídeo" (não liga nenhuma câmera), o
//! nome amigável e o link simbólico de cada uma. Abrir: ActivateObject da escolhida, um
//! IMFSourceReader com o processamento de vídeo ligado (ele mesmo descompacta MJPEG e
//! converte para NV12), os modos nativos (formato, tamanho, quadros por segundo), o
//! escolhido como tipo de agora e, se ele for MJPEG, a saída em NV12. Cada quadro é um
//! ReadSample síncrono, com o buffer contíguo travado até o próximo.
//!
//! Tudo na thread da câmera (COM multithread nela). Só compila no Windows.
const std = @import("std");
const fmt = @import("../core/camera_formato.zig");

const HRESULT = i32;
const S_OK: HRESULT = 0;
const Guid = extern struct { a: u32, b: u16, c: u16, d: [8]u8 };

fn guid(a: u32, b: u16, cc: u16, d: [8]u8) Guid {
    return .{ .a = a, .b = b, .c = cc, .d = d };
}

/// Os subtipos de vídeo são o FOURCC no começo do GUID base de mídia.
fn subtipo(fourcc: u32) Guid {
    return guid(fourcc, 0x0000, 0x0010, .{ 0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71 });
}

const MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE = guid(0xc60ac5fe, 0x252a, 0x478f, .{ 0xa0, 0xef, 0xbc, 0x8f, 0xa5, 0xf7, 0xca, 0xd3 });
const MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_GUID = guid(0x8ac3587a, 0x4ae7, 0x42d8, .{ 0x99, 0xe0, 0x0a, 0x60, 0x13, 0xee, 0xf9, 0x0f });
const MF_DEVSOURCE_ATTRIBUTE_FRIENDLY_NAME = guid(0x60d0e559, 0x52f8, 0x4fa2, .{ 0xbb, 0xce, 0xac, 0xdb, 0x34, 0xa8, 0xec, 0x01 });
const MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_SYMBOLIC_LINK = guid(0x58f0aad8, 0x22bf, 0x4f8a, .{ 0xbb, 0x3d, 0xd2, 0xc4, 0x97, 0x8c, 0x6e, 0x2f });
const MF_SOURCE_READER_ENABLE_VIDEO_PROCESSING = guid(0xfb394f3d, 0xccf1, 0x42ee, .{ 0xbb, 0xb3, 0xf9, 0xb8, 0x45, 0xd5, 0x68, 0x1d });
const MF_MT_MAJOR_TYPE = guid(0x48eba18e, 0xf8c9, 0x4687, .{ 0xbf, 0x11, 0x0a, 0x74, 0xc9, 0xf9, 0x6a, 0x8f });
const MF_MT_SUBTYPE = guid(0xf7e34c9a, 0x42e8, 0x4714, .{ 0xb7, 0x4b, 0xcb, 0x29, 0xd7, 0x2c, 0x35, 0xe5 });
const MF_MT_FRAME_SIZE = guid(0x1652c33d, 0xd6b2, 0x4012, .{ 0xb8, 0x34, 0x72, 0x03, 0x08, 0x49, 0xa3, 0x7d });
const MF_MT_FRAME_RATE = guid(0xc459a2e8, 0x3d2c, 0x4e44, .{ 0xb1, 0x32, 0xfe, 0xe5, 0x15, 0x6c, 0x7b, 0xb0 });
const MF_MT_DEFAULT_STRIDE = guid(0x644b4e48, 0x1e02, 0x4516, .{ 0xb0, 0xeb, 0xc0, 0x1c, 0xa9, 0xd4, 0x9a, 0xc6 });
const MFMediaType_Video = subtipo(fmt.cc("vids"));
const IID_IMFMediaSource = guid(0x279a808d, 0xaec7, 0x40c8, .{ 0x9c, 0x6b, 0xa6, 0xb4, 0x92, 0xc7, 0x8a, 0x66 });

const MF_VERSION: u32 = 0x00020070;
const COINIT_MULTITHREADED: u32 = 0;
/// MF_SOURCE_READER_FIRST_VIDEO_STREAM
const primeiro_video: u32 = 0xFFFFFFFC;
const MF_SOURCE_READERF_ERROR: u32 = 0x1;
const MF_SOURCE_READERF_ENDOFSTREAM: u32 = 0x2;

extern "kernel32" fn LoadLibraryW(nome: [*:0]const u16) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(m: *anyopaque, nome: [*:0]const u8) callconv(.winapi) ?*anyopaque;
extern "ole32" fn CoInitializeEx(reserved: ?*anyopaque, flags: u32) callconv(.winapi) HRESULT;
extern "ole32" fn CoUninitialize() callconv(.winapi) void;
extern "ole32" fn CoTaskMemFree(p: ?*anyopaque) callconv(.winapi) void;

const Com = extern struct { vtbl: [*]const ?*const anyopaque };

fn m(comptime F: type, obj: *Com, comptime i: usize) F {
    return @ptrCast(obj.vtbl[i].?);
}

fn release(obj: ?*Com) void {
    const o = obj orelse return;
    _ = m(*const fn (*Com) callconv(.winapi) u32, o, 2)(o);
}

// Os números das funções (0, 1 e 2 são do IUnknown).
const Attr = struct {
    const get_uint32 = 7;
    const get_uint64 = 8;
    const get_guid = 10;
    const get_allocated_string = 13;
    const set_uint32 = 21;
    const set_uint64 = 22;
    const set_guid = 24;
};
const activate_object = 33;
const shutdown_object = 34;
const source_shutdown = 12;
const Reader = struct {
    const get_native_media_type = 5;
    const get_current_media_type = 6;
    const set_current_media_type = 7;
    const read_sample = 9;
};
const sample_contiguous = 41;
const buffer_lock = 3;
const buffer_unlock = 4;

// --- As funções das DLLs ------------------------------------------------------------

const Mf = struct {
    MFStartup: *const fn (u32, u32) callconv(.winapi) HRESULT,
    MFShutdown: *const fn () callconv(.winapi) HRESULT,
    MFCreateAttributes: *const fn (*?*Com, u32) callconv(.winapi) HRESULT,
    MFCreateMediaType: *const fn (*?*Com) callconv(.winapi) HRESULT,
    MFEnumDeviceSources: *const fn (*Com, *?[*]?*Com, *u32) callconv(.winapi) HRESULT,
    MFCreateSourceReaderFromMediaSource: *const fn (*Com, ?*Com, *?*Com) callconv(.winapi) HRESULT,
};

var mf: Mf = undefined;
/// 0 = não tentou, 2 = pronto, 3 = sem Media Foundation.
var mf_estado: std.atomic.Value(u8) = .init(0);

fn w(comptime s: []const u8) [*:0]const u16 {
    return std.unicode.utf8ToUtf16LeStringLiteral(s);
}

fn carrega() ?*const Mf {
    switch (mf_estado.load(.acquire)) {
        2 => return &mf,
        3 => return null,
        else => {},
    }
    const plat = LoadLibraryW(w("mfplat.dll"));
    const base = LoadLibraryW(w("mf.dll"));
    const rw = LoadLibraryW(w("mfreadwrite.dll"));
    if (plat == null or base == null or rw == null) {
        mf_estado.store(3, .release);
        return null;
    }
    var tmp: Mf = undefined;
    const info = @typeInfo(Mf).@"struct";
    inline for (info.field_names, info.field_types) |nome, T| {
        const p = GetProcAddress(plat.?, nome) orelse GetProcAddress(base.?, nome) orelse GetProcAddress(rw.?, nome) orelse {
            mf_estado.store(3, .release);
            return null;
        };
        @field(tmp, nome) = @as(T, @ptrCast(p));
    }
    mf = tmp;
    mf_estado.store(2, .release);
    return &mf;
}

/// O COM e o Media Foundation da thread (fecha com `fim`).
fn inicio() ?*const Mf {
    const api = carrega() orelse return null;
    _ = CoInitializeEx(null, COINIT_MULTITHREADED);
    if (api.MFStartup(MF_VERSION, 0) != S_OK) {
        CoUninitialize();
        return null;
    }
    return api;
}

fn fim(api: *const Mf) void {
    _ = api.MFShutdown();
    CoUninitialize();
}

// --- Listar ---------------------------------------------------------------------

pub const Item = struct {
    /// O link simbólico (o que identifica a câmera), em UTF-8.
    id: [256]u8 = @splat(0),
    nome: [96]u8 = @splat(0),

    pub fn idSlice(i: *const Item) []const u8 {
        return std.mem.sliceTo(&i.id, 0);
    }
    pub fn nomeSlice(i: *const Item) []const u8 {
        return std.mem.sliceTo(&i.nome, 0);
    }
};

fn texto(attr: *Com, chave: *const Guid, out: []u8) void {
    var p: ?[*:0]u16 = null;
    var n: u32 = 0;
    const get = m(*const fn (*Com, *const Guid, *?[*:0]u16, *u32) callconv(.winapi) HRESULT, attr, Attr.get_allocated_string);
    if (get(attr, chave, &p, &n) != S_OK or p == null) return;
    defer CoTaskMemFree(p);
    const s = std.unicode.utf16LeToUtf8(out[0 .. out.len - 1], p.?[0..n]) catch return;
    out[s] = 0;
}

/// As câmeras do sistema (o Media Foundation conta sem ligar nenhuma). `ativos` sai com
/// cada IMFActivate (quem chama solta com `soltaAtivos`).
fn enumera(api: *const Mf, ativos: *?[*]?*Com) u32 {
    var attr: ?*Com = null;
    if (api.MFCreateAttributes(&attr, 1) != S_OK or attr == null) return 0;
    defer release(attr);
    const set_guid = m(*const fn (*Com, *const Guid, *const Guid) callconv(.winapi) HRESULT, attr.?, Attr.set_guid);
    if (set_guid(attr.?, &MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE, &MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_GUID) != S_OK) return 0;
    var n: u32 = 0;
    if (api.MFEnumDeviceSources(attr.?, ativos, &n) != S_OK) return 0;
    return n;
}

fn soltaAtivos(ativos: ?[*]?*Com, n: u32) void {
    const a = ativos orelse return;
    for (a[0..n]) |x| release(x);
    CoTaskMemFree(@ptrCast(a));
}

pub fn lista(out: []Item) usize {
    const api = inicio() orelse return 0;
    defer fim(api);
    var ativos: ?[*]?*Com = null;
    const n = enumera(api, &ativos);
    defer soltaAtivos(ativos, n);
    var k: usize = 0;
    for (0..n) |i| {
        if (k == out.len) break;
        const a = ativos.?[i] orelse continue;
        out[k] = .{};
        texto(a, &MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_SYMBOLIC_LINK, &out[k].id);
        texto(a, &MF_DEVSOURCE_ATTRIBUTE_FRIENDLY_NAME, &out[k].nome);
        k += 1;
    }
    return k;
}

// --- Capturar -------------------------------------------------------------------

pub const Erro = error{ SemMediaFoundation, SemCamera, NaoAbriu, SemModo, NaoConfigurou, Leitura };

pub const Camera = struct {
    api: *const Mf,
    ativo: ?*Com = null,
    fonte: ?*Com = null,
    leitor: ?*Com = null,
    modos: [64]fmt.Modo = undefined,
    n_modos: usize = 0,
    /// O que sai do leitor (NV12 ou YUYV) e o passo da linha.
    modo: fmt.Modo = undefined,
    passo: u32 = 0,
    /// O buffer travado do último quadro (solto no próximo).
    buffer: ?*Com = null,
    amostra: ?*Com = null,

    /// Abre a câmera de link `id` (vazio: a primeira).
    pub fn abre(id: []const u8) Erro!Camera {
        const api = inicio() orelse return error.SemMediaFoundation;
        var c: Camera = .{ .api = api };
        errdefer c.fecha();
        var ativos: ?[*]?*Com = null;
        const n = enumera(api, &ativos);
        defer soltaAtivos(ativos, n);
        if (n == 0) return error.SemCamera;
        var escolhido: usize = 0;
        if (id.len > 0) for (0..n) |i| {
            var buf: [256]u8 = @splat(0);
            texto(ativos.?[i] orelse continue, &MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_SYMBOLIC_LINK, &buf);
            if (std.mem.eql(u8, std.mem.sliceTo(&buf, 0), id)) {
                escolhido = i;
                break;
            }
        };
        const a = ativos.?[escolhido] orelse return error.SemCamera;
        _ = m(*const fn (*Com) callconv(.winapi) u32, a, 1)(a);
        c.ativo = a;
        var fonte: ?*Com = null;
        const ativa = m(*const fn (*Com, *const Guid, *?*Com) callconv(.winapi) HRESULT, a, activate_object);
        if (ativa(a, &IID_IMFMediaSource, &fonte) != S_OK or fonte == null) return error.NaoAbriu;
        c.fonte = fonte;
        var attr: ?*Com = null;
        if (api.MFCreateAttributes(&attr, 1) != S_OK or attr == null) return error.NaoAbriu;
        defer release(attr);
        const set_u32 = m(*const fn (*Com, *const Guid, u32) callconv(.winapi) HRESULT, attr.?, Attr.set_uint32);
        _ = set_u32(attr.?, &MF_SOURCE_READER_ENABLE_VIDEO_PROCESSING, 1);
        if (api.MFCreateSourceReaderFromMediaSource(fonte.?, attr, &c.leitor) != S_OK or c.leitor == null) return error.NaoAbriu;
        c.listaModos();
        return c;
    }

    fn infoTipo(tipo: *Com) ?fmt.Modo {
        var sub: Guid = undefined;
        const get_guid = m(*const fn (*Com, *const Guid, *Guid) callconv(.winapi) HRESULT, tipo, Attr.get_guid);
        if (get_guid(tipo, &MF_MT_SUBTYPE, &sub) != S_OK) return null;
        const formato = fmt.Formato.deFourcc(if (sub.a == fmt.cc("YUY2")) fmt.cc("YUYV") else sub.a) orelse return null;
        if (!std.meta.eql(sub.d, subtipo(0).d) or sub.b != 0 or sub.c != 0x10) return null;
        const get_u64 = m(*const fn (*Com, *const Guid, *u64) callconv(.winapi) HRESULT, tipo, Attr.get_uint64);
        var tam: u64 = 0;
        var qps: u64 = 0;
        if (get_u64(tipo, &MF_MT_FRAME_SIZE, &tam) != S_OK) return null;
        _ = get_u64(tipo, &MF_MT_FRAME_RATE, &qps);
        const wd: u32 = @truncate(tam >> 32);
        const ht: u32 = @truncate(tam);
        const num: u32 = @truncate(qps >> 32);
        const den: u32 = @truncate(qps);
        if (wd < 16 or ht < 16 or wd > 4096 or ht > 4096) return null;
        const f: u32 = if (den == 0) 30 else @min(num / den, 240);
        return .{ .formato = formato, .w = @intCast(wd), .h = @intCast(ht), .fps = @intCast(@max(f, 1)) };
    }

    fn listaModos(c: *Camera) void {
        const r = c.leitor orelse return;
        const get_native = m(*const fn (*Com, u32, u32, *?*Com) callconv(.winapi) HRESULT, r, Reader.get_native_media_type);
        var i: u32 = 0;
        while (i < 256 and c.n_modos < c.modos.len) : (i += 1) {
            var tipo: ?*Com = null;
            if (get_native(r, primeiro_video, i, &tipo) != S_OK or tipo == null) break;
            defer release(tipo);
            const md = infoTipo(tipo.?) orelse continue;
            const ja = for (c.modos[0..c.n_modos]) |x| {
                if (std.meta.eql(x, md)) break true;
            } else false;
            if (ja) continue;
            c.modos[c.n_modos] = md;
            c.n_modos += 1;
        }
    }

    pub fn modosSlice(c: *const Camera) []const fmt.Modo {
        return c.modos[0..c.n_modos];
    }

    fn nativo(c: *Camera, md: fmt.Modo) ?*Com {
        const r = c.leitor orelse return null;
        const get_native = m(*const fn (*Com, u32, u32, *?*Com) callconv(.winapi) HRESULT, r, Reader.get_native_media_type);
        var i: u32 = 0;
        while (i < 256) : (i += 1) {
            var tipo: ?*Com = null;
            if (get_native(r, primeiro_video, i, &tipo) != S_OK or tipo == null) return null;
            if (infoTipo(tipo.?)) |x| if (std.meta.eql(x, md)) return tipo;
            release(tipo);
        }
        return null;
    }

    /// Configura o modo (o nativo escolhido; MJPEG sai em NV12, pelo próprio leitor).
    pub fn inicia(c: *Camera, md: fmt.Modo) Erro!void {
        const r = c.leitor orelse return error.NaoConfigurou;
        const set_current = m(*const fn (*Com, u32, ?*u32, *Com) callconv(.winapi) HRESULT, r, Reader.set_current_media_type);
        const tipo = c.nativo(md) orelse return error.SemModo;
        defer release(tipo);
        if (set_current(r, primeiro_video, null, tipo) != S_OK) return error.NaoConfigurou;
        var saida = md;
        if (md.formato == .mjpeg) {
            var nv: ?*Com = null;
            if (c.api.MFCreateMediaType(&nv) != S_OK or nv == null) return error.NaoConfigurou;
            defer release(nv);
            const set_guid = m(*const fn (*Com, *const Guid, *const Guid) callconv(.winapi) HRESULT, nv.?, Attr.set_guid);
            const set_u64 = m(*const fn (*Com, *const Guid, u64) callconv(.winapi) HRESULT, nv.?, Attr.set_uint64);
            _ = set_guid(nv.?, &MF_MT_MAJOR_TYPE, &MFMediaType_Video);
            _ = set_guid(nv.?, &MF_MT_SUBTYPE, &subtipo(fmt.cc("NV12")));
            _ = set_u64(nv.?, &MF_MT_FRAME_SIZE, @as(u64, md.w) << 32 | md.h);
            _ = set_u64(nv.?, &MF_MT_FRAME_RATE, @as(u64, md.fps) << 32 | 1);
            if (set_current(r, primeiro_video, null, nv.?) != S_OK) return error.NaoConfigurou;
            saida.formato = .nv12;
        }
        c.modo = saida;
        c.passo = if (saida.formato == .yuyv) @as(u32, saida.w) * 2 else saida.w;
        // O passo de verdade, se o leitor disser (negativo: de baixo para cima; fica o módulo).
        var atual: ?*Com = null;
        const get_current = m(*const fn (*Com, u32, *?*Com) callconv(.winapi) HRESULT, r, Reader.get_current_media_type);
        if (get_current(r, primeiro_video, &atual) == S_OK and atual != null) {
            defer release(atual);
            var passo: u32 = 0;
            const get_u32 = m(*const fn (*Com, *const Guid, *u32) callconv(.winapi) HRESULT, atual.?, Attr.get_uint32);
            if (get_u32(atual.?, &MF_MT_DEFAULT_STRIDE, &passo) == S_OK) {
                const p: i32 = @bitCast(passo);
                const abs: u32 = @abs(p);
                if (abs >= c.passo and abs < c.passo * 2) c.passo = abs;
            }
        }
    }

    fn soltaQuadro(c: *Camera) void {
        if (c.buffer) |b| {
            _ = m(*const fn (*Com) callconv(.winapi) HRESULT, b, buffer_unlock)(b);
            release(b);
            c.buffer = null;
        }
        release(c.amostra);
        c.amostra = null;
    }

    /// O próximo quadro (bloqueia até a câmera mandar). null: só um aviso do leitor.
    pub fn quadro(c: *Camera) Erro!?[]const u8 {
        c.soltaQuadro();
        const r = c.leitor orelse return error.Leitura;
        const ler = m(*const fn (*Com, u32, u32, ?*u32, ?*u32, ?*i64, *?*Com) callconv(.winapi) HRESULT, r, Reader.read_sample);
        var flags: u32 = 0;
        var ts: i64 = 0;
        var am: ?*Com = null;
        if (ler(r, primeiro_video, 0, null, &flags, &ts, &am) != S_OK) return error.Leitura;
        if (flags & (MF_SOURCE_READERF_ERROR | MF_SOURCE_READERF_ENDOFSTREAM) != 0) {
            release(am);
            return error.Leitura;
        }
        const a = am orelse return null;
        c.amostra = a;
        var b: ?*Com = null;
        const contiguo = m(*const fn (*Com, *?*Com) callconv(.winapi) HRESULT, a, sample_contiguous);
        if (contiguo(a, &b) != S_OK or b == null) return null;
        var p: ?[*]u8 = null;
        var max: u32 = 0;
        var len: u32 = 0;
        const trava = m(*const fn (*Com, *?[*]u8, ?*u32, ?*u32) callconv(.winapi) HRESULT, b.?, buffer_lock);
        if (trava(b.?, &p, &max, &len) != S_OK or p == null) {
            release(b);
            return null;
        }
        c.buffer = b;
        return p.?[0..len];
    }

    pub fn fecha(c: *Camera) void {
        c.soltaQuadro();
        release(c.leitor);
        c.leitor = null;
        if (c.fonte) |f| {
            _ = m(*const fn (*Com) callconv(.winapi) HRESULT, f, source_shutdown)(f);
            release(f);
            c.fonte = null;
        }
        if (c.ativo) |a| {
            _ = m(*const fn (*Com) callconv(.winapi) HRESULT, a, shutdown_object)(a);
            release(a);
            c.ativo = null;
        }
        fim(c.api);
    }
};
