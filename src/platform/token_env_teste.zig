//! O LARPER_TOKEN não chega a processo filho nenhum depois de `token_env.tirar()`. O passo
//! `zig build token-env` roda este teste com um valor de mentira na variável (o processo
//! nasce com ela, como o app aberto com LARPER_TOKEN=…); o teste tira a variável como o
//! `main` do app tira e abre filhos pelos mesmos caminhos que o app usa: o `popen` da libc
//! (os comandos dos plugins) e o `SDL_CreateProcess` da SDL, com o ambiente dela (o
//! notify-send, os gatilhos, a bandeja, o LSP) e com um ambiente copiado do de agora (o
//! reinício depois de uma atualização, antes de pôr o token de volta). Cada filho é o `env`,
//! e a saída dele não pode ter nem o nome nem o valor. O /proc/self/environ também não.
//! Fica fora do `zig build test` porque precisa da SDL3 de verdade.
const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const token_env = @import("token_env.zig");

/// O mesmo valor do passo do build (build.zig). Não parece um token.
const valor = "valor-de-teste-que-nao-e-token-nenhum";

fn semToken(saida: []const u8) !void {
    if (std.mem.indexOf(u8, saida, token_env.nome) != null or std.mem.indexOf(u8, saida, valor) != null) {
        std.debug.print("o filho recebeu a variável:\n{s}\n", .{saida});
        return error.FilhoRecebeuOToken;
    }
}

fn saidaPopen(buf: []u8) ![]const u8 {
    const f = c.popen("env", "r") orelse return error.PopenFalhou;
    var n: usize = 0;
    while (n < buf.len) {
        const got = c.fread(buf[n..].ptr, 1, buf.len - n, f);
        if (got == 0) break;
        n += got;
    }
    if (c.pclose(f) != 0) return error.EnvFalhou;
    return buf[0..n];
}

fn saidaSdl(env: ?*c.SDL_Environment) ![]u8 {
    var args = [_:null]?[*:0]const u8{"env"};
    const p = if (env) |e| blk: {
        const props = c.SDL_CreateProperties();
        defer c.SDL_DestroyProperties(props);
        _ = c.SDL_SetPointerProperty(props, c.SDL_PROP_PROCESS_CREATE_ARGS_POINTER, @ptrCast(&args));
        _ = c.SDL_SetPointerProperty(props, c.SDL_PROP_PROCESS_CREATE_ENVIRONMENT_POINTER, e);
        _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_PROCESS_CREATE_STDOUT_NUMBER, c.SDL_PROCESS_STDIO_APP);
        break :blk c.SDL_CreateProcessWithProperties(props);
    } else c.SDL_CreateProcess(@ptrCast(&args), true);
    const proc = p orelse return error.ProcessoNaoAbriu;
    defer c.SDL_DestroyProcess(proc);
    var size: usize = 0;
    var code: c_int = -1;
    const data = c.SDL_ReadProcess(proc, &size, &code) orelse return error.SemSaida;
    if (code != 0) return error.EnvFalhou;
    return @as([*]u8, @ptrCast(data))[0..size];
}

test "LARPER_TOKEN: nenhum processo filho recebe a variável" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    // Sem a variável o teste passaria à toa: o passo do build tem que ter posto.
    const antes = c.getenv(token_env.nome) orelse return error.PasseOPassoTokenEnv;
    try std.testing.expectEqualStrings(valor, std.mem.span(antes));
    // Os filhos de antes de tirar recebem (prova que o `env` mostra a variável).
    var buf: [256 * 1024]u8 = undefined;
    try std.testing.expect(std.mem.indexOf(u8, try saidaPopen(&buf), valor) != null);

    token_env.tirar();

    try std.testing.expect(c.getenv(token_env.nome) == null);
    try std.testing.expect(c.SDL_getenv(token_env.nome) == null);
    // A cópia guardada continua (só o reinício depois de uma atualização passa adiante).
    try std.testing.expectEqualStrings(valor, token_env.valor().?);
    // popen (/bin/sh -c env), como os comandos dos plugins.
    try semToken(try saidaPopen(&buf));
    // SDL_CreateProcess com o ambiente da SDL.
    const sdl = try saidaSdl(null);
    defer c.SDL_free(sdl.ptr);
    try semToken(sdl);
    // Um ambiente novo copiado do de agora (o do reinício, antes de o token voltar).
    const copia = c.SDL_CreateEnvironment(true) orelse return error.SemAmbiente;
    defer c.SDL_DestroyEnvironment(copia);
    const sdl2 = try saidaSdl(copia);
    defer c.SDL_free(sdl2.ptr);
    try semToken(sdl2);
    // O /proc/self/environ mostra o bloco com que o processo nasceu: o nome fica, mas os
    // bytes do valor foram apagados ali.
    const f = c.fopen("/proc/self/environ", "rb") orelse return error.SemProc;
    const n = c.fread(&buf, 1, buf.len, f);
    _ = c.fclose(f);
    try std.testing.expect(n > 0);
    try std.testing.expect(std.mem.indexOf(u8, buf[0..n], valor) == null);
}
