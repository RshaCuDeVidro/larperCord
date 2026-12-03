//! Abrir com o sistema, de verdade: no Linux o .desktop do início automático
//! (~/.config/autostart), no Windows o valor do Run. O que dá para testar sem mexer no
//! sistema (o texto do arquivo, as aspas, a linha de comando) está em core/iniciar.zig.
//!
//! Nada aqui roda sozinho: o início automático só muda pelo interruptor das
//! Configurações. O estado é lido do arquivo ou do registro (com um cache de 2 s, porque
//! as páginas desenham a cada quadro): o interruptor mostra o que está lá de verdade,
//! mesmo que outro programa tenha mudado.
const std = @import("std");
const c = @import("c");
const sys = @import("sys.zig");
const fsutil = @import("fsutil.zig");
const ini = @import("../core/iniciar.zig");
const atualizacao = @import("../core/atualizacao.zig");

const windows = sys.windows;

/// O QA e a demonstração não mexem no sistema de quem roda: o estado fica na memória.
pub var simular = false;

pub const Estado = struct {
    ligado: bool = false,
    escondido: bool = false,
};

var cache: Estado = .{};
/// Quando o cache foi lido (nulo: ler de novo na próxima vez).
var cache_ms: ?i64 = null;
var sim: Estado = .{};

const cache_validade_ms = 2000;

/// O início automático como está agora (relido a cada 2 s).
pub fn estado(now_ms: i64) Estado {
    if (fresco(cache_ms, now_ms)) return cache;
    cache = ler();
    cache_ms = now_ms;
    return cache;
}

/// Lido há menos de 2 s (e o relógio não voltou para trás).
fn fresco(lido: ?i64, now_ms: i64) bool {
    const t = lido orelse return false;
    return now_ms >= t and now_ms - t < cache_validade_ms;
}

fn ler() Estado {
    if (sys.web) return .{};
    if (simular) return sim;
    return if (windows) winLer() else linuxLer();
}

/// Liga, desliga ou troca o "escondido". Falso: não deu (pasta sem escrita, registro
/// recusado); o interruptor volta a mostrar o que ficou.
pub fn aplicar(want: Estado) bool {
    cache_ms = null;
    if (sys.web) return false;
    if (simular) {
        sim = .{ .ligado = want.ligado, .escondido = want.ligado and want.escondido };
        return true;
    }
    return if (windows) winAplicar(want) else linuxAplicar(want);
}

/// O executável que está rodando, como os atalhos devem chamar (sem o " (deleted)" de
/// depois de uma atualização trocar o arquivo).
fn exePath(buf: []u8) ?[]const u8 {
    const raw = sys.selfExe(buf) orelse return null;
    return atualizacao.liveExe(raw);
}

fn env(name: [*:0]const u8) ?[]const u8 {
    const v = c.SDL_getenv(name) orelse return null;
    const s = std.mem.span(v);
    return if (s.len > 0) s else null;
}

/// Lê um arquivo pequeno inteiro (até 64 KB). Quem chama solta com c.SDL_free.
fn loadSmall(path: [*:0]const u8) ?[]u8 {
    var size: usize = 0;
    const data = c.SDL_LoadFile(path, &size) orelse return null;
    if (size > 64 * 1024) {
        c.SDL_free(data);
        return null;
    }
    return @as([*]u8, @ptrCast(data))[0..size];
}

/// Grava inteiro (num .tmp e troca de nome), legível pelos outros programas do usuário
/// como os outros .desktop.
fn writeDesktop(path: [:0]const u8, bytes: []const u8) bool {
    if (windows) return false;
    const slash = std.mem.lastIndexOfScalar(u8, path, '/') orelse return false;
    if (!fsutil.ensureDir(path[0..slash])) return false;
    var tb: [600]u8 = undefined;
    const tmp = std.fmt.bufPrintSentinel(&tb, "{s}.{d}.tmp", .{ path, c.getpid() }, 0) catch return false;
    if (!sys.writeNew(tmp.ptr, bytes, true) or !sys.replaceFile(tmp.ptr, path.ptr)) {
        _ = c.unlink(tmp.ptr);
        return false;
    }
    _ = c.chmod(path.ptr, 0o644);
    return true;
}

// --- Linux: o início automático ---------------------------------------------------------

fn autostartFile(buf: []u8) ?[:0]const u8 {
    var hb: [512]u8 = undefined;
    const cfg = ini.configHome(&hb, env("XDG_CONFIG_HOME"), env("HOME")) orelse return null;
    return ini.autostartPath(buf, cfg);
}

fn linuxLer() Estado {
    var pb: [600]u8 = undefined;
    const path = autostartFile(&pb) orelse return .{};
    const text = loadSmall(path.ptr) orelse return .{};
    defer c.SDL_free(text.ptr);
    const a = ini.lerAutostart(text) orelse return .{};
    return .{ .ligado = true, .escondido = a.escondido };
}

fn linuxAplicar(want: Estado) bool {
    var pb: [600]u8 = undefined;
    const path = autostartFile(&pb) orelse return false;
    if (!want.ligado) {
        // Já não estava: também deu certo.
        return c.unlink(path.ptr) == 0 or !sys.exists(path.ptr);
    }
    var eb: [1024]u8 = undefined;
    const exe = exePath(&eb) orelse return false;
    var db: [2048]u8 = undefined;
    const text = ini.autostartDesktop(&db, exe, want.escondido) orelse return false;
    return writeDesktop(path, text);
}

// --- Windows: o registro do usuário ---------------------------------------------------

const hkcu: usize = @bitCast(@as(isize, @as(i32, @bitCast(@as(u32, 0x80000001)))));
const reg_sz: u32 = 1;
const rrf_rt_reg_sz: u32 = 0x2;
const rrf_rt_reg_binary: u32 = 0x8;
const reg = struct {
    extern "advapi32" fn RegGetValueW(key: usize, sub: [*:0]const u16, value: ?[*:0]const u16, flags: u32, kind: ?*u32, data: ?*anyopaque, size: ?*u32) callconv(.winapi) i32;
    extern "advapi32" fn RegSetKeyValueW(key: usize, sub: [*:0]const u16, value: ?[*:0]const u16, kind: u32, data: ?*const anyopaque, size: u32) callconv(.winapi) i32;
    extern "advapi32" fn RegDeleteKeyValueW(key: usize, sub: [*:0]const u16, value: ?[*:0]const u16) callconv(.winapi) i32;
};
const W = std.unicode.utf8ToUtf16LeStringLiteral;
const run_key = W("Software\\Microsoft\\Windows\\CurrentVersion\\Run");
const approved_key = W("Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\StartupApproved\\Run");
const run_name = W(ini.nome_run);

/// Um texto do registro (REG_SZ) em UTF-8. Nulo: não existe.
fn winGetSz(sub: [*:0]const u16, name: ?[*:0]const u16, out: []u8) ?[]const u8 {
    var wb: [1100]u16 = undefined;
    var size: u32 = @sizeOf(@TypeOf(wb));
    if (reg.RegGetValueW(hkcu, sub, name, rrf_rt_reg_sz, null, &wb, &size) != 0) return null;
    const n = @min(size / 2, wb.len);
    const units = std.mem.sliceTo(wb[0..n], 0);
    const len = std.unicode.utf16LeToUtf8(out, units) catch return null;
    return out[0..len];
}

fn winSetSz(sub: [*:0]const u16, name: ?[*:0]const u16, value: []const u8) bool {
    var wb: [1100]u16 = undefined;
    const n = std.unicode.utf8ToUtf16Le(wb[0 .. wb.len - 1], value) catch return false;
    wb[n] = 0;
    return reg.RegSetKeyValueW(hkcu, sub, name, reg_sz, &wb, @intCast((n + 1) * 2)) == 0;
}

fn winLer() Estado {
    var vb: [1600]u8 = undefined;
    const v = winGetSz(run_key, run_name, &vb) orelse return .{};
    const a = ini.lerWinRun(v) orelse return .{};
    // Desligado pelo Gerenciador de Tarefas: o valor continua, mas não abre.
    var ab: [16]u8 = undefined;
    var size: u32 = ab.len;
    if (reg.RegGetValueW(hkcu, approved_key, run_name, rrf_rt_reg_binary, null, &ab, &size) == 0) {
        if (ini.winStartupDesligado(ab[0..@min(size, ab.len)])) return .{ .escondido = a.escondido };
    }
    return .{ .ligado = true, .escondido = a.escondido };
}

fn winAplicar(want: Estado) bool {
    // O "desligado" do Gerenciador de Tarefas sai junto: ligar aqui é ligar de verdade.
    _ = reg.RegDeleteKeyValueW(hkcu, approved_key, run_name);
    if (!want.ligado) {
        const rc = reg.RegDeleteKeyValueW(hkcu, run_key, run_name);
        return rc == 0 or rc == 2; // ERROR_FILE_NOT_FOUND: já não estava
    }
    var eb: [1024]u8 = undefined;
    const exe = exePath(&eb) orelse return false;
    var cb: [1100]u8 = undefined;
    const cmd = ini.winRun(&cb, exe, want.escondido) orelse return false;
    return winSetSz(run_key, run_name, cmd);
}
