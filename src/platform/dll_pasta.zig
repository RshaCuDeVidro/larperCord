//! Windows: de onde o app carrega DLLs. No começo do main (`protege`), o LoadLibrary passa a
//! olhar só a pasta do sistema (System32) e as pastas que o app acrescentar aqui, nunca a do
//! executável nem o PATH: uma DLL com nome de DLL do sistema do lado do .exe (o dwmapi.dll
//! de um carregador de mods de jogo, por exemplo) não entra mais no lugar da de verdade.
//!
//! As DLLs de fora (o FFmpeg, o Tesseract, numa pasta escolhida, baixada ou no PATH) são
//! carregadas pelo caminho inteiro, com a pasta delas acrescentada (`Pasta`) só enquanto
//! carregam: as DLLs que elas pedem saem de lá.
const std = @import("std");
const builtin = @import("builtin");

const windows = builtin.os.tag == .windows;

pub const search_system32: u32 = 0x800;
pub const search_user_dirs: u32 = 0x400;

/// Antes de qualquer LoadLibrary (o primeiro passo do main).
pub fn protege() void {
    if (comptime !windows) return;
    const f = @extern(*const fn (u32) callconv(.winapi) c_int, .{ .name = "SetDefaultDllDirectories", .library_name = "kernel32" });
    _ = f(search_system32 | search_user_dirs);
}

/// `dir` em UTF-16 com as barras do Windows e o zero no fim (null: não cabe ou inválido).
pub fn largo(dir: []const u8, buf: *[640:0]u16) ?[:0]const u16 {
    // Cada byte vira no máximo um u16: assim nunca passa do buffer.
    if (dir.len == 0 or dir.len >= buf.len) return null;
    const n = std.unicode.wtf8ToWtf16Le(buf, dir) catch return null;
    for (buf[0..n]) |*ch| {
        if (ch.* == '/') ch.* = '\\';
    }
    // O AddDllDirectory quer um caminho absoluto sem a barra no fim.
    var m = n;
    while (m > 3 and buf[m - 1] == '\\') m -= 1;
    buf[m] = 0;
    return buf[0..m :0];
}

/// Uma pasta acrescentada à busca (uma por vez: `usa` de novo troca).
pub const Pasta = struct {
    cookie: ?*anyopaque = null,

    pub fn usa(p: *Pasta, dir: []const u8) void {
        p.solta();
        if (comptime !windows) return;
        const add = @extern(*const fn ([*:0]const u16) callconv(.winapi) ?*anyopaque, .{ .name = "AddDllDirectory", .library_name = "kernel32" });
        var b: [640:0]u16 = undefined;
        const w = largo(dir, &b) orelse return;
        p.cookie = add(w.ptr);
    }

    pub fn solta(p: *Pasta) void {
        if (comptime !windows) return;
        const remove = @extern(*const fn (*anyopaque) callconv(.winapi) c_int, .{ .name = "RemoveDllDirectory", .library_name = "kernel32" });
        if (p.cookie) |k| _ = remove(k);
        p.cookie = null;
    }
};

// --- Testes ----------------------------------------------------------------------

const t = std.testing;

test "dll pasta: o caminho em UTF-16 com as barras do Windows e sem a barra no fim" {
    var b: [640:0]u16 = undefined;
    const w = largo("C:/Users/Zé/AppData/Local/larpercord/ffmpeg/", &b).?;
    const esperado = std.unicode.utf8ToUtf16LeStringLiteral("C:\\Users\\Zé\\AppData\\Local\\larpercord\\ffmpeg");
    try t.expectEqualSlices(u16, esperado, w);
    try t.expectEqual(@as(u16, 0), w.ptr[w.len]);
    // A raiz de um disco fica com a barra.
    try t.expectEqualSlices(u16, std.unicode.utf8ToUtf16LeStringLiteral("D:\\"), largo("D:\\\\", &b).?);
    try t.expectEqual(@as(?[:0]const u16, null), largo("", &b));
    var longo: [700]u8 = @splat('a');
    try t.expectEqual(@as(?[:0]const u16, null), largo(&longo, &b));
}
