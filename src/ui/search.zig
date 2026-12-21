//! Busca de mensagens (Ctrl+F ou a caixa do cabeçalho), num painel ao lado da conversa
//! (o desenho fica em search_view.zig).
//!
//! A cada tecla, procura no índice das mensagens que o app tem, na memória e no cache em
//! disco (net/busca_local.zig, core/busca_indice.zig): a resposta vem na hora, sem falar
//! com o Discord, então funciona offline. A última palavra vale como começo de palavra
//! enquanto é digitada. Num servidor, só nele (a etiqueta "em: servidor" na caixa; tirada,
//! em todo lugar); do lado das DMs, nesta conversa ou em todas as DMs.
//! O Enter pergunta ao Discord, que tem o histórico inteiro, e o que ele achou entra junto
//! com o que já estava aqui (cada mensagem uma vez). Com "Buscar no Discord enquanto digita"
//! (Configurações → Recursos), a pergunta sai sozinha depois de um segundo parado, se a
//! consulta mudou desde a última; a troca de página e a de ordem também saem para a rede.
//! Sem conexão, nem tenta.
//! O "de:" e o "menciona:" são uma pessoa, pelo ID: a escolhida na lista ou a única que o
//! nome escolhe. Dois com o mesmo nome (o dono e o bot dele, os dois "Rsha"): a lista
//! pergunta qual, e nada vai ao Discord até escolher.
//! Filtros: ver core/search_query.zig.
//! Clicar num resultado abre a conversa e pula até a mensagem, com o painel aberto.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const icons = @import("icons.zig");
const i18n = @import("i18n.zig");
const w = @import("widgets.zig");
const types = @import("../core/types.zig");
const sq = @import("../core/search_query.zig");
const busca = @import("../net/busca_local.zig");
const bi = @import("../core/busca_indice.zig");
const store_mod = @import("../core/store.zig");
const ev = @import("../core/event.zig");
const view = @import("search_view.zig");
const sugg = @import("search_sugg.zig");
const Id = types.Id;

const alloc = std.heap.c_allocator;

pub var open = false;
var appearing = false;
var focus = false;
var query: [256]u8 = @splat(0);
pub var selected: usize = 0;
/// A caixa de texto está ativa (e estava no quadro anterior: o Esc a solta no próprio quadro).
pub var input_active = false;
var was_active = false;
/// As setas escolheram um resultado: o Enter abre ele em vez de buscar.
var arrow_moved = false;
pub var scroll_to_selected = false;
var text_sync = false;
var cursor_end = false;
var tab_pressed = false;
/// Onde o painel fica neste quadro (ver `reserve`).
pub var panel: d.Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 };

/// De onde vem a lista: deste computador ou da busca do Discord.
pub const Source = enum { local, server };
pub const ServerState = enum { idle, loading, done, indexing, forbidden, failed };
pub var source: Source = .local;
pub var server: ServerState = .idle;
/// Quantas o Discord achou, e a página que está na tela.
pub var total: u32 = 0;
pub var offset: u32 = 0;
pub var sort: sq.Sort = .newest;
/// Quantas mensagens o Discord já indexou, enquanto prepara a busca.
pub var indexed: u32 = 0;
/// A consulta da lista que está na tela (os termos marcados no texto).
pub var view_query: sq.Query = .{};
var req_id: u32 = 0;
var retry_at_ms: i64 = 0;
var retries: u8 = 0;
var delivered: ?ev.SearchResults = null;
var problem_buf: [240]u8 = undefined;
var problem_len: usize = 0;
/// As últimas buscas no Discord, só enquanto o app está aberto.
var recent_buf: [5][256]u8 = undefined;
var recent_len: [5]u16 = @splat(0);
var recent_n: usize = 0;
/// Muda a cada abertura: o campo do ImGui esquece o texto da vez anterior.
var gen: c_int = 0;

pub const Result = struct {
    channel: Id,
    id: Id,
    ts: i64,
    author_id: Id = 0,
    author: []const u8,
    where: []const u8,
    snippet: []const u8,
    /// Está neste computador (no índice da busca local).
    local: bool = false,
    /// Na busca em todas as DMs: a outra pessoa da DM (a fechada abre por ela no clique).
    dm_with: Id = 0,
    /// Linhas do trecho nessa largura (ver search_view.zig).
    lines: u8 = 1,
    wrap_w: f32 = 0,
};
var res_arena: std.heap.ArenaAllocator = .init(alloc);
pub var results: std.ArrayList(Result) = .empty;
/// Quantas casaram neste computador (antes do corte em `max_results`).
pub var found: usize = 0;
const max_results = 200;
/// O índice ainda está vindo do disco (os resultados crescem quando ele chegar).
pub var scanning = false;
var built = false;
/// A versão do índice da lista na tela: mudou (mensagem nova, editada, apagada), refaz.
var shown_gen: u32 = 0;
var local_hits: std.ArrayList(bi.Hit) = .empty;
/// O Enter não foi ao Discord porque o app está sem conexão.
pub var offline = false;
/// Numa DM ou num grupo: "Todas as DMs" escolhido em vez de só esta conversa.
pub var dm_todas = false;
/// Num servidor: a etiqueta dele saiu da caixa (o × ou Backspace com a caixa vazia) e a
/// busca daqui é em todo lugar, até reabrir o painel ou trocar de servidor. O Discord
/// continua buscando um servidor por vez (a linha de situação diz).
pub var everywhere = false;
var everywhere_guild: Id = 0;
/// A etiqueta do canal (o Ctrl+F dentro de um canal de servidor): a busca daqui é só nele e
/// nas threads dele. Tirar volta para a do servidor. 0 = sem.
pub var canal: Id = 0;
/// Onde a lista daqui que está na tela procurou (mudou de conversa ou de servidor: refaz).
var shown_place: Place = .{};

/// O texto mudou há pouco (para buscar no Discord sozinho depois de `sq.auto_ms`); 0 = nada
/// esperando.
var edited_ms: i64 = 0;
/// O último pedido que saiu (a busca enquanto digita não repete a mesma pergunta).
var sent_key: u64 = 0;
/// O pedido a caminho (mesmo o que não vale mais: a rede faz um de cada vez). `auto`: saiu
/// sozinho, enquanto digitava.
var inflight: struct { req: u32 = 0, key: u64 = 0, at_ms: i64 = 0, auto: bool = false } = .{};
/// A busca enquanto digita levou 429: não pergunta sozinha antes disto (ms), e quantos 429
/// seguidos (a espera dobra). O Enter não espera.
var auto_pausa_ms: i64 = 0;
var auto_429: u8 = 0;
/// Onde a pergunta ao Discord que está na tela (ou a caminho) busca: um servidor inteiro, uma
/// conversa direta, ou (os dois 0) todas as DMs.
const Scope = struct { guild: Id = 0, channel: Id = 0 };
var asked_scope: Scope = .{};
/// Quantas vezes a lista daqui foi refeita (o QA confere que gente nova chegando no Store
/// não refaz a lista a cada quadro).
pub var rebuilds: u32 = 0;
/// A última resposta do Discord: voltar à mesma pergunta (um espaço no fim, desfazer o que
/// digitou) mostra ela de novo sem perguntar; tirar a etiqueta do servidor junta de novo.
var kept: ?struct { hits: []ev.SearchHit, total: u32, key: u64, offset: u32 } = null;

/// Onde procurar neste computador: um servidor (0 = as DMs), uma conversa ou todo lugar.
pub const Place = struct { guild: ?Id = null, channel: Id = 0, com_threads: bool = false };

/// Quem é o "de:" (ou o "menciona:") da consulta: a pessoa escolhida na lista, ou a única
/// que o nome escolhe. Empatadas no topo, ninguém: a interface pergunta qual.
pub const Who = struct {
    /// A pessoa (0 = ninguém, ou empate).
    id: Id = 0,
    /// Escolhida na lista (não só pelo nome).
    picked: bool = false,
    /// Quantas o nome escolhe (0 = ninguém que o app conhece; mais de 1 = empate).
    n: usize = 0,
    /// A única escolhida pelo nome, o apelido ou o @ inteiro (não só o começo dele).
    exact: bool = false,
    ids: [sq.max_tied]Id = undefined,

    pub fn tied(x: *const Who) bool {
        return x.id == 0 and x.n > 1;
    }
    pub fn top(x: *const Who) []const Id {
        return x.ids[0..@min(x.n, sq.max_tied)];
    }
};
pub var who_from: Who = .{};
pub var who_mentions: Who = .{};
/// O Store e o servidor de quando `who_*` foi resolvido (mudou: resolve de novo), e quando.
var who_users: usize = 0;
var who_guild: Id = 0;
var who_ms: i64 = 0;

/// A pessoa escolhida nas sugestões para o filtro, com o valor como ficou no texto: enquanto
/// o texto disser o mesmo, é ela, mesmo com outra pessoa do mesmo nome.
const Picked = struct { id: Id = 0, val: [64]u8 = undefined, len: u8 = 0 };
var picked_from: Picked = .{};
var picked_mentions: Picked = .{};

/// Do lado das mensagens diretas (uma DM, um grupo ou a tela dos amigos).
pub fn dmLado(ctx: *const d.Ctx) bool {
    if (ctx.st.friends) return true;
    const ch = ctx.st.activeChannel() orelse return ctx.st.guild == 0;
    const cs = ctx.store.channel(ch) orelse return ctx.st.guild == 0;
    return cs.info.guild == 0;
}

/// Sem conversa aberta do lado das DMs (a tela dos amigos): só dá para buscar em todas.
pub fn semConversa(ctx: *const d.Ctx) bool {
    return ctx.st.friends or ctx.st.activeChannel() == null;
}

/// O Enter busca em todas as DMs e grupos (POST /users/@me/messages/search/tabs), como o
/// app oficial na tela das mensagens diretas.
pub fn dmTodas(ctx: *const d.Ctx) bool {
    return dmLado(ctx) and (semConversa(ctx) or dm_todas);
}

/// O servidor da conversa aberta (0 = do lado das DMs).
pub fn serverHere(ctx: *const d.Ctx) Id {
    if (dmLado(ctx)) return 0;
    if (ctx.st.activeChannel()) |ch| if (ctx.store.channel(ch)) |cs| return cs.info.guild;
    return ctx.st.guild;
}

/// A etiqueta do servidor na caixa: o servidor (0 = sem etiqueta: as DMs, ou em todo lugar).
pub fn scopeChip(ctx: *const d.Ctx) Id {
    return if (everywhere) 0 else serverHere(ctx);
}

/// A etiqueta do canal na caixa (0 = sem): só num canal do servidor de agora. No lugar
/// dela, a do servidor.
pub fn channelChip(ctx: *const d.Ctx) Id {
    if (canal == 0 or everywhere or dmLado(ctx)) return 0;
    const cs = ctx.store.channel(canal) orelse return 0;
    return if (cs.info.guild == serverHere(ctx)) canal else 0;
}

/// O canal aberto, se a busca pode ficar só nele: um canal de servidor com conversa.
fn canalAqui(ctx: *const d.Ctx) Id {
    if (dmLado(ctx)) return 0;
    const ch = ctx.st.activeChannel() orelse return 0;
    const cs = ctx.store.channel(ch) orelse return 0;
    if (cs.info.guild == 0 or !cs.info.hasChat()) return 0;
    return ch;
}

/// Onde a busca daqui procura agora.
fn localPlace(ctx: *const d.Ctx) Place {
    if (dmLado(ctx)) {
        if (dmTodas(ctx)) return .{ .guild = 0 };
        return .{ .guild = 0, .channel = ctx.st.activeChannel() orelse 0 };
    }
    if (everywhere) return .{};
    const ch = channelChip(ctx);
    return .{ .guild = serverHere(ctx), .channel = ch, .com_threads = ch != 0 };
}

/// Tirou a etiqueta do canal: a busca volta a ser no servidor inteiro (a etiqueta dele
/// aparece). Com a resposta do Discord na tela, pergunta de novo, agora sem o canal.
pub fn dropChannel(ctx: *d.Ctx) void {
    refocusEnd();
    if (canal == 0) return;
    canal = 0;
    if (source == .server and server != .idle) return askServer(ctx);
    placeChanged(ctx, false);
}

/// Tirou a etiqueta do servidor: em todo lugar neste computador. A resposta do Discord que
/// está na tela fica (ele busca um servidor por vez) e o que está aqui entra de novo junto.
pub fn searchEverywhere(ctx: *d.Ctx) void {
    refocusEnd();
    if (everywhere or dmLado(ctx)) return;
    everywhere = true;
    canal = 0;
    everywhere_guild = serverHere(ctx);
    placeChanged(ctx, true);
}

fn placeChanged(ctx: *d.Ctx, remerge: bool) void {
    if (source == .local) return rebuild(ctx, false);
    if (remerge and server == .done) if (kept) |k| loadHits(ctx, k.hits);
    shown_place = localPlace(ctx);
}

/// "Esta conversa" ou "Todas as DMs": com a lista do Discord na tela, busca de novo já.
pub fn setDmTodas(ctx: *d.Ctx, v: bool) void {
    // A caixa de texto continua com o foco (o clique na escolha tirou).
    refocus();
    if (dm_todas == v) return;
    dm_todas = v;
    if (source == .server and server != .idle) askServer(ctx);
}

/// Ctrl+F: abre (num canal de servidor, já com a etiqueta dele); com o painel aberto, volta
/// para a caixa de texto; com ela ativa, fecha.
pub fn toggle(ctx: *const d.Ctx) void {
    if (!open) return startHere(ctx);
    if (input_active) close() else refocus();
}

/// Abre a busca só no canal aberto (o Ctrl+F), ou no servidor quando não é um canal dele.
pub fn startHere(ctx: *const d.Ctx) void {
    start();
    canal = canalAqui(ctx);
}

/// A caixa do cabeçalho: abre, ou volta para a caixa de texto.
pub fn focusOrStart() void {
    if (open) refocus() else start();
}

fn refocus() void {
    appearing = true;
    focus = false;
}

/// A caixa de volta, com o cursor no fim (sem o texto todo selecionado, que a próxima
/// tecla apagaria).
fn refocusEnd() void {
    refocus();
    cursor_end = true;
}

pub fn start() void {
    open = true;
    everywhere = false;
    canal = 0;
    picked_from = .{};
    picked_mentions = .{};
    who_from = .{};
    who_mentions = .{};
    edited_ms = 0;
    sent_key = 0;
    inflight = .{};
    dropKept();
    gen +%= 1;
    appearing = true;
    focus = false;
    @memset(&query, 0);
    selected = 0;
    built = false;
    scanning = false;
    source = .local;
    server = .idle;
    total = 0;
    offset = 0;
    problem_len = 0;
    offline = false;
    input_active = false;
    was_active = false;
    arrow_moved = false;
    view_query = .{};
    dm_todas = false;
    view.scroll_y = 0;
    sugg.count = 0;
    sugg.selected = null;
    req_id +%= 1;
}

/// Com a janela escondida há um tempo e a busca fechada, o índice sai da memória (gravado
/// antes; volta quando a busca abrir). true: soltou alguma coisa.
pub fn releaseIdle(hidden: bool) bool {
    if (open or !hidden) return false;
    return busca.releaseHidden();
}

/// Fecha. O índice fica (ele acompanha as mensagens com o painel fechado); a lista sai.
pub fn close() void {
    open = false;
    scanning = false;
    input_active = false;
    if (delivered) |r| freeHits(r.hits);
    delivered = null;
    dropKept();
    edited_ms = 0;
    results.clearAndFree(alloc);
    local_hits.clearAndFree(alloc);
    _ = res_arena.reset(.free_all);
    found = 0;
}

// --- Busca ---------------------------------------------------------------------------

fn clearResults() void {
    results.clearRetainingCapacity();
    _ = res_arena.reset(.retain_capacity);
    found = 0;
}

fn firstTerm(q: *const sq.Query) []const u8 {
    return if (q.n_terms > 0) q.term(0) else "";
}

/// `keep`: a lista só cresceu ou mudou por baixo; a seleção fica onde estava.
fn rebuild(ctx: *d.Ctx, keep: bool) void {
    rebuilds +%= 1;
    clearResults();
    if (!keep) {
        selected = 0;
        view.scroll_y = 0;
    }
    const q = sq.Query.parse(text());
    view_query = q;
    shown_gen = busca.generation();
    shown_place = localPlace(ctx);
    resolve(ctx, &q);
    // "Fixada", prévia de link, figurinha: só o Discord tem como saber.
    if (q.empty() or q.serverOnly()) return;
    found = busca.find(ctx.store, &q, text(), false, max_results, localScope(ctx, &q), &local_hits);
    const ix = busca.current() orelse return;
    const ra = res_arena.allocator();
    for (local_hits.items) |h| {
        const r = localResult(ctx, ra, ix, h.doc, &q) orelse continue;
        results.append(alloc, r) catch return;
    }
    if (selected >= results.items.len) selected = 0;
}

/// Onde e de quem, para a busca daqui: as mesmas pessoas do pedido ao Discord (o ID, não
/// o nome), para as duas contas falarem da mesma pessoa.
fn localScope(ctx: *const d.Ctx, q: *const sq.Query) busca.Scope {
    const pl = localPlace(ctx);
    // Um "em:" escrito vale mais que a etiqueta do canal.
    const chip = pl.com_threads and q.in_len > 0;
    return .{
        .guild = pl.guild,
        .channel = if (chip) 0 else pl.channel,
        .com_threads = pl.com_threads and !chip,
        .from = if (q.from_len > 0) idsOf(&who_from) else null,
        .mentions = if (q.mentions_len > 0) idsOf(&who_mentions) else null,
    };
}

/// A pessoa (ou as empatadas, que a lista pergunta); null = ninguém que o app conhece
/// (vale o nome que o índice guardou) ou gente demais com o nome.
fn idsOf(x: *const Who) ?[]const Id {
    if (x.id != 0) return @as(*const [1]Id, &x.id)[0..];
    if (x.n > 0 and x.n <= sq.max_tied) return x.top();
    return null;
}

// --- Quem é o "de:" e o "menciona:" ---------------------------------------------------

/// Uma pessoa do Store como a busca compara (`guild`: o servidor aberto, 0 = nenhum).
pub fn person(ctx: *const d.Ctx, guild: Id, u: *const types.User) sq.Person {
    const nick: []const u8 = if (ctx.store.face(guild, u.id)) |f| f.nick orelse "" else "";
    return .{
        .id = u.id,
        .name = u.name,
        .nick = nick,
        .username = ctx.store.usernameOf(u.id) orelse "",
        .bot = u.bot,
        .member = guild != 0 and ctx.store.members.contains(.{ guild, u.id }),
    };
}

fn resolveOne(ctx: *const d.Ctx, p: *Picked, needle: []const u8) Who {
    if (needle.len == 0) {
        // O filtro saiu do texto: a escolha vai junto (digitar de novo pergunta de novo).
        p.* = .{};
        return .{};
    }
    var out: Who = .{};
    if (p.id != 0 and std.mem.eql(u8, p.val[0..p.len], needle)) {
        out = .{ .id = p.id, .picked = true, .n = 1 };
        out.ids[0] = p.id;
        return out;
    }
    const guild = serverHere(ctx);
    var r: sq.Pick = .{ .needle = needle, .membros = membersComplete(ctx, guild) };
    var it = ctx.store.users.valueIterator();
    while (it.next()) |u| {
        // Webhook não é uma conta: o Discord não busca pelo autor dele.
        if (u.webhook) continue;
        r.offer(person(ctx, guild, u));
    }
    out.n = r.n;
    for (r.top(), 0..) |id, i| out.ids[i] = id;
    if (r.one()) |id| {
        out.id = id;
        out.exact = r.exato();
    }
    return out;
}

/// O app tem a lista de membros inteira do servidor? (Só então "membro" desempata o "de:".)
/// Guardada até a lista ou o servidor mudarem.
var members_seen: struct { guild: Id = 0, count: usize = 0, total: u32 = 0, complete: bool = false } = .{};

fn membersComplete(ctx: *const d.Ctx, guild: Id) bool {
    if (guild == 0) return false;
    const of_guild: u32 = if (ctx.store.guild(guild)) |g| g.member_count else 0;
    if (of_guild == 0) return false;
    const count = ctx.store.members.count();
    if (members_seen.guild == guild and members_seen.count == count and members_seen.total == of_guild) return members_seen.complete;
    var n: usize = 0;
    var it = ctx.store.members.keyIterator();
    while (it.next()) |k| {
        if (k[0] == guild) n += 1;
    }
    members_seen = .{ .guild = guild, .count = count, .total = of_guild, .complete = n >= of_guild };
    return members_seen.complete;
}

/// Resolve o "de:" e o "menciona:" de `q` (com o Store e o servidor de agora).
fn resolve(ctx: *const d.Ctx, q: *const sq.Query) void {
    who_from = resolveOne(ctx, &picked_from, q.from());
    who_mentions = resolveOne(ctx, &picked_mentions, q.mentions());
    who_users = ctx.store.users.count();
    who_guild = serverHere(ctx);
    who_ms = ctx.now_ms;
}

/// A pessoa escolhida nas sugestões para o filtro, com o valor que entrou no texto.
pub fn pick(f: sq.Filter, id: Id, val: []const u8) void {
    const p = switch (f) {
        .from => &picked_from,
        .mentions => &picked_mentions,
        else => return,
    };
    p.id = id;
    p.len = @intCast(sq.foldInto(&p.val, std.mem.trimStart(u8, val, "@")).len);
}

/// O filtro com nome de mais de uma pessoa (o "de:" primeiro), que a lista pergunta.
pub fn tiedFilter() ?sq.Filter {
    if (who_from.tied()) return .from;
    if (who_mentions.tied()) return .mentions;
    return null;
}

pub fn whoOf(f: sq.Filter) ?*const Who {
    return switch (f) {
        .from => &who_from,
        .mentions => &who_mentions,
        else => null,
    };
}

/// Um resultado do índice: o texto guardado nele, o nome de agora se o app conhece a pessoa.
fn localResult(ctx: *d.Ctx, ra: std.mem.Allocator, ix: *const bi.Index, doc: u32, q: *const sq.Query) ?Result {
    const dd = &ix.docs.items[doc];
    const ch = ix.channelOf(dd);
    const cs = ctx.store.channel(ch) orelse return null;
    const author_id = ix.authorOf(dd);
    const saved_name = ix.authorName(dd);
    const name = if (ctx.store.user(author_id)) |u| u.name else if (saved_name.len > 0) saved_name else "?";
    var r: Result = .{
        .channel = ch,
        .id = dd.id,
        .ts = @divTrunc(types.snowflakeTime(dd.id), 1000),
        .author_id = author_id,
        .author = ra.dupe(u8, name) catch return null,
        .where = whereLabel(ctx, ra, cs) catch return null,
        .snippet = "",
        .local = true,
    };
    // Achou no texto de uma imagem (app_ocr.zig) e não no da mensagem: o trecho diz qual.
    const term = firstTerm(q);
    if (term.len > 0 and sq.findFold(ix.content(dd), term) == null) if (ix.ocrMatch(dd, term)) |m| {
        imageSnippet(ra, &r, m, term);
        return r;
    };
    snippet(ctx, ra, &r, ix.content(dd), ix.files(dd), term);
    return r;
}

/// "🖼 print.png · …Internal Server Error…": o nome da imagem fica sempre, e o texto dela
/// em volta do que casou.
fn imageSnippet(a: std.mem.Allocator, r: *Result, m: bi.OcrEntry, term: []const u8) void {
    var buf: [400]u8 = undefined;
    var n: usize = 0;
    for (m.text) |ch| {
        if (n == buf.len) break;
        buf[n] = if (ch == '\n' or ch == '\r' or ch == '\t') ' ' else ch;
        n += 1;
    }
    while (n > 0 and n < m.text.len and (buf[n] & 0xC0) == 0x80) n -= 1;
    const body = buf[0..n];
    const at: usize = if (sq.findFold(body, term)) |f| f[0] else 0;
    var from: usize = if (at > 40) at - 40 else 0;
    while (from > 0 and (body[from] & 0xC0) == 0x80) from -= 1;
    const lead: []const u8 = if (from > 0) "…" else "";
    const name = if (m.name.len > 0) m.name else i18n.tr("imagem", "image");
    r.snippet = std.fmt.allocPrint(a, "🖼 {s} · {s}{s}", .{ name, lead, body[from..] }) catch return;
}

fn whereLabel(ctx: *d.Ctx, a: std.mem.Allocator, cs: *const store_mod.ChannelState) ![]const u8 {
    if (cs.info.guild == 0) return if (cs.info.group) a.dupe(u8, cs.info.name) else std.fmt.allocPrint(a, "@{s}", .{cs.info.name});
    const g = ctx.store.guild(cs.info.guild);
    return std.fmt.allocPrint(a, "#{s} · {s}", .{ cs.info.name, if (g) |x| x.name else "" });
}

/// Texto legível de uma linha: menções viram @nome / #canal, quebras viram espaço.
fn clean(ctx: *d.Ctx, out: []u8, s: []const u8) []const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len and n < out.len) {
        // Emoji personalizado (<:nome:123> ou <a:nome:123>) vira :nome:.
        if (s[i] == '<' and i + 2 < s.len and (s[i + 1] == ':' or (s[i + 1] == 'a' and s[i + 2] == ':'))) if (std.mem.indexOfScalarPos(u8, s, i, '>')) |end| {
            const body = s[i + @as(usize, if (s[i + 1] == ':') 2 else 3) .. end];
            if (std.mem.indexOfScalar(u8, body, ':')) |colon| {
                const piece = std.fmt.bufPrint(out[n..], ":{s}:", .{body[0..colon]}) catch break;
                n += piece.len;
                i = end + 1;
                continue;
            }
        };
        if (s[i] == '<' and i + 2 < s.len and (s[i + 1] == '@' or s[i + 1] == '#')) if (std.mem.indexOfScalarPos(u8, s, i, '>')) |end| {
            var body = s[i + 2 .. end];
            if (body.len > 0 and (body[0] == '!' or body[0] == '&')) body = body[1..];
            if (std.fmt.parseInt(Id, body, 10)) |id| {
                const name: ?[]const u8 = if (s[i + 1] == '@') (if (ctx.store.user(id)) |u| u.name else null) else (if (ctx.store.channel(id)) |cs| cs.info.name else null);
                if (name) |nm| {
                    const piece = std.fmt.bufPrint(out[n..], "{c}{s}", .{ s[i + 1], nm }) catch break;
                    n += piece.len;
                    i = end + 1;
                    continue;
                }
            } else |_| {}
        };
        // Um caractere inteiro por vez (o corte nunca parte um UTF-8).
        const len = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        if (n + len > out.len or i + len > s.len) break;
        if (len == 1) {
            out[n] = if (s[i] == '\n' or s[i] == '\r' or s[i] == '\t') ' ' else s[i];
        } else @memcpy(out[n .. n + len], s[i .. i + len]);
        n += len;
        i += len;
    }
    return out[0..n];
}

fn snippet(ctx: *d.Ctx, a: std.mem.Allocator, r: *Result, content: []const u8, files: []const u8, term: []const u8) void {
    var buf: [800]u8 = undefined;
    var line_text = clean(ctx, &buf, content);
    if (line_text.len == 0) line_text = if (files.len > 0) std.fmt.bufPrint(&buf, "📎 {s}", .{files}) catch "" else "";
    const at: usize = if (term.len > 0) (if (sq.findFold(line_text, term)) |m| m[0] else 0) else 0;
    // Janela em volta do que casou.
    var from: usize = if (at > 50) at - 50 else 0;
    while (from > 0 and (line_text[from] & 0xC0) == 0x80) from -= 1;
    var end = @min(line_text.len, from + 360);
    while (end < line_text.len and end > from and (line_text[end] & 0xC0) == 0x80) end -= 1;
    const lead: []const u8 = if (from > 0) "…" else "";
    r.snippet = std.fmt.allocPrint(a, "{s}{s}", .{ lead, line_text[from..end] }) catch return;
}

// --- O painel ------------------------------------------------------------------------

/// O desenho fica em search_view.zig.
pub const draw = view.draw;

/// O que sobra para o tema com o painel aberto. Janela estreita demais para os dois: o painel
/// cobre tudo, até fechar.
pub fn reserve(win: d.Rect) d.Rect {
    // Abre deslizando da direita (a conversa encolhe junto) e fecha do mesmo jeito
    // (Configurações → Animações → Navegação e painéis).
    panel_k = std.math.clamp(anim.g(.navegacao).glide(anim.id("painel-busca", 0), if (open) 1 else 0, 16), 0, 1);
    if (panel_k <= 0) return win;
    const pw = std.math.clamp(win.w * 0.36, 340, 480);
    if (win.w - pw < 440) {
        panel = win;
        leaving = .{ .x = win.x, .y = win.y, .w = 0, .h = 0 };
        return win;
    }
    const shown = if (panel_k >= 1) pw else @round(pw * panel_k);
    // A janela da busca fica na largura inteira; o que passa da borda fica fora da tela.
    panel = .{ .x = win.right() - shown, .y = win.y, .w = pw, .h = win.h };
    leaving = .{ .x = panel.x, .y = win.y, .w = shown, .h = win.h };
    var r = win;
    r.w -= shown;
    return r;
}

/// Quanto do painel aparece (0..1) e o pedaço dele que aparece.
var panel_k: f32 = 0;
var leaving: d.Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 };

/// Fechada há pouco: o fundo do painel sai deslizando para a direita, sem a lista (que
/// já foi solta), enquanto a conversa volta a ocupar o lugar.
pub fn drawLeaving(ctx: *d.Ctx) void {
    if (open or panel_k <= 0 or leaving.w < 1) return;
    d.rect(ctx.dl, leaving, ctx.col(.overlay).mix(ctx.col(.elevated), 0.35), 0);
    d.line(ctx.dl, leaving.x + 0.5, leaving.y, leaving.x + 0.5, leaving.bottom(), ctx.col(.border), 1);
}

/// O que acontece a cada quadro, antes de desenhar.
pub fn frame(ctx: *d.Ctx) void {
    sq.now_s = @divTrunc(ctx.now_ms, 1000);
    if (!built) sq.tz_offset_s = w.utcOffset(sq.now_s);
    takeDelivered(ctx);
    if (server == .indexing) {
        if (ctx.now_ms >= retry_at_ms) send(ctx, .retry) else anim.at(retry_at_ms);
    }
    if (!built) {
        built = true;
        // A busca abriu: o índice que estava no disco vem agora, se ainda não veio.
        busca.startLoad(true);
        rebuild(ctx, false);
    }
    // Outro servidor: a etiqueta dele volta (a busca daqui é nele de novo), e a do canal sai.
    if (everywhere and serverHere(ctx) != everywhere_guild) everywhere = false;
    if (canal != 0 and channelChip(ctx) == 0) canal = 0;
    // Outro servidor (ou outra conversa direta): a resposta do Discord que está na tela, ou
    // a caminho, era de lá, e o Enter abriria uma mensagem dela. Sai; fica o que está aqui, e
    // o Enter pergunta a este.
    if (source == .server and !std.meta.eql(scopeNow(ctx), asked_scope)) dropAnswer(ctx);
    const arrived = busca.poll();
    scanning = busca.loading();
    // Lendo numa thread: confere de novo daqui a pouco, sem esperar evento.
    if (scanning) anim.at(ctx.now_ms + 50);
    // O disco chegou, ou chegou, mudou ou saiu mensagem, ou outra conversa ou servidor: a
    // lista daqui acompanha.
    const place_moved = !std.meta.eql(localPlace(ctx), shown_place);
    // Gente nova no Store (ou outro servidor): quem é o "de:" pode ter mudado.
    const people_moved = peopleMoved(ctx);
    if (source == .local and (arrived or place_moved or people_moved or busca.generation() != shown_gen)) {
        rebuild(ctx, !place_moved);
    } else if (place_moved) {
        shown_place = localPlace(ctx);
    }
    autoAsk(ctx);
}

/// Com "de:" ou "menciona:", quem é a pessoa mudou? Outro servidor resolve na hora. Gente
/// nova no Store (num servidor grande, a cada quadro enquanto a lista de membros chega)
/// resolve no máximo uma vez por segundo, e só conta se a pessoa (ou o empate) mudou.
fn peopleMoved(ctx: *d.Ctx) bool {
    if (view_query.from_len == 0 and view_query.mentions_len == 0) return false;
    const guild = serverHere(ctx);
    if (ctx.store.users.count() == who_users and guild == who_guild) return false;
    if (guild == who_guild and ctx.now_ms - who_ms < 1000) {
        anim.at(who_ms + 1000);
        return false;
    }
    const from_before = who_from;
    const mentions_before = who_mentions;
    resolve(ctx, &view_query);
    return !samePerson(&from_before, &who_from) or !samePerson(&mentions_before, &who_mentions);
}

fn samePerson(a: *const Who, b: *const Who) bool {
    return a.id == b.id and a.picked == b.picked and a.exact == b.exact and a.n == b.n and std.mem.eql(Id, a.top(), b.top());
}

/// Onde a pergunta ao Discord buscaria agora (como `prepare` monta o pedido).
fn scopeNow(ctx: *const d.Ctx) Scope {
    if (dmTodas(ctx)) return .{};
    if (dmLado(ctx)) return .{ .channel = ctx.st.activeChannel() orelse 0 };
    return .{ .guild = serverHere(ctx) };
}

/// A resposta do Discord (ou a que vinha) não vale aqui: volta para o que está neste
/// computador.
fn dropAnswer(ctx: *d.Ctx) void {
    req_id +%= 1;
    source = .local;
    server = .idle;
    total = 0;
    offset = 0;
    problem_len = 0;
    arrow_moved = false;
    rebuild(ctx, false);
}

/// Buscar no Discord enquanto digita: depois de `sq.auto_ms` parado, se a consulta já vale
/// uma pergunta, não espera escolher entre duas pessoas e mudou desde a última que saiu.
/// Depois de um 429, espera a pausa (`auto_pausa_ms`).
fn autoAsk(ctx: *d.Ctx) void {
    if (edited_ms == 0) return;
    if (!ctx.st.settings.search_discord_typing or source != .local or server != .idle or arrow_moved) {
        edited_ms = 0;
        return;
    }
    const due = @max(edited_ms + sq.auto_ms, auto_pausa_ms);
    if (ctx.now_ms < due) return anim.at(due);
    // A resposta de uma pergunta velha ainda vem (a rede faz uma de cada vez): espera ela,
    // que acorda a tela quando chega.
    if (inflight.req != 0 and ctx.now_ms - inflight.at_ms < 15_000) return anim.at(inflight.at_ms + 15_000);
    edited_ms = 0;
    if (ctx.store.connection == .offline or ctx.store.connection == .failed) return;
    send(ctx, .auto);
}

pub fn openingKey() usize {
    return @as(u32, @bitCast(gen));
}

pub fn takeAppearing() bool {
    defer appearing = false;
    return appearing;
}

pub fn text() []const u8 {
    return std.mem.sliceTo(&query, 0);
}

pub fn serverOnly() bool {
    return view_query.serverOnly();
}

pub fn problem() []const u8 {
    return problem_buf[0..problem_len];
}

pub fn recentCount() usize {
    return recent_n;
}

pub fn recent(i: usize) []const u8 {
    return recent_buf[i][0..recent_len[i]];
}

fn inputCallback(data: [*c]c.ImGuiInputTextCallbackData) callconv(.c) c_int {
    if (data.*.EventFlag == c.ImGuiInputTextFlags_CallbackCompletion) tab_pressed = true;
    if (text_sync) {
        text_sync = false;
        c.ImGuiInputTextCallbackData_DeleteChars(data, 0, data.*.BufTextLen);
        c.ImGuiInputTextCallbackData_InsertChars(data, 0, &query, null);
    }
    if (cursor_end) {
        cursor_end = false;
        data.*.CursorPos = data.*.BufTextLen;
        data.*.SelectionStart = data.*.BufTextLen;
        data.*.SelectionEnd = data.*.BufTextLen;
    }
    return 0;
}

pub fn inputField(ctx: *d.Ctx, x: f32, y: f32, width: f32) void {
    c.ImGui_SetCursorScreenPos(d.v(x, y));
    c.ImGui_PushFontFloat(ctx.ui.get(.regular), 16);
    defer c.ImGui_PopFont();
    if (!focus) {
        c.ImGui_SetKeyboardFocusHere();
        focus = true;
    }
    c.ImGui_SetNextItemWidth(width);
    c.ImGui_PushStyleColor(c.ImGuiCol_FrameBg, 0);
    defer c.ImGui_PopStyleColor();
    // O campo do ImGui esquece o texto da vez anterior.
    c.ImGui_PushIDInt(gen);
    defer c.ImGui_PopID();
    const flags = c.ImGuiInputTextFlags_CallbackAlways | c.ImGuiInputTextFlags_CallbackCompletion;
    // Backspace com a caixa já vazia tira a etiqueta do servidor (o que apagou a última
    // letra não conta: a caixa ainda tinha texto antes dele).
    const was_empty = text().len == 0;
    const edited = c.ImGui_InputTextWithHintEx("##sq", i18n.trZ("Buscar mensagens…", "Search messages…").ptr, &query, query.len, flags, inputCallback, null);
    was_active = input_active;
    input_active = c.ImGui_IsItemActive();
    if (edited) onEdited(ctx);
    // A do canal primeiro (volta a do servidor); depois a do servidor (em todo lugar). Só o
    // aperto, não a repetição: segurar o Backspace para apagar o texto não leva a etiqueta
    // junto quando a caixa esvazia.
    if (was_empty and input_active and c.ImGui_IsKeyPressedEx(c.ImGuiKey_Backspace, false)) {
        if (channelChip(ctx) != 0) dropChannel(ctx) else if (scopeChip(ctx) != 0) searchEverywhere(ctx);
    }
}

/// O texto mudou: volta para o que está neste computador, e o Discord fica para o Enter (ou
/// para daqui a pouco, buscando enquanto digita).
fn onEdited(ctx: *d.Ctx) void {
    offset = 0;
    problem_len = 0;
    offline = false;
    arrow_moved = false;
    // Uma resposta que ainda vinha a caminho não vale mais.
    req_id +%= 1;
    view.scroll_y = 0;
    edited_ms = ctx.now_ms;
    const q = sq.Query.parse(text());
    resolve(ctx, &q);
    sugg.rebuild(ctx);
    // A mesma pergunta de antes (um espaço no fim, ou voltou ao que era): a resposta dela.
    const k = keyNow(ctx, &q);
    if (k != 0 and inflight.req != 0 and k == inflight.key) {
        req_id = inflight.req;
        asked_scope = scopeNow(ctx);
        source = .server;
        server = .loading;
        edited_ms = 0;
        view_query = q;
        clearResults();
        selected = 0;
        return;
    }
    if (k != 0) if (kept) |kp| if (kp.key == k and kp.offset == 0) {
        asked_scope = scopeNow(ctx);
        source = .server;
        server = .done;
        total = kp.total;
        edited_ms = 0;
        view_query = q;
        selected = 0;
        loadHits(ctx, kp.hits);
        return;
    };
    source = .local;
    server = .idle;
    total = 0;
    rebuild(ctx, false);
}

pub fn setText(ctx: *d.Ctx, s: []const u8) void {
    @memset(&query, 0);
    const n = @min(s.len, query.len - 1);
    @memcpy(query[0..n], s[0..n]);
    text_sync = true;
    cursor_end = true;
    focus = false;
    onEdited(ctx);
}

/// Um filtro no fim do que já está escrito.
pub fn appendText(ctx: *d.Ctx, s: []const u8) void {
    var buf: [query.len]u8 = undefined;
    const now = text();
    const sep: []const u8 = if (now.len > 0 and now[now.len - 1] != ' ') " " else "";
    setText(ctx, std.fmt.bufPrint(&buf, "{s}{s}{s}", .{ now, sep, s }) catch return);
}

pub fn removeRange(ctx: *d.Ctx, from: usize, to: usize) void {
    var buf: [query.len]u8 = undefined;
    const now = text();
    const before = std.mem.trimEnd(u8, now[0..from], " ");
    const after = std.mem.trimStart(u8, now[to..], " ");
    const sep: []const u8 = if (before.len > 0 and after.len > 0) " " else "";
    setText(ctx, std.fmt.bufPrint(&buf, "{s}{s}{s}", .{ before, sep, after }) catch return);
}

/// As teclas da busca. Depois de desenhar: aqui a busca pode fechar.
pub fn keys(ctx: *d.Ctx) void {
    const st = ctx.st;
    if (st.palette.open or st.popup != .none or st.viewer != null) return;
    // O ImGui solta a caixa no próprio quadro do Esc: vale como estava antes.
    if (c.ImGui_IsKeyPressed(c.ImGuiKey_Escape) and (was_active or !ctx.io.*.WantTextInput)) return close();
    if (!was_active) return;
    const n = results.items.len;
    const with_sugg = sugg.count > 0;
    if (c.ImGui_IsKeyPressed(c.ImGuiKey_DownArrow)) {
        if (with_sugg) {
            sugg.move(1);
        } else if (n > 0) {
            selected = (selected + 1) % n;
            arrow_moved = true;
            scroll_to_selected = true;
        }
    }
    if (c.ImGui_IsKeyPressed(c.ImGuiKey_UpArrow)) {
        if (with_sugg) {
            sugg.move(-1);
        } else if (n > 0) {
            selected = (selected + n - 1) % n;
            arrow_moved = true;
            scroll_to_selected = true;
        }
    }
    if (tab_pressed) {
        tab_pressed = false;
        if (with_sugg) if (sugg.selected orelse (if (sugg.no_default) null else @as(?usize, 0))) |i| sugg.accept(ctx, i);
        return;
    }
    if (c.ImGui_IsKeyPressed(c.ImGuiKey_Enter) or c.ImGui_IsKeyPressed(c.ImGuiKey_KeypadEnter)) {
        if (with_sugg) if (sugg.selected) |i| return sugg.accept(ctx, i);
        // Escolheu com as setas, ou já está vendo o que o Discord achou: abre a mensagem.
        const same_answer = source == .server and server == .done and n > 0;
        if (n > 0 and (arrow_moved or same_answer)) return choose(ctx, results.items[selected]);
        askServer(ctx);
    }
}

pub fn choose(ctx: *d.Ctx, r: Result) void {
    arrow_moved = false;
    // Uma DM fechada (não está na lista): abre pela pessoa e vai até a mensagem.
    if (ctx.store.channel(r.channel) == null and r.dm_with != 0) return ctx.act(.{ .open_dm_message = .{ .user = r.dm_with, .id = r.id } });
    ctx.act(.{ .open_message = .{ .channel = r.channel, .id = r.id } });
}

// --- A busca do Discord -----------------------------------------------------------------

pub fn askServer(ctx: *d.Ctx) void {
    offset = 0;
    send(ctx, .enter);
}

pub fn changeSort(ctx: *d.Ctx, to: sq.Sort) void {
    sort = to;
    offset = 0;
    send(ctx, .enter);
}

pub fn changePage(ctx: *d.Ctx, to: u32) void {
    offset = to;
    send(ctx, .enter);
}

fn setProblem(comptime pt: []const u8, comptime en: []const u8, args: anytype) void {
    problem_len = i18n.fmt(&problem_buf, pt, en, args).len;
}

fn findChannel(ctx: *d.Ctx, guild: Id, needle: []const u8) ?Id {
    var best: ?Id = null;
    var best_score: u8 = 0;
    for (ctx.store.channelsOf(guild)) |id| {
        const cs = ctx.store.channel(id) orelse continue;
        if (!cs.info.hasChat()) continue;
        var b: [64]u8 = undefined;
        const name = sq.foldInto(&b, cs.info.name);
        const score: u8 = if (std.mem.eql(u8, name, needle)) 3 else if (std.mem.startsWith(u8, name, needle)) 2 else if (std.mem.indexOf(u8, name, needle) != null) 1 else 0;
        if (score > best_score) {
            best = id;
            best_score = score;
        }
    }
    return best;
}

/// Quem pediu: o Enter (e os botões), a busca enquanto digita, ou o Discord ainda indexando.
const How = enum { enter, auto, retry };

/// O pedido pronto, com a chave da pergunta (o mesmo texto de antes não sai de novo).
const Prepared = struct { r: ev.SearchRequest, key: u64 };

fn keyOf(r: *const ev.SearchRequest) u64 {
    return sq.askKey(r.guild, r.channel, r.params);
}

/// A pergunta que o texto de agora faria (a página 0, na ordem de agora); 0 = nenhuma.
fn keyNow(ctx: *d.Ctx, q: *const sq.Query) u64 {
    const saved = offset;
    defer offset = saved;
    offset = 0;
    const p = prepare(ctx, q, false) orelse return 0;
    defer alloc.free(p.r.params);
    return p.key;
}

/// O pedido da página atual, sem mandar. `loud`: explica o que não deixa (o Enter); calado,
/// só não monta (a busca enquanto digita, e a conferência de "é a mesma pergunta?").
fn prepare(ctx: *d.Ctx, q: *const sq.Query, loud: bool) ?Prepared {
    if (q.invalid_len > 0) {
        if (loud) setProblem("Não entendi este filtro: {s}. Datas como 2026-11-06 ou 06/11/2026.", "I didn't understand this filter: {s}. Dates look like 2026-11-06 or 06/11/2026.", .{q.invalid()});
        return null;
    }
    if (q.empty()) return null;
    resolve(ctx, q);
    // Duas pessoas com o nome: a lista pergunta qual (a linha de situação diz), nada sai.
    if (who_from.tied() or who_mentions.tied()) return null;
    var ids: sq.ApiIds = .{};
    if (q.from_len > 0) ids.author = if (who_from.id != 0) who_from.id else {
        if (loud) setProblem("Não achei \"{s}\" entre as pessoas que o app já carregou.", "Couldn't find \"{s}\" among the people the app has loaded.", .{q.from()});
        return null;
    };
    if (q.mentions_len > 0) ids.mentions = if (who_mentions.id != 0) who_mentions.id else {
        if (loud) setProblem("Não achei \"{s}\" entre as pessoas que o app já carregou.", "Couldn't find \"{s}\" among the people the app has loaded.", .{q.mentions()});
        return null;
    };
    // Do lado das DMs, sem conversa aberta ou com "Todas as DMs": em todas as DMs e grupos,
    // os mesmos filtros (menos o de canal), num corpo JSON.
    if (dmTodas(ctx)) {
        if (q.in_len > 0) {
            if (loud) setProblem("O filtro de canal só vale dentro de um servidor.", "The channel filter only works inside a server.", .{});
            return null;
        }
        var b: std.ArrayList(u8) = .empty;
        defer b.deinit(alloc);
        sq.tabsBody(&b, alloc, q, ids, sort, offset) catch return null;
        const owned = alloc.dupe(u8, b.items) catch return null;
        const r: ev.SearchRequest = .{ .req = 0, .guild = 0, .channel = 0, .params = owned };
        return .{ .r = r, .key = keyOf(&r) };
    }
    // O Discord busca no servidor inteiro (um por vez); em conversa direta, nela.
    const ch = ctx.st.activeChannel() orelse {
        if (loud) setProblem("Abra um servidor ou uma conversa para buscar no Discord.", "Open a server or a conversation to search Discord.", .{});
        return null;
    };
    const cs = ctx.store.channel(ch) orelse {
        if (loud) setProblem("Abra um servidor ou uma conversa para buscar no Discord.", "Open a server or a conversation to search Discord.", .{});
        return null;
    };
    const guild = cs.info.guild;
    if (q.in_len > 0) {
        if (guild == 0) {
            if (loud) setProblem("O filtro de canal só vale dentro de um servidor.", "The channel filter only works inside a server.", .{});
            return null;
        }
        ids.channel = findChannel(ctx, guild, q.in()) orelse {
            if (loud) setProblem("Não achei o canal \"{s}\" neste servidor.", "Couldn't find channel \"{s}\" in this server.", .{q.in()});
            return null;
        };
    } else if (!everywhere) {
        // A etiqueta do canal (o Ctrl+F): o Discord busca só nele.
        const chip = channelChip(ctx);
        if (chip != 0) ids.channel = chip;
    }
    var buf: [1024]u8 = undefined;
    const params = sq.apiParams(&buf, q, ids, sort, offset) orelse {
        if (loud) setProblem("Essa busca ficou longa demais.", "This search got too long.", .{});
        return null;
    };
    const owned = alloc.dupe(u8, params) catch return null;
    const r: ev.SearchRequest = .{ .req = 0, .guild = guild, .channel = ch, .params = owned };
    return .{ .r = r, .key = keyOf(&r) };
}

/// Pede a página atual ao Discord.
fn send(ctx: *d.Ctx, how: How) void {
    if (how != .auto) problem_len = 0;
    const src = text();
    const q = sq.Query.parse(src);
    if (how == .auto and !sq.autoReady(&q)) return;
    if (q.invalid_len > 0) {
        if (how != .auto) setProblem("Não entendi este filtro: {s}. Datas como 2026-11-06 ou 06/11/2026.", "I didn't understand this filter: {s}. Dates look like 2026-11-06 or 06/11/2026.", .{q.invalid()});
        return;
    }
    if (q.empty()) return;
    // Sem conexão: nem tenta. Fica o que está neste computador, com o aviso.
    if (how != .auto and (ctx.store.connection == .offline or ctx.store.connection == .failed)) {
        remember(src);
        req_id +%= 1;
        source = .local;
        server = .failed;
        offline = true;
        rebuild(ctx, false);
        return;
    }
    offline = false;
    const p = prepare(ctx, &q, how != .auto) orelse {
        // O Enter num nome de duas pessoas: a caixa continua com o foco (o ImGui solta ela no
        // Enter), e a lista que pergunta qual continua aberta.
        if (how == .enter and tiedFilter() != null) refocusEnd();
        return;
    };
    // Enquanto digita, a mesma pergunta não sai de novo, e o "de:" e o "menciona:" só com a
    // pessoa escolhida na lista ou com o nome inteiro (o começo de um nome a caminho de
    // outro não é ninguém ainda).
    if (how == .auto and (p.key == sent_key or !personSure(&q))) return alloc.free(p.r.params);
    sent(ctx, src, q, p, how);
}

fn personSure(q: *const sq.Query) bool {
    if (q.from_len > 0 and !(who_from.picked or who_from.exact)) return false;
    if (q.mentions_len > 0 and !(who_mentions.picked or who_mentions.exact)) return false;
    return true;
}

/// O pedido sai (o `req` é o daqui) e a tela passa a esperar o Discord.
fn sent(ctx: *d.Ctx, src: []const u8, q: sq.Query, p: Prepared, how: How) void {
    req_id +%= 1;
    var rq = p.r;
    rq.req = req_id;
    // A que sai sozinha cuida do próprio ritmo: um 429 volta na hora (sem esperar e repetir
    // na fila da rede, sem aviso, sem segurar o envio e o histórico) e ela espera a pausa.
    rq.paced = how == .auto;
    ctx.act(.{ .search_messages = rq });
    inflight = .{ .req = req_id, .key = p.key, .at_ms = ctx.now_ms, .auto = how == .auto };
    asked_scope = .{ .guild = rq.guild, .channel = if (rq.guild != 0) 0 else rq.channel };
    sent_key = p.key;
    edited_ms = 0;
    // Tentando de novo porque o Discord ainda indexava: a tela continua explicando isso.
    if (server == .indexing) {
        retry_at_ms = ctx.now_ms + 60_000;
    } else {
        retries = 0;
        server = .loading;
    }
    source = .server;
    view_query = q;
    // As últimas buscas: as pedidas (a que saiu sozinha enquanto digitava não entra).
    if (how == .enter) remember(src);
    clearResults();
    selected = 0;
    arrow_moved = false;
    scroll_to_selected = false;
    view.scroll_y = 0;
}

fn remember(s: []const u8) void {
    var at: usize = recent_n;
    for (0..recent_n) |i| {
        if (std.mem.eql(u8, recent(i), s)) at = i;
    }
    if (at == recent_n) {
        if (recent_n < recent_buf.len) recent_n += 1 else at = recent_buf.len - 1;
    }
    if (at >= recent_n) at = recent_n - 1;
    var i = at;
    while (i > 0) : (i -= 1) {
        recent_buf[i] = recent_buf[i - 1];
        recent_len[i] = recent_len[i - 1];
    }
    const n = @min(s.len, recent_buf[0].len);
    @memcpy(recent_buf[0][0..n], s[0..n]);
    recent_len[0] = @intCast(n);
}

fn freeHits(hits: []ev.SearchHit) void {
    for (hits) |h| {
        alloc.free(h.author_name);
        alloc.free(h.content);
        alloc.free(h.files);
    }
    if (hits.len > 0) alloc.free(hits);
}

/// A resposta chegou (da thread da interface, entre os quadros).
pub fn deliver(r: ev.SearchResults) void {
    if (delivered) |old| freeHits(old.hits);
    delivered = r;
}

fn dropKept() void {
    if (kept) |k| freeHits(k.hits);
    kept = null;
}

fn takeDelivered(ctx: *d.Ctx) void {
    const r = delivered orelse return;
    delivered = null;
    const key = inflight.key;
    const was_auto = r.req == inflight.req and inflight.auto;
    if (r.req == inflight.req) inflight = .{};
    // O limite vale mesmo para a resposta que já não está na tela.
    if (was_auto) autoLimit(ctx, r);
    if (r.req != req_id or r.status != .ok) freeHits(r.hits);
    if (r.req != req_id) return;
    switch (r.status) {
        .ok => {
            server = .done;
            total = r.total;
            // Fica guardada: a mesma pergunta de novo, ou a etiqueta do servidor tirada.
            dropKept();
            kept = .{ .hits = r.hits, .total = r.total, .key = key, .offset = offset };
            loadHits(ctx, r.hits);
        },
        .indexing => {
            retries +|= 1;
            if (retries > 10) return serverFailed(ctx);
            server = .indexing;
            indexed = r.indexed;
            retry_at_ms = ctx.now_ms + @max(r.retry_ms, 1000);
        },
        .forbidden => server = .forbidden,
        .failed => serverFailed(ctx),
        .rate_limited => if (was_auto) autoBack(ctx) else serverFailed(ctx),
    }
}

/// A busca enquanto digita e o limite do Discord: um 429 para ela pelo que ele pediu
/// (dobrando a cada 429 seguido, core/search_query.zig `autoPausa`); uma resposta boa zera.
fn autoLimit(ctx: *d.Ctx, r: ev.SearchResults) void {
    switch (r.status) {
        .rate_limited => {
            auto_429 +|= 1;
            auto_pausa_ms = ctx.now_ms + sq.autoPausa(r.retry_ms, auto_429);
        },
        .ok => auto_429 = 0,
        else => {},
    }
}

/// O 429 de uma pergunta que saiu sozinha: sem aviso nem erro na tela, volta ao que está
/// neste computador, e a mesma pergunta sai de novo depois da pausa.
fn autoBack(ctx: *d.Ctx) void {
    source = .local;
    server = .idle;
    total = 0;
    sent_key = 0;
    edited_ms = ctx.now_ms;
    rebuild(ctx, false);
}

/// Até quando a busca enquanto digita espera um 429 (o QA confere).
pub fn autoPausedUntil() i64 {
    return auto_pausa_ms;
}

/// Sem resposta: fica o que está neste computador, com um aviso.
fn serverFailed(ctx: *d.Ctx) void {
    source = .local;
    server = .failed;
    offline = false;
    rebuild(ctx, false);
}

fn order() bi.Order {
    return switch (sort) {
        .newest => .newest,
        .oldest => .oldest,
        .relevance => .relevance,
    };
}

/// A resposta do Discord. Na primeira página, o que está neste computador entra junto,
/// cada mensagem uma vez: o Discord só acrescenta o que não está aqui.
fn loadHits(ctx: *d.Ctx, server_hits: []const ev.SearchHit) void {
    clearResults();
    const ra = res_arena.allocator();
    const term = firstTerm(&view_query);
    local_hits.clearRetainingCapacity();
    found = 0;
    if (offset == 0 and !view_query.serverOnly()) found = busca.find(ctx.store, &view_query, text(), sort == .oldest, max_results, localScope(ctx, &view_query), &local_hits);
    shown_gen = busca.generation();
    shown_place = localPlace(ctx);
    const ix = busca.current();
    var local_ids: std.ArrayList(Id) = .empty;
    defer local_ids.deinit(alloc);
    var server_ids: std.ArrayList(Id) = .empty;
    defer server_ids.deinit(alloc);
    var items: std.ArrayList(bi.Item) = .empty;
    defer items.deinit(alloc);
    local_ids.ensureTotalCapacity(alloc, local_hits.items.len) catch return;
    server_ids.ensureTotalCapacity(alloc, server_hits.len) catch return;
    for (local_hits.items) |h| local_ids.appendAssumeCapacity(h.id);
    for (server_hits) |h| server_ids.appendAssumeCapacity(h.id);
    bi.merge(alloc, local_ids.items, server_ids.items, order(), &items) catch return;
    for (items.items) |it| {
        var r: ?Result = null;
        if (it.origin != .server) if (ix) |x| {
            r = localResult(ctx, ra, x, local_hits.items[it.local_i].doc, &view_query);
        };
        if (r == null and it.origin != .local) {
            r = serverResult(ctx, ra, server_hits[it.server_i], term);
            // Numa página seguinte, a que também está aqui continua marcada.
            if (r) |*x| x.local = busca.contains(x.id);
        }
        results.append(alloc, r orelse continue) catch return;
    }
}

fn serverResult(ctx: *d.Ctx, ra: std.mem.Allocator, h: ev.SearchHit, term: []const u8) ?Result {
    const name = if (ctx.store.user(h.author)) |u| u.name else h.author_name;
    // Uma DM fechada (fora da lista): "@pessoa", que o clique abre de novo.
    const where = if (ctx.store.channel(h.channel)) |cs|
        whereLabel(ctx, ra, cs) catch return null
    else if (h.dm_with != 0)
        std.fmt.allocPrint(ra, "@{s}", .{if (ctx.store.user(h.dm_with)) |u| u.name else "?"}) catch return null
    else
        i18n.tr("canal que não está na lista", "channel not in the list");
    var r: Result = .{
        .channel = h.channel,
        .id = h.id,
        .ts = @divTrunc(types.snowflakeTime(h.id), 1000),
        .author_id = h.author,
        .author = ra.dupe(u8, name) catch return null,
        .where = where,
        .snippet = "",
        .dm_with = h.dm_with,
    };
    snippet(ctx, ra, &r, h.content, h.files, term);
    return r;
}
