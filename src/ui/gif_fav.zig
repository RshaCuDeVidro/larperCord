//! A estrela dos favoritos: em cima de um GIF, vídeo ou imagem da conversa (com o mouse) e
//! em cada GIF do seletor. Liga e desliga nos favoritos da conta (net/discord.zig grava,
//! só mexendo nos favoritos; core/gif_favorites.zig). A lista muda na hora e a resposta
//! confirma.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const i18n = @import("i18n.zig");
const icons = @import("icons.zig");
const types = @import("../core/types.zig");
const media_url = @import("../net/media_url.zig");
const gf = @import("../core/gif_favorites.zig");
const images = @import("images.zig");

const size: f32 = 28;
const inset: f32 = 6;
/// A estrela menor, para o GIF pequeno do seletor com o zoom afastado.
const small: f32 = 20;
const small_inset: f32 = 3;

pub const Target = gf.Target;

/// Onde `targetOf` monta os endereços.
pub const Buf = struct {
    url: [2048]u8 = undefined,
    video: [256]u8 = undefined,
};

/// O que a estrela de uma mídia da conversa guarda; null = sem estrela. O GIF antigo do
/// Tenor (só a página) ganha estrela quando a página já disse o vídeo dele.
pub fn targetOf(buf: *Buf, content: []const u8, a: *const types.Attachment) ?Target {
    const tenor_video = if (std.mem.startsWith(u8, a.url, media_url.tenor_page)) images.tenorVideoOf(&buf.video, a.url[media_url.tenor_page.len..]) else null;
    return gf.target(&buf.url, content, a, tenor_video);
}

/// O canto de cima, à direita, do GIF em `r` (menor num GIF pequeno). GIF pequeno demais
/// não ganha estrela: ela cobriria o meio, onde o clique abre o GIF.
pub fn rect(r: d.Rect) ?d.Rect {
    if (r.w >= size * 3 and r.h >= size * 2) return .{ .x = r.right() - size - inset, .y = r.y + inset, .w = size, .h = size };
    if (r.w >= small * 2.5 and r.h >= small * 1.6) return .{ .x = r.right() - small - small_inset, .y = r.y + small_inset, .w = small, .h = small };
    return null;
}

/// O mouse está no GIF e nada cobre a janela dele: a estrela aparece. A área clicável
/// dela vem antes da do GIF (a de cima ganha o clique). Com o botão apertado na própria
/// estrela ela é o item ativo, e o ImGui diria que a janela não está sob o mouse: sem
/// AllowWhenBlockedByActiveItem ela sumiria antes de soltar, e o clique nunca chegaria.
pub fn shows(ctx: *d.Ctx, r: d.Rect) bool {
    return ctx.hovering(r) and c.ImGui_IsWindowHovered(c.ImGuiHoveredFlags_ChildWindows | c.ImGuiHoveredFlags_AllowWhenBlockedByActiveItem);
}

pub fn draw(ctx: *d.Ctx, dl: *c.ImDrawList, br: d.Rect, hb: d.Hit, on: bool) void {
    const radius = @min(@max(ctx.th.radius, 4), br.w / 2);
    d.rect(dl, br, ctx.col(.overlay).alpha(if (hb.hovered) 1 else 0.88), radius);
    d.border(dl, br, ctx.col(.border), radius, 1);
    const col = if (on or hb.hovered) ctx.col(.accent) else ctx.col(.text);
    icons.star(dl, br.x + br.w / 2, br.y + br.h / 2 + 0.5, 8.5 * br.w / size, col.u(), on);
    d.tip(ctx, br, if (on) i18n.tr("Tirar dos favoritos", "Remove from Favorites") else i18n.tr("Adicionar aos favoritos", "Add to Favorites"), hb.hovered);
}

/// A lista da conta ainda não veio: pede uma vez, para a estrela saber se acende.
pub fn want(ctx: *d.Ctx) void {
    if (ctx.store.gif_favorites.state == .none) ctx.act(.gif_favorites);
}

pub fn isOn(ctx: *d.Ctx, key: []const u8) bool {
    return ctx.store.gif_favorites.has(key);
}

/// Liga (`on` = false) ou desliga `t`. `shown` é o que a tela desenhou (o WebP do Tenor, o
/// GIF anexado, o vídeo): o clipe dos favoritos sai dele (ui/gif_clips.zig). `w`×`h` é o
/// tamanho original, que vai junto e dá a altura do GIF no seletor.
pub fn toggle(ctx: *d.Ctx, t: Target, shown: []const u8, w: u16, h: u16, on: bool) void {
    // O clipe que a estrela faz sai no tamanho desta tela (ui/gif_clips.zig).
    @import("gif_clips.zig").scale = ctx.io.*.DisplayFramebufferScale.x;
    const gpa = ctx.st.gpa;
    const url = gpa.dupe(u8, t.url) catch return;
    const src = gpa.dupe(u8, t.src) catch {
        gpa.free(url);
        return;
    };
    const sh = gpa.dupe(u8, shown) catch {
        gpa.free(url);
        gpa.free(src);
        return;
    };
    ctx.act(.{ .gif_favorite = .{ .add = !on, .url = url, .src = src, .shown = sh, .width = w, .height = h, .video = t.format == .video } });
}

/// Um GIF do seletor (em alta, busca): nos favoritos vai o MP4 dele quando existe, como
/// no app oficial; `src` é o WebP que o seletor desenha.
pub fn pickerTarget(buf: []u8, url: []const u8, src: []const u8) Target {
    if (media_url.videoFromGif(buf, src)) |mp4| return .{ .url = url, .src = mp4, .format = .video };
    return .{ .url = url, .src = src, .format = if (media_url.isVideo(src)) .video else .image };
}
