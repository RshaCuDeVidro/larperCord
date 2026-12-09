//! Mensagens que se apagam sozinhas (core/autodestruir.zig, ui/autodestruir.zig) do lado
//! do app: marcar e cancelar pelo menu da mensagem, o tempo escolhido na caixa para a
//! próxima (espera o Discord dar o ID dela, pelo nonce) e a hora de apagar.
//!
//! Sem relógio próprio: o laço dorme até o próximo prazo (`wakeAt`, como os lembretes) e
//! `pump` confere a cada volta, com a janela aberta, minimizada ou na bandeja. O que
//! venceu com o app fechado sai assim que ele conectar de novo (o READY acorda o laço).
//! A exclusão é a de sempre (o DELETE na fila da rede, que espera o rate limit); a que
//! falhar (já apagada, sem permissão) some calada, com uma linha no registro de depuração.
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const core = @import("core/autodestruir.zig");
const ev = @import("core/event.zig");
const ui = @import("ui/autodestruir.zig");
const busca_local = @import("net/busca_local.zig");
const nowMs = @import("net/fake_gateway.zig").nowMs;
const Id = @import("core/types.zig").Id;

fn conectado(app: *const App) bool {
    return app.store.ready and app.store.connection == .ready;
}

/// Grava o arquivo (os prints da documentação não gravam nada).
fn persist(app: *App) void {
    if (app.opts.shot != null) return;
    ui.persist(&app.st.autodestruir);
}

/// A lista da conta que entrou. O QA e os prints começam sem nenhuma; o QA lê o arquivo
/// com QA_AUTODESTRUIR_READ.
pub fn load(app: *App) void {
    if (app.store.me == 0) return;
    const read = if (app.opts.qa) c.SDL_getenv("QA_AUTODESTRUIR_READ") != null else app.opts.shot == null;
    ui.load(&app.st.autodestruir, app.gpa, app.store.me, read);
}

/// Saiu da conta: a lista vai embora (a da próxima conta vem do arquivo dela).
pub fn reset(app: *App) void {
    app.st.autodestruir.clear();
    app.st.autodestruir.owner = 0;
}

/// Quando o laço precisa acordar, no relógio de verdade (ms); maxInt = nunca. Sem
/// conexão, nunca: quem acorda é a conexão voltando.
pub fn wakeAt(app: *const App) i64 {
    return app.st.autodestruir.nextWake(conectado(app)) orelse std.math.maxInt(i64);
}

/// A cada volta do laço: venceu alguma (e está conectado)? Sai o DELETE. Parado, custa
/// uma comparação.
pub fn pump(app: *App) void {
    const l = &app.st.autodestruir;
    if (l.items.items.len == 0) return;
    var out: [core.lote]core.Item = undefined;
    const n = l.takeDue(nowMs(), conectado(app), &out);
    if (n == 0) return;
    for (out[0..n]) |it| apagar(app, it);
    persist(app);
}

/// Pelo mesmo caminho do "Excluir mensagem": some da tela na hora e o pedido vai para a
/// fila da rede (calado: a que falhar só aparece no registro de depuração).
fn apagar(app: *App, it: core.Item) void {
    std.log.info("autodestruir: apagando {d} (canal {d})", .{ it.message, it.channel });
    if (app.store.findAny(it.message) != null) app.store.apply(.{ .message_delete = .{ .channel = it.channel, .id = it.message, .local = true } }, nowMs()) catch {};
    busca_local.remove(it.message);
    app.cmd(.{ .delete_message = .{ .channel = it.channel, .id = it.message, .quiet = true } });
}

/// A caixa mandou com "Apagar depois de" (`ms` da próxima mensagem; 0 = a de sempre do
/// canal, se o "sempre neste canal" está ligado): espera a confirmação para saber o ID.
pub fn aguardar(app: *App, ch: Id, nonce: u64, ms_caixa: i64) void {
    if (!app.st.settings.self_destruct) return;
    const ms = if (ms_caixa > 0) ms_caixa else app.st.autodestruir.padrao(ch) orelse return;
    if (ms < core.min_ms or ms > core.max_ms) return;
    app.st.autodestruir.esperar(ch, nonce, ms);
}

pub fn onEvent(app: *App, e: ev.Event) void {
    const l = &app.st.autodestruir;
    switch (e) {
        // Chegou a nossa, com o nonce de um envio marcado: o prazo conta daqui.
        .message_create => |m| if (m.author == app.store.me and m.nonce != 0 and l.n_aguardando > 0) {
            const ms = l.confirmado(m.channel, m.nonce) orelse return;
            _ = marcarEm(app, m.id, m.channel, nowMs() + ms);
        },
        // Apagada por outro caminho (aqui, no celular, por um moderador): sai da lista.
        .message_delete => |d| if (l.items.items.len > 0 and l.cancelar(d.id)) persist(app),
        else => {},
    }
}

fn marcarEm(app: *App, message: Id, channel: Id, due_ms: i64) bool {
    const ok = app.st.autodestruir.marcar(app.gpa, message, channel, due_ms) catch false;
    if (!ok) {
        app.st.showToast(nowMs(), true, "limite de {d} mensagens marcadas para se apagar", "limit of {d} messages set to self-destruct", .{core.max_items});
        return false;
    }
    persist(app);
    return true;
}

pub fn handle(app: *App, a: core.Action) void {
    const st = &app.st;
    switch (a) {
        .marcar => |x| {
            if (!st.settings.self_destruct) return;
            if (x.ms < core.min_ms or x.ms > core.max_ms) return;
            const f = app.store.findAny(x.message) orelse
                return st.showToast(nowMs(), true, "essa mensagem não está mais carregada", "that message isn't loaded anymore", .{});
            if (f.m.msg.author != app.store.me or f.m.msg.id == 0) return;
            if (!marcarEm(app, x.message, f.cs.info.id, nowMs() + x.ms)) return;
            var lb: [32]u8 = undefined;
            st.showToast(nowMs(), false, "a mensagem se apaga em {s}", "the message will delete itself in {s}", .{ui.duracaoText(&lb, x.ms)});
        },
        .padrao => |x| {
            if (!st.settings.self_destruct and x.ms != 0) return;
            const ok = st.autodestruir.setPadrao(app.gpa, x.channel, x.ms) catch false;
            if (!ok) return st.showToast(nowMs(), true, "limite de {d} canais com o apagar ligado", "limit of {d} channels with self-destruct on", .{core.max_padroes});
            persist(app);
        },
        .cancelar => |id| if (st.autodestruir.cancelar(id)) {
            persist(app);
            st.showToast(nowMs(), false, "autodestruição cancelada", "self-destruct canceled", .{});
        },
    }
}
