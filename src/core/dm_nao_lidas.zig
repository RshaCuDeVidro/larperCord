//! As conversas não lidas que aparecem embaixo do botão das mensagens diretas, na barra de
//! servidores (ui/comp_rail.zig), como no Discord: as fotos de quem mandou, a mais recente
//! primeiro, e o total no selo vermelho do botão. Silenciada e pedido de mensagem não entram
//! (o Discord também não mostra). Aqui só a conta, sem Store nem tela: quem chama monta a
//! lista de `Fonte` com o que sabe de cada conversa.
const std = @import("std");
const types = @import("types.zig");
const Id = types.Id;

/// O que importa de uma DM ou grupo.
pub const Fonte = struct {
    id: Id,
    /// Não lida (o estado de leitura).
    unread: bool = false,
    /// Mensagens não lidas que contam no selo (numa DM, todas; core/filtros.zig).
    pings: u16 = 0,
    muted: bool = false,
    /// Pedido de mensagem ou spam: fica na aba dele.
    request: bool = false,
    /// A última mensagem (para a ordem: a mais nova primeiro).
    last: Id = 0,
};

/// Uma conversa na pilha, com o número do selo dela.
pub const Entrada = struct { id: Id, count: u16, last: Id };

pub const Resumo = struct {
    /// Quantas couberam em `out`.
    n: usize = 0,
    /// Quantas ficaram de fora do teto.
    mais: usize = 0,
    /// A soma dos selos de todas (as de fora do teto também): o selo do botão.
    total: u32 = 0,
};

/// A conversa entra na pilha?
pub fn entra(f: Fonte) bool {
    if (f.muted or f.request) return false;
    return f.unread or f.pings > 0;
}

/// Junta uma conversa de cada vez (sem lista do tamanho de todas as DMs da conta).
pub const Pilha = struct {
    out: []Entrada,
    r: Resumo = .{},

    pub fn add(p: *Pilha, f: Fonte) void {
        if (!entra(f)) return;
        const r = &p.r;
        const out = p.out;
        r.total +|= f.pings;
        const e: Entrada = .{ .id = f.id, .count = f.pings, .last = @max(f.last, f.id) };
        // Onde ela fica entre as que já estão (a mais nova em cima).
        var at: usize = r.n;
        while (at > 0 and out[at - 1].last < e.last) at -= 1;
        if (at >= out.len) {
            r.mais += 1;
            return;
        }
        if (r.n == out.len) {
            // Cheia: a mais velha sai para dar lugar.
            r.mais += 1;
        } else r.n += 1;
        var k = r.n - 1;
        while (k > at) : (k -= 1) out[k] = out[k - 1];
        out[at] = e;
    }
};

/// As não lidas de `src`, a mais recente primeiro, até `out.len` delas.
pub fn juntar(src: []const Fonte, out: []Entrada) Resumo {
    var p: Pilha = .{ .out = out };
    for (src) |f| p.add(f);
    return p.r;
}

test "dm não lidas: a mais nova primeiro, silenciada e pedido de fora, teto e total" {
    const src = [_]Fonte{
        .{ .id = 1, .unread = true, .pings = 2, .last = 100 },
        .{ .id = 2, .unread = false, .last = 500 },
        .{ .id = 3, .unread = true, .pings = 1, .last = 300 },
        .{ .id = 4, .unread = true, .pings = 7, .muted = true, .last = 900 },
        .{ .id = 5, .unread = true, .pings = 4, .request = true, .last = 800 },
        .{ .id = 6, .unread = true, .pings = 3, .last = 200 },
        // Sem o estado de não lida mas com selo (a conta chegou antes): entra.
        .{ .id = 7, .pings = 1, .last = 700 },
    };
    var out: [3]Entrada = undefined;
    const r = juntar(&src, &out);
    try std.testing.expectEqual(@as(usize, 3), r.n);
    try std.testing.expectEqual(@as(usize, 1), r.mais);
    // 2 + 1 + 3 + 1: as de fora do teto também contam.
    try std.testing.expectEqual(@as(u32, 7), r.total);
    try std.testing.expectEqual(@as(Id, 7), out[0].id);
    try std.testing.expectEqual(@as(Id, 3), out[1].id);
    try std.testing.expectEqual(@as(Id, 6), out[2].id);
    try std.testing.expectEqual(@as(u16, 3), out[2].count);
}

test "dm não lidas: nada não lido, nada na pilha" {
    const src = [_]Fonte{ .{ .id = 1, .last = 10 }, .{ .id = 2, .muted = true, .unread = true, .pings = 2 } };
    var out: [5]Entrada = undefined;
    const r = juntar(&src, &out);
    try std.testing.expectEqual(@as(usize, 0), r.n);
    try std.testing.expectEqual(@as(u32, 0), r.total);
}
