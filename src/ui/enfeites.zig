//! Os enfeites onde o nome aparece (core/types.zig `Enfeites`): a plaquinha atrás da
//! linha na lista de membros e na de DMs, o estilo do nome do Nitro (fonte, cores e
//! efeito) e a tag do servidor ao lado do nome. Cada um é uma parte do tema
//! (`member.nameplate`, `name.style`, `name.tag`), que pode atenuar ou esconder.
//!
//! Nada aqui anima sozinho: a plaquinha só toca a versão animada com o mouse na linha
//! (e nunca com "Reduzir movimento"), e as cores do nome são fixas.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const parts = @import("parts.zig");
const types = @import("../core/types.zig");
const pt = @import("../core/perfil_tema.zig");
const cores_cargo = @import("../core/cores_cargo.zig");
const widgets = @import("widgets.zig");
const Id = types.Id;

// --- Plaquinha ---------------------------------------------------------------------------

/// A arte da plaquinha: `static.png` parada, `img.png` animada (APNG). A da demonstração
/// já é o endereço.
pub fn plaquinhaUrl(buf: []u8, asset: []const u8, animada: bool) []const u8 {
    if (std.mem.startsWith(u8, asset, "demo:")) return asset;
    return std.fmt.bufPrint(buf, "https://cdn.discordapp.com/assets/collectibles/{s}{s}", .{ asset, if (animada) "img.png" else "static.png" }) catch "";
}

/// O tema do app é escuro? (a cor de fundo da paleta muda com ele, como no Discord.)
fn escuro(ctx: *const d.Ctx) bool {
    return ctx.col(.sidebar).luminance() < 0.3;
}

/// A plaquinha atrás de uma linha (`r`): o fundo na cor da paleta, da metade para a
/// direita, e a arte encostada à direita na altura da linha. Desenhe antes do avatar e
/// do nome. Sem plaquinha, ou com a parte `member.nameplate` em opacidade 0, nada.
pub fn plaquinha(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, u: *const types.User, pst: parts.States) void {
    const e = u.enfeites orelse return;
    if (e.plaquinha.len == 0) return;
    const look = parts.look(ctx, .member_nameplate, pst);
    const k = look.opacity;
    if (k <= 0.01) return;
    const radius = look.radius orelse ctx.th.radius;
    // A linha fica um tico mais forte com o mouse em cima, como no Discord; offline, apagada.
    const a: f32 = (if (pst.hover) @as(f32, 1) else 0.8) * (if (pst.offline and !pst.hover) @as(f32, 0.45) else 1) * k;
    if (pt.corDaPaleta(@enumFromInt(e.paleta), escuro(ctx))) |rgb| {
        const col = d.Rgba.hex(rgb);
        const x0 = r.x + r.w * 0.3;
        // Da transparência à cor, e depois a cor até a borda.
        c.ImDrawList_AddRectFilledMultiColor(dl, d.v(x0, r.y), d.v(r.right() - radius, r.bottom()), col.col(0), col.col(0.32 * a), col.col(0.32 * a), col.col(0));
        d.rectFlags(dl, .{ .x = r.right() - radius * 2, .y = r.y, .w = radius * 2, .h = r.h }, col.alpha(0.32 * a), radius, c.ImDrawFlags_RoundCornersRight);
    }
    // A arte: 16:3 na altura da linha, cortada no que a linha mostra.
    const aw = r.h * 16 / 3;
    const ar: d.Rect = .{ .x = r.right() - aw, .y = r.y, .w = aw, .h = r.h };
    const animada = pst.hover and anim.on(.enfeites) and ctx.st.window_focused;
    var ub: [256]u8 = undefined;
    const scale = ctx.io.*.DisplayFramebufferScale.x;
    const url = plaquinhaUrl(&ub, e.plaquinha, animada);
    const got = ctx.images.getEx(url, aw * scale, r.h * scale, animada);
    const tex = switch (got) {
        .ready => |t| t,
        else => if (animada) switch (ctx.images.getStill(plaquinhaUrl(&ub, e.plaquinha, false), aw * scale, r.h * scale)) {
            .ready => |t| t,
            else => return qa.mark(r, "nameplate:{d}", .{u.id}),
        } else return qa.mark(r, "nameplate:{d}", .{u.id}),
    };
    // A arte mais larga que a linha (lista estreita): só a parte da direita aparece.
    const vis_x = @max(ar.x, r.x);
    const uv0 = (vis_x - ar.x) / aw;
    c.ImDrawList_AddImageRounded(dl, tex.ref, d.v(vis_x, ar.y), d.v(ar.right(), ar.bottom()), d.v(uv0, 0), d.v(1, 1), d.Rgba.white.col(a), radius, c.ImDrawFlags_RoundCornersRight);
    qa.mark(r, "nameplate:{d}", .{u.id});
}

// --- Estilo do nome ----------------------------------------------------------------------

/// O estilo do nome de alguém (null = sem).
pub fn estilo(u: ?*const types.User) ?*const types.Enfeites {
    const x = u orelse return null;
    const e = x.enfeites orelse return null;
    return if (e.n_cores > 0) e else null;
}

/// A fonte do nome com estilo: a família de verdade, se estiver instalada e carregada
/// (um tema pode pedir), ou a parecida que o app já tem (negrito, itálico ou a mono,
/// conforme o jeito de cada uma). Sem estilo, `normal`.
pub fn fonte(ctx: *const d.Ctx, u: ?*const types.User, normal: *c.ImFont) *c.ImFont {
    const e = estilo(u) orelse return normal;
    const f = pt.fonteNome(e.fonte);
    if (f == .padrao) return normal;
    if (ctx.fonts.find(pt.familiaDe(f))) |fam| return fam.get(.bold);
    return switch (f) {
        .padrao => normal,
        .sakura, .headbang => ctx.ui.get(.bold),
        .modern => ctx.ui.get(.semibold),
        .jellybean, .medieval, .vampyre, .monkey_bars, .journal => ctx.ui.get(.italic),
        .bit8, .mainframe => ctx.mono.get(.bold),
        .tempo => ctx.mono.get(.semibold),
    };
}

/// A largura do nome como ele aparece (com a fonte do estilo).
pub fn largura(ctx: *const d.Ctx, u: ?*const types.User, normal: *c.ImFont, size: f32, name: []const u8) f32 {
    return d.width(fonte(ctx, u, normal), size, name);
}

/// Como o nome sai: `vivo` com as cores e o efeito do estilo (no perfil, sempre; nas
/// listas e no chat, com o mouse na linha, como no Discord), senão só a fonte, na
/// `cor` de sempre. `fundo`: onde ele vai, para a cor escolhida continuar legível.
pub const Opts = struct {
    vivo: bool = true,
    fundo: d.Rgba,
    alpha: f32 = 1,
    max_w: f32 = std.math.floatMax(f32),
    /// Os estados da parte `name.style` (o `hover`).
    pst: parts.States = .{},
    /// O degradê do cargo (widgets.nameGradient): o nome sai nele quando o estilo do nome
    /// não está à vista.
    cargo: ?cores_cargo.Cores = null,
};

/// O nome sem o estilo: na `cor` de sempre, ou no degradê do cargo.
fn semEstilo(ctx: *d.Ctx, dl: *c.ImDrawList, font: *c.ImFont, size: f32, x: f32, y: f32, cor: d.Rgba, name: []const u8, o: Opts) f32 {
    const cs = o.cargo orelse return d.textClipped(dl, font, size, x, y, cor, name, o.max_w);
    const start = dl.*.VtxBuffer.Size;
    const nw = d.textClipped(dl, font, size, x, y, cor, name, o.max_w);
    const over = ctx.mouse.x >= x and ctx.mouse.x < x + nw and ctx.mouse.y >= y and ctx.mouse.y < y + size * 1.4;
    widgets.shadeName(ctx, dl, start, x, nw, cor, cs, over);
    return nw;
}

/// Desenha o nome em (x, y) e devolve a largura usada (cortado com "…" em `max_w`).
pub fn nome(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, size: f32, name: []const u8, u: ?*const types.User, normal: *c.ImFont, cor: d.Rgba, o: Opts) f32 {
    const font = fonte(ctx, u, normal);
    const e = estilo(u) orelse return semEstilo(ctx, dl, font, size, x, y, cor.alpha(o.alpha), name, o);
    const k = parts.look(ctx, .name_style, o.pst).opacity;
    if (!o.vivo or k <= 0.01) return semEstilo(ctx, dl, font, size, x, y, cor.alpha(o.alpha), name, o);
    // As cores, legíveis no fundo de onde o nome vai, e já misturadas com a de sempre
    // pelo quanto o tema deixa (`opacity`).
    var cores: [4]u32 = undefined;
    const fx = pt.efeitoNome(e.efeito);
    const n = @min(e.n_cores, @max(pt.coresDoEfeito(fx), 1));
    for (e.cores[0..n], 0..) |rgb, i| {
        const legivel = pt.corDoNomeEm(d.Rgba.hex(rgb), o.fundo, ctx.col(.text));
        cores[i] = hexOf(cor.mix(legivel, k));
    }
    const lista = cores[0..n];
    const base = pt.corNoNome(lista, 0);
    const a = o.alpha;
    const w = @min(d.width(font, size, name), o.max_w);
    const sombra = d.Rgba.black.mix(base, 0.25);
    switch (fx) {
        .neon, .brilho => {
            // O brilho: o nome várias vezes em volta, bem fraco, e o miolo claro por cima.
            const r = @max(1.2, size * 0.09);
            var i: usize = 0;
            while (i < 8) : (i += 1) {
                const ang = std.math.tau * @as(f32, @floatFromInt(i)) / 8;
                const start = dl.*.VtxBuffer.Size;
                _ = d.textClipped(dl, font, size, x + r * @cos(ang), y + r * @sin(ang), base.alpha(0.16 * a * k), name, o.max_w);
                if (fx == .brilho) pinta(dl, start, x, w, lista, 0.16 * a * k, false);
            }
        },
        .toon => {
            // O contorno escuro e a sombra deslocada, como um desenho.
            const r = @max(1, size * 0.06);
            for ([_][2]f32{ .{ -r, 0 }, .{ r, 0 }, .{ 0, -r }, .{ 0, r }, .{ r * 1.6, r * 1.6 } }) |off|
                _ = d.textClipped(dl, font, size, x + off[0], y + off[1], sombra.alpha(0.9 * a * k), name, o.max_w);
        },
        .pop => {
            _ = d.textClipped(dl, font, size, x + @max(1.5, size * 0.1), y + @max(1.5, size * 0.1), sombra.alpha(0.85 * a * k), name, o.max_w);
        },
        else => {},
    }
    const start = dl.*.VtxBuffer.Size;
    const nw = d.textClipped(dl, font, size, x, y, base.alpha(a), name, o.max_w);
    switch (fx) {
        .solido, .toon, .pop => {},
        // O miolo do neon mais claro.
        .neon => pinta(dl, start, x, w, &.{hexOf(base.mix(d.Rgba.white, 0.55 * k))}, a, false),
        .degrade, .brilho => pinta(dl, start, x, w, lista, a, false),
        // O prisma passa por tons entre as cores escolhidas.
        .prisma => {
            var pr: [5]u32 = undefined;
            const c0 = pt.corNoNome(lista, 0);
            const c1 = pt.corNoNome(lista, 1);
            pr[0] = hexOf(c0);
            pr[1] = hexOf(c0.mix(d.Rgba.white, 0.35 * k));
            pr[2] = hexOf(c0.mix(c1, 0.5));
            pr[3] = hexOf(c1.mix(d.Rgba.white, 0.35 * k));
            pr[4] = hexOf(c1);
            pinta(dl, start, x, w, &pr, a, false);
        },
        // O gummy: degradê e a metade de cima de cada letra mais clara (o brilho da bala).
        .gummy => pinta(dl, start, x, w, lista, a, true),
    }
    return nw;
}

fn hexOf(col: d.Rgba) u32 {
    const q = struct {
        fn f(v: f32) u32 {
            return @intFromFloat(std.math.clamp(v, 0, 1) * 255 + 0.5);
        }
    }.f;
    return (q(col.r) << 16) | (q(col.g) << 8) | q(col.b);
}

/// Recolore o que foi desenhado desde o vértice `start` pelo degradê de `cores` ao longo
/// de `w` a partir de `x` (cada letra pega a cor de onde está), com a opacidade `a`.
/// `bala`: os vértices de cima de cada letra ficam mais claros.
fn pinta(dl: *c.ImDrawList, start: c_int, x: f32, w: f32, cores: []const u32, a: f32, bala: bool) void {
    const vb = &dl.*.VtxBuffer;
    if (start >= vb.Size or w <= 0) return;
    const verts = vb.Data[@intCast(start)..@intCast(vb.Size)];
    // A metade de cima das letras: acima do meio da linha toda.
    var y0: f32 = std.math.floatMax(f32);
    var y1: f32 = -std.math.floatMax(f32);
    if (bala) for (verts) |p| {
        y0 = @min(y0, p.pos.y);
        y1 = @max(y1, p.pos.y);
    };
    const meio = (y0 + y1) / 2;
    for (verts) |*p| {
        var col = pt.corNoNome(cores, (p.pos.x - x) / w);
        if (bala and p.pos.y < meio) col = col.mix(d.Rgba.white, 0.45);
        const orig: f32 = @floatFromInt((p.col >> 24) & 0xff);
        p.col = (col.u() & 0x00ff_ffff) | (@as(u32, @intFromFloat(std.math.clamp(orig / 255 * a, 0, 1) * 255)) << 24);
    }
}

// --- Tag do servidor -----------------------------------------------------------------------

/// O emblema da tag no CDN (a da demonstração já é o endereço).
pub fn emblemaUrl(buf: []u8, guild: Id, badge: []const u8) []const u8 {
    if (std.mem.startsWith(u8, badge, "demo:")) return badge;
    return std.fmt.bufPrint(buf, "https://cdn.discordapp.com/guild-tag-badges/{d}/{s}.png?size=32", .{ guild, badge }) catch "";
}

/// A tag de alguém (null = sem, ou o tema esconde).
pub fn tag(ctx: *const d.Ctx, u: ?*const types.User) ?*const types.Enfeites {
    const x = u orelse return null;
    const e = x.enfeites orelse return null;
    if (e.tag.len == 0) return null;
    if (parts.look(ctx, .name_tag, .{}).opacity <= 0.01) return null;
    return e;
}

/// Quanto a tag ocupa depois de um nome (com o espaço antes), 0 sem tag.
pub fn tagLargura(ctx: *const d.Ctx, u: ?*const types.User, size: f32) f32 {
    const e = tag(ctx, u) orelse return 0;
    return 6 + tagW(ctx, e, size);
}

fn tagW(ctx: *const d.Ctx, e: *const types.Enfeites, size: f32) f32 {
    const fs = size * 0.78;
    const ic: f32 = if (e.tag_emblema.len > 0) fs + 3 else 0;
    return 8 + ic + d.width(ctx.ui.get(.bold), fs, e.tag);
}

/// A tag do servidor depois de um nome que termina em `x`, centrada em `cy`: o emblema e
/// as letras numa pílula, com o nome do servidor no tooltip (quando o app o conhece).
/// Devolve o espaço ocupado (0 sem tag). `fundo`/`tinta`: as cores do lugar (o perfil
/// com tema passa as dele).
pub fn desenharTag(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, cy: f32, size: f32, u: ?*const types.User, alpha: f32, cores: ?struct { fundo: d.Rgba, tinta: d.Rgba }) f32 {
    const e = tag(ctx, u) orelse return 0;
    const box: d.Rect = .{ .x = @round(x + 6), .y = @round(cy - size * 0.62), .w = tagW(ctx, e, size), .h = @round(size * 1.24) };
    const hovered = ctx.hovering(box);
    const look = parts.look(ctx, .name_tag, .{ .hover = hovered });
    const a = alpha * look.opacity;
    const radius = look.radius orelse @max(4, ctx.th.radius * 0.6);
    const bg = if (cores) |cs| cs.fundo else parts.colorOr(ctx, look.bg, ctx.col(.text).alpha(if (hovered) 0.13 else 0.08));
    const ink = if (cores) |cs| cs.tinta else parts.colorOr(ctx, look.color, ctx.col(.text).mix(ctx.col(.muted), 0.25));
    d.rect(dl, box, bg.alpha(bg.a * a), radius);
    if (look.border) |b| d.border(dl, box, b.eval(ctx.th.tokenValues()).alpha(a), radius, look.border_width);
    const fs = size * 0.78;
    var tx = box.x + 4;
    if (e.tag_emblema.len > 0) {
        const ir: d.Rect = .{ .x = tx, .y = box.y + (box.h - fs) / 2, .w = fs, .h = fs };
        var ub: [192]u8 = undefined;
        const px = fs * ctx.io.*.DisplayFramebufferScale.x;
        switch (ctx.images.getStill(emblemaUrl(&ub, e.tag_servidor, e.tag_emblema), px, px)) {
            .ready => |t| c.ImDrawList_AddImageEx(dl, t.ref, d.v(ir.x, ir.y), d.v(ir.right(), ir.bottom()), d.v(0, 0), d.v(1, 1), d.Rgba.white.col(a)),
            else => {},
        }
        tx += fs + 3;
    }
    d.text(dl, ctx.ui.get(.bold), fs, tx, box.y + (box.h - fs * 1.2) / 2, ink.alpha(a), e.tag);
    qa.mark(box, "server-tag:{d}", .{if (u) |x2| x2.id else 0});
    parts.mark(box, .name_tag, .{ .hover = hovered });
    if (hovered) {
        var tb: [160]u8 = undefined;
        const g = ctx.store.guild(e.tag_servidor);
        const tip = if (g) |gg| i18n.fmt(&tb, "Tag do servidor: {s}", "Server Tag: {s}", .{gg.name}) else i18n.tr("Tag do servidor", "Server Tag");
        d.tip(ctx, box, tip, true);
    }
    return 6 + box.w;
}

// --- Coroa do dono ------------------------------------------------------------------------

/// A coroa do dono do servidor depois do nome, na lista de membros (como no Discord), com
/// o tooltip. Devolve o espaço ocupado.
pub fn coroa(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, cy: f32, size: f32, alpha: f32) f32 {
    const ouro = d.Rgba.hex(0xf0b232).alpha(alpha);
    const bx = @round(x + 5);
    const h = size * 0.62;
    const top = cy - h / 2;
    const base = cy + h / 2;
    // Três pontas e a faixa de baixo.
    c.ImDrawList_AddTriangleFilled(dl, d.v(bx, base - h * 0.28), d.v(bx + size * 0.18, top), d.v(bx + size * 0.36, base - h * 0.28), ouro.u());
    c.ImDrawList_AddTriangleFilled(dl, d.v(bx + size * 0.26, base - h * 0.28), d.v(bx + size * 0.5, top - h * 0.12), d.v(bx + size * 0.74, base - h * 0.28), ouro.u());
    c.ImDrawList_AddTriangleFilled(dl, d.v(bx + size * 0.64, base - h * 0.28), d.v(bx + size * 0.82, top), d.v(bx + size, base - h * 0.28), ouro.u());
    d.rect(dl, .{ .x = bx, .y = base - h * 0.32, .w = size, .h = h * 0.32 }, ouro, 1);
    const r: d.Rect = .{ .x = bx, .y = top - 2, .w = size, .h = h + 4 };
    qa.mark(r, "owner-crown", .{});
    if (ctx.hovering(r)) d.tip(ctx, r, i18n.tr("Dono do servidor", "Server Owner"), true);
    return size + 5;
}

/// A pessoa é dona do servidor `guild`?
pub fn dono(ctx: *const d.Ctx, guild: Id, user: Id) bool {
    if (guild == 0) return false;
    const g = ctx.store.guild(guild) orelse return false;
    return g.owner != 0 and g.owner == user;
}
