//! Peças pequenas reaproveitadas por vários componentes.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const anim = @import("anim.zig");
const types = @import("../core/types.zig");
const i18n = @import("i18n.zig");
const qa = @import("qa.zig");
const images_mod = @import("images.zig");
const imagem_mostrada = @import("../core/imagem_mostrada.zig");
const cores_cargo = @import("../core/cores_cargo.zig");

pub const Shape = enum { circle, squircle, square };

pub fn shapeOf(s: []const u8) Shape {
    return std.meta.stringToEnum(Shape, s) orelse .circle;
}

pub fn shapeRadius(shape: Shape, size: f32) f32 {
    return switch (shape) {
        .circle => size / 2,
        .squircle => size * 0.32,
        .square => size * 0.12,
    };
}

pub fn statusColor(ctx: *const d.Ctx, s: types.Status) d.Rgba {
    return switch (s) {
        .online => ctx.col(.online),
        .idle => ctx.col(.idle),
        .dnd => ctx.col(.dnd),
        .offline => ctx.col(.faint),
    };
}

/// Onde fica cada imagem no CDN do Discord. Na demonstração o "hash" já é
/// a URL (demo:…), gerada pelo cache sem rede.
pub const Cdn = enum { avatar, guild, group };

pub fn cdnUrl(buf: []u8, kind: Cdn, id: types.Id, hash: []const u8) []const u8 {
    return cdnSized(buf, kind, id, hash, 128);
}

/// A mesma imagem no tamanho que o visualizador mostra (o CDN dá o que tiver,
/// até esse tamanho).
pub fn cdnFull(buf: []u8, kind: Cdn, id: types.Id, hash: []const u8) []const u8 {
    return cdnSized(buf, kind, id, hash, 1024);
}

fn cdnSized(buf: []u8, kind: Cdn, id: types.Id, hash: []const u8, size: u16) []const u8 {
    // A demonstração e a foto de um webhook (que mora no ID dele) já são a URL.
    if (std.mem.startsWith(u8, hash, "demo:") or std.mem.startsWith(u8, hash, "https://")) return hash;
    // A foto do perfil de um servidor já vem com o caminho inteiro (types.Face).
    if (std.mem.startsWith(u8, hash, "guilds/")) return std.fmt.bufPrint(buf, "https://cdn.discordapp.com/{s}.png?size={d}", .{ hash, size }) catch "";
    const dir = switch (kind) {
        .avatar => "avatars",
        .guild => "icons",
        .group => "channel-icons",
    };
    // PNG mesmo para os animados (a_…): o primeiro quadro basta aqui.
    return std.fmt.bufPrint(buf, "https://cdn.discordapp.com/{s}/{d}/{s}.png?size={d}", .{ dir, id, hash, size }) catch "";
}

/// Banner (de servidor ou de pessoa: ficam no mesmo lugar) em tamanho cheio.
pub fn bannerFull(buf: []u8, id: types.Id, hash: []const u8) []const u8 {
    if (std.mem.startsWith(u8, hash, "demo:")) return hash;
    // O banner do perfil de um servidor (guilds/{servidor}/users/{pessoa}/banners/{hash}).
    if (std.mem.startsWith(u8, hash, "guilds/")) return std.fmt.bufPrint(buf, "https://cdn.discordapp.com/{s}.png?size=4096", .{hash}) catch "";
    return std.fmt.bufPrint(buf, "https://cdn.discordapp.com/banners/{d}/{s}.png?size=4096", .{ id, hash }) catch "";
}

/// Banner (ou splash) de um servidor.
pub fn bannerUrl(buf: []u8, guild: types.Id, hash: []const u8, splash: bool) []const u8 {
    if (std.mem.startsWith(u8, hash, "demo:")) return hash;
    return std.fmt.bufPrint(buf, "https://cdn.discordapp.com/{s}/{d}/{s}.png?size=600", .{ if (splash) "splashes" else "banners", guild, hash }) catch "";
}

/// Desenha uma imagem do cache recortada com cantos arredondados.
/// Retorna false enquanto ela não chegou (quem chama desenha o substituto).
pub var no_pics = false;
pub var square_pics = false;

pub fn picture(ctx: *d.Ctx, dl: *c.ImDrawList, url: []const u8, r: d.Rect, radius: f32, alpha: f32) bool {
    return pictureAt(ctx, dl, url, r, radius, alpha, 0);
}

/// Como `picture`, pedindo a imagem em `request` px (0 = no tamanho de `r`) e
/// escalando no desenho: o tamanho na tela pode mudar sem um pedido novo.
pub fn pictureAt(ctx: *d.Ctx, dl: *c.ImDrawList, url: []const u8, r: d.Rect, radius: f32, alpha: f32, request: f32) bool {
    if (url.len == 0) return false;
    if (no_pics) return false;
    const scale = ctx.io.*.DisplayFramebufferScale.x;
    const rw = if (request > 0) request else r.w;
    const rh = if (request > 0) request else r.h;
    switch (ctx.images.getStill(url, rw * scale, rh * scale)) {
        .ready => |t| {
            drawPicture(ctx, dl, t, r, radius, alpha);
            return true;
        },
        else => return false,
    }
}

fn drawPicture(ctx: *d.Ctx, dl: *c.ImDrawList, t: images_mod.Tex, r: d.Rect, radius: f32, alpha: f32) void {
    const scale = ctx.io.*.DisplayFramebufferScale.x;
    // Em pixel inteiro: cada ponto da textura cai num ponto da tela, sem borrar.
    const x0 = @round(r.x * scale) / scale;
    const y0 = @round(r.y * scale) / scale;
    const x1 = x0 + @round(r.w * scale) / scale;
    const y1 = y0 + @round(r.h * scale) / scale;
    if (square_pics) c.ImDrawList_AddImageEx(dl, t.ref, d.v(x0, y0), d.v(x1, y1), d.v(0, 0), d.v(1, 1), d.Rgba.white.col(alpha)) else c.ImDrawList_AddImageRounded(dl, t.ref, d.v(x0, y0), d.v(x1, y1), d.v(0, 0), d.v(1, 1), d.Rgba.white.col(alpha), radius, 0);
}

/// A última imagem que cada ícone de servidor mostrou (core/imagem_mostrada.zig).
pub var shown_icons: imagem_mostrada.Shown = .{};

/// Como `pictureAt` (pedida sempre em `request` px), para um ícone que não pode piscar:
/// enquanto a imagem de agora carrega (outro tamanho, outro hash), fica a última que `id`
/// mostrou, e a sigla só aparece para quem nunca teve imagem pronta.
pub fn pictureKept(ctx: *d.Ctx, dl: *c.ImDrawList, id: types.Id, url: []const u8, r: d.Rect, radius: f32, alpha: f32, request: f32) bool {
    if (url.len == 0 or no_pics) return false;
    const Look = struct {
        images: *images_mod.Cache,
        pub fn ready(l: @This(), u: []const u8, px: f32) ?images_mod.Tex {
            return switch (l.images.getStill(u, px, px)) {
                .ready => |t| t,
                else => null,
            };
        }
        pub fn peek(l: @This(), u: []const u8, px: f32) ?images_mod.Tex {
            return l.images.peekStill(u, px, px);
        }
    };
    const px = request * ctx.io.*.DisplayFramebufferScale.x;
    const t = shown_icons.pick(images_mod.Tex, id, url, px, Look{ .images = ctx.images }) orelse return false;
    drawPicture(ctx, dl, t, r, radius, alpha);
    return true;
}

/// Cor do nome de alguém: a do cargo no servidor (como no Discord), a do
/// tema na demonstração, ou a do texto quando não tem cargo com cor.
pub fn nameColor(ctx: *const d.Ctx, guild: types.Id, user_id: types.Id) d.Rgba {
    if (!ctx.st.settings.role_colors) return ctx.col(.text);
    const rgb = ctx.store.nameColor(guild, user_id);
    if (rgb != 0) return d.Rgba.hex(rgb).mix(ctx.col(.text), 0.12);
    if (ctx.store.demo) if (ctx.store.user(user_id)) |u| return ctx.th.role(u.role).mix(ctx.col(.text), 0.2);
    return ctx.col(.text);
}

// --- Cor de cargo em degradê ----------------------------------------------------------------

/// As cores do cargo que pinta o nome de alguém, quando ele é um degradê (o recurso de cores
/// de cargo melhoradas): o mais alto com cor, como no `nameColor`. null = cor única. Sem
/// nenhum cargo em degradê na sessão, nem procura.
pub fn nameGradient(ctx: *const d.Ctx, guild: types.Id, user_id: types.Id) ?cores_cargo.Cores {
    if (!ctx.store.algum_degrade or guild == 0 or !ctx.st.settings.role_colors) return null;
    const m = ctx.store.memberInfo(guild, user_id) orelse return null;
    if (m.color == 0) return null;
    return for (m.roleSlice()) |rid| {
        const r = ctx.store.roles.get(rid) orelse continue;
        if (r.color != 0) break roleGradient(r);
    } else null;
}

pub fn roleGradient(r: types.Role) ?cores_cargo.Cores {
    const cs: cores_cargo.Cores = .{ .primaria = r.color, .secundaria = r.color2, .terciaria = r.color3 };
    return if (cs.degrade()) cs else null;
}

/// O holográfico brilha (o degradê corre) com o mouse em cima, como no Discord, e fica
/// parado com "Reduzir movimento" ou as animações de enfeites desligadas.
fn faseHolo(cs: cores_cargo.Cores, sob_mouse: bool) f32 {
    if (!cs.holografico() or !sob_mouse or !anim.on(.enfeites)) return 0;
    anim.every(33);
    return @as(f32, @floatFromInt(@mod(anim.now_ms, 2400))) / 2400;
}

/// Pinta pelo degradê do cargo o que foi desenhado desde o vértice `start` (um nome em `x`,
/// com `w` de largura): só os vértices na cor `base` (a do nome), e não um emoji colorido
/// no meio dele. A cor de cada parada vai com o mesmo tanto da do texto que `nameColor` põe,
/// e o alfa de cada vértice fica. Uma volta pelos vértices do nome, sem alocar nada.
pub fn shadeName(ctx: *const d.Ctx, dl: *c.ImDrawList, start: c_int, x: f32, w: f32, base: d.Rgba, cs: cores_cargo.Cores, sob_mouse: bool) void {
    const vb = &dl.*.VtxBuffer;
    if (start >= vb.Size or w <= 0) return;
    const alvo = base.u() & 0x00ff_ffff;
    const fase = faseHolo(cs, sob_mouse);
    const texto = ctx.col(.text);
    for (vb.Data[@intCast(start)..@intCast(vb.Size)]) |*p| {
        if (p.col & 0x00ff_ffff != alvo) continue;
        const rgb = cores_cargo.corEm(cs, cores_cargo.correr((p.pos.x - x) / w, fase));
        const col = d.Rgba.hex(rgb).mix(texto, 0.12);
        p.col = (col.u() & 0x00ff_ffff) | (p.col & 0xff00_0000);
    }
}

/// `d.textClipped` de um nome na cor `col`, no degradê do cargo de `user_id` quando ele tem
/// um. Quem pinta o nome de outra cor (o balão da própria mensagem) passa `guild` 0.
pub fn nameText(ctx: *const d.Ctx, dl: *c.ImDrawList, font: *c.ImFont, size: f32, x: f32, y: f32, col: d.Rgba, guild: types.Id, user_id: types.Id, name: []const u8, max_w: f32) f32 {
    const cs = nameGradient(ctx, guild, user_id) orelse return d.textClipped(dl, font, size, x, y, col, name, max_w);
    const start = dl.*.VtxBuffer.Size;
    const nw = d.textClipped(dl, font, size, x, y, col, name, max_w);
    const over = ctx.mouse.x >= x and ctx.mouse.x < x + nw and ctx.mouse.y >= y and ctx.mouse.y < y + size * 1.4;
    shadeName(ctx, dl, start, x, nw, col, cs, over);
    return nw;
}

/// A bolinha da cor de um cargo (perfil, listas de cargos): em degradê quando ele tem um.
pub fn roleDot(ctx: *const d.Ctx, dl: *c.ImDrawList, cx: f32, cy: f32, r: f32, role: types.Role, sem_cor: d.Rgba) void {
    const base = if (role.color != 0) d.Rgba.hex(role.color) else sem_cor;
    const cs = roleGradient(role) orelse return d.circle(dl, cx, cy, r, base);
    const start = dl.*.VtxBuffer.Size;
    d.circle(dl, cx, cy, r, base);
    const vb = &dl.*.VtxBuffer;
    _ = ctx;
    for (vb.Data[@intCast(start)..@intCast(vb.Size)]) |*p| {
        const rgb = cores_cargo.corEm(cs, (p.pos.x - (cx - r)) / (2 * r));
        p.col = (d.Rgba.hex(rgb).u() & 0x00ff_ffff) | (p.col & 0xff00_0000);
    }
}

/// Para o QA: o nome que apareceu num lugar ("nome:member:1001:Aninha").
pub fn markName(r: d.Rect, comptime place: []const u8, user_id: types.Id, name: []const u8) void {
    qa.mark(r, "nome:" ++ place ++ ":{d}:{s}", .{ user_id, d.utf8Prefix(name, 20) });
}

/// Avatar: a foto da pessoa; sem foto (ou enquanto baixa), a inicial
/// sobre a cor do cargo.
pub fn avatar(ctx: *d.Ctx, dl: *c.ImDrawList, cx: f32, cy: f32, size: f32, user_id: types.Id, shape: Shape, ring: ?d.Rgba, alpha: f32) void {
    avatarIn(ctx, dl, 0, cx, cy, size, user_id, shape, ring, alpha);
}

/// O avatar de alguém num servidor: a foto do perfil de lá, quando tem
/// (`guild` 0 = DM ou grupo: a global).
pub fn avatarIn(ctx: *d.Ctx, dl: *c.ImDrawList, guild: types.Id, cx: f32, cy: f32, size: f32, user_id: types.Id, shape: Shape, ring: ?d.Rgba, alpha: f32) void {
    avatarAt(ctx, dl, guild, cx, cy, size, user_id, shape, ring, alpha, .{});
}

/// `animate` false deixa a decoração parada mesmo grande (a tela da call não acorda
/// o app a cada quadro da moldura); `request` pede a foto num tamanho fixo (ver
/// `pictureAt`).
pub const AvatarOpts = struct {
    animate: bool = true,
    request: f32 = 0,
    /// A decoração no lugar da de verdade (a prévia de Minha conta): "" = sem.
    deco: ?[]const u8 = null,
};

/// A decoração no CDN (`size` 160 animada nos avatares grandes, 96 parada nos outros). A
/// da demonstração já é o endereço.
pub fn decoUrl(buf: []u8, asset: []const u8, big: bool) []const u8 {
    if (std.mem.startsWith(u8, asset, "demo:")) return asset;
    return std.fmt.bufPrint(buf, "https://cdn.discordapp.com/avatar-decoration-presets/{s}.png?size={d}&passthrough={s}", .{ asset, @as(u32, if (big) 160 else 96), if (big) "true" else "false" }) catch "";
}

/// A URL da foto de alguém num servidor ("" = sem foto: vai a inicial).
pub fn avatarUrl(ctx: *const d.Ctx, buf: []u8, guild: types.Id, user_id: types.Id) []const u8 {
    const server = if (ctx.store.face(guild, user_id)) |f| f.avatar else null;
    const hash = server orelse (if (ctx.store.user(user_id)) |x| x.avatar else null) orelse return "";
    return cdnUrl(buf, .avatar, user_id, hash);
}

/// Como `avatarIn`, com as opções de `AvatarOpts`.
pub fn avatarAt(ctx: *d.Ctx, dl: *c.ImDrawList, guild: types.Id, cx: f32, cy: f32, size: f32, user_id: types.Id, shape: Shape, ring: ?d.Rgba, alpha: f32, opt: AvatarOpts) void {
    const u = ctx.store.user(user_id);
    const role: u8 = if (u) |x| x.role else 0;
    const base = ctx.th.role(role);
    const r = size / 2;
    const rr: d.Rect = .{ .x = cx - r, .y = cy - r, .w = size, .h = size };
    var ub: [160]u8 = undefined;
    if (ctx.store.face(guild, user_id)) |f| if (f.avatar != null) qa.mark(rr, "avatar-srv:{d}", .{user_id});
    const url = avatarUrl(ctx, &ub, guild, user_id);
    if (!pictureAt(ctx, dl, url, rr, shapeRadius(shape, size), alpha, opt.request)) {
        if (url.len > 0) qa.mark(rr, "avatar-letter:{d}", .{user_id});
        d.rect(dl, rr, base.mix(ctx.col(.surface), 0.28).alpha(alpha), shapeRadius(shape, size));
        var up: [8]u8 = undefined;
        const name = ctx.store.nameIn(guild, user_id) orelse "?";
        const initial = d.upper(&up, d.firstGlyph(name));
        const fs = size * 0.45;
        const font = ctx.ui.get(.semibold);
        const tw = d.width(font, fs, initial);
        d.text(dl, font, fs, cx - tw / 2, cy - fs * 0.6, d.Rgba.white.alpha(0.92 * alpha), initial);
    }

    // Decoração (moldura da loja do Discord): anima só nos avatares grandes.
    const deco_asset: ?[]const u8 = opt.deco orelse if (u) |x| x.decoration else null;
    if (size >= 30) if (deco_asset) |asset| if (asset.len > 0) {
        var db: [192]u8 = undefined;
        const big = size >= 64;
        const deco_url = decoUrl(&db, asset, big);
        const ds = size * 1.2;
        const dr: d.Rect = .{ .x = cx - ds / 2, .y = cy - ds / 2, .w = ds, .h = ds };
        const scale = ctx.io.*.DisplayFramebufferScale.x;
        // Com a foto num tamanho fixo (a tela da call), a moldura também: sem pedido novo
        // a cada tamanho.
        const dreq = if (opt.request > 0) opt.request * 1.2 else ds;
        if (!no_pics) switch (ctx.images.getEx(deco_url, dreq * scale, dreq * scale, big and opt.animate and ctx.st.window_focused and anim.on(.enfeites))) {
            .ready => |t| c.ImDrawList_AddImageEx(dl, t.ref, d.v(dr.x, dr.y), d.v(dr.right(), dr.bottom()), d.v(0, 0), d.v(1, 1), d.Rgba.white.col(alpha)),
            else => {},
        };
    };

    const ring_col = ring orelse return;
    const status = if (u) |x| x.status else .offline;
    // Configurações → Aparência: status como anel em volta da foto.
    if (ctx.st.settings.status_ring) {
        const t = @max(2, size * 0.07);
        const out = rr.inset(-t * 0.5 - 1, -t * 0.5 - 1);
        const col = if (status == .offline) ctx.col(.faint).alpha(0.6 * alpha) else statusColor(ctx, status).alpha(alpha);
        c.ImDrawList_AddRectEx(dl, d.v(out.x, out.y), d.v(out.right(), out.bottom()), col.u(), shapeRadius(shape, out.w), t, 0);
        return;
    }
    const sr = size * 0.15;
    const sx = cx + r * 0.72;
    const sy = cy + r * 0.72;
    d.circle(dl, sx, sy, sr + @max(2, size * 0.06), ring_col);
    d.circle(dl, sx, sy, sr, statusColor(ctx, status).alpha(alpha));
    switch (status) {
        .idle => d.circle(dl, sx - sr * 0.45, sy - sr * 0.45, sr * 0.62, ring_col),
        .dnd => d.rect(dl, .{ .x = sx - sr * 0.55, .y = sy - sr * 0.17, .w = sr * 1.1, .h = sr * 0.34 }, ring_col, sr * 0.17),
        .offline => d.circle(dl, sx, sy, sr * 0.45, ring_col),
        .online => {},
    }
}

// --- Etiqueta de bot -------------------------------------------------------------

const tag_gap: f32 = 6;
const tag_size: f32 = 10;

fn tagWidth(ctx: *const d.Ctx, u: *const types.User, tty: bool) f32 {
    if (tty) return d.width(ctx.mono.get(.bold), ctx.th.font_size - 1, tagText(u));
    return 10 + (if (u.verified_bot) @as(f32, 11) else 0) + d.width(ctx.ui.get(.bold), tag_size, "BOT");
}

/// Nos temas de terminal a etiqueta é texto, como o resto da tela.
fn tagText(u: *const types.User) []const u8 {
    return if (u.verified_bot) "[BOT ✓]" else "[BOT]";
}

/// O texto para quem monta uma linha inteira de terminal (" [BOT]"; "" para quem não é bot).
pub fn botSuffix(u: ?*const types.User) []const u8 {
    const x = u orelse return "";
    if (!x.bot) return "";
    return if (x.verified_bot) " [BOT ✓]" else " [BOT]";
}

/// Quanto a etiqueta ocupa depois de um nome (0 para quem não é bot).
pub fn botTagSpace(ctx: *const d.Ctx, u: ?*const types.User, tty: bool) f32 {
    const x = u orelse return 0;
    if (!x.bot) return 0;
    return tag_gap + tagWidth(ctx, x, tty);
}

/// A etiqueta de bot logo depois de um nome que termina em `x`, centrada em `cy`.
/// Retorna o espaço que ocupou (0 para quem não é bot). Bot verificado leva o ✓.
pub fn botTag(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, cy: f32, u: ?*const types.User, tty: bool, alpha: f32) f32 {
    const who = u orelse return 0;
    if (!who.bot) return 0;
    const tw = tagWidth(ctx, who, tty);
    const tx = @round(x + tag_gap);
    if (tty) {
        const fs = ctx.th.font_size - 1;
        d.text(dl, ctx.mono.get(.bold), fs, tx, cy - fs * 0.6, ctx.col(.accent).alpha(alpha), tagText(who));
        qa.mark(.{ .x = tx, .y = cy - 8, .w = tw, .h = 16 }, "bot-tag:{d}", .{who.id});
        return tag_gap + tw;
    }
    const h = @round(@max(15, tag_size * d.text_scale * 1.2 + 3));
    const r: d.Rect = .{ .x = tx, .y = @round(cy - h / 2), .w = tw, .h = h };
    const ink = ctx.col(.accent_text).alpha(alpha);
    d.rect(dl, r, ctx.col(.accent).alpha(alpha), 4);
    var text_x = r.x + 5;
    if (who.verified_bot) {
        // O ✓ desenhado: em qualquer fonte, sem depender de ela ter o caractere.
        const my = r.y + r.h / 2;
        d.line(dl, text_x, my, text_x + 2.5, my + 2.5, ink, 1.5);
        d.line(dl, text_x + 2.5, my + 2.5, text_x + 7.5, my - 3, ink, 1.5);
        text_x += 11;
        qa.mark(r, "bot-verified:{d}", .{who.id});
    }
    d.text(dl, ctx.ui.get(.bold), tag_size, text_x, d.centerY(r, tag_size), ink, "BOT");
    qa.mark(r, "bot-tag:{d}", .{who.id});
    return tag_gap + tw;
}

/// A coluna de nomes do modo IRC é estreita demais para a etiqueta: lá vai só um
/// sinal antes do nome, e a dica diz o que é. Quanto ele ocupa (0 para quem não é bot).
pub fn botMarkSpace(font: *c.ImFont, size: f32, u: ?*const types.User) f32 {
    const x = u orelse return 0;
    if (!x.bot) return 0;
    return d.width(font, size, "⚙") + 3;
}

pub fn botMark(ctx: *d.Ctx, dl: *c.ImDrawList, font: *c.ImFont, size: f32, x: f32, y: f32, h: f32, u: ?*const types.User, alpha: f32) void {
    const who = u orelse return;
    if (!who.bot) return;
    d.text(dl, font, size, x, y + (h - size * 1.2) / 2, ctx.col(.accent).alpha(alpha), "⚙");
    const r: d.Rect = .{ .x = x, .y = y, .w = d.width(font, size, "⚙"), .h = h };
    qa.mark(r, "bot-tag:{d}", .{who.id});
    d.tip(ctx, r, if (who.verified_bot) i18n.tr("Bot verificado", "Verified bot") else i18n.tr("Bot", "Bot"), ctx.hovering(r));
}

pub fn statusGlyph(s: types.Status) []const u8 {
    return switch (s) {
        .online => "●",
        .idle => "◐",
        .dnd => "⊘",
        .offline => "○",
    };
}

pub const LocalTime = struct { year: i32, month: u8, day: u8, hour: u8, minute: u8, day_index: i64 };

/// Segundos a somar ao UTC para ter a hora local nesse instante.
pub fn utcOffset(unix_s: i64) i64 {
    var dt: c.SDL_DateTime = undefined;
    _ = c.SDL_TimeToDateTime(unix_s *| 1_000_000_000, &dt, true);
    return dt.utc_offset;
}

pub fn localTime(unix_s: i64) LocalTime {
    var dt: c.SDL_DateTime = undefined;
    _ = c.SDL_TimeToDateTime(unix_s *| 1_000_000_000, &dt, true);
    // Índice do dia no fuso local, para comparar "hoje"/"ontem".
    const offset: i64 = dt.utc_offset;
    return .{
        .year = dt.year,
        .month = @intCast(dt.month),
        .day = @intCast(dt.day),
        .hour = @intCast(dt.hour),
        .minute = @intCast(dt.minute),
        .day_index = @divFloor(unix_s + offset, 86400),
    };
}

pub const months = [_][]const u8{ "janeiro", "fevereiro", "março", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro", "novembro", "dezembro" };
pub const months_en = [_][]const u8{ "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" };
pub const months_ja = [_][]const u8{ "1月", "2月", "3月", "4月", "5月", "6月", "7月", "8月", "9月", "10月", "11月", "12月" };
/// No genitivo, como na data: "9 ноября 2026 г.".
pub const months_ru = [_][]const u8{ "января", "февраля", "марта", "апреля", "мая", "июня", "июля", "августа", "сентября", "октября", "ноября", "декабря" };

/// Nome do mês (1..12) no idioma da interface.
pub fn monthName(m: anytype) []const u8 {
    const i: usize = @intCast(m - 1);
    if (i18n.is("ja")) return months_ja[i];
    if (i18n.is("ru")) return months_ru[i];
    return if (i18n.en()) months_en[i] else months[i];
}

/// Data por extenso: "3 de novembro de 2026" / "November 3, 2026".
/// `month` vai de 1 a 12.
pub fn dateLong(buf: []u8, day: anytype, month: anytype, year: anytype) []const u8 {
    if (i18n.is("ja")) return std.fmt.bufPrint(buf, "{d}年{d}月{d}日", .{ year, @as(u32, @intCast(month)), @as(u32, @intCast(day)) }) catch "";
    return i18n.fmt(buf, "{d} de {s} de {d}", "{1s} {0d}, {2d}", .{ day, monthName(month), year });
}

/// "Hoje às 14:31", "Ontem às 09:02" ou "31/10/2026 14:31"
/// (em inglês: "Today at 14:31", "Yesterday at 9:02 AM", "10/31/2026 14:31").
pub fn stamp(buf: []u8, ts: i64, now_s: i64) []const u8 {
    const t = localTime(ts);
    const today = localTime(now_s).day_index;
    var cb: [16]u8 = undefined;
    const hm = clock(&cb, ts);
    if (i18n.is("ja")) {
        return switch (today - t.day_index) {
            0 => std.fmt.bufPrint(buf, "今日 {s}", .{hm}) catch "",
            1 => std.fmt.bufPrint(buf, "昨日 {s}", .{hm}) catch "",
            else => std.fmt.bufPrint(buf, "{d}/{d:0>2}/{d:0>2} {s}", .{ t.year, t.month, t.day, hm }) catch "",
        };
    }
    return switch (today - t.day_index) {
        0 => i18n.fmt(buf, "Hoje às {s}", "Today at {s}", .{hm}),
        1 => i18n.fmt(buf, "Ontem às {s}", "Yesterday at {s}", .{hm}),
        // Em inglês, mês antes do dia (10/31/2026).
        else => i18n.fmt(buf, "{d:0>2}/{d:0>2}/{d} {s}", "{1d:0>2}/{0d:0>2}/{2d} {3s}", .{ t.day, t.month, t.year, hm }),
    };
}

/// Data completa, para a dica do horário: "terça-feira, 4 de novembro de 2026
/// às 14:32" / "Tuesday, November 4, 2026 at 14:32".
pub fn fullDate(buf: []u8, ts: i64) []const u8 {
    const t = localTime(ts);
    const days = [_][]const u8{ "domingo", "segunda-feira", "terça-feira", "quarta-feira", "quinta-feira", "sexta-feira", "sábado" };
    const days_en = [_][]const u8{ "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" };
    const days_ja = [_][]const u8{ "日曜日", "月曜日", "火曜日", "水曜日", "木曜日", "金曜日", "土曜日" };
    const days_ru = [_][]const u8{ "воскресенье", "понедельник", "вторник", "среда", "четверг", "пятница", "суббота" };
    // 1º de janeiro de 1970 foi uma quinta.
    const wd: usize = @intCast(@mod(t.day_index + 4, 7));
    var cb: [16]u8 = undefined;
    var db: [64]u8 = undefined;
    const hm = clock(&cb, ts);
    const date = dateLong(&db, t.day, t.month, t.year);
    if (i18n.is("ja")) {
        var db2: [64]u8 = undefined;
        const date2 = std.fmt.bufPrint(&db2, "{d}年{d}月{d}日", .{ t.year, t.month, t.day }) catch "";
        return std.fmt.bufPrint(buf, "{s} {s} {s}", .{ days_ja[wd], date2, hm }) catch "";
    }
    const day_name = if (i18n.is("ru")) days_ru[wd] else if (i18n.en()) days_en[wd] else days[wd];
    return i18n.fmt(buf, "{s}, {s} às {s}", "{s}, {s} at {s}", .{ day_name, date, hm });
}

pub var hour12 = false;

pub fn clock(buf: []u8, ts: i64) []const u8 {
    const t = localTime(ts);
    if (hour12) return std.fmt.bufPrint(buf, "{d}:{d:0>2} {s}", .{ if (t.hour % 12 == 0) 12 else t.hour % 12, t.minute, if (t.hour < 12) "AM" else "PM" }) catch "";
    return std.fmt.bufPrint(buf, "{d:0>2}:{d:0>2}", .{ t.hour, t.minute }) catch "";
}

/// Quando a conta foi criada (está no próprio ID), por extenso.
/// Contas da demonstração têm IDs pequenos: aí mostra uma data fixa.
pub fn since(buf: []u8, id: types.Id) []const u8 {
    const ms = types.snowflakeTime(id);
    const secs = if (id < 1 << 32) 1_600_000_000 + @as(i64, @intCast(id % 1000)) * 86400 * 30 else @divTrunc(ms, 1000);
    const t = localTime(secs);
    return dateLong(buf, t.day, t.month, t.year);
}

pub fn dayLabel(buf: []u8, ts: i64) []const u8 {
    const t = localTime(ts);
    return dateLong(buf, t.day, t.month, t.year);
}

/// Três pontinhos animados ("digitando…").
pub fn typingDots(dl: *c.ImDrawList, x: f32, cy: f32, color: d.Rgba, now_ms: i64) void {
    // Com a conversa parada (Configurações → Animações), três pontinhos quietos.
    if (!anim.on(.conversa)) {
        for (0..3) |i| d.circle(dl, x + @as(f32, @floatFromInt(i)) * 7, cy, 2.4, color.alpha(0.8));
        return;
    }
    anim.every(80); // ~12 quadros por segundo bastam para os pontinhos
    for (0..3) |i| {
        const phase = @as(f32, @floatFromInt(@mod(now_ms, 1200))) / 1200.0 * std.math.tau - @as(f32, @floatFromInt(i)) * 0.9;
        const k = (std.math.sin(phase) + 1) / 2;
        d.circle(dl, x + @as(f32, @floatFromInt(i)) * 7, cy - k * 2.5, 2.4, color.alpha(0.45 + 0.55 * k));
    }
}

