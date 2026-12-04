//! Canais que o Discord esconde: desde novembro de 2026, um canal que você não pode ver
//! ainda chega pelo gateway, mas com o nome trocado por `__hidden__` (e a categoria por
//! `__HIDDEN__`) e a flag 1 << 17 nos `flags`. O id, o tipo, a posição e o pai continuam
//! certos; o resto não vale. O app oficial não mostra esses canais, e nós também não:
//! a rede (net/discord.zig) não guarda o canal escondido, e um CHANNEL_UPDATE escondido
//! de um canal que já estava aqui (perdeu o acesso) tira ele da lista. Quando o acesso
//! volta, o Discord manda o canal inteiro de novo num CHANNEL_UPDATE.
const std = @import("std");

pub const flag_escondido: i64 = 1 << 17;

/// O `flags` de um canal diz que o Discord escondeu ele de você?
pub fn escondido(flags: ?i64) bool {
    const f = flags orelse return false;
    return f & flag_escondido != 0;
}

test "canal escondido pela flag 1 << 17, não pelo nome" {
    const t = std.testing;
    try t.expect(escondido(1 << 17));
    try t.expect(escondido((1 << 17) | (1 << 4)));
    try t.expect(!escondido(null));
    try t.expect(!escondido(0));
    // A flag de canal fixado no fórum (1 << 1) e a de exigir tag (1 << 4) não escondem.
    try t.expect(!escondido(1 << 1));
    try t.expect(!escondido(1 << 4));
}
