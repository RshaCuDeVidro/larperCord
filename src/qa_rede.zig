//! QA da rede de verdade (QA_SUITE=rede, tools/qa_rede.sh): o net/discord.zig inteiro
//! (WebSocket, zlib-stream, IDENTIFY, heartbeat, RESUME, op 7 e op 9, READY, REST e o 429)
//! contra o Discord de mentira de tools/discord_falso.py, em 127.0.0.1. As outras baterias
//! trocam a rede inteira pelo net/fake_gateway.zig; aqui só o endereço muda.
//!
//! As checagens olham o efeito no app (Store, tela de entrada) e perguntam ao servidor o
//! que chegou nele (`/ctl/check/...`, o porquê de uma falha sai no fim do tools/qa_rede.sh).
//! Os comandos ao servidor (mandar um evento, fechar o socket, parar o ACK) vão pela mesma
//! porta, em `/ctl/...`. Só existe no executável de debug do QA (net/enderecos.zig).
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const R = @import("qa_runner.zig");
const Op = R.Op;
const types = @import("core/types.zig");
const enderecos = @import("net/enderecos.zig");
const app_accounts = @import("app_accounts.zig");
const gw = @import("net/fake_gateway.zig");
const qa = @import("ui/qa.zig");
const Id = types.Id;

comptime {
    std.debug.assert(enderecos.pode_trocar);
}

// Os mesmos de tools/discord_falso.py.
const me: Id = 1180000000000000001;
const bia: Id = 1180000000000000002;
const guild: Id = 1190000000000000010;
const geral: Id = 1190000000000000012;
const limite: Id = 1190000000000000013;
const dm: Id = 1190000000000000020;
const voz: Id = 1190000000000000014;
/// Categoria e canal que o Discord esconde (core/canal_oculto.zig): nunca entram. Os dois
/// de voz escondidos (o Caio está no primeiro) só entram com "Mostrar canais ocultos".
const oculta_cat: Id = 1190000000000000015;
const oculto: Id = 1190000000000000016;
const oculto_voz: Id = 1190000000000000017;
const oculto_vazio: Id = 1190000000000000018;
const caio: Id = 1180000000000000003;
const bot: Id = 1180000000000000004;
const bot2: Id = 1180000000000000005;

/// O app abre na conta do Discord de mentira, com o net/discord.zig de verdade. Recusa
/// qualquer endereço fora de http://127.0.0.1:<porta> e qualquer token que não seja o de
/// mentira: um token de verdade no LARPER_TOKEN nunca sai daqui.
pub fn comecar(app: *App) !void {
    const base = std.mem.span(c.SDL_getenv("LARPER_QA_DISCORD") orelse {
        std.log.err("QA_SUITE=rede precisa de LARPER_QA_DISCORD=http://127.0.0.1:<porta> (tools/qa_rede.sh)", .{});
        return error.QaRede;
    });
    if (!enderecos.usarLocal(base)) {
        std.log.err("LARPER_QA_DISCORD recusado: só http://127.0.0.1:<porta>", .{});
        return error.QaRede;
    }
    const token = app_accounts.envStartupToken() orelse {
        std.log.err("QA_SUITE=rede precisa do token de mentira no LARPER_TOKEN (tools/qa_rede.sh)", .{});
        return error.QaRede;
    };
    if (!std.mem.eql(u8, token, enderecos.token_qa)) {
        std.crypto.secureZero(u8, token);
        std.heap.c_allocator.free(token);
        std.log.err("QA_SUITE=rede só aceita o token de mentira fixo (net/enderecos.zig)", .{});
        return error.QaRede;
    }
    try app.startReal(token);
    app.login.begin(.connecting);
}

// --- O canal de controle -----------------------------------------------------------------

const Resp = struct {
    buf: [8192]u8 = undefined,
    len: usize = 0,

    fn body(r: *const Resp) []const u8 {
        return r.buf[0..r.len];
    }
};

fn writeCb(ptr: [*c]u8, size: usize, n: usize, ud: ?*anyopaque) callconv(.c) usize {
    const r: *Resp = @ptrCast(@alignCast(ud.?));
    const k = size * n;
    const take = @min(k, r.buf.len - r.len);
    @memcpy(r.buf[r.len..][0..take], ptr[0..take]);
    r.len += take;
    return k;
}

/// GET num caminho do servidor de mentira; true = respondeu 200.
fn pedir(path: []const u8, r: *Resp) bool {
    @import("ui/images.zig").curlGlobalInit();
    var ub: [512]u8 = undefined;
    const url = std.fmt.bufPrintSentinel(&ub, "{s}{s}", .{ enderecos.baseLocal(), path }, 0) catch return false;
    const h = c.curl_easy_init() orelse return false;
    defer c.curl_easy_cleanup(h);
    _ = c.curl_easy_setopt(h, c.CURLOPT_URL, url.ptr);
    _ = c.curl_easy_setopt(h, c.CURLOPT_PROTOCOLS_STR, "http");
    _ = c.curl_easy_setopt(h, c.CURLOPT_PROXY, "");
    _ = c.curl_easy_setopt(h, c.CURLOPT_NOSIGNAL, @as(c_long, 1));
    _ = c.curl_easy_setopt(h, c.CURLOPT_TIMEOUT_MS, @as(c_long, 3000));
    _ = c.curl_easy_setopt(h, c.CURLOPT_WRITEFUNCTION, writeCb);
    _ = c.curl_easy_setopt(h, c.CURLOPT_WRITEDATA, r);
    if (c.curl_easy_perform(h) != c.CURLE_OK) return false;
    var status: c_long = 0;
    _ = c.curl_easy_getinfo(h, c.CURLINFO_RESPONSE_CODE, &status);
    return status == 200;
}

/// `{"ok": true, ...}` na resposta.
fn respostaOk(r: *const Resp) bool {
    const parsed = std.json.parseFromSlice(std.json.Value, std.heap.c_allocator, r.body(), .{}) catch return false;
    defer parsed.deinit();
    const v = if (parsed.value == .object) parsed.value.object.get("ok") else null;
    return if (v) |x| x == .bool and x.bool else false;
}

/// Uma pergunta ao servidor a cada 100 ms no máximo (a checagem roda a cada quadro).
var ultimo_ms: i64 = 0;
var ultimo_path: []const u8 = "";

fn checar(path: []const u8) bool {
    const t = gw.monoMs();
    if (ultimo_path.ptr == path.ptr and t - ultimo_ms < 100) return false;
    ultimo_ms = t;
    ultimo_path = path;
    var r: Resp = .{};
    return pedir(path, &r) and respostaOk(&r);
}

fn pergunta(comptime path: []const u8) *const fn (*App) bool {
    return struct {
        fn f(_: *App) bool {
            return checar(path);
        }
    }.f;
}

/// Um comando ao servidor, como uma etapa que passa quando ele aceita.
fn manda(comptime nome: []const u8, comptime path: []const u8) Op {
    return .{ .expect = .{ .name = nome, .check = struct {
        fn f(_: *App) bool {
            var r: Resp = .{};
            return pedir(path, &r) and respostaOk(&r);
        }
    }.f } };
}

fn ctl(comptime fmt: []const u8, args: anytype) []const u8 {
    return comptime std.fmt.comptimePrint(fmt, args);
}

// --- Ajudantes ---------------------------------------------------------------------------

fn s(name: []const u8) Op {
    return .{ .section = name };
}
fn click(k: []const u8) Op {
    return .{ .click = .{ .mark = k } };
}
fn expect(name: []const u8, f: *const fn (*App) bool) Op {
    return .{ .expect = .{ .name = name, .check = f } };
}
fn expectT(name: []const u8, f: *const fn (*App) bool, ms: u32) Op {
    return .{ .expect = .{ .name = name, .check = f, .timeout_ms = ms } };
}
fn key(k: c_int) Op {
    return .{ .key = .{ .key = k } };
}

/// Posição da mensagem com esse texto no canal (null = não está).
fn achar(app: *App, ch: Id, texto: []const u8) ?usize {
    const cs = app.store.channel(ch) orelse return null;
    for (cs.messages.items, 0..) |*m, i| if (std.mem.eql(u8, m.msg.content, texto)) return i;
    return null;
}

fn quantas(app: *App, ch: Id, texto: []const u8) usize {
    const cs = app.store.channel(ch) orelse return 0;
    var n: usize = 0;
    for (cs.messages.items) |*m| {
        if (std.mem.eql(u8, m.msg.content, texto)) n += 1;
    }
    return n;
}

fn temMsg(comptime ch: Id, comptime texto: []const u8) *const fn (*App) bool {
    return struct {
        fn f(app: *App) bool {
            const i = achar(app, ch, texto) orelse return false;
            const m = &app.store.channel(ch).?.messages.items[i];
            return !m.pending and m.msg.id != 0 and quantas(app, ch, texto) == 1;
        }
    }.f;
}

fn emOrdem(app: *App, ch: Id, textos: []const []const u8) bool {
    var antes: ?usize = null;
    for (textos) |t| {
        const i = achar(app, ch, t) orelse return false;
        if (antes) |a| if (i <= a) return false;
        antes = i;
    }
    return true;
}

// --- Checagens no app --------------------------------------------------------------------

fn pronto(app: *App) bool {
    return app.store.ready and !app.store.demo and app.store.me == me and app.store.connection == .ready and
        app.store.guild(guild) != null and app.store.channel(geral) != null and
        app.store.channel(limite) != null and app.store.channel(dm) != null and app.store.user(bia) != null;
}

fn semOcultos(app: *App) bool {
    return pronto(app) and app.store.channel(oculto) == null and app.store.channel(oculta_cat) == null and
        app.store.channel(oculto_voz) == null and app.store.channel(oculto_vazio) == null;
}

/// "Mostrar canais ocultos" ligado: vale no próximo READY (o op 9 abre uma sessão nova).
fn ligaOcultos(app: *App) void {
    app.st.settings.show_hidden_channels = true;
    @import("core/canal_oculto.zig").mostrar.store(true, .monotonic);
}

/// Com a opção: o de voz escondido com gente aparece na lista (cadeado, "Canal oculto" e o
/// Caio embaixo) dentro da categoria escondida; o vazio fica no Store mas fora da lista, e
/// o de texto nunca entra. Nenhum "__hidden__" no nome.
fn ocultosComGente(app: *App) bool {
    if (!pronto(app) or app.store.channel(oculto) != null) return false;
    const cs = app.store.channel(oculto_voz) orelse return false;
    const vazio = app.store.channel(oculto_vazio) orelse return false;
    const cat = app.store.channel(oculta_cat) orelse return false;
    if (!cs.info.hidden or !vazio.info.hidden or !cat.info.hidden) return false;
    const i18n = @import("ui/i18n.zig");
    if (!std.mem.eql(u8, cs.info.name, i18n.tr("Canal oculto", "Hidden channel"))) return false;
    if (std.mem.indexOf(u8, cat.info.name, "__") != null) return false;
    if (app.store.canAccess(&cs.info)) return false;
    if (std.mem.indexOfScalar(Id, cs.voice_members.items, caio) == null) return false;
    return qa.find(ctl("channel:{d}", .{oculto_voz})) != null and qa.find(ctl("locked:{d}", .{oculto_voz})) != null and
        qa.find(ctl("voice-member:{d}:{d}", .{ oculto_voz, caio })) != null and qa.find(ctl("category:{d}", .{oculta_cat})) != null and
        qa.find(ctl("channel:{d}", .{oculto_vazio})) == null;
}

/// Desligada de novo: some da lista na hora.
fn desligaOcultos(app: *App) void {
    app.st.settings.show_hidden_channels = false;
    @import("core/canal_oculto.zig").mostrar.store(false, .monotonic);
}

fn ocultosForaDaLista(_: *App) bool {
    return qa.find(ctl("channel:{d}", .{oculto_voz})) == null and qa.find(ctl("category:{d}", .{oculta_cat})) == null;
}

fn conectado(app: *App) bool {
    return app.store.ready and app.store.connection == .ready;
}

fn historicoGeral(app: *App) bool {
    if (app.st.activeChannel() != geral) return false;
    return emOrdem(app, geral, &.{ "primeira do histórico", "segunda do histórico", "terceira do histórico" });
}

fn historicoLimite(app: *App) bool {
    return app.st.activeChannel() == limite and achar(app, limite, "histórico depois do 429") != null;
}

const enviada = "mensagem do app pela rede";

/// O token que o READY traz no `auth_token` (/ctl/renova): também de mentira e sem pontos.
const token_renovado = "larper-qa-token-renovado-falso";
const depois_renovar = "mensagem com o token novo";
/// O segundo, do trecho em que a sessão só retoma com o token que a abriu.
const token_renovado2 = "larper-qa-token-renovado-dois-falso";

fn comTokenNovo2(app: *App) bool {
    return app.net == .real and std.mem.eql(u8, app.net.real.token, token_renovado2);
}

fn comTokenNovo(app: *App) bool {
    return app.net == .real and std.mem.eql(u8, app.net.real.token, token_renovado);
}

/// A conta continua aberta: nada de tela de entrada nem conexão desfeita.
fn naoSaiu(app: *App) bool {
    return app.net == .real and app.login.phase != .form and app.store.ready;
}

fn pendente(app: *App) bool {
    const i = achar(app, geral, enviada) orelse return false;
    return app.store.channel(geral).?.messages.items[i].pending;
}

fn confirmada(app: *App) bool {
    return temMsg(geral, enviada)(app);
}

fn rajada(app: *App) bool {
    var nomes: [30][16]u8 = undefined;
    var lista: [30][]const u8 = undefined;
    for (0..30) |i| lista[i] = std.fmt.bufPrint(&nomes[i], "rajada {d}", .{i + 1}) catch return false;
    return emOrdem(app, geral, &lista);
}

fn perdidas(app: *App) bool {
    return emOrdem(app, geral, &.{ "perdida 1", "perdida 2" }) and quantas(app, geral, "perdida 1") == 1;
}

/// O bot está no Store (como bot), na lista de #voz e desenhado embaixo do canal.
fn botNaCall(comptime uid: Id) *const fn (*App) bool {
    return struct {
        fn f(app: *App) bool {
            const u = app.store.user(uid) orelse return false;
            const cs = app.store.channel(voz) orelse return false;
            if (!u.bot or std.mem.indexOfScalar(Id, cs.voice_members.items, uid) == null) return false;
            return qa.find(ctl("voice-member:{d}:{d}", .{ voz, uid })) != null;
        }
    }.f;
}

/// Na call de `ch` para o app e na lista embaixo dele (a voz não conecta: o Discord de
/// mentira não tem servidor de voz), e em nenhuma outra linha.
fn naCall(comptime ch: Id) *const fn (*App) bool {
    return struct {
        fn f(app: *App) bool {
            if (app.st.voice != ch) return false;
            const cs = app.store.channel(ch) orelse return false;
            if (std.mem.indexOfScalar(Id, cs.voice_members.items, me) == null) return false;
            if (qa.find(ctl("voice-member:{d}:{d}", .{ ch, me })) == null) return false;
            inline for (.{ voz, oculto_voz, oculto_vazio }) |outro| if (outro != ch and qa.find(ctl("voice-member:{d}:{d}", .{ outro, me })) != null) return false;
            return true;
        }
    }.f;
}

/// Movidos para um canal de voz que o Discord esconde de nós, com "Mostrar canais ocultos"
/// desligado (a lista não tinha o canal): ele aparece, oculto (cadeado, "Canal oculto"), com
/// a gente embaixo. Na 0.8.3, a gente sumia da lista e a voz conectava.
fn movidoOculto(app: *App) bool {
    if (!naCall(oculto_vazio)(app)) return false;
    const cs = app.store.channel(oculto_vazio) orelse return false;
    const i18n = @import("ui/i18n.zig");
    if (!cs.info.hidden or !std.mem.eql(u8, cs.info.name, i18n.tr("Canal oculto", "Hidden channel"))) return false;
    return qa.find(ctl("channel:{d}", .{oculto_vazio})) != null and qa.find(ctl("locked:{d}", .{oculto_vazio})) != null;
}

/// De volta em #voz: o canal escondido, vazio e sem a gente, sai da lista.
fn voltouVoz(app: *App) bool {
    return naCall(voz)(app) and qa.find(ctl("channel:{d}", .{oculto_vazio})) == null;
}

/// O mudo e o surdo de verdade: os do app, os que a thread de voz lê na hora (voz_audio.sh) e
/// os do gateway (que o op 4 do READY numa sessão nova e a conexão de voz que abre depois
/// usam). O falso não mexe em nenhum.
fn reaisDesligados(app: *App) bool {
    const sh = &@import("net/voz_audio.zig").sh;
    if (app.st.muted or app.st.deafened or sh.self_mute.load(.acquire) or sh.self_deaf.load(.acquire)) return false;
    return app.net == .real and !app.net.real.voice_mute and !app.net.real.voice_deaf;
}

fn falsoLigado(app: *App) bool {
    return app.st.fake_deafened and !app.st.fake_muted and qa.find("voice-fake") != null and qa.find("voice-transmitting") == null;
}

/// O eco do liga chegou: a lista mostra a gente muda e surda, como os outros veem.
fn ecoDoLiga(app: *App) bool {
    const f = app.store.voiceFlags(me);
    return f.self_mute and f.self_deaf;
}

/// O eco do desliga chegou: a lista mostra a gente sem mudo nem surdo, e o falso apagado.
fn ecoDoDesliga(app: *App) bool {
    const f = app.store.voiceFlags(me);
    return !app.st.fake_deafened and !f.self_mute and !f.self_deaf;
}

/// Um eco atrasado (o nosso VOICE_STATE_UPDATE com mudo e surdo, depois do desliga) chegou:
/// a lista mostra, e nada dele foi parar no mudo e no surdo de verdade. Antes, o gateway
/// copiava os dois do eco e a próxima conexão de voz abria muda e surda de verdade.
fn ecoSemEfeito(app: *App) bool {
    const f = app.store.voiceFlags(me);
    return f.self_mute and f.self_deaf and !app.st.fake_deafened and reaisDesligados(app);
}

fn foraDaCall(app: *App) bool {
    if (app.st.voice != null) return false;
    const cs = app.store.channel(voz) orelse return false;
    return std.mem.indexOfScalar(Id, cs.voice_members.items, me) == null and qa.find(ctl("voice-member:{d}:{d}", .{ voz, me })) == null;
}

// --- Mensagens agendadas pela rede de verdade ---------------------------------------------

const agendada_post = "agendada confirmada pelo POST";
const agendada_captcha = "agendada com captcha";
const agendada_lenta = "agendada no modo lento";

/// O texto da caixa vai para "quando conectar" (conectado, sai na próxima volta do laço).
fn agendarCaixa(app: *App) void {
    @import("app_agendadas.zig").handle(app, .{ .agendar = .{ .due_ms = 0, .caixa = true } });
}

fn agendadaCom(app: *App, texto: []const u8) ?*const @import("core/agendadas.zig").Item {
    for (app.st.agendadas.items.items) |*it| if (std.mem.eql(u8, it.content, texto)) return it;
    return null;
}

fn agendadaNaLista(comptime texto: []const u8) *const fn (*App) bool {
    return struct {
        fn f(app: *App) bool {
            return agendadaCom(app, texto) != null;
        }
    }.f;
}

/// Saiu e a resposta 2xx do POST (sem o MESSAGE_CREATE, que não vem) a tirou da lista. Na
/// 0.8.4 de antes, ela ficava "enviando" até a espera virar "pode ter saído", e o "Enviar
/// agora" mandava de novo.
fn saiuPeloPost(app: *App) bool {
    return agendadaCom(app, agendada_post) == null and app.st.agendadas.items.items.len == 0;
}

/// O captcha não virou recusa final: no QA a janelinha não abre, então a rede larga o
/// pedido guardado e a agendada fica com o motivo do captcha, sem "pode ter ido". Na 0.8.4
/// de antes, o 400 já a marcava como recusada (HTTP 400) com o pedido ainda guardado para
/// repetir: resolvido o captcha, saía, e o "Enviar agora" mandava de novo.
fn ficouComCaptcha(app: *App) bool {
    const it = agendadaCom(app, agendada_captcha) orelse return false;
    return it.estado == .falhou and it.erro == .captcha and !it.tentou;
}

fn tiraCaptcha(app: *App) void {
    const it = agendadaCom(app, agendada_captcha) orelse return;
    @import("app_agendadas.zig").handle(app, .{ .cancelar = it.id });
}

/// O 429 do modo lento esperou e mandou de novo sozinho (a 0.8.4 de antes dava como falha).
fn saiuDepoisDoLento(app: *App) bool {
    return agendadaCom(app, agendada_lenta) == null and app.st.agendadas.items.items.len == 0;
}

// --- A busca enquanto digita e o 429 ------------------------------------------------------

const search = @import("ui/search.zig");
const depois_429_busca = "mensagem depois do 429 da busca";

fn abreBuscaDigitando(app: *App) void {
    app.last_notice_len = 0;
    app.st.settings.search_discord_typing = true;
    search.focusOrStart();
}

fn fechaBusca(_: *App) void {
    search.close();
}

/// A busca que saiu sozinha levou o 429 e ele voltou na hora: nada de "pediu calma" (a fila
/// da rede não esperou nem repetiu), nada de erro na tela, e ela espera a pausa.
fn busca429(app: *App) bool {
    const aviso = app.last_notice[0..app.last_notice_len];
    if (std.mem.indexOf(u8, aviso, "calma") != null or std.mem.indexOf(u8, aviso, "slow down") != null) return false;
    return search.autoPausedUntil() != 0 and search.source == .local and search.server == .idle and search.problem().len == 0;
}

fn naEntrada(app: *App) bool {
    const err = app.login.err_buf[0..app.login.err_len];
    return app.net == .none and app.login.phase == .form and std.mem.indexOf(u8, err, "4004") != null;
}

// --- O roteiro ---------------------------------------------------------------------------

pub const ops = [_]Op{
    s("rede: conectar"),
    expectT("conecta no Discord de mentira: READY com o servidor, os canais, a DM e a conta no Store", pronto, 10000),
    expect("os canais que o Discord esconde (flag 1 << 17, \"__hidden__\") não entram na lista", semOcultos),
    expectT("IDENTIFY do cliente web (properties, capabilities, compress false, presence, client_state) e a URL com zlib-stream", pergunta("/ctl/check/identify"), 3000),
    expectT("heartbeat no intervalo do HELLO, levando o último seq", pergunta("/ctl/check/heartbeat"), 4000),
    // Como o cliente web: a sessão de uso nasce antes do IDENTIFY e o op 41 anuncia a mesma.
    // O primeiro IDENTIFY saía sem ela, e o op 41 trazia uma sessão que o Discord nunca viu (#59).
    expectT("o primeiro IDENTIFY leva a sessão de uso (client_heartbeat_session_id) que o op 41 anuncia logo depois", pergunta("/ctl/check/sessao_uso"), 4000),

    s("rede: histórico"),
    click(ctl("guild:{d}", .{guild})),
    click(ctl("channel:{d}", .{geral})),
    expectT("abrir o canal pede GET /channels/{id}/messages?limit=50", pergunta(ctl("/ctl/check/history?channel={d}", .{geral})), 4000),
    expectT("o histórico aparece na conversa, na ordem", historicoGeral, 4000),
    expect("REST com o token no Authorization, o User-Agent e o X-Super-Properties das properties do IDENTIFY", pergunta("/ctl/check/rest")),

    s("rede: mensagem que chega"),
    manda("o servidor manda um MESSAGE_CREATE", ctl("/ctl/message?channel={d}&text=oi%20do%20servidor", .{geral})),
    expect("o MESSAGE_CREATE aparece no canal", temMsg(geral, "oi do servidor")),

    s("rede: bot na call"),
    expectT("quem já estava na call ao abrir e nunca escreveu (um bot) vai num op 8, uma vez", pergunta(ctl("/ctl/check/op8?user={d}&times=1", .{bot})), 4000),
    expectT("com a resposta do op 8, o bot aparece embaixo de #voz", botNaCall(bot), 4000),
    manda("outro bot entra na call (VOICE_STATE_UPDATE com o membro e a pessoa)", ctl("/ctl/voz?user={d}", .{bot2})),
    expectT("ele aparece embaixo de #voz na hora", botNaCall(bot2), 3000),
    expect("e não vai op 8 por ele (o evento já trouxe a pessoa)", pergunta(ctl("/ctl/check/op8?user={d}&times=0", .{bot2}))),

    // Alguém nos move para um canal de voz que o Discord esconde de nós (sem "Mostrar canais
    // ocultos", ele nem está na lista): a voz conectava e a gente sumia da lista de canais.
    s("rede: movido para um canal escondido"),
    click(ctl("channel:{d}", .{voz})),
    expectT("clicar em #voz manda o op 4 com o canal", pergunta(ctl("/ctl/check/op4?channel={d}&times=1", .{voz})), 3000),
    expectT("o nosso VOICE_STATE_UPDATE chega e a gente aparece embaixo de #voz", naCall(voz), 3000),
    manda("alguém nos move para o canal de voz escondido (o nosso VOICE_STATE_UPDATE, sem op 4 nosso)", ctl("/ctl/movido?channel={d}", .{oculto_vazio})),
    expectT("o canal escondido aparece na lista (cadeado, \"Canal oculto\") com a gente embaixo; #voz fica sem a gente", movidoOculto, 3000),
    // O CHANNEL_UPDATE escondido do canal em que estamos virava um CHANNEL_DELETE, e a gente
    // sumia da lista com ele.
    manda("o Discord manda o CHANNEL_UPDATE escondido do canal da nossa call", ctl("/ctl/canal?channel={d}", .{oculto_vazio})),
    .{ .wait = 800 },
    expect("o canal da nossa call continua na lista, oculto, com a gente embaixo", movidoOculto),
    expect("nenhum op 4 para o canal escondido (quem moveu foi o Discord)", pergunta(ctl("/ctl/check/op4?channel={d}&times=0", .{oculto_vazio}))),
    manda("movidos de volta para #voz", ctl("/ctl/movido?channel={d}", .{voz})),
    expectT("a gente volta para #voz, e o canal escondido, vazio, sai da lista", voltouVoz, 3000),

    // O falso ensurdecido pelo net/discord.zig de verdade: o op 4 com mudo e surdo, e um eco
    // atrasado do op 4 do liga, chegando depois do desliga, que não pode virar mudo e surdo
    // de verdade (a conexão de voz seguinte abria assim).
    s("rede: falso ensurdecido"),
    click("voice-fake-deaf"),
    expectT("o fantasma manda o op 4 de #voz, no servidor, com self_mute e self_deaf", pergunta(ctl("/ctl/check/op4flags?channel={d}&mute=1&deaf=1", .{voz})), 3000),
    expectT("o eco dele chega: a lista mostra a gente muda e surda, como os outros veem", ecoDoLiga, 3000),
    expect("a faixa mostra o falso (não \"transmitindo\")", falsoLigado),
    expect("o mudo e o surdo de verdade (do app, da thread de voz e do gateway) continuam desligados", reaisDesligados),
    click("voice-fake-deaf"),
    expectT("desligado, o op 4 vai sem mudo nem surdo", pergunta(ctl("/ctl/check/op4flags?channel={d}&mute=0&deaf=0", .{voz})), 3000),
    expectT("e o eco dele chega", ecoDoDesliga, 3000),
    manda("um eco atrasado do op 4 do liga: o nosso VOICE_STATE_UPDATE com mudo e surdo", ctl("/ctl/movido?channel={d}&mute=1&deaf=1", .{voz})),
    expectT("o eco chega (a lista mostra mudo e surdo) e não vira mudo nem surdo de verdade", ecoSemEfeito, 3000),
    manda("o Discord volta a mandar o nosso estado sem mudo nem surdo", ctl("/ctl/movido?channel={d}", .{voz})),
    expectT("a lista volta, sem mudo nem surdo", ecoDoDesliga, 3000),
    click("hangup"),
    expectT("sair manda o op 4 sem canal", pergunta("/ctl/check/op4?channel=null&times=1"), 3000),
    expectT("e a gente sai da lista de #voz", foraDaCall, 3000),
    click(ctl("channel:{d}", .{geral})),

    s("rede: enviar"),
    manda("o eco do envio vai atrasar 800 ms", "/ctl/echo?ms=800"),
    click("composer"),
    .{ .text = enviada },
    key(c.ImGuiKey_Enter),
    expect("a mensagem fica pendente até o Discord confirmar", pendente),
    expect("POST /channels/{id}/messages com content, nonce e tts", pergunta(ctl("/ctl/check/sent?channel={d}&text=mensagem%20do%20app%20pela%20rede", .{geral}))),
    expectT("o MESSAGE_CREATE com o nonce troca a pendente pela confirmada (uma só)", confirmada, 4000),
    manda("o eco volta a ser na hora", "/ctl/echo?ms=0"),

    s("rede: zlib-stream"),
    manda("o próximo evento vai em 3 mensagens do WebSocket", "/ctl/split?parts=3"),
    manda("o servidor manda o evento dividido", ctl("/ctl/message?channel={d}&text=dividida%20em%20tres", .{geral})),
    expect("um evento dividido em 3 mensagens do WebSocket chega inteiro", temMsg(geral, "dividida em tres")),
    manda("o próximo evento vai numa mensagem de 4 quadros", "/ctl/fragment?parts=4"),
    manda("o servidor manda o evento fragmentado", ctl("/ctl/message?channel={d}&text=em%20quatro%20quadros", .{geral})),
    expect("uma mensagem do WebSocket em 4 quadros (continuação) chega inteira", temMsg(geral, "em quatro quadros")),
    manda("30 eventos seguidos no mesmo stream zlib", ctl("/ctl/burst?channel={d}&n=30&prefix=rajada", .{geral})),
    expect("os 30 chegam todos, na ordem", rajada),
    manda("um evento de ~200 KB comprimido", ctl("/ctl/big?channel={d}&text=evento%20grande", .{geral})),
    expect("o evento grande (várias leituras do socket) chega", temMsg(geral, "evento grande")),

    s("rede: queda e RESUME"),
    manda("o servidor fecha o socket com 4000 e guarda 2 eventos", ctl("/ctl/close?code=4000&missed=2&channel={d}", .{geral})),
    expectT("volta com RESUME (session_id e seq) no resume_gateway_url, sem fechar com 1000", pergunta("/ctl/check/resume?kind=close"), 6000),
    expect("as 2 mensagens perdidas na queda chegam no replay", perdidas),
    expect("o app volta para conectado", conectado),

    s("rede: op 7"),
    manda("o servidor manda op 7 RECONNECT", "/ctl/op7"),
    expectT("op 7: reconecta e volta com RESUME", pergunta("/ctl/check/resume?kind=op7"), 6000),
    expect("o app volta para conectado", conectado),

    s("rede: op 9"),
    // "Mostrar canais ocultos" vale no próximo READY: o da sessão nova do op 9.
    .{ .run = ligaOcultos },
    manda("o servidor manda op 9 sem retomada", "/ctl/op9?resumable=0"),
    expectT("op 9: espera e abre uma sessão nova com IDENTIFY no gateway", pergunta("/ctl/check/fresh?min_ms=100"), 8000),
    expectT("READY de novo e o app conectado", conectado, 5000),
    expectT("com \"Mostrar canais ocultos\": o canal de voz escondido com gente aparece (cadeado, \"Canal oculto\", quem está nele, na categoria escondida); o vazio e o de texto, não", ocultosComGente, 4000),
    .{ .run = desligaOcultos },
    expectT("desligada, o canal escondido e a categoria dele saem da lista na hora", ocultosForaDaLista, 3000),

    s("rede: heartbeat sem ACK"),
    manda("o servidor para de responder o heartbeat", "/ctl/noack"),
    expectT("sem o ACK, larga a conexão zumbi no heartbeat seguinte e volta com RESUME", pergunta("/ctl/check/zombie"), 8000),
    expect("o app volta para conectado", conectado),

    s("rede: 429"),
    manda("o próximo GET do histórico de #limite leva 429 (retry_after 0,6 s)", ctl("/ctl/rate429?channel={d}&count=1&retry_after=0.6", .{limite})),
    click(ctl("channel:{d}", .{limite})),
    expectT("429 com retry_after: espera e tenta de novo uma vez só", pergunta(ctl("/ctl/check/ratelimit?channel={d}&ms=600", .{limite})), 5000),
    expect("o histórico chega depois da espera", historicoLimite),
    .{ .wait = 1200 },
    expect("nenhum pedido a mais depois disso", pergunta(ctl("/ctl/check/ratelimit?channel={d}&ms=600&depois=1", .{limite}))),

    // "Enviar depois" com o net/discord.zig de verdade: a confirmação pela resposta do POST,
    // o captcha que não é recusa e o modo lento que espera (os envios duplos da revisão).
    s("rede: mensagem agendada"),
    click(ctl("channel:{d}", .{geral})),
    manda("o eco do envio não vem: só a resposta 200 do POST", "/ctl/echo?ms=-1"),
    click("composer"),
    .{ .text = agendada_post },
    .{ .run = agendarCaixa },
    expect("a agendada entra na lista", agendadaNaLista(agendada_post)),
    expectT("sai, e a resposta 2xx do POST a tira da lista sem o MESSAGE_CREATE", saiuPeloPost, 4000),
    expect("um POST só com o texto dela", pergunta(ctl("/ctl/check/posts?channel={d}&text=agendada%20confirmada%20pelo%20POST&times=1", .{geral}))),
    manda("o eco volta a ser na hora", "/ctl/echo?ms=0"),
    manda("o próximo envio leva um captcha (400 com o desafio do hCaptcha)", "/ctl/captcha?count=1"),
    click("composer"),
    .{ .text = agendada_captcha },
    .{ .run = agendarCaixa },
    expectT("o captcha não vira recusa: largado (no QA a janelinha não abre), fica com o motivo do captcha e sem \"pode ter ido\"", ficouComCaptcha, 4000),
    expect("um POST só (o do captcha; nada saiu de novo)", pergunta(ctl("/ctl/check/posts?channel={d}&text=agendada%20com%20captcha&times=1", .{geral}))),
    .{ .run = tiraCaptcha },
    manda("o próximo envio leva 429 do modo lento (código 20016, retry_after 1 s)", "/ctl/lento?count=1&retry_after=1"),
    click("composer"),
    .{ .text = agendada_lenta },
    .{ .run = agendarCaixa },
    expectT("o modo lento espera o retry_after e manda de novo sozinho; a segunda sai", saiuDepoisDoLento, 8000),
    expect("dois POSTs: o do 429 e o que saiu", pergunta(ctl("/ctl/check/posts?channel={d}&text=agendada%20no%20modo%20lento&times=2", .{geral}))),
    click(ctl("channel:{d}", .{limite})),
    // A busca enquanto digita leva 429: antes, a fila da rede dormia o retry_after (até 30 s),
    // mostrava "o Discord pediu calma" e segurava o envio e o histórico junto.
    s("rede: a busca enquanto digita e o 429"),
    manda("a próxima busca no servidor leva 429 (retry_after 5 s)", ctl("/ctl/rate429?path=/guilds/{d}/messages/search&count=1&retry_after=5", .{guild})),
    .{ .run = abreBuscaDigitando },
    .{ .wait = 300 },
    .{ .text = "zz" },
    expectT("parada um segundo, a busca sai sozinha e o 429 volta na hora: sem aviso, sem erro na tela, e ela espera", busca429, 4000),
    .{ .run = fechaBusca },
    click("composer"),
    .{ .text = depois_429_busca },
    key(c.ImGuiKey_Enter),
    expectT("o envio não espera o 429 da busca (o limite era só dela)", temMsg(limite, depois_429_busca), 2000),

    // Uma sessão de pé por 60 s zera a espera entre as tentativas (net/retry.zig): sem isto,
    // depois das quedas rápidas dos trechos de cima o app espera até meio minuto para voltar
    // (o teto de quem cai sem parar) e os trechos da renovação passam do prazo.
    .{ .wait = 61000 },
    // O READY com `auth_token` (a renovação do token): depois dele o servidor só aceita o
    // novo, no REST, no IDENTIFY e no RESUME, como um token que morreu. Antes de o app usar o
    // `auth_token`, o primeiro pedido ou a primeira retomada depois dele levavam o velho (#59).
    s("rede: token renovado no READY"),
    manda("o próximo READY traz um token novo, e daí em diante o velho não vale mais", "/ctl/renova?token=" ++ token_renovado),
    manda("o servidor manda op 9 sem retomada", "/ctl/op9?resumable=0"),
    expectT("op 9: abre uma sessão nova com IDENTIFY", pergunta("/ctl/check/fresh?min_ms=100"), 8000),
    expectT("READY com o auth_token e o app conectado", conectado, 5000),
    expect("a conexão passa a usar o token novo", comTokenNovo),
    click("composer"),
    .{ .text = depois_renovar },
    key(c.ImGuiKey_Enter),
    expectT("o envio depois da renovação chega (o MESSAGE_CREATE volta)", temMsg(limite, depois_renovar), 4000),
    expect("todo pedido REST depois da renovação leva o token novo", pergunta("/ctl/check/renovado")),
    manda("o servidor fecha o socket com 4000", "/ctl/close?code=4000"),
    expectT("volta com RESUME levando o token novo", pergunta("/ctl/check/resume?kind=close"), 8000),
    expect("o app volta para conectado", conectado),
    .{ .wait = 1500 },
    expect("a conta continua aberta, sem voltar para a tela de entrada", naoSaiu),

    // Se o Discord prender a sessão ao token que a abriu, o RESUME com o token renovado leva
    // 4004: isso recusa a sessão, não o token de agora. O app abre uma sessão nova com ele em
    // vez de apagar a conta (PR #61); antes, a conta caía na tela de entrada.
    s("rede: token renovado e o RESUME com ele recusado"),
    manda("o próximo READY traz outro token, e a sessão aberta com o velho só retoma com o velho", "/ctl/renova?token=" ++ token_renovado2 ++ "&estrito=1"),
    manda("o servidor manda op 9 sem retomada", "/ctl/op9?resumable=0"),
    expectT("op 9: abre uma sessão nova com IDENTIFY", pergunta("/ctl/check/fresh?min_ms=100"), 15000),
    expectT("READY com o auth_token e o app conectado", conectado, 8000),
    expect("a conexão passa a usar o token novo", comTokenNovo2),
    manda("o servidor fecha o socket com 4000", "/ctl/close?code=4000"),
    expectT("o RESUME com o token novo leva 4004, e o app abre uma sessão nova com IDENTIFY e o token novo", pergunta("/ctl/check/reidentificou"), 30000),
    expectT("READY de novo e o app conectado", conectado, 10000),
    .{ .wait = 1500 },
    expect("a conta continua aberta, sem voltar para a tela de entrada", naoSaiu),

    // Um 4004 que nem a troca de senha nem a renovação explicam, com o token ainda bom na
    // API: o app pergunta a ela antes de esquecer a conta e abre uma sessão nova (#62). Na
    // 0.8.2, todo 4004 assim levava de volta à tela de entrada.
    s("rede: 4004 com o token ainda valendo na API"),
    manda("o servidor fecha com 4004, com o token ainda bom", "/ctl/close?code=4004"),
    expectT("o app pergunta à API pelo token (GET /users/@me) e abre uma sessão nova com ele", pergunta("/ctl/check/conferiu_token"), 20000),
    expectT("READY de novo e o app conectado", conectado, 10000),
    .{ .wait = 1500 },
    expect("a conta continua aberta, sem voltar para a tela de entrada", naoSaiu),

    s("rede: token recusado (4004)"),
    manda("o token morre no servidor e ele fecha com 4004", "/ctl/close?code=4004&mata=1"),
    expectT("a API também recusa o token: volta para a tela de entrada com o aviso do 4004", naEntrada, 10000),
    .{ .wait = 1500 },
    expect("nenhuma conexão nova depois do 4004", pergunta("/ctl/check/no_reconnect?min_ms=1400")),
};
