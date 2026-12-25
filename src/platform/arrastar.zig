//! Arrastar um arquivo do app para outro programa. O SDL só recebe arrastes; aqui o app começa
//! um. No Windows, o próprio shell monta o objeto do arquivo e cuida do arraste
//! (SHDoDragDrop). No Wayland, um wl_data_source com o endereço do arquivo. No X11 não há:
//! `disponivel` diz não, e nada muda na tela.
//!
//! No Wayland o pedido leva o número do aperto do botão, que o SDL não conta: um wl_pointer
//! nosso, na mesma conexão e numa fila de eventos só nossa, anota ele. O arraste só começa com
//! o botão apertado em cima da nossa janela, como o compositor exige.
const std = @import("std");
const c = @import("c");
const sys = @import("sys.zig");

/// Um arraste nosso está no ar (o que cair na nossa própria janela não vira anexo).
var no_ar = false;
var terminou_ms: u64 = 0;

pub fn arrastando() bool {
    // O SDL pode entregar o que caiu um instante depois do fim.
    return no_ar or (terminou_ms != 0 and c.SDL_GetTicks() - terminou_ms < 400);
}

fn acabou() void {
    no_ar = false;
    terminou_ms = @max(c.SDL_GetTicks(), 1);
}

/// O mouse está em cima de algo que dá para arrastar: deixa pronto o que o arraste precisa.
/// false = este sistema não tem.
pub fn preparar(window: ?*c.SDL_Window) bool {
    const w = window orelse return false;
    if (comptime sys.windows) return true;
    if (comptime @import("builtin").os.tag == .linux) return wl.preparar(w);
    return false;
}

/// Começa a arrastar `path` (o arquivo já existe). No Windows, volta quando a pessoa solta.
pub fn comecar(window: ?*c.SDL_Window, path: [:0]const u8) bool {
    const w = window orelse return false;
    if (no_ar) return false;
    no_ar = true;
    if (comptime sys.windows) {
        const ok = win.comecar(w, path);
        acabou();
        return ok;
    }
    if (comptime @import("builtin").os.tag == .linux) if (wl.comecar(w, path)) return true;
    no_ar = false;
    return false;
}

/// A cada volta do laço do app: os eventos da nossa fila.
pub fn cuidar() void {
    if (comptime @import("builtin").os.tag == .linux) wl.cuidar();
}

const win = struct {
    const HRESULT = i32;
    const GUID = extern struct { a: u32, b: u16, c: u16, d: [8]u8 };
    const Unk = extern struct { v: [*]const *const anyopaque };
    extern "ole32" fn OleInitialize(?*anyopaque) callconv(.winapi) HRESULT;
    extern "shell32" fn SHCreateItemFromParsingName([*:0]const u16, ?*anyopaque, *const GUID, *?*Unk) callconv(.winapi) HRESULT;
    extern "shell32" fn SHDoDragDrop(?*anyopaque, *Unk, ?*anyopaque, u32, *u32) callconv(.winapi) HRESULT;

    const iid_item: GUID = .{ .a = 0x43826d1e, .b = 0xe718, .c = 0x42ee, .d = .{ 0xbc, 0x55, 0xa1, 0xe2, 0x61, 0xc3, 0x7b, 0xfe } };
    const iid_dados: GUID = .{ .a = 0x0000010e, .b = 0, .c = 0, .d = .{ 0xC0, 0, 0, 0, 0, 0, 0, 0x46 } };
    const bhid_dados: GUID = .{ .a = 0xb8c0bd9f, .b = 0xed24, .c = 0x455c, .d = .{ 0x83, 0xe6, 0xd5, 0x39, 0x0c, 0x4f, 0xe8, 0xc4 } };

    fn soltar(u: *Unk) void {
        const f: *const fn (*Unk) callconv(.winapi) u32 = @ptrCast(@alignCast(u.v[2]));
        _ = f(u);
    }

    fn comecar(w: *c.SDL_Window, path: []const u8) bool {
        const hwnd = c.SDL_GetPointerProperty(c.SDL_GetWindowProperties(w), c.SDL_PROP_WINDOW_WIN32_HWND_POINTER, null) orelse return false;
        var pb: [1100]u16 = undefined;
        const n = std.unicode.utf8ToUtf16Le(pb[0 .. pb.len - 1], path) catch return false;
        for (pb[0..n]) |*u| if (u.* == '/') {
            u.* = '\\';
        };
        pb[n] = 0;
        _ = OleInitialize(null);
        var item: ?*Unk = null;
        if (SHCreateItemFromParsingName(@ptrCast(&pb), null, &iid_item, &item) < 0) return false;
        const it = item orelse return false;
        defer soltar(it);
        // IShellItem::BindToHandler: o objeto de dados que o Explorador usaria.
        const bind: *const fn (*Unk, ?*anyopaque, *const GUID, *const GUID, *?*Unk) callconv(.winapi) HRESULT = @ptrCast(@alignCast(it.v[3]));
        var dados: ?*Unk = null;
        if (bind(it, null, &bhid_dados, &iid_dados, &dados) < 0) return false;
        const dd = dados orelse return false;
        defer soltar(dd);
        var efeito: u32 = 0;
        const copiar = 1;
        return SHDoDragDrop(hwnd, dd, null, copiar, &efeito) >= 0;
    }
};

const wl = struct {
    const Proxy = opaque {};
    const Queue = opaque {};
    const Interface = opaque {};
    const Arg = extern union { u: u32, s: ?[*:0]const u8, o: ?*anyopaque };
    const Fns = struct {
        wl_display_create_queue: *const fn (*Proxy) callconv(.c) ?*Queue,
        wl_display_roundtrip_queue: *const fn (*Proxy, *Queue) callconv(.c) c_int,
        wl_display_dispatch_queue_pending: *const fn (*Proxy, *Queue) callconv(.c) c_int,
        wl_display_flush: *const fn (*Proxy) callconv(.c) c_int,
        wl_proxy_create_wrapper: *const fn (*Proxy) callconv(.c) ?*Proxy,
        wl_proxy_wrapper_destroy: *const fn (*Proxy) callconv(.c) void,
        wl_proxy_set_queue: *const fn (*Proxy, ?*Queue) callconv(.c) void,
        wl_proxy_add_listener: *const fn (*Proxy, *const anyopaque, ?*anyopaque) callconv(.c) c_int,
        wl_proxy_destroy: *const fn (*Proxy) callconv(.c) void,
        wl_proxy_marshal_array_flags: *const fn (*Proxy, u32, ?*const Interface, u32, u32, [*]Arg) callconv(.c) ?*Proxy,
    };
    var f: Fns = undefined;
    const Ifaces = struct { wl_registry_interface: *const Interface, wl_seat_interface: *const Interface, wl_pointer_interface: *const Interface, wl_data_device_manager_interface: *const Interface, wl_data_device_interface: *const Interface, wl_data_source_interface: *const Interface };
    var ifs: Ifaces = undefined;
    const destruir_flag = 1; // WL_MARSHAL_FLAG_DESTROY

    var tentou = false;
    var pronto = false;
    var display: *Proxy = undefined;
    var fila: *Queue = undefined;
    var assento: *Proxy = undefined;
    var gerente: *Proxy = undefined;
    /// O último aperto de botão e a janela em cima da qual o mouse está.
    var serial: u32 = 0;
    var apertado = false;
    var superficie: ?*anyopaque = null;
    var fonte: ?*Proxy = null;
    var aparelho: ?*Proxy = null;
    var uri: []u8 = &.{};

    const Achados = struct { assento: u32 = 0, gerente: u32 = 0 };
    fn global(data: ?*anyopaque, _: *Proxy, name: u32, iface: [*:0]const u8, versao: u32) callconv(.c) void {
        const a: *Achados = @ptrCast(@alignCast(data.?));
        const n = std.mem.span(iface);
        if (a.assento == 0 and std.mem.eql(u8, n, "wl_seat")) a.assento = name;
        if (std.mem.eql(u8, n, "wl_data_device_manager") and versao >= 3) a.gerente = name;
    }
    fn some(_: ?*anyopaque, _: *Proxy, _: u32) callconv(.c) void {}
    const ouve_registro = extern struct {
        a: *const fn (?*anyopaque, *Proxy, u32, [*:0]const u8, u32) callconv(.c) void = &global,
        b: *const fn (?*anyopaque, *Proxy, u32) callconv(.c) void = &some,
    }{};

    // wl_pointer na versão 1: enter, leave, motion, button, axis.
    fn pEntra(_: ?*anyopaque, _: *Proxy, _: u32, s: ?*anyopaque, _: i32, _: i32) callconv(.c) void {
        superficie = s;
    }
    fn pSai(_: ?*anyopaque, _: *Proxy, _: u32, _: ?*anyopaque) callconv(.c) void {
        superficie = null;
        apertado = false;
    }
    fn pAnda(_: ?*anyopaque, _: *Proxy, _: u32, _: i32, _: i32) callconv(.c) void {}
    fn pBotao(_: ?*anyopaque, _: *Proxy, ser: u32, _: u32, _: u32, estado: u32) callconv(.c) void {
        apertado = estado == 1;
        if (apertado) serial = ser;
    }
    fn pRoda(_: ?*anyopaque, _: *Proxy, _: u32, _: u32, _: i32) callconv(.c) void {}
    const ouve_mouse = extern struct {
        a: *const fn (?*anyopaque, *Proxy, u32, ?*anyopaque, i32, i32) callconv(.c) void = &pEntra,
        b: *const fn (?*anyopaque, *Proxy, u32, ?*anyopaque) callconv(.c) void = &pSai,
        c: *const fn (?*anyopaque, *Proxy, u32, i32, i32) callconv(.c) void = &pAnda,
        d: *const fn (?*anyopaque, *Proxy, u32, u32, u32, u32) callconv(.c) void = &pBotao,
        e: *const fn (?*anyopaque, *Proxy, u32, u32, i32) callconv(.c) void = &pRoda,
    }{};

    fn sAlvo(_: ?*anyopaque, _: *Proxy, _: ?[*:0]const u8) callconv(.c) void {}
    fn sManda(_: ?*anyopaque, _: *Proxy, _: [*:0]const u8, fd: c_int) callconv(.c) void {
        // Menos de uma página: cabe no cano sem esperar quem lê.
        _ = c.write(fd, uri.ptr, uri.len);
        _ = c.close(fd);
    }
    fn sFim(_: ?*anyopaque, _: *Proxy) callconv(.c) void {
        largar();
    }
    fn sSoltou(_: ?*anyopaque, _: *Proxy) callconv(.c) void {}
    fn sAcao(_: ?*anyopaque, _: *Proxy, _: u32) callconv(.c) void {}
    const ouve_fonte = extern struct {
        a: *const fn (?*anyopaque, *Proxy, ?[*:0]const u8) callconv(.c) void = &sAlvo,
        b: *const fn (?*anyopaque, *Proxy, [*:0]const u8, c_int) callconv(.c) void = &sManda,
        cancelado: *const fn (?*anyopaque, *Proxy) callconv(.c) void = &sFim,
        soltou: *const fn (?*anyopaque, *Proxy) callconv(.c) void = &sSoltou,
        fim: *const fn (?*anyopaque, *Proxy) callconv(.c) void = &sFim,
        acao: *const fn (?*anyopaque, *Proxy, u32) callconv(.c) void = &sAcao,
    }{};

    fn largar() void {
        var nada = [_]Arg{.{ .o = null }};
        if (fonte) |s| _ = f.wl_proxy_marshal_array_flags(s, 1, null, 3, destruir_flag, &nada);
        if (aparelho) |a| _ = f.wl_proxy_marshal_array_flags(a, 2, null, 3, destruir_flag, &nada);
        fonte = null;
        aparelho = null;
        _ = f.wl_display_flush(display);
        acabou();
    }

    fn carregar() bool {
        const lib = c.SDL_LoadObject("libwayland-client.so.0") orelse return false;
        inline for (@typeInfo(Fns).@"struct".field_names) |n| @field(f, n) = @ptrCast(c.SDL_LoadFunction(lib, n.ptr) orelse return false);
        inline for (@typeInfo(Ifaces).@"struct".field_names) |n| @field(ifs, n) = @ptrCast(c.SDL_LoadFunction(lib, n.ptr) orelse return false);
        return true;
    }

    fn pegar(reg: *Proxy, name: u32, iface: *const Interface, nome: [*:0]const u8, versao: u32) ?*Proxy {
        var a = [_]Arg{ .{ .u = name }, .{ .s = nome }, .{ .u = versao }, .{ .o = null } };
        return f.wl_proxy_marshal_array_flags(reg, 0, iface, versao, 0, &a);
    }

    fn preparar(_: *c.SDL_Window) bool {
        if (tentou) return pronto;
        tentou = true;
        const driver = c.SDL_GetCurrentVideoDriver() orelse return false;
        if (!std.mem.eql(u8, std.mem.span(driver), "wayland")) return false;
        display = @ptrCast(c.SDL_GetPointerProperty(c.SDL_GetGlobalProperties(), c.SDL_PROP_GLOBAL_VIDEO_WAYLAND_WL_DISPLAY_POINTER, null) orelse return false);
        if (!carregar()) return false;
        fila = f.wl_display_create_queue(display) orelse return false;
        const wr = f.wl_proxy_create_wrapper(display) orelse return false;
        f.wl_proxy_set_queue(wr, fila);
        var ra = [_]Arg{.{ .o = null }};
        const registro = f.wl_proxy_marshal_array_flags(wr, 1, ifs.wl_registry_interface, 1, 0, &ra);
        f.wl_proxy_wrapper_destroy(wr);
        const reg = registro orelse return false;
        defer f.wl_proxy_destroy(reg);
        var a: Achados = .{};
        _ = f.wl_proxy_add_listener(reg, &ouve_registro, &a);
        if (f.wl_display_roundtrip_queue(display, fila) < 0 or a.assento == 0 or a.gerente == 0) return false;
        assento = pegar(reg, a.assento, ifs.wl_seat_interface, "wl_seat", 1) orelse return false;
        gerente = pegar(reg, a.gerente, ifs.wl_data_device_manager_interface, "wl_data_device_manager", 3) orelse return false;
        var pa = [_]Arg{.{ .o = null }};
        const mouse = f.wl_proxy_marshal_array_flags(assento, 0, ifs.wl_pointer_interface, 1, 0, &pa) orelse return false;
        _ = f.wl_proxy_add_listener(mouse, &ouve_mouse, null);
        _ = f.wl_display_flush(display);
        pronto = true;
        return true;
    }

    fn cuidar() void {
        if (pronto) _ = f.wl_display_dispatch_queue_pending(display, fila);
    }

    fn comecar(w: *c.SDL_Window, path: []const u8) bool {
        if (!pronto or fonte != null) return false;
        wl.cuidar();
        const minha = c.SDL_GetPointerProperty(c.SDL_GetWindowProperties(w), c.SDL_PROP_WINDOW_WAYLAND_SURFACE_POINTER, null) orelse return false;
        if (!apertado or superficie != minha) return false;
        const gpa = std.heap.c_allocator;
        const nova = @import("../ui/legenda_copiar.zig").uriDe(gpa, path) catch return false;
        if (uri.len > 0) gpa.free(uri);
        uri = nova;
        if (uri.len > 4000) return false;
        var na = [_]Arg{.{ .o = null }};
        const s = f.wl_proxy_marshal_array_flags(gerente, 0, ifs.wl_data_source_interface, 3, 0, &na) orelse return false;
        fonte = s;
        _ = f.wl_proxy_add_listener(s, &ouve_fonte, null);
        var ma = [_]Arg{.{ .s = "text/uri-list" }};
        _ = f.wl_proxy_marshal_array_flags(s, 0, null, 3, 0, &ma);
        var aa = [_]Arg{.{ .u = 1 }}; // copiar
        _ = f.wl_proxy_marshal_array_flags(s, 2, null, 3, 0, &aa);
        var da = [_]Arg{ .{ .o = null }, .{ .o = assento } };
        const dev = f.wl_proxy_marshal_array_flags(gerente, 1, ifs.wl_data_device_interface, 3, 0, &da) orelse {
            largar();
            return false;
        };
        aparelho = dev;
        var ia = [_]Arg{ .{ .o = s }, .{ .o = minha }, .{ .o = null }, .{ .u = serial } };
        _ = f.wl_proxy_marshal_array_flags(dev, 0, null, 3, 0, &ia);
        _ = f.wl_display_flush(display);
        apertado = false;
        return true;
    }
};
