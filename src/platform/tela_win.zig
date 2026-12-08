//! A tela no Windows: a lista dos monitores e das janelas (aqui) e a captura em C
//! (src/platform/video_c/capture_win.c): a Duplicação da Área de Trabalho do DXGI para um
//! monitor (sem a borda amarela em nenhum Windows; o GDI de reserva), o Windows Graphics
//! Capture para uma janela (sem a borda no Windows 11; o PrintWindow de reserva), o cursor
//! desenhado na imagem, a tela que volta depois de um jogo em tela cheia, da tela de
//! bloqueio ou do driver reiniciar, e a janela que fecha e abre outra do mesmo programa.
//!
//! Escolher: a lista dos monitores (EnumDisplayMonitors) e das janelas visíveis com título
//! (EnumWindows, sem as de ferramenta, as minimizadas, as escondidas pelo DWM e a nossa),
//! na hora em que a pessoa abre a escolha no app.
//!
//! Capturar: cada quadro sai pela CPU (BGRX), ou, com o caminho pela placa ligado
//! (`ligaCuda`, `ligaD3d`: só o monitor), num slot da placa já no tamanho que sai: um
//! ponteiro CUDA para o NVENC ou uma textura NV12 para o Media Foundation, devolvido com
//! `soltaPlaca`. Tudo na thread da tela (COM multithread nela). Só compila no Windows.
const std = @import("std");
const tf = @import("../core/tela_formato.zig");

const HRESULT = i32;
const S_OK: HRESULT = 0;
const HWND = ?*anyopaque;
const HMONITOR = ?*anyopaque;
const Rect = extern struct { l: i32, t: i32, r: i32, b: i32 };

extern "kernel32" fn LoadLibraryExW(nome: [*:0]const u16, arquivo: ?*anyopaque, flags: u32) callconv(.winapi) ?*anyopaque;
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
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
extern "user32" fn GetWindowThreadProcessId(h: HWND, pid: ?*u32) callconv(.winapi) u32;

const MonitorInfoEx = extern struct { cb: u32 = @sizeOf(MonitorInfoEx), monitor: Rect = undefined, trabalho: Rect = undefined, flags: u32 = 0, nome: [32]u16 = undefined };

fn w(comptime s: []const u8) [*:0]const u16 {
    return std.unicode.utf8ToUtf16LeStringLiteral(s);
}

/// DwmGetWindowAttribute (a janela escondida pelo DWM sai da lista), só da pasta do sistema.
var dwm_attr: ?*const fn (HWND, u32, *anyopaque, u32) callconv(.winapi) HRESULT = null;
var dwm_tentou: std.atomic.Value(bool) = .init(false);

fn carrega() void {
    if (dwm_tentou.swap(true, .acq_rel)) return;
    // LOAD_LIBRARY_SEARCH_SYSTEM32
    if (LoadLibraryExW(w("dwmapi.dll"), null, 0x800)) |x| dwm_attr = @ptrCast(GetProcAddress(x, "DwmGetWindowAttribute"));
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
    carrega();
    var col: Coleta = .{ .out = out, .pid = GetCurrentProcessId() };
    _ = EnumDisplayMonitors(null, null, umMonitor, @bitCast(@intFromPtr(&col)));
    _ = EnumWindows(umaJanela, @bitCast(@intFromPtr(&col)));
    return col.n;
}

// --- Capturar (capture_win.c) -------------------------------------------------------

const Cap = opaque {};

/// O cap_frame de capture.h.
const Frame = extern struct {
    data: ?[*]const u8 = null,
    width: c_int = 0,
    height: c_int = 0,
    stride: c_int = 0,
    format: c_int = 0,
    cursor_draw: c_int = 0,
    cursor_x: c_int = 0,
    cursor_y: c_int = 0,
    cursor_scale: f32 = 0,
    cursor_known: c_int = 0,
    cursor_px: c_int = 0,
    cursor_py: c_int = 0,
    gpu: ?*anyopaque = null,
    gpu_dev: u64 = 0,
    gpu_pitch: c_int = 0,
    gpu_src_w: c_int = 0,
    gpu_src_h: c_int = 0,
    preview: ?[*]const u8 = null,
    preview_w: c_int = 0,
    preview_h: c_int = 0,
    preview_full: c_int = 0,
    source_wait: c_int = 0,
};

/// O cap_stat de capture.h.
pub const Estado = extern struct {
    acquired: c_int = 0,
    starved: c_int = 0,
    gpu_on: c_int = 0,
    gpu_failed: c_int = 0,
    retry: c_int = 0,
    n_slots: c_int = 0,
    held: [8]c_int = @splat(0),
};

pub const RectFn = *const fn (c_int, c_int, [*c]const f32, c_int, *c_int, *c_int, *c_int, *c_int, *c_int, *c_int) callconv(.c) void;

extern fn cap_open_monitor(hmon: ?*anyopaque, cursor: c_int, err: [*]u8, errlen: c_int) ?*Cap;
extern fn cap_open_window(hwnd: ?*anyopaque, cursor: c_int, err: [*]u8, errlen: c_int) ?*Cap;
extern fn cap_next(c: *Cap, out: *Frame, timeout_ms: c_int, err: [*]u8, errlen: c_int) c_int;
extern fn cap_backend(c: *Cap) [*:0]const u8;
extern fn cap_close(c: *Cap) void;
extern fn cap_gpu_enable(c: *Cap, cg: ?*anyopaque, rect: RectFn, cursor: ?*anyopaque) c_int;
extern fn cap_gpu_enable_d3d(c: *Cap, rect: RectFn, err: [*]u8, errlen: c_int) c_int;
extern fn cap_d3d_device(c: *Cap) ?*anyopaque;
extern fn cap_gpu_disable(c: *Cap) void;
extern fn cap_gpu_release(c: *Cap, gpu: ?*anyopaque) void;
extern fn cap_gpu_release_all(c: *Cap) void;
extern fn cap_gpu_failed(c: *Cap) c_int;
extern fn cap_gpu_gc(c: *Cap) void;
extern fn cap_stats(c: *Cap, st: *Estado) void;
extern fn cap_gpu_set_preview(c: *Cap, want: c_int, max_w: c_int) void;

pub const Erro = error{ NaoAbriu, Fechou };

/// Um quadro que já está na placa, no tamanho que sai.
pub const QuadroPlaca = struct {
    slot: *anyopaque,
    /// Ponteiro CUDA (BGRX) ou a textura NV12 do D3D11.
    dev: u64,
    pitch: u32,
    w: u32,
    h: u32,
    /// A prévia pequena em RGBA (a placa faz, no máximo 15 por segundo), quando veio.
    previa: ?[]const u8 = null,
    previa_w: u32 = 0,
    previa_h: u32 = 0,
};

pub const Captura = struct {
    c: *Cap,
    acabou: bool = false,
    /// A captura do monitor (a Duplicação do DXGI): só ela tem o caminho pela placa.
    dxgi: bool = false,
    err: [256]u8 = @splat(0),

    pub fn abre(gpa: std.mem.Allocator, it: Item, cursor: bool) Erro!*Captura {
        var err: [256]u8 = @splat(0);
        const h: ?*anyopaque = @ptrFromInt(it.handle);
        const cap = (if (it.monitor) cap_open_monitor(h, @intFromBool(cursor), &err, err.len) else cap_open_window(h, @intFromBool(cursor), &err, err.len)) orelse {
            std.log.info("tela: a captura não abriu ({s})", .{std.mem.sliceTo(&err, 0)});
            return error.NaoAbriu;
        };
        const c = gpa.create(Captura) catch {
            cap_close(cap);
            return error.NaoAbriu;
        };
        const b = std.mem.span(cap_backend(cap));
        c.* = .{ .c = cap, .dxgi = std.mem.eql(u8, b, "DXGI") };
        std.log.info("tela: capturando por {s}", .{b});
        return c;
    }

    pub fn fecha(c: *Captura, gpa: std.mem.Allocator) void {
        cap_close(c.c);
        gpa.destroy(c);
    }

    pub fn backend(c: *const Captura) []const u8 {
        return std.mem.span(cap_backend(c.c));
    }

    /// O caminho pela placa da NVIDIA: o quadro do DXGI vai para a memória da placa (o
    /// contexto de `cg`, de cudagl.c), reduzido por `rect` e com o cursor. true: ligou.
    pub fn ligaCuda(c: *Captura, cg: *anyopaque, rect: RectFn) bool {
        if (!c.dxgi) return false;
        if (cap_gpu_enable(c.c, cg, rect, null) == 0) return false;
        cap_gpu_set_preview(c.c, 1, 640);
        return true;
    }

    /// O caminho pela placa da Intel/AMD: o processador de vídeo do D3D11 converte para
    /// NV12. O dispositivo para abrir o Media Foundation com ele, ou null.
    pub fn ligaD3d(c: *Captura, rect: RectFn) ?*anyopaque {
        if (!c.dxgi) return null;
        var err: [256]u8 = @splat(0);
        if (cap_gpu_enable_d3d(c.c, rect, &err, err.len) == 0) {
            std.log.info("tela: o processador de vídeo do D3D11 não ligou ({s})", .{std.mem.sliceTo(&err, 0)});
            return null;
        }
        cap_gpu_set_preview(c.c, 1, 640);
        return cap_d3d_device(c.c);
    }

    /// Daqui para a frente, pela CPU.
    pub fn desligaPlaca(c: *Captura) void {
        cap_gpu_disable(c.c);
    }

    pub fn placaFalhou(c: *Captura) bool {
        return cap_gpu_failed(c.c) != 0;
    }

    pub fn soltaPlaca(c: *Captura, slot: *anyopaque) void {
        cap_gpu_release(c.c, slot);
    }

    pub fn soltaTudo(c: *Captura) void {
        cap_gpu_release_all(c.c);
    }

    /// Um codificador novo abriu: os buffers de tamanho antigo podem ir embora.
    pub fn limpa(c: *Captura) void {
        cap_gpu_gc(c.c);
    }

    pub fn estado(c: *Captura) Estado {
        var st: Estado = .{};
        cap_stats(c.c, &st);
        return st;
    }

    /// O quadro mais novo, se veio um: `f(ctx, lido)` pela CPU, `fp(ctx, quadro)` pela
    /// placa. false: nenhum novo (ou a captura acabou: `acabou`).
    pub fn comQuadro(c: *Captura, ctx: anytype, comptime f: fn (@TypeOf(ctx), tf.Lido) void, comptime fp: fn (@TypeOf(ctx), QuadroPlaca) void) bool {
        if (c.acabou) return false;
        var fr: Frame = .{};
        const r = cap_next(c.c, &fr, 0, &c.err, c.err.len);
        if (r < 0) {
            std.log.info("tela: a captura parou ({s})", .{std.mem.sliceTo(&c.err, 0)});
            c.acabou = true;
            return false;
        }
        if (r != 1) return false;
        if (fr.gpu) |slot| {
            if (fr.width < 2 or fr.height < 2) {
                cap_gpu_release(c.c, slot);
                return false;
            }
            var q: QuadroPlaca = .{ .slot = slot, .dev = fr.gpu_dev, .pitch = @intCast(@max(fr.gpu_pitch, 0)), .w = @intCast(fr.width), .h = @intCast(fr.height) };
            if (fr.preview) |p| if (fr.preview_w > 1 and fr.preview_h > 1) {
                q.previa = p[0 .. @as(usize, @intCast(fr.preview_w)) * @as(usize, @intCast(fr.preview_h)) * 4];
                q.previa_w = @intCast(fr.preview_w);
                q.previa_h = @intCast(fr.preview_h);
            };
            fp(ctx, q);
            return true;
        }
        const px = fr.data orelse return false;
        if (fr.width < 2 or fr.height < 2 or fr.stride < fr.width * 4) return false;
        const qw: u32 = @intCast(fr.width);
        const qh: u32 = @intCast(fr.height);
        const passo: u32 = @intCast(fr.stride);
        const q: tf.Quadro = .{ .px = px[0 .. @as(usize, passo) * (qh - 1) + @as(usize, qw) * 4], .w = qw, .h = qh, .passo = passo, .formato = if (fr.format == 1) .rgbx else .bgrx };
        f(ctx, .{ .q = q, .recorte = null });
        return true;
    }
};
