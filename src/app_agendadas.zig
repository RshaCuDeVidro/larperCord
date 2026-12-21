//! Mensagens agendadas do lado do app (core/agendadas.zig, ui/agendadas.zig): agendar o
//! texto da caixa, editar, reagendar, enviar agora, cancelar, e a hora de cada uma.
//!
//! Sem relógio próprio: com nenhuma na lista não há nada rodando, e com alguma o laço dorme
//! até a próxima hora (`wakeAt`, como os lembretes). Sem conexão também não acorda: quem
//! acorda é a conexão voltando. A mensagem sai pelo mesmo caminho do Enter (a cópia
//! pendente na conversa, a fila da rede, o rate limit), com o portão de envio da caixa
//! antes. O Discord confirmou (a resposta 2xx do POST ou o MESSAGE_CREATE com o nonce): sai
//! da lista. Recusou: a cópia pendente sai da conversa e a mensagem continua na lista, com o
//! motivo. O modo lento e o limite do Discord esperam e mandam depois; o captcha espera a
//! pessoa.
//!
//! A hora que passou com o app fechado ou sem conexão não sai calada: na próxima conexão
//! ela fica atrasada e o aviso pergunta (ui/agendadas.zig).
//!
//! Um larperCord por lista: a trava de instância já garante isso, mas quando ela não deu
//! (a pasta sem trava, `.alone`) duas janelas mandariam a mesma mensagem. Cada lista tem a
//! sua trava (`agendadas-<conta>.lock`): sem ela, este app não manda nada e a lista diz por
//! quê.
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
const types = @import("core/types.zig");
const nowMs = @import("net/fake_gateway.zig").nowMs;
const sys = @import("platform/sys.zig");
const fsutil = @import("platform/fsutil.zig");

/// A próxima hora em que o laço precisa olhar a lista (ms UTC), refeita a cada mudança;
/// null = nenhuma.
var next_ms: ?i64 = null;
/// "Enviar depois" estava ligado na volta anterior do laço (Configurações → Recursos).
var estava_ligado = true;
/// A trava da lista da conta (`agendadas-<conta>.lock`): só quem está com ela manda.
var trava: ?sys.FileLock = null;

fn conectado(app: *const App) bool {
    return app.store.ready and app.store.connection == .ready;
}

/// Pega a trava da lista de `owner` (o app de verdade; o QA e os prints usam um arquivo
/// deles e rodam ao lado do app). Sem ela, a lista diz quem manda (ui/agendadas.zig).
fn travar(app: *App, owner: types.Id) void {
    soltar();
    const l = &app.st.agendadas;
    l.bloqueio = .nenhum;
    if (app.opts.qa or app.opts.shot != null or app.store.demo) return;
    var nb: [48]u8 = undefined;
    var pb: [512]u8 = undefined;
    const nome = std.fmt.bufPrint(&nb, "agendadas-{d}.lock", .{owner}) catch return;
    const dir = fsutil.configPath(&pb, "") orelse {
        l.bloqueio = .sem_trava;
        return;
    };
    if (!fsutil.ensureDir(dir)) {
        l.bloqueio = .sem_trava;
        return;
    }
    const p = fsutil.configPath(&pb, nome) orelse {
        l.bloqueio = .sem_trava;
        return;
    };
    switch (sys.lockFile(p.ptr)) {
        .got => |t| trava = t,
        .held => l.bloqueio = .outro_app,
        .failed => l.bloqueio = .sem_trava,
    }
    if (l.bloqueio != .nenhum) std.log.warn("agendadas: {s}; este não manda nenhuma", .{if (l.bloqueio == .outro_app) "outro larperCord aberto está com a lista" else "não deu para travar a lista"});
}

fn soltar() void {
    if (trava) |t| sys.unlockFile(t);
    trava = null;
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
    if (nova) travar(app, app.store.me);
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
    app.st.agendadas.bloqueio = .nenhum;
    soltar();
    next_ms = null;
}

/// Quando o laço precisa acordar (ms); maxInt = nunca (nenhuma agendada, sem conexão, ou
/// "Enviar depois" desligado).
pub fn wakeAt(app: *const App) i64 {
    if (!app.st.settings.send_later or !conectado(app) or app.st.agendadas.bloqueio != .nenhum) return std.math.maxInt(i64);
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
        // Ligou de novo: a hora que passou com ele desligado pergunta, não sai calada.
        if (on and app.st.agendadas.religou(nowMs()) > 0) {
            persist(app);
            if (primeiraDecidir(app)) |it| notify(app, it);
        }
    }
    if (!on) return false;
    // Outro larperCord está com a lista (ou não deu para travar): só ele manda.
    if (app.st.agendadas.bloqueio != .nenhum) return false;
    const n = next_ms orelse return false;
    if (!conectado(app)) return false;
    const now = nowMs();
    if (now < n) return false;
    var out: [core.lote]u32 = undefined;
    const p = app.st.agendadas.passo(now, true, &out);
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
    // Modo lento (ou o Discord pediu para esperar): espera acabar e sai, sem pedir à pessoa.
    if (b.reason == .slowmode or b.reason == .rate_limited) {
        l.esperar(id, @max(b.until_ms, now + core.espera_minima_ms));
        std.log.info("agendadas: a {d} espera o modo lento do canal {d}", .{ id, ch });
        return;
    }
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
    const reply_to = it.reply_to;
    const apaga_ms = it.opts.autodestruir_ms;
    // Antes de pedir à rede, o arquivo já diz que saiu (`attempted`): o app que fecha (ou
    // cai) no meio pergunta ao abrir em vez de mandar de novo.
    l.marcarEnviando(id, nonce, now);
    persist(app);
    // A cópia pendente aparece na conversa (canal que a memória não tem: só o pedido).
    app.store.addPending(ch, it.content, nonce, reply_to, now, &.{}) catch {};
    app.cmd(.{ .send_message = .{ .channel = ch, .content = copy, .nonce = nonce, .reply_to = reply_to, .opts = opts, .strip_metadata = app.st.settings.strip_metadata } });
    send_limits.noteSent(&app.store, ch, now);
    // "Apagar depois de" da caixa na hora de agendar (ou o "sempre neste canal").
    app_autodestruir.aguardar(app, ch, nonce, apaga_ms);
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
        // O Discord aceitou o POST (a resposta 2xx), ou chegou a nossa com o nonce de uma
        // agendada: saiu, sai da lista. Mesmo a que a espera já deu por atrasada (o pedido
        // parado na fila da rede saiu depois): o "Enviar agora" não manda de novo.
        .message_posted => |m| confirmar(app, m.nonce),
        .message_create => |m| if (m.author == app.store.me) confirmar(app, m.nonce),
        // O Discord recusou (ou não respondeu): a cópia pendente sai da conversa e a
        // mensagem continua na lista, com o motivo. O captcha espera a pessoa; o modo lento
        // volta a esperar e sai sozinho.
        .send_failed => |f| if (app.st.agendadas.items.items.len > 0) {
            const fa: core.Lista.Falha = .{
                .status = f.status,
                .code = f.code,
                .saiu = f.saiu,
                .retry_ms = f.retry_ms,
                .captcha = switch (f.captcha) {
                    .nao => .nao,
                    .pediu => .pediu,
                    .desistiu => .desistiu,
                },
            };
            const r = app.st.agendadas.falhar(f.nonce, fa, nowMs()) orelse return;
            switch (r.r) {
                .quieto => std.log.info("agendadas: a {d} {s}", .{ r.it.id, if (f.captcha == .pediu) "espera o captcha" else "não saiu (a resposta chegou depois da espera)" }),
                .espera => {
                    std.log.info("agendadas: a {d} espera o modo lento (HTTP {d}, código {d}, {d} ms)", .{ r.it.id, f.status, f.code, f.retry_ms });
                    app.store.discardPending(f.channel, f.nonce);
                },
                .falhou => {
                    std.log.info("agendadas: o Discord recusou a {d} (HTTP {d}, código {d}{s})", .{ r.it.id, f.status, f.code, if (f.captcha == .desistiu) ", captcha largado" else "" });
                    app.store.discardPending(f.channel, f.nonce);
                },
            }
            persist(app);
            if (r.r == .falhou) notify(app, r.it);
        },
        else => {},
    }
}

fn confirmar(app: *App, nonce: u64) void {
    if (nonce == 0 or app.st.agendadas.items.items.len == 0) return;
    if (app.st.agendadas.confirmar(app.gpa, nonce) == null) return;
    persist(app);
    app.st.showToast(nowMs(), false, "mensagem agendada enviada ✓", "scheduled message sent ✓", .{});
}

/// A que está saindo não muda (o Discord pode estar com ela): o aviso diz por quê.
fn saindo(app: *App, id: u32) bool {
    if (app.st.agendadas.mudavel(id) != .enviando) return false;
    app.st.showToast(nowMs(), true, "essa mensagem está saindo agora: espere a resposta do Discord", "that message is being sent right now: wait for Discord's answer", .{});
    return true;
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
            if (saindo(app, x.id)) return;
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
            if (saindo(app, x.id)) return;
            if (!core.horaValida(x.due_ms, now)) return st.showToast(now, true, "esse horário já passou", "that time has already passed", .{});
            if (!l.reagendar(x.id, x.due_ms)) return;
            persist(app);
            toastAgendada(app, x.due_ms, false);
        },
        .enviar_agora => |id| {
            if (saindo(app, id)) return;
            if (!l.enviarAgora(id, now)) return;
            persist(app);
            // Conectado, sai na próxima volta do laço (o `wakeAt` acorda já).
            if (!conectado(app)) st.showToast(now, false, "sai assim que conectar", "it goes out as soon as it connects", .{});
        },
        .cancelar => |id| switch (l.cancelar(app.gpa, id)) {
            .feito => {
                persist(app);
                st.showToast(now, false, "mensagem agendada cancelada", "scheduled message canceled", .{});
            },
            .enviando => _ = saindo(app, id),
            .nao_existe => {},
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
