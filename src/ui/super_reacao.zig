//! O estouro de uma super reação que chega ao vivo (a nossa, quando o Discord confirma, e a
//! dos outros): umas faíscas saem do chip dela e somem em menos de um segundo. Só o que
//! chega pelo gateway estoura; o histórico, o cache e a primeira vez que a mensagem
//! aparece não. Parado, não custa nada: a lista curta das que chegaram há pouco só é
//! olhada pelos chips de super reação, e o quadro só é pedido enquanto alguma estoura.
//! Com "Reduzir movimento" (ou o tema sem movimento), nada estoura.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const anim = @import("anim.zig");
const types = @import("../core/types.zig");
const Id = types.Id;

/// Quanto dura um estouro (antes da velocidade do tema).
pub const burst_ms: f32 = 750;
const n_particles: u32 = 12;

const Recent = struct { msg: Id = 0, key: u64 = 0, at_ms: i64 = 0 };
var recent: [8]Recent = @splat(.{});
var next: usize = 0;

/// A chave de um emoji numa mensagem (a mesma do chip).
pub fn keyOf(msg: Id, r: *const types.Reaction) u64 {
    return msg *% 31 +% (if (r.custom != 0) r.custom else std.hash.Wyhash.hash(0, r.text()));
}

/// Uma super reação chegou pelo gateway agora.
pub fn arrived(msg: Id, r: *const types.Reaction, now_ms: i64) void {
    if (!anim.on(.enfeites)) return;
    recent[next] = .{ .msg = msg, .key = keyOf(msg, r), .at_ms = now_ms };
    next = (next + 1) % recent.len;
}

/// Desenha o estouro em volta de `chip`, se essa reação estourou há pouco. Devolve o
/// progresso (0..1) para o chip dar o pulinho junto, ou null.
pub fn draw(dl: *c.ImDrawList, msg: Id, r: *const types.Reaction, chip: d.Rect, tint: d.Rgba) ?f32 {
    const key = keyOf(msg, r);
    var t0: ?i64 = null;
    for (&recent) |*e| if (e.msg == msg and e.key == key and e.at_ms > 0) {
        t0 = @max(t0 orelse 0, e.at_ms);
    };
    const start = t0 orelse return null;
    // Chegou depois de o quadro ler o relógio: começa agora (senão já sairia como acabado).
    const t: f32 = if (!anim.on(.enfeites)) 1 else if (anim.now_ms < start and start - anim.now_ms <= anim.late_ms) blk: {
        anim.active = true;
        break :blk 0;
    } else anim.sinceLinear(start, burst_ms);
    if (t >= 1) {
        // Acabou: sai da lista, e o chip nunca mais olha para ela.
        for (&recent) |*e| {
            if (e.msg == msg and e.key == key) e.* = .{};
        }
        return null;
    }
    const cx = chip.x + chip.w / 2;
    const cy = chip.y + chip.h / 2;
    const reach = @max(chip.w, chip.h) * 1.15;
    const light = tint.mix(d.Rgba.white, 0.55);
    for (0..n_particles) |k| {
        const i: u32 = @intCast(k);
        const p = anim.particle(key, i, n_particles, t);
        if (p.alpha <= 0.01 or p.size <= 0.01) continue;
        const col = (if (i % 3 == 0) light else tint).alpha(p.alpha);
        const px = cx + p.dx * reach;
        const py = cy + p.dy * reach;
        if (i % 2 == 0) {
            d.circle(dl, px, py, 2.6 * p.size, col);
        } else {
            // Uma estrelinha de quatro pontas.
            const s = 4.2 * p.size;
            c.ImDrawList_AddTriangleFilled(dl, d.v(px - s, py), d.v(px, py - s * 0.3), d.v(px + s, py), col.u());
            c.ImDrawList_AddTriangleFilled(dl, d.v(px - s, py), d.v(px, py + s * 0.3), d.v(px + s, py), col.u());
            c.ImDrawList_AddTriangleFilled(dl, d.v(px, py - s), d.v(px + s * 0.3, py), d.v(px, py + s), col.u());
            c.ImDrawList_AddTriangleFilled(dl, d.v(px, py - s), d.v(px - s * 0.3, py), d.v(px, py + s), col.u());
        }
    }
    // Um anel que abre e some.
    const ring = anim.easeOut(t);
    c.ImDrawList_AddCircleEx(dl, d.v(cx, cy), reach * 0.45 * (0.6 + ring * 0.7), tint.alpha((1 - t) * 0.6).u(), 0, 2 * (1 - t) + 0.5, 0);
    return t;
}
