//! Assistir a transmissão de alguém da call (Go Live): o pedido da tela, o que a rede conta
//! (net/transmissao_net.zig, pelo gateway principal e pela segunda conexão de voz) e a
//! situação que a tela mostra. Uma transmissão de cada vez, como no cliente oficial sem
//! Nitro. O estado fica no Store (`tr`).
//!
//! E a nossa (`nossa`): transmitir a tela para a call, com quantos assistem, pausar e
//! encerrar. As duas andam separadas (dá para transmitir e assistir a de alguém).
//!
//! E as miniaturas das transmissões dos outros (`miniaturas`, core/miniatura.zig).
const std = @import("std");
const Id = @import("types.zig").Id;
const miniatura = @import("miniatura.zig");

/// De quem é a transmissão e em que call (`guild` 0: DM ou grupo).
pub const Alvo = struct { guild: Id = 0, channel: Id, user: Id };

pub const Cmd = union(enum) {
    assistir: Alvo,
    parar,
    /// A nossa tela (`user` somos nós): começar (a captura já escolheu a tela), pausar ou
    /// voltar (op 22) e encerrar (op 19).
    transmitir: Alvo,
    pausar: bool,
    encerrar,
    /// O endereço da miniatura da transmissão de alguém (GET /streams/{chave}/preview):
    /// só quando a tela mostra a prévia (core/miniatura.zig).
    miniatura: Alvo,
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
    nossa: struct { s: SituacaoNossa, motivo: Motivo = .outro },
    nossa_espectadores: struct { n: u16, pausada: bool },
    /// A resposta do pedido da miniatura: o endereço da imagem (do c_allocator; o Store
    /// fica com ele) ou null (não veio), e quando chegou (ms do relógio de parede).
    miniatura: struct { alvo: Alvo, url: ?[]u8, ms: i64 },
};

pub const SituacaoNossa = enum(u8) {
    nenhuma,
    /// O op 18 saiu; esperando o STREAM_CREATE e o servidor.
    pedindo,
    /// A conexão de voz da transmissão está abrindo (ou voltando).
    conectando,
    ao_vivo,
    /// Acabou sem a gente pedir (`motivo`); a barra mostra até fechar.
    acabou,
};

/// A nossa transmissão.
pub const Nossa = struct {
    alvo: Alvo = .{ .channel = 0, .user = 0 },
    situacao: SituacaoNossa = .nenhuma,
    espectadores: u16 = 0,
    pausada: bool = false,
    motivo: Motivo = .outro,

    /// Transmitindo ou a caminho.
    pub fn ativa(n: *const Nossa) bool {
        return switch (n.situacao) {
            .pedindo, .conectando, .ao_vivo => true,
            .nenhuma, .acabou => false,
        };
    }

    pub fn pedir(n: *Nossa, alvo: Alvo) void {
        n.* = .{ .alvo = alvo, .situacao = .pedindo };
    }

    pub fn fechar(n: *Nossa) void {
        n.* = .{};
    }

    pub fn apply(n: *Nossa, ev: Event) void {
        switch (ev) {
            .nossa => |x| {
                if (x.s == .nenhuma) return n.fechar();
                // Acabou depois de encerrada aqui: fica encerrada.
                if (n.situacao == .nenhuma) return;
                n.situacao = x.s;
                if (x.s == .acabou) {
                    n.motivo = x.motivo;
                    n.pausada = false;
                }
            },
            .nossa_espectadores => |x| {
                if (!n.ativa()) return;
                n.espectadores = x.n;
                n.pausada = x.pausada;
            },
            else => {},
        }
    }
};

pub const Estado = struct {
    alvo: Alvo = .{ .channel = 0, .user = 0 },
    situacao: Situacao = .nenhuma,
    espectadores: u16 = 0,
    pausada: bool = false,
    motivo: Motivo = .outro,
    nossa: Nossa = .{},
    miniaturas: miniatura.Miniaturas = .{},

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
        const nossa = e.nossa;
        const mini = e.miniaturas;
        e.* = .{ .alvo = alvo, .situacao = .pedindo, .nossa = nossa, .miniaturas = mini };
    }

    /// Para de assistir (a nossa continua).
    pub fn fechar(e: *Estado) void {
        const nossa = e.nossa;
        const mini = e.miniaturas;
        e.* = .{ .nossa = nossa, .miniaturas = mini };
    }

    /// Saímos da call: as duas acabam (as miniaturas ficam: a lista dos canais de voz
    /// continua mostrando quem transmite).
    pub fn fecharTudo(e: *Estado) void {
        const mini = e.miniaturas;
        e.* = .{ .miniaturas = mini };
    }

    pub fn apply(e: *Estado, ev: Event) void {
        switch (ev) {
            .nossa, .nossa_espectadores => e.nossa.apply(ev),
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
            .miniatura => |x| e.miniaturas.chegou(x.alvo, x.url, x.ms),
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

test "transmissão nossa: pedir, ao vivo, quantos assistem, pausar, acabar e fechar" {
    var e: Estado = .{};
    e.nossa.pedir(.{ .guild = 1, .channel = 2, .user = 9 });
    try t.expect(e.nossa.ativa());
    // Assistir a de outro não mexe na nossa, nem o fechar dela.
    e.pedir(.{ .guild = 1, .channel = 2, .user = 3 });
    e.fechar();
    try t.expect(e.nossa.ativa() and !e.ativa());
    e.apply(.{ .nossa = .{ .s = .conectando } });
    e.apply(.{ .nossa = .{ .s = .ao_vivo } });
    e.apply(.{ .nossa_espectadores = .{ .n = 3, .pausada = true } });
    try t.expectEqual(SituacaoNossa.ao_vivo, e.nossa.situacao);
    try t.expect(e.nossa.pausada and e.nossa.espectadores == 3);
    // Os espectadores da de outro não são os nossos.
    e.apply(.{ .espectadores = .{ .user = 9, .n = 50, .pausada = false } });
    try t.expectEqual(@as(u16, 3), e.nossa.espectadores);
    e.apply(.{ .nossa = .{ .s = .acabou, .motivo = .sem_permissao } });
    try t.expect(!e.nossa.ativa() and !e.nossa.pausada);
    try t.expectEqual(Motivo.sem_permissao, e.nossa.motivo);
    e.apply(.{ .nossa = .{ .s = .nenhuma } });
    try t.expectEqual(SituacaoNossa.nenhuma, e.nossa.situacao);
    // Encerrada aqui: o fim que chega depois não reabre.
    e.apply(.{ .nossa = .{ .s = .acabou, .motivo = .caiu } });
    try t.expectEqual(SituacaoNossa.nenhuma, e.nossa.situacao);
    e.nossa.pedir(.{ .channel = 2, .user = 9 });
    e.fecharTudo();
    try t.expect(!e.nossa.ativa());
}
