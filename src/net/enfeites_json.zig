//! Os enfeites do perfil nos objetos do Discord, sem rede (dá para testar com o JSON de
//! verdade): a plaquinha, o estilo do nome e a tag do servidor de qualquer objeto de
//! usuário; o tema e o efeito do perfil (`user_profile` e `guild_member_profile`); o
//! efeito da loja (GET /collectibles-products/{sku}) e o que a conta tem dela (GET
//! /users/@me/collectibles-purchases). Nada disso é documentado pelo Discord: o que vem
//! num formato estranho fica de fora, sem levar junto o resto do usuário ou do perfil.
const std = @import("std");
const types = @import("../core/types.zig");
const perfil_tema = @import("../core/perfil_tema.zig");
const j = @import("jsonx.zig");
const Id = types.Id;
const Value = std.json.Value;

/// Tamanhos que o Discord usa (com folga) e o que passa disso fica de fora.
pub const max_plaquinha = 128;
pub const max_tag = 4;
pub const max_camadas = 8;
pub const max_colecionaveis = 200;
/// A tela dos efeitos do Discord: 450×880, escalada para a largura do cartão.
pub const tela_efeito = [2]u16{ 450, 880 };

/// A pasta de uma plaquinha no CDN (`/assets/collectibles/{pasta}static.png`):
/// "nameplates/…/", sem `..`, sem pedaço vazio e sem caractere que mude a URL.
pub fn plaquinhaValida(asset: []const u8) bool {
    if (asset.len == 0 or asset.len > max_plaquinha) return false;
    if (!std.mem.startsWith(u8, asset, "nameplates/") or asset[asset.len - 1] != '/') return false;
    var it = std.mem.splitScalar(u8, asset[0 .. asset.len - 1], '/');
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) return false;
        for (seg) |ch| if (ch < 0x20 or ch == 0x7f or ch == '?' or ch == '#' or ch == '%' or ch == '\\' or ch == ' ' or ch == '"') return false;
    }
    return true;
}

/// Hash do CDN (emblema da tag, decoração): letras, números e `_`, até 64.
pub fn hashValido(h: []const u8) bool {
    if (h.len == 0 or h.len > 64) return false;
    for (h) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_') return false;
    return true;
}

/// Só imagens do CDN do Discord (o efeito e a miniatura vêm como URL inteira).
pub fn urlDoCdn(url: []const u8) bool {
    const pre = "https://cdn.discordapp.com/";
    if (!std.mem.startsWith(u8, url, pre) or url.len <= pre.len or url.len > 512) return false;
    for (url) |ch| if (ch <= 0x20 or ch == 0x7f or ch == '"' or ch == '\\' or ch == '<' or ch == '>') return false;
    return true;
}

/// Até `n` caracteres, sem os de controle (a tag e os nomes da loja).
fn limpo(buf: []u8, s: []const u8, n: usize) []const u8 {
    var o: usize = 0;
    var count: usize = 0;
    var it = (std.unicode.Utf8View.init(s) catch return "").iterator();
    while (it.nextCodepointSlice()) |cp| {
        if (count == n) break;
        const v = std.unicode.utf8Decode(cp) catch continue;
        if (v < 0x20 or (v >= 0x7f and v < 0xa0)) continue;
        if (o + cp.len > buf.len) break;
        @memcpy(buf[o..][0..cp.len], cp);
        o += cp.len;
        count += 1;
    }
    return std.mem.trim(u8, buf[0..o], " ");
}

/// `expires_at` em segundos (inteiro) ou ISO; null/ausente = não vence.
fn venceu(v: ?Value, now_s: i64) bool {
    const x = v orelse return false;
    const at: i64 = switch (x) {
        .integer, .float, .number_string => j.int(x) orelse return false,
        .string => |s| j.isoTime(s),
        else => return false,
    };
    return at > 0 and at <= now_s;
}

/// A plaquinha, o estilo do nome e a tag do servidor de um objeto de usuário (ou de
/// membro). null: o objeto não fala de nenhum dos três (fica o que havia);
/// `&types.enfeites_vazio`: fala e não tem nenhum (tirou). O resto, alocado com `gpa`.
pub fn enfeites(gpa: std.mem.Allocator, u: Value, now_s: i64) ?*const types.Enfeites {
    const col = j.get(u, "collectibles");
    const est = j.get(u, "display_name_styles");
    const pg = j.get(u, "primary_guild") orelse j.get(u, "clan");
    if (col == null and est == null and pg == null) return null;
    var e: types.Enfeites = .{};
    var plaq: []const u8 = "";
    if (col) |cv| if (j.get(cv, "nameplate")) |np| {
        const asset = j.str(j.get(np, "asset")) orelse "";
        const sku = j.id(j.get(np, "sku_id")) orelse 0;
        if (plaquinhaValida(asset) and sku != 0 and !venceu(j.get(np, "expires_at"), now_s)) {
            plaq = asset;
            e.paleta = @intFromEnum(perfil_tema.paleta(j.str(j.get(np, "palette")) orelse ""));
        }
    };
    if (est) |sv| estilo(&e, sv);
    var tb: [max_tag * 4]u8 = undefined;
    var tag: []const u8 = "";
    var emblema: []const u8 = "";
    if (pg) |gv| {
        // `identity_enabled` false: escondeu a tag. null: a tag vale.
        const on = if (j.get(gv, "identity_enabled")) |x| x != .bool or x.bool else true;
        if (on) {
            tag = limpo(&tb, j.str(j.get(gv, "tag")) orelse "", max_tag);
            if (tag.len > 0) {
                e.tag_servidor = j.id(j.get(gv, "identity_guild_id")) orelse 0;
                const b = j.str(j.get(gv, "badge")) orelse "";
                if (hashValido(b) and e.tag_servidor != 0) emblema = b;
            }
        }
    }
    if (plaq.len == 0 and e.n_cores == 0 and tag.len == 0) return &types.enfeites_vazio;
    const out = gpa.create(types.Enfeites) catch return null;
    out.* = e;
    out.plaquinha = gpa.dupe(u8, plaq) catch "";
    out.tag = gpa.dupe(u8, tag) catch "";
    out.tag_emblema = gpa.dupe(u8, emblema) catch "";
    return out;
}

/// `display_name_styles`: `{font_id, effect_id, colors}`, com 1 a 4 cores válidas (senão
/// fica sem estilo).
fn estilo(e: *types.Enfeites, v: Value) void {
    const cores = j.array(j.get(v, "colors"));
    if (cores.len == 0 or cores.len > e.cores.len) return;
    var tmp: [4]u32 = @splat(0);
    for (cores, 0..) |cv, i| {
        const c = j.int(cv) orelse return;
        if (c < 0 or c > 0xffffff) return;
        tmp[i] = @intCast(c);
    }
    e.cores = tmp;
    e.n_cores = @intCast(cores.len);
    e.fonte = @intCast(std.math.clamp(j.int(j.get(v, "font_id")) orelse 11, 0, 255));
    e.efeito = @intCast(std.math.clamp(j.int(j.get(v, "effect_id")) orelse 1, 0, 255));
}

/// As duas cores do tema de um perfil (`user_profile` ou `guild_member_profile`): null =
/// sem tema (ausente, null, ou que não são duas cores).
pub fn temaDe(meta: ?Value) ?[2]u32 {
    const m = meta orelse return null;
    const arr = j.array(j.get(m, "theme_colors"));
    if (arr.len != 2) return null;
    var out: [2]u32 = undefined;
    for (arr, 0..) |cv, i| {
        const c = j.int(cv) orelse return null;
        if (c < 0 or c > 0xffffff) return null;
        out[i] = @intCast(c);
    }
    return out;
}

/// O efeito de um perfil: `profile_effect.id` (o SKU), ou o de tipo 1 da lista
/// `collectibles`, se vier. 0 = sem (ou vencido).
pub fn efeitoDe(meta: ?Value, now_s: i64) Id {
    const m = meta orelse return 0;
    for (j.array(j.get(m, "collectibles"))) |it| {
        if ((j.int(j.get(it, "type")) orelse -1) != 1) continue;
        if (venceu(j.get(it, "expires_at"), now_s)) continue;
        if (j.id(j.get(it, "sku_id"))) |sku| if (sku != 0) return sku;
    }
    const pe = j.get(m, "profile_effect") orelse return 0;
    if (venceu(j.get(pe, "expires_at"), now_s)) return 0;
    return j.id(j.get(pe, "id")) orelse 0;
}

fn num(v: ?Value, default: u32, max: u32) ?u32 {
    const x = v orelse return default;
    if (x == .null) return default;
    const n = j.int(x) orelse return null;
    if (n < 0 or n > max) return null;
    return @intCast(n);
}

/// Um item de efeito (o `items[]` de um produto da loja): as camadas válidas, em ordem de
/// z, com a mesma escolha das `randomizedSources` em todas (`sorteio`). null = nada que
/// dê para desenhar. Textos com `gpa` (`freeEfeito`).
pub fn efeitoDoItem(gpa: std.mem.Allocator, item: Value, sku: Id, sorteio: u64) ?types.Efeito {
    var camadas: std.ArrayList(types.EfeitoCamada) = .empty;
    defer camadas.deinit(gpa);
    const lista = j.array(j.get(item, "effects"));
    // A mesma escolha em todas as camadas que sorteiam (como o app oficial).
    var escolhas: usize = 0;
    for (lista) |l| {
        const n = j.array(j.get(l, "randomizedSources")).len;
        if (n > 0 and (escolhas == 0 or n < escolhas)) escolhas = n;
    }
    const pick: usize = if (escolhas > 1) @intCast(sorteio % escolhas) else 0;
    for (lista) |l| {
        if (camadas.items.len == max_camadas) break;
        const rs = j.array(j.get(l, "randomizedSources"));
        const src = (if (pick < rs.len) j.str(j.get(rs[pick], "src")) else null) orelse j.str(j.get(l, "src")) orelse continue;
        if (!urlDoCdn(src)) continue;
        const w = num(j.get(l, "width"), tela_efeito[0], 4096) orelse continue;
        const h = num(j.get(l, "height"), tela_efeito[1], 4096) orelse continue;
        const dur = num(j.get(l, "duration"), 0, 120_000) orelse continue;
        const start = num(j.get(l, "start"), 0, 120_000) orelse continue;
        const delay = num(j.get(l, "loopDelay"), 0, 120_000) orelse continue;
        if (w == 0 or h == 0) continue;
        const pos = j.get(l, "position");
        const x = if (pos) |p| j.int(j.get(p, "x")) orelse 0 else 0;
        const y = if (pos) |p| j.int(j.get(p, "y")) orelse 0 else 0;
        const lp = if (j.get(l, "loop")) |v| v == .bool and v.bool else false;
        camadas.append(gpa, .{
            .src = src,
            .loop = lp,
            .x = @intCast(std.math.clamp(x, -4096, 4096)),
            .y = @intCast(std.math.clamp(y, -4096, 4096)),
            .w = @intCast(w),
            .h = @intCast(h),
            .start_ms = start,
            .dur_ms = dur,
            .loop_delay_ms = delay,
            .z = @intCast(std.math.clamp(j.int(j.get(l, "zIndex")) orelse 0, -1000, 1000)),
        }) catch return null;
    }
    const parado_src = j.str(j.get(item, "staticFrameSrc")) orelse j.str(j.get(item, "reducedMotionSrc")) orelse "";
    const parado = if (urlDoCdn(parado_src)) parado_src else "";
    if (camadas.items.len == 0 and parado.len == 0) return null;
    std.sort.insertion(types.EfeitoCamada, camadas.items, {}, struct {
        fn f(_: void, a: types.EfeitoCamada, b: types.EfeitoCamada) bool {
            return a.z < b.z;
        }
    }.f);
    // Tudo copiado: o JSON vai embora com a arena de quem chamou.
    const out = gpa.alloc(types.EfeitoCamada, camadas.items.len) catch return null;
    for (camadas.items, 0..) |cm, n| {
        out[n] = cm;
        out[n].src = gpa.dupe(u8, cm.src) catch {
            for (out[0..n]) |x| gpa.free(x.src);
            gpa.free(out);
            return null;
        };
    }
    var nb: [256]u8 = undefined;
    const nome = limpo(&nb, j.str(j.get(item, "title")) orelse j.str(j.get(item, "accessibilityLabel")) orelse "", 64);
    return .{
        .sku = sku,
        .nome = if (nome.len > 0) gpa.dupe(u8, nome) catch "" else "",
        .parado = if (parado.len > 0) gpa.dupe(u8, parado) catch "" else "",
        .camadas = out,
    };
}

/// O efeito `sku` num produto da loja (GET /collectibles-products/{sku}): o item de tipo
/// 1 com esse SKU, ou o produto inteiro se ele mesmo for o item.
pub fn efeitoDoProduto(gpa: std.mem.Allocator, v: Value, sku: Id, sorteio: u64) ?types.Efeito {
    for (j.array(j.get(v, "items"))) |it| {
        if ((j.int(j.get(it, "type")) orelse -1) != 1) continue;
        if ((j.id(j.get(it, "sku_id")) orelse 0) != sku) continue;
        return efeitoDoItem(gpa, it, sku, sorteio);
    }
    if ((j.int(j.get(v, "type")) orelse -1) == 1 and j.get(v, "effects") != null) return efeitoDoItem(gpa, v, sku, sorteio);
    return null;
}

pub fn freeEfeito(gpa: std.mem.Allocator, e: types.Efeito) void {
    for (e.camadas) |cm| gpa.free(cm.src);
    if (e.camadas.len > 0) gpa.free(e.camadas);
    if (e.nome.len > 0) gpa.free(e.nome);
    if (e.parado.len > 0) gpa.free(e.parado);
}

/// O que a conta tem (GET /users/@me/collectibles-purchases): as decorações, os efeitos e
/// as plaquinhas de cada produto (um pacote traz vários), sem repetir e sem os vencidos.
pub fn colecionaveis(gpa: std.mem.Allocator, v: Value, now_s: i64) ![]types.Colecionavel {
    var out: std.ArrayList(types.Colecionavel) = .empty;
    errdefer out.deinit(gpa);
    errdefer freeColecionaveis(gpa, out.items);
    for (j.array(v)) |prod| {
        if (venceu(j.get(prod, "expires_at"), now_s)) continue;
        const pnome = j.str(j.get(prod, "name")) orelse "";
        for (j.array(j.get(prod, "items"))) |it| {
            if (out.items.len == max_colecionaveis) break;
            const tipo: types.Colecionavel.Tipo = switch (j.int(j.get(it, "type")) orelse -1) {
                0 => .decoracao,
                1 => .efeito,
                2 => .plaquinha,
                else => continue,
            };
            const sku = j.id(j.get(it, "sku_id")) orelse continue;
            if (sku == 0) continue;
            const asset: []const u8 = switch (tipo) {
                .decoracao => if (j.str(j.get(it, "asset"))) |a| (if (hashValido(a)) a else continue) else continue,
                .plaquinha => if (j.str(j.get(it, "asset"))) |a| (if (plaquinhaValida(a)) a else continue) else continue,
                .efeito => blk: {
                    const t = j.str(j.get(it, "thumbnailPreviewSrc")) orelse j.str(j.get(it, "staticFrameSrc")) orelse "";
                    break :blk if (urlDoCdn(t)) t else "";
                },
            };
            const repetido = for (out.items) |x| {
                if (x.tipo == tipo and x.sku == sku) break true;
            } else false;
            if (repetido) continue;
            var nb: [256]u8 = undefined;
            const label = j.str(j.get(it, "label")) orelse j.str(j.get(it, "title")) orelse "";
            const nome = limpo(&nb, if (pnome.len > 0) pnome else label, 64);
            const n_own: []const u8 = if (nome.len > 0) try gpa.dupe(u8, nome) else "";
            errdefer if (n_own.len > 0) gpa.free(n_own);
            const a_own: []const u8 = if (asset.len > 0) try gpa.dupe(u8, asset) else "";
            errdefer if (a_own.len > 0) gpa.free(a_own);
            try out.append(gpa, .{
                .tipo = tipo,
                .sku = sku,
                .nome = n_own,
                .asset = a_own,
                .paleta = if (tipo == .plaquinha) @intFromEnum(perfil_tema.paleta(j.str(j.get(it, "palette")) orelse "")) else 0,
            });
        }
    }
    return out.toOwnedSlice(gpa);
}

pub fn freeColecionaveis(gpa: std.mem.Allocator, list: []const types.Colecionavel) void {
    for (list) |x| {
        if (x.nome.len > 0) gpa.free(x.nome);
        if (x.asset.len > 0) gpa.free(x.asset);
    }
}

// --- Testes ---------------------------------------------------------------------------

fn parse(arena: *std.heap.ArenaAllocator, text: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, arena.allocator(), text, .{});
}

test "enfeites: plaquinha, estilo do nome e tag do servidor" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const u = try parse(&arena,
        \\{"id":"7","username":"ana",
        \\ "collectibles":{"nameplate":{"asset":"nameplates/nameplates_v3/bonsai/","sku_id":"12","label":"Bonsai","palette":"bubble_gum","expires_at":null}},
        \\ "display_name_styles":{"font_id":8,"effect_id":2,"colors":[16711680,255]},
        \\ "primary_guild":{"identity_enabled":true,"identity_guild_id":"55","tag":"ZIG","badge":"abc_12"}}
    );
    const e = enfeites(gpa, u, 1000).?;
    defer e.deinit(gpa);
    try std.testing.expectEqualStrings("nameplates/nameplates_v3/bonsai/", e.plaquinha);
    try std.testing.expectEqual(@as(u8, @intFromEnum(perfil_tema.Paleta.bubble_gum)), e.paleta);
    try std.testing.expectEqual(@as(u8, 8), e.fonte);
    try std.testing.expectEqual(@as(u8, 2), e.efeito);
    try std.testing.expectEqualSlices(u32, &.{ 0xff0000, 0x0000ff }, e.estilo());
    try std.testing.expectEqualStrings("ZIG", e.tag);
    try std.testing.expectEqualStrings("abc_12", e.tag_emblema);
    try std.testing.expectEqual(@as(Id, 55), e.tag_servidor);
}

test "enfeites: ausente mantém, null tira, pedaços estranhos ficam de fora" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    // Um objeto que não fala de nenhum (a presença, o autor de um webhook): mantém.
    try std.testing.expect(enfeites(gpa, try parse(&arena, "{\"id\":\"7\",\"username\":\"a\"}"), 0) == null);
    // Fala e não tem: tira.
    const vazio = enfeites(gpa, try parse(&arena, "{\"id\":\"7\",\"collectibles\":null,\"display_name_styles\":null,\"primary_guild\":null}"), 0).?;
    try std.testing.expect(vazio == &types.enfeites_vazio);
    vazio.deinit(gpa);
    // Só a tag (o resto ausente); a tag escondida não conta.
    const so_tag = enfeites(gpa, try parse(&arena, "{\"primary_guild\":{\"identity_guild_id\":\"5\",\"tag\":\"LONGO\",\"badge\":\"../x\"}}"), 0).?;
    defer so_tag.deinit(gpa);
    try std.testing.expectEqualStrings("LONG", so_tag.tag);
    try std.testing.expectEqualStrings("", so_tag.tag_emblema);
    try std.testing.expectEqualStrings("", so_tag.plaquinha);
    try std.testing.expect(enfeites(gpa, try parse(&arena, "{\"primary_guild\":{\"identity_enabled\":false,\"tag\":\"ZIG\"}}"), 0).? == &types.enfeites_vazio);
    // Tag nula (não reafirmou depois de trocar): sem tag.
    try std.testing.expect(enfeites(gpa, try parse(&arena, "{\"primary_guild\":{\"identity_enabled\":true,\"tag\":null,\"badge\":null}}"), 0).? == &types.enfeites_vazio);
    // Plaquinha com caminho estranho, vencida ou sem SKU; estilo sem cor ou com cor demais.
    const ruins = [_][]const u8{
        "{\"collectibles\":{\"nameplate\":{\"asset\":\"nameplates/../x/\",\"sku_id\":\"2\"}}}",
        "{\"collectibles\":{\"nameplate\":{\"asset\":\"nameplates/x\",\"sku_id\":\"2\"}}}",
        "{\"collectibles\":{\"nameplate\":{\"asset\":\"nameplates/x/\",\"sku_id\":\"2\",\"expires_at\":500}}}",
        "{\"collectibles\":{\"nameplate\":{\"asset\":\"nameplates/x/\"}}}",
        "{\"display_name_styles\":{\"font_id\":3,\"effect_id\":2,\"colors\":[]}}",
        "{\"display_name_styles\":{\"font_id\":3,\"effect_id\":2,\"colors\":[1,2,3,4,5]}}",
        "{\"display_name_styles\":{\"font_id\":3,\"effect_id\":2,\"colors\":[16777216]}}",
        "{\"display_name_styles\":{\"font_id\":3,\"colors\":[\"azul\"]}}",
    };
    for (ruins) |txt| try std.testing.expect(enfeites(gpa, try parse(&arena, txt), 1000).? == &types.enfeites_vazio);
    // Que não venceu ainda e estilo com uma cor só (sem fonte nem efeito: os de sempre).
    const ok = enfeites(gpa, try parse(&arena, "{\"collectibles\":{\"nameplate\":{\"asset\":\"nameplates/x/\",\"sku_id\":\"2\",\"expires_at\":5000,\"palette\":\"nova\"}},\"display_name_styles\":{\"colors\":[65280]}}"), 1000).?;
    defer ok.deinit(gpa);
    try std.testing.expectEqualStrings("nameplates/x/", ok.plaquinha);
    try std.testing.expectEqual(@as(u8, 0), ok.paleta);
    try std.testing.expectEqual(@as(u8, 11), ok.fonte);
    try std.testing.expectEqual(@as(u8, 1), ok.efeito);
    try std.testing.expectEqualSlices(u32, &.{0x00ff00}, ok.estilo());
    // O nome antigo do campo (`clan`).
    const clan = enfeites(gpa, try parse(&arena, "{\"clan\":{\"identity_guild_id\":\"9\",\"tag\":\"AB\",\"badge\":\"h1\"}}"), 0).?;
    defer clan.deinit(gpa);
    try std.testing.expectEqualStrings("AB", clan.tag);
}

test "tema e efeito do perfil, global e do servidor" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const v = try parse(&arena,
        \\{"user_profile":{"bio":"oi","theme_colors":[2047565,3877470],"profile_effect":{"id":"1139323098643333226","expires_at":null}},
        \\ "guild_member_profile":{"theme_colors":[16711680,0],"profile_effect":null}}
    );
    try std.testing.expectEqual(@as(?[2]u32, .{ 0x1f3e4d, 0x3b2a5e }), temaDe(j.get(v, "user_profile")));
    try std.testing.expectEqual(@as(?[2]u32, .{ 0xff0000, 0 }), temaDe(j.get(v, "guild_member_profile")));
    try std.testing.expectEqual(@as(Id, 1139323098643333226), efeitoDe(j.get(v, "user_profile"), 0));
    try std.testing.expectEqual(@as(Id, 0), efeitoDe(j.get(v, "guild_member_profile"), 0));
    // Sem perfil, sem campo, null, uma cor só, cor demais: sem tema.
    try std.testing.expectEqual(@as(?[2]u32, null), temaDe(null));
    for ([_][]const u8{ "{}", "{\"theme_colors\":null}", "{\"theme_colors\":[1]}", "{\"theme_colors\":[1,2,3]}", "{\"theme_colors\":[1,-2]}", "{\"theme_colors\":[1,16777216]}" }) |t|
        try std.testing.expectEqual(@as(?[2]u32, null), temaDe(try parse(&arena, t)));
    // O efeito vencido some; o da lista `collectibles` (tipo 1) vale antes do antigo.
    try std.testing.expectEqual(@as(Id, 0), efeitoDe(try parse(&arena, "{\"profile_effect\":{\"id\":\"5\",\"expires_at\":10}}"), 20));
    try std.testing.expectEqual(@as(Id, 9), efeitoDe(try parse(&arena, "{\"collectibles\":[{\"type\":3,\"sku_id\":\"8\"},{\"type\":1,\"sku_id\":\"9\"}],\"profile_effect\":{\"id\":\"5\"}}"), 0));
}

test "efeito da loja: camadas em ordem de z, sorteio igual em todas, URLs só do CDN" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const v = try parse(&arena,
        \\{"sku_id":"77","type":1,"name":"Brilho","items":[
        \\ {"type":0,"sku_id":"77","asset":"a_x"},
        \\ {"type":1,"sku_id":"77","title":"Brilho","staticFrameSrc":"https://cdn.discordapp.com/assets/content/fixo.png",
        \\  "effects":[
        \\   {"src":"https://cdn.discordapp.com/assets/content/b.png","loop":true,"width":450,"height":880,"duration":2000,"start":500,"loopDelay":1000,"position":{"x":0,"y":0},"zIndex":200},
        \\   {"src":"https://cdn.discordapp.com/assets/content/a.png","loop":false,"width":300,"height":200,"duration":1500,"start":0,"position":{"x":10,"y":-20},"zIndex":100,
        \\    "randomizedSources":[{"src":"https://cdn.discordapp.com/assets/content/r0.png"},{"src":"https://cdn.discordapp.com/assets/content/r1.png"}]},
        \\   {"src":"https://evil.example/x.png","duration":10},
        \\   {"src":"https://cdn.discordapp.com/assets/content/c.png","width":0}
        \\  ]}]}
    );
    const e = efeitoDoProduto(gpa, v, 77, 1).?;
    defer freeEfeito(gpa, e);
    try std.testing.expectEqualStrings("Brilho", e.nome);
    try std.testing.expectEqualStrings("https://cdn.discordapp.com/assets/content/fixo.png", e.parado);
    try std.testing.expectEqual(@as(usize, 2), e.camadas.len);
    // A de z 100 primeiro, com a segunda fonte sorteada.
    try std.testing.expectEqualStrings("https://cdn.discordapp.com/assets/content/r1.png", e.camadas[0].src);
    try std.testing.expectEqual(@as(i16, -20), e.camadas[0].y);
    try std.testing.expectEqual(@as(u16, 300), e.camadas[0].w);
    try std.testing.expect(!e.camadas[0].loop);
    try std.testing.expect(e.camadas[1].loop);
    try std.testing.expectEqual(@as(u32, 1000), e.camadas[1].loop_delay_ms);
    try std.testing.expectEqual(@as(u32, 500), e.camadas[1].start_ms);
    // Outro SKU, nada; um item sem camada e sem imagem parada, nada.
    try std.testing.expect(efeitoDoProduto(gpa, v, 78, 0) == null);
    try std.testing.expect(efeitoDoProduto(gpa, try parse(&arena, "{\"items\":[{\"type\":1,\"sku_id\":\"3\",\"effects\":[]}]}"), 3, 0) == null);
    try std.testing.expect(!urlDoCdn("https://cdn.discordapp.com/"));
    try std.testing.expect(!urlDoCdn("https://cdn.discordapp.com/a b.png"));
    try std.testing.expect(urlDoCdn("https://cdn.discordapp.com/media/v1/collectibles-shop/x.png"));
}

test "o que a conta tem: decorações, efeitos e plaquinhas, sem repetir nem vencidos" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const v = try parse(&arena,
        \\[{"sku_id":"1","type":0,"name":"Chapéu","items":[{"type":0,"sku_id":"1","asset":"a_chapeu","label":"chapéu"}]},
        \\ {"sku_id":"2","type":1000,"name":"Pacote","items":[
        \\   {"type":1,"sku_id":"3","title":"Folhas","thumbnailPreviewSrc":"https://cdn.discordapp.com/assets/content/t.png","effects":[]},
        \\   {"type":2,"sku_id":"4","asset":"nameplates/v3/koi/","palette":"sky","label":"Koi"},
        \\   {"type":3,"sku_id":"5"}]},
        \\ {"sku_id":"1","type":0,"name":"Chapéu","items":[{"type":0,"sku_id":"1","asset":"a_chapeu"}]},
        \\ {"sku_id":"6","type":0,"name":"Velho","expires_at":"2020-01-01T00:00:00+00:00","items":[{"type":0,"sku_id":"6","asset":"v"}]},
        \\ {"sku_id":"7","type":2,"name":"Ruim","items":[{"type":2,"sku_id":"7","asset":"nameplates/../x/"}]}]
    );
    const list = try colecionaveis(gpa, v, 1_800_000_000);
    defer {
        freeColecionaveis(gpa, list);
        gpa.free(list);
    }
    try std.testing.expectEqual(@as(usize, 3), list.len);
    try std.testing.expectEqual(types.Colecionavel.Tipo.decoracao, list[0].tipo);
    try std.testing.expectEqualStrings("a_chapeu", list[0].asset);
    try std.testing.expectEqualStrings("Chapéu", list[0].nome);
    try std.testing.expectEqual(types.Colecionavel.Tipo.efeito, list[1].tipo);
    try std.testing.expectEqual(@as(Id, 3), list[1].sku);
    try std.testing.expectEqualStrings("https://cdn.discordapp.com/assets/content/t.png", list[1].asset);
    try std.testing.expectEqual(types.Colecionavel.Tipo.plaquinha, list[2].tipo);
    try std.testing.expectEqual(@as(u8, @intFromEnum(perfil_tema.Paleta.sky)), list[2].paleta);
    // Nada (ou não é uma lista): vazio.
    const nada = try colecionaveis(gpa, try parse(&arena, "{\"message\":\"401: Unauthorized\"}"), 0);
    try std.testing.expectEqual(@as(usize, 0), nada.len);
}

test "plaquinha e hash" {
    try std.testing.expect(plaquinhaValida("nameplates/nameplates_v3/bonsai/"));
    try std.testing.expect(!plaquinhaValida("nameplates//x/"));
    try std.testing.expect(!plaquinhaValida("assets/x/"));
    try std.testing.expect(!plaquinhaValida("nameplates/x?y=1/"));
    try std.testing.expect(hashValido("a_1f"));
    try std.testing.expect(!hashValido(""));
    try std.testing.expect(!hashValido("a/b"));
}
