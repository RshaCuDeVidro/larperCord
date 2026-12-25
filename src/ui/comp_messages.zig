//! `messages` e `composer`.
//!
//! messages: variant = cozy | irc | bubbles
//!           avatar = circle | squircle | square | none, avatar-size = 40
//!           spacing = espaço entre grupos (16), font-size
//! composer: variant = box | pill | prompt, typing = mostra "digitando…" (#true)
//!
//! Mensagens: barra de ações ao passar o mouse, botão direito, respostas,
//! reações, "(editado)", seleção de texto com o mouse e Ctrl+C.
const std = @import("std");
const c = @import("c");
const kdl = @import("../theme/kdl.zig");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const mascote = @import("mascote.zig");
const mascote_pet = @import("mascote_pet.zig");
const anim = @import("anim.zig");
const w = @import("widgets.zig");
const rich = @import("rich.zig");
const icons = @import("icons.zig");
const att = @import("attachments.zig");
const subida = @import("../core/subida.zig");
const emb = @import("embeds.zig");
const search = @import("search.zig");
const md_preview = @import("md_preview.zig");
const gravar = @import("gravar_audio.zig");
const lsp_ui = @import("lsp_ui.zig");
const vim = @import("vim.zig");
const ime = @import("ime.zig");
const popup = @import("popup.zig");
const mosaic = @import("mosaic.zig");
const ajudas = @import("caixa_ajudas.zig");
const autocomplete = @import("autocomplete.zig");
const emoji_img = @import("emoji_img.zig");
const sigil = @import("comp_chat.zig").sigil;
const threads = @import("comp_threads.zig");
const forum = @import("forum.zig");
const send_limits = @import("composer_limits.zig");
const dividir = @import("../core/dividir.zig");
const formatar = @import("../core/formatar.zig");
const store_mod = @import("../core/store.zig");
const types = @import("../core/types.zig");
const reply_preview = @import("../core/reply_preview.zig");
const i18n = @import("i18n.zig");
const inbox_ui = @import("inbox.zig");
const plugins = @import("../plugins/engine.zig");
const compose_opts = @import("compose_opts.zig");
const agendadas_ui = @import("agendadas.zig");
const reactors = @import("reactors.zig");
const cargo_icone = @import("cargo_icone.zig");
const enfeites = @import("enfeites.zig");
const destaque = @import("destaque.zig");
const filtros = @import("../core/filtros.zig");
const call_grid = @import("call_grid.zig");
const edicoes = @import("edicoes.zig");
const extras = @import("mensagem_extras.zig");
const autodestruir_ui = @import("autodestruir.zig");
const parts = @import("parts.zig");
const movimento = @import("movimento.zig");
const bidi = @import("bidi.zig");
const Id = types.Id;
const StoredMessage = store_mod.StoredMessage;

const Variant = enum(u2) { cozy, irc, bubbles };

const Geo = struct {
    variant: Variant,
    fam: *d.Family,
    size: f32,
    line_h: f32,
    avatar: f32,
    shape: w.Shape,
    spacing: f32,
    content_x: f32,
    wrap: f32,
    prefix_w: f32 = 0,
    bubble_max: f32 = 0,
    /// Servidor da conversa (0 = DM ou grupo): nomes, fotos e menções com o
    /// perfil de lá, e a geração dos apelidos de lá (lida uma vez por quadro).
    guild: Id = 0,
    nick_gen: u32 = 0,
};

const flag_group: u8 = 1;
const flag_day: u8 = 2;
const flag_reply: u8 = 4;
/// Recolhida: pessoa ignorada ou palavra do filtro (core/filtros.zig).
const flag_hidden: u8 = 8;

const reply_h: f32 = 22;
const react_h: f32 = 30;

var flash_id: Id = 0;
var flash_until: i64 = 0;

// Seleção na caixa do composer, em bytes (o `inputCallback` guarda enquanto ela está ativa) e
// onde o fim dela (o caret) está na tela: a balança de Markdown (B e I) fica em cima do trecho
// e precisa sobreviver aos quadros em que o clique no botão já soltou a caixa.
var sel_start: i32 = -1;
var sel_end: i32 = -1;
var sel_x: f32 = 0;
var sel_y: f32 = 0;
var tb_rect: d.Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
var tb_shown = false; // a balança apareceu no quadro anterior
var tb_press = false; // o mouse apertou em cima dela (o clique nela solta a caixa no mesmo quadro)
/// QA: o mouse está na janela da barra (ela fica por cima do campo de texto, que é outra janela).
pub var qa_fmt_window_hovered = false;

/// QA: a seleção da caixa como o `inputCallback` a viu por último, em bytes.
pub fn composerSelection() [2]i32 {
    return .{ sel_start, sel_end };
}

/// A última mensagem a que um pulo chegou (o QA confere o clique numa resposta).
pub fn jumpedTo() Id {
    return flash_id;
}

/// Última mensagem nossa no canal (recebe o "Entregue ✓✓" nas bolhas).
var last_self_id: Id = 0;
var show_ticks = false;

/// As mensagens longas que a pessoa abriu ("Mostrar mais", ou um pulo até ela), até fechar
/// o app (ui/mensagem_extras.zig). As outras longas aparecem recolhidas.
var abertas: std.AutoHashMapUnmanaged(Id, void) = .empty;
/// Só na chave da medida (não vai para `groups`): a longa está aberta.
const flag_open: u8 = 16;

/// A mensagem longa está aberta? (o QA confere)
pub fn aberta(id: Id) bool {
    return abertas.contains(id);
}

/// QA: recolhe de novo (o mesmo que o "Mostrar menos").
pub fn qaFechar(id: Id) void {
    abrir(id, false);
}

fn abrir(id: Id, on: bool) void {
    if (on) {
        abertas.put(std.heap.c_allocator, id, {}) catch {};
    } else _ = abertas.remove(id);
}

/// A área do corpo da mensagem sob o mouse neste quadro (o cabeçalho e as linhas do texto,
/// sem anexos, cartões e reações): onde o duplo clique fora do texto responde.
var body_zone: ?d.Rect = null;

/// QA: a última dica de hora do "(editado)" que apareceu.
pub var qa_edit_tip: [96]u8 = undefined;
pub var qa_edit_tip_len: usize = 0;

fn geometry(ctx: *d.Ctx, n: *const kdl.Node, r: d.Rect) Geo {
    const variant = std.meta.stringToEnum(Variant, d.pstr(n, "variant", "cozy")) orelse .cozy;
    const fam = ctx.familyFor(n);
    const size = d.pnum(n, "font-size", ctx.th.font_size);
    const avatar_s = d.pstr(n, "avatar", "circle");
    const set = &ctx.st.settings;
    var av: f32 = if (std.mem.eql(u8, avatar_s, "none") or !set.show_avatars) 0 else d.pnum(n, "avatar-size", if (variant == .bubbles) 30 else 40);
    if (set.compact) av = @round(av * 0.6);
    var g: Geo = .{
        .variant = variant,
        .fam = fam,
        .size = size,
        .line_h = @round(size * 1.375),
        .avatar = av,
        .shape = w.shapeOf(avatar_s),
        .spacing = d.pnum(n, "spacing", 16) * (if (set.compact) @as(f32, 0.35) else 1),
        .content_x = 0,
        .wrap = 0,
    };
    switch (variant) {
        .cozy => {
            g.content_x = 16 + (if (av > 0) av + 16 else 0) + (if (d.pflag(n, "margin-line", false)) @as(f32, 22) else 0);
            g.wrap = r.w - g.content_x - 40;
        },
        .irc => {
            g.prefix_w = d.width(fam.get(.regular), size, "[00:00] ") + d.width(fam.get(.bold), size, "thiaguinho") + d.width(fam.get(.regular), size, " │ ");
            g.content_x = 10 + g.prefix_w;
            g.wrap = r.w - g.content_x - 20;
            g.line_h = @round(size * 1.3);
        },
        .bubbles => {
            g.bubble_max = @min(r.w * 0.66, 600);
            g.wrap = g.bubble_max - 28;
        },
    }
    return g;
}

fn textOpts(ctx: *const d.Ctx, g: Geo, self_bubble: bool) rich.Opts {
    return .{
        .family = g.fam,
        .size = g.size,
        .line_h = g.line_h,
        .color = if (self_bubble) ctx.col(.bubble_self_text) else ctx.col(.text).mix(ctx.col(.muted), 0.12),
        .on_accent = self_bubble,
        .reveal_spoilers = ctx.st.settings.show_spoilers,
        .underline_links = ctx.st.settings.underline_links,
        .guild = g.guild,
    };
}

/// Altura do texto (zero numa mensagem só com anexos).
fn textH(g: Geo, m: *const StoredMessage, t: rich.Measure) f32 {
    if (m.msg.content.len == 0 and (m.msg.attachments.len > 0 or m.msg.embeds.len > 0)) return 0;
    var h = t.h;
    if ((m.msg.edited or m.deleted) and t.last_x + markW(g, m) > g.wrap) h += g.line_h;
    return h;
}

/// Linha "Não enviada · Reenviar · Descartar" embaixo do texto e dos anexos.
fn failedW(g: Geo) f32 {
    const f = g.fam.get(.regular);
    return d.width(f, 12, i18n.tr("Não enviada", "Not sent")) + d.width(f, 12, i18n.tr("Reenviar", "Resend")) + d.width(f, 12, i18n.tr("Descartar", "Discard")) + 40;
}

fn failedRow(ctx: *d.Ctx, dl: *c.ImDrawList, g: Geo, m: *const StoredMessage, x_in: f32, y: f32) void {
    const f = g.fam.get(.regular);
    const ty = y + (g.line_h - 12 * 1.2) / 2;
    var x = x_in;
    const lbl = i18n.tr("Não enviada", "Not sent");
    d.text(dl, f, 12, x, ty, ctx.col(.danger), lbl);
    x += d.width(f, 12, lbl) + 14;
    const channel = m.msg.channel;
    const nonce = m.msg.nonce;
    for ([_][]const u8{ i18n.tr("Reenviar", "Resend"), i18n.tr("Descartar", "Discard") }, 0..) |t, i| {
        const tw = d.width(f, 12, t);
        const hr: d.Rect = .{ .x = x, .y = y, .w = tw, .h = g.line_h };
        const hb = d.hit(ctx, @truncate(nonce ^ (0xFA11_ED00 + i)), hr);
        qa.mark(hr, "failed-{s}:{d}", .{ if (i == 0) "resend" else "discard", nonce });
        d.text(dl, f, 12, x, ty, if (hb.hovered) ctx.col(.text) else ctx.col(.link), t);
        if (hb.hovered) d.line(dl, x, y + g.line_h - 3, x + tw, y + g.line_h - 3, ctx.col(.link), 1);
        if (hb.clicked) ctx.act(if (i == 0) .{ .resend_message = .{ .channel = channel, .nonce = nonce } } else .{ .discard_message = .{ .channel = channel, .nonce = nonce } });
        x += tw + 14;
    }
}

/// Os arquivos de uma mensagem nossa ainda subindo (a cópia pendente com os arquivos
/// daqui): a linha "45% · 2.1 MB de 4.6 MB · Cancelar" embaixo dela (core/subida.zig).
fn uploading(m: *const StoredMessage) bool {
    if (!m.pending or m.failed) return false;
    for (m.msg.attachments) |a| if (a.local) return true;
    return false;
}

const upload_bar_w: f32 = 110;

fn uploadW(g: Geo) f32 {
    const f = g.fam.get(.regular);
    return upload_bar_w + 10 + d.width(f, 12, "100% · 000.0 MB / 000.0 MB") + 14 + d.width(f, 12, i18n.tr("Cancelar", "Cancel")) + 10;
}

fn uploadRow(ctx: *d.Ctx, dl: *c.ImDrawList, g: Geo, m: *const StoredMessage, x_in: f32, y: f32) void {
    const f = g.fam.get(.regular);
    const ty = y + (g.line_h - 12 * 1.2) / 2;
    const nonce = m.msg.nonce;
    const an = subida.tabela.deConst(nonce);
    const sums: [2]u64 = if (an) |a| a.somas() else .{ 0, 0 };
    var x = x_in;
    // A barra de tudo junto (a de cada arquivo fica em cima dele, ui/attachments.zig).
    const bh: f32 = 4;
    const br: d.Rect = .{ .x = x, .y = y + (g.line_h - bh) / 2, .w = upload_bar_w, .h = bh };
    d.rect(dl, br, ctx.col(.border), bh / 2);
    const k = subida.fracao(sums[0], sums[1]);
    if (k > 0) d.rect(dl, .{ .x = br.x, .y = br.y, .w = @max(bh, br.w * k), .h = bh }, ctx.col(.accent), bh / 2);
    qa.mark(.{ .x = x_in, .y = y, .w = upload_bar_w, .h = g.line_h }, "upload-bar", .{});
    x += upload_bar_w + 10;
    var buf: [96]u8 = undefined;
    var b1: [24]u8 = undefined;
    var b2: [24]u8 = undefined;
    const lbl = if (an == null)
        i18n.tr("Preparando o envio…", "Preparing the upload…")
    else if (an.?.cancelando)
        i18n.tr("Cancelando…", "Canceling…")
    else if (an.?.fase == .enviando)
        i18n.tr("Enviando a mensagem…", "Sending the message…")
    else
        i18n.fmt(&buf, "{d}% · {s} de {s}", "{d}% · {s} of {s}", .{ subida.porcento(sums[0], sums[1]), att.formatSize(&b1, sums[0]), att.formatSize(&b2, sums[1]) });
    d.text(dl, f, 12, x, ty, ctx.col(.muted), lbl);
    qa.mark(.{ .x = x, .y = y, .w = d.width(f, 12, lbl), .h = g.line_h }, "upload-status", .{});
    x += d.width(f, 12, lbl) + 14;
    // Depois que a mensagem foi pedida, não dá mais para cancelar.
    if (an) |a| if (!a.podeCancelar()) return;
    const t = i18n.tr("Cancelar", "Cancel");
    const tw = d.width(f, 12, t);
    const hr: d.Rect = .{ .x = x, .y = y, .w = tw, .h = g.line_h };
    const hb = d.hit(ctx, @truncate(nonce ^ 0x5B1D_A000), hr);
    qa.mark(hr, "upload-cancel", .{});
    d.text(dl, f, 12, x, ty, if (hb.hovered) ctx.col(.text) else ctx.col(.link), t);
    if (hb.hovered) d.line(dl, x, y + g.line_h - 3, x + tw, y + g.line_h - 3, ctx.col(.link), 1);
    if (hb.clicked) ctx.act(.{ .cancel_upload = .{ .channel = m.msg.channel, .nonce = nonce } });
}

fn editedLabel() []const u8 {
    return i18n.tr("(editado)", "(edited)");
}

fn editedW(g: Geo) f32 {
    return d.width(g.fam.get(.regular), 11, editedLabel()) + 6;
}

/// O rótulo depois do texto: "(apagada)" no registro de mensagens, senão "(editado)".
fn markLabel(m: *const StoredMessage) []const u8 {
    return if (m.deleted) i18n.tr("(apagada)", "(deleted)") else editedLabel();
}

/// O lugar que o rótulo ocupa depois do texto (com o espaço antes dele).
fn markW(g: Geo, m: *const StoredMessage) f32 {
    return d.width(g.fam.get(.regular), 11, markLabel(m)) + 6;
}

fn measure(ctx: *d.Ctx, g: Geo, m: *StoredMessage, flags: u8) f32 {
    // O idioma entra na chave: "(editado)" e "(edited)" têm larguras diferentes.
    // A decoração dos plugins também, quando uma regra ou um plugin mudam.
    const deco_gen: u32 = if (decoIndex(false)) |dx| dx.layout_gen else 0;
    // Um apelido do servidor que mudou muda a largura da menção a essa pessoa (só as
    // mensagens de lá são medidas de novo).
    // Aberta ou recolhida (mensagem longa) muda a altura: entra na chave.
    const kflags = flags | (if (abertas.count() > 0 and abertas.contains(m.msg.id)) flag_open else 0);
    const key: u32 = (@as(u32, @backingInt(g.variant)) | (@as(u32, ctx.st.theme_gen) << 2) | (@as(u32, kflags) << 10) | (@as(u32, @intFromBool(i18n.en())) << 18) | (deco_gen << 19)) ^ (g.nick_gen *% 0x9E3779B1);
    // Uma entrada nova nesta mensagem (uma tradução que chegou) invalida a medida.
    if (decoIndex(true)) |dx| _ = dx.view(m, ctx.store.me);
    if (m.layout_w == g.wrap and m.layout_variant == key) return m.height;
    const self = m.msg.author == ctx.store.me;
    const t = rich.layout(null, ctx.store, ctx.th, m.spans, 0, 0, g.wrap, textOpts(ctx, g, self and g.variant == .bubbles), ctx.mouse);
    // Mensagem longa: recolhida, só o começo e o botão; aberta, inteira e o botão.
    m.corte = if (ctx.st.settings.collapse_long and m.msg.content.len > 0 and m.msg.system == .none)
        extras.corte(t.h, g.line_h, extras.maiorBloco(m.msg.content)) orelse 0
    else
        0;
    var text_h = if (m.corte > 0) (if (kflags & flag_open != 0) textH(g, m, t) else m.corte) + moreH(g) else textH(g, m, t);
    text_h += att.blockHeight(m.msg.attachments, g.wrap, m.msg.content.len > 0, m.msg.id);
    text_h += emb.block(ctx, null, m, 0, 0, g.wrap, 1, .{});
    text_h += threads.cardHeight(ctx, m);
    if (decoIndex(true)) |dx| {
        const nh = decoHeight(ctx, g, dx.view(m, ctx.store.me));
        text_h += nh;
    }
    if (m.failed or uploading(m)) text_h += g.line_h;
    const group = flags & flag_group != 0;
    const day = flags & flag_day != 0;
    const reply = flags & flag_reply != 0;
    const reacts: f32 = if (m.n_reactions > 0) react_h else 0;
    var h: f32 = 0;
    switch (g.variant) {
        .cozy => {
            if (day) h += 46;
            if (group) {
                h += g.spacing + (if (reply) reply_h else 0);
                const body = g.line_h + text_h + reacts;
                h += @max(body, g.avatar);
            } else h += 1 + text_h + reacts;
            h += 1;
        },
        .irc => {
            if (day) h += g.line_h + 10;
            if (group) h += 4;
            if (reply) h += g.line_h;
            h += text_h + (if (reacts > 0) @as(f32, 26) else 0);
        },
        .bubbles => {
            if (day) h += 46;
            h += if (group) g.spacing + (if (self) @as(f32, 0) else 18) else 3;
            h += (if (reply) reply_h + 4 else 0) + text_h + 14 + reacts;
        },
    }
    m.layout_w = g.wrap;
    m.layout_variant = key;
    m.height = h;
    // O balão cabe o texto e o rótulo depois dele: "(editado)" ou, no registro, "(apagada)"
    // (numa linha alinhada à direita, ele fica antes dela, à esquerda, dentro do balão).
    m.natural_w = @max(@max(t.w, if (m.msg.edited or m.deleted) t.last_x + markW(g, m) else 0), att.blockWidth(m.msg.attachments, g.wrap, m.msg.id));
    if (m.msg.embeds.len > 0) m.natural_w = @max(m.natural_w, @min(g.wrap, 520));
    // O "Mostrar mais" (e o "(editado)" do lado dele) cabem no balão.
    if (m.corte > 0) m.natural_w = @max(m.natural_w, @min(g.wrap, moreW(g, kflags & flag_open != 0) + (if (m.msg.edited or m.deleted) markW(g, m) else 0)));
    if (emb.hasInvite(m)) m.natural_w = @max(m.natural_w, @min(g.wrap, emb.invite_w));
    if (@import("presente.zig").hasGift(m)) m.natural_w = @max(m.natural_w, @min(g.wrap, @import("presente.zig").card_w));
    if (m.msg.thread != 0) m.natural_w = @max(m.natural_w, @min(g.wrap, threads.card_w));
    if (reply and g.variant == .bubbles) m.natural_w = @max(m.natural_w, 180);
    if (m.failed) m.natural_w = @max(m.natural_w, failedW(g));
    if (uploading(m)) m.natural_w = @max(m.natural_w, @min(g.wrap, uploadW(g)));
    if (decoIndex(true)) |dx| {
        // A nota ocupa o que precisar, até a largura da conversa.
        const v = dx.view(m, ctx.store.me);
        for (v.slice()) |*part| m.natural_w = @max(m.natural_w, @min(g.wrap, decoWidth(g, part)));
    }
    return h;
}

// --- Decoração dos plugins (plugins/deco.zig) ---------------------------------------

/// O índice, se tem algo nele (`active_only`). Sem plugins, nem é consultado.
fn decoIndex(active_only: bool) ?*plugins.deco.Index {
    const e = plugins.current orelse return null;
    if (active_only and !e.deco.active()) return null;
    return &e.deco;
}

/// Um clique no corpo da mensagem `m`, sem nada clicável no caminho, para os plugins que
/// ouvem "click" (plugins/host.zig `messageClick`). Sem nenhum ouvindo é só esta
/// comparação; com algum, as teclas só são lidas no quadro do clique.
fn pluginClick(ctx: *d.Ctx, m: *const StoredMessage, r: d.Rect) void {
    const e = plugins.current orelse return;
    if (e.n_click == 0) return;
    // A barra de rolagem e um link (que já pediu a mãozinha) ficam com o clique deles.
    if (ctx.mouse.x >= r.right() - scrollbar_zone or c.ImGui_GetMouseCursor() == c.ImGuiMouseCursor_Hand) return;
    const button: plugins.MouseButton = if (c.ImGui_IsMouseClicked(0)) .left else if (c.ImGui_IsMouseClicked(1)) .right else if (c.ImGui_IsMouseClicked(2)) .middle else return;
    const host = @import("../plugins/host.zig");
    const io = ctx.io;
    host.messageClick(host.appOf(), m.msg.id, .{ .button = button, .ctrl = io.*.KeyCtrl, .shift = io.*.KeyShift, .alt = io.*.KeyAlt, .super = io.*.KeySuper, .keys = host.heldKeys() });
}

const note_size_delta: f32 = 1.5;

fn noteFont(g: Geo) *c.ImFont {
    return g.fam.get(.regular);
}

fn badgeW(g: Geo, part: *const plugins.deco.Part) f32 {
    if (part.badge.len == 0) return 0;
    return d.width(g.fam.get(.semibold), 11.5, part.badge) + 14;
}

fn decoWidth(g: Geo, part: *const plugins.deco.Part) f32 {
    const size = g.size - note_size_delta;
    const close: f32 = if (part.note.len > 0 and part.id != 0) 20 else 0;
    return badgeW(g, part) + 10 + d.width(noteFont(g), size, part.note) + close;
}

fn partHeight(g: Geo, part: *const plugins.deco.Part) f32 {
    if (part.note.len == 0) return 22;
    const size = g.size - note_size_delta;
    const tw = @max(g.wrap - 10 - 20 - badgeW(g, part), 60);
    return @max(22, inbox_ui.wrapText(null, noteFont(g), size, 0, 0, tw, part.note, 12, d.Rgba.white) + 6);
}

fn decoHeight(_: *d.Ctx, g: Geo, v: plugins.deco.View) f32 {
    var h: f32 = 0;
    for (v.slice()) |*part| h += partHeight(g, part) + 2;
    return h;
}

/// Selo e nota embaixo da mensagem. Retorna a altura usada.
fn decoBlock(ctx: *d.Ctx, dl: *c.ImDrawList, g: Geo, m: *StoredMessage, x: f32, y_in: f32) f32 {
    const dx = decoIndex(true) orelse return 0;
    const v = dx.view(m, ctx.store.me);
    var y = y_in;
    for (v.slice(), 0..) |*part, i| {
        const h = partHeight(g, part);
        const tint = if (part.danger) ctx.col(.danger) else ctx.col(.accent);
        d.rect(dl, .{ .x = x, .y = y + 2, .w = 2, .h = h - 4 }, tint.alpha(if (part.danger) 1 else 0.7), 1);
        if (part.danger) qa.mark(.{ .x = x, .y = y, .w = 2, .h = h }, "deco-danger:{d}", .{m.msg.id});
        var tx = x + 8;
        // A nota de uma mensagem só (não de uma regra) pode ser dispensada. O × fica
        // à esquerda: à direita, a barra de ações da mensagem cobriria ele.
        if (part.note.len > 0 and part.id != 0) {
            const xr: d.Rect = .{ .x = tx, .y = y + 2, .w = 16, .h = 16 };
            const hb = d.hitUnder(ctx, @truncate(m.msg.id ^ (0xDEC0_0000 + i)), xr);
            qa.mark(xr, "deco-close:{d}", .{m.msg.id});
            const ink = if (hb.hovered) ctx.col(.text) else ctx.col(.faint);
            d.line(dl, xr.x + 4, xr.y + 4, xr.right() - 4, xr.bottom() - 4, ink, 1.4);
            d.line(dl, xr.right() - 4, xr.y + 4, xr.x + 4, xr.bottom() - 4, ink, 1.4);
            d.tip(ctx, xr, i18n.tr("Dispensar", "Dismiss"), hb.hovered);
            if (hb.clicked) ctx.act(.{ .deco_dismiss = .{ .run = part.run, .id = part.id } });
            tx += 20;
        }
        if (part.badge.len > 0) {
            const bw = badgeW(g, part);
            const f = g.fam.get(.semibold);
            const br: d.Rect = .{ .x = tx, .y = y + 2, .w = bw, .h = 18 };
            d.rect(dl, br, tint.alpha(if (part.danger) 0.22 else 0.16), 9);
            d.text(dl, f, 11.5, br.x + 7, d.centerY(br, 11.5), ctx.col(.text), part.badge);
            qa.mark(br, "deco-badge:{d}", .{m.msg.id});
            tx += bw + 4;
        }
        if (part.note.len > 0) {
            const size = g.size - note_size_delta;
            const tw = @max(g.wrap - 10 - 20 - badgeW(g, part), 60);
            _ = inbox_ui.wrapText(dl, noteFont(g), size, tx, y + 3, tw, part.note, 12, if (part.danger) ctx.col(.danger) else ctx.col(.muted).mix(ctx.col(.text), 0.35));
            qa.mark(.{ .x = tx, .y = y, .w = tw, .h = h }, "deco-note:{d}", .{m.msg.id});
        }
        y += h + 2;
    }
    return y - y_in;
}

/// Faixa da seleção dentro de uma mensagem.
const SelRange = struct { first: usize, o0: u32, last: usize, o1: u32 };

/// `msgs`: as mensagens na tela (na janela flutuante, só o fim da conversa), e os
/// índices são nelas.
fn selectionRange(ctx: *d.Ctx, cs: *store_mod.ChannelState, msgs: []const StoredMessage) ?SelRange {
    const sel = &ctx.st.selection;
    if (sel.channel != cs.info.id or sel.empty()) return null;
    var ia: ?usize = null;
    var ib: ?usize = null;
    for (msgs, 0..) |m, i| {
        if (m.msg.id == sel.a_id) ia = i;
        if (m.msg.id == sel.b_id) ib = i;
    }
    var r: SelRange = .{ .first = ia orelse return null, .o0 = sel.a_off, .last = ib orelse return null, .o1 = sel.b_off };
    if (r.first > r.last or (r.first == r.last and r.o0 > r.o1)) {
        std.mem.swap(usize, &r.first, &r.last);
        std.mem.swap(u32, &r.o0, &r.o1);
    }
    return r;
}

pub fn messages(ctx: *d.Ctx, n: *const kdl.Node, r_in: d.Rect) void {
    if (ctx.st.friends) return @import("comp_friends.zig").page(ctx, n, r_in);
    // Na tela da call, a grade com cada um no lugar da conversa.
    if (call_grid.guildCall(ctx)) |vcs| return call_grid.page(ctx, n, r_in, vcs);
    // A bandeja de arquivos fica entre a conversa e a caixa de texto.
    var r = r_in;
    r.h = @max(40, r.h - att.trayHeight(ctx) - md_preview.height(ctx.st) - composer_extra - strip_extra);
    const ch_id = ctx.st.activeChannel() orelse return;
    // Call na DM ou no grupo aberto, com a gente nela: a grade numa faixa em cima (com
    // a tela dividida também, por cima dos painéis).
    if (call_grid.dmCall(ctx, ch_id)) |vcs| {
        const band = call_grid.dmBand(ctx, n, r, vcs);
        r.y += band;
        r.h = @max(40, r.h - band);
    }
    // Tela dividida: cada painel chama `history` com o canal dele.
    if (mosaic.on()) return mosaic.draw(ctx, n, r);
    history(ctx, n, r, ch_id, "##messages");
}

/// A faixa da direita onde fica a barra de rolagem, por cima da lista.
const scrollbar_zone: f32 = 14;
/// A conversa cuja barra de rolagem está sendo arrastada.
var bar_drag: types.Id = 0;
extern fn larper_scrollbar_held() bool;

/// O histórico de um canal, com rolagem própria. `region` é o nome da
/// região do ImGui (um por painel: os IDs dos botões ficam separados).
pub fn history(ctx: *d.Ctx, n: *const kdl.Node, r: d.Rect, ch_id: Id, region: [*:0]const u8) void {
    historyIn(ctx, n, r, ch_id, region, ctx.st.scrollOf(ch_id));
}

/// O histórico com a rolagem `sc`. A janela flutuante (`ctx.pip`) tem a dela, mesmo com
/// a conversa aberta também na principal, e mostra só o fim da conversa
/// (core/flutuante.zig `ultimas`): não pede as antigas, não pula para uma mensagem e não
/// mexe no que é da janela principal (a primeira não lida, o que a pessoa está lendo).
pub fn historyIn(ctx: *d.Ctx, n: *const kdl.Node, r: d.Rect, ch_id: Id, region: [*:0]const u8, sc: *@import("state.zig").Scroll) void {
    const cs = ctx.store.channel(ch_id) orelse return;
    // Fórum não tem conversa: a lista de posts entra no lugar.
    if (cs.info.kind == .forum) return forum.page(ctx, n, r, cs, region);
    const view = viewOf(ctx, region, ch_id);
    var g = geometry(ctx, n, r);
    g.guild = cs.info.guild;
    g.nick_gen = ctx.store.nickGen(cs.info.guild);
    ctx.hot = false;
    const pip = ctx.pip;
    if (!pip) vim.page_h = r.h;

    cs.seen_ms = ctx.now_ms;
    if (cs.history == .failed) return loadFailed(ctx, g, r, ch_id);
    // Saiu da memória e voltou para a tela sem passar por "abrir" (a aba ao
    // lado foi fechada, por exemplo): sem isso, o esqueleto ficaria para sempre.
    if (cs.history == .none) ctx.act(.{ .retry_history = ch_id });
    if (cs.history != .loaded) return skeleton(ctx, g, r);

    const msgs = cs.messages.items[if (pip) @import("../core/flutuante.zig").cauda(cs.messages.items.len) else 0..];
    const st = ctx.st;
    st.offsets.resize(st.gpa, msgs.len) catch return;
    st.groups.resize(st.gpa, msgs.len) catch return;
    // Topo: "carregando mensagens antigas…" ou "começo do canal".
    const top_h: f32 = 52;
    var total: f32 = 8 + top_h;
    // Linha "NOVAS MENSAGENS": fica entre a última lida e a primeira não lida.
    // Sem a última lida carregada, a linha ainda não tem lugar na lista.
    const divider_after = cs.divider_after;
    var first_new: ?usize = null;
    var n_new: u32 = 0;
    const filt = &st.filtros;
    // Sem ignorados nem filtro (o comum), nada fica recolhido: nem pergunta.
    const any_hide = filt.anyIgnored() or filt.filter.items.len > 0;
    const dx = decoIndex(true);
    var prev_hidden = false;
    for (msgs, 0..) |*m, i| {
        var flags: u8 = 0;
        // A resposta de um bot a um comando: a linha "fulano usou /comando" no mesmo lugar.
        if (m.msg.reply_to != 0 or m.msg.uso != null) flags |= flag_reply | flag_group;
        if (i == 0) {
            flags |= flag_group | flag_day;
        } else {
            const prev = &msgs[i - 1].msg;
            if (dayOf(&msgs[i - 1]) != dayOf(m)) flags |= flag_day | flag_group;
            if (prev.author != m.msg.author or m.msg.timestamp - prev.timestamp > 420) flags |= flag_group;
            // Depois de uma linha de sistema, a próxima mensagem abre grupo.
            if (prev.system != .none) flags |= flag_group;
        }
        // Linha de sistema ("fulano entrou"): nunca tem cabeçalho de grupo.
        if (m.msg.system != .none) flags &= ~(flag_group | flag_reply);
        // Depois de uma recolhida (ignorado/filtro), começa um grupo novo.
        if (prev_hidden) flags |= flag_group;
        if (divider_after != 0 and m.msg.id > divider_after and m.msg.author != ctx.store.me) {
            n_new += 1;
            if (n_new == 1 and (i > 0 or cs.older == .done)) {
                first_new = i;
                flags |= flag_group;
                total += new_line_h;
            }
        }
        var hide = any_hide and filt.hides(m, ctx.store.me);
        if (!hide) if (dx) |ix| {
            if (ix.collapses(m, ctx.store.me) and !filt.revealed.contains(m.msg.id)) hide = true;
        };
        prev_hidden = hide;
        if (hide) flags |= flag_hidden;
        st.groups.items[i] = flags;
        st.offsets.items[i] = total;
        total += if (hide) collapsedH(g, flags, m) else measure(ctx, g, m, flags);
    }
    // Balão de "digitando" no fim da conversa (tema de bolhas).
    const typing_bubble = g.variant == .bubbles and d.pflag(n, "typing-bubble", false) and cs.typing.items.len > 0;
    const typing_y = total;
    if (typing_bubble) total += 50;
    total += 16;
    show_ticks = d.pflag(n, "ticks", false);
    last_self_id = 0;
    {
        var k = msgs.len;
        while (k > 0) {
            k -= 1;
            if (msgs[k].msg.author == ctx.store.me) {
                last_self_id = if (msgs[k].pending) std.math.maxInt(Id) else msgs[k].msg.id;
                break;
            }
        }
    }

    const max_scroll = @max(0, total - r.h);
    // A pessoa está lendo lá em cima: nada dali é cortado (ver Store.trim). Quem diz é a
    // janela principal: a flutuante só mostra o fim.
    if (!pip) cs.reading = !sc.stick_bottom or cs.detached;
    // Soltou a barra de rolagem: acabou o arraste (ver abaixo).
    if (!c.ImGui_IsMouseDown(0)) bar_drag = 0;
    const dragging_bar = bar_drag == ch_id;
    // Mudou algo acima do que está na tela: mantém no lugar o que estava.
    if (sc.anchor_id != 0 and !sc.stick_bottom and sc.pos >= 0 and !dragging_bar) {
        if (ctx.store.find(cs, sc.anchor_id)) |am| if (@intFromPtr(am) >= @intFromPtr(msgs.ptr)) {
            const k = (@intFromPtr(am) - @intFromPtr(msgs.ptr)) / @sizeOf(StoredMessage);
            const delta = st.offsets.items[k] + sc.anchor_off - sc.pos;
            if (delta != 0) {
                sc.pos += delta;
                sc.target += delta;
            }
        };
    }
    // Perto do topo: pede as anteriores (depois de uma falha, com calma).
    // Só depois de soltar a barra: a lista crescendo no meio do arraste muda a proporção dela.
    if (!pip and !dragging_bar and cs.older == .idle and ctx.now_ms >= cs.older_retry_ms and msgs.len > 0 and sc.pos >= 0 and sc.pos < r.h * 0.6 + 200) ctx.act(.{ .load_older = ch_id });
    // Lendo o passado, perto do fim do que está carregado: pede as seguintes.
    if (!pip and cs.detached and cs.newer == .idle and ctx.now_ms >= cs.newer_retry_ms and msgs.len > 0 and sc.pos >= max_scroll - r.h * 0.6 - 200) ctx.act(.{ .load_newer = ch_id });
    // Pulo para uma mensagem (clique numa resposta): só no painel focado.
    if (!pip and st.jump != 0 and st.activeChannel() == ch_id) {
        const found = for (msgs, 0..) |m, i| {
            if (m.msg.id != st.jump) continue;
            sc.target = std.math.clamp(st.offsets.items[i] - r.h / 3, 0, max_scroll);
            sc.stick_bottom = false;
            // Longe: vai direto, sem passar (e baixar) tudo o que tem no caminho. Conversa
            // na memória que ainda não apareceu (um resultado da busca local): também, senão
            // o começo pelo fim, logo abaixo, desfaz o pulo.
            if (sc.pos < 0 or @abs(sc.pos - sc.target) > r.h * 3) sc.pos = sc.target;
            // Longa: a mensagem do pulo (resposta, busca, link) vem inteira.
            if (m.corte > 0) abrir(m.msg.id, true);
            flash_id = st.jump;
            flash_until = ctx.now_ms + 1600;
            break true;
        } else false;
        if (found) {
            st.jump = 0;
            st.jump_asked = 0;
            cs.pos_unread = false;
        } else if (cs.cached) {
            // Ainda no cache do disco: o histórico de verdade pode trazer ela.
        } else if (st.jump_asked != st.jump) {
            // Não está carregada: busca em volta dela.
            st.jump_asked = st.jump;
            ctx.act(.{ .fetch_around = .{ .channel = ch_id, .id = st.jump } });
        } else if (cs.around == .done or cs.around == .failed) {
            if (cs.around == .done)
                st.showToast(ctx.now_ms, false, "essa mensagem não existe mais", "that message no longer exists", .{})
            else
                st.showToast(ctx.now_ms, true, "não consegui carregar essa mensagem", "couldn't load that message", .{});
            st.jump = 0;
            st.jump_asked = 0;
        }
    }
    // Abrir na primeira não lida: a linha no alto da tela. Se ela já cabe na
    // última tela, fica no fim mesmo.
    if (!pip and cs.pos_unread and !cs.cached and cs.around != .loading) {
        cs.pos_unread = false;
        if (first_new) |k| {
            const fy = st.offsets.items[k] - new_line_h;
            if (fy < max_scroll) {
                sc.target = @max(0, fy - unread_bar_h - 12);
                sc.pos = sc.target;
                sc.stick_bottom = false;
                sc.anchor_id = 0;
            }
        }
    }
    // No fim da conversa (no presente) com a janela em foco: lida de verdade.
    // Fora disso, o que chegou fica não lido e a linha marca onde começa.
    if (cs.info.unread) {
        const at_present = sc.stick_bottom and !cs.detached and !cs.cached and !cs.pos_unread and cs.around != .loading and (st.jump == 0 or st.activeChannel() != ch_id);
        if (at_present and st.window_focused and !cs.hold_unread) {
            ctx.act(.{ .channel_seen = ch_id });
        } else if (cs.divider_after == 0) {
            cs.divider_after = @max(cs.read_id, 1);
            cs.divider_seen = false;
        }
    }
    // Com as configurações (ou um popup) por cima, a roda rola elas, não a conversa. Na
    // janela flutuante só conta o que está aberto nela.
    const hovered = ctx.hovering(r) and !popup.openHere(ctx) and
        (pip or (!st.settings.open and !arquivoAberto() and !autocomplete.over(ctx) and !@import("resize.zig").over(ctx)));
    if (sc.pos < 0 or sc.stick_bottom) {
        sc.target = max_scroll;
        if (sc.pos < 0) sc.pos = max_scroll;
    }
    // O visualizador de imagem e o que mais estiver por cima ficam com a roda (ampliar não
    // rola a conversa atrás).
    const wheel = if (hovered) ctx.wheelBelow(r) else 0;
    if (wheel != 0) {
        sc.target -= wheel * 120;
        sc.stick_bottom = false;
    }
    sc.target = std.math.clamp(sc.target, 0, max_scroll);
    // (Fora do presente, o fim da lista não é o fim da conversa.)
    if (sc.target >= max_scroll - 1 and !cs.detached) sc.stick_bottom = true;
    // Longe do fim e indo para lá (a conversa trocou, "Ir para o fim"): vai
    // direto. Passar por centenas de mensagens baixaria cada imagem do caminho.
    if (sc.stick_bottom and max_scroll - sc.pos > r.h * 3) sc.pos = max_scroll;
    sc.pos = anim.step(sc.pos, sc.target, 18);

    c.ImGui_SetNextWindowScroll(d.v(-1, sc.pos));
    const dl = d.beginRegion(ctx, region, r, c.ImGuiWindowFlags_NoScrollWithMouse);
    const fade_start = dl.*.VtxBuffer.Size;
    var s = c.ImGui_GetScrollY();
    // Arrastando a barra de rolagem desta conversa. Quem diz é o ImGui, não a posição do mouse: o
    // arraste vale até soltar, com o mouse em qualquer lugar, e um clique perto da borda não conta.
    // A alça de redimensionar painéis fica colada na barra: puxar ela não rola a conversa.
    if (larper_scrollbar_held() and (bar_drag == ch_id or pip or !@import("resize.zig").over(ctx))) {
        bar_drag = ch_id;
        if (@abs(s - sc.pos) > 1) {
            sc.pos = s;
            sc.target = s;
            sc.stick_bottom = s >= max_scroll - 1 and !cs.detached;
        }
    }
    c.ImGui_Dummy(d.v(r.w - 12, total));
    // Primeiro quadro da conversa: o ImGui ainda não sabe a altura e prende a
    // rolagem bem longe de onde ela está. Sem isso, desenharia (e baixaria) o
    // topo da conversa à toa. Uns pixels de diferença são normais: fica.
    if (s < sc.pos - r.h) s = sc.pos;

    const base = r.y - s + @max(0, r.h - total);
    var lo: usize = 0;
    var hi: usize = msgs.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (st.offsets.items[mid] + msgs[mid].height < s) lo = mid + 1 else hi = mid;
    }
    if (lo < msgs.len) {
        sc.anchor_id = msgs[lo].msg.id;
        sc.anchor_off = sc.pos - st.offsets.items[lo];
    } else sc.anchor_id = 0;

    // Papel pautado: linhas que rolam junto com a conversa + margem vermelha.
    if (d.pflag(n, "ruled", false)) {
        const lh = g.line_h;
        var ly = base + 8 + @floor(s / lh) * lh;
        while (ly < r.bottom()) : (ly += lh) d.line(dl, r.x, ly, r.right(), ly, ctx.col(.accent).mix(ctx.col(.link), 0.6).alpha(0.1), 1);
    }
    if (d.pflag(n, "margin-line", false)) {
        const mx = r.x + g.content_x - 12;
        d.line(dl, mx, r.y, mx, r.bottom(), ctx.col(.accent).alpha(0.35), 1);
        d.line(dl, mx + 3, r.y, mx + 3, r.bottom(), ctx.col(.accent).alpha(0.18), 1);
    }

    // (Na janela flutuante a lista começa no meio da conversa: nem "começo do canal".)
    if (!pip) topOfChannel(ctx, dl, g, cs, r, base + 8, top_h);
    // Os botões flutuantes pedem o mouse antes das mensagens: o que estiver
    // embaixo (uma imagem, a barra de ações) não pega o mesmo clique. A barra da
    // primeira não lida é da janela principal (ver a linha delas lá).
    var show_bar = !pip and divider_after != 0 and !cs.divider_seen and !cs.cached and !cs.pos_unread and n_new > 0;
    if (show_bar) if (first_new) |k| {
        const fy = st.offsets.items[k] - new_line_h;
        if (@abs(sc.pos - sc.target) < 2 and fy >= sc.pos and fy < sc.pos + r.h) {
            cs.divider_seen = true;
            show_bar = false;
        }
    };
    const none: d.Hit = .{ .hovered = false, .clicked = false, .held = false, .middle = false, .right = false, .ctrl = false };
    const bar = barRects(g, r);
    const first_hit = if (show_bar) d.hit(ctx, 0xF10A7_01, bar.first) else none;
    const read_hit = if (show_bar) d.hit(ctx, 0xF10A7_02, bar.read) else none;
    const present_hit = if (cs.detached) d.hit(ctx, 0xF10A7_03, presentRect(r)) else none;
    const bottom_r: d.Rect = .{ .x = if (sc.jump_left) r.x + 16 else r.right() - 52, .y = r.bottom() - 52, .w = 36, .h = 36 };
    jump_band = .{ bottom_r.y, bottom_r.bottom() };
    rtl_under_jump = false;
    const bottom_hit = if (!sc.stick_bottom) d.hit(ctx, 0xF10A7_04, bottom_r) else none;
    const over_float = first_hit.hovered or read_hit.hovered or present_hit.hovered or bottom_hit.hovered;
    if (first_new) |k| newLine(ctx, dl, g, r, base + st.offsets.items[k] - new_line_h);

    const sel = selectionRange(ctx, cs, msgs);
    body_zone = null;
    var probe: rich.Probe = .{ .x = ctx.mouse.x, .y = ctx.mouse.y };
    var probe_idx: ?usize = null;
    var i = lo;
    while (i < msgs.len) : (i += 1) {
        const oy = st.offsets.items[i];
        if (oy > s + r.h) break;
        const y = base + oy;
        if (st.groups.items[i] & flag_hidden != 0) {
            drawCollapsed(ctx, dl, g, &msgs[i], st.groups.items[i], r, y);
            qa.mark(.{ .x = r.x, .y = y, .w = r.w, .h = msgs[i].height }, "msg:{d}", .{msgs[i].msg.id});
            continue;
        }
        const under = hovered and !over_float and ctx.mouse.y >= y and ctx.mouse.y < y + msgs[i].height;
        if (under) probe_idx = i;
        var from: u32 = 1;
        var to: u32 = 0;
        if (sel) |sr| if (i >= sr.first and i <= sr.last) {
            from = if (i == sr.first) sr.o0 else 0;
            to = if (i == sr.last) sr.o1 else emb.textLen(&msgs[i]);
        };
        const entry_start = dl.*.VtxBuffer.Size;
        drawMessage(ctx, dl, g, &msgs[i], st.groups.items[i], r, y, under, from, to, if (under) &probe else null);
        // (Só as do fim podem ter chegado agora: o Store guarda as últimas oito.)
        if (i + 8 >= msgs.len) messageEntry(ctx, dl, entry_start, &msgs[i], view, r, y);
        qa.mark(.{ .x = r.x, .y = y, .w = r.w, .h = msgs[i].height }, "msg:{d}", .{msgs[i].msg.id});
        // A última mensagem inteira na tela: o mascote do canto pode sentar em cima dela.
        if (y >= r.y and y + msgs[i].height <= r.bottom()) mascote_pet.anchor(.last_msg, .{ .x = r.x, .y = y, .w = r.w, .h = msgs[i].height }, ctx.now_ms);
        qa.mark(.{ .x = r.x, .y = y, .w = r.w, .h = msgs[i].height }, "msg-index:{d}", .{msgs.len - 1 - i});
    }

    if (typing_bubble) {
        const ty = base + typing_y + 10;
        const uid = cs.typing.items[0].user;
        const left: f32 = r.x + 20;
        if (g.avatar > 0) w.avatarIn(ctx, dl, g.guild, left + g.avatar / 2, ty + 18, g.avatar, uid, g.shape, null, 1);
        const bx = left + (if (g.avatar > 0) g.avatar + 10 else 0);
        const br: d.Rect = .{ .x = bx, .y = ty, .w = 64, .h = 36 };
        d.rect(dl, br, ctx.col(.bubble_other), 18);
        w.typingDots(dl, br.x + 24, br.y + 19, ctx.col(.muted), ctx.now_ms);
    }

    // Botão fixo do topo enquanto a primeira não lida não apareceu na tela.
    if (show_bar) unreadBar(ctx, dl, g, bar, ch_id, n_new, first_new == null, first_hit, read_hit);
    if (cs.around == .loading) loadingPill(ctx, dl, g, r);
    if (cs.detached) presentBar(ctx, dl, g, r, ch_id, present_hit);

    // O layout das mensagens (cozy, irc, bubbles): o QA sabe o que esperar de cada um.
    qa.mark(r, "msg-layout:{s}", .{@tagName(g.variant)});
    qa.mark(r, "msg-list", .{});
    qa.mark(.{ .x = r.right() - 5, .y = r.y + r.h - 60, .w = 4, .h = 40 }, "msg-scrollbar", .{});
    qa.mark(.{ .x = r.right() - 5, .y = r.y + 40, .w = 4, .h = 40 }, "msg-scrollbar-top", .{});

    // Seleção de texto e botão direito.
    if (probe_idx) |pi| {
        const m = &msgs[pi];
        const off = probe.out orelse (if (ctx.mouse.x < r.x + g.content_x) @as(u32, 0) else emb.textLen(m));
        // Com uma janela por cima (um arquivo aberto, a mesa de som…), o clique e o arraste são
        // dela: a conversa de trás não começa seleção nem abre menu.
        const na_frente = c.ImGui_IsWindowHovered(c.ImGuiHoveredFlags_RootAndChildWindows | c.ImGuiHoveredFlags_AllowWhenBlockedByActiveItem);
        if (!ctx.hot and na_frente) {
            // Link no caminho: já pediu a mãozinha, e ela vale mais que o cursor de texto.
            if (probe.out != null and c.ImGui_GetMouseCursor() != c.ImGuiMouseCursor_Hand) c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_TextInput);
            // Alt+clique, como no Discord: a conversa volta a ser não lida a partir desta
            // mensagem (o mesmo "Marcar como não lida" do menu dela), sem começar seleção.
            const alt_click = c.ImGui_IsMouseClicked(0) and ctx.io.*.KeyAlt and !pip and m.msg.id != 0;
            if (alt_click) ctx.act(.{ .mark_unread = m.msg.id });
            // A barra de rolagem fica por cima da lista: quem a arrasta não está selecionando.
            if (!alt_click and c.ImGui_IsMouseClicked(0) and ctx.mouse.x < r.right() - scrollbar_zone) {
                st.selection = .{ .channel = ch_id, .a_id = m.msg.id, .a_off = off, .b_id = m.msg.id, .b_off = off, .dragging = true };
                // Duplo clique: na palavra, seleciona ela; no espaço vazio do corpo, responde
                // (ou edita a nossa), sem seleção nenhuma.
                if (c.ImGui_IsMouseDoubleClicked(0)) {
                    if (doubleClick(ctx, m, probe.on_text)) st.selection = .{} else selectWord(st, m, off);
                }
            }
            // O menu da mensagem (responder, editar, thread...) é da caixa da janela principal.
            if (c.ImGui_IsMouseClicked(1) and !pip) ctx.popup(.{ .menu = .{ .kind = .message, .id = m.msg.id, .x = ctx.mouse.x, .y = ctx.mouse.y } });
            // Os plugins que ouvem "click" (larper.on) recebem o mesmo clique, e o app ainda
            // faz o dele. Na janela flutuante, não (como o menu da mensagem).
            if (!pip) pluginClick(ctx, m, r);
        }
        // Entre as linhas de um cartão não há texto sob o mouse: fica onde estava.
        const in_gap = probe.out == null and m.msg.embeds.len > 0 and st.selection.b_id == m.msg.id;
        if (st.selection.dragging and st.selection.channel == ch_id and c.ImGui_IsMouseDown(0) and !c.ImGui_IsMouseDoubleClicked(0) and !in_gap) {
            st.selection.b_id = m.msg.id;
            st.selection.b_off = off;
        }
    }
    if (st.selection.dragging and !c.ImGui_IsMouseDown(0)) st.selection.dragging = false;
    if (!st.selection.empty() and st.selection.channel == ch_id and ctx.io.*.KeyCtrl and c.ImGui_IsKeyPressed(c.ImGuiKey_C) and !ctx.io.*.WantTextInput and !arquivoAberto()) {
        if (popup.selectionText(ctx)) |txt| ctx.act(.{ .copy = txt });
    }
    channelFade(dl, fade_start, view, r, ctx.now_ms);
    sc.jump_left = rtl_under_jump;
    // Voltar para o fim: desenhado dentro da própria região (fica por baixo
    // das configurações e de menus) e com o clique direto pelo mouse.
    if (!sc.stick_bottom) {
        const br = bottom_r;
        const hb = bottom_hit;
        qa.mark(br, "jump-bottom", .{});
        mascote_pet.anchor(.jump, br, ctx.now_ms);
        d.shadow(dl, br, 18, 8, ctx.col(.shadow));
        d.circle(dl, br.x + 18, br.y + 18, 18, if (hb.hovered) ctx.col(.accent) else ctx.col(.elevated));
        icons.chevron(dl, br.x + 18, br.y + 19, (if (hb.hovered) ctx.col(.accent_text) else ctx.col(.text)).u(), 1);
        d.tip(ctx, br, i18n.tr("Ir para o fim", "Jump to present"), hb.hovered);
        if (hb.clicked) {
            if (cs.detached) {
                ctx.act(.{ .jump_present = ch_id });
            } else {
                sc.stick_bottom = true;
                sc.target = max_scroll;
            }
        }
    }
    c.ImGui_EndChild();
}

const new_line_h: f32 = 24;

/// A faixa de altura do botão de voltar ao fim neste quadro, e se um texto alinhado à
/// direita passou nela (o botão vai para a esquerda no próximo quadro).
var jump_band: [2]f32 = .{ 0, 0 };
var rtl_under_jump = false;

fn noteRtlText(y: f32, t: rich.Measure) void {
    if (t.last_right and y < jump_band[1] and y + t.h > jump_band[0]) rtl_under_jump = true;
}

/// Onde termina a área de texto do campo ativo (imgui_widgets.cpp): o QA clica ali.
extern var larper_input_text_right: f32;
extern var larper_input_caret: [2]f32;
const unread_bar_h: f32 = 30;

/// A linha vermelha "NOVAS MENSAGENS" entre a última lida e a primeira não lida.
fn newLine(ctx: *d.Ctx, dl: *c.ImDrawList, g: Geo, r: d.Rect, y: f32) void {
    const col = ctx.col(.danger);
    const label = i18n.tr("NOVAS MENSAGENS", "NEW MESSAGES");
    const font = g.fam.get(.bold);
    const fs: f32 = 11;
    const tw = d.width(font, fs, label);
    const cy = y + new_line_h / 2;
    const right = r.right() - 20;
    const pill: d.Rect = .{ .x = right - tw - 12, .y = cy - 8, .w = tw + 12, .h = 16 };
    d.line(dl, r.x + 16, cy, pill.x, cy, col, 1);
    d.rect(dl, pill, col, @min(4, ctx.th.radius + 1));
    d.text(dl, font, fs, pill.x + 6, d.centerY(pill, fs), d.Rgba.white, label);
    qa.mark(.{ .x = r.x, .y = y, .w = r.w, .h = new_line_h }, "new-line", .{});
}

const BarRects = struct { bar: d.Rect, first: d.Rect, read: d.Rect };

fn barRects(g: Geo, r: d.Rect) BarRects {
    const bar: d.Rect = .{ .x = r.x + 12, .y = r.y + 6, .w = r.w - 36, .h = unread_bar_h };
    const read_w = d.width(g.fam.get(.semibold), 13, i18n.tr("marcar como lida", "mark as read")) + 24;
    return .{
        .bar = bar,
        .first = .{ .x = bar.x, .y = bar.y, .w = bar.w - read_w, .h = bar.h },
        .read = .{ .x = bar.right() - read_w, .y = bar.y, .w = read_w, .h = bar.h },
    };
}

/// "N novas mensagens · ir para a primeira" e "marcar como lida", fixo no topo.
fn unreadBar(ctx: *d.Ctx, dl: *c.ImDrawList, g: Geo, rects: BarRects, ch: Id, n: u32, more: bool, fh: d.Hit, rh: d.Hit) void {
    const bar = rects.bar;
    const first = rects.first;
    const read = rects.read;
    const font = g.fam.get(.semibold);
    const fs: f32 = 13;
    const read_lbl = i18n.tr("marcar como lida", "mark as read");
    qa.mark(first, "unread-bar-first", .{});
    qa.mark(read, "unread-bar-read", .{});
    const radius = @min(8, ctx.th.radius + 2);
    d.shadow(dl, bar, radius, 8, ctx.col(.shadow).alpha(0.5));
    d.rect(dl, bar, ctx.col(.accent), radius);
    const ink = ctx.col(.accent_text);
    if (fh.hovered) d.rectFlags(dl, first, ink.alpha(0.12), radius, c.ImDrawFlags_RoundCornersLeft);
    if (rh.hovered) d.rectFlags(dl, read, ink.alpha(0.12), radius, c.ImDrawFlags_RoundCornersRight);
    var buf: [96]u8 = undefined;
    const plus: []const u8 = if (more) "+" else "";
    const t = if (n == 1 and !more)
        i18n.tr("1 nova mensagem · ir para a primeira", "1 new message · jump to the first")
    else
        i18n.fmt(&buf, "{d}{s} novas mensagens · ir para a primeira", "{d}{s} new messages · jump to the first", .{ n, plus });
    _ = d.textClipped(dl, font, fs, first.x + 12, d.centerY(bar, fs), ink, t, first.w - 18);
    d.line(dl, read.x, bar.y + 7, read.x, bar.bottom() - 7, ink.alpha(0.35), 1);
    d.text(dl, font, fs, read.x + 12, d.centerY(bar, fs), ink, read_lbl);
    if (fh.clicked) ctx.act(.{ .jump_first_unread = ch });
    if (rh.clicked) ctx.act(.{ .mark_read = ch });
}

/// Buscando em volta de uma mensagem: o aviso fica por cima do que está na tela.
fn loadingPill(ctx: *d.Ctx, dl: *c.ImDrawList, g: Geo, r: d.Rect) void {
    const label = i18n.tr("Carregando…", "Loading…");
    const font = g.fam.get(.semibold);
    const tw = d.width(font, 13, label);
    const p: d.Rect = .{ .x = r.x + (r.w - tw - 28) / 2, .y = r.y + 44, .w = tw + 28, .h = 28 };
    d.rect(dl, p, ctx.col(.elevated), 14);
    d.border(dl, p, ctx.col(.border), 14, 1);
    d.text(dl, font, 13, p.x + 14, d.centerY(p, 13), ctx.col(.text), label);
    qa.mark(p, "around-loading", .{});
}

fn presentRect(r: d.Rect) d.Rect {
    return .{ .x = r.x + 12, .y = r.bottom() - 42, .w = @max(120, r.w - 80), .h = 30 };
}

/// Fora do presente: as mensagens de agora não estão aqui.
fn presentBar(ctx: *d.Ctx, dl: *c.ImDrawList, g: Geo, r: d.Rect, ch: Id, hb: d.Hit) void {
    const font = g.fam.get(.semibold);
    const fs: f32 = 13;
    const bar = presentRect(r);
    qa.mark(bar, "present-bar", .{});
    const radius = @min(8, ctx.th.radius + 2);
    d.shadow(dl, bar, radius, 8, ctx.col(.shadow).alpha(0.5));
    d.rect(dl, bar, if (hb.hovered) ctx.col(.accent) else ctx.col(.elevated), radius);
    d.border(dl, bar, ctx.col(.border), radius, 1);
    const lbl = i18n.tr("Voltar ao presente", "Jump to present");
    const lw = d.width(font, fs, lbl);
    const ink = if (hb.hovered) ctx.col(.accent_text) else ctx.col(.text);
    _ = d.textClipped(dl, g.fam.get(.regular), fs, bar.x + 12, d.centerY(bar, fs), if (hb.hovered) ink else ctx.col(.muted), i18n.tr("Você está vendo mensagens antigas", "You're viewing older messages"), bar.w - lw - 36);
    d.text(dl, font, fs, bar.right() - lw - 12, d.centerY(bar, fs), ink, lbl);
    if (hb.clicked) ctx.act(.{ .jump_present = ch });
}

/// Cada painel (a conversa, os da tela dividida, a janela flutuante): o canal que ele
/// mostra, desde quando (só o que chega depois disso entra animado) e o começo da troca de
/// canal (a conversa nova entra com um esmaecer curto e sobe uns pixels, em vez de
/// aparecer de supetão).
const View = struct {
    region: usize = 0,
    ch: Id = 0,
    shown_ms: i64 = 0,
    /// A troca começa quando a conversa aparece (depois do esqueleto, se ele veio antes).
    fade_t0: i64 = 0,
    drawn: bool = false,
    /// A primeira vez deste painel (o app acabou de abrir): sem troca para animar.
    first: bool = true,
};
var views: [4]View = @splat(.{});

fn viewOf(ctx: *const d.Ctx, region: [*:0]const u8, ch: Id) *View {
    const key = @intFromPtr(region);
    const slot = for (&views) |*f| {
        if (f.region == key or f.region == 0) break f;
    } else &views[0];
    if (slot.region != key or slot.ch != ch) {
        slot.* = .{ .region = key, .ch = ch, .shown_ms = ctx.now_ms, .first = slot.region != key };
    }
    return slot;
}

/// A troca de canal: uns 120 ms (com a velocidade do tema).
const switch_ms: f32 = 120;

fn channelFade(dl: *c.ImDrawList, start: c_int, view: *View, r: d.Rect, now_ms: i64) void {
    if (!view.drawn) {
        view.drawn = true;
        if (!view.first) view.fade_t0 = now_ms;
    }
    if (view.fade_t0 == 0) return;
    const k = anim.g(.navegacao).since(view.fade_t0, switch_ms);
    if (k >= 1) return;
    // (A mola passa um tico do fim: o deslize sim, a opacidade não.)
    d.transformVerts(dl, start, d.v(r.x, r.y), 1, 8 * (1 - k), @min(1, 0.2 + 0.8 * k));
}

/// A entrada de uma mensagem que chegou ao vivo: esmaece e sobe uns pixels.
const entry_ms: f32 = 180;
const entry_rise: f32 = 6;

/// A mensagem que chegou agora há pouco (do gateway ou da caixa de texto) entra
/// esmaecendo e subindo; as do histórico, de um pulo, de uma página nova ou do cache
/// aparecem paradas (anim.zig `entering`).
fn messageEntry(ctx: *d.Ctx, dl: *c.ImDrawList, start: c_int, m: *const StoredMessage, view: *const View, r: d.Rect, y: f32) void {
    if (!anim.on(.conversa)) return;
    const t = anim.entering(ctx.store.arrivedAt(m), view.shown_ms, ctx.now_ms, anim.duration(entry_ms)) orelse return;
    anim.active = true;
    const k = anim.curve(t);
    d.transformVerts(dl, start, d.v(r.x + r.w / 2, y), 1, entry_rise * (1 - k), anim.easeOut(t));
}

/// Altura de uma mensagem recolhida: só uma linha (e o separador do dia).
fn collapsedH(g: Geo, flags: u8, m: *StoredMessage) f32 {
    const day = flags & flag_day != 0;
    const h: f32 = switch (g.variant) {
        .irc => (if (day) g.line_h + 10 else 0) + g.line_h + 4,
        else => (if (day) @as(f32, 46) else 0) + 30,
    };
    // Quando for mostrada, mede de novo do zero.
    m.layout_w = -1;
    m.height = h;
    return h;
}

/// "Mensagem de alguém ignorado — mostrar" no lugar da mensagem.
fn drawCollapsed(ctx: *d.Ctx, dl: *c.ImDrawList, g: Geo, m: *StoredMessage, flags: u8, r: d.Rect, y_in: f32) void {
    var y = y_in;
    const fam = g.fam;
    const irc = g.variant == .irc;
    if (flags & flag_day != 0) {
        if (irc) {
            daySeparator(ctx, dl, fam, r, y + (g.line_h + 10) / 2, m.msg.timestamp, true);
            y += g.line_h + 10;
        } else {
            daySeparator(ctx, dl, fam, r, y + 23, m.msg.timestamp, false);
            y += 46;
        }
    }
    const row_h: f32 = if (irc) g.line_h + 4 else 30;
    const cy = y + row_h / 2;
    const x = switch (g.variant) {
        .cozy => r.x + g.content_x,
        .irc => r.x + 10,
        .bubbles => r.x + 20,
    };
    const ignored = ctx.st.filtros.isIgnored(m.msg.author);
    // Quem recolheu pode dizer por quê (filtro de um plugin).
    var lb: [120]u8 = undefined;
    const plugin_label: []const u8 = if (decoIndex(true)) |ix| ix.view(m, ctx.store.me).label else "";
    const label = if (ignored)
        i18n.tr("Mensagem de alguém ignorado — ", "Message from someone you ignored — ")
    else if (plugin_label.len > 0)
        d.printClip(&lb, "{s} — ", .{plugin_label})
    else
        i18n.tr("Mensagem filtrada — ", "Filtered message — ");
    const fs: f32 = 13;
    const lw = d.width(fam.get(.italic), fs, label);
    d.text(dl, fam.get(.italic), fs, x, cy - fs * 0.6, ctx.col(.faint), label);
    const show = i18n.tr("mostrar", "show");
    const sw = d.width(fam.get(.semibold), fs, show);
    const sr: d.Rect = .{ .x = x + lw - 2, .y = cy - 11, .w = sw + 4, .h = 22 };
    const hb = d.hit(ctx, @truncate(m.msg.id ^ 0x41DE_5EE), sr);
    qa.mark(sr, "hidden-show:{d}", .{m.msg.id});
    const lc = if (hb.hovered) ctx.col(.text) else ctx.col(.link);
    d.text(dl, fam.get(.semibold), fs, x + lw, cy - fs * 0.6, lc, show);
    if (hb.hovered) d.line(dl, x + lw, cy + fs * 0.55, x + lw + sw, cy + fs * 0.55, lc, 1);
    if (hb.clicked) ctx.st.filtros.reveal(ctx.st.gpa, m.msg.id);
    qa.mark(.{ .x = r.x, .y = y, .w = r.w, .h = row_h }, "hidden:{d}", .{m.msg.id});
}

/// Um arquivo da conversa (ou um código como imagem) aberto por cima da janela principal.
fn arquivoAberto() bool {
    return @import("ver_arquivo.zig").isOpen() or @import("codigo_imagem.zig").isOpen();
}

fn selectWord(st: anytype, m: *const StoredMessage, off: u32) void {
    const word = emb.wordAt(m, off);
    st.selection.a_off = word[0];
    st.selection.b_off = word[1];
    st.selection.dragging = false;
}

fn topOfChannel(ctx: *d.Ctx, dl: *c.ImDrawList, g: Geo, cs: anytype, r: d.Rect, y: f32, h: f32) void {
    const fam = g.fam;
    const x = r.x + g.content_x;
    switch (cs.older) {
        .loading, .idle => {
            // Três pontinhos enquanto a página chega.
            if (cs.older == .loading) w.typingDots(dl, r.x + r.w / 2 - 7, y + h / 2, ctx.col(.muted), ctx.now_ms);
        },
        .done => {
            var buf: [128]u8 = undefined;
            const t = if (cs.info.guild == 0)
                i18n.fmt(&buf, "Este é o começo da conversa com {s}.", "This is the beginning of your conversation with {s}.", .{cs.info.name})
            else if (cs.info.thread != null)
                i18n.fmt(&buf, "Este é o começo da thread {s}", "This is the start of the thread {s}", .{cs.info.name})
            else if (cs.info.kind == .voice)
                i18n.fmt(&buf, "Este é o começo do chat de ♪{s}.", "This is the start of the chat of ♪{s}.", .{cs.info.name})
            else
                i18n.fmt(&buf, "Este é o começo de #{s}.", "This is the start of #{s}.", .{cs.info.name});
            const tw = d.textClipped(dl, fam.get(.semibold), 15, x, y + h / 2 - 10, ctx.col(.muted), t, r.w - g.content_x - 16);
            // A DM nova, vazia: "Acenar para…" com uma figurinha, como no Discord (ui/extras.zig).
            if (cs.info.guild == 0 and x + tw + 220 < r.right()) @import("extras.zig").botaoAcenoDm(ctx, dl, cs, x + tw + 14, y + h / 2);
        },
    }
    qa.mark(.{ .x = r.x, .y = y, .w = r.w, .h = h }, "channel-top", .{});
}

/// A conversa não carregou (sem rede, 5xx, sem permissão).
fn loadFailed(ctx: *d.Ctx, g: Geo, r: d.Rect, ch_id: Id) void {
    const dl = ctx.dl;
    const f = g.fam.get(.medium);
    const msg = i18n.tr("Não consegui carregar as mensagens.", "Couldn't load the messages.");
    const again = i18n.tr("Tentar de novo", "Try again");
    const cy = r.y + r.h / 2;
    d.text(dl, f, 15, r.x + (r.w - d.width(f, 15, msg)) / 2, cy - 30, ctx.col(.muted), msg);
    const bw = d.width(f, 14, again) + 28;
    const br: d.Rect = .{ .x = r.x + (r.w - bw) / 2, .y = cy, .w = bw, .h = 32 };
    const hb = d.hitRaw(ctx, br);
    qa.mark(br, "history-retry", .{});
    d.rect(dl, br, if (hb.hovered) ctx.col(.accent) else ctx.col(.elevated), ctx.th.radius);
    d.text(dl, f, 14, br.x + 14, d.centerY(br, 14), if (hb.hovered) ctx.col(.accent_text) else ctx.col(.text), again);
    if (hb.clicked) ctx.act(.{ .retry_history = ch_id });
}

fn skeleton(ctx: *d.Ctx, g: Geo, r: d.Rect) void {
    // Um brilho passa pelas linhas enquanto a conversa chega, a 20 quadros por segundo e só
    // com ela na tela. Sem conexão a resposta não vem tão cedo: fica parado em vez de animar
    // (e com "Reduzir movimento" também).
    const live = ctx.store.connection == .ready and anim.on(.conversa);
    if (live) anim.every(50);
    const col = ctx.col(.text).alpha(0.06);
    var bars: [64]movimento.Bar = undefined;
    var nb: usize = 0;
    var y = r.bottom() - 40;
    var k: usize = 0;
    while (y > r.y + 20) : (k += 1) {
        const wfrac = 0.35 + @as(f32, @floatFromInt((k * 37) % 50)) / 100.0;
        const x0 = r.x + (if (g.variant == .bubbles) @as(f32, 20) else 16);
        const tx = x0 + (if (g.variant == .cozy and g.avatar > 0) g.avatar + 16 else 0);
        var row: [3]movimento.Bar = undefined;
        var nr: usize = 0;
        if (g.avatar > 0 and g.variant == .cozy) {
            row[nr] = .{ .r = .{ .x = x0, .y = y - 6 - g.avatar / 2, .w = g.avatar, .h = g.avatar }, .radius = g.avatar / 2 };
            nr += 1;
        }
        row[nr] = .{ .r = .{ .x = tx, .y = y - 18, .w = 90, .h = 10 }, .radius = 5 };
        row[nr + 1] = .{ .r = .{ .x = tx, .y = y - 2, .w = (r.w - tx + r.x - 60) * wfrac, .h = 10 }, .radius = 5 };
        nr += 2;
        for (row[0..nr]) |b| {
            d.rect(ctx.dl, b.r, col, b.radius);
            if (nb < bars.len) {
                bars[nb] = b;
                nb += 1;
            }
        }
        y -= 62;
    }
    if (live) movimento.shimmer(ctx.dl, r, bars[0..nb], ctx.col(.text).alpha(0.025), ctx.now_ms);
    // O mascote digitando "..." por cima, enquanto as mensagens chegam.
    if (r.h > 200 and r.w > 200) {
        mascote.inApp(ctx, ctx.dl, r.x + r.w / 2, r.y + r.h * 0.42, 92, .loading, .history, if (ctx.store.connection == .ready) 30 else 0);
    }
}

fn snippet(buf: []u8, s: []const u8) []const u8 {
    var n: usize = 0;
    for (s) |ch| {
        if (n >= buf.len) break;
        buf[n] = if (ch == '\n') ' ' else ch;
        n += 1;
    }
    // Não termina no meio de um caractere UTF-8.
    while (n > 0 and n < s.len and (s[n] & 0xC0) == 0x80) n -= 1;
    return buf[0..n];
}

/// Texto citado numa resposta: o da original, ou só um aviso se ela está
/// recolhida (ignorado/filtro).
fn quotedText(ctx: *d.Ctx, m: *StoredMessage) []const u8 {
    if (ctx.st.filtros.hides(m, ctx.store.me)) return i18n.tr("mensagem recolhida", "collapsed message");
    if (decoIndex(true)) |ix| if (ix.collapses(m, ctx.store.me) and !ctx.st.filtros.revealed.contains(m.msg.id)) return i18n.tr("mensagem recolhida", "collapsed message");
    return m.msg.content;
}

/// Frase da prévia quando a original não tem texto nem um nome para mostrar.
fn replyPhrase(k: reply_preview.Kind) []const u8 {
    return switch (k) {
        .file, .files, .image, .video => i18n.tr("Clique para ver o anexo", "Click to see attachment"),
        .voice => i18n.tr("Mensagem de voz", "Voice message"),
        .sticker => i18n.tr("Figurinha", "Sticker"),
        .poll => i18n.tr("Enquete", "Poll"),
        .text, .embed, .empty => i18n.tr("Clique para ver a mensagem", "Click to see message"),
    };
}

/// Original sem texto: um ícone pequeno e o que ela tem. O nome que veio dela
/// (arquivo, figurinha, pergunta, título do embed) fica normal; a frase, em itálico.
fn replyMedia(dl: *c.ImDrawList, fam: *d.Family, ref: *const StoredMessage, id: Id, x: f32, y: f32, max_w: f32, col: d.Rgba) void {
    replyLabel(dl, fam, reply_preview.of(&ref.msg), id, x, y, max_w, col);
}

/// O mesmo, a partir da etiqueta (a da mensagem carregada, ou a que veio junto da
/// resposta, `Store.replyRef`).
fn replyLabel(dl: *c.ImDrawList, fam: *d.Family, lb: reply_preview.Label, id: Id, x: f32, y: f32, max_w: f32, col: d.Rgba) void {
    const ic = col.u();
    // 14 px: cabe na linha de 13 px, centrado nela.
    const s: f32 = 0.6;
    const icx = x + 7;
    const icy = y + 9;
    var xx = x;
    switch (lb.kind) {
        .file, .files => icons.file(dl, icx, icy, s, ic),
        .image, .video => icons.picture(dl, icx, icy, s, ic),
        .sticker => icons.sticker(dl, icx, icy, s, ic),
        .voice => icons.voice(dl, icx, icy, s, ic),
        .poll => icons.poll(dl, icx, icy, s, ic),
        .text, .embed, .empty => {},
    }
    if (lb.kind != .text and lb.kind != .embed and lb.kind != .empty) {
        qa.mark(.{ .x = x - 1, .y = y + 1, .w = 16, .h = 16 }, "reply-icon:{d}", .{id});
        xx += 19;
    }
    var sb: [120]u8 = undefined;
    const named = lb.text.len > 0;
    const tw = d.textClipped(dl, fam.get(if (named) .regular else .italic), 13, xx, y + 1, col, if (named) snippet(&sb, lb.text) else replyPhrase(lb.kind), max_w - (xx - x));
    qa.mark(.{ .x = x, .y = y, .w = xx - x + tw, .h = reply_h }, "reply-kind:{d}:{s}", .{ id, @tagName(lb.kind) });
}

/// A mesma prévia em texto puro, com a etiqueta entre colchetes (temas de terminal).
fn ttyReplyLabel(buf: []u8, lb: reply_preview.Label) []const u8 {
    var nb: [96]u8 = undefined;
    const name = snippet(&nb, lb.text);
    return switch (lb.kind) {
        .file => i18n.fmt(buf, "[arquivo] {s}", "[file] {s}", .{name}),
        .files => i18n.tr("[anexos]", "[attachments]"),
        .image => i18n.tr("[imagem]", "[image]"),
        .video => i18n.tr("[vídeo]", "[video]"),
        .sticker => i18n.fmt(buf, "[figurinha] {s}", "[sticker] {s}", .{name}),
        .voice => i18n.tr("[mensagem de voz]", "[voice message]"),
        .poll => i18n.fmt(buf, "[enquete] {s}", "[poll] {s}", .{name}),
        .text, .embed => snippet(buf, lb.text),
        .empty => i18n.tr("[sem texto]", "[no text]"),
    };
}

/// O texto depois do nome na linha de quem usou o comando: "usou /eco", "usou Ver perfil"
/// (o comando de um menu vai sem a barra). `cmd`: onde o comando fica no texto, para ele
/// aparecer destacado.
fn usoText(buf: []u8, u: *const types.Interacao) struct { text: []const u8, cmd_at: usize, cmd_len: usize } {
    if (u.len == 0) {
        const t = if (u.kind == 1) i18n.tr("usou um comando", "used a command") else i18n.tr("usou um app", "used an app");
        return .{ .text = t, .cmd_at = 0, .cmd_len = 0 };
    }
    var cb: [types.Interacao.max_nome + 1]u8 = undefined;
    const cmd = if (u.kind == 1) std.fmt.bufPrint(&cb, "/{s}", .{u.nome()}) catch u.nome() else u.nome();
    // O lugar do comando na frase é do idioma ("used {s}", "{s} を使用"…).
    const tpl = i18n.tr("usou {s}", "used {s}");
    const at = std.mem.indexOf(u8, tpl, "{s}") orelse {
        const t = std.fmt.bufPrint(buf, "{s} {s}", .{ tpl, cmd }) catch tpl;
        return .{ .text = t, .cmd_at = @min(tpl.len + 1, t.len), .cmd_len = t.len -| (tpl.len + 1) };
    };
    const t = std.fmt.bufPrint(buf, "{s}{s}{s}", .{ tpl[0..at], cmd, tpl[at + 3 ..] }) catch return .{ .text = tpl, .cmd_at = 0, .cmd_len = 0 };
    return .{ .text = t, .cmd_at = at, .cmd_len = cmd.len };
}

/// Linha "fulano usou /comando" em cima da resposta de um bot (no lugar da prévia da
/// resposta, como no Discord): o avatar e o nome de quem usou, na cor do cargo e clicável
/// (o perfil; o botão direito, o menu da pessoa), e o comando.
fn usoLine(ctx: *d.Ctx, dl: *c.ImDrawList, g: Geo, m: *const StoredMessage, u: *const types.Interacao, x: f32, y: f32, max_w: f32, spine_x: ?f32, on_accent: bool, pst: parts.States) void {
    const fam = g.fam;
    const rr: d.Rect = .{ .x = x, .y = y, .w = max_w, .h = reply_h };
    qa.mark(rr, "uso-line:{d}:{d}", .{ m.msg.id, u.user });
    parts.mark(rr, .message_reply, pst);
    if (spine_x) |sx| {
        c.ImDrawList_PathClear(dl);
        c.ImDrawList_PathLineTo(dl, d.v(sx, y + reply_h));
        c.ImDrawList_PathLineTo(dl, d.v(sx, y + 14));
        c.ImDrawList_PathArcTo(dl, d.v(sx + 6, y + 14), 6, std.math.pi, std.math.pi * 1.5, 0);
        c.ImDrawList_PathLineTo(dl, d.v(x - 4, y + 8));
        c.ImDrawList_PathStroke(dl, ctx.col(.faint).alpha(0.6).u(), 2, 0);
    }
    const muted = parts.colorOr(ctx, parts.look(ctx, .message_reply, pst).color, if (on_accent) ctx.col(.bubble_self_text).alpha(0.75) else ctx.col(.muted));
    const gid = guildOf(ctx, m.msg.channel);
    var xx = x;
    if (g.avatar > 0) {
        w.avatarIn(ctx, dl, gid, xx + 8, y + 9, 16, u.user, .circle, null, 1);
        xx += 20;
    }
    const name = ctx.store.nameIn(gid, u.user) orelse "?";
    const nc = if (on_accent) ctx.col(.bubble_self_text) else w.nameColor(ctx, gid, u.user);
    const nf = fam.get(.semibold);
    const nw = w.nameText(ctx, dl, nf, 13, xx, y + 1, nc, if (on_accent) 0 else gid, u.user, name, @max(max_w * 0.5 - (xx - x), 24));
    const nr: d.Rect = .{ .x = xx, .y = y, .w = nw, .h = 18 };
    w.markName(nr, "uso", u.user, name);
    nameHit(ctx, gid, u.user, m.msg.id, nr, 7);
    if (ctx.hovering(nr)) d.line(dl, xx, nr.bottom() - 2, xx + nw, nr.bottom() - 2, nc, 1);
    xx += nw;
    if (!on_accent) xx += w.botTag(ctx, dl, xx, y + 9, ctx.store.user(u.user), false, 1);
    xx += 5;
    // Botão direito no resto da linha: o menu da mensagem, como em qualquer parte dela.
    const rest: d.Rect = .{ .x = xx, .y = y, .w = @max(x + max_w - xx, 0), .h = reply_h };
    const hb = d.hitUnder(ctx, @truncate(m.msg.id ^ 0x0505), rest);
    if (hb.right and !ctx.pip) ctx.popup(.{ .menu = .{ .kind = .message, .id = m.msg.id, .x = ctx.mouse.x, .y = ctx.mouse.y } });
    var tb: [200]u8 = undefined;
    const ut = usoText(&tb, u);
    const rf = fam.get(.regular);
    const room = x + max_w - xx;
    if (ut.cmd_len == 0) {
        _ = d.textClipped(dl, rf, 13, xx, y + 1, muted, ut.text, room);
        return;
    }
    // A frase em cinza, com o comando no meio na cor do texto.
    const before = ut.text[0..ut.cmd_at];
    const cmd = ut.text[ut.cmd_at .. ut.cmd_at + ut.cmd_len];
    const after = ut.text[ut.cmd_at + ut.cmd_len ..];
    var cx = xx;
    cx += d.textClipped(dl, rf, 13, cx, y + 1, muted, before, room);
    const cf = fam.get(.medium);
    const cw = d.textClipped(dl, cf, 13, cx, y + 1, if (on_accent) ctx.col(.bubble_self_text) else ctx.col(.text), cmd, x + max_w - cx);
    qa.mark(.{ .x = cx, .y = y, .w = cw, .h = reply_h }, "uso-cmd:{d}:{s}", .{ m.msg.id, d.utf8Prefix(u.nome(), 32) });
    cx += cw;
    if (after.len > 0 and cx < x + max_w) _ = d.textClipped(dl, rf, 13, cx, y + 1, muted, after, x + max_w - cx);
}

/// Linha "↱ @fulano  texto da mensagem original" (clicável).
fn replyLine(ctx: *d.Ctx, dl: *c.ImDrawList, g: Geo, m: *const StoredMessage, x: f32, y: f32, max_w: f32, spine_x: ?f32, on_accent: bool, pst: parts.States) void {
    if (m.msg.uso) |u| if (m.msg.reply_to == 0) return usoLine(ctx, dl, g, m, u, x, y, max_w, spine_x, on_accent, pst);
    var buf: [160]u8 = undefined;
    const fam = g.fam;
    const found = ctx.store.findNear(m.msg.channel, m.msg.reply_to);
    const rr: d.Rect = .{ .x = x, .y = y, .w = max_w, .h = reply_h };
    const hb = d.hitUnder(ctx, @truncate(m.msg.id ^ 0x5151), rr);
    qa.mark(rr, "reply-line:{d}", .{m.msg.id});
    parts.mark(rr, .message_reply, pst);
    // Não carregada: a lista busca em volta dela.
    if (hb.clicked) ctx.act(.{ .jump_to = m.msg.reply_to });
    // Botão direito em qualquer parte da mensagem abre o menu dela.
    if (hb.right and !ctx.pip) ctx.popup(.{ .menu = .{ .kind = .message, .id = m.msg.id, .x = ctx.mouse.x, .y = ctx.mouse.y } });
    if (spine_x) |sx| {
        // A "curvinha" ligando o avatar à mensagem respondida.
        c.ImDrawList_PathClear(dl);
        c.ImDrawList_PathLineTo(dl, d.v(sx, y + reply_h));
        c.ImDrawList_PathLineTo(dl, d.v(sx, y + 14));
        c.ImDrawList_PathArcTo(dl, d.v(sx + 6, y + 14), 6, std.math.pi, std.math.pi * 1.5, 0);
        c.ImDrawList_PathLineTo(dl, d.v(x - 4, y + 8));
        c.ImDrawList_PathStroke(dl, ctx.col(.faint).alpha(0.6).u(), 2, 0);
    }
    const muted = parts.colorOr(ctx, parts.look(ctx, .message_reply, pst).color, if (on_accent) ctx.col(.bubble_self_text).alpha(0.75) else ctx.col(.muted));
    if (found) |f| {
        const u = ctx.store.user(f.m.msg.author);
        const gid = guildOf(ctx, f.m.msg.channel);
        var xx = x;
        if (g.avatar > 0) {
            w.avatarIn(ctx, dl, gid, xx + 8, y + 9, 16, f.m.msg.author, .circle, null, 1);
            xx += 20;
        }
        const name = ctx.store.nameIn(gid, f.m.msg.author) orelse "?";
        const nc = if (on_accent) ctx.col(.bubble_self_text) else w.nameColor(ctx, gid, f.m.msg.author);
        const nm = std.fmt.bufPrint(buf[0..40], "@{s}", .{name}) catch name;
        _ = w.nameText(ctx, dl, fam.get(.semibold), 13, xx, y + 1, nc, if (on_accent) 0 else gid, f.m.msg.author, nm, std.math.floatMax(f32));
        w.markName(.{ .x = xx, .y = y, .w = d.width(fam.get(.semibold), 13, nm), .h = 18 }, "reply", f.m.msg.author, name);
        xx += d.width(fam.get(.semibold), 13, nm);
        if (!on_accent) xx += w.botTag(ctx, dl, xx, y + 9, u, false, 1);
        xx += 6;
        const col = if (hb.hovered) ctx.col(.text) else muted;
        const quoted = quotedText(ctx, f.m);
        if (quoted.len > 0)
            _ = d.textClipped(dl, fam.get(.regular), 13, xx, y + 1, col, snippet(buf[40..], quoted), max_w - (xx - x))
        else
            replyMedia(dl, fam, f.m, m.msg.id, xx, y, max_w - (xx - x), col);
    } else if (ctx.store.replyRef(m.msg.reply_to)) |ref| {
        // A original não está carregada, mas veio junto da resposta (`referenced_message`).
        if (ref.deleted) {
            qa.mark(replyRect(x, y, max_w), "reply-deleted:{d}", .{m.msg.id});
            d.text(dl, fam.get(.italic), 13, x, y + 1, muted, i18n.tr("A mensagem original foi apagada", "Original message was deleted"));
            return;
        }
        const gid = guildOf(ctx, m.msg.channel);
        var xx = x;
        if (g.avatar > 0) {
            w.avatarIn(ctx, dl, gid, xx + 8, y + 9, 16, ref.author, .circle, null, 1);
            xx += 20;
        }
        const name = ctx.store.nameIn(gid, ref.author) orelse "?";
        const nc = if (on_accent) ctx.col(.bubble_self_text) else w.nameColor(ctx, gid, ref.author);
        const nm = std.fmt.bufPrint(buf[0..40], "@{s}", .{name}) catch name;
        _ = w.nameText(ctx, dl, fam.get(.semibold), 13, xx, y + 1, nc, if (on_accent) 0 else gid, ref.author, nm, std.math.floatMax(f32));
        w.markName(.{ .x = xx, .y = y, .w = d.width(fam.get(.semibold), 13, nm), .h = 18 }, "reply", ref.author, name);
        xx += d.width(fam.get(.semibold), 13, nm);
        if (!on_accent) xx += w.botTag(ctx, dl, xx, y + 9, ctx.store.user(ref.author), false, 1);
        xx += 6;
        const col = if (hb.hovered) ctx.col(.text) else muted;
        qa.mark(replyRect(x, y, max_w), "reply-ref:{d}", .{m.msg.id});
        if (ref.kind == .text)
            _ = d.textClipped(dl, fam.get(.regular), 13, xx, y + 1, col, snippet(buf[40..], ref.text), max_w - (xx - x))
        else
            replyLabel(dl, fam, .{ .kind = ref.kind, .text = ref.text }, m.msg.id, xx, y, max_w - (xx - x), col);
    } else {
        d.text(dl, fam.get(.italic), 13, x, y + 1, muted, i18n.tr("mensagem original não carregada", "Original message could not be loaded"));
    }
}

fn replyRect(x: f32, y: f32, width: f32) d.Rect {
    return .{ .x = x, .y = y, .w = width, .h = reply_h };
}

/// `:nome:` de uma reação personalizada (modo economia, dica do mouse).
fn colonName(buf: []u8, rc: *const types.Reaction) []const u8 {
    return std.fmt.bufPrint(buf, ":{s}:", .{rc.text()}) catch rc.text();
}

/// O lugar do emoji no chip: o mesmo quadrado para o Unicode e para a imagem.
fn emojiW(ctx: *d.Ctx, rc: *const types.Reaction) f32 {
    if (rc.custom == 0) return 18;
    if (emoji_img.enabled(ctx)) return 18;
    var nb: [40]u8 = undefined;
    return d.width(ctx.ui.get(.medium), 12, colonName(&nb, rc));
}

/// O pulinho do chip de reação e a rolagem da contagem.
const react_pop_ms: f32 = 220;
const react_roll_ms: f32 = 180;

/// Um chip da fileira: a reação `i` da mensagem, a parte normal ou a das super reações
/// (que, como no Discord, ganha um chip só dela, antes do normal).
const Chip = struct { i: u8, burst: bool };

fn chipCount(rc: *const types.Reaction, burst: bool) u16 {
    return if (burst) rc.burst else rc.count -| rc.burst;
}

fn reactions(ctx: *d.Ctx, dl: *c.ImDrawList, m: *StoredMessage, x: f32, y: f32, show_add: bool, right_to_left: bool, right: f32) void {
    var buf: [24]u8 = undefined;
    const fam = ctx.ui;
    var xx = x;
    var chips: [StoredMessage.max_reactions * 2]Chip = undefined;
    var widths: [StoredMessage.max_reactions * 2]f32 = undefined;
    var n_chips: usize = 0;
    var total: f32 = 0;
    for (m.reactionSlice(), 0..) |*rc, i| {
        // A parte super primeiro; a normal só com alguém nela (ou a nossa).
        const normal = rc.count -| rc.burst;
        for ([2]bool{ true, false }) |burst| {
            if (burst and rc.burst == 0) continue;
            if (!burst and rc.burst > 0 and normal == 0 and !rc.me) continue;
            const cnt = std.fmt.bufPrint(&buf, "{d}", .{chipCount(rc, burst)}) catch "";
            chips[n_chips] = .{ .i = @intCast(i), .burst = burst };
            widths[n_chips] = 6 + emojiW(ctx, rc) + 6 + d.width(fam.get(.semibold), 13, cnt) + 10;
            total += widths[n_chips] + 4;
            n_chips += 1;
        }
    }
    if (right_to_left) xx = right - total - (if (show_add) @as(f32, 36) else 0);
    // Reação nova na mensagem (a nossa ou de alguém) e a nossa ligada: o chip dá um
    // pulinho. A contagem que muda rola para cima (ou para baixo). Nada disso na primeira
    // vez que a mensagem aparece (anim.zig `changed`). A super reação que chega ao vivo
    // estoura (ui/super_reacao.zig).
    const n_now: i64 = @intCast(m.reactionSlice().len);
    const grew = anim.g(.conversa).changed(anim.id("react-n", m.msg.id), n_now, react_pop_ms);
    const tint_default = @import("emoji_picker.zig").burstTint(ctx);
    for (chips[0..n_chips], widths[0..n_chips]) |chip, cw| {
        const i: usize = chip.i;
        const rc = &m.reactionSlice()[i];
        const burst = chip.burst;
        const mine_on = if (burst) rc.me_burst else rc.me;
        const cnt = std.fmt.bufPrint(&buf, "{d}", .{chipCount(rc, burst)}) catch "";
        const cr: d.Rect = .{ .x = xx, .y = y + 3, .w = cw, .h = 24 };
        const chip_start = dl.*.VtxBuffer.Size;
        const rkey = m.msg.id *% 31 +% (if (rc.custom != 0) rc.custom else std.hash.Wyhash.hash(0, rc.text()));
        const tint = if (rc.burst_rgb != 0) d.Rgba.hex(rc.burst_rgb) else tint_default;
        const mine = anim.g(.conversa).changed(if (burst) anim.id("react-me-burst", rkey) else anim.id("react-me", rkey), @intFromBool(mine_on), react_pop_ms);
        const roll = anim.g(.conversa).changed(if (burst) anim.id("react-count-burst", rkey) else anim.id("react-count", rkey), chipCount(rc, burst), react_roll_ms);
        const fresh = grew.t < 1 and grew.prev < n_now and @as(i64, @intCast(i)) >= grew.prev;
        var pop_t: f32 = if (fresh) grew.t else if (mine_on and mine.prev == 0) mine.t else 1;
        // O id do clique: o normal fica com o de sempre; o super, com outro só dele.
        const hb = d.hit(ctx, if (burst) @truncate((m.msg.id *% 37) +% i +% 0x5b00) else @truncate((m.msg.id *% 31) +% i), cr);
        // Arrastar a reação até o mascote do canto: ele come o emoji.
        mascote_pet.dragTreat(ctx, rc);
        // Só o que dá para clicar: atrás do cabeçalho ou da caixa, o clique seria deles.
        if (qa.on()) {
            const lo = c.ImDrawList_GetClipRectMin(dl);
            const hi = c.ImDrawList_GetClipRectMax(dl);
            if (cr.y + cr.h / 2 > lo.y and cr.y + cr.h / 2 < hi.y) {
                if (burst) qa.mark(cr, "chip-burst:{d}:{d}", .{ m.msg.id, i }) else qa.mark(cr, "chip:{d}:{d}", .{ m.msg.id, i });
            }
        }
        if (hb.clicked) {
            if (burst) ctx.act(.{ .super_react = .{ .id = m.msg.id, .emoji = rc.* } }) else ctx.act(.{ .react = .{ .id = m.msg.id, .emoji = rc.* } });
        }
        // Botão direito: quem reagiu (buscado só agora, ui/reactors.zig), já na lista certa.
        if (hb.right) reactors.openReactionsKind(ctx, m.msg.id, i, burst, ctx.mouse.x, ctx.mouse.y);
        const cr_r = @min(8, ctx.th.radius + 2);
        if (burst) {
            // A super reação: um brilho em volta, o fundo e a borda na cor dela.
            d.shadow(dl, cr, cr_r, 6, tint.alpha(if (mine_on) 0.45 else 0.25));
            const fill = tint.alpha(if (mine_on) 0.32 else 0.16);
            d.rect(dl, cr, if (hb.hovered) fill.mix(ctx.col(.text), 0.06) else fill, cr_r);
            // A metade de cima mais clara, como uma luz.
            d.rectFlags(dl, .{ .x = cr.x, .y = cr.y, .w = cr.w, .h = cr.h / 2 }, d.Rgba.white.alpha(0.07), cr_r, c.ImDrawFlags_RoundCornersTop);
            d.border(dl, cr, tint.alpha(if (mine_on or hb.hovered) 1 else 0.7), cr_r, if (mine_on) 1.5 else 1);
        } else {
            const bg = if (rc.me) ctx.col(.accent).alpha(0.2) else ctx.col(.elevated);
            d.rect(dl, cr, if (hb.hovered) bg.mix(ctx.col(.text), 0.06) else bg, cr_r);
            if (rc.me or hb.hovered) d.border(dl, cr, if (rc.me) ctx.col(.accent) else ctx.col(.border).mix(ctx.col(.text), 0.1), cr_r, 1);
        }
        // O lugar do emoji: no meio da altura do chip, com 6 de folga dos lados.
        const eb: d.Rect = .{ .x = cr.x + 6, .y = cr.y + 3, .w = emojiW(ctx, rc), .h = 18 };
        var tb: [160]u8 = undefined;
        if (rc.custom != 0) {
            var nb: [40]u8 = undefined;
            const shown = colonName(&nb, rc);
            if (emoji_img.enabled(ctx)) {
                emoji_img.draw(ctx, dl, rc.custom, rc.animated, eb, 1, hb.hovered, true);
            } else d.text(dl, fam.get(.medium), 12, cr.x + 6, d.centerY(cr, 12), ctx.col(.text).mix(ctx.col(.muted), 0.3), shown);
            d.tip(ctx, cr, if (burst)
                i18n.fmt(&tb, "{s}  ·  super reação  ·  botão direito: quem reagiu", "{s}  ·  Super Reaction  ·  right-click: who reacted", .{shown})
            else
                i18n.fmt(&tb, "{s}  ·  botão direito: quem reagiu", "{s}  ·  right-click: who reacted", .{shown}), hb.hovered);
        } else {
            // Pelo desenho de verdade, seja qual for a fonte de emoji. Sequência (família,
            // bandeira): cada pedaço é um desenho, e tudo encolhe para caber no lugar.
            const pick = @import("emoji_picker.zig");
            const g = pick.drawable(rc.text());
            const ink = pick.drawCentered(dl, fam.get(.regular), g.slice(), 15, eb, d.Rgba.white);
            if (qa.on() and !burst) {
                qa.mark(ink, "chip-ink:{d}:{d}", .{ m.msg.id, i });
                qa.mark(eb, "chip-emoji:{d}:{d}", .{ m.msg.id, i });
            }
            d.tip(ctx, cr, if (burst)
                i18n.tr("Super reação  ·  botão direito: quem reagiu", "Super Reaction  ·  right-click: who reacted")
            else
                i18n.tr("Botão direito: quem reagiu", "Right-click: who reacted"), hb.hovered);
        }
        const cnt_ink = if (burst) tint.mix(ctx.col(.text), 0.35) else if (rc.me) ctx.col(.accent).mix(ctx.col(.text), 0.3) else ctx.col(.muted);
        const cnt_x = cr.x + 12 + emojiW(ctx, rc);
        const count: i64 = chipCount(rc, burst);
        if (roll.t < 1 and roll.prev != count) {
            // O número de antes sai e o novo entra, rolando dentro do chip.
            const k = @min(1, anim.curve(roll.t));
            const dir: f32 = if (count > roll.prev) 1 else -1;
            var pb: [24]u8 = undefined;
            const old_cnt = std.fmt.bufPrint(&pb, "{d}", .{roll.prev}) catch "";
            c.ImDrawList_PushClipRect(dl, d.v(cr.x, cr.y + 1), d.v(cr.right(), cr.bottom() - 1), true);
            d.text(dl, fam.get(.semibold), 13, cnt_x, d.centerY(cr, 13) - 9 * dir * k, cnt_ink.alpha(1 - k), old_cnt);
            d.text(dl, fam.get(.semibold), 13, cnt_x, d.centerY(cr, 13) + 9 * dir * (1 - k), cnt_ink.alpha(k), cnt);
            c.ImDrawList_PopClipRect(dl);
        } else d.text(dl, fam.get(.semibold), 13, cnt_x, d.centerY(cr, 13), cnt_ink, cnt);
        if (burst) if (@import("super_reacao.zig").draw(dl, m.msg.id, rc, cr, tint)) |bt| {
            pop_t = @min(pop_t, bt);
        };
        if (pop_t < 1) d.transformVerts(dl, chip_start, d.v(cr.x + cr.w / 2, cr.y + cr.h / 2), anim.pop(pop_t, if (burst) 0.24 else 0.16), 0, 1);
        xx += cr.w + 4;
    }
    if (show_add) {
        const ar: d.Rect = .{ .x = xx, .y = y + 3, .w = 32, .h = 24 };
        const hb = d.hit(ctx, @truncate(m.msg.id ^ 0xadd), ar);
        qa.mark(ar, "chip-add:{d}", .{m.msg.id});
        d.rect(dl, ar, ctx.col(.elevated).alpha(if (hb.hovered) 1 else 0.6), @min(8, ctx.th.radius + 2));
        icons.plus(dl, ar.x + 16, ar.y + 12, 4.5, ctx.col(.muted).u());
        if (hb.clicked) ctx.popup(.{ .emoji = .{ .target = m.msg.id, .x = ar.x + 200, .y = ar.y } });
    }
}

/// Barra flutuante com reações rápidas, responder, editar e "mais".
/// A barra de ações sobre a mensagem: termina em `x` ou, com `from_left`, começa nele.
fn toolbar(ctx: *d.Ctx, dl: *c.ImDrawList, m: *const StoredMessage, x_at: f32, top: f32, from_left: bool) void {
    const ex = toolbarExtras(ctx, m);
    // `key` é a marca do QA (tb:<id>:<key>) e o id do clique: o @ veio depois e ficou
    // com o 6, sem mudar o número dos de antes.
    const items = [_]struct { glyph: []const u8, emoji: bool, show: bool, key: u8, pt: []const u8 = "", en: []const u8 = "" }{
        .{ .glyph = "👍", .emoji = true, .show = true, .key = 0 },
        .{ .glyph = "😂", .emoji = true, .show = true, .key = 1 },
        .{ .glyph = "🔥", .emoji = true, .show = true, .key = 2 },
        .{ .glyph = "↩", .emoji = false, .show = true, .key = 3 },
        .{ .glyph = "@", .emoji = false, .show = ex.mention, .key = 6, .pt = "Mencionar", .en = "Mention" },
        .{ .glyph = "✎", .emoji = false, .show = ex.own, .key = 4 },
        .{ .glyph = "⋯", .emoji = false, .show = true, .key = 5 },
    };
    const n_plugin = ex.n_plugin;
    const bw = toolbar_bw;
    const tw = toolbarWidth(ex);
    const tr: d.Rect = .{ .x = if (from_left) x_at else x_at - tw, .y = top, .w = tw, .h = 36 };
    d.shadow(dl, tr, 8, 8, ctx.col(.shadow).alpha(0.6));
    d.rect(dl, tr, ctx.col(.overlay), @max(ctx.th.radius, 4));
    d.border(dl, tr, ctx.col(.border), @max(ctx.th.radius, 4), 1);
    var x = tr.x + 4;
    for (items, 0..) |it, i| {
        if (!it.show) continue;
        // Os dos plugins ficam antes do "mais".
        if (i == items.len - 1 and n_plugin > 0) x = toolbarPlugins(ctx, dl, m, x, tr.y + 2, bw);
        const br: d.Rect = .{ .x = x, .y = tr.y + 2, .w = bw, .h = 32 };
        const hb = d.hit(ctx, @truncate((m.msg.id *% 7) +% it.key + 900), br);
        qa.mark(br, "tb:{d}:{d}", .{ m.msg.id, it.key });
        if (hb.hovered) d.rect(dl, br, ctx.col(.hover).mix(ctx.col(.text), 0.05), 5);
        const fs: f32 = if (it.emoji) 18 else 17;
        const font = ctx.ui.get(if (it.emoji) .regular else .bold);
        const gw = d.width(font, fs, it.glyph);
        d.text(dl, font, fs, br.x + bw / 2 - gw / 2, d.centerY(br, fs), if (it.emoji) d.Rgba.white else (if (hb.hovered) ctx.col(.text) else ctx.col(.muted)), it.glyph);
        if (it.pt.len > 0) d.tip(ctx, br, i18n.tr(it.pt, it.en), hb.hovered);
        if (hb.clicked) switch (it.key) {
            0, 1, 2 => ctx.act(.{ .react = .{ .id = m.msg.id, .emoji = types.Reaction.init(it.glyph) } }),
            3 => ctx.act(.{ .reply = m.msg.id }),
            4 => ctx.act(.{ .edit_message = m.msg.id }),
            6 => mentionAuthor(ctx, m),
            else => ctx.popup(.{ .menu = .{ .kind = .message, .id = m.msg.id, .x = br.x, .y = br.bottom() } }),
        };
        x += bw;
    }
}

const toolbar_bw: f32 = 32;

/// Os botões da barra além dos que sempre aparecem (👍 😂 🔥 ↩ ⋯): o ✎ na nossa mensagem,
/// o @ (Configurações → Chat) na de outra pessoa, numa conversa em que dá para escrever
/// agora, e os dos plugins.
const ToolbarExtras = struct { own: bool, mention: bool, n_plugin: usize };

fn toolbarExtras(ctx: *const d.Ctx, m: *const StoredMessage) ToolbarExtras {
    const own = m.msg.author == ctx.store.me and m.msg.id != 0;
    return .{
        .own = own,
        .mention = ctx.st.settings.mention_button and !own and m.msg.author != 0 and m.msg.author != ctx.store.me and m.msg.system == .none and mentionable(ctx, m),
        // Sem plugin com botão aqui, custa só esta comparação.
        .n_plugin = if (plugins.current) |e| @min(e.n_toolbar, max_toolbar_plugins) else 0,
    };
}

/// A largura da barra com esses botões: no balão, quem chama precisa dela para pôr a barra
/// do lado dele, sem cobrir o texto.
fn toolbarWidth(ex: ToolbarExtras) f32 {
    const n = 5 + @as(usize, @intFromBool(ex.own)) + @intFromBool(ex.mention) + ex.n_plugin;
    return @as(f32, @floatFromInt(n)) * toolbar_bw + 8;
}

/// A conversa da mensagem é a da caixa e dá para escrever nela agora (a caixa existe).
fn mentionable(ctx: *const d.Ctx, m: *const StoredMessage) bool {
    const ch = ctx.st.activeChannel() orelse return false;
    if (ch != m.msg.channel) return false;
    const cs = ctx.store.channel(ch) orelse return false;
    return !send_limits.blockFor(ctx.store, &cs.info, ctx.now_ms).reason.blocksInput() and cs.info.kind != .forum;
}

/// O @ da barra: `@nome ` na caixa, onde o cursor estava, guardando o ID para virar a
/// menção de verdade (<@id>) ao enviar, como uma escolha da lista do `@`.
fn mentionAuthor(ctx: *d.Ctx, m: *const StoredMessage) void {
    const st = ctx.st;
    const cs = ctx.store.channel(m.msg.channel) orelse return;
    const name = ctx.store.nameIn(cs.info.guild, m.msg.author) orelse return;
    var sb: [136]u8 = undefined;
    var rb: [32]u8 = undefined;
    const shown = std.fmt.bufPrint(&sb, "@{s}", .{name}) catch return;
    // Um espaço antes, se o cursor está colado numa palavra.
    const len = std.mem.indexOfScalar(u8, &st.input, 0) orelse st.input.len;
    const at = @min(autocomplete.cursor, len);
    var ib: [140]u8 = undefined;
    const lead: []const u8 = if (at > 0 and st.input[at - 1] != ' ' and st.input[at - 1] != '\n') " " else "";
    const ins = std.fmt.bufPrint(&ib, "{s}{s} ", .{ lead, shown }) catch return;
    autocomplete.insertAtCursor(st, ins);
    autocomplete.addToken(shown, std.fmt.bufPrint(&rb, "<@{d}>", .{m.msg.author}) catch return);
}

/// Botões de plugin que cabem na barra, somando todos os plugins.
const max_toolbar_plugins = 3;

fn toolbarPlugins(ctx: *d.Ctx, dl: *c.ImDrawList, m: *const StoredMessage, x_in: f32, y: f32, bw: f32) f32 {
    const e = plugins.current orelse return x_in;
    var x = x_in;
    // A posição entre todas as entradas de mensagem (a mesma ordem do menu).
    var index: usize = 0;
    var shown: usize = 0;
    for (e.list.items) |p| {
        if (!p.isRunning()) continue;
        for (p.menus.items) |*entry| {
            if (entry.kind != .message) continue;
            defer index += 1;
            if (entry.toolbar.len == 0 or shown >= max_toolbar_plugins) continue;
            const br: d.Rect = .{ .x = x, .y = y, .w = bw, .h = 32 };
            const hb = d.hit(ctx, @truncate((m.msg.id *% 7) +% shown + 920), br);
            qa.mark(br, "tb-plugin:{s}", .{entry.label.get("en")});
            if (hb.hovered) d.rect(dl, br, ctx.col(.hover).mix(ctx.col(.text), 0.05), 5);
            const font = ctx.ui.get(.regular);
            const gw = d.width(font, 18, entry.toolbar);
            d.text(dl, font, 18, br.x + bw / 2 - gw / 2, d.centerY(br, 18), d.Rgba.white, entry.toolbar);
            d.tip(ctx, br, entry.label.get(plugins.uiLang()), hb.hovered);
            if (hb.clicked) @import("popup.zig").pluginEntry(ctx, .message, index, m.msg.id, br.x, br.bottom());
            shown += 1;
            x += bw;
        }
    }
    return x;
}

/// Nome/avatar clicável. O ID inclui a mensagem: a mesma pessoa aparece em
/// várias mensagens visíveis e IDs repetidos impedem o ImGui de clicar.
/// O cartão abre com o perfil do servidor da mensagem (num painel da tela dividida,
/// pode não ser o selecionado).
fn nameHit(ctx: *d.Ctx, gid: Id, uid: Id, msg_id: Id, r: d.Rect, salt: u64) void {
    const hb = d.hit(ctx, @truncate(msg_id *% 1_000_003 +% uid *% 131 +% salt), r);
    qa.mark(r, "user:{d}", .{uid});
    if (hb.clicked) ctx.popup(.{ .profile = .{ .user = uid, .x = r.right() + 4, .y = r.y, .guild = gid } });
    if (hb.right) ctx.popup(.{ .menu = .{ .kind = .user, .id = uid, .x = ctx.mouse.x, .y = ctx.mouse.y } });
}

fn dayOf(m: *StoredMessage) i64 {
    if (m.day == std.math.minInt(i64)) m.day = w.localTime(m.msg.timestamp).day_index;
    return m.day;
}

/// Ícone de uma linha de sistema: entrou (seta verde), saiu (vermelha)…
fn systemIcon(ctx: *d.Ctx, dl: *c.ImDrawList, fam: *d.Family, kind: types.SystemKind, cx: f32, cy: f32) void {
    const glyph: []const u8 = switch (kind) {
        .join => "→",
        .leave => "←",
        .call => "☎",
        .pin => "📌",
        .boost => "✦",
        .edit => "✎",
        else => "•",
    };
    const col = switch (kind) {
        .join => ctx.col(.online),
        .leave => ctx.col(.danger),
        .boost => ctx.col(.accent),
        else => ctx.col(.muted),
    };
    const fs: f32 = 16;
    const tw = d.width(fam.get(.bold), fs, glyph);
    d.text(dl, fam.get(.bold), fs, cx - tw / 2, cy - fs * 0.62, col, glyph);
}

fn guildOf(ctx: *const d.Ctx, channel: types.Id) types.Id {
    return if (ctx.store.channel(channel)) |cs| cs.info.guild else 0;
}

/// Cores do destaque no tema de agora (ui/destaque.zig): refeitas só quando
/// as cores do tema mudam.
var paint_key: [3]u32 = @splat(0);
var paint: destaque.Cores = .{ .faixa = .{ .r = 0, .g = 0, .b = 0 }, .fundo = .{ .r = 0, .g = 0, .b = 0, .a = 0 } };

fn mentionPaint(ctx: *const d.Ctx, variant: Variant) destaque.Cores {
    // O dourado do Discord; no estilo terminal, a cor de menção do tema.
    const base = if (variant == .irc) ctx.col(.mention) else ctx.col(.idle);
    const bg = ctx.col(.bg);
    const sf = ctx.col(.surface);
    const key = [3]u32{ base.u(), bg.u(), sf.u() };
    if (!std.mem.eql(u32, &key, &paint_key)) {
        paint_key = key;
        paint = destaque.cores(base, &.{ bg, sf });
    }
    return paint;
}

/// Faixa à esquerda e fundo claro da linha que chama a gente. (A marca do QA
/// não começa com "me": a varredura de cliques clica em tudo que começa assim.)
fn mentionRow(ctx: *const d.Ctx, dl: *c.ImDrawList, variant: Variant, row: d.Rect, id: Id) void {
    const p = mentionPaint(ctx, variant);
    d.rect(dl, row, p.fundo, 0);
    d.rect(dl, .{ .x = row.x, .y = row.y, .w = 2, .h = row.h }, p.faixa, 0);
    qa.mark(row, "row-mention:{d}", .{id});
}

/// O fundo da linha da mensagem: o de sempre (o destaque da menção e, com o mouse em cima,
/// `hover`) ou o da parte `message` do tema, propriedade por propriedade: o fundo, a
/// faixa (do lado em que o texto começa: à direita numa mensagem em árabe ou hebraico),
/// a borda e os cantos.
fn rowBack(ctx: *const d.Ctx, dl: *c.ImDrawList, variant: Variant, row: d.Rect, m: *const StoredMessage, lit: bool, hover: ?d.Rgba, pst: parts.States) void {
    parts.mark(row, .message, pst);
    const ml = parts.look(ctx, .message, pst);
    if (!ml.any) {
        if (lit) mentionRow(ctx, dl, variant, row, m.msg.id);
        if (hover) |hc| d.rect(dl, row, hc, 0);
        return;
    }
    const radius = ml.radius orelse 0;
    if (!parts.fill(ctx, dl, ml, row, 0)) {
        if (lit) d.rect(dl, row, mentionPaint(ctx, variant).fundo, radius);
        if (hover) |hc| d.rect(dl, row, hc, radius);
    }
    if (lit) qa.mark(row, "row-mention:{d}", .{m.msg.id});
    if (ml.bar != null) {
        parts.bar(ctx, dl, ml, row, bidi.baseRtl(m.msg.content), 0);
    } else if (lit) d.rect(dl, .{ .x = row.x, .y = row.y, .w = 2, .h = row.h }, mentionPaint(ctx, variant).faixa, 0);
    parts.border(ctx, dl, ml, row, 0);
}

fn drawMessage(ctx: *d.Ctx, dl: *c.ImDrawList, g: Geo, m: *StoredMessage, flags: u8, r: d.Rect, y_in: f32, under: bool, sel_from: u32, sel_to: u32, probe: ?*rich.Probe) void {
    var y = y_in;
    var buf: [96]u8 = undefined;
    const group = flags & flag_group != 0;
    const day = flags & flag_day != 0;
    const reply = flags & flag_reply != 0;
    const gid = g.guild;
    const u = ctx.store.user(m.msg.author);
    const name = ctx.store.nameIn(gid, m.msg.author) orelse "?";
    const role_col = w.nameColor(ctx, gid, m.msg.author);
    // O cargo em degradê (o tema que pinta o nome da cor dele fica com a dele).
    const role_grad = w.nameGradient(ctx, gid, m.msg.author);
    // Pendente → enviada: o apagado volta ao normal aos poucos quando o servidor confirma.
    const alpha: f32 = if (m.msg.nonce != 0 and m.msg.author == ctx.store.me)
        anim.g(.conversa).to(anim.id("sent", m.msg.nonce), if (m.pending) 0.5 else 1, 14)
    else if (m.pending) 0.5 else 1;
    const fam = g.fam;
    const self = m.msg.author == ctx.store.me;
    // Chama a gente (menção direta ou resposta que marca, @everyone/@here que
    // valem, cargo nosso; core/mencao.zig): faixa à esquerda e fundo claro,
    // como no Discord. O resultado já vem guardado na mensagem. Palavra de
    // alerta (Configurações → Alertas e filtros) destaca igual.
    const lit = m.msg.system == .none and m.msg.id != 0 and
        (ctx.st.filtros.flags(m) & filtros.bit_alert != 0 or ctx.store.mentionsMeCached(gid, m));
    var o = textOpts(ctx, g, self and g.variant == .bubbles);
    // As partes do tema (theme/parts.zig) desta mensagem: a nossa, sob o mouse, que chama a gente.
    const pst: parts.States = .{ .self = self, .hover = under, .mention = lit };
    o.color = parts.colorOr(ctx, parts.look(ctx, .message_body, pst).color, o.color);
    o.color = o.color.alpha(alpha);
    // Apagada (registro ligado): o texto fica avermelhado.
    if (m.deleted) o.color = o.color.mix(ctx.col(.danger), 0.55);
    // Linha de sistema: texto cinza.
    if (m.msg.system != .none) o.color = ctx.col(.muted);
    o.base = m.msg.content.ptr;
    o.sel_from = sel_from;
    o.sel_to = sel_to;
    o.probe = probe;
    // Blocos de código com o botão "Copiar".
    o.ctx = ctx;
    o.msg_id = m.msg.id;
    // A barra de ações (reagir, responder, editar...) é da janela principal: a
    // flutuante só lê e responde pela caixa dela.
    const show_bar = under and !ctx.pip and ctx.st.popup == .none and !ctx.st.selection.dragging and m.msg.id != 0;

    // Destaque ao pular para esta mensagem.
    const flash = if (m.msg.id == flash_id and ctx.now_ms < flash_until) blk: {
        anim.active = true;
        break :blk @as(f32, @floatFromInt(flash_until - ctx.now_ms)) / 1600.0;
    } else 0;
    const ml = parts.look(ctx, .message, pst);
    const al = parts.look(ctx, .message_author, pst);
    const tl = parts.look(ctx, .message_time, pst);
    const faint = parts.colorOr(ctx, tl.color, ctx.col(.faint));

    switch (g.variant) {
        .cozy => {
            if (day) {
                daySeparator(ctx, dl, fam, r, y + 23, m.msg.timestamp, false);
                y += 46;
            }
            const row: d.Rect = .{ .x = r.x, .y = y, .w = r.w, .h = m.height - (if (day) @as(f32, 46) else 0) };
            const fade = parts.Fade.begin(dl, ml);
            rowBack(ctx, dl, g.variant, row, m, lit, if (under) d.Rgba.black.alpha(0.07) else null, pst);
            if (flash > 0) d.rect(dl, row, ctx.col(.accent).alpha(0.25 * flash), 0);
            const tx = r.x + g.content_x;
            if (group) {
                y += g.spacing;
                if (reply) {
                    replyLine(ctx, dl, g, m, tx, y, g.wrap, if (g.avatar > 0) r.x + 16 + g.avatar / 2 else null, false, pst);
                    y += reply_h;
                }
                if (g.avatar > 0) {
                    const ar: d.Rect = .{ .x = r.x + 16, .y = y, .w = g.avatar, .h = g.avatar };
                    w.avatarIn(ctx, dl, gid, ar.x + g.avatar / 2, ar.y + g.avatar / 2, g.avatar, m.msg.author, g.shape, null, alpha);
                    nameHit(ctx, gid, m.msg.author, m.msg.id, ar, 1);
                }
                const nf = fam.get(parts.weightOr(al, .semibold));
                const ncol = parts.colorOr(ctx, al.color, role_col);
                // O estilo do nome do Nitro (ui/enfeites.zig): a fonte sempre, as cores e o
                // efeito com o mouse na mensagem, como no Discord.
                const nw = enfeites.largura(ctx, u, nf, g.size, name);
                const nr: d.Rect = .{ .x = tx, .y = y, .w = nw, .h = g.line_h };
                nameHit(ctx, gid, m.msg.author, m.msg.id, nr, 2);
                _ = enfeites.nome(ctx, dl, tx, y + (g.line_h - g.size * 1.2) / 2, g.size, name, u, nf, ncol, .{ .vivo = under, .fundo = ctx.col(.surface), .alpha = alpha, .pst = .{ .hover = under }, .cargo = if (al.color == null) role_grad else null });
                if (enfeites.estilo(u) != null) qa.mark(nr, "name-style:{d}", .{m.msg.author});
                w.markName(nr, "msg", m.msg.author, name);
                parts.mark(nr, .message_author, pst);
                if (ctx.hovering(nr)) d.line(dl, tx, nr.bottom() - 2, tx + nw, nr.bottom() - 2, ncol, 1);
                // O ícone do cargo (ui/cargo_icone.zig), a tag do servidor (ui/enfeites.zig) e
                // a etiqueta de bot depois do nome.
                const ic_w = cargo_icone.deMembroDesenhar(ctx, dl, gid, m.msg.author, tx + nw, y + g.line_h / 2, @round(g.size * 1.1), alpha);
                const tg_w = enfeites.desenharTag(ctx, dl, tx + nw + ic_w, y + g.line_h / 2, @round(g.size * 0.95), u, alpha, null);
                const tag_w = ic_w + tg_w + w.botTag(ctx, dl, tx + nw + ic_w + tg_w, y + g.line_h / 2, u, false, alpha);
                const stp = w.stamp(&buf, m.msg.timestamp, @divTrunc(ctx.now_ms, 1000));
                d.text(dl, fam.get(.medium), 12, tx + nw + tag_w + 8, y + (g.line_h - 12 * 1.2) / 2 + 1, faint, stp);
                const sr: d.Rect = .{ .x = tx + nw + tag_w + 8, .y = y, .w = d.width(fam.get(.medium), 12, stp), .h = g.line_h };
                parts.mark(sr, .message_time, pst);
                stampTip(ctx, under, m, sr);
                // Se apaga sozinha: a ampulheta depois do horário (ui/autodestruir.zig).
                _ = autodestruir_ui.badge(ctx, dl, m.msg.id, sr.right() + 10, y + g.line_h / 2, .left, false);
                y += g.line_h;
            } else {
                y += 1;
                if (m.msg.system != .none) {
                    systemIcon(ctx, dl, fam, m.msg.system, r.x + 16 + @max(g.avatar, 24) / 2, y + g.line_h / 2);
                } else if (under and g.avatar > 0) {
                    const ck = w.clock(&buf, m.msg.timestamp);
                    const sw = d.width(fam.get(.medium), 11, ck);
                    d.text(dl, fam.get(.medium), 11, r.x + 16 + g.avatar / 2 - sw / 2, y + 5, faint, ck);
                    parts.mark(.{ .x = r.x + 16 + g.avatar / 2 - sw / 2, .y = y + 3, .w = sw, .h = 16 }, .message_time, pst);
                    stampTip(ctx, under, m, .{ .x = r.x + 16 + g.avatar / 2 - sw / 2, .y = y + 3, .w = sw, .h = 16 });
                }
            }
            const tb = textBlock(ctx, dl, g, m, tx, y, o, g.wrap, pst);
            const t = tb.t;
            // A que continua o grupo não tem horário: a ampulheta vai na margem da direita.
            if (!group and !under) _ = autodestruir_ui.badge(ctx, dl, m.msg.id, r.right() - 8, y + g.line_h / 2, .right, false);
            const er = tb.er;
            const th = tb.h;
            if (under) body_zone = .{ .x = r.x, .y = row.y, .w = r.w, .h = y + th - row.y };
            att.draw(ctx, dl, m, tx, y + th, g.wrap, alpha);
            var ah = att.blockHeight(m.msg.attachments, g.wrap, m.msg.content.len > 0, m.msg.id);
            ah += emb.block(ctx, dl, m, tx, y + th + ah, g.wrap, alpha, .{ .from = sel_from, .to = sel_to, .probe = probe });
            ah += threads.card(ctx, dl, m, tx, y + th + ah, g.wrap);
            ah += decoBlock(ctx, dl, g, m, tx, y + th + ah);
            if (m.failed) failedRow(ctx, dl, g, m, tx, y + th + ah) else if (uploading(m)) uploadRow(ctx, dl, g, m, tx, y + th + ah);
            if (m.n_reactions > 0) reactions(ctx, dl, m, tx, y + th + ah, under, false, 0);
            if (ctx.st.settings.developer_mode and under) {
                const idt = std.fmt.bufPrint(&buf, "id {d}", .{m.msg.id}) catch "";
                const iw = d.width(fam.get(.regular), 11, idt);
                const below = ah > 0 or m.failed or m.n_reactions > 0;
                const ix = devIdX(t, tx, er, below, iw, r.right() - iw - 14);
                d.text(dl, fam.get(.regular), 11, ix, row.bottom() - 16, ctx.col(.faint), idt);
                qa.mark(.{ .x = ix, .y = row.bottom() - 16, .w = iw, .h = 13 }, "devid:{d}", .{m.msg.id});
            }
            fade.end();
            // A barra fica no alto, à direita. Na mensagem que abre o grupo ela cai na linha do
            // nome; na que continua, em cima da primeira linha do texto. Essa linha alinhada à
            // direita (árabe, hebraico): a barra vai para o começo da coluna, o lado vazio dela,
            // como nos temas de terminal, e não esconde a frase curta nem pega o clique nela.
            if (show_bar) {
                if (t.first_right and !group) toolbar(ctx, dl, m, tx, row.y - 16, true) else toolbar(ctx, dl, m, r.right() - 16, row.y - 16 + (if (group) g.spacing else 0), false);
            }
        },
        .irc => {
            if (day) {
                daySeparator(ctx, dl, fam, r, y + (g.line_h + 10) / 2, m.msg.timestamp, true);
                y += g.line_h + 10;
            }
            if (group) y += 4;
            const row: d.Rect = .{ .x = r.x, .y = y, .w = r.w, .h = m.height - (y - y_in) };
            const fade = parts.Fade.begin(dl, ml);
            rowBack(ctx, dl, g.variant, row, m, lit, if (under) ctx.col(.hover) else null, pst);
            if (flash > 0) d.rect(dl, row, ctx.col(.accent).alpha(0.25 * flash), 0);
            if (reply and m.msg.reply_to == 0) if (m.msg.uso) |uso| {
                // "↳ fulano usou /comando" (a resposta de um bot a um comando).
                var tb: [200]u8 = undefined;
                var lb: [260]u8 = undefined;
                const who = ctx.store.nameIn(gid, uso.user) orelse "?";
                const full = std.fmt.bufPrint(&lb, "↳ {s} {s}", .{ who, usoText(&tb, uso).text }) catch "";
                const lr: d.Rect = .{ .x = r.x + g.content_x, .y = y, .w = g.wrap, .h = g.line_h };
                qa.mark(lr, "uso-line:{d}:{d}", .{ m.msg.id, uso.user });
                parts.mark(lr, .message_reply, pst);
                const rf = fam.get(.regular);
                _ = d.textClipped(dl, rf, g.size - 1, lr.x, d.centerY(lr, g.size - 1), parts.colorOr(ctx, parts.look(ctx, .message_reply, pst).color, ctx.col(.faint)), full, lr.w);
                const pre = d.width(rf, g.size - 1, "↳ ");
                const nr: d.Rect = .{ .x = lr.x + pre, .y = y, .w = d.width(rf, g.size - 1, who), .h = g.line_h };
                w.markName(nr, "uso", uso.user, who);
                nameHit(ctx, gid, uso.user, m.msg.id, nr, 7);
                y += g.line_h;
            };
            if (reply and !(m.msg.reply_to == 0 and m.msg.uso != null)) {
                const found = ctx.store.findNear(m.msg.channel, m.msg.reply_to);
                // Não carregada: a que veio junto da resposta (`Store.replyRef`).
                const ref = if (found == null) ctx.store.replyRef(m.msg.reply_to) else null;
                const ru = if (found) |f| ctx.store.nameIn(gid, f.m.msg.author) else if (ref) |rf| (if (rf.deleted) null else ctx.store.nameIn(gid, rf.author)) else null;
                var rb: [160]u8 = undefined;
                var sb: [96]u8 = undefined;
                // Original sem texto: a etiqueta entre colchetes ("[arquivo] nome.html").
                const quoted = if (found) |f| quotedText(ctx, f.m) else "";
                const tag: ?reply_preview.Label = if (found) |f| (if (quoted.len == 0) reply_preview.of(&f.m.msg) else null) else if (ref) |rf| (if (rf.deleted) null else reply_preview.Label{ .kind = rf.kind, .text = rf.text }) else null;
                const body = if (tag) |lb| ttyReplyLabel(&sb, lb) else if (found != null) snippet(&sb, quoted) else if (ref != null) i18n.tr("[apagada]", "[deleted]") else "…";
                const head = std.fmt.bufPrint(&rb, "↳ {s}: ", .{ru orelse "?"}) catch "";
                const line = std.fmt.bufPrint(rb[head.len..], "{s}", .{body}) catch "";
                const full = rb[0 .. head.len + line.len];
                const lr: d.Rect = .{ .x = r.x + g.content_x, .y = y, .w = g.wrap, .h = g.line_h };
                const hb = d.hitUnder(ctx, @truncate(m.msg.id ^ 0x5151), lr);
                qa.mark(lr, "reply-line:{d}", .{m.msg.id});
                parts.mark(lr, .message_reply, pst);
                if (hb.clicked) ctx.act(.{ .jump_to = m.msg.reply_to });
                if (hb.right and !ctx.pip) ctx.popup(.{ .menu = .{ .kind = .message, .id = m.msg.id, .x = ctx.mouse.x, .y = ctx.mouse.y } });
                const rf = fam.get(.regular);
                const fw = d.textClipped(dl, rf, g.size - 1, lr.x, d.centerY(lr, g.size - 1), if (hb.hovered) ctx.col(.text) else parts.colorOr(ctx, parts.look(ctx, .message_reply, pst).color, ctx.col(.faint)), full, lr.w);
                if (tag) |lb| {
                    const hw = d.width(rf, g.size - 1, head);
                    qa.mark(.{ .x = lr.x + hw, .y = y, .w = @max(fw - hw, 4), .h = g.line_h }, "reply-kind:{d}:{s}", .{ m.msg.id, @tagName(lb.kind) });
                }
                if (found) |f| w.markName(lr, "reply", f.m.msg.author, ru orelse "?");
                y += g.line_h;
            }
            const ty = y + (g.line_h - g.size * 1.2) / 2;
            var x = r.x + 10;
            const ts = std.fmt.bufPrint(&buf, "[{s}] ", .{w.clock(buf[64..], m.msg.timestamp)}) catch "";
            d.text(dl, fam.get(.regular), g.size, x, ty, faint, ts);
            parts.mark(.{ .x = x, .y = y, .w = d.width(fam.get(.regular), g.size, ts), .h = g.line_h }, .message_time, pst);
            stampTip(ctx, under, m, .{ .x = x, .y = y, .w = d.width(fam.get(.regular), g.size, ts), .h = g.line_h });
            x += d.width(fam.get(.regular), g.size, ts);
            const col_w = g.prefix_w - d.width(fam.get(.regular), g.size, "[00:00] ") - d.width(fam.get(.regular), g.size, " │ ");
            // A coluna do nome é justificada à direita: o sinal de bot fica antes dele.
            const nf = fam.get(parts.weightOr(al, .bold));
            const mark_w = w.botMarkSpace(nf, g.size, u);
            const name_col_w = @max(col_w - mark_w, 24);
            const nw = @min(d.width(nf, g.size, name), name_col_w);
            const ncol = parts.colorOr(ctx, al.color, role_col);
            const nick_col = if (group) ncol else ncol.alpha(0.35);
            nameHit(ctx, gid, m.msg.author, m.msg.id, .{ .x = x + col_w - nw, .y = y, .w = nw, .h = g.line_h }, 3);
            _ = w.nameText(ctx, dl, nf, g.size, x + col_w - nw, ty, nick_col.alpha(alpha), if (al.color == null) gid else 0, m.msg.author, name, name_col_w);
            w.markName(.{ .x = x + col_w - nw, .y = y, .w = nw, .h = g.line_h }, "msg", m.msg.author, name);
            parts.mark(.{ .x = x + col_w - nw, .y = y, .w = nw, .h = g.line_h }, .message_author, pst);
            w.botMark(ctx, dl, nf, g.size, x + col_w - nw - mark_w, y, g.line_h, u, (if (group) @as(f32, 1) else 0.35) * alpha);
            x += col_w;
            d.text(dl, fam.get(.regular), g.size, x, ty, ctx.col(.border).mix(ctx.col(.faint), 0.6), " │ ");
            const tb = textBlock(ctx, dl, g, m, r.x + g.content_x, y, o, g.wrap, pst);
            const t = tb.t;
            // A ampulheta na ponta da primeira linha, se o texto não chega lá; senão, só
            // ela na margem da esquerda (o tempo vai no balão do mouse).
            if (!under) {
                const bw = autodestruir_ui.badgeWidth(ctx, m.msg.id);
                if (bw > 0 and t.w + bw + 12 <= r.right() - (r.x + g.content_x)) {
                    _ = autodestruir_ui.badge(ctx, dl, m.msg.id, r.right() - 6, y + g.line_h / 2, .right, false);
                } else if (bw > 0) _ = autodestruir_ui.badge(ctx, dl, m.msg.id, r.x + 5, y + g.line_h / 2, .center, true);
            }
            const th = tb.h;
            if (under) body_zone = .{ .x = r.x, .y = row.y, .w = r.w, .h = y + th - row.y };
            att.draw(ctx, dl, m, r.x + g.content_x, y + th, g.wrap, alpha);
            var ah = att.blockHeight(m.msg.attachments, g.wrap, m.msg.content.len > 0, m.msg.id);
            ah += emb.block(ctx, dl, m, r.x + g.content_x, y + th + ah, g.wrap, alpha, .{ .from = sel_from, .to = sel_to, .probe = probe });
            ah += threads.card(ctx, dl, m, r.x + g.content_x, y + th + ah, g.wrap);
            ah += decoBlock(ctx, dl, g, m, r.x + g.content_x, y + th + ah);
            if (m.failed) failedRow(ctx, dl, g, m, r.x + g.content_x, y + th + ah) else if (uploading(m)) uploadRow(ctx, dl, g, m, r.x + g.content_x, y + th + ah);
            if (m.n_reactions > 0) reactions(ctx, dl, m, r.x + g.content_x, y + th + ah - 2, under, false, 0);
            fade.end();
            // A barra fica em cima da primeira linha do texto. Linha alinhada à direita (árabe,
            // hebraico): vai para o começo da coluna, o lado vazio dela, e não cobre o começo
            // da frase (nem a frase inteira, se for curta).
            if (show_bar) {
                if (t.first_right and !reply) toolbar(ctx, dl, m, r.x + g.content_x, row.y - 2, true) else toolbar(ctx, dl, m, r.right() - 12, row.y - 2, false);
            }
        },
        .bubbles => {
            if (day) {
                daySeparator(ctx, dl, fam, r, y + 23, m.msg.timestamp, false);
                y += 46;
            }
            const left_pad: f32 = 20 + (if (g.avatar > 0) g.avatar + 10 else 0);
            // A linha inteira, por trás do balão (o nosso, à direita, também).
            const fade = parts.Fade.begin(dl, ml);
            rowBack(ctx, dl, g.variant, .{ .x = r.x, .y = y, .w = r.w, .h = m.height - (y - y_in) }, m, lit, null, pst);
            if (group) {
                y += g.spacing;
                if (!self) {
                    const nf = fam.get(parts.weightOr(al, .semibold));
                    const nw = enfeites.largura(ctx, u, nf, 13, name);
                    nameHit(ctx, gid, m.msg.author, m.msg.id, .{ .x = r.x + left_pad + 6, .y = y, .w = nw, .h = 16 }, 4);
                    _ = enfeites.nome(ctx, dl, r.x + left_pad + 6, y, 13, name, u, nf, parts.colorOr(ctx, al.color, role_col), .{ .vivo = under, .fundo = ctx.col(.surface), .pst = .{ .hover = under }, .cargo = if (al.color == null) role_grad else null });
                    w.markName(.{ .x = r.x + left_pad + 6, .y = y, .w = nw, .h = 16 }, "msg", m.msg.author, name);
                    parts.mark(.{ .x = r.x + left_pad + 6, .y = y, .w = nw, .h = 16 }, .message_author, pst);
                    const ic_w = cargo_icone.deMembroDesenhar(ctx, dl, gid, m.msg.author, r.x + left_pad + 6 + nw, y + 8, 14, 1);
                    const tg_w = enfeites.desenharTag(ctx, dl, r.x + left_pad + 6 + nw + ic_w, y + 8, 12, u, 1, null);
                    _ = w.botTag(ctx, dl, r.x + left_pad + 6 + nw + ic_w + tg_w, y + 8, u, false, 1);
                    y += 18;
                }
            } else y += 3;
            const reacts: f32 = if (m.n_reactions > 0) react_h else 0;
            const bw = @min(m.natural_w, g.wrap) + 28;
            const bh = m.height - (y - y_in) - reacts;
            const bx = if (self) r.right() - 24 - bw else r.x + left_pad;
            const br: d.Rect = .{ .x = bx, .y = y, .w = bw, .h = bh };
            const fill = if (self) ctx.col(.bubble_self) else ctx.col(.bubble_other);
            d.rect(dl, br, fill.alpha(alpha), 18);
            if (!group) d.rectFlags(dl, .{ .x = if (self) br.right() - 18 else br.x, .y = br.y, .w = 18, .h = 18 }, fill.alpha(alpha), 5, if (self) c.ImDrawFlags_RoundTopRight else c.ImDrawFlags_RoundTopLeft);
            if (flash > 0) d.border(dl, br.inset(-3, -3), ctx.col(.accent).alpha(flash), 20, 2);
            if (!self and g.avatar > 0 and group) {
                const ar: d.Rect = .{ .x = r.x + 20, .y = br.y, .w = g.avatar, .h = g.avatar };
                w.avatarIn(ctx, dl, gid, ar.x + g.avatar / 2, ar.y + g.avatar / 2, g.avatar, m.msg.author, g.shape, null, alpha);
                nameHit(ctx, gid, m.msg.author, m.msg.id, ar, 5);
            }
            var ty = br.y + 7;
            if (reply) {
                d.rect(dl, .{ .x = br.x + 10, .y = ty, .w = 3, .h = reply_h - 2 }, if (self) ctx.col(.bubble_self_text).alpha(0.6) else ctx.col(.accent), 2);
                var gg = g;
                gg.avatar = 0;
                replyLine(ctx, dl, gg, m, br.x + 18, ty, bw - 30, null, self, pst);
                ty += reply_h + 4;
            }
            // Parágrafo da direita para a esquerda termina na borda do balão, não na da quebra.
            var ob = o;
            ob.align_w = bw - 28;
            const tb = textBlock(ctx, dl, g, m, br.x + 14, ty, ob, ob.align_w, pst);
            if (under) body_zone = .{ .x = br.x, .y = br.y, .w = br.w, .h = ty + tb.h - br.y };
            att.draw(ctx, dl, m, br.x + 14, ty + tb.h, g.wrap, alpha);
            const below = tb.h + att.blockHeight(m.msg.attachments, g.wrap, m.msg.content.len > 0, m.msg.id);
            var eh = emb.block(ctx, dl, m, br.x + 14, ty + below, g.wrap, alpha, .{ .from = sel_from, .to = sel_to, .probe = probe });
            eh += threads.card(ctx, dl, m, br.x + 14, ty + below + eh, g.wrap);
            eh += decoBlock(ctx, dl, g, m, br.x + 14, ty + below + eh);
            if (m.failed) failedRow(ctx, dl, g, m, br.x + 14, ty + below + eh) else if (uploading(m)) uploadRow(ctx, dl, g, m, br.x + 14, ty + below + eh);
            if (m.n_reactions > 0) reactions(ctx, dl, m, br.x, br.bottom(), under, self, br.right());
            // Se apaga sozinha: a ampulheta do lado de fora do balão, embaixo (com o mouse
            // em cima, o horário fica no lugar dela).
            if (!ctx.hovering(br)) _ = autodestruir_ui.badge(ctx, dl, m.msg.id, if (self) br.x - 8 else br.right() + 8, br.bottom() - 11, if (self) .right else .left, false);
            if (ctx.hovering(br)) {
                const ck = w.clock(&buf, m.msg.timestamp);
                const sw = d.width(fam.get(.medium), 11, ck);
                const sx = if (self) br.x - sw - 8 else br.right() + 8;
                d.text(dl, fam.get(.medium), 11, sx, br.y + br.h / 2 - 7, faint, ck);
                parts.mark(.{ .x = sx, .y = br.y + br.h / 2 - 9, .w = sw, .h = 18 }, .message_time, pst);
                stampTip(ctx, under, m, .{ .x = sx, .y = br.y + br.h / 2 - 9, .w = sw, .h = 18 });
            }
            // "Entregue ✓✓" embaixo da nossa última mensagem.
            if (show_ticks and self and (m.msg.id == last_self_id or (m.pending and last_self_id == std.math.maxInt(Id)))) {
                const tick = if (m.failed) i18n.tr("Não enviada", "Not sent") else if (m.pending) i18n.tr("Enviando…", "Sending…") else i18n.tr("Entregue ✓✓", "Delivered ✓✓");
                const tw = d.width(fam.get(.medium), 11, tick);
                const tick_y = br.bottom() + (if (m.n_reactions > 0) react_h else 0) + 1;
                d.text(dl, fam.get(.medium), 11, br.right() - tw - 4, tick_y, if (m.failed) ctx.col(.danger) else if (m.pending) ctx.col(.faint) else ctx.col(.accent), tick);
            }
            fade.end();
            // A barra fica fora do balão: à esquerda do nosso (depois do horário) e à direita
            // do dos outros, começando logo depois dele; só encosta na borda da coluna se não
            // couber. A conta é com a largura de agora (o @ e os botões de plugin a aumentam):
            // com um fim fixo, a barra mais larga cobria a mensagem curta e o começo do árabe,
            // e pegava o arrastar que começa ali.
            if (show_bar) toolbar(ctx, dl, m, if (self) br.x - 50 else @min(br.right() + 12 + toolbarWidth(toolbarExtras(ctx, m)), r.right() - 12), br.y - 12, false);
        },
    }
}

/// Mouse em cima do horário: a data completa. Só na mensagem sob o mouse.
fn stampTip(ctx: *d.Ctx, under: bool, m: *const StoredMessage, r: d.Rect) void {
    if (!under) return;
    qa.mark(r, "stamp:{d}", .{m.msg.id});
    if (!ctx.hovering(r)) return;
    var buf: [96]u8 = undefined;
    d.tip(ctx, r, w.fullDate(&buf, m.msg.timestamp), true);
}

/// Marcações do QA do texto: onde ele ficou na tela ("msgtext") e a coluna dele ("msgcol",
/// de `x` até a borda direita em `col_w`, onde termina um parágrafo da direita para a esquerda).
fn textMarks(m: *const StoredMessage, x: f32, y: f32, col_w: f32, t: rich.Measure, pst: parts.States) void {
    if (m.msg.content.len == 0) return;
    const e = t.extent();
    parts.mark(.{ .x = x + e.x, .y = y, .w = @max(e.w, 4), .h = t.h }, .message_body, pst);
    qa.mark(.{ .x = x + e.x, .y = y, .w = @max(e.w, 4), .h = t.h }, "msgtext:{d}", .{m.msg.id});
    qa.mark(.{ .x = x, .y = y, .w = col_w, .h = t.h }, "msgcol:{d}", .{m.msg.id});
}

// --- Mensagem longa (ui/mensagem_extras.zig) -------------------------------------------

/// A linha do "Mostrar mais" / "Mostrar menos" embaixo do texto de uma mensagem longa.
fn moreH(g: Geo) f32 {
    return g.line_h + 4;
}

fn moreLabel(open: bool) []const u8 {
    return if (open) i18n.tr("Mostrar menos", "Show less") else i18n.tr("Mostrar mais", "Show more");
}

fn moreFs(g: Geo) f32 {
    return @max(g.size - 1, 10);
}

fn moreW(g: Geo, open: bool) f32 {
    return d.width(g.fam.get(.semibold), moreFs(g), moreLabel(open)) + 20;
}

/// O botão que abre e fecha a mensagem longa, com o topo em `y`. Devolve a largura dele.
fn moreButton(ctx: *d.Ctx, dl: *c.ImDrawList, g: Geo, m: *const StoredMessage, x: f32, y: f32, open: bool) f32 {
    const f = g.fam.get(.semibold);
    const fs = moreFs(g);
    const lbl = moreLabel(open);
    const lw = d.width(f, fs, lbl);
    const br: d.Rect = .{ .x = x, .y = y + 2, .w = lw + 20, .h = g.line_h };
    const hb = d.hit(ctx, @truncate(m.msg.id ^ 0x10A6_5EE0), br);
    qa.mark(br, "msg-more:{d}", .{m.msg.id});
    const col = if (hb.hovered) ctx.col(.text) else ctx.col(.link);
    d.text(dl, f, fs, x, d.centerY(br, fs), col, lbl);
    // A seta: para baixo abre, para cima fecha.
    icons.chevron(dl, x + lw + 10, br.y + br.h / 2, col.u(), if (open) -1 else 1);
    if (hb.hovered) d.line(dl, x, br.bottom() - 3, x + lw, br.bottom() - 3, col, 1);
    if (hb.clicked) abrir(m.msg.id, !open);
    return br.w;
}

/// O texto da mensagem já desenhado: a medida dele, a altura que ocupa (com o botão da
/// mensagem longa) e onde ficou o "(editado)".
const TextBlock = struct { t: rich.Measure, h: f32, er: ?d.Rect };

/// Desenha o texto em `x`, `y` com o "(editado)" e as marcações. Mensagem longa recolhida:
/// só até `m.corte`, esmaecendo no fim, sem nada clicável embaixo do corte (links, menções,
/// seleção), e o "Mostrar mais" com o "(editado)" do lado; aberta: inteira, com o "Mostrar
/// menos" embaixo. `col_w`: a largura da coluna do texto (ver `textMarks`).
fn textBlock(ctx: *d.Ctx, dl: *c.ImDrawList, g: Geo, m: *StoredMessage, x: f32, y: f32, o_in: rich.Opts, col_w: f32, pst: parts.States) TextBlock {
    if (m.corte <= 0 or abertas.contains(m.msg.id)) {
        const t = rich.layout(dl, ctx.store, ctx.th, m.spans, x, y, g.wrap, o_in, ctx.mouse);
        noteRtlText(y, t);
        const er = editedMark(ctx, dl, g, m, x, y, t);
        textMarks(m, x, y, col_w, t, pst);
        const th = textH(g, m, t);
        if (m.corte <= 0) return .{ .t = t, .h = th, .er = er };
        _ = moreButton(ctx, dl, g, m, x, y + th, true);
        return .{ .t = t, .h = th + moreH(g), .er = er };
    }
    const cut_y = y + m.corte;
    var o = o_in;
    // Embaixo do corte não tem texto para o mouse: nem seleção, nem sonda.
    if (ctx.mouse.y >= cut_y) o.probe = null;
    // O recorte também vale para o mouse (o ImGui e o `sobMouse` do rich.zig conferem): os
    // links e as menções escondidos não pegam o clique do que fica embaixo.
    const lo = c.ImDrawList_GetClipRectMin(dl);
    const hi = c.ImDrawList_GetClipRectMax(dl);
    c.ImGui_PushClipRect(lo, d.v(hi.x, std.math.clamp(cut_y, lo.y, hi.y)), true);
    const start = dl.*.VtxBuffer.Size;
    const t = rich.layout(dl, ctx.store, ctx.th, m.spans, x, y, g.wrap, o, ctx.mouse);
    c.ImGui_PopClipRect();
    d.fadeVertsDown(dl, start, cut_y - @min(m.corte, g.line_h * 2.5), cut_y);
    var shown = t;
    shown.h = m.corte;
    noteRtlText(y, shown);
    textMarks(m, x, y, col_w, shown, pst);
    qa.mark(.{ .x = x, .y = y, .w = col_w, .h = m.corte }, "msg-cut:{d}", .{m.msg.id});
    const bw = moreButton(ctx, dl, g, m, x, cut_y, false);
    // O fim do texto ficou escondido: o "(editado)" vai do lado do botão.
    const er = editedMark(ctx, dl, g, m, x, cut_y + 2, .{ .h = g.line_h, .w = bw, .last_x = bw });
    return .{ .t = t, .h = m.corte + moreH(g), .er = er };
}

/// Duplo clique sem nada clicável embaixo: responde ou edita (ui/mensagem_extras.zig
/// `duploClique`). Falso: fica com a seleção da palavra, como sempre.
fn doubleClick(ctx: *d.Ctx, m: *const StoredMessage, on_text: bool) bool {
    const z = body_zone orelse return false;
    const pode = !ctx.pip and m.msg.id != 0 and !m.pending and m.msg.system == .none and !m.deleted;
    switch (extras.duploClique(ctx.st.settings.double_click_reply, on_text, z.contains(ctx.mouse.x, ctx.mouse.y), m.msg.author == ctx.store.me, pode)) {
        .selecionar => return false,
        .responder => ctx.act(.{ .reply = m.msg.id }),
        .editar => ctx.act(.{ .edit_message = m.msg.id }),
    }
    return true;
}

/// "editado em 21/12 às 14:32" (parte de "Ver o que mudou na edição"), ou "" sem a hora.
fn editTimeTip(buf: []u8, ctx: *const d.Ctx, m: *const StoredMessage) []const u8 {
    if (!ctx.st.settings.edit_diff or m.deleted or !m.msg.edited or m.msg.edited_at == 0) return "";
    const ts: i64 = m.msg.edited_at;
    const t = w.localTime(ts);
    const now = w.localTime(@divTrunc(ctx.now_ms, 1000));
    var cb: [16]u8 = undefined;
    return extras.editadoEm(buf, @intCast(t.day), @intCast(t.month), @intCast(t.year), t.year == now.year, w.clock(&cb, ts));
}

fn noteEditTip(tip: []const u8) void {
    if (!qa.on()) return;
    const n = @min(tip.len, qa_edit_tip.len);
    @memcpy(qa_edit_tip[0..n], tip[0..n]);
    qa_edit_tip_len = n;
}

/// O "(editado)" ou "(apagada)" depois do texto. Devolve onde ele ficou na tela.
fn editedMark(ctx: *d.Ctx, dl: *c.ImDrawList, g: Geo, m: *const StoredMessage, x: f32, y: f32, t: rich.Measure) ?d.Rect {
    if (!m.msg.edited and !m.deleted) return null;
    const ew = markW(g, m);
    const wraps = t.last_x + ew > g.wrap;
    // Registro de mensagens: "(apagada)" em vermelho, e o texto original
    // de uma editada aparece com o mouse em cima do "(editado)".
    const lbl = markLabel(m);
    const lw = d.width(g.fam.get(.regular), 11, lbl);
    // Última linha alinhada à direita (árabe, hebraico): o rótulo vem antes dela, à esquerda,
    // ou embaixo, encostado na borda direita.
    const ex = if (t.last_right)
        @max(x, if (wraps) x + t.hi - lw else x + t.last_lo - 6 - lw)
    else if (wraps) x else x + t.last_x + 6;
    const ey = y + t.h - g.line_h + (if (wraps) g.line_h else 0);
    // Com as versões de antes guardadas (ui/edicoes.zig), o rótulo mostra o que mudou.
    const versoes = edicoes.of(ctx, m);
    const col = if (m.deleted) ctx.col(.danger) else if (m.original != null or versoes != null) ctx.col(.muted) else ctx.col(.faint);
    const lr: d.Rect = .{ .x = ex, .y = ey, .w = lw, .h = g.line_h };
    qa.mark(lr, "edited:{d}", .{m.msg.id});
    d.text(dl, g.fam.get(.regular), 11, ex, ey + (g.line_h - 13) / 2, col, lbl);
    // A hora da edição na dica (e no balão do que mudou), com a opção ligada.
    var qb: [96]u8 = undefined;
    const quando = editTimeTip(&qb, ctx, m);
    if (quando.len > 0) qa.mark(lr, "edited-at:{d}", .{m.msg.id});
    if (versoes) |e| {
        if (quando.len > 0 and ctx.hovering(lr)) noteEditTip(quando);
        edicoes.mark(ctx, dl, m, e, lr, quando);
        return lr;
    }
    if (!ctx.hovering(lr)) return lr;
    if (m.original) |o| {
        var buf: [300]u8 = undefined;
        const n = d.utf8Prefix(o, 120).len;
        const more = if (o.len > n) "…" else "";
        const tip = if (quando.len > 0)
            i18n.fmt(&buf, "{s} · antes: {s}{s}", "{s} · before: {s}{s}", .{ quando, o[0..n], more })
        else
            i18n.fmt(&buf, "antes: {s}{s}", "before: {s}{s}", .{ o[0..n], more });
        noteEditTip(tip);
        d.tip(ctx, lr, tip, true);
    } else if (quando.len > 0) {
        noteEditTip(quando);
        d.tip(ctx, lr, quando, true);
    }
    return lr;
}

/// Onde fica o "id" do modo de desenvolvedor, no canto de baixo da mensagem: à direita, como
/// sempre, a não ser que a linha de baixo seja de um parágrafo alinhado à direita (árabe,
/// hebraico), que termina justamente ali. Aí ele vai para o começo da coluna (`tx`), o lado
/// vazio da linha, se couber antes dela e do "(editado)" (`edited`). `below`: há reações,
/// anexos ou outro bloco embaixo do texto, e a linha de baixo é deles.
fn devIdX(t: rich.Measure, tx: f32, edited: ?d.Rect, below: bool, iw: f32, right_x: f32) f32 {
    if (below or !t.last_right) return right_x;
    // Com o rótulo, é ele que fica mais à esquerda: antes da última linha ou, numa linha só
    // dele, encostado na borda direita.
    const lo = if (edited) |e| e.x else tx + t.last_lo;
    return if (tx + iw + 12 <= lo) tx else right_x;
}

fn daySeparator(ctx: *d.Ctx, dl: *c.ImDrawList, fam: *d.Family, r: d.Rect, mid: f32, ts: i64, tty: bool) void {
    var buf: [64]u8 = undefined;
    const lbl = w.dayLabel(&buf, ts);
    const font = fam.get(.semibold);
    const fs: f32 = if (tty) ctx.th.font_size - 2 else 12;
    const lw = d.width(font, fs, lbl);
    const lx = if (tty) r.x + 40 else r.x + r.w / 2 - lw / 2;
    const lc = ctx.col(.border).mix(ctx.col(.text), 0.04);
    d.line(dl, r.x + 16, mid, lx - 10, mid, lc, 1);
    d.line(dl, lx + lw + 10, mid, r.right() - 16, mid, lc, 1);
    d.text(dl, font, fs, lx, mid - fs * 0.6, ctx.col(.faint), lbl);
}

// --- composer ---------------------------------------------------------------

fn inputCallback(data: [*c]c.ImGuiInputTextCallbackData) callconv(.c) c_int {
    const st: *@import("state.zig").State = @ptrCast(@alignCast(data.*.UserData));
    if (st.input_sync) {
        st.input_sync = false;
        c.ImGuiInputTextCallbackData_DeleteChars(data, 0, data.*.BufTextLen);
        c.ImGuiInputTextCallbackData_InsertChars(data, 0, &st.input, null);
    }
    // Um colar que não é o do ImGui e a conta com Tab (ui/caixa_ajudas.zig).
    ajudas.noCallback(data, st);
    // Texto em conversão do IME: entra e sai do buffer ativo aqui, depois de o
    // ImGui já ter encaixado o texto decidido (ui/ime.zig).
    ime.applyCallback(data);
    // O autocompletar pediu o cursor logo depois do que entrou. O seletor de emoji e o
    // clique na lista tiram o foco da caixa: o texto novo entra com ela solta (ver
    // `composer`), e o ImGui, ao dar o foco de volta a um texto diferente, põe o cursor
    // no começo. O pedido espera a caixa voltar; um clique nela, nesse quadro, decide.
    if (autocomplete.pending_cursor) |p| {
        autocomplete.pending_cursor = null;
        if (!c.ImGui_IsMouseClicked(0)) {
            const at: c_int = @intCast(@min(p, @as(usize, @intCast(data.*.BufTextLen))));
            data.*.CursorPos = at;
            data.*.SelectionStart = at;
            data.*.SelectionEnd = at;
        }
    }
    // A barra de formatação pediu a seleção em volta do trecho formatado (o clique nela
    // soltou a caixa; ela volta com o foco).
    if (pending_sel) |ps| {
        pending_sel = null;
        if (!c.ImGui_IsMouseClicked(0)) {
            const n: usize = @intCast(data.*.BufTextLen);
            data.*.SelectionStart = @intCast(@min(ps[0], n));
            data.*.SelectionEnd = @intCast(@min(ps[1], n));
            data.*.CursorPos = data.*.SelectionEnd;
        }
    }
    autocomplete.cursor = @intCast(@max(data.*.CursorPos, 0));
    // A seleção vem do stb_textedit: start é a âncora (onde apertou) e end o cursor (a ponta que
    // se move). Dragando para a esquerda, start fica maior que end: guarda normalizado.
    sel_start = @min(data.*.SelectionStart, data.*.SelectionEnd);
    sel_end = @max(data.*.SelectionStart, data.*.SelectionEnd);
    return 0;
}

/// A seleção que a barra de formatação deixa depois de mexer (aplicada no callback,
/// quando a caixa volta a ter o foco).
var pending_sel: ?[2]usize = null;
/// O texto novo da caixa, montado fora da pilha (a caixa tem 16 KB).
var fmt_buf: [@typeInfo(@FieldType(@import("state.zig").State, "input")).array.len]u8 = undefined;

/// Um botão da barra de formatação no trecho [sel_a, sel_b) da caixa (core/formatar.zig):
/// põe ou tira o Markdown e deixa o trecho selecionado. Recarrega a caixa por `input_sync`.
fn applyFormat(ctx: *d.Ctx, sel_a: usize, sel_b: usize, op: formatar.Op) void {
    const st = ctx.st;
    const len = std.mem.indexOfScalar(u8, &st.input, 0) orelse st.input.len;
    const r = formatar.apply(fmt_buf[0 .. st.input.len - 1], st.input[0..len], sel_a, sel_b, op) orelse
        return st.showToast(ctx.now_ms, true, "não cabe na caixa", "it doesn't fit in the box", .{});
    @memcpy(st.input[0..r.len], fmt_buf[0..r.len]);
    @memset(st.input[r.len..], 0);
    st.input_sync = true;
    st.focus_input = true;
    pending_sel = .{ r.sel_a, r.sel_b };
    autocomplete.pending_cursor = null;
}

/// Os botões da barra, na ordem. As marcas do QA de negrito e itálico são as de antes.
const fmt_buttons = [_]struct { op: formatar.Op, mark: []const u8, pt: []const u8, en: []const u8 }{
    .{ .op = .bold, .mark = "composer-bold", .pt = "Negrito", .en = "Bold" },
    .{ .op = .italic, .mark = "composer-italic", .pt = "Itálico", .en = "Italic" },
    .{ .op = .underline, .mark = "composer-underline", .pt = "Sublinhado", .en = "Underline" },
    .{ .op = .strike, .mark = "composer-strike", .pt = "Riscado", .en = "Strikethrough" },
    .{ .op = .spoiler, .mark = "composer-spoiler", .pt = "Spoiler", .en = "Spoiler" },
    .{ .op = .code, .mark = "composer-code", .pt = "Código", .en = "Code" },
    .{ .op = .block, .mark = "composer-block", .pt = "Bloco de código", .en = "Code block" },
    .{ .op = .quote, .mark = "composer-quote", .pt = "Citação", .en = "Quote" },
    .{ .op = .link, .mark = "composer-link", .pt = "Link", .en = "Link" },
};

/// O desenho de cada botão (letras e traços, sem emoji: segue a cor do tema).
fn fmtGlyph(dl: *c.ImDrawList, fam: *d.Family, fs: f32, br: d.Rect, op: formatar.Op, col: d.Rgba) void {
    const cx = br.x + br.w / 2;
    const cy = br.y + br.h / 2;
    const glyph: ?struct { t: []const u8, w: d.Weight } = switch (op) {
        .bold => .{ .t = "B", .w = .bold },
        .italic => .{ .t = "I", .w = .italic },
        .underline => .{ .t = "U", .w = .medium },
        .strike => .{ .t = "S", .w = .medium },
        .spoiler => .{ .t = "||", .w = .bold },
        .code => .{ .t = "<>", .w = .medium },
        .block => .{ .t = "{}", .w = .medium },
        .quote, .link => null,
    };
    if (glyph) |g| {
        const f = fam.get(g.w);
        const tw = d.width(f, fs, g.t);
        d.text(dl, f, fs, cx - tw / 2, d.centerY(br, fs), col, g.t);
        const half = tw / 2 + 1;
        if (op == .underline) d.line(dl, cx - half, cy + fs * 0.55, cx + half, cy + fs * 0.55, col, 1.3);
        if (op == .strike) d.line(dl, cx - half, cy + 0.5, cx + half, cy + 0.5, col, 1.3);
        return;
    }
    if (op == .quote) {
        // A barra da citação e duas linhas de texto.
        d.line(dl, cx - 6, cy - 6, cx - 6, cy + 6, col, 2.2);
        d.line(dl, cx - 2, cy - 3, cx + 7, cy - 3, col, 1.4);
        d.line(dl, cx - 2, cy + 3, cx + 5, cy + 3, col, 1.4);
        return;
    }
    // Link: dois elos.
    d.border(dl, .{ .x = cx - 8, .y = cy - 3.5, .w = 9, .h = 7 }, col, 3.5, 1.5);
    d.border(dl, .{ .x = cx - 1, .y = cy - 3.5, .w = 9, .h = 7 }, col, 3.5, 1.5);
}

/// Altura a mais da caixa de texto (as linhas além da primeira). Ela cresce
/// para cima e a conversa encolhe junto (`messages`).
pub var composer_extra: f32 = 0;
/// A faixa das mensagens agendadas do canal em cima da caixa (ui/agendadas.zig), do
/// último quadro: a conversa acaba acima dela.
pub var strip_extra: f32 = 0;
const composer_max_lines = 10;

/// A caixa perto do limite da conta (core/dividir.zig): quanto tem, o limite, se o
/// contador aparece (de 80% em diante) e se passou.
const Counter = struct { chars: usize = 0, limit: usize = 2000, shown: bool = false, over: bool = false };

fn counterState(ctx: *const d.Ctx) Counter {
    const st = ctx.st;
    const limit = dividir.limitFor(ctx.store.premium_type);
    const len = std.mem.indexOfScalar(u8, &st.input, 0) orelse st.input.len;
    // Cada caractere tem pelo menos um byte: com menos bytes que 80% do limite, nem conta.
    if (len * 5 < limit * 4 and !st.split_offer) return .{ .limit = limit };
    const chars = dividir.countChars(st.input[0..len]);
    return .{ .chars = chars, .limit = limit, .shown = chars * 5 >= limit * 4 or st.split_offer, .over = chars > limit };
}

/// Na linha do "digitando", à direita (até `right`): "Enviando em partes: 2 de 4",
/// "Enviar em N mensagens" quando passou do limite e o contador.
fn counterRow(ctx: *d.Ctx, fam: *d.Family, ch: Id, cnt: Counter, right: f32, y: f32) void {
    const st = ctx.st;
    var x = right;
    var buf: [96]u8 = undefined;
    if (cnt.shown) {
        const t = std.fmt.bufPrint(&buf, "{d}/{d}", .{ cnt.chars, cnt.limit }) catch "";
        // A parte `composer.counter` do tema; passou do limite, sempre a cor de perigo.
        const cl = parts.look(ctx, .composer_counter, .{});
        const font = fam.get(parts.weightOr(cl, if (cnt.over) .bold else .semibold));
        const col = if (cnt.over) ctx.col(.danger) else if (cnt.chars * 20 >= cnt.limit * 19) ctx.col(.idle) else parts.colorOr(ctx, cl.color, ctx.col(.faint));
        const tw = d.width(font, 12.5, t);
        x -= tw;
        d.text(ctx.dl, font, 12.5, x, y + 1, col, t);
        const cr: d.Rect = .{ .x = x, .y = y, .w = tw, .h = 18 };
        parts.mark(cr, .composer_counter, .{});
        qa.mark(cr, "composer-counter", .{});
        var tb: [160]u8 = undefined;
        d.tip(ctx, cr, i18n.fmt(&tb, "Limite da sua conta: {d} caracteres", "Your account's limit: {d} characters", .{cnt.limit}), ctx.hovering(cr));
        x -= 12;
        if ((cnt.over or st.split_offer) and st.editing == 0 and st.settings.split_long) {
            const len = std.mem.indexOfScalar(u8, &st.input, 0) orelse st.input.len;
            const parts_n = @max(dividir.count(st.input[0..len], cnt.limit), 2);
            if (parts_n <= dividir.max_parts) {
                var lb: [96]u8 = undefined;
                const label = i18n.plural(&lb, parts_n, "Enviar em {d} mensagem", "Enviar em {d} mensagens", "Send as {d} message", "Send as {d} messages", .{parts_n});
                const bw = d.width(fam.get(.semibold), 12, label) + 18;
                const br: d.Rect = .{ .x = x - bw, .y = y - 1, .w = bw, .h = 20 };
                // Id só deste botão (0x0B10): fora da faixa da barra de formatação.
                const hb = d.hit(ctx, 0x0B10, br);
                qa.mark(br, "composer-split", .{});
                d.rect(ctx.dl, br, ctx.col(.accent).mix(d.Rgba.black, if (hb.hovered) @as(f32, 0.12) else 0), 10);
                d.text(ctx.dl, fam.get(.semibold), 12, br.x + 9, d.centerY(br, 12), ctx.col(.accent_text), label);
                d.tip(ctx, br, i18n.tr("Corta entre parágrafos, frases ou palavras e manda na ordem, esperando o modo lento", "Cuts between paragraphs, sentences or words and sends them in order, waiting out slowmode"), hb.hovered);
                if (hb.clicked) submitSplit(ctx);
                x = br.x - 12;
            } else {
                const t2 = i18n.tr("longo demais até para dividir", "too long even to split");
                const w2 = d.width(fam.get(.medium), 12, t2);
                x -= w2;
                d.text(ctx.dl, fam.get(.medium), 12, x, y + 1, ctx.col(.danger), t2);
                x -= 12;
            }
        }
    }
    if (st.split_status) |ss| if (ss.channel == ch) {
        const t = i18n.fmt(&buf, "Enviando em partes: {d} de {d}", "Sending in parts: {d} of {d}", .{ ss.sent, ss.total });
        const tw = d.width(fam.get(.medium), 12.5, t);
        x -= tw;
        d.text(ctx.dl, fam.get(.medium), 12.5, x, y + 1, ctx.col(.muted), t);
        qa.mark(.{ .x = x, .y = y, .w = tw, .h = 18 }, "composer-split-sending", .{});
    };
}

/// "Enviar em N mensagens": o texto da caixa vai em pedaços (app_dividir.zig).
fn submitSplit(ctx: *d.Ctx) void {
    const st = ctx.st;
    const len = std.mem.indexOfScalar(u8, &st.input, 0) orelse st.input.len;
    const s = std.mem.trim(u8, st.input[0..len], " \t\r\n");
    if (s.len == 0 or ajudas.segurar(ctx, s)) return;
    const owned = st.gpa.dupe(u8, s) catch return;
    ctx.act(.{ .send_split = owned });
    @memset(&st.input, 0);
    st.input_sync = true;
    st.focus_input = true;
}

/// O "+" da caixa: onde dá para criar enquete, um menu com "Enviar arquivo" e "Criar
/// enquete" (aberto para cima, a caixa fica embaixo); senão, o seletor de arquivos direto.
fn attachClicked(ctx: *d.Ctx, ch: *const types.Channel, r: d.Rect) void {
    if (!ctx.store.canSendPoll(ch)) return ctx.act(.pick_files);
    ctx.popup(.{ .menu = .{ .kind = .attach, .id = ch.id, .x = r.x, .y = r.y - 2 * 32 - 16 } });
}

fn attachTip(ctx: *d.Ctx, ch: *const types.Channel) []const u8 {
    return if (ctx.store.canSendPoll(ch)) i18n.tr("Enviar arquivo ou criar enquete", "Upload a file or create a poll") else i18n.tr("Anexar arquivo", "Attach File");
}

/// Os ícones da caixa escondidos (Configurações → Recursos → Esconder os ícones da caixa): a
/// fileira à direita (microfone, opções de envio, GIF, emoji; no tema de terminal também o
/// [+]) fica atrás de um botão só, e o texto ganha o lugar. O clique nele faz a fileira sair
/// de trás dele; um clique fora dela, ou num dos botões, esconde de novo. Com a segunda
/// opção, o mouse em cima da caixa também mostra.
const Fold = struct {
    hidden: bool = false,
    /// 0 escondida … 1 toda à vista (anda com as animações).
    k: f32 = 1,
};
/// Aberta pelo clique (fica até o próximo clique fora ou num botão).
var icons_open = false;
/// O clique no botão escondeu a fileira com o mouse em cima da caixa: ela só volta pelo mouse
/// depois de ele sair da caixa.
var icons_hover_off = false;

/// O botão no lugar da fileira (`tog`), e quanto dela aparece neste quadro. `row_w`: a largura
/// da fileira inteira, à esquerda do botão. O estado muda depois de `k` ser lido: o botão que
/// recebe o soltar do mouse neste quadro ainda está na tela (ele atende no soltar).
fn iconsFold(ctx: *d.Ctx, dl: *c.ImDrawList, fam: *d.Family, n: *const kdl.Node, box: d.Rect, tog: d.Rect, row_w: f32, prompt: bool) Fold {
    const set = &ctx.st.settings;
    if (!set.composer_hide_icons) {
        icons_open = false;
        return .{};
    }
    const mouse = ctx.mouse;
    const in_box = box.contains(mouse.x, mouse.y);
    if (!in_box) icons_hover_off = false;
    const hover = set.composer_icons_hover and in_box and !icons_hover_off and !set.open;
    const shown = icons_open or hover;
    const k = anim.to(anim.id("composer-icons", @intFromPtr(n)), if (shown) 1 else 0, 16);

    const hb = d.hit(ctx, 0x0E61, tog);
    qa.mark(tog, "composer-icons", .{});
    // Opções de envio ligadas (silenciosa, sem menções, se apagando…) não ficam escondidas.
    const opts_on = ctx.st.send_opts.count() > 0 or autodestruir_ui.ativo(ctx, ctx.st.activeChannel() orelse 0) != null;
    const ink = if (hb.hovered) ctx.col(.text) else if (opts_on and !shown) ctx.col(.accent) else ctx.col(.muted);
    if (prompt) {
        const fs = ctx.th.font_size;
        d.text(dl, fam.get(.bold), fs, tog.x + 4, d.centerY(tog, fs), if (hb.hovered) ctx.col(.accent) else ink, if (shown) "[»]" else "[«]");
    } else {
        const cx = tog.x + tog.w / 2;
        const cy = tog.y + tog.h / 2;
        if (shown) {
            d.rect(dl, tog, ctx.col(.hover).alpha(k), tog.h / 2);
            icons.chevron(dl, cx, cy, ink.u(), 0);
        } else {
            for ([_]f32{ -6, 0, 6 }) |dx| d.circle(dl, cx + dx, cy, 2, ink);
            if (opts_on) d.circle(dl, tog.right() - 4, tog.y + 4, 3.5, ctx.col(.accent));
        }
    }
    d.tip(ctx, tog, if (shown) i18n.tr("Esconder os botões", "Hide the buttons") else i18n.tr("Mostrar os botões", "Show the buttons"), hb.hovered);

    const row: d.Rect = .{ .x = tog.x - 4 - row_w, .y = box.y, .w = tog.right() - (tog.x - 4 - row_w), .h = box.h };
    if (hb.clicked) {
        if (shown) {
            icons_open = false;
            if (hover) icons_hover_off = true;
        } else icons_open = true;
    } else if (icons_open) {
        // Um clique fora da fileira esconde (no apertar); num dos botões, no soltar, depois
        // de o botão atender.
        if (c.ImGui_IsMouseClicked(0) and !row.contains(mouse.x, mouse.y)) icons_open = false;
        if (c.ImGui_IsMouseReleased(0) and row.contains(mouse.x, mouse.y) and !tog.contains(mouse.x, mouse.y)) icons_open = false;
    }
    return .{ .hidden = true, .k = k };
}

pub fn composer(ctx: *d.Ctx, n: *const kdl.Node, r_in: d.Rect) void {
    // O estilo dos botões da tela da call segue o da caixa do tema (também na faixa da DM).
    call_grid.text_buttons = d.is(n, "variant", "prompt", "");
    // Só a caixa do chat recebe a conversão do IME. Quem desenha outra caixa
    // neste quadro (ou o painel de configurações) deixa esta desligada.
    ime.beginComposer();
    // A gravação de áudio acaba sozinha se a conversa mudou (ui/gravar_audio.zig).
    gravar.watch(ctx);
    if (ctx.st.friends) return;
    // Na tela da call, os botões da faixa de voz no lugar da caixa.
    if (call_grid.guildCall(ctx) != null) {
        composer_extra = 0;
        strip_extra = 0;
        vim.composer_active = false;
        return call_grid.controls(ctx, n, r_in);
    }
    const ch_id = ctx.st.activeChannel() orelse return;
    const cs = ctx.store.channel(ch_id) orelse return;
    // Entrou, mas o servidor pede as regras antes: o motivo e o botão delas (ui/entrada.zig).
    if (ctx.store.isPending(cs.info.guild)) {
        composer_extra = 0;
        strip_extra = 0;
        vim.composer_active = false;
        return @import("entrada.zig").pendingBand(ctx, n, r_in, cs.info.guild);
    }
    // Não dá para enviar (castigo, quarentena, permissão, thread trancada): o
    // motivo no lugar da caixa. O modo lento deixa escrever (ui/composer_limits.zig).
    const limit = send_limits.blockFor(ctx.store, &cs.info, ctx.now_ms);
    // No lugar da caixa: "Novo post" num fórum, ou o motivo.
    if (cs.info.kind == .forum or limit.reason.blocksInput()) {
        composer_extra = 0;
        strip_extra = 0;
        vim.composer_active = false;
        if (limit.reason.blocksInput()) return send_limits.band(ctx, n, r_in, limit);
        return forum.composerBand(ctx, n, r_in, cs);
    }
    // Gravando: a barra da gravação tem uma linha só.
    if (gravar.recordingIn(ch_id) and composer_extra != 0) {
        composer_extra = 0;
        anim.active = true;
    }
    const grown = composer_extra;
    const r: d.Rect = .{ .x = r_in.x, .y = r_in.y - grown, .w = r_in.w, .h = r_in.h + grown };
    const fam = ctx.familyFor(n);
    const variant = d.pstr(n, "variant", "box");
    const dl = ctx.dl;
    const st = ctx.st;
    const prompt = std.mem.eql(u8, variant, "prompt");
    const pill = std.mem.eql(u8, variant, "pill");

    // As mensagens agendadas neste canal: uma faixa logo acima da caixa (e da barra de
    // resposta), embaixo dos arquivos (ui/agendadas.zig). Sem nenhuma, nada muda.
    const strip_h = agendadas_ui.stripHeight(ctx);
    if (strip_h != strip_extra) {
        strip_extra = strip_h;
        anim.active = true;
    }

    // Arquivos que vão junto (acima de tudo que fica preso na caixa).
    const tray_h = att.trayHeight(ctx);
    if (tray_h > 0) {
        const extra: f32 = if (st.reply_to != 0 or st.editing != 0) 32 else 0;
        att.tray(ctx, dl, .{ .x = r.x + (if (pill) @as(f32, 18) else 0), .y = r.y - extra - strip_h - tray_h, .w = r.w - (if (pill) @as(f32, 36) else 0), .h = tray_h - (if (extra > 0) @as(f32, 2) else 0) });
    }

    // Barra "Respondendo a…" / "Editando…" presa em cima da caixa.
    var top = r.y;
    if (st.reply_to != 0 or st.editing != 0) {
        const bar: d.Rect = .{ .x = r.x + (if (pill) @as(f32, 18) else 0), .y = r.y - 32, .w = r.w - (if (pill) @as(f32, 36) else 0), .h = 34 };
        d.rectFlags(dl, bar, ctx.col(.rail).mix(ctx.col(.elevated), 0.5), @max(ctx.th.radius + 4, 4), c.ImDrawFlags_RoundTop);
        var buf: [128]u8 = undefined;
        var replying: ?struct { user: Id, name: []const u8 } = null;
        const t = if (st.editing != 0)
            i18n.tr("Editando mensagem  ·  Esc cancela  ·  Enter salva", "Editing message  ·  Esc to cancel  ·  Enter to save")
        else blk: {
            const f = ctx.store.findAny(st.reply_to) orelse break :blk i18n.tr("Respondendo a mensagem", "Replying to a message");
            const who = ctx.store.nameIn(cs.info.guild, f.m.msg.author) orelse break :blk i18n.tr("Respondendo a mensagem", "Replying to a message");
            replying = .{ .user = f.m.msg.author, .name = who };
            break :blk i18n.fmt(&buf, "Respondendo a {s}", "Replying to {s}", .{who});
        };
        d.text(dl, fam.get(.medium), 13, bar.x + 14, bar.y + 8, ctx.col(.muted), t);
        // Para o QA: o nome que entrou no texto desenhado.
        if (qa.on()) if (replying) |rp| w.markName(.{ .x = bar.x + 14, .y = bar.y + 6, .w = d.width(fam.get(.medium), 13, t), .h = 18 }, "replying", rp.user, rp.name);
        const xr: d.Rect = .{ .x = bar.right() - 30, .y = bar.y + 5, .w = 22, .h = 22 };
        // Respondendo: mencionar ou não quem escreveu (ui/compose_opts.zig).
        if (st.editing == 0) _ = compose_opts.replyToggle(ctx, dl, fam, bar, xr.x - 6);
        const hb = d.hit(ctx, 9, xr);
        qa.mark(xr, "compose-cancel", .{});
        const xc = if (hb.hovered) ctx.col(.text) else ctx.col(.faint);
        d.circle(dl, xr.x + 11, xr.y + 11, 9, if (hb.hovered) ctx.col(.hover) else ctx.col(.faint).alpha(0.25));
        d.line(dl, xr.x + 7, xr.y + 7, xr.x + 15, xr.y + 15, xc, 1.6);
        d.line(dl, xr.x + 15, xr.y + 7, xr.x + 7, xr.y + 15, xc, 1.6);
        if (hb.clicked) ctx.act(.cancel_compose);
        top = bar.y;
    }
    if (strip_h > 0) {
        const inset: f32 = if (pill) 18 else 0;
        top -= strip_h;
        agendadas_ui.strip(ctx, dl, fam, .{ .x = r.x + inset, .y = top, .w = r.w - inset * 2, .h = strip_h - 4 }, ch_id);
    }

    // O contador de caracteres perto do limite e "Enviando em partes" ocupam a linha do
    // "digitando" (core/dividir.zig).
    const cnt = counterState(ctx);
    const sending = if (st.split_status) |ss| ss.channel == ch_id else false;
    // Prévia do markdown, acima de tudo que fica preso na caixa.
    {
        const typing_gap: f32 = if ((d.pflag(n, "typing", true) and cs.typing.items.len > 0) or limit.slowmode_s > 0 or limit.reason.cooling() or cnt.shown or sending or ajudas.temLinha()) 22 else 6;
        const inset: f32 = if (pill) 18 else 0;
        md_preview.draw(ctx, dl, fam, r.x + inset, top - tray_h - typing_gap, r.w - inset * 2, typing_gap);
        const preview_h = md_preview.height(st);
        lsp_ui.place(fam, r.x + inset, top - tray_h - (if (preview_h > 0) preview_h + 4 else typing_gap), r.w - inset * 2);
    }

    if (d.pflag(n, "typing", true)) typingLine(ctx, dl, fam, cs, r.x + (if (prompt) @as(f32, 10) else 6), top - 19);
    // Modo lento: na mesma linha, à direita. O contador, à esquerda dele.
    const counter_right = send_limits.slowmodeLabel(ctx, fam, limit, r.right() - (if (pill) @as(f32, 24) else 6), top - 19);
    const linha_right = ajudas.linha(ctx, fam, counter_right - (if (counter_right < r.right() - 30) @as(f32, 14) else 0), top - 19);
    if (cnt.shown or sending) counterRow(ctx, fam, ch_id, cnt, linha_right, top - 19);

    // Gravando áudio: a barra da gravação no lugar da caixa e dos botões. O texto
    // escrito fica guardado e volta quando ela acaba.
    if (gravar.recordingIn(ch_id)) {
        vim.composer_active = false;
        autocomplete.update(ctx, ch_id, false, .{ .x = r.x, .y = top - tray_h, .w = r.w, .h = 0 });
        return gravar.bar(ctx, dl, fam, r, prompt, pill, st.reply_to != 0 or st.editing != 0);
    }

    var input_x: f32 = r.x + 48;
    var input_r = r.right() - 96;
    // A caixa pela parte `composer.box` do tema (theme/parts.zig), se ele tiver.
    const cl = parts.look(ctx, .composer_box, .{});
    parts.mark(r, .composer_box, .{});
    qa.mark(r, "composer-box", .{});
    if (prompt) {
        _ = parts.fill(ctx, dl, cl, r, 0);
        if (cl.border != null) parts.border(ctx, dl, cl, r, 0) else d.line(dl, r.x, r.y + 0.5, r.right(), r.y + 0.5, ctx.col(.border), 1);
        const me = ctx.store.user(ctx.store.me);
        var buf: [96]u8 = undefined;
        const p = std.fmt.bufPrint(&buf, "{s}@{s}{s} {s} ", .{ if (me) |x| x.name else i18n.tr("eu", "me"), sigil(&cs.info), cs.info.name, if (st.editing != 0) "✎" else if (st.reply_to != 0) "↩" else "❯" }) catch "❯ ";
        const fs = ctx.th.font_size;
        d.text(dl, fam.get(.bold), fs, r.x + 10, d.centerY(r, fs), ctx.col(.accent), p);
        input_x = r.x + 10 + d.width(fam.get(.bold), fs, p);
        const gw = d.width(fam.get(.bold), fs, "[gif]") + 8;
        const ow = d.width(fam.get(.bold), fs, "[~]") + 8;
        const mic = gravar.showsButton(ctx);
        const rw: f32 = if (mic) d.width(fam.get(.bold), fs, "[rec]") + 8 else 0;
        // Da borda de referência (`rr`) até onde o texto termina: a fileira inteira.
        const row_off = 84 + gw + ow + (if (mic) rw + 4 else 0);
        // Escondida: o botão no fim, e a fileira sai de trás dele (`rr` anda junto).
        const tw = d.width(fam.get(.bold), fs, "[«]") + 8;
        const tog: d.Rect = .{ .x = r.right() - 10 - tw, .y = r.y + r.h / 2 - 13, .w = tw, .h = 26 };
        const fold = iconsFold(ctx, dl, fam, n, r, tog, row_off - 10, true);
        const rr = if (fold.hidden) tog.x + 4 + (1 - fold.k) * (row_off - 10) else r.right();
        input_r = rr - row_off;
        if (!fold.hidden or fold.k > 0.01) {
            if (fold.hidden) c.ImDrawList_PushClipRect(dl, d.v(r.x, r.y), d.v(tog.x - 2, r.bottom()), true);
            defer if (fold.hidden) c.ImDrawList_PopClipRect(dl);
            const gr: d.Rect = .{ .x = rr - 72 - gw, .y = r.y + r.h / 2 - 13, .w = gw, .h = 26 };
            compose_opts.button(ctx, dl, fam, .{ .x = gr.x - ow - 4, .y = gr.y, .w = ow, .h = 26 }, true);
            // Gravar áudio (Configurações → Chat).
            if (mic) gravar.button(ctx, dl, fam, .{ .x = gr.x - ow - 8 - rw, .y = gr.y, .w = rw, .h = 26 }, true, &cs.info);
            const gh = d.hit(ctx, 40, gr);
            qa.mark(gr, "composer-gif", .{});
            d.text(dl, fam.get(.bold), fs, gr.x + 4, d.centerY(gr, fs), if (gh.hovered) ctx.col(.accent) else ctx.col(.muted), "[gif]");
            if (gh.clicked) ctx.popup(.{ .gif = .{ .x = gr.right(), .y = r.y } });
            d.tip(ctx, gr, i18n.tr("GIFs", "GIFs"), gh.hovered);
            const pr: d.Rect = .{ .x = rr - 70, .y = r.y + r.h / 2 - 13, .w = 30, .h = 26 };
            const ph = d.hit(ctx, 1, pr);
            qa.mark(pr, "composer-attach", .{});
            d.text(dl, fam.get(.bold), fs, pr.x + 4, d.centerY(pr, fs), if (ph.hovered) ctx.col(.accent) else ctx.col(.muted), "[+]");
            if (ph.clicked) attachClicked(ctx, &cs.info, pr);
            d.tip(ctx, pr, attachTip(ctx, &cs.info), ph.hovered);
            const er: d.Rect = .{ .x = rr - 36, .y = r.y + r.h / 2 - 13, .w = 26, .h = 26 };
            const eh = d.hit(ctx, 2, er);
            qa.mark(er, "composer-emoji", .{});
            d.text(dl, fam.get(.regular), 18, er.x + 4, er.y + 2, d.Rgba.white.alpha(if (eh.hovered) 1 else 0.6), "😊");
            if (eh.clicked) ctx.popup(.{ .emoji = .{ .target = 0, .x = er.right(), .y = r.y } });
        } else if (mic) gravar.atalho(ctx, &cs.info);
    } else {
        const radius = cl.radius orelse if (pill) r.h / 2 else ctx.th.radius + 4;
        const flags: c_int = if (st.reply_to != 0 or st.editing != 0) c.ImDrawFlags_RoundBottom else 0;
        const box_bg = parts.colorOr(ctx, cl.bg, ctx.col(.elevated));
        d.rectFlags(dl, r, box_bg, radius, flags);
        parts.borderFlags(ctx, dl, cl, r, radius, flags);
        const ar: d.Rect = .{ .x = r.x + 10, .y = r.y + r.h / 2 - 14, .w = 28, .h = 28 };
        const ah = d.hit(ctx, 1, ar);
        qa.mark(ar, "composer-attach", .{});
        const ak = anim.to(anim.id("attach", @intFromPtr(n)), if (ah.hovered) 1 else 0, 24);
        d.circle(dl, ar.x + 14, ar.y + 14, 11.5, ctx.col(.muted).mix(ctx.col(.text), ak));
        icons.plus(dl, ar.x + 14, ar.y + 14, 5.5, box_bg.u());
        if (ah.clicked) attachClicked(ctx, &cs.info, ar);
        d.tip(ctx, ar, attachTip(ctx, &cs.info), ah.hovered);
        // O emoji fica em `ex`; o GIF, as opções e o microfone, à esquerda dele.
        const ex0 = r.right() - (if (pill) @as(f32, 84) else 40);
        const mic = gravar.showsButton(ctx);
        const row_w: f32 = 98 + (if (mic) @as(f32, 32) else 0);
        // Escondida: o botão no lugar do emoji, e a fileira sai de trás dele.
        const fold = iconsFold(ctx, dl, fam, n, r, .{ .x = ex0, .y = r.y + r.h / 2 - 14, .w = 28, .h = 28 }, row_w, false);
        var left_edge = ex0 - 4;
        if (!fold.hidden or fold.k > 0.01) {
            const ex = if (fold.hidden) ex0 - 32 + (1 - fold.k) * row_w else ex0;
            if (fold.hidden) c.ImDrawList_PushClipRect(dl, d.v(r.x, r.y), d.v(ex0 - 2, r.bottom()), true);
            defer if (fold.hidden) c.ImDrawList_PopClipRect(dl);
            const gr: d.Rect = .{ .x = ex - 36, .y = r.y + r.h / 2 - 11, .w = 32, .h = 22 };
            const gh = d.hit(ctx, 40, gr);
            qa.mark(gr, "composer-gif", .{});
            const gif_ink = if (gh.hovered) ctx.col(.text) else ctx.col(.muted);
            d.border(dl, gr, gif_ink, 5, 1.5);
            d.text(dl, fam.get(.bold), 11, gr.x + (gr.w - d.width(fam.get(.bold), 11, "GIF")) / 2, d.centerY(gr, 11), gif_ink, "GIF");
            if (gh.clicked) ctx.popup(.{ .gif = .{ .x = gr.right(), .y = r.y } });
            d.tip(ctx, gr, i18n.tr("GIFs", "GIFs"), gh.hovered);
            // Opções da próxima mensagem (silenciosa, sem prévias, sem menções).
            const opt_r: d.Rect = .{ .x = gr.x - 34, .y = r.y + r.h / 2 - 13, .w = 28, .h = 26 };
            compose_opts.button(ctx, dl, fam, opt_r, false);
            // Gravar áudio, à esquerda das opções (Configurações → Chat).
            left_edge = opt_r.x;
            if (mic) {
                const mr: d.Rect = .{ .x = opt_r.x - 32, .y = r.y + r.h / 2 - 14, .w = 28, .h = 28 };
                gravar.button(ctx, dl, fam, mr, false, &cs.info);
                left_edge = mr.x;
            }
            const er: d.Rect = .{ .x = ex, .y = r.y + r.h / 2 - 14, .w = 28, .h = 28 };
            const eh = d.hit(ctx, 2, er);
            qa.mark(er, "composer-emoji", .{});
            const ek = anim.to(anim.id("emoji", @intFromPtr(n)), if (eh.hovered) 1 else 0, 20);
            const es: f32 = 20 + 2 * ek;
            d.text(dl, fam.get(.regular), es, ex + 14 - es / 2, r.y + r.h / 2 - es * 0.6, d.Rgba.white.alpha(0.55 + 0.45 * ek), "😊");
            if (eh.clicked) ctx.popup(.{ .emoji = .{ .target = 0, .x = er.right(), .y = r.y } });
            d.tip(ctx, er, i18n.tr("Emojis", "Emoji"), eh.hovered);
        } else if (mic) gravar.atalho(ctx, &cs.info);
        if (pill) {
            const sr: d.Rect = .{ .x = r.right() - 44, .y = r.y + r.h / 2 - 17, .w = 34, .h = 34 };
            const sh = d.hit(ctx, 3, sr);
            qa.mark(sr, "composer-send", .{});
            const sk = anim.to(anim.id("send", @intFromPtr(n)), if (sh.hovered) 1 else 0, 20);
            d.circle(dl, sr.x + 17, sr.y + 17, 17, ctx.col(.accent).mix(d.Rgba.white, sk * 0.12));
            const ink = ctx.col(.accent_text).u();
            c.ImDrawList_AddTriangleFilled(dl, d.v(sr.x + 11, sr.y + 10), d.v(sr.x + 25, sr.y + 17), d.v(sr.x + 11, sr.y + 24), ink);
            if (sh.clicked) submit(ctx);
            d.tip(ctx, sr, i18n.tr("Enviar  (Enter)", "Send  (Enter)"), sh.hovered);
        }
        input_r = left_edge - 4;
    }
    // O lugar do mascote do canto, à esquerda dos botões: ele mora ali dentro e não
    // cobre nada da conversa nem da caixa.
    if (mascote_pet.wantsSlot(ctx.st.settings.mascot_pet, ctx.now_ms) and r.w > 320) {
        const slot_w = mascote_pet.slotWidth(ctx.st.settings.mascot_plant);
        input_r -= slot_w;
        mascote_pet.slot(.{ .x = input_r + 2, .y = r.y, .w = slot_w, .h = r.h }, ctx.now_ms);
    }

    const fs = ctx.th.font_size;
    const font_px = d.fontPx(fs);
    const input_w = @max(40, input_r - input_x);
    const frame_h = font_px + 8 + grown;
    // Quantas linhas o texto ocupa: a caixa cresce até `composer_max_lines`
    // (depois rola por dentro). A medida vale para o próximo quadro.
    {
        const len = std.mem.indexOfScalar(u8, &st.input, 0) orelse st.input.len;
        const pad_x = c.ImGui_GetStyle().*.FramePadding.x;
        var lines: f32 = 1;
        if (len > 0) {
            const b: [*]const u8 = &st.input;
            const sz = c.ImFont_CalcTextSizeAEx(fam.get(.regular), font_px, std.math.floatMax(f32), input_w - pad_x * 2 - 16, b, b + len, null);
            lines = @round(sz.y / font_px);
            if (st.input[len - 1] == '\n') lines += 1;
        }
        const want = (std.math.clamp(lines, 1, composer_max_lines) - 1) * font_px;
        if (want != composer_extra) {
            composer_extra = want;
            anim.active = true;
        }
    }
    c.ImGui_PushFontFloat(fam.get(.regular), font_px);
    const input_y = r.y + (r.h - frame_h) / 2;
    c.ImGui_SetCursorScreenPos(d.v(input_x, input_y));
    qa.mark(.{ .x = input_x, .y = r.y, .w = input_w, .h = r.h }, "composer", .{});
    mascote_pet.anchor(.input, .{ .x = input_x, .y = r.y, .w = input_w, .h = r.h }, ctx.now_ms);
    if (st.focus_input and !st.palette.open and !st.settings.open and st.popup == .none) {
        c.ImGui_SetKeyboardFocusHere();
        st.focus_input = false;
    }
    var hint_buf: [192]u8 = undefined;
    // Se apagando sozinha (a próxima, ou sempre neste canal): o prazo vai na dica.
    var apaga_buf: [24]u8 = undefined;
    const apaga: ?[]const u8 = if (autodestruir_ui.ativo(ctx, cs.info.id)) |ms| autodestruir_ui.duracaoText(&apaga_buf, ms) else null;
    const hint = if (prompt) "" else if (limit.reason.cooling())
        send_limits.cooldownHint(&hint_buf, limit, ctx.now_ms)
    else if (limit.reason == .connecting)
        i18n.fmtZ(&hint_buf, "Conectando… dá para enviar quando conectar", "Connecting… you can send once connected", .{})
    else if (apaga != null and cs.info.guild == 0)
        i18n.fmtZ(&hint_buf, "Conversar com @{s} · se apaga em {s}", "Message @{s} · self-destructs in {s}", .{ cs.info.name, apaga.? })
    else if (apaga != null)
        i18n.fmtZ(&hint_buf, "Conversar em {s}{s} · se apaga em {s}", "Message {s}{s} · self-destructs in {s}", .{ sigil(&cs.info), cs.info.name, apaga.? })
    else if (cs.info.guild == 0)
        i18n.fmtZ(&hint_buf, "Conversar com @{s}", "Message @{s}", .{cs.info.name})
    else
        i18n.fmtZ(&hint_buf, "Conversar em {s}{s}", "Message {s}{s}", .{ sigil(&cs.info), cs.info.name });
    // A caixa vazia mostra a dica (a multilinha do ImGui não tem).
    if (st.input[0] == 0 and hint.len > 0) {
        const pl = parts.look(ctx, .composer_placeholder, .{});
        const hf = fam.get(parts.weightOr(pl, .regular));
        const hx = input_x + c.ImGui_GetStyle().*.FramePadding.x;
        d.text(dl, hf, fs, hx, input_y + 4, parts.colorOr(ctx, pl.color, ctx.col(.faint)), hint);
        parts.mark(.{ .x = hx, .y = input_y + 2, .w = d.width(hf, fs, hint), .h = fs * 1.3 }, .composer_placeholder, .{});
    }
    // Enter envia; Shift+Enter (ou Ctrl+Enter) abre uma linha nova.
    const flags = c.ImGuiInputTextFlags_EnterReturnsTrue | c.ImGuiInputTextFlags_CallbackAlways | c.ImGuiInputTextFlags_CtrlEnterForNewLine | c.ImGuiInputTextFlags_WordWrap;
    // Navegação vim: Esc sai da caixa e o texto fica (o ImGui desfaria).
    const keep = vim.escapeKeepsText(st);
    // O ImGui solta a caixa no próprio quadro do Esc: depois dele ela já não
    // está ativa. É preciso lembrar como estava antes.
    const was_active = vim.composer_active;
    var kept: @TypeOf(st.input) = undefined;
    if (keep) kept = st.input;
    // Texto trocado por fora com a caixa perdendo o foco (o comando de um bot escolhido na
    // lista esvazia a caixa e o formulário dele pega o foco): a caixa não fica ativa, a
    // chamada abaixo não passa por `inputCallback`, e o ImGui devolveria o texto de antes
    // ao soltá-la. O que foi pedido vale.
    const synced = st.input_sync;
    var wanted: @TypeOf(st.input) = undefined;
    if (synced) wanted = st.input;
    // QA: a ponta direita da área de texto (onde termina um parágrafo em árabe ou hebraico).
    if (qa.compiled) qa.mark(.{ .x = larper_input_text_right - 10, .y = r.y, .w = 10, .h = r.h }, "composer-text-end", .{});
    // O Enter que fecha a conversão do IME não manda a mensagem: ele decidiu o
    // candidato, e o texto só entra no st.input depois.
    const composing = ime.isComposing();
    if (c.ImGui_InputTextMultilineEx("##composer", &st.input, st.input.len, d.v(input_w, frame_h), flags, inputCallback, st))
        // Alt+Enter é tela cheia (ui/root.zig): não manda a mensagem.
        if (!composing and !ctx.io.*.KeyAlt) submit(ctx);
    if (synced and st.input_sync and !c.ImGui_IsItemActive()) {
        st.input = wanted;
        st.input_sync = false;
    }
    // Avisa o Discord quando o texto muda (o app limita a um a cada 8 s).
    if (c.ImGui_IsItemEdited() and st.input[0] != 0 and !ime.isComposing()) ctx.act(.{ .typing = ch_id });
    if (c.ImGui_IsItemEdited()) st.split_offer = false;
    const active = c.ImGui_IsItemActive();
    // O sublinhado do texto em conversão, por cima do que o ImGui desenhou.
    if (active) ime.underline(ctx.col(.text).u(), 1);
    // Onde o fim da seleção (o caret) está na tela, para a balança de Markdown.
    if (active and !ime.isComposing()) {
        sel_x = larper_input_caret[0];
        sel_y = larper_input_caret[1];
    }
    lsp_ui.afterInput(ctx, dl, fam.get(.regular), .{ .x = input_x, .y = input_y, .w = input_w, .h = frame_h }, font_px, active, grown == composer_extra);
    // A correção ortográfica: embaixo das palavras erradas e as sugestões no botão direito.
    @import("corretor.zig").afterInput(ctx, dl, fam.get(.regular), .{ .x = input_x, .y = input_y, .w = input_w, .h = frame_h }, font_px, active, grown == composer_extra);
    // Barra de formatação: com trecho selecionado na caixa, aparece em cima dele (no lado
    // do caret, a ponta que se move) e cada botão põe ou tira o Markdown (core/formatar.zig).
    // O clique em cima dela solta a caixa no MESMO quadro (o ImGui desativa o campo no
    // apertar): ela fica viva por `tb_press` até o botão soltar, senão o clique se perde.
    const sel_len = sel_end - sel_start;
    const want_bal = st.settings.md_bar and active and !ime.isComposing() and st.popup == .none and sel_start >= 0 and sel_len > 0;
    const mouse_down = c.ImGui_IsMouseDown(0);
    const mouse_released = c.ImGui_IsMouseReleased(0);
    if (c.ImGui_IsMouseClicked(0) and tb_shown and tb_rect.contains(ctx.mouse.x, ctx.mouse.y)) tb_press = true;
    if (tb_press and !mouse_down and !mouse_released) tb_press = false;
    if (want_bal or (tb_press and (mouse_down or mouse_released))) {
        const tb_h: f32 = 28;
        const bw: f32 = 26;
        const tb_w = bw * @as(f32, @floatFromInt(fmt_buttons.len)) + 6;
        const tb: d.Rect = .{
            .x = std.math.clamp(sel_x - tb_w / 2, @min(input_x + 2, ctx.win.right() - tb_w - 4), @max(input_x + 2, @min(input_r, ctx.win.right()) - tb_w - 2)),
            .y = @max(sel_y - font_px - tb_h - 6, ctx.win.y + 4),
            .w = tb_w,
            .h = tb_h,
        };
        // Numa janela só dela, por cima da caixa. O campo de várias linhas é uma janela filha,
        // desenhada depois da nossa e dona do mouse em cima dela: com a seleção numa linha de
        // baixo, a barra caía em cima do texto, que a cobria (parecia transparente) e ficava
        // com o clique. Sem pegar o foco ao aparecer nem entrar na navegação; apertar um botão
        // solta a caixa como antes (`tb_press`), e o `applyFormat` devolve o foco e a seleção.
        c.ImGui_SetNextWindowPos(d.v(tb.x, tb.y), 0);
        c.ImGui_SetNextWindowSize(d.v(tb.w, tb.h), 0);
        c.ImGui_PushStyleVarImVec2(c.ImGuiStyleVar_WindowPadding, d.v(0, 0));
        c.ImGui_PushStyleVarImVec2(c.ImGuiStyleVar_WindowMinSize, d.v(1, 1));
        c.ImGui_PushStyleVar(c.ImGuiStyleVar_WindowBorderSize, 0);
        _ = c.ImGui_Begin("##composer-fmt", null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoBackground | c.ImGuiWindowFlags_NoSavedSettings |
            c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoScrollWithMouse | c.ImGuiWindowFlags_NoFocusOnAppearing | c.ImGuiWindowFlags_NoNav);
        c.ImGui_PopStyleVarEx(3);
        defer c.ImGui_End();
        d.windowToFront();
        if (qa.compiled) qa_fmt_window_hovered = c.ImGui_IsWindowHovered(0);
        const bdl = c.ImGui_GetWindowDrawList();
        // A parte `composer.toolbar` do tema (theme/parts.zig): fundo, borda e a tinta.
        const tl = parts.look(ctx, .composer_toolbar, .{});
        const tl_hover = parts.look(ctx, .composer_toolbar, .{ .hover = true });
        const tb_radius = tl.radius orelse tb_h / 2;
        // A sombra passa das bordas da janela.
        c.ImDrawList_PushClipRectFullScreen(bdl);
        d.shadow(bdl, tb, tb_radius, 8, ctx.col(.shadow).alpha(0.5));
        c.ImDrawList_PopClipRect(bdl);
        d.rect(bdl, tb, parts.colorOr(ctx, tl.bg, ctx.col(.elevated)), tb_radius);
        if (tl.border != null) parts.border(ctx, bdl, tl, tb, tb_radius) else d.border(bdl, tb, ctx.col(.border), tb_radius, 1);
        parts.mark(tb, .composer_toolbar, .{});
        qa.mark(tb, "composer-format-bar", .{});
        var held = false;
        for (fmt_buttons, 0..) |fb, k| {
            const br: d.Rect = .{ .x = tb.x + 3 + @as(f32, @floatFromInt(k)) * bw, .y = tb.y + 2, .w = bw, .h = tb_h - 4 };
            qa.mark(br, "{s}", .{fb.mark});
            // Ids só da barra (0x0B01…0x0B09): o 41 é o do microfone (ui/gravar_audio.zig),
            // desenhado antes nesta mesma caixa; com o mesmo id, soltar o mouse num botão
            // daqui soltava o do microfone.
            const hb = d.hit(ctx, 0x0B01 + k, br);
            if (hb.hovered) d.rect(bdl, br.inset(1, 1), parts.colorOr(ctx, tl_hover.bg, ctx.col(.hover)), @min(tb_radius, 8));
            const ink = if (hb.hovered) parts.colorOr(ctx, tl_hover.color, ctx.col(.text)) else parts.colorOr(ctx, tl.color, ctx.col(.muted));
            fmtGlyph(bdl, fam, fs, br, fb.op, ink);
            d.tip(ctx, br, i18n.tr(fb.pt, fb.en), hb.hovered);
            if (hb.clicked) applyFormat(ctx, @intCast(sel_start), @intCast(sel_end), fb.op);
            held = held or hb.held;
        }
        tb_rect = tb;
        tb_shown = true;
        tb_press = held or (tb_press and (mouse_down or mouse_released));
    } else {
        tb_shown = false;
        tb_press = false;
        if (qa.compiled) qa_fmt_window_hovered = false;
    }
    // Seta para cima com a caixa vazia: edita a última mensagem.
    if (active and st.input[0] == 0 and c.ImGui_IsKeyPressed(c.ImGuiKey_UpArrow)) st.edit_last = true;
    if (keep) st.input = kept;
    vim.composer_active = active;
    ajudas.quadro(ctx, active, ch_id);
    if (ajudas.tomarEnvio()) submit(ctx);
    ime.endComposer(active);
    // Perdeu o foco no meio de uma conversão: o ImGui acabou de copiar o buffer
    // com ela para o st.input. Tira o texto em conversão de lá.
    if (!active and ime.isComposing()) ime.dropFromBuffer(&st.input);
    c.ImGui_PopFont();
    // A lista fica acima de tudo que está preso na caixa.
    {
        const inset: f32 = if (pill) 18 else 0;
        autocomplete.update(ctx, ch_id, active and !ime.isComposing(), .{ .x = r.x + inset, .y = top - tray_h, .w = r.w - inset * 2, .h = 0 });
    }
    // Ctrl+V com imagem copiada (print, imagem do navegador): vira anexo.
    if (active and ctx.io.*.KeyCtrl and c.ImGui_IsKeyPressed(c.ImGuiKey_V)) {
        const has_image = @import("../platform/window.zig").clipboardImage() != null;
        const has_text = c.SDL_HasClipboardText();
        if (has_image and !has_text) ctx.act(.paste_image);
        if (qa.on() or @import("../platform/debug_log.zig").isOn()) std.log.info("colar: imagem {}, texto {}", .{ has_image, has_text });
    }
    // Esc cancela a edição (ou a resposta), com ou sem foco na caixa. A lista de
    // sugestões aberta e os painéis por cima (o formulário e o modal de um bot também)
    // pegam o Esc primeiro.
    const over_it = autocomplete.open() or st.popup != .none or st.palette.open or st.settings.open or search.open or
        ime.isComposing() or @import("interact.zig").anyOpen();
    if (c.ImGui_IsKeyPressed(c.ImGuiKey_Escape) and (st.reply_to != 0 or st.editing != 0) and !over_it and (active or was_active or !ctx.io.*.WantTextInput)) ctx.act(.cancel_compose);

    if (st.edit_last) {
        st.edit_last = false;
        var i = cs.messages.items.len;
        while (i > 0) {
            i -= 1;
            const m = &cs.messages.items[i];
            if (m.msg.author == ctx.store.me and m.msg.id != 0) {
                ctx.act(.{ .edit_message = m.msg.id });
                break;
            }
        }
    }
}

/// "fulano está digitando" com os três pontinhos, a partir de `tx, ty`: em cima da caixa
/// de mensagem da janela principal e da flutuante (ui/flutuante.zig).
pub fn typingLine(ctx: *d.Ctx, dl: *c.ImDrawList, fam: *d.Family, cs: *const store_mod.ChannelState, tx: f32, ty: f32) void {
    if (cs.typing.items.len == 0) return;
    var buf: [96]u8 = undefined;
    const who = ctx.store.nameIn(cs.info.guild, cs.typing.items[0].user) orelse i18n.tr("alguém", "someone");
    const t = i18n.fmt(&buf, "{s} está digitando", "{s} is typing", .{who});
    w.typingDots(dl, tx + 4, ty + 8, ctx.col(.muted), ctx.now_ms);
    d.text(dl, fam.get(.semibold), 13, tx + 24, ty, ctx.col(.muted), t);
    w.markName(.{ .x = tx + 24, .y = ty, .w = d.width(fam.get(.semibold), 13, t), .h = 16 }, "typing", cs.typing.items[0].user, who);
    mascote_pet.anchor(.typing, .{ .x = tx, .y = ty, .w = 24 + d.width(fam.get(.semibold), 13, t), .h = 16 }, ctx.now_ms);
}

fn submit(ctx: *d.Ctx) void {
    const st = ctx.st;
    const len = std.mem.indexOfScalar(u8, &st.input, 0) orelse st.input.len;
    const s = std.mem.trim(u8, st.input[0..len], " \t\r\n");
    // Passou do limite da conta: o Discord recusaria. O texto fica, e a caixa oferece
    // dividir (o botão em cima dela, `counterRow`).
    const limit = dividir.limitFor(ctx.store.premium_type);
    if (s.len > limit) {
        const chars = dividir.countChars(s);
        if (chars > limit) {
            if (st.editing != 0) {
                st.showToast(ctx.now_ms, true, "a mensagem editada passou do limite ({d}/{d})", "the edited message is over the limit ({d}/{d})", .{ chars, limit });
            } else if (st.settings.split_long) {
                st.showToast(ctx.now_ms, false, "{d}/{d} caracteres: use \"Enviar em {d} mensagens\", em cima da caixa", "{d}/{d} characters: use \"Send as {d} messages\", above the box", .{ chars, limit, @max(dividir.count(s, limit), 2) });
            } else {
                st.showToast(ctx.now_ms, true, "passou do limite da sua conta ({d}/{d})", "over your account's limit ({d}/{d})", .{ chars, limit });
            }
            st.focus_input = true;
            return;
        }
    }
    // Um cartão, CPF, chave ou token no texto: pergunta antes de mandar.
    if (s.len > 0 and ajudas.segurar(ctx, s)) return;
    if (s.len > 0 or (st.uploads.items.len > 0 and st.editing == 0)) {
        const owned = st.gpa.dupe(u8, s) catch return;
        ctx.act(if (st.editing != 0) .{ .save_edit = owned } else .{ .send_message = owned });
    }
    @memset(&st.input, 0);
    st.input_sync = true;
    st.focus_input = true;
}
