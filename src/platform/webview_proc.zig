//! O lado do app da janelinha web (platform/webview.zig): abre o processo dela, manda o
//! pedido numa linha pela entrada padrão, espera a linha do resultado numa thread (com o
//! prazo de platform/webview_proto.zig) e acorda a interface (`Wake.webview`). Cancelar
//! fecha a entrada dela e mata o processo. Uma janelinha por vez.
//!
//! O processo herda o ambiente do app (a tela, o idioma). Com LARPER_WEBVIEW_DEBUG, a saída
//! de erro dele aparece junto da do app.
const std = @import("std");
const c = @import("c");
const sys = @import("sys.zig");
const platform = @import("window.zig");
const proto = @import("webview_proto.zig");

var proc: ?*c.SDL_Process = null;
var thread: ?*c.SDL_Thread = null;
var cancelar = std.atomic.Value(bool).init(false);
var terminou = std.atomic.Value(bool).init(false);
/// Da thread até `terminou`; depois, de quem colher.
var espera: proto.Espera = undefined;
var fim: proto.Fim = .sumiu;
var wake_type: u32 = 0;

/// Tem uma janelinha aberta (ou um resultado esperando quem colha).
pub fn ativo() bool {
    return proc != null;
}

/// O resultado já chegou (o `Wake.webview` pode ter se perdido com a fila cheia).
pub fn pronto() bool {
    return proc != null and terminou.load(.acquire);
}

/// Abre a janelinha com `pedido`. false: já tem uma, ou o processo não abriu.
pub fn abrir(wake: u32, pedido: proto.Pedido) bool {
    if (comptime sys.web) return false;
    if (proc != null) return false;
    wake_type = wake;
    var linha_buf: [20 * 1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&linha_buf);
    proto.escreverPedido(&w, pedido) catch return false;
    w.writeByte('\n') catch return false;
    const linha = w.buffered();
    defer std.crypto.secureZero(u8, &linha_buf);

    sys.closeOnExec();
    var eb: [1100]u8 = undefined;
    const exe = caminho(&eb) orelse return false;
    const flag: [*:0]const u8 = switch (pedido.tipo) {
        .captcha => "--webview-captcha",
        .login => "--webview-login",
    };
    var args = [_:null]?[*:0]const u8{ exe, flag, "-" };
    const props = c.SDL_CreateProperties();
    if (props == 0) return false;
    defer c.SDL_DestroyProperties(props);
    const debug = c.SDL_getenv("LARPER_WEBVIEW_DEBUG") != null;
    _ = c.SDL_SetPointerProperty(props, c.SDL_PROP_PROCESS_CREATE_ARGS_POINTER, @ptrCast(&args));
    _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_PROCESS_CREATE_STDIN_NUMBER, c.SDL_PROCESS_STDIO_APP);
    _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_PROCESS_CREATE_STDOUT_NUMBER, c.SDL_PROCESS_STDIO_APP);
    _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_PROCESS_CREATE_STDERR_NUMBER, if (debug) c.SDL_PROCESS_STDIO_INHERITED else c.SDL_PROCESS_STDIO_NULL);
    const p = c.SDL_CreateProcessWithProperties(props) orelse {
        std.log.info("webview: não abriu o processo: {s}", .{c.SDL_GetError()});
        return false;
    };
    if (!mandar(p, linha)) {
        _ = c.SDL_KillProcess(p, true);
        _ = c.SDL_WaitProcess(p, true, null);
        c.SDL_DestroyProcess(p);
        return false;
    }
    cancelar.store(false, .release);
    terminou.store(false, .release);
    espera = proto.Espera.init(agora(), pedido.tipo);
    proc = p;
    thread = c.SDL_CreateThread(leitor, "webview", p) orelse {
        _ = c.SDL_KillProcess(p, true);
        _ = c.SDL_WaitProcess(p, true, null);
        c.SDL_DestroyProcess(p);
        proc = null;
        return false;
    };
    return true;
}

/// O executável, pelo nome de verdade (como o processo do ícone da bandeja).
fn caminho(buf: *[1100]u8) ?[*:0]const u8 {
    var raw: [1024]u8 = undefined;
    const exe = sys.selfExe(&raw) orelse return if (sys.windows) null else "/proc/self/exe";
    // Trocado com o app aberto (atualização): o do kernel ainda roda.
    if (!sys.windows and std.mem.endsWith(u8, exe, " (deleted)")) return "/proc/self/exe";
    const z = std.fmt.bufPrintSentinel(buf, "{s}", .{exe}, 0) catch return null;
    return z.ptr;
}

/// A linha do pedido na entrada do processo (no Windows o pipe não espera: tenta aos poucos).
fn mandar(p: *c.SDL_Process, linha: []const u8) bool {
    const in = c.SDL_GetProcessInput(p) orelse return false;
    var off: usize = 0;
    var tries: u32 = 0;
    while (off < linha.len) {
        const n = c.SDL_WriteIO(in, linha.ptr + off, linha.len - off);
        off += n;
        if (off == linha.len) break;
        if (n == 0) {
            if (c.SDL_GetIOStatus(in) != c.SDL_IO_STATUS_NOT_READY) return false;
            tries += 1;
            if (tries > 200) return false;
            c.SDL_Delay(5);
        }
    }
    _ = c.SDL_FlushIO(in);
    return true;
}

fn agora() i64 {
    return @intCast(c.SDL_GetTicks());
}

fn leitor(data: ?*anyopaque) callconv(.c) c_int {
    const p: *c.SDL_Process = @ptrCast(data.?);
    const out = c.SDL_GetProcessOutput(p);
    const fd = c.SDL_GetNumberProperty(c.SDL_GetIOProperties(out), c.SDL_PROP_IOSTREAM_FILE_DESCRIPTOR_NUMBER, -1);
    var buf: [1024]u8 = undefined;
    const f: proto.Fim = while (true) {
        if (cancelar.load(.acquire)) break espera.cancel();
        if (espera.tick(agora())) |x| break x;
        const n = c.SDL_ReadIO(out, &buf, buf.len);
        if (n > 0) {
            if (espera.feed(buf[0..n])) |x| break x;
            continue;
        }
        if (c.SDL_GetIOStatus(out) != c.SDL_IO_STATUS_NOT_READY) break espera.eof();
        if (fd >= 0) {
            var fds = [1]sys.PollFd{.{ .fd = @intCast(fd), .events = c.POLLIN, .revents = 0 }};
            sys.poll(&fds, 1, 250);
        } else c.SDL_Delay(50);
    };
    std.crypto.secureZero(u8, &buf);
    fim = f;
    // Entregou e já está saindo; sem entregar (prazo, cancelado, lixo), sai à força.
    _ = c.SDL_KillProcess(p, f != .veio);
    _ = c.SDL_WaitProcess(p, true, null);
    terminou.store(true, .release);
    platform.Window.wake(wake_type, .webview);
    return 0;
}

/// O resultado, uma vez, depois de `pronto`: os textos copiados para `out` (o buffer da
/// espera é zerado aqui).
pub fn colher(out: *[proto.max_linha]u8) ?proto.Fim {
    if (!pronto()) return null;
    if (thread) |t| c.SDL_WaitThread(t, null);
    thread = null;
    if (proc) |p| c.SDL_DestroyProcess(p);
    proc = null;
    var f = fim;
    if (f == .veio) switch (f.veio) {
        .captcha => |k| {
            @memcpy(out[0..k.len], k);
            f = .{ .veio = .{ .captcha = out[0..k.len] } };
        },
        .token => |t| {
            @memcpy(out[0..t.len], t);
            f = .{ .veio = .{ .token = out[0..t.len] } };
        },
        .nao => {},
    };
    espera.limpar();
    fim = .sumiu;
    return f;
}

/// Larga a janelinha aberta: fecha a entrada dela (ela sai sozinha) e mata o processo. O
/// resultado (`cancelado`) chega pelo mesmo caminho, e `colher` limpa.
pub fn cancel() void {
    const p = proc orelse return;
    if (terminou.load(.acquire)) return;
    // Uma vez basta (o app chama de novo a cada quadro até o resultado chegar).
    if (cancelar.swap(true, .acq_rel)) return;
    if (c.SDL_GetProcessInput(p)) |in| _ = c.SDL_CloseIO(in);
    _ = c.SDL_KillProcess(p, false);
}

/// O app está fechando: cancela e espera a thread (no máximo o que ela leva para ver).
pub fn encerrar() void {
    if (proc == null) return;
    cancel();
    if (thread) |t| c.SDL_WaitThread(t, null);
    thread = null;
    if (proc) |p| c.SDL_DestroyProcess(p);
    proc = null;
    espera.limpar();
}
