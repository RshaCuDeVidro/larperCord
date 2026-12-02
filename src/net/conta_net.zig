//! A conta no Discord de verdade (core/conta.zig): bloquear, ignorar, pedido
//! de amizade, notificações, status personalizado e perfil (com a foto, o banner,
//! a cor e o perfil de cada servidor), mais o que chega
//! pelo gateway sobre eles. Roda na thread da rede, chamado pelo gateway de
//! net/discord.zig (`g` é o `Gateway` de lá). Cada comando é um clique da
//! pessoa: um pedido só, sem repetir sozinho.
const std = @import("std");
const c = @import("c");
const types = @import("../core/types.zig");
const conta = @import("../core/conta.zig");
const conta_json = @import("conta_json.zig");
const image_uri = @import("../core/image_uri.zig");
const temporarios = @import("../platform/temporarios.zig");
const status_proto = @import("status_proto.zig");
const ausente = @import("../core/ausente.zig");
const j = @import("jsonx.zig");
const i18n = @import("../ui/i18n.zig");
const nowMs = @import("fake_gateway.zig").nowMs;
const Value = std.json.Value;
const Id = types.Id;

const alloc = std.heap.c_allocator;

/// O que o gateway guarda da conta (o status personalizado vai no op 3).
pub const NetState = struct {
    /// Textos alocados com o c_allocator.
    custom: conta.CustomStatus = .{},
    /// Até quando vale o status escolhido (ms desde 1970; 0 = até mudar).
    status_expires_ms: i64 = 0,
    /// Sem mexer ou na bandeja (core/ausente.zig): vai no op 3 e no IDENTIFY.
    away: ausente.Away = .{},

    pub fn setCustom(s: *NetState, cs: conta.CustomStatus) void {
        const copy = cs.dupe(alloc) catch return;
        s.custom.deinit(alloc);
        s.custom = copy;
    }

    pub fn deinit(s: *NetState) void {
        s.custom.deinit(alloc);
        s.custom = .{};
    }
};

fn emit(g: anytype, e: conta.Event) void {
    g.emit(.{ .conta = e });
}

/// Manda o status personalizado para quem estiver vendo.
fn emitCustom(g: anytype) void {
    const copy = g.conta.custom.dupe(alloc) catch return;
    emit(g, .{ .custom_status = copy });
}

/// Pede o op 3: entra na fila do teto de envio do gateway (net/gw_budget.zig;
/// pedidos seguidos viram um só) e sai montado por `writePresence` quando
/// tiver vez, com o status, o status personalizado e a atividade do Rich
/// Presence daquele momento.
pub fn sendPresence(g: anytype) void {
    g.queueOp(.presence);
}

/// O op 3 inteiro do gateway de verdade (`g.presence`: net/rpc_proto.zig). false = não
/// saiu inteiro (volta para a fila do teto de envio).
pub fn writePresence(g: anytype, status: types.Status) bool {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(alloc);
    writeOp3(&out, status, g.conta.away, g.conta.custom, g.presence.activityList()) catch return true;
    return g.writeWs(out.items);
}

/// O op 3: o status escolhido (ou "ausente" sem ninguém mexer: core/ausente.zig)
/// mais o status personalizado (tipo 4), se vale agora, e as atividades do Rich
/// Presence, do jogo aberto e do Spotify (`rich`, já em JSON e separadas por
/// vírgula: net/rpc_proto.zig `Presence.activityList`), se houver, com `afk` e
/// `since` (o celular recebe as notificações). Único lugar que monta a lista de
/// atividades da presença (a demonstração usa o mesmo).
pub fn writeOp3(out: *std.ArrayList(u8), status: types.Status, away: ausente.Away, custom: conta.CustomStatus, rich: ?[]const u8) !void {
    try out.print(alloc, "{{\"op\":3,\"d\":{{\"status\":\"{s}\",\"since\":{d},\"activities\":", .{ status_proto.statusName(ausente.shown(status, away)), away.since() });
    try conta.writeActivitiesWith(out, alloc, custom, nowMs(), rich);
    try out.print(alloc, ",\"afk\":{s}}}}}", .{if (away.afk) "true" else "false"});
}

/// O fim da presença do IDENTIFY: o mesmo status, `afk` e `since` do op 3.
pub fn writeIdentifyStatus(out: *std.ArrayList(u8), status: types.Status, away: ausente.Away) !void {
    try out.print(alloc, ",\"status\":\"{s}\",\"afk\":{s},\"since\":{d}", .{ status_proto.statusName(ausente.shown(status, away)), if (away.afk) "true" else "false", away.since() });
}

/// O status que vai agora (o escolhido, ou "ausente" sem ninguém mexer): o da
/// nossa linha na interface também.
pub fn shownStatus(g: anytype) types.Status {
    return ausente.shown(g.status, g.conta.away);
}

/// Sem mexer ou na bandeja mudou (app_ausente.zig): vale já para o próximo
/// IDENTIFY; com a conexão de pé, o op 3 sai pela fila do teto. A nossa linha
/// muda junto quando o status que aparece muda.
pub fn setAway(g: anytype, a: ausente.Away) void {
    if (g.conta.away.eql(a)) return;
    const before = shownStatus(g);
    g.conta.away = a;
    if (g.ws_ready) sendPresence(g);
    const now_status = shownStatus(g);
    if (now_status != before) g.emit(g.presence.meEvent(alloc, g.me, now_status));
}

/// `"activities":[…]` do IDENTIFY: a mesma lista do op 3.
pub fn writeActivities(g: anytype, out: *std.ArrayList(u8)) !void {
    try out.appendSlice(alloc, "\"activities\":");
    try conta.writeActivitiesWith(out, alloc, g.conta.custom, nowMs(), g.presence.activityList());
}

/// O status personalizado venceu: some da presença; o prazo do status
/// passou: a interface volta a online pelo caminho de sempre (grava na conta
/// e manda o op 3). Chamado no heartbeat, que já acorda sozinho; nenhum
/// relógio a mais.
pub fn tick(g: anytype) void {
    const now = nowMs();
    const se = g.conta.status_expires_ms;
    if (se != 0 and se <= now) {
        g.conta.status_expires_ms = 0;
        emit(g, .status_expired);
    }
    const cs = g.conta.custom;
    if (cs.empty() or cs.expires_ms == 0 or cs.expires_ms > now) return;
    g.conta.deinit();
    if (g.ws_ready) sendPresence(g);
    emitCustom(g);
}

/// O que o READY traz da conta. Chamado antes do `status = ready`: a presença
/// pedida aqui espera na fila e sai assim que o gateway aceitar.
pub fn onReady(g: anytype, d: Value) void {
    if (j.get(d, "user_guild_settings")) |ugs| {
        if (conta_json.list(alloc, ugs)) |l| emit(g, .{ .guild_settings = l }) else |_| {}
    }
    if (conta_json.ignoredIds(alloc, j.array(j.get(d, "relationships")))) |ids| emit(g, .{ .ignored_list = ids }) else |_| {}
    if (j.str(j.get(d, "user_settings_proto"))) |b64| {
        if (customFrom(b64)) |got| {
            defer if (got) |x| x.deinit(alloc);
            g.conta.setCustom(got orelse .{});
            emitCustom(g);
            // A sessão nova abriu sem atividades: o status personalizado volta.
            if (g.conta.custom.active(nowMs())) sendPresence(g);
        } else |_| {}
        if (status_proto.decodeBase64(alloc, b64)) |bytes| {
            defer alloc.free(bytes);
            if (storedStatus(bytes)) |ss| onStoredStatus(g, ss);
        } else |_| {}
        // Guardado com o prazo já vencido: volta a online agora.
        tick(g);
    }
}

/// O status guardado na conta, se as configurações trazem um que o app conhece.
pub fn storedStatus(bytes: []const u8) ?status_proto.Stored {
    const ss = (status_proto.readStatus(bytes) catch return null) orelse return null;
    return if (ss.status != null) ss else null;
}

/// O status guardado na conta (READY ou outro aparelho) é o que vale: não o
/// do IDENTIFY nem o último escolhido aqui. A interface fica sabendo e a
/// presença desta sessão vai junto.
fn onStoredStatus(g: anytype, ss: status_proto.Stored) void {
    const st = ss.status orelse return;
    // Online não tem prazo (um que tenha não faz voltar a online de novo).
    const until = if (st == .online) 0 else ss.expires_ms;
    if (st == g.status and until == g.conta.status_expires_ms) return;
    const changed = st != g.status;
    g.status = st;
    g.conta.status_expires_ms = until;
    emit(g, .{ .status = .{ .status = st, .expires_ms = until } });
    if (changed) sendPresence(g);
}

/// O status personalizado do protobuf, duplicado com o c_allocator.
fn customFrom(b64: []const u8) !?conta.CustomStatus {
    const bytes = try status_proto.decodeBase64(alloc, b64);
    defer alloc.free(bytes);
    const cs = try status_proto.read(bytes) orelse return null;
    // As fatias apontam para `bytes`, que vai embora aqui.
    return try cs.dupe(alloc);
}

/// RELATIONSHIP_ADD/UPDATE/REMOVE: o `user_ignored` (ignorar pela conta).
pub fn onRelationship(g: anytype, d: Value, removed: bool) void {
    const uid = j.id(j.get(d, "id")) orelse j.id(j.get(d, "user_id")) orelse return;
    const ig = conta_json.ignored(d) orelse (if (removed) false else return);
    emit(g, .{ .ignored = .{ .user = uid, .on = ig } });
}

pub fn onGuildSettingsUpdate(g: anytype, d: Value) void {
    const gs = (conta_json.one(alloc, d) catch return) orelse return;
    emit(g, .{ .guild_settings_one = gs });
}

/// USER_SETTINGS_PROTO_UPDATE (tipo 1): o status ou o status personalizado
/// mudou em outro aparelho? Parcial sem o campo 11 = não mexeu neles.
pub fn onProtoUpdate(g: anytype, b64: []const u8, partial: bool) void {
    const bytes = status_proto.decodeBase64(alloc, b64) catch return;
    defer alloc.free(bytes);
    if (storedStatus(bytes)) |ss| onStoredStatus(g, ss);
    const has_status = blk: {
        const only = status_proto.statusOnly(alloc, bytes) catch return;
        defer alloc.free(only);
        break :blk only.len > 0;
    };
    if (partial and !has_status) return;
    const cs = (status_proto.read(bytes) catch return) orelse conta.CustomStatus{};
    const same = std.mem.eql(u8, cs.text, g.conta.custom.text) and std.mem.eql(u8, cs.emoji_name, g.conta.custom.emoji_name) and
        cs.emoji_id == g.conta.custom.emoji_id and cs.expires_ms == g.conta.custom.expires_ms;
    if (same) return;
    g.conta.setCustom(cs);
    emitCustom(g);
    if (g.ws_ready) sendPresence(g);
}

/// O próximo pedido leva o `X-Context-Properties` de `o`: de onde foi o
/// clique, como o cliente oficial manda em todo PUT/DELETE de
/// /users/@me/relationships. O pedido de amizade pelo nome de usuário (POST)
/// usa `.add_friend`.
pub fn context(g: anytype, o: conta.Origin) void {
    g.context_props = o.header();
}

fn userPath(buf: []u8, comptime fmt: []const u8, id: Id) ?[]const u8 {
    return std.fmt.bufPrint(buf, fmt, .{id}) catch null;
}

/// Executa um comando da conta (o gateway libera o comando depois).
pub fn execute(g: anytype, cmd: conta.Cmd) void {
    var pb: [160]u8 = undefined;
    switch (cmd) {
        .block => |b| {
            const uid = b.user;
            const path = userPath(&pb, "/users/@me/relationships/{d}", uid) orelse return;
            context(g, b.from);
            var resp = g.request("PUT", path, conta.block_body) orelse return;
            defer resp.body.deinit(alloc);
            if (resp.status >= 300) return g.noticeHttp(i18n.tr("não deu para bloquear", "couldn't block"), &resp);
            // O RELATIONSHIP_ADD também vem; já mostra.
            g.emit(.{ .relationship = .{ .user = uid, .kind = .blocked } });
        },
        .ignore => |ig| {
            const path = userPath(&pb, "/users/@me/relationships/{d}/ignore", ig.user) orelse return;
            var resp = g.request(if (ig.on) "PUT" else "DELETE", path, null) orelse return;
            defer resp.body.deinit(alloc);
            if (resp.status >= 300) return g.noticeHttp(if (ig.on) i18n.tr("não deu para ignorar", "couldn't ignore") else i18n.tr("não deu para deixar de ignorar", "couldn't unignore"), &resp);
            emit(g, .{ .ignored = .{ .user = ig.user, .on = ig.on } });
        },
        .friend_request => |fr| friendRequest(g, fr.user, fr.from, null),
        .friend_by_name => |body| friendByName(g, body, null),
        .guild_settings => |gs| {
            const path = (if (gs.guild == 0)
                std.fmt.bufPrint(&pb, "/users/@me/guilds/@me/settings", .{})
            else
                std.fmt.bufPrint(&pb, "/users/@me/guilds/{d}/settings", .{gs.guild})) catch return;
            var resp = g.request("PATCH", path, gs.body) orelse return;
            defer resp.body.deinit(alloc);
            if (resp.status >= 300) return g.noticeHttp(i18n.tr("não deu para mudar as notificações", "couldn't change notifications"), &resp);
            // A resposta são as configurações inteiras do servidor.
            var arena = std.heap.ArenaAllocator.init(alloc);
            defer arena.deinit();
            const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return;
            onGuildSettingsUpdate(g, v);
        },
        .custom_status => |cs| customStatus(g, cs),
        .profile => |p| {
            var ok = true;
            if (p.user_body) |b| {
                var resp = g.request("PATCH", "/users/@me", b) orelse return emit(g, .{ .profile_saved = false });
                defer resp.body.deinit(alloc);
                if (resp.status >= 300) {
                    ok = false;
                    g.noticeHttp(i18n.tr("não deu para mudar o nome", "couldn't change the name"), &resp);
                }
            }
            if (p.profile_body) |b| {
                var resp = g.request("PATCH", "/users/@me/profile", b) orelse return emit(g, .{ .profile_saved = false });
                defer resp.body.deinit(alloc);
                if (resp.status >= 300) {
                    ok = false;
                    g.noticeHttp(i18n.tr("não deu para salvar o perfil", "couldn't save the profile"), &resp);
                }
            }
            emit(g, .{ .profile_saved = ok });
        },
        .image => |im| image(g, im.img, im.path),
        .accent => |body| {
            var resp = g.request("PATCH", "/users/@me/profile", body) orelse return emit(g, .{ .accent_saved = .{ .ok = false } });
            defer resp.body.deinit(alloc);
            if (resp.status >= 300) return emit(g, .{ .accent_saved = refused(g, i18n.tr("não deu para mudar a cor do banner", "couldn't change the banner color"), &resp, "accent_color") });
            emit(g, .{ .accent_saved = .{ .ok = true } });
        },
        .member => |m| member(g, m.guild, m.body),
        .enfeite => |e| enfeite(g, e.what, e.guild, e.body),
    }
}

/// Um enfeite num PATCH (core/conta.zig `enfeitePath`). A resposta do da conta é o
/// usuário inteiro: o estilo, a decoração e a plaquinha novos já valem, sem esperar o
/// USER_UPDATE; a do servidor é o membro.
fn enfeite(g: anytype, what: conta.Enfeite, guild: Id, body: []const u8) void {
    var pb: [64]u8 = undefined;
    const path = conta.enfeitePath(what, guild, &pb) catch return emit(g, .{ .enfeite_saved = .{ .what = what, .guild = guild, .r = .{ .ok = false } } });
    var resp = g.request("PATCH", path, body) orelse return emit(g, .{ .enfeite_saved = .{ .what = what, .guild = guild, .r = .{ .ok = false } } });
    defer resp.body.deinit(alloc);
    if (resp.status >= 300) {
        const msg, const field = switch (what) {
            .tema => .{ i18n.tr("não deu para mudar as cores do perfil", "couldn't change the profile colors"), "theme_colors" },
            .estilo => .{ i18n.tr("não deu para mudar o estilo do nome", "couldn't change the name style"), "display_name_colors" },
            .decoracao => .{ i18n.tr("não deu para trocar a decoração", "couldn't change the decoration"), "avatar_decoration_sku_id" },
            .plaquinha => .{ i18n.tr("não deu para trocar a plaquinha", "couldn't change the nameplate"), "nameplate_sku_id" },
            .efeito => .{ i18n.tr("não deu para trocar o efeito do perfil", "couldn't change the profile effect"), "profile_effect_id" },
        };
        return emit(g, .{ .enfeite_saved = .{ .what = what, .guild = guild, .r = refused(g, msg, &resp, field) } });
    }
    if (what != .tema and what != .efeito) {
        if (guild != 0) faceFrom(g, guild, resp.body.items) else userFrom(g, resp.body.items);
    }
    emit(g, .{ .enfeite_saved = .{ .what = what, .guild = guild, .r = .{ .ok = true } } });
}

/// O nosso usuário que a resposta trouxe, para o Store.
fn userFrom(g: anytype, body: []const u8) void {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), body, .{}) catch return;
    if (v != .object) return;
    g.upsert(v);
}

/// Foto ou banner, da conta ou de um servidor: o arquivo vira `data:` URI (ou `null`,
/// para tirar) e vai num PATCH. A tela muda quando o USER_UPDATE (ou o
/// GUILD_MEMBER_UPDATE) chega, como em outro cliente. O PNG do recorte (um temporário
/// nosso) é apagado depois de lido, como os anexos.
fn image(g: anytype, img: conta.Imagem, file: ?[:0]const u8) void {
    const body = imageBody(img, file) catch {
        g.notice("não consegui ler a imagem", "couldn't read the image", .{});
        return emit(g, .{ .image_saved = .{ .img = img, .r = .{ .ok = false } } });
    };
    defer alloc.free(body);
    var pb: [64]u8 = undefined;
    const path = img.path(&pb) catch return emit(g, .{ .image_saved = .{ .img = img, .r = .{ .ok = false } } });
    var resp = g.request("PATCH", path, body) orelse return emit(g, .{ .image_saved = .{ .img = img, .r = .{ .ok = false } } });
    defer resp.body.deinit(alloc);
    if (resp.status >= 300) {
        const what = switch (img.kind) {
            .avatar => i18n.tr("não deu para trocar a foto", "couldn't change the avatar"),
            .banner => i18n.tr("não deu para trocar o banner", "couldn't change the banner"),
        };
        return emit(g, .{ .image_saved = .{ .img = img, .r = refused(g, what, &resp, img.field()) } });
    }
    // A do servidor já vale pela resposta (o membro inteiro), sem esperar o gateway.
    if (img.guild != 0) faceFrom(g, img.guild, resp.body.items);
    emit(g, .{ .image_saved = .{ .img = img, .r = .{ .ok = true } } });
}

/// O arquivo -> `data:` URI -> o corpo do PATCH (sem arquivo: tirar).
fn imageBody(img: conta.Imagem, file: ?[:0]const u8) ![]u8 {
    const path = file orelse return conta.imageBody(alloc, img, null);
    defer if (types.isPrivateFile(path)) temporarios.apagar(path);
    const mime = image_uri.mimeOf(path) orelse return error.BadImage;
    var size: usize = 0;
    const data = c.SDL_LoadFile(path.ptr, &size) orelse return error.ReadFailed;
    defer c.SDL_free(data);
    if (size == 0 or size > image_uri.max_bytes) return error.BadImage;
    const uri = try image_uri.encode(alloc, mime, @as([*]const u8, @ptrCast(data))[0..size]);
    defer alloc.free(uri);
    return conta.imageBody(alloc, img, uri);
}

/// "Editar perfil do servidor": apelido, pronomes e bio num PATCH. A resposta é o membro
/// inteiro: o apelido novo já aparece nos nomes.
fn member(g: anytype, guild: Id, body: []const u8) void {
    var pb: [64]u8 = undefined;
    const path = (conta.Imagem{ .kind = .avatar, .guild = guild }).path(&pb) catch return emit(g, .{ .member_saved = .{ .guild = guild, .r = .{ .ok = false } } });
    var resp = g.request("PATCH", path, body) orelse return emit(g, .{ .member_saved = .{ .guild = guild, .r = .{ .ok = false } } });
    defer resp.body.deinit(alloc);
    if (resp.status >= 300) return emit(g, .{ .member_saved = .{ .guild = guild, .r = refused(g, i18n.tr("não deu para salvar o perfil do servidor", "couldn't save the server profile"), &resp, "") } });
    faceFrom(g, guild, resp.body.items);
    emit(g, .{ .member_saved = .{ .guild = guild, .r = .{ .ok = true } } });
}

/// O apelido e a foto do membro que a resposta trouxe, para o Store.
fn faceFrom(g: anytype, guild: Id, body: []const u8) void {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), body, .{}) catch return;
    if (v != .object) return;
    g.memberFace(guild, g.me, v);
}

/// Recusado: o aviso com o motivo do Discord (o erro do campo, que diz quando falta o
/// Nitro) e o mesmo motivo para a tela mostrar ao lado do botão.
fn refused(g: anytype, what: []const u8, resp: anytype, field: []const u8) conta.Saved {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const why = conta_json.refusal(arena.allocator(), resp.body.items, field) orelse {
        g.notice("{s} (HTTP {d})", "{s} (HTTP {d})", .{ what, resp.status });
        return .{ .ok = false, .why = std.fmt.allocPrint(alloc, "HTTP {d}", .{resp.status}) catch "" };
    };
    g.notice("{s}: {s}", "{s}: {s}", .{ what, why });
    return .{ .ok = false, .why = alloc.dupe(u8, why) catch "" };
}

/// PUT /users/@me/relationships/{id}. `captcha_hs`: a repetição depois do captcha
/// (core/captcha.zig); na primeira vez, um captcha abre a janelinha e o erro só aparece
/// se a pessoa desistir.
pub fn friendRequest(g: anytype, uid: Id, from: conta.Origin, captcha_hs: ?[]const ?[:0]const u8) void {
    var pb: [160]u8 = undefined;
    const path = userPath(&pb, "/users/@me/relationships/{d}", uid) orelse return;
    // Um pedido só: nem o rate limit faz repetir sozinho.
    g.no_retry = true;
    defer g.no_retry = false;
    context(g, from);
    g.captcha_proprio = true;
    g.captcha_linhas = captcha_hs;
    var resp = g.request("PUT", path, conta.friend_body) orelse return emit(g, .{ .friend_request = .{ .user = uid, .status = .failed } });
    defer resp.body.deinit(alloc);
    if (g.takeDesafio()) |d| {
        if (captcha_hs == null) return g.emit(.{ .captcha = .{ .alvo = .{ .amizade = .{ .user = uid, .from = from } }, .desafio = d } });
        d.deinit(alloc);
    }
    const status: conta.FriendStatus = if (resp.status < 300) .sent else if (resp.status == 429) .rate_limited else if (hasCaptcha(resp.body.items)) .captcha else .failed;
    if (status == .failed) g.noticeHttp(i18n.tr("pedido de amizade recusado", "friend request refused"), &resp);
    emit(g, .{ .friend_request = .{ .user = uid, .status = status } });
}

/// POST do pedido de amizade pelo nome (`body`: o de `friendNameBody`), como o de cima.
pub fn friendByName(g: anytype, body: []const u8, captcha_hs: ?[]const ?[:0]const u8) void {
    g.no_retry = true;
    defer g.no_retry = false;
    context(g, .add_friend);
    g.captcha_proprio = true;
    g.captcha_linhas = captcha_hs;
    var resp = g.request("POST", conta.friend_name_path, body) orelse return emit(g, .{ .friend_by_name = .failed });
    defer resp.body.deinit(alloc);
    if (g.takeDesafio()) |d| {
        if (captcha_hs == null) {
            const copia = alloc.dupe(u8, body) catch {
                d.deinit(alloc);
                return emit(g, .{ .friend_by_name = .captcha });
            };
            return g.emit(.{ .captcha = .{ .alvo = .{ .amizade_nome = copia }, .desafio = d } });
        }
        d.deinit(alloc);
    }
    const status = conta.nameStatus(resp.status, errorCode(resp.body.items), hasCaptcha(resp.body.items));
    // O que a página não sabe explicar vai para o aviso, com o motivo do Discord.
    if (status == .failed) g.noticeHttp(i18n.tr("pedido de amizade recusado", "friend request refused"), &resp);
    emit(g, .{ .friend_by_name = status });
}

/// O `code` de um erro da API (null = não veio).
pub fn errorCode(body: []const u8) ?i64 {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), body, .{}) catch return null;
    return j.int(j.get(v, "code"));
}

/// O Discord pediu captcha (e a janelinha não resolveu: fica o erro).
pub fn hasCaptcha(body: []const u8) bool {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), body, .{}) catch return false;
    return j.get(v, "captcha_key") != null;
}

/// As configurações atuais (tipo 1), em base64 e copiadas para `ar`. null:
/// não deu (o motivo vai num aviso, se não for `quiet`).
fn readSettings(g: anytype, ar: std.mem.Allocator, quiet: bool) ?[]const u8 {
    var resp = g.request("GET", "/users/@me/settings-proto/1", null) orelse return null;
    defer resp.body.deinit(alloc);
    if (resp.status != 200) {
        if (!quiet) g.noticeHttp(i18n.tr("não deu para ler as configurações", "couldn't read the settings"), &resp);
        return null;
    }
    const v = std.json.parseFromSliceLeaky(Value, ar, resp.body.items, .{}) catch return null;
    const b64 = j.str(j.get(v, "settings")) orelse return null;
    // A cópia das configurações que as pastas usam (net/pastas_net.zig) fica em dia.
    g.settings1.remember(b64);
    // O texto pode apontar para a resposta, que vai embora aqui.
    return ar.dupe(u8, b64) catch null;
}

/// Grava o corpo de `status_proto` (só o campo 11 e a versão). false: não
/// gravou (o motivo vai num aviso, se não for `quiet`; `what` diz o quê).
fn writeSettings(g: anytype, ar: std.mem.Allocator, body: []const u8, what: []const u8, quiet: bool) bool {
    var presp = g.request("PATCH", "/users/@me/settings-proto/1", body) orelse return false;
    defer presp.body.deinit(alloc);
    if (presp.status >= 300) {
        if (!quiet) g.noticeHttp(what, &presp);
        return false;
    }
    const pv = std.json.parseFromSliceLeaky(Value, ar, presp.body.items, .{}) catch Value{ .null = {} };
    // A resposta traz as configurações como estão: a cópia das pastas fica em dia.
    if (j.str(j.get(pv, "settings"))) |st| g.settings1.remember(st);
    if (j.get(pv, "out_of_date")) |o| if (o == .bool and o.bool) {
        if (!quiet) g.notice("as configurações mudaram em outro aparelho: tente de novo", "the settings changed on another device: try again", .{});
        return false;
    };
    return true;
}

/// Lê as configurações atuais, troca só o status personalizado e grava.
fn customStatus(g: anytype, cs: conta.CustomStatus) void {
    const failed = conta.Event.custom_status_failed;
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const ar = arena.allocator();
    const b64 = readSettings(g, ar, false) orelse return emit(g, failed);
    const body = status_proto.patchBody(ar, b64, cs, nowMs()) catch {
        // Não deu para ler tudo: não grava nada.
        g.notice("as configurações vieram num formato que o app não entende: nada foi mudado", "the settings came in a format the app doesn't understand: nothing was changed", .{});
        return emit(g, failed);
    };
    if (!writeSettings(g, ar, body, i18n.tr("não deu para salvar o status", "couldn't save the status"), false)) return emit(g, failed);
    g.conta.setCustom(cs);
    emitCustom(g);
    if (g.ws_ready) sendPresence(g);
}

/// Grava o status da conta nas configurações, como o cliente oficial: o
/// guardado lá vence o op 3 (só o op 3, sair do invisível não pegava).
/// `quiet`: a volta sozinha a online quando o prazo passa (outro aparelho
/// pode ter gravado antes; sem aviso).
pub fn saveStatus(g: anytype, status: types.Status, expires_ms: i64, quiet: bool) void {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const ar = arena.allocator();
    const b64 = readSettings(g, ar, quiet) orelse return;
    const body = status_proto.statusPatchBody(ar, b64, status, expires_ms, nowMs()) catch {
        // Não deu para ler tudo: não grava nada (o op 3 ainda vale nesta sessão).
        if (!quiet) g.notice("as configurações vieram num formato que o app não entende: o status vale só nesta sessão", "the settings came in a format the app doesn't understand: the status only applies to this session", .{});
        return;
    };
    _ = writeSettings(g, ar, body, i18n.tr("não deu para salvar o status na conta", "couldn't save the status to the account"), quiet);
}
