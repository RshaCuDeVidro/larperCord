//! Pedaços de animação que mais de um componente usa: a imagem que acabou de chegar, o
//! anel de quem fala e o brilho do esqueleto de carregamento. A conta (curvas, molas,
//! quanto tempo) é de ui/anim.zig; aqui fica só o desenho. Tudo para sozinho: nada pede
//! quadro com o app parado, e com "Reduzir movimento" (ou o tema com `motion-style=none`)
//! as coisas só aparecem.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const anim = @import("anim.zig");
const images = @import("images.zig");
const types = @import("../core/types.zig");
const voz = @import("../core/voz.zig");
const voz_audio = @import("../net/voz_audio.zig");

/// Quanto dura o esmaecer da imagem que chegou.
const image_fade_ms: f32 = 160;

/// A opacidade de uma imagem que acabou de ficar pronta: sobe de 0 a 1 em vez de a textura
/// aparecer de supetão. Pronta há mais tempo (rolou de volta para ela, veio do cache da
/// memória): 1, sem animação.
pub fn imageAlpha(t: images.Tex) f32 {
    if (t.ready_ms == 0) return 1;
    // Ficou pronta um tico depois da hora deste quadro (o cache sobe as texturas entre um
    // quadro e outro): começa do zero agora. Muito no futuro é o relógio que voltou: inteira.
    if (t.ready_ms > anim.now_ms) {
        if (t.ready_ms - anim.now_ms > anim.late_ms) return 1;
        return anim.g(.conversa).sinceLinear(anim.now_ms, image_fade_ms);
    }
    return anim.g(.conversa).sinceLinear(t.ready_ms, image_fade_ms);
}

/// O quanto a voz de `uid` está alta agora (0..1): a nossa vem do microfone da call
/// (`call_level_db`); a dos outros, do que chega deles (net/voice.zig `setLevel`). null =
/// não se sabe (ensurdecido, alguém de outra call): o anel fica parado, como antes.
pub fn voiceLevel(me: types.Id, uid: types.Id) ?f32 {
    const db = if (uid == me) voz_audio.sh.call_level_db.load(.monotonic) else voz_audio.sh.levelOf(uid) orelse return null;
    if (db <= voz.db_silence) return null;
    // A fala comum fica entre uns -40 e -15 dBFS: é essa faixa que mexe o anel.
    return std.math.clamp((voz.dbToPos(db) - 0.5) / 0.32, 0, 1);
}

/// O pulso do anel de quem fala (0..1, com a voz). Enquanto alguém fala na tela e a janela
/// está em foco, pede um quadro a cada 50 ms (20 por segundo bastam para um anel); calou,
/// o anel some e os quadros param.
pub fn speakingPulse(ctx: *d.Ctx, uid: types.Id) f32 {
    if (!anim.on(.voz)) return 0;
    const lv = voiceLevel(ctx.store.me, uid) orelse return 0;
    if (ctx.st.window_focused) anim.every(50);
    return lv;
}

/// O anel em volta de um avatar redondo de quem fala, crescendo com a voz e com um halo
/// fraco por fora quando ela sobe. Sem nível (pulso 0), o anel de sempre.
pub fn speakingRing(dl: *c.ImDrawList, cx: f32, cy: f32, radius: f32, thickness: f32, col: d.Rgba, pulse: f32) void {
    const p = std.math.clamp(pulse, 0, 1);
    if (p > 0.02) c.ImDrawList_AddCircleEx(dl, d.v(cx, cy), radius + thickness + 1 + p * 2.5, col.alpha(0.35 * p).u(), 0, thickness, 0);
    c.ImDrawList_AddCircleEx(dl, d.v(cx, cy), radius + p * 1.5, col.u(), 0, thickness + p, 0);
}

/// Um pedaço do esqueleto de carregamento (uma linha de texto, um avatar).
pub const Bar = struct { r: d.Rect, radius: f32 };

/// O brilho que passa pelo esqueleto de carregamento: desenha `bars` de novo, mais claros,
/// só dentro de uma faixa que anda da esquerda para a direita (três faixas encaixadas, cada
/// uma um pouco mais clara, para a borda ficar macia). Parado com "Reduzir movimento".
pub fn shimmer(dl: *c.ImDrawList, area: d.Rect, bars: []const Bar, col: d.Rgba, now_ms: i64) void {
    if (!anim.on(.conversa) or bars.len == 0) return;
    const period: i64 = @max(1, @as(i64, @intFromFloat(anim.duration(1600))));
    const ph = @as(f32, @floatFromInt(@mod(now_ms, period))) / @as(f32, @floatFromInt(period));
    const band = @max(area.w * 0.35, 120);
    const cx = area.x - band + (area.w + band * 2) * ph;
    for ([_]f32{ 1, 0.66, 0.33 }) |frac| {
        const half = band * frac / 2;
        c.ImDrawList_PushClipRect(dl, d.v(cx - half, area.y), d.v(cx + half, area.bottom()), true);
        for (bars) |b| d.rect(dl, b.r, col, b.radius);
        c.ImDrawList_PopClipRect(dl);
    }
}
