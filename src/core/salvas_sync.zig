//! As salvas e os lembretes junto da conta do Discord ("Salvar para depois" do app
//! oficial). No Discord, cada mensagem salva é um registro só (GET, PUT e DELETE em
//! /users/@me/saved-messages/{canal}/{mensagem}), que pode ter a hora de um lembrete
//! (`due_at`); o gateway avisa as mudanças feitas em outro lugar (SAVED_MESSAGE_CREATE e
//! SAVED_MESSAGE_DELETE). Aqui as duas listas continuam como sempre (core/saved.zig com a
//! anotação, core/lembretes.zig com adiar e concluir, gravadas no computador e usáveis sem
//! conexão), e o que o Discord deveria ter de cada mensagem sai delas (`local`): um
//! lembrete pendente é o registro com `due_at`; sem lembrete, a salva é o registro sem.
//!
//! O que o Discord tinha da última vez (`Base`, gravada junto das salvas) separa quem mudou:
//! mudou só aqui, vai para lá; mudou só lá, vem para cá; os dois, vale o de lá (a não ser
//! que lá tenha sumido: o daqui volta). É a junção no login (a lista inteira) e a de cada
//! aviso do gateway (`decidir`). Nada aparece duas vezes: tudo é pela mensagem.
//!
//! O que o Discord recusa de vez (o limite de 200 salvas sem lembrete, uma conversa que não
//! dá mais para ver) fica marcado como só deste computador e não é tentado de novo.
//! Puro e testado no `zig build test`; quem conversa com a rede é app_salvas.zig.
const std = @import("std");
const types = @import("types.zig");
const saved = @import("saved.zig");
const lembretes = @import("lembretes.zig");
const j = @import("../net/jsonx.zig");
const Id = types.Id;
const Value = std.json.Value;

// --- Onde a junção está (o app escreve, o painel das salvas lê) ---------------------------

pub const Fase = enum { desligado, buscando, pronto, falhou };
pub var fase: Fase = .desligado;
/// Tem mudança daqui esperando a vez de ir (ou a caminho).
pub var enviando: bool = false;

// --- O estado de uma mensagem ----------------------------------------------------------

pub const Est = struct {
    tem: bool = false,
    /// A hora do lembrete (s UTC); 0 = salva sem lembrete.
    due_s: i64 = 0,

    pub const nada: Est = .{};
    pub const salva: Est = .{ .tem = true };

    pub fn lembrete(due_ms: i64) Est {
        return .{ .tem = true, .due_s = @max(@divFloor(due_ms, 1000), 1) };
    }

    pub fn igual(a: Est, b: Est) bool {
        return a.tem == b.tem and (!a.tem or a.due_s == b.due_s);
    }
};

pub const Decisao = enum {
    /// Os dois lados estão iguais: a base passa a ser isso.
    igual,
    /// Mudou lá: o daqui fica como o de lá.
    aplicar_remoto,
    /// Mudou aqui: vai para lá.
    enviar_local,
};

/// A junção de três: a base (o que o Discord tinha da última vez), o daqui e o de lá.
pub fn decidir(base: Est, local_: Est, remoto: Est) Decisao {
    if (local_.igual(remoto)) return .igual;
    if (local_.igual(base)) return .aplicar_remoto;
    if (remoto.igual(base)) return .enviar_local;
    // Mudou dos dois lados: vale o de lá, a não ser que lá tenha sumido (o daqui volta).
    return if (remoto.tem) .aplicar_remoto else .enviar_local;
}

/// O que o Discord deveria ter de `msg`, pelas listas daqui: o lembrete pendente (com a
/// hora) ou a salva; o que ficou só deste computador não conta.
pub fn local(salvas: *const saved.List, lembs: *const lembretes.List, msg: Id) Est {
    if (lembs.pendingFor(msg)) |r| if (!r.so_local) return Est.lembrete(r.due_ms);
    if (salvas.find(msg)) |it| if (!it.so_local) return Est.salva;
    return Est.nada;
}

/// O canal (e o servidor) de `msg` pelas listas daqui, para o caminho do pedido.
pub fn ondeLocal(salvas: *const saved.List, lembs: *const lembretes.List, base: *const Base, msg: Id) ?Registro {
    if (lembs.pendingFor(msg)) |r| return .{ .channel = r.channel, .message = msg, .guild = r.guild };
    if (salvas.find(msg)) |it| return .{ .channel = it.channel, .message = msg, .guild = it.guild };
    if (base.find(msg)) |b| return b.*;
    return null;
}

// --- A base: o que o Discord tinha da última vez ------------------------------------------

pub const Registro = struct {
    channel: Id,
    message: Id,
    guild: Id = 0,
    /// 0 = sem lembrete.
    due_s: i64 = 0,

    pub fn est(r: Registro) Est {
        return .{ .tem = true, .due_s = r.due_s };
    }
};

pub const Base = struct {
    itens: std.ArrayList(Registro) = .empty,

    pub fn deinit(b: *Base, gpa: std.mem.Allocator) void {
        b.itens.deinit(gpa);
    }

    pub fn clear(b: *Base) void {
        b.itens.clearRetainingCapacity();
    }

    pub fn find(b: *const Base, msg: Id) ?*Registro {
        for (b.itens.items) |*r| if (r.message == msg) return r;
        return null;
    }

    pub fn get(b: *const Base, msg: Id) Est {
        return if (b.find(msg)) |r| r.est() else Est.nada;
    }

    /// Passa a ser `e` (sem `tem`, sai).
    pub fn set(b: *Base, gpa: std.mem.Allocator, onde: Registro, e: Est) !void {
        if (!e.tem) {
            for (b.itens.items, 0..) |r, i| if (r.message == onde.message) {
                _ = b.itens.swapRemove(i);
                return;
            };
            return;
        }
        var reg = onde;
        reg.due_s = e.due_s;
        if (b.find(onde.message)) |r| {
            r.* = reg;
            return;
        }
        try b.itens.append(gpa, reg);
    }

    /// `,"discord":[{"c":"…","m":"…","g":"…","due":N}]` (dentro do arquivo das salvas).
    pub fn write(b: *const Base, gpa: std.mem.Allocator, out: *std.ArrayList(u8)) !void {
        try out.appendSlice(gpa, ",\"discord\":[");
        for (b.itens.items, 0..) |r, i| {
            if (i > 0) try out.append(gpa, ',');
            try out.print(gpa, "{{\"c\":\"{d}\",\"m\":\"{d}\",\"g\":\"{d}\",\"due\":{d}}}", .{ r.channel, r.message, r.guild, r.due_s });
        }
        try out.append(gpa, ']');
    }

    pub fn read(b: *Base, gpa: std.mem.Allocator, root: Value) !void {
        b.clear();
        for (j.array(j.get(root, "discord"))) |v| {
            const c = j.id(j.get(v, "c")) orelse continue;
            const m = j.id(j.get(v, "m")) orelse continue;
            if (b.find(m) != null) continue;
            try b.itens.append(gpa, .{ .channel = c, .message = m, .guild = j.id(j.get(v, "g")) orelse 0, .due_s = @max(j.int(j.get(v, "due")) orelse 0, 0) });
        }
    }
};

/// O próximo que precisa ir para o Discord: a mensagem cujo estado daqui não é o da base
/// (salvas, depois lembretes, depois o que só a base tem e saiu daqui). `pular`: a que já
/// está a caminho.
pub const Envio = struct { onde: Registro, est: Est };

pub fn proximo(salvas: *const saved.List, lembs: *const lembretes.List, base: *const Base, pular: Id) ?Envio {
    for (salvas.items.items) |*it| if (it.id != pular) if (precisa(salvas, lembs, base, it.id)) |e| return e;
    for (lembs.items.items) |*r| if (r.message != pular and r.pending()) if (precisa(salvas, lembs, base, r.message)) |e| return e;
    for (base.itens.items) |r| if (r.message != pular) if (precisa(salvas, lembs, base, r.message)) |e| return e;
    return null;
}

fn precisa(salvas: *const saved.List, lembs: *const lembretes.List, base: *const Base, msg: Id) ?Envio {
    const l = local(salvas, lembs, msg);
    if (l.igual(base.get(msg))) return null;
    const onde = ondeLocal(salvas, lembs, base, msg) orelse return null;
    return .{ .onde = onde, .est = l };
}

// --- O que vai e volta do Discord -----------------------------------------------------------

pub const caminho_lista = "/users/@me/saved-messages";

/// PUT (salvar, com ou sem lembrete) e DELETE (tirar) de uma mensagem.
pub fn caminho(buf: []u8, channel: Id, message: Id) []const u8 {
    return std.fmt.bufPrint(buf, "/users/@me/saved-messages/{d}/{d}", .{ channel, message }) catch "";
}

/// "2026-12-09T15:00:00.000Z".
pub fn iso(buf: []u8, ms: i64) []const u8 {
    const s = @divFloor(ms, 1000);
    const day = @divFloor(s, 86400);
    const sec = @mod(s, 86400);
    const cv = lembretes.civilFromDays(day);
    return std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}Z", .{
        @as(u64, @intCast(@max(cv.year, 0))), cv.month,                         cv.day,
        @as(u64, @intCast(@divFloor(sec, 3600))), @as(u64, @intCast(@mod(@divFloor(sec, 60), 60))), @as(u64, @intCast(@mod(sec, 60))),
        @as(u64, @intCast(@mod(ms, 1000))),
    }) catch "";
}

/// O corpo do PUT: `{"due_at":null}` (só salva, tirando um lembrete que houvesse) ou a hora.
pub fn corpo(buf: []u8, e: Est) []const u8 {
    if (!e.tem or e.due_s == 0) return "{\"due_at\":null}";
    var ib: [40]u8 = undefined;
    return std.fmt.bufPrint(buf, "{{\"due_at\":\"{s}\"}}", .{iso(&ib, e.due_s * 1000)}) catch "{\"due_at\":null}";
}

/// Uma mensagem salva no Discord, com o que for preciso para mostrar sem ela carregada
/// (os textos alocados com o allocator de quem leu; `deinit`).
pub const Item = struct {
    channel: Id,
    message: Id,
    guild: Id = 0,
    /// 0 = sem lembrete.
    due_ms: i64 = 0,
    saved_s: i64 = 0,
    author: Id = 0,
    timestamp_s: i64 = 0,
    author_name: []const u8 = "",
    channel_name: []const u8 = "",
    content: []const u8 = "",

    pub fn est(it: *const Item) Est {
        return if (it.due_ms > 0) Est.lembrete(it.due_ms) else Est.salva;
    }

    pub fn onde(it: *const Item) Registro {
        return .{ .channel = it.channel, .message = it.message, .guild = it.guild };
    }

    pub fn deinit(it: *const Item, gpa: std.mem.Allocator) void {
        for ([_][]const u8{ it.author_name, it.channel_name, it.content }) |t| if (t.len > 0) gpa.free(t);
    }
};

pub fn freeItens(gpa: std.mem.Allocator, itens: []const Item) void {
    for (itens) |*it| it.deinit(gpa);
    if (itens.len > 0) gpa.free(itens);
}

fn dupe(gpa: std.mem.Allocator, s: []const u8) ![]const u8 {
    return if (s.len == 0) "" else gpa.dupe(u8, s);
}

/// Um objeto de mensagem salva (`{"message": …, "save_data": {…}}`): o da lista e o do
/// SAVED_MESSAGE_CREATE. Sem canal ou mensagem: null.
pub fn itemDe(gpa: std.mem.Allocator, v: Value) !?Item {
    const sd = j.get(v, "save_data") orelse return null;
    const channel = j.id(j.get(sd, "channel_id")) orelse return null;
    const message = j.id(j.get(sd, "message_id")) orelse return null;
    if (channel == 0 or message == 0) return null;
    const msg = j.get(v, "message");
    const tem_msg = msg != null and msg.? == .object;
    const autor = if (tem_msg) j.get(msg.?, "author") else null;
    // O nome de quem escreveu: o de exibição, o @, ou o resumo que o Discord guardou.
    const nome = if (autor) |a| j.str(j.get(a, "global_name")) orelse j.str(j.get(a, "username")) orelse "" else "";
    const texto = if (tem_msg) j.str(j.get(msg.?, "content")) orelse "" else "";
    var it: Item = .{
        .channel = channel,
        .message = message,
        .guild = j.id(j.get(sd, "guild_id")) orelse 0,
        .due_ms = if (j.str(j.get(sd, "due_at"))) |s| j.isoTime(s) * 1000 else 0,
        .saved_s = if (j.str(j.get(sd, "saved_at"))) |s| j.isoTime(s) else 0,
        .author = if (autor) |a| j.id(j.get(a, "id")) orelse 0 else 0,
        .timestamp_s = if (tem_msg) (if (j.str(j.get(msg.?, "timestamp"))) |s| j.isoTime(s) else 0) else 0,
    };
    if (it.timestamp_s == 0) it.timestamp_s = @divFloor(types.snowflakeTime(message), 1000);
    if (it.due_ms < 0) it.due_ms = 0;
    it.author_name = try dupe(gpa, if (nome.len > 0) nome else j.str(j.get(sd, "author_summary")) orelse "");
    errdefer gpa.free(it.author_name);
    it.channel_name = try dupe(gpa, j.str(j.get(sd, "channel_summary")) orelse "");
    errdefer gpa.free(it.channel_name);
    it.content = try dupe(gpa, if (tem_msg) texto else j.str(j.get(sd, "message_summary")) orelse "");
    return it;
}

/// GET /users/@me/saved-messages: `{"results": [...]}` (uma lista solta também vale).
pub fn lista(gpa: std.mem.Allocator, root: Value) ![]Item {
    const src = if (root == .array) j.array(root) else j.array(j.get(root, "results"));
    var out: std.ArrayList(Item) = .empty;
    errdefer freeItens(gpa, out.items);
    for (src) |v| {
        const it = (try itemDe(gpa, v)) orelse continue;
        // A mesma mensagem duas vezes: a primeira vale.
        const dup = for (out.items) |o| {
            if (o.message == it.message) break true;
        } else false;
        if (dup) {
            it.deinit(gpa);
            continue;
        }
        try out.append(gpa, it);
    }
    return out.toOwnedSlice(gpa);
}

/// O Discord recusou de vez (tentar de novo não muda nada): o limite de salvas (os erros
/// 30xxx de "máximo atingido"), sem acesso, a mensagem ou o canal que não existem mais.
/// Um 429, um 5xx ou a rede caída são de tentar depois.
pub fn recusaDeVez(status: u16) bool {
    return status >= 400 and status < 500 and status != 429;
}

// --- Rede <-> app ---------------------------------------------------------------------------

/// O que o app pede (net/discord.zig `salvas`).
pub const Pedido = union(enum) {
    /// A lista inteira (no login e quando a conexão volta).
    buscar,
    /// Salva (com lembrete, se `due_ms` > 0) ou troca o lembrete.
    por: struct { channel: Id, message: Id, due_ms: i64 = 0 },
    tirar: struct { channel: Id, message: Id },
};

/// O que volta. Os textos dos itens são do c_allocator e passam para quem recebe.
pub const Evento = union(enum) {
    lista: struct { ok: bool, itens: []Item = &.{} },
    /// SAVED_MESSAGE_CREATE (feito aqui ou em outro aparelho).
    criada: Item,
    /// SAVED_MESSAGE_DELETE.
    apagada: struct { channel: Id, message: Id },
    /// Um `por` ou `tirar` terminou. `de_vez`: recusado de um jeito que tentar de novo não
    /// muda (fica só neste computador).
    feito: struct { message: Id, ok: bool, de_vez: bool = false },

    pub fn deinit(e: Evento, gpa: std.mem.Allocator) void {
        switch (e) {
            .lista => |l| freeItens(gpa, l.itens),
            .criada => |it| it.deinit(gpa),
            else => {},
        }
    }
};

// --- Testes -------------------------------------------------------------------------------

const tt = std.testing;

test "salvas na conta: a junção de três" {
    const n = Est.nada;
    const s = Est.salva;
    const l1 = Est.lembrete(1_000_000);
    const l2 = Est.lembrete(2_000_000);
    // Iguais: nada a fazer.
    try tt.expectEqual(Decisao.igual, decidir(n, s, s));
    try tt.expectEqual(Decisao.igual, decidir(s, n, n));
    // Salva aqui, sem conexão: vai para lá.
    try tt.expectEqual(Decisao.enviar_local, decidir(n, s, n));
    // Tirada aqui: tira de lá.
    try tt.expectEqual(Decisao.enviar_local, decidir(s, n, s));
    // Salva no celular: aparece aqui; tirada lá: sai daqui.
    try tt.expectEqual(Decisao.aplicar_remoto, decidir(n, n, s));
    try tt.expectEqual(Decisao.aplicar_remoto, decidir(s, s, n));
    // Lembrete posto lá numa salva daqui; o mesmo lembrete adiado lá.
    try tt.expectEqual(Decisao.aplicar_remoto, decidir(s, s, l1));
    try tt.expectEqual(Decisao.aplicar_remoto, decidir(l1, l1, l2));
    // Adiado aqui: vai.
    try tt.expectEqual(Decisao.enviar_local, decidir(l1, l2, l1));
    // Os dois mudaram: vale o de lá…
    try tt.expectEqual(Decisao.aplicar_remoto, decidir(s, l1, l2));
    // …a não ser que lá tenha sumido: o daqui volta.
    try tt.expectEqual(Decisao.enviar_local, decidir(s, l1, n));
    // A hora conta em segundos (o Discord pode cortar os milissegundos).
    try tt.expect(Est.lembrete(1_000_400).igual(Est.lembrete(1_000_900)));
    try tt.expect(!Est.lembrete(1_000_000).igual(Est.salva));
    // Sem `tem`, a hora não importa.
    try tt.expect((Est{ .due_s = 5 }).igual(Est.nada));
}

test "salvas na conta: a base vai e volta do arquivo" {
    const gpa = tt.allocator;
    var b: Base = .{};
    defer b.deinit(gpa);
    try b.set(gpa, .{ .channel = 10, .message = 20, .guild = 3 }, Est.salva);
    try b.set(gpa, .{ .channel = 11, .message = 21 }, Est.lembrete(7_000));
    try b.set(gpa, .{ .channel = 11, .message = 21 }, Est.lembrete(9_000));
    try tt.expectEqual(@as(usize, 2), b.itens.items.len);
    try tt.expectEqual(@as(i64, 9), b.get(21).due_s);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try out.append(gpa, '{');
    try out.appendSlice(gpa, "\"version\":1");
    try b.write(gpa, &out);
    try out.append(gpa, '}');
    try tt.expectEqualStrings("{\"version\":1,\"discord\":[{\"c\":\"10\",\"m\":\"20\",\"g\":\"3\",\"due\":0},{\"c\":\"11\",\"m\":\"21\",\"g\":\"0\",\"due\":9}]}", out.items);
    const parsed = try std.json.parseFromSlice(Value, gpa, out.items, .{});
    defer parsed.deinit();
    var c: Base = .{};
    defer c.deinit(gpa);
    try c.read(gpa, parsed.value);
    try tt.expect(c.get(20).igual(Est.salva));
    try tt.expectEqual(@as(Id, 3), c.find(20).?.guild);
    try tt.expect(c.get(21).igual(Est.lembrete(9_000)));
    // Sai.
    try c.set(gpa, .{ .channel = 10, .message = 20 }, Est.nada);
    try tt.expect(!c.get(20).tem);
    try tt.expectEqual(@as(usize, 1), c.itens.items.len);
}

test "salvas na conta: caminhos, corpo e hora" {
    var buf: [96]u8 = undefined;
    try tt.expectEqualStrings("/users/@me/saved-messages/5/9", caminho(&buf, 5, 9));
    try tt.expectEqualStrings("{\"due_at\":null}", corpo(&buf, Est.salva));
    try tt.expectEqualStrings("{\"due_at\":null}", corpo(&buf, Est.nada));
    // 2026-12-09 15:00:00 UTC.
    const ms = (lembretes.daysFromCivil(2026, 12, 9) * 86400 + 15 * 3600) * 1000;
    var ib: [40]u8 = undefined;
    try tt.expectEqualStrings("2026-12-09T15:00:00.000Z", iso(&ib, ms));
    try tt.expectEqualStrings("2026-12-09T15:00:00.250Z", iso(&ib, ms + 250));
    try tt.expectEqualStrings("{\"due_at\":\"2026-12-09T15:00:00.000Z\"}", corpo(&buf, Est.lembrete(ms + 250)));
    // E volta pelo leitor de datas do app.
    try tt.expectEqual(@divFloor(ms, 1000), j.isoTime(iso(&ib, ms)));
    try tt.expectEqual(@divFloor(ms, 1000), j.isoTime("2026-12-09T15:00:00+00:00"));
    // Recusas de vez e de tentar depois.
    try tt.expect(recusaDeVez(400));
    try tt.expect(recusaDeVez(403));
    try tt.expect(recusaDeVez(404));
    try tt.expect(!recusaDeVez(429));
    try tt.expect(!recusaDeVez(502));
    try tt.expect(!recusaDeVez(0));
}

test "salvas na conta: a lista do Discord, com e sem a mensagem" {
    const gpa = tt.allocator;
    const json =
        \\{"results":[
        \\ {"message":{"id":"900","channel_id":"10","content":"olha <@7> isso","timestamp":"2026-12-01T10:00:00.000000+00:00",
        \\   "author":{"id":"7","username":"ana","global_name":"Ana Paula"}},
        \\  "save_data":{"channel_id":"10","message_id":"900","guild_id":"3","saved_at":"2026-12-02T08:00:00.000000+00:00",
        \\   "author_summary":"ana","channel_summary":"geral","message_summary":"olha isso","notes":"","due_at":null}},
        \\ {"message":null,
        \\  "save_data":{"channel_id":"11","message_id":"901","saved_at":"2026-12-02T08:00:00+00:00",
        \\   "author_summary":"bia","channel_summary":"bia","message_summary":"lembra do pão","notes":"","due_at":"2026-12-10T09:00:00.000Z"}},
        \\ {"message":null,"save_data":{"channel_id":"11","message_id":"901"}},
        \\ {"save_data":{"channel_id":"x","message_id":"902"}},
        \\ {"message":{"id":"903"}}
        \\]}
    ;
    const parsed = try std.json.parseFromSlice(Value, gpa, json, .{});
    defer parsed.deinit();
    const itens = try lista(gpa, parsed.value);
    defer freeItens(gpa, itens);
    // A repetida e as tortas ficam de fora.
    try tt.expectEqual(@as(usize, 2), itens.len);
    const a = itens[0];
    try tt.expectEqual(@as(Id, 900), a.message);
    try tt.expectEqual(@as(Id, 3), a.guild);
    try tt.expectEqual(@as(Id, 7), a.author);
    try tt.expectEqualStrings("Ana Paula", a.author_name);
    try tt.expectEqualStrings("olha <@7> isso", a.content);
    try tt.expectEqualStrings("geral", a.channel_name);
    try tt.expect(a.est().igual(Est.salva));
    try tt.expectEqual(j.isoTime("2026-12-01T10:00:00+00:00"), a.timestamp_s);
    // Sem a mensagem (apagada, ou de uma conversa que não dá mais para ver): os resumos.
    const b = itens[1];
    try tt.expectEqualStrings("bia", b.author_name);
    try tt.expectEqualStrings("lembra do pão", b.content);
    try tt.expectEqual(@as(Id, 0), b.guild);
    try tt.expect(b.est().igual(Est.lembrete(j.isoTime("2026-12-10T09:00:00+00:00") * 1000)));
    // A hora vem do ID quando a mensagem não veio.
    try tt.expectEqual(@divFloor(types.snowflakeTime(901), 1000), b.timestamp_s);
    // O aviso do gateway é o mesmo objeto.
    const one = try std.json.parseFromSlice(Value, gpa, "{\"save_data\":{\"channel_id\":\"1\",\"message_id\":\"2\",\"due_at\":null}}", .{});
    defer one.deinit();
    const it = (try itemDe(gpa, one.value)).?;
    defer it.deinit(gpa);
    try tt.expectEqual(@as(Id, 2), it.message);
}

test "salvas na conta: o que precisa ir, pelas listas daqui" {
    const gpa = tt.allocator;
    var s: saved.List = .{};
    defer s.deinit(gpa);
    var l: lembretes.List = .{};
    defer l.deinit(gpa);
    var b: Base = .{};
    defer b.deinit(gpa);
    try s.insertFrom(gpa, .{ .id = 100, .channel = 1, .author = 2, .timestamp = 0, .saved_at = 0, .author_name = "a", .channel_name = "c", .guild_name = "", .content = "x", .link = "", .note = "" });
    // Salva aqui, a base não tem: vai como salva.
    var e = proximo(&s, &l, &b, 0).?;
    try tt.expectEqual(@as(Id, 100), e.onde.message);
    try tt.expect(e.est.igual(Est.salva));
    // A caminho: pula; a base com ela: nada mais.
    try tt.expect(proximo(&s, &l, &b, 100) == null);
    try b.set(gpa, e.onde, e.est);
    try tt.expect(proximo(&s, &l, &b, 0) == null);
    // Um lembrete para a mesma mensagem: o registro passa a ter a hora.
    _ = try l.insert(gpa, .{ .id = 0, .message = 100, .channel = 1, .due_ms = 5_000_000, .author_name = "a", .channel_name = "c", .guild_name = "", .content = "x", .note = "" });
    e = proximo(&s, &l, &b, 0).?;
    try tt.expect(e.est.igual(Est.lembrete(5_000_000)));
    try b.set(gpa, e.onde, e.est);
    // Concluído aqui: volta a ser só a salva (o registro fica, sem a hora).
    try tt.expect(l.done(l.items.items[0].id, 10));
    e = proximo(&s, &l, &b, 0).?;
    try tt.expect(e.est.igual(Est.salva));
    try b.set(gpa, e.onde, e.est);
    // Tirada das salvas: some de lá.
    try tt.expect(s.remove(gpa, 100));
    e = proximo(&s, &l, &b, 0).?;
    try tt.expect(!e.est.tem);
    try tt.expectEqual(@as(Id, 1), e.onde.channel);
    try b.set(gpa, e.onde, e.est);
    try tt.expect(proximo(&s, &l, &b, 0) == null);
    // O que o Discord recusou de vez fica só aqui: não vai mais.
    try s.insertFrom(gpa, .{ .id = 200, .channel = 1, .author = 2, .timestamp = 0, .saved_at = 0, .author_name = "a", .channel_name = "c", .guild_name = "", .content = "x", .link = "", .note = "" });
    s.find(200).?.so_local = true;
    try tt.expect(proximo(&s, &l, &b, 0) == null);
}
