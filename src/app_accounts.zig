//! Várias contas, do lado do app: de onde vem o token ao abrir, trocar de
//! conta (desconecta e reconecta com a outra), adicionar (o login aparece
//! por cima sem esquecer as guardadas), remover, sair, e o que guardar
//! quando o READY chega. A lista e os tokens ficam em net/accounts_store.zig.
const std = @import("std");
const App = @import("app.zig").App;
const ev = @import("core/event.zig");
const types = @import("core/types.zig");
const accounts = @import("core/accounts.zig");
const discord = @import("net/discord.zig");
const accounts_store = @import("net/accounts_store.zig");
const msg_cache = @import("net/msg_cache.zig");
const identidade = @import("net/identidade.zig");
const gif_clips = @import("ui/gif_clips.zig");
const i18n = @import("ui/i18n.zig");
const nowMs = @import("net/fake_gateway.zig").nowMs;
const c = @import("c");
const platform = @import("platform/window.zig");
const sys = @import("platform/sys.zig");
const fsutil = @import("platform/fsutil.zig");
const token_env = @import("platform/token_env.zig");

/// De onde veio o token da conexão atual (decide o que guardar no READY).
/// `env`: LARPER_TOKEN, nunca guardado. `legacy`: a entrada única de antes
/// das várias contas. `saved`: o de uma conta da lista. `typed`: o do login.
pub const TokenSource = union(enum) { none, env, legacy, saved: types.Id, typed };

pub var token_source: TokenSource = .none;
/// Conta do "Voltar" da tela de login.
pub var prev_account: types.Id = 0;

/// LARPER_TOKEN: não precisa perguntar a ninguém.
pub fn envStartupToken() ?[:0]u8 {
    const t = discord.envToken() orelse return null;
    token_source = .env;
    return t;
}

/// A busca no chaveiro roda em outra thread (o `secret-tool` não pode segurar a interface,
/// nem na primeira tela nem ao trocar de conta). A thread só mexe nestes campos e na cópia
/// da lista; a interface só lê depois de `lookup_done` (e do `Wake.token`).
const Lookup = struct {
    list: accounts.List = .{},
    wake_type: u32 = 0,
    token: ?[:0]u8 = null,
    source: TokenSource = .none,
    /// Troca de conta: a conta procurada (0 = a abertura, que procura a usada por último).
    alvo: types.Id = 0,
    /// O que fazer se o token da conta não estiver lá (só na troca).
    falha: Falha = .aviso,
};
/// Troca sem o token: um aviso (a sessão aberta continua), o erro na tela de login, ou a
/// tela de login (a conta aberta acabou de ser removida).
pub const Falha = enum { aviso, tela_login, ir_ao_login };
var lookup: Lookup = .{};
/// Só na thread da interface.
var lookup_running = false;
/// A thread terminou e escreveu a resposta em `lookup`.
var lookup_done = std.atomic.Value(bool).init(false);
/// Ainda vale usar a resposta? (Deixa de valer se a pessoa agiu antes dela.)
var lookup_wanted = false;

fn startLookup(l: Lookup) void {
    lookup = l;
    lookup_running = true;
    lookup_wanted = true;
    lookup_done.store(false, .release);
    if (c.SDL_CreateThread(lookupMain, "token", null)) |t| {
        // Desligada: um chaveiro travado não segura o encerramento do app.
        c.SDL_DetachThread(t);
    } else _ = lookupMain(null);
}

/// A conta usada da última vez (ou outra guardada) e, por fim, a entrada antiga.
pub fn startStartupLookup(wake_type: u32) void {
    startLookup(.{ .list = accounts_store.list, .wake_type = wake_type });
}

fn lookupMain(_: ?*anyopaque) callconv(.c) c_int {
    if (lookup.alvo != 0) {
        if (lookup.list.find(lookup.alvo)) |a| if (accounts_store.tokenFor(a)) |t| {
            lookup.token = t;
            lookup.source = .{ .saved = lookup.alvo };
        };
    } else {
        var id: types.Id = 0;
        if (accounts_store.startupTokenFrom(&lookup.list, &id)) |t| {
            lookup.token = t;
            lookup.source = .{ .saved = id };
        } else if (discord.loadSavedToken()) |t| {
            lookup.token = t;
            lookup.source = .legacy;
        }
    }
    // Antes de acordar a interface: ela só lê o que está acima depois de ver isto.
    lookup_done.store(true, .release);
    platform.Window.wake(lookup.wake_type, .token);
    return 0;
}

/// A procura da conta guardada (no chaveiro) ao abrir o app ainda não voltou.
pub fn lookupRunning() bool {
    return lookup_running and lookup.alvo == 0;
}

pub fn abandonStartupLookup() void {
    lookup_wanted = false;
}

/// A resposta do chaveiro chegou (na thread da UI).
pub fn finishStartupLookup(app: *App) void {
    if (!lookup_running or !lookup_done.load(.acquire)) return;
    lookup_running = false;
    const token = lookup.token;
    lookup.token = null;
    if (lookup.alvo != 0) return finishSwitch(app, token, lookup.alvo, lookup.falha);
    if (token) |t| {
        if (!lookup_wanted or app.net != .none) return discardToken(t);
        token_source = lookup.source;
        app.startReal(t) catch {
            discardToken(t);
            if (app.store.from_cache) app.resetSession();
            return app.login.begin(.form);
        };
        // Aberta pelo retrato em disco, a tela já está aí: conecta por baixo dela.
        if (app.login.phase != .connecting and !app.store.from_cache) app.login.setPhase(.connecting);
    } else if (lookup_wanted and app.net == .none and (app.login.phase == .connecting or app.store.from_cache)) {
        // Tinha conta na lista, mas o token dela sumiu: o que o retrato mostrava sai.
        if (app.store.from_cache) app.resetSession();
        app.login.begin(.form);
    }
}

fn discardToken(t: [:0]u8) void {
    std.crypto.secureZero(u8, t);
    std.heap.c_allocator.free(t);
}

pub fn handle(app: *App, a: ev.Action) void {
    switch (a) {
        .logout => {
            app.saveSettings();
            // Esquece só esta conta; as outras guardadas continuam.
            const sid = accounts_store.session;
            forget(sid);
            toLogin(app);
        },
        .switch_account => |id| if (id != accounts_store.session) {
            _ = switchAccount(app, id, .aviso);
        },
        .add_account => {
            // O login aparece por cima; a conta aberta continua conectada
            // até entrar com a outra (ou voltar).
            app.st.popup = .none;
            prev_account = accounts_store.session;
            app.login.begin(.form);
            app.login.t = 10;
            var b: [96]u8 = undefined;
            const name = if (accounts_store.list.find(accounts_store.session)) |acc| acc.name() else if (app.store.user(app.store.me)) |u| u.name else "?";
            app.login.setBack(i18n.fmt(&b, "Voltar para {s}", "Back to {s}", .{name}));
        },
        .remove_account => |id| {
            if (accounts_store.list.find(id) == null) return;
            const current = id == accounts_store.session;
            forget(id);
            if (!current) return app.st.showToast(nowMs(), false, "conta removida", "account removed", .{});
            // Era a aberta: entra em outra guardada (sem o token dela, o login), ou volta ao login.
            if (accounts_store.list.len > 0 and switchAccount(app, accounts_store.list.items[0].id, .ir_ao_login)) return;
            toLogin(app);
        },
        else => {},
    }
}

fn toLogin(app: *App) void {
    app.stopNet();
    app.resetSession();
    accounts_store.session = 0;
    app.login.begin(.form);
    app.login.t = 10; // sem a abertura de novo
}

/// Troca de conta: o token dela sai do chaveiro numa thread (o `secret-tool` pode demorar,
/// ou pedir a senha do chaveiro), e só então desconecta e entra na outra (a tela de abertura
/// aparece até o READY). false = a conta não está na lista (nada muda). Sem o token, `falha`
/// diz o que acontece (ver `finishSwitch`).
pub fn switchAccount(app: *App, id: types.Id, falha: Falha) bool {
    if (accounts_store.list.find(id) == null) return false;
    if (app.opts.qa) {
        // O QA nunca fala com o Discord: a "outra conta" é a demonstração de novo.
        app.stopNet();
        app.resetSession();
        prev_account = accounts_store.session;
        accounts_store.session = id;
        accounts_store.list.active = id;
        token_source = .none;
        app.startDemo() catch return false;
        app.login.begin(.connecting);
        app.login.t = 10;
        return true;
    }
    if (lookup_running) {
        // Uma busca no chaveiro por vez: a outra resposta ainda não voltou.
        app.st.showToast(nowMs(), false, "ainda abrindo o chaveiro…", "still opening the keyring…", .{});
        return true;
    }
    startLookup(.{ .list = accounts_store.list, .wake_type = app.win.wake_type, .alvo = id, .falha = falha });
    // No Windows o "chaveiro" é o Gerenciador de Credenciais.
    if (sys.windows)
        app.st.showToast(nowMs(), false, "abrindo o Gerenciador de Credenciais…", "opening Credential Manager…", .{})
    else
        app.st.showToast(nowMs(), false, "abrindo o chaveiro…", "opening the keyring…", .{});
    return true;
}

/// O token da conta escolhida voltou do chaveiro (ou não).
fn finishSwitch(app: *App, token: ?[:0]u8, id: types.Id, falha: Falha) void {
    const t = token orelse {
        if (!lookup_wanted) return;
        const msg = i18n.tr("Não achei o token dessa conta no chaveiro.", "Couldn't find that account's token in the keyring.");
        return switch (falha) {
            .aviso => app.st.showToast(nowMs(), true, "não achei o token dessa conta no chaveiro", "couldn't find that account's token in the keyring", .{}),
            .tela_login => app.login.fail(msg),
            .ir_ao_login => toLogin(app),
        };
    };
    // A pessoa fez outra coisa enquanto isso (entrou com outro token, saiu), ou a conta
    // saiu da lista: a troca não acontece mais.
    if (!lookup_wanted or accounts_store.list.find(id) == null) return discardToken(t);
    prev_account = accounts_store.session;
    app.stopNet();
    app.resetSession();
    accounts_store.session = 0;
    app.last_notice_len = 0;
    token_source = .{ .saved = id };
    accounts_store.list.active = id;
    accounts_store.save();
    app.login.begin(.connecting);
    app.login.t = 10;
    app.startReal(t) catch {
        discardToken(t);
        app.login.fail(i18n.tr("Não consegui iniciar a conexão.", "Couldn't start the connection."));
    };
}

/// Esquece uma conta guardada: token, lugar na lista e o cache dela.
fn forget(id: types.Id) void {
    const a = accounts_store.list.find(id) orelse return;
    const acc = a.*;
    // A conta aberta não grava mais nada no cache (que vai ser apagado).
    if (id == accounts_store.session) {
        msg_cache.detach();
        gif_clips.detach();
        @import("ui/historicos_dados.zig").detach();
    }
    accounts_store.forgetToken(&acc);
    _ = accounts_store.list.remove(id);
    accounts_store.save();
    msg_cache.removeAccount(id);
    // Os cookies do discord.com dessa conta (net/identidade.zig).
    identidade.esquecerConta(id);
    gif_clips.removeAccount(id);
    @import("ui/historicos_dados.zig").removerConta(id);
    if (prev_account == id) prev_account = 0;
}

/// As contas guardadas que a tela de login oferece: todas menos a aberta.
pub fn others(buf: []*const accounts.Account) []const *const accounts.Account {
    var n: usize = 0;
    for (accounts_store.list.slice()) |*a| {
        if (a.id == accounts_store.session or n == buf.len) continue;
        buf[n] = a;
        n += 1;
    }
    return buf[0..n];
}

/// O READY trouxe um token novo e a primeira sessão ainda não guardou a conta: `ready`
/// cuida dele junto.
var renovado_pendente = false;

/// O READY trouxe um token novo (net/discord.zig `refreshToken`), que a conexão já usa.
/// Numa sessão já aberta (o READY de uma reconexão), guarda agora; na primeira, `ready`
/// guarda junto com a conta.
pub fn readyComTokenNovo(app: *App, me: types.Id) void {
    if (accounts_store.session != 0 and accounts_store.session == me) tokenRenovado(app) else renovado_pendente = true;
}

/// O token da conexão (o novo) vai para onde o de antes estava guardado.
fn tokenRenovado(app: *App) void {
    if (app.net != .real) return;
    tokenNovo(app, app.net.real.token);
}

/// A senha mudou (ou a autenticação em duas etapas foi ligada ou desligada): o Discord
/// deu outro token e o de antes deixou de valer. A conexão já usa o novo
/// (net/seguranca_net.zig); aqui ele vai para onde o de antes estava guardado (o chaveiro,
/// o Gerenciador de Credenciais ou o arquivo), senão a próxima abertura entraria com o
/// velho e seria recusada. O LARPER_TOKEN nunca é guardado: o aviso diz para trocá-lo.
pub fn tokenNovo(app: *App, token: []const u8) void {
    const me = app.store.me;
    switch (token_source) {
        .env => {
            // Reabrir depois de uma atualização entra com o novo (platform/token_env.zig).
            token_env.trocar(token);
            return app.st.showToast(nowMs(), true, "o token mudou: troque o LARPER_TOKEN, o antigo não vale mais", "the token changed: replace LARPER_TOKEN, the old one no longer works", .{});
        },
        .none => return,
        .legacy, .saved, .typed => {},
    }
    const list = &accounts_store.list;
    // Sem o "Lembrar": não estava guardado, e o novo também só vale nesta sessão.
    const acc = list.find(me) orelse return;
    const was_legacy = acc.legacy;
    if (accounts_store.storeToken(me, token) == .failed)
        return app.st.showToast(nowMs(), true, "não consegui guardar o token novo: na próxima abertura, entre de novo", "couldn't save the new token: sign in again next time", .{});
    // A entrada antiga (de antes das várias contas) era desta conta: a nova substitui.
    if (was_legacy) {
        discord.forgetToken();
        acc.legacy = false;
    }
    token_source = .{ .saved = me };
    accounts_store.save();
}

/// O Discord encerrou a sessão de vez. `token_dead`: recusou o token, que não volta
/// a valer. Guardado, o app só tentaria de novo a cada abertura: outro login recusado
/// à toa para uma conta que acabou de chamar atenção.
pub fn sessionRefused(app: *App, token_dead: bool, msg: []const u8) void {
    app.stopNet();
    app.resetSession();
    if (token_dead) {
        switch (token_source) {
            .saved => |id| forget(id),
            .legacy => {
                discord.forgetToken();
                forget(accounts_store.session);
            },
            .typed => forget(accounts_store.session),
            .none, .env => {},
        }
        token_source = .none;
    }
    accounts_store.session = 0;
    app.login.fail(msg);
}

/// READY: a conta entrou. Atualiza a lista de contas (nome e foto do
/// READY) e, se veio do login com "Lembrar", guarda o token dela.
pub fn ready(app: *App) void {
    const me = app.store.me;
    const list = &accounts_store.list;
    msg_cache.setAccount(if (app.store.demo) 0 else me);
    gif_clips.setAccount(if (app.store.demo) 0 else me);
    @import("app_historicos.zig").conta(app, me);
    const renovado = renovado_pendente;
    renovado_pendente = false;
    if (app.store.demo) {
        // (No QA a troca de conta entra na demonstração: fica a escolhida.)
        if (list.find(accounts_store.session) == null) accounts_store.session = me;
        return;
    }
    accounts_store.session = me;
    // O token renovado no READY: depois de a conta estar na lista. O do login (`typed`)
    // já é guardado aqui embaixo, e o que se guarda é o da conexão, que já é o novo.
    defer if (renovado and token_source != .typed) tokenRenovado(app);
    const u = app.store.user(me);
    const name = if (u) |x| x.name else app.store.me_username orelse "?";
    const avatar = if (u) |x| x.avatar orelse "" else "";
    switch (token_source) {
        // LARPER_TOKEN nunca é guardado; só atualiza quem já estava na lista.
        .none, .env => if (list.find(me)) |a| {
            a.setName(name);
            a.setAvatar(avatar);
            accounts_store.save();
        },
        .legacy => {
            _ = list.upsert(me, name, avatar, true);
            list.active = me;
            accounts_store.save();
        },
        .saved => |id| {
            const legacy = if (list.find(id)) |a| a.legacy else false;
            // O token guardado era de outra conta (trocou de conta por fora).
            if (id != me) _ = list.remove(id);
            _ = list.upsert(me, name, avatar, legacy);
            list.active = me;
            accounts_store.save();
        },
        .typed => if (app.save_token and app.net == .real) {
            app.save_token = false;
            if (list.find(me) == null and list.len == accounts.max_accounts)
                return app.st.showToast(nowMs(), true, "já tem 8 contas guardadas; remova uma para guardar esta", "8 accounts saved already; remove one to save this one", .{});
            const was_legacy = if (list.find(me)) |a| a.legacy else false;
            switch (accounts_store.storeToken(me, app.net.real.token)) {
                // No Windows o "chaveiro" é o Gerenciador de Credenciais; o arquivo fica na pasta de verdade.
                .keyring => if (sys.windows)
                    app.st.showToast(nowMs(), false, "token guardado no Gerenciador de Credenciais", "token saved to Credential Manager", .{})
                else
                    app.st.showToast(nowMs(), false, "token guardado no chaveiro do sistema", "token saved to the system keyring", .{}),
                .file => {
                    var pb: [512]u8 = undefined;
                    const dir: []u8 = if (fsutil.configPath(&pb, "tokens")) |path| pb[0..path.len] else pb[0..0];
                    // Só para mostrar: no Windows, com a barra do sistema.
                    if (sys.windows) std.mem.replaceScalar(u8, dir, '/', '\\');
                    app.st.showToast(nowMs(), false, "token guardado em {s}", "token saved to {s}", .{dir});
                },
                .failed => return app.st.showToast(nowMs(), true, "não consegui guardar o token", "couldn't save the token", .{}),
            }
            // A entrada antiga era desta conta: a nova substitui.
            if (was_legacy) discord.forgetToken();
            _ = list.upsert(me, name, avatar, false);
            list.active = me;
            accounts_store.save();
        },
    }
}
