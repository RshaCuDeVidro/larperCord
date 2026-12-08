//! O portal da tela no D-Bus da sessão (org.freedesktop.portal.ScreenCast): só quando a
//! pessoa clica em "Transmitir", na thread da tela, nunca sozinho. A ordem e as decisões
//! são de core/portal_tela.zig; aqui, escrever cada pedido, esperar o sinal Response de
//! cada um (com a regra de escuta posta antes do pedido sair) e ler os resultados.
//!
//! A sessão do portal precisa ficar aberta enquanto a tela é compartilhada (fechar a
//! conexão fecha a sessão e o nó some): `Sessao` guarda a conexão até `fecha`.
const std = @import("std");
const c = @import("c");
const dbus = @import("dbus.zig");
const fluxo_mod = @import("../core/portal_tela.zig");

const d = &dbus.d;
const Out = dbus.Out;
const In = dbus.In;

/// Esperas: cada pedido simples, e a escolha da tela (a pessoa pode demorar).
const espera_pedido_ms: i64 = 30_000;
const espera_escolha_ms: i64 = 10 * 60_000;

pub const Erro = error{ SemDbus, SemPortal, Cancelou, Falhou, Parou };

pub const Sessao = struct {
    conn: *dbus.Conn,
    caminho: [256]u8 = undefined,
    caminho_len: usize = 0,
    /// O fd do PipeWire (passa para quem abre o vídeo) e o nó escolhido.
    fd: c_int = -1,
    node: u32 = 0,
    w: i32 = 0,
    h: i32 = 0,
    /// O token novo para gravar (vazio: nenhum).
    token: [256]u8 = undefined,
    token_len: usize = 0,

    pub fn tokenSlice(s: *const Sessao) []const u8 {
        return s.token[0..s.token_len];
    }

    /// Fecha a sessão do portal (o compositor tira o aviso de "compartilhando") e a conexão.
    pub fn fecha(s: *Sessao) void {
        if (s.caminho_len > 0) {
            var pb: [257]u8 = undefined;
            const p = std.fmt.bufPrintSentinel(&pb, "{s}", .{s.caminho[0..s.caminho_len]}, 0) catch "";
            if (p.len > 0) if (d.dbus_message_new_method_call(fluxo_mod.destino, p.ptr, "org.freedesktop.portal.Session", "Close")) |m| {
                _ = d.dbus_connection_send(s.conn, m, null);
                d.dbus_connection_flush(s.conn);
                d.dbus_message_unref(m);
            };
        }
        if (s.fd >= 0) _ = std.c.close(s.fd);
        s.fd = -1;
        d.dbus_connection_close(s.conn);
        d.dbus_connection_unref(s.conn);
    }
};

fn chamaBloqueando(conn: *dbus.Conn, m: *dbus.Msg, ms: c_int) ?*dbus.Msg {
    var err: dbus.Err = undefined;
    d.dbus_error_init(&err);
    defer d.dbus_error_free(&err);
    return d.dbus_connection_send_with_reply_and_block(conn, m, ms, &err);
}

/// Uma propriedade u32 da interface do portal (0: não tem).
fn propriedade(conn: *dbus.Conn, nome: [*:0]const u8) u32 {
    const m = d.dbus_message_new_method_call(fluxo_mod.destino, fluxo_mod.objeto, "org.freedesktop.DBus.Properties", "Get") orelse return 0;
    defer d.dbus_message_unref(m);
    var o: Out = .{};
    d.dbus_message_iter_init_append(m, &o.it);
    o.str(fluxo_mod.interface);
    o.str(nome);
    const r = chamaBloqueando(conn, m, 3000) orelse return 0;
    defer d.dbus_message_unref(r);
    if (d.dbus_message_get_type(r) != dbus.msg_method_return) return 0;
    var i: In = .{};
    if (!i.start(r) or i.kind() != 'v') return 0;
    var v: In = .{};
    i.recurse(&v);
    return v.uint() orelse 0;
}

fn entradaStr(dict: *Out, k: [*:0]const u8, v: [*:0]const u8) void {
    var e: Out = .{};
    dict.entry(&e, k);
    e.variantStr(v);
    dict.close(&e);
}

fn entradaU(dict: *Out, k: [*:0]const u8, v: u32) void {
    var e: Out = .{};
    dict.entry(&e, k);
    e.variantUint(v);
    dict.close(&e);
}

fn entradaB(dict: *Out, k: [*:0]const u8, v: bool) void {
    var e: Out = .{};
    dict.entry(&e, k);
    e.variantBool(v);
    dict.close(&e);
}

fn z(buf: []u8, s: []const u8) ?[*:0]const u8 {
    const r = std.fmt.bufPrintSentinel(buf, "{s}", .{s}, 0) catch return null;
    return r.ptr;
}

/// O que veio no Response (os textos copiados para cá).
const Lido = struct {
    codigo: u32 = 2,
    sessao: [256]u8 = undefined,
    sessao_len: ?usize = null,
    token: [256]u8 = undefined,
    token_len: ?usize = null,
    streams: [4]fluxo_mod.Stream = undefined,
    n: usize = 0,

    fn resposta(l: *const Lido) fluxo_mod.Resposta {
        return .{
            .codigo = l.codigo,
            .session_handle = if (l.sessao_len) |n| l.sessao[0..n] else null,
            .streams = l.streams[0..l.n],
            .restore_token = if (l.token_len) |n| l.token[0..n] else null,
        };
    }
};

fn copia(buf: []u8, s: []const u8) ?usize {
    if (s.len > buf.len) return null;
    @memcpy(buf[0..s.len], s);
    return s.len;
}

/// Um par (ii) dentro de uma variante.
fn par(v: *In) [2]i32 {
    var s: In = .{};
    v.recurse(&s);
    const a = s.int() orelse 0;
    s.next();
    return .{ a, s.int() orelse 0 };
}

/// Os streams do Start: a(ua{sv}).
fn leStreams(arr: *In, l: *Lido) void {
    var it: In = .{};
    arr.recurse(&it);
    while (it.kind() == 'r' and l.n < l.streams.len) : (it.next()) {
        var st: In = .{};
        it.recurse(&st);
        const node = st.uint() orelse continue;
        var s: fluxo_mod.Stream = .{ .node = node };
        st.next();
        if (st.kind() == 'a') {
            var props: In = .{};
            st.recurse(&props);
            while (props.kind() == 'e') : (props.next()) {
                var e: In = .{};
                props.recurse(&e);
                const k = e.str() orelse continue;
                e.next();
                if (e.kind() != 'v') continue;
                var v: In = .{};
                e.recurse(&v);
                if (std.mem.eql(u8, k, "size") and v.kind() == 'r') {
                    const p = par(&v);
                    s.w = p[0];
                    s.h = p[1];
                }
            }
        }
        l.streams[l.n] = s;
        l.n += 1;
    }
}

/// Lê um Request.Response: u código, a{sv} resultados.
fn leResposta(m: *dbus.Msg, l: *Lido) void {
    var i: In = .{};
    if (!i.start(m)) return;
    l.codigo = i.uint() orelse 2;
    i.next();
    if (i.kind() != 'a') return;
    var dict: In = .{};
    i.recurse(&dict);
    while (dict.kind() == 'e') : (dict.next()) {
        var e: In = .{};
        dict.recurse(&e);
        const k = e.str() orelse continue;
        e.next();
        if (e.kind() != 'v') continue;
        var v: In = .{};
        e.recurse(&v);
        if (std.mem.eql(u8, k, "session_handle")) {
            if (v.str()) |s| l.sessao_len = copia(&l.sessao, s);
        } else if (std.mem.eql(u8, k, "restore_token")) {
            if (v.str()) |s| l.token_len = copia(&l.token, s);
        } else if (std.mem.eql(u8, k, "streams") and v.kind() == 'a') {
            leStreams(&v, l);
        }
    }
}

/// Espera o Response no caminho `caminho` (ou a pessoa parar, ou o tempo acabar).
fn esperaResposta(conn: *dbus.Conn, caminho: []const u8, ms: i64, parar: *const std.atomic.Value(bool), l: *Lido) Erro!void {
    const ate: i64 = @as(i64, @intCast(c.SDL_GetTicks())) + ms;
    while (@as(i64, @intCast(c.SDL_GetTicks())) < ate) {
        if (parar.load(.acquire)) return error.Parou;
        if (d.dbus_connection_read_write(conn, 100) == 0) return error.Falhou;
        while (d.dbus_connection_pop_message(conn)) |m| {
            defer d.dbus_message_unref(m);
            if (d.dbus_message_get_type(m) != dbus.msg_signal) continue;
            const membro = dbus.span(d.dbus_message_get_member(m)) orelse continue;
            const p = dbus.span(d.dbus_message_get_path(m)) orelse continue;
            if (!std.mem.eql(u8, membro, "Response") or !std.mem.eql(u8, p, caminho)) continue;
            leResposta(m, l);
            return;
        }
    }
    return error.Falhou;
}

fn escuta(conn: *dbus.Conn, caminho: []const u8) void {
    var b: [400]u8 = undefined;
    const regra = std.fmt.bufPrintSentinel(&b, "type='signal',interface='org.freedesktop.portal.Request',member='Response',path='{s}'", .{caminho}, 0) catch return;
    var err: dbus.Err = undefined;
    d.dbus_error_init(&err);
    defer d.dbus_error_free(&err);
    d.dbus_bus_add_match(conn, regra.ptr, &err);
}

fn novoPedido(membro: [*:0]const u8) ?*dbus.Msg {
    return d.dbus_message_new_method_call(fluxo_mod.destino, fluxo_mod.objeto, fluxo_mod.interface, membro);
}

/// Abre o portal, mostra a escolha do sistema e devolve a sessão com o fd e o nó. Para
/// quando `parar` liga (a pessoa desistiu pelo app).
pub fn escolhe(token_salvo: []const u8, parar: *const std.atomic.Value(bool), cursor: bool) Erro!Sessao {
    if (!dbus.load()) return error.SemDbus;
    var err: dbus.Err = undefined;
    d.dbus_error_init(&err);
    const conn = d.dbus_bus_get_private(dbus.bus_session, &err) orelse {
        d.dbus_error_free(&err);
        return error.SemDbus;
    };
    d.dbus_error_free(&err);
    d.dbus_connection_set_exit_on_disconnect(conn, 0);
    var s: Sessao = .{ .conn = conn };
    errdefer s.fecha();
    const unico = dbus.span(d.dbus_bus_get_unique_name(conn)) orelse return error.SemDbus;
    const versao = propriedade(conn, "version");
    if (versao == 0) return error.SemPortal;
    var f = fluxo_mod.Fluxo.init(.{
        .versao = versao,
        .tipos = propriedade(conn, "AvailableSourceTypes"),
        .cursores = propriedade(conn, "AvailableCursorModes"),
    }, token_salvo);
    f.sem_cursor = !cursor;
    var cb: [256]u8 = undefined;
    var zb: [512]u8 = undefined;
    while (true) {
        const pedido = f.proximo();
        switch (pedido) {
            .nada => break,
            .create_session => |p| {
                const caminho = fluxo_mod.caminhoPedido(&cb, unico, p.handle_token) orelse return error.Falhou;
                escuta(conn, caminho);
                const m = novoPedido("CreateSession") orelse return error.Falhou;
                defer d.dbus_message_unref(m);
                var o: Out = .{};
                d.dbus_message_iter_init_append(m, &o.it);
                var dict: Out = .{};
                o.open(&dict, 'a', "{sv}");
                entradaStr(&dict, "handle_token", z(&zb, p.handle_token) orelse return error.Falhou);
                entradaStr(&dict, "session_handle_token", z(zb[256..], p.session_token) orelse return error.Falhou);
                o.close(&dict);
                const r = chamaBloqueando(conn, m, 5000) orelse return error.SemPortal;
                d.dbus_message_unref(r);
                var l: Lido = .{};
                try esperaResposta(conn, caminho, espera_pedido_ms, parar, &l);
                f.resposta(l.resposta());
                if (f.etapa == .escolher) s.caminho_len = copia(&s.caminho, f.sessaoSlice()) orelse 0;
            },
            .select_sources => |p| {
                const caminho = fluxo_mod.caminhoPedido(&cb, unico, p.handle_token) orelse return error.Falhou;
                escuta(conn, caminho);
                const m = novoPedido("SelectSources") orelse return error.Falhou;
                defer d.dbus_message_unref(m);
                var o: Out = .{};
                d.dbus_message_iter_init_append(m, &o.it);
                var sb: [257]u8 = undefined;
                o.objPath(z(&sb, p.session) orelse return error.Falhou);
                var dict: Out = .{};
                o.open(&dict, 'a', "{sv}");
                entradaStr(&dict, "handle_token", z(&zb, p.handle_token) orelse return error.Falhou);
                entradaU(&dict, "types", p.tipos);
                entradaB(&dict, "multiple", false);
                if (p.cursor) |cm| entradaU(&dict, "cursor_mode", cm);
                if (p.persist) |pm| entradaU(&dict, "persist_mode", pm);
                if (p.restore_token) |tk| entradaStr(&dict, "restore_token", z(zb[256..], tk) orelse return error.Falhou);
                o.close(&dict);
                const r = chamaBloqueando(conn, m, 5000) orelse return error.Falhou;
                d.dbus_message_unref(r);
                var l: Lido = .{};
                try esperaResposta(conn, caminho, espera_pedido_ms, parar, &l);
                f.resposta(l.resposta());
            },
            .start => |p| {
                const caminho = fluxo_mod.caminhoPedido(&cb, unico, p.handle_token) orelse return error.Falhou;
                escuta(conn, caminho);
                const m = novoPedido("Start") orelse return error.Falhou;
                defer d.dbus_message_unref(m);
                var o: Out = .{};
                d.dbus_message_iter_init_append(m, &o.it);
                var sb: [257]u8 = undefined;
                o.objPath(z(&sb, p.session) orelse return error.Falhou);
                o.str("");
                var dict: Out = .{};
                o.open(&dict, 'a', "{sv}");
                entradaStr(&dict, "handle_token", z(&zb, p.handle_token) orelse return error.Falhou);
                o.close(&dict);
                const r = chamaBloqueando(conn, m, 5000) orelse return error.Falhou;
                d.dbus_message_unref(r);
                var l: Lido = .{};
                // A escolha do sistema está na tela: a pessoa decide.
                try esperaResposta(conn, caminho, espera_escolha_ms, parar, &l);
                f.resposta(l.resposta());
            },
            .open_remote => |p| {
                const m = novoPedido("OpenPipeWireRemote") orelse return error.Falhou;
                defer d.dbus_message_unref(m);
                var o: Out = .{};
                d.dbus_message_iter_init_append(m, &o.it);
                var sb: [257]u8 = undefined;
                o.objPath(z(&sb, p.session) orelse return error.Falhou);
                var dict: Out = .{};
                o.open(&dict, 'a', "{sv}");
                o.close(&dict);
                const r = chamaBloqueando(conn, m, 5000);
                var fd: ?c_int = null;
                if (r) |rr| {
                    defer d.dbus_message_unref(rr);
                    var i: In = .{};
                    if (d.dbus_message_get_type(rr) == dbus.msg_method_return and i.start(rr)) fd = i.fd();
                }
                f.remoto(fd != null and fd.? >= 0);
                if (fd) |x| if (x >= 0) {
                    s.fd = x;
                };
            },
        }
        if (f.acabou()) break;
    }
    switch (f.etapa) {
        .pronta => {},
        .cancelada => return error.Cancelou,
        else => return error.Falhou,
    }
    s.node = f.stream.node;
    s.w = f.stream.w;
    s.h = f.stream.h;
    s.token_len = copia(&s.token, f.tokenNovo()) orelse 0;
    return s;
}
