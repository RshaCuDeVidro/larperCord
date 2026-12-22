//! Canais que o Discord esconde: desde novembro de 2026, um canal que você não pode ver
//! ainda chega pelo gateway, mas com o nome trocado por `__hidden__` (e a categoria por
//! `__HIDDEN__`) e a flag 1 << 17 nos `flags`. O id, o tipo, a posição e o pai continuam
//! certos; o resto não vale. O app oficial não mostra esses canais, e nós também não:
//! a rede (net/discord.zig) não guarda o canal escondido, e um CHANNEL_UPDATE escondido
//! de um canal que já estava aqui (perdeu o acesso) tira ele da lista. Quando o acesso
//! volta, o Discord manda o canal inteiro de novo num CHANNEL_UPDATE.
//!
//! Com "Mostrar canais ocultos" (Configurações → Recursos, desligado de começo), os
//! canais de VOZ escondidos (e as categorias escondidas, onde eles moram) ficam, marcados
//! (`hidden`), com o nome "Canal oculto" traduzido no lugar do `__hidden__`: a lista de
//! canais mostra só os que têm gente dentro (os estados de voz apontam para eles), com o
//! cadeado e quem está lá. Os de texto escondidos nunca entram.
//!
//! Alguém pode nos mover para um canal de voz escondido. Com a opção desligada ele não está
//! na lista: o app põe ele lá ao receber o nosso estado de voz (app.zig, `canalDaNossaCall`),
//! marcado como oculto, e a lista mostra o canal da nossa call com qualquer opção.
const std = @import("std");

pub const flag_escondido: i64 = 1 << 17;

/// A configuração, lida pela rede ao montar os canais (a interface grava a cada quadro).
pub var mostrar = std.atomic.Value(bool).init(false);

/// O que fazer com um canal que chegou: entra como sempre, entra marcado como oculto, ou
/// fica de fora.
pub const Destino = enum { normal, oculto, fora };

/// `kind_i` é o `type` do Discord: 2 (voz), 13 (palco) e 4 (categoria) ficam com a opção
/// ligada; o resto escondido (texto, fórum, anúncios) nunca.
pub fn destino(flags: ?i64, kind_i: i64, ligado: bool) Destino {
    if (!escondido(flags)) return .normal;
    if (!ligado) return .fora;
    return switch (kind_i) {
        2, 13, 4 => .oculto,
        else => .fora,
    };
}

/// O mesmo para um canal que chega com a gente na call dele (`nosso`): o de voz (ou palco)
/// nunca fica de fora, nem com a opção desligada. Alguém nos moveu para ele, ou o Discord
/// escondeu o canal com a gente dentro: o CHANNEL_UPDATE escondido tirava o canal da lista
/// (o mesmo que um CHANNEL_DELETE), e a gente sumia junto.
pub fn destinoNaCall(flags: ?i64, kind_i: i64, ligado: bool, nosso: bool) Destino {
    const d = destino(flags, kind_i, ligado);
    if (d == .fora and nosso and (kind_i == 2 or kind_i == 13)) return .oculto;
    return d;
}

test "o canal escondido da nossa call fica, como oculto" {
    const t = std.testing;
    const h: i64 = 1 << 17;
    try t.expectEqual(Destino.oculto, destinoNaCall(h, 2, false, true));
    try t.expectEqual(Destino.oculto, destinoNaCall(h, 13, false, true));
    try t.expectEqual(Destino.oculto, destinoNaCall(h, 2, true, true));
    // Os outros seguem a regra de sempre.
    try t.expectEqual(Destino.fora, destinoNaCall(h, 2, false, false));
    try t.expectEqual(Destino.fora, destinoNaCall(h, 0, false, true));
    try t.expectEqual(Destino.normal, destinoNaCall(0, 2, false, true));
}

/// Um canal de voz oculto aparece na lista? Só com a opção ligada e alguém dentro, ou
/// sendo o da nossa call (`nosso`), com qualquer opção.
pub fn aparece(oculto: bool, ligado: bool, pessoas: usize, nosso: bool) bool {
    if (!oculto or nosso) return true;
    return ligado and pessoas > 0;
}

test "canais ocultos: só os de voz com a opção ligada, e só com gente" {
    const t = std.testing;
    const h: i64 = 1 << 17;
    try t.expectEqual(Destino.normal, destino(0, 0, false));
    try t.expectEqual(Destino.normal, destino(null, 2, true));
    // Desligado: nenhum escondido entra.
    try t.expectEqual(Destino.fora, destino(h, 2, false));
    try t.expectEqual(Destino.fora, destino(h, 4, false));
    // Ligado: voz, palco e a categoria deles; texto, anúncios e fórum, não.
    try t.expectEqual(Destino.oculto, destino(h, 2, true));
    try t.expectEqual(Destino.oculto, destino(h, 13, true));
    try t.expectEqual(Destino.oculto, destino(h | 1, 4, true));
    try t.expectEqual(Destino.fora, destino(h, 0, true));
    try t.expectEqual(Destino.fora, destino(h, 5, true));
    try t.expectEqual(Destino.fora, destino(h, 15, true));
    // Na lista: o oculto vazio some; com alguém, aparece; o normal sempre.
    try t.expect(!aparece(true, true, 0, false));
    try t.expect(aparece(true, true, 2, false));
    try t.expect(!aparece(true, false, 2, false));
    try t.expect(aparece(false, false, 0, false));
    // O da nossa call (alguém nos moveu para ele): aparece com a opção desligada.
    try t.expect(aparece(true, false, 1, true));
    try t.expect(aparece(true, false, 0, true));
}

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
