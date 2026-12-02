//! "Ausente" sozinho, como no Discord do computador: depois de um tempo sem ninguém
//! mexer (10 minutos no oficial; aqui a pessoa escolhe, ou "nunca"), o status que
//! vai para o Discord vira "ausente", e volta no primeiro toque. "Não perturbe" e
//! "invisível" ficam como estão, e nada disso muda o status guardado na conta: o que
//! a pessoa escolheu à mão (aqui ou em outro aparelho) continua valendo, só a
//! presença desta sessão diz que ela saiu.
//!
//! Sem mexer, ou com a janela escondida na bandeja, a presença vai com `afk` e
//! `since`: é por eles que o Discord manda as notificações para o celular em vez de
//! segurar porque o computador "está aberto".
//!
//! Lógica pura: quem conta os toques e a bandeja é app_ausente.zig, e o op 3 sai por
//! net/conta_net.zig com o status de `shown`.
const std = @import("std");
const types = @import("types.zig");

/// O que vai no op 3 além do status escolhido.
pub const Away = struct {
    /// Sem ninguém mexer há o tempo da opção.
    inactive: bool = false,
    /// O Discord manda as notificações para o celular (sem mexer, ou na bandeja).
    afk: bool = false,
    /// Desde quando (ms Unix), com `afk`; 0 sem.
    since_ms: i64 = 0,

    pub fn eql(a: Away, b: Away) bool {
        return a.inactive == b.inactive and a.afk == b.afk and a.since_ms == b.since_ms;
    }

    /// O `since` do op 3 e do IDENTIFY: a hora em que saiu, ou 0.
    pub fn since(a: Away) i64 {
        return if (a.afk) a.since_ms else 0;
    }
};

/// O status que vai para o Discord: "online" vira "ausente" sem ninguém mexer; o que
/// a pessoa escolheu (ausente, não perturbe, invisível) fica como ela escolheu.
pub fn shown(chosen: types.Status, a: Away) types.Status {
    return if (a.inactive and chosen == .online) .idle else chosen;
}

/// Os toques, a bandeja e o relógio.
pub const Machine = struct {
    /// O último toque (ms Unix): no app, ou em qualquer janela quando o sistema diz.
    last_input_ms: i64 = 0,
    /// Desde quando está sem mexer (0 = mexendo).
    inactive_since: i64 = 0,
    /// Desde quando a janela está na bandeja (0 = não está).
    hidden_since: i64 = 0,

    pub fn input(m: *Machine, now_ms: i64) void {
        if (now_ms > m.last_input_ms) m.last_input_ms = now_ms;
    }

    /// O sistema diz há quanto tempo ninguém mexe em nada (`idle_ms`).
    pub fn systemIdle(m: *Machine, idle_ms: u64, now_ms: i64) void {
        m.input(now_ms - @as(i64, @intCast(@min(idle_ms, std.math.maxInt(i32)))));
    }

    /// Como está agora. `after_ms`: o tempo sem mexer até ficar ausente (null = nunca);
    /// `hidden`: a janela está escondida na bandeja.
    pub fn step(m: *Machine, now_ms: i64, after_ms: ?i64, hidden: bool) Away {
        // O app acabou de abrir: conta como um toque (ninguém fica ausente de cara).
        if (m.last_input_ms == 0) m.last_input_ms = now_ms;
        if (!hidden) {
            m.hidden_since = 0;
        } else if (m.hidden_since == 0) m.hidden_since = now_ms;
        m.inactive_since = 0;
        if (after_ms) |t| {
            const at = m.last_input_ms + t;
            // A hora em que passou do tempo, mesmo vista depois (o computador dormiu).
            if (now_ms >= at) m.inactive_since = at;
        }
        var from: i64 = m.inactive_since;
        if (m.hidden_since != 0 and (from == 0 or m.hidden_since < from)) from = m.hidden_since;
        return .{ .inactive = m.inactive_since != 0, .afk = from != 0, .since_ms = from };
    }
};

// --- Testes -----------------------------------------------------------------------

const testing = std.testing;
const min: i64 = 60_000;

test "ausente sozinho: depois do tempo sem mexer, e volta no primeiro toque" {
    var m: Machine = .{};
    const t0: i64 = 1_700_000_000_000;
    // Abriu agora: online, sem afk.
    try testing.expect(m.step(t0, 10 * min, false).eql(.{}));
    try testing.expect(m.step(t0 + 9 * min, 10 * min, false).eql(.{}));
    // 10 minutos: ausente desde a hora em que passou do tempo (vista 3 min depois, até).
    const a = m.step(t0 + 13 * min, 10 * min, false);
    try testing.expect(a.inactive and a.afk);
    try testing.expectEqual(t0 + 10 * min, a.since_ms);
    try testing.expectEqual(t0 + 10 * min, a.since());
    // Um toque: volta na hora.
    m.input(t0 + 14 * min);
    try testing.expect(m.step(t0 + 14 * min, 10 * min, false).eql(.{}));
    // Toque mais velho que o último não conta.
    m.input(t0);
    try testing.expectEqual(t0 + 14 * min, m.last_input_ms);
    // Mexendo em outra janela (o sistema diz): conta como toque.
    m.systemIdle(30_000, t0 + 30 * min);
    try testing.expect(!m.step(t0 + 30 * min, 10 * min, false).inactive);
    try testing.expectEqual(t0 + 30 * min - 30_000, m.last_input_ms);
    // O sistema diz que ninguém mexe há muito: não volta o relógio.
    m.systemIdle(std.math.maxInt(u64), t0 + 31 * min);
    try testing.expectEqual(t0 + 30 * min - 30_000, m.last_input_ms);
}

test "nunca: o tempo não deixa ausente, mas a bandeja manda para o celular" {
    var m: Machine = .{};
    const t0: i64 = 1_000_000;
    _ = m.step(t0, null, false);
    try testing.expect(m.step(t0 + 600 * min, null, false).eql(.{}));
    // Na bandeja: afk desde a hora em que escondeu, sem virar ausente.
    const h = m.step(t0 + 601 * min, null, true);
    try testing.expect(!h.inactive and h.afk);
    try testing.expectEqual(t0 + 601 * min, h.since_ms);
    // Continua na bandeja: a hora não anda.
    try testing.expectEqual(t0 + 601 * min, m.step(t0 + 700 * min, null, true).since_ms);
    // Voltou: nada.
    try testing.expect(m.step(t0 + 701 * min, null, false).eql(.{}));
}

test "bandeja e sem mexer juntos: vale a hora mais antiga" {
    var m: Machine = .{};
    const t0: i64 = 5_000_000;
    _ = m.step(t0, 10 * min, false);
    // Escondeu na bandeja com 2 min: afk desde aí, ainda não ausente.
    var a = m.step(t0 + 2 * min, 10 * min, true);
    try testing.expect(a.afk and !a.inactive);
    try testing.expectEqual(t0 + 2 * min, a.since_ms);
    // Passou do tempo: ausente, e o since continua o da bandeja (o mais antigo).
    a = m.step(t0 + 11 * min, 10 * min, true);
    try testing.expect(a.afk and a.inactive);
    try testing.expectEqual(t0 + 2 * min, a.since_ms);
    // Mudou a opção para 30 min: deixa de estar ausente, mas segue na bandeja.
    a = m.step(t0 + 12 * min, 30 * min, true);
    try testing.expect(a.afk and !a.inactive);
}

test "o status que vai: só o online vira ausente; o escolhido à mão fica" {
    const idle: Away = .{ .inactive = true, .afk = true, .since_ms = 1 };
    try testing.expectEqual(types.Status.idle, shown(.online, idle));
    try testing.expectEqual(types.Status.dnd, shown(.dnd, idle));
    try testing.expectEqual(types.Status.offline, shown(.offline, idle));
    try testing.expectEqual(types.Status.idle, shown(.idle, idle));
    // Na bandeja mas mexendo: o status é o escolhido.
    const tray: Away = .{ .afk = true, .since_ms = 1 };
    try testing.expectEqual(types.Status.online, shown(.online, tray));
    try testing.expectEqual(types.Status.online, shown(.online, .{}));
    try testing.expectEqual(@as(i64, 0), (Away{ .since_ms = 5 }).since());
}
