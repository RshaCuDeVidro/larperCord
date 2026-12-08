//! O portal de captura de tela do Linux (org.freedesktop.portal.ScreenCast), sem D-Bus
//! (testável): a ordem dos pedidos e o que cada resposta decide. Quem fala com o D-Bus é
//! platform/portal_tela.zig, que traduz cada resposta para `Resposta` e faz o pedido que
//! `proximo` disser.
//!
//! O caminho: CreateSession → SelectSources (monitor e janela, o cursor desenhado na
//! imagem quando o portal deixa, e da versão 4 em diante "lembrar a escolha" com o token
//! da última vez) → Start (é aqui que o portal mostra a escolha da tela, do próprio
//! sistema; a pessoa pode cancelar) → OpenPipeWireRemote (o fd do PipeWire só com a tela
//! escolhida). Cada pedido que tem resposta volta num sinal Request.Response no caminho
//! que o nosso token decide (`caminhoPedido`), com o código (0 deu, 1 cancelou, 2 erro) e
//! os resultados.
const std = @import("std");

pub const destino = "org.freedesktop.portal.Desktop";
pub const objeto = "/org/freedesktop/portal/desktop";
pub const interface = "org.freedesktop.portal.ScreenCast";

/// SourceType e CursorMode do portal.
pub const tipo_monitor: u32 = 1;
pub const tipo_janela: u32 = 2;
pub const cursor_escondido: u32 = 1;
pub const cursor_na_imagem: u32 = 2;
pub const cursor_metadado: u32 = 4;
/// persist_mode 2: até a pessoa revogar.
pub const lembrar_sempre: u32 = 2;

pub const Etapa = enum { criar_sessao, escolher, iniciar, abrir_remoto, pronta, cancelada, falhou };

/// O que o portal diz de si (as propriedades da interface; 0 quando não diz).
pub const Info = struct {
    versao: u32 = 1,
    tipos: u32 = 0,
    cursores: u32 = 0,
};

pub const Stream = struct { node: u32, w: i32 = 0, h: i32 = 0 };

/// Um sinal Request.Response, já lido. Os textos valem até a próxima chamada.
pub const Resposta = struct {
    codigo: u32,
    session_handle: ?[]const u8 = null,
    streams: []const Stream = &.{},
    restore_token: ?[]const u8 = null,
};

pub const Pedido = union(enum) {
    create_session: struct { handle_token: []const u8, session_token: []const u8 },
    select_sources: struct {
        session: []const u8,
        handle_token: []const u8,
        tipos: u32,
        /// null: não manda (portal antigo, ou nenhum que sirva).
        cursor: ?u32,
        persist: ?u32,
        restore_token: ?[]const u8,
    },
    start: struct { session: []const u8, handle_token: []const u8 },
    open_remote: struct { session: []const u8 },
    /// Nada a pedir (esperando, pronto ou acabou).
    nada,
};

fn guarda(buf: []u8, len: *usize, s: []const u8) bool {
    if (s.len > buf.len) return false;
    @memcpy(buf[0..s.len], s);
    len.* = s.len;
    return true;
}

pub const Fluxo = struct {
    etapa: Etapa = .criar_sessao,
    info: Info,
    /// Esperando a resposta do pedido de agora (o pedido já saiu).
    esperando: bool = false,
    /// A pessoa desligou o cursor na imagem: pede o cursor escondido (se o portal tem).
    sem_cursor: bool = false,
    /// O número de cada token (`larper_tela_N`), para nunca repetir um caminho.
    n: u32 = 0,
    token_buf: [32]u8 = undefined,
    token_len: usize = 0,
    sessao: [256]u8 = undefined,
    sessao_len: usize = 0,
    /// O token da escolha da última vez (vazio: nenhum).
    salvo: [256]u8 = undefined,
    salvo_len: usize = 0,
    /// O token novo que o portal deu (para gravar; vazio: nenhum).
    novo: [256]u8 = undefined,
    novo_len: usize = 0,
    stream: Stream = .{ .node = 0 },

    pub fn init(info: Info, token_salvo: []const u8) Fluxo {
        var f: Fluxo = .{ .info = info };
        if (!guarda(&f.salvo, &f.salvo_len, token_salvo)) f.salvo_len = 0;
        return f;
    }

    pub fn sessaoSlice(f: *const Fluxo) []const u8 {
        return f.sessao[0..f.sessao_len];
    }

    pub fn tokenNovo(f: *const Fluxo) []const u8 {
        return f.novo[0..f.novo_len];
    }

    pub fn tokenPedido(f: *const Fluxo) []const u8 {
        return f.token_buf[0..f.token_len];
    }

    fn novoToken(f: *Fluxo) []const u8 {
        f.n += 1;
        const s = std.fmt.bufPrint(&f.token_buf, "larper_tela_{d}", .{f.n}) catch "larper_tela";
        f.token_len = s.len;
        return f.token_buf[0..f.token_len];
    }

    /// Os tipos de fonte que pedimos: monitor e janela, os que o portal oferece.
    fn tipos(f: *const Fluxo) u32 {
        const quer = tipo_monitor | tipo_janela;
        if (f.info.tipos == 0) return tipo_monitor;
        const tp = f.info.tipos & quer;
        return if (tp == 0) tipo_monitor else tp;
    }

    /// O cursor: desenhado na imagem; sem isso, escondido (o metadado pediria desenhar
    /// aqui). Portal sem a propriedade (versão 1): não manda.
    fn cursor(f: *const Fluxo) ?u32 {
        if (f.info.cursores == 0) return null;
        if (f.sem_cursor and f.info.cursores & cursor_escondido != 0) return cursor_escondido;
        if (f.info.cursores & cursor_na_imagem != 0) return cursor_na_imagem;
        if (f.info.cursores & cursor_escondido != 0) return cursor_escondido;
        return null;
    }

    /// O próximo pedido (cada um uma vez: depois espera a resposta).
    pub fn proximo(f: *Fluxo) Pedido {
        if (f.esperando) return .nada;
        switch (f.etapa) {
            .criar_sessao => {
                f.esperando = true;
                return .{ .create_session = .{ .handle_token = f.novoToken(), .session_token = "larper_sessao" } };
            },
            .escolher => {
                f.esperando = true;
                const lembra = f.info.versao >= 4;
                return .{ .select_sources = .{
                    .session = f.sessaoSlice(),
                    .handle_token = f.novoToken(),
                    .tipos = f.tipos(),
                    .cursor = f.cursor(),
                    .persist = if (lembra) lembrar_sempre else null,
                    .restore_token = if (lembra and f.salvo_len > 0) f.salvo[0..f.salvo_len] else null,
                } };
            },
            .iniciar => {
                f.esperando = true;
                return .{ .start = .{ .session = f.sessaoSlice(), .handle_token = f.novoToken() } };
            },
            .abrir_remoto => {
                f.esperando = true;
                return .{ .open_remote = .{ .session = f.sessaoSlice() } };
            },
            .pronta, .cancelada, .falhou => return .nada,
        }
    }

    /// O Request.Response do pedido de agora.
    pub fn resposta(f: *Fluxo, r: Resposta) void {
        if (!f.esperando) return;
        f.esperando = false;
        if (r.codigo == 1) {
            f.etapa = .cancelada;
            return;
        }
        if (r.codigo != 0) {
            f.etapa = .falhou;
            return;
        }
        switch (f.etapa) {
            .criar_sessao => {
                const s = r.session_handle orelse return f.falha();
                if (s.len == 0 or !guarda(&f.sessao, &f.sessao_len, s)) return f.falha();
                f.etapa = .escolher;
            },
            .escolher => f.etapa = .iniciar,
            .iniciar => {
                // Uma tela só (não pedimos várias): a primeira.
                if (r.streams.len == 0 or r.streams[0].node == 0) return f.falha();
                f.stream = r.streams[0];
                if (r.restore_token) |tk| {
                    if (!guarda(&f.novo, &f.novo_len, tk)) f.novo_len = 0;
                }
                f.etapa = .abrir_remoto;
            },
            else => {},
        }
    }

    /// A resposta do OpenPipeWireRemote (direta, sem Request): veio um fd?
    pub fn remoto(f: *Fluxo, ok: bool) void {
        if (f.etapa != .abrir_remoto) return;
        f.esperando = false;
        f.etapa = if (ok) .pronta else .falhou;
    }

    /// Um pedido que nem saiu, ou a conexão caiu.
    pub fn falha(f: *Fluxo) void {
        f.esperando = false;
        f.etapa = .falhou;
    }

    pub fn acabou(f: *const Fluxo) bool {
        return f.etapa == .pronta or f.etapa == .cancelada or f.etapa == .falhou;
    }
};

/// O caminho do Request de um pedido: o nome único da nossa conexão sem o ':' e com '_'
/// no lugar dos '.', e o nosso token (assim o sinal pode ser esperado antes do pedido sair,
/// sem perder uma resposta rápida).
pub fn caminhoPedido(buf: []u8, nome_unico: []const u8, token: []const u8) ?[]const u8 {
    var w: std.Io.Writer = .fixed(buf);
    w.writeAll("/org/freedesktop/portal/desktop/request/") catch return null;
    for (nome_unico) |ch| {
        if (ch == ':') continue;
        w.writeByte(if (ch == '.') '_' else ch) catch return null;
    }
    w.writeByte('/') catch return null;
    w.writeAll(token) catch return null;
    return w.buffered();
}

// --- Testes --------------------------------------------------------------------------

const t = std.testing;

test "portal da tela: da sessão ao nó do PipeWire, com o token de lembrar" {
    var f = Fluxo.init(.{ .versao = 5, .tipos = 3, .cursores = 7 }, "");
    const p1 = f.proximo();
    try t.expectEqualStrings("larper_tela_1", p1.create_session.handle_token);
    // Esperando: nada sai de novo.
    try t.expect(f.proximo() == .nada);
    f.resposta(.{ .codigo = 0, .session_handle = "/org/freedesktop/portal/desktop/session/1_42/larper_sessao" });
    const p2 = f.proximo();
    const sel = p2.select_sources;
    try t.expectEqualStrings("/org/freedesktop/portal/desktop/session/1_42/larper_sessao", sel.session);
    try t.expectEqual(@as(u32, 3), sel.tipos);
    try t.expectEqual(@as(?u32, cursor_na_imagem), sel.cursor);
    try t.expectEqual(@as(?u32, lembrar_sempre), sel.persist);
    try t.expect(sel.restore_token == null);
    try t.expectEqualStrings("larper_tela_2", sel.handle_token);
    f.resposta(.{ .codigo = 0 });
    try t.expect(f.proximo() == .start);
    const streams = [_]Stream{.{ .node = 77, .w = 2560, .h = 1440 }};
    f.resposta(.{ .codigo = 0, .streams = &streams, .restore_token = "tk-123" });
    try t.expect(f.proximo() == .open_remote);
    f.remoto(true);
    try t.expectEqual(Etapa.pronta, f.etapa);
    try t.expectEqual(@as(u32, 77), f.stream.node);
    try t.expectEqualStrings("tk-123", f.tokenNovo());
    try t.expect(f.proximo() == .nada and f.acabou());
}

test "portal da tela: sem o cursor na imagem, pede o escondido (se o portal tem)" {
    var f = Fluxo.init(.{ .versao = 5, .tipos = 3, .cursores = 7 }, "");
    f.sem_cursor = true;
    _ = f.proximo();
    f.resposta(.{ .codigo = 0, .session_handle = "/s" });
    try t.expectEqual(@as(?u32, cursor_escondido), f.proximo().select_sources.cursor);
    // O portal que só desenha o cursor na imagem: fica assim.
    var g = Fluxo.init(.{ .versao = 5, .tipos = 3, .cursores = cursor_na_imagem }, "");
    g.sem_cursor = true;
    _ = g.proximo();
    g.resposta(.{ .codigo = 0, .session_handle = "/s" });
    try t.expectEqual(@as(?u32, cursor_na_imagem), g.proximo().select_sources.cursor);
}

test "portal da tela: cancelar, portal antigo, token salvo e respostas ruins" {
    // A pessoa fechou a escolha do sistema.
    var a = Fluxo.init(.{ .versao = 4, .tipos = 1, .cursores = 1 }, "salvo");
    _ = a.proximo();
    a.resposta(.{ .codigo = 0, .session_handle = "/s" });
    const sel = a.proximo().select_sources;
    try t.expectEqualStrings("salvo", sel.restore_token.?);
    try t.expectEqual(@as(u32, 1), sel.tipos);
    try t.expectEqual(@as(?u32, cursor_escondido), sel.cursor);
    a.resposta(.{ .codigo = 0 });
    _ = a.proximo();
    a.resposta(.{ .codigo = 1 });
    try t.expectEqual(Etapa.cancelada, a.etapa);
    // Versão 3: sem lembrar, sem token (nem o salvo); sem a lista de cursores: não manda.
    var b = Fluxo.init(.{ .versao = 3 }, "salvo");
    _ = b.proximo();
    b.resposta(.{ .codigo = 0, .session_handle = "/s" });
    const sb = b.proximo().select_sources;
    try t.expect(sb.persist == null and sb.restore_token == null and sb.cursor == null);
    try t.expectEqual(tipo_monitor, sb.tipos);
    // Sem sessão na resposta, ou o Start sem tela: falhou.
    var c = Fluxo.init(.{}, "");
    _ = c.proximo();
    c.resposta(.{ .codigo = 0 });
    try t.expectEqual(Etapa.falhou, c.etapa);
    var d = Fluxo.init(.{ .versao = 5 }, "");
    _ = d.proximo();
    d.resposta(.{ .codigo = 0, .session_handle = "/s" });
    _ = d.proximo();
    d.resposta(.{ .codigo = 0 });
    _ = d.proximo();
    d.resposta(.{ .codigo = 0 });
    try t.expectEqual(Etapa.falhou, d.etapa);
    // Erro do portal (2) e o remoto sem fd.
    var e = Fluxo.init(.{}, "");
    _ = e.proximo();
    e.resposta(.{ .codigo = 2 });
    try t.expectEqual(Etapa.falhou, e.etapa);
    var g = Fluxo.init(.{}, "");
    _ = g.proximo();
    g.resposta(.{ .codigo = 0, .session_handle = "/s" });
    _ = g.proximo();
    g.resposta(.{ .codigo = 0 });
    _ = g.proximo();
    g.resposta(.{ .codigo = 0, .streams = &.{.{ .node = 5 }} });
    _ = g.proximo();
    g.remoto(false);
    try t.expectEqual(Etapa.falhou, g.etapa);
    // Uma resposta sem pedido esperando é ignorada.
    var h = Fluxo.init(.{}, "");
    h.resposta(.{ .codigo = 0, .session_handle = "/s" });
    try t.expectEqual(Etapa.criar_sessao, h.etapa);
}

test "portal da tela: o caminho do pedido" {
    var b: [160]u8 = undefined;
    try t.expectEqualStrings("/org/freedesktop/portal/desktop/request/1_42/larper_tela_3", caminhoPedido(&b, ":1.42", "larper_tela_3").?);
    var pouco: [10]u8 = undefined;
    try t.expect(caminhoPedido(&pouco, ":1.42", "x") == null);
}
