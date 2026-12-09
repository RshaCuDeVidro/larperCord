//! O cartão de um link de presente na mensagem (core/presente.zig): o que é, de quem
//! veio, se ainda dá e o botão Resgatar. O presente é pedido ao Discord só quando o
//! cartão aparece (uma vez por código); resgatar só sai do clique no botão.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const md = @import("../core/markdown.zig");
const links = @import("../core/links.zig");
const core = @import("../core/presente.zig");
const extras = @import("../core/extras.zig");
const types = @import("../core/types.zig");
const StoredMessage = @import("../core/store.zig").StoredMessage;
const Id = types.Id;

const ca = std.heap.c_allocator;

pub const card_w: f32 = 432;
pub const card_h: f32 = 96;
pub const max_cards = 3;

// --- Os presentes já pedidos -------------------------------------------------------------

const Estado = enum { carregando, ok, invalido, falhou };

const Slot = struct {
    code: links.InviteCode = .{},
    estado: Estado = .carregando,
    info: core.Presente = .{},
    /// O resgate em andamento e como terminou (null = não tentou).
    resgatando: bool = false,
    resgate: ?core.Resgate = null,
};

var slots: [16]Slot = @splat(.{});
var n_slots: usize = 0;
var proximo: usize = 0;

fn achar(code: []const u8) ?*Slot {
    for (slots[0..n_slots]) |*s| if (std.mem.eql(u8, s.code.slice(), code)) return s;
    return null;
}

/// O presente de `code`: o que já veio, ou um lugar novo (o pedido sai daqui).
fn pedir(ctx: *d.Ctx, code: []const u8) *Slot {
    if (achar(code)) |s| return s;
    const s = if (n_slots < slots.len) blk: {
        n_slots += 1;
        break :blk &slots[n_slots - 1];
    } else blk: {
        // Cheio: o mais antigo sai (volta a ser pedido se aparecer de novo).
        const x = &slots[proximo];
        proximo = (proximo + 1) % slots.len;
        x.info.deinit(ca);
        break :blk x;
    };
    s.* = .{ .code = links.InviteCode.init(code) };
    ctx.act(.{ .extras = .{ .presente = s.code } });
    return s;
}

/// A resposta da rede (net/extras_net.zig): o presente, ou como foi o resgate.
pub fn deliver(e: extras.Event) void {
    switch (e) {
        .presente => |p| {
            const s = achar(p.code.slice()) orelse return p.info.deinit(ca);
            s.info.deinit(ca);
            s.info = p.info;
            s.estado = switch (p.estado) {
                .ok => .ok,
                .invalido => .invalido,
                .falhou => .falhou,
            };
        },
        .resgate => |r| {
            const s = achar(r.code.slice()) orelse return;
            s.resgatando = false;
            s.resgate = r.r;
            if (r.r == .ok or r.r == .ja_resgatado) s.info.resgatado = r.r == .ok or s.info.resgatado;
        },
        // Os outros são de outras telas (app_extras.zig manda cada um para a sua).
        else => {},
    }
}

// --- Na mensagem --------------------------------------------------------------------------

fn isGiftSpan(sp: *const md.Span) bool {
    return sp.flags.link and !sp.flags.spoiler and links.parseGift(sp.target()) != null;
}

pub fn hasGift(m: *const StoredMessage) bool {
    for (m.spans) |*sp| if (isGiftSpan(sp)) return true;
    return false;
}

/// Os cartões dos presentes da mensagem, um embaixo do outro (com o espaço `gap` antes de
/// cada um). Devolve a altura; sem `dl`, só mede.
pub fn block(ctx: *d.Ctx, dl: ?*c.ImDrawList, m: *const StoredMessage, x: f32, y_in: f32, avail: f32, alpha: f32, gap: f32) f32 {
    var y = y_in;
    var shown: usize = 0;
    var last: ?[]const u8 = null;
    for (m.spans) |*sp| {
        if (!isGiftSpan(sp)) continue;
        const code = links.parseGift(sp.target()).?;
        // O mesmo link partido em vários trechos (escape no texto): um cartão só.
        if (last) |l| if (std.mem.eql(u8, l, code)) continue;
        last = code;
        if (shown == max_cards) break;
        shown += 1;
        y += gap;
        if (dl) |l| card(ctx, l, m, code, x, y, @min(avail, card_w), alpha);
        y += card_h;
    }
    return y - y_in;
}

/// Uma caixinha de presente com a fita, no quadrado `r`.
fn caixa(dl: *c.ImDrawList, r: d.Rect, cor: d.Rgba, fita: d.Rgba) void {
    d.rect(dl, r, cor, 10);
    const tampa: d.Rect = .{ .x = r.x + r.w * 0.18, .y = r.y + r.h * 0.34, .w = r.w * 0.64, .h = r.h * 0.14 };
    const corpo: d.Rect = .{ .x = r.x + r.w * 0.24, .y = tampa.bottom(), .w = r.w * 0.52, .h = r.h * 0.34 };
    d.rect(dl, corpo, fita.alpha(0.35), 2);
    d.rect(dl, tampa, fita, 2);
    const mx = r.x + r.w / 2;
    d.rect(dl, .{ .x = mx - r.w * 0.05, .y = tampa.y, .w = r.w * 0.1, .h = corpo.bottom() - tampa.y }, fita, 1);
    // O laço em cima da tampa.
    d.line(dl, mx, tampa.y, mx - r.w * 0.14, tampa.y - r.h * 0.12, fita, 2);
    d.line(dl, mx, tampa.y, mx + r.w * 0.14, tampa.y - r.h * 0.12, fita, 2);
}

fn duracao(buf: []u8, p: core.Plano) []const u8 {
    const n = @max(p.quantos, 1);
    return switch (p.intervalo) {
        1 => i18n.plural(buf, n, "{d} mês", "{d} meses", "{d} month", "{d} months", .{n}),
        2 => i18n.plural(buf, n, "{d} ano", "{d} anos", "{d} year", "{d} years", .{n}),
        3 => i18n.plural(buf, n, "{d} dia", "{d} dias", "{d} day", "{d} days", .{n}),
        else => "",
    };
}

fn motivo(r: core.Resgate) []const u8 {
    return switch (r) {
        .ok => i18n.tr("Resgatado! Aproveite.", "Redeemed! Enjoy."),
        .ja_resgatado => i18n.tr("Este presente já foi resgatado.", "This gift has already been redeemed."),
        .ja_tem => i18n.tr("Você já tem o que este presente dá.", "You already own what this gift gives."),
        .proprio => i18n.tr("Quem deu o presente não pode resgatar.", "The person who gave the gift can't redeem it."),
        .pagamento => i18n.tr("Este presente pede uma forma de pagamento salva na conta.", "This gift needs a payment method saved on your account."),
        .assinatura => i18n.tr("Não dá com a assinatura que a conta já tem.", "It doesn't work with the subscription your account already has."),
        .invalido => i18n.tr("Presente inválido.", "Invalid gift."),
        .captcha => i18n.tr("O Discord pediu um captcha: resgate pelo app oficial.", "Discord asked for a captcha: redeem it in the official app."),
        .limite => i18n.tr("Muitas tentativas: espere um pouco.", "Too many tries: wait a little."),
        .sem_conexao => i18n.tr("Sem conexão: o presente não foi resgatado.", "No connection: the gift wasn't redeemed."),
        .falhou => i18n.tr("Não deu para resgatar.", "Couldn't redeem it."),
    };
}

fn card(ctx: *d.Ctx, dl: *c.ImDrawList, m: *const StoredMessage, code: []const u8, x: f32, y: f32, wd: f32, alpha: f32) void {
    const fam = ctx.ui;
    const s = pedir(ctx, code);
    const r: d.Rect = .{ .x = x, .y = y, .w = wd, .h = card_h };
    qa.mark(r, "gift:{s}", .{code});
    d.rect(dl, r, ctx.col(.elevated).mix(ctx.col(.rail), 0.35).alpha(alpha), 6);
    d.border(dl, r, ctx.col(.border).alpha(alpha), 6, 1);
    d.text(dl, fam.get(.bold), 10.5, x + 12, y + 8, ctx.col(.muted).alpha(alpha), i18n.tr("PRESENTE DO DISCORD", "DISCORD GIFT"));

    const ir: d.Rect = .{ .x = x + 12, .y = y + 30, .w = 50, .h = 50 };
    const ok = s.estado == .ok;
    caixa(dl, ir, (if (ok) ctx.col(.accent) else ctx.col(.faint)).alpha(0.85 * alpha), d.Rgba.white.alpha(alpha));

    const now = ctx.now_ms;
    const sit = core.situacao(&s.info, now);
    const meu = s.info.de != 0 and s.info.de == ctx.store.me;
    // O botão: só com o presente disponível, que não é nosso, e sem resposta ainda.
    const bf = fam.get(.semibold);
    const bh: f32 = 30;
    const pode = ok and sit == .disponivel and !meu and (s.resgate == null or s.resgate.? == .limite or s.resgate.? == .sem_conexao or s.resgate.? == .falhou);
    var rx = r.right() - 12;
    if (pode or s.resgatando) {
        const lbl = if (s.resgatando) i18n.tr("Resgatando…", "Redeeming…") else i18n.tr("Resgatar", "Redeem");
        const bw = d.width(bf, 13, lbl) + 28;
        const br: d.Rect = .{ .x = rx - bw, .y = y + 40, .w = bw, .h = bh };
        rx = br.x - 8;
        const hb = d.hit(ctx, @truncate(m.msg.id *% 37 +% std.hash.Wyhash.hash(0, code)), br);
        qa.mark(br, "gift-redeem:{s}", .{code});
        const fill = if (s.resgatando) ctx.col(.faint) else if (hb.hovered) ctx.col(.accent).mix(ctx.col(.text), 0.12) else ctx.col(.accent);
        d.rect(dl, br, fill.alpha(alpha), bh / 2);
        d.text(dl, bf, 13, br.x + 14, d.centerY(br, 13), ctx.col(.accent_text).alpha(alpha), lbl);
        if (hb.clicked and !s.resgatando) {
            s.resgatando = true;
            s.resgate = null;
            ctx.act(.{ .extras = .{ .resgatar = .{ .code = s.code, .channel = m.msg.channel } } });
        }
    }

    const tx = ir.right() + 12;
    const room = @max(rx - tx, 40);
    var tb: [200]u8 = undefined;
    switch (s.estado) {
        .carregando => d.text(dl, fam.get(.regular), 13, tx, y + 46, ctx.col(.muted).alpha(alpha), i18n.tr("carregando…", "loading…")),
        .invalido => d.text(dl, fam.get(.semibold), 13.5, tx, y + 46, ctx.col(.danger).alpha(alpha), i18n.tr("Presente inválido ou que já não existe", "Invalid gift, or one that no longer exists")),
        .falhou => d.text(dl, fam.get(.regular), 13, tx, y + 46, ctx.col(.muted).alpha(alpha), i18n.tr("não consegui carregar o presente", "couldn't load the gift")),
        .ok => {
            const nome = if (s.info.nome.len > 0) s.info.nome else i18n.tr("Presente", "Gift");
            var db: [48]u8 = undefined;
            const dur = duracao(&db, s.info.plano);
            const titulo = if (dur.len > 0) d.printClip(&tb, "{s} · {s}", .{ nome, dur }) else nome;
            _ = d.textClipped(dl, fam.get(.bold), 15, tx, y + 32, ctx.col(.text).alpha(alpha), titulo, room);
            // A segunda linha: o resultado do resgate, ou como está e de quem veio.
            var lb: [200]u8 = undefined;
            var cor = ctx.col(.muted);
            const linha = if (s.resgate) |rg| blk: {
                cor = if (rg == .ok) ctx.col(.online) else ctx.col(.danger);
                break :blk motivo(rg);
            } else if (meu)
                i18n.tr("O seu presente: mande o link para quem vai ganhar.", "Your gift: send the link to whoever gets it.")
            else switch (sit) {
                .resgatado => i18n.tr("Você já resgatou este presente.", "You already redeemed this gift."),
                .esgotado => i18n.tr("Este presente já foi resgatado.", "This gift has already been redeemed."),
                .expirado => i18n.tr("Este presente venceu.", "This gift has expired."),
                .disponivel => linhaDisponivel(&lb, &s.info, now),
            };
            if (s.resgate == null and sit != .disponivel and !meu) cor = ctx.col(.faint);
            _ = d.textClipped(dl, fam.get(.regular), 12.5, tx, y + 56, cor.alpha(alpha), linha, room);
            if (s.info.flags & core.flag_pagamento != 0 and sit == .disponivel and s.resgate == null and !meu)
                _ = d.textClipped(dl, fam.get(.regular), 11.5, tx, y + 74, ctx.col(.faint).alpha(alpha), i18n.tr("Pede uma forma de pagamento salva na conta.", "Needs a payment method saved on the account."), room);
        },
    }
}

/// "de Bia · vence em 3 dias".
fn linhaDisponivel(buf: []u8, p: *const core.Presente, now: i64) []const u8 {
    var vb: [64]u8 = undefined;
    const vence: []const u8 = if (p.expira_ms == 0) "" else blk: {
        const dias: u64 = @intCast(@divFloor(p.expira_ms - now + 86_399_999, 86_400_000));
        break :blk if (dias <= 1) i18n.tr("vence hoje", "expires today") else i18n.plural(&vb, dias, "vence em {d} dia", "vence em {d} dias", "expires in {d} day", "expires in {d} days", .{dias});
    };
    if (p.de_nome.len > 0 and vence.len > 0) return i18n.fmt(buf, "de {s} · {s}", "from {s} · {s}", .{ d.utf8Prefix(p.de_nome, 40), vence });
    if (p.de_nome.len > 0) return i18n.fmt(buf, "de {s}", "from {s}", .{d.utf8Prefix(p.de_nome, 40)});
    if (vence.len > 0) return vence;
    return i18n.tr("Pronto para resgatar.", "Ready to redeem.");
}
