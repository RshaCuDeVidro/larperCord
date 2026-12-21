//! QA dos convites: criar, gerar outro com outras regras, copiar e entrar pelo link. O servidor
//! de mentira responde também o que o Discord pode recusar.
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const R = @import("qa_runner.zig");
const Op = R.Op;
const qa = @import("ui/qa.zig");
const invites = @import("ui/invites.zig");
const att = @import("ui/attachments.zig");
const entrada = @import("ui/entrada.zig");
const gw = @import("net/fake_gateway.zig");
const types = @import("core/types.zig");
const link_mensagem = @import("ui/link_mensagem.zig");
const Window = @import("platform/window.zig").Window;
const Id = types.Id;

fn s(name: []const u8) Op {
    return .{ .section = name };
}
fn click(k: []const u8) Op {
    return .{ .click = .{ .mark = k } };
}
fn expect(name: []const u8, f: *const fn (*App) bool) Op {
    return .{ .expect = .{ .name = name, .check = f, .timeout_ms = 5000 } };
}
fn key(k: c_int) Op {
    return .{ .key = .{ .key = k } };
}
fn run(f: *const fn (*App) void) Op {
    return .{ .run = f };
}

fn toGeral(app: *App) void {
    app.handle(.{ .open_message = .{ .channel = 500005, .id = 0 } });
}
var first_code: [32]u8 = undefined;
var first_len: usize = 0;
fn noteCode(_: *App) void {
    const code = invites.madeCode();
    first_len = code.len;
    @memcpy(first_code[0..code.len], code);
}
fn firstLink(app: *App) bool {
    return invites.madeCode().len > 0 and gw.sent.invite_age.load(.monotonic) == 2592000 and gw.sent.invite_uses.load(.monotonic) == 0 and
        gw.sent.invite_temporary.load(.monotonic) == 0 and R.hasInk(app, "invite-link");
}
fn newRules(_: *App) bool {
    return gw.sent.invite_age.load(.monotonic) == 21600 and gw.sent.invite_uses.load(.monotonic) == 1 and gw.sent.invite_temporary.load(.monotonic) == 1 and
        !std.mem.eql(u8, invites.madeCode(), first_code[0..first_len]);
}
fn copied(_: *App) bool {
    const clip = c.SDL_GetClipboardText() orelse return false;
    defer c.SDL_free(clip);
    var b: [64]u8 = undefined;
    return std.mem.eql(u8, std.mem.span(clip), std.fmt.bufPrint(&b, "https://discord.gg/{s}", .{invites.madeCode()}) catch return false);
}
fn forbidden(_: *App) bool {
    return invites.create_state == .forbidden and invites.madeCode().len > 0;
}
fn closed(app: *App) bool {
    return app.st.popup == .none;
}
fn joinOpen(app: *App) bool {
    return app.st.popup == .join_invite and qa.find("join-input") != null;
}
fn previewShown(app: *App) bool {
    const inv = app.store.invites.get("qateste") orelse return false;
    return inv.state == .ok and R.hasInk(app, "join-preview");
}
fn warnOn(app: *App) void {
    app.st.settings.join_warning = true;
}
fn warned(app: *App) bool {
    return entrada.warning_open and app.st.popup == .join_invite;
}
fn enteredGuild(app: *App) bool {
    return app.st.popup == .none and app.st.guild == gw.guildId(2) and gw.sent.invite_joins.load(.monotonic) >= 1;
}
var joins_before: u64 = 0;
fn noteJoins(_: *App) void {
    joins_before = gw.sent.invite_joins.load(.monotonic);
}
fn waitsBetween(_: *App) bool {
    return gw.sent.invite_joins.load(.monotonic) == joins_before and invites.join_state == .idle;
}
fn resetGap(_: *App) void {
    invites.qaResetGap();
}
fn captchaOpensBrowser(app: *App) bool {
    const url = att.last_opened[0..att.last_opened_len];
    return invites.join_state == .captcha and app.st.popup == .join_invite and std.mem.eql(u8, url, "https://discord.gg/qacaptcha");
}
fn refused(_: *App) bool {
    return invites.join_state == .forbidden;
}
fn tooMany(_: *App) bool {
    return invites.join_state == .too_many;
}

// --- Links de mensagem ------------------------------------------------------------------

const geral: Id = 500005;
const memes: Id = 500006;
/// Uma mensagem do #geral que já está carregada (o cartão vem do Store, sem pedido).
var alvo_aqui: Id = 0;
var autor_aqui: Id = 0;
/// Uma antiga do #memes (não carregada: o cartão pede ao Discord de mentira).
var alvo_velha: Id = 0;
/// Um ID depois da última do #geral: não existe (o Discord manda a vizinha).
var alvo_sumida: Id = 0;
/// Uma mensagem num canal que a conta não tem: nem pede.
const canal_fora: Id = 4242;
const alvo_fora: Id = 77;
var pedidos_antes: u64 = 0;
/// As duas mensagens com links que o QA pôs no #geral (saem no fim do trecho).
var postadas: [2]Id = .{ 0, 0 };

fn mk(buf: []u8, comptime fmt: []const u8, args: anytype) []const u8 {
    return std.fmt.bufPrint(buf, fmt, args) catch "";
}
fn push(app: *App, e: @import("core/event.zig").Event) void {
    app.events.push(e);
    Window.wake(app.win.wake_type, .gateway);
}
fn injectLinks(app: *App) void {
    const cs = app.store.channel(geral) orelse return;
    const items = cs.messages.items;
    // A última de verdade (nem pendente nem falha) e uma de antes dela.
    var i = items.len;
    var achadas: usize = 0;
    while (i > 0 and achadas < 2) {
        i -= 1;
        if (items[i].pending or items[i].msg.id == 0) continue;
        if (achadas == 0) alvo_sumida = items[i].msg.id + 1 else {
            alvo_aqui = items[i].msg.id;
            autor_aqui = items[i].msg.author;
        }
        achadas += 1;
    }
    alvo_velha = types.makeSnowflake(gw.nowMs() - 50 * 86_400_000, 7);
    pedidos_antes = gw.sent.mensagem_links.load(.monotonic);
    const ca = std.heap.c_allocator;
    const now_s = @divTrunc(gw.nowMs(), 1000);
    const t1 = std.fmt.allocPrint(ca, "qa: olha https://discord.com/channels/500000/500005/{d} e https://canary.discord.com/channels/500000/500006/{d}", .{ alvo_aqui, alvo_velha }) catch return;
    postadas[0] = types.makeSnowflake(gw.nowMs(), 0x3d100);
    push(app, .{ .message_create = .{ .id = postadas[0], .channel = geral, .author = 1001, .timestamp = now_s, .content = t1 } });
    const t2 = std.fmt.allocPrint(ca, "qa: e estes https://ptb.discordapp.com/channels/500000/{d}/{d} https://discord.com/channels/500000/500005/{d}", .{ canal_fora, alvo_fora, alvo_sumida }) catch return;
    postadas[1] = types.makeSnowflake(gw.nowMs(), 0x3d101);
    push(app, .{ .message_create = .{ .id = postadas[1], .channel = geral, .author = 1002, .timestamp = now_s, .content = t2 } });
}
fn cardsShown(_: *App) bool {
    var b: [80]u8 = undefined;
    if (alvo_aqui == 0) return false;
    return qa.find(mk(&b, "msglink:{d}:ok", .{alvo_aqui})) != null and
        qa.find(mk(&b, "msglink-author:{d}:{d}", .{ alvo_aqui, autor_aqui })) != null and
        qa.find(mk(&b, "msglink:{d}:ok", .{alvo_velha})) != null and
        qa.find(mk(&b, "msglink:{d}:indisponivel", .{alvo_fora})) != null and
        qa.find(mk(&b, "msglink:{d}:indisponivel", .{alvo_sumida})) != null;
}
fn twoAsked(_: *App) bool {
    // Só a antiga e a sumida foram pedidas: a carregada veio do Store, a de fora nem saiu.
    return gw.sent.mensagem_links.load(.monotonic) == pedidos_antes + 2 and
        link_mensagem.estadoDe(alvo_aqui) == null and link_mensagem.estadoDe(alvo_fora) == null and
        link_mensagem.estadoDe(alvo_velha) == .ok and link_mensagem.estadoDe(alvo_sumida) == .indisponivel;
}
fn cardVelha(_: *App, b: []u8) []const u8 {
    return mk(b, "msglink:{d}:ok", .{alvo_velha});
}
fn jumpedOld(app: *App) bool {
    const cs = app.store.channel(memes) orelse return false;
    return app.st.activeChannel() == memes and app.store.find(cs, alvo_velha) != null;
}
/// O pulo deixou o #memes numa página antiga (detached), e o que chega nele depois não entra
/// na conversa: volta ao presente, como o resto da bateria espera.
fn memesPresent(app: *App) void {
    app.handle(.{ .jump_present = memes });
}
fn memesBack(app: *App) bool {
    const cs = app.store.channel(memes) orelse return false;
    return !cs.detached and cs.newer != .loading;
}
fn linksOff(app: *App) void {
    app.st.settings.message_link_previews = false;
}
fn linksOn(app: *App) void {
    app.st.settings.message_link_previews = true;
}
fn noCards(_: *App) bool {
    var b: [80]u8 = undefined;
    return qa.find(mk(&b, "msglink:{d}:ok", .{alvo_aqui})) == null and qa.find(mk(&b, "msglink:{d}:indisponivel", .{alvo_sumida})) == null;
}
fn cardsBack(app: *App) bool {
    return cardsShown(app) and gw.sent.mensagem_links.load(.monotonic) == pedidos_antes + 2;
}
/// Tira as duas do #geral: os cartões altos empurravam para fora da tela as mensagens de
/// texto que o resto da bateria geral procura (favoritos, alertas, ignorar, filtro).
fn removeLinks(app: *App) void {
    for (postadas) |id| if (id != 0) push(app, .{ .message_delete = .{ .channel = geral, .id = id, .local = true } });
    postadas = .{ 0, 0 };
}
fn linksGone(app: *App) bool {
    const cs = app.store.channel(geral) orelse return false;
    for (cs.messages.items) |m| if (std.mem.startsWith(u8, m.msg.content, "qa: olha https://") or std.mem.startsWith(u8, m.msg.content, "qa: e estes https://")) return false;
    return true;
}

pub const ops = [_]Op{
    s("convites: criar e gerar outro"),
    run(toGeral),
    .{ .wait = 300 },
    .{ .rclick = .{ .mark = "guild:500000" } },
    click("menu:Convidar pessoas…"),
    expect("o menu do servidor cria o link, como o Discord pede", firstLink),
    run(noteCode),
    .{ .wait = 150 },
    .{ .shot = "convite-criar" },
    click("invite-copy"),
    expect("copiar põe o link na área de transferência", copied),
    click("invite-age:21600"),
    click("invite-uses:1"),
    click("invite-temporary"),
    .{ .wait = 100 },
    .{ .shot = "convite-editar" },
    click("invite-generate"),
    expect("gerar outro manda as regras novas e troca o link", newRules),
    click("invite-uses:100"),
    click("invite-generate"),
    expect("sem permissão, explica e deixa o link que já existia", forbidden),
    click("invite-uses:0"),
    click("invite-temporary"),
    click("invite-close"),
    expect("fechar", closed),

    s("convites: entrar"),
    run(warnOn),
    click("guild-join"),
    // O + oferece criar ou entrar (ui/servidor_dialogos.zig).
    click("sv-entrar"),
    expect("o + da barra abre a entrada por convite", joinOpen),
    .{ .text = "https://discord.gg/qateste" },
    expect("o servidor aparece antes de entrar", previewShown),
    .{ .wait = 150 },
    .{ .shot = "convite-entrar" },
    click("join-go"),
    expect("antes da primeira entrada, o aviso de entrar demais", warned),
    click("join-warn-never"),
    click("join-warn-go"),
    expect("entrar abre o servidor", enteredGuild),
    run(noteJoins),
    click("guild-join"),
    click("sv-entrar"),
    .{ .text = "qateste" },
    expect("só o código também serve", previewShown),
    click("join-go"),
    .{ .wait = 300 },
    expect("uma entrada logo depois da outra espera", waitsBetween),
    click("join-cancel"),
    run(resetGap),
    click("guild-join"),
    click("sv-entrar"),
    .{ .text = "discord.gg/qacaptcha" },
    // A busca do convite espera 400 ms depois da última tecla (links.buscarConvite).
    .{ .wait = 700 },
    click("join-go"),
    expect("captcha abre o convite no navegador, sem insistir", captchaOpensBrowser),
    .{ .wait = 100 },
    .{ .shot = "convite-captcha" },
    click("join-cancel"),
    run(resetGap),
    click("guild-join"),
    click("sv-entrar"),
    .{ .text = "qabanido" },
    .{ .wait = 700 },
    click("join-go"),
    expect("recusa do Discord aparece na tela", refused),
    click("join-cancel"),
    run(resetGap),
    click("guild-join"),
    click("sv-entrar"),
    .{ .text = "qacheio" },
    .{ .wait = 700 },
    click("join-go"),
    expect("máximo de servidores aparece na tela", tooMany),
    click("join-cancel"),
    expect("cancelar fecha", closed),
    run(resetGap),
    // O resto da bateria conta com a conversa onde estava: entrar levou para outro servidor.
    run(toGeral),
    .{ .wait = 400 },

    s("links de mensagem: o cartão embaixo da mensagem"),
    run(injectLinks),
    .{ .expect = .{ .name = "cada link de mensagem ganha um cartão: do Store, pedido ao Discord, de um canal de fora e um que não existe", .check = cardsShown, .timeout_ms = 6000 } },
    expect("só as que o app não tinha, num canal que a conta lê, foram pedidas", twoAsked),
    .{ .wait = 1500 },
    expect("guardadas: aparecendo de novo, não pede outra vez", twoAsked),
    .{ .shot = "link-mensagem" },
    .{ .click = .{ .dyn = cardVelha } },
    .{ .expect = .{ .name = "clicar no cartão leva até a mensagem, em outro canal", .check = jumpedOld, .timeout_ms = 8000 } },
    run(memesPresent),
    .{ .expect = .{ .name = "o #memes volta ao presente (o resto da bateria manda e recebe lá)", .check = memesBack, .timeout_ms = 6000 } },
    run(toGeral),
    .{ .wait = 400 },
    run(linksOff),
    .{ .wait = 300 },
    expect("desligado nas Configurações, nenhum cartão", noCards),
    run(linksOn),
    .{ .expect = .{ .name = "ligado de novo, os cartões voltam sem pedir nada", .check = cardsBack, .timeout_ms = 6000 } },
    run(removeLinks),
    .{ .expect = .{ .name = "as mensagens com links do QA saem do #geral (o resto da bateria conta com ele como estava)", .check = linksGone, .timeout_ms = 3000 } },
};
