//! Há quanto tempo ninguém mexe no computador, em qualquer janela, para o "ausente"
//! sozinho (app_ausente.zig): quem joga ou escreve em outro programa não está ausente.
//!  - Windows: GetLastInputInfo (o último toque da sessão), de graça;
//!  - Linux no GNOME: o IdleMonitor do Mutter pelo D-Bus, numa conexão própria, só
//!    quando o app em si já passou do tempo (uma pergunta por minuto, no máximo);
//!  - os outros (KDE, wlroots…) não dizem: null, e vale só o que acontece na janela do app.
const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const sys = @import("sys.zig");
const dbus = @import("dbus.zig");

/// ms sem ninguém mexer em nada, ou null se o sistema não diz.
pub fn idleMs() ?u64 {
    if (comptime sys.windows) return winIdle();
    if (comptime builtin.os.tag != .linux) return null;
    return gnomeIdle();
}

fn winIdle() ?u64 {
    var li: c.LASTINPUTINFO = .{ .cbSize = @sizeOf(c.LASTINPUTINFO), .dwTime = 0 };
    if (c.GetLastInputInfo(&li) == 0) return null;
    // Os dois contam em ms desde que o Windows ligou, e dão a volta juntos em 49 dias.
    return @as(u32, @intCast(c.GetTickCount())) -% @as(u32, @intCast(li.dwTime));
}

/// A conexão com o barramento da sessão (aberta na primeira pergunta).
var conn: ?*dbus.Conn = null;
/// O GNOME não respondeu (outro ambiente, ou sem D-Bus): não pergunta mais.
var unsupported = false;

fn gnomeIdle() ?u64 {
    if (comptime builtin.os.tag != .linux) return null;
    if (unsupported) return null;
    // (A libdbus abre uma vez só, para todas as threads.)
    if (!dbus.load()) return null;
    const d = &dbus.d;
    const cn = conn orelse blk: {
        var err: dbus.Err = undefined;
        d.dbus_error_init(&err);
        defer d.dbus_error_free(&err);
        const x = d.dbus_bus_get_private(dbus.bus_session, &err) orelse {
            unsupported = true;
            return null;
        };
        d.dbus_connection_set_exit_on_disconnect(x, 0);
        conn = x;
        break :blk x;
    };
    const msg = d.dbus_message_new_method_call("org.gnome.Mutter.IdleMonitor", "/org/gnome/Mutter/IdleMonitor/Core", "org.gnome.Mutter.IdleMonitor", "GetIdletime") orelse return null;
    defer d.dbus_message_unref(msg);
    var err: dbus.Err = undefined;
    d.dbus_error_init(&err);
    defer d.dbus_error_free(&err);
    // Curto: é a thread da interface, e o Mutter responde na hora quando existe.
    const reply = d.dbus_connection_send_with_reply_and_block(cn, msg, 200, &err) orelse {
        // Só demorou: pergunta de novo no próximo minuto. Sem o serviço (outro
        // ambiente) ou sem a sessão: fecha e não pergunta mais.
        const why = dbus.span(err.name) orelse "";
        if (std.mem.endsWith(u8, why, ".NoReply") or std.mem.endsWith(u8, why, ".Timeout")) return null;
        unsupported = true;
        d.dbus_connection_close(cn);
        d.dbus_connection_unref(cn);
        conn = null;
        return null;
    };
    defer d.dbus_message_unref(reply);
    var it: dbus.In = .{};
    if (!it.start(reply) or it.kind() != 't') return null;
    var v: u64 = 0;
    d.dbus_message_iter_get_basic(&it.it, @ptrCast(&v));
    return v;
}
