//! O LARPER_TOKEN: lido uma vez só, logo no começo do `main` (antes do SDL e de qualquer
//! thread), e tirado do ambiente na mesma hora. Antes, todo processo que o app abria
//! herdava o token: os comandos dos plugins, o secret-tool, o xdg-open dos links, o
//! notify-send, a janelinha web e o próprio larperCord aberto de novo depois de uma
//! atualização; e o /proc/<pid>/environ continuava mostrando o valor.
//!
//! A cópia fica aqui (`copia` devolve uma nova a cada pedido, que quem recebe zera e
//! solta, como os outros tokens). Só o reinício depois de uma atualização passa o valor
//! adiante, e só para aquele processo (net/updater.zig `spawnSelf`).
const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");

pub const nome = "LARPER_TOKEN";
const alloc = std.heap.c_allocator;
const windows = builtin.os.tag == .windows;

var guardado: ?[:0]u8 = null;

/// O token de verdade dentro do valor (sem espaços nem quebras de linha nas pontas).
/// Curto demais não é token: como antes, o app segue sem ele.
pub fn limpo(raw: []const u8) ?[]const u8 {
    const s = std.mem.trim(u8, raw, " \n\r\t");
    return if (s.len > 20) s else null;
}

/// Guarda a cópia e apaga a variável de todos os lugares onde ela mora. Depois de
/// `main.keepEnvironCopy` (a cópia da lista do ambiente que o Zig guarda já saiu sem ela)
/// e antes do `sys.init`.
pub fn tirar() void {
    if (c.getenv(nome)) |p| {
        const v = std.mem.span(p);
        if (limpo(v)) |s| guardado = alloc.dupeSentinel(u8, s, 0) catch null;
        // No Linux o getenv devolve o próprio bloco do ambiente com que o processo nasceu:
        // é ele que o /proc/<pid>/environ mostra, e o unsetenv só tira o ponteiro da lista.
        // Os bytes do valor são apagados ali mesmo. (No Windows é a cópia da biblioteca C.)
        std.crypto.secureZero(u8, v);
    }
    if (windows) {
        // A cópia da biblioteca C e o bloco do processo, que é o que os filhos herdam.
        _ = c._putenv(nome ++ "=");
        _ = c.SetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral(nome), null);
    } else _ = c.unsetenv(nome);
    // A cópia do SDL (os processos que ele abre usam essa).
    _ = c.SDL_UnsetEnvironmentVariable(c.SDL_GetEnvironment(), nome);
}

/// Uma cópia do token da variável (null = não tinha). Quem recebe zera e solta.
pub fn copia() ?[:0]u8 {
    const t = guardado orelse return null;
    return alloc.dupeSentinel(u8, t, 0) catch null;
}

/// O valor, para o único filho que o recebe (o reinício depois de uma atualização).
pub fn valor() ?[:0]const u8 {
    return guardado;
}

/// O Discord trocou o token da conta que entrou pela variável (o READY com `auth_token`,
/// uma senha nova): o reinício depois de uma atualização entra com o novo.
pub fn trocar(novo: []const u8) void {
    const velho = guardado orelse return;
    const z = alloc.dupeSentinel(u8, novo, 0) catch return;
    std.crypto.secureZero(u8, velho);
    alloc.free(velho);
    guardado = z;
}
