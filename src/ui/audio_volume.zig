//! O alto-falante (mudo) e a barra de volume dos áudios na conversa (o cartão de
//! arquivo de áudio e a mensagem de voz), um só para todos os cartões.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const types = @import("../core/types.zig");
const S = @import("settings_state.zig");
const player = @import("audio_player.zig");

/// O volume antes do mudo (o alto-falante volta para ele) e a barra sendo arrastada.
var antes_do_mudo: u8 = 100;
var arrastando: usize = 0;

fn mudar(ctx: *d.Ctx, novo: u8, grava: bool) void {
    ctx.st.settings.audio_volume = novo;
    player.mudarVolume(novo);
    if (grava) ctx.act(.{ .set_setting = .{ .index = S.fieldIndex("audio_volume"), .value = novo } });
}

/// Desenha o alto-falante e a barra à direita de `right` (o fim útil do cartão),
/// centrados em `cy`; `barra` é o comprimento da barra. Devolve onde o bloco começa.
pub fn barra(ctx: *d.Ctx, dl: *c.ImDrawList, right: f32, cy: f32, larg: f32, ids: usize, msg_id: types.Id, alpha: f32) f32 {
    const vol = ctx.st.settings.audio_volume;
    const vt: d.Rect = .{ .x = right - larg, .y = cy - 2, .w = larg, .h = 4 };
    const mr: d.Rect = .{ .x = vt.x - 28, .y = cy - 10, .w = 20, .h = 20 };
    const mh = d.hit(ctx, ids ^ 0xA0D1_0006, mr);
    qa.mark(mr, "audio-mute:{d}", .{msg_id});
    d.tip(ctx, mr, if (vol == 0) i18n.tr("Ativar som", "Unmute") else i18n.tr("Silenciar", "Mute"), mh.hovered);
    if (mh.clicked) {
        if (vol > 0) antes_do_mudo = vol;
        mudar(ctx, if (vol > 0) 0 else @max(antes_do_mudo, 1), true);
    }
    const alvo_r: d.Rect = .{ .x = vt.x - 6, .y = cy - 9, .w = larg + 12, .h = 18 };
    const vh = d.hit(ctx, ids ^ 0xA0D1_0007, alvo_r);
    qa.mark(alvo_r, "audio-vol:{d}", .{msg_id});
    if (vh.held) {
        arrastando = ids;
        mudar(ctx, @intFromFloat(@round(std.math.clamp((ctx.mouse.x - vt.x) / vt.w, 0, 1) * 100)), false);
    } else if (arrastando == ids) {
        // Grava ao soltar, não a cada pixel do arrasto.
        arrastando = 0;
        mudar(ctx, ctx.st.settings.audio_volume, true);
    }
    const agora = ctx.st.settings.audio_volume;
    const aceso = mh.hovered or vh.hovered or vh.held;
    const k = @as(f32, @floatFromInt(@min(agora, 100))) / 100;
    @import("video.zig").speakerIcon(dl, mr.x + 9, cy, 0.8, ctx.col(if (mh.hovered) .text else .muted).alpha(alpha), agora);
    d.rect(dl, vt, ctx.col(.text).alpha(0.14 * alpha), 2);
    d.rect(dl, .{ .x = vt.x, .y = vt.y, .w = vt.w * k, .h = vt.h }, ctx.col(if (aceso) .accent else .muted).alpha(alpha), 2);
    if (vh.hovered or vh.held) {
        c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_Hand);
        d.circle(dl, vt.x + vt.w * k, cy, 5, ctx.col(.accent).alpha(alpha));
        var tb: [40]u8 = undefined;
        d.tip(ctx, alvo_r, std.fmt.bufPrint(&tb, "{s} {d}%", .{ i18n.tr("Volume", "Volume"), agora }) catch "", true);
    }
    return mr.x;
}
