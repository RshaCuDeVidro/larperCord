//! O JSON do Discord para voz e eventos (core/voz_eventos.zig), separado da rede para
//! testar sem ela (docs.discord.food): a instância de palco, o som da mesa de sons, o
//! VOICE_CHANNEL_EFFECT_SEND, o status do canal de voz, o evento marcado (com a
//! recorrência) e o GUILD_SCHEDULED_EVENT_USER_ADD/REMOVE. Os textos saem com o
//! c_allocator (passam para o Store).
const std = @import("std");
const types = @import("../core/types.zig");
const palco = @import("../core/palco.zig");
const sons = @import("../core/sons_discord.zig");
const efeitos = @import("../core/efeitos_voz.zig");
const eventos = @import("../core/eventos.zig");
const ve = @import("../core/voz_eventos.zig");
const j = @import("jsonx.zig");
const Value = std.json.Value;
const Id = types.Id;

const ca = std.heap.c_allocator;

fn dupe(s: ?[]const u8) []const u8 {
    const x = s orelse return "";
    if (x.len == 0) return "";
    return ca.dupe(u8, x) catch "";
}

fn boolOf(v: ?Value, def: bool) bool {
    const x = v orelse return def;
    return switch (x) {
        .bool => |b| b,
        else => def,
    };
}

fn floatOf(v: ?Value, def: f32) f32 {
    const x = v orelse return def;
    return switch (x) {
        .float => |f| @floatCast(f),
        .integer => |i| @floatFromInt(i),
        .number_string, .string => |s| std.fmt.parseFloat(f32, s) catch def,
        else => def,
    };
}

fn u8Of(v: ?Value) u8 {
    return @intCast(std.math.clamp(j.int(v) orelse 0, 0, 255));
}

/// Um horário da API (ISO8601) em s Unix; 0 = null ou ausente.
fn tempo(v: ?Value) i64 {
    const s = j.str(v) orelse return 0;
    return if (s.len >= 19) j.isoTime(s) else 0;
}

// --- Palco ---------------------------------------------------------------------------

/// Um objeto stage instance. null = sem canal.
pub fn instancia(v: Value) ?palco.Instancia {
    const ch = j.id(j.get(v, "channel_id")) orelse return null;
    return .{
        .id = j.id(j.get(v, "id")) orelse 0,
        .guild = j.id(j.get(v, "guild_id")) orelse 0,
        .channel = ch,
        .tema = dupe(j.str(j.get(v, "topic"))),
        .privacidade = if (j.int(j.get(v, "privacy_level"))) |p| @intCast(std.math.clamp(p, 0, 255)) else 2,
        .evento = j.id(j.get(v, "guild_scheduled_event_id")) orelse 0,
    };
}

/// `stage_instances` de um servidor (READY, GUILD_CREATE).
pub fn instancias(guild: Id, list: []const Value) ![]palco.Instancia {
    var out: std.ArrayList(palco.Instancia) = .empty;
    errdefer out.deinit(ca);
    for (list) |v| if (instancia(v)) |p| {
        var x = p;
        if (x.guild == 0) x.guild = guild;
        try out.append(ca, x);
    };
    return out.toOwnedSlice(ca);
}

// --- Sons ----------------------------------------------------------------------------

/// O ID de um som: o texto de sempre ou um número solto. Os padrão do Discord (quack,
/// airhorn…) chegam no VOICE_CHANNEL_EFFECT_SEND como número (`"sound_id": 1`, como no
/// exemplo de docs.discord.food); lido só como texto, o som que a gente mesmo tocou não
/// tocava aqui, mas tocava para os outros.
fn idSom(v: ?Value) ?Id {
    const x = v orelse return null;
    return switch (x) {
        .integer => |i| if (i > 0) @intCast(i) else null,
        .number_string => |s| std.fmt.parseInt(Id, s, 10) catch null,
        else => j.id(x),
    };
}

/// Um objeto soundboard sound. `guild_hint`: o servidor da lista (os padrão vêm sem).
pub fn som(v: Value, guild_hint: Id) ?sons.Som {
    const id = idSom(j.get(v, "sound_id")) orelse j.id(j.get(v, "id")) orelse return null;
    var s: sons.Som = .{
        .id = id,
        .guild = j.id(j.get(v, "guild_id")) orelse guild_hint,
        .volume = std.math.clamp(floatOf(j.get(v, "volume"), 1), 0, 1),
        .emoji_id = j.id(j.get(v, "emoji_id")) orelse 0,
        .disponivel = boolOf(j.get(v, "available"), true),
        .autor = j.id(j.get(v, "user_id")) orelse if (j.get(v, "user")) |u| j.id(j.get(u, "id")) orelse 0 else 0,
    };
    s.setNome(j.str(j.get(v, "name")) orelse "?");
    s.setEmoji(j.str(j.get(v, "emoji_name")) orelse "");
    return s;
}

/// Uma lista de sons: um array solto (os padrão), `items` (o REST de um servidor) ou
/// `soundboard_sounds` (SOUNDBOARD_SOUNDS, GUILD_SOUNDBOARD_SOUNDS_UPDATE).
pub fn listaSons(v: Value, guild_hint: Id) ![]sons.Som {
    const list: []const Value = switch (v) {
        .array => |a| a.items,
        else => if (j.get(v, "soundboard_sounds")) |x| j.array(x) else j.array(j.get(v, "items")),
    };
    var out: std.ArrayList(sons.Som) = .empty;
    errdefer out.deinit(ca);
    for (list) |x| if (som(x, guild_hint)) |s| try out.append(ca, s);
    return out.toOwnedSlice(ca);
}

// --- Efeitos -------------------------------------------------------------------------

/// VOICE_CHANNEL_EFFECT_SEND: o emoji, o som ou os dois.
pub fn efeito(v: Value) ?efeitos.Efeito {
    const ch = j.id(j.get(v, "channel_id")) orelse return null;
    var e: efeitos.Efeito = .{
        .channel = ch,
        .guild = j.id(j.get(v, "guild_id")) orelse 0,
        .user = j.id(j.get(v, "user_id")) orelse 0,
        .som = idSom(j.get(v, "sound_id")) orelse 0,
        .volume = std.math.clamp(floatOf(j.get(v, "sound_volume"), 1), 0, 1),
    };
    if (j.get(v, "emoji")) |em| if (em == .object) {
        const name = j.str(j.get(em, "name")) orelse "";
        if (j.id(j.get(em, "id"))) |eid| {
            e.emoji = types.Reaction.initCustom(name, eid, boolOf(j.get(em, "animated"), false));
        } else if (name.len > 0) e.emoji = types.Reaction.init(name);
    };
    return e;
}

// --- Status do canal de voz ------------------------------------------------------------

/// VOICE_CHANNEL_STATUS_UPDATE: `{ id, guild_id, status }` (null = sem status).
pub fn status(v: Value) ?struct { guild: Id, channel: Id, texto: []const u8 } {
    const ch = j.id(j.get(v, "id")) orelse j.id(j.get(v, "channel_id")) orelse return null;
    return .{ .guild = j.id(j.get(v, "guild_id")) orelse 0, .channel = ch, .texto = dupe(j.str(j.get(v, "status"))) };
}

/// Os canais com `status` de uma lista (os canais de um servidor no READY, o CHANNEL_INFO,
/// o CHANNEL_STATUSES). Os sem status não entram.
pub fn statuses(list: []const Value) ![]ve.StatusCanal {
    var out: std.ArrayList(ve.StatusCanal) = .empty;
    errdefer {
        for (out.items) |s| ca.free(s.texto);
        out.deinit(ca);
    }
    for (list) |cv| {
        const ch = j.id(j.get(cv, "id")) orelse continue;
        const txt = j.str(j.get(cv, "status")) orelse continue;
        if (txt.len == 0) continue;
        try out.append(ca, .{ .channel = ch, .texto = try ca.dupe(u8, txt) });
    }
    return out.toOwnedSlice(ca);
}

// --- Eventos marcados ------------------------------------------------------------------

fn recorrencia(v: ?Value) ?eventos.Recorrencia {
    const r = v orelse return null;
    if (r != .object) return null;
    var out: eventos.Recorrencia = .{
        .freq = @enumFromInt(u8Of(j.get(r, "frequency"))),
        .intervalo = @intCast(std.math.clamp(j.int(j.get(r, "interval")) orelse 1, 1, 255)),
        .inicio_s = tempo(j.get(r, "start")),
    };
    for (j.array(j.get(r, "by_weekday"))) |d| {
        const x = j.int(d) orelse continue;
        if (x >= 0 and x <= 6) out.dias |= @as(u7, 1) << @intCast(x);
    }
    const nw = j.array(j.get(r, "by_n_weekday"));
    if (nw.len > 0) {
        out.n = u8Of(j.get(nw[0], "n"));
        out.dia_n = u8Of(j.get(nw[0], "day"));
    }
    const bm = j.array(j.get(r, "by_month"));
    const bmd = j.array(j.get(r, "by_month_day"));
    if (bm.len > 0 and bmd.len > 0) {
        out.mes = u8Of(bm[0]);
        out.dia_mes = u8Of(bmd[0]);
    }
    return out;
}

/// Um guild scheduled event. null = sem ID.
pub fn evento(v: Value) ?eventos.Evento {
    const id = j.id(j.get(v, "id")) orelse return null;
    const meta = j.get(v, "entity_metadata");
    const local = if (meta) |m| j.str(j.get(m, "location")) else null;
    const count = j.get(v, "user_count");
    return .{
        .id = id,
        .guild = j.id(j.get(v, "guild_id")) orelse 0,
        .channel = j.id(j.get(v, "channel_id")) orelse 0,
        .criador = j.id(j.get(v, "creator_id")) orelse if (j.get(v, "creator")) |u| j.id(j.get(u, "id")) orelse 0 else 0,
        .nome = dupe(j.str(j.get(v, "name"))),
        .descricao = dupe(j.str(j.get(v, "description"))),
        .local = dupe(local),
        .imagem = dupe(j.str(j.get(v, "image"))),
        .inicio_s = tempo(j.get(v, "scheduled_start_time")),
        .fim_s = tempo(j.get(v, "scheduled_end_time")),
        .status = @enumFromInt(u8Of(j.get(v, "status"))),
        .tipo = @enumFromInt(u8Of(j.get(v, "entity_type"))),
        .interessados = @intCast(std.math.clamp(j.int(count) orelse 0, 0, std.math.maxInt(u32))),
        .contagem = count != null and j.int(count) != null,
        .recorrencia = recorrencia(j.get(v, "recurrence_rule")),
    };
}

/// Uma lista de eventos (`guild_scheduled_events` do READY, ou a resposta do REST).
pub fn listaEventos(list: []const Value, guild: Id) ![]eventos.Evento {
    var out: std.ArrayList(eventos.Evento) = .empty;
    errdefer {
        for (out.items) |*e| e.deinit(ca);
        out.deinit(ca);
    }
    for (list) |v| if (evento(v)) |e| {
        var x = e;
        if (x.guild == 0) x.guild = guild;
        // O Discord lista só os abertos; um velho no READY não entra.
        if (!x.aberto()) {
            x.deinit(ca);
            continue;
        }
        try out.append(ca, x);
    };
    return out.toOwnedSlice(ca);
}

/// GUILD_SCHEDULED_EVENT_USER_ADD/REMOVE.
pub fn interesse(v: Value, add: bool) ?struct { guild: Id, evento: Id, user: Id, add: bool } {
    const ev = j.id(j.get(v, "guild_scheduled_event_id")) orelse return null;
    const user = j.id(j.get(v, "user_id")) orelse return null;
    return .{ .guild = j.id(j.get(v, "guild_id")) orelse 0, .evento = ev, .user = user, .add = add };
}

/// GET /users/@me/scheduled-events?guild_ids=…: os eventos em que temos interesse
/// (`response` 1; uma ocorrência só, de uma série, não conta como a série toda).
pub fn meus(list: []const Value) ![]Id {
    var out: std.ArrayList(Id) = .empty;
    errdefer out.deinit(ca);
    for (list) |v| {
        const ev = j.id(j.get(v, "guild_scheduled_event_id")) orelse continue;
        if (j.id(j.get(v, "guild_scheduled_event_exception_id")) != null) continue;
        if ((j.int(j.get(v, "response")) orelse 1) != 1) continue;
        try out.append(ca, ev);
    }
    return out.toOwnedSlice(ca);
}

/// O pedido do op 31 (Request Soundboard Sounds), com os servidores.
pub fn pedidoSons(gpa: std.mem.Allocator, guilds: []const Id) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "{\"op\":31,\"d\":{\"guild_ids\":[");
    for (guilds, 0..) |g, i| {
        if (i > 0) try out.append(gpa, ',');
        try out.print(gpa, "\"{d}\"", .{g});
    }
    try out.appendSlice(gpa, "]}}");
    return out.toOwnedSlice(gpa);
}

// --- Testes ---------------------------------------------------------------------------

const t = std.testing;

fn parse(a: std.mem.Allocator, text: []const u8) !Value {
    return try std.json.parseFromSliceLeaky(Value, a, text, .{});
}

test "palco: a instância e a lista do servidor" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try parse(a,
        \\{"id":"840647391636226060","guild_id":"197038439483310086","channel_id":"733488538393510049","topic":"Testing Testing, 123","privacy_level":2,"invite_code":null,"discoverable_disabled":false,"guild_scheduled_event_id":"947656305244532806"}
    );
    const p = instancia(v).?;
    defer ca.free(p.tema);
    try t.expectEqual(@as(Id, 840647391636226060), p.id);
    try t.expectEqual(@as(Id, 733488538393510049), p.channel);
    try t.expectEqual(@as(Id, 197038439483310086), p.guild);
    try t.expectEqualStrings("Testing Testing, 123", p.tema);
    try t.expectEqual(@as(Id, 947656305244532806), p.evento);
    try t.expect(instancia(try parse(a, "{\"id\":\"1\"}")) == null);
    const l = try instancias(5, j.array(try parse(a, "[{\"id\":\"1\",\"channel_id\":\"2\",\"topic\":\"x\"},{\"id\":\"3\"}]")));
    defer {
        for (l) |x| ca.free(x.tema);
        ca.free(l);
    }
    try t.expectEqual(@as(usize, 1), l.len);
    try t.expectEqual(@as(Id, 5), l[0].guild);
}

test "palco: a mão levantada vem do request_to_speak_timestamp" {
    // (voiceFlagsOf em net/discord.zig lê este campo: aqui, a regra do null.)
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expect(maoLevantada(try parse(a, "{\"request_to_speak_timestamp\":\"2026-12-02T18:29:33.250000+00:00\"}")));
    try t.expect(!maoLevantada(try parse(a, "{\"request_to_speak_timestamp\":null}")));
    try t.expect(!maoLevantada(try parse(a, "{}")));
}

/// O `request_to_speak_timestamp` de um voice state não é null (a mão levantada, ou o
/// convite ainda sem resposta).
pub fn maoLevantada(vs: Value) bool {
    const x = j.get(vs, "request_to_speak_timestamp") orelse return false;
    return x == .string and x.string.len > 0;
}

test "sons do discord: o som, as listas e o op 31" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const padrao = try listaSons(try parse(a,
        \\[{"name":"quack","sound_id":"1","volume":1.0,"emoji_id":null,"emoji_name":"🦆","override_path":"default_quack.mp3","guild_id":"0","user_id":"0","available":true},{"name":"airhorn","sound_id":"2","volume":0.5,"emoji_name":"🔊"}]
    ), 0);
    defer ca.free(padrao);
    try t.expectEqual(@as(usize, 2), padrao.len);
    try t.expectEqualStrings("quack", padrao[0].nome());
    try t.expectEqualStrings("🦆", padrao[0].emoji());
    try t.expectEqual(@as(Id, 0), padrao[0].guild);
    try t.expectApproxEqAbs(@as(f32, 0.5), padrao[1].volume, 0.001);
    const rest = try listaSons(try parse(a,
        \\{"items":[{"name":"buzina","sound_id":"10","volume":0.8,"emoji_id":"55","emoji_name":"meme","available":false,"user":{"id":"7","username":"ana"}}]}
    ), 900);
    defer ca.free(rest);
    try t.expectEqual(@as(Id, 900), rest[0].guild);
    try t.expectEqual(@as(Id, 55), rest[0].emoji_id);
    try t.expect(!rest[0].disponivel);
    try t.expectEqual(@as(Id, 7), rest[0].autor);
    const gw = try listaSons(try parse(a,
        \\{"guild_id":"901","soundboard_sounds":[{"name":"palmas","sound_id":"20","guild_id":"901","volume":1}]}
    ), 901);
    defer ca.free(gw);
    try t.expectEqual(@as(Id, 20), gw[0].id);
    try t.expect(som(try parse(a, "{\"name\":\"x\"}"), 0) == null);
    const op = try pedidoSons(t.allocator, &.{ 1, 22 });
    defer t.allocator.free(op);
    try t.expectEqualStrings("{\"op\":31,\"d\":{\"guild_ids\":[\"1\",\"22\"]}}", op);
}

test "efeitos de voz: emoji, emoji personalizado e som" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const e1 = efeito(try parse(a,
        \\{"channel_id":"50","guild_id":"5","user_id":"9","animation_type":1,"animation_id":0,"emoji":{"id":null,"name":"🔥"}}
    )).?;
    try t.expectEqualStrings("🔥", e1.emoji.text());
    try t.expect(e1.temEmoji());
    try t.expectEqual(@as(Id, 0), e1.som);
    const e2 = efeito(try parse(a,
        \\{"channel_id":"50","guild_id":"5","user_id":"9","animation_type":0,"animation_id":12,"emoji":{"id":"77","name":"pepega","animated":true}}
    )).?;
    try t.expectEqual(@as(Id, 77), e2.emoji.custom);
    try t.expect(e2.emoji.animated);
    const e3 = efeito(try parse(a,
        \\{"channel_id":"50","guild_id":"5","user_id":"9","animation_type":null,"animation_id":0,"emoji":null,"sound_id":"1234","sound_volume":0.25}
    )).?;
    try t.expect(!e3.temEmoji());
    try t.expectEqual(@as(Id, 1234), e3.som);
    try t.expectApproxEqAbs(@as(f32, 0.25), e3.volume, 0.001);
    try t.expect(efeito(try parse(a, "{\"user_id\":\"1\"}")) == null);
    // Um som padrão tocado por nós mesmos, como o Discord manda (o exemplo de
    // docs.discord.food): o ID é um número, não um texto.
    const e4 = efeito(try parse(a,
        \\{"channel_id":"50","guild_id":"5","user_id":"9","emoji":{"id":null,"name":"🦆"},"animation_type":null,"animation_id":null,"sound_id":1,"sound_volume":1}
    )).?;
    try t.expectEqual(@as(Id, 1), e4.som);
    try t.expectApproxEqAbs(@as(f32, 1), e4.volume, 0.001);
    // Número grande (um som de servidor) e lixo.
    try t.expectEqual(@as(Id, 1234567890123456789), efeito(try parse(a, "{\"channel_id\":\"50\",\"sound_id\":1234567890123456789}")).?.som);
    try t.expectEqual(@as(Id, 0), efeito(try parse(a, "{\"channel_id\":\"50\",\"sound_id\":-3}")).?.som);
    try t.expectEqual(@as(Id, 0), efeito(try parse(a, "{\"channel_id\":\"50\",\"sound_id\":true}")).?.som);
    // Na lista também.
    try t.expectEqual(@as(Id, 3), som(try parse(a, "{\"name\":\"cricket\",\"sound_id\":3}"), 0).?.id);
}

test "status de voz: o evento e a lista do servidor" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = status(try parse(a, "{\"id\":\"70\",\"guild_id\":\"5\",\"status\":\"jogando 🎮\"}")).?;
    defer ca.free(s.texto);
    try t.expectEqual(@as(Id, 70), s.channel);
    try t.expectEqualStrings("jogando 🎮", s.texto);
    const z = status(try parse(a, "{\"id\":\"70\",\"guild_id\":\"5\",\"status\":null}")).?;
    try t.expectEqualStrings("", z.texto);
    const l = try statuses(j.array(try parse(a,
        \\[{"id":"70","type":2,"status":"a"},{"id":"71","type":2},{"id":"72","status":""},{"id":"73","status":"b","voice_start_time":1}]
    )));
    defer {
        for (l) |x| ca.free(x.texto);
        ca.free(l);
    }
    try t.expectEqual(@as(usize, 2), l.len);
    try t.expectEqual(@as(Id, 73), l[1].channel);
}

test "eventos: o evento, a recorrência e a lista" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try parse(a,
        \\{"id":"1","guild_id":"5","channel_id":null,"creator_id":"7","name":"Encontro","description":"no parque","scheduled_start_time":"2026-12-24T23:00:00+00:00","scheduled_end_time":"2026-12-25T01:00:00.000000+00:00","privacy_level":2,"status":1,"entity_type":3,"entity_id":null,"entity_metadata":{"location":"Parque"},"user_count":12,"image":"abc123","recurrence_rule":{"start":"2026-12-24T23:00:00+00:00","end":null,"frequency":1,"interval":1,"by_weekday":null,"by_n_weekday":[{"n":4,"day":3}],"by_month":null,"by_month_day":null,"by_year_day":null,"count":null}}
    );
    const e = evento(v).?;
    defer e.deinit(ca);
    try t.expectEqual(@as(Id, 5), e.guild);
    try t.expectEqual(@as(Id, 0), e.channel);
    try t.expectEqual(@as(Id, 7), e.criador);
    try t.expectEqualStrings("Encontro", e.nome);
    try t.expectEqualStrings("Parque", e.local);
    try t.expectEqualStrings("abc123", e.imagem);
    try t.expectEqual(eventos.Tipo.externo, e.tipo);
    try t.expectEqual(eventos.Status.agendado, e.status);
    try t.expectEqual(palco.diasDe(2026, 12, 24) * 86400 + 23 * 3600, e.inicio_s);
    try t.expectEqual(palco.diasDe(2026, 12, 25) * 86400 + 3600, e.fim_s);
    try t.expectEqual(@as(u32, 12), e.interessados);
    try t.expect(e.contagem);
    const r = e.recorrencia.?;
    try t.expectEqual(eventos.Freq.mensal, r.freq);
    try t.expectEqual(@as(u8, 4), r.n);
    try t.expectEqual(@as(u8, 3), r.dia_n);
    try t.expect(eventos.valida(&r));
    // Do gateway: sem contagem, com a semana.
    const g = evento(try parse(a,
        \\{"id":"2","guild_id":"5","channel_id":"50","name":"Palco","scheduled_start_time":"2026-12-24T23:00:00+00:00","scheduled_end_time":null,"status":2,"entity_type":1,"recurrence_rule":{"start":"2026-12-24T23:00:00+00:00","frequency":2,"interval":2,"by_weekday":[3]}}
    )).?;
    defer g.deinit(ca);
    try t.expect(!g.contagem);
    try t.expectEqual(eventos.Status.ativo, g.status);
    try t.expectEqual(@as(u7, 1 << 3), g.recorrencia.?.dias);
    try t.expectEqual(@as(u8, 2), g.recorrencia.?.intervalo);
    const l = try listaEventos(j.array(try parse(a,
        \\[{"id":"3","name":"a","status":1,"entity_type":2,"channel_id":"50","scheduled_start_time":"2026-12-24T23:00:00+00:00"},{"id":"4","name":"b","status":3,"entity_type":2}]
    )), 5);
    defer {
        for (l) |*x| x.deinit(ca);
        ca.free(l);
    }
    try t.expectEqual(@as(usize, 1), l.len);
    try t.expectEqual(@as(Id, 5), l[0].guild);
}

test "eventos: interesse pelo gateway e a lista dos nossos" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const add = interesse(try parse(a, "{\"guild_scheduled_event_id\":\"1\",\"user_id\":\"7\",\"guild_id\":\"5\"}"), true).?;
    try t.expectEqual(@as(Id, 1), add.evento);
    try t.expect(add.add);
    try t.expect(interesse(try parse(a, "{\"user_id\":\"7\"}"), true) == null);
    const m = try meus(j.array(try parse(a,
        \\[{"guild_scheduled_event_id":"1","user_id":"7","response":1},{"guild_scheduled_event_id":"2","user_id":"7","response":0},{"guild_scheduled_event_id":"3","guild_scheduled_event_exception_id":"9","response":1},{"guild_scheduled_event_id":"4"}]
    )));
    defer ca.free(m);
    try t.expectEqualSlices(Id, &.{ 1, 4 }, m);
}
