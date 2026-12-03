//! O status de um canal de voz (docs.discord.food: PUT /channels/{id}/voice-status e o
//! VOICE_CHANNEL_STATUS_UPDATE): a frase embaixo do nome na lista de canais
//! (ui/palco.zig `extras`), e o diálogo que muda ou tira, pelo menu do canal ou pela
//! tela da call. Só aparece para quem pode (SET_VOICE_CHANNEL_STATUS e, fora da call,
//! também gerenciar canais).
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const popup = @import("popup.zig");
const state = @import("state.zig");
const palco_ui = @import("palco.zig");
const types = @import("../core/types.zig");
const ve = @import("../core/voz_eventos.zig");
const Id = types.Id;

const ca = std.heap.c_allocator;

/// Ids de `d.hit` (grep 0x5A1D).
const id_dlg: usize = 0x5A1D00;
/// A entrada no menu do canal (ui/popup.zig): longe dos ids que os outros usam.
pub const id_menu: u8 = 144;

/// Dá para mudar o status deste canal?
pub fn pode(ctx: *const d.Ctx, ch: Id) bool {
    const cs = ctx.store.channel(ch) orelse return false;
    if (cs.info.kind != .voice or cs.info.guild == 0 or cs.info.stage) return false;
    const na_call = ctx.st.voice != null and ctx.st.voice.? == ch;
    return ve.podeStatus(palco_ui.perms(ctx, cs), na_call);
}

var buf: [ve.max_status * 4 + 1]u8 = @splat(0);
var req: u32 = 0;
var falha: ?palco_ui.Falha = null;

pub fn abrir(ctx: *d.Ctx, ch: Id) void {
    @memset(&buf, 0);
    const atual = d.utf8Prefix(ctx.store.ve.statusDe(ch), buf.len - 1);
    @memcpy(buf[0..atual.len], atual);
    req = 0;
    falha = null;
    ctx.st.popup = .{ .status_voz = .{ .channel = ch } };
}

pub fn feito(st: *state.State, f: ve.Feito) bool {
    if (f.req == 0 or f.req != req) return false;
    req = 0;
    if (!f.ok) {
        falha = palco_ui.Falha.de(f);
        return true;
    }
    if (st.popup == .status_voz) st.popup = .none;
    return true;
}

/// O "Limpar" fica no rodapé, à esquerda dos botões (centrado na faixa).
const moldura_rodape_y = (@import("moldura.zig").rodape_h + 28) / 2;

pub fn draw(ctx: *d.Ctx, ch: Id) void {
    const cs = ctx.store.channel(ch) orelse return popup.close(ctx);
    if (!pode(ctx, ch)) return popup.close(ctx);
    const r = forum.dialogRect(ctx, 460, 236);
    const dl = popup.beginWindow("##status-voz", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "voice-status-dialog", .{});
    var sb: [200]u8 = undefined;
    var y = palco_ui.titulo(ctx, dl, r, .sons, i18n.tr("Status do canal de voz", "Voice Channel Status"), i18n.fmt(&sb, "Aparece embaixo de {s} para todo mundo.", "Shows under {s} for everyone.", .{d.utf8Prefix(cs.info.name, 60)}));
    const x = r.x + 20;
    const iw = r.w - 40;
    const ir: d.Rect = .{ .x = x, .y = y, .w = iw, .h = 38 };
    qa.mark(ir, "voice-status-input", .{});
    if (popup.appearing) c.ImGui_SetKeyboardFocusHere();
    const enter = forum.textInput(ctx, dl, ir, "##status-voz", i18n.trZ("O que está rolando aqui?", "What's going on here?").ptr, &buf, c.ImGuiInputTextFlags_EnterReturnsTrue);
    y = ir.bottom() + 8;
    if (falha) |*f| y += palco_ui.falhaLinha(ctx, dl, x, y, iw, f) + 4;
    const texto = ve.statusLimpo(std.mem.sliceTo(&buf, 0));
    const ok = if (req != 0) i18n.tr("Salvando…", "Saving…") else i18n.tr("Salvar", "Save");
    const valido = req == 0 and texto.len > 0;
    switch (palco_ui.rodape(ctx, dl, r, id_dlg + 1, ok, .primario, valido, i18n.tr("Cancelar", "Cancel"))) {
        1 => enviar(ctx, ch, texto),
        2 => return popup.close(ctx),
        else => if (enter and valido) enviar(ctx, ch, texto),
    }
    // Limpar: só quando já tem um (no rodapé, à esquerda).
    if (ctx.store.ve.statusDe(ch).len > 0) {
        const lbl = i18n.tr("Limpar", "Clear");
        const lr: d.Rect = .{ .x = x, .y = r.bottom() - moldura_rodape_y, .w = inbox.buttonWidth(ctx, lbl), .h = 28 };
        qa.mark(lr, "voice-status-clear", .{});
        if (inbox.button(ctx, dl, id_dlg + 5, lr, lbl, true) and req == 0) enviar(ctx, ch, "");
    }
}

fn enviar(ctx: *d.Ctx, ch: Id, texto: []const u8) void {
    const owned: []const u8 = if (texto.len > 0) (ca.dupe(u8, texto) catch return) else "";
    falha = null;
    req = ve.novoReq();
    ctx.act(.{ .voz_eventos = .{ .status = .{ .req = req, .channel = ch, .texto = owned } } });
}
