//! Seletor de GIFs (o botão ao lado dos emojis). Em alta e busca vêm do Discord, os
//! favoritos vêm das configurações da conta, e o GIF escolhido vai como o link dele, como
//! no app oficial. As imagens ficam no site dos GIFs (hoje o KLIPY; antes, o Tenor): sem
//! "Animar GIFs do Tenor e do Giphy" ligado, o app não fala com ele e o seletor pede a
//! permissão antes. Os endereços de cada GIF saem de net/gif_json.zig.
//!
//! Na aba Favoritos, cada GIF que já tem clipe no disco (ui/gif_clips.zig) toca dele, todos
//! ao mesmo tempo e sem ir à rede; a lista guardada aparece antes de a da conta chegar.
//!
//! Em alta, a busca e os favoritos ficam num mosaico (core/gif_mosaico.zig): colunas da
//! mesma largura e a altura de cada GIF pela proporção dele, como no app oficial. O mosaico
//! é montado só quando a lista, a largura ou o zoom mudam, e só os GIFs na tela são
//! desenhados (e baixados): centenas de favoritos custam o mesmo que poucos. Os GIFs animam
//! com o app em foco (os da tela; com "Reduzir movimento", só o que está sob o mouse).
//!
//! O zoom (Ctrl+roda em cima do seletor, ou − e + ao lado da busca) escolhe de 2 a 6
//! colunas e fica nas configurações (`gif_columns`); o GIF que estava no topo continua lá.
//!
//! A vista grande (o botão ao lado do zoom) é o mesmo seletor ocupando quase a janela
//! inteira, com GIFs do mesmo tamanho em mais colunas e a busca, a aba e a rolagem de
//! antes; o botão ou o Esc voltam à pequena. Ela abre sempre pequena.
//!
//! O "Aa" no canto de cada GIF (com o mouse em cima, como a estrela) abre a legenda nos GIFs
//! (ui/legenda_gif.zig); Cancelar lá volta para cá como estava (a busca, a aba e a rolagem).
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const icons = @import("icons.zig");
const popup = @import("popup.zig");
const gif_fav = @import("gif_fav.zig");
const gif_clips = @import("gif_clips.zig");
const media_url = @import("../net/media_url.zig");
const media_refresh = @import("../core/media_refresh.zig");
const types = @import("../core/types.zig");
const store_mod = @import("../core/store.zig");
const mosaico = @import("../core/gif_mosaico.zig");
const legenda = @import("legenda_gif.zig");

const pad: f32 = 10;
const gap: f32 = 6;
/// Largura da vista pequena (o zoom guarda quantas colunas cabem nela).
const small_w: f32 = 420;
/// Ids das áreas clicáveis dos GIFs e das estrelas, dentro da região com rolagem.
const cell_id: usize = 0x6A1F_0000;
const star_id: usize = 0x6A1F_8000;
const caption_id: usize = 0x6A1E_0000;
/// Os botões ao lado da busca: menos e mais zoom, e a vista grande.
const zoom_out_id: usize = 8952;
const zoom_in_id: usize = 8953;
const expand_id: usize = 8954;
const head_btn: f32 = 30;
/// Espera a pessoa parar de digitar antes de ir ao Discord.
const type_wait_ms: i64 = 350;

var query: [96]u8 = @splat(0);
var searched: [96]u8 = @splat(0);
var tab: u8 = 0;
var pending_scroll: ?f32 = null;
var search_due: i64 = 0;
/// O que está na lista de resultados agora.
var listed: [96]u8 = @splat(0);
/// A aba de figurinhas acabou de aparecer (volta a rolagem ao topo).
var sticker_was_open = false;

/// O mosaico desenhado agora e o que ele levou em conta (a lista, a largura, as colunas):
/// muda essa assinatura, monta de novo.
var lay: mosaico.Layout = .{};
var lay_sig: u64 = 0;
/// A lista do último quadro (cada GIF: os endereços e o tamanho).
var items_sig: u64 = 0;
/// A vista grande está aberta.
var expanded = false;
/// Voltando da legenda: o seletor abre como estava (sem limpar a busca nem a rolagem).
var manter = false;
/// O GIF cujo "Aa" foi clicado neste quadro (abre a legenda depois do mosaico).
var legendar: ?types.Gif = null;

/// Volta ao seletor (Cancelar na legenda), em `x`, `y` como estava.
pub fn voltar(ctx: *d.Ctx, x: f32, y: f32) void {
    manter = true;
    ctx.popup(.{ .gif = .{ .x = x, .y = y } });
}

/// O Esc é do seletor (volta da vista grande), não do popup (que fecharia).
pub fn ownsEsc(ctx: *const d.Ctx) bool {
    return ctx.st.popup == .gif and expanded;
}

/// A vista grande escurece o resto da janela (ui/popup.zig).
pub fn isExpanded() bool {
    return expanded;
}

/// Abre ou fecha a vista grande, com o GIF do topo no topo.
fn setExpanded(on: bool) void {
    if (on == expanded) return;
    expanded = on;
    anchor = topTile();
}

/// A vista grande: quase a janela inteira, centrada.
fn bigRect(ctx: *const d.Ctx) d.Rect {
    const m = @max(24, @min(ctx.win.w, ctx.win.h) * 0.05);
    const w = @max(@min(small_w, ctx.win.w - 16), ctx.win.w - m * 2);
    const h = @max(@min(480, ctx.win.h - 16), ctx.win.h - m * 2);
    return .{ .x = ctx.win.x + (ctx.win.w - w) / 2, .y = ctx.win.y + (ctx.win.h - h) / 2, .w = w, .h = h };
}

/// A rolagem do último quadro e o GIF que estava no topo quando o zoom mudou: depois de
/// montar de novo, a rolagem volta para ele.
var last_scroll: f32 = 0;
var anchor: ?usize = null;
/// Algum GIF da lista vem de fora sem clipe (o aviso das prévias), conferido só quando a
/// lista ou os clipes mudam.
var outside: bool = false;
var outside_sig: u64 = 0;

/// Uma conta rápida da lista: muda quando um GIF entra, sai, muda de lugar, de endereço ou
/// de tamanho (sem ler os textos, só onde estão).
fn itemsSig(items: []const types.Gif) u64 {
    var h = std.hash.Wyhash.init(items.len);
    for (items) |g| {
        const k = [_]usize{ @intFromPtr(g.url.ptr), g.url.len, @intFromPtr(g.src.ptr), g.src.len, @intFromPtr(g.preview.ptr), (@as(usize, g.width) << 16) | g.height };
        h.update(std.mem.asBytes(&k));
    }
    return h.final();
}

/// Monta o mosaico de `items` se algo mudou desde o último.
fn layout(ctx: *d.Ctx, items: []const types.Gif, cols: u8, width: f32) void {
    items_sig = itemsSig(items);
    var h = std.hash.Wyhash.init(cols);
    h.update(std.mem.asBytes(&width));
    h.update(std.mem.asBytes(&items_sig));
    const sig = h.final();
    if (sig == lay_sig and lay.tiles.items.len == items.len) {
        // O zoom ou a vista não mudaram nada (janela estreita): a rolagem fica.
        anchor = null;
        return;
    }
    lay.build(ctx.st.gpa, items, cols, width, gap) catch {
        lay.tiles.clearRetainingCapacity();
        lay_sig = 0;
        return;
    };
    lay_sig = sig;
    if (anchor) |i| if (i < lay.tiles.items.len) {
        pending_scroll = lay.tiles.items[i].y;
    };
    anchor = null;
}

/// O primeiro GIF que aparece no topo agora (o que o zoom mantém no lugar).
fn topTile() ?usize {
    const vis = lay.visible(last_scroll, last_scroll + 1);
    for (lay.tiles.items[vis.start..vis.end], vis.start..) |t, i| if (t.y + t.h > last_scroll) return i;
    return null;
}

/// Mais (`delta` < 0: menos colunas, GIFs maiores) ou menos zoom, de 2 a 6 colunas.
fn zoom(ctx: *d.Ctx, delta: i8) void {
    const cur = mosaico.zoomCols(ctx.st.settings.gif_columns);
    const next = mosaico.zoomStep(cur, delta);
    if (next == cur) return;
    ctx.st.settings.gif_columns = next;
    anchor = topTile();
}

/// Um botão quadrado ao lado da busca (o ícone é de quem chama). Desligado: apagado e sem
/// clique (o zoom no fim da faixa).
fn headButton(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, id: usize, mark: []const u8, tip: []const u8, enabled: bool) bool {
    const hb = d.hit(ctx, id, r);
    qa.mark(r, "{s}", .{mark});
    const bg = if (hb.hovered and enabled) ctx.col(.hover) else ctx.col(.elevated);
    d.rect(dl, r, bg, @max(ctx.th.radius, 4));
    d.tip(ctx, r, tip, hb.hovered);
    return hb.clicked and enabled;
}

/// O traço do "−" (o "+" é icons.plus).
fn minus(dl: *c.ImDrawList, cx: f32, cy: f32, col: d.Rgba) void {
    d.line(dl, cx - 5, cy, cx + 5, cy, col, 2);
}

/// Sem a permissão das prévias, algum GIF da lista viria do site de fora (o favorito com
/// clipe não precisa dele). Só confere de novo quando a lista ou os clipes mudam.
fn needsPreviews(items: []const types.Gif, favorites: bool) bool {
    const sig = items_sig ^ (@as(u64, gif_clips.changes) << 32) ^ @intFromBool(favorites);
    if (sig == outside_sig) return outside;
    outside_sig = sig;
    outside = false;
    for (items) |g| {
        if (favorites and gif_clips.has(g.url)) continue;
        if (external(if (g.preview.len > 0) g.preview else g.src)) {
            outside = true;
            break;
        }
    }
    return outside;
}

fn stickerAppearing() bool {
    defer sticker_was_open = tab == 2;
    return tab == 2 and !sticker_was_open;
}

fn request(ctx: *d.Ctx, q: []const u8) void {
    const owned = ctx.st.gpa.dupe(u8, q) catch return;
    ctx.act(.{ .gif_search = owned });
    @memset(&listed, 0);
    @memcpy(listed[0..q.len], q);
    search_due = 0;
    pending_scroll = 0;
}

/// Da nossa casa (Discord, demonstração, arquivo) ou de outro site?
fn external(url: []const u8) bool {
    return url.len > 0 and !std.mem.startsWith(u8, url, "demo:") and !std.mem.startsWith(u8, url, "file://") and !media_url.discordHost(url);
}

/// O nome legível do link: tenor.com/view/gato-dancando-gif-123 vira gato-dancando-gif-123.
fn nameOf(g: types.Gif) []const u8 {
    if (g.title.len > 0) return g.title;
    const end = std.mem.indexOfAny(u8, g.url, "?#") orelse g.url.len;
    const start = if (std.mem.lastIndexOfScalar(u8, g.url[0..end], '/')) |i| i + 1 else 0;
    return g.url[start..end];
}

/// O "Aa" da legenda: no canto de cima à esquerda, do tamanho da estrela (que fica no da
/// direita).
fn captionRect(r: d.Rect, star: d.Rect) d.Rect {
    return .{ .x = r.x + (r.right() - star.right()), .y = star.y, .w = star.w, .h = star.h };
}

fn drawCaption(ctx: *d.Ctx, dl: *c.ImDrawList, cr: d.Rect, hb: d.Hit) void {
    const radius = @min(@max(ctx.th.radius, 4), cr.w / 2);
    d.rect(dl, cr, ctx.col(.overlay).alpha(if (hb.hovered) 1 else 0.88), radius);
    d.border(dl, cr, ctx.col(.border), radius, 1);
    const f = ctx.ui.get(.bold);
    const fs = cr.h * 0.5;
    const label = "Aa";
    d.text(dl, f, fs, cr.x + (cr.w - d.width(f, fs, label)) / 2, d.centerY(cr, fs), if (hb.hovered) ctx.col(.accent) else ctx.col(.text), label);
    d.tip(ctx, cr, i18n.tr("Legendar o GIF", "Caption the GIF"), hb.hovered);
}

fn drawCell(ctx: *d.Ctx, dl: *c.ImDrawList, g: types.Gif, i: usize, r: d.Rect, favorites: bool) bool {
    // A estrela e o "Aa" (com o mouse em cima) vêm antes: o de cima ganha o clique.
    const star_r: ?d.Rect = if (gif_fav.shows(ctx, r)) gif_fav.rect(r) else null;
    const star_hb: ?d.Hit = if (star_r) |sr| d.hit(ctx, star_id + i, sr) else null;
    const cap_r: ?d.Rect = if (star_r) |sr| (if (ctx.st.settings.gif_caption and legenda.disponivel()) captionRect(r, sr) else null) else null;
    const cap_hb: ?d.Hit = if (cap_r) |cr| d.hit(ctx, caption_id + i, cr) else null;
    const hb = d.hit(ctx, cell_id + i, r);
    const hovered = hb.hovered or (if (star_hb) |sh| sh.hovered else false) or (if (cap_hb) |ch| ch.hovered else false);
    qa.mark(r, "gif:{d}", .{i});
    d.rect(dl, r, ctx.col(.elevated), 6);
    const scale = ctx.io.*.DisplayFramebufferScale.x;
    const allowed = ctx.st.settings.gif_hosts;
    // Favorito antigo que é um anexo do Discord: o link venceu, ou é de antes de os links
    // terem assinatura, e o CDN não entrega mais. Falhando, entra no pedido de links novos
    // (core/media_refresh.zig) e daí em diante vale o renovado.
    const res = &media_refresh.global;
    const src = res.resolve(g.src);
    // Vídeo guardado nos favoritos (um anexo): as imagens não abrem vídeo, então o parado
    // é um quadro dele pelo proxy e só o clipe anima.
    const video = media_url.isVideo(src);
    var sb: [2100]u8 = undefined;
    const still = if (g.preview.len > 0) res.resolve(g.preview) else if (video) (media_url.videoStill(&sb, src) orelse src) else src;
    var drawn = false;
    var falhou = false;
    // Anima com o app em foco; com "Reduzir movimento", só o que está sob o mouse.
    const focused = ctx.st.window_focused;
    const play = focused and (hovered or !ctx.st.settings.reduce_motion);
    // Favorito com clipe: toca dele, do disco, sem o mouse em cima e sem baixar nada. Sendo
    // feito: espera (o GIF da rede seria baixado duas vezes).
    var cb: [700]u8 = undefined;
    const clip: gif_clips.Tile = if (favorites) gif_clips.tile(&cb, ctx.images, g.url, src, ctx.now_ms) else .none;
    switch (clip) {
        .clip => |file| switch (ctx.images.getClipEx(file, r.w * scale, r.h * scale, play)) {
            .ready => |t| {
                @import("embeds.zig").imageCover(dl, t, r, 1, 6, 0);
                drawn = true;
                qa.mark(r, "gif-clip:{d}", .{i});
            },
            .failed => gif_clips.bad(g.url, ctx.images),
            .loading => {},
        },
        .making => {},
        .none => {
            // Parado economiza memória: só anima o que está sob o mouse.
            if (hovered and focused and !video and (allowed or !external(src))) switch (ctx.images.get(src, r.w * scale, r.h * scale)) {
                .ready => |t| {
                    @import("embeds.zig").imageCover(dl, t, r, 1, 6, 0);
                    drawn = true;
                },
                .failed => falhou = true,
                .loading => {},
            };
            if (!drawn and !media_url.isVideo(still) and (allowed or !external(still))) switch (ctx.images.getEx(still, r.w * scale, r.h * scale, g.preview.len > 0 and play)) {
                .ready => |t| {
                    @import("embeds.zig").imageCover(dl, t, r, 1, 6, 0);
                    drawn = true;
                },
                .failed => falhou = true,
                .loading => {},
            };
        },
    }
    if (!drawn and falhou) {
        const agora = @divTrunc(ctx.now_ms, 1000);
        const a = res.note(g.src, agora);
        const b = g.preview.len > 0 and res.note(g.preview, agora);
        if (a or b) ctx.act(.refresh_media);
    }
    if (!drawn) {
        const f = ctx.ui.get(.medium);
        _ = d.textClipped(dl, f, 12, r.x + 8, d.centerY(r, 12), ctx.col(.muted), nameOf(g), r.w - 16);
    }
    if (hovered) d.border(dl, r, ctx.col(.accent), 6, 2);
    d.tip(ctx, r, nameOf(g), hb.hovered);
    if (star_r) |sr| {
        if (!favorites) gif_fav.want(ctx);
        const on = favorites or gif_fav.isOn(ctx, g.url);
        qa.mark(sr, "gif-star:{d}", .{i});
        gif_fav.draw(ctx, dl, sr, star_hb.?, on);
        if (star_hb.?.clicked) {
            var vb: [600]u8 = undefined;
            gif_fav.toggle(ctx, gif_fav.pickerTarget(&vb, g.url, g.src), g.src, g.width, g.height, on);
        }
    }
    if (cap_r) |cr| {
        qa.mark(cr, "gif-caption:{d}", .{i});
        drawCaption(ctx, dl, cr, cap_hb.?);
        if (cap_hb.?.clicked) legendar = g;
    }
    return hb.clicked;
}

/// A lista da conta; antes de ela chegar (ou sem rede), a guardada com os clipes, para a
/// aba abrir na hora.
fn favoritesList(ctx: *d.Ctx) store_mod.GifList {
    const l = ctx.store.gif_favorites;
    if (l.state == .ready) return l;
    const saved = gif_clips.cachedList();
    if (saved.len == 0) return l;
    return .{ .req = l.req, .state = .ready, .items = saved };
}

/// Colunas do mosaico numa largura `avail`: as do zoom; na vista grande, as que cabem com
/// GIFs do mesmo tamanho.
fn columns(ctx: *d.Ctx, avail: f32) u8 {
    const cols = mosaico.zoomCols(ctx.st.settings.gif_columns);
    if (!expanded) return cols;
    return mosaico.colsFor(avail, small_w - pad * 2, cols, gap);
}

fn send(ctx: *d.Ctx, g: types.Gif) void {
    const text = ctx.st.gpa.dupe(u8, g.url) catch return;
    ctx.act(.{ .send_message = text });
    popup.close(ctx);
}

fn centered(ctx: *d.Ctx, dl: *c.ImDrawList, body: d.Rect, y: f32, msg: []const u8) void {
    const f = ctx.ui.get(.medium);
    d.text(dl, f, 13, body.x + @max(0, (body.w - d.width(f, 13, msg)) / 2), y, ctx.col(.muted), msg);
}

pub fn draw(ctx: *d.Ctx, x: f32, y: f32) void {
    const font = ctx.ui.get(.regular);
    if (popup.appearing and manter) {
        // Voltando da legenda: como estava.
        manter = false;
        pending_scroll = last_scroll;
    } else if (popup.appearing) {
        @memset(&query, 0);
        @memset(&searched, 0);
        tab = 0;
        pending_scroll = 0;
        search_due = 0;
        expanded = false;
        anchor = null;
        const list = ctx.store.gif_results;
        // Em alta muda devagar: só pede de novo se a lista guardada for de uma busca.
        if (list.state == .none or list.state == .failed or listed[0] != 0) request(ctx, "");
        // A lista dos favoritos uma vez por sessão: os clipes que faltam vão sendo feitos
        // enquanto a pessoa olha os em alta.
        if (ctx.store.gif_favorites.state == .none) ctx.act(.gif_favorites);
    }
    gif_clips.scale = ctx.io.*.DisplayFramebufferScale.x;
    const wd: f32 = small_w;
    const h = @min(@as(f32, 480), ctx.win.h - 16);
    const r = if (expanded) bigRect(ctx) else popup.fit(ctx, x - wd + 40, y - h - 8, wd, h);
    const dl = popup.beginWindow("##gifs", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    const radius = @max(ctx.th.radius + 2, 6);
    d.shadow(dl, r, radius, 16, ctx.col(.shadow));
    d.rect(dl, r, ctx.col(.overlay), radius);
    d.border(dl, r, ctx.col(.border), radius, 1);
    qa.mark(r, "gif-picker", .{});

    // Busca, e ao lado dela o zoom (só nos GIFs: as figurinhas têm o tamanho delas) e a
    // vista grande.
    const stickers_tab = tab == 2;
    const n_btn: f32 = if (stickers_tab) 1 else 3;
    const sb: d.Rect = .{ .x = r.x + pad, .y = r.y + pad, .w = r.w - pad * 2 - n_btn * (head_btn + 4), .h = 32 };
    qa.mark(sb, "gif-search", .{});
    const fs: f32 = 14;
    d.rect(dl, sb, ctx.col(.elevated), @max(ctx.th.radius, 4));
    icons.search(dl, sb.x + 16, sb.y + 16, ctx.col(.faint).u());
    c.ImGui_PushFontFloat(font, fs * d.text_scale);
    c.ImGui_PushStyleColorImVec4(c.ImGuiCol_FrameBg, .{ .x = 0, .y = 0, .z = 0, .w = 0 });
    c.ImGui_SetCursorScreenPos(d.v(sb.x + 28, sb.y + 5));
    c.ImGui_SetNextItemWidth(sb.w - 34);
    if (popup.appearing) c.ImGui_SetKeyboardFocusHere();
    const hint = if (stickers_tab) i18n.trZ("Buscar figurinhas", "Search stickers") else i18n.trZ("Buscar GIFs", "Search GIFs");
    const typed = query;
    const enter = c.ImGui_InputTextWithHint("##gif-q", hint.ptr, &query, query.len, c.ImGuiInputTextFlags_EnterReturnsTrue);
    c.ImGui_PopStyleColor();
    c.ImGui_PopFont();
    // Esc na vista grande volta à pequena com a busca como estava (a caixa de texto do ImGui
    // desfaz o que foi digitado desde o foco).
    if (expanded and c.ImGui_IsKeyPressed(c.ImGuiKey_Escape)) {
        query = typed;
        setExpanded(false);
    }
    const q = std.mem.sliceTo(&query, 0);
    if (!std.mem.eql(u8, q, std.mem.sliceTo(&searched, 0))) {
        searched = query;
        search_due = ctx.now_ms + type_wait_ms;
    }
    // Na aba de figurinhas a busca é local (pelo nome): nada vai ao Discord.
    if (stickers_tab) search_due = 0;
    if (search_due != 0 and (enter or ctx.now_ms >= search_due)) request(ctx, q);
    // O app dorme sem entrada: acorda quando a espera acabar.
    if (search_due != 0) @import("anim.zig").at(search_due);

    var bx = sb.right() + 4;
    if (!stickers_tab) {
        const cols = mosaico.zoomCols(ctx.st.settings.gif_columns);
        const out_r: d.Rect = .{ .x = bx, .y = sb.y, .w = head_btn, .h = sb.h };
        const can_out = cols < mosaico.max_cols;
        if (headButton(ctx, dl, out_r, zoom_out_id, "gif-zoom-out", i18n.tr("GIFs menores (Ctrl + roda do mouse)", "Smaller GIFs (Ctrl + mouse wheel)"), can_out)) zoom(ctx, 1);
        minus(dl, out_r.x + out_r.w / 2, out_r.y + out_r.h / 2, if (can_out) ctx.col(.text) else ctx.col(.faint));
        bx += head_btn + 4;
        const in_r: d.Rect = .{ .x = bx, .y = sb.y, .w = head_btn, .h = sb.h };
        const can_in = cols > mosaico.min_cols;
        if (headButton(ctx, dl, in_r, zoom_in_id, "gif-zoom-in", i18n.tr("GIFs maiores (Ctrl + roda do mouse)", "Bigger GIFs (Ctrl + mouse wheel)"), can_in)) zoom(ctx, -1);
        icons.plus(dl, in_r.x + in_r.w / 2, in_r.y + in_r.h / 2, 5, (if (can_in) ctx.col(.text) else ctx.col(.faint)).u());
        bx += head_btn + 4;
        // Ctrl+roda em cima do seletor: para cima aproxima (menos colunas).
        const wheel = ctx.io.*.MouseWheel;
        if (ctx.io.*.KeyCtrl and wheel != 0 and ctx.hovering(r)) zoom(ctx, if (wheel > 0) -1 else 1);
    }
    const ex_r: d.Rect = .{ .x = bx, .y = sb.y, .w = head_btn, .h = sb.h };
    const ex_tip = if (expanded) i18n.tr("Ver menor (Esc)", "Smaller view (Esc)") else i18n.tr("Ver maior", "Bigger view");
    if (headButton(ctx, dl, ex_r, expand_id, "gif-expand", ex_tip, true)) setExpanded(!expanded);
    const ex_col = ctx.col(.text).u();
    if (expanded) icons.collapse(dl, ex_r.x + ex_r.w / 2, ex_r.y + ex_r.h / 2, ex_col) else icons.expand(dl, ex_r.x + ex_r.w / 2, ex_r.y + ex_r.h / 2, ex_col);
    const searching = q.len > 0 and !stickers_tab;

    var ty = sb.bottom() + 8;
    if (!searching) {
        var tx = r.x + pad;
        const tabs = [_][]const u8{ i18n.tr("Em alta", "Trending"), i18n.tr("Favoritos", "Favorites"), i18n.tr("Figurinhas", "Stickers") };
        for (tabs, 0..) |t, i| {
            const f = ctx.ui.get(.semibold);
            const tw = d.width(f, 13, t) + 20;
            const tr: d.Rect = .{ .x = tx, .y = ty, .w = tw, .h = 26 };
            const hb = d.hit(ctx, 8900 + i, tr);
            qa.mark(tr, "gif-tab:{d}", .{i});
            const on = tab == i;
            if (on) d.rect(dl, tr, ctx.col(.accent).alpha(0.18), 6) else if (hb.hovered) d.rect(dl, tr, ctx.col(.hover), 6);
            d.text(dl, f, 13, tr.x + 10, d.centerY(tr, 13), if (on) ctx.col(.accent).mix(ctx.col(.text), 0.4) else ctx.col(.muted), t);
            if (hb.clicked and !on) {
                // Saindo das figurinhas com algo digitado: vira busca de GIFs.
                if (tab == 2 and q.len > 0) search_due = ctx.now_ms;
                tab = @intCast(i);
                pending_scroll = 0;
                if (i == 1 and ctx.store.gif_favorites.state != .ready and ctx.store.gif_favorites.state != .loading) ctx.act(.gif_favorites);
            }
            tx += tw + 4;
        }
        ty += 32;
    }
    const sticker_fresh = stickerAppearing();
    if (stickers_tab) return @import("sticker_picker.zig").body(ctx, r, ty, q, sticker_fresh);
    const favorites = tab == 1 and !searching;
    const list: store_mod.GifList = if (favorites) favoritesList(ctx) else ctx.store.gif_results;

    // O mosaico, montado só quando a lista, a largura ou as colunas mudam.
    const avail = r.w - pad * 2;
    layout(ctx, list.items, columns(ctx, avail), avail);

    // Sem a permissão, não fala com o site de fora: explica e deixa ligar aqui mesmo (o
    // favorito com clipe não precisa do site).
    if (!ctx.st.settings.gif_hosts and needsPreviews(list.items, favorites)) {
        const br: d.Rect = .{ .x = r.x + pad, .y = ty, .w = r.w - pad * 2, .h = 56 };
        d.rect(dl, br, ctx.col(.elevated), 6);
        const small = ctx.ui.get(.regular);
        _ = d.textClipped(dl, small, 12, br.x + 10, br.y + 9, ctx.col(.text), i18n.tr("As prévias ficam no site dos GIFs (KLIPY ou Tenor), que vê o seu IP.", "Previews are hosted by the GIF site (KLIPY or Tenor), which sees your IP."), br.w - 20);
        const label = i18n.tr("Ligar prévias", "Turn on previews");
        const bf = ctx.ui.get(.semibold);
        const bb: d.Rect = .{ .x = br.x + 10, .y = br.y + 27, .w = d.width(bf, 12, label) + 18, .h = 22 };
        const bh = d.hit(ctx, 8950, bb);
        qa.mark(bb, "gif-previews-on", .{});
        d.rect(dl, bb, if (bh.hovered) ctx.col(.accent).mix(d.Rgba.white, 0.12) else ctx.col(.accent), 5);
        d.text(dl, bf, 12, bb.x + 9, d.centerY(bb, 12), ctx.col(.accent_text), label);
        if (bh.clicked) ctx.st.settings.gif_hosts = true;
        ty += br.h + 8;
    }

    const body: d.Rect = .{ .x = r.x + pad, .y = ty, .w = r.w - pad - 2, .h = r.bottom() - pad - ty };

    if (pending_scroll) |p| {
        c.ImGui_SetNextWindowScroll(d.v(-1, p));
        pending_scroll = null;
    }
    // Com o Ctrl apertado a roda é o zoom: a lista não rola.
    const gdl = d.beginRegion(ctx, "##gif-grid", body, if (ctx.io.*.KeyCtrl) c.ImGuiWindowFlags_NoScrollWithMouse else 0);
    popup.track(gdl);
    c.ImGui_Dummy(d.v(body.w - 14, @max(lay.height, 1)));
    const scroll = c.ImGui_GetScrollY();
    last_scroll = scroll;
    var chosen: ?types.Gif = null;
    // Só os GIFs na faixa da rolagem: fora da tela nada é desenhado nem baixado.
    if (list.state != .loading and lay.tiles.items.len == list.items.len) {
        const vis = lay.visible(scroll, scroll + body.h);
        for (lay.tiles.items[vis.start..vis.end], list.items[vis.start..vis.end], vis.start..) |t, g, i| {
            const cell: d.Rect = .{ .x = body.x + t.x, .y = body.y - scroll + t.y, .w = t.w, .h = t.h };
            if (cell.bottom() < body.y or cell.y > body.bottom()) continue;
            if (drawCell(ctx, gdl, g, i, cell, favorites)) chosen = g;
        }
    }
    const my = body.y + 40;
    switch (list.state) {
        .none, .loading => centered(ctx, gdl, body, my, i18n.tr("Carregando…", "Loading…")),
        .failed => {
            centered(ctx, gdl, body, my, i18n.tr("Não deu para carregar os GIFs.", "Couldn't load the GIFs."));
            const label = i18n.tr("Tentar de novo", "Try again");
            const bf = ctx.ui.get(.semibold);
            const tw = d.width(bf, 13, label) + 24;
            const bb: d.Rect = .{ .x = body.x + (body.w - tw) / 2, .y = my + 28, .w = tw, .h = 28 };
            const bh = d.hit(ctx, 8951, bb);
            qa.mark(bb, "gif-retry", .{});
            d.rect(gdl, bb, if (bh.hovered) ctx.col(.hover) else ctx.col(.elevated), 6);
            d.text(gdl, bf, 13, bb.x + 12, d.centerY(bb, 13), ctx.col(.text), label);
            if (bh.clicked) {
                if (favorites) ctx.act(.gif_favorites) else request(ctx, q);
            }
        },
        .ready => if (list.items.len == 0) centered(ctx, gdl, body, my, if (favorites) i18n.tr("Você ainda não tem GIFs favoritos.", "You have no favorite GIFs yet.") else i18n.tr("Nada encontrado.", "Nothing found.")),
    }
    c.ImGui_EndChild();
    if (chosen) |g| send(ctx, g);
    if (legendar) |g| {
        legendar = null;
        legenda.abrir(ctx, g, x, y);
    }
}
