//! Reações com emoji na call (core/efeitos_voz.zig): a fileira de emojis rápidos que
//! abre pelo botão do rostinho na barra da call, e cada reação que chega subindo em cima
//! do quadro de quem mandou (ui/call_grid.zig) e ao lado do nome dele embaixo do canal
//! de voz (ui/comp_channels.zig). Só anda enquanto há uma viva (uns 2,4 s); sem nenhuma,
//! nada aqui pede quadro. Com "Reduzir movimento", não aparecem.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const popup = @import("popup.zig");
const pick = @import("emoji_picker.zig");
const emoji_img = @import("emoji_img.zig");
const sons = @import("../core/sons_discord.zig");
const efeitos = @import("../core/efeitos_voz.zig");
const ve = @import("../core/voz_eventos.zig");
const types = @import("../core/types.zig");
const Id = types.Id;

/// Ids de `d.hit` (grep 0x5A1C).
const id_row: usize = 0x5A1C00;

pub fn abrir(ctx: *d.Ctx, x: f32, y: f32) void {
    ctx.st.popup = .{ .efeitos_voz = .{ .x = x, .y = y } };
}

/// Abre encostado no botão `alvo` (a barra da call).
pub fn abrirEm(ctx: *d.Ctx, alvo: d.Rect) void {
    popup.abrirEm(ctx, .{ .efeitos_voz = .{ .x = alvo.x + alvo.w / 2 - 170, .y = alvo.y - 70 } }, alvo);
}

/// Pode mandar agora? (Na call, sem estar mutado ou ensurdecido pelo servidor, nem na
/// plateia: o Discord recusa os três, como na mesa de sons.)
pub fn pode(ctx: *const d.Ctx) bool {
    const conectado = ctx.st.voice != null and ctx.st.voice_status == .connected;
    var f = ctx.store.voiceFlags(ctx.store.me);
    if (ctx.st.deafened) f.self_deaf = true;
    return sons.bloqueio(conectado, f) == .nenhum;
}

pub fn draw(ctx: *d.Ctx, x: f32, y: f32) void {
    const n = efeitos.rapidos.len;
    const cell: f32 = 40;
    const r = popup.lugar(ctx, x, y, cell * @as(f32, @floatFromInt(n)) + 16, cell + 16, .{});
    const dl = popup.beginWindow("##efeitos-voz", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    qa.mark(r, "voice-effects", .{});
    @import("moldura.zig").caixaRaio(ctx, dl, r, if (ctx.th.radius < 1) 0 else r.h / 2);
    const ok = pode(ctx);
    for (efeitos.rapidos, 0..) |e, i| {
        const cr: d.Rect = .{ .x = r.x + 8 + @as(f32, @floatFromInt(i)) * cell, .y = r.y + 8, .w = cell, .h = cell };
        const hb = d.hit(ctx, id_row + i, cr);
        qa.mark(cr, "voice-effect:{d}", .{i});
        const k = anim.to(anim.id("ve-efeito", i), if (hb.hovered and ok) 1 else 0, 24);
        if (k > 0.01) d.circle(dl, cr.x + cell / 2, cr.y + cell / 2, cell / 2 - 1, ctx.col(.hover).alpha(k));
        const g = pick.drawable(e);
        _ = pick.drawCentered(dl, ctx.ui.get(.regular), g.slice(), 22 + 3 * k, cr, d.Rgba.white.alpha(if (ok) 1 else 0.4));
        if (hb.clicked) {
            if (!ok) return ctx.st.showToast(ctx.now_ms, true, "o Discord só aceita reações de quem pode falar na call", "Discord only accepts reactions from people who can speak in the call", .{});
            const ch = ctx.st.voice orelse return;
            ctx.act(.{ .voz_eventos = .{ .efeito = .{ .req = ve.novoReq(), .channel = ch, .emoji = types.Reaction.init(e) } } });
        }
    }
}

/// Desenha uma reação viva: o emoji subindo `altura` px a partir de (cx, base).
fn uma(ctx: *d.Ctx, dl: *c.ImDrawList, x: efeitos.Recente, cx: f32, base: f32, altura: f32, size: f32) void {
    const t = efeitos.fracao(x.at_ms, ctx.now_ms);
    const p = efeitos.pose(t);
    if (p.alpha <= 0.01) return;
    const s = size * p.escala;
    const cy = base - p.subida * altura;
    const box: d.Rect = .{ .x = cx - s / 2, .y = cy - s / 2, .w = s, .h = s };
    if (x.emoji.custom != 0) {
        emoji_img.draw(ctx, dl, x.emoji.custom, x.emoji.animated, box, p.alpha, false, true);
    } else {
        const g = pick.drawable(x.emoji.text());
        _ = pick.drawCentered(dl, ctx.ui.get(.regular), g.slice(), s, box, d.Rgba.white.alpha(p.alpha));
    }
}

/// Pede o próximo quadro: as reações vivas andam a uns 60 por segundo (e só elas).
fn proximo(ctx: *d.Ctx) void {
    anim.at(ctx.now_ms + 16);
}

/// Em cima do quadro de alguém na tela da call: sobem do meio para o alto do quadro,
/// lado a lado quando chegam várias juntas.
pub fn sobreQuadro(ctx: *d.Ctx, dl: *c.ImDrawList, uid: Id, r: d.Rect) void {
    if (!anim.on(.voz) or !ctx.store.ve.efeitos.vivo(ctx.now_ms)) return;
    var buf: [6]efeitos.Recente = undefined;
    const vivas = ctx.store.ve.efeitos.de(uid, ctx.now_ms, &buf);
    if (vivas.len == 0) return;
    const size = std.math.clamp(r.h * 0.22, 24, 56);
    for (vivas, 0..) |x, i| {
        const off = (@as(f32, @floatFromInt(i)) - @as(f32, @floatFromInt(vivas.len - 1)) / 2) * size * 0.8;
        uma(ctx, dl, x, r.x + r.w / 2 + off, r.y + r.h * 0.55, r.h * 0.45, size);
        qa.mark(r, "grid-effect:{d}", .{uid});
    }
    proximo(ctx);
}

/// Ao lado do nome de alguém embaixo do canal de voz: um emoji pequeno subindo um pouco.
pub fn aoLado(ctx: *d.Ctx, dl: *c.ImDrawList, uid: Id, x: f32, cy: f32) void {
    if (!anim.on(.voz) or !ctx.store.ve.efeitos.vivo(ctx.now_ms)) return;
    var buf: [3]efeitos.Recente = undefined;
    const vivas = ctx.store.ve.efeitos.de(uid, ctx.now_ms, &buf);
    if (vivas.len == 0) return;
    for (vivas, 0..) |v, i| uma(ctx, dl, v, x + 10 + @as(f32, @floatFromInt(i)) * 18, cy + 4, 10, 16);
    qa.mark(.{ .x = x, .y = cy - 10, .w = 20, .h = 20 }, "row-effect:{d}", .{uid});
    proximo(ctx);
}

/// O rótulo da fileira (a dica do botão).
pub fn dica() []const u8 {
    return i18n.tr("Reagir na call", "React in the call");
}
