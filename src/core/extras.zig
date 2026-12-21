//! Pedidos pequenos de um clique sobre mensagens e pessoas: tirar os cartões de links
//! de uma mensagem e um arquivo de uma mensagem nossa, presentes, apelido de amigo,
//! notificações de uma thread, acenar (o "Diga oi" com figurinha), tirar reações dos
//! outros (moderação), de onde é um emoji e limpar os pedidos de mensagem. Aqui ficam os
//! tipos, a lógica pura e os corpos JSON que vão para a API (testados no `zig build
//! test`); a rede é net/extras_net.zig, a demonstração app_extras.zig e as telas ficam
//! em ui/.
//!
//! Nada aqui roda sozinho: cada comando sai de um clique da pessoa, uma vez.
const std = @import("std");
const types = @import("types.zig");
const links = @import("links.zig");
const presente = @import("presente.zig");
const link_mensagem = @import("link_mensagem.zig");
const j = @import("../net/jsonx.zig");
const Id = types.Id;
const Value = std.json.Value;

/// SUPPRESS_EMBEDS: a mensagem fica sem os cartões dos links (e sem as imagens deles).
pub const flag_sem_cartoes: u32 = 1 << 2;

/// O que a interface pede à rede (listas no c_allocator; quem executa libera com `freeCmd`).
pub const Cmd = union(enum) {
    /// "Remover embeds": PATCH da mensagem com as flags de agora mais SUPPRESS_EMBEDS. A
    /// nossa, ou a dos outros com "Gerenciar mensagens" (o Discord só deixa mudar as flags).
    sem_cartoes: struct { channel: Id, id: Id, flags: u32 },
    /// Tirar um arquivo da nossa mensagem: PATCH com `attachments` = os que ficam (o
    /// Discord apaga quem não está na lista).
    tirar_arquivo: struct { channel: Id, id: Id, ficam: []const Id },
    /// O cartão de um link de presente: GET /entitlements/gift-codes/{código}.
    presente: links.InviteCode,
    /// Resgatar o presente (só do clique no botão do cartão): POST .../redeem.
    resgatar: struct { code: links.InviteCode, channel: Id },
    /// O apelido de um amigo (PATCH /users/@me/relationships/{id}); `nome` vazio tira.
    apelido_amigo: struct { user: Id, nome: []const u8 },
    /// As notificações de uma thread em que estamos: silenciar (`mudo`) ou o nível.
    thread_notif: struct { thread: Id, mudo: ?bool = null, nivel: ?NivelThread = null },
    /// "Diga oi": uma figurinha de aceno (POST /channels/{id}/greet), respondendo à
    /// mensagem de entrada `reply_to` (0 = a DM nova, sem resposta).
    acenar: struct { channel: Id, guild: Id = 0, sticker: Id, reply_to: Id = 0 },
    /// Moderação (Gerenciar mensagens): tirar a reação de uma pessoa (`user`), todas as
    /// de um emoji (`user` 0) ou todas as da mensagem (`todas`).
    tirar_reacao: struct { channel: Id, id: Id, emoji: types.Reaction = .{}, user: Id = 0, todas: bool = false },
    /// De onde é um emoji personalizado (GET /emojis/{id}/source).
    origem_emoji: Id,
    /// Entrar num servidor público (PUT /guilds/{id}/members/@me), do cartão do emoji.
    entrar_servidor: Id,
    /// "Limpar tudo" dos pedidos de mensagem (PUT /channels/recipients/@me/batch-reject,
    /// 50 por pedido). A lista no c_allocator.
    recusar_pedidos: []const Id,
    /// A mensagem de um link de mensagem, para o cartão dele (core/link_mensagem.zig):
    /// GET /channels/{id}/messages?around={id}&limit=1. Sai quando o cartão aparece.
    mensagem_link: struct { channel: Id, id: Id },
};

pub fn freeCmd(gpa: std.mem.Allocator, cmd: Cmd) void {
    switch (cmd) {
        .tirar_arquivo => |x| if (x.ficam.len > 0) gpa.free(x.ficam),
        .apelido_amigo => |x| gpa.free(x.nome),
        .recusar_pedidos => |l| if (l.len > 0) gpa.free(l),
        .sem_cartoes, .presente, .resgatar, .thread_notif, .acenar, .tirar_reacao, .origem_emoji, .entrar_servidor, .mensagem_link => {},
    }
}

/// O que volta da rede (textos no c_allocator; quem recebe libera com `freeEvent`).
pub const Event = union(enum) {
    /// O presente de um código (`info` só com `estado` .ok).
    presente: struct { code: links.InviteCode, estado: enum { ok, invalido, falhou }, info: presente.Presente = .{} },
    resgate: struct { code: links.InviteCode, r: presente.Resgate },
    /// De onde é o emoji (`info` só com `estado` .ok).
    origem_emoji: struct { emoji: Id, estado: enum { ok, privado, falhou }, info: OrigemEmoji = .{} },
    /// O Discord confirmou (THREAD_MEMBER_UPDATE ou a resposta do PATCH): como ficaram
    /// as notificações de uma thread.
    thread_notif: struct { thread: Id, flags: u32, mudo: bool },
    /// A mensagem de um link (`msg` só com `estado` .ok; tudo nela no c_allocator).
    mensagem_link: struct { channel: Id, id: Id, estado: link_mensagem.Estado, msg: ?types.Message = null },
};

pub fn freeEvent(gpa: std.mem.Allocator, e: Event) void {
    switch (e) {
        .presente => |p| p.info.deinit(gpa),
        .origem_emoji => |o| o.info.deinit(gpa),
        .mensagem_link => |x| if (x.msg) |m| link_mensagem.freeMensagem(gpa, m),
        .resgate, .thread_notif => {},
    }
}

/// O comando que não vai sair: quem espera a resposta fica sabendo.
pub fn dropped(cmd: Cmd) ?Event {
    return switch (cmd) {
        .presente => |code| .{ .presente = .{ .code = code, .estado = .falhou } },
        .resgatar => |x| .{ .resgate = .{ .code = x.code, .r = .sem_conexao } },
        .origem_emoji => |id| .{ .origem_emoji = .{ .emoji = id, .estado = .falhou } },
        .mensagem_link => |x| .{ .mensagem_link = .{ .channel = x.channel, .id = x.id, .estado = .falhou } },
        else => null,
    };
}

// --- Mensagem: cartões e arquivos -----------------------------------------------------------

/// O corpo do PATCH que tira os cartões: as flags que a mensagem já tem vão junto (o
/// Discord troca o campo inteiro).
pub fn corpoSemCartoes(buf: []u8, flags: u32) []const u8 {
    return std.fmt.bufPrint(buf, "{{\"flags\":{d}}}", .{flags | flag_sem_cartoes}) catch "";
}

/// O corpo do PATCH que tira um arquivo: só os IDs dos que ficam (`{"id":"…"}`), como
/// o Discord aceita. Alocado com `gpa`.
pub fn corpoFicam(gpa: std.mem.Allocator, ficam: []const Id) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "{\"attachments\":[");
    for (ficam, 0..) |id, i| {
        if (i > 0) try out.append(gpa, ',');
        try out.print(gpa, "{{\"id\":\"{d}\"}}", .{id});
    }
    try out.appendSlice(gpa, "]}");
    return out.toOwnedSlice(gpa);
}

/// "Remover embeds" aparece? Nossa mensagem, ou de outro com "Gerenciar mensagens"; com
/// cartão ou imagem de link para tirar; e ainda sem a flag.
pub fn podeTirarCartoes(nossa: bool, gerencia: bool, tem_cartoes: bool, flags: u32) bool {
    return (nossa or gerencia) and tem_cartoes and flags & flag_sem_cartoes == 0;
}

/// A mensagem tem algo que a flag tira: um cartão de link ou a imagem de um link.
pub fn temCartoes(m: *const types.Message) bool {
    if (m.embeds.len > 0) return true;
    for (m.attachments) |a| if (a.embed) return true;
    return false;
}

/// Os arquivos de verdade (anexados, com ID; nem figurinha nem imagem de link).
pub fn arquivos(m: *const types.Message) usize {
    var n: usize = 0;
    for (m.attachments) |a| if (!a.embed and a.id != 0) {
        n += 1;
    };
    return n;
}

/// "Remover anexo" aparece? Só na nossa mensagem, e a mensagem não pode ficar vazia (sem
/// texto e sem outro arquivo, o Discord recusa: aí é apagar a mensagem).
pub fn podeTirarArquivo(nossa: bool, n_arquivos: usize, texto_len: usize) bool {
    return nossa and n_arquivos > 0 and (n_arquivos > 1 or texto_len > 0);
}

/// Os IDs dos arquivos que ficam sem `tirar` (no c_allocator do chamador). null = o
/// arquivo nem está na mensagem.
pub fn ficamSem(gpa: std.mem.Allocator, m: *const types.Message, tirar: Id) !?[]Id {
    var list: std.ArrayList(Id) = .empty;
    errdefer list.deinit(gpa);
    var achou = false;
    for (m.attachments) |a| {
        if (a.embed or a.id == 0) continue;
        if (a.id == tirar) {
            achou = true;
            continue;
        }
        try list.append(gpa, a.id);
    }
    if (!achou) {
        list.deinit(gpa);
        return null;
    }
    return try list.toOwnedSlice(gpa);
}

// --- Apelido de amigo ---------------------------------------------------------------------

/// O apelido de um amigo: até 32 caracteres (o Discord recusa mais).
pub const max_apelido = 32;

/// O apelido como vai: sem os espaços das pontas.
pub fn apelidoLimpo(nome: []const u8) []const u8 {
    return std.mem.trim(u8, nome, " \t\r\n");
}

pub fn apelidoValido(nome: []const u8) bool {
    const t = apelidoLimpo(nome);
    const n = std.unicode.utf8CountCodepoints(t) catch return false;
    return n <= max_apelido;
}

/// O corpo do PATCH: `{"nickname":"…"}`, ou `null` para tirar (vazio). Alocado com `gpa`.
pub fn corpoApelido(gpa: std.mem.Allocator, nome: []const u8) ![]u8 {
    const t = apelidoLimpo(nome);
    if (!apelidoValido(t)) return error.TooLong;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "{\"nickname\":");
    if (t.len == 0) try out.appendSlice(gpa, "null") else try @import("conta.zig").writeString(&out, gpa, t);
    try out.append(gpa, '}');
    return out.toOwnedSlice(gpa);
}

// --- Notificações de uma thread ------------------------------------------------------------

/// O nível de uma thread (os bits do membro: ALL_MESSAGES, ONLY_MENTIONS, NO_MESSAGES).
pub const NivelThread = enum(u32) { todas = 1 << 1, mencoes = 1 << 2, nada = 1 << 3 };
pub const bits_nivel: u32 = (1 << 1) | (1 << 2) | (1 << 3);

/// O nível que os bits dizem (null = nenhum escolhido: vale o padrão do canal).
pub fn nivelDe(flags: u32) ?NivelThread {
    if (flags & (1 << 3) != 0) return .nada;
    if (flags & (1 << 2) != 0) return .mencoes;
    if (flags & (1 << 1) != 0) return .todas;
    return null;
}

/// O corpo do PATCH .../thread-members/@me/settings: silenciar (até reativar) ou o
/// nível (só o bit dele: o Discord não deixa mexer no primeiro, o de "já interagiu").
pub fn corpoThreadNotif(buf: []u8, mudo: ?bool, nivel: ?NivelThread) []const u8 {
    if (mudo) |m| {
        if (!m) return "{\"muted\":false}";
        return "{\"muted\":true,\"mute_config\":{\"end_time\":null,\"selected_time_window\":-1}}";
    }
    const n = nivel orelse return "{}";
    return std.fmt.bufPrint(buf, "{{\"flags\":{d}}}", .{@intFromEnum(n)}) catch "{}";
}

// --- Acenar --------------------------------------------------------------------------------

/// O corpo do POST /channels/{id}/greet: a figurinha e, numa mensagem de entrada, a
/// resposta a ela (sem marcar ninguém além de quem entrou, como o cliente oficial).
pub fn corpoAceno(buf: []u8, sticker: Id, channel: Id, guild: Id, reply_to: Id) []const u8 {
    if (reply_to == 0) return std.fmt.bufPrint(buf, "{{\"sticker_ids\":[\"{d}\"]}}", .{sticker}) catch "";
    if (guild == 0) return std.fmt.bufPrint(buf, "{{\"sticker_ids\":[\"{d}\"],\"message_reference\":{{\"channel_id\":\"{d}\",\"message_id\":\"{d}\"}}}}", .{ sticker, channel, reply_to }) catch "";
    return std.fmt.bufPrint(buf, "{{\"sticker_ids\":[\"{d}\"],\"message_reference\":{{\"guild_id\":\"{d}\",\"channel_id\":\"{d}\",\"message_id\":\"{d}\"}}}}", .{ sticker, guild, channel, reply_to }) catch "";
}

/// A figurinha de aceno dos pacotes padrão: a primeira chamada "wave" (ou que tem "wave"
/// no nome), senão um "hi"/"hello"/"hey". null = nenhuma (o botão não aparece).
pub fn figurinhaAceno(packs: []const @import("stickers.zig").Pack) ?Id {
    const prefere = [_][]const u8{ "wave", "hi", "hello", "hey", "oi" };
    for (prefere) |nome| for (packs) |p| for (p.stickers) |st| {
        if (std.ascii.eqlIgnoreCase(st.name, nome)) return st.id;
    };
    for (packs) |p| for (p.stickers) |st| if (std.ascii.findIgnoreCase(st.name, "wave") != null) return st.id;
    return null;
}

// --- Tirar reações (moderação) -------------------------------------------------------------

/// O caminho do DELETE: a reação de uma pessoa (com o tipo, se for super), todas as de
/// um emoji, ou todas as da mensagem.
pub fn caminhoTirarReacao(buf: []u8, channel: Id, id: Id, emoji: *const types.Reaction, user: Id, todas: bool) []const u8 {
    if (todas) return std.fmt.bufPrint(buf, "/channels/{d}/messages/{d}/reactions", .{ channel, id }) catch "";
    var enc: [128]u8 = undefined;
    const key = j.reactionKey(&enc, emoji.text(), emoji.custom);
    if (user == 0) return std.fmt.bufPrint(buf, "/channels/{d}/messages/{d}/reactions/{s}", .{ channel, id, key }) catch "";
    if (emoji.burst > 0) return std.fmt.bufPrint(buf, "/channels/{d}/messages/{d}/reactions/{s}/1/{d}", .{ channel, id, key, user }) catch "";
    return std.fmt.bufPrint(buf, "/channels/{d}/messages/{d}/reactions/{s}/{d}", .{ channel, id, key, user }) catch "";
}

// --- De onde é um emoji --------------------------------------------------------------------

/// O servidor (ou o app) dono de um emoji (textos alocados; `deinit` solta).
pub const OrigemEmoji = struct {
    app: bool = false,
    guild: Id = 0,
    nome: []const u8 = "",
    icon: []const u8 = "",
    /// Público (DISCOVERABLE): dá para entrar sem convite.
    publico: bool = false,
    membros: u32 = 0,
    online: u32 = 0,

    pub fn deinit(o: OrigemEmoji, gpa: std.mem.Allocator) void {
        if (o.nome.len > 0) gpa.free(o.nome);
        if (o.icon.len > 0) gpa.free(o.icon);
    }
};

/// A resposta do GET /emojis/{id}/source (null = não diz de onde).
pub fn lerOrigem(gpa: std.mem.Allocator, v: Value) !?OrigemEmoji {
    const tipo = j.str(j.get(v, "type")) orelse return null;
    if (std.mem.eql(u8, tipo, "APPLICATION")) {
        const a = j.get(v, "application") orelse return null;
        const nome = j.str(j.get(a, "name")) orelse "";
        return .{ .app = true, .nome = if (nome.len > 0) try gpa.dupe(u8, nome[0..@min(nome.len, 100)]) else "" };
    }
    const g = j.get(v, "guild") orelse return null;
    if (g == .null) return null;
    var o: OrigemEmoji = .{
        .guild = j.id(j.get(g, "id")) orelse return null,
        .membros = @intCast(std.math.clamp(j.int(j.get(g, "approximate_member_count")) orelse 0, 0, std.math.maxInt(u32))),
        .online = @intCast(std.math.clamp(j.int(j.get(g, "approximate_presence_count")) orelse 0, 0, std.math.maxInt(u32))),
    };
    for (j.array(j.get(g, "features"))) |f| if (j.str(f)) |s| if (std.mem.eql(u8, s, "DISCOVERABLE")) {
        o.publico = true;
    };
    const nome = j.str(j.get(g, "name")) orelse "";
    if (nome.len > 0) o.nome = try gpa.dupe(u8, nome[0..@min(nome.len, 100)]);
    errdefer if (o.nome.len > 0) gpa.free(o.nome);
    if (j.str(j.get(g, "icon"))) |ic| if (ic.len > 0 and ic.len <= 64) {
        o.icon = try gpa.dupe(u8, ic);
    };
    return o;
}

// --- Pedidos de mensagem -------------------------------------------------------------------

/// Quantos pedidos o Discord recusa de uma vez.
pub const max_recusar = 50;

/// O corpo do batch-reject: `{"channel_ids":["…"]}`. Alocado com `gpa`.
pub fn corpoRecusar(gpa: std.mem.Allocator, ids: []const Id) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "{\"channel_ids\":[");
    for (ids, 0..) |id, i| {
        if (i > 0) try out.append(gpa, ',');
        try out.print(gpa, "\"{d}\"", .{id});
    }
    try out.appendSlice(gpa, "]}");
    return out.toOwnedSlice(gpa);
}

const tst = std.testing;

test "thread: silenciar, o nível e de volta dos bits" {
    var b: [48]u8 = undefined;
    try tst.expectEqualStrings("{\"muted\":true,\"mute_config\":{\"end_time\":null,\"selected_time_window\":-1}}", corpoThreadNotif(&b, true, null));
    try tst.expectEqualStrings("{\"muted\":false}", corpoThreadNotif(&b, false, null));
    try tst.expectEqualStrings("{\"flags\":2}", corpoThreadNotif(&b, null, .todas));
    try tst.expectEqualStrings("{\"flags\":4}", corpoThreadNotif(&b, null, .mencoes));
    try tst.expectEqualStrings("{\"flags\":8}", corpoThreadNotif(&b, null, .nada));
    // O bit de "já interagiu" (1) não diz o nível.
    try tst.expect(nivelDe(1) == null);
    try tst.expectEqual(NivelThread.mencoes, nivelDe(1 | 4).?);
    try tst.expectEqual(NivelThread.nada, nivelDe(8).?);
}

test "acenar: o corpo com e sem a mensagem de entrada, e qual figurinha" {
    var b: [256]u8 = undefined;
    try tst.expectEqualStrings("{\"sticker_ids\":[\"5\"]}", corpoAceno(&b, 5, 10, 0, 0));
    try tst.expectEqualStrings("{\"sticker_ids\":[\"5\"],\"message_reference\":{\"guild_id\":\"9\",\"channel_id\":\"10\",\"message_id\":\"77\"}}", corpoAceno(&b, 5, 10, 9, 77));
    const stickers = @import("stickers.zig");
    var l1 = [_]stickers.Sticker{ .{ .id = 1, .name = "Thanks" }, .{ .id = 2, .name = "Hi" }, .{ .id = 3, .name = "Wumpus Wave" } };
    var l2 = [_]stickers.Sticker{.{ .id = 4, .name = "WAVE" }};
    const p1 = [_]stickers.Pack{.{ .id = 1, .name = "a", .stickers = &l1 }};
    // "wave" exato vence; sem ele, o "hi"; sem os dois, o que tem "wave" no nome.
    const p2 = [_]stickers.Pack{ .{ .id = 1, .name = "a", .stickers = &l1 }, .{ .id = 2, .name = "b", .stickers = &l2 } };
    try tst.expectEqual(@as(?Id, 4), figurinhaAceno(&p2));
    try tst.expectEqual(@as(?Id, 2), figurinhaAceno(&p1));
    var l3 = [_]stickers.Sticker{ .{ .id = 1, .name = "Thanks" }, .{ .id = 3, .name = "Wumpus Wave" } };
    const p3 = [_]stickers.Pack{.{ .id = 1, .name = "a", .stickers = &l3 }};
    try tst.expectEqual(@as(?Id, 3), figurinhaAceno(&p3));
    try tst.expect(figurinhaAceno(&.{}) == null);
}

test "tirar reações: de uma pessoa, de um emoji e todas" {
    var b: [256]u8 = undefined;
    var r = types.Reaction.init("🔥");
    try tst.expectEqualStrings("/channels/1/messages/2/reactions/%F0%9F%94%A5/7", caminhoTirarReacao(&b, 1, 2, &r, 7, false));
    try tst.expectEqualStrings("/channels/1/messages/2/reactions/%F0%9F%94%A5", caminhoTirarReacao(&b, 1, 2, &r, 0, false));
    try tst.expectEqualStrings("/channels/1/messages/2/reactions", caminhoTirarReacao(&b, 1, 2, &r, 0, true));
    r.burst = 1;
    try tst.expectEqualStrings("/channels/1/messages/2/reactions/%F0%9F%94%A5/1/7", caminhoTirarReacao(&b, 1, 2, &r, 7, false));
    const cu = types.Reaction.initCustom("kek", 99, false);
    try tst.expectEqualStrings("/channels/1/messages/2/reactions/kek:99/7", caminhoTirarReacao(&b, 1, 2, &cu, 7, false));
}

test "origem do emoji: servidor público, privado e de um app" {
    const a = tst.allocator;
    const src =
        \\{"type":"GUILD","application":null,"guild":{"id":"55","name":"Zig Brasil","icon":"abc","features":["COMMUNITY","DISCOVERABLE"],
        \\ "approximate_member_count":1200,"approximate_presence_count":300,"emojis":[]}}
    ;
    const p = try std.json.parseFromSlice(Value, a, src, .{});
    defer p.deinit();
    const o = (try lerOrigem(a, p.value)).?;
    defer o.deinit(a);
    try tst.expectEqual(@as(Id, 55), o.guild);
    try tst.expectEqualStrings("Zig Brasil", o.nome);
    try tst.expectEqualStrings("abc", o.icon);
    try tst.expect(o.publico and !o.app);
    try tst.expectEqual(@as(u32, 1200), o.membros);
    const ap = try std.json.parseFromSlice(Value, a, "{\"type\":\"APPLICATION\",\"guild\":null,\"application\":{\"id\":\"1\",\"name\":\"Bot Legal\"}}", .{});
    defer ap.deinit();
    const oa = (try lerOrigem(a, ap.value)).?;
    defer oa.deinit(a);
    try tst.expect(oa.app);
    try tst.expectEqualStrings("Bot Legal", oa.nome);
    const nada = try std.json.parseFromSlice(Value, a, "{\"type\":\"GUILD\",\"guild\":null}", .{});
    defer nada.deinit();
    try tst.expect(try lerOrigem(a, nada.value) == null);
}

test "pedidos de mensagem: o corpo do limpar tudo" {
    const a = tst.allocator;
    const body = try corpoRecusar(a, &.{ 11, 22 });
    defer a.free(body);
    try tst.expectEqualStrings("{\"channel_ids\":[\"11\",\"22\"]}", body);
}

test "apelido de amigo: o corpo, tirar e o limite" {
    const a = tst.allocator;
    const b1 = try corpoApelido(a, "  Bia \"da\" Silva ");
    defer a.free(b1);
    try tst.expectEqualStrings("{\"nickname\":\"Bia \\\"da\\\" Silva\"}", b1);
    const b2 = try corpoApelido(a, "   ");
    defer a.free(b2);
    try tst.expectEqualStrings("{\"nickname\":null}", b2);
    // 32 caracteres (não bytes) passam; 33, não.
    try tst.expect(apelidoValido("ããããããããããããããããããããããããããããããããã"[0 .. 32 * 2]));
    try tst.expectError(error.TooLong, corpoApelido(a, "123456789012345678901234567890123"));
}

test "remover embeds: as flags de antes vão junto com a SUPPRESS_EMBEDS" {
    var buf: [48]u8 = undefined;
    try tst.expectEqualStrings("{\"flags\":4}", corpoSemCartoes(&buf, 0));
    // Publicada no canal de anúncios (1) e só quem usou vê (64): continuam.
    try tst.expectEqualStrings("{\"flags\":69}", corpoSemCartoes(&buf, 1 | 64));
    // Já sem cartões: o mesmo número.
    try tst.expectEqualStrings("{\"flags\":4}", corpoSemCartoes(&buf, 4));
}

test "remover embeds: quem pode e quando aparece" {
    try tst.expect(podeTirarCartoes(true, false, true, 0));
    try tst.expect(podeTirarCartoes(false, true, true, 0));
    // Dos outros sem gerenciar mensagens, sem cartão ou já tirados: não.
    try tst.expect(!podeTirarCartoes(false, false, true, 0));
    try tst.expect(!podeTirarCartoes(true, true, false, 0));
    try tst.expect(!podeTirarCartoes(true, false, true, flag_sem_cartoes | 1));
    var m: types.Message = .{ .id = 1, .channel = 2, .author = 3, .timestamp = 0, .content = "" };
    try tst.expect(!temCartoes(&m));
    const so_link = [_]types.Attachment{.{ .url = "u", .filename = "f", .embed = true }};
    m.attachments = &so_link;
    try tst.expect(temCartoes(&m));
}

test "remover anexo: o corpo leva só os que ficam" {
    const a = tst.allocator;
    const atts = [_]types.Attachment{
        .{ .url = "u1", .filename = "a.png", .id = 11 },
        .{ .url = "u2", .filename = "b.png", .id = 22 },
        // A imagem de um link e uma figurinha (sem ID) não são arquivos da mensagem.
        .{ .url = "u3", .filename = "c.gif", .embed = true },
        .{ .url = "u4", .filename = "fig" },
        .{ .url = "u5", .filename = "d.txt", .id = 33 },
    };
    const m: types.Message = .{ .id = 1, .channel = 2, .author = 3, .timestamp = 0, .content = "", .attachments = &atts };
    try tst.expectEqual(@as(usize, 3), arquivos(&m));
    const ficam = (try ficamSem(a, &m, 22)).?;
    defer a.free(ficam);
    try tst.expectEqualSlices(Id, &.{ 11, 33 }, ficam);
    const body = try corpoFicam(a, ficam);
    defer a.free(body);
    try tst.expectEqualStrings("{\"attachments\":[{\"id\":\"11\"},{\"id\":\"33\"}]}", body);
    // Um ID que não é da mensagem: nada sai.
    try tst.expect((try ficamSem(a, &m, 99)) == null);
    // O último arquivo de uma mensagem com texto: a lista vazia.
    const vazio = try corpoFicam(a, &.{});
    defer a.free(vazio);
    try tst.expectEqualStrings("{\"attachments\":[]}", vazio);
}

test "remover anexo: a mensagem não pode ficar vazia" {
    try tst.expect(podeTirarArquivo(true, 2, 0));
    try tst.expect(podeTirarArquivo(true, 1, 5));
    // O único arquivo, sem texto: é apagar a mensagem.
    try tst.expect(!podeTirarArquivo(true, 1, 0));
    // Dos outros, nunca (nem gerenciando mensagens).
    try tst.expect(!podeTirarArquivo(false, 2, 5));
    try tst.expect(!podeTirarArquivo(true, 0, 5));
}
