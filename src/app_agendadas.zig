//! Mensagens agendadas do lado do app (core/agendadas.zig, ui/agendadas.zig): agendar o
//! texto da caixa, editar, reagendar, enviar agora, cancelar, e a hora de cada uma.
//!
//! Sem relógio próprio: com nenhuma na lista não há nada rodando, e com alguma o laço dorme
//! até a próxima hora (`wakeAt`, como os lembretes). Sem conexão também não acorda: quem
//! acorda é a conexão voltando. A mensagem sai pelo mesmo caminho do Enter (a cópia
//! pendente na conversa, a fila da rede, o rate limit), com o portão de envio da caixa
//! antes. O Discord confirmou (o MESSAGE_CREATE com o nonce): sai da lista. Recusou: a
//! cópia pendente sai da conversa e a mensagem continua na lista, com o motivo.
//!
//! A hora que passou com o app fechado ou sem conexão não sai calada: na próxima conexão
//! ela fica atrasada e o aviso pergunta (ui/agendadas.zig).
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const core = @import("core/agendadas.zig");
const ev = @import("core/event.zig");
const ui = @import("ui/agendadas.zig");
const lembretes_ui = @import("ui/lembretes.zig");
const saved_ui = @import("ui/saved.zig");
const i18n = @import("ui/i18n.zig");
const send_limits = @import("ui/composer_limits.zig");
const autocomplete = @import("ui/autocomplete.zig");
const mentions = @import("core/mentions.zig");
const envio = @import("core/envio.zig");
const dividir = @import("core/dividir.zig");
const permissoes = @import("core/permissoes.zig");
const lembretes_core = @import("core/lembretes.zig");
const app_autodestruir = @import("app_autodestruir.zig");
const nowMs = @import("net/fake_gateway.zig").nowMs;

/// A próxima hora em que o laço precisa olhar a lista (ms UTC), refeita a cada mudança;
/// null = nenhuma.
var next_ms: ?i64 = null;
/// Desde quando a conexão está pronta (o `status` .ready do READY ou do RESUMED). A hora
/// que venceu antes disso venceu sem conexão: pergunta.
var online_desde: i64 = 0;
/// "Enviar depois" estava ligado na volta anterior do laço (Configurações → Recursos).
var estava_ligado = true;

fn conectado(app: *const App) bool {
    return app.store.ready and app.store.connection == .ready;
}

fn refresh(app: *App) void {
    next_ms = app.st.agendadas.nextWake(true);
}

/// Grava o arquivo (os prints da documentação não gravam nada).
fn persist(app: *App) void {
    refresh(app);
    if (app.opts.shot != null) return;
    ui.persist(&app.st.agendadas, app.gpa);
}

/// As agendadas da conta que entrou. O QA e os prints começam sem nenhuma; o QA lê o
/// arquivo com QA_AGENDADAS_READ.
pub fn load(app: *App) void {
    if (app.store.me == 0) return;
    const read = if (app.opts.qa) c.SDL_getenv("QA_AGENDADAS_READ") != null else app.opts.shot == null;
    const nova = app.st.agendadas.owner != app.store.me;
    ui.load(&app.st.agendadas, app.gpa, app.store.me, read);
    // A hora que passou com o app fechado já aparece atrasada (pergunta quando conectar).
    if (nova and app.st.agendadas.aoAbrir(nowMs()) > 0) persist(app);
    refresh(app);
}

/// Saiu da conta: a lista vai embora (a da próxima conta vem do arquivo dela). A que
/// estava saindo fica no arquivo como "pode ter ido".
pub fn reset(app: *App) void {
    app.st.agendadas.clear(app.gpa);
    app.st.agendadas.owner = 0;
    next_ms = null;
}

/// Quando o laço precisa acordar (ms); maxInt = nunca (nenhuma agendada, sem conexão, ou
/// "Enviar depois" desligado).
pub fn wakeAt(app: *const App) i64 {
    if (!app.st.settings.send_later or !conectado(app)) return std.math.maxInt(i64);
    return next_ms orelse std.math.maxInt(i64);
}

/// A cada volta do laço: chegou a hora de alguma (e está conectado)? Sai; a que venceu
/// sem conexão fica atrasada. Com nenhuma, ou antes da hora, uma comparação. Desligado em
/// Configurações → Recursos, nada sai (as agendadas ficam guardadas, pausadas). true: a
/// tela muda.
pub fn pump(app: *App) bool {
    const on = app.st.settings.send_later;
    if (on != estava_ligado) {
        estava_ligado = on;
        // Ligou de novo: como uma conexão nova. A hora que passou com ele desligado
        // pergunta, não sai calada.
        if (on) online_desde = nowMs();
    }
    if (!on) return false;
    const n = next_ms orelse return false;
    if (!conectado(app)) return false;
    const now = nowMs();
    if (now < n) return false;
    if (online_desde == 0) online_desde = now;
    var out: [core.lote]u32 = undefined;
    const p = app.st.agendadas.passo(now, true, online_desde, &out);
    for (out[0..p.enviar]) |id| enviar(app, id, now);
    persist(app);
    if (p.atrasaram > 0) if (primeiraDecidir(app)) |it| notify(app, it);
    return p.enviar > 0 or p.atrasaram > 0;
}

fn primeiraDecidir(app: *App) ?*const core.Item {
    for (app.st.agendadas.items.items) |*it| if (it.decidir()) return it;
    return null;
}

/// Pelo mesmo caminho do Enter: o portão da caixa (castigo, permissão, modo lento), o
/// limite de caracteres, a cópia pendente na conversa e o pedido na fila da rede. A
/// resposta que a original sumiu não derruba (`reply_soft`).
fn enviar(app: *App, id: u32, now: i64) void {
    const l = &app.st.agendadas;
    const it = l.find(id) orelse return;
    const ch = it.channel;
    const b = send_limits.blockForId(&app.store, ch, now);
    if (core.erroDoBloqueio(b.reason)) |e| return recusar(app, id, e);
    if (it.opts.tts) if (app.store.channel(ch)) |cs| if (app.store.channelPermissions(&cs.info) & permissoes.bit.send_tts_messages == 0)
        return recusar(app, id, .sem_permissao);
    if (dividir.countChars(it.content) > dividir.limitFor(app.store.premium_type)) return recusar(app, id, .longa);
    const ca = std.heap.c_allocator;
    const copy = ca.dupe(u8, it.content) catch return;
    app.st.nonce += 1;
    const nonce = app.st.nonce;
    var opts = it.opts;
    opts.reply_soft = true;
    // A cópia pendente aparece na conversa (canal que a memória não tem: só o pedido).
    app.store.addPending(ch, it.content, nonce, it.reply_to, now, &.{}) catch {};
    app.cmd(.{ .send_message = .{ .channel = ch, .content = copy, .nonce = nonce, .reply_to = it.reply_to, .opts = opts, .strip_metadata = app.st.settings.strip_metadata } });
    send_limits.noteSent(&app.store, ch, now);
    // "Apagar depois de" da caixa na hora de agendar (ou o "sempre neste canal").
    app_autodestruir.aguardar(app, ch, nonce, it.opts.autodestruir_ms);
    l.marcarEnviando(id, nonce, now);
    std.log.info("agendadas: saiu a {d} (canal {d})", .{ id, ch });
}

/// Nem saiu: o motivo fica, e sem ninguém olhando sai a notificação.
fn recusar(app: *App, id: u32, e: core.Erro) void {
    app.st.agendadas.recusar(id, e);
    std.log.info("agendadas: a {d} não saiu ({t})", .{ id, e });
    if (app.st.agendadas.find(id)) |it| notify(app, it);
}

pub fn onEvent(app: *App, e: ev.Event) void {
    switch (e) {
        .status => |s| if (s == .ready) {
            online_desde = nowMs();
        },
        // Chegou a nossa com o nonce de uma agendada: saiu, sai da lista.
        .message_create => |m| if (m.author == app.store.me and m.nonce != 0 and app.st.agendadas.items.items.len > 0) {
            if (app.st.agendadas.confirmar(app.gpa, m.nonce) == null) return;
            persist(app);
            app.st.showToast(nowMs(), false, "mensagem agendada enviada ✓", "scheduled message sent ✓", .{});
        },
        // O Discord recusou (ou não respondeu): a cópia pendente sai da conversa e a
        // mensagem continua na lista, com o motivo.
        .send_failed => |f| if (app.st.agendadas.items.items.len > 0) {
            const it = app.st.agendadas.falhar(f.nonce, f.status, f.code) orelse return;
            std.log.info("agendadas: o Discord recusou a {d} (HTTP {d}, código {d})", .{ it.id, f.status, f.code });
            app.store.discardPending(f.channel, f.nonce);
            persist(app);
            notify(app, it);
        },
        else => {},
    }
}

/// Sem ninguém olhando (a janela sem foco ou na bandeja), a notificação do sistema pelo
/// mesmo caminho das DMs, fora do "Não perturbe"; com a janela à vista, o aviso no canto
/// basta.
fn notify(app: *App, it: *const core.Item) void {
    const set = &app.st.settings;
    const flags = app.win.flags();
    const hidden = app.in_tray or flags & c.SDL_WINDOW_HIDDEN != 0;
    const focused = !hidden and if (app.opts.qa) !app.qa_blur else flags & c.SDL_WINDOW_INPUT_FOCUS != 0;
    const dnd = if (app.store.user(app.store.me)) |u| u.status == .dnd else false;
    if (!lembretes_core.shouldDesktop(focused, dnd, set.desktop_notifs)) return;
    if (app.opts.qa) return;
    const title = if (it.estado == .falhou) i18n.trZ("Mensagem agendada não saiu", "Scheduled message not sent") else i18n.trZ("Mensagem agendada atrasada", "Scheduled message overdue");
    if (title.len == 0) return;
    var pb: [200]u8 = undefined;
    const prev = ui.previewText(&pb, &app.store, it.guild, it.content);
    var bb: [320]u8 = undefined;
    const body = std.fmt.bufPrintSentinel(&bb, "{s}{s}: {s}", .{
        if (it.guild == 0) "@" else "#",
        lembretes_core.clip(it.channel_name, 64),
        lembretes_core.clip(prev, 180),
    }, 0) catch return;
    app.desktopNotify(title, body);
}

pub fn handle(app: *App, a: core.Action) void {
    // Desligado: a interface não mostra nada disso (um pedido que ficou para trás não vale).
    if (!app.st.settings.send_later) {
        if (a == .editar) app.gpa.free(a.editar.text);
        return;
    }
    const st = &app.st;
    const l = &st.agendadas;
    const now = nowMs();
    switch (a) {
        .agendar => |x| agendarCaixa(app, x.due_ms, x.caixa),
        .editar => |x| {
            defer app.gpa.free(x.text);
            const it = l.find(x.id) orelse return;
            if (!x.caixa and !core.horaValida(x.due_ms, now)) return st.showToast(now, true, "esse horário já passou", "that time has already passed", .{});
            // O que foi escrito com @nome vira a menção (a que já era <@id> fica).
            const expanded = mentions.expand(app.gpa, &app.store, it.guild, x.text, &.{}) catch return;
            defer app.gpa.free(expanded);
            if (dividir.countChars(std.mem.trim(u8, expanded, " \t\r\n")) > dividir.limitFor(app.store.premium_type))
                return st.showToast(now, true, "{d} caracteres: o limite da sua conta é {d}", "{d} characters: your account's limit is {d}", .{ dividir.countChars(expanded), dividir.limitFor(app.store.premium_type) });
            const ok = l.setTexto(app.gpa, x.id, expanded) catch false;
            if (!ok) return st.showToast(now, true, "a mensagem não pode ficar vazia", "the message can't be empty", .{});
            if (x.caixa) _ = l.enviarAgora(x.id, now) else _ = l.reagendar(x.id, x.due_ms);
            persist(app);
            toastAgendada(app, x.due_ms, x.caixa);
        },
        .reagendar => |x| {
            if (!core.horaValida(x.due_ms, now)) return st.showToast(now, true, "esse horário já passou", "that time has already passed", .{});
            if (!l.reagendar(x.id, x.due_ms)) return;
            persist(app);
            toastAgendada(app, x.due_ms, false);
        },
        .enviar_agora => |id| {
            if (!l.enviarAgora(id, now)) return;
            persist(app);
            // Conectado, sai na próxima volta do laço (o `wakeAt` acorda já).
            if (!conectado(app)) st.showToast(now, false, "sai assim que conectar", "it goes out as soon as it connects", .{});
        },
        .cancelar => |id| if (l.remove(app.gpa, id)) {
            persist(app);
            st.showToast(now, false, "mensagem agendada cancelada", "scheduled message canceled", .{});
        },
        .abrir_lista => {
            st.palette.open = false;
            if (st.popup == .saved and saved_ui.tab == .agendadas) {
                st.popup = .none;
                st.focus_input = true;
            } else {
                saved_ui.tab = .agendadas;
                st.popup = .saved;
            }
        },
    }
}

fn toastAgendada(app: *App, due_ms: i64, caixa: bool) void {
    const now = nowMs();
    if (caixa) return app.st.showToast(now, false, "sai assim que conectar ✓", "it goes out as soon as it connects ✓", .{});
    var wb: [48]u8 = undefined;
    app.st.showToast(now, false, "agendada para {s} ✓ · o larperCord precisa estar aberto", "scheduled for {s} ✓ · larperCord has to be open", .{lembretes_ui.whenLabel(&wb, due_ms, now)});
}

/// "Enviar depois…" com o texto da caixa: as mesmas trocas do Enter (a menção escolhida
/// na lista vira a exata, as regras dos plugins, "@silent " e "/tts"), e a caixa esvazia.
/// Os arquivos da bandeja não vão (a janelinha nem aparece com eles).
fn agendarCaixa(app: *App, due_ms: i64, caixa: bool) void {
    const st = &app.st;
    const ch = st.activeChannel() orelse return;
    if (st.editing != 0 or st.uploads.items.len > 0) return;
    const now = nowMs();
    const len = std.mem.indexOfScalar(u8, &st.input, 0) orelse st.input.len;
    const text = std.mem.trim(u8, st.input[0..len], " \t\r\n");
    if (text.len == 0) return;
    if (!caixa and !core.horaValida(due_ms, now)) return st.showToast(now, true, "esse horário já passou", "that time has already passed", .{});
    const guild = app.store.guildOfChannel(ch);
    const chosen = mentions.expand(app.gpa, &app.store, guild, text, autocomplete.tokens()) catch return;
    defer app.gpa.free(chosen);
    const cleaned = app.plugins.rewriteOutgoing(chosen);
    defer if (cleaned) |t| app.gpa.free(t);
    var opts = st.send_opts;
    opts.ping_reply = st.reply_ping or st.reply_to == 0;
    var body: []const u8 = cleaned orelse chosen;
    if (envio.stripSilent(body)) |rest| {
        opts.silent = true;
        body = rest;
    }
    if (st.settings.tts) if (@import("core/fala.zig").stripTts(body)) |rest| {
        opts.tts = true;
        body = rest;
    };
    body = std.mem.trim(u8, body, " \t\r\n");
    if (body.len == 0) return;
    const limit = dividir.limitFor(app.store.premium_type);
    if (dividir.countChars(body) > limit) return st.showToast(now, true, "{d} caracteres: o limite da sua conta é {d}", "{d} characters: your account's limit is {d}", .{ dividir.countChars(body), limit });
    const cs = app.store.channel(ch);
    const g = if (cs) |x| app.store.guild(x.info.guild) else null;
    _ = st.agendadas.add(app.gpa, .{
        .id = 0,
        .channel = ch,
        .guild = guild,
        .reply_to = st.reply_to,
        .created_s = @divFloor(now, 1000),
        .due_ms = if (caixa) now else due_ms,
        .caixa = caixa,
        .sessao = true,
        .opts = opts,
        .channel_name = if (cs) |x| x.info.name else "?",
        .guild_name = if (g) |x| x.name else "",
        .content = body,
    }) catch |err| return switch (err) {
        error.Cheia => st.showToast(now, true, "limite de {d} mensagens agendadas", "limit of {d} scheduled messages", .{core.max_items}),
        else => {},
    };
    persist(app);
    // A caixa esvazia, como no Enter.
    autocomplete.clearTokens();
    @memset(&st.input, 0);
    st.input_sync = true;
    st.focus_input = true;
    st.split_offer = false;
    st.send_opts = .{};
    st.reply_to = 0;
    st.drafts.remove(app.gpa, ch);
    toastAgendada(app, due_ms, caixa);
}
