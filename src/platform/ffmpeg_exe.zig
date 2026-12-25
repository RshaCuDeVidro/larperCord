//! O programa ffmpeg (não as bibliotecas que o app carrega para tocar vídeo, em ffmpeg.zig):
//! é ele que comprime um vídeo grande demais (ui/comprimir_motor.zig). As bibliotecas não
//! bastam para isso: o app só tem o leiaute das que usa para ler.
//!
//! Um vídeo é entrada hostil, e aqui ele é aberto noutro processo: se um arquivo quebrado
//! derrubar o ffmpeg, o app não cai junto. Os argumentos vão numa lista (nada de shell), o
//! ambiente é o mínimo (o token e o resto não passam), não herda arquivos abertos, e quem
//! não anda, passa do tempo ou é cancelado é morto.
const std = @import("std");
const c = @import("c");
const sys = @import("sys.zig");
const ffmpeg = @import("ffmpeg.zig");
const busca = @import("ffmpeg_busca.zig");

/// Onde está o programa: na pasta escolhida à mão, na do "Baixar FFmpeg", no PATH (só
/// caminhos absolutos) e, no Linux, nas pastas de sempre. Só confere arquivos (não abre
/// nada), mas é disco: chame da thread que vai usar.
pub fn achar(buf: *[640]u8) ?[:0]const u8 {
    if (sys.web or c.SDL_getenv("LARPER_NO_FFMPEG") != null) return null;
    var cb: [256]u8 = undefined;
    const escolhida = ffmpeg.chosenDir(&cb);
    if (escolhida.len > 0) if (em(buf, escolhida)) |p| return p;
    var lb: [512]u8 = undefined;
    if (ffmpeg.localDir(&lb)) |dir| if (em(buf, dir)) |p| return p;
    const path_env: ffmpeg.PathEnv = .get();
    defer path_env.deinit();
    var it = busca.pathDirs(path_env.text, busca.native);
    var n: usize = 0;
    while (it.next()) |dir| : (n += 1) {
        if (n == 128) break;
        if (em(buf, dir)) |p| return p;
    }
    if (busca.native == .linux) for ([_][]const u8{ "/usr/bin", "/usr/local/bin" }) |dir| if (em(buf, dir)) |p| return p;
    return null;
}

fn em(buf: *[640]u8, dir: []const u8) ?[:0]const u8 {
    if (!busca.hasExe(dir, busca.native, ffmpeg.isFile)) return null;
    return busca.join(buf, dir, busca.exeName(busca.native));
}

pub const Fim = union(enum) {
    /// Saiu sozinho, com este código.
    saiu: c_int,
    nao_abriu,
    /// `parar` ficou ligado, ou quem lê não quis mais.
    parado,
    /// Ficou tempo demais sem dizer nada, ou passou do tempo todo.
    tempo,
};

pub const Limites = struct {
    /// Sem escrever nada por tanto tempo, está travado.
    calado_ms: u64 = 30_000,
    total_ms: u64 = 60_000,
    /// A saída de erro vem junto da comum (onde o ffmpeg descreve o arquivo).
    com_erros: bool = false,
};

/// O que o ffmpeg precisa do ambiente. Nada de LD_LIBRARY_PATH: dentro de um AppImage ela
/// aponta para as bibliotecas do app, não para as dele.
const ambiente = [_][*:0]const u8{ "PATH", "HOME" } ++ (if (sys.windows)
    [_][*:0]const u8{ "SystemRoot", "SystemDrive", "USERPROFILE", "LOCALAPPDATA", "TEMP", "TMP" }
else
    [_][*:0]const u8{});

const max_args = 96;

/// Roda `args` até sair, entregando a saída a `ler` (false = parar). Bloqueia: nunca na
/// thread da interface.
pub fn rodar(args: []const [:0]const u8, lim: Limites, parar: *const std.atomic.Value(bool), ctx: anytype, comptime ler: fn (@TypeOf(ctx), []const u8) bool) Fim {
    if (args.len == 0 or args.len > max_args) return .nao_abriu;
    var argv: [max_args + 1:null]?[*:0]const u8 = @splat(null);
    for (args, 0..) |a, i| argv[i] = a.ptr;
    sys.closeOnExec();
    const env = c.SDL_CreateEnvironment(false) orelse return .nao_abriu;
    defer c.SDL_DestroyEnvironment(env);
    for (ambiente) |nome| if (c.SDL_getenv(nome)) |v| {
        _ = c.SDL_SetEnvironmentVariable(env, nome, v, true);
    };
    const props = c.SDL_CreateProperties();
    if (props == 0) return .nao_abriu;
    defer c.SDL_DestroyProperties(props);
    _ = c.SDL_SetPointerProperty(props, c.SDL_PROP_PROCESS_CREATE_ARGS_POINTER, @ptrCast(&argv));
    _ = c.SDL_SetPointerProperty(props, c.SDL_PROP_PROCESS_CREATE_ENVIRONMENT_POINTER, env);
    _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_PROCESS_CREATE_STDIN_NUMBER, c.SDL_PROCESS_STDIO_NULL);
    _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_PROCESS_CREATE_STDOUT_NUMBER, c.SDL_PROCESS_STDIO_APP);
    if (lim.com_erros)
        _ = c.SDL_SetBooleanProperty(props, c.SDL_PROP_PROCESS_CREATE_STDERR_TO_STDOUT_BOOLEAN, true)
    else
        _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_PROCESS_CREATE_STDERR_NUMBER, c.SDL_PROCESS_STDIO_NULL);
    const proc = c.SDL_CreateProcessWithProperties(props) orelse {
        std.log.warn("ffmpeg (programa): não abriu: {s}", .{std.mem.span(c.SDL_GetError())});
        return .nao_abriu;
    };
    defer c.SDL_DestroyProcess(proc);
    const saida = c.SDL_GetProcessOutput(proc) orelse {
        matar(proc);
        return .nao_abriu;
    };
    const inicio = c.SDL_GetTicks();
    var ultimo = inicio;
    var buf: [64 * 1024]u8 = undefined;
    while (true) {
        if (parar.load(.acquire)) {
            matar(proc);
            return .parado;
        }
        const n = c.SDL_ReadIO(saida, &buf, buf.len);
        const agora = c.SDL_GetTicks();
        if (n > 0) {
            ultimo = agora;
            if (!ler(ctx, buf[0..n])) {
                matar(proc);
                return .parado;
            }
            // (Continua: quem escreve sem parar também cai no tempo total.)
        } else if (c.SDL_GetIOStatus(saida) != c.SDL_IO_STATUS_NOT_READY) break;
        if (agora - ultimo > lim.calado_ms or agora - inicio > lim.total_ms) {
            matar(proc);
            return .tempo;
        }
        if (n == 0) c.SDL_Delay(8);
    }
    // Fechou a saída: falta só ele sair.
    var codigo: c_int = 0;
    var voltas: u32 = 0;
    while (!c.SDL_WaitProcess(proc, false, &codigo)) : (voltas += 1) {
        if (parar.load(.acquire) or voltas > 1000) {
            matar(proc);
            return if (voltas > 1000) .tempo else .parado;
        }
        c.SDL_Delay(5);
    }
    return .{ .saiu = codigo };
}

fn matar(proc: *c.SDL_Process) void {
    _ = c.SDL_KillProcess(proc, true);
    var codigo: c_int = 0;
    var voltas: u32 = 0;
    while (!c.SDL_WaitProcess(proc, false, &codigo) and voltas < 200) : (voltas += 1) c.SDL_Delay(2);
}
