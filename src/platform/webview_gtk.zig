//! A janelinha web no Linux (platform/webview.zig): o WebKitGTK do sistema, carregado na
//! hora com SDL_LoadObject, como o FFmpeg (platform/ffmpeg.zig). Primeiro o webkitgtk-6.0
//! (GTK 4), depois o webkit2gtk-4.1 (GTK 3). As funções estão declaradas aqui à mão;
//! as structs do GTK e do WebKit são opacas para nós. Sem nenhum dos dois, quem chamou
//! diz qual pacote instalar.
//!
//! Só roda no processo da janelinha: um processo, uma janela, por isso o estado é global.
const std = @import("std");
const c = @import("c");
const proto = @import("webview_proto.zig");
const webview = @import("webview.zig");
const web_client = @import("../net/web_client.zig");
const Ctx = webview.Ctx;

const GType = usize;
const GValue = extern struct { g_type: GType = 0, data: [2]u64 = .{ 0, 0 } };
const GError = extern struct { domain: u32, code: c_int, message: ?[*:0]const u8 };
const Obj = *anyopaque;
const Fn = *const anyopaque;

/// O que vale nas duas versões (o nome do campo é o símbolo).
const Api = struct {
    g_signal_connect_data: *const fn (Obj, [*:0]const u8, Fn, ?*anyopaque, ?*anyopaque, c_int) callconv(.c) c_ulong,
    g_object_unref: *const fn (Obj) callconv(.c) void,
    g_main_loop_new: *const fn (?*anyopaque, c_int) callconv(.c) ?Obj,
    g_main_loop_run: *const fn (Obj) callconv(.c) void,
    g_main_loop_quit: *const fn (Obj) callconv(.c) void,
    g_timeout_add: *const fn (c_uint, *const fn (?*anyopaque) callconv(.c) c_int, ?*anyopaque) callconv(.c) c_uint,
    g_free: *const fn (?*anyopaque) callconv(.c) void,
    g_error_free: *const fn (*GError) callconv(.c) void,
    g_set_prgname: *const fn ([*:0]const u8) callconv(.c) void,
    g_type_check_instance_is_a: *const fn (Obj, GType) callconv(.c) c_int,

    // GTK 3 recebe (argc, argv) e o tipo da janela; o 4 não recebe nada: os argumentos a
    // mais não fazem mal na convenção do C.
    gtk_init_check: *const fn (?*anyopaque, ?*anyopaque) callconv(.c) c_int,
    gtk_window_new: *const fn (c_int) callconv(.c) ?Obj,
    gtk_window_set_title: *const fn (Obj, [*:0]const u8) callconv(.c) void,
    gtk_window_set_default_size: *const fn (Obj, c_int, c_int) callconv(.c) void,
    gtk_window_present: *const fn (Obj) callconv(.c) void,

    webkit_web_view_get_type: *const fn () callconv(.c) GType,
    webkit_web_view_load_html: *const fn (Obj, [*:0]const u8, ?[*:0]const u8) callconv(.c) void,
    webkit_web_view_load_uri: *const fn (Obj, [*:0]const u8) callconv(.c) void,
    webkit_web_view_get_uri: *const fn (Obj) callconv(.c) ?[*:0]const u8,
    webkit_web_view_get_settings: *const fn (Obj) callconv(.c) ?Obj,
    webkit_web_view_get_user_content_manager: *const fn (Obj) callconv(.c) ?Obj,
    webkit_web_view_evaluate_javascript: *const fn (Obj, [*:0]const u8, isize, ?[*:0]const u8, ?[*:0]const u8, ?Obj, *const fn (?Obj, Obj, ?*anyopaque) callconv(.c) void, ?*anyopaque) callconv(.c) void,
    webkit_web_view_evaluate_javascript_finish: *const fn (Obj, Obj, *?*GError) callconv(.c) ?Obj,
    jsc_value_is_string: *const fn (Obj) callconv(.c) c_int,
    jsc_value_is_null: *const fn (Obj) callconv(.c) c_int,
    jsc_value_to_string: *const fn (Obj) callconv(.c) ?[*:0]u8,

    webkit_settings_set_user_agent: *const fn (Obj, [*:0]const u8) callconv(.c) void,
    webkit_settings_set_enable_developer_extras: *const fn (Obj, c_int) callconv(.c) void,
    webkit_settings_set_javascript_can_open_windows_automatically: *const fn (Obj, c_int) callconv(.c) void,
    webkit_settings_set_javascript_can_access_clipboard: *const fn (Obj, c_int) callconv(.c) void,
    webkit_settings_set_enable_media: *const fn (Obj, c_int) callconv(.c) void,
    webkit_settings_set_enable_webaudio: *const fn (Obj, c_int) callconv(.c) void,
    webkit_settings_set_enable_webrtc: *const fn (Obj, c_int) callconv(.c) void,
    webkit_settings_set_enable_media_stream: *const fn (Obj, c_int) callconv(.c) void,
    webkit_settings_set_enable_write_console_messages_to_stdout: *const fn (Obj, c_int) callconv(.c) void,
    webkit_settings_set_allow_top_navigation_to_data_urls: *const fn (Obj, c_int) callconv(.c) void,
    webkit_settings_set_enable_back_forward_navigation_gestures: *const fn (Obj, c_int) callconv(.c) void,
    webkit_settings_set_hardware_acceleration_policy: *const fn (Obj, c_int) callconv(.c) void,

    webkit_user_script_new: *const fn ([*:0]const u8, c_int, c_int, ?[*]const ?[*:0]const u8, ?[*]const ?[*:0]const u8) callconv(.c) ?Obj,
    webkit_user_content_manager_add_script: *const fn (Obj, Obj) callconv(.c) void,
    webkit_user_script_unref: *const fn (Obj) callconv(.c) void,

    webkit_policy_decision_use: *const fn (Obj) callconv(.c) void,
    webkit_policy_decision_ignore: *const fn (Obj) callconv(.c) void,
    webkit_navigation_policy_decision_get_navigation_action: *const fn (Obj) callconv(.c) ?Obj,
    webkit_navigation_action_get_request: *const fn (Obj) callconv(.c) ?Obj,
    webkit_response_policy_decision_get_request: *const fn (Obj) callconv(.c) ?Obj,
    webkit_response_policy_decision_is_main_frame_main_resource: *const fn (Obj) callconv(.c) c_int,
    webkit_response_policy_decision_is_mime_type_supported: *const fn (Obj) callconv(.c) c_int,
    webkit_uri_request_get_uri: *const fn (Obj) callconv(.c) ?[*:0]const u8,
    webkit_uri_request_get_http_headers: *const fn (Obj) callconv(.c) ?Obj,
    soup_message_headers_get_one: *const fn (Obj, [*:0]const u8) callconv(.c) ?[*:0]const u8,

    webkit_permission_request_allow: *const fn (Obj) callconv(.c) void,
    webkit_permission_request_deny: *const fn (Obj) callconv(.c) void,
    webkit_website_data_access_permission_request_get_type: *const fn () callconv(.c) GType,
    webkit_website_data_access_permission_request_get_requesting_domain: *const fn (Obj) callconv(.c) ?[*:0]const u8,
    webkit_website_data_access_permission_request_get_current_domain: *const fn (Obj) callconv(.c) ?[*:0]const u8,
    webkit_authentication_request_is_for_proxy: *const fn (Obj) callconv(.c) c_int,
    webkit_authentication_request_is_retry: *const fn (Obj) callconv(.c) c_int,
    webkit_authentication_request_authenticate: *const fn (Obj, ?Obj) callconv(.c) void,
    webkit_authentication_request_cancel: *const fn (Obj) callconv(.c) void,
    webkit_credential_new: *const fn ([*:0]const u8, [*:0]const u8, c_int) callconv(.c) ?Obj,
    webkit_credential_free: *const fn (Obj) callconv(.c) void,
    webkit_file_chooser_request_cancel: *const fn (Obj) callconv(.c) void,
    webkit_download_cancel: *const fn (Obj) callconv(.c) void,
    webkit_network_proxy_settings_new: *const fn ([*:0]const u8, ?[*]const ?[*:0]const u8) callconv(.c) ?Obj,
    webkit_network_proxy_settings_free: *const fn (Obj) callconv(.c) void,
};

/// Só do webkitgtk-6.0 (GTK 4): a sessão de rede efêmera vai na construção da view.
const Api6 = struct {
    gtk_window_set_child: *const fn (Obj, ?Obj) callconv(.c) void,
    webkit_network_session_new_ephemeral: *const fn () callconv(.c) ?Obj,
    webkit_network_session_get_type: *const fn () callconv(.c) GType,
    webkit_network_session_set_proxy_settings: *const fn (Obj, c_int, ?Obj) callconv(.c) void,
    webkit_network_session_set_tls_errors_policy: *const fn (Obj, c_int) callconv(.c) void,
    webkit_network_session_set_persistent_credential_storage_enabled: *const fn (Obj, c_int) callconv(.c) void,
    g_object_new_with_properties: *const fn (GType, c_uint, [*]const [*:0]const u8, [*]const GValue) callconv(.c) ?Obj,
    g_value_init: *const fn (*GValue, GType) callconv(.c) *GValue,
    g_value_set_object: *const fn (*GValue, ?Obj) callconv(.c) void,
    g_value_unset: *const fn (*GValue) callconv(.c) void,
};

/// Só do webkit2gtk-4.1 (GTK 3): o contexto efêmero.
const Api41 = struct {
    gtk_container_add: *const fn (Obj, Obj) callconv(.c) void,
    gtk_widget_show_all: *const fn (Obj) callconv(.c) void,
    webkit_web_context_new_ephemeral: *const fn () callconv(.c) ?Obj,
    webkit_web_view_new_with_context: *const fn (Obj) callconv(.c) ?Obj,
    webkit_web_context_get_website_data_manager: *const fn (Obj) callconv(.c) ?Obj,
    webkit_website_data_manager_set_network_proxy_settings: *const fn (Obj, c_int, ?Obj) callconv(.c) void,
    webkit_website_data_manager_set_tls_errors_policy: *const fn (Obj, c_int) callconv(.c) void,
};

/// Os nomes de cada versão, do mais novo para o mais velho.
const libs6 = [_][*:0]const u8{ "libwebkitgtk-6.0.so.4", "libwebkitgtk-6.0.so" };
const libs41 = [_][*:0]const u8{ "libwebkit2gtk-4.1.so.0", "libwebkit2gtk-4.1.so" };

// WebKitPolicyDecisionType, WebKitUserContentInjectedFrames, WebKitUserScriptInjectionTime,
// WebKitTLSErrorsPolicy, WebKitNetworkProxyMode, WebKitCredentialPersistence.
const policy_navigation = 0;
const policy_new_window = 1;
const policy_response = 2;
const inject_top_frame = 1;
const inject_start = 0;
const tls_fail = 1;
const proxy_custom = 2;
const credential_none = 0;
/// WEBKIT_HARDWARE_ACCELERATION_POLICY_NEVER: 1 no 6.0, 2 no 4.1. Sem aceleração não há
/// EGL nem DMA-BUF para dar errado (Wayland, máquina virtual, Xvfb).
fn semAceleracao() c_int {
    return if (gtk4) 1 else 2;
}

var api: Api = undefined;
var api6: Api6 = undefined;
var api41: Api41 = undefined;
var gtk4 = false;
var ctx: *Ctx = undefined;
var loop: Obj = undefined;
var view: Obj = undefined;
var querying = false;
/// LARPER_WEBVIEW_DEBUG: o que a última pergunta à página achou (uma linha a cada mudança).
var ponte: enum { nada, ausente, pronta } = .nada;
/// O login e a senha do proxy (para quando o proxy pedir), decodificados.
var proxy_user: [256:0]u8 = @splat(0);
var proxy_pass: [256:0]u8 = @splat(0);

fn load(comptime T: type, lib: *c.SDL_SharedObject, out: *T) bool {
    inline for (@typeInfo(T).@"struct".field_names) |name| {
        const sym: [*:0]const u8 = name ++ "";
        const p = c.SDL_LoadFunction(lib, sym) orelse {
            if (ctx.debug) std.debug.print("webview: falta {s}\n", .{name});
            return false;
        };
        @field(out, name) = @ptrCast(p);
    }
    return true;
}

fn abrirLib() bool {
    // LARPER_WEBVIEW_GTK3=1 pula o 6.0 (para conferir o caminho do 4.1 onde os dois existem).
    if (c.SDL_getenv("LARPER_WEBVIEW_GTK3") == null) for (libs6) |name| if (c.SDL_LoadObject(name)) |lib| {
        if (load(Api, lib, &api) and load(Api6, lib, &api6)) {
            gtk4 = true;
            return true;
        }
        // Um 6.0 velho demais: não dá para pôr o GTK 3 no mesmo processo do 4.
        return false;
    };
    for (libs41) |name| if (c.SDL_LoadObject(name)) |lib| {
        return load(Api, lib, &api) and load(Api41, lib, &api41);
    };
    return false;
}

fn connect(obj: Obj, signal: [*:0]const u8, cb: Fn) void {
    _ = api.g_signal_connect_data(obj, signal, cb, null, null, 0);
}

fn uriDe(p: ?[*:0]const u8) []const u8 {
    return if (p) |s| std.mem.span(s) else "";
}

fn sair() void {
    api.g_main_loop_quit(loop);
}

fn entregar(r: proto.Resultado) void {
    ctx.entregar(r);
    sair();
}

/// false: este sistema não tem o WebKitGTK (quem chamou diz qual pacote instalar).
pub fn run(cx: *Ctx) bool {
    ctx = cx;
    if (!abrirLib()) return false;
    ctx.log("motor", if (gtk4) "webkitgtk-6.0 (GTK 4)" else "webkit2gtk-4.1 (GTK 3)");
    api.g_set_prgname("larpercord");
    if (api.gtk_init_check(null, null) == 0) {
        // Sem tela (sem DISPLAY nem WAYLAND_DISPLAY).
        ctx.entregar(.{ .nao = .falhou });
        return true;
    }
    loop = api.g_main_loop_new(null, 0) orelse return false;
    view = criarView() orelse {
        ctx.entregar(.{ .nao = .falhou });
        return true;
    };
    ajustes();
    if (api.webkit_web_view_get_user_content_manager(view)) |ucm| {
        const allow = [_:null]?[*:0]const u8{"https://discord.com/*"};
        if (api.webkit_user_script_new(ctx.script.ptr, inject_top_frame, inject_start, &allow, null)) |s| {
            api.webkit_user_content_manager_add_script(ucm, s);
            api.webkit_user_script_unref(s);
        }
    }
    connect(view, "decide-policy", @ptrCast(&decidePolicy));
    connect(view, "create", @ptrCast(&criarJanela));
    connect(view, "permission-request", @ptrCast(&permissao));
    connect(view, "authenticate", @ptrCast(&autenticar));
    connect(view, "run-file-chooser", @ptrCast(&arquivo));
    connect(view, "context-menu", @ptrCast(&engolir));
    connect(view, "enter-fullscreen", @ptrCast(&engolir));
    connect(view, "print", @ptrCast(&engolir));
    connect(view, "show-notification", @ptrCast(&engolir));
    connect(view, "close", @ptrCast(&fechouPagina));
    connect(view, "web-process-terminated", @ptrCast(&processoCaiu));
    if (ctx.tipo == .login) connect(view, "resource-load-started", @ptrCast(&recursoComecou));

    const win = api.gtk_window_new(0) orelse return false;
    var tb: [700]u8 = undefined;
    const titulo = std.fmt.bufPrintSentinel(&tb, "{s}", .{if (ctx.pedido.titulo.len > 0) ctx.pedido.titulo else "larperCord"}, 0) catch "larperCord";
    api.gtk_window_set_title(win, titulo.ptr);
    switch (ctx.tipo) {
        .captcha => api.gtk_window_set_default_size(win, 480, 640),
        .login => api.gtk_window_set_default_size(win, 980, 760),
    }
    if (gtk4) {
        api6.gtk_window_set_child(win, view);
        connect(win, "close-request", @ptrCast(&fechouJanela));
    } else {
        api41.gtk_container_add(win, view);
        connect(win, "delete-event", @ptrCast(&fechouJanela));
        api41.gtk_widget_show_all(win);
    }
    switch (ctx.tipo) {
        .captcha => api.webkit_web_view_load_html(view, webview.html_captcha, proto.pagina_captcha),
        .login => api.webkit_web_view_load_uri(view, proto.pagina_login),
    }
    api.gtk_window_present(win);
    _ = api.g_timeout_add(150, &tick, null);
    api.g_main_loop_run(loop);
    return true;
}

/// A view numa sessão efêmera (nada vai para o disco), com o proxy e sem downloads.
fn criarView() ?Obj {
    var proxy_buf: [300]u8 = undefined;
    const proxy = proxyUri(&proxy_buf);
    const ps: ?Obj = if (proxy) |p| api.webkit_network_proxy_settings_new(p.ptr, null) else null;
    defer if (ps) |x| api.webkit_network_proxy_settings_free(x);
    if (gtk4) {
        const session = api6.webkit_network_session_new_ephemeral() orelse return null;
        api6.webkit_network_session_set_tls_errors_policy(session, tls_fail);
        api6.webkit_network_session_set_persistent_credential_storage_enabled(session, 0);
        if (ps) |x| api6.webkit_network_session_set_proxy_settings(session, proxy_custom, x);
        connect(session, "download-started", @ptrCast(&baixar));
        var v: GValue = .{};
        _ = api6.g_value_init(&v, api6.webkit_network_session_get_type());
        api6.g_value_set_object(&v, session);
        defer api6.g_value_unset(&v);
        const names = [_][*:0]const u8{"network-session"};
        const values = [_]GValue{v};
        return api6.g_object_new_with_properties(api.webkit_web_view_get_type(), 1, &names, &values);
    }
    const wctx = api41.webkit_web_context_new_ephemeral() orelse return null;
    if (api41.webkit_web_context_get_website_data_manager(wctx)) |m| {
        api41.webkit_website_data_manager_set_tls_errors_policy(m, tls_fail);
        if (ps) |x| api41.webkit_website_data_manager_set_network_proxy_settings(m, proxy_custom, x);
    }
    connect(wctx, "download-started", @ptrCast(&baixar));
    return api41.webkit_web_view_new_with_context(wctx);
}

/// O proxy para o GIO: o socks5h vira socks5 (o GIO já manda o nome para o proxy
/// resolver). O login e a senha também ficam guardados para o proxy HTTP que pedir.
fn proxyUri(buf: []u8) ?[:0]const u8 {
    const p = ctx.pedido.proxy;
    if (p.len == 0) return null;
    const sep = std.mem.indexOf(u8, p, "://") orelse return null;
    const scheme = if (std.ascii.eqlIgnoreCase(p[0..sep], "socks5h")) "socks5" else p[0..sep];
    const rest = std.mem.trimEnd(u8, p[sep + 3 ..], "/");
    if (std.mem.lastIndexOfScalar(u8, rest, '@')) |at| {
        const cred = rest[0..at];
        const colon = std.mem.indexOfScalar(u8, cred, ':') orelse cred.len;
        decodificar(&proxy_user, cred[0..colon]);
        if (colon < cred.len) decodificar(&proxy_pass, cred[colon + 1 ..]);
    }
    return std.fmt.bufPrintSentinel(buf, "{s}://{s}", .{ scheme, rest }, 0) catch null;
}

/// Tira o `%XX` de um pedaço da URL do proxy.
fn decodificar(out: *[256:0]u8, s: []const u8) void {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len and n < out.len) : (n += 1) {
        if (s[i] == '%' and i + 2 < s.len) {
            if (std.fmt.parseInt(u8, s[i + 1 .. i + 3], 16)) |b| {
                out[n] = b;
                i += 3;
                continue;
            } else |_| {}
        }
        out[n] = s[i];
        i += 1;
    }
    out[n] = 0;
}

fn ajustes() void {
    const s = api.webkit_web_view_get_settings(view) orelse return;
    // A página vê o mesmo navegador que o resto do app (net/web_client.zig).
    api.webkit_settings_set_user_agent(s, web_client.user_agent);
    api.webkit_settings_set_enable_developer_extras(s, 0);
    api.webkit_settings_set_javascript_can_open_windows_automatically(s, 0);
    api.webkit_settings_set_javascript_can_access_clipboard(s, 0);
    // Nada de som, vídeo, câmera nem microfone: a entrada não precisa, e sem o GStreamer
    // completo o processo da página cairia ao iniciar o áudio.
    api.webkit_settings_set_enable_media(s, 0);
    api.webkit_settings_set_enable_webaudio(s, 0);
    api.webkit_settings_set_enable_webrtc(s, 0);
    api.webkit_settings_set_enable_media_stream(s, 0);
    // O console da página nunca vai para a saída (é por onde sai o resultado).
    api.webkit_settings_set_enable_write_console_messages_to_stdout(s, 0);
    api.webkit_settings_set_allow_top_navigation_to_data_urls(s, 0);
    api.webkit_settings_set_enable_back_forward_navigation_gestures(s, 0);
    api.webkit_settings_set_hardware_acceleration_policy(s, semAceleracao());
}

// --- Sinais ----------------------------------------------------------------------------

fn decidePolicy(_: Obj, decision: Obj, kind: c_int, _: ?*anyopaque) callconv(.c) c_int {
    const ok = switch (kind) {
        policy_navigation => blk: {
            const action = api.webkit_navigation_policy_decision_get_navigation_action(decision) orelse break :blk false;
            const req = api.webkit_navigation_action_get_request(action) orelse break :blk false;
            const uri = uriDe(api.webkit_uri_request_get_uri(req));
            const ok = proto.navegacao(ctx.tipo, uri);
            ctx.log(if (ok) "vai" else "barrado", uri);
            break :blk ok;
        },
        // Janela nova: nunca (o "create" também devolve nada).
        policy_new_window => false,
        policy_response => blk: {
            // O que a view não mostra seria um download.
            if (api.webkit_response_policy_decision_is_mime_type_supported(decision) == 0) break :blk false;
            if (api.webkit_response_policy_decision_is_main_frame_main_resource(decision) == 0) break :blk true;
            const req = api.webkit_response_policy_decision_get_request(decision) orelse break :blk false;
            const uri = uriDe(api.webkit_uri_request_get_uri(req));
            const ok = proto.documento(ctx.tipo, uri);
            if (!ok) ctx.log("documento barrado", uri);
            break :blk ok;
        },
        else => false,
    };
    if (ok) api.webkit_policy_decision_use(decision) else api.webkit_policy_decision_ignore(decision);
    return 1;
}

fn criarJanela(_: Obj, _: ?Obj, _: ?*anyopaque) callconv(.c) ?Obj {
    return null;
}

/// Nenhuma permissão (câmera, microfone, notificação, local…). A exceção é o hCaptcha
/// dentro da nossa página pedir o armazenamento dele (os cookies do próprio hCaptcha).
fn permissao(_: Obj, req: Obj, _: ?*anyopaque) callconv(.c) c_int {
    const here = uriDe(api.webkit_web_view_get_uri(view));
    if (proto.documento(ctx.tipo, here) and api.g_type_check_instance_is_a(req, api.webkit_website_data_access_permission_request_get_type()) != 0) {
        const quem = uriDe(api.webkit_website_data_access_permission_request_get_requesting_domain(req));
        const onde = uriDe(api.webkit_website_data_access_permission_request_get_current_domain(req));
        const hc = std.ascii.eqlIgnoreCase(quem, "hcaptcha.com") or (quem.len > ".hcaptcha.com".len and std.ascii.endsWithIgnoreCase(quem, ".hcaptcha.com"));
        if (hc and std.ascii.eqlIgnoreCase(onde, "discord.com")) {
            api.webkit_permission_request_allow(req);
            return 1;
        }
    }
    api.webkit_permission_request_deny(req);
    return 1;
}

/// Só o proxy pode pedir senha, e só uma vez (a das Configurações → Rede).
fn autenticar(_: Obj, req: Obj, _: ?*anyopaque) callconv(.c) c_int {
    if (api.webkit_authentication_request_is_for_proxy(req) != 0 and api.webkit_authentication_request_is_retry(req) == 0 and proxy_user[0] != 0) {
        if (api.webkit_credential_new(&proxy_user, &proxy_pass, credential_none)) |cred| {
            api.webkit_authentication_request_authenticate(req, cred);
            api.webkit_credential_free(cred);
            return 1;
        }
    }
    api.webkit_authentication_request_cancel(req);
    return 1;
}

fn arquivo(_: Obj, req: Obj, _: ?*anyopaque) callconv(.c) c_int {
    api.webkit_file_chooser_request_cancel(req);
    return 1;
}

/// Menu de contexto, tela cheia, imprimir e notificação: tratados (nada acontece).
fn engolir(_: Obj) callconv(.c) c_int {
    return 1;
}

fn baixar(_: Obj, download: Obj, _: ?*anyopaque) callconv(.c) void {
    api.webkit_download_cancel(download);
}

fn fechouPagina(_: Obj, _: ?*anyopaque) callconv(.c) void {
    entregar(.{ .nao = .cancelado });
}

fn processoCaiu(_: Obj, _: c_int, _: ?*anyopaque) callconv(.c) void {
    entregar(.{ .nao = .falhou });
}

fn fechouJanela(_: Obj) callconv(.c) c_int {
    entregar(.{ .nao = .cancelado });
    return 0;
}

/// Entrada: um pedido da página à API do Discord leva o token no Authorization.
fn recursoComecou(_: Obj, _: Obj, req: Obj, _: ?*anyopaque) callconv(.c) void {
    if (ctx.resultado != null) return;
    const uri = uriDe(api.webkit_uri_request_get_uri(req));
    if (!proto.apiDiscord(uri)) return;
    const hs = api.webkit_uri_request_get_http_headers(req) orelse return;
    const valor = uriDe(api.soup_message_headers_get_one(hs, "Authorization"));
    if (valor.len == 0) return;
    const here = uriDe(api.webkit_web_view_get_uri(view));
    if (ctx.entrega.cabecalho(Ctx.agora(), uri, here, valor)) |r| entregar(r);
}

// --- O relógio --------------------------------------------------------------------------

fn tick(_: ?*anyopaque) callconv(.c) c_int {
    if (ctx.resultado != null) {
        sair();
        return 0;
    }
    // O app fechou a entrada: desistiu (sai sem resultado).
    if (ctx.entradaFechou()) {
        sair();
        return 0;
    }
    if (Ctx.agora() - ctx.entrega.aberta_ms >= proto.vida_ms(ctx.tipo)) {
        entregar(.{ .nao = .expirou });
        return 0;
    }
    if (!querying and proto.documento(ctx.tipo, uriDe(api.webkit_web_view_get_uri(view)))) {
        querying = true;
        api.webkit_web_view_evaluate_javascript(view, ctx.pegar.ptr, -1, null, null, null, &pegou, null);
    }
    return 1;
}

fn pegou(_: ?Obj, res: Obj, _: ?*anyopaque) callconv(.c) void {
    querying = false;
    var err: ?*GError = null;
    const v = api.webkit_web_view_evaluate_javascript_finish(view, res, &err);
    if (err) |e| api.g_error_free(e);
    const value = v orelse return;
    defer api.g_object_unref(value);
    if (ctx.debug) {
        // null: a função da página está lá e não tem nada ainda; false: não está (ainda).
        const agora_ponte: @TypeOf(ponte) = if (api.jsc_value_is_null(value) != 0) .pronta else .ausente;
        if (agora_ponte != ponte) {
            ponte = agora_ponte;
            ctx.log(if (ponte == .pronta) "ponte da página pronta em" else "ponte da página ausente em", uriDe(api.webkit_web_view_get_uri(view)));
        }
    }
    if (api.jsc_value_is_string(value) == 0) return;
    const s = api.jsc_value_to_string(value) orelse return;
    const body = std.mem.span(s);
    defer {
        std.crypto.secureZero(u8, body);
        api.g_free(s);
    }
    const here = uriDe(api.webkit_web_view_get_uri(view));
    if (ctx.entrega.aceitar(Ctx.agora(), here, body)) |r| entregar(r);
}
