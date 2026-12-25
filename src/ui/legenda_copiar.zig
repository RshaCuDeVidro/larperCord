//! Copiar um GIF ou uma imagem pronta para a área de transferência. No Linux vão os bytes
//! (image/gif ou image/png) e o endereço do arquivo, e quem cola escolhe. O Windows não tem um
//! formato de GIF que os programas entendam: vai o arquivo, como copiar no Explorador.
const std = @import("std");
const c = @import("c");
const sys = @import("../platform/sys.zig");

const alloc = std.heap.c_allocator;

pub fn arquivo(path: [:0]const u8, mime: [:0]const u8) bool {
    if (comptime sys.windows) return windows.copiar(path);
    const k = alloc.create(Copia) catch return false;
    k.* = .{ .mime = mime };
    var n: usize = 0;
    const p = c.SDL_LoadFile(path.ptr, &n) orelse {
        alloc.destroy(k);
        return false;
    };
    k.dados = @as([*]u8, @ptrCast(p))[0..n];
    k.uri = uriDe(alloc, path) catch &.{};
    var mimes = [_][*c]const u8{ mime.ptr, "text/uri-list" };
    // Dando errado, o SDL já chamou a limpeza (ou ela não faz falta: o app segue).
    return c.SDL_SetClipboardData(dar, limpar, k, &mimes, mimes.len);
}

const Copia = struct { mime: [:0]const u8, dados: []u8 = &.{}, uri: []u8 = &.{} };

fn dar(user: ?*anyopaque, mime: [*c]const u8, size: [*c]usize) callconv(.c) ?*const anyopaque {
    const k: *Copia = @ptrCast(@alignCast(user orelse return null));
    const d = if (mime != null and std.mem.eql(u8, std.mem.span(mime), k.mime)) k.dados else k.uri;
    size.* = d.len;
    return d.ptr;
}

fn limpar(user: ?*anyopaque) callconv(.c) void {
    const k: *Copia = @ptrCast(@alignCast(user orelse return));
    c.SDL_free(k.dados.ptr);
    if (k.uri.len > 0) alloc.free(k.uri);
    alloc.destroy(k);
}

/// `file://` com tudo o que não é letra, número ou "/-_.~" escapado, e o fim de linha da lista.
pub fn uriDe(gpa: std.mem.Allocator, path: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "file://");
    for (path) |ch| {
        if (std.ascii.isAlphanumeric(ch) or std.mem.indexOfScalar(u8, "/-_.~", ch) != null) {
            try out.append(gpa, ch);
        } else try out.print(gpa, "%{X:0>2}", .{ch});
    }
    try out.appendSlice(gpa, "\r\n");
    return out.toOwnedSlice(gpa);
}

const windows = struct {
    const DropFiles = extern struct { inicio: u32 = @sizeOf(DropFiles), x: i32 = 0, y: i32 = 0, fora: i32 = 0, largo: i32 = 1 };
    const cf_hdrop: c_uint = 15;
    const gmem_moveable: c_uint = 2;

    extern "user32" fn OpenClipboard(?*anyopaque) callconv(.winapi) c_int;
    extern "user32" fn EmptyClipboard() callconv(.winapi) c_int;
    extern "user32" fn SetClipboardData(c_uint, ?*anyopaque) callconv(.winapi) ?*anyopaque;
    extern "user32" fn CloseClipboard() callconv(.winapi) c_int;
    extern "kernel32" fn GlobalAlloc(c_uint, usize) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GlobalLock(?*anyopaque) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GlobalUnlock(?*anyopaque) callconv(.winapi) c_int;
    extern "kernel32" fn GlobalFree(?*anyopaque) callconv(.winapi) ?*anyopaque;

    fn copiar(path: []const u8) bool {
        const w = std.unicode.utf8ToUtf16LeAlloc(alloc, path) catch return false;
        defer alloc.free(w);
        // O caminho, o zero dele e o zero que fecha a lista.
        const h = GlobalAlloc(gmem_moveable, @sizeOf(DropFiles) + (w.len + 2) * 2) orelse return false;
        const p = GlobalLock(h) orelse {
            _ = GlobalFree(h);
            return false;
        };
        @as(*DropFiles, @ptrCast(@alignCast(p))).* = .{};
        const dst: [*]align(1) u16 = @ptrCast(@as([*]u8, @ptrCast(p)) + @sizeOf(DropFiles));
        for (w, 0..) |u, i| dst[i] = if (u == '/') '\\' else u;
        dst[w.len] = 0;
        dst[w.len + 1] = 0;
        _ = GlobalUnlock(h);
        if (OpenClipboard(null) == 0) {
            _ = GlobalFree(h);
            return false;
        }
        defer _ = CloseClipboard();
        _ = EmptyClipboard();
        // Aceito, o bloco passa a ser do sistema.
        if (SetClipboardData(cf_hdrop, h) != null) return true;
        _ = GlobalFree(h);
        return false;
    }
};

test "legenda copiar: o endereço do arquivo sai escapado" {
    const u = try uriDe(std.testing.allocator, "/tmp/meu gif é%.gif");
    defer std.testing.allocator.free(u);
    try std.testing.expectEqualStrings("file:///tmp/meu%20gif%20%C3%A9%25.gif\r\n", u);
}
