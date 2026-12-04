//! Um larperCord por pasta de configurações: um segundo chamado acorda o primeiro
//! (que pode estar escondido na bandeja) em vez de abrir outra conexão.
//!
//! A exclusão é uma trava de arquivo (`instance.lock`, sys.lockFile): atômica, e
//! o sistema solta se o processo morrer. O aviso vai por TCP em 127.0.0.1, numa
//! porta livre escrita em `instance.port` com um segredo: o mesmo código nos dois
//! sistemas, e nenhum outro programa consegue chamar a janela. Um segundo aberto com um
//! link discord:// manda o link pelo mesmo caminho (core/janela.zig `Instance.linkLine`),
//! e o primeiro abre (app_links.zig).
const std = @import("std");
const c = @import("c");
const sys = @import("sys.zig");
const fsutil = @import("fsutil.zig");
const platform = @import("window.zig");
const Instance = @import("../core/janela.zig").Instance;

pub const Outcome = enum {
    /// Somos o primeiro.
    primary,
    /// Não deu para travar (pasta sem escrita…): abre sem a proteção, em vez de
    /// não abrir.
    alone,
    /// Havia outro, e ele atendeu: é só sair.
    signaled,
    /// Tem um com a trava que não atende nem termina.
    stuck,
};

/// Quanto esperar por um primeiro que ainda está abrindo ou fechando. Passa do
/// vigia de 3 s de main.zig, depois do qual quem está saindo já morreu.
const wait_ms: u64 = 4000;
/// Depois de um reinício, o antigo pode demorar um pouco a soltar.
const restart_wait_ms: u64 = 5000;

var lock: ?sys.FileLock = null;
var listener: sys.Socket = sys.no_socket;
var stop_pipe: sys.Wake = .{};
var thread: ?*c.SDL_Thread = null;
var wake_type: u32 = 0;
var nonce: [Instance.nonce_len]u8 = undefined;

/// Antes de abrir a janela. `restarted`: o processo antigo está fechando para
/// este tomar o lugar, então não adianta chamar por ele: só espera a trava.
/// `quieto` (--hidden, o início automático): com outro aberto, sai sem trazer a janela
/// dele para a frente. `link`: o link discord:// para o outro abrir.
pub fn begin(restarted: bool, quieto: bool, link: ?[]const u8) Outcome {
    var lb: [512]u8 = undefined;
    const dir = fsutil.configPath(&lb, "") orelse return .alone;
    if (!fsutil.ensureDir(dir)) return .alone;
    var pb: [512]u8 = undefined;
    const path = fsutil.configPath(&pb, "instance.lock") orelse return .alone;
    const deadline = c.SDL_GetTicks() + (if (restarted) restart_wait_ms else wait_ms);
    while (true) {
        switch (sys.lockFile(path.ptr)) {
            .got => |l| {
                lock = l;
                publish();
                return .primary;
            },
            .failed => return .alone,
            .held => {},
        }
        if (quieto and !restarted) return .signaled;
        if (!restarted and signal(link)) return .signaled;
        if (c.SDL_GetTicks() >= deadline) break;
        c.SDL_Delay(100);
    }
    // O reinício desistiu e o antigo continua de pé: que ele apareça.
    return if (signal(link)) .signaled else .stuck;
}

/// Abre a porta e escreve onde ela está. Quem chamar antes de `listen` fica na
/// fila do sistema.
fn publish() void {
    var port: u16 = 0;
    listener = sys.tcpListenLocal(&port) orelse return;
    var state: u64 = c.SDL_GetTicksNS() ^ @intFromPtr(&port);
    const hex = "0123456789abcdef";
    for (&nonce) |*ch| ch.* = hex[@intCast(c.SDL_rand_r(&state, hex.len))];
    var tb: [64]u8 = undefined;
    const text = std.fmt.bufPrint(&tb, "{d} {s}\n", .{ port, nonce }) catch return;
    var pb: [512]u8 = undefined;
    const path = fsutil.configPath(&pb, "instance.port") orelse return;
    _ = fsutil.writePrivate(path, text);
}

/// Avisa o primeiro. Verdadeiro só com a resposta dele. Com `link`, ele vai depois do
/// "ok" (um primeiro de antes da 0.8.0 já fechou a conexão: só a janela aparece).
fn signal(link: ?[]const u8) bool {
    var pb: [512]u8 = undefined;
    const path = fsutil.configPath(&pb, "instance.port") orelse return false;
    var size: usize = 0;
    const data = c.SDL_LoadFile(path.ptr, &size) orelse return false;
    defer c.SDL_free(data);
    const info = Instance.parse(@as([*]const u8, @ptrCast(data))[0..size]) orelse return false;
    const s = sys.tcpConnectLocal(info.port) orelse return false;
    defer sys.closeSocket(s);
    sys.allowForeground();
    sys.tcpSend(s, info.nonce);
    var buf: [8]u8 = undefined;
    if (!std.mem.eql(u8, sys.tcpRecv(s, &buf, 1000), "ok")) return false;
    if (link) |l| {
        var lb: [Instance.link_max + 8]u8 = undefined;
        if (Instance.linkLine(&lb, l)) |line| if (sys.tcpSendAll(s, line)) {
            // A confirmação de que ele guardou (no Windows, fechar antes podia cortar o envio).
            _ = sys.tcpRecv(s, &buf, 1000);
        };
    }
    return true;
}

// --- O link que chegou ------------------------------------------------------------------

var link_buf: [Instance.link_max]u8 = undefined;
var link_len: usize = 0;
var link_ready = std.atomic.Value(bool).init(false);

/// A linha do link depois do "ok", se vier: quem não tem link fecha a conexão na hora (o
/// recv volta vazio), então não há espera.
fn readLink(client: sys.Socket, buf: []u8) ?[]const u8 {
    var n: usize = 0;
    const deadline = c.SDL_GetTicks() + 1000;
    while (n < buf.len) {
        const left = deadline -| c.SDL_GetTicks();
        if (left == 0) return null;
        const got = sys.tcpRecv(client, buf[n..], @intCast(@min(left, 1000)));
        if (got.len == 0) return null;
        n += got.len;
        if (std.mem.indexOfScalar(u8, buf[0..n], '\n') != null) break;
    }
    return Instance.parseLinkLine(buf[0..n]);
}

/// Guarda para a interface. Falso: o anterior ainda não foi pego (fica ele).
fn keepLink(url: []const u8) bool {
    if (link_ready.load(.acquire)) return false;
    const n = @min(url.len, link_buf.len);
    @memcpy(link_buf[0..n], url[0..n]);
    link_len = n;
    link_ready.store(true, .release);
    return true;
}

/// Na thread da interface, com o Wake.link: o link que um segundo larperCord mandou.
pub fn takeLink(out: []u8) ?[]const u8 {
    if (!link_ready.load(.acquire)) return null;
    const n = @min(link_len, out.len);
    @memcpy(out[0..n], link_buf[0..n]);
    link_ready.store(false, .release);
    return out[0..n];
}

/// Com o app de pé: atende os próximos chamados (`.show` no laço principal).
pub fn listen(wake: u32) void {
    if (!sys.valid(listener)) return;
    wake_type = wake;
    stop_pipe = sys.Wake.open();
    thread = c.SDL_CreateThread(listenMain, "instance", null);
}

fn listenMain(_: ?*anyopaque) callconv(.c) c_int {
    while (true) {
        var fds = [2]sys.PollFd{
            .{ .fd = listener, .events = c.POLLIN, .revents = 0 },
            .{ .fd = stop_pipe.read, .events = c.POLLIN, .revents = 0 },
        };
        sys.poll(&fds, 2, -1);
        if (fds[1].revents != 0) return 0;
        if (fds[0].revents == 0) continue;
        const client = sys.tcpAccept(listener) orelse continue;
        defer sys.closeSocket(client);
        var buf: [Instance.nonce_len + 1]u8 = undefined;
        if (!std.mem.eql(u8, sys.tcpRecv(client, &buf, 500), &nonce)) continue;
        sys.tcpSend(client, "ok");
        var lb: [Instance.link_max + 8]u8 = undefined;
        if (readLink(client, &lb)) |url| if (keepLink(url)) {
            sys.tcpSend(client, "ok");
            platform.Window.wake(wake_type, .link);
            continue;
        };
        platform.Window.wake(wake_type, .show);
    }
}

/// Começo do encerramento: quem chamar agora espera a trava em vez de receber
/// um "ok" de quem já não vai abrir janela nenhuma.
pub fn stopListening() void {
    if (thread) |t| {
        sys.wakeSignal(stop_pipe.write);
        c.SDL_WaitThread(t, null);
        thread = null;
        stop_pipe.close();
    }
    if (sys.valid(listener)) sys.closeSocket(listener);
    listener = sys.no_socket;
}

/// Fim do encerramento: daqui em diante outro larperCord já pode assumir.
pub fn release() void {
    stopListening();
    if (lock) |l| sys.unlockFile(l);
    lock = null;
}
