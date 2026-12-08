//! A tela no Windows: Windows Graphics Capture (WinRT, Windows 10 1903 em diante) para um
//! monitor ou uma janela, e a Duplicação da Área de Trabalho do DXGI quando o WGC não
//! existe (só monitores). As interfaces COM/WinRT são só os números das funções nas tabelas
//! (windows.graphics.capture.h, windows.graphics.directx.direct3d11.interop.h, d3d11.h,
//! dxgi1_2.h), declarados à mão; as DLLs (combase, d3d11, dwmapi) carregam na hora.
//!
//! Escolher: a lista dos monitores (EnumDisplayMonitors) e das janelas visíveis com título
//! (EnumWindows, sem as de ferramenta, as minimizadas, as escondidas pelo DWM e a nossa),
//! na hora em que a pessoa abre a escolha no app.
//!
//! Capturar: o item (CreateForMonitor/CreateForWindow pelo IGraphicsCaptureItemInterop), o
//! dispositivo D3D11, o pool de quadros livre de thread (CreateFreeThreaded, BGRA) e a sessão;
//! cada TryGetNextFrame dá a textura, copiada para uma de leitura (staging) e mapeada só o
//! tempo de converter. A janela que muda de tamanho recria o pool. No Windows 11 a sessão
//! sai sem a borda amarela (IGraphicsCaptureSession3). No DXGI, AcquireNextFrame
//! com espera curta, a mesma cópia e o ReleaseFrame. O cursor vem desenhado pelo WGC; no DXGI
//! não (o cursor fica de fora). Tudo na thread da tela (COM multithread nela). Só compila no
//! Windows.
const std = @import("std");
const tf = @import("../core/tela_formato.zig");

const HRESULT = i32;
const S_OK: HRESULT = 0;
const HWND = ?*anyopaque;
const HMONITOR = ?*anyopaque;
const Guid = extern struct { a: u32, b: u16, c: u16, d: [8]u8 };
const Rect = extern struct { l: i32, t: i32, r: i32, b: i32 };
const Size = extern struct { w: i32, h: i32 };

fn guid(a: u32, b: u16, cc: u16, d: [8]u8) Guid {
    return .{ .a = a, .b = b, .c = cc, .d = d };
}

const IID_IGraphicsCaptureItemInterop = guid(0x3628E81B, 0x3CAC, 0x4C60, .{ 0xB7, 0xF4, 0x23, 0xCE, 0x0E, 0x0C, 0x33, 0x56 });
const IID_IGraphicsCaptureItem = guid(0x79C3F95B, 0x31F7, 0x4EC2, .{ 0xA4, 0x64, 0x63, 0x2E, 0xF5, 0xD3, 0x07, 0x60 });
const IID_IFramePoolStatics2 = guid(0x589B103F, 0x6BBC, 0x5DF5, .{ 0xA9, 0x91, 0x02, 0xE2, 0x8B, 0x3B, 0x66, 0xD5 });
const IID_ISession2 = guid(0x2C39AE40, 0x7D2E, 0x5044, .{ 0x80, 0x4E, 0x8B, 0x67, 0x99, 0xD4, 0xCF, 0x9E });
/// IGraphicsCaptureSession3: get_IsBorderRequired (6) e put_IsBorderRequired (7).
const IID_ISession3 = guid(0xF2CDD966, 0x22AE, 0x5EA1, .{ 0x95, 0x96, 0x3A, 0x28, 0x93, 0x44, 0xC3, 0xBE });
const IID_IClosable = guid(0x30D5A829, 0x7FA4, 0x4026, .{ 0x83, 0xBB, 0xD7, 0x5B, 0xAE, 0x4E, 0xA9, 0x9E });
const IID_IDirect3DDevice = guid(0xA37624AB, 0x8D5F, 0x4650, .{ 0x9D, 0x3E, 0x9E, 0xAE, 0x3D, 0x9B, 0xC6, 0x70 });
const IID_IDxgiInterfaceAccess = guid(0xA9B3D012, 0x3DF2, 0x4EE3, .{ 0xB8, 0xD1, 0x86, 0x95, 0xF4, 0x57, 0xD3, 0xC1 });
const IID_ID3D11Texture2D = guid(0x6F15AAF2, 0xD208, 0x4E89, .{ 0x9A, 0xB4, 0x48, 0x95, 0x35, 0xD3, 0x4F, 0x9C });
const IID_IDXGIDevice = guid(0x54EC77FA, 0x1377, 0x44E6, .{ 0x8C, 0x32, 0x88, 0xFD, 0x5F, 0x44, 0xC8, 0x4C });
const IID_IDXGIOutput1 = guid(0x00CDDEA8, 0x939B, 0x4B83, .{ 0xA3, 0x40, 0xA6, 0x85, 0x22, 0x66, 0x66, 0xCC });

/// DirectXPixelFormat_B8G8R8A8UIntNormalized (e o DXGI_FORMAT_B8G8R8A8_UNORM, o mesmo número).
const bgra8: u32 = 87;
const DXGI_ERROR_WAIT_TIMEOUT: HRESULT = @bitCast(@as(u32, 0x887A0027));
const DXGI_ERROR_ACCESS_LOST: HRESULT = @bitCast(@as(u32, 0x887A0026));

extern "kernel32" fn LoadLibraryW(nome: [*:0]const u16) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(m: *anyopaque, nome: [*:0]const u8) callconv(.winapi) ?*anyopaque;
extern "user32" fn EnumDisplayMonitors(hdc: ?*anyopaque, clip: ?*const Rect, cb: *const fn (HMONITOR, ?*anyopaque, ?*Rect, isize) callconv(.winapi) i32, lp: isize) callconv(.winapi) i32;
extern "user32" fn GetMonitorInfoW(m: HMONITOR, info: *MonitorInfoEx) callconv(.winapi) i32;
extern "user32" fn EnumWindows(cb: *const fn (HWND, isize) callconv(.winapi) i32, lp: isize) callconv(.winapi) i32;
extern "user32" fn IsWindowVisible(h: HWND) callconv(.winapi) i32;
extern "user32" fn IsIconic(h: HWND) callconv(.winapi) i32;
extern "user32" fn GetWindowTextW(h: HWND, buf: [*]u16, n: i32) callconv(.winapi) i32;
extern "user32" fn GetWindowLongPtrW(h: HWND, idx: i32) callconv(.winapi) isize;
extern "user32" fn GetWindowRect(h: HWND, r: *Rect) callconv(.winapi) i32;
extern "user32" fn GetAncestor(h: HWND, flags: u32) callconv(.winapi) HWND;
extern "user32" fn IsWindow(h: HWND) callconv(.winapi) i32;
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
extern "user32" fn GetWindowThreadProcessId(h: HWND, pid: ?*u32) callconv(.winapi) u32;

const MonitorInfoEx = extern struct { cb: u32 = @sizeOf(MonitorInfoEx), monitor: Rect = undefined, trabalho: Rect = undefined, flags: u32 = 0, nome: [32]u16 = undefined };

const Com = extern struct { vtbl: [*]const ?*const anyopaque };

fn m(comptime F: type, obj: *Com, comptime i: usize) F {
    return @ptrCast(obj.vtbl[i].?);
}

fn release(obj: ?*Com) void {
    const o = obj orelse return;
    _ = m(*const fn (*Com) callconv(.winapi) u32, o, 2)(o);
}

fn qi(obj: *Com, iid: *const Guid) ?*Com {
    var out: ?*Com = null;
    if (m(*const fn (*Com, *const Guid, *?*Com) callconv(.winapi) HRESULT, obj, 0)(obj, iid, &out) != S_OK) return null;
    return out;
}

fn w(comptime s: []const u8) [*:0]const u16 {
    return std.unicode.utf8ToUtf16LeStringLiteral(s);
}

// --- As DLLs -----------------------------------------------------------------------

const Dlls = struct {
    RoInitialize: *const fn (u32) callconv(.winapi) HRESULT,
    RoGetActivationFactory: *const fn (?*anyopaque, *const Guid, *?*Com) callconv(.winapi) HRESULT,
    WindowsCreateString: *const fn ([*]const u16, u32, *?*anyopaque) callconv(.winapi) HRESULT,
    WindowsDeleteString: *const fn (?*anyopaque) callconv(.winapi) HRESULT,
    D3D11CreateDevice: *const fn (?*Com, u32, ?*anyopaque, u32, ?*const u32, u32, u32, *?*Com, ?*u32, *?*Com) callconv(.winapi) HRESULT,
    CreateDirect3D11DeviceFromDXGIDevice: *const fn (*Com, *?*Com) callconv(.winapi) HRESULT,
};

var dlls: Dlls = undefined;
/// 0 = não tentou, 2 = pronto, 3 = falta algo (Windows antigo: só o DXGI, se o d3d11 abrir).
var estado_dlls: std.atomic.Value(u8) = .init(0);
var d3d11_create: ?*const fn (?*Com, u32, ?*anyopaque, u32, ?*const u32, u32, u32, *?*Com, ?*u32, *?*Com) callconv(.winapi) HRESULT = null;
var dwm_attr: ?*const fn (HWND, u32, *anyopaque, u32) callconv(.winapi) HRESULT = null;

fn carrega() ?*const Dlls {
    switch (estado_dlls.load(.acquire)) {
        2 => return &dlls,
        3 => return null,
        else => {},
    }
    const d3d = LoadLibraryW(w("d3d11.dll"));
    if (d3d) |x| d3d11_create = @ptrCast(GetProcAddress(x, "D3D11CreateDevice"));
    if (LoadLibraryW(w("dwmapi.dll"))) |x| dwm_attr = @ptrCast(GetProcAddress(x, "DwmGetWindowAttribute"));
    const combase = LoadLibraryW(w("combase.dll"));
    if (d3d == null or combase == null) {
        estado_dlls.store(3, .release);
        return null;
    }
    var tmp: Dlls = undefined;
    const info = @typeInfo(Dlls).@"struct";
    inline for (info.field_names, info.field_types) |nome, T| {
        const p = GetProcAddress(combase.?, nome) orelse GetProcAddress(d3d.?, nome) orelse {
            estado_dlls.store(3, .release);
            return null;
        };
        @field(tmp, nome) = @as(T, @ptrCast(p));
    }
    dlls = tmp;
    estado_dlls.store(2, .release);
    return &dlls;
}

// --- A lista ---------------------------------------------------------------------------

pub const Item = struct {
    monitor: bool,
    handle: usize,
    nome: [128]u8 = @splat(0),
    w: u32 = 0,
    h: u32 = 0,

    pub fn nomeSlice(i: *const Item) []const u8 {
        return std.mem.sliceTo(&i.nome, 0);
    }
};

const Coleta = struct { out: []Item, n: usize = 0, pid: u32 };

fn nomeUtf8(dst: *[128]u8, src: []const u16) void {
    @memset(dst, 0);
    var o: usize = 0;
    var it = std.unicode.Utf16LeIterator.init(src);
    while (it.nextCodepoint() catch null) |cp| {
        var b: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(cp, &b) catch continue;
        if (o + n >= dst.len) break;
        @memcpy(dst[o..][0..n], b[0..n]);
        o += n;
    }
}

fn umMonitor(h: HMONITOR, _: ?*anyopaque, _: ?*Rect, lp: isize) callconv(.winapi) i32 {
    const col: *Coleta = @ptrFromInt(@as(usize, @bitCast(lp)));
    if (col.n == col.out.len) return 0;
    var info: MonitorInfoEx = .{};
    if (GetMonitorInfoW(h, &info) == 0) return 1;
    var it: Item = .{ .monitor = true, .handle = @intFromPtr(h), .w = @intCast(@max(info.monitor.r - info.monitor.l, 0)), .h = @intCast(@max(info.monitor.b - info.monitor.t, 0)) };
    const fim = std.mem.indexOfScalar(u16, &info.nome, 0) orelse info.nome.len;
    nomeUtf8(&it.nome, info.nome[0..fim]);
    col.out[col.n] = it;
    col.n += 1;
    return 1;
}

fn umaJanela(h: HWND, lp: isize) callconv(.winapi) i32 {
    const col: *Coleta = @ptrFromInt(@as(usize, @bitCast(lp)));
    if (col.n == col.out.len) return 0;
    if (IsWindowVisible(h) == 0 or IsIconic(h) != 0) return 1;
    // Só as de cima (não as filhas), sem as de ferramenta (WS_EX_TOOLWINDOW).
    if (GetAncestor(h, 2) != h) return 1;
    if (GetWindowLongPtrW(h, -20) & 0x80 != 0) return 1;
    var pid: u32 = 0;
    _ = GetWindowThreadProcessId(h, &pid);
    if (pid == col.pid) return 1;
    // Escondida pelo DWM (outra área de trabalho virtual, app suspenso).
    if (dwm_attr) |f| {
        var oculta: u32 = 0;
        if (f(h, 14, &oculta, 4) == S_OK and oculta != 0) return 1;
    }
    var titulo: [256]u16 = undefined;
    const n = GetWindowTextW(h, &titulo, titulo.len);
    if (n <= 0) return 1;
    var r: Rect = undefined;
    if (GetWindowRect(h, &r) == 0 or r.r - r.l < 32 or r.b - r.t < 32) return 1;
    var it: Item = .{ .monitor = false, .handle = @intFromPtr(h), .w = @intCast(r.r - r.l), .h = @intCast(r.b - r.t) };
    nomeUtf8(&it.nome, titulo[0..@intCast(n)]);
    col.out[col.n] = it;
    col.n += 1;
    return 1;
}

/// Os monitores, depois as janelas.
pub fn lista(out: []Item) usize {
    _ = carrega();
    var col: Coleta = .{ .out = out, .pid = GetCurrentProcessId() };
    _ = EnumDisplayMonitors(null, null, umMonitor, @bitCast(@intFromPtr(&col)));
    _ = EnumWindows(umaJanela, @bitCast(@intFromPtr(&col)));
    return col.n;
}

// --- Capturar ---------------------------------------------------------------------------

const Tex2dDesc = extern struct {
    w: u32,
    h: u32,
    mips: u32,
    array: u32,
    formato: u32,
    amostras: u32,
    qualidade: u32,
    uso: u32,
    bind: u32,
    cpu: u32,
    misc: u32,
};
const Mapeado = extern struct { dados: ?[*]u8, passo: u32, profundidade: u32 };

const D3d = struct {
    const create_texture2d = 5;
    const ctx_map = 14;
    const ctx_unmap = 15;
    const ctx_copy_resource = 47;
    const tex_get_desc = 10;
};

pub const Erro = error{ SemWgc, SemD3d, NaoAbriu, Fechou };

pub const Captura = struct {
    dev: *Com,
    ctx: *Com,
    leitura: ?*Com = null,
    st_w: u32 = 0,
    st_h: u32 = 0,
    // WGC.
    item: ?*Com = null,
    pool: ?*Com = null,
    sessao: ?*Com = null,
    winrt_dev: ?*Com = null,
    pool_tam: Size = .{ .w = 0, .h = 0 },
    janela: usize = 0,
    // DXGI.
    dup: ?*Com = null,
    acabou: bool = false,

    fn criaDispositivo(dev: *?*Com, ctx: *?*Com) bool {
        const f = d3d11_create orelse return false;
        // D3D_DRIVER_TYPE_HARDWARE, D3D11_CREATE_DEVICE_BGRA_SUPPORT, D3D11_SDK_VERSION.
        return f(null, 1, null, 0x20, null, 0, 7, dev, null, ctx) == S_OK and dev.* != null and ctx.* != null;
    }

    /// Abre a captura de `it` (o WGC; para um monitor sem WGC, o DXGI).
    pub fn abre(gpa: std.mem.Allocator, it: Item) Erro!*Captura {
        const api = carrega();
        if (api) |a| _ = a.RoInitialize(1);
        var dev: ?*Com = null;
        var ctx: ?*Com = null;
        if (!criaDispositivo(&dev, &ctx)) return error.SemD3d;
        const c = gpa.create(Captura) catch {
            release(ctx);
            release(dev);
            return error.NaoAbriu;
        };
        c.* = .{ .dev = dev.?, .ctx = ctx.?, .janela = if (it.monitor) 0 else it.handle };
        if (api) |a| if (c.abreWgc(a, it)) return c;
        c.fechaWgc();
        if (it.monitor and c.abreDxgi(it.handle)) return c;
        c.fecha(gpa);
        return if (api == null) error.SemWgc else error.NaoAbriu;
    }

    fn abreWgc(c: *Captura, api: *const Dlls, it: Item) bool {
        const classe_item = w("Windows.Graphics.Capture.GraphicsCaptureItem");
        const classe_pool = w("Windows.Graphics.Capture.Direct3D11CaptureFramePool");
        var hs: ?*anyopaque = null;
        if (api.WindowsCreateString(classe_item, @intCast(std.mem.len(classe_item)), &hs) != S_OK) return false;
        var interop: ?*Com = null;
        const rc = api.RoGetActivationFactory(hs, &IID_IGraphicsCaptureItemInterop, &interop);
        _ = api.WindowsDeleteString(hs);
        if (rc != S_OK or interop == null) return false;
        defer release(interop);
        const Cria = *const fn (*Com, ?*anyopaque, *const Guid, *?*Com) callconv(.winapi) HRESULT;
        const idx: usize = if (it.monitor) 4 else 3;
        const cria = if (idx == 4) m(Cria, interop.?, 4) else m(Cria, interop.?, 3);
        if (cria(interop.?, @ptrFromInt(it.handle), &IID_IGraphicsCaptureItem, &c.item) != S_OK or c.item == null) return false;
        // O dispositivo do WinRT por cima do D3D11.
        const dxgi = qi(c.dev, &IID_IDXGIDevice) orelse return false;
        defer release(dxgi);
        var insp: ?*Com = null;
        if (api.CreateDirect3D11DeviceFromDXGIDevice(dxgi, &insp) != S_OK or insp == null) return false;
        defer release(insp);
        c.winrt_dev = qi(insp.?, &IID_IDirect3DDevice) orelse return false;
        var tam: Size = .{ .w = 0, .h = 0 };
        if (m(*const fn (*Com, *Size) callconv(.winapi) HRESULT, c.item.?, 7)(c.item.?, &tam) != S_OK or tam.w <= 0 or tam.h <= 0) return false;
        var hp: ?*anyopaque = null;
        if (api.WindowsCreateString(classe_pool, @intCast(std.mem.len(classe_pool)), &hp) != S_OK) return false;
        var estaticas: ?*Com = null;
        const rp = api.RoGetActivationFactory(hp, &IID_IFramePoolStatics2, &estaticas);
        _ = api.WindowsDeleteString(hp);
        if (rp != S_OK or estaticas == null) return false;
        defer release(estaticas);
        const CriaPool = *const fn (*Com, *Com, u32, i32, Size, *?*Com) callconv(.winapi) HRESULT;
        if (m(CriaPool, estaticas.?, 6)(estaticas.?, c.winrt_dev.?, bgra8, 2, tam, &c.pool) != S_OK or c.pool == null) return false;
        c.pool_tam = tam;
        if (m(*const fn (*Com, *Com, *?*Com) callconv(.winapi) HRESULT, c.pool.?, 10)(c.pool.?, c.item.?, &c.sessao) != S_OK or c.sessao == null) return false;
        // O cursor na imagem (a sessão 2 existe do Windows 10 2004 em diante).
        if (qi(c.sessao.?, &IID_ISession2)) |s2| {
            _ = m(*const fn (*Com, u8) callconv(.winapi) HRESULT, s2, 7)(s2, 1);
            release(s2);
        }
        // Sem a borda amarela em volta do que é capturado: a sessão 3 (Windows 11, build
        // 20348 em diante); no Windows 10 não tem como, e a borda fica.
        if (qi(c.sessao.?, &IID_ISession3)) |s3| {
            _ = m(*const fn (*Com, u8) callconv(.winapi) HRESULT, s3, 7)(s3, 0);
            release(s3);
        }
        return m(*const fn (*Com) callconv(.winapi) HRESULT, c.sessao.?, 6)(c.sessao.?) == S_OK;
    }

    fn fecha1(o: *?*Com) void {
        const x = o.* orelse return;
        if (qi(x, &IID_IClosable)) |cl| {
            _ = m(*const fn (*Com) callconv(.winapi) HRESULT, cl, 6)(cl);
            release(cl);
        }
        release(x);
        o.* = null;
    }

    fn fechaWgc(c: *Captura) void {
        fecha1(&c.sessao);
        fecha1(&c.pool);
        release(c.item);
        c.item = null;
        release(c.winrt_dev);
        c.winrt_dev = null;
    }

    fn abreDxgi(c: *Captura, monitor: usize) bool {
        const dxgi = qi(c.dev, &IID_IDXGIDevice) orelse return false;
        defer release(dxgi);
        var adaptador: ?*Com = null;
        if (m(*const fn (*Com, *?*Com) callconv(.winapi) HRESULT, dxgi, 7)(dxgi, &adaptador) != S_OK or adaptador == null) return false;
        defer release(adaptador);
        var i: u32 = 0;
        while (i < 16) : (i += 1) {
            var saida: ?*Com = null;
            if (m(*const fn (*Com, u32, *?*Com) callconv(.winapi) HRESULT, adaptador.?, 7)(adaptador.?, i, &saida) != S_OK or saida == null) return false;
            defer release(saida);
            var desc: [96]u8 align(8) = undefined;
            if (m(*const fn (*Com, *[96]u8) callconv(.winapi) HRESULT, saida.?, 7)(saida.?, &desc) != S_OK) continue;
            const h = std.mem.readInt(usize, desc[88..96], .little);
            if (h != monitor) continue;
            const s1 = qi(saida.?, &IID_IDXGIOutput1) orelse return false;
            defer release(s1);
            return m(*const fn (*Com, *Com, *?*Com) callconv(.winapi) HRESULT, s1, 22)(s1, c.dev, &c.dup) == S_OK and c.dup != null;
        }
        return false;
    }

    pub fn fecha(c: *Captura, gpa: std.mem.Allocator) void {
        c.fechaWgc();
        release(c.dup);
        release(c.leitura);
        release(c.ctx);
        release(c.dev);
        gpa.destroy(c);
    }

    /// A textura de leitura do tamanho certo.
    fn texLeitura(c: *Captura, wd: u32, ht: u32) ?*Com {
        if (c.leitura != null and c.st_w == wd and c.st_h == ht) return c.leitura;
        release(c.leitura);
        c.leitura = null;
        // D3D11_USAGE_STAGING, D3D11_CPU_ACCESS_READ.
        const desc: Tex2dDesc = .{ .w = wd, .h = ht, .mips = 1, .array = 1, .formato = bgra8, .amostras = 1, .qualidade = 0, .uso = 3, .bind = 0, .cpu = 0x20000, .misc = 0 };
        if (m(*const fn (*Com, *const Tex2dDesc, ?*const anyopaque, *?*Com) callconv(.winapi) HRESULT, c.dev, D3d.create_texture2d)(c.dev, &desc, null, &c.leitura) != S_OK) return null;
        c.st_w = wd;
        c.st_h = ht;
        return c.leitura;
    }

    /// Copia a textura para a de leitura, mapeia e chama `f(ctx, lido)`.
    fn leTextura(c: *Captura, tex: *Com, recorte: ?Size, ctx: anytype, comptime f: fn (@TypeOf(ctx), tf.Lido) void) bool {
        var desc: Tex2dDesc = undefined;
        m(*const fn (*Com, *Tex2dDesc) callconv(.winapi) void, tex, D3d.tex_get_desc)(tex, &desc);
        if (desc.formato != bgra8 or desc.w < 2 or desc.h < 2) return false;
        const st = c.texLeitura(desc.w, desc.h) orelse return false;
        m(*const fn (*Com, *Com, *Com) callconv(.winapi) void, c.ctx, D3d.ctx_copy_resource)(c.ctx, st, tex);
        var mp: Mapeado = undefined;
        // D3D11_MAP_READ.
        if (m(*const fn (*Com, *Com, u32, u32, u32, *Mapeado) callconv(.winapi) HRESULT, c.ctx, D3d.ctx_map)(c.ctx, st, 0, 1, 0, &mp) != S_OK) return false;
        defer m(*const fn (*Com, *Com, u32) callconv(.winapi) void, c.ctx, D3d.ctx_unmap)(c.ctx, st, 0);
        const px = mp.dados orelse return false;
        const q: tf.Quadro = .{ .px = px[0 .. @as(usize, mp.passo) * desc.h], .w = desc.w, .h = desc.h, .passo = mp.passo, .formato = .bgra };
        if (!q.valido()) return false;
        // A janela menor que o pool (o pool ainda não foi recriado): só a parte com conteúdo.
        const r: ?tf.Recorte = if (recorte) |s| (if (s.w > 1 and s.h > 1 and (@as(u32, @intCast(s.w)) < desc.w or @as(u32, @intCast(s.h)) < desc.h)) tf.Recorte{ .x = 0, .y = 0, .w = @intCast(s.w), .h = @intCast(s.h) } else null) else null;
        f(ctx, .{ .q = q, .recorte = r });
        return true;
    }

    /// O quadro mais novo, se veio um. false: nenhum novo (ou a janela fechou: `acabou`).
    pub fn comQuadro(c: *Captura, ctx: anytype, comptime f: fn (@TypeOf(ctx), tf.Lido) void) bool {
        if (c.janela != 0 and IsWindow(@ptrFromInt(c.janela)) == 0) {
            c.acabou = true;
            return false;
        }
        if (c.pool) |pool| return c.quadroWgc(pool, ctx, f);
        if (c.dup) |dup| return c.quadroDxgi(dup, ctx, f);
        return false;
    }

    fn quadroWgc(c: *Captura, pool: *Com, ctx: anytype, comptime f: fn (@TypeOf(ctx), tf.Lido) void) bool {
        // Só o mais novo: os do meio voltam para o pool.
        var quadro: ?*Com = null;
        while (true) {
            var prox: ?*Com = null;
            if (m(*const fn (*Com, *?*Com) callconv(.winapi) HRESULT, pool, 7)(pool, &prox) != S_OK or prox == null) break;
            fecha1(&quadro);
            quadro = prox;
        }
        const fr = quadro orelse return false;
        defer fecha1(&quadro);
        var tam: Size = .{ .w = 0, .h = 0 };
        _ = m(*const fn (*Com, *Size) callconv(.winapi) HRESULT, fr, 8)(fr, &tam);
        var sup: ?*Com = null;
        if (m(*const fn (*Com, *?*Com) callconv(.winapi) HRESULT, fr, 6)(fr, &sup) != S_OK or sup == null) return false;
        defer release(sup);
        const acesso = qi(sup.?, &IID_IDxgiInterfaceAccess) orelse return false;
        defer release(acesso);
        var tex: ?*Com = null;
        if (m(*const fn (*Com, *const Guid, *?*Com) callconv(.winapi) HRESULT, acesso, 3)(acesso, &IID_ID3D11Texture2D, &tex) != S_OK or tex == null) return false;
        defer release(tex);
        const ok = c.leTextura(tex.?, tam, ctx, f);
        // A janela mudou de tamanho: o pool novo vale a partir do próximo quadro.
        if (tam.w > 0 and tam.h > 0 and (tam.w != c.pool_tam.w or tam.h != c.pool_tam.h)) {
            if (m(*const fn (*Com, *Com, u32, i32, Size) callconv(.winapi) HRESULT, pool, 6)(pool, c.winrt_dev.?, bgra8, 2, tam) == S_OK) c.pool_tam = tam;
        }
        return ok;
    }

    fn quadroDxgi(c: *Captura, dup: *Com, ctx: anytype, comptime f: fn (@TypeOf(ctx), tf.Lido) void) bool {
        var info: [64]u8 align(8) = undefined;
        var recurso: ?*Com = null;
        const rc = m(*const fn (*Com, u32, *[64]u8, *?*Com) callconv(.winapi) HRESULT, dup, 8)(dup, 5, &info, &recurso);
        if (rc == DXGI_ERROR_WAIT_TIMEOUT) return false;
        if (rc == DXGI_ERROR_ACCESS_LOST) {
            // A tela trocou de modo (resolução, tela cheia, UAC): a duplicação recomeça.
            release(c.dup);
            c.dup = null;
            c.acabou = true;
            return false;
        }
        if (rc != S_OK or recurso == null) return false;
        defer _ = m(*const fn (*Com) callconv(.winapi) HRESULT, dup, 14)(dup);
        defer release(recurso);
        // Sem quadro novo (só o cursor mexeu): AccumulatedFrames 0.
        if (std.mem.readInt(u32, info[16..20], .little) == 0) return false;
        const tex = qi(recurso.?, &IID_ID3D11Texture2D) orelse return false;
        defer release(tex);
        return c.leTextura(tex, null, ctx, f);
    }
};
