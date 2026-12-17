//! O JSON do Discord para as páginas de administração do servidor que vieram depois
//! das de cargos e canais: o servidor inteiro do GET /guilds/{id} (core/servidor_geral.zig),
//! o widget, o link personalizado, os modelos, a busca de membros e a poda
//! (core/membros_admin.zig), a tela de boas-vindas, a triagem de regras e as boas-vindas
//! com perguntas (core/comunidade.zig) e os sons do servidor (core/sons_servidor.zig).
//! Separado da rede para testar sem ela.
const std = @import("std");
const types = @import("../core/types.zig");
const geral = @import("../core/servidor_geral.zig");
const membros_admin = @import("../core/membros_admin.zig");
const com = @import("../core/comunidade.zig");
const sons = @import("../core/sons_servidor.zig");
const InviteCode = @import("../core/links.zig").InviteCode;
const j = @import("jsonx.zig");
const Value = std.json.Value;
const Id = types.Id;

fn boolOf(v: ?Value) bool {
    const x = v orelse return false;
    return x == .bool and x.bool;
}

fn u8Of(v: ?Value, max: u8) u8 {
    return @intCast(std.math.clamp(j.int(v) orelse 0, 0, max));
}

fn quando(v: ?Value) i64 {
    const s = j.str(v) orelse return 0;
    return j.isoTime(s);
}

/// GET /guilds/{id}: o que as abas Visão geral, Segurança e Comunidade mostram.
pub fn config(v: Value) geral.Config {
    var c: geral.Config = .{
        .guild = j.id(j.get(v, "id")) orelse 0,
        .dono = j.id(j.get(v, "owner_id")) orelse 0,
        .verificacao = u8Of(j.get(v, "verification_level"), 4),
        .filtro = u8Of(j.get(v, "explicit_content_filter"), 2),
        .mfa = u8Of(j.get(v, "mfa_level"), 1),
        .notificacoes = u8Of(j.get(v, "default_message_notifications"), 1),
        .sistema = j.id(j.get(v, "system_channel_id")) orelse 0,
        .sistema_flags = @intCast(std.math.clamp(j.int(j.get(v, "system_channel_flags")) orelse 0, 0, std.math.maxInt(u32))),
        .afk = j.id(j.get(v, "afk_channel_id")) orelse 0,
        .afk_s = @intCast(std.math.clamp(j.int(j.get(v, "afk_timeout")) orelse 300, 0, 86_400)),
        .barra_impulso = boolOf(j.get(v, "premium_progress_bar_enabled")),
        .regras = j.id(j.get(v, "rules_channel_id")) orelse 0,
        .novidades = j.id(j.get(v, "public_updates_channel_id")) orelse 0,
        .alertas = j.id(j.get(v, "safety_alerts_channel_id")) orelse 0,
        .nivel = u8Of(j.get(v, "premium_tier"), 3),
    };
    for (j.array(j.get(v, "features"))) |f| if (j.str(f)) |s| if (geral.Recurso.de(s)) |r| c.recursos.insert(r);
    if (j.str(j.get(v, "vanity_url_code"))) |s| c.vanity = InviteCode.init(s);
    if (j.get(v, "incidents_data")) |inc| if (inc == .object) {
        c.convites_ate_s = quando(j.get(inc, "invites_disabled_until"));
        c.dms_ate_s = quando(j.get(inc, "dms_disabled_until"));
        c.raid_s = quando(j.get(inc, "raid_detected_at"));
        c.spam_dm_s = quando(j.get(inc, "dm_spam_detected_at"));
    };
    return c;
}

/// Os `features` como vieram (para o PATCH que liga ou desliga um, a lista inteira volta).
pub fn recursos(a: std.mem.Allocator, v: Value) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (j.array(j.get(v, "features"))[0..@min(j.array(j.get(v, "features")).len, 200)]) |f| if (j.str(f)) |s| try out.append(a, s);
    return out.toOwnedSlice(a);
}

/// GET /guilds/{id}/widget.
pub fn widget(v: Value) struct { on: bool, canal: Id } {
    return .{ .on = boolOf(j.get(v, "enabled")), .canal = j.id(j.get(v, "channel_id")) orelse 0 };
}

/// GET e PATCH /guilds/{id}/vanity-url.
pub fn vanity(v: Value) struct { code: InviteCode, usos: u32 } {
    return .{ .code = InviteCode.init(j.str(j.get(v, "code")) orelse ""), .usos = @intCast(std.math.clamp(j.int(j.get(v, "uses")) orelse 0, 0, std.math.maxInt(u32))) };
}

/// GET /guilds/{id}/templates.
pub fn modelos(gpa: std.mem.Allocator, v: Value) ![]geral.Modelo {
    const src = j.array(v);
    var out: std.ArrayList(geral.Modelo) = .empty;
    errdefer {
        for (out.items) |m| m.deinit(gpa);
        out.deinit(gpa);
    }
    for (src[0..@min(src.len, 8)]) |mv| {
        const code = j.str(j.get(mv, "code")) orelse continue;
        if (code.len == 0 or code.len > 31) continue;
        var m: geral.Modelo = .{
            .code = InviteCode.init(code),
            .usos = @intCast(std.math.clamp(j.int(j.get(mv, "usage_count")) orelse 0, 0, std.math.maxInt(u32))),
            .criador = j.id(j.get(mv, "creator_id")) orelse 0,
            .atualizado_s = quando(j.get(mv, "updated_at")),
            .desatualizado = boolOf(j.get(mv, "is_dirty")),
        };
        errdefer m.deinit(gpa);
        m.nome = try gpa.dupe(u8, j.str(j.get(mv, "name")) orelse "");
        const dsc = j.str(j.get(mv, "description")) orelse "";
        if (dsc.len > 0) m.descricao = try gpa.dupe(u8, dsc);
        try out.append(gpa, m);
    }
    return out.toOwnedSlice(gpa);
}

// --- Membros -----------------------------------------------------------------------------

pub const Pagina = struct { list: []membros_admin.Membro, veio: usize, total: u32 };

/// A resposta do POST /guilds/{id}/members-search (`members`: membro com extras).
pub fn membros(gpa: std.mem.Allocator, v: Value) !Pagina {
    const src = j.array(j.get(v, "members"));
    var out: std.ArrayList(membros_admin.Membro) = .empty;
    errdefer {
        for (out.items) |m| m.deinit(gpa);
        out.deinit(gpa);
    }
    for (src[0..@min(src.len, 1000)]) |sv| {
        const mv = j.get(sv, "member") orelse continue;
        const u = j.get(mv, "user") orelse continue;
        const uid = j.id(j.get(u, "id")) orelse continue;
        var m: membros_admin.Membro = .{
            .id = uid,
            .entrou_ms = quando(j.get(mv, "joined_at")) * 1000,
            .castigo_s = quando(j.get(mv, "communication_disabled_until")),
            .pendente = boolOf(j.get(mv, "pending")),
            .origem = u8Of(j.get(sv, "join_source_type"), 255),
        };
        errdefer m.deinit(gpa);
        if (j.str(j.get(mv, "nick"))) |n| if (n.len > 0) {
            m.apelido = try gpa.dupe(u8, n);
        };
        if (j.str(j.get(u, "username"))) |n| if (n.len > 0) {
            m.usuario = try gpa.dupe(u8, n);
        };
        const rl = j.array(j.get(mv, "roles"));
        var cargos: std.ArrayList(Id) = .empty;
        errdefer cargos.deinit(gpa);
        for (rl[0..@min(rl.len, 250)]) |rv| if (j.id(rv)) |rid| try cargos.append(gpa, rid);
        m.cargos = try cargos.toOwnedSlice(gpa);
        try out.append(gpa, m);
    }
    const total = j.int(j.get(v, "total_result_count")) orelse @as(i64, @intCast(out.items.len));
    return .{ .list = try out.toOwnedSlice(gpa), .veio = src.len, .total = @intCast(std.math.clamp(total, 0, std.math.maxInt(u32))) };
}

/// `pruned` do GET e do POST /guilds/{id}/prune (null = não veio a conta).
pub fn poda(v: Value) ?u32 {
    const n = j.int(j.get(v, "pruned")) orelse return null;
    return @intCast(std.math.clamp(n, 0, std.math.maxInt(u32)));
}

// --- Comunidade --------------------------------------------------------------------------

fn emojiDe(v: Value, nome_key: []const u8, id_key: []const u8) struct { nome: []const u8, id: Id } {
    return .{ .nome = j.str(j.get(v, nome_key)) orelse "", .id = j.id(j.get(v, id_key)) orelse 0 };
}

/// GET /guilds/{id}/welcome-screen (e o `welcome_screen` do servidor).
pub fn tela(v: Value) com.Tela {
    var out: com.Tela = .{ .ligada = boolOf(j.get(v, "enabled")) };
    com.copia(&out.descricao, j.str(j.get(v, "description")) orelse "");
    for (j.array(j.get(v, "welcome_channels"))) |cv| {
        if (out.n == com.max_canais_tela) break;
        const ch = j.id(j.get(cv, "channel_id")) orelse continue;
        var c: com.CanalTela = .{ .canal = ch };
        com.copia(&c.descricao, j.str(j.get(cv, "description")) orelse "");
        const e = emojiDe(cv, "emoji_name", "emoji_id");
        c.emoji_id = e.id;
        // O emoji do servidor tem nome também: o campo do emoji comum fica vazio.
        if (e.id == 0) com.copia(&c.emoji, e.nome);
        out.canais[out.n] = c;
        out.n += 1;
    }
    // `enabled` só vem no GET de quem gerencia; o recurso diz também.
    return out;
}

/// GET /guilds/{id}/member-verification: o campo das regras separado dos outros.
pub fn triagem(gpa: std.mem.Allocator, v: Value, ligada: bool) !com.Triagem {
    var f: com.Triagem = .{ .ligada = ligada };
    errdefer f.deinit(gpa);
    const dsc = j.str(j.get(v, "description")) orelse "";
    if (dsc.len > 0) f.descricao = try gpa.dupe(u8, dsc);
    var regras: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (regras.items) |r| gpa.free(r);
        regras.deinit(gpa);
    }
    var outros: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (outros.items) |r| gpa.free(r);
        outros.deinit(gpa);
    }
    var achou = false;
    for (j.array(j.get(v, "form_fields"))) |fv| {
        const tipo = j.str(j.get(fv, "field_type")) orelse "";
        if (!achou and std.mem.eql(u8, tipo, "TERMS")) {
            achou = true;
            const rot = j.str(j.get(fv, "label")) orelse "";
            if (rot.len > 0) f.rotulo = try gpa.dupe(u8, rot);
            const vl = j.array(j.get(fv, "values"));
            for (vl[0..@min(vl.len, com.max_regras)]) |rv| if (j.str(rv)) |s| try regras.append(gpa, try gpa.dupe(u8, s));
            continue;
        }
        // Os outros voltam como vieram (sem a resposta de alguém, que não vem aqui).
        try outros.append(gpa, try std.fmt.allocPrint(gpa, "{f}", .{std.json.fmt(fv, .{})}));
    }
    f.regras = try regras.toOwnedSlice(gpa);
    f.outros = try outros.toOwnedSlice(gpa);
    return f;
}

/// GET /guilds/{id}/onboarding, já no formulário do editor.
pub fn onboarding(gpa: std.mem.Allocator, v: Value) !com.Onboarding {
    var o: com.Onboarding = .{ .ligado = boolOf(j.get(v, "enabled")), .modo = u8Of(j.get(v, "mode"), 1) };
    errdefer o.deinit(gpa);
    const dl = j.array(j.get(v, "default_channel_ids"));
    for (dl[0..@min(dl.len, com.max_padrao)]) |dv| if (j.id(dv)) |id| try o.padrao.append(gpa, id);
    const pl = j.array(j.get(v, "prompts"));
    for (pl[0..@min(pl.len, com.max_perguntas)]) |pv| {
        const pid = j.id(j.get(pv, "id")) orelse continue;
        var p: com.Pergunta = .{
            .id = pid,
            .lista = (j.int(j.get(pv, "type")) orelse 0) == 1,
            .unica = boolOf(j.get(pv, "single_select")),
            .obrigatoria = boolOf(j.get(pv, "required")),
            .na_entrada = if (j.get(pv, "in_onboarding")) |x| x != .bool or x.bool else true,
        };
        errdefer p.deinit(gpa);
        com.copia(&p.titulo, j.str(j.get(pv, "title")) orelse "");
        const ol = j.array(j.get(pv, "options"));
        for (ol[0..@min(ol.len, com.max_opcoes)]) |ov| {
            const oid = j.id(j.get(ov, "id")) orelse continue;
            var op: com.Opcao = .{ .id = oid };
            errdefer op.deinit(gpa);
            com.copia(&op.titulo, j.str(j.get(ov, "title")) orelse "");
            com.copia(&op.descricao, j.str(j.get(ov, "description")) orelse "");
            // O GET manda o emoji como objeto; o PUT recebe os campos soltos.
            if (j.get(ov, "emoji")) |ev| if (ev == .object) {
                op.emoji_id = j.id(j.get(ev, "id")) orelse 0;
                op.emoji_animado = boolOf(j.get(ev, "animated"));
                if (op.emoji_id == 0) com.copia(&op.emoji, j.str(j.get(ev, "name")) orelse "");
            };
            if (op.emoji_id == 0 and com.txt(&op.emoji).len == 0) {
                const e = emojiDe(ov, "emoji_name", "emoji_id");
                op.emoji_id = e.id;
                op.emoji_animado = boolOf(j.get(ov, "emoji_animated"));
                if (e.id == 0) com.copia(&op.emoji, e.nome);
            }
            for (j.array(j.get(ov, "role_ids"))) |rv| if (j.id(rv)) |id| try op.cargos.append(gpa, id);
            for (j.array(j.get(ov, "channel_ids"))) |cv| if (j.id(cv)) |id| try op.canais.append(gpa, id);
            try p.opcoes.append(gpa, op);
        }
        try o.perguntas.append(gpa, p);
    }
    return o;
}

// --- Sons ---------------------------------------------------------------------------------

fn som(gpa: std.mem.Allocator, sv: Value) !?sons.Som {
    const id = j.id(j.get(sv, "sound_id")) orelse return null;
    var s: sons.Som = .{ .id = id, .emoji_id = j.id(j.get(sv, "emoji_id")) orelse 0, .disponivel = if (j.get(sv, "available")) |x| x != .bool or x.bool else true };
    errdefer s.deinit(gpa);
    s.nome = try gpa.dupe(u8, j.str(j.get(sv, "name")) orelse "?");
    if (j.str(j.get(sv, "emoji_name"))) |e| if (e.len > 0 and s.emoji_id == 0) {
        s.emoji = try gpa.dupe(u8, e);
    };
    if (j.get(sv, "volume")) |vv| s.volume = switch (vv) {
        .float => |f| @floatCast(std.math.clamp(f, 0, 1)),
        .integer => |n| @floatFromInt(std.math.clamp(n, 0, 1)),
        else => 1,
    };
    s.autor = if (j.get(sv, "user")) |u| j.id(j.get(u, "id")) orelse 0 else j.id(j.get(sv, "user_id")) orelse 0;
    return s;
}

/// GET /guilds/{id}/soundboard-sounds (`{"items":[…]}`; uma lista solta também vale).
pub fn sonsDe(gpa: std.mem.Allocator, v: Value) ![]sons.Som {
    const src = if (v == .array) j.array(v) else j.array(j.get(v, "items"));
    var out: std.ArrayList(sons.Som) = .empty;
    errdefer {
        for (out.items) |s| s.deinit(gpa);
        out.deinit(gpa);
    }
    for (src[0..@min(src.len, 200)]) |sv| if (try som(gpa, sv)) |s| try out.append(gpa, s);
    return out.toOwnedSlice(gpa);
}

// --- Testes ---------------------------------------------------------------------------

const t = std.testing;

fn parse(a: std.mem.Allocator, s: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, a, s, .{});
}

/// Quantos banimentos vêm por página (o máximo do Discord).
pub const bans_por_pagina = 1000;

/// GET /guilds/{id}/bans, uma página: a primeira sem `after`, as outras a partir do último
/// ID da anterior.
pub fn bansPath(buf: []u8, guild: Id, after: Id) ?[]const u8 {
    if (after == 0) return std.fmt.bufPrint(buf, "/guilds/{d}/bans?limit={d}", .{ guild, bans_por_pagina }) catch null;
    return std.fmt.bufPrint(buf, "/guilds/{d}/bans?limit={d}&after={d}", .{ guild, bans_por_pagina, after }) catch null;
}

/// De onde continuar depois desta página: o maior ID dela. null = acabou (veio menos que
/// uma página cheia, ou nada que ande para a frente de `after`).
pub fn bansProxima(page: []const Value, after: Id) ?Id {
    if (page.len < bans_por_pagina) return null;
    var maior: Id = 0;
    for (page) |b| if (j.get(b, "user")) |u| if (j.id(j.get(u, "id"))) |id| {
        maior = @max(maior, id);
    };
    return if (maior > after) maior else null;
}

test "banimentos: as páginas de 1000 pelo after" {
    var b: [96]u8 = undefined;
    try std.testing.expectEqualStrings("/guilds/5/bans?limit=1000", bansPath(&b, 5, 0).?);
    try std.testing.expectEqualStrings("/guilds/5/bans?limit=1000&after=42", bansPath(&b, 5, 42).?);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Página cheia: continua do maior ID; incompleta: acabou.
    var cheia: std.ArrayList(u8) = .empty;
    try cheia.append(a, '[');
    for (0..bans_por_pagina) |i| {
        if (i > 0) try cheia.append(a, ',');
        try cheia.print(a, "{{\"reason\":null,\"user\":{{\"id\":\"{d}\"}}}}", .{100 + i});
    }
    try cheia.append(a, ']');
    const v = try std.json.parseFromSliceLeaky(Value, a, cheia.items, .{});
    try std.testing.expectEqual(@as(?Id, 100 + bans_por_pagina - 1), bansProxima(j.array(v), 0));
    // A mesma página de novo (o Discord não andou): para em vez de pedir para sempre.
    try std.testing.expectEqual(@as(?Id, null), bansProxima(j.array(v), 100 + bans_por_pagina - 1));
    const curta = try std.json.parseFromSliceLeaky(Value, a, "[{\"user\":{\"id\":\"7\"}}]", .{});
    try std.testing.expectEqual(@as(?Id, null), bansProxima(j.array(curta), 0));
}

test "servidor admin json: o servidor inteiro" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const v = try parse(arena.allocator(),
        \\{"id":"5","owner_id":"7","verification_level":2,"explicit_content_filter":2,"mfa_level":1,
        \\ "default_message_notifications":1,"system_channel_id":"10","system_channel_flags":5,
        \\ "afk_channel_id":"11","afk_timeout":900,"premium_progress_bar_enabled":true,
        \\ "rules_channel_id":"12","public_updates_channel_id":"13","safety_alerts_channel_id":null,
        \\ "premium_tier":3,"vanity_url_code":"larper","features":["COMMUNITY","NEWS","VANITY_URL","ANIMATED_ICON","RAID_ALERTS_DISABLED"],
        \\ "incidents_data":{"invites_disabled_until":"2027-01-15T09:00:00+00:00","dms_disabled_until":null,"raid_detected_at":null}}
    );
    const c = config(v);
    try t.expectEqual(@as(Id, 5), c.guild);
    try t.expectEqual(@as(Id, 7), c.dono);
    try t.expect(c.verificacao == 2 and c.filtro == 2 and c.mfa == 1 and c.notificacoes == 1);
    try t.expect(c.sistema == 10 and c.sistema_flags == 5 and c.afk == 11 and c.afk_s == 900 and c.barra_impulso);
    try t.expect(c.regras == 12 and c.novidades == 13 and c.alertas == 0 and c.nivel == 3);
    try t.expect(c.tem(.comunidade) and c.tem(.vanity) and c.tem(.sem_alertas) and !c.tem(.convites_pausados));
    try t.expect(!c.alertasLigados());
    try t.expectEqualStrings("larper", c.vanity.slice());
    try t.expectEqual(@as(i64, 1_800_003_600), c.convites_ate_s);
    try t.expectEqual(@as(i64, 0), c.dms_ate_s);
    const rs = try recursos(arena.allocator(), v);
    try t.expectEqual(@as(usize, 5), rs.len);
    try t.expectEqualStrings("ANIMATED_ICON", rs[3]);
    // Um servidor sem nada disso: os padrões.
    const vazio = config(try parse(arena.allocator(), "{\"id\":\"1\"}"));
    try t.expect(vazio.afk_s == 300 and vazio.recursos.count() == 0);
}

test "servidor admin json: widget, link e modelos" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const w = widget(try parse(arena.allocator(), "{\"enabled\":true,\"channel_id\":\"9\"}"));
    try t.expect(w.on and w.canal == 9);
    const vn = vanity(try parse(arena.allocator(), "{\"code\":\"larper\",\"uses\":12}"));
    try t.expectEqualStrings("larper", vn.code.slice());
    try t.expectEqual(@as(u32, 12), vn.usos);
    try t.expectEqualStrings("", vanity(try parse(arena.allocator(), "{\"code\":null,\"uses\":0}")).code.slice());
    const mv = try parse(arena.allocator(),
        \\[{"code":"hgM48av5Q69A","name":"Jogos","description":null,"usage_count":3,"creator_id":"7","updated_at":"2027-01-15T08:00:00+00:00","is_dirty":true},{"name":"sem código"}]
    );
    const ms = try modelos(t.allocator, mv);
    defer geral.freeModelos(t.allocator, ms);
    try t.expectEqual(@as(usize, 1), ms.len);
    try t.expectEqualStrings("hgM48av5Q69A", ms[0].code.slice());
    try t.expectEqualStrings("Jogos", ms[0].nome);
    try t.expect(ms[0].desatualizado and ms[0].usos == 3 and ms[0].criador == 7 and ms[0].atualizado_s == 1_800_000_000);
}

test "servidor admin json: membros e poda" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const v = try parse(arena.allocator(),
        \\{"guild_id":"5","members":[
        \\  {"member":{"user":{"id":"7","username":"ana"},"nick":"Aninha","roles":["20","21"],"joined_at":"2027-01-15T08:00:00.000000+00:00","communication_disabled_until":"2027-01-16T08:00:00+00:00","pending":false},"join_source_type":2,"source_invite_code":"abc"},
        \\  {"member":{"user":{"id":"8","username":"bia"},"nick":null,"roles":[],"joined_at":"2027-01-14T08:00:00+00:00","pending":true}},
        \\  {"member":{"nick":"sem usuário"}}],
        \\ "page_result_count":3,"total_result_count":120}
    );
    const p = try membros(t.allocator, v);
    defer membros_admin.freeMembros(t.allocator, p.list);
    try t.expectEqual(@as(usize, 2), p.list.len);
    try t.expectEqual(@as(usize, 3), p.veio);
    try t.expectEqual(@as(u32, 120), p.total);
    const a = p.list[0];
    try t.expectEqual(@as(Id, 7), a.id);
    try t.expectEqualStrings("Aninha", a.apelido);
    try t.expectEqualStrings("ana", a.usuario);
    try t.expectEqualSlices(Id, &.{ 20, 21 }, a.cargos);
    try t.expectEqual(@as(i64, 1_800_000_000_000), a.entrou_ms);
    try t.expectEqual(@as(i64, 1_800_086_400), a.castigo_s);
    try t.expectEqual(@as(u8, 2), a.origem);
    try t.expect(p.list[1].pendente and p.list[1].apelido.len == 0 and p.list[1].cargos.len == 0);
    try t.expectEqualStrings("bia", p.list[1].usuario);
    try t.expectEqual(@as(?u32, 4), poda(try parse(arena.allocator(), "{\"pruned\":4}")));
    try t.expect(poda(try parse(arena.allocator(), "{\"pruned\":null}")) == null);
}

test "servidor admin json: tela de boas-vindas e triagem" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const tv = try parse(arena.allocator(),
        \\{"description":"Oi!","welcome_channels":[{"channel_id":"10","description":"Regras","emoji_id":null,"emoji_name":"📜"},{"channel_id":"11","description":"Papo","emoji_id":"55","emoji_name":"blob"},{"description":"sem canal"}]}
    );
    const tl = tela(tv);
    try t.expectEqual(@as(u8, 2), tl.n);
    try t.expectEqualStrings("Oi!", com.txt(&tl.descricao));
    try t.expectEqualStrings("📜", com.txt(&tl.canais[0].emoji));
    try t.expectEqual(@as(Id, 55), tl.canais[1].emoji_id);
    try t.expectEqualStrings("", com.txt(&tl.canais[1].emoji));
    // Quem entra recebe sem `enabled` e, sem descrição, com null.
    const tl2 = tela(try parse(arena.allocator(), "{\"description\":null,\"welcome_channels\":[]}"));
    try t.expect(!tl2.ligada and tl2.n == 0);
    try t.expectEqualStrings("", com.txt(&tl2.descricao));
    const fv = try parse(arena.allocator(),
        \\{"version":"2027-01-15T08:00:00+00:00","description":"Leia","form_fields":[
        \\  {"field_type":"TERMS","label":"Regras do servidor","values":["Seja gentil","Sem spam"],"required":true},
        \\  {"field_type":"TEXT_INPUT","label":"Por quê?","required":false}]}
    );
    const f = try triagem(t.allocator, fv, true);
    defer f.deinit(t.allocator);
    try t.expect(f.ligada);
    try t.expectEqualStrings("Leia", f.descricao);
    try t.expectEqualStrings("Regras do servidor", f.rotulo);
    try t.expectEqual(@as(usize, 2), f.regras.len);
    try t.expectEqualStrings("Sem spam", f.regras[1]);
    try t.expectEqual(@as(usize, 1), f.outros.len);
    // O outro campo volta como veio (o JSON dele, de novo).
    const back = try parse(arena.allocator(), f.outros[0]);
    try t.expectEqualStrings("Por quê?", j.str(j.get(back, "label")).?);
}

test "servidor admin json: boas-vindas com perguntas" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const v = try parse(arena.allocator(),
        \\{"guild_id":"5","enabled":true,"mode":1,"default_channel_ids":["10","11"],"prompts":[
        \\  {"id":"100","type":1,"title":"Do que você gosta?","single_select":true,"required":false,"in_onboarding":false,"options":[
        \\    {"id":"200","title":"Jogos","description":"","emoji":{"id":null,"name":"🎮"},"role_ids":["7"],"channel_ids":["12"]},
        \\    {"id":"201","title":"Arte","description":"pintura","emoji":{"id":"55","name":"blob","animated":true},"role_ids":[],"channel_ids":["13"]},
        \\    {"title":"sem id"}]}]}
    );
    var o = try onboarding(t.allocator, v);
    defer o.deinit(t.allocator);
    try t.expect(o.ligado and o.modo == 1);
    try t.expectEqualSlices(Id, &.{ 10, 11 }, o.padrao.items);
    try t.expectEqual(@as(usize, 1), o.perguntas.items.len);
    const p = &o.perguntas.items[0];
    try t.expect(p.lista and p.unica and !p.obrigatoria and !p.na_entrada);
    try t.expectEqualStrings("Do que você gosta?", com.txt(&p.titulo));
    try t.expectEqual(@as(usize, 2), p.opcoes.items.len);
    try t.expectEqualStrings("🎮", com.txt(&p.opcoes.items[0].emoji));
    try t.expectEqualSlices(Id, &.{7}, p.opcoes.items[0].cargos.items);
    try t.expect(p.opcoes.items[1].emoji_id == 55 and p.opcoes.items[1].emoji_animado);
    // Ida e volta: o corpo do PUT leva o emoji do servidor pelos campos soltos.
    const b = try com.corpoOnboarding(t.allocator, &o);
    defer t.allocator.free(b);
    try t.expect(std.mem.indexOf(u8, b, "\"emoji_id\":\"55\",\"emoji_name\":null,\"emoji_animated\":true") != null);
    try t.expect(std.mem.indexOf(u8, b, "\"type\":1") != null and std.mem.indexOf(u8, b, "\"mode\":1") != null);
}

test "servidor admin json: sons" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const v = try parse(arena.allocator(),
        \\{"items":[{"sound_id":"1","name":"Buzina","volume":0.5,"emoji_id":null,"emoji_name":"📯","guild_id":"5","available":true,"user":{"id":"7"}},
        \\ {"sound_id":"2","name":"Palmas","volume":1,"emoji_id":"55","emoji_name":"clap","available":false},
        \\ {"name":"sem id"}]}
    );
    const l = try sonsDe(t.allocator, v);
    defer sons.freeSons(t.allocator, l);
    try t.expectEqual(@as(usize, 2), l.len);
    try t.expectEqualStrings("Buzina", l[0].nome);
    try t.expectEqual(@as(f32, 0.5), l[0].volume);
    try t.expectEqualStrings("📯", l[0].emoji);
    try t.expectEqual(@as(Id, 7), l[0].autor);
    try t.expect(l[1].emoji_id == 55 and l[1].emoji.len == 0 and !l[1].disponivel and l[1].volume == 1);
}
