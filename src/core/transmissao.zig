//! Assistir a transmissão de alguém da call (Go Live): o pedido da tela, o que a rede conta
//! (net/transmissao_net.zig, pelo gateway principal e pela segunda conexão de voz) e a
//! situação que a tela mostra. Uma transmissão de cada vez, como no cliente oficial sem
//! Nitro. O estado fica no Store (`tr`).
const std = @import("std");
const Id = @import("types.zig").Id;

/// De quem é a transmissão e em que call (`guild` 0: DM ou grupo).
pub const Alvo = struct { guild: Id = 0, channel: Id, user: Id };

pub const Cmd = union(enum) {
    assistir: Alvo,
    parar,
};

/// Por que acabou (o `reason` do STREAM_DELETE, ou a conexão que caiu).
pub const Motivo = enum(u8) { pedido, acabou, cheia, sem_permissao, limite, caiu, outro };

pub const Situacao = enum(u8) {
    nenhuma,
    /// O op 20 saiu; esperando o STREAM_CREATE e o servidor.
    pedindo,
    /// A conexão de voz da transmissão está abrindo (ou voltando).
    conectando,
    assistindo,
    /// Acabou sem a gente pedir (`motivo` diz por quê); a tela mostra até fechar.
    acabou,
};

pub const Event = union(enum) {
    situacao: struct { user: Id, s: Situacao, motivo: Motivo = .outro },
    espectadores: struct { user: Id, n: u16, pausada: bool },
};

pub const Estado = struct {
    alvo: Alvo = .{ .channel = 0, .user = 0 },
    situacao: Situacao = .nenhuma,
    espectadores: u16 = 0,
    pausada: bool = false,
    motivo: Motivo = .outro,

    /// Assistindo ou a caminho (a tela da transmissão aparece).
    pub fn ativa(e: *const Estado) bool {
        return switch (e.situacao) {
            .pedindo, .conectando, .assistindo, .acabou => true,
            .nenhuma => false,
        };
    }

    /// A transmissão de `user` é a que estamos vendo (ou pedindo)?
    pub fn de(e: *const Estado, user: Id) bool {
        return e.ativa() and e.situacao != .acabou and e.alvo.user == user;
    }

    /// O pedido saiu da tela.
    pub fn pedir(e: *Estado, alvo: Alvo) void {
        e.* = .{ .alvo = alvo, .situacao = .pedindo };
    }

    pub fn fechar(e: *Estado) void {
        e.* = .{};
    }

    pub fn apply(e: *Estado, ev: Event) void {
        switch (ev) {
            .situacao => |s| {
                // De outra transmissão (a anterior terminando de fechar): não é com esta.
                if (s.user != e.alvo.user and e.situacao != .nenhuma) return;
                if (s.s == .nenhuma) return e.fechar();
                // Acabou depois de fechada pela pessoa: fica fechada.
                if (e.situacao == .nenhuma) return;
                e.situacao = s.s;
                if (s.s == .acabou) e.motivo = s.motivo;
            },
            .espectadores => |x| {
                if (x.user != e.alvo.user or !e.ativa()) return;
                e.espectadores = x.n;
                e.pausada = x.pausada;
            },
        }
    }
};

const t = std.testing;

test "transmissão: pedir, conectar, assistir, acabar e fechar" {
    var e: Estado = .{};
    try t.expect(!e.ativa());
    e.pedir(.{ .guild = 1, .channel = 2, .user = 3 });
    try t.expect(e.ativa() and e.de(3) and !e.de(4));
    e.apply(.{ .situacao = .{ .user = 3, .s = .conectando } });
    e.apply(.{ .espectadores = .{ .user = 3, .n = 4, .pausada = false } });
    e.apply(.{ .situacao = .{ .user = 3, .s = .assistindo } });
    try t.expectEqual(Situacao.assistindo, e.situacao);
    try t.expectEqual(@as(u16, 4), e.espectadores);
    // De outra pessoa: ignorado.
    e.apply(.{ .espectadores = .{ .user = 9, .n = 99, .pausada = true } });
    try t.expectEqual(@as(u16, 4), e.espectadores);
    e.apply(.{ .situacao = .{ .user = 3, .s = .acabou, .motivo = .cheia } });
    try t.expect(e.ativa() and !e.de(3));
    try t.expectEqual(Motivo.cheia, e.motivo);
    e.fechar();
    try t.expect(!e.ativa());
    // A conexão que fecha depois: continua fechada.
    e.apply(.{ .situacao = .{ .user = 3, .s = .acabou, .motivo = .caiu } });
    try t.expect(!e.ativa());
}
