//! O sistema pede menos movimento? (Configurações → Animações → "Seguir o sistema".)
//!  - Linux no GNOME: `org.gnome.desktop.interface enable-animations` pelo portal de
//!    configurações (org.freedesktop.portal.Settings), com a libdbus de platform/dbus.zig;
//!  - Linux no KDE: `AnimationDurationFactor=0` na seção [KDE] do kdeglobals;
//!  - Windows: SystemParametersInfo(SPI_GETCLIENTAREAANIMATION).
//! Só pergunta com a opção ligada: ao abrir o app, ao ligar a opção e quando a janela volta
//! ao foco (quem mudou no sistema volta para o app). No Linux a pergunta vai numa thread
//! curta, que acorda o app com a resposta; nada fica rodando entre uma e outra.
const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const sys = @import("sys.zig");
const dbus = @import("dbus.zig");

/// A última resposta: o sistema pede menos movimento.
var reduced: std.atomic.Value(bool) = .init(false);
/// Uma pergunta está andando (não começa outra junto).
var busy: std.atomic.Value(bool) = .init(false);

pub fn systemReduced() bool {
    return reduced.load(.acquire);
}

/// Pergunta de novo. `wake`: chamada (de outra thread) quando a resposta chega.
pub fn refresh(wake: *const fn () void) void {
    if (comptime sys.windows) {
        reduced.store(winReduced(), .release);
        return;
    }
    if (comptime builtin.os.tag != .linux) return;
    if (busy.swap(true, .acq_rel)) return;
    const t = std.Thread.spawn(.{}, run, .{wake}) catch {
        busy.store(false, .release);
        return;
    };
    t.detach();
}

fn run(wake: *const fn () void) void {
    defer busy.store(false, .release);
    const before = reduced.load(.acquire);
    const now = linuxReduced();
    reduced.store(now, .release);
    if (now != before) wake();
}

fn linuxReduced() bool {
    if (kdeFile()) |r| if (r) return true;
    return gnomeAnimationsOff() orelse false;
}

// --- KDE ---------------------------------------------------------------------------

fn kdeFile() ?bool {
    var hb: [512]u8 = undefined;
    const base = sys.configHome(&hb) orelse return null;
    var pb: [600]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&pb, "{s}/kdeglobals", .{base}, 0) catch return null;
    var size: usize = 0;
    const data = c.SDL_LoadFile(path.ptr, &size) orelse return null;
    defer c.SDL_free(data);
    return kdeReduced(@as([*]const u8, @ptrCast(data))[0..@min(size, 256 * 1024)]);
}

/// O kdeglobals pede as animações desligadas? (`AnimationDurationFactor=0` em [KDE].)
/// null: o arquivo não diz.
pub fn kdeReduced(text: []const u8) ?bool {
    var section: []const u8 = "";
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            section = std.mem.trim(u8, line, "[]");
            continue;
        }
        if (!std.mem.eql(u8, section, "KDE")) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        // (A chave pode vir com o idioma ou com [$e], que não mudam o número.)
        const key = std.mem.trim(u8, line[0..eq], " \t");
        if (!std.mem.startsWith(u8, key, "AnimationDurationFactor")) continue;
        const v = std.fmt.parseFloat(f32, std.mem.trim(u8, line[eq + 1 ..], " \t")) catch return null;
        return v <= 0;
    }
    return null;
}

// --- GNOME (portal) ------------------------------------------------------------------

/// `enable-animations` falso. null: sem portal, sem a chave ou sem resposta.
fn gnomeAnimationsOff() ?bool {
    if (comptime builtin.os.tag != .linux) return null;
    if (!dbus.load()) return null;
    const d = &dbus.d;
    var err: dbus.Err = undefined;
    d.dbus_error_init(&err);
    defer d.dbus_error_free(&err);
    const cn = d.dbus_bus_get_private(dbus.bus_session, &err) orelse return null;
    d.dbus_connection_set_exit_on_disconnect(cn, 0);
    defer {
        d.dbus_connection_close(cn);
        d.dbus_connection_unref(cn);
    }
    // ReadOne (versão 2 do portal) e, num portal antigo, Read (o valor numa variante a mais).
    for ([_][*:0]const u8{ "ReadOne", "Read" }) |method| {
        if (portalBool(cn, method)) |on| return !on;
    }
    return null;
}

fn portalBool(cn: *dbus.Conn, method: [*:0]const u8) ?bool {
    const d = &dbus.d;
    const msg = d.dbus_message_new_method_call("org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop", "org.freedesktop.portal.Settings", method) orelse return null;
    defer d.dbus_message_unref(msg);
    var out: dbus.Out = .{};
    d.dbus_message_iter_init_append(msg, &out.it);
    out.str("org.gnome.desktop.interface");
    out.str("enable-animations");
    var err: dbus.Err = undefined;
    d.dbus_error_init(&err);
    defer d.dbus_error_free(&err);
    const reply = d.dbus_connection_send_with_reply_and_block(cn, msg, 1500, &err) orelse return null;
    defer d.dbus_message_unref(reply);
    var it: dbus.In = .{};
    if (!it.start(reply)) return null;
    // Uma ou duas variantes em volta do booleano.
    var cur = it;
    var depth: u8 = 0;
    while (cur.kind() == 'v' and depth < 3) : (depth += 1) {
        var sub: dbus.In = .{};
        cur.recurse(&sub);
        cur = sub;
    }
    if (cur.kind() != 'b') return null;
    var v: u32 = 0;
    d.dbus_message_iter_get_basic(&cur.it, @ptrCast(&v));
    return v != 0;
}

// --- Windows -------------------------------------------------------------------------

extern "user32" fn SystemParametersInfoW(action: u32, param: u32, pv: ?*anyopaque, win_ini: u32) callconv(.winapi) i32;
const SPI_GETCLIENTAREAANIMATION: u32 = 0x1042;

fn winReduced() bool {
    if (comptime !sys.windows) return false;
    var on: i32 = 1;
    if (SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &on, 0) == 0) return false;
    return on == 0;
}

test "animacoes: o kdeglobals com as animações desligadas" {
    try std.testing.expectEqual(@as(?bool, true), kdeReduced("[General]\nfoo=1\n\n[KDE]\nAnimationDurationFactor=0\n"));
    try std.testing.expectEqual(@as(?bool, false), kdeReduced("[KDE]\r\nLookAndFeelPackage=org.kde.breeze\r\nAnimationDurationFactor=0.5\r\n"));
    // A mesma chave em outra seção não conta.
    try std.testing.expectEqual(@as(?bool, null), kdeReduced("[Other]\nAnimationDurationFactor=0\n"));
    try std.testing.expectEqual(@as(?bool, null), kdeReduced(""));
    try std.testing.expectEqual(@as(?bool, null), kdeReduced("[KDE]\nAnimationDurationFactor=abc\n"));
    try std.testing.expectEqual(@as(?bool, true), kdeReduced("[KDE]\nAnimationDurationFactor[$e]= 0.0\n"));
}
