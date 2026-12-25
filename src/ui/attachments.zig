//! Anexos na conversa: imagens (com o tamanho reservado antes de chegar),
//! arquivos (cartão clicável), o visualizador em tela cheia e a bandeja do
//! que vai ser enviado junto com a próxima mensagem.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const anim = @import("anim.zig");
const qa = @import("qa.zig");
const types = @import("../core/types.zig");
const StoredMessage = @import("../core/store.zig").StoredMessage;
const state = @import("state.zig");
const i18n = @import("i18n.zig");
const video = @import("video.zig");
const cover = @import("media_cover.zig");
const voice_msg = @import("voice_msg.zig");
const audio_card = @import("audio_card.zig");
const media_refresh = @import("../core/media_refresh.zig");
const gif_fav = @import("gif_fav.zig");
const salvar = @import("../core/salvar.zig");
const exportar_ui = @import("exportar.zig");
const arrastar_fora = @import("arrastar_fora.zig");
const busca_imagem = @import("../core/busca_imagem.zig");
const subida = @import("../core/subida.zig");
const inbox = @import("inbox.zig");

const Attachment = types.Attachment;

const max_w: f32 = 420;
const max_h: f32 = 320;
const file_h: f32 = 58;
const gap: f32 = 6;

/// Configurações → Chat → Mostrar imagens de links (desligado = esconde os
/// anexos que vieram de embeds). Atualizado a cada quadro pelo app.
pub var hide_embeds = false;

fn shown(a: *const Attachment) bool {
    return !(hide_embeds and a.embed);
}

/// Tamanho em que a imagem aparece na conversa (nunca maior que o original).
pub fn imageSize(a: *const Attachment, avail: f32) [2]f32 {
    const w: f32 = @floatFromInt(a.width);
    const h: f32 = @floatFromInt(a.height);
    const s = @min(1.0, @min(@min(max_w, avail) / w, max_h / h));
    return .{ @max(40, @round(w * s)), @max(32, @round(h * s)) };
}

fn fileWidth(avail: f32) f32 {
    return @min(avail, 400);
}

/// Altura do bloco de anexos, contando o espaço acima dele. `msg_id`: os anexos
/// de áudio que já se sabe que não tocam aqui voltam a ser cartão de arquivo.
pub fn blockHeight(list: []const Attachment, avail: f32, has_text: bool, msg_id: types.Id) f32 {
    var h: f32 = if (has_text) gap else 2;
    var n: usize = 0;
    for (list, 0..) |*a, i| {
        if (!shown(a)) continue;
        if (n > 0) h += gap;
        n += 1;
        h += if (a.isImage()) imageSize(a, avail)[1] else if (a.voice) voice_msg.altura else if (audio_card.mostra(a, msg_id, i)) audio_card.altura else file_h;
    }
    return if (n == 0) 0 else h;
}

/// Largura mais larga do bloco (para o balão do tema de bolhas).
pub fn blockWidth(list: []const Attachment, avail: f32, msg_id: types.Id) f32 {
    var w: f32 = 0;
    for (list, 0..) |*a, i| if (shown(a)) {
        w = @max(w, if (a.isImage()) imageSize(a, avail)[0] else if (a.voice) voice_msg.largura(avail) else if (audio_card.mostra(a, msg_id, i)) audio_card.largura(avail) else fileWidth(avail));
    };
    return w;
}

pub fn formatSize(buf: []u8, bytes: u64) []const u8 {
    const b: f64 = @floatFromInt(bytes);
    if (bytes >= 1024 * 1024) return std.fmt.bufPrint(buf, "{d:.1} MB", .{b / (1024 * 1024)}) catch "";
    if (bytes >= 1024) return std.fmt.bufPrint(buf, "{d:.0} KB", .{b / 1024}) catch "";
    return std.fmt.bufPrint(buf, "{d} bytes", .{bytes}) catch "";
}

/// Desenha os anexos a partir de (x, y). `alpha` < 1 enquanto envia.
pub fn draw(ctx: *d.Ctx, dl: *c.ImDrawList, m: *const StoredMessage, x: f32, y_in: f32, avail: f32, alpha: f32) void {
    const list = m.msg.attachments;
    if (list.len == 0) return;
    var y = y_in + (if (m.msg.content.len > 0) gap else 2);
    const scale = ctx.io.*.DisplayFramebufferScale.x;
    // Um áudio que passou a tocar ou a não tocar aqui muda de altura: mede de novo.
    audio_card.vigiar(ctx);
    var shown_n: usize = 0;
    for (list, 0..) |*a, i| {
        if (!shown(a)) continue;
        if (shown_n > 0) y += gap;
        shown_n += 1;
        const hid: usize = @truncate(m.msg.id ^ (0xA77A_C400 + i) ^ m.msg.nonce);
        const audio = !a.isImage() and audio_card.mostra(a, m.msg.id, i);
        const r: d.Rect = if (a.isImage()) blk: {
            const sz = imageSize(a, avail);
            break :blk .{ .x = x, .y = y, .w = sz[0], .h = sz[1] };
        } else if (a.voice) .{ .x = x, .y = y, .w = voice_msg.largura(avail), .h = voice_msg.altura } else if (audio) .{ .x = x, .y = y, .w = audio_card.largura(avail), .h = audio_card.altura } else .{ .x = x, .y = y, .w = fileWidth(avail), .h = file_h };
        // Spoiler e sensível: a capa no lugar (nada é baixado até o clique).
        if (cover.hidden(ctx, m.msg.id, a.spoiler, a.sensitive)) |k| {
            cover.draw(ctx, dl, r, k, hid, m.msg.id, alpha);
        } else if (a.isImage()) {
            image(ctx, dl, a, r, scale, alpha, hid, m.msg.id, i, m.msg.content);
        } else if (a.voice) {
            voice_msg.draw(ctx, dl, a, r, m.msg.id, m.msg.channel, i, alpha);
        } else if (audio) {
            audio_card.draw(ctx, dl, a, r, m.msg.id, m.msg.channel, i, alpha);
        } else fileCard(ctx, dl, a, r, alpha, hid, audio_card.aviso(a, m.msg.id, i), m.msg.id);
        // Ainda subindo: quanto deste arquivo já foi (core/subida.zig).
        if (m.pending and !m.failed and a.local) uploadBar(ctx, dl, m.msg.nonce, i, r, alpha);
        markVisible(r, m.msg.id, i);
        y += r.h;
    }
}

/// A barra fina embaixo do anexo da cópia pendente: o quanto dele já subiu. Antes do
/// primeiro aviso da rede, nada.
fn uploadBar(ctx: *d.Ctx, dl: *c.ImDrawList, nonce: u64, index: usize, r: d.Rect, alpha: f32) void {
    const an = subida.tabela.deConst(nonce) orelse return;
    const k = an.doArquivo(index);
    const bh: f32 = 4;
    const tr: d.Rect = .{ .x = r.x + 8, .y = r.bottom() - bh - 6, .w = @max(r.w - 16, bh), .h = bh };
    d.rect(dl, tr, ctx.col(.overlay).alpha(0.75 * alpha), bh / 2);
    if (k > 0) d.rect(dl, .{ .x = tr.x, .y = tr.y, .w = @max(bh, tr.w * k), .h = bh }, ctx.col(.accent).alpha(alpha), bh / 2);
    qa.mark(tr, "upload-file:{d}", .{index});
}

/// A marca do QA cobre só o pedaço à vista: rolado para trás do cabeçalho, o
/// centro do anexo inteiro cairia num botão de outra coisa.
fn markVisible(r: d.Rect, msg_id: types.Id, index: usize) void {
    if (!qa.on()) return;
    const p = c.ImGui_GetWindowPos();
    const s = c.ImGui_GetWindowSize();
    const x0 = @max(r.x, p.x);
    const y0 = @max(r.y, p.y);
    const x1 = @min(r.right(), p.x + s.x);
    const y1 = @min(r.bottom(), p.y + s.y);
    if (x1 > x0 and y1 > y0) qa.mark(.{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 }, "att:{d}:{d}", .{ msg_id, index });
}

fn image(ctx: *d.Ctx, dl: *c.ImDrawList, a: *const Attachment, r: d.Rect, scale: f32, alpha: f32, hid: usize, msg_id: types.Id, index: usize, content: []const u8) void {
    const radius: f32 = 8;
    // Vídeo tocando aqui: o player ocupa o lugar da prévia.
    const vkey = video.keyOf(msg_id, index);
    if (a.video and video.isActive(vkey)) {
        const pv = ctx.images.get(a.url, r.w * scale, r.h * scale);
        video.draw(ctx, dl, r, alpha, msg_id, if (pv == .ready) pv.ready else null);
        return;
    }
    // Estrela de favorito (GIF, vídeo ou imagem) com o mouse em cima: a área dela vem antes
    // da do anexo. O que ela guarda só é montado com o mouse em cima.
    var fb: gif_fav.Buf = .{};
    const fav: ?gif_fav.Target = if (msg_id != 0 and gif_fav.shows(ctx, r)) gif_fav.targetOf(&fb, content, a) else null;
    const star_r: ?d.Rect = if (fav != null) gif_fav.rect(r) else null;
    const star_hb: ?d.Hit = if (star_r) |sr| d.hit(ctx, hid ^ 0x57A2_0000, sr) else null;
    const hb = d.hit(ctx, hid, r);
    const hovered = hb.hovered or (if (star_hb) |sh| sh.hovered else false);
    const set = &ctx.st.settings;
    const res = &media_refresh.global;
    // GIF de fora (Tenor/Giphy) desligado nas configurações: fica a prévia.
    // Link de anexo vencido e já renovado: vale o novo.
    var url = if (a.still.len > 0 and !set.gif_hosts) a.still else res.resolve(a.url);
    // Sem tocar sozinho, o GIF anda com o mouse em cima (como no Discord).
    const play = ctx.st.autoplayGifs() or hovered;
    var look = ctx.images.getEx(url, r.w * scale, r.h * scale, play);
    if (look == .failed and a.still.len > 0 and url.ptr != a.still.ptr) {
        url = a.still;
        look = ctx.images.getEx(url, r.w * scale, r.h * scale, play);
    }
    // Falhou com o link vencido: entra no próximo pedido de links novos.
    if (look == .failed and res.note(url, @divTrunc(ctx.now_ms, 1000))) ctx.act(.refresh_media);
    // O vídeo que foi clicado com o link vencido toca quando o novo chega.
    if (a.video and res.open_ready and res.takeOpen(a.link)) video.click(ctx, vkey, res.resolve(a.link), res.resolve(a.link), r, a.size, a.local);
    var playing = false;
    // Modo economia: no lugar da imagem, um "clique para carregar".
    const held_back = look == .failed and ctx.images.blocked(url);
    if (held_back) {
        savedPlaceholder(ctx, dl, r, a.size, alpha);
        qa.mark(r, "att-blocked:{d}", .{msg_id});
    } else switch (look) {
        .ready => |t| {
            playing = t.animated and play;
            // Cortar em vez de esticar: a imagem muito fina tem um tamanho mínimo na conversa.
            @import("embeds.zig").imageCover(dl, t, r, alpha, radius, 0);
            if (hovered) d.rect(dl, r, d.Rgba.white.alpha(0.06), radius);
        },
        .loading => {
            // Esqueleto com um brilho passando enquanto baixa.
            d.rect(dl, r, ctx.col(.elevated).alpha(alpha), radius);
            const ph = @as(f32, @floatFromInt(@mod(ctx.now_ms, 1400))) / 1400.0;
            const sx = r.x - r.w * 0.4 + (r.w * 1.8) * ph;
            c.ImDrawList_PushClipRect(dl, d.v(r.x, r.y), d.v(r.right(), r.bottom()), true);
            const hl = ctx.col(.text).col(0.05 * alpha);
            c.ImDrawList_AddRectFilledMultiColor(dl, d.v(sx, r.y), d.v(sx + r.w * 0.2, r.bottom()), 0, hl, hl, 0);
            c.ImDrawList_AddRectFilledMultiColor(dl, d.v(sx + r.w * 0.2, r.y), d.v(sx + r.w * 0.4, r.bottom()), hl, 0, 0, hl);
            c.ImDrawList_PopClipRect(dl);
            pictureIcon(dl, r.x + r.w / 2, r.y + r.h / 2, ctx.col(.faint).alpha(alpha));
            anim.every(50);
        },
        .failed => unavailable(ctx, dl, r, radius, alpha),
    }
    if (a.video) playIcon(dl, r.x + r.w / 2, r.y + r.h / 2, alpha);
    if (a.animated and !playing) {
        const br: d.Rect = .{ .x = r.x + 8, .y = r.bottom() - 26, .w = 34, .h = 18 };
        d.rect(dl, br, d.Rgba.black.alpha(0.6 * alpha), 4);
        const f = ctx.ui.get(.bold);
        d.text(dl, f, 11, br.x + (br.w - d.width(f, 11, "GIF")) / 2, d.centerY(br, 11), d.Rgba.white.alpha(alpha), "GIF");
        qa.mark(br, "gif-badge:{d}:{d}", .{ msg_id, index });
    }
    if (star_r) |sr| {
        gif_fav.want(ctx);
        const t = fav.?;
        const on = gif_fav.isOn(ctx, t.url);
        qa.mark(sr, "att-star:{d}:{d}", .{ msg_id, index });
        gif_fav.draw(ctx, dl, sr, star_hb.?, on);
        if (star_hb.?.clicked) {
            // Anexo com o link já renovado: o favorito guarda o novo (a chave continua a
            // mesma). O clipe sai do que a tela mostra; num vídeo, do próprio vídeo (até o
            // tamanho de um clipe de vídeo; maior, ou sem tamanho, do quadro parado).
            var fresh = t;
            fresh.src = res.resolve(t.src);
            const from_video = a.video and a.size > 0 and a.size <= @import("../core/gif_clipe.zig").video_source_max;
            gif_fav.toggle(ctx, fresh, if (from_video) fresh.src else res.resolve(a.url), a.width, a.height, on);
        }
    }
    if (hb.clicked) {
        // Vídeo toca aqui (com FFmpeg) ou abre no navegador.
        if (held_back) {
            ctx.images.allow(url);
        } else if (a.video and a.link.len > 0) {
            const link = res.resolve(a.link);
            const ro = res.requestOpen(link, @divTrunc(ctx.now_ms, 1000));
            if (ro.pending) {
                if (ro.notify) ctx.act(.refresh_media);
            } else video.click(ctx, vkey, link, link, r, a.size, a.local);
        } else open(ctx, a, url, msg_id, index);
    }
    if (held_back) d.tip(ctx, r, i18n.tr("Modo economia: clique para baixar", "Data saver: click to download"), hb.hovered);
    if (a.video and !held_back) d.tip(ctx, r, if (video.canPlay(a.link, a.size, a.local)) i18n.tr("Tocar o vídeo", "Play video") else i18n.tr("Abrir o vídeo no navegador", "Open video in browser"), hb.hovered);
    if (!held_back and a.url.len > 0) {
        var pb: salvar.PickBuf = .{};
        arrastar_fora.item(ctx, hb, pickOf(&pb, a), a.size);
    }
    if (hb.right and msg_id != 0 and !ctx.pip) mediaMenu(ctx, msg_id, a);
}

/// O original de um anexo com os links já renovados (o vencido não baixa mais).
fn pickOf(pb: *salvar.PickBuf, a: *const Attachment) salvar.Pick {
    const res = &media_refresh.global;
    var fresh = a.*;
    fresh.url = res.resolve(a.url);
    if (a.link.len > 0) fresh.link = res.resolve(a.link);
    return salvar.ofAttachment(pb, &fresh);
}

/// Botão direito num anexo: o menu da mensagem, com "Salvar…" e "Salvar em Downloads".
pub fn mediaMenu(ctx: *d.Ctx, msg_id: types.Id, a: *const Attachment) void {
    // "Remover anexo" sabe qual arquivo foi (ui/extras.zig).
    @import("extras.zig").anotarArquivo(msg_id, a, ctx.mouse.x, ctx.mouse.y);
    var pb: salvar.PickBuf = .{};
    exportar_ui.mediaMenu(ctx, msg_id, pickOf(&pb, a));
}

/// O lugar de uma imagem que não veio (link quebrado, o servidor recusou, o link vencido
/// que nem a renovação salvou): a moldura, o ícone e "imagem indisponível", se couber.
/// Também nos cartões (ui/embeds.zig), onde antes ficava só um retângulo quase invisível.
pub fn unavailable(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, radius: f32, alpha: f32) void {
    d.rect(dl, r, ctx.col(.elevated).alpha(alpha), radius);
    d.border(dl, r, ctx.col(.border), radius, 1);
    const f = ctx.ui.get(.medium);
    const msg = i18n.tr("imagem indisponível", "image unavailable");
    const tw = d.width(f, 13, msg);
    pictureIcon(dl, r.x + r.w / 2, r.y + r.h / 2 - (if (r.h > 60) @as(f32, 12) else 0), ctx.col(.faint));
    if (r.h > 60 and tw < r.w - 8) d.text(dl, f, 13, r.x + (r.w - tw) / 2, r.y + r.h / 2 + 8, ctx.col(.faint), msg);
}

/// Lugar reservado de uma imagem que o modo economia ainda não baixou.
pub fn savedPlaceholder(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, size: u64, alpha: f32) void {
    const radius: f32 = 8;
    const hovered = ctx.hovering(r);
    d.rect(dl, r, ctx.col(.elevated).mix(ctx.col(.text), if (hovered) 0.04 else 0).alpha(alpha), radius);
    d.border(dl, r, ctx.col(.accent).alpha(0.45 * alpha), radius, 1);
    pictureIcon(dl, r.x + r.w / 2, r.y + r.h / 2 - (if (r.h > 60) @as(f32, 12) else 0), ctx.col(.muted).alpha(alpha));
    if (r.h <= 60) return;
    const f = ctx.ui.get(.medium);
    var buf: [64]u8 = undefined;
    var sb: [32]u8 = undefined;
    const msg = if (size > 0) i18n.fmt(&buf, "clique para carregar · {s}", "click to load · {s}", .{formatSize(&sb, size)}) else i18n.tr("clique para carregar", "click to load");
    const tw = d.width(f, 13, msg);
    if (tw < r.w - 8) d.text(dl, f, 13, r.x + (r.w - tw) / 2, r.y + r.h / 2 + 8, ctx.col(.muted).alpha(alpha), msg);
}

/// `aviso`: um áudio que não toca aqui diz por quê, ao lado do tamanho.
fn fileCard(ctx: *d.Ctx, dl: *c.ImDrawList, a: *const Attachment, r: d.Rect, alpha: f32, hid: usize, aviso: ?[]const u8, msg_id: types.Id) void {
    const fam = ctx.ui;
    // "Ver conteúdo" num .zip (Configurações → Recursos): a área do botão vem antes da do
    // cartão, que fica embaixo dele.
    const zip_ver = @import("zip_ver.zig");
    const e_zip = zip_ver.isZip(a.filename);
    const ver_arquivo = @import("ver_arquivo.zig");
    const ver_tipo = if (!e_zip and ctx.st.settings.file_view) ver_arquivo.tipoDe(a.filename) else null;
    const peek = a.size > 0 and !ctx.pip and (ver_tipo != null or (e_zip and ctx.st.settings.zip_peek));
    const peek_label = if (e_zip) i18n.tr("Ver conteúdo", "See contents") else i18n.tr("Ver", "View");
    const peek_w = if (peek) d.width(fam.get(.semibold), 12.5, peek_label) + 22 else 0;
    const peek_r: d.Rect = .{ .x = r.right() - peek_w - 12, .y = r.y + (r.h - 28) / 2, .w = peek_w, .h = 28 };
    const peek_hb: ?d.Hit = if (peek) d.hit(ctx, hid ^ 0x21F0_0000, peek_r) else null;
    const hb = d.hit(ctx, hid, r);
    const radius = @max(ctx.th.radius, 6);
    d.rect(dl, r, ctx.col(.elevated).mix(ctx.col(.text), if (hb.hovered) 0.04 else 0).alpha(alpha), radius);
    d.border(dl, r, ctx.col(.border).alpha(alpha), radius, 1);
    docIcon(dl, r.x + 26, r.y + r.h / 2, ctx.col(.accent).alpha(alpha));
    const text_room = r.w - 64 - (if (peek) peek_w + 12 else 0);
    _ = d.textClipped(dl, fam.get(.semibold), 14, r.x + 50, r.y + 11, ctx.col(.link).alpha(alpha), a.filename, text_room);
    if (peek_hb) |ph| {
        if (e_zip) qa.mark(peek_r, "zip-peek:{d}", .{msg_id}) else qa.mark(peek_r, "file-view:{d}", .{msg_id});
        d.rect(dl, peek_r, ctx.col(.accent).alpha((if (ph.hovered) @as(f32, 0.3) else 0.18) * alpha), 14);
        d.text(dl, fam.get(.semibold), 12.5, peek_r.x + 11, d.centerY(peek_r, 12.5), ctx.col(.text).alpha(alpha), peek_label);
        if (e_zip) d.tip(ctx, peek_r, i18n.tr("Lista os arquivos baixando só o fim do zip", "Lists the files by downloading only the end of the zip"), ph.hovered);
        if (ph.clicked) {
            const link = media_refresh.global.resolve(a.url);
            if (ver_tipo) |t| ver_arquivo.open(ctx, t, link, a.size, a.filename) else zip_ver.open(ctx, link, a.size, a.filename);
        }
    }
    var buf: [32]u8 = undefined;
    var lb: [128]u8 = undefined;
    const size_txt = if (a.size > 0) formatSize(&buf, a.size) else i18n.tr("arquivo", "file");
    const line = if (aviso) |why| std.fmt.bufPrint(&lb, "{s} · {s}", .{ size_txt, why }) catch size_txt else size_txt;
    _ = d.textClipped(dl, fam.get(.regular), 12, r.x + 50, r.y + 31, ctx.col(.faint).alpha(alpha), line, text_room);
    if (aviso != null) qa.mark(r, "audio-fallback:{d}", .{msg_id});
    if (hb.hovered and !(if (peek_hb) |ph| ph.hovered else false)) d.tip(ctx, r, if (ctx.st.settings.download_inside) i18n.tr("Baixar", "Download") else i18n.tr("Abrir no navegador", "Open in Browser"), true);
    const res = &media_refresh.global;
    var pb: salvar.PickBuf = .{};
    if (a.url.len > 0) arrastar_fora.item(ctx, hb, pickOf(&pb, a), a.size);
    if (hb.clicked) {
        const link = res.resolve(a.url);
        if (std.mem.startsWith(u8, link, "https://")) {
            // Link vencido: pede o novo e baixa ou abre quando ele chegar.
            if (baixarAqui(ctx, link, a.filename)) return;
            const ro = res.requestOpen(link, @divTrunc(ctx.now_ms, 1000));
            if (ro.pending) {
                if (ro.notify) ctx.act(.refresh_media);
            } else openUrl(link);
        } else ctx.st.showToast(ctx.now_ms, false, "arquivo de demonstração", "demo file", .{});
    }
    if (res.open_ready and res.takeOpen(a.url)) openUrl(res.resolve(a.url));
    if (hb.right and msg_id != 0) mediaMenu(ctx, msg_id, a);
}

/// O clique num arquivo, com "Baixar pelo app" ligado: pede o link novo, se o de agora venceu, e
/// põe na fila de downloads. Falso: é para abrir no navegador.
pub fn baixarAqui(ctx: *d.Ctx, link: []const u8, nome: []const u8) bool {
    if (!ctx.st.settings.download_inside or !exportar_ui.available()) return false;
    if (media_refresh.global.note(link, @divTrunc(ctx.now_ms, 1000))) ctx.act(.refresh_media);
    exportar_ui.saveToDownloads(ctx, &.{ .url = link, .name = nome });
    return true;
}

/// Botão de play no meio de uma prévia de vídeo.
pub fn playIcon(dl: *c.ImDrawList, cx: f32, cy: f32, alpha: f32) void {
    d.circle(dl, cx, cy, 24, d.Rgba.black.alpha(0.55 * alpha));
    c.ImDrawList_AddTriangleFilled(dl, d.v(cx - 7, cy - 11), d.v(cx - 7, cy + 11), d.v(cx + 12, cy), d.Rgba.white.col(alpha));
}

pub var last_opened: [512]u8 = undefined;
pub var last_opened_len: usize = 0;

/// Abre no navegador; só http(s), nada de file:// ou esquemas estranhos. O esquema sem
/// diferenciar maiúsculas (como o navegador): "HTTPS://" também é https.
pub fn openUrl(url: []const u8) void {
    if (!std.ascii.startsWithIgnoreCase(url, "https://") and !std.ascii.startsWithIgnoreCase(url, "http://")) return;
    // No QA não abre o navegador: só anota (o teste confere).
    if (qa.on()) {
        const n = @min(url.len, last_opened.len);
        @memcpy(last_opened[0..n], url[0..n]);
        last_opened_len = n;
        return;
    }
    var buf: [2048]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{url}, 0) catch return;
    _ = c.SDL_OpenURL(z.ptr);
}

fn open(ctx: *d.Ctx, a: *const Attachment, url: []const u8, msg_id: types.Id, index: usize) void {
    openImage(ctx, url, a.filename, a.width, a.height);
    var pb: salvar.PickBuf = .{};
    exportar_ui.setViewerPick(url, pickOf(&pb, a));
    if (ctx.st.viewer) |*v| {
        v.msg = msg_id;
        v.index = @intCast(@min(index, 255));
    }
}

/// O endereço que a conversa mostra de uma imagem (o mesmo de `image`): a prévia parada
/// do GIF de fora com eles desligados, ou o link renovado.
fn shownUrl(ctx: *const d.Ctx, a: *const Attachment) []const u8 {
    return if (a.still.len > 0 and !ctx.st.settings.gif_hosts) a.still else media_refresh.global.resolve(a.url);
}

/// As imagens da conversa do visualizador, da mais antiga para a mais nova: quantas são,
/// em qual delas ele está (0 = a primeira) e as vizinhas.
const Gallery = struct {
    total: usize = 0,
    at: ?usize = null,
    prev: ?Spot = null,
    next: ?Spot = null,
};
const Spot = struct { m: *const StoredMessage, i: usize };

/// Vale como imagem da galeria: imagem de verdade (vídeo não), à vista (spoiler e
/// sensível cobertos ficam de fora) e não escondida pela opção dos links.
fn inGallery(ctx: *const d.Ctx, m: *const StoredMessage, a: *const Attachment) bool {
    if (!a.isImage() or a.video or !shown(a)) return false;
    return cover.hidden(ctx, m.msg.id, a.spoiler, a.sensitive) == null;
}

fn gallery(ctx: *const d.Ctx, v: *const state.Viewer) Gallery {
    var g: Gallery = .{};
    if (v.msg == 0) return g;
    const f = ctx.store.findAny(v.msg) orelse return g;
    for (f.cs.messages.items) |*m| {
        if (m.deleted) continue;
        for (m.msg.attachments, 0..) |*a, i| {
            if (!inGallery(ctx, m, a)) continue;
            const here: Spot = .{ .m = m, .i = i };
            if (m.msg.id == v.msg and i == v.index) {
                g.at = g.total;
            } else if (g.at == null) {
                g.prev = here;
            } else if (g.next == null) {
                g.next = here;
            }
            g.total += 1;
        }
    }
    return g;
}

/// Troca a imagem do visualizador pela de `s`, sem fechar.
fn goTo(ctx: *d.Ctx, s: Spot) void {
    const a = &s.m.msg.attachments[s.i];
    open(ctx, a, shownUrl(ctx, a), s.m.msg.id, s.i);
}

/// Abre uma imagem em tela cheia (anexo, embed, foto de perfil…).
pub fn openImage(ctx: *d.Ctx, url: []const u8, name: []const u8, w: u16, h: u16) void {
    // Abrir em tela cheia é pedir a imagem (vale também no modo economia).
    ctx.images.allow(url);
    var v: state.Viewer = .{ .w = w, .h = h };
    const n = @min(url.len, v.url.len);
    @memcpy(v.url[0..n], url[0..n]);
    v.url_len = @intCast(n);
    const fnl = d.utf8Prefix(name, v.name.len).len;
    @memcpy(v.name[0..fnl], name[0..fnl]);
    v.name_len = @intCast(fnl);
    ctx.st.viewer = v;
}

/// Abre uma imagem de que só se sabe o endereço (banner, ícone, foto): `w` e `h`
/// são um palpite do formato, até ela chegar, e ela vem no tamanho cheio.
pub fn openOriginal(ctx: *d.Ctx, url: []const u8, name: []const u8, w: u16, h: u16) void {
    openImage(ctx, url, name, w, h);
    if (ctx.st.viewer) |*v| v.original = true;
}

// --- Visualizador ------------------------------------------------------------

var viewer_shown = false;
var viewer_drag = false;

/// "Ler um pedaço": o retângulo arrastado sobre a imagem (as pontas em frações dela, então
/// ele acompanha o zoom) e o pedido de leitura dele (app_ocr.zig `readRegion`).
const Pedaco = struct {
    /// O modo de escolher um pedaço (o botão ou a tecla T).
    ligado: bool = false,
    arrastando: bool = false,
    a: [2]f32 = .{ 0, 0 },
    b: [2]f32 = .{ 0, 0 },
    /// Há um retângulo escolhido (lendo ou lido).
    tem: bool = false,
    pedido: u32 = 0,
    t0: i64 = 0,
    /// De que imagem é o retângulo (outra imagem, outro retângulo).
    de: u64 = 0,
    /// Quanto o texto do cartão rolou para cima (pontos), com mais texto que a altura dele.
    rolagem: f32 = 0,

    fn regiao(p: *const Pedaco) ocr_core.Regiao {
        return ocr_core.regiaoDe(p.a[0], p.a[1], p.b[0], p.b[1], 0, 0, 1, 1);
    }
};
var pedaco: Pedaco = .{};
const ocr_core = @import("../core/ocr.zig");
/// O maior tamanho que o cache de imagens guarda.
const full_side: f32 = 4096;
const max_zoom: f32 = 8;

/// Amplia mantendo parado o ponto da imagem que está embaixo do mouse.
fn zoomAt(v: *state.Viewer, next: f32, dx: f32, dy: f32) void {
    const to = std.math.clamp(next, 1, max_zoom);
    const ratio = to / v.zoom;
    v.pan_x = dx * (1 - ratio) + v.pan_x * ratio;
    v.pan_y = dy * (1 - ratio) + v.pan_y * ratio;
    v.zoom = to;
}

pub fn viewer(ctx: *d.Ctx) void {
    const open_now = ctx.st.viewer != null;
    const k = anim.to(anim.id("viewer", 0), if (open_now) 1 else 0, 20);
    if (k < 0.01) {
        viewer_shown = false;
        pedaco = .{};
        return;
    }
    const v = &(ctx.st.viewer orelse {
        d.rect(ctx.fg, ctx.win, d.Rgba.black.alpha(0.85 * k), 0);
        return;
    });
    const appearing = !viewer_shown;
    viewer_shown = true;
    const win = ctx.win;
    c.ImGui_SetNextWindowPos(d.v(win.x, win.y), 0);
    c.ImGui_SetNextWindowSize(d.v(win.w, win.h), 0);
    if (appearing) c.ImGui_SetNextWindowFocus();
    _ = c.ImGui_Begin("##viewer", null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoBackground |
        c.ImGuiWindowFlags_NoSavedSettings | c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoScrollWithMouse);
    defer c.ImGui_End();
    const dl = c.ImGui_GetWindowDrawList();
    d.rect(dl, win, d.Rgba.black.alpha(0.86 * k), 0);

    // O tamanho de verdade chega com a imagem.
    if (v.original) switch (ctx.images.get(v.url[0..v.url_len], full_side, full_side)) {
        .ready => |t| {
            v.w = @intCast(t.w);
            v.h = @intCast(t.h);
        },
        else => {},
    };

    // Cabe na janela, sem passar do tamanho original. A roda do mouse amplia a partir daí.
    const ow: f32 = @floatFromInt(v.w);
    const oh: f32 = @floatFromInt(v.h);
    const s = @min(1.0, @min((win.w - 120) / ow, (win.h - 150) / oh));
    const by = win.bottom() - 46;
    const area_h = win.h - 50;
    const cx = win.x + win.w / 2;
    const cy = win.y + area_h / 2;
    const dx = ctx.mouse.x - cx;
    const dy = ctx.mouse.y - cy;
    const wheel = ctx.io.*.MouseWheel;
    // Em cima do cartão do texto lido, a roda rola o texto dele (`cartaoPedaco`).
    roda_cartao = if (sobreCartao(ctx)) wheel else 0;
    if (wheel != 0 and roda_cartao == 0) zoomAt(v, v.zoom * std.math.pow(f32, 1.25, wheel), dx, dy);
    const zoom = (0.94 + 0.06 * k) * v.zoom;
    const iw = ow * s * zoom;
    const ih = oh * s * zoom;
    // Menor que a janela fica no centro; maior, não sai toda da tela.
    const room_x = @max(0, (iw - win.w) / 2);
    const room_y = @max(0, (ih - area_h) / 2);
    v.pan_x = std.math.clamp(v.pan_x, -room_x, room_x);
    v.pan_y = std.math.clamp(v.pan_y, -room_y, room_y);
    const ir: d.Rect = .{ .x = cx - iw / 2 + v.pan_x, .y = cy - ih / 2 + v.pan_y, .w = iw, .h = ih };
    qa.mark(ir, "viewer", .{});
    // Arrastar move a imagem ampliada; dois cliques ampliam ou voltam ao tamanho que cabe.
    // Escolhendo um pedaço, arrastar desenha o retângulo dele.
    const on_image = ir.contains(ctx.mouse.x, ctx.mouse.y) and ctx.mouse.y < by - 4;
    const url_key = std.hash.Wyhash.hash(0, v.url[0..v.url_len]);
    if (pedaco.de != url_key) pedaco = .{ .de = url_key, .ligado = pedaco.ligado };
    // O clique no cartão do texto lido (o Copiar) não começa outro retângulo.
    if (c.ImGui_IsMouseClicked(0) and on_image and !sobreCartao(ctx)) {
        if (pedaco.ligado) {
            pedaco.arrastando = true;
            pedaco.tem = false;
            pedaco.pedido = 0;
            pedaco.a = fracao(ir, ctx.mouse.x, ctx.mouse.y);
            pedaco.b = pedaco.a;
        } else viewer_drag = true;
    }
    if (!c.ImGui_IsMouseDown(0)) viewer_drag = false;
    if (pedaco.arrastando) {
        pedaco.b = fracao(ir, ctx.mouse.x, ctx.mouse.y);
        if (!c.ImGui_IsMouseDown(0)) {
            pedaco.arrastando = false;
            lerPedaco(ctx, v, ir);
        }
    }
    if (viewer_drag and v.zoom > 1) {
        v.pan_x += ctx.io.*.MouseDelta.x;
        v.pan_y += ctx.io.*.MouseDelta.y;
    }
    if (c.ImGui_IsMouseDoubleClicked(0) and on_image and !pedaco.ligado) {
        if (v.zoom > 1) {
            v.zoom = 1;
            v.pan_x = 0;
            v.pan_y = 0;
        } else zoomAt(v, 2.5, dx, dy);
    }
    if (on_image and v.zoom > 1) c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_ResizeAll);
    const url = v.url[0..v.url_len];
    const scale = ctx.io.*.DisplayFramebufferScale.x;
    // Ampliada, pede a imagem no tamanho dela; até chegar, fica a que já estava na tela.
    var picture = if (v.original) ctx.images.get(url, full_side, full_side) else ctx.images.get(url, ow * s * scale, oh * s * scale);
    if (v.zoom > 1 and !v.original) switch (ctx.images.get(url, @min(ow, full_side), @min(oh, full_side))) {
        .ready => |t| picture = .{ .ready = t },
        else => {},
    };
    switch (picture) {
        .ready => |t| c.ImDrawList_AddImageRounded(dl, t.ref, d.v(ir.x, ir.y), d.v(ir.right(), ir.bottom()), d.v(0, 0), d.v(1, 1), d.Rgba.white.col(k), 6, 0),
        .loading => {
            d.rect(dl, ir, d.Rgba.white.alpha(0.04 * k), 6);
            const t = @as(f32, @floatFromInt(@mod(ctx.now_ms, 100_000))) / 1000.0;
            c.ImDrawList_PathArcTo(dl, d.v(ir.x + ir.w / 2, ir.y + ir.h / 2), 18, t * 5, t * 5 + 4.2, 32);
            c.ImDrawList_PathStroke(dl, d.Rgba.white.col(0.8 * k), 2.5, 0);
            anim.every(50);
        },
        .failed => {
            const f = ctx.ui.get(.medium);
            const msg = i18n.tr("não deu pra carregar a imagem", "couldn't load the image");
            d.text(dl, f, 15, win.x + (win.w - d.width(f, 15, msg)) / 2, ir.y + ir.h / 2 - 9, d.Rgba.white.alpha(0.7 * k), msg);
        },
    }

    // O pedaço escolhido: o resto escurece, a borda anda e, lendo, uma faixa varre o pedaço.
    if (pedaco.ligado or pedaco.tem) drawPedaco(ctx, dl, ir, by, k);

    // Legenda e ações embaixo. Com a imagem ampliada passando por trás, elas ganham um fundo.
    if (v.zoom > 1) d.rect(dl, .{ .x = win.x, .y = by - 6, .w = win.w, .h = win.bottom() - by + 6 }, d.Rgba.black.alpha(0.72 * k), 0);
    const fam = ctx.ui;
    const name = v.name[0..v.name_len];
    var buf: [128]u8 = undefined;
    const dims = if (v.zoom > 1)
        std.fmt.bufPrint(&buf, "{d} × {d}  ·  {d}%", .{ v.w, v.h, @as(u32, @intFromFloat(s * v.zoom * 100 + 0.5)) }) catch ""
    else
        std.fmt.bufPrint(&buf, "{d} × {d}  ·  {s}", .{ v.w, v.h, i18n.tr("roda do mouse: zoom", "mouse wheel: zoom") }) catch "";
    var bx = win.right() - 24;
    // Rótulos em português também servem de marca para o QA. Em campos `.pt`/`.en`: assim o
    // tools/i18n_strings.py os acha.
    const actions = [_]struct { pt: []const u8, en: []const u8 }{ .{ .pt = "Copiar imagem", .en = "Copy Image" }, .{ .pt = "Copiar link", .en = "Copy Link" }, .{ .pt = "Abrir no navegador", .en = "Open in Browser" }, .{ .pt = "Salvar em Downloads", .en = "Save to Downloads" }, .{ .pt = "Salvar…", .en = "Save…" } };
    var clicked_action = false;
    for (actions, 0..) |action, i| {
        const mark_label = action.pt;
        const label = i18n.tr(action.pt, action.en);
        // Copiar e salvar valem também para as da demonstração e para arquivos.
        if (i >= 3 and !exportar_ui.available()) continue;
        const can = i == 0 or i >= 3 or std.mem.startsWith(u8, url, "https://");
        const tw = d.width(fam.get(.medium), 13, label);
        const br: d.Rect = .{ .x = bx - tw - 24, .y = by + 2, .w = tw + 24, .h = 32 };
        bx = br.x - 8;
        const hb = d.hit(ctx, 0x7100 + i, br);
        qa.mark(br, "viewer:{s}", .{mark_label});
        d.rect(dl, br, d.Rgba.white.alpha((if (hb.hovered and can) @as(f32, 0.16) else 0.08) * k), 6);
        d.text(dl, fam.get(.medium), 13, br.x + 12, d.centerY(br, 13), d.Rgba.white.alpha((if (can) @as(f32, 0.95) else 0.4) * k), label);
        if (hb.clicked) {
            clicked_action = true;
            if (!can) {
                ctx.st.showToast(ctx.now_ms, false, "imagem de demonstração", "demo image", .{});
            } else if (i == 0) {
                ctx.images.copyImage(url);
            } else if (i == 1) {
                if (ctx.st.gpa.dupe(u8, url)) |owned| ctx.act(.{ .copy = owned }) else |_| {}
            } else if (i >= 3) {
                // O original (o anexo inteiro, não a cópia reduzida que está na tela).
                var pb: salvar.PickBuf = .{};
                const p = exportar_ui.viewerPick(url, v.name[0..v.name_len], &pb);
                if (i == 3) exportar_ui.saveToDownloads(ctx, &p) else exportar_ui.saveAs(ctx, p);
            } else openUrl(url);
        }
    }
    // Procurar a imagem na web (Configurações → Recursos): o navegador abre a busca
    // reversa do site escolhido com o endereço da imagem. Só o endereço, só no clique.
    if (ctx.st.settings.image_search) {
        const label = i18n.tr("Procurar na web", "Search the web");
        const tw = d.width(fam.get(.medium), 13, label);
        const br: d.Rect = .{ .x = bx - tw - 24, .y = by + 2, .w = tw + 24, .h = 32 };
        bx = br.x - 8;
        var pb: salvar.PickBuf = .{};
        const pick = exportar_ui.viewerPick(url, v.name[0..v.name_len], &pb);
        const src = if (std.mem.startsWith(u8, pick.url, "https://")) pick.url else url;
        var sb: [3072]u8 = undefined;
        const engine = busca_imagem.engineOf(ctx.st.settings.image_search_engine);
        const target = busca_imagem.url(&sb, engine, src);
        const hb = d.hit(ctx, 0x7105, br);
        qa.mark(br, "viewer:Procurar na web", .{});
        d.rect(dl, br, d.Rgba.white.alpha((if (hb.hovered and target != null) @as(f32, 0.16) else 0.08) * k), 6);
        d.text(dl, fam.get(.medium), 13, br.x + 12, d.centerY(br, 13), d.Rgba.white.alpha((if (target != null) @as(f32, 0.95) else 0.4) * k), label);
        var tb: [160]u8 = undefined;
        d.tip(ctx, br, i18n.fmt(&tb, "Abre a busca do {s} no navegador com o endereço da imagem", "Opens {s} in your browser with the image's address", .{busca_imagem.names[@intFromEnum(engine)]}), hb.hovered);
        if (hb.clicked) {
            clicked_action = true;
            if (target) |t| openUrl(t) else ctx.st.showToast(ctx.now_ms, false, "imagem sem endereço na web", "this image has no web address", .{});
        }
    }
    // Ler um pedaço: o modo de arrastar um retângulo sobre a imagem (também a tecla T).
    {
        const label = i18n.tr("Ler um pedaço", "Read a Region");
        const tw = d.width(fam.get(.medium), 13, label);
        const br: d.Rect = .{ .x = bx - tw - 24, .y = by + 2, .w = tw + 24, .h = 32 };
        bx = br.x - 8;
        const pode = podePedaco(url);
        const hb = d.hit(ctx, 0x7107, br);
        qa.mark(br, "viewer:Ler um pedaço", .{});
        const fundo = if (pedaco.ligado) ctx.col(.accent).alpha(0.85 * k) else d.Rgba.white.alpha((if (hb.hovered and pode) @as(f32, 0.16) else 0.08) * k);
        d.rect(dl, br, fundo, 6);
        d.text(dl, fam.get(.medium), 13, br.x + 12, d.centerY(br, 13), (if (pedaco.ligado) ctx.col(.accent_text) else d.Rgba.white).alpha((if (pode) @as(f32, 0.95) else 0.4) * k), label);
        d.tip(ctx, br, i18n.tr("Arraste sobre a imagem para ler o texto só daquele pedaço, com o Tesseract deste computador (T)", "Drag over the image to read the text in just that part, with this computer's Tesseract (T)"), hb.hovered);
        if (hb.clicked) {
            clicked_action = true;
            alternarPedaco(ctx, url);
        }
    }
    if (c.ImGui_IsKeyPressed(c.ImGuiKey_T) and !ctx.io.*.WantTextInput and !ctx.io.*.KeyCtrl and !ctx.io.*.KeyAlt) alternarPedaco(ctx, url);
    // O texto da imagem (o Tesseract deste computador, app_ocr.zig): baixa a imagem num
    // tamanho bom para ler, lê fora da interface e copia; de um anexo, entra também na busca.
    {
        const app_ocr = @import("../app_ocr.zig");
        const label = i18n.tr("Copiar texto da imagem", "Copy Text from Image");
        const tw = d.width(fam.get(.medium), 13, label);
        const br: d.Rect = .{ .x = bx - tw - 24, .y = by + 2, .w = tw + 24, .h = 32 };
        bx = br.x - 8;
        const web_image = std.mem.startsWith(u8, url, "https://");
        const hb = d.hit(ctx, 0x7106, br);
        qa.mark(br, "viewer:Copiar texto da imagem", .{});
        d.rect(dl, br, d.Rgba.white.alpha((if (hb.hovered and web_image) @as(f32, 0.16) else 0.08) * k), 6);
        d.text(dl, fam.get(.medium), 13, br.x + 12, d.centerY(br, 13), d.Rgba.white.alpha((if (web_image) @as(f32, 0.95) else 0.4) * k), label);
        d.tip(ctx, br, i18n.tr("Lê o texto com o Tesseract deste computador (nada sai daqui) e copia", "Reads the text with this computer's Tesseract (nothing leaves it) and copies it"), hb.hovered);
        if (hb.clicked) {
            clicked_action = true;
            if (!web_image) {
                ctx.st.showToast(ctx.now_ms, false, "imagem de demonstração", "demo image", .{});
            } else if (@import("../platform/tesseract.zig").probed() and !app_ocr.usable()) {
                ctx.st.showToast(ctx.now_ms, true, "o Tesseract não está instalado (Configurações → Privacidade mostra como)", "Tesseract isn't installed (Settings → Privacy shows how)", .{});
            } else if (app_ocr.copyText(url, v.msg, v.index, v.name[0..v.name_len])) {
                ctx.st.showToast(ctx.now_ms, false, "lendo o texto da imagem…", "reading the text from the image…", .{});
            } else ctx.st.showToast(ctx.now_ms, true, "não deu para ler a imagem", "couldn't read the image", .{});
        }
    }
    // Legendar a imagem aberta (ui/legenda_gif.zig): o visualizador fecha e a janela abre. Numa
    // janela estreita, sem lugar para ele, fica o do menu da imagem.
    if (ctx.st.settings.gif_caption and @import("legenda_gif.zig").serve(v.name[0..v.name_len], url)) {
        const label = i18n.tr("Legendar", "Caption");
        const tw = d.width(fam.get(.medium), 13, label);
        const br: d.Rect = .{ .x = bx - tw - 24, .y = by + 2, .w = tw + 24, .h = 32 };
        if (br.x >= win.x + 16) {
            bx = br.x - 8;
            const hb = d.hit(ctx, 0x7130, br);
            qa.mark(br, "viewer:Legendar", .{});
            d.rect(dl, br, d.Rgba.white.alpha((if (hb.hovered) @as(f32, 0.16) else 0.08) * k), 6);
            d.text(dl, fam.get(.medium), 13, br.x + 12, d.centerY(br, 13), d.Rgba.white.alpha(0.95 * k), label);
            if (hb.clicked) {
                var pb: salvar.PickBuf = .{};
                const p = exportar_ui.viewerPick(url, v.name[0..v.name_len], &pb);
                @import("legenda_gif.zig").abrirMidia(ctx, p.url, url, p.name);
                ctx.st.viewer = null;
                return;
            }
        }
    }
    // A legenda no que sobra à esquerda dos botões (numa janela estreita, os botões ganham).
    const room = bx - (win.x + 24) - 8;
    if (room > 40) {
        _ = d.textClipped(dl, fam.get(.semibold), 14, win.x + 24, by + 4, d.Rgba.white.alpha(k), name, room);
        _ = d.textClipped(dl, fam.get(.regular), 12.5, win.x + 24, by + 24, d.Rgba.white.alpha(0.55 * k), dims, room);
    }
    // As outras imagens da conversa: setas na tela e no teclado, e "n / total" em cima.
    const g = gallery(ctx, v);
    if (g.total > 1) if (g.at) |pos| {
        var nb: [32]u8 = undefined;
        const count_t = std.fmt.bufPrint(&nb, "{d} / {d}", .{ pos + 1, g.total }) catch "";
        const cw = d.width(fam.get(.semibold), 13, count_t) + 20;
        const cr: d.Rect = .{ .x = win.x + (win.w - cw) / 2, .y = win.y + 20, .w = cw, .h = 26 };
        d.rect(dl, cr, d.Rgba.black.alpha(0.5 * k), 13);
        d.text(dl, fam.get(.semibold), 13, cr.x + 10, d.centerY(cr, 13), d.Rgba.white.alpha(0.9 * k), count_t);
        qa.mark(cr, "viewer:posicao", .{});
        const arrows = [_]struct { spot: ?Spot, x: f32, key: c_int, left: bool, id: usize, mark: []const u8, pt: []const u8, en: []const u8 }{
            .{ .spot = g.prev, .x = win.x + 20, .key = c.ImGuiKey_LeftArrow, .left = true, .id = 0x7210, .mark = "viewer:anterior", .pt = "Imagem anterior (←)", .en = "Previous image (←)" },
            .{ .spot = g.next, .x = win.right() - 60, .key = c.ImGuiKey_RightArrow, .left = false, .id = 0x7211, .mark = "viewer:proxima", .pt = "Próxima imagem (→)", .en = "Next image (→)" },
        };
        var moved = false;
        for (arrows) |ar| {
            const r: d.Rect = .{ .x = ar.x, .y = cy - 20, .w = 40, .h = 40 };
            const hb = d.hit(ctx, ar.id, r);
            qa.mark(r, "{s}", .{ar.mark});
            const live = ar.spot != null;
            d.circle(dl, r.x + 20, r.y + 20, 20, d.Rgba.black.alpha((if (hb.hovered and live) @as(f32, 0.7) else 0.45) * k));
            const ink = d.Rgba.white.alpha((if (live) @as(f32, 0.95) else 0.25) * k);
            const dir: f32 = if (ar.left) -1 else 1;
            d.line(dl, r.x + 20 - dir * 4, r.y + 12, r.x + 20 + dir * 4, r.y + 20, ink, 2.2);
            d.line(dl, r.x + 20 + dir * 4, r.y + 20, r.x + 20 - dir * 4, r.y + 28, ink, 2.2);
            if (live) d.tip(ctx, r, i18n.tr(ar.pt, ar.en), hb.hovered);
            if (hb.clicked) clicked_action = true;
            if (!moved and live and (hb.clicked or c.ImGui_IsKeyPressed(ar.key))) {
                moved = true;
                goTo(ctx, ar.spot.?);
            }
        }
        if (moved) return;
    };
    if (ctx.io.*.KeyCtrl and c.ImGui_IsKeyPressed(c.ImGuiKey_C)) ctx.images.copyImage(url);
    // Fechar: Esc, o X ou um clique fora da imagem.
    const xr: d.Rect = .{ .x = win.right() - 52, .y = win.y + 16, .w = 36, .h = 36 };
    const xh = d.hit(ctx, 0x7200, xr);
    qa.mark(xr, "viewer:fechar", .{});
    d.circle(dl, xr.x + 18, xr.y + 18, 17, d.Rgba.white.alpha((if (xh.hovered) @as(f32, 0.18) else 0.08) * k));
    d.line(dl, xr.x + 12, xr.y + 12, xr.x + 24, xr.y + 24, d.Rgba.white.alpha(k), 1.8);
    d.line(dl, xr.x + 24, xr.y + 12, xr.x + 12, xr.y + 24, d.Rgba.white.alpha(k), 1.8);
    const outside = c.ImGui_IsMouseClicked(0) and !ir.contains(ctx.mouse.x, ctx.mouse.y) and !clicked_action and ctx.mouse.y < by - 4 and !exportar_ui.overCard(ctx.mouse.x, ctx.mouse.y) and !sobreCartao(ctx);
    // Esc escolhendo um pedaço sai só do modo; senão fecha.
    const esc = c.ImGui_IsKeyPressed(c.ImGuiKey_Escape);
    if (esc and (pedaco.ligado or pedaco.tem)) {
        pedaco = .{ .de = pedaco.de };
        return;
    }
    if (xh.clicked or outside or esc) ctx.st.viewer = null;
}

// --- Ler um pedaço da imagem -------------------------------------------------------

/// O ponto da tela em frações da imagem desenhada em `ir` (cortado na borda).
fn fracao(ir: d.Rect, x: f32, y: f32) [2]f32 {
    const r = ocr_core.regiaoDe(x, y, x, y, ir.x, ir.y, ir.w, ir.h);
    return .{ r.x0, r.y0 };
}

/// O pedaço na tela, com a imagem em `ir` (acompanha o zoom e o arrasto).
fn naTela(ir: d.Rect, r: ocr_core.Regiao) d.Rect {
    return .{ .x = ir.x + r.x0 * ir.w, .y = ir.y + r.y0 * ir.h, .w = r.largura() * ir.w, .h = r.altura() * ir.h };
}

/// Dá para ler um pedaço desta imagem: do CDN (baixada de novo, no tamanho bom para ler)
/// ou da demonstração (calculada aqui). Nos builds com o robô, também um arquivo (o print
/// de uma tela de verdade que a cena abre, app_cena.zig `visor:file://…`).
fn podePedaco(url: []const u8) bool {
    if (qa.compiled and std.mem.startsWith(u8, url, "file://")) return true;
    return std.mem.startsWith(u8, url, "https://") or std.mem.startsWith(u8, url, "demo:");
}

fn alternarPedaco(ctx: *d.Ctx, url: []const u8) void {
    if (pedaco.ligado or pedaco.tem) {
        pedaco = .{ .de = pedaco.de };
        return;
    }
    if (!podePedaco(url)) return ctx.st.showToast(ctx.now_ms, false, "esta imagem não dá para ler aqui", "this image can't be read here", .{});
    const app_ocr = @import("../app_ocr.zig");
    if (@import("../platform/tesseract.zig").probed() and !app_ocr.usable())
        return ctx.st.showToast(ctx.now_ms, true, "o Tesseract não está instalado (Configurações → Privacidade mostra como)", "Tesseract isn't installed (Settings → Privacy shows how)", .{});
    pedaco.ligado = true;
}

/// O arrasto terminou: um pedaço do tamanho de uma letra ou mais vai para o Tesseract.
fn lerPedaco(ctx: *d.Ctx, v: *const state.Viewer, ir: d.Rect) void {
    const reg = pedaco.regiao();
    // Um clique sem arrastar (ou um risco) não lê nada.
    if (reg.largura() * ir.w < 6 or reg.altura() * ir.h < 6) {
        pedaco.tem = false;
        return;
    }
    const app_ocr = @import("../app_ocr.zig");
    pedaco.pedido = app_ocr.readRegion(v.url[0..v.url_len], v.name[0..v.name_len], reg);
    pedaco.tem = pedaco.pedido != 0;
    pedaco.t0 = ctx.now_ms;
    pedaco.rolagem = 0;
    if (pedaco.pedido == 0) ctx.st.showToast(ctx.now_ms, true, "não deu para ler a imagem", "couldn't read the image", .{});
}

/// Onde o cartão com o texto lido ficou no último quadro (o clique nele não fecha nada).
var cartao_r: d.Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
/// A roda do mouse deste quadro, se ela caiu no cartão (aí ela rola o texto, não amplia).
var roda_cartao: f32 = 0;

fn sobreCartao(ctx: *const d.Ctx) bool {
    return pedaco.tem and cartao_r.w > 0 and cartao_r.contains(ctx.mouse.x, ctx.mouse.y);
}

/// Formigas andando: a borda tracejada de `r`, com os traços deslocados de `fase` pixels.
fn formigas(dl: *c.ImDrawList, r: d.Rect, fase: f32, col: d.Rgba, th: f32) void {
    const traco: f32 = 7;
    const vao: f32 = 5;
    const lados = [4][4]f32{
        .{ r.x, r.y, r.right(), r.y },
        .{ r.right(), r.y, r.right(), r.bottom() },
        .{ r.right(), r.bottom(), r.x, r.bottom() },
        .{ r.x, r.bottom(), r.x, r.y },
    };
    // A fase continua de um lado para o outro: os traços dão a volta sem pular.
    var s: f32 = -@mod(fase, traco + vao);
    for (lados) |l| {
        const len = @abs(l[2] - l[0]) + @abs(l[3] - l[1]);
        if (len <= 0) continue;
        const dx = (l[2] - l[0]) / len;
        const dy = (l[3] - l[1]) / len;
        while (s < len) : (s += traco + vao) {
            const s0 = @max(s, 0);
            const s1 = @min(s + traco, len);
            if (s1 > s0) d.line(dl, l[0] + dx * s0, l[1] + dy * s0, l[0] + dx * s1, l[1] + dy * s1, col, th);
        }
        s -= len;
    }
}

fn drawPedaco(ctx: *d.Ctx, dl: *c.ImDrawList, ir: d.Rect, by: f32, k: f32) void {
    const fam = ctx.ui;
    const mexe = anim.on(.navegacao);
    // Sem cartão neste quadro (lendo outro pedaço), o lugar do anterior não segura clique.
    cartao_r = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
    if (!pedaco.tem and !pedaco.arrastando) {
        // Esperando o arrasto: um aviso em cima.
        const msg = i18n.tr("Arraste sobre a imagem para ler só aquele pedaço · Esc sai", "Drag over the image to read just that part · Esc leaves");
        const f = fam.get(.medium);
        const tw = d.width(f, 13, msg) + 28;
        const hr: d.Rect = .{ .x = ctx.win.x + (ctx.win.w - tw) / 2, .y = ctx.win.y + 56, .w = tw, .h = 30 };
        d.rect(dl, hr, d.Rgba.black.alpha(0.6 * k), 15);
        d.text(dl, f, 13, hr.x + 14, d.centerY(hr, 13), d.Rgba.white.alpha(0.92 * k), msg);
        qa.mark(hr, "viewer:pedaco-aviso", .{});
        if (ir.contains(ctx.mouse.x, ctx.mouse.y)) c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_Hand);
        return;
    }
    const sr = naTela(ir, pedaco.regiao());
    qa.mark(sr, "viewer:pedaco", .{});
    // O resto da imagem escurece.
    const sombra = d.Rgba.black.alpha(0.5 * k);
    d.rect(dl, .{ .x = ir.x, .y = ir.y, .w = ir.w, .h = sr.y - ir.y }, sombra, 0);
    d.rect(dl, .{ .x = ir.x, .y = sr.bottom(), .w = ir.w, .h = ir.bottom() - sr.bottom() }, sombra, 0);
    d.rect(dl, .{ .x = ir.x, .y = sr.y, .w = sr.x - ir.x, .h = sr.h }, sombra, 0);
    d.rect(dl, .{ .x = sr.right(), .y = sr.y, .w = ir.right() - sr.right(), .h = sr.h }, sombra, 0);
    // O brilho da borda (pulsa devagar) e as formigas andando por cima.
    const acc = ctx.col(.accent);
    const t: f32 = @floatFromInt(@mod(ctx.now_ms, 100_000));
    const pulso: f32 = if (mexe) 0.5 + 0.5 * @sin(t / 380) else 0.6;
    d.border(dl, sr.inset(-3, -3), acc.alpha((0.18 + 0.2 * pulso) * k), 4, 5);
    d.border(dl, sr.inset(-1, -1), acc.alpha(0.55 * k), 2, 1.5);
    formigas(dl, sr, if (mexe) t / 45 else 0, d.Rgba.white.alpha(0.95 * k), 1.6);
    const app_ocr = @import("../app_ocr.zig");
    const res = app_ocr.regionResult(pedaco.pedido);
    if (pedaco.arrastando or (pedaco.tem and res == null)) {
        if (mexe) anim.every(33);
        if (!pedaco.tem) return;
        if (mexe) {
            // A varredura: uma faixa clara desce pelo pedaço, com o rastro sumindo para cima.
            const per: f32 = 1100;
            const fr = @mod(@as(f32, @floatFromInt(ctx.now_ms - pedaco.t0)), per) / per;
            const ly = sr.y + sr.h * fr;
            const rastro = @min(sr.h * 0.35, 46);
            const top = @max(sr.y, ly - rastro);
            c.ImDrawList_AddRectFilledMultiColor(dl, d.v(sr.x, top), d.v(sr.right(), ly), acc.col(0), acc.col(0), acc.col(0.35 * k), acc.col(0.35 * k));
            d.line(dl, sr.x, ly, sr.right(), ly, acc.mix(d.Rgba.white, 0.5).alpha(0.95 * k), 2);
        }
        const msg = i18n.tr("lendo…", "reading…");
        const f = fam.get(.semibold);
        const pw = d.width(f, 12.5, msg) + 20;
        const pr: d.Rect = .{ .x = sr.x + (sr.w - pw) / 2, .y = @max(sr.y - 30, ir.y + 4), .w = pw, .h = 24 };
        d.rect(dl, pr, d.Rgba.black.alpha(0.65 * k), 12);
        d.text(dl, f, 12.5, pr.x + 10, d.centerY(pr, 12.5), d.Rgba.white.alpha(0.95 * k), msg);
        return;
    }
    if (!pedaco.tem) return;
    const r = res.?;
    cartaoPedaco(ctx, dl, sr, by, k, r);
}

/// O que o pedaço tinha: o texto, com Copiar, ou por que não veio nada. O cartão cresce com
/// o texto até uma altura boa (uns 60% do que sobra da janela, no máximo 18 linhas) e, com
/// mais texto, rola por dentro (a roda do mouse em cima dele, ou a barrinha da direita); o
/// Copiar fica sempre embaixo. As cores são as do tema (o cartão de salvar, por cima do
/// visualizador, também).
fn cartaoPedaco(ctx: *d.Ctx, dl: *c.ImDrawList, sr: d.Rect, by: f32, k: f32, r: @import("../app_ocr.zig").Pedaco) void {
    const fam = ctx.ui;
    const font = fam.get(.regular);
    const fs: f32 = 13.5;
    const lh = d.fontPx(fs) * 1.38;
    const pad: f32 = 14;
    // A barrinha de rolar fica na margem da direita, fora do texto.
    const barra: f32 = 4;
    const min_w: f32 = 320;
    var cw = std.math.clamp(@max(sr.w, min_w), min_w, @min(560, ctx.win.w - 32));
    const texto = switch (r.status) {
        .ok => r.text,
        .no_text => i18n.tr("Nenhum texto neste pedaço.", "No text in this part."),
        .no_tesseract => i18n.tr("O Tesseract não está instalado (Configurações → Privacidade mostra como).", "Tesseract isn't installed (Settings → Privacy shows how)."),
        .download_failed => i18n.tr("Não deu para baixar a imagem.", "Couldn't download the image."),
        .failed => i18n.tr("Não deu para ler este pedaço.", "Couldn't read this part."),
    };
    const ok = r.status == .ok;
    // Sem teto de linhas: o texto inteiro (até 4000 bytes, core/ocr.zig) é medido e rola.
    const max_linhas = 2000;
    var tw = cw - pad * 2 - barra - 4;
    var th = inbox.wrapText(null, font, fs, 0, 0, tw, texto, max_linhas, d.Rgba.white);
    const bh: f32 = @max(28, @round(d.fontPx(13) * 1.25 + 10));
    const rodape: f32 = if (ok) 10 + bh else 0;
    const espaco = by - 8 - (ctx.win.y + 8);
    const teto = @max(lh * 3, @min(lh * 18, espaco * 0.6 - pad * 2 - rodape));
    var vh = @min(th, teto);
    var ch = pad + vh + rodape + pad;
    // Embaixo do pedaço; sem lugar, em cima; sem lugar nos dois, do lado (mais estreito, se
    // preciso); sem lugar nenhum, no lado maior, por cima dele.
    var cy = sr.bottom() + 12;
    var cx = std.math.clamp(sr.x + (sr.w - cw) / 2, ctx.win.x + 16, ctx.win.right() - 16 - cw);
    if (cy + ch > by - 8) {
        const acima = sr.y - 12 - ch;
        const dir = ctx.win.right() - 16 - (sr.right() + 12);
        const esq = sr.x - 12 - (ctx.win.x + 16);
        if (acima >= ctx.win.y + 8) {
            cy = acima;
        } else if (@max(dir, esq) >= min_w) {
            cw = @min(cw, @max(dir, esq));
            cx = if (dir >= esq) sr.right() + 12 else sr.x - 12 - cw;
            tw = cw - pad * 2 - barra - 4;
            th = inbox.wrapText(null, font, fs, 0, 0, tw, texto, max_linhas, d.Rgba.white);
            vh = @min(th, teto);
            ch = pad + vh + rodape + pad;
            cy = sr.y;
        } else if (sr.y - ctx.win.y > by - sr.bottom()) cy = ctx.win.y + 8;
    }
    cy = std.math.clamp(cy, ctx.win.y + 8, @max(ctx.win.y + 8, by - 8 - ch));
    const cr: d.Rect = .{ .x = cx, .y = cy, .w = cw, .h = ch };
    cartao_r = cr;
    qa.mark(cr, "viewer:pedaco-texto", .{});
    // Entra subindo um pouco (parado com Reduzir movimento).
    const ki = anim.g(.popups).to(anim.id("pedaco", r.pedido), 1, 18);
    const a = k * ki;
    const off = (1 - ki) * 8;
    const cr2: d.Rect = .{ .x = cr.x, .y = cr.y + off, .w = cr.w, .h = cr.h };
    d.shadow(dl, cr2, 10, 12, ctx.col(.shadow).alpha(a));
    const fundo = ctx.col(.overlay);
    d.rect(dl, cr2, fundo.alpha(a), 10);
    d.border(dl, cr2, ctx.col(.accent).alpha(0.45 * a), 10, 1);

    // O texto, rolando dentro da área dele.
    const max_rol = @max(th - vh, 0);
    if (roda_cartao != 0) pedaco.rolagem -= roda_cartao * lh * 3;
    const ta: d.Rect = .{ .x = cr2.x + pad, .y = cr2.y + pad, .w = tw, .h = vh };
    if (max_rol > 0) {
        // A barrinha: arrastar rola na proporção do texto.
        const thumb_h = @max(vh * vh / th, 24);
        const hr: d.Rect = .{ .x = cr2.right() - pad - barra - 4, .y = ta.y, .w = barra + 8, .h = vh };
        const hb = d.hit(ctx, 0x7109, hr);
        qa.mark(hr, "viewer:pedaco-rolagem", .{});
        if (hb.held) pedaco.rolagem += ctx.io.*.MouseDelta.y * max_rol / @max(vh - thumb_h, 1);
        pedaco.rolagem = std.math.clamp(pedaco.rolagem, 0, max_rol);
        const trilho: d.Rect = .{ .x = hr.x + 4, .y = ta.y, .w = barra, .h = vh };
        d.rect(dl, trilho, ctx.col(.text).alpha(0.07 * a), barra / 2);
        const thumb: d.Rect = .{ .x = trilho.x, .y = ta.y + (vh - thumb_h) * (pedaco.rolagem / max_rol), .w = barra, .h = thumb_h };
        d.rect(dl, thumb, ctx.col(.text).alpha((if (hb.hovered or hb.held) @as(f32, 0.5) else 0.3) * a), barra / 2);
        c.ImDrawList_PushClipRect(dl, d.v(ta.x - 2, ta.y), d.v(ta.right() + 2, ta.bottom()), true);
    } else pedaco.rolagem = 0;
    const cor = if (ok) ctx.col(.text) else ctx.col(.muted);
    _ = inbox.wrapText(dl, font, fs, ta.x, ta.y - pedaco.rolagem, tw, texto, max_linhas, cor.alpha(a));
    if (max_rol > 0) {
        // Onde ainda há texto escondido, a borda da área some no fundo do cartão.
        const fade = @min(lh, vh / 3);
        if (pedaco.rolagem > 0.5) c.ImDrawList_AddRectFilledMultiColor(dl, d.v(ta.x - 2, ta.y), d.v(ta.right() + 2, ta.y + fade), fundo.col(a), fundo.col(a), fundo.col(0), fundo.col(0));
        if (pedaco.rolagem < max_rol - 0.5) c.ImDrawList_AddRectFilledMultiColor(dl, d.v(ta.x - 2, ta.bottom() - fade), d.v(ta.right() + 2, ta.bottom()), fundo.col(0), fundo.col(0), fundo.col(a), fundo.col(a));
        c.ImDrawList_PopClipRect(dl);
    }
    if (!ok) return;
    const lbl = i18n.tr("Copiar", "Copy");
    const bw = d.width(fam.get(.semibold), 13, lbl) + 24;
    const br: d.Rect = .{ .x = cr2.right() - pad - bw, .y = cr2.bottom() - pad - bh, .w = bw, .h = bh };
    const hb = d.hit(ctx, 0x7108, br);
    qa.mark(br, "viewer:pedaco-copiar", .{});
    d.rect(dl, br, ctx.col(.accent).alpha((if (hb.hovered) @as(f32, 1) else 0.85) * a), 6);
    d.text(dl, fam.get(.semibold), 13, br.x + 12, d.centerY(br, 13), ctx.col(.accent_text).alpha(a), lbl);
    if (hb.clicked) if (ctx.st.gpa.dupe(u8, r.text)) |owned| ctx.act(.{ .copy = owned }) else |_| {};
}

// --- Bandeja de envio --------------------------------------------------------

/// Altura que a bandeja ocupa acima da caixa de texto.
pub fn trayHeight(ctx: *const d.Ctx) f32 {
    return if (ctx.st.uploads.items.len + @import("comprimir.zig").cartoes(ctx.st.activeChannel()) > 0) 132 else 0;
}

/// Cartões dos arquivos escolhidos, com prévia e botão de tirar.
pub fn tray(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) void {
    const ups = ctx.st.uploads.items;
    d.rectFlags(dl, r, ctx.col(.rail).mix(ctx.col(.elevated), 0.5), @max(ctx.th.radius + 4, 4), c.ImDrawFlags_RoundTop);
    var x = r.x + 12;
    const scale = ctx.io.*.DisplayFramebufferScale.x;
    var remove: ?usize = null;
    for (ups, 0..) |*u, i| {
        const cr: d.Rect = .{ .x = x, .y = r.y + 12, .w = 108, .h = 108 };
        if (cr.right() > r.right() - 8) break;
        d.rect(dl, cr, ctx.col(.elevated), 8);
        const pr: d.Rect = .{ .x = cr.x + 8, .y = cr.y + 8, .w = cr.w - 16, .h = 66 };
        if (u.width > 0) {
            var ubuf: [1100]u8 = undefined;
            const url = std.fmt.bufPrint(&ubuf, "file://{s}", .{u.path}) catch "";
            if (ctx.images.get(url, pr.w * scale, pr.h * scale) == .ready) {
                const t = ctx.images.get(url, pr.w * scale, pr.h * scale).ready;
                // Encaixa mantendo a proporção.
                const tw: f32 = @floatFromInt(t.w);
                const th: f32 = @floatFromInt(t.h);
                const s = @min(pr.w / tw, pr.h / th);
                const dw = tw * s;
                const dh = th * s;
                const ix = pr.x + (pr.w - dw) / 2;
                const iy = pr.y + (pr.h - dh) / 2;
                c.ImDrawList_AddImageRounded(dl, t.ref, d.v(ix, iy), d.v(ix + dw, iy + dh), d.v(0, 0), d.v(1, 1), d.Rgba.white.u(), 4, 0);
            } else pictureIcon(dl, pr.x + pr.w / 2, pr.y + pr.h / 2, ctx.col(.faint));
        } else docIcon(dl, pr.x + pr.w / 2, pr.y + pr.h / 2, ctx.col(.accent));
        // Spoiler e texto alternativo (ui/upload_opts.zig).
        if (!@import("comprimir.zig").sobreCartao(ctx, dl, u.path, pr)) @import("upload_opts.zig").cardButtons(ctx, dl, i, u, pr);
        _ = d.textClipped(dl, ctx.ui.get(.medium), 12, cr.x + 8, cr.y + 80, ctx.col(.text), u.name(), cr.w - 16);
        var sb: [32]u8 = undefined;
        d.text(dl, ctx.ui.get(.regular), 11, cr.x + 8, cr.y + 94, ctx.col(.faint), formatSize(&sb, u.size));
        const xr: d.Rect = .{ .x = cr.right() - 22, .y = cr.y - 6, .w = 26, .h = 26 };
        const hb = d.hit(ctx, 0x7300 + i, xr);
        qa.mark(xr, "upload-remove:{d}", .{i});
        d.circle(dl, xr.x + 13, xr.y + 13, 11, if (hb.hovered) ctx.col(.danger) else ctx.col(.rail));
        d.border(dl, .{ .x = xr.x + 2, .y = xr.y + 2, .w = 22, .h = 22 }, ctx.col(.border), 11, 1);
        const xc = if (hb.hovered) d.Rgba.white else ctx.col(.muted);
        d.line(dl, xr.x + 9, xr.y + 9, xr.x + 17, xr.y + 17, xc, 1.6);
        d.line(dl, xr.x + 17, xr.y + 9, xr.x + 9, xr.y + 17, xc, 1.6);
        if (hb.clicked) remove = i;
        qa.mark(cr, "upload:{d}", .{i});
        x += cr.w + 10;
    }
    // Os que ainda estão sendo comprimidos vêm depois.
    @import("comprimir.zig").desenharCartoes(ctx, dl, r, x);
    if (remove) |i| ctx.act(.{ .remove_upload = i });
}

// --- Ícones --------------------------------------------------------------------

fn pictureIcon(dl: *c.ImDrawList, cx: f32, cy: f32, col: d.Rgba) void {
    const r: d.Rect = .{ .x = cx - 14, .y = cy - 11, .w = 28, .h = 22 };
    d.border(dl, r, col, 4, 1.6);
    c.ImDrawList_AddTriangleFilled(dl, d.v(r.x + 4, r.bottom() - 4), d.v(r.x + 11, r.y + 9), d.v(r.x + 18, r.bottom() - 4), col.u());
    c.ImDrawList_AddTriangleFilled(dl, d.v(r.x + 13, r.bottom() - 4), d.v(r.x + 18, r.y + 12), d.v(r.right() - 4, r.bottom() - 4), col.u());
    d.circle(dl, r.right() - 7, r.y + 7, 2.5, col);
}

fn docIcon(dl: *c.ImDrawList, cx: f32, cy: f32, col: d.Rgba) void {
    const x0 = cx - 11;
    const y0 = cy - 14;
    const pts = [_]c.ImVec2{ d.v(x0, y0), d.v(x0 + 15, y0), d.v(x0 + 22, y0 + 7), d.v(x0 + 22, y0 + 28), d.v(x0, y0 + 28) };
    c.ImDrawList_AddPolyline(dl, &pts, pts.len, col.u(), 1.8, c.ImDrawFlags_Closed);
    d.line(dl, x0 + 15, y0, x0 + 15, y0 + 7, col, 1.6);
    d.line(dl, x0 + 15, y0 + 7, x0 + 22, y0 + 7, col, 1.6);
    for (0..3) |i| {
        const ly = y0 + 13 + @as(f32, @floatFromInt(i)) * 5;
        d.line(dl, x0 + 5, ly, x0 + 17, ly, col.alpha(0.7), 1.4);
    }
}
