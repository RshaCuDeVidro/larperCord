//! As salvas e os lembretes junto da conta do Discord (core/salvas_sync.zig) do lado do
//! app: a lista da conta no login (e quando uma sessão nova começa), a junção com as daqui,
//! o que muda aqui indo para lá um pedido de cada vez, com uma pausa entre eles, e o que
//! muda lá (outro aparelho, o app oficial) vindo para cá pelo gateway.
//!
//! As listas daqui continuam sendo as de sempre (ui/saved.zig e ui/lembretes.zig gravam os
//! arquivos): sem conexão tudo funciona, e o que mudou vai quando a lista da conta chegar.
//! O lembrete que veio de lá avisa na hora pelo mesmo caminho dos daqui (app_lembretes.zig).
//! Configurações → Recursos → "Salvas na conta do Discord" desligado: nada sai nem entra.
const std = @import("std");
const App = @import("app.zig").App;
const sync = @import("core/salvas_sync.zig");
const saved = @import("core/saved.zig");
const lembretes = @import("core/lembretes.zig");
const app_lembretes = @import("app_lembretes.zig");
const types = @import("core/types.zig");
const nowMs = @import("net/fake_gateway.zig").nowMs;
const Id = types.Id;

/// Onde está a junção desta sessão (o painel das salvas mostra: core/salvas_sync.zig `fase`).
const estado = &sync.fase;

/// Entre um pedido e outro, e a espera depois de um que falhou (rede, 429, 5xx).
pub const pausa_ms: i64 = 1200;
pub const espera_falha_ms: i64 = 30_000;
/// A lista que não veio: tenta de novo depois disto.
pub const espera_lista_ms: i64 = 60_000;

/// O que está a caminho do Discord (0 = nada) e o que a base tinha antes (volta a ser isso
/// se o pedido falhar).
var no_ar: Id = 0;
var antes: sync.Est = .{};
var antes_onde: sync.Registro = .{ .channel = 0, .message = 0 };
/// Nenhum pedido antes disto.
var proximo_ms: i64 = 0;
var buscar_ms: i64 = 0;
/// Alguma lista daqui mudou desde a última procura do que mandar.
var sujo = false;
/// A opção como estava na última volta do laço.
var estava_ligado = true;

fn ligado(app: *const App) bool {
    return app.st.settings.saved_sync and app.store.me != 0;
}

fn conectado(app: *const App) bool {
    return app.store.ready and app.store.connection == .ready;
}

/// Tem pedido esperando a vez (ou a caminho): o painel diz "enviando".
fn marcarEnviando() void {
    sync.enviando = no_ar != 0 or (estado.* == .pronto and sujo);
}

/// Pede a lista da conta (o READY, uma sessão nova depois de a conexão cair).
pub fn buscar(app: *App) void {
    if (!ligado(app) or estado.* == .buscando) return;
    estado.* = .buscando;
    app.cmd(.{ .salvas = .buscar });
}

/// Uma sessão nova do gateway: a lista da conta vem de novo (o que chegar daqui até lá
/// espera por ela).
pub fn recomecar() void {
    if (estado.* == .pronto or estado.* == .falhou) estado.* = .desligado;
}

/// Saiu da conta (ou trocou): a junção recomeça na próxima.
pub fn reset() void {
    estado.* = .desligado;
    no_ar = 0;
    sujo = false;
    proximo_ms = 0;
    buscar_ms = 0;
}

/// Uma lista daqui mudou (salvar, tirar, um lembrete novo, editado, adiado, concluído,
/// excluído): a próxima volta do laço vê o que precisa ir.
pub fn mudou() void {
    sujo = true;
}

/// Quando o laço precisa acordar por causa daqui (ms); maxInt = nunca.
pub fn wakeAt(app: *const App) i64 {
    if (!ligado(app)) return std.math.maxInt(i64);
    if (estado.* == .falhou) return buscar_ms;
    if (estado.* == .pronto and sujo and no_ar == 0) return proximo_ms;
    return std.math.maxInt(i64);
}

/// A cada volta do laço: a lista que falhou tenta de novo, e o próximo que precisa ir vai.
/// Parado, custa umas comparações.
pub fn pump(app: *App) void {
    defer marcarEnviando();
    // Ligado de novo nas Configurações: o que mudou lá enquanto estava desligado vem com
    // uma lista nova.
    const on = app.st.settings.saved_sync;
    if (on != estava_ligado) {
        estava_ligado = on;
        if (on) recomecar();
    }
    if (!ligado(app) or !conectado(app)) return;
    const now = nowMs();
    // A primeira vez na sessão (ou ligado de novo nas Configurações), e a que falhou.
    if (estado.* == .desligado or (estado.* == .falhou and now >= buscar_ms)) return buscar(app);
    if (estado.* != .pronto or no_ar != 0 or !sujo or now < proximo_ms) return;
    const e = sync.proximo(&app.st.saved, &app.st.lembretes, &app.st.saved.base, 0) orelse {
        sujo = false;
        return;
    };
    enviar(app, e);
}

fn enviar(app: *App, e: sync.Envio) void {
    const base = &app.st.saved.base;
    no_ar = e.onde.message;
    antes = base.get(no_ar);
    antes_onde = if (base.find(no_ar)) |r| r.* else e.onde;
    // A base já fica com o que vai: o eco do gateway chega igual e não desfaz nada.
    base.set(app.gpa, e.onde, e.est) catch {};
    if (e.est.tem) {
        app.cmd(.{ .salvas = .{ .por = .{ .channel = e.onde.channel, .message = e.onde.message, .due_ms = if (e.est.due_s > 0) e.est.due_s * 1000 else 0 } } });
    } else app.cmd(.{ .salvas = .{ .tirar = .{ .channel = e.onde.channel, .message = e.onde.message } } });
}

/// O que veio da rede. Os textos dos itens saem daqui.
pub fn onEvent(app: *App, e: sync.Evento) void {
    defer e.deinit(std.heap.c_allocator);
    // Desligado no meio do caminho: a lista que chegou não vale (ligar de novo pede outra),
    // e o pedido que terminou ainda acerta a base (embaixo).
    if (!ligado(app) and e != .feito) {
        if (e == .lista) estado.* = .desligado;
        return;
    }
    switch (e) {
        .lista => |l| {
            if (!l.ok) {
                estado.* = .falhou;
                buscar_ms = nowMs() + espera_lista_ms;
                return;
            }
            juntar(app, l.itens);
            estado.* = .pronto;
            sujo = true;
        },
        // Antes da lista, o que chega já vem nela.
        .criada => |it| if (estado.* == .pronto) {
            uma(app, it.message, it.est(), &it, it.onde());
            gravar(app);
        },
        .apagada => |x| if (estado.* == .pronto) {
            uma(app, x.message, sync.Est.nada, null, .{ .channel = x.channel, .message = x.message });
            gravar(app);
        },
        .feito => |f| {
            if (f.message != no_ar) return;
            no_ar = 0;
            proximo_ms = nowMs() + pausa_ms;
            sujo = true;
            if (f.ok) return saved_persist(app);
            // Não foi: a base volta ao que o Discord tinha.
            app.st.saved.base.set(app.gpa, antes_onde, antes) catch {};
            if (f.de_vez) {
                // Recusado de vez: fica só neste computador, e não vai mais.
                if (app.st.saved.find(f.message)) |it| it.so_local = true;
                if (app.st.lembretes.pendingFor(f.message)) |r| r.so_local = true;
                gravar(app);
            } else proximo_ms = nowMs() + espera_falha_ms;
        },
    }
}

/// A lista da conta e as daqui, mensagem por mensagem: o que está nas duas, só numa, ou
/// mudou de um lado desde a última vez.
fn juntar(app: *App, itens: []const sync.Item) void {
    const gpa = app.gpa;
    var ids: std.ArrayList(Id) = .empty;
    defer ids.deinit(gpa);
    for (app.st.saved.items.items) |it| ids.append(gpa, it.id) catch return;
    for (app.st.lembretes.items.items) |r| if (r.pending()) ids.append(gpa, r.message) catch return;
    for (app.st.saved.base.itens.items) |r| ids.append(gpa, r.message) catch return;
    for (itens) |it| ids.append(gpa, it.message) catch return;
    std.mem.sort(Id, ids.items, {}, std.sort.asc(Id));
    var prev: Id = 0;
    for (ids.items) |msg| {
        if (msg == prev) continue;
        prev = msg;
        const it: ?*const sync.Item = for (itens) |*x| {
            if (x.message == msg) break x;
        } else null;
        const onde: sync.Registro = if (it) |x| x.onde() else sync.ondeLocal(&app.st.saved, &app.st.lembretes, &app.st.saved.base, msg) orelse continue;
        uma(app, msg, if (it) |x| x.est() else sync.Est.nada, it, onde);
    }
    gravar(app);
}

/// Uma mensagem: o que o Discord tem dela (`remoto`, com os dados para mostrar em `it`).
fn uma(app: *App, msg: Id, remoto: sync.Est, it: ?*const sync.Item, onde: sync.Registro) void {
    const base = &app.st.saved.base;
    const l = sync.local(&app.st.saved, &app.st.lembretes, msg);
    switch (sync.decidir(base.get(msg), l, remoto)) {
        .igual => base.set(app.gpa, onde, remoto) catch {},
        .aplicar_remoto => {
            aplicar(app, msg, remoto, it, onde);
            base.set(app.gpa, onde, remoto) catch {};
        },
        // Mudou aqui: vai no próximo pedido.
        .enviar_local => sujo = true,
    }
}

/// O daqui fica como o de lá: sem registro, a salva sai e o lembrete pendente é concluído;
/// com registro sem hora, a salva aparece (e um lembrete daqui é concluído); com hora, o
/// lembrete aparece (ou muda de hora), e a salva daqui fica como está.
fn aplicar(app: *App, msg: Id, r: sync.Est, it: ?*const sync.Item, onde: sync.Registro) void {
    const st = &app.st;
    const now_s = @divFloor(nowMs(), 1000);
    const pend = st.lembretes.pendingFor(msg);
    if (!r.tem) {
        if (st.saved.find(msg)) |s| if (!s.so_local) {
            _ = st.saved.remove(app.gpa, msg);
        };
        if (pend) |p| if (!p.so_local) {
            _ = st.lembretes.done(p.id, now_s);
        };
        return;
    }
    if (r.due_s == 0) {
        if (st.saved.find(msg) == null) if (it) |x| novaSalva(app, x, onde);
        if (pend) |p| if (!p.so_local) {
            _ = st.lembretes.done(p.id, now_s);
        };
        return;
    }
    const due_ms = r.due_s * 1000;
    if (pend) |p| {
        if (@divFloor(p.due_ms, 1000) != r.due_s) _ = st.lembretes.setDue(p.id, due_ms);
    } else if (it) |x| novoLembrete(app, x, onde, due_ms);
}

/// Os nomes de agora (o app conhece a conversa e a pessoa) ou os que vieram do Discord.
const Nomes = struct { autor: []const u8, canal: []const u8, servidor: []const u8 };

fn nomes(app: *App, x: *const sync.Item, onde: sync.Registro) Nomes {
    const cs = app.store.channel(onde.channel);
    const g = app.store.guild(if (cs) |s| s.info.guild else onde.guild);
    return .{
        .autor = (if (x.author != 0) app.store.nameIn(onde.guild, x.author) else null) orelse if (x.author_name.len > 0) x.author_name else "?",
        .canal = if (cs) |s| s.info.name else if (x.channel_name.len > 0) x.channel_name else "?",
        .servidor = if (g) |gg| gg.name else "",
    };
}

fn novaSalva(app: *App, x: *const sync.Item, onde: sync.Registro) void {
    const n = nomes(app, x, onde);
    var lb: [96]u8 = undefined;
    var gb: [24]u8 = undefined;
    const guild_part = if (onde.guild == 0) "@me" else std.fmt.bufPrint(&gb, "{d}", .{onde.guild}) catch "@me";
    const link = std.fmt.bufPrint(&lb, "https://discord.com/channels/{s}/{d}/{d}", .{ guild_part, onde.channel, x.message }) catch "";
    app.st.saved.insertFrom(app.gpa, .{
        .id = x.message,
        .channel = onde.channel,
        .guild = onde.guild,
        .author = x.author,
        .timestamp = x.timestamp_s,
        .saved_at = if (x.saved_s > 0) x.saved_s else @divFloor(nowMs(), 1000),
        .author_name = n.autor,
        .channel_name = n.canal,
        .guild_name = n.servidor,
        .content = x.content,
        .link = link,
        .note = "",
    }) catch {};
}

fn novoLembrete(app: *App, x: *const sync.Item, onde: sync.Registro, due_ms: i64) void {
    const n = nomes(app, x, onde);
    _ = app.st.lembretes.insert(app.gpa, .{
        .id = 0,
        .message = x.message,
        .channel = onde.channel,
        .guild = onde.guild,
        .author = x.author,
        .created_s = if (x.saved_s > 0) x.saved_s else @divFloor(nowMs(), 1000),
        .due_ms = due_ms,
        .author_name = n.autor,
        .channel_name = n.canal,
        .guild_name = n.servidor,
        .content = x.content,
        .note = "",
    }) catch {};
}

fn saved_persist(app: *App) void {
    app.persistSaved();
}

/// As duas listas no disco (a base vai com as salvas).
fn gravar(app: *App) void {
    app.persistSaved();
    app_lembretes.persist(app);
}
