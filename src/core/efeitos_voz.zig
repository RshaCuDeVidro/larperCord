//! Reações com emoji numa call (os "voice channel effects" do Discord, docs.discord.food
//! "Voice"): POST /channels/{id}/voice-channel-effects manda um emoji e TODO mundo na
//! call vê ele subir em cima de quem mandou, pelo VOICE_CHANNEL_EFFECT_SEND. O mesmo
//! evento traz o som da mesa de sons do Discord (core/sons_discord.zig).
//!
//! Aqui: a fileira de emojis rápidos, o corpo do pedido, os efeitos recentes (só os
//! últimos segundos, num anel: nada cresce) e a subida de cada um (puro, testado). Sem
//! efeito vivo, a tela não pede quadro nenhum: `vivo` é uma comparação.
const std = @import("std");
const types = @import("types.zig");
const Id = types.Id;
const Reaction = types.Reaction;

/// A fileira do botão de reações da call.
pub const rapidos = [_][]const u8{ "👍", "😂", "❤️", "🔥", "😮", "🎉", "👏", "😢" };

/// O que chegou num VOICE_CHANNEL_EFFECT_SEND. Sem emoji (`emoji.len` 0 e sem
/// `custom`): só um som da mesa do Discord (`som` != 0).
pub const Efeito = struct {
    channel: Id = 0,
    guild: Id = 0,
    user: Id = 0,
    emoji: Reaction = .{},
    som: Id = 0,
    /// De 0 a 1.
    volume: f32 = 1,

    pub fn temEmoji(e: *const Efeito) bool {
        return e.emoji.len > 0 or e.emoji.custom != 0;
    }
};

/// O corpo do POST: o emoji (Unicode pelo próprio caractere; personalizado pelo ID e nome)
/// e a animação comum (BASIC, 1 com o id 0; a PREMIUM pede Nitro).
pub fn corpo(buf: []u8, e: *const Reaction) ?[]const u8 {
    if (e.custom != 0) return std.fmt.bufPrint(buf, "{{\"emoji_id\":\"{d}\",\"emoji_name\":\"{s}\",\"animation_type\":1,\"animation_id\":0}}", .{ e.custom, nomeSeguro(e.text()) }) catch null;
    if (e.len == 0) return null;
    return std.fmt.bufPrint(buf, "{{\"emoji_name\":\"{s}\",\"animation_type\":1,\"animation_id\":0}}", .{nomeSeguro(e.text())}) catch null;
}

/// Emoji e nome de emoji personalizado nunca têm aspas nem barra; se vier, sai vazio
/// (melhor um pedido recusado que um JSON quebrado).
fn nomeSeguro(s: []const u8) []const u8 {
    for (s) |ch| if (ch == '"' or ch == '\\' or ch < 0x20) return "";
    return s;
}

/// Quanto um emoji fica na tela, subindo e sumindo.
pub const dur_ms: i64 = 2400;

pub const Recente = struct { user: Id = 0, channel: Id = 0, emoji: Reaction = .{}, at_ms: i64 = 0 };

/// Os últimos efeitos com emoji (16 bastam: mais que isso ao mesmo tempo não se lê).
pub const Recentes = struct {
    anel: [16]Recente = @splat(.{}),
    prox: u8 = 0,
    /// O mais novo: sem nada vivo, quem desenha nem olha o anel.
    ultimo_ms: i64 = 0,

    pub fn add(r: *Recentes, e: *const Efeito, now_ms: i64) void {
        if (!e.temEmoji() or e.user == 0) return;
        r.anel[r.prox] = .{ .user = e.user, .channel = e.channel, .emoji = e.emoji, .at_ms = now_ms };
        r.prox = (r.prox + 1) % @as(u8, r.anel.len);
        r.ultimo_ms = now_ms;
    }

    pub fn vivo(r: *const Recentes, now_ms: i64) bool {
        return r.ultimo_ms != 0 and now_ms - r.ultimo_ms < dur_ms and now_ms >= r.ultimo_ms - 1000;
    }

    /// Os vivos de uma pessoa (no máximo `out.len`, do mais velho para o mais novo).
    pub fn de(r: *const Recentes, user: Id, now_ms: i64, out: []Recente) []Recente {
        if (!r.vivo(now_ms)) return out[0..0];
        var n: usize = 0;
        for (0..r.anel.len) |k| {
            const x = r.anel[(r.prox + k) % r.anel.len];
            if (x.user != user or x.at_ms == 0) continue;
            const age = now_ms - x.at_ms;
            if (age < 0 or age >= dur_ms) continue;
            if (n == out.len) break;
            out[n] = x;
            n += 1;
        }
        return out[0..n];
    }

    pub fn limpar(r: *Recentes) void {
        r.* = .{};
    }
};

/// Onde o emoji está aos `t` (0..1) da vida dele: quanto subiu (0..1 da altura) e a
/// opacidade (aparece rápido, fica, some no fim).
pub const Pose = struct { subida: f32, alpha: f32, escala: f32 };

pub fn pose(t_in: f32) Pose {
    const k = std.math.clamp(t_in, 0, 1);
    // Sobe rápido e vai parando (ease out).
    const u = 1 - (1 - k) * (1 - k);
    const alpha: f32 = if (k < 0.12) k / 0.12 else if (k > 0.7) (1 - k) / 0.3 else 1;
    const escala: f32 = if (k < 0.15) 0.6 + 0.4 * (k / 0.15) else 1;
    return .{ .subida = u, .alpha = std.math.clamp(alpha, 0, 1), .escala = escala };
}

/// A fração da vida de um efeito que começou em `at_ms`.
pub fn fracao(at_ms: i64, now_ms: i64) f32 {
    const el = now_ms - at_ms;
    if (el <= 0) return 0;
    if (el >= dur_ms) return 1;
    return @as(f32, @floatFromInt(el)) / @as(f32, @floatFromInt(dur_ms));
}

// --- Testes ---------------------------------------------------------------------------

const t = std.testing;

test "efeitos de voz: corpo do pedido" {
    var b: [160]u8 = undefined;
    const r = Reaction.init("🔥");
    try t.expectEqualStrings("{\"emoji_name\":\"🔥\",\"animation_type\":1,\"animation_id\":0}", corpo(&b, &r).?);
    const custom = Reaction.initCustom("pepega", 987, false);
    try t.expectEqualStrings("{\"emoji_id\":\"987\",\"emoji_name\":\"pepega\",\"animation_type\":1,\"animation_id\":0}", corpo(&b, &custom).?);
    try t.expect(corpo(&b, &Reaction{}) == null);
    const bad = Reaction.init("a\"b");
    try t.expectEqualStrings("{\"emoji_name\":\"\",\"animation_type\":1,\"animation_id\":0}", corpo(&b, &bad).?);
}

test "efeitos de voz: recentes por pessoa, vivos e o anel" {
    var r: Recentes = .{};
    try t.expect(!r.vivo(1000));
    var out: [4]Recente = undefined;
    try t.expectEqual(@as(usize, 0), r.de(5, 1000, &out).len);
    // Só som, sem emoji: não entra.
    r.add(&.{ .user = 5, .som = 3 }, 1000);
    try t.expect(!r.vivo(1000));
    r.add(&.{ .user = 5, .channel = 9, .emoji = Reaction.init("👍") }, 1000);
    r.add(&.{ .user = 6, .channel = 9, .emoji = Reaction.init("😂") }, 1100);
    r.add(&.{ .user = 5, .channel = 9, .emoji = Reaction.init("🔥") }, 1200);
    try t.expect(r.vivo(1200 + dur_ms - 1));
    try t.expect(!r.vivo(1200 + dur_ms));
    const mine = r.de(5, 1300, &out);
    try t.expectEqual(@as(usize, 2), mine.len);
    try t.expectEqualStrings("👍", mine[0].emoji.text());
    try t.expectEqualStrings("🔥", mine[1].emoji.text());
    // O primeiro já passou do tempo; o segundo ainda não.
    try t.expectEqual(@as(usize, 1), r.de(5, 1000 + dur_ms, &out).len);
    // O anel não cresce: 20 de uma vez guardam só os 16 últimos.
    for (0..20) |i| r.add(&.{ .user = 7, .emoji = Reaction.init("🎉") }, 5000 + @as(i64, @intCast(i)));
    var big: [32]Recente = undefined;
    try t.expectEqual(@as(usize, 16), r.de(7, 5100, &big).len);
    r.limpar();
    try t.expect(!r.vivo(5100));
}

test "efeitos de voz: a subida, a opacidade e a fração" {
    const a = pose(0);
    try t.expectEqual(@as(f32, 0), a.subida);
    try t.expectEqual(@as(f32, 0), a.alpha);
    const m = pose(0.5);
    try t.expect(m.subida > 0.5 and m.subida < 1);
    try t.expectEqual(@as(f32, 1), m.alpha);
    try t.expectEqual(@as(f32, 1), m.escala);
    const z = pose(1);
    try t.expectEqual(@as(f32, 1), z.subida);
    try t.expectEqual(@as(f32, 0), z.alpha);
    try t.expectEqual(@as(f32, 0), fracao(100, 50));
    try t.expectEqual(@as(f32, 1), fracao(0, dur_ms + 5));
    try t.expectApproxEqAbs(@as(f32, 0.5), fracao(0, @divTrunc(dur_ms, 2)), 0.001);
}
