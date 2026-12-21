//! QA da busca de mensagens no painel: filtros, sugestões, a conversa com o Discord (o servidor
//! de mentira guarda a consulta que iria para a API), páginas, ordem e os estados de erro.
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const R = @import("qa_runner.zig");
const Op = R.Op;
const qa = @import("ui/qa.zig");
const search = @import("ui/search.zig");
const sugg = @import("ui/search_sugg.zig");
const i18n = @import("ui/i18n.zig");
const sq = @import("core/search_query.zig");
const gw = @import("net/fake_gateway.zig");
const types = @import("core/types.zig");
const busca_local = @import("net/busca_local.zig");
const Window = @import("platform/window.zig").Window;
const Id = types.Id;

const geral: Id = 500005;
const memes: Id = 500006;

fn s(name: []const u8) Op {
    return .{ .section = name };
}
fn click(k: []const u8) Op {
    return .{ .click = .{ .mark = k } };
}
fn expect(name: []const u8, f: *const fn (*App) bool) Op {
    return .{ .expect = .{ .name = name, .check = f, .timeout_ms = 6000 } };
}
fn key(k: c_int) Op {
    return .{ .key = .{ .key = k } };
}

fn params() []const u8 {
    return gw.sent.search_params[0..gw.sent.search_len.load(.acquire)];
}
fn sent(part: []const u8) bool {
    return std.mem.indexOf(u8, params(), part) != null;
}
fn done() bool {
    return search.source == .server and search.server == .done;
}

fn toGeral(app: *App) void {
    app.handle(.{ .open_message = .{ .channel = geral, .id = 0 } });
}
fn isOpen(_: *App) bool {
    return search.open and qa.find("search-input") != null;
}
fn isClosed(_: *App) bool {
    return !search.open;
}
fn hintInk(app: *App) bool {
    return R.hasInk(app, "search-input");
}
fn tipsShown(_: *App) bool {
    return qa.find("search-tip:from:") != null and qa.find("search-tip:pinned:") != null;
}
fn toJa(_: *App) void {
    i18n.set("ja");
}
fn toRu(_: *App) void {
    i18n.set("ru");
}
fn toPt(_: *App) void {
    i18n.set("pt");
}
fn suggShown(_: *App) bool {
    return sugg.count > 0 and qa.find("search-sugg:0") != null;
}
/// Em japonês e russo a sugestão põe a palavra que o analisador entende, não a traduzida.
fn pickedImage(_: *App) bool {
    const q = sq.Query.parse(search.text());
    return std.mem.indexOf(u8, search.text(), "has:image") != null and q.has_image and q.invalid_len == 0;
}
fn pickedToday(_: *App) bool {
    const q = sq.Query.parse(search.text());
    return std.mem.indexOf(u8, search.text(), "before:today") != null and q.max_id != 0 and q.invalid_len == 0;
}
fn typedFrom(_: *App) bool {
    return std.mem.eql(u8, search.text(), "from:") and sugg.count > 0 and qa.find("search-sugg:0") != null;
}
fn pickedPerson(_: *App) bool {
    const t = search.text();
    return std.mem.startsWith(u8, t, "from:") and t.len > 6 and t[t.len - 1] == ' ';
}
fn isEmpty(_: *App) bool {
    return search.text().len == 0;
}
fn localOnly(_: *App) bool {
    return search.source == .local and qa.find("search-run") != null;
}
/// Quantas da lista vieram só do Discord (as daqui são marcadas).
fn serverOnlyCount() usize {
    var n: usize = 0;
    for (search.results.items) |r| n += @intFromBool(!r.local);
    return n;
}
fn noDupes() bool {
    for (search.results.items, 0..) |a, i| {
        for (search.results.items[i + 1 ..]) |b| if (a.id == b.id) return false;
    }
    return true;
}
/// A primeira página do Discord junto com o que está aqui: as 25 dele, as daqui marcadas,
/// cada mensagem uma vez, mais novas primeiro.
fn firstPage(_: *App) bool {
    if (!done() or search.total != 60 or serverOnlyCount() != 25 or search.found == 0 or !noDupes()) return false;
    for (search.results.items[1..], 0..) |r, i| if (r.id > search.results.items[i].id) return false;
    return search.results.items.len == 25 + @min(search.found, 200) and qa.find("search-local:0") != null and
        sent("content=zig") and sent("sort_by=timestamp") and sent("sort_order=desc") and sent("offset=0");
}
fn secondPage(_: *App) bool {
    return done() and search.offset == 25 and search.results.items.len == 25 and sent("offset=25");
}
fn byRelevance(_: *App) bool {
    return done() and search.offset == 0 and sent("sort_by=relevance") and sent("offset=0");
}
var last_result: struct { ch: Id = 0, id: Id = 0 } = .{};
fn noteResult(_: *App) void {
    if (search.results.items.len == 0) return;
    const r = search.results.items[0];
    last_result = .{ .ch = r.channel, .id = r.id };
}
fn jumped(app: *App) bool {
    if (!search.open or app.st.activeChannel() != last_result.ch) return false;
    var b: [40]u8 = undefined;
    return qa.find(std.fmt.bufPrint(&b, "msg:{d}", .{last_result.id}) catch return false) != null;
}
fn filtersSent(app: *App) bool {
    if (!done()) return false;
    var it = app.store.users.valueIterator();
    var ana: Id = 0;
    while (it.next()) |u| if (std.mem.indexOf(u8, u.name, "ana") != null) {
        ana = u.id;
    };
    var b: [48]u8 = undefined;
    const author = std.fmt.bufPrint(&b, "author_id={d}", .{ana}) catch return false;
    return ana != 0 and sent(author) and sent("has=image") and sent("channel_id=500006") and sent("max_id=") and !sent("content=");
}
fn chipsShown(_: *App) bool {
    return qa.find("search-chip:0") != null and qa.find("search-chip:3") != null;
}
fn chipRemoved(_: *App) bool {
    return std.mem.indexOf(u8, search.text(), "has:") == null and std.mem.indexOf(u8, search.text(), "from:ana") != null and qa.find("search-chip:2") != null and qa.find("search-chip:3") == null;
}
var searches_before: u64 = 0;
fn noteSearches(_: *App) void {
    searches_before = gw.sent.searches.load(.monotonic);
}
fn problemNoRequest(_: *App) bool {
    return search.problem().len > 0 and gw.sent.searches.load(.monotonic) == searches_before;
}
fn serverOnlyAsked(_: *App) bool {
    return done() and sent("pinned=true") and search.results.items.len > 0;
}
fn serverOnlyHint(_: *App) bool {
    return search.source == .local and search.serverOnly() and search.results.items.len == 0;
}
fn failedShown(_: *App) bool {
    return search.server == .failed and search.source == .local and qa.find("search-retry") != null;
}
fn retried(_: *App) bool {
    return gw.sent.searches.load(.monotonic) > searches_before and search.server == .failed;
}
fn forbiddenShown(_: *App) bool {
    return search.server == .forbidden and search.source == .server;
}
fn indexingThenDone(_: *App) bool {
    return done() and search.total == 60 and gw.sent.searches.load(.monotonic) >= searches_before + 2;
}
/// O Discord não achou nada: fica só o que está neste computador (pode ser nada).
fn noResults(_: *App) bool {
    if (!done() or search.total != 0) return false;
    for (search.results.items) |r| if (!r.local) return false;
    return true;
}
fn recentShown(_: *App) bool {
    return search.recentCount() > 0 and qa.find("search-recent:0") != null;
}
fn tabCompleted(_: *App) bool {
    return std.mem.eql(u8, search.text(), "in:memes ");
}
fn palettePanelNarrow(app: *App) bool {
    // O painel reserva lugar: a conversa fica toda à esquerda dele.
    return search.panel.x > 0 and search.panel.right() <= app.io.*.DisplaySize.x + 1 and qa.find("composer") != null and qa.find("composer").?.right() <= search.panel.x + 1;
}

// --- Neste computador ---------------------------------------------------------------

/// Tudo daqui, nada perguntado ao Discord, e cada trecho com `piece` (sem acento).
fn allLocalWith(piece: []const u8) bool {
    if (search.source != .local or search.scanning or search.results.items.len == 0) return false;
    if (gw.sent.searches.load(.monotonic) != searches_before) return false;
    for (search.results.items) |r| if (!r.local or !sq.containsFold(r.snippet, piece)) return false;
    return qa.find("search-local:0") != null;
}
var timing_logged = false;
fn prefixFound(_: *App) bool {
    if (!allLocalWith("hypr")) return false;
    const st = busca_local.stats();
    if (!timing_logged) {
        timing_logged = true;
        std.log.info("busca local: {d} mensagens no índice, {d} palavras, {d} KB na memória, consulta em {d} µs", .{ st.docs, st.words, st.mem / 1024, busca_local.last_query_ns / 1000 });
    }
    // O orçamento: bem menos de 10 ms (no build de depuração, só que respondeu).
    return @import("builtin").mode == .debug or busca_local.last_query_ns < 10 * std.time.ns_per_ms;
}
fn accentFound(_: *App) bool {
    return allLocalWith("nao sei");
}
fn wallpaperFound(_: *App) bool {
    return allLocalWith("wallp");
}

/// Uma mensagem chegando, editada e apagada como se viesse do Discord.
var injected: Id = 0;
fn push(app: *App, e: @import("core/event.zig").Event) void {
    app.events.push(e);
    Window.wake(app.win.wake_type, .gateway);
}
fn injectMessage(app: *App) void {
    injected = types.makeSnowflake(gw.nowMs(), 0x3c123);
    const content = std.heap.c_allocator.dupe(u8, "qa: alguém tocou xilofone na call") catch return;
    push(app, .{ .message_create = .{ .id = injected, .channel = geral, .author = 1001, .timestamp = @divTrunc(gw.nowMs(), 1000), .content = content } });
}
fn editInjected(app: *App) void {
    const content = std.heap.c_allocator.dupe(u8, "qa: era um trombone, na verdade") catch return;
    push(app, .{ .message_update = .{ .channel = geral, .id = injected, .content = content } });
}
fn deleteInjected(app: *App) void {
    push(app, .{ .message_delete = .{ .channel = geral, .id = injected } });
}
fn topIsInjected() bool {
    if (search.results.items.len == 0 or search.source != .local) return false;
    return search.results.items[0].id == injected and search.results.items[0].local;
}
fn injectedFound(_: *App) bool {
    return topIsInjected();
}
fn injectedListed() bool {
    for (search.results.items) |r| if (r.id == injected) return true;
    return false;
}
fn editedAway(_: *App) bool {
    return search.source == .local and !injectedListed();
}
fn injectedEdited(_: *App) bool {
    return topIsInjected() and sq.containsFold(search.results.items[0].snippet, "trombone");
}
fn deletedGone(_: *App) bool {
    return search.source == .local and !injectedListed() and !busca_local.contains(injected);
}

/// A última mensagem do canal, apagada com o app fechado: a página mais nova não traz ela
/// (e o servidor de mentira não guarda o que chega ao vivo, então tirar a conversa da
/// memória e abrir de novo é o mesmo caso).
var away: Id = 0;
fn injectAway(app: *App) void {
    away = types.makeSnowflake(gw.nowMs(), 0x3c124);
    const content = std.heap.c_allocator.dupe(u8, "qa: some enquanto o app está fechado") catch return;
    push(app, .{ .message_create = .{ .id = away, .channel = geral, .author = 1001, .timestamp = @divTrunc(gw.nowMs(), 1000), .content = content } });
}
fn awayIndexed(app: *App) bool {
    return busca_local.contains(away) and app.st.activeChannel() == geral;
}
fn reopenGeral(app: *App) void {
    const cs = app.store.channel(geral) orelse return;
    app.store.unload(cs);
    app.actions.append(app.gpa, .{ .focus_tab = app.st.tab }) catch {};
}
fn awayPruned(app: *App) bool {
    const cs = app.store.channel(geral) orelse return false;
    return cs.history == .loaded and !cs.cached and cs.messages.items.len > 0 and !busca_local.contains(away);
}

fn goOffline(app: *App) void {
    @import("ui/root.zig").qa_banner = true;
    app.store.connection = .offline;
    searches_before = gw.sent.searches.load(.monotonic);
}
fn backOnline(app: *App) void {
    app.store.connection = .ready;
    @import("ui/root.zig").qa_banner = false;
}
fn offlineLocal(app: *App) bool {
    return app.store.connection == .offline and wallpaperFound(app);
}
fn offlineNoAsk(_: *App) bool {
    return search.offline and search.server == .failed and search.source == .local and search.results.items.len > 0 and
        gw.sent.searches.load(.monotonic) == searches_before and qa.find("search-failed:offline") != null;
}

/// O índice vai para o disco, sai da memória e volta ao abrir a busca.
var loads_before: u32 = 0;
var docs_before: usize = 0;
fn flushAndRelease(_: *App) void {
    busca_local.flush();
    search.close();
    loads_before = busca_local.loads;
    docs_before = busca_local.stats().docs;
    _ = search.releaseIdle(true);
}
fn released(_: *App) bool {
    const st = busca_local.stats();
    // O que chega depois (uma página pedida pelo pulo acima) fica num índice pequeno, só
    // desta sessão: o do disco não volta até a busca abrir.
    return busca_local.isReleased() and st.docs < docs_before and st.disk > 0 and
        @import("platform/sys.zig").fileSize("qa-out/cache/demo/" ++ @import("net/msg_cache.zig").search_index_file) == st.disk;
}
fn reloaded(app: *App) bool {
    return busca_local.loads > loads_before and prefixFound(app);
}
fn statsShown(_: *App) bool {
    const st = busca_local.stats();
    return qa.find("search-index-stats") != null and st.docs > 0 and st.mem > 0 and st.disk > 0;
}
fn settingsOpen(app: *App) bool {
    return app.st.settings.open;
}

// --- Servidor, pessoas com o mesmo nome e a busca enquanto digita ----------------------

const g0: Id = 500_000;
const kaique: Id = 1003;
/// Um bot com o mesmo nome do kaique, no mesmo servidor (como o bot do dono com o nome dele).
const twin: Id = 1099;
var twin_msg: Id = 0;
var scatter: [3]Id = @splat(0);

pub fn autoOff(app: *App) void {
    app.st.settings.search_discord_typing = false;
}
fn autoOn(app: *App) void {
    app.st.settings.search_discord_typing = true;
}
fn openSearch(_: *App) void {
    search.focusOrStart();
}
fn restart(_: *App) void {
    search.close();
    search.start();
}
/// A mesma palavra no #geral, no #geral de outro servidor e no de um terceiro.
fn injectScattered(app: *App) void {
    const chans = [_]Id{ geral, gw.channelId(1, 4), gw.channelId(3, 4) };
    for (chans, 0..) |ch, i| {
        const id = types.makeSnowflake(gw.nowMs(), 0x3c200 + @as(u32, @intCast(i)));
        scatter[i] = id;
        const content = std.heap.c_allocator.dupe(u8, "qa: uma zebralistrada passou por aqui") catch return;
        push(app, .{ .message_create = .{ .id = id, .channel = ch, .author = 1002, .timestamp = @divTrunc(gw.nowMs(), 1000), .content = content } });
    }
}
fn chipShown(_: *App) bool {
    return search.open and !search.everywhere and qa.find("search-scope-chip") != null;
}
fn listed(id: Id) bool {
    for (search.results.items) |r| if (r.id == id) return true;
    return false;
}
fn zebraHere(_: *App) bool {
    if (search.source != .local or search.scanning) return false;
    return search.results.items.len == 1 and listed(scatter[0]);
}
fn zebraEverywhere(_: *App) bool {
    if (!search.everywhere or qa.find("search-scope-chip") != null or search.source != .local) return false;
    return search.results.items.len == 3 and listed(scatter[0]) and listed(scatter[1]) and listed(scatter[2]);
}
fn everywhereNoted(_: *App) bool {
    return qa.find("search-everywhere-note") != null;
}
fn everywhereAsked(_: *App) bool {
    return done() and search.everywhere and search.found == 3 and listed(scatter[1]) and sent("content=zebral&") and
        gw.sent.searches.load(.monotonic) == searches_before + 1 and qa.find("search-everywhere-note") != null;
}
fn chipGone(_: *App) bool {
    return search.everywhere and qa.find("search-scope-chip") == null;
}
fn toOtherServer(app: *App) void {
    app.handle(.{ .open_message = .{ .channel = gw.channelId(1, 4), .id = 0 } });
}
fn chipOtherServer(app: *App) bool {
    return app.st.activeChannel() == gw.channelId(1, 4) and chipShown(app);
}

/// A mesma palavra no #memes, do mesmo servidor do #geral: a etiqueta do canal deixa de fora.
var memes_zebra: Id = 0;
fn injectMemes(app: *App) void {
    memes_zebra = types.makeSnowflake(gw.nowMs(), 0x3c210);
    const content = std.heap.c_allocator.dupe(u8, "qa: no memes também passou uma zebralistrada") catch return;
    push(app, .{ .message_create = .{ .id = memes_zebra, .channel = memes, .author = 1002, .timestamp = @divTrunc(gw.nowMs(), 1000), .content = content } });
}
fn closeSearch(_: *App) void {
    search.close();
}
fn channelChipShown(_: *App) bool {
    return search.open and search.canal == geral and qa.find("search-channel-chip") != null and qa.find("search-scope-chip") == null;
}
fn zebraInGeral(_: *App) bool {
    if (search.source != .local or search.scanning) return false;
    return search.results.items.len == 1 and listed(scatter[0]) and !listed(memes_zebra);
}
fn channelAsked(_: *App) bool {
    return done() and sent("content=zebral&") and sent("&channel_id=500005") and gw.sent.searches.load(.monotonic) == searches_before + 1;
}
fn serverChipBack(_: *App) bool {
    return search.canal == 0 and !search.everywhere and qa.find("search-channel-chip") == null and qa.find("search-scope-chip") != null;
}
fn serverAskedAgain(app: *App) bool {
    // Sem a etiqueta do canal: o Discord recebe a pergunta de novo, sem o canal, e o que
    // está aqui inclui o #memes.
    return serverChipBack(app) and done() and sent("content=zebral&") and !sent("channel_id=") and
        gw.sent.searches.load(.monotonic) == searches_before + 2 and listed(memes_zebra) and listed(scatter[0]);
}
fn zebraInServer(app: *App) bool {
    if (search.source != .local or search.scanning) return false;
    return serverChipBack(app) and listed(scatter[0]) and listed(memes_zebra) and !listed(scatter[1]);
}

fn injectTwin(app: *App) void {
    const name = std.heap.c_allocator.dupe(u8, "kaique") catch return;
    app.store.apply(.{ .user_upsert = .{ .id = twin, .name = name, .bot = true } }, 0) catch {};
    for ([_]Id{ kaique, twin }) |u| {
        if (!app.store.members.contains(.{ g0, u })) app.store.members.put(app.store.gpa, .{ g0, u }, .{}) catch {};
    }
    twin_msg = types.makeSnowflake(gw.nowMs(), 0x3c300);
    const content = std.heap.c_allocator.dupe(u8, "qa: o bot do kaique também fala da zebralistrada") catch return;
    push(app, .{ .message_create = .{ .id = twin_msg, .channel = geral, .author = twin, .timestamp = @divTrunc(gw.nowMs(), 1000), .content = content } });
}
fn twinsListed(_: *App) bool {
    if (!search.who_from.tied() or sugg.selected != null) return false;
    if (sugg.indexOf(kaique) == null or sugg.indexOf(twin) == null) return false;
    return std.mem.indexOf(u8, sugg.hintOf(twin), "BOT") != null and qa.find("search-sugg-user:1099") != null;
}
/// O que está aqui é só de `who` (pelo ID, não pelo nome).
fn localOnlyFrom(who: []const Id) bool {
    for (search.results.items) |r| {
        if (!r.local) continue;
        if (std.mem.indexOfScalar(Id, who, r.author_id) == null) return false;
    }
    return true;
}
fn tieNoRequest(_: *App) bool {
    return search.source == .local and gw.sent.searches.load(.monotonic) == searches_before and qa.find("search-tie") != null and
        listed(twin_msg) and localOnlyFrom(&.{ kaique, twin }) and qa.find("search-sugg-user:1003") != null;
}
fn humanChip(_: *App) bool {
    return search.who_from.picked and search.who_from.id == kaique and qa.find("search-chip-person:1003") != null and
        std.mem.endsWith(u8, search.text(), " ");
}
fn humanSent(_: *App) bool {
    return done() and sent("author_id=1003&") and !listed(twin_msg) and localOnlyFrom(&.{kaique}) and
        gw.sent.searches.load(.monotonic) == searches_before + 1;
}
fn twinsAsked(_: *App) bool {
    return search.who_from.tied() and sugg.indexOf(twin) != null and sugg.indexOf(kaique) != null and sugg.selected == null;
}
fn botPicked(_: *App) bool {
    return search.who_from.picked and search.who_from.id == twin and std.mem.endsWith(u8, search.text(), "zebral") and
        std.mem.startsWith(u8, search.text(), "from:kaique ");
}
fn botSent(_: *App) bool {
    return done() and sent("author_id=1099&") and listed(twin_msg) and localOnlyFrom(&.{twin});
}

fn autoAsked(_: *App) bool {
    return done() and sent("content=zig&") and gw.sent.searches.load(.monotonic) == searches_before + 1;
}
fn autoKept(_: *App) bool {
    return done() and std.mem.eql(u8, search.text(), "zig ") and gw.sent.searches.load(.monotonic) == searches_before;
}
fn autoAgain(_: *App) bool {
    return done() and sent("content=zig%20x&") and gw.sent.searches.load(.monotonic) == searches_before + 1;
}
fn nothingAsked(_: *App) bool {
    return search.source == .local and gw.sent.searches.load(.monotonic) == searches_before;
}
fn enterAsked(_: *App) bool {
    return done() and gw.sent.searches.load(.monotonic) == searches_before + 1;
}

// --- Os consertos da revisão (o ritmo, a troca de servidor, o "de:" a caminho) ------

/// Segurar o Backspace: a tecla fica apertada por vários quadros (o ImGui repete).
fn backspaceDown(app: *App) void {
    c.ImGuiIO_AddKeyEvent(app.io, c.ImGuiKey_Backspace, true);
}
fn backspaceUp(app: *App) void {
    c.ImGuiIO_AddKeyEvent(app.io, c.ImGuiKey_Backspace, false);
}
fn chipHeld(app: *App) bool {
    return search.text().len == 0 and chipShown(app);
}
fn zebraAskedHere(_: *App) bool {
    return done() and listed(scatter[0]);
}
/// Outro servidor: a resposta do Discord do servidor de antes saiu, fica o que está aqui
/// (só a mensagem deste), e nada que o Enter abriria de lá.
fn staleDropped(_: *App) bool {
    return search.source == .local and search.server == .idle and search.total == 0 and
        search.results.items.len == 1 and listed(scatter[1]) and !listed(scatter[0]) and !listed(scatter[2]);
}
fn toMemes(app: *App) void {
    app.handle(.{ .open_message = .{ .channel = memes, .id = 0 } });
}
fn keptInMemes(app: *App) bool {
    return autoKept(app) and app.st.activeChannel() == memes;
}
fn luluAsked(_: *App) bool {
    return done() and sent("author_id=1004&") and gw.sent.searches.load(.monotonic) == searches_before + 1;
}
/// A que saiu sozinha pediu para cuidar do próprio ritmo, e o 429 voltou: sem erro na tela,
/// o que está aqui fica, e ela espera.
fn autoPaused(_: *App) bool {
    return gw.sent.searches.load(.monotonic) == searches_before + 1 and gw.sent.search_paced.load(.acquire) == 1 and
        search.source == .local and search.server == .idle and search.problem().len == 0 and search.autoPausedUntil() != 0;
}
var pause_before: i64 = 0;
fn notePause(_: *App) void {
    pause_before = search.autoPausedUntil();
}
fn stillPaused(_: *App) bool {
    return gw.sent.searches.load(.monotonic) == searches_before + 1 and search.source == .local;
}
/// Passada a pausa, a mesma pergunta sai de novo; outro 429, e a pausa dobra (6 s).
fn askedAfterPause(_: *App) bool {
    return gw.sent.searches.load(.monotonic) == searches_before + 2 and search.autoPausedUntil() >= pause_before + 5000;
}

var rebuilds_before: u32 = 0;
var new_people: Id = 0;
fn noteRebuilds(_: *App) void {
    rebuilds_before = search.rebuilds;
}
/// Alguém novo no Store (como a lista de membros chegando num servidor grande).
fn newPerson(app: *App) void {
    new_people += 1;
    const name = std.fmt.allocPrint(std.heap.c_allocator, "qa pessoa {d}", .{new_people}) catch return;
    app.store.apply(.{ .user_upsert = .{ .id = 1200 + new_people, .name = name } }, 0) catch {};
}
fn fewRebuilds(_: *App) bool {
    return search.rebuilds -% rebuilds_before <= 1 and search.who_from.tied();
}
fn newKaique(app: *App) void {
    const name = std.heap.c_allocator.dupe(u8, "kaique") catch return;
    app.store.members.put(app.store.gpa, .{ g0, 1299 }, .{}) catch {};
    app.store.apply(.{ .user_upsert = .{ .id = 1299, .name = name } }, 0) catch {};
}
fn threeTied(_: *App) bool {
    return search.who_from.tied() and search.who_from.n == 3 and listed(twin_msg);
}

pub const ops = [_]Op{
    s("busca: o painel e os filtros"),
    // Os passos de antes contam com o Enter: a busca enquanto digita tem a parte dela.
    .{ .run = autoOff },
    .{ .run = toGeral },
    .{ .wait = 300 },
    click("header-find"),
    expect("a caixa do cabeçalho abre o painel", isOpen),
    expect("a dica aparece na caixa de texto", hintInk),
    expect("sem nada digitado, os filtros", tipsShown),
    expect("a conversa fica ao lado do painel, sem nada por baixo", palettePanelNarrow),
    .{ .wait = 200 },
    .{ .shot = "busca-vazia" },
    click("search-tip:from:"),
    expect("clicar num filtro escreve ele e sugere pessoas", typedFrom),
    .{ .wait = 150 },
    .{ .shot = "busca-sugestoes" },
    click("search-sugg:0"),
    expect("escolher a pessoa completa o filtro", pickedPerson),
    click("search-clear"),
    expect("o X limpa a caixa", isEmpty),
    .{ .text = "in:mem" },
    .{ .wait = 100 },
    key(c.ImGuiKey_Tab),
    expect("Tab completa o canal", tabCompleted),
    click("search-clear"),

    s("busca: sugestões em japonês vão na consulta sem traduzir"),
    .{ .run = toJa },
    .{ .text = "has:i" },
    expect("ja: has: sugere", suggShown),
    click("search-sugg:0"),
    expect("ja: escolher põe has:image, que a busca entende", pickedImage),
    click("search-clear"),
    .{ .text = "before:t" },
    expect("ja: before: sugere", suggShown),
    click("search-sugg:0"),
    expect("ja: escolher põe before:today, que a busca entende", pickedToday),
    click("search-clear"),

    s("busca: sugestões em russo vão na consulta sem traduzir"),
    .{ .run = toRu },
    .{ .text = "has:i" },
    expect("ru: has: sugere", suggShown),
    click("search-sugg:0"),
    expect("ru: escolher põe has:image, que a busca entende", pickedImage),
    click("search-clear"),
    .{ .text = "before:t" },
    expect("ru: before: sugere", suggShown),
    click("search-sugg:0"),
    expect("ru: escolher põe before:today, que a busca entende", pickedToday),
    click("search-clear"),
    .{ .run = toPt },

    s("busca: neste computador, na hora"),
    .{ .run = noteSearches },
    .{ .text = "hypr" },
    expect("o começo de uma palavra já acha, na hora e sem perguntar ao Discord", prefixFound),
    .{ .wait = 150 },
    .{ .shot = "busca-local" },
    click("search-clear"),
    .{ .text = "nao sei" },
    expect("sem acento acha com acento", accentFound),
    click("search-clear"),
    .{ .run = injectMessage },
    .{ .text = "xilof" },
    expect("a mensagem que acabou de chegar já aparece", injectedFound),
    .{ .run = editInjected },
    expect("editada: o texto antigo sai da busca", editedAway),
    click("search-clear"),
    .{ .text = "tromb" },
    expect("e o novo entra", injectedEdited),
    .{ .run = deleteInjected },
    expect("apagada: sai da busca e do índice", deletedGone),
    click("search-clear"),

    s("busca: sem conexão"),
    .{ .run = goOffline },
    .{ .text = "wallp" },
    expect("sem conexão, acha o que está neste computador", offlineLocal),
    key(c.ImGuiKey_Enter),
    expect("o Enter sem conexão não pergunta nada ao Discord e avisa", offlineNoAsk),
    .{ .wait = 150 },
    .{ .shot = "busca-offline" },
    .{ .run = noteResult },
    click("search-result:0"),
    .{ .expect = .{ .name = "clicar num resultado daqui pula até a mensagem", .check = jumped, .timeout_ms = 8000 } },
    .{ .run = backOnline },
    click("search-clear"),

    s("busca: o índice no disco"),
    .{ .run = flushAndRelease },
    expect("vai para o disco ao lado do cache e sai da memória", released),
    // O pulo acima pode ter ido para outro servidor (uma mensagem que chegou ao vivo é a
    // mais nova): a busca no Discord abaixo conta com o servidor do #geral.
    .{ .run = toGeral },
    click("header-find"),
    .{ .text = "hypr" },
    .{ .expect = .{ .name = "volta do disco ao abrir a busca e acha o mesmo", .check = reloaded, .timeout_ms = 8000 } },
    click("search-clear"),

    s("busca: no Discord"),
    .{ .text = "zig" },
    expect("digitando, procura neste computador e oferece o Discord", localOnly),
    expect("o que se digita aparece na tela", hintInk),
    key(c.ImGuiKey_Enter),
    expect("Enter pergunta ao Discord, com a consulta certa", firstPage),
    .{ .wait = 250 },
    .{ .shot = "busca-discord" },
    click("search-page:next"),
    expect("a próxima página pede o offset 25", secondPage),
    click("search-sort:relevance"),
    expect("trocar a ordem pede de novo, do começo", byRelevance),
    click("search-sort:newest"),
    .{ .expect = .{ .name = "volta para as mais recentes", .check = firstPage, .timeout_ms = 6000 } },
    .{ .run = noteResult },
    click("search-result:0"),
    .{ .expect = .{ .name = "clicar pula até a mensagem, com o painel aberto", .check = jumped, .timeout_ms = 8000 } },

    s("busca: filtros no Discord"),
    // O pulo acima vai para a conversa do resultado, que pode ser de outro servidor (uma
    // mensagem que chegou ao vivo é a mais nova): "in:memes" conta com o do #geral.
    .{ .run = toGeral },
    click("search-clear"),
    .{ .text = "from:ana has:imagem in:memes before:2026-01-02" },
    expect("as etiquetas mostram os filtros", chipsShown),
    click("search-run"),
    expect("os filtros viram os parâmetros da API", filtersSent),
    .{ .wait = 150 },
    .{ .shot = "busca-filtros" },
    click("search-chip:1"),
    expect("a etiqueta tira o filtro do texto", chipRemoved),
    click("search-clear"),
    .{ .text = "pinned:true" },
    expect("filtro que só o Discord resolve avisa em vez de mostrar errado", serverOnlyHint),
    key(c.ImGuiKey_Enter),
    expect("e vai para a API", serverOnlyAsked),

    s("busca: o que pode dar errado"),
    click("search-clear"),
    .{ .run = noteSearches },
    .{ .text = "from:ninguem-existe" },
    key(c.ImGuiKey_Enter),
    expect("pessoa desconhecida avisa e não pergunta nada", problemNoRequest),
    click("search-clear"),
    .{ .text = "before:logo" },
    key(c.ImGuiKey_Enter),
    expect("data que não dá para entender avisa e não pergunta nada", problemNoRequest),
    click("search-clear"),
    .{ .text = "falha" },
    key(c.ImGuiKey_Enter),
    expect("sem resposta, avisa e fica com o que está aqui", failedShown),
    .{ .wait = 150 },
    .{ .shot = "busca-falha" },
    .{ .run = noteSearches },
    click("search-retry"),
    expect("tentar de novo pergunta outra vez", retried),
    click("search-clear"),
    .{ .text = "proibido" },
    key(c.ImGuiKey_Enter),
    expect("sem permissão, explica", forbiddenShown),
    click("search-clear"),
    .{ .run = noteSearches },
    .{ .text = "indexando" },
    key(c.ImGuiKey_Enter),
    .{ .expect = .{ .name = "o Discord ainda indexando: tenta de novo sozinho", .check = indexingThenDone, .timeout_ms = 8000 } },
    click("search-clear"),
    .{ .text = "nada" },
    key(c.ImGuiKey_Enter),
    expect("nenhum resultado, sem erro", noResults),
    .{ .wait = 150 },
    .{ .shot = "busca-nada" },
    click("search-clear"),
    expect("as últimas buscas ficam na lista", recentShown),
    .{ .wait = 150 },
    .{ .shot = "busca-recentes" },
    click("search-recent:0"),
    expect("clicar numa busca recente faz ela de novo", noResults),
    .{ .wait = 100 },
    key(c.ImGuiKey_Escape),
    expect("Esc fecha o painel", isClosed),

    s("busca: o tamanho do índice nas Configurações"),
    .{ .key = .{ .key = c.ImGuiKey_Comma, .ctrl = true } },
    expect("abre as Configurações", settingsOpen),
    click("settings:Privacidade"),
    expect("Privacidade mostra as mensagens da busca, o disco e a memória", statsShown),
    .{ .wait = 150 },
    .{ .shot = "busca-privacidade" },
    key(c.ImGuiKey_Escape),

    s("busca: só no servidor aberto, e em todo lugar"),
    .{ .run = toGeral },
    .{ .run = injectScattered },
    // Abre pelo atalho (o tema terminal não tem a caixa do cabeçalho).
    .{ .run = openSearch },
    expect("a etiqueta do servidor aberto aparece na caixa", chipShown),
    .{ .text = "zebral" },
    expect("num servidor, a busca daqui só acha as mensagens dele", zebraHere),
    .{ .wait = 150 },
    .{ .shot = "busca-servidor" },
    click("search-scope-chip"),
    expect("sem a etiqueta, em todo lugar: os outros servidores também", zebraEverywhere),
    expect("a linha de situação diz que o Discord busca um servidor por vez", everywhereNoted),
    .{ .run = noteSearches },
    key(c.ImGuiKey_Enter),
    expect("o Enter pergunta ao Discord deste servidor, e a linha continua dizendo", everywhereAsked),
    .{ .wait = 150 },
    .{ .shot = "busca-todo-lugar" },
    key(c.ImGuiKey_Escape),
    expect("Esc fecha", isClosed),
    .{ .run = openSearch },
    expect("reabrir traz a etiqueta de volta", chipShown),
    .{ .wait = 200 },
    .{ .text = "ab" },
    .{ .run = backspaceDown },
    .{ .wait = 900 },
    .{ .run = backspaceUp },
    expect("segurar o Backspace apaga o texto e a etiqueta fica (a repetição da tecla não conta)", chipHeld),
    key(c.ImGuiKey_Backspace),
    expect("Backspace com a caixa vazia tira a etiqueta", chipGone),
    .{ .text = "zebral" },
    key(c.ImGuiKey_Enter),
    expect("o Enter pergunta ao Discord deste servidor", zebraAskedHere),
    .{ .run = toOtherServer },
    expect("outro servidor: a etiqueta volta, com ele", chipOtherServer),
    expect("e a resposta do Discord do servidor de antes sai: fica só o que está aqui, deste", staleDropped),
    .{ .run = toGeral },

    s("busca: Ctrl+F dentro do canal"),
    .{ .run = closeSearch },
    .{ .run = injectMemes },
    .{ .wait = 100 },
    .{ .key = .{ .key = c.ImGuiKey_F, .ctrl = true } },
    expect("Ctrl+F num canal do servidor abre a busca com a etiqueta do canal", channelChipShown),
    .{ .text = "zebral" },
    expect("com a etiqueta do canal, só as mensagens dele (o #memes fica de fora)", zebraInGeral),
    .{ .wait = 150 },
    .{ .shot = "busca-canal" },
    .{ .run = noteSearches },
    key(c.ImGuiKey_Enter),
    expect("o Enter pergunta ao Discord só neste canal (channel_id)", channelAsked),
    click("search-channel-chip"),
    expect("tirar a etiqueta do canal traz a do servidor e pergunta de novo, sem o canal", serverAskedAgain),
    key(c.ImGuiKey_Escape),
    expect("Esc fecha", isClosed),
    .{ .key = .{ .key = c.ImGuiKey_F, .ctrl = true } },
    expect("o Ctrl+F traz a etiqueta do canal de novo", channelChipShown),
    .{ .wait = 200 },
    .{ .text = "zebral" },
    expect("de novo só o #geral", zebraInGeral),
    click("search-clear"),
    .{ .wait = 100 },
    key(c.ImGuiKey_Backspace),
    .{ .text = "zebral" },
    expect("Backspace com a caixa vazia tira a do canal: o servidor inteiro, só ele", zebraInServer),
    click("search-clear"),
    .{ .wait = 100 },
    key(c.ImGuiKey_Backspace),
    expect("o segundo Backspace tira a do servidor", chipGone),
    key(c.ImGuiKey_Escape),

    s("busca: duas pessoas com o mesmo nome"),
    .{ .run = injectTwin },
    .{ .run = restart },
    .{ .wait = 100 },
    .{ .run = noteSearches },
    .{ .text = "from:kaique" },
    expect("o nome de duas pessoas: a lista mostra as duas, o bot marcado, nenhuma escolhida", twinsListed),
    .{ .wait = 150 },
    .{ .shot = "busca-homonimos" },
    key(c.ImGuiKey_Enter),
    expect("o Enter não chuta: nada vai ao Discord, a lista continua perguntando e aqui ficam as duas", tieNoRequest),
    click("search-sugg-user:1003"),
    expect("escolher guarda a pessoa: a etiqueta mostra a foto dela", humanChip),
    .{ .wait = 150 },
    .{ .shot = "busca-pessoa-escolhida" },
    key(c.ImGuiKey_Enter),
    expect("o Discord recebe o ID de quem foi escolhido, e o que está aqui é só dela", humanSent),
    click("search-clear"),
    .{ .text = "from:kaique zebral" },
    expect("já digitado no meio do texto, a lista ainda pergunta qual", twinsAsked),
    click("search-sugg-user:1099"),
    expect("escolher o bot troca só o filtro, e o resto do texto fica", botPicked),
    key(c.ImGuiKey_Enter),
    expect("vai o ID do bot, e o que está aqui é só dele", botSent),
    click("search-clear"),

    s("busca: no Discord enquanto digita"),
    .{ .run = autoOn },
    .{ .run = restart },
    .{ .wait = 100 },
    .{ .run = noteSearches },
    .{ .text = "zig" },
    expect("parado um segundo, pergunta ao Discord sozinho", autoAsked),
    .{ .run = noteSearches },
    // A busca do Discord é do servidor inteiro: outro canal dele é a mesma pergunta.
    .{ .run = toMemes },
    .{ .run = openSearch },
    .{ .wait = 150 },
    key(c.ImGuiKey_End),
    .{ .text = " " },
    .{ .wait = 1500 },
    expect("um espaço no fim não pergunta de novo, nem em outro canal do mesmo servidor: a resposta fica", keptInMemes),
    .{ .text = "x" },
    expect("mudou: pergunta de novo, com o texto novo", autoAgain),
    click("search-clear"),
    .{ .run = noteSearches },
    .{ .text = "from:kaique" },
    .{ .wait = 1500 },
    expect("com o nome de duas pessoas, não pergunta sozinho", nothingAsked),
    click("search-clear"),
    .{ .text = "z" },
    .{ .wait = 1500 },
    expect("uma letra só não pergunta", nothingAsked),
    click("search-clear"),
    .{ .run = noteSearches },
    .{ .text = "from:lu" },
    .{ .wait = 1500 },
    expect("o começo do nome de uma pessoa só (\"from:lu\" a caminho de \"from:lulu\") não pergunta sozinho", nothingAsked),
    .{ .text = "lu" },
    expect("com o nome inteiro, pergunta, pelo ID dela", luluAsked),
    click("search-clear"),
    .{ .run = noteSearches },
    .{ .text = "calma" },
    expect("a que sai sozinha cuida do próprio ritmo: o 429 volta na hora, sem erro na tela, e ela espera", autoPaused),
    .{ .run = notePause },
    .{ .wait = 1200 },
    expect("durante a pausa, nada sai sozinho", stillPaused),
    .{ .expect = .{ .name = "passada a pausa, a mesma pergunta sai de novo; outro 429 dobra a pausa", .check = askedAfterPause, .timeout_ms = 6000 } },
    click("search-clear"),
    .{ .run = noteSearches },
    .{ .run = autoOff },
    .{ .text = "zig" },
    .{ .wait = 1500 },
    expect("desligado em Recursos, nada sai sozinho", nothingAsked),
    key(c.ImGuiKey_Enter),
    expect("e o Enter pergunta", enterAsked),
    click("search-close"),
    expect("o X do cabeçalho fecha o painel, como o Esc", isClosed),
    .{ .run = autoOn },

    s("busca: gente nova no Store não refaz a lista a cada quadro"),
    .{ .run = toGeral },
    .{ .run = restart },
    .{ .wait = 100 },
    .{ .text = "from:kaique zebral" },
    .{ .wait = 300 },
    .{ .run = noteRebuilds },
    .{ .run = newPerson },
    .{ .wait = 40 },
    .{ .run = newPerson },
    .{ .wait = 40 },
    .{ .run = newPerson },
    .{ .wait = 40 },
    .{ .run = newPerson },
    .{ .wait = 40 },
    .{ .run = newPerson },
    .{ .wait = 40 },
    .{ .run = newPerson },
    .{ .wait = 40 },
    expect("seis pessoas novas, uma por quadro, que não são o \"de:\": a lista daqui não é refeita a cada uma", fewRebuilds),
    .{ .run = newKaique },
    .{ .expect = .{ .name = "uma terceira \"kaique\" no servidor: em até um segundo o empate tem as três", .check = threeTied, .timeout_ms = 3000 } },
    key(c.ImGuiKey_Escape),

    // No fim: abrir a conversa de novo traz pessoas novas para a lista, e os passos de
    // "from:" acima contam com as de antes.
    s("busca: apagada com o app fechado"),
    .{ .run = toGeral },
    .{ .run = injectAway },
    expect("a última mensagem do canal entra no índice", awayIndexed),
    .{ .run = reopenGeral },
    .{ .expect = .{ .name = "a página mais nova não traz a última, e ela sai do índice", .check = awayPruned, .timeout_ms = 6000 } },
};
