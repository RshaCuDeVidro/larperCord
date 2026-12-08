//! O JSON do Discord para as configurações do servidor (core/servidor.zig): os
//! convites, o registro de auditoria, os emojis e figurinhas com quem subiu, o que o
//! editor de canal precisa, as regras do AutoMod, os webhooks e as integrações.
//! Separado da rede para testar sem ela.
const std = @import("std");
const types = @import("../core/types.zig");
const servidor = @import("../core/servidor.zig");
const auditoria_mod = @import("../core/auditoria.zig");
const automod = servidor.automod;
const InviteCode = @import("../core/links.zig").InviteCode;
const j = @import("jsonx.zig");
const Value = std.json.Value;
const Id = types.Id;

fn boolOf(v: ?Value) bool {
    const x = v orelse return false;
    return x == .bool and x.bool;
}

fn u32Of(v: ?Value) u32 {
    // Alguns números vêm como texto ("count": "3").
    if (j.str(v)) |s| return std.fmt.parseInt(u32, s, 10) catch 0;
    return @intCast(std.math.clamp(j.int(v) orelse 0, 0, std.math.maxInt(u32)));
}

/// O `code` de um erro do Discord (0 = não veio).
pub fn codeDe(body: []const u8) u32 {
    var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena.deinit();
    const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), body, .{}) catch return 0;
    return u32Of(j.get(v, "code"));
}

/// GET /channels/{id}: o tipo de verdade (anúncios é 5), NSFW, taxa de bits e limite.
pub fn canalInfo(v: Value) servidor.CanalInfo {
    return .{
        .tipo = @intCast(std.math.clamp(j.int(j.get(v, "type")) orelse 0, 0, 255)),
        .nsfw = boolOf(j.get(v, "nsfw")),
        .bitrate = if (j.int(j.get(v, "bitrate"))) |b| @intCast(std.math.clamp(b, 0, servidor.max_bitrate)) else 64_000,
        .limite = @intCast(std.math.clamp(j.int(j.get(v, "user_limit")) orelse 0, 0, std.math.maxInt(u16))),
    };
}

/// GET /guilds/{id}/invites. Quem convidou fica em `autor` (o usuário vai para o
/// Store à parte); a validade, de `expires_at` ou, sem ele, do `max_age`.
pub fn convites(gpa: std.mem.Allocator, v: Value) ![]servidor.Convite {
    const src = j.array(v);
    var out: std.ArrayList(servidor.Convite) = .empty;
    errdefer out.deinit(gpa);
    for (src[0..@min(src.len, 1000)]) |iv| {
        const code = j.str(j.get(iv, "code")) orelse continue;
        if (code.len == 0 or code.len > 31) continue;
        var vence: i64 = 0;
        if (j.str(j.get(iv, "expires_at"))) |s| vence = j.isoTime(s) else {
            const age = j.int(j.get(iv, "max_age")) orelse 0;
            if (age > 0) if (j.str(j.get(iv, "created_at"))) |s| {
                vence = j.isoTime(s) + age;
            };
        }
        try out.append(gpa, .{
            .code = InviteCode.init(code),
            .canal = if (j.get(iv, "channel")) |ch| j.id(j.get(ch, "id")) orelse 0 else 0,
            .autor = if (j.get(iv, "inviter")) |u| j.id(j.get(u, "id")) orelse 0 else 0,
            .usos = u32Of(j.get(iv, "uses")),
            .max_usos = u32Of(j.get(iv, "max_uses")),
            .vence_s = vence,
            .temporario = boolOf(j.get(iv, "temporary")),
        });
    }
    return out.toOwnedSlice(gpa);
}

/// Emojis ou figurinhas do servidor, com quem subiu (`user`, que o Discord só manda
/// a quem pode gerenciar). Até 500.
pub fn expressoes(gpa: std.mem.Allocator, v: Value, figurinhas: bool) ![]servidor.Expressao {
    const src = j.array(v);
    var out: std.ArrayList(servidor.Expressao) = .empty;
    errdefer {
        for (out.items) |e| e.deinit(gpa);
        out.deinit(gpa);
    }
    for (src[0..@min(src.len, 500)]) |ev| {
        const id = j.id(j.get(ev, "id")) orelse continue;
        const nome = try gpa.dupe(u8, j.str(j.get(ev, "name")) orelse "?");
        var e: servidor.Expressao = .{
            .id = id,
            .nome = nome,
            .autor = if (j.get(ev, "user")) |u| j.id(j.get(u, "id")) orelse 0 else 0,
            .animado = boolOf(j.get(ev, "animated")),
        };
        if (figurinhas) {
            e.formato = @intCast(std.math.clamp(j.int(j.get(ev, "format_type")) orelse 1, 0, 255));
            const dsc = j.str(j.get(ev, "description")) orelse "";
            const tags = j.str(j.get(ev, "tags")) orelse "";
            e.descricao = if (dsc.len > 0) gpa.dupe(u8, servidor.ateCaracteres(dsc, 100)) catch "" else "";
            e.tags = if (tags.len > 0) gpa.dupe(u8, servidor.ateCaracteres(tags, 200)) catch "" else "";
        }
        out.append(gpa, e) catch |err| {
            e.deinit(gpa);
            return err;
        };
    }
    return out.toOwnedSlice(gpa);
}

// --- Registro de auditoria ------------------------------------------------------------

/// Valores que nunca aparecem no resumo (o Discord não manda, mas por garantia).
fn sensivel(key: []const u8) bool {
    const keys = [_][]const u8{ "token", "secret", "password", "url", "avatar_hash", "icon_hash", "splash_hash", "banner_hash" };
    for (keys) |k| if (std.mem.indexOf(u8, key, k) != null) return true;
    return false;
}

/// Um valor curto: texto (até 40 caracteres), número, sim/não, ou os nomes de uma
/// lista de cargos (`$add` e `$remove`).
fn valor(w: *std.Io.Writer, v: Value) !void {
    switch (v) {
        .string => |s| {
            const cut = servidor.ateCaracteres(s, 40);
            try w.writeAll(cut);
            if (cut.len < s.len) try w.writeAll("…");
        },
        .integer => |n| try w.print("{d}", .{n}),
        .float => |f| try w.print("{d}", .{f}),
        .bool => |b| try w.writeAll(if (b) "✓" else "✗"),
        .null => try w.writeAll("—"),
        .array => |a| for (a.items[0..@min(a.items.len, 6)], 0..) |x, i| {
            if (i > 0) try w.writeAll(", ");
            if (j.str(j.get(x, "name"))) |n| try w.writeAll(servidor.ateCaracteres(n, 30)) else try valor(w, x);
        },
        else => try w.writeAll("…"),
    }
}

/// "nome: velho → novo; tópico: … → …" das mudanças, até onde couber em `buf`
/// (a última que não cabe some inteira). Cargos dados e tirados: "+Mod −Membro".
pub fn resumo(buf: []u8, changes: []const Value) []const u8 {
    var w = std.Io.Writer.fixed(buf);
    var ok: usize = 0;
    for (changes) |ch| {
        const key = j.str(j.get(ch, "key")) orelse continue;
        if (sensivel(key) or std.mem.eql(u8, key, "id") or std.mem.eql(u8, key, "guild_id")) continue;
        const start = w.end;
        const piece = blk: {
            if (ok > 0) w.writeAll("; ") catch break :blk false;
            if (std.mem.eql(u8, key, "$add") or std.mem.eql(u8, key, "$remove")) {
                const sinal = if (key[1] == 'a') "+" else "−";
                const list = j.array(j.get(ch, "new_value"));
                for (list[0..@min(list.len, 6)], 0..) |x, i| {
                    w.print("{s}{s}{s}", .{ if (i > 0) " " else "", sinal, servidor.ateCaracteres(j.str(j.get(x, "name")) orelse "?", 30) }) catch break :blk false;
                }
                break :blk true;
            }
            w.print("{s}: ", .{key}) catch break :blk false;
            if (j.get(ch, "old_value")) |old| {
                valor(&w, old) catch break :blk false;
                w.writeAll(" → ") catch break :blk false;
            }
            valor(&w, j.get(ch, "new_value") orelse .null) catch break :blk false;
            break :blk true;
        };
        if (!piece) {
            w.end = start;
            break;
        }
        ok += 1;
    }
    return w.buffered();
}

/// Um valor de uma mudança como texto curto (core/auditoria.zig): o texto até 200 caracteres,
/// números, "true"/"false", a cor como "#rrggbb" e os nomes de uma lista.
fn textoDoValor(gpa: std.mem.Allocator, key: []const u8, v: Value) ![]const u8 {
    var buf: [320]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    switch (v) {
        .integer => |n| if (std.mem.eql(u8, key, "color"))
            w.print("#{x:0>6}", .{@as(u64, @bitCast(n)) & 0xFF_FFFF}) catch {}
        else
            w.print("{d}", .{n}) catch {},
        .bool => |b| w.writeAll(if (b) "true" else "false") catch {},
        .string => |str| {
            const cut = servidor.ateCaracteres(str, 200);
            w.writeAll(cut) catch {};
            if (cut.len < str.len) w.writeAll("…") catch {};
        },
        else => valor(&w, v) catch {},
    }
    const out = w.buffered();
    return if (out.len == 0) "" else gpa.dupe(u8, out);
}

/// As mudanças de uma entrada, uma a uma (core/auditoria.zig): cada cargo dado ou tirado e
/// cada campo com o antes e o depois. O que é segredo, o `id` e o `guild_id` ficam de fora.
pub fn mudancas(gpa: std.mem.Allocator, changes: []const Value) ![]auditoria_mod.Mudanca {
    var out: std.ArrayList(auditoria_mod.Mudanca) = .empty;
    errdefer {
        for (out.items) |m| auditoria_mod.freeUma(gpa, m);
        out.deinit(gpa);
    }
    for (changes) |ch| {
        if (out.items.len >= auditoria_mod.max_mudancas) break;
        const key = j.str(j.get(ch, "key")) orelse continue;
        if (sensivel(key) or std.mem.eql(u8, key, "id") or std.mem.eql(u8, key, "guild_id")) continue;
        if (std.mem.eql(u8, key, "$add") or std.mem.eql(u8, key, "$remove")) {
            const add = key[1] == 'a';
            for (j.array(j.get(ch, "new_value"))) |x| {
                if (out.items.len >= auditoria_mod.max_mudancas) break;
                const name = servidor.ateCaracteres(j.str(j.get(x, "name")) orelse "?", 60);
                const nome = try gpa.dupe(u8, name);
                errdefer gpa.free(nome);
                try out.append(gpa, .{ .tipo = if (add) .cargo_mais else .cargo_menos, .novo = nome, .tem_novo = true, .cargo = j.id(j.get(x, "id")) orelse 0 });
            }
            continue;
        }
        var m: auditoria_mod.Mudanca = .{ .chave = try gpa.dupe(u8, key) };
        errdefer auditoria_mod.freeUma(gpa, m);
        if (j.get(ch, "old_value")) |old| if (old != .null) {
            m.velho = try textoDoValor(gpa, key, old);
            m.tem_velho = true;
        };
        if (j.get(ch, "new_value")) |nv| if (nv != .null) {
            m.novo = try textoDoValor(gpa, key, nv);
            m.tem_novo = true;
        };
        try out.append(gpa, m);
    }
    return out.toOwnedSlice(gpa);
}

/// O nome do alvo que as mudanças trazem: `name` (o novo, ou o velho de algo
/// apagado), o `code` de um convite, ou o `role_name` de uma exceção de canal.
fn nomeDoAlvo(entry: Value) []const u8 {
    for (j.array(j.get(entry, "changes"))) |ch| {
        const key = j.str(j.get(ch, "key")) orelse continue;
        if (!std.mem.eql(u8, key, "name") and !std.mem.eql(u8, key, "code")) continue;
        if (j.str(j.get(ch, "new_value"))) |s| return s;
        if (j.str(j.get(ch, "old_value"))) |s| return s;
    }
    if (j.get(entry, "options")) |o| if (j.str(j.get(o, "role_name"))) |s| return s;
    return "";
}

/// `audit_log_entries` de uma página, da mais nova para a mais velha. Os nomes dos
/// webhooks (que não são pessoas) vêm de `webhooks`.
pub fn auditoria(gpa: std.mem.Allocator, v: Value) ![]servidor.Registro {
    const src = j.array(j.get(v, "audit_log_entries"));
    var out: std.ArrayList(servidor.Registro) = .empty;
    errdefer {
        for (out.items) |r| r.deinit(gpa);
        out.deinit(gpa);
    }
    const hooks = j.array(j.get(v, "webhooks"));
    for (src[0..@min(src.len, 100)]) |e| {
        const id = j.id(j.get(e, "id")) orelse continue;
        const tipo: u16 = @intCast(std.math.clamp(j.int(j.get(e, "action_type")) orelse 0, 0, std.math.maxInt(u16)));
        if (tipo == 0) continue;
        const alvo = j.id(j.get(e, "target_id")) orelse 0;
        var nome = nomeDoAlvo(e);
        if (nome.len == 0 and tipo >= 50 and tipo <= 52) for (hooks) |h| {
            if (j.id(j.get(h, "id")) == alvo) nome = j.str(j.get(h, "name")) orelse "";
        };
        const why = std.mem.trim(u8, j.str(j.get(e, "reason")) orelse "", " \t\r\n");
        var rb: [240]u8 = undefined;
        const res = resumo(&rb, j.array(j.get(e, "changes")));
        const opts = j.get(e, "options");
        var r: servidor.Registro = .{
            .id = id,
            .autor = j.id(j.get(e, "user_id")) orelse 0,
            .alvo = alvo,
            .tipo = tipo,
            // Mensagens apagadas e gente movida ou desconectada (`count`); quem saiu na
            // remoção de inativos (`members_removed`).
            .quantos = if (opts) |o| @max(u32Of(j.get(o, "count")), u32Of(j.get(o, "members_removed"))) else 0,
            .canal = if (opts) |o| j.id(j.get(o, "channel_id")) orelse 0 else 0,
        };
        errdefer r.deinit(gpa);
        if (why.len > 0) r.motivo = try gpa.dupe(u8, servidor.ateCaracteres(why, 512));
        if (nome.len > 0) r.alvo_nome = try gpa.dupe(u8, servidor.ateCaracteres(nome, 100));
        if (res.len > 0) r.resumo = try gpa.dupe(u8, res);
        r.mudancas = try mudancas(gpa, j.array(j.get(e, "changes")));
        try out.append(gpa, r);
    }
    return out.toOwnedSlice(gpa);
}

// --- Testes --------------------------------------------------------------------------

const t = std.testing;

// --- AutoMod ---------------------------------------------------------------------------------

fn textos(gpa: std.mem.Allocator, v: ?Value, max: usize) ![]const []const u8 {
    const src = j.array(v);
    var out: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (out.items) |x| gpa.free(x);
        out.deinit(gpa);
    }
    for (src[0..@min(src.len, max)]) |x| if (j.str(x)) |txt| if (txt.len > 0) try out.append(gpa, try gpa.dupe(u8, txt));
    return out.toOwnedSlice(gpa);
}

fn idsDe(gpa: std.mem.Allocator, v: ?Value, max: usize) ![]const Id {
    const src = j.array(v);
    var out: std.ArrayList(Id) = .empty;
    errdefer out.deinit(gpa);
    for (src[0..@min(src.len, max)]) |x| if (j.id(x)) |id| try out.append(gpa, id);
    return out.toOwnedSlice(gpa);
}

/// Uma regra; null = um tipo que o app não edita (link perigoso, política do servidor).
pub fn regra(gpa: std.mem.Allocator, v: Value) !?automod.Regra {
    const id = j.id(j.get(v, "id")) orelse return null;
    const tipo = j.int(j.get(v, "trigger_type")) orelse return null;
    const gatilho: automod.Gatilho = switch (tipo) {
        1 => .palavras,
        3 => .spam,
        4 => .predefinidas,
        5 => .mencoes,
        6 => .perfil,
        else => return null,
    };
    var r: automod.Regra = .{ .id = id, .gatilho = gatilho, .criador = j.id(j.get(v, "creator_id")) orelse 0, .ligada = boolOf(j.get(v, "enabled")) };
    errdefer r.deinit(gpa);
    r.nome = try gpa.dupe(u8, j.str(j.get(v, "name")) orelse "?");
    const md = j.get(v, "trigger_metadata");
    r.palavras = try textos(gpa, if (md) |m| j.get(m, "keyword_filter") else null, automod.max_palavras);
    r.regex = try textos(gpa, if (md) |m| j.get(m, "regex_patterns") else null, automod.max_regex);
    r.permitidas = try textos(gpa, if (md) |m| j.get(m, "allow_list") else null, automod.max_permitidas_listas);
    if (md) |m| {
        for (j.array(j.get(m, "presets"))) |pv| {
            const n = j.int(pv) orelse continue;
            if (n >= 1 and n <= 3) r.listas |= @as(u8, 1) << @intCast(n);
        }
        r.limite_mencoes = @intCast(std.math.clamp(j.int(j.get(m, "mention_total_limit")) orelse 0, 0, 255));
        r.anti_raid = boolOf(j.get(m, "mention_raid_protection_enabled"));
    }
    var acoes: std.ArrayList(automod.Acao) = .empty;
    errdefer {
        for (acoes.items) |a| if (a.texto.len > 0) gpa.free(a.texto);
        acoes.deinit(gpa);
    }
    for (j.array(j.get(v, "actions"))) |av| {
        const tp = j.int(j.get(av, "type")) orelse continue;
        if (tp < 1 or tp > 4) continue;
        const meta = j.get(av, "metadata");
        var a: automod.Acao = .{ .tipo = @enumFromInt(@as(u8, @intCast(tp))) };
        if (meta) |m| {
            a.canal = j.id(j.get(m, "channel_id")) orelse 0;
            a.segundos = @intCast(std.math.clamp(j.int(j.get(m, "duration_seconds")) orelse 0, 0, automod.max_castigo));
            if (j.str(j.get(m, "custom_message"))) |cm| if (cm.len > 0) {
                a.texto = try gpa.dupe(u8, cm);
            };
        }
        try acoes.append(gpa, a);
    }
    r.acoes = try acoes.toOwnedSlice(gpa);
    r.cargos_isentos = try idsDe(gpa, j.get(v, "exempt_roles"), 64);
    r.canais_isentos = try idsDe(gpa, j.get(v, "exempt_channels"), 128);
    return r;
}

/// GET /guilds/{id}/auto-moderation/rules.
pub fn regras(gpa: std.mem.Allocator, v: Value) ![]automod.Regra {
    const src = j.array(v);
    var out: std.ArrayList(automod.Regra) = .empty;
    errdefer {
        for (out.items) |r| r.deinit(gpa);
        out.deinit(gpa);
    }
    for (src[0..@min(src.len, 64)]) |rv| if (try regra(gpa, rv)) |r| try out.append(gpa, r);
    return out.toOwnedSlice(gpa);
}

// --- Webhooks e integrações ---------------------------------------------------------------

fn dupeOpt(gpa: std.mem.Allocator, s: ?[]const u8) !?[]const u8 {
    const txt = s orelse return null;
    if (txt.len == 0) return null;
    return try gpa.dupe(u8, txt);
}

/// GET /guilds/{id}/webhooks. O `token` (segredo) fica só na memória da lista.
pub fn webhooks(gpa: std.mem.Allocator, v: Value) ![]servidor.Webhook {
    const src = j.array(v);
    var out: std.ArrayList(servidor.Webhook) = .empty;
    errdefer {
        for (out.items) |w| w.deinit(gpa);
        out.deinit(gpa);
    }
    for (src[0..@min(src.len, 1000)]) |wv| {
        const id = j.id(j.get(wv, "id")) orelse continue;
        var w: servidor.Webhook = .{ .id = id, .tipo = @intCast(std.math.clamp(j.int(j.get(wv, "type")) orelse 1, 0, 255)), .canal = j.id(j.get(wv, "channel_id")) orelse 0 };
        errdefer w.deinit(gpa);
        w.nome = try gpa.dupe(u8, j.str(j.get(wv, "name")) orelse "");
        w.avatar = try dupeOpt(gpa, j.str(j.get(wv, "avatar")));
        w.autor = if (j.get(wv, "user")) |u| j.id(j.get(u, "id")) orelse 0 else 0;
        w.token = try dupeOpt(gpa, j.str(j.get(wv, "token")));
        if (j.get(wv, "source_guild")) |sg| w.origem_servidor = try gpa.dupe(u8, j.str(j.get(sg, "name")) orelse "");
        if (j.get(wv, "source_channel")) |sc| w.origem_canal = try gpa.dupe(u8, j.str(j.get(sc, "name")) orelse "");
        try out.append(gpa, w);
    }
    return out.toOwnedSlice(gpa);
}

/// GET /guilds/{id}/integrations. A de id não numérico ("twitch-partners") não tem como tirar.
pub fn integracoes(gpa: std.mem.Allocator, v: Value) ![]servidor.Integracao {
    const src = j.array(v);
    var out: std.ArrayList(servidor.Integracao) = .empty;
    errdefer {
        for (out.items) |i| i.deinit(gpa);
        out.deinit(gpa);
    }
    for (src[0..@min(src.len, 100)]) |iv| {
        const id = j.id(j.get(iv, "id")) orelse continue;
        var i: servidor.Integracao = .{ .id = id, .ligada = if (j.get(iv, "enabled")) |e| (e != .bool or e.bool) else true, .cargo = j.id(j.get(iv, "role_id")) orelse 0 };
        errdefer i.deinit(gpa);
        i.nome = try gpa.dupe(u8, j.str(j.get(iv, "name")) orelse "?");
        i.tipo = try gpa.dupe(u8, j.str(j.get(iv, "type")) orelse "");
        if (j.get(iv, "account")) |acc| i.conta = try gpa.dupe(u8, j.str(j.get(acc, "name")) orelse "");
        if (j.get(iv, "application")) |app| if (j.get(app, "bot")) |b| {
            i.bot = j.id(j.get(b, "id")) orelse 0;
        };
        if (j.get(iv, "user")) |u| i.quem = j.id(j.get(u, "id")) orelse 0;
        try out.append(gpa, i);
    }
    return out.toOwnedSlice(gpa);
}

fn parse(a: std.mem.Allocator, s: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, a, s, .{});
}

test "servidor json: convites" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const v = try parse(arena.allocator(),
        \\[{"code":"abc123","channel":{"id":"10","name":"geral","type":0},"inviter":{"id":"7","username":"ana"},
        \\  "uses":3,"max_uses":10,"max_age":86400,"temporary":false,"created_at":"2026-11-01T00:00:00+00:00","expires_at":"2026-11-02T00:00:00+00:00"},
        \\ {"code":"semfim","channel":{"id":"11"},"uses":0,"max_uses":0,"max_age":0,"temporary":true,"created_at":"2026-11-01T00:00:00+00:00","expires_at":null},
        \\ {"code":"so-idade","channel":{"id":"12"},"max_age":3600,"created_at":"1970-01-01T00:00:00+00:00"},
        \\ {"channel":{"id":"13"}}]
    );
    const list = try convites(t.allocator, v);
    defer t.allocator.free(list);
    try t.expectEqual(@as(usize, 3), list.len);
    try t.expectEqualStrings("abc123", list[0].code.slice());
    try t.expectEqual(@as(Id, 10), list[0].canal);
    try t.expectEqual(@as(Id, 7), list[0].autor);
    try t.expectEqual(@as(u32, 3), list[0].usos);
    try t.expectEqual(@as(u32, 10), list[0].max_usos);
    try t.expectEqual(j.isoTime("2026-11-02T00:00:00+00:00"), list[0].vence_s);
    try t.expectEqual(@as(i64, 0), list[1].vence_s);
    try t.expect(list[1].temporario and list[1].autor == 0);
    // Sem expires_at: criado + max_age.
    try t.expectEqual(@as(i64, 3600), list[2].vence_s);
}

test "servidor json: registro de auditoria" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const v = try parse(arena.allocator(),
        \\{"audit_log_entries":[
        \\  {"id":"900","user_id":"1","target_id":"2","action_type":22,"reason":"  spam de convites  "},
        \\  {"id":"899","user_id":"1","target_id":"30","action_type":12,"changes":[{"key":"name","old_value":"velho"},{"key":"type","old_value":0}]},
        \\  {"id":"898","user_id":"1","target_id":"2","action_type":25,"changes":[{"key":"$add","new_value":[{"id":"5","name":"Mod"}]},{"key":"$remove","new_value":[{"id":"6","name":"Membro"}]}]},
        \\  {"id":"897","user_id":"1","target_id":"40","action_type":31,"changes":[{"key":"name","old_value":"a","new_value":"b"},{"key":"hoist","old_value":false,"new_value":true}]},
        \\  {"id":"896","user_id":"1","target_id":"10","action_type":72,"options":{"channel_id":"10","count":"3"}},
        \\  {"id":"895","user_id":"1","target_id":"60","action_type":50},
        \\  {"id":"894","user_id":"1","target_id":"30","action_type":14,"options":{"id":"5","type":"0","role_name":"Mod"}},
        \\  {"id":"893","action_type":0},
        \\  {"id":"892","user_id":"1","action_type":40,"changes":[{"key":"code","new_value":"xyz"},{"key":"token","new_value":"nao-aparece"}]}
        \\],"users":[{"id":"1","username":"ana"}],"webhooks":[{"id":"60","name":"Avisos"}]}
    );
    const list = try auditoria(t.allocator, v);
    defer servidor.freeRegistros(t.allocator, list);
    try t.expectEqual(@as(usize, 8), list.len);
    try t.expectEqual(@as(u16, 22), list[0].tipo);
    try t.expectEqualStrings("spam de convites", list[0].motivo);
    try t.expectEqual(@as(Id, 2), list[0].alvo);
    // Canal apagado: o nome vem do valor velho.
    try t.expectEqualStrings("velho", list[1].alvo_nome);
    try t.expectEqualStrings("name: velho → —; type: 0 → —", list[1].resumo);
    try t.expectEqualStrings("+Mod; −Membro", list[2].resumo);
    try t.expectEqualStrings("b", list[3].alvo_nome);
    try t.expectEqualStrings("name: a → b; hoist: ✗ → ✓", list[3].resumo);
    try t.expectEqual(@as(u32, 3), list[4].quantos);
    try t.expectEqual(@as(Id, 10), list[4].canal);
    try t.expectEqualStrings("Avisos", list[5].alvo_nome);
    try t.expectEqualStrings("Mod", list[6].alvo_nome);
    // A linha sem tipo some; o token nunca vai para o resumo.
    try t.expectEqualStrings("xyz", list[7].alvo_nome);
    try t.expect(std.mem.indexOf(u8, list[7].resumo, "nao-aparece") == null);
}

test "servidor json: as mudanças de cada entrada do registro" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const v = try parse(arena.allocator(),
        \\[{"key":"$add","new_value":[{"id":"5","name":"Mod"},{"id":"7","name":"VIP"}]},
        \\ {"key":"$remove","new_value":[{"id":"6","name":"Membro"}]},
        \\ {"key":"color","old_value":0,"new_value":3447003},
        \\ {"key":"hoist","old_value":false,"new_value":true},
        \\ {"key":"status","new_value":"jogando 2\u20e3 🇧🇷"},
        \\ {"key":"topic","old_value":"velho","new_value":null},
        \\ {"key":"id","new_value":"1"},
        \\ {"key":"token","new_value":"segredo"}]
    );
    const list = try mudancas(t.allocator, j.array(v));
    defer auditoria_mod.free(t.allocator, list);
    try t.expectEqual(@as(usize, 7), list.len);
    try t.expect(list[0].tipo == .cargo_mais and list[0].cargo == 5);
    try t.expectEqualStrings("VIP", list[1].novo);
    try t.expect(list[2].tipo == .cargo_menos);
    try t.expectEqualStrings("Membro", list[2].novo);
    try t.expectEqualStrings("#000000", list[3].velho);
    try t.expectEqualStrings("#3498db", list[3].novo);
    try t.expectEqualStrings("false", list[4].velho);
    try t.expectEqualStrings("true", list[4].novo);
    // O status do canal de voz: o texto que ficou, sem o de antes.
    try t.expectEqualStrings("status", list[5].chave);
    try t.expect(!list[5].tem_velho and list[5].tem_novo);
    try t.expectEqualStrings("jogando 2\u{20E3} 🇧🇷", list[5].novo);
    // Tirado: o antes fica, o depois não.
    try t.expect(list[6].tem_velho and !list[6].tem_novo);
}

test "servidor json: resumo corta inteiro" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const v = try parse(arena.allocator(),
        \\[{"key":"name","old_value":"aaaa","new_value":"bbbb"},{"key":"topic","old_value":"cccccccccc","new_value":"dddddddddd"}]
    );
    var b: [30]u8 = undefined;
    // A segunda não cabe: fica só a primeira, sem pedaço.
    try t.expectEqualStrings("name: aaaa → bbbb", resumo(&b, j.array(v)));
}

test "servidor json: expressões" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const em = try parse(arena.allocator(),
        \\[{"id":"1","name":"gato","animated":true,"user":{"id":"7"}},{"id":"2","name":"cao"},{"name":"sem-id"}]
    );
    const le = try expressoes(t.allocator, em, false);
    defer servidor.freeExpressoes(t.allocator, le);
    try t.expectEqual(@as(usize, 2), le.len);
    try t.expect(le[0].animado and le[0].autor == 7);
    try t.expectEqual(@as(Id, 0), le[1].autor);
    const st = try parse(arena.allocator(),
        \\[{"id":"3","name":"oi","description":"um aceno","tags":"wave","format_type":2,"user":{"id":"8"}}]
    );
    const ls = try expressoes(t.allocator, st, true);
    defer servidor.freeExpressoes(t.allocator, ls);
    try t.expectEqualStrings("um aceno", ls[0].descricao);
    try t.expectEqualStrings("wave", ls[0].tags);
    try t.expectEqual(@as(u8, 2), ls[0].formato);
}

test "servidor json: canal e erro" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const cv = try parse(arena.allocator(), "{\"type\":2,\"nsfw\":true,\"bitrate\":96000,\"user_limit\":5}");
    const info = canalInfo(cv);
    try t.expect(info.nsfw and info.tipo == 2 and info.bitrate == 96000 and info.limite == 5);
    try t.expectEqual(@as(u32, 50013), codeDe("{\"message\":\"Missing Permissions\",\"code\":50013}"));
    try t.expectEqual(@as(u32, 0), codeDe("não é json"));
}

test "servidor json: regras do AutoMod" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const v = try parse(arena.allocator(),
        \\[{"id":"10","guild_id":"1","name":"golpes","creator_id":"7","event_type":1,"trigger_type":1,
        \\  "trigger_metadata":{"keyword_filter":["pix","grátis"],"regex_patterns":["p[i1]x"],"allow_list":["pixel"]},
        \\  "actions":[{"type":1,"metadata":{"custom_message":"não"}},{"type":2,"metadata":{"channel_id":"42"}},{"type":3,"metadata":{"duration_seconds":600}}],
        \\  "enabled":true,"exempt_roles":["5"],"exempt_channels":["6","8"]},
        \\ {"id":"11","name":"listas","trigger_type":4,"trigger_metadata":{"presets":[1,3],"allow_list":[]},"actions":[{"type":1,"metadata":{}}],"enabled":false},
        \\ {"id":"12","name":"menções","trigger_type":5,"trigger_metadata":{"mention_total_limit":20,"mention_raid_protection_enabled":true},"actions":[]},
        \\ {"id":"13","name":"política","trigger_type":7,"actions":[]}]
    );
    const list = try regras(t.allocator, v);
    defer automod.freeRegras(t.allocator, list);
    // A de política do servidor (7) não é editável aqui: fica fora.
    try t.expectEqual(@as(usize, 3), list.len);
    const r = list[0];
    try t.expectEqual(@as(Id, 10), r.id);
    try t.expectEqualStrings("golpes", r.nome);
    try t.expectEqual(automod.Gatilho.palavras, r.gatilho);
    try t.expect(r.ligada);
    try t.expectEqual(@as(usize, 2), r.palavras.len);
    try t.expectEqualStrings("grátis", r.palavras[1]);
    try t.expectEqualStrings("p[i1]x", r.regex[0]);
    try t.expectEqualStrings("pixel", r.permitidas[0]);
    try t.expectEqual(@as(usize, 3), r.acoes.len);
    try t.expectEqualStrings("não", r.acoes[0].texto);
    try t.expectEqual(@as(Id, 42), r.acao(.alerta).?.canal);
    try t.expectEqual(@as(u32, 600), r.acao(.castigo).?.segundos);
    try t.expectEqualSlices(Id, &.{ 6, 8 }, r.canais_isentos);
    try t.expect(list[1].temLista(.palavroes) and list[1].temLista(.ofensas) and !list[1].temLista(.sexual) and !list[1].ligada);
    try t.expectEqual(@as(u8, 20), list[2].limite_mencoes);
    try t.expect(list[2].anti_raid);
}

test "servidor json: webhooks e integrações" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const v = try parse(arena.allocator(),
        \\[{"id":"3","type":1,"guild_id":"2","channel_id":"4","name":"Builds","avatar":null,"user":{"id":"7"},"token":"SEGREDO_DE_TESTE"},
        \\ {"id":"5","type":2,"channel_id":"4","name":"Notícias","source_guild":{"id":"9","name":"Zig"},"source_channel":{"id":"10","name":"anúncios"}}]
    );
    const list = try webhooks(t.allocator, v);
    defer servidor.freeWebhooks(t.allocator, list);
    try t.expectEqual(@as(usize, 2), list.len);
    try t.expectEqualStrings("SEGREDO_DE_TESTE", list[0].token.?);
    try t.expectEqual(@as(Id, 7), list[0].autor);
    try t.expect(list[0].avatar == null and list[1].token == null);
    try t.expectEqual(@as(u8, 2), list[1].tipo);
    try t.expectEqualStrings("Zig", list[1].origem_servidor);
    try t.expectEqualStrings("anúncios", list[1].origem_canal);
    const iv = try parse(arena.allocator(),
        \\[{"id":"20","name":"Bot de música","type":"discord","enabled":true,"account":{"id":"30","name":"Bot de música"},"application":{"id":"30","bot":{"id":"31","username":"musica"}},"user":{"id":"7"},"role_id":"40"},
        \\ {"id":"twitch-partners","name":"Twitch","type":"twitch"},
        \\ {"id":"21","name":"canal","type":"youtube","enabled":false,"account":{"id":"x","name":"meu canal"}}]
    );
    const il = try integracoes(t.allocator, iv);
    defer servidor.freeIntegracoes(t.allocator, il);
    try t.expectEqual(@as(usize, 2), il.len);
    try t.expectEqual(@as(Id, 31), il[0].bot);
    try t.expectEqual(@as(Id, 7), il[0].quem);
    try t.expectEqual(@as(Id, 40), il[0].cargo);
    try t.expectEqualStrings("discord", il[0].tipo);
    try t.expect(!il[1].ligada);
    try t.expectEqualStrings("meu canal", il[1].conta);
}
