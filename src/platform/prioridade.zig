//! A prioridade das threads de áudio da call. Com o computador ocupado (um jogo, uma
//! compilação), uma thread de áudio comum perde a vez e o som de quem fala sai picotado.
//!
//!   - A thread de voz (rede, criptografia, Opus, o que vai para a saída): prioridade alta,
//!     não tempo real. Ela também lê a rede e processa o MLS do DAVE, que leva dezenas de
//!     milissegundos num commit; em tempo real, um pedaço longo desses levaria o processo a
//!     ser morto pelo limite do kernel (RLIMIT_RTTIME) e tiraria a vez do resto do sistema.
//!   - A thread de saída do SDL (a mistura que vai para a placa): tempo real, quando já não
//!     é (no PipeWire ela é a do próprio PipeWire, que já cuida disso). O trabalho dela é
//!     curto e ela dorme a cada período.
//!
//! Linux: o RealtimeKit (org.freedesktop.RealtimeKit1, no D-Bus do sistema) dá as duas coisas
//! sem root, pelo ID da thread. Sem ele, o `setpriority` (nice -10), que só funciona se o
//! limite de nice da conta deixar. A thread de saída só anota quem ela é (o callback do SDL
//! não pode esperar o D-Bus); quem pede por ela é a thread de voz, a única que fala com o
//! RealtimeKit.
//! Windows: o MMCSS (AvSetMmThreadCharacteristicsW da avrt.dll, só da System32): "Audio" na
//! voz, "Pro Audio" na saída; o WASAPI do SDL já registra a thread dele. Sem o MMCSS, o
//! SetThreadPriority.
//!
//! Cada pedido vai para o registro de depuração com o que foi conseguido.
//! LARPER_SEM_PRIORIDADE=1 desliga tudo (para comparar).
const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const dbus = @import("dbus.zig");

const linux = builtin.os.tag == .linux;
const windows = builtin.os.tag == .windows;

pub const Papel = enum { voz, saida };

pub const Resultado = enum {
    tempo_real,
    /// Nice mais baixo (RealtimeKit ou setpriority).
    alta,
    mmcss,
    /// SetThreadPriority (Windows sem MMCSS).
    windows_alta,
    /// Já estava em tempo real (a thread do PipeWire, o MMCSS do WASAPI).
    ja_tinha,
    desligado,
    nada,
};

/// O que a thread de voz soltar no fim (o MMCSS do Windows).
pub const Token = struct { mmcss: ?*anyopaque = null };

/// O nice da thread de voz: o do PulseAudio nas threads dele, dentro do que o RealtimeKit
/// deixa (`MinNiceLevel`, -15 de costume).
pub fn niceAlvo(min_nice: i32) i32 {
    return std.math.clamp(@as(i32, -11), @min(min_nice, 0), 0);
}

/// A prioridade de tempo real da saída: abaixo das do servidor de som (que pega o máximo
/// que o RealtimeKit deixa), e pelo menos 1.
pub fn rtAlvo(max_prio: i32) u32 {
    return @intCast(std.math.clamp(max_prio, 1, 10));
}

/// O limite de tempo real que o RealtimeKit exige antes de dar o tempo real (`RTTimeUSecMax`):
/// o novo, se o de agora não serve (infinito ou maior que o permitido); null, se já serve.
pub fn limiteRt(cur: u64, max: u64, permitido: u64) ?[2]u64 {
    if (permitido == 0) return null;
    if (max != std.math.maxInt(u64) and max <= permitido and cur <= max) return null;
    return .{ permitido, permitido };
}

fn desligado() bool {
    return c.SDL_getenv("LARPER_SEM_PRIORIDADE") != null;
}

/// A thread que chama (a de voz) pede prioridade alta. O token volta em `soltar` quando a
/// thread termina.
pub fn elevarVoz() Token {
    if (comptime !(linux or windows)) return .{};
    if (desligado()) {
        std.log.info("voz: prioridade da thread de voz desligada (LARPER_SEM_PRIORIDADE)", .{});
        return .{};
    }
    if (comptime windows) {
        if (mmcss("Audio")) |h| {
            std.log.info("voz: thread de voz no MMCSS (Audio)", .{});
            return .{ .mmcss = h };
        }
        const ok = SetThreadPriority(GetCurrentThread(), thread_priority_highest) != 0;
        std.log.info("voz: thread de voz sem MMCSS; SetThreadPriority(mais alta): {s}", .{if (ok) "conseguiu" else "recusado"});
        return .{};
    }
    const tid = std.os.linux.gettid();
    const r = alta(tid);
    std.log.info("voz: prioridade da thread de voz (tid {d}): {s}", .{ tid, descreve(r) });
    return .{};
}

pub fn soltar(tok: Token) void {
    if (comptime windows) if (tok.mmcss) |h| {
        const f = avrtFn("AvRevertMmThreadCharacteristics", *const fn (?*anyopaque) callconv(.winapi) i32) orelse return;
        _ = f(h);
    };
}

// --- A thread de saída do SDL --------------------------------------------------------

/// Esta thread já se anotou (uma vez por thread: trocar de saída pode trocar de thread).
threadlocal var anotada = false;
/// A thread de saída anotada e a última já tratada (Linux).
var saida_tid: std.atomic.Value(i32) = .init(0);
var tratada_tid: i32 = 0;

/// Chamado na thread de saída do SDL (o callback depois da mistura, net/eco_audio.zig). No
/// Linux só anota a thread; no Windows sem o WASAPI, o MMCSS na hora (é uma chamada local).
pub fn notaSaida() void {
    if (anotada) return;
    anotada = true;
    if (comptime linux) {
        saida_tid.store(std.os.linux.gettid(), .release);
    } else if (comptime windows) {
        if (desligado()) return;
        const drv: ?[*:0]const u8 = c.SDL_GetCurrentAudioDriver();
        if (drv != null and std.mem.eql(u8, std.mem.span(drv.?), "wasapi")) {
            std.log.info("voz: thread de saída do WASAPI (o SDL já põe no MMCSS)", .{});
            return;
        }
        // A thread do SDL vive enquanto a saída estiver aberta: o MMCSS sai com ela.
        if (mmcss("Pro Audio") != null) {
            std.log.info("voz: thread de saída no MMCSS (Pro Audio)", .{});
        } else {
            const ok = SetThreadPriority(GetCurrentThread(), thread_priority_time_critical) != 0;
            std.log.info("voz: thread de saída sem MMCSS; SetThreadPriority(tempo crítico): {s}", .{if (ok) "conseguiu" else "recusado"});
        }
    }
}

/// A thread de voz, de vez em quando: a saída anotada ganha o tempo real (Linux).
pub fn elevarSaidaPendente() void {
    if (comptime !linux) return;
    const tid = saida_tid.load(.acquire);
    if (tid == 0 or tid == tratada_tid) return;
    tratada_tid = tid;
    if (desligado()) return;
    const r = tempoReal(tid);
    std.log.info("voz: prioridade da thread de saída (tid {d}): {s}", .{ tid, descreve(r) });
}

fn descreve(r: Resultado) []const u8 {
    return switch (r) {
        .tempo_real => "tempo real (RealtimeKit)",
        .alta => "prioridade alta",
        .mmcss => "MMCSS",
        .windows_alta => "SetThreadPriority",
        .ja_tinha => "já estava em tempo real",
        .desligado => "desligada",
        .nada => "nada concedido (sem RealtimeKit e sem permissão de nice)",
    };
}

// --- Linux ---------------------------------------------------------------------------

const rtkit_nome = "org.freedesktop.RealtimeKit1";
const rtkit_caminho = "/org/freedesktop/RealtimeKit1";
const bus_system: c_int = 1;

fn jaTempoReal(tid: i32) bool {
    const lx = std.os.linux;
    const rc = lx.sched_getscheduler(tid);
    if (lx.errno(rc) != .SUCCESS) return false;
    // SCHED_RESET_ON_FORK vem junto quando o RealtimeKit deu o tempo real.
    const pol = rc & 0xff;
    return pol == 1 or pol == 2;
}

fn setNice(tid: i32, nice: i32) bool {
    const lx = std.os.linux;
    // PRIO_PROCESS com o ID de uma thread muda só aquela thread.
    const rc = lx.syscall3(.setpriority, 0, @as(u32, @bitCast(tid)), @as(usize, @bitCast(@as(isize, nice))));
    return lx.errno(rc) == .SUCCESS;
}

fn alta(tid: i32) Resultado {
    if (jaTempoReal(tid)) return .ja_tinha;
    if (rtkit()) |cn| {
        defer fechar(cn);
        const alvo = niceAlvo(propInt(cn, "MinNiceLevel") orelse -11);
        if (chamaAlta(cn, tid, alvo)) return .alta;
    }
    return if (setNice(tid, -10)) .alta else .nada;
}

fn tempoReal(tid: i32) Resultado {
    if (jaTempoReal(tid)) return .ja_tinha;
    const cn = rtkit() orelse return if (setNice(tid, -10)) .alta else .nada;
    defer fechar(cn);
    const max_prio = propInt(cn, "MaxRealtimePriority") orelse 0;
    const max_us = propInt64(cn, "RTTimeUSecMax") orelse 0;
    if (max_prio > 0 and max_us > 0 and ajustaLimite(@intCast(max_us)) and chamaRt(cn, tid, rtAlvo(max_prio))) return .tempo_real;
    if (chamaAlta(cn, tid, niceAlvo(propInt(cn, "MinNiceLevel") orelse -11))) return .alta;
    return if (setNice(tid, -10)) .alta else .nada;
}

/// O RealtimeKit só dá o tempo real a quem limita o tempo de CPU em tempo real.
fn ajustaLimite(permitido: u64) bool {
    const lx = std.os.linux;
    var cur: lx.rlimit = undefined;
    if (lx.errno(lx.getrlimit(.RTTIME, &cur)) != .SUCCESS) return false;
    const novo = limiteRt(cur.cur, cur.max, permitido) orelse return true;
    const lim: lx.rlimit = .{ .cur = novo[0], .max = novo[1] };
    return lx.errno(lx.setrlimit(.RTTIME, &lim)) == .SUCCESS;
}

fn rtkit() ?*dbus.Conn {
    if (!dbus.load()) return null;
    const d = &dbus.d;
    var err: dbus.Err = undefined;
    d.dbus_error_init(&err);
    defer d.dbus_error_free(&err);
    const cn = d.dbus_bus_get_private(bus_system, &err) orelse return null;
    // Por padrão a libdbus derruba o processo quando a conexão cai.
    d.dbus_connection_set_exit_on_disconnect(cn, 0);
    return cn;
}

fn fechar(cn: *dbus.Conn) void {
    dbus.d.dbus_connection_close(cn);
    dbus.d.dbus_connection_unref(cn);
}

fn chamar(cn: *dbus.Conn, msg: *dbus.Msg) bool {
    const d = &dbus.d;
    var err: dbus.Err = undefined;
    d.dbus_error_init(&err);
    defer d.dbus_error_free(&err);
    const reply = d.dbus_connection_send_with_reply_and_block(cn, msg, 1000, &err) orelse return false;
    d.dbus_message_unref(reply);
    return true;
}

/// MakeThreadHighPriorityWithPID e, num RealtimeKit antigo, MakeThreadHighPriority.
fn chamaAlta(cn: *dbus.Conn, tid: i32, nice: i32) bool {
    const d = &dbus.d;
    const pid: u64 = @intCast(std.os.linux.getpid());
    const tid64: u64 = @intCast(tid);
    inline for (.{ true, false }) |com_pid| {
        if (d.dbus_message_new_method_call(rtkit_nome, rtkit_caminho, rtkit_nome, if (com_pid) "MakeThreadHighPriorityWithPID" else "MakeThreadHighPriority")) |msg| {
            defer d.dbus_message_unref(msg);
            var out: dbus.Out = .{};
            d.dbus_message_iter_init_append(msg, &out.it);
            if (com_pid) out.basic('t', @ptrCast(&pid));
            out.basic('t', @ptrCast(&tid64));
            out.int(nice);
            if (chamar(cn, msg)) return true;
        }
    }
    return false;
}

fn chamaRt(cn: *dbus.Conn, tid: i32, prio: u32) bool {
    const d = &dbus.d;
    const pid: u64 = @intCast(std.os.linux.getpid());
    const tid64: u64 = @intCast(tid);
    inline for (.{ true, false }) |com_pid| {
        if (d.dbus_message_new_method_call(rtkit_nome, rtkit_caminho, rtkit_nome, if (com_pid) "MakeThreadRealtimeWithPID" else "MakeThreadRealtime")) |msg| {
            defer d.dbus_message_unref(msg);
            var out: dbus.Out = .{};
            d.dbus_message_iter_init_append(msg, &out.it);
            if (com_pid) out.basic('t', @ptrCast(&pid));
            out.basic('t', @ptrCast(&tid64));
            out.uint(prio);
            if (chamar(cn, msg)) return true;
        }
    }
    return false;
}

/// org.freedesktop.DBus.Properties.Get de uma propriedade do RealtimeKit (uma variante).
fn prop(cn: *dbus.Conn, name: [*:0]const u8, comptime T: type, sig: u8) ?T {
    const d = &dbus.d;
    const msg = d.dbus_message_new_method_call(rtkit_nome, rtkit_caminho, "org.freedesktop.DBus.Properties", "Get") orelse return null;
    defer d.dbus_message_unref(msg);
    var out: dbus.Out = .{};
    d.dbus_message_iter_init_append(msg, &out.it);
    out.str(rtkit_nome);
    out.str(name);
    var err: dbus.Err = undefined;
    d.dbus_error_init(&err);
    defer d.dbus_error_free(&err);
    const reply = d.dbus_connection_send_with_reply_and_block(cn, msg, 1000, &err) orelse return null;
    defer d.dbus_message_unref(reply);
    var it: dbus.In = .{};
    if (!it.start(reply)) return null;
    var cur = it;
    if (cur.kind() == 'v') {
        var sub: dbus.In = .{};
        cur.recurse(&sub);
        cur = sub;
    }
    if (cur.kind() != sig) return null;
    var v: T = 0;
    d.dbus_message_iter_get_basic(&cur.it, @ptrCast(&v));
    return v;
}

fn propInt(cn: *dbus.Conn, name: [*:0]const u8) ?i32 {
    return prop(cn, name, i32, 'i');
}

fn propInt64(cn: *dbus.Conn, name: [*:0]const u8) ?i64 {
    return prop(cn, name, i64, 'x');
}

// --- Windows -------------------------------------------------------------------------

extern "kernel32" fn LoadLibraryExW(nome: [*:0]const u16, arquivo: ?*anyopaque, flags: u32) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(m: *anyopaque, nome: [*:0]const u8) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetCurrentThread() callconv(.winapi) ?*anyopaque;
extern "kernel32" fn SetThreadPriority(t: ?*anyopaque, prioridade: i32) callconv(.winapi) i32;

const thread_priority_highest: i32 = 2;
const thread_priority_time_critical: i32 = 15;

var avrt: ?*anyopaque = null;
var avrt_tentou: std.atomic.Value(bool) = .init(false);

fn avrtFn(comptime nome_fn: [*:0]const u8, comptime F: type) ?F {
    if (comptime !windows) return null;
    if (!avrt_tentou.swap(true, .acq_rel)) {
        // LOAD_LIBRARY_SEARCH_SYSTEM32: só a avrt.dll do Windows.
        avrt = LoadLibraryExW(std.unicode.utf8ToUtf16LeStringLiteral("avrt.dll"), null, 0x800);
    }
    const lib = avrt orelse return null;
    return @ptrCast(GetProcAddress(lib, nome_fn) orelse return null);
}

/// A thread que chama entra no MMCSS com a tarefa `tarefa` ("Audio", "Pro Audio").
fn mmcss(comptime tarefa: []const u8) ?*anyopaque {
    const f = avrtFn("AvSetMmThreadCharacteristicsW", *const fn ([*:0]const u16, *u32) callconv(.winapi) ?*anyopaque) orelse return null;
    var idx: u32 = 0;
    return f(std.unicode.utf8ToUtf16LeStringLiteral(tarefa), &idx);
}

// --- Testes --------------------------------------------------------------------------

const t = std.testing;

test "prioridade: o nice e o tempo real dentro do que o RealtimeKit deixa" {
    try t.expectEqual(@as(i32, -11), niceAlvo(-15));
    try t.expectEqual(@as(i32, -11), niceAlvo(-20));
    // Um RealtimeKit mais apertado manda.
    try t.expectEqual(@as(i32, -5), niceAlvo(-5));
    try t.expectEqual(@as(i32, 0), niceAlvo(3));
    try t.expectEqual(@as(u32, 10), rtAlvo(20));
    try t.expectEqual(@as(u32, 10), rtAlvo(99));
    try t.expectEqual(@as(u32, 4), rtAlvo(4));
    try t.expectEqual(@as(u32, 1), rtAlvo(0));
}

test "prioridade: o limite de tempo real que o RealtimeKit exige" {
    const inf = std.math.maxInt(u64);
    // Sem limite (o normal): passa a ser o permitido, nos dois.
    try t.expectEqual(@as(?[2]u64, .{ 200_000, 200_000 }), limiteRt(inf, inf, 200_000));
    // Maior que o permitido: baixa.
    try t.expectEqual(@as(?[2]u64, .{ 200_000, 200_000 }), limiteRt(500_000, 500_000, 200_000));
    // Já dentro (o PipeWire costuma pôr): fica como está.
    try t.expectEqual(@as(?[2]u64, null), limiteRt(200_000, 200_000, 200_000));
    try t.expectEqual(@as(?[2]u64, null), limiteRt(100_000, 150_000, 200_000));
    // O RealtimeKit não disse quanto: não mexe.
    try t.expectEqual(@as(?[2]u64, null), limiteRt(inf, inf, 0));
}
