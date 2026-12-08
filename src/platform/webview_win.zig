//! A janelinha web no Windows (platform/webview.zig): o WebView2, que vem com o Windows
//! 10 e 11 (o mesmo motor do Edge). O WebView2Loader.dll não vem junto, então a parte
//! dele que usamos está aqui: achar o runtime instalado pelo registro (as chaves do
//! EdgeUpdate de cada canal, primeiro o estável) e chamar a função de criar o ambiente
//! da DLL do próprio runtime, como as reimplementações abertas do carregador fazem.
//!
//! As interfaces COM são só os números das funções na tabela de cada uma, conferidos com
//! o WebView2.h do SDK 1.0.2903.40 (licença BSD da Microsoft); os objetos que o runtime
//! chama de volta (os "handlers" e as opções do ambiente) são estáticos, um por evento.
//! A sessão é InPrivate (nada fica na pasta de dados) e precisa de um runtime de 2022 ou
//! mais novo (ICoreWebView2Environment10).
const std = @import("std");
const c = @import("c");
const proto = @import("webview_proto.zig");
const webview = @import("webview.zig");
const web_client = @import("../net/web_client.zig");
const Ctx = webview.Ctx;

const W = std.unicode.utf8ToUtf16LeStringLiteral;
const HRESULT = c_long;
const BOOL = c_int;
const S_OK: HRESULT = 0;
const E_NOINTERFACE: HRESULT = @bitCast(@as(u32, 0x80004002));
const E_POINTER: HRESULT = @bitCast(@as(u32, 0x80004003));

const Guid = extern struct { a: u32, b: u16, c: u16, d: [8]u8 };

fn guid(a: u32, b: u16, cc: u16, d: [8]u8) Guid {
    return .{ .a = a, .b = b, .c = cc, .d = d };
}

const iid_unknown = guid(0x00000000, 0x0000, 0x0000, .{ 0xc0, 0, 0, 0, 0, 0, 0, 0x46 });
const iid_environment10 = guid(0xee0eb9df, 0x6f12, 0x46ce, .{ 0xb5, 0x3f, 0x3f, 0x47, 0xb9, 0xc9, 0x28, 0xe0 });
const iid_settings2 = guid(0xee9a0f68, 0xf46c, 0x4e32, .{ 0xac, 0x23, 0xef, 0x8c, 0xac, 0x22, 0x4d, 0x2a });
const iid_webview4 = guid(0x20d02d59, 0x6df2, 0x42dc, .{ 0xbd, 0x06, 0xf9, 0x8a, 0x69, 0x4b, 0x13, 0x02 });
const iid_env_options = guid(0x2fde08a8, 0x1e9a, 0x4766, .{ 0x8c, 0x05, 0x95, 0xa9, 0xce, 0xb9, 0xd1, 0xc5 });
const iid_env_done = guid(0x4e8a3389, 0xc9d8, 0x4bd2, .{ 0xb6, 0xb5, 0x12, 0x4f, 0xee, 0x6c, 0xc1, 0x4d });
const iid_ctrl_done = guid(0x6c4819f3, 0xc9b7, 0x4260, .{ 0x81, 0x27, 0xc9, 0xf5, 0xbd, 0xe7, 0xf6, 0x8c });
const iid_nav = guid(0x9adbe429, 0xf36d, 0x432b, .{ 0x9d, 0xdc, 0xf8, 0x88, 0x1f, 0xbd, 0x76, 0xe3 });
const iid_new_window = guid(0xd4c185fe, 0xc81c, 0x4989, .{ 0x97, 0xaf, 0x2d, 0x3f, 0xa7, 0xab, 0x56, 0x51 });
const iid_resource = guid(0xab00b74c, 0x15f1, 0x4646, .{ 0x80, 0xe8, 0xe7, 0x63, 0x41, 0xd2, 0x5d, 0x71 });
const iid_permission = guid(0x15e1c6a3, 0xc72a, 0x4df3, .{ 0x91, 0xd7, 0xd0, 0x97, 0xfb, 0xec, 0x6b, 0xfd });
const iid_download = guid(0xefedc989, 0xc396, 0x41ca, .{ 0x83, 0xf7, 0x07, 0xf8, 0x45, 0xa5, 0x57, 0x24 });
const iid_process_failed = guid(0x79e0aea4, 0x990b, 0x42d9, .{ 0xaa, 0x1d, 0x0f, 0xcc, 0x2e, 0x5b, 0xc7, 0xf1 });
const iid_close = guid(0x5c19e9e0, 0x092f, 0x486b, .{ 0xaf, 0xfa, 0xca, 0x82, 0x31, 0x91, 0x30, 0x39 });
const iid_exec = guid(0x49511172, 0xcc67, 0x4bca, .{ 0x99, 0x23, 0x13, 0x71, 0x12, 0xf4, 0xc4, 0xcc });
const iid_add_script = guid(0xb99369f3, 0x9b11, 0x47b5, .{ 0xbc, 0x6f, 0x8e, 0x78, 0x95, 0xfc, 0xea, 0x17 });
const iid_webview2 = guid(0x9e8f0cf8, 0xe670, 0x4b5e, .{ 0xb2, 0xbc, 0x73, 0xe0, 0x61, 0xe3, 0x18, 0x4c });
const iid_response_received = guid(0x7de9898a, 0x24f5, 0x40c3, .{ 0xa2, 0xde, 0xd4, 0xf4, 0x58, 0xe6, 0x98, 0x28 });
const iid_get_content = guid(0x875738e1, 0x9fa2, 0x40e3, .{ 0x8b, 0x74, 0x2e, 0x89, 0x72, 0xdd, 0x6f, 0xe7 });
const iid_source_changed = guid(0x3c067f9f, 0x5388, 0x4772, .{ 0x8b, 0x48, 0x79, 0xf7, 0xef, 0x1a, 0xb3, 0x7c });
const iid_web_message = guid(0x57213f19, 0x00e6, 0x49fa, .{ 0x8e, 0x07, 0x89, 0x8e, 0xa0, 0x1e, 0xcb, 0xd2 });

/// Um objeto COM qualquer: só a tabela de funções.
const Com = extern struct { vtbl: [*]const ?*const anyopaque };

/// A função `i` da tabela de `obj`, com o tipo `F` (o primeiro argumento é o próprio objeto).
fn m(comptime F: type, obj: *Com, comptime i: usize) F {
    return @ptrCast(obj.vtbl[i].?);
}

fn release(obj: ?*Com) void {
    const o = obj orelse return;
    _ = m(*const fn (*Com) callconv(.c) u32, o, 2)(o);
}

fn query(obj: *Com, iid: *const Guid) ?*Com {
    var out: ?*Com = null;
    if (m(*const fn (*Com, *const Guid, *?*Com) callconv(.c) HRESULT, obj, 0)(obj, iid, &out) != S_OK) return null;
    return out;
}

// Os números das funções nas tabelas (WebView2.h).
const Env = struct {
    const create_web_resource_response = 4;
};
const Env10 = struct {
    const create_controller_options = 20;
    const create_controller_with_options = 21;
};
const CtrlOptions = struct {
    const put_is_in_private_mode_enabled = 6;
};
const Ctrl = struct {
    const put_is_visible = 4;
    const put_bounds = 6;
    const close = 24;
    const get_core_webview2 = 25;
};
const View = struct {
    const get_settings = 3;
    const get_source = 4;
    const navigate = 5;
    const add_navigation_starting = 7;
    const add_frame_navigation_starting = 17;
    const add_permission_requested = 23;
    const add_process_failed = 25;
    const add_script_to_execute_on_document_created = 27;
    const execute_script = 29;
    const add_new_window_requested = 44;
    const add_web_resource_requested = 55;
    const add_web_resource_requested_filter = 57;
    const add_window_close_requested = 59;
    const add_source_changed = 11;
    const add_web_message_received = 34;
    const stop = 43;
};
const View2 = struct {
    const add_web_resource_response_received = 61;
};
const ResponseArgs = struct {
    const get_request = 3;
    const get_response = 4;
};
const ResponseView = struct {
    const get_status_code = 4;
    const get_content = 6;
};
/// ISequentialStream::Read.
const stream_read = 3;
const View4 = struct {
    const add_download_starting = 75;
};
const Settings = struct {
    const put_is_web_message_enabled = 6;
    const put_is_status_bar_enabled = 10;
    const put_are_dev_tools_enabled = 12;
    const put_are_default_context_menus_enabled = 14;
    const put_are_host_objects_allowed = 16;
};
const Settings2 = struct {
    const put_user_agent = 22;
};
const NavArgs = struct {
    const get_uri = 3;
    const put_cancel = 8;
};
const NewWindowArgs = struct {
    const get_uri = 3;
    const put_handled = 6;
};
const ResourceArgs = struct {
    const get_request = 3;
    const put_response = 5;
};
const Request = struct {
    const get_uri = 3;
    const get_method = 5;
    const get_headers = 9;
};
const Headers = struct {
    const get_header = 3;
};
const PermissionArgs = struct {
    const put_state = 7;
};
const DownloadArgs = struct {
    const put_cancel = 5;
    const put_handled = 9;
};
const permission_deny = 2;
const resource_context_all = 0;

const Token = extern struct { value: i64 = 0 };
const Rect = extern struct { left: c_long, top: c_long, right: c_long, bottom: c_long };

// --- Os objetos que o runtime chama -------------------------------------------------------

/// Um objeto COM estático com uma função `Invoke` (os handlers do WebView2). Vive o
/// processo inteiro: AddRef e Release não contam.
fn Handler(comptime iid: Guid, comptime invoke: anytype) type {
    return struct {
        const Vtbl = extern struct {
            QueryInterface: *const fn (*Com, *const Guid, *?*anyopaque) callconv(.c) HRESULT = &qi,
            AddRef: *const fn (*Com) callconv(.c) u32 = &ref,
            Release: *const fn (*Com) callconv(.c) u32 = &ref,
            Invoke: @TypeOf(&invoke) = &invoke,
        };
        const vtbl: Vtbl = .{};
        var obj: Com = .{ .vtbl = @ptrCast(&vtbl) };

        fn qi(self: *Com, riid: *const Guid, out: *?*anyopaque) callconv(.c) HRESULT {
            if (std.mem.eql(u8, std.mem.asBytes(riid), std.mem.asBytes(&iid_unknown)) or std.mem.eql(u8, std.mem.asBytes(riid), std.mem.asBytes(&iid))) {
                out.* = self;
                return S_OK;
            }
            out.* = null;
            return E_NOINTERFACE;
        }

        fn ref(_: *Com) callconv(.c) u32 {
            return 1;
        }

        fn ptr() *Com {
            return &obj;
        }
    };
}

/// As opções do ambiente: só os argumentos do navegador (o proxy) mudam.
const Opcoes = struct {
    const Vtbl = extern struct {
        QueryInterface: *const fn (*Com, *const Guid, *?*anyopaque) callconv(.c) HRESULT = &qi,
        AddRef: *const fn (*Com) callconv(.c) u32 = &ref,
        Release: *const fn (*Com) callconv(.c) u32 = &ref,
        get_AdditionalBrowserArguments: *const fn (*Com, *?[*:0]u16) callconv(.c) HRESULT = &getArgs,
        put_AdditionalBrowserArguments: *const fn (*Com, ?[*:0]const u16) callconv(.c) HRESULT = &putStr,
        get_Language: *const fn (*Com, *?[*:0]u16) callconv(.c) HRESULT = &getEmpty,
        put_Language: *const fn (*Com, ?[*:0]const u16) callconv(.c) HRESULT = &putStr,
        get_TargetCompatibleBrowserVersion: *const fn (*Com, *?[*:0]u16) callconv(.c) HRESULT = &getVersion,
        put_TargetCompatibleBrowserVersion: *const fn (*Com, ?[*:0]const u16) callconv(.c) HRESULT = &putStr,
        get_AllowSingleSignOnUsingOSPrimaryAccount: *const fn (*Com, *BOOL) callconv(.c) HRESULT = &getFalse,
        put_AllowSingleSignOnUsingOSPrimaryAccount: *const fn (*Com, BOOL) callconv(.c) HRESULT = &putBool,
    };
    const vtbl: Vtbl = .{};
    var obj: Com = .{ .vtbl = @ptrCast(&vtbl) };
    var args: [400:0]u16 = @splat(0);

    fn qi(self: *Com, riid: *const Guid, out: *?*anyopaque) callconv(.c) HRESULT {
        if (std.mem.eql(u8, std.mem.asBytes(riid), std.mem.asBytes(&iid_unknown)) or std.mem.eql(u8, std.mem.asBytes(riid), std.mem.asBytes(&iid_env_options))) {
            out.* = self;
            return S_OK;
        }
        out.* = null;
        return E_NOINTERFACE;
    }
    fn ref(_: *Com) callconv(.c) u32 {
        return 1;
    }
    fn coStr(out: *?[*:0]u16, s: []const u16) HRESULT {
        const mem: ?[*]u16 = @ptrCast(@alignCast(c.CoTaskMemAlloc((s.len + 1) * 2)));
        const p = mem orelse return E_POINTER;
        @memcpy(p[0..s.len], s);
        p[s.len] = 0;
        out.* = p[0..s.len :0];
        return S_OK;
    }
    fn getArgs(_: *Com, out: *?[*:0]u16) callconv(.c) HRESULT {
        return coStr(out, std.mem.sliceTo(&args, 0));
    }
    fn getEmpty(_: *Com, out: *?[*:0]u16) callconv(.c) HRESULT {
        return coStr(out, &.{});
    }
    fn getVersion(_: *Com, out: *?[*:0]u16) callconv(.c) HRESULT {
        return coStr(out, W("131.0.2903.40"));
    }
    fn getFalse(_: *Com, out: *BOOL) callconv(.c) HRESULT {
        out.* = 0;
        return S_OK;
    }
    fn putStr(_: *Com, _: ?[*:0]const u16) callconv(.c) HRESULT {
        return S_OK;
    }
    fn putBool(_: *Com, _: BOOL) callconv(.c) HRESULT {
        return S_OK;
    }
};

// --- O estado (um processo, uma janela) ---------------------------------------------------

var ctx: *Ctx = undefined;
var hwnd: c.HWND = null;
var env: ?*Com = null;
var controller: ?*Com = null;
var wv: ?*Com = null;
var querying = false;
/// Quando a última pergunta à página saiu (uma que não volta não trava as seguintes).
var query_ms: i64 = 0;
/// A trava: o documento de cima foi para o app do Discord; até quando esperar o estado.
var guarda_ms: i64 = 0;
var quer_agora = false;
var shlwapi_mem_stream: ?*const fn (?[*]const u8, c_uint) callconv(.c) ?*Com = null;
const timer_id = 1;

fn agora() i64 {
    return Ctx.agora();
}

fn entregar(r: proto.Resultado) void {
    ctx.entregar(r);
    if (hwnd != null) _ = c.PostMessageW(hwnd, c.WM_CLOSE, 0, 0);
}

/// O endereço de agora do documento de cima (UTF-8, em `buf`).
fn fonte(buf: []u8) []const u8 {
    const v = wv orelse return "";
    var p: ?[*:0]u16 = null;
    if (m(*const fn (*Com, *?[*:0]u16) callconv(.c) HRESULT, v, View.get_source)(v, &p) != S_OK) return "";
    return utf8De(p, buf);
}

/// Um texto do COM (alocado com CoTaskMemAlloc) em UTF-8, e o original solto.
fn utf8De(p: ?[*:0]u16, buf: []u8) []const u8 {
    const s = p orelse return "";
    defer c.CoTaskMemFree(s);
    const w = std.mem.span(s);
    if (std.unicode.calcWtf8Len(w) > buf.len) return "";
    const n = std.unicode.wtf16LeToWtf8(buf, w);
    return buf[0..n];
}

/// As chaves de raiz do registro, como o Windows de 64 bits espera (com o sinal estendido).
fn hkey(v: u32) usize {
    return @bitCast(@as(isize, @as(i32, @bitCast(v))));
}

/// As funções do registro do advapi32 (já ligado no build), com a chave como número, como
/// em platform/notif_win.zig.
const reg = struct {
    extern "advapi32" fn RegOpenKeyExW(key: usize, sub: [*:0]const u16, options: u32, sam: u32, out: *usize) callconv(.winapi) i32;
    extern "advapi32" fn RegQueryValueExW(key: usize, name: [*:0]const u16, reserved: ?*u32, kind: ?*u32, data: ?[*]u8, size: *u32) callconv(.winapi) i32;
    extern "advapi32" fn RegCloseKey(key: usize) callconv(.winapi) i32;
};

/// Achado o runtime: o caminho da EmbeddedBrowserWebView.dll dele (UTF-16, com zero).
fn acharRuntime(out: *[600:0]u16) bool {
    const canais = [_][]const u8{
        "{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}", // estável
        "{2CD8A007-E189-409D-A2C8-9AF4EF3C72AA}", // beta
        "{0D50BFEC-CD6A-4F9A-964C-C7416E3ACB10}", // dev
        "{65C35B14-6C1D-4122-AC46-7148CC9D6497}", // canary
    };
    const raizes = [_]usize{ hkey(0x80000001), hkey(0x80000002) }; // HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE
    for (canais) |canal| for (raizes) |raiz| {
        var kb: [160]u8 = undefined;
        const key8 = std.fmt.bufPrint(&kb, "Software\\Microsoft\\EdgeUpdate\\ClientState\\{s}", .{canal}) catch continue;
        var key: [160:0]u16 = @splat(0);
        const kn = std.unicode.utf8ToUtf16Le(&key, key8) catch continue;
        key[kn] = 0;
        var hk: usize = 0;
        if (reg.RegOpenKeyExW(raiz, &key, 0, 0x20019 | 0x0200, &hk) != 0) continue; // KEY_READ | KEY_WOW64_32KEY
        defer _ = reg.RegCloseKey(hk);
        var dir: [520]u16 = @splat(0);
        var size: u32 = @intCast((dir.len - 1) * 2);
        if (reg.RegQueryValueExW(hk, W("EBWebView"), null, null, @ptrCast(&dir), &size) != 0) continue;
        const d = std.mem.sliceTo(&dir, 0);
        if (d.len == 0) continue;
        const tail = W("\\EBWebView\\x64\\EmbeddedBrowserWebView.dll");
        if (d.len + tail.len >= out.len) continue;
        @memcpy(out[0..d.len], d);
        @memcpy(out[d.len..][0..tail.len], tail);
        out[d.len + tail.len] = 0;
        if (c.GetFileAttributesW(out) != 0xFFFFFFFF) return true; // INVALID_FILE_ATTRIBUTES
    };
    return false;
}

/// A pasta de dados do WebView2: %LOCALAPPDATA%\larpercord\webview (a sessão é InPrivate,
/// mas o runtime precisa de uma pasta para os arquivos dele).
fn pastaDados(out: *[600:0]u16) bool {
    const n = c.GetEnvironmentVariableW(W("LOCALAPPDATA"), out, 520);
    if (n == 0 or n >= 520) return false;
    var len: usize = n;
    for ([_][]const u16{ W("\\larpercord"), W("\\webview") }) |part| {
        @memcpy(out[len..][0..part.len], part);
        len += part.len;
        out[len] = 0;
        _ = c.CreateDirectoryW(out, null);
    }
    return true;
}

/// O proxy do Chromium: `--proxy-server=esquema://host:porta`, sem login e senha (o
/// WebView2 não aceita eles aí). O socks5h vira socks5 (o Chromium já resolve o nome no proxy).
fn argumentosProxy() void {
    const p = ctx.pedido.proxy;
    if (p.len == 0) return;
    const sep = std.mem.indexOf(u8, p, "://") orelse return;
    const scheme = if (std.ascii.eqlIgnoreCase(p[0..sep], "socks5h")) "socks5" else p[0..sep];
    var rest = std.mem.trimEnd(u8, p[sep + 3 ..], "/");
    if (std.mem.lastIndexOfScalar(u8, rest, '@')) |at| {
        if (ctx.debug) std.debug.print("webview: o proxy tem login e senha; o WebView2 vai sem eles\n", .{});
        rest = rest[at + 1 ..];
    }
    var b: [300]u8 = undefined;
    const arg = std.fmt.bufPrint(&b, "--proxy-server=\"{s}://{s}\"", .{ scheme, rest }) catch return;
    const n = std.unicode.utf8ToUtf16Le(&Opcoes.args, arg) catch return;
    Opcoes.args[n] = 0;
}

pub fn run(cx: *Ctx) bool {
    ctx = cx;
    _ = c.CoInitializeEx(null, 2); // COINIT_APARTMENTTHREADED
    var dll: [600:0]u16 = @splat(0);
    if (!acharRuntime(&dll)) return false;
    // O runtime pelo caminho inteiro, com as DLLs que ele pede da pasta dele (a busca segura
    // de DLLs, platform/dll_pasta.zig, não olha lá sozinha): LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR
    // e LOAD_LIBRARY_SEARCH_DEFAULT_DIRS.
    const lib = c.LoadLibraryExW(&dll, null, 0x100 | 0x1000) orelse return false;
    const Create = *const fn (bool, c_int, ?[*:0]const u16, ?*Com, *Com) callconv(.c) HRESULT;
    const create: Create = @ptrCast(c.GetProcAddress(lib, "CreateWebViewEnvironmentWithOptionsInternal") orelse return false);
    if (c.LoadLibraryW(W("shlwapi.dll"))) |sh| {
        if (c.GetProcAddress(sh, "SHCreateMemStream")) |f| shlwapi_mem_stream = @ptrCast(f);
    }
    var dados: [600:0]u16 = @splat(0);
    if (!pastaDados(&dados)) return false;
    argumentosProxy();

    if (!criarJanela()) {
        ctx.entregar(.{ .nao = .falhou });
        return true;
    }
    // O primeiro argumento (true) pede a verificação da instância aberta; 0 = runtime instalado.
    if (create(true, 0, &dados, &Opcoes.obj, EnvDone.ptr()) < 0) {
        ctx.entregar(.{ .nao = .falhou });
        return true;
    }
    _ = c.SetTimer(hwnd, timer_id, 150, null);
    var msg: c.MSG = undefined;
    while (c.GetMessageW(&msg, null, 0, 0) > 0) {
        _ = c.TranslateMessage(&msg);
        _ = c.DispatchMessageW(&msg);
    }
    return true;
}

fn criarJanela() bool {
    const inst = c.GetModuleHandleW(null);
    const classe = W("larperCordWebview");
    var wc = std.mem.zeroes(c.WNDCLASSEXW);
    wc.cbSize = @sizeOf(c.WNDCLASSEXW);
    wc.lpfnWndProc = &janelaProc;
    wc.hInstance = inst;
    wc.hCursor = c.LoadCursorW(null, @ptrFromInt(32512)); // IDC_ARROW
    wc.lpszClassName = classe;
    if (c.RegisterClassExW(&wc) == 0) return false;
    var tb: [700:0]u16 = @splat(0);
    const titulo = if (ctx.pedido.titulo.len > 0) ctx.pedido.titulo else "larperCord";
    const tn = std.unicode.utf8ToUtf16Le(tb[0 .. tb.len - 1], titulo[0..@min(titulo.len, 600)]) catch 0;
    tb[tn] = 0;
    const w: c_int, const h: c_int = switch (ctx.tipo) {
        .captcha => .{ 480, 640 },
        .login => .{ 980, 760 },
    };
    const cw: c_int = @bitCast(@as(c_uint, 0x80000000)); // CW_USEDEFAULT
    hwnd = c.CreateWindowExW(0, classe, &tb, c.WS_OVERLAPPEDWINDOW, cw, cw, w, h, null, null, inst, null);
    if (hwnd == null) return false;
    _ = c.ShowWindow(hwnd, c.SW_SHOWNORMAL);
    _ = c.UpdateWindow(hwnd);
    return true;
}

fn ajustarTamanho() void {
    const ct = controller orelse return;
    var r: c.RECT = undefined;
    if (c.GetClientRect(hwnd, &r) == 0) return;
    const rect: Rect = .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
    _ = m(*const fn (*Com, Rect) callconv(.c) HRESULT, ct, Ctrl.put_bounds)(ct, rect);
}

fn janelaProc(h: c.HWND, msg: c.UINT, wp: c.WPARAM, lp: c.LPARAM) callconv(.c) c.LRESULT {
    switch (msg) {
        c.WM_SIZE => ajustarTamanho(),
        c.WM_TIMER => if (wp == timer_id) tick(),
        c.WM_CLOSE => {
            // Fechou a janela antes de terminar: cancelou.
            if (ctx.resultado == null) ctx.entregar(.{ .nao = .cancelado });
            if (controller) |ct| _ = m(*const fn (*Com) callconv(.c) HRESULT, ct, Ctrl.close)(ct);
            _ = c.DestroyWindow(h);
            return 0;
        },
        c.WM_DESTROY => {
            hwnd = null;
            c.PostQuitMessage(0);
            return 0;
        },
        else => {},
    }
    return c.DefWindowProcW(h, msg, wp, lp);
}

fn tick() void {
    if (ctx.resultado != null) return;
    if (ctx.entradaFechou()) {
        // O app desistiu: sai sem resultado.
        if (hwnd != null) _ = c.PostMessageW(hwnd, c.WM_CLOSE, 0, 0);
        return;
    }
    if (agora() - ctx.entrega.aberta_ms >= proto.vida_ms(ctx.tipo)) return entregar(.{ .nao = .expirou });
    // A trava sem resposta da página: falha, e sai.
    if (guarda_ms != 0 and agora() - guarda_ms >= proto.Desmonte.max_ms) return entregar(.{ .nao = .nao_capturou });
    var ub: [2048]u8 = undefined;
    const uri = fonte(&ub);
    if (ctx.tipo == .login and proto.rotaDoApp(proto.caminho(uri))) guardar();
    if (proto.documento(ctx.tipo, uri)) consultar(false);
}

/// Pergunta à página o que ela juntou (`agora_`: com o endereço de agora e o que ela guardou).
fn consultar(agora_: bool) void {
    if (ctx.resultado != null) return;
    const v = wv orelse return;
    if (querying and agora() - query_ms < 2000) {
        if (agora_) quer_agora = true;
        return;
    }
    var sb: [512:0]u16 = @splat(0);
    const n = std.unicode.utf8ToUtf16Le(sb[0 .. sb.len - 1], if (agora_) ctx.pegar_agora else ctx.pegar) catch return;
    sb[n] = 0;
    querying = true;
    query_ms = agora();
    if (agora_) quer_agora = false;
    if (m(*const fn (*Com, [*:0]const u16, *Com) callconv(.c) HRESULT, v, View.execute_script)(v, &sb, ExecDone.ptr()) != S_OK) querying = false;
}

/// A trava: o documento de cima foi para o app do Discord. Para a página, pergunta o estado e,
/// sem resposta até o teto, a entrada falha (e a janelinha sai mesmo assim).
fn guardar() void {
    if (guarda_ms != 0 or ctx.resultado != null) return;
    guarda_ms = agora();
    if (wv) |v| _ = m(*const fn (*Com) callconv(.c) HRESULT, v, View.stop)(v);
    consultar(true);
}

// --- Os handlers ---------------------------------------------------------------------------

const EnvDone = Handler(iid_env_done, envDone);
fn envDone(_: *Com, hr: HRESULT, e: ?*Com) callconv(.c) HRESULT {
    const got = e orelse return falha(hr);
    if (hr < 0) return falha(hr);
    // InPrivate precisa da interface de 2022 (ICoreWebView2Environment10).
    const e10 = query(got, &iid_environment10) orelse return falha(hr);
    env = e10;
    var opts: ?*Com = null;
    if (m(*const fn (*Com, *?*Com) callconv(.c) HRESULT, e10, Env10.create_controller_options)(e10, &opts) != S_OK) return falha(hr);
    const o = opts orelse return falha(hr);
    _ = m(*const fn (*Com, BOOL) callconv(.c) HRESULT, o, CtrlOptions.put_is_in_private_mode_enabled)(o, 1);
    const rc = m(*const fn (*Com, c.HWND, *Com, *Com) callconv(.c) HRESULT, e10, Env10.create_controller_with_options)(e10, hwnd, o, CtrlDone.ptr());
    release(o);
    if (rc < 0) return falha(rc);
    return S_OK;
}

fn falha(hr: HRESULT) HRESULT {
    if (ctx.debug) std.debug.print("webview: WebView2 falhou (0x{x})\n", .{@as(u32, @bitCast(hr))});
    entregar(.{ .nao = .falhou });
    return S_OK;
}

const CtrlDone = Handler(iid_ctrl_done, ctrlDone);
fn ctrlDone(_: *Com, hr: HRESULT, ct: ?*Com) callconv(.c) HRESULT {
    if (hr < 0) return falha(hr);
    const cc = ct orelse return falha(hr);
    _ = m(*const fn (*Com) callconv(.c) u32, cc, 1)(cc); // AddRef: fica nosso
    controller = cc;
    var core: ?*Com = null;
    if (m(*const fn (*Com, *?*Com) callconv(.c) HRESULT, cc, Ctrl.get_core_webview2)(cc, &core) != S_OK) return falha(hr);
    const v = core orelse return falha(hr);
    wv = v;
    ajustes(v);
    var tok: Token = .{};
    const Add = *const fn (*Com, *Com, *Token) callconv(.c) HRESULT;
    _ = m(Add, v, View.add_navigation_starting)(v, NavStarting.ptr(), &tok);
    _ = m(Add, v, View.add_frame_navigation_starting)(v, FrameNavStarting.ptr(), &tok);
    _ = m(Add, v, View.add_new_window_requested)(v, NewWindow.ptr(), &tok);
    _ = m(Add, v, View.add_permission_requested)(v, Permission.ptr(), &tok);
    _ = m(Add, v, View.add_process_failed)(v, ProcessFailed.ptr(), &tok);
    _ = m(Add, v, View.add_window_close_requested)(v, CloseRequested.ptr(), &tok);
    // Só um "acorda" da página: o resultado sai pela pergunta ao quadro principal.
    _ = m(Add, v, View.add_web_message_received)(v, WebMessage.ptr(), &tok);
    if (ctx.tipo == .login) {
        // A trava: o endereço do documento de cima muda também no pushState.
        _ = m(Add, v, View.add_source_changed)(v, SourceChanged.ptr(), &tok);
        // A resposta dos pedidos de entrada (login, segundo fator), que traz o token.
        if (query(v, &iid_webview2)) |v2| {
            _ = m(Add, v2, View2.add_web_resource_response_received)(v2, ResponseReceived.ptr(), &tok);
            release(v2);
        }
    }
    if (query(v, &iid_webview4)) |v4| {
        _ = m(Add, v4, View4.add_download_starting)(v4, Download.ptr(), &tok);
        release(v4);
    }
    _ = m(Add, v, View.add_web_resource_requested)(v, Resource.ptr(), &tok);
    // Captcha: a nossa página é servida no lugar de qualquer pedido ao discord.com (nenhum
    // sai para a rede). Entrada: os pedidos à API, para ler o Authorization que a página manda.
    const filtro = switch (ctx.tipo) {
        .captcha => W("https://discord.com/*"),
        .login => W("https://discord.com/api/*"),
    };
    _ = m(*const fn (*Com, [*:0]const u16, c_int) callconv(.c) HRESULT, v, View.add_web_resource_requested_filter)(v, filtro, resource_context_all);
    ajustarTamanho();
    _ = m(*const fn (*Com, BOOL) callconv(.c) HRESULT, cc, Ctrl.put_is_visible)(cc, 1);
    // O script do documento de cima entra antes da primeira página: navega quando ele estiver.
    const script = std.unicode.utf8ToUtf16LeAllocZ(std.heap.c_allocator, ctx.script) catch return falha(hr);
    defer std.heap.c_allocator.free(script);
    if (m(*const fn (*Com, [*:0]const u16, *Com) callconv(.c) HRESULT, v, View.add_script_to_execute_on_document_created)(v, script, ScriptAdded.ptr()) != S_OK) return falha(hr);
    return S_OK;
}

fn ajustes(v: *Com) void {
    var s: ?*Com = null;
    if (m(*const fn (*Com, *?*Com) callconv(.c) HRESULT, v, View.get_settings)(v, &s) != S_OK) return;
    const st = s orelse return;
    defer release(st);
    const Put = *const fn (*Com, BOOL) callconv(.c) HRESULT;
    _ = m(Put, st, Settings.put_are_dev_tools_enabled)(st, 0);
    _ = m(Put, st, Settings.put_are_default_context_menus_enabled)(st, 0);
    _ = m(Put, st, Settings.put_is_status_bar_enabled)(st, 0);
    _ = m(Put, st, Settings.put_are_host_objects_allowed)(st, 0);
    // O postMessage da página só acorda o lado nativo; o resultado é pego pelo
    // ExecuteScript no quadro principal, com a capacidade conferida.
    _ = m(Put, st, Settings.put_is_web_message_enabled)(st, 1);
    if (query(st, &iid_settings2)) |s2| {
        defer release(s2);
        // A página vê o mesmo navegador que o resto do app (net/web_client.zig).
        _ = m(*const fn (*Com, [*:0]const u16) callconv(.c) HRESULT, s2, Settings2.put_user_agent)(s2, W(web_client.user_agent));
    }
}

const ScriptAdded = Handler(iid_add_script, scriptAdded);
fn scriptAdded(_: *Com, hr: HRESULT, _: ?[*:0]const u16) callconv(.c) HRESULT {
    if (hr < 0) return falha(hr);
    const v = wv orelse return S_OK;
    const alvo = switch (ctx.tipo) {
        .captcha => W(proto.pagina_captcha),
        .login => W(proto.pagina_login),
    };
    _ = m(*const fn (*Com, [*:0]const u16) callconv(.c) HRESULT, v, View.navigate)(v, alvo);
    return S_OK;
}

/// A página de cima: só a nossa do captcha, ou o Discord na entrada.
const NavStarting = Handler(iid_nav, navStarting);
fn navStarting(_: *Com, _: *Com, args: *Com) callconv(.c) HRESULT {
    return navegar(args, true);
}

/// Os quadros dentro dela: o hCaptcha (e o Discord, na entrada).
const FrameNavStarting = Handler(iid_nav, frameNavStarting);
fn frameNavStarting(_: *Com, _: *Com, args: *Com) callconv(.c) HRESULT {
    return navegar(args, false);
}

fn navegar(args: *Com, topo: bool) HRESULT {
    var p: ?[*:0]u16 = null;
    var ub: [4096]u8 = undefined;
    const uri = if (m(*const fn (*Com, *?[*:0]u16) callconv(.c) HRESULT, args, NavArgs.get_uri)(args, &p) == S_OK) utf8De(p, &ub) else "";
    // Entrada: o app do Discord não carrega aqui; a janelinha pega o estado e sai.
    if (ctx.tipo == .login and proto.rotaDoApp(proto.caminho(uri))) {
        ctx.log("app do Discord barrado:", uri);
        _ = m(*const fn (*Com, BOOL) callconv(.c) HRESULT, args, NavArgs.put_cancel)(args, 1);
        guardar();
        return S_OK;
    }
    const ok = if (topo) proto.documento(ctx.tipo, uri) else proto.navegacao(ctx.tipo, uri);
    ctx.log(if (ok) "vai" else "barrado", uri);
    if (!ok) _ = m(*const fn (*Com, BOOL) callconv(.c) HRESULT, args, NavArgs.put_cancel)(args, 1);
    return S_OK;
}

/// Janela nova: nunca (marcar como tratada sem pôr uma janela bloqueia).
const NewWindow = Handler(iid_new_window, newWindow);
fn newWindow(_: *Com, _: *Com, args: *Com) callconv(.c) HRESULT {
    _ = m(*const fn (*Com, BOOL) callconv(.c) HRESULT, args, NewWindowArgs.put_handled)(args, 1);
    return S_OK;
}

/// Nenhuma permissão (câmera, microfone, notificação, local, área de transferência…).
const Permission = Handler(iid_permission, permission);
fn permission(_: *Com, _: *Com, args: *Com) callconv(.c) HRESULT {
    _ = m(*const fn (*Com, c_int) callconv(.c) HRESULT, args, PermissionArgs.put_state)(args, permission_deny);
    return S_OK;
}

const Download = Handler(iid_download, download);
fn download(_: *Com, _: *Com, args: *Com) callconv(.c) HRESULT {
    _ = m(*const fn (*Com, BOOL) callconv(.c) HRESULT, args, DownloadArgs.put_cancel)(args, 1);
    _ = m(*const fn (*Com, BOOL) callconv(.c) HRESULT, args, DownloadArgs.put_handled)(args, 1);
    return S_OK;
}

const ProcessFailed = Handler(iid_process_failed, processFailed);
fn processFailed(_: *Com, _: *Com, _: *Com) callconv(.c) HRESULT {
    entregar(.{ .nao = .falhou });
    return S_OK;
}

const CloseRequested = Handler(iid_close, closeRequested);
fn closeRequested(_: *Com, _: *Com, _: ?*Com) callconv(.c) HRESULT {
    entregar(.{ .nao = .cancelado });
    return S_OK;
}

const Resource = Handler(iid_resource, resource);
fn resource(_: *Com, _: *Com, args: *Com) callconv(.c) HRESULT {
    var req: ?*Com = null;
    if (m(*const fn (*Com, *?*Com) callconv(.c) HRESULT, args, ResourceArgs.get_request)(args, &req) != S_OK) return S_OK;
    const r = req orelse return S_OK;
    defer release(r);
    var p: ?[*:0]u16 = null;
    var ub: [4096]u8 = undefined;
    const uri = if (m(*const fn (*Com, *?[*:0]u16) callconv(.c) HRESULT, r, Request.get_uri)(r, &p) == S_OK) utf8De(p, &ub) else "";
    switch (ctx.tipo) {
        .captcha => {
            var mp: ?[*:0]u16 = null;
            var mb: [16]u8 = undefined;
            const method = if (m(*const fn (*Com, *?[*:0]u16) callconv(.c) HRESULT, r, Request.get_method)(r, &mp) == S_OK) utf8De(mp, &mb) else "";
            const pagina = std.mem.eql(u8, method, "GET") and proto.paginaCaptcha(uri);
            if (!pagina) ctx.log("discord.com barrado", uri);
            responder(args, pagina);
        },
        .login => {
            if (ctx.resultado != null or !proto.apiDiscord(uri)) return S_OK;
            var hs: ?*Com = null;
            if (m(*const fn (*Com, *?*Com) callconv(.c) HRESULT, r, Request.get_headers)(r, &hs) != S_OK) return S_OK;
            const h = hs orelse return S_OK;
            defer release(h);
            var vp: ?[*:0]u16 = null;
            if (m(*const fn (*Com, [*:0]const u16, *?[*:0]u16) callconv(.c) HRESULT, h, Headers.get_header)(h, W("Authorization"), &vp) != S_OK) return S_OK;
            var vb: [512]u8 = undefined;
            const valor = utf8De(vp, &vb);
            defer std.crypto.secureZero(u8, &vb);
            var sb: [2048]u8 = undefined;
            if (ctx.entrega.cabecalho(agora(), uri, fonte(&sb), valor)) |res| entregar(res);
        },
    }
    return S_OK;
}

/// A resposta local: a página do captcha (com a CSP também no cabeçalho), ou 404 vazio.
fn responder(args: *Com, pagina: bool) void {
    const e = env orelse return;
    const mk = shlwapi_mem_stream orelse return;
    const body: []const u8 = if (pagina) webview.html_captcha else "";
    const stream = mk(body.ptr, @intCast(body.len)) orelse return;
    defer release(stream);
    const headers = comptime blk: {
        @setEvalBranchQuota(20_000);
        break :blk W("Content-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nContent-Security-Policy: " ++ webview.csp);
    };
    var resp: ?*Com = null;
    const Create = *const fn (*Com, *Com, c_int, [*:0]const u16, [*:0]const u16, *?*Com) callconv(.c) HRESULT;
    if (m(Create, e, Env.create_web_resource_response)(e, stream, if (pagina) 200 else 404, if (pagina) W("OK") else W("Not Found"), headers, &resp) != S_OK) return;
    const rp = resp orelse return;
    defer release(rp);
    _ = m(*const fn (*Com, *Com) callconv(.c) HRESULT, args, ResourceArgs.put_response)(args, rp);
}

/// O que a página guardou (um texto JSON: `null`, `false` ou a string).
const ExecDone = Handler(iid_exec, execDone);
fn execDone(_: *Com, hr: HRESULT, json: ?[*:0]const u16) callconv(.c) HRESULT {
    querying = false;
    defer if (quer_agora and ctx.resultado == null) consultar(true);
    if (hr < 0 or ctx.resultado != null) return S_OK;
    const jw = std.mem.span(json orelse return S_OK);
    const teto: usize = if (ctx.tipo == .login) proto.max_lote else proto.max_linha;
    if (jw.len < 2 or jw.len > teto * 2) return S_OK;
    var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const raw = a.alloc(u8, std.unicode.calcWtf8Len(jw)) catch return S_OK;
    defer std.crypto.secureZero(u8, raw);
    const n = std.unicode.wtf16LeToWtf8(raw, jw);
    const body = std.json.parseFromSliceLeaky([]const u8, a, raw[0..n], .{}) catch return S_OK;
    defer std.crypto.secureZero(u8, @constCast(body));
    var ub: [2048]u8 = undefined;
    const here = fonte(&ub);
    const r = switch (ctx.tipo) {
        .captcha => ctx.entrega.aceitar(agora(), here, body),
        .login => ctx.entrega.lote(a, agora(), here, body),
    };
    if (r) |x| entregar(x);
    return S_OK;
}

/// A página mandou algo para a fila: pergunta já, sem esperar o relógio.
const WebMessage = Handler(iid_web_message, webMessage);
fn webMessage(_: *Com, _: *Com, _: *Com) callconv(.c) HRESULT {
    consultar(false);
    return S_OK;
}

/// Entrada: o endereço do documento de cima mudou (navegação ou pushState).
const SourceChanged = Handler(iid_source_changed, sourceChanged);
fn sourceChanged(_: *Com, _: *Com, _: ?*Com) callconv(.c) HRESULT {
    var ub: [2048]u8 = undefined;
    const uri = fonte(&ub);
    if (proto.rotaDoApp(proto.caminho(uri))) {
        ctx.log("o documento foi para o app do Discord:", uri);
        guardar();
    }
    return S_OK;
}

/// Entrada: a resposta de um pedido à API. Dos de entrada (login, segundo fator), o corpo
/// é lido (GetContent) e conferido como o que a página manda.
const ResponseReceived = Handler(iid_response_received, responseReceived);
fn responseReceived(_: *Com, _: *Com, args: *Com) callconv(.c) HRESULT {
    if (ctx.resultado != null) return S_OK;
    var req: ?*Com = null;
    if (m(*const fn (*Com, *?*Com) callconv(.c) HRESULT, args, ResponseArgs.get_request)(args, &req) != S_OK) return S_OK;
    const r = req orelse return S_OK;
    defer release(r);
    var up: ?[*:0]u16 = null;
    var ub: [2048]u8 = undefined;
    const uri = if (m(*const fn (*Com, *?[*:0]u16) callconv(.c) HRESULT, r, Request.get_uri)(r, &up) == S_OK) utf8De(up, &ub) else "";
    if (!proto.apiEntrada(uri)) return S_OK;
    var resp: ?*Com = null;
    if (m(*const fn (*Com, *?*Com) callconv(.c) HRESULT, args, ResponseArgs.get_response)(args, &resp) != S_OK) return S_OK;
    const rv = resp orelse return S_OK;
    defer release(rv);
    var status: c_int = 0;
    _ = m(*const fn (*Com, *c_int) callconv(.c) HRESULT, rv, ResponseView.get_status_code)(rv, &status);
    const pedido = Conteudo.novo(uri, status) orelse return S_OK;
    _ = m(*const fn (*Com, *Com) callconv(.c) HRESULT, rv, ResponseView.get_content)(rv, pedido.com());
    // A nossa referência: o runtime segura a dele enquanto precisar (e solta no fim).
    _ = Conteudo.solta(pedido.com());
    return S_OK;
}

/// O handler do GetContent de uma resposta: um objeto por pedido (com o endereço e o
/// status), contado de verdade, solto quando o runtime largar.
const Conteudo = extern struct {
    vtbl: [*]const ?*const anyopaque,
    refs: u32,
    status: c_int,
    url_len: u32,
    url: [2048]u8,

    const tabela = [_]?*const anyopaque{ @ptrCast(&qi), @ptrCast(&ref), @ptrCast(&solta), @ptrCast(&invoke) };

    fn novo(url: []const u8, status: c_int) ?*Conteudo {
        if (url.len > 2048) return null;
        const o = std.heap.c_allocator.create(Conteudo) catch return null;
        o.* = .{ .vtbl = &tabela, .refs = 1, .status = status, .url_len = @intCast(url.len), .url = undefined };
        @memcpy(o.url[0..url.len], url);
        return o;
    }

    fn com(o: *Conteudo) *Com {
        return @ptrCast(o);
    }

    fn de(c_: *Com) *Conteudo {
        return @ptrCast(@alignCast(c_));
    }

    fn qi(self: *Com, riid: *const Guid, out: *?*anyopaque) callconv(.c) HRESULT {
        if (std.mem.eql(u8, std.mem.asBytes(riid), std.mem.asBytes(&iid_unknown)) or std.mem.eql(u8, std.mem.asBytes(riid), std.mem.asBytes(&iid_get_content))) {
            _ = ref(self);
            out.* = self;
            return S_OK;
        }
        out.* = null;
        return E_NOINTERFACE;
    }

    fn ref(self: *Com) callconv(.c) u32 {
        const o = de(self);
        o.refs += 1;
        return o.refs;
    }

    fn solta(self: *Com) callconv(.c) u32 {
        const o = de(self);
        o.refs -= 1;
        const n = o.refs;
        if (n == 0) std.heap.c_allocator.destroy(o);
        return n;
    }

    fn invoke(self: *Com, hr: HRESULT, stream: ?*Com) callconv(.c) HRESULT {
        const o = de(self);
        if (hr < 0 or ctx.resultado != null) return S_OK;
        const st = stream orelse return S_OK;
        var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const buf = a.alloc(u8, proto.max_corpo + 1) catch return S_OK;
        defer std.crypto.secureZero(u8, buf);
        var len: usize = 0;
        while (len < buf.len) {
            var got: u32 = 0;
            const rc = m(*const fn (*Com, [*]u8, u32, *u32) callconv(.c) HRESULT, st, stream_read)(st, buf.ptr + len, @intCast(buf.len - len), &got);
            if (rc < 0 or got == 0) break;
            len += got;
        }
        var ub: [2048]u8 = undefined;
        ctx.log("resposta de entrada (nativo):", o.url[0..o.url_len]);
        if (ctx.entrega.resposta(a, agora(), o.url[0..o.url_len], fonte(&ub), o.status, buf[0..len])) |r| entregar(r);
        return S_OK;
    }
};
