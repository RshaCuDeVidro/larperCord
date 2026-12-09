//! O secret-tool (libsecret), o chaveiro do Linux: os tokens das contas
//! (net/accounts_store.zig), a entrada antiga de antes das várias contas (net/discord.zig),
//! os segredos dos plugins (plugins/host.zig) e o "Apagar todos os dados"
//! (platform/apagar.zig). Sem shell no meio:
//!  - o programa pelo caminho inteiro, só de /usr/bin, /usr/local/bin ou o do NixOS
//!    (`caminho`): um `secret-tool` de mentira numa pasta do PATH nunca recebe um token;
//!  - os argumentos um por um, sem aspas para escapar;
//!  - um ambiente mínimo (`mantido`: o barramento da sessão, onde ele mora, a casa, a tela e
//!    o idioma), em vez de tudo o que o app recebeu;
//!  - o valor vai pela entrada padrão e volta pela saída, nunca na linha de comando. A saída
//!    é lida até o fim, e um valor maior que o teto de quem pediu (`max_token` para um
//!    token) é recusado com um aviso no registro, em vez de cortado no meio.
//! Bloqueia quem chama enquanto o chaveiro responde (pode até pedir a senha dele): as contas
//! chamam numa thread própria, os plugins na thread deles.
const std = @import("std");
const c = @import("c");
const sys = @import("sys.zig");

const alloc = std.heap.c_allocator;

/// O maior token que o chaveiro devolve (um token do Discord tem uns 70 caracteres).
pub const max_token = 512;

/// Quanto o chaveiro pode demorar (o tempo de alguém digitar a senha dele, se ele pedir).
const prazo_ms: u64 = 5 * 60 * 1000;

/// Pastas do sistema, que só o administrador escreve (a última é a do NixOS).
const candidatos = [_][:0]const u8{ "/usr/bin/secret-tool", "/usr/local/bin/secret-tool", "/run/current-system/sw/bin/secret-tool" };

/// O secret-tool instalado, pelo caminho inteiro (null = não tem: o app guarda em arquivo).
pub fn caminho() ?[:0]const u8 {
    if (comptime sys.windows or sys.web) return null;
    for (candidatos) |p| if (c.access(p.ptr, c.X_OK) == 0) return p;
    return null;
}

/// As variáveis do app que o secret-tool recebe: o barramento da sessão (e a pasta onde ele
/// mora, que a libsecret usa sem o endereço), a casa, a tela (um chaveiro trancado mostra a
/// janela da senha) e o idioma das mensagens. Nada mais.
pub fn mantido(nome: []const u8) bool {
    const lista = [_][]const u8{ "DBUS_SESSION_BUS_ADDRESS", "XDG_RUNTIME_DIR", "HOME", "DISPLAY", "WAYLAND_DISPLAY", "XAUTHORITY", "LANG", "LC_ALL", "LC_MESSAGES" };
    for (lista) |n| if (std.mem.eql(u8, n, nome)) return true;
    return false;
}

/// A saída lida até o fim: guarda até `buf.len` bytes e conta o resto (para saber que
/// passou do teto sem guardar tudo).
pub const Leitura = struct {
    buf: []u8,
    n: usize = 0,
    total: usize = 0,

    pub fn feed(l: *Leitura, chunk: []const u8) void {
        const cabe = @min(chunk.len, l.buf.len - l.n);
        @memcpy(l.buf[l.n..][0..cabe], chunk[0..cabe]);
        l.n += cabe;
        l.total +|= chunk.len;
    }

    pub fn dados(l: *const Leitura) []const u8 {
        return l.buf[0..l.n];
    }
};

pub const Lido = union(enum) {
    /// O valor (alocado; quem recebe zera e solta).
    ok: []u8,
    /// Não tem essa entrada (ou o chaveiro não respondeu).
    nada,
    /// O valor guardado passa do teto: recusado (o registro diz).
    grande,
};

pub const Classe = enum { ok, nada, grande };

/// O que fazer com o que voltou: passou do teto, saiu com erro ou vazio, ou o valor.
pub fn classificar(l: *const Leitura, max: usize, saiu_ok: bool) Classe {
    if (l.total > max) return .grande;
    if (!saiu_ok or l.n == 0) return .nada;
    return .ok;
}

/// `secret-tool lookup <atributos…>`. `atributos` em pares (nome, valor).
pub fn lookup(atributos: []const [:0]const u8, max: usize) Lido {
    var argv: [16]?[*:0]const u8 = @splat(null);
    const prog = caminho() orelse return .nada;
    if (atributos.len + 3 > argv.len) return .nada;
    argv[0] = prog.ptr;
    argv[1] = "lookup";
    for (atributos, 0..) |a, i| argv[2 + i] = a.ptr;
    const buf = alloc.alloc(u8, max) catch return .nada;
    defer {
        std.crypto.secureZero(u8, buf);
        alloc.free(buf);
    }
    var l: Leitura = .{ .buf = buf };
    const ok = rodar(&argv, null, &l);
    switch (classificar(&l, max, ok)) {
        .grande => {
            std.log.warn("chaveiro: o valor guardado em {s} {s} tem mais de {d} bytes: ignorado", .{ if (atributos.len > 0) atributos[0] else "", if (atributos.len > 1) atributos[1] else "", max });
            return .grande;
        },
        .nada => return .nada,
        .ok => return .{ .ok = alloc.dupe(u8, l.dados()) catch return .nada },
    }
}

/// `secret-tool store --label=<rótulo> <atributos…>`, com o valor pela entrada padrão.
pub fn store(rotulo: []const u8, atributos: []const [:0]const u8, valor: []const u8) bool {
    var argv: [16]?[*:0]const u8 = @splat(null);
    const prog = caminho() orelse return false;
    if (atributos.len + 4 > argv.len) return false;
    var lb: [200]u8 = undefined;
    const label = std.fmt.bufPrintSentinel(&lb, "--label={s}", .{rotulo}, 0) catch return false;
    argv[0] = prog.ptr;
    argv[1] = "store";
    argv[2] = label.ptr;
    for (atributos, 0..) |a, i| argv[3 + i] = a.ptr;
    return rodar(&argv, valor, null);
}

/// `secret-tool clear <atributos…>`.
pub fn clear(atributos: []const [:0]const u8) void {
    var argv: [16]?[*:0]const u8 = @splat(null);
    const prog = caminho() orelse return;
    if (atributos.len + 3 > argv.len) return;
    argv[0] = prog.ptr;
    argv[1] = "clear";
    for (atributos, 0..) |a, i| argv[2 + i] = a.ptr;
    _ = rodar(&argv, null, null);
}

/// O ambiente do secret-tool: só o que `mantido` deixa, e um PATH fixo do sistema (para a
/// libsecret achar o dbus-launch, se precisar).
fn ambiente() ?*c.SDL_Environment {
    const env = c.SDL_CreateEnvironment(false) orelse return null;
    _ = c.SDL_SetEnvironmentVariable(env, "PATH", "/usr/local/bin:/usr/bin:/bin", true);
    const todas = c.SDL_GetEnvironmentVariables(c.SDL_GetEnvironment()) orelse return env;
    defer c.SDL_free(@ptrCast(todas));
    var i: usize = 0;
    while (true) : (i += 1) {
        const kv = todas[i] orelse break;
        const s = std.mem.span(kv);
        const eq = std.mem.indexOfScalar(u8, s, '=') orelse continue;
        if (eq == 0 or !mantido(s[0..eq])) continue;
        var nb: [64]u8 = undefined;
        const nome = std.fmt.bufPrintSentinel(&nb, "{s}", .{s[0..eq]}, 0) catch continue;
        _ = c.SDL_SetEnvironmentVariable(env, nome.ptr, kv + eq + 1, true);
    }
    return env;
}

/// Roda o secret-tool e espera ele sair: `entrada` vai pela entrada padrão (fechada no
/// fim), e a saída padrão vai para `saida` (lida até o fim) ou para lugar nenhum. true =
/// saiu com 0.
fn rodar(argv: *const [16]?[*:0]const u8, entrada: ?[]const u8, saida: ?*Leitura) bool {
    if (comptime sys.windows or sys.web) return false;
    const env = ambiente() orelse return false;
    defer c.SDL_DestroyEnvironment(env);
    const props = c.SDL_CreateProperties();
    if (props == 0) return false;
    defer c.SDL_DestroyProperties(props);
    _ = c.SDL_SetPointerProperty(props, c.SDL_PROP_PROCESS_CREATE_ARGS_POINTER, @ptrCast(@constCast(argv)));
    _ = c.SDL_SetPointerProperty(props, c.SDL_PROP_PROCESS_CREATE_ENVIRONMENT_POINTER, env);
    _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_PROCESS_CREATE_STDIN_NUMBER, if (entrada != null) c.SDL_PROCESS_STDIO_APP else c.SDL_PROCESS_STDIO_NULL);
    _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_PROCESS_CREATE_STDOUT_NUMBER, if (saida != null) c.SDL_PROCESS_STDIO_APP else c.SDL_PROCESS_STDIO_NULL);
    _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_PROCESS_CREATE_STDERR_NUMBER, c.SDL_PROCESS_STDIO_NULL);
    // Os sockets e arquivos do app não vão junto.
    sys.closeOnExec();
    const p = c.SDL_CreateProcessWithProperties(props) orelse return false;
    defer c.SDL_DestroyProcess(p);
    const ate = c.SDL_GetTicks() + prazo_ms;
    var ok = true;
    if (entrada) |v| {
        ok = escrever(p, v, ate);
        if (c.SDL_GetProcessInput(p)) |in| _ = c.SDL_CloseIO(in);
    }
    if (saida) |l| if (!ler(p, l, ate)) {
        ok = false;
    };
    if (!ok) _ = c.SDL_KillProcess(p, true);
    var code: c_int = -1;
    if (!ok or saida == null) {
        // Sem saída para esperar: espera ele sair, até o prazo. Quase sempre é questão de
        // milissegundos; esperando a senha do chaveiro, acorda no máximo 10 vezes por segundo.
        var pausa: u32 = 2;
        while (!c.SDL_WaitProcess(p, false, &code)) {
            if (c.SDL_GetTicks() >= ate) {
                _ = c.SDL_KillProcess(p, true);
                _ = c.SDL_WaitProcess(p, true, &code);
                return false;
            }
            c.SDL_Delay(pausa);
            pausa = @min(pausa * 2, 100);
        }
    } else _ = c.SDL_WaitProcess(p, true, &code);
    return ok and code == 0;
}

fn escrever(p: *c.SDL_Process, valor: []const u8, ate: u64) bool {
    const in = c.SDL_GetProcessInput(p) orelse return false;
    var off: usize = 0;
    while (off < valor.len) {
        const n = c.SDL_WriteIO(in, valor.ptr + off, valor.len - off);
        off += n;
        if (n == 0) {
            if (c.SDL_GetIOStatus(in) != c.SDL_IO_STATUS_NOT_READY or c.SDL_GetTicks() >= ate) return false;
            c.SDL_Delay(5);
        }
    }
    return c.SDL_FlushIO(in);
}

/// Até o fim (EOF): o processo pode escrever aos pedaços, e um valor grande passa do
/// buffer do pipe antes de ele sair.
fn ler(p: *c.SDL_Process, l: *Leitura, ate: u64) bool {
    const out = c.SDL_GetProcessOutput(p) orelse return false;
    const fd = c.SDL_GetNumberProperty(c.SDL_GetIOProperties(out), c.SDL_PROP_IOSTREAM_FILE_DESCRIPTOR_NUMBER, -1);
    var buf: [512]u8 = undefined;
    defer std.crypto.secureZero(u8, &buf);
    while (true) {
        const n = c.SDL_ReadIO(out, &buf, buf.len);
        if (n > 0) {
            l.feed(buf[0..n]);
            continue;
        }
        if (c.SDL_GetIOStatus(out) != c.SDL_IO_STATUS_NOT_READY) return true;
        const agora = c.SDL_GetTicks();
        if (agora >= ate) return false;
        if (fd >= 0) {
            var fds = [1]sys.PollFd{.{ .fd = @intCast(fd), .events = c.POLLIN, .revents = 0 }};
            sys.poll(&fds, 1, 250);
        } else c.SDL_Delay(20);
    }
}

test "secret-tool: o ambiente mínimo" {
    for ([_][]const u8{ "DBUS_SESSION_BUS_ADDRESS", "XDG_RUNTIME_DIR", "HOME", "DISPLAY", "WAYLAND_DISPLAY" }) |n| try std.testing.expect(mantido(n));
    for ([_][]const u8{ "LARPER_TOKEN", "LD_PRELOAD", "LD_LIBRARY_PATH", "PATH", "PYTHONPATH", "GIO_EXTRA_MODULES", "dbus_session_bus_address", "" }) |n| try std.testing.expect(!mantido(n));
}

test "secret-tool: a saída lida até o fim, com teto" {
    var b: [8]u8 = undefined;
    var l: Leitura = .{ .buf = &b };
    l.feed("abcd");
    l.feed("efgh");
    try std.testing.expectEqualStrings("abcdefgh", l.dados());
    try std.testing.expectEqual(Classe.ok, classificar(&l, 8, true));
    // Saiu com erro (a entrada não existe): nada, mesmo com alguma saída.
    try std.testing.expectEqual(Classe.nada, classificar(&l, 8, false));
    // Passou do teto: o resto só é contado, e o valor inteiro é recusado.
    l.feed("ij");
    try std.testing.expectEqualStrings("abcdefgh", l.dados());
    try std.testing.expectEqual(@as(usize, 10), l.total);
    try std.testing.expectEqual(Classe.grande, classificar(&l, 8, true));
    var vazio: Leitura = .{ .buf = &b };
    try std.testing.expectEqual(Classe.nada, classificar(&vazio, 8, true));
}
