//! Abrir com o sistema e abrir os links discord:// com o larperCord, de verdade: no Linux
//! o .desktop do início automático (~/.config/autostart) e o xdg-mime; no Windows o valor
//! do Run e a chave do protocolo em HKCU\Software\Classes\discord. O que dá para testar
//! sem mexer no sistema (o texto dos arquivos, as aspas, o mimeapps.list, as linhas de
//! comando) está em core/iniciar.zig.
//!
//! Nada aqui roda sozinho: o início automático só muda pelo interruptor e os links só pelo
//! botão das Configurações. O estado é lido do arquivo ou do registro (com um cache de
//! 2 s, porque as páginas desenham a cada quadro): o interruptor mostra o que está lá de
//! verdade, mesmo que outro programa tenha mudado.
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

/// O estado simulado (QA): a varredura "clicar em tudo" confere que o interruptor mudou
/// algo, e o início automático não mora nas configurações.
pub fn qaSimulado() Estado {
    return sim;
}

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

// --- Os links discord:// ----------------------------------------------------------------

pub const Links = enum {
    /// Ninguém escolhido: o sistema pega um app que diga que abre (pode ser este).
    nenhum,
    nosso,
    outro,
};

var links_cache: Links = .nenhum;
var links_outro: [96]u8 = undefined;
var links_outro_len: usize = 0;
var links_ms: ?i64 = null;
var links_sim: Links = .nenhum;

/// Quem abre os links discord:// agora, e o nome do outro app quando é outro.
pub fn linksEstado(now_ms: i64) struct { dono: Links, outro: []const u8 } {
    if (!fresco(links_ms, now_ms)) {
        links_ms = now_ms;
        links_outro_len = 0;
        links_cache = if (sys.web) .nenhum else if (simular) links_sim else if (windows) winLinks() else linuxLinks();
    }
    return .{ .dono = links_cache, .outro = links_outro[0..links_outro_len] };
}

fn guardarOutro(nome: []const u8) Links {
    // "discord.desktop" vira "discord"; no Windows vem o nome do executável.
    var n = nome;
    if (std.mem.endsWith(u8, n, ".desktop")) n = n[0 .. n.len - ".desktop".len];
    if (std.mem.lastIndexOfAny(u8, n, "\\/")) |i| n = n[i + 1 ..];
    const len = @min(n.len, links_outro.len);
    @memcpy(links_outro[0..len], n[0..len]);
    links_outro_len = len;
    return .outro;
}

/// O resultado do botão.
pub const Registro = enum { pronto, rodando, falhou };

/// O xdg-mime em andamento (Linux): o botão espera por ele sem travar a tela.
var proc: ?*c.SDL_Process = null;
var ultimo: Registro = .pronto;

/// "Abrir links discord:// com o larperCord": só quando a pessoa clica. Linux: garante
/// uma entrada do menu que abre os links (grava a do usuário se a que existe for de antes
/// da 0.7.1) e chama `xdg-mime default`; sem xdg-mime, escreve o mimeapps.list do usuário.
/// Windows: a chave do protocolo no registro do usuário, apontando para este executável.
pub fn registrarLinks() Registro {
    links_ms = null;
    if (sys.web) return .falhou;
    if (simular) {
        links_sim = .nosso;
        return .pronto;
    }
    if (windows) return if (winRegistrarLinks()) .pronto else .falhou;
    if (proc != null) return .rodando;
    if (!linuxEntradaDoMenu()) return .falhou;
    var args = [_:null]?[*:0]const u8{ "xdg-mime", "default", ini.desktop_name, ini.tipo_links };
    proc = c.SDL_CreateProcess(@ptrCast(&args), false);
    if (proc == null) return if (linuxMimeappsDireto()) .pronto else .falhou;
    ultimo = .rodando;
    return .rodando;
}

/// Chamado pela página enquanto o xdg-mime roda. Devolve o resultado quando ele termina
/// (uma vez), nulo enquanto roda ou sem nada pendente.
pub fn registroTerminou() ?Registro {
    const p = proc orelse return null;
    var code: c_int = 0;
    if (!c.SDL_WaitProcess(p, false, &code)) return null;
    c.SDL_DestroyProcess(p);
    proc = null;
    links_ms = null;
    // O xdg-mime existe mas não deu (ambiente sem a ferramenta dele): grava direto.
    ultimo = if (code == 0 or linuxMimeappsDireto()) .pronto else .falhou;
    return ultimo;
}

pub fn registrando() bool {
    return proc != null;
}

fn linuxLinks() Links {
    var hb: [512]u8 = undefined;
    const home = env("HOME");
    const cfg = ini.configHome(&hb, env("XDG_CONFIG_HOME"), home) orelse return .nenhum;
    var nb: [256]u8 = undefined;
    var names: [6][]const u8 = undefined;
    const n = ini.listasDoAmbiente(&nb, &names, env("XDG_CURRENT_DESKTOP"));
    // Os do usuário e os do sistema, na ordem da especificação; o primeiro que escolhe vale.
    var dirs: [8][]const u8 = undefined;
    var nd: usize = 0;
    dirs[nd] = cfg;
    nd += 1;
    var it = std.mem.tokenizeScalar(u8, env("XDG_CONFIG_DIRS") orelse "/etc/xdg", ':');
    while (it.next()) |d| if (nd < dirs.len) {
        dirs[nd] = d;
        nd += 1;
    };
    for (dirs[0..nd]) |dir| for (names[0..n]) |name| {
        var pb: [700]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&pb, "{s}/{s}", .{ dir, name }, 0) catch continue;
        const text = loadSmall(path.ptr) orelse continue;
        defer c.SDL_free(text.ptr);
        switch (ini.donoLinks(&.{text})) {
            .nenhum => {},
            .nosso => return .nosso,
            .outro => |o| return guardarOutro(o),
        }
    };
    return .nenhum;
}

/// A entrada do menu que abre os links: a primeira com o nosso nome nas pastas de dados
/// (a do usuário passa na frente da do sistema). Sem uma que abra os links, grava a do
/// usuário com este executável.
fn linuxEntradaDoMenu() bool {
    var hb: [512]u8 = undefined;
    const data = ini.dataHome(&hb, env("XDG_DATA_HOME"), env("HOME")) orelse return false;
    var pb: [700]u8 = undefined;
    const user = ini.appDesktopPath(&pb, data) orelse return false;
    if (loadSmall(user.ptr)) |text| {
        defer c.SDL_free(text.ptr);
        if (ini.abreLinks(text)) return true;
    } else {
        var it = std.mem.tokenizeScalar(u8, env("XDG_DATA_DIRS") orelse "/usr/local/share:/usr/share", ':');
        while (it.next()) |dir| {
            var sb: [700]u8 = undefined;
            const path = ini.appDesktopPath(&sb, dir) orelse continue;
            const text = loadSmall(path.ptr) orelse continue;
            defer c.SDL_free(text.ptr);
            if (ini.abreLinks(text)) return true;
            break;
        }
    }
    var eb: [1024]u8 = undefined;
    const exe = exePath(&eb) orelse return false;
    var db: [2048]u8 = undefined;
    const text = ini.appDesktop(&db, exe) orelse return false;
    return writeDesktop(user, text);
}

/// Sem o xdg-mime: a linha do padrão no mimeapps.list do usuário, como ele faria.
fn linuxMimeappsDireto() bool {
    var hb: [512]u8 = undefined;
    const cfg = ini.configHome(&hb, env("XDG_CONFIG_HOME"), env("HOME")) orelse return false;
    var pb: [600]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&pb, "{s}/mimeapps.list", .{cfg}, 0) catch return false;
    const gpa = std.heap.c_allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    const old = loadSmall(path.ptr);
    defer if (old) |o| c.SDL_free(o.ptr);
    ini.comPadrao(&out, gpa, old orelse "", ini.tipo_links, ini.desktop_name) catch return false;
    return writeDesktop(path, out.items);
}

const classes_key = W("Software\\Classes\\discord");
const icon_key = W("Software\\Classes\\discord\\DefaultIcon");
const command_key = W("Software\\Classes\\discord\\shell\\open\\command");

fn winLinks() Links {
    var vb: [1600]u8 = undefined;
    const cmd = winGetSz(command_key, null, &vb) orelse return .nenhum;
    var eb: [1024]u8 = undefined;
    const exe = exePath(&eb) orelse return guardarOutro(ini.winExeDe(cmd));
    return if (ini.winMesmoExe(cmd, exe)) .nosso else guardarOutro(ini.winExeDe(cmd));
}

fn winRegistrarLinks() bool {
    var eb: [1024]u8 = undefined;
    const exe = exePath(&eb) orelse return false;
    var cb: [1100]u8 = undefined;
    const cmd = ini.winAbrirLink(&cb, exe) orelse return false;
    var ib: [1100]u8 = undefined;
    const icon = std.fmt.bufPrint(&ib, "\"{s}\",0", .{exe}) catch return false;
    return winSetSz(classes_key, null, "URL:Discord Protocol") and
        winSetSz(classes_key, W("URL Protocol"), "") and
        winSetSz(icon_key, null, icon) and
        winSetSz(command_key, null, cmd);
}
