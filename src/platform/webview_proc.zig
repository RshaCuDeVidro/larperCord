//! O lado do app da janelinha web (platform/webview.zig): abre o processo dela, manda o
//! pedido numa linha pela entrada padrão, espera a linha do resultado numa thread (com o
//! prazo de platform/webview_proto.zig) e acorda a interface (`Wake.webview`) assim que a
//! linha chega. Depois, sempre: fecha a entrada dela (o sinal para ela desmontar), espera
//! ela sair até `graca_ms` e mata o grupo de processos dela (ela faz `setsid`: o WebKit e o
//! bwrap estão no grupo), para nada ficar rodando sozinho. Cancelar é só fechar a entrada.
//! Uma janelinha por vez.
//!
//! O processo recebe só uma parte do ambiente do app: a tela, o idioma, o barramento da
//! sessão e o que o WebKitGTK (ou o WebView2) precisa (`proto.ambienteMantido`). Com
//! LARPER_WEBVIEW_DEBUG, a saída de erro dele aparece junto da do app.
const std = @import("std");
const c = @import("c");
const sys = @import("sys.zig");
const platform = @import("window.zig");
const proto = @import("webview_proto.zig");

var proc: ?*c.SDL_Process = null;
var thread: ?*c.SDL_Thread = null;
var cancelar = std.atomic.Value(bool).init(false);
/// O resultado chegou (ou a espera acabou): a interface já pode colher.
var terminou = std.atomic.Value(bool).init(false);
/// A thread acabou de fechar o processo: o que sobrou dela pode ser solto.
var limpo = std.atomic.Value(bool).init(false);
/// Quem fechar a entrada primeiro (a interface ao cancelar, ou a thread) fecha; o outro não.
var entrada_fechada = std.atomic.Value(bool).init(false);
/// O resultado já foi colhido.
var colhido = false;
/// O processo da janelinha (e o grupo dele, no Linux).
var pid: i64 = 0;
/// Quanto a janelinha tem para sair sozinha depois do fim, antes do SIGKILL no grupo.
pub const graca_ms: i64 = 2000;
/// Da thread até `terminou`; depois, de quem colher.
var espera: proto.Espera = undefined;
var fim: proto.Fim = .sumiu;
var wake_type: u32 = 0;

/// Tem uma janelinha aberta (ou um resultado esperando quem colha, ou o processo dela ainda
/// fechando).
pub fn ativo() bool {
    recolher();
    return proc != null;
}

/// O resultado já chegou e ninguém colheu (o `Wake.webview` pode ter se perdido com a fila
/// cheia).
pub fn pronto() bool {
    return proc != null and !colhido and terminou.load(.acquire);
}

/// A thread terminou de fechar o processo: solta o que sobrou.
fn recolher() void {
    if (proc == null or !limpo.load(.acquire)) return;
    if (thread) |t| c.SDL_WaitThread(t, null);
    thread = null;
    if (proc) |p| c.SDL_DestroyProcess(p);
    proc = null;
}

/// Abre a janelinha com `pedido`. false: já tem uma, ou o processo não abriu.
pub fn abrir(wake: u32, pedido: proto.Pedido) bool {
    if (comptime sys.web) return false;
    recolher();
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
    const env = ambiente() orelse return false;
    defer c.SDL_DestroyEnvironment(env);
    _ = c.SDL_SetPointerProperty(props, c.SDL_PROP_PROCESS_CREATE_ARGS_POINTER, @ptrCast(&args));
    _ = c.SDL_SetPointerProperty(props, c.SDL_PROP_PROCESS_CREATE_ENVIRONMENT_POINTER, env);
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
    limpo.store(false, .release);
    entrada_fechada.store(false, .release);
    colhido = false;
    pid = c.SDL_GetNumberProperty(c.SDL_GetProcessProperties(p), c.SDL_PROP_PROCESS_PID_NUMBER, 0);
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

/// O ambiente da janelinha: o do app filtrado (`proto.ambienteMantido`), em vez dele inteiro.
fn ambiente() ?*c.SDL_Environment {
    const env = c.SDL_CreateEnvironment(false) orelse return null;
    const todas = c.SDL_GetEnvironmentVariables(c.SDL_GetEnvironment()) orelse return env;
    defer c.SDL_free(@ptrCast(todas));
    var i: usize = 0;
    while (true) : (i += 1) {
        const kv = todas[i] orelse break;
        const s = std.mem.span(kv);
        const eq = std.mem.indexOfScalar(u8, s, '=') orelse continue;
        if (eq == 0 or !proto.ambienteMantido(s[0..eq], sys.windows)) continue;
        var nb: [256]u8 = undefined;
        const nome = std.fmt.bufPrintSentinel(&nb, "{s}", .{s[0..eq]}, 0) catch continue;
        _ = c.SDL_SetEnvironmentVariable(env, nome.ptr, kv + eq + 1, true);
    }
    return env;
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
    // A interface já pode usar o resultado: o resto é só fechar.
    terminou.store(true, .release);
    platform.Window.wake(wake_type, .webview);
    encerrarProcesso(p);
    limpo.store(true, .release);
    platform.Window.wake(wake_type, .webview);
    return 0;
}

/// Fecha a entrada (a janelinha desmonta e sai sozinha), espera até `graca_ms` e mata o
/// grupo inteiro: o que ainda estiver lá (o WebKit, o bwrap, ou ela mesma travada) vai junto.
fn encerrarProcesso(p: *c.SDL_Process) void {
    fecharEntrada(p);
    const ate = agora() + graca_ms;
    var saiu = false;
    while (agora() < ate) {
        if (c.SDL_WaitProcess(p, false, null)) {
            saiu = true;
            break;
        }
        c.SDL_Delay(25);
    }
    // O grupo é o da janelinha (o `setsid` dela): depois de ela sair, só sobra o que ela
    // deixou para trás.
    if (comptime !sys.windows and !sys.web) if (pid > 0) {
        _ = std.c.kill(@intCast(-pid), .KILL);
    };
    if (!saiu) _ = c.SDL_KillProcess(p, true);
    _ = c.SDL_WaitProcess(p, true, null);
}

fn fecharEntrada(p: *c.SDL_Process) void {
    if (entrada_fechada.swap(true, .acq_rel)) return;
    if (c.SDL_GetProcessInput(p)) |in| _ = c.SDL_CloseIO(in);
}

/// O resultado, uma vez, depois de `pronto`: os textos copiados para `out` (o buffer da
/// espera é zerado aqui).
pub fn colher(out: *[proto.max_linha]u8) ?proto.Fim {
    defer recolher();
    if (!pronto()) return null;
    colhido = true;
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

/// Larga a janelinha aberta: fecha a entrada dela, e ela desmonta e sai sozinha (a thread dá
/// `graca_ms` a ela antes do SIGKILL no grupo). O resultado (`cancelado`) chega pelo mesmo
/// caminho, e `colher` limpa.
pub fn cancel() void {
    const p = proc orelse return;
    if (terminou.load(.acquire)) return;
    // Uma vez basta (o app chama de novo a cada quadro até o resultado chegar).
    if (cancelar.swap(true, .acq_rel)) return;
    fecharEntrada(p);
}

/// O app está fechando: cancela e espera a thread fechar o processo (no máximo `graca_ms`).
pub fn encerrar() void {
    if (proc == null) return;
    cancel();
    if (thread) |t| c.SDL_WaitThread(t, null);
    thread = null;
    if (proc) |p| c.SDL_DestroyProcess(p);
    proc = null;
    espera.limpar();
}
