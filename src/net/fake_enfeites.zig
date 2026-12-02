//! Os enfeites da demonstração: quem usa plaquinha, estilo do nome, tag do servidor,
//! decoração, tema e efeito do perfil, o que a nossa conta "tem" da loja e o que ela
//! escolhe em Minha conta (guardado aqui, como o Discord guardaria). As imagens são
//! "demo:…" (desenhadas pelo carregador de imagens): nada vai para o CDN.
const std = @import("std");
const types = @import("../core/types.zig");
const conta = @import("../core/conta.zig");
const perfil_tema = @import("../core/perfil_tema.zig");
const i18n = @import("../ui/i18n.zig");
const Id = types.Id;

const alloc = std.heap.c_allocator;

/// Os efeitos da loja de mentira (SKUs fora da faixa dos IDs da demonstração).
pub const efeito_brilho: Id = 900_701;
pub const efeito_petalas: Id = 900_702;
/// Decorações e plaquinhas da loja de mentira.
const deco_skus = [_]Id{ 900_711, 900_712 };
const plaq_skus = [_]Id{ 900_721, 900_722, 900_723 };

const Semente = struct {
    user: Id,
    plaquinha: []const u8 = "",
    paleta: perfil_tema.Paleta = .none,
    fonte: u8 = 11,
    efeito: u8 = 1,
    cores: []const u32 = &.{},
    tag: []const u8 = "",
    emblema: []const u8 = "",
    decoracao: ?[]const u8 = null,
    tema: ?[2]u32 = null,
    perfil_efeito: Id = 0,
};

/// A ana tem tudo (o tema rosa e roxo, o efeito, a plaquinha, o nome em degradê e a
/// tag); a duda, neon, plaquinha e decoração; o brunão, um tema claro, tag e decoração;
/// a mari, plaquinha e o nome "pop".
const sementes = [_]Semente{
    .{ .user = 1001, .plaquinha = "demo:np:1", .paleta = .bubble_gum, .fonte = 3, .efeito = 2, .cores = &.{ 0xff6fb5, 0x9b7bff }, .tag = "ZIG", .emblema = "demo:tag:1", .tema = .{ 0xe0569a, 0x6a4cff }, .perfil_efeito = efeito_brilho },
    .{ .user = 1005, .plaquinha = "demo:np:2", .paleta = .sky, .fonte = 14, .efeito = 3, .cores = &.{0x5ee7ff}, .decoracao = "demo:deco:1", .tema = .{ 0x1f3a4d, 0x3b2a5e }, .perfil_efeito = efeito_petalas },
    .{ .user = 1002, .fonte = 8, .efeito = 4, .cores = &.{0xffb02e}, .tag = "BR", .emblema = "demo:tag:2", .decoracao = "demo:deco:2", .tema = .{ 0xffd27a, 0xff9a62 } },
    .{ .user = 1007, .plaquinha = "demo:np:3", .paleta = .forest, .fonte = 16, .efeito = 5, .cores = &.{0x7ee07e} },
};

/// O que a nossa conta escolheu (começa sem nada; Minha conta muda). Tudo daqui roda
/// na thread do gateway falso, então não precisa de trava.
var meu_tema: ?[2]u32 = null;
var meu_efeito: Id = 0;
var meu_estilo: ?conta.Estilo = null;
var minha_deco: ?Id = null;
var minha_plaq: ?Id = null;
/// Os do perfil do primeiro servidor (só o tema).
var meu_tema_srv: ?[2]u32 = null;

fn semente(user: Id) ?Semente {
    for (sementes) |s| if (s.user == user) return s;
    return null;
}

/// Os enfeites de alguém da demonstração (alocados; null = não tem). `tag_guild`: o
/// servidor da tag (o primeiro da demonstração).
pub fn deUsuario(user: Id, me: Id, tag_guild: Id) ?*const types.Enfeites {
    if (user == me) return meus(tag_guild);
    const s = semente(user) orelse return null;
    const e = alloc.create(types.Enfeites) catch return null;
    e.* = .{ .paleta = @intFromEnum(s.paleta), .fonte = s.fonte, .efeito = s.efeito, .tag_servidor = if (s.tag.len > 0) tag_guild else 0 };
    for (s.cores, 0..) |c, i| e.cores[i] = c;
    e.n_cores = @intCast(s.cores.len);
    e.plaquinha = if (s.plaquinha.len > 0) alloc.dupe(u8, s.plaquinha) catch "" else "";
    e.tag = if (s.tag.len > 0) alloc.dupe(u8, s.tag) catch "" else "";
    e.tag_emblema = if (s.emblema.len > 0) alloc.dupe(u8, s.emblema) catch "" else "";
    return e;
}

/// Os nossos, como estão agora (o "tirou tudo" quando não tem nenhum).
fn meus(tag_guild: Id) ?*const types.Enfeites {
    const e = alloc.create(types.Enfeites) catch return null;
    e.* = .{ .tag_servidor = tag_guild };
    e.tag = alloc.dupe(u8, "LARP") catch "";
    e.tag_emblema = alloc.dupe(u8, "demo:tag:3") catch "";
    if (meu_estilo) |st| {
        e.fonte = st.fonte;
        e.efeito = st.efeito;
        e.n_cores = st.n_cores;
        for (st.slice(), 0..) |c, i| e.cores[i] = c;
    }
    if (minha_plaq) |sku| for (plaq_skus, 0..) |p, i| if (p == sku) {
        e.plaquinha = std.fmt.allocPrint(alloc, "demo:np:{d}", .{i + 1}) catch "";
        e.paleta = @intFromEnum(paletaDa(i));
    };
    return e;
}

fn paletaDa(i: usize) perfil_tema.Paleta {
    return switch (i) {
        0 => .bubble_gum,
        1 => .sky,
        else => .forest,
    };
}

/// A decoração de alguém da demonstração (alocada; null = sem).
pub fn decoracao(user: Id, me: Id) ?[]const u8 {
    if (user == me) {
        const sku = minha_deco orelse return null;
        for (deco_skus, 0..) |d, i| if (d == sku) return std.fmt.allocPrint(alloc, "demo:deco:{d}", .{i + 1}) catch null;
        return null;
    }
    const s = semente(user) orelse return null;
    return alloc.dupe(u8, s.decoracao orelse return null) catch null;
}

/// O tema e o efeito do perfil (`guild` 0 = o global; o do primeiro servidor é só nosso).
pub fn tema(user: Id, me: Id) ?[2]u32 {
    if (user == me) {
        return meu_tema;
    }
    return if (semente(user)) |s| s.tema else null;
}

pub fn temaServidor(user: Id, me: Id) ?[2]u32 {
    if (user != me) return null;
    return meu_tema_srv;
}

pub fn efeito(user: Id, me: Id) Id {
    if (user == me) {
        return meu_efeito;
    }
    return if (semente(user)) |s| s.perfil_efeito else 0;
}

/// O desenho de um efeito da loja de mentira (null = não existe).
pub fn efeitoPronto(sku: Id) ?types.Efeito {
    const brilho = sku == efeito_brilho;
    if (!brilho and sku != efeito_petalas) return null;
    const cam = alloc.alloc(types.EfeitoCamada, 1) catch return null;
    // O brilho toca uma vez; as pétalas caem em volta, em duas voltas.
    cam[0] = if (brilho)
        .{ .src = alloc.dupe(u8, "demo:fx:1") catch "", .dur_ms = 2400 }
    else
        .{ .src = alloc.dupe(u8, "demo:fx:2") catch "", .loop = true, .dur_ms = 2000, .loop_delay_ms = 400 };
    return .{
        .sku = sku,
        .nome = (if (brilho) i18n.allocPrint(alloc, "Brilho", "Sparkles", .{}) else i18n.allocPrint(alloc, "Pétalas", "Petals", .{})) catch "",
        .parado = alloc.dupe(u8, if (brilho) "demo:fxs:1" else "demo:fxs:2") catch "",
        .camadas = cam,
    };
}

/// O que a nossa conta "tem" da loja.
pub fn colecionaveis() ?[]types.Colecionavel {
    const n = deco_skus.len + 2 + plaq_skus.len;
    const list = alloc.alloc(types.Colecionavel, n) catch return null;
    var i: usize = 0;
    for (deco_skus, 0..) |sku, k| {
        const nome = (if (k == 0) i18n.allocPrint(alloc, "Auréola", "Halo", .{}) else i18n.allocPrint(alloc, "Coroa de folhas", "Leaf Crown", .{})) catch "";
        list[i] = .{ .tipo = .decoracao, .sku = sku, .nome = nome, .asset = std.fmt.allocPrint(alloc, "demo:deco:{d}", .{k + 1}) catch "" };
        i += 1;
    }
    list[i] = .{ .tipo = .efeito, .sku = efeito_brilho, .nome = i18n.allocPrint(alloc, "Brilho", "Sparkles", .{}) catch "", .asset = alloc.dupe(u8, "demo:fxs:1") catch "" };
    list[i + 1] = .{ .tipo = .efeito, .sku = efeito_petalas, .nome = i18n.allocPrint(alloc, "Pétalas", "Petals", .{}) catch "", .asset = alloc.dupe(u8, "demo:fxs:2") catch "" };
    i += 2;
    for (plaq_skus, 0..) |sku, k| {
        const nome = (switch (k) {
            0 => i18n.allocPrint(alloc, "Algodão-doce", "Cotton Candy", .{}),
            1 => i18n.allocPrint(alloc, "Céu", "Sky", .{}),
            else => i18n.allocPrint(alloc, "Floresta", "Forest", .{}),
        }) catch "";
        list[i] = .{ .tipo = .plaquinha, .sku = sku, .nome = nome, .asset = std.fmt.allocPrint(alloc, "demo:np:{d}", .{k + 1}) catch "", .paleta = @intFromEnum(paletaDa(k)) };
        i += 1;
    }
    return list;
}

/// O que mudou (como o Discord guardaria): devolve se a mudança é do usuário (o estilo,
/// a decoração e a plaquinha voltam num USER_UPDATE) ou do perfil (o tema e o efeito).
/// false = o corpo não diz nada que dê para guardar.
pub fn salvar(what: conta.Enfeite, guild: Id, body: []const u8) bool {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const v = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), body, .{}) catch return false;
    if (v != .object) return false;
    switch (what) {
        .tema => {
            const t = cores2(v.object.get("theme_colors"));
            if (guild != 0) meu_tema_srv = t else meu_tema = t;
        },
        .efeito => meu_efeito = skuDe(v.object.get("profile_effect_id")) orelse 0,
        .decoracao => minha_deco = skuDe(v.object.get("avatar_decoration_sku_id")),
        .plaquinha => minha_plaq = skuDe(v.object.get("nameplate_sku_id")),
        .estilo => {
            const cores = v.object.get("display_name_colors") orelse return false;
            if (cores != .array or cores.array.items.len == 0) {
                meu_estilo = null;
                return true;
            }
            var st: conta.Estilo = .{ .n_cores = @intCast(@min(cores.array.items.len, 2)) };
            for (cores.array.items[0..st.n_cores], 0..) |cv, i| st.cores[i] = if (cv == .integer) @intCast(std.math.clamp(cv.integer, 0, 0xffffff)) else 0;
            if (v.object.get("display_name_font_id")) |f| if (f == .integer) {
                st.fonte = @intCast(std.math.clamp(f.integer, 1, 255));
            };
            if (v.object.get("display_name_effect_id")) |f| if (f == .integer) {
                st.efeito = @intCast(std.math.clamp(f.integer, 1, 8));
            };
            meu_estilo = st;
        },
    }
    return true;
}

fn cores2(v: ?std.json.Value) ?[2]u32 {
    const x = v orelse return null;
    if (x != .array or x.array.items.len != 2) return null;
    var out: [2]u32 = undefined;
    for (x.array.items, 0..) |cv, i| out[i] = if (cv == .integer) @intCast(std.math.clamp(cv.integer, 0, 0xffffff)) else 0;
    return out;
}

fn skuDe(v: ?std.json.Value) ?Id {
    const x = v orelse return null;
    return switch (x) {
        .string => |s| std.fmt.parseInt(Id, s, 10) catch null,
        else => null,
    };
}

/// Outra demonstração na mesma execução (da thread do gateway falso).
pub fn reset() void {
    meu_tema = null;
    meu_efeito = 0;
    meu_estilo = null;
    minha_deco = null;
    minha_plaq = null;
    meu_tema_srv = null;
}
