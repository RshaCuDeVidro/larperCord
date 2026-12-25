//! O alto-falante (mudo) e a barra de volume dos áudios na conversa (o cartão de
//! arquivo de áudio e a mensagem de voz). Cada áudio guarda o seu próprio volume
//! enquanto o app está aberto, para mexer num cartão não arrastar os outros junto.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const anim = @import("anim.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const types = @import("../core/types.zig");
const S = @import("settings_state.zig");
const player = @import("audio_player.zig");

const Item = struct {
    key: u64 = 0,
    vol: u8 = 100,
    antes: u8 = 100,
    ordem: u64 = 0,
};

var itens: [128]Item = @splat(.{});
var relogio: u64 = 0;
var arrastando: u64 = 0;

/// Volume atual deste áudio (`key` de `audio_player.keyOf`). Quem ainda não foi
/// mexido começa em 100%.
pub fn de(key: u64) u8 {
    for (&itens) |*it| {
        if (it.key == key and key != 0) return it.vol;
    }
    return 100;
}

/// Limpa os volumes individuais (usado pelo QA ao restaurar o estado).
pub fn limpar() void {
    itens = @splat(.{});
    arrastando = 0;
}

fn pegar(key: u64) *Item {
    relogio +%= 1;
    var livre: usize = 0;
    var menor: u64 = std.math.maxInt(u64);
    for (&itens, 0..) |*it, i| {
        if (it.key == key and key != 0) {
            it.ordem = relogio;
            return it;
        }
        if (it.key == 0) {
            livre = i;
            menor = 0;
        } else if (it.ordem < menor) {
            menor = it.ordem;
            livre = i;
        }
    }
    itens[livre] = .{ .key = key, .vol = 100, .antes = 100, .ordem = relogio };
    return &itens[livre];
}

fn mudar(ctx: *d.Ctx, key: u64, novo: u8, grava: bool) void {
    const it = pegar(key);
    it.vol = novo;
    ctx.st.settings.audio_volume = novo;
    if (player.ativo() == key) player.mudarVolume(novo);
    if (grava) ctx.act(.{ .set_setting = .{ .index = S.fieldIndex("audio_volume"), .value = novo } });
}

/// Desenha a cápsula com alto-falante e barra alinhada à direita em `right`,
/// centrada em `cy`; `larg` é o comprimento da trilha. Devolve o `x` onde a cápsula começa.
pub fn barra(ctx: *d.Ctx, dl: *c.ImDrawList, right: f32, cy: f32, larg: f32, key: u64, msg_id: types.Id, alpha: f32) f32 {
    const ids: usize = @truncate(key);
    const vol = de(key);

    const pill_h: f32 = 24;
    const pad_r: f32 = 9;
    const gap_icon: f32 = 5;
    const icon_w: f32 = 20;
    const pad_l: f32 = 5;
    const pill_w = pad_l + icon_w + gap_icon + larg + pad_r;
    const pill: d.Rect = .{ .x = right - pill_w, .y = cy - pill_h / 2, .w = pill_w, .h = pill_h };

    const vt: d.Rect = .{ .x = right - pad_r - larg, .y = cy - 2, .w = larg, .h = 4 };
    const mr: d.Rect = .{ .x = pill.x + pad_l, .y = cy - 10, .w = icon_w, .h = 20 };

    const mh = d.hit(ctx, ids ^ 0xA0D1_0006, mr);
    qa.mark(mr, "audio-mute:{d}", .{msg_id});
    if (mh.hovered) c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_Hand);
    d.tip(ctx, mr, if (vol == 0) i18n.tr("Ativar som", "Unmute") else i18n.tr("Silenciar", "Mute"), mh.hovered);
    if (mh.clicked) {
        const it = pegar(key);
        if (vol > 0) {
            it.antes = vol;
            mudar(ctx, key, 0, true);
        } else {
            mudar(ctx, key, @max(it.antes, 10), true);
        }
    }

    const alvo_r: d.Rect = .{ .x = vt.x - 6, .y = cy - 10, .w = larg + 12, .h = 20 };
    const vh = d.hit(ctx, ids ^ 0xA0D1_0007, alvo_r);
    qa.mark(alvo_r, "audio-vol:{d}", .{msg_id});
    if (vh.held) {
        arrastando = key;
        const pct: u8 = @intFromFloat(@round(std.math.clamp((ctx.mouse.x - vt.x) / vt.w, 0, 1) * 100));
        mudar(ctx, key, pct, false);
    } else if (arrastando == key) {
        arrastando = 0;
        mudar(ctx, key, de(key), true);
    }

    const agora = de(key);
    const aceso = mh.hovered or vh.hovered or vh.held;
    const hk = anim.to(anim.id("avol-h", ids), if (aceso) 1 else 0, 18);
    const alvo_k = @as(f32, @floatFromInt(@min(agora, 100))) / 100.0;
    const vk = if (vh.held) blk: {
        _ = anim.to(anim.id("avol-v", ids), alvo_k, 60);
        break :blk alvo_k;
    } else anim.to(anim.id("avol-v", ids), alvo_k, 22);

    // Cápsula discreta que agrupa o ícone e a trilha.
    d.rect(dl, pill, ctx.col(.text).alpha((0.045 + 0.04 * hk) * alpha), pill_h / 2);
    d.border(dl, pill, ctx.col(if (aceso) .accent else .border).alpha((0.22 + 0.22 * hk) * alpha), pill_h / 2, 1);

    const spk_col = if (agora == 0)
        ctx.col(.danger).mix(ctx.col(.muted), 0.25 * (1 - hk)).alpha(alpha)
    else
        ctx.col(if (mh.hovered) .text else .muted).mix(ctx.col(.accent), 0.25 * hk).alpha(alpha);
    @import("video.zig").speakerIcon(dl, mr.x + icon_w / 2, cy, 0.78, spk_col, agora);

    // Trilha de fundo, barra preenchida sempre com a cor de destaque e bolinha suave.
    d.rect(dl, vt, ctx.col(.text).alpha(0.15 * alpha), 2);
    if (vk > 0.005) {
        const fill_col = ctx.col(.accent).mix(ctx.col(.muted), 0.22 * (1 - hk)).alpha(alpha);
        d.rect(dl, .{ .x = vt.x, .y = vt.y, .w = @max(4, vt.w * vk), .h = vt.h }, fill_col, 2);
    }
    const kx = vt.x + vt.w * vk;
    if (hk > 0.02) {
        d.circle(dl, kx, cy, 7.2 * hk, ctx.col(.accent).alpha(0.20 * hk * alpha));
    }
    const knob_r: f32 = 3.2 + 1.4 * hk;
    const knob_col = if (agora == 0)
        ctx.col(.muted).mix(ctx.col(.text), 0.3 * hk).alpha(alpha)
    else
        ctx.col(.accent).mix(d.Rgba.white, 0.22 + 0.18 * hk).alpha(alpha);
    d.circle(dl, kx, cy, knob_r, knob_col);

    if (vh.hovered or vh.held) {
        c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_Hand);
        var tb: [40]u8 = undefined;
        const tip_txt = if (agora == 0)
            i18n.tr("Silenciado", "Muted")
        else
            std.fmt.bufPrint(&tb, "{s} {d}%", .{ i18n.tr("Volume", "Volume"), agora }) catch "";
        d.tip(ctx, pill, tip_txt, true);
    }
    return pill.x;
}
