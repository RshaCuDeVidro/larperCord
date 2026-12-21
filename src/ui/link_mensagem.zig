//! O cartão de um link de mensagem embaixo da mensagem que tem o link
//! (core/link_mensagem.zig): a foto e o nome de quem escreveu, na cor do cargo, o começo do
//! texto (até 3 linhas, com as menções resolvidas e sem as marcas do markdown), os anexos
//! ou uma miniatura, e o canal. O clique leva até a mensagem.
//!
//! A mensagem vem do Store quando o app já tem; senão é pedida ao Discord quando o cartão
//! é desenhado pela primeira vez (nunca na medição, nunca fora da tela), só num canal que a
//! conta pode ler, no ritmo de `core.Ritmo`, e guardada aqui a sessão inteira. A altura não
//! muda quando a resposta chega, para a conversa não pular. Configurações → Chat → "Prévia
//! de links de mensagem" desliga, e então nada é pedido nem desenhado.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const anim = @import("anim.zig");
const w = @import("widgets.zig");
const inbox_ui = @import("inbox.zig");
const links_ui = @import("links.zig");
const md = @import("../core/markdown.zig");
const links = @import("../core/links.zig");
const core = @import("../core/link_mensagem.zig");
const inbox_core = @import("../core/inbox.zig");
const reply_preview = @import("../core/reply_preview.zig");
const types = @import("../core/types.zig");
const store_mod = @import("../core/store.zig");
const StoredMessage = store_mod.StoredMessage;
const Id = types.Id;

const ca = std.heap.c_allocator;

pub const card_w: f32 = 432;
const pad: f32 = 10;
const head_h: f32 = 20;
const text_fs: f32 = 13.5;
const linhas_max = 3;

// --- As mensagens pedidas ao Discord ----------------------------------------------------

const Slot = struct {
    id: Id = 0,
    channel: Id = 0,
    estado: core.Estado = .carregando,
    /// O pedido já saiu (senão espera a vez no ritmo).
    pedido: bool = false,
    /// Quando chegou a resposta (para repetir o que falhou).
    desde_ms: i64 = 0,
    sm: ?StoredMessage = null,
};

var slots: [128]Slot = @splat(.{});
var n_slots: usize = 0;
var proximo: usize = 0;
var ritmo: core.Ritmo = .{};

fn achar(id: Id) ?*Slot {
    for (slots[0..n_slots]) |*s| if (s.id == id) return s;
    return null;
}

fn liberar(s: *Slot) void {
    if (s.sm) |sm| {
        core.freeMensagem(ca, sm.msg);
        ca.free(sm.spans);
    }
    s.sm = null;
}

/// A mensagem de `l`, pedida agora se ainda não foi (e se o ritmo deixa).
fn pedir(ctx: *d.Ctx, l: links.MessageLink) *Slot {
    const s = achar(l.message) orelse blk: {
        const x = if (n_slots < slots.len) b: {
            n_slots += 1;
            break :b &slots[n_slots - 1];
        } else b: {
            // Cheio: a mais antiga sai (é pedida de novo se aparecer outra vez).
            const v = &slots[proximo];
            proximo = (proximo + 1) % slots.len;
            liberar(v);
            break :b v;
        };
        x.* = .{ .id = l.message, .channel = l.channel };
        break :blk x;
    };
    if (core.deveRepetir(s.estado, s.desde_ms, ctx.now_ms)) {
        s.estado = .carregando;
        s.pedido = false;
    }
    if (s.estado == .carregando and !s.pedido) {
        if (ritmo.tenta(ctx.now_ms)) {
            s.pedido = true;
            ctx.act(.{ .extras = .{ .mensagem_link = .{ .channel = l.channel, .id = l.message } } });
        } else anim.at(ritmo.livre(ctx.now_ms));
    }
    return s;
}

/// A resposta da rede (app_extras.zig): fica com a mensagem, ou solta se ninguém pediu.
pub fn deliver(x: anytype) void {
    const s = achar(x.id) orelse {
        if (x.msg) |m| core.freeMensagem(ca, m);
        return;
    };
    liberar(s);
    s.estado = x.estado;
    s.desde_ms = anim.now_ms;
    s.pedido = true;
    if (x.msg) |m| {
        const spans = md.parseRaw(ca, m.content, m.raw) catch {
            core.freeMensagem(ca, m);
            s.estado = .falhou;
            return;
        };
        s.sm = .{ .msg = m, .spans = spans };
    }
}

/// Como está o pedido da mensagem `id` (QA). null = nunca pedida.
pub fn estadoDe(id: Id) ?core.Estado {
    const s = achar(id) orelse return null;
    return s.estado;
}

// --- Na mensagem ------------------------------------------------------------------------

fn alvoDe(sp: *const md.Span) ?links.MessageLink {
    if (!sp.flags.link or sp.flags.spoiler) return null;
    return core.alvo(sp.target());
}

/// A mensagem tem um link de mensagem que vira cartão (com a opção ligada)?
pub fn has(ctx: *const d.Ctx, m: *const StoredMessage) bool {
    if (!ctx.st.settings.message_link_previews) return false;
    for (m.spans) |*sp| if (alvoDe(sp) != null) return true;
    return false;
}

/// A altura de um cartão: fixa (as linhas do texto já contam), para a conversa não pular
/// quando a mensagem chega.
fn cardH() f32 {
    return pad + head_h + 4 + linhas_max * lineH() + pad;
}

fn lineH() f32 {
    return d.fontPx(text_fs) * 1.38;
}

/// Os cartões dos links da mensagem, um embaixo do outro (com `gap` antes de cada um).
/// Devolve a altura; sem `dl`, só mede (e nada é pedido).
pub fn block(ctx: *d.Ctx, dl: ?*c.ImDrawList, m: *const StoredMessage, x: f32, y_in: f32, avail: f32, alpha: f32, gap: f32) f32 {
    var y = y_in;
    var vistos: [core.max_cartoes]Id = @splat(0);
    var n: usize = 0;
    for (m.spans) |*sp| {
        const l = alvoDe(sp) orelse continue;
        // O mesmo link duas vezes (ou partido em trechos por um escape): um cartão só.
        if (std.mem.indexOfScalar(Id, vistos[0..n], l.message) != null) continue;
        if (n == core.max_cartoes) break;
        vistos[n] = l.message;
        n += 1;
        y += gap;
        if (dl) |list| card(ctx, list, m, l, sp.target(), x, y, @min(avail, card_w), alpha, n);
        y += cardH();
    }
    return y - y_in;
}

/// O canal do link dá para ler? (ver, e ler o histórico num servidor)
fn podeLer(ctx: *const d.Ctx, l: links.MessageLink) ?*store_mod.ChannelState {
    const cs = ctx.store.channel(l.channel) orelse return null;
    if (!cs.info.hasChat() or !ctx.store.canAccess(&cs.info)) return null;
    if (cs.info.guild != 0 and ctx.store.channelPermissions(&cs.info) & types.perm.read_history == 0) return null;
    return cs;
}

/// "#canal", "@pessoa" ou o nome do grupo, e o servidor quando não é o da mensagem.
fn lugar(ctx: *const d.Ctx, buf: []u8, cs: *const store_mod.ChannelState, aqui: Id) []const u8 {
    const ch = &cs.info;
    if (ch.guild == 0) {
        if (ch.group or ch.recipient == 0) return d.printClip(buf, "{s}", .{d.utf8Prefix(ch.name, 64)});
        const u = ctx.store.user(ch.recipient);
        return d.printClip(buf, "@{s}", .{d.utf8Prefix(if (u) |x| x.name else "?", 64)});
    }
    const pre = if (ch.thread != null) "" else "#";
    if (ch.guild != aqui) if (ctx.store.guild(ch.guild)) |g|
        return d.printClip(buf, "{s}{s} · {s}", .{ pre, d.utf8Prefix(ch.name, 64), d.utf8Prefix(g.name, 48) });
    return d.printClip(buf, "{s}{s}", .{ pre, d.utf8Prefix(ch.name, 64) });
}

fn card(ctx: *d.Ctx, dl: *c.ImDrawList, m: *const StoredMessage, l: links.MessageLink, url: []const u8, x: f32, y: f32, wd: f32, alpha: f32, k: usize) void {
    const fam = ctx.ui;
    const h = cardH();
    const r: d.Rect = .{ .x = x, .y = y, .w = wd, .h = h };
    const hb = d.hit(ctx, @truncate(m.msg.id *% 41 +% k), r);
    if (hb.clicked) links_ui.openFrom(ctx, url, url, false);
    // Botão direito no cartão: o menu da mensagem que tem o link, como no resto dela.
    if (hb.right and !ctx.pip) ctx.popup(.{ .menu = .{ .kind = .message, .id = m.msg.id, .x = ctx.mouse.x, .y = ctx.mouse.y } });
    const bg = ctx.col(.elevated).mix(ctx.col(.rail), 0.35);
    d.rect(dl, r, (if (hb.hovered) bg.mix(ctx.col(.hover), 0.6) else bg).alpha(alpha), 6);
    d.border(dl, r, ctx.col(.border).alpha(alpha), 6, 1);
    // A barra da citação, à esquerda.
    d.rectFlags(dl, .{ .x = x, .y = y, .w = 4, .h = h }, ctx.col(.faint).alpha(0.7 * alpha), 6, c.ImDrawFlags_RoundCornersLeft);

    // A mensagem: a do Store, a que já veio, ou o pedido (só num canal que dá para ler).
    const cs = podeLer(ctx, l);
    var sm: ?*StoredMessage = null;
    var estado: core.Estado = .indisponivel;
    if (cs) |x_cs| {
        if (ctx.store.find(x_cs, l.message)) |found| {
            sm = found;
            estado = .ok;
        } else {
            const s = pedir(ctx, l);
            estado = s.estado;
            if (s.sm) |*x_sm| sm = x_sm;
        }
    }
    qa.mark(r, "msglink:{d}:{s}", .{ l.message, @tagName(estado) });
    if (estado == .ok) d.tip(ctx, r, i18n.tr("Ir para a mensagem", "Jump to message"), hb.hovered);

    const tx = x + 4 + pad;
    const right = r.right() - pad;
    const muted = ctx.col(.muted).alpha(alpha);
    const msg = if (estado == .ok) sm else null;
    const um = msg orelse {
        const t = if (estado == .carregando) i18n.tr("carregando…", "loading…") else i18n.tr("Mensagem indisponível", "Message unavailable");
        d.text(dl, fam.get(if (estado == .carregando) .regular else .italic), 13, tx, y + pad + 2, muted, t);
        if (cs) |x_cs| {
            var lb: [160]u8 = undefined;
            _ = d.textClipped(dl, fam.get(.regular), 12, tx, y + h - pad - 16, ctx.col(.faint).alpha(alpha), lugar(ctx, &lb, x_cs, ctx.store.guildOfChannel(m.msg.channel)), right - tx);
        }
        return;
    };
    const gid = cs.?.info.guild;

    // Miniatura à direita (a primeira imagem que pode aparecer).
    const n_anexos = core.anexos(&um.msg);
    var text_right = right;
    if (core.miniatura(&um.msg)) |a| {
        const side = @min(h - 2 * pad, 72);
        const tr: d.Rect = .{ .x = right - side, .y = y + pad, .w = side, .h = side };
        const src = if (a.still.len > 0) a.still else a.url;
        if (!w.pictureAt(ctx, dl, src, tr, 4, alpha, 0)) d.rect(dl, tr, ctx.col(.hover).alpha(alpha), 4);
        qa.mark(tr, "msglink-thumb:{d}", .{l.message});
        text_right = tr.x - 8;
    }

    // Quem escreveu, na cor do cargo, e onde.
    const author = um.msg.author;
    w.avatarIn(ctx, dl, gid, tx + 9, y + pad + head_h / 2, 18, author, .circle, null, alpha);
    const name = ctx.store.nameIn(gid, author) orelse if (ctx.store.user(author)) |u| u.name else "?";
    const nf = fam.get(.semibold);
    const nx = tx + 24;
    const nw = d.textClipped(dl, nf, 13, nx, y + pad + 1, w.nameColor(ctx, gid, author).alpha(alpha), name, @max((text_right - nx) * 0.55, 30));
    qa.mark(.{ .x = nx, .y = y + pad, .w = nw, .h = head_h }, "msglink-author:{d}:{d}", .{ l.message, author });
    var lb: [160]u8 = undefined;
    const onde = lugar(ctx, &lb, cs.?, ctx.store.guildOfChannel(m.msg.channel));
    const ox = nx + nw + 8;
    if (ox < text_right) _ = d.textClipped(dl, fam.get(.regular), 12, ox, y + pad + 2, muted, onde, text_right - ox);

    // O texto, com as menções resolvidas e sem as marcas; os anexos na última linha.
    const ty = y + pad + head_h + 4;
    const tw = text_right - tx;
    const linhas: usize = if (n_anexos > 0) linhas_max - 1 else linhas_max;
    var tb: [480]u8 = undefined;
    const recolhida = ctx.st.filtros.hides(um, ctx.store.me);
    const texto = if (recolhida) i18n.tr("mensagem recolhida", "collapsed message") else inbox_core.previewSpans(&tb, ctx.store, gid, um.spans);
    const body = ctx.col(.text).mix(ctx.col(.muted), 0.15).alpha(alpha);
    if (texto.len > 0) {
        _ = inbox_ui.wrapText(dl, fam.get(if (recolhida) .italic else .regular), text_fs, tx, ty, tw, texto, linhas, if (recolhida) muted else body);
    } else if (n_anexos == 0) {
        // Sem texto nem arquivo: o que a mensagem tem (embed, enquete, figurinha).
        const lbl = reply_preview.of(&um.msg);
        const t = if (lbl.text.len > 0) lbl.text else i18n.tr("Clique para ver a mensagem", "Click to see message");
        _ = inbox_ui.wrapText(dl, fam.get(if (lbl.text.len > 0) .regular else .italic), text_fs, tx, ty, tw, t, linhas, if (lbl.text.len > 0) body else muted);
    }
    if (n_anexos > 0) {
        var ab: [64]u8 = undefined;
        const at = i18n.plural(&ab, n_anexos, "📎 {d} anexo", "📎 {d} anexos", "📎 {d} attachment", "📎 {d} attachments", .{n_anexos});
        const ay = ty + @as(f32, @floatFromInt(if (texto.len > 0) linhas else 0)) * lineH();
        _ = d.textClipped(dl, fam.get(.regular), 12.5, tx, ay, muted, at, tw);
        qa.mark(.{ .x = tx, .y = ay, .w = tw, .h = lineH() }, "msglink-files:{d}:{d}", .{ l.message, n_anexos });
    }
}
