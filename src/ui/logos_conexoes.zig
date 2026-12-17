//! Os logotipos das contas ligadas (o perfil e Configurações → Conexões): o desenho do serviço
//! num quadradinho da cor da marca, em branco (ou em preto, quando a marca é clara), que lê
//! igual em qualquer tema e em qualquer cor de perfil. Os desenhos vêm do Simple Icons
//! (CC0-1.0, third_party/simple-icons), numa fonte só com eles (tools/gen_logos_conexoes.py),
//! que entra no atlas como as do texto (ui/fonts.zig, `carregarLogos`): sai nítida em qualquer
//! escala. O serviço que não está lá fica com a letra, e o domínio com um globo.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const icons = @import("icons.zig");
const dados = @import("logos_conexoes_dados.zig");

/// A fonte dos logotipos, dentro do executável.
pub const ttf = @embedFile("logos_conexoes");

pub const Desenho = union(enum) {
    /// A letra do logotipo na fonte (ver `dados.logos`).
    logo: u21,
    globo,
    pessoas,
    letra: []const u8,
};

pub const Visual = struct { cor: u24, desenho: Desenho };

/// O que aparece para o `type` da conta ligada.
pub fn visual(tipo: []const u8) Visual {
    for (dados.logos) |l| if (std.mem.eql(u8, l.tipo, tipo)) return .{ .cor = l.cor, .desenho = .{ .logo = l.cp } };
    // Os do Discord que o Simple Icons não tem.
    const sem = [_]struct { []const u8, u24, Desenho }{
        .{ "domain", 0x4E5D94, .globo },
        .{ "contacts", 0x4E5D94, .pessoas },
        .{ "amazon-music", 0x25D1DA, .{ .letra = "a" } },
        .{ "skype", 0x00AFF0, .{ .letra = "S" } },
        .{ "xbox", 0x107C10, .{ .letra = "X" } },
    };
    for (sem) |s| if (std.mem.eql(u8, s[0], tipo)) return .{ .cor = s[1], .desenho = s[2] };
    return .{ .cor = generico, .desenho = .{ .letra = inicial(tipo) } };
}

/// A cor de um serviço que o app ainda não conhece.
const generico: u24 = 0x4E5D94;

/// A inicial do tipo em maiúscula (um serviço novo do Discord, "letterboxd" → "L").
fn inicial(tipo: []const u8) []const u8 {
    const letras = "ABCDEFGHIJKLMNOPQRSTUVWXYZ";
    if (tipo.len > 0 and std.ascii.isAlphabetic(tipo[0])) {
        const i = std.ascii.toUpper(tipo[0]) - 'A';
        return letras[i .. i + 1];
    }
    return "•";
}

/// Branco ou preto sobre a cor da marca: preto só na marca clara (luminância relativa acima
/// de 0,4, como o verde do Spotify). Nas cores vivas do meio (o laranja do Reddit) o branco
/// é o que a própria marca usa, mesmo com um pouco menos de contraste.
pub fn tinta(cor: u24) u24 {
    const canal = struct {
        fn f(v: u24, shift: u5) f32 {
            const s = @as(f32, @floatFromInt((v >> shift) & 0xff)) / 255;
            return if (s <= 0.04045) s / 12.92 else std.math.pow(f32, (s + 0.055) / 1.055, 2.4);
        }
    }.f;
    const l = 0.2126 * canal(cor, 16) + 0.7152 * canal(cor, 8) + 0.0722 * canal(cor, 0);
    return if (l > 0.4) 0x000000 else 0xFFFFFF;
}

/// O quadradinho do serviço em `r` (um quadrado), com o desenho no meio.
pub fn desenhar(ctx: *const d.Ctx, dl: *c.ImDrawList, tipo: []const u8, r: d.Rect) void {
    const vis = visual(tipo);
    d.rect(dl, r, d.Rgba.hex(vis.cor), @round(r.w * 0.27));
    const tin = d.Rgba.hex(tinta(vis.cor));
    const cx = r.x + r.w / 2;
    const cy = r.y + r.h / 2;
    switch (vis.desenho) {
        .logo => |cp| {
            // Sem a fonte (não deveria acontecer): a inicial, como antes.
            const font = ctx.fonts.logos orelse return letra(ctx, dl, r, tin, inicial(tipo));
            // O desenho ocupa o quadrado da letra inteiro (24×24 no Simple Icons): no meio,
            // em pixel inteiro da tela, para não borrar em 125%.
            const s = @round(r.w * 0.64);
            const fb = @max(ctx.io.*.DisplayFramebufferScale.x, 0.5);
            const x = @round((cx - s / 2) * fb) / fb;
            const y = @round((cy - s / 2) * fb) / fb;
            var b: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(cp, &b) catch return;
            c.ImDrawList_AddTextImFontPtrEx(dl, font, s, d.v(x, y), tin.u(), &b, @as([*]const u8, &b) + n, 0, null);
        },
        .globo => icons.globe(dl, cx, cy, r.w * 0.31, @max(1.2, r.w / 16), tin.u()),
        .pessoas => icons.people(dl, cx, cy, r.w * 0.62 / 24, @max(1.2, r.w / 16), tin.u()),
        .letra => |l| letra(ctx, dl, r, tin, l),
    }
}

fn letra(ctx: *const d.Ctx, dl: *c.ImDrawList, r: d.Rect, tin: d.Rgba, l: []const u8) void {
    const f = ctx.ui.get(.bold);
    const size = @round(r.w * 0.55);
    d.text(dl, f, size, r.x + (r.w - d.width(f, size, l)) / 2, d.centerY(r, size), tin, l);
}

// --- Testes -----------------------------------------------------------------------------

/// O `type` de cada conta ligada que o Discord manda (docs.discord.food, Connection Type).
const tipos_discord = [_][]const u8{
    "amazon-music", "battlenet",   "bluesky",     "bungie",   "contacts", "crunchyroll",     "domain",   "ebay",
    "epicgames",    "facebook",    "github",      "instagram", "leagueoflegends", "mastodon", "paypal",   "playstation",
    "playstation-stg", "reddit",   "roblox",      "riotgames", "samsung", "soundcloud",      "spotify",  "skype",
    "steam",        "tiktok",      "twitch",      "twitter",  "xbox",     "youtube",
};

/// A letra `cp` na tabela cmap (formato 4, a do Windows/Unicode) de `fonte`: o número do
/// desenho, ou 0 se a fonte não tem.
fn glifo(fonte: []const u8, cp: u16) u16 {
    const be = struct {
        fn u16_(b: []const u8, at: usize) u16 {
            return std.mem.readInt(u16, b[at..][0..2], .big);
        }
        fn u32_(b: []const u8, at: usize) u32 {
            return std.mem.readInt(u32, b[at..][0..4], .big);
        }
    };
    const ntab = be.u16_(fonte, 4);
    const cmap: usize = for (0..ntab) |i| {
        const rec = 12 + i * 16;
        if (std.mem.eql(u8, fonte[rec..][0..4], "cmap")) break be.u32_(fonte, rec + 8);
    } else return 0;
    const nsub = be.u16_(fonte, cmap + 2);
    const sub: usize = for (0..nsub) |i| {
        const rec = cmap + 4 + i * 8;
        if (be.u16_(fonte, rec) == 3 and be.u16_(fonte, rec + 2) == 1) break cmap + be.u32_(fonte, rec + 4);
    } else return 0;
    if (be.u16_(fonte, sub) != 4) return 0;
    const segs: usize = be.u16_(fonte, sub + 6) / 2;
    const ends = sub + 14;
    const starts = ends + segs * 2 + 2;
    const deltas = starts + segs * 2;
    const ranges = deltas + segs * 2;
    for (0..segs) |i| {
        if (be.u16_(fonte, ends + i * 2) < cp) continue;
        const start = be.u16_(fonte, starts + i * 2);
        if (start > cp) return 0;
        const delta = be.u16_(fonte, deltas + i * 2);
        const ro = be.u16_(fonte, ranges + i * 2);
        if (ro == 0) return cp +% delta;
        const g = be.u16_(fonte, ranges + i * 2 + ro + (cp - start) * 2);
        return if (g == 0) 0 else g +% delta;
    }
    return 0;
}

test "logos_conexoes: todo tipo de conta ligada do Discord tem logotipo ou desenho próprio" {
    var sem_logo: usize = 0;
    for (tipos_discord) |t| {
        const vis = visual(t);
        switch (vis.desenho) {
            .logo => {},
            else => sem_logo += 1,
        }
        // Nenhum cai no quadradinho genérico de serviço desconhecido.
        try std.testing.expect(!generica(vis));
    }
    // amazon-music, contacts, domain, skype e xbox não estão no Simple Icons.
    try std.testing.expectEqual(5, sem_logo);
    try std.testing.expect(visual("domain").desenho == .globo);
    try std.testing.expect(visual("contacts").desenho == .pessoas);
    // O staging do PlayStation e o X com o nome antigo usam o desenho do serviço.
    try std.testing.expectEqual(visual("playstation").desenho.logo, visual("playstation-stg").desenho.logo);
    try std.testing.expect(visual("twitter").desenho == .logo);
}

test "logos_conexoes: os serviços que as Configurações listam também" {
    const seg = @import("../core/seguranca.zig");
    var com_logo: usize = 0;
    for (seg.tipos_conectaveis) |t| {
        try std.testing.expect(!generica(visual(t)));
        if (visual(t).desenho == .logo) com_logo += 1;
    }
    // Só o Amazon Music e o Xbox ficam com a letra.
    try std.testing.expectEqual(seg.tipos_conectaveis.len - 2, com_logo);
}

/// O quadradinho de um serviço que o app não conhece.
fn generica(vis: Visual) bool {
    return vis.cor == generico and vis.desenho == .letra;
}

test "logos_conexoes: cada letra da tabela está na fonte embutida, sem buraco" {
    var vistos: [dados.desenhos]bool = @splat(false);
    for (dados.logos) |l| {
        try std.testing.expect(l.cp >= 0xE000 and l.cp < 0xE000 + dados.desenhos);
        try std.testing.expect(glifo(ttf, @intCast(l.cp)) != 0);
        vistos[l.cp - 0xE000] = true;
    }
    for (vistos) |v| try std.testing.expect(v);
    // E nada além delas.
    try std.testing.expectEqual(0, glifo(ttf, 0xE000 + dados.desenhos));
    try std.testing.expectEqual(0, glifo(ttf, 'A'));
}

test "logos_conexoes: branco nas marcas escuras e vivas, preto nas claras" {
    try std.testing.expectEqual(0xFFFFFF, tinta(0x181717)); // GitHub
    try std.testing.expectEqual(0xFFFFFF, tinta(0x000000));
    try std.testing.expectEqual(0xFFFFFF, tinta(0xFF4500)); // Reddit
    try std.testing.expectEqual(0xFFFFFF, tinta(0x9146FF)); // Twitch
    try std.testing.expectEqual(0x000000, tinta(0x1ED760)); // Spotify
    try std.testing.expectEqual(0x000000, tinta(0x25D1DA)); // Amazon Music
    try std.testing.expectEqual(0x000000, tinta(0xFFFFFF));
}

test "logos_conexoes: serviço desconhecido fica com a inicial" {
    try std.testing.expectEqualStrings("L", visual("letterboxd").desenho.letra);
    try std.testing.expectEqualStrings("•", visual("").desenho.letra);
    try std.testing.expectEqualStrings("•", visual("1password").desenho.letra);
}
