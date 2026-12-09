//! Os gatilhos do lado do app (core/gatilhos.zig decide): monta os fatos com os eventos que
//! já chegam (antes do Store aplicar, para ter o "antes" de quem está em cada call e do
//! status de cada um) e faz o que a regra pede. Tudo local: notificação, aviso dentro do
//! app, som, o mascote, abrir o canal, piscar a janela e, só com "Comandos nos gatilhos"
//! ligado, rodar o comando da regra (sem shell, os argumentos separados). Nada vai para o
//! Discord.
//!
//! Sem regra ligada, cada evento custa uma comparação. Logo depois de conectar, a presença
//! de todos os amigos chega de uma vez: "ficou online" e "jogando" esperam `aquecer_ms`
//! para não avisar de todo mundo que já estava online.
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const ev = @import("core/event.zig");
const types = @import("core/types.zig");
const g = @import("core/gatilhos.zig");
const filtros = @import("core/filtros.zig");
const app_notificacao = @import("app_notificacao.zig");
const avisos_app = @import("ui/avisos_app.zig");
const voz_audio = @import("net/voz_audio.zig");
const i18n = @import("ui/i18n.zig");
const sys = @import("platform/sys.zig");
const nowMs = @import("net/fake_gateway.zig").nowMs;
const Id = types.Id;

/// Depois de conectar, a presença de todo mundo chega junta (READY_SUPPLEMENTAL).
pub const aquecer_ms: i64 = 20_000;
var aquecendo_ate: i64 = 0;

/// Quantas vezes algum gatilho avisou (o QA e o registro conferem).
pub var disparos: u32 = 0;

fn lista(app: *App) *g.Lista {
    return &app.st.gatilhos;
}

/// Tem regra ligada de alguma destas condições? (Sem nenhuma, nada é montado.)
fn quer(app: *App, quais: []const g.Quando) bool {
    if (!app.st.settings.triggers or !app.store.ready) return false;
    for (lista(app).regras.items) |r| {
        if (!r.ligada) continue;
        if (std.mem.indexOfScalar(g.Quando, quais, r.quando) != null) return true;
    }
    return false;
}

fn contexto(app: *App) g.Contexto {
    const focada = app.windowFocused();
    return .{
        .agora_ms = nowMs(),
        .eu = app.store.me,
        .canal_aberto = if (focada) app.st.activeChannel() orelse 0 else 0,
        .canal_voz = app.st.voice orelse 0,
    };
}

// --- Os fatos ---------------------------------------------------------------------

/// Antes do Store: quem está em cada call e o status de cada um ainda são os de antes.
pub fn antes(app: *App, e: ev.Event) void {
    switch (e) {
        .ready => |r| if (!r.cached) {
            aquecendo_ate = nowMs() + aquecer_ms;
        },
        .voice_state => |v| if (quer(app, &.{ .juntos, .lotou, .vaga, .live })) voz(app, v.user, v.channel orelse 0, v.flags, v.guild),
        .presence_update => |p| presenca(app, p.user, p.status, p.activities),
        .reaction => |r| if (r.add) reacao(app, r.channel, r.id, r.user, r.message_author, r.emoji),
        else => {},
    }
}

const max_membros = 256;

fn copiar(buf: *[max_membros + 1]Id, lista_: []const Id) []Id {
    const k = @min(lista_.len, max_membros);
    @memcpy(buf[0..k], lista_[0..k]);
    return buf[0..k];
}

fn voz(app: *App, user: Id, novo: Id, flags: ev.VoiceFlags, guild: Id) void {
    if (user == app.store.me) return;
    const velho = app.store.voiceChannelOf(user, guild);
    const ctx = contexto(app);
    if (velho != novo) {
        if (velho != 0) if (app.store.channel(velho)) |cs| {
            var ba: [max_membros + 1]Id = undefined;
            var bd: [max_membros + 1]Id = undefined;
            const a = copiar(&ba, cs.voice_members.items);
            var nd: usize = 0;
            for (a) |x| if (x != user) {
                bd[nd] = x;
                nd += 1;
            };
            const f: g.Fato = .{ .voz = .{ .canal = velho, .servidor = cs.info.guild, .quem = user, .antes = a, .depois = bd[0..nd], .limite = cs.info.user_limit } };
            if (g.avaliar(lista(app), f, ctx)) |i| disparar(app, i, f);
        };
        if (novo != 0) if (app.store.channel(novo)) |cs| {
            var ba: [max_membros + 1]Id = undefined;
            var bd: [max_membros + 1]Id = undefined;
            const a = copiar(&ba, cs.voice_members.items);
            @memcpy(bd[0..a.len], a);
            bd[a.len] = user;
            const f: g.Fato = .{ .voz = .{ .canal = novo, .servidor = cs.info.guild, .quem = user, .antes = a, .depois = bd[0 .. a.len + 1], .limite = cs.info.user_limit } };
            if (g.avaliar(lista(app), f, ctx)) |i| disparar(app, i, f);
        };
    }
    // Começou a transmitir (ou entrou já transmitindo).
    if (novo != 0 and flags.self_stream and !(velho == novo and app.store.voiceFlags(user).self_stream)) {
        const f: g.Fato = .{ .live = .{ .quem = user, .canal = novo, .servidor = app.store.guildOfChannel(novo) } };
        if (g.avaliar(lista(app), f, ctx)) |i| disparar(app, i, f);
    }
}

fn presenca(app: *App, user: Id, status: types.Status, atividades: ?[]types.Activity) void {
    if (user == app.store.me or !quer(app, &.{ .online, .jogando }) or nowMs() < aquecendo_ate) return;
    const amigo = app.store.relationship(user) == .friend;
    if (quer(app, &.{.online})) {
        const antes_st: types.Status = if (app.store.user(user)) |u| u.status else .offline;
        if (antes_st == .offline and status != .offline) {
            const f: g.Fato = .{ .online = .{ .quem = user, .amigo = amigo } };
            if (g.avaliar(lista(app), f, contexto(app))) |i| disparar(app, i, f);
        }
    }
    // Um jogo novo de um amigo: quantos amigos jogavam esse jogo antes e agora.
    const novas = atividades orelse return;
    if (!amigo or !quer(app, &.{.jogando})) return;
    const velhas: []const types.Activity = app.store.activities.get(user) orelse &.{};
    for (novas) |a| {
        if (a.kind != 0 or a.name.len == 0) continue;
        if (joga(velhas, a.name)) continue;
        var n: u16 = 0;
        var it = app.store.relationships.iterator();
        while (it.next()) |kv| {
            if (kv.value_ptr.* != .friend or kv.key_ptr.* == user) continue;
            if (app.store.activities.get(kv.key_ptr.*)) |acts| if (joga(acts, a.name)) {
                n +|= 1;
            };
        }
        const f: g.Fato = .{ .jogo = .{ .quem = user, .nome = a.name, .antes = n, .depois = n +| 1 } };
        if (g.avaliar(lista(app), f, contexto(app))) |i| disparar(app, i, f);
    }
}

fn joga(acts: []const types.Activity, nome: []const u8) bool {
    for (acts) |a| if (a.kind == 0 and std.mem.eql(u8, a.name, nome)) return true;
    return false;
}

var emoji_buf: [64]u8 = undefined;
var emoji_len: usize = 0;

fn reacao(app: *App, canal: Id, msg: Id, user: Id, autor_ev: Id, emoji: types.Reaction) void {
    if (user == app.store.me or !quer(app, &.{.reacao})) return;
    // O Discord diz de quem é a mensagem no ADD; sem isso, a que o Store tem.
    const autor = if (autor_ev != 0) autor_ev else if (app.store.findAny(msg)) |x| x.m.msg.author else 0;
    const f: g.Fato = .{ .reacao = .{ .canal = canal, .servidor = app.store.guildOfChannel(canal), .quem = user, .minha = autor == app.store.me and autor != 0 } };
    // O personalizado vira `:nome:` (a notificação não desenha a imagem dele).
    const nome = emoji.text();
    const e = std.fmt.bufPrint(&emoji_buf, "{s}{s}{s}", .{ if (emoji.custom != 0) ":" else "", nome, if (emoji.custom != 0) ":" else "" }) catch emoji_buf[0..0];
    emoji_len = e.len;
    if (g.avaliar(lista(app), f, contexto(app))) |i| disparar(app, i, f);
}

/// Uma mensagem de outra pessoa (app.zig `incoming`, antes do Store): a ignorada ou
/// filtrada não dispara.
pub fn mensagem(app: *App, m: types.Message, guild: Id, escondida: bool) void {
    if (escondida or !quer(app, &.{.mensagem})) return;
    const ch = app.store.mentionFacts(guild, &m);
    const f: g.Fato = .{ .mensagem = .{ .canal = m.channel, .servidor = guild, .autor = m.author, .texto = m.content, .minha = ch.me, .todos = ch.everyone, .cargo = ch.role } };
    msg_atual = m.id;
    if (g.avaliar(lista(app), f, contexto(app))) |i| disparar(app, i, f);
}

/// A mensagem que disparou (o clique no aviso abre nela).
var msg_atual: Id = 0;

// --- O que a regra faz ------------------------------------------------------------

/// O nome da condição (o título quando a regra não tem nome).
pub fn nomeDaCondicao(q: g.Quando) []const u8 {
    return switch (q) {
        .mensagem => i18n.tr("Mensagem", "Message"),
        .juntos => i18n.tr("Juntos numa call", "Together in a call"),
        .lotou => i18n.tr("Call cheia de gente", "Busy call"),
        .vaga => i18n.tr("Abriu vaga", "A slot opened"),
        .live => i18n.tr("Transmissão", "Go Live"),
        .online => i18n.tr("Ficou online", "Came online"),
        .jogando => i18n.tr("Amigos jogando", "Friends playing"),
        .reacao => i18n.tr("Reação", "Reaction"),
    };
}

fn nomeDe(app: *App, guild: Id, user: Id) []const u8 {
    return app.store.nameIn(guild, user) orelse if (app.store.user(user)) |u| u.name else "?";
}

fn nomeCanal(app: *App, canal: Id) []const u8 {
    return if (app.store.channel(canal)) |cs| cs.info.name else "?";
}

/// O texto do aviso de um fato (em `buf`).
fn corpoDe(app: *App, buf: []u8, r: *const g.Regra, f: g.Fato) []const u8 {
    return switch (f) {
        .mensagem => |m| blk: {
            if (!app_notificacao.mostraTexto(app)) break :blk i18n.tr("Mensagem nova", "New message");
            const quem = nomeDe(app, m.servidor, m.autor);
            const onde = if (m.servidor == 0) "" else nomeCanal(app, m.canal);
            const texto = if (m.texto.len > 0) m.texto else i18n.tr("[anexo]", "[attachment]");
            break :blk if (onde.len > 0)
                i18n.fmt(buf, "{s} em #{s}: {s}", "{s} in #{s}: {s}", .{ quem, onde, cortar(texto, 160) })
            else
                i18n.fmt(buf, "{s}: {s}", "{s}: {s}", .{ quem, cortar(texto, 160) });
        },
        .voz => |v| switch (r.quando) {
            .juntos => blk: {
                var nb: [200]u8 = undefined;
                break :blk i18n.fmt(buf, "{s} em {s}", "{s} in {s}", .{ nomesDe(app, &nb, v.servidor, r.pessoas()), nomeCanal(app, v.canal) });
            },
            .lotou => i18n.fmt(buf, "{d} pessoas em {s}", "{d} people in {s}", .{ v.depois.len, nomeCanal(app, v.canal) }),
            else => i18n.fmt(buf, "Abriu uma vaga em {s} ({d}/{d})", "A slot opened in {s} ({d}/{d})", .{ nomeCanal(app, v.canal), v.depois.len, v.limite }),
        },
        .live => |l| i18n.fmt(buf, "{s} começou uma transmissão em {s}", "{s} started streaming in {s}", .{ nomeDe(app, l.servidor, l.quem), nomeCanal(app, l.canal) }),
        .online => |o| i18n.fmt(buf, "{s} está online", "{s} is online", .{nomeDe(app, 0, o.quem)}),
        .jogo => |j| i18n.fmt(buf, "{d} amigos jogando {s}", "{d} friends playing {s}", .{ j.depois, cortar(j.nome, 80) }),
        .reacao => |x| i18n.fmt(buf, "{s} reagiu à sua mensagem com {s}", "{s} reacted to your message with {s}", .{ nomeDe(app, x.servidor, x.quem), emoji_buf[0..emoji_len] }),
    };
}

/// "kaio e juan", "kaio, juan e ana".
fn nomesDe(app: *App, buf: []u8, guild: Id, quem: []const Id) []const u8 {
    var len: usize = 0;
    for (quem, 0..) |id, k| {
        const sep: []const u8 = if (k == 0) "" else if (k + 1 == quem.len) i18n.tr(" e ", " and ") else ", ";
        for ([_][]const u8{ sep, nomeDe(app, guild, id) }) |parte| {
            const p = cortar(parte, buf.len - len);
            @memcpy(buf[len..][0..p.len], p);
            len += p.len;
        }
    }
    return buf[0..len];
}

fn cortar(s: []const u8, max: usize) []const u8 {
    if (s.len <= max) return s;
    var k = max;
    while (k > 0 and (s[k] & 0xC0) == 0x80) k -= 1;
    return s[0..k];
}

/// Quem aparece na foto do aviso (0: o sino).
fn pessoaDe(r: *const g.Regra, f: g.Fato) Id {
    return switch (f) {
        .mensagem, .live, .online, .reacao => f.autor(),
        .voz => if (r.quando == .juntos) f.autor() else 0,
        .jogo => 0,
    };
}

fn disparar(app: *App, i: usize, f: g.Fato) void {
    const r = &lista(app).regras.items[i];
    var cb: [400]u8 = undefined;
    const corpo = corpoDe(app, &cb, r, f);
    const canal = f.canal();
    const alvo_msg: Id = if (f == .mensagem) msg_atual else 0;
    disparos +%= 1;
    if (app.opts.stats) std.log.info("gatilho: \"{s}\" ({s}) disparou", .{ r.nome.slice(), r.quando.chave() });
    fazer(app, r, titulo(r), corpo, canal, alvo_msg, pessoaDe(r, f), f.servidor(), false);
}

fn titulo(r: *const g.Regra) []const u8 {
    return if (r.nome.len > 0) r.nome.slice() else nomeDaCondicao(r.quando);
}

/// "Testar" no editor: faz o que a regra pede, com um texto de exemplo, sem esperar a
/// espera dela. A notificação sai mesmo com a janela em foco (é para ver como fica); abrir
/// o canal fica de fora (não há fato nenhum).
pub fn testar(app: *App, i: usize) void {
    if (i >= lista(app).regras.items.len) return;
    const r = &lista(app).regras.items[i];
    const corpo = i18n.tr("Teste: é assim que este gatilho avisa.", "Test: this is how this trigger alerts you.");
    fazer(app, r, titulo(r), corpo, 0, 0, if (r.n_quem > 0) r.quem[0] else 0, 0, true);
}

fn fazer(app: *App, r: *const g.Regra, tit: []const u8, corpo: []const u8, canal: Id, msg: Id, pessoa: Id, servidor: Id, teste: bool) void {
    const a = r.acoes;
    const flags = app.win.flags();
    const escondida = flags & c.SDL_WINDOW_HIDDEN != 0;
    const focada = app.windowFocused();
    const agora = nowMs();
    if (a.som) voz_audio.play(.trigger);
    if (a.aviso and !escondida) avisos_app.mostrar(.{ .titulo = tit, .corpo = corpo, .canal = canal, .msg = msg, .pessoa = pessoa, .servidor = servidor }, agora);
    if (a.notificacao and (teste or !focada)) app_notificacao.gatilho(app, tit, corpo, .{ .canal = canal, .msg = msg }, pessoa, servidor, a.som);
    if (a.mascote) @import("ui/mascote_pet.zig").onPing(agora);
    if (a.piscar and !escondida and (teste or !focada)) _ = c.SDL_FlashWindow(app.win.window, if (teste) c.SDL_FLASH_BRIEFLY else c.SDL_FLASH_UNTIL_FOCUSED);
    if (a.abrir and canal != 0 and !teste) app.handle(.{ .select_channel = canal });
    if (a.comando and app.st.settings.trigger_commands) rodar(app, r.comando.slice(), tit, corpo);
}

// --- O comando --------------------------------------------------------------------

var processos: [4]?*c.SDL_Process = @splat(null);
/// Quantos comandos já rodaram (o QA confere).
pub var comandos: u32 = 0;

/// Roda o comando da regra: programa e argumentos sem shell, o título e o texto em
/// `{titulo}`/`{texto}` (cada um continua um argumento só). No QA e nos prints, nada roda.
fn rodar(app: *App, comando: []const u8, tit: []const u8, corpo: []const u8) void {
    if (app.opts.qa or app.opts.shot != null or comptime sys.web) return;
    recolher();
    const livre = for (&processos) |*p| {
        if (p.* == null) break p;
    } else {
        app.st.showToast(nowMs(), true, "comandos demais rodando ao mesmo tempo", "too many commands running at once", .{});
        return;
    };
    var buf: [2048]u8 = undefined;
    var args: [g.max_args][]const u8 = undefined;
    const lista_args = g.argumentos(&buf, &args, comando, tit, corpo) orelse {
        app.st.showToast(nowMs(), true, "o comando do gatilho está vazio ou é grande demais", "the trigger's command is empty or too long", .{});
        return;
    };
    // Cada argumento terminado em zero, e a lista em nulo, como o SDL pede.
    var zbuf: [2048 + g.max_args]u8 = undefined;
    var ptrs: [g.max_args + 1]?[*:0]const u8 = @splat(null);
    var at: usize = 0;
    for (lista_args, 0..) |s, k| {
        @memcpy(zbuf[at..][0..s.len], s);
        zbuf[at + s.len] = 0;
        ptrs[k] = @ptrCast(zbuf[at..].ptr);
        at += s.len + 1;
    }
    const proc = c.SDL_CreateProcess(@ptrCast(&ptrs), false) orelse {
        app.st.showToast(nowMs(), true, "não deu para rodar o comando do gatilho: {s}", "couldn't run the trigger's command: {s}", .{lista_args[0]});
        return;
    };
    livre.* = proc;
    comandos +%= 1;
}

/// Recolhe os comandos que terminaram (sem deixar processo zumbi). A cada volta do laço.
pub fn recolher() void {
    for (&processos) |*p| if (p.*) |proc| {
        if (c.SDL_WaitProcess(proc, false, null)) {
            c.SDL_DestroyProcess(proc);
            p.* = null;
        }
    };
}

/// Algum comando ainda rodando? (O laço só recolhe quando tem.)
pub fn rodando() bool {
    for (processos) |p| if (p != null) return true;
    return false;
}
