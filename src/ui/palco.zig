//! Canais de palco na interface (core/palco.zig): o ícone e o tema ao vivo na lista de
//! canais, o diálogo de começar o palco (com o tema e o aviso para todos), mudar o tema
//! e encerrar, e os botões da barra da call (pedir para falar, baixar a mão, aceitar o
//! convite, voltar para a plateia, subir). A grade "Falando" / "Plateia" fica em
//! ui/call_grid.zig, que usa daqui quem fala; o que um moderador faz com cada pessoa,
//! no menu dela (ui/popup.zig).
//!
//! Também os ícones e o pedaço de diálogo que as telas de voz e eventos dividem
//! (ui/sons_discord.zig, ui/efeitos_voz.zig, ui/status_voz.zig, ui/eventos.zig).
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const popup = @import("popup.zig");
const state = @import("state.zig");
const types = @import("../core/types.zig");
const palco = @import("../core/palco.zig");
const ve = @import("../core/voz_eventos.zig");
const eventos = @import("../core/eventos.zig");
const servidor = @import("../core/servidor.zig");
const ChannelState = @import("../core/store.zig").ChannelState;
const Id = types.Id;

const ca = std.heap.c_allocator;
const pi = std.math.pi;

/// Ids de `d.hit` desta tela (grep 0x5A1A: longe dos das outras).
const id_dlg: usize = 0x5A1A00;
pub const id_barra: usize = 0x5A1A40;

// --- Ícones ------------------------------------------------------------------------------

fn arc(dl: *c.ImDrawList, cx: f32, cy: f32, r: f32, a0: f32, a1: f32, col: u32, th: f32) void {
    c.ImDrawList_PathClear(dl);
    c.ImDrawList_PathArcTo(dl, d.v(cx, cy), r, a0, a1, 0);
    c.ImDrawList_PathStroke(dl, col, th, 0);
}

/// O palco: uma pessoa com as ondas de quem transmite dos dois lados.
pub fn icone(dl: *c.ImDrawList, cx: f32, cy: f32, col: u32) void {
    c.ImDrawList_AddCircleFilled(dl, d.v(cx, cy - 2), 2.6, col, 12);
    c.ImDrawList_AddRectFilledEx(dl, d.v(cx - 1.4, cy + 0.5), d.v(cx + 1.4, cy + 7.5), col, 1, 0);
    arc(dl, cx, cy - 2, 5.5, pi * 0.72, pi * 1.28, col, 1.6);
    arc(dl, cx, cy - 2, 5.5, -pi * 0.28, pi * 0.28, col, 1.6);
    arc(dl, cx, cy - 2, 8.8, pi * 0.75, pi * 1.25, col, 1.6);
    arc(dl, cx, cy - 2, 8.8, -pi * 0.25, pi * 0.25, col, 1.6);
}

/// Calendário (os eventos marcados).
pub fn calendario(dl: *c.ImDrawList, cx: f32, cy: f32, col: u32) void {
    c.ImDrawList_AddRectEx(dl, d.v(cx - 7.5, cy - 6), d.v(cx + 7.5, cy + 7.5), col, 2, 1.6, 0);
    c.ImDrawList_AddRectFilledEx(dl, d.v(cx - 7.5, cy - 6), d.v(cx + 7.5, cy - 2.5), col, 2, 0);
    c.ImDrawList_AddLineEx(dl, d.v(cx - 3.5, cy - 8.5), d.v(cx - 3.5, cy - 4.5), col, 1.6, 0);
    c.ImDrawList_AddLineEx(dl, d.v(cx + 3.5, cy - 8.5), d.v(cx + 3.5, cy - 4.5), col, 1.6, 0);
    for (0..3) |i| {
        const x = cx - 4 + @as(f32, @floatFromInt(i)) * 4;
        c.ImDrawList_AddCircleFilled(dl, d.v(x, cy + 2.5), 1.1, col, 6);
    }
}

/// Uma forma de onda (a mesa de sons do Discord).
pub fn onda(dl: *c.ImDrawList, cx: f32, cy: f32, col: u32) void {
    const hs = [_]f32{ 3, 7, 10, 6, 3.5 };
    for (hs, 0..) |h, i| {
        const x = cx - 6 + @as(f32, @floatFromInt(i)) * 3;
        c.ImDrawList_AddLineEx(dl, d.v(x, cy - h / 2 - 1), d.v(x, cy + h / 2 + 1), col, 1.9, 0);
    }
}

/// Um rostinho (as reações na call).
pub fn rosto(dl: *c.ImDrawList, cx: f32, cy: f32, col: u32) void {
    c.ImDrawList_AddCircleEx(dl, d.v(cx, cy), 7.5, col, 20, 1.6, 0);
    c.ImDrawList_AddCircleFilled(dl, d.v(cx - 2.6, cy - 2), 1.2, col, 6);
    c.ImDrawList_AddCircleFilled(dl, d.v(cx + 2.6, cy - 2), 1.2, col, 6);
    arc(dl, cx, cy + 0.5, 3.8, pi * 0.15, pi * 0.85, col, 1.5);
}

// --- O pedaço de diálogo dividido --------------------------------------------------------

/// O título e, embaixo, a explicação (quebrada). Devolve onde o conteúdo começa.
pub fn titulo(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, t: []const u8, sub: []const u8) f32 {
    _ = d.textClipped(dl, ctx.ui.get(.bold), 18, r.x + 20, r.y + 18, ctx.col(.text), t, r.w - 40);
    if (sub.len == 0) return r.y + 54;
    const h = inbox.wrapText(dl, ctx.ui.get(.regular), 13.5, r.x + 20, r.y + 48, r.w - 40, sub, 3, ctx.col(.muted));
    return r.y + 58 + h;
}

/// O rótulo de um campo, em cima dele.
pub fn rotulo(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, t: []const u8) f32 {
    var ub: [96]u8 = undefined;
    d.text(dl, ctx.ui.get(.semibold), 11.5, x, y, ctx.col(.faint), d.upper(&ub, t));
    return y + 20;
}

pub const Botao = enum { primario, perigo };

/// Cancelar e o botão principal no pé do diálogo. 1 = principal, 2 = cancelar.
pub fn rodape(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, base_id: usize, principal: []const u8, tipo: Botao, on: bool, cancelar: []const u8) u8 {
    const bw = @max(d.width(ctx.ui.get(.semibold), 13.5, principal) + 32, 96);
    const br: d.Rect = .{ .x = r.right() - 20 - bw, .y = r.bottom() - 52, .w = bw, .h = 34 };
    qa.mark(br, "ve-dlg-ok", .{});
    const clicked = switch (tipo) {
        .primario => forum.primary(ctx, dl, ctx.ui, base_id, br, principal, on),
        .perigo => blk: {
            const hb = d.hit(ctx, base_id, br);
            const col = if (on) ctx.col(.danger) else ctx.col(.hover);
            d.rect(dl, br, if (hb.hovered and on) col.mix(d.Rgba.black, 0.12) else col, @max(ctx.th.radius, 2));
            const f = ctx.ui.get(.semibold);
            d.text(dl, f, 13.5, br.x + (br.w - d.width(f, 13.5, principal)) / 2, d.centerY(br, 13.5), if (on) d.Rgba.white else ctx.col(.faint), principal);
            break :blk on and hb.clicked;
        },
    };
    if (clicked) return 1;
    const cw = inbox.buttonWidth(ctx, cancelar);
    const cr: d.Rect = .{ .x = br.x - cw - 10, .y = br.y + 3, .w = cw, .h = 28 };
    qa.mark(cr, "ve-dlg-cancelar", .{});
    if (inbox.button(ctx, dl, base_id + 1, cr, cancelar, false)) return 2;
    return 0;
}

/// Por que o Discord recusou: o que ele escreveu, ou o motivo pelo código.
pub const Falha = struct {
    buf: [200]u8 = undefined,
    len: u8 = 0,

    pub fn de(f: ve.Feito) Falha {
        var x: Falha = .{};
        const m = f.motivo.texto();
        const e = servidor.erro(f.status, f.code);
        const s = if (m.len > 0) m else i18n.tr(e.pt, e.en);
        const t = d.utf8Prefix(s, x.buf.len);
        @memcpy(x.buf[0..t.len], t);
        x.len = @intCast(t.len);
        return x;
    }

    pub fn texto(x: *const Falha) []const u8 {
        return x.buf[0..x.len];
    }
};

/// A linha vermelha do motivo, quebrada. Devolve a altura.
pub fn falhaLinha(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, w: f32, f: *const Falha) f32 {
    return inbox.wrapText(dl, ctx.ui.get(.regular), 12.5, x, y, w, f.texto(), 3, ctx.col(.danger));
}

// --- No palco ------------------------------------------------------------------------------

/// O canal é um palco?
pub fn ehPalco(ctx: *const d.Ctx, ch: Id) bool {
    const cs = ctx.store.channel(ch) orelse return false;
    return cs.info.stage;
}

/// As nossas permissões no canal.
pub fn perms(ctx: *const d.Ctx, cs: *const ChannelState) u64 {
    return ctx.store.channelPermissions(&cs.info);
}

/// O palco em que estamos agora (null: fora de um, ou ainda conectando).
pub fn meuPalco(ctx: *const d.Ctx) ?*ChannelState {
    const vc = ctx.st.voice orelse return null;
    const cs = ctx.store.channel(vc) orelse return null;
    return if (cs.info.stage) cs else null;
}

fn mudar(ctx: *d.Ctx, cs: *const ChannelState, m: palco.Mudanca) void {
    ctx.act(.{ .voz_eventos = .{ .palco_eu = .{ .req = ve.novoReq(), .guild = cs.info.guild, .channel = cs.info.id, .mudanca = m } } });
}

/// Um botão da barra da call, com o rótulo e o que ele faz.
pub const Acao = struct { pt: []const u8, en: []const u8, mark: []const u8, perigo: bool = false, destaque: bool = false, m: ?palco.Mudanca = null, dialogo: bool = false };

/// Os botões do palco na barra da call, conforme o nosso lugar e as permissões.
pub fn acoes(ctx: *const d.Ctx, cs: *const ChannelState, out: *[4]Acao) []Acao {
    var n: usize = 0;
    const p = perms(ctx, cs);
    // Antes de o Discord confirmar que entramos (o nosso VOICE_STATE_UPDATE), não se sabe o
    // lugar: só o do moderador aparece.
    const dentro = std.mem.indexOfScalar(Id, cs.voice_members.items, ctx.store.me) != null;
    const meu: palco.Meu = if (dentro) palco.meu(ctx.store.voiceFlags(ctx.store.me), p) else .{};
    if (meu.aceitar) {
        out[n] = .{ .pt = "Aceitar convite para falar", .en = "Accept invite to speak", .mark = "stage-accept", .destaque = true, .m = .subir };
        n += 1;
    }
    if (meu.recusar) {
        out[n] = .{ .pt = "Recusar", .en = "Decline", .mark = "stage-decline", .m = .descer };
        n += 1;
    }
    if (meu.levantar) {
        out[n] = .{ .pt = "Pedir para falar", .en = "Request to Speak", .mark = "stage-hand", .destaque = true, .m = .levantar };
        n += 1;
    }
    if (meu.baixar) {
        out[n] = .{ .pt = "Baixar a mão", .en = "Lower Hand", .mark = "stage-lower", .m = .baixar };
        n += 1;
    }
    if (meu.subir and n < out.len) {
        out[n] = .{ .pt = "Falar", .en = "Speak", .mark = "stage-speak", .m = .subir };
        n += 1;
    }
    if (meu.descer and !meu.recusar and n < out.len) {
        out[n] = .{ .pt = "Ir para a plateia", .en = "Move to Audience", .mark = "stage-audience", .m = .descer };
        n += 1;
    }
    if (palco.moderador(p) and n < out.len) {
        const vivo = ctx.store.ve.palcoDe(cs.info.id) != null;
        out[n] = if (vivo)
            .{ .pt = "Palco ao vivo…", .en = "Live Stage…", .mark = "stage-manage", .dialogo = true }
        else
            .{ .pt = "Começar palco…", .en = "Start Stage…", .mark = "stage-start", .destaque = true, .dialogo = true };
        n += 1;
    }
    return out[0..n];
}

/// O clique num botão de `acoes`.
pub fn clicou(ctx: *d.Ctx, cs: *const ChannelState, a: Acao) void {
    if (a.dialogo) return abrir(ctx, cs.info.id);
    if (a.m) |m| mudar(ctx, cs, m);
}

// --- A lista de canais ---------------------------------------------------------------------

/// As linhas a mais embaixo de um canal de voz: "AO VIVO" com o tema do palco (ou o nome
/// do evento acontecendo nele) e o status do canal.
pub const Extras = struct {
    vivo: bool = false,
    tema: []const u8 = "",
    status: []const u8 = "",

    pub fn linhas(e: Extras) u8 {
        return @as(u8, @intFromBool(e.vivo or e.tema.len > 0)) + @intFromBool(e.status.len > 0);
    }
};

pub fn extras(ctx: *const d.Ctx, ch: *const types.Channel) Extras {
    if (ch.kind != .voice or ch.guild == 0) return .{};
    var x: Extras = .{ .status = ctx.store.ve.statusDe(ch.id) };
    if (ctx.store.ve.palcoDe(ch.id)) |p| {
        x.vivo = true;
        x.tema = p.tema;
    } else for (ctx.store.ve.eventos.items) |*e| if (e.channel == ch.id and e.status == .ativo) {
        x.vivo = true;
        x.tema = e.nome;
        break;
    };
    return x;
}

/// Altura de cada linha a mais.
pub fn alturaLinha(tree: bool) f32 {
    return if (tree) 16 else 18;
}

/// Desenha as linhas a mais a partir de `y` (o x do nome) e devolve o y depois delas.
pub fn desenharExtras(ctx: *d.Ctx, dl: *c.ImDrawList, e: Extras, x: f32, y_in: f32, w: f32, tree: bool, ch: Id) f32 {
    var y = y_in;
    const lh = alturaLinha(tree);
    const fs: f32 = if (tree) ctx.th.font_size - 3 else 12;
    if (e.vivo or e.tema.len > 0) {
        var lx = x;
        if (e.vivo) {
            const lt = i18n.tr("AO VIVO", "LIVE");
            const lf = ctx.ui.get(.bold);
            const pw = d.width(lf, 9.5, lt) + 8;
            const pr: d.Rect = .{ .x = lx, .y = y + (lh - 14) / 2, .w = pw, .h = 14 };
            d.rect(dl, pr, ctx.col(.danger), 3);
            d.text(dl, lf, 9.5, pr.x + 4, d.centerY(pr, 9.5), d.Rgba.white, lt);
            qa.mark(pr, "channel-live:{d}", .{ch});
            lx += pw + 5;
        }
        if (e.tema.len > 0) {
            const tw = d.textClipped(dl, ctx.ui.get(.medium), fs, lx, y + (lh - fs) / 2 - 1, ctx.col(.muted), e.tema, @max(x + w - lx, 0));
            qa.mark(.{ .x = lx, .y = y, .w = tw, .h = lh }, "stage-topic:{d}", .{ch});
        }
        y += lh;
    }
    if (e.status.len > 0) {
        const tw = d.textClipped(dl, ctx.ui.get(.regular), fs, x, y + (lh - fs) / 2 - 1, ctx.col(.faint), e.status, w);
        qa.mark(.{ .x = x, .y = y, .w = tw, .h = lh }, "voice-status:{d}", .{ch});
        y += lh;
    }
    return y;
}

// --- O diálogo de começar / gerenciar ------------------------------------------------------

var tema_buf: [palco.max_tema * 4 + 1]u8 = @splat(0);
var avisar = false;
var req: u32 = 0;
var falha: ?Falha = null;
var aberto_em: Id = 0;

pub fn abrir(ctx: *d.Ctx, channel: Id) void {
    @memset(&tema_buf, 0);
    if (ctx.store.ve.palcoDe(channel)) |p| {
        const t = d.utf8Prefix(p.tema, tema_buf.len - 1);
        @memcpy(tema_buf[0..t.len], t);
    }
    avisar = false;
    req = 0;
    falha = null;
    aberto_em = channel;
    ctx.st.popup = .{ .palco = .{ .channel = channel } };
}

/// A resposta do pedido do diálogo: fecha (deu certo) ou mostra o porquê.
pub fn feito(st: *state.State, f: ve.Feito) bool {
    if (f.req == 0 or f.req != req) return false;
    req = 0;
    if (!f.ok) {
        falha = Falha.de(f);
        return true;
    }
    if (st.popup == .palco) st.popup = .none;
    return true;
}

pub fn draw(ctx: *d.Ctx, channel: Id) void {
    const cs = ctx.store.channel(channel) orelse return popup.close(ctx);
    if (!cs.info.stage) return popup.close(ctx);
    const p = perms(ctx, cs);
    if (!palco.moderador(p)) return popup.close(ctx);
    const vivo = ctx.store.ve.palcoDe(channel);
    const pode_avisar = vivo == null and palco.podeAvisarTodos(p);
    const r = forum.dialogRect(ctx, 460, if (pode_avisar) 300 else 256);
    const dl = popup.beginWindow("##palco", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "stage-dialog", .{});
    var sb: [200]u8 = undefined;
    var y = titulo(ctx, dl, r, if (vivo != null) i18n.tr("Palco ao vivo", "Live Stage") else i18n.tr("Começar palco", "Start Stage"), i18n.fmt(&sb, "em {s}", "in {s}", .{d.utf8Prefix(cs.info.name, 60)}));
    const x = r.x + 20;
    const iw = r.w - 40;
    y = rotulo(ctx, dl, x, y, i18n.tr("Tema do palco", "Stage topic"));
    const ir: d.Rect = .{ .x = x, .y = y, .w = iw, .h = 38 };
    qa.mark(ir, "stage-topic-input", .{});
    if (popup.appearing) c.ImGui_SetKeyboardFocusHere();
    const enter = forum.textInput(ctx, dl, ir, "##palco-tema", i18n.trZ("Sobre o que é o palco?", "What's the stage about?").ptr, &tema_buf, c.ImGuiInputTextFlags_EnterReturnsTrue);
    y = ir.bottom() + 10;
    const tema = palco.temaLimpo(std.mem.sliceTo(&tema_buf, 0));
    if (pode_avisar) {
        const tr: d.Rect = .{ .x = x, .y = y, .w = iw, .h = 30 };
        const hb = d.hit(ctx, id_dlg + 5, tr);
        qa.mark(tr, "stage-notify", .{});
        if (hb.clicked) avisar = !avisar;
        const box: d.Rect = .{ .x = x, .y = y + 6, .w = 18, .h = 18 };
        d.rect(dl, box, if (avisar) ctx.col(.accent) else ctx.col(.rail), 4);
        d.border(dl, box, if (avisar) ctx.col(.accent) else ctx.col(.border), 4, 1);
        if (avisar) {
            d.line(dl, box.x + 4, box.y + 9, box.x + 8, box.y + 13, ctx.col(.accent_text), 2);
            d.line(dl, box.x + 8, box.y + 13, box.x + 14, box.y + 5, ctx.col(.accent_text), 2);
        }
        _ = d.textClipped(dl, ctx.ui.get(.medium), 13.5, x + 28, d.centerY(tr, 13.5), ctx.col(.text), i18n.tr("Avisar todo mundo (@everyone) que começou", "Notify everyone (@everyone) that it started"), iw - 28);
        y += 38;
    }
    if (falha) |*f| y += falhaLinha(ctx, dl, x, y, iw, f) + 4;
    const valido = tema.len > 0 and req == 0;
    if (vivo != null) {
        // Encerrar fica à esquerda, longe do salvar.
        const lbl = i18n.tr("Encerrar palco", "End Stage");
        const ew = inbox.buttonWidth(ctx, lbl);
        const er: d.Rect = .{ .x = x, .y = r.bottom() - 49, .w = ew, .h = 28 };
        qa.mark(er, "stage-end", .{});
        if (inbox.button(ctx, dl, id_dlg + 6, er, lbl, true) and req == 0) {
            falha = null;
            req = ve.novoReq();
            ctx.act(.{ .voz_eventos = .{ .palco_encerrar = .{ .req = req, .channel = channel } } });
        }
    }
    const ok_lbl = if (req != 0) i18n.tr("Enviando…", "Sending…") else if (vivo != null) i18n.tr("Salvar tema", "Save Topic") else i18n.tr("Começar", "Start");
    switch (rodape(ctx, dl, r, id_dlg + 1, ok_lbl, .primario, valido, i18n.tr("Cancelar", "Cancel"))) {
        1 => enviar(ctx, channel, tema, vivo != null),
        2 => return popup.close(ctx),
        else => if (enter and valido) enviar(ctx, channel, tema, vivo != null),
    }
}

fn enviar(ctx: *d.Ctx, channel: Id, tema: []const u8, vivo: bool) void {
    const owned = ca.dupe(u8, tema) catch return;
    falha = null;
    req = ve.novoReq();
    if (vivo) {
        ctx.act(.{ .voz_eventos = .{ .palco_tema = .{ .req = req, .channel = channel, .tema = owned } } });
    } else ctx.act(.{ .voz_eventos = .{ .palco_iniciar = .{ .req = req, .channel = channel, .tema = owned, .avisar = avisar } } });
}
