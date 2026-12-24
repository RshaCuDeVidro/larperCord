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
/// está em foco, pede um quadro a cada `ms`: cada um redesenha a janela inteira, e era o que
/// mais gastava numa call. O anel pequeno da lista cresce 1,5 px, e 10 por segundo bastam; o
/// da grade, 15. Calou, o anel some e os quadros param.
pub fn speakingPulse(ctx: *d.Ctx, uid: types.Id, ms: i64) f32 {
    if (!anim.on(.voz)) return 0;
    const lv = voiceLevel(ctx.store.me, uid) orelse return 0;
    if (ctx.st.window_focused) anim.every(ms);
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

/// Redesenha em `out` o que a lista `src` guardou do último quadro em que foi usada (a de
/// uma janela do ImGui que deixou de ser aberta neste quadro: o ImGui só limpa a lista
/// quando a janela abre de novo), encolhendo para `scale` em volta de `origin` e com a
/// opacidade vezes `alpha`. É assim que as Configurações saem esmaecendo sem copiar nada
/// a cada quadro e sem rodar o código delas de novo (nada clicável). Só o que tem textura
/// que ainda existe: a das fontes (se o atlas é o mesmo) e as do cache de imagens.
pub fn replay(out: *c.ImDrawList, src: *c.ImDrawList, origin: c.ImVec2, scale: f32, alpha: f32, cache: *const images.Cache) void {
    const atlas = c.ImGui_GetIO().*.Fonts.*.TexData;
    const cb = &src.*.CmdBuffer;
    const ib = &src.*.IdxBuffer;
    const vb = &src.*.VtxBuffer;
    const a_mul = std.math.clamp(alpha, 0, 1);
    var ci: c_int = 0;
    while (ci < cb.Size) : (ci += 1) {
        const cmd = &cb.Data[@intCast(ci)];
        if (cmd.UserCallback != null or cmd.ElemCount == 0) continue;
        if (cmd.TexRef._TexData != null) {
            if (cmd.TexRef._TexData != atlas) continue;
        } else if (cmd.TexRef._TexID == 0 or !cache.hasTexture(@ptrFromInt(cmd.TexRef._TexID))) continue;
        const i_end = cmd.IdxOffset + cmd.ElemCount;
        if (i_end > @as(u32, @intCast(ib.Size))) continue;
        const src_idx = ib.Data[cmd.IdxOffset..i_end];
        var lo: u32 = std.math.maxInt(u32);
        var hi: u32 = 0;
        for (src_idx) |ix| {
            lo = @min(lo, ix);
            hi = @max(hi, ix);
        }
        const v0 = cmd.VtxOffset + lo;
        const v1 = cmd.VtxOffset + hi + 1;
        if (v1 > @as(u32, @intCast(vb.Size)) or v1 - v0 > std.math.maxInt(c.ImDrawIdx)) continue;
        const nv = v1 - v0;
        const cl = cmd.ClipRect;
        c.ImDrawList_PushClipRect(out, scaled(d.v(cl.x, cl.y), origin, scale), scaled(d.v(cl.z, cl.w), origin, scale), false);
        c.ImDrawList_PushTexture(out, cmd.TexRef);
        c.ImDrawList_PrimReserve(out, @intCast(src_idx.len), @intCast(nv));
        const base: u32 = out.*._VtxCurrentIdx;
        const vw = out.*._VtxWritePtr;
        for (vb.Data[v0..v1], 0..) |vx, i| {
            const a: f32 = @floatFromInt((vx.col >> 24) & 0xff);
            vw[i] = .{ .pos = scaled(vx.pos, origin, scale), .uv = vx.uv, .col = (vx.col & 0x00ff_ffff) | (@as(u32, @intFromFloat(a * a_mul)) << 24) };
        }
        const iw = out.*._IdxWritePtr;
        for (src_idx, 0..) |ix, i| iw[i] = @intCast(base + (ix - lo));
        out.*._VtxWritePtr += nv;
        out.*._IdxWritePtr += src_idx.len;
        out.*._VtxCurrentIdx += nv;
        c.ImDrawList_PopTexture(out);
        c.ImDrawList_PopClipRect(out);
    }
}

fn scaled(p: c.ImVec2, origin: c.ImVec2, scale: f32) c.ImVec2 {
    return .{ .x = origin.x + (p.x - origin.x) * scale, .y = origin.y + (p.y - origin.y) * scale };
}
