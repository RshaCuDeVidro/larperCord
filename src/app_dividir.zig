//! "Enviar em N mensagens" (core/dividir.zig) do lado do app: o primeiro pedaço vai na
//! hora (com os arquivos da bandeja e a resposta); cada um dos outros só depois de o
//! Discord confirmar o anterior e de o modo lento deixar, na ordem. Um pedaço recusado
//! para a fila, e o que não foi volta para a caixa.
//!
//! Sem relógio próprio: o laço do app chama `pump` a cada volta (a confirmação chega
//! pelo gateway e acorda o laço) e acorda em `due()` quando o modo lento tem prazo.
//! Parado, custa uma comparação.
const std = @import("std");
const App = @import("app.zig").App;
const types = @import("core/types.zig");
const envio = @import("core/envio.zig");
const dividir = @import("core/dividir.zig");
const send_limits = @import("ui/composer_limits.zig");
const nowMs = @import("net/fake_gateway.zig").nowMs;
const Id = types.Id;

const ca = std.heap.c_allocator;

const Fila = struct {
    channel: Id,
    parts: [][]u8,
    /// O próximo a sair.
    next: usize,
    opts: envio.SendOpts,
    /// O nonce do último que saiu (a confirmação dele libera o próximo).
    last_nonce: u64,
};

var fila: ?Fila = null;
var due_ms: i64 = std.math.maxInt(i64);

/// Manda `parts` em ordem em `ch` (a fila fica com eles). O primeiro vai agora, com os
/// arquivos da bandeja e respondendo a `reply_to`. false: nem o primeiro saiu (o
/// texto continua com quem chamou; `parts` foi solto).
pub fn start(app: *App, ch: Id, parts: [][]u8, reply_to: Id, opts: envio.SendOpts) bool {
    if (parts.len == 0) {
        dividir.freeParts(ca, parts);
        return false;
    }
    // Uma fila por vez: a anterior que ainda tinha pedaços volta para a caixa antes.
    if (fila != null) stop(app, false);
    if (!app.sendPart(ch, parts[0], reply_to, true, opts)) {
        dividir.freeParts(ca, parts);
        return false;
    }
    if (parts.len == 1) {
        dividir.freeParts(ca, parts);
        return true;
    }
    fila = .{ .channel = ch, .parts = parts, .next = 1, .opts = opts, .last_nonce = app.st.nonce };
    due_ms = std.math.maxInt(i64);
    show(app);
    return true;
}

/// A cada volta do laço: o anterior foi confirmado e o modo lento deixa? O próximo.
pub fn pump(app: *App) void {
    if (fila == null) return;
    const f = &fila.?;
    if (app.store.pendingByNonce(f.channel, f.last_nonce)) |m| {
        if (!m.failed) return;
        app.st.showToast(nowMs(), true, "a parte {d} de {d} não foi enviada; o resto voltou para a caixa", "part {d} of {d} wasn't sent; the rest is back in the box", .{ f.next, f.parts.len });
        return stop(app, true);
    }
    const now = nowMs();
    const b = send_limits.blockForId(&app.store, f.channel, now);
    switch (b.reason) {
        .none => {},
        .slowmode, .rate_limited => {
            due_ms = b.until_ms;
            return;
        },
        // Reconectando: o READY acorda o laço.
        .connecting => return,
        else => {
            var buf: [240]u8 = undefined;
            app.st.showToast(now, true, "{s}", "{s}", .{send_limits.reasonText(&buf, b, now)});
            return stop(app, true);
        },
    }
    due_ms = std.math.maxInt(i64);
    if (!app.sendPart(f.channel, f.parts[f.next], 0, false, f.opts)) return stop(app, true);
    f.last_nonce = app.st.nonce;
    f.next += 1;
    if (f.next >= f.parts.len) stop(app, false) else show(app);
}

/// Quando o laço precisa acordar para `pump` (maxInt: só com evento).
pub fn due() i64 {
    return if (fila != null) due_ms else std.math.maxInt(i64);
}

/// O que a caixa daquela conversa mostra ("Enviando em partes: 2 de 4").
fn show(app: *App) void {
    const f = fila orelse {
        app.st.split_status = null;
        return;
    };
    app.st.split_status = .{ .channel = f.channel, .sent = @intCast(@min(f.next, 9999)), .total = @intCast(@min(f.parts.len, 9999)) };
}

/// Para a fila. `back`: o que não saiu volta para a caixa (se ela estiver vazia e na
/// mesma conversa; senão fica como rascunho daquele canal).
fn stop(app: *App, back: bool) void {
    const f = fila orelse return;
    fila = null;
    due_ms = std.math.maxInt(i64);
    app.st.split_status = null;
    defer dividir.freeParts(ca, f.parts);
    if (!back or f.next >= f.parts.len) return;
    var rest: std.ArrayList(u8) = .empty;
    defer rest.deinit(ca);
    for (f.parts[f.next..], 0..) |p, i| {
        if (i > 0) rest.appendSlice(ca, "\n\n") catch return;
        rest.appendSlice(ca, p) catch return;
    }
    app.restoreText(f.channel, rest.items);
}

/// Outra conta (ou sair): a fila não vai para a próxima.
pub fn reset() void {
    if (fila) |f| dividir.freeParts(ca, f.parts);
    fila = null;
    due_ms = std.math.maxInt(i64);
}
