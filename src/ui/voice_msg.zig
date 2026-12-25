//! Mensagens de voz: o player na conversa (tocar/pausar, barra com busca,
//! duração, volume individual e a forma de onda que o Discord manda). Quem baixa,
//! decodifica e toca é ui/audio_player.zig (o mesmo dos anexos de áudio).
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const anim = @import("anim.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const types = @import("../core/types.zig");
const onda = @import("../core/audio_onda.zig");
const player = @import("audio_player.zig");
const audio_volume = @import("audio_volume.zig");

pub const altura: f32 = 60;
const largura_max: f32 = 440;

pub fn largura(avail: f32) f32 {
    return @min(avail, largura_max);
}

/// Fecha tudo ao sair do app (antes do libcurl e do SDL).
pub fn shutdown() void {
    player.shutdown();
}

/// Para o QA: tocando agora, a posição e a duração (ms).
pub const Info = struct { active: u64, playing: bool, pos_ms: u32, dur_ms: u32, has_file: bool };
pub fn info() Info {
    const i = player.info();
    return .{ .active = i.active, .playing = i.playing, .pos_ms = i.pos_ms, .dur_ms = i.dur_ms, .has_file = i.has_file };
}

pub fn draw(ctx: *d.Ctx, dl: *c.ImDrawList, a: *const types.Attachment, r: d.Rect, msg_id: types.Id, channel: types.Id, index: usize, alpha: f32) void {
    const alvo: player.Alvo = .{ .key = player.keyOf(msg_id, index), .url = a.url, .tipo = .voz, .msg_id = msg_id, .canal = channel };
    const key = alvo.key;
    const v = player.ver(ctx, alvo, a.voice_ms);
    const total = v.dur_ms;
    const at = v.pos_ms;

    const radius = @max(ctx.th.radius, 6);
    d.rect(dl, r, ctx.col(.elevated).alpha(alpha), radius);
    d.border(dl, r, ctx.col(.border).alpha(alpha), radius, 1);

    // Tocar / pausar.
    const btn_sz: f32 = 38;
    const br: d.Rect = .{ .x = r.x + 13, .y = r.y + (r.h - btn_sz) / 2, .w = btn_sz, .h = btn_sz };
    const bh = d.hit(ctx, @truncate(key ^ 0x701CE), br);
    qa.mark(br, "voice-play:{d}", .{msg_id});
    const bk = anim.to(anim.id("voice-btn", @truncate(key)), if (bh.hovered) 1 else 0, 20);
    const cx = br.x + btn_sz / 2;
    const cy = br.y + btn_sz / 2;
    // O visualizador: barrinhas em volta do botão enquanto toca (descem ao pausar).
    _ = player.animar(ctx, v, ctx.st.settings.audio_visualizer, types.wave_bars);
    if (v.mine) player.desenharAnel(dl, cx, cy, 20, 6, ctx.col(.accent).alpha(alpha));
    d.circle(dl, cx, cy, btn_sz / 2, ctx.col(.accent).mix(d.Rgba.white, 0.1 * bk).alpha(alpha));
    const ink = ctx.col(.accent_text).alpha(alpha);
    if (v.loading) {
        const t = if (anim.instant) 0 else @as(f32, @floatFromInt(@mod(ctx.now_ms, 100_000))) / 1000.0;
        c.ImDrawList_PathArcTo(dl, d.v(cx, cy), 8.5, t * 6, t * 6 + 4.2, 20);
        c.ImDrawList_PathStroke(dl, ink.u(), 2, 0);
    } else if (v.playing) {
        d.rect(dl, .{ .x = cx - 6, .y = cy - 7, .w = 4, .h = 14 }, ink, 1);
        d.rect(dl, .{ .x = cx + 2, .y = cy - 7, .w = 4, .h = 14 }, ink, 1);
    } else {
        c.ImDrawList_AddTriangleFilled(dl, d.v(cx - 4.5, cy - 8), d.v(cx - 4.5, cy + 8), d.v(cx + 8.5, cy), ink.u());
    }
    if (bh.hovered) c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_Hand);
    d.tip(ctx, br, if (v.playing) i18n.tr("Pausar", "Pause") else i18n.tr("Ouvir a mensagem de voz", "Play voice message"), bh.hovered);
    if (bh.clicked) {
        if (!player.alternar(ctx, alvo, v)) ctx.st.showToast(ctx.now_ms, true, "não deu para tocar a mensagem de voz", "couldn't play the voice message", .{});
    }

    // Cápsula de volume à direita; o tempo ganha largura fixa reservada antes dela para nunca encostar na onda.
    const barra_len: f32 = if (r.w >= 380) 54 else 36;
    const vol_left = audio_volume.barra(ctx, dl, r.right() - 12, r.y + r.h / 2, barra_len, key, msg_id, alpha);

    var tb: [24]u8 = undefined;
    const f = ctx.ui.get(.medium);
    const total_round = (total + 500) / 1000 * 1000;
    const shown_ms = if (v.playing or (v.mine and at > 0)) @min(at, if (total_round > 0) total_round else at) else total_round;
    const tlabel = if (v.falha != .nenhuma) i18n.tr("indisponível", "unavailable") else onda.tempo(&tb, shown_ms);
    const tw = d.width(f, 12, tlabel);
    const slot_w = @max(tw, d.width(f, 12, "00:00"));
    const time_right = vol_left - 10;
    d.text(dl, f, 12, time_right - tw, d.centerY(r, 12), ctx.col(if (v.falha != .nenhuma) .danger else .muted).alpha(alpha), tlabel);

    // A forma de onda reamostrada com passo uniforme (nunca espremida nem em cima do tempo ou do anel).
    const x0 = br.right() + 14;
    const wr: d.Rect = .{ .x = x0, .y = r.y + 14, .w = @max(time_right - slot_w - 12 - x0, 28), .h = r.h - 28 };
    const wh = d.hit(ctx, @truncate(key ^ 0x3A7E), wr);
    qa.mark(wr, "voice-wave:{d}", .{msg_id});
    const frac = onda.fracao(at, total);
    const step: f32 = 4;
    const nb: usize = @min(@as(usize, @intFromFloat(@max(6, @floor(wr.w / step)))), 128);
    var vals: [128]u8 = undefined;
    const has_wave = std.mem.max(u8, &a.wave) > 0;
    if (has_wave) onda.reduzir(&a.wave, vals[0..nb]) else @memset(vals[0..nb], 64);

    const bw: f32 = 2.5;
    const mouse_frac = std.math.clamp((ctx.mouse.x - wr.x) / wr.w, 0, 1);
    for (0..nb) |i| {
        const val = @as(f32, @floatFromInt(vals[i])) / 255.0;
        const bh_px = @max(3.5, val * wr.h);
        const bx = wr.x + step * @as(f32, @floatFromInt(i)) + (step - bw) / 2;
        const mid = (@as(f32, @floatFromInt(i)) + 0.5) / @as(f32, @floatFromInt(nb));
        const played = total > 0 and mid <= frac;
        var col = if (played) ctx.col(.accent) else ctx.col(.faint).mix(ctx.col(.muted), if (wh.hovered) 0.35 else 0);
        if (wh.hovered and total > 0 and mid <= mouse_frac and !played) col = col.mix(ctx.col(.accent), 0.35);
        d.rect(dl, .{ .x = bx, .y = wr.y + (wr.h - bh_px) / 2, .w = bw, .h = bh_px }, col.alpha(alpha), bw / 2);
    }
    if (wh.hovered) c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_Hand);
    if ((wh.held or wh.clicked) and total > 0) {
        const target = onda.msNoPonto(ctx.mouse.x, wr.x, wr.w, total);
        player.buscar(ctx, alvo, target, total, 0, wh.clicked or !wh.held);
    } else if (v.mine) player.soltar(key);

    if ((wh.hovered or wh.held) and total > 0) {
        var hb: [16]u8 = undefined;
        const ht = onda.tempo(&hb, onda.msNoPonto(ctx.mouse.x, wr.x, wr.w, total));
        const hf = ctx.ui.get(.medium);
        const hw = d.width(hf, 11.5, ht) + 12;
        const mx = std.math.clamp(ctx.mouse.x, wr.x, wr.right());
        d.line(dl, mx, wr.y - 1, mx, wr.bottom() + 1, ctx.col(.text).alpha(0.45 * alpha), 1);
        const pr: d.Rect = .{ .x = std.math.clamp(mx - hw / 2, r.x + 4, r.right() - 4 - hw), .y = r.y - 20, .w = hw, .h = 18 };
        d.rect(dl, pr, ctx.col(.overlay).alpha(0.95 * alpha), 5);
        d.border(dl, pr, ctx.col(.border).alpha(alpha), 5, 1);
        d.text(dl, hf, 11.5, pr.x + 6, d.centerY(pr, 11.5), ctx.col(.text).alpha(alpha), ht);
    }

    player.teclas(ctx, alvo, v, ctx.hovering(r));
    if (bh.right or wh.right) if (msg_id != 0) @import("attachments.zig").mediaMenu(ctx, msg_id, a);
}
