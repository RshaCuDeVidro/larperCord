//! O que o Discord exige da conta antes de ela continuar (o `required_action` do READY e do
//! USER_REQUIRED_ACTION_UPDATE), e o "verifique a sua conta" de uma resposta da API (código
//! 40002). O app só avisa e leva a pessoa ao lugar certo: o e-mail nas Configurações →
//! Minha conta, o resto na página do Discord. Nada aqui tenta contornar o pedido.
//! Sem dependências (testado no `zig build test`).
const std = @import("std");

pub const Acao = enum(u8) {
    nenhuma,
    /// Aceitar de novo os Termos e a Política de Privacidade (não trava a conta).
    termos,
    captcha,
    email,
    email_de_novo,
    telefone,
    telefone_de_novo,
    email_ou_telefone,
    /// Uma resposta da API pediu a verificação (40002), sem dizer qual.
    verificar,
    /// Um valor que o app ainda não conhece: o Discord pede algo mesmo assim.
    outra,
};

/// O valor do Discord ("REQUIRE_VERIFIED_EMAIL"…). Vazio ou null: nada pedido.
pub fn deTexto(v: ?[]const u8) Acao {
    const s = v orelse return .nenhuma;
    if (s.len == 0) return .nenhuma;
    const Par = struct { []const u8, Acao };
    const tabela = [_]Par{
        .{ "AGREEMENTS", .termos },
        .{ "REQUIRE_CAPTCHA", .captcha },
        .{ "REQUIRE_VERIFIED_EMAIL", .email },
        .{ "REQUIRE_REVERIFIED_EMAIL", .email_de_novo },
        .{ "REQUIRE_VERIFIED_PHONE", .telefone },
        .{ "REQUIRE_REVERIFIED_PHONE", .telefone_de_novo },
        // Os "telefone, depois e-mail" e "um ou outro": o telefone resolve o primeiro passo
        // de todos, e o e-mail o de alguns. A página do Discord mostra o que falta.
        .{ "REQUIRE_VERIFIED_PHONE_THEN_EMAIL", .telefone },
        .{ "REQUIRE_VERIFIED_EMAIL_OR_VERIFIED_PHONE", .email_ou_telefone },
        .{ "REQUIRE_REVERIFIED_EMAIL_OR_VERIFIED_PHONE", .email_ou_telefone },
        .{ "REQUIRE_VERIFIED_EMAIL_OR_REVERIFIED_PHONE", .email_ou_telefone },
        .{ "REQUIRE_REVERIFIED_EMAIL_OR_REVERIFIED_PHONE", .email_ou_telefone },
    };
    for (tabela) |p| if (std.mem.eql(u8, s, p[0])) return p[1];
    return .outra;
}

/// Para onde o botão do aviso leva.
pub const Destino = enum {
    /// Configurações → Minha conta (trocar o e-mail, mandar a verificação de novo).
    minha_conta,
    /// A página do Discord no navegador (o telefone e o resto o app não faz).
    discord,
    /// Os Termos de Serviço no navegador.
    termos,
};

pub fn destino(a: Acao) Destino {
    return switch (a) {
        .email, .email_de_novo => .minha_conta,
        .termos => .termos,
        else => .discord,
    };
}

/// Trava a conta até resolver (os termos não travam: dá para fechar e seguir).
pub fn trava(a: Acao) bool {
    return a != .nenhuma and a != .termos;
}

/// Os endereços dos destinos no navegador (os de verdade, sem máscara).
pub const url_discord = "https://discord.com/channels/@me";
pub const url_termos = "https://discord.com/terms";

/// O aviso aparece? Some ao resolver e quando a pessoa fecha aquele pedido (um pedido
/// diferente depois aparece de novo).
pub fn mostra(atual: Acao, fechada: Acao) bool {
    return atual != .nenhuma and atual != fechada;
}

// --- Testes ------------------------------------------------------------------------------

const t = std.testing;

test "ação da conta: cada valor do Discord, o vazio e o desconhecido" {
    try t.expectEqual(Acao.nenhuma, deTexto(null));
    try t.expectEqual(Acao.nenhuma, deTexto(""));
    try t.expectEqual(Acao.termos, deTexto("AGREEMENTS"));
    try t.expectEqual(Acao.captcha, deTexto("REQUIRE_CAPTCHA"));
    try t.expectEqual(Acao.email, deTexto("REQUIRE_VERIFIED_EMAIL"));
    try t.expectEqual(Acao.email_de_novo, deTexto("REQUIRE_REVERIFIED_EMAIL"));
    try t.expectEqual(Acao.telefone, deTexto("REQUIRE_VERIFIED_PHONE"));
    try t.expectEqual(Acao.telefone_de_novo, deTexto("REQUIRE_REVERIFIED_PHONE"));
    try t.expectEqual(Acao.telefone, deTexto("REQUIRE_VERIFIED_PHONE_THEN_EMAIL"));
    try t.expectEqual(Acao.email_ou_telefone, deTexto("REQUIRE_VERIFIED_EMAIL_OR_VERIFIED_PHONE"));
    try t.expectEqual(Acao.email_ou_telefone, deTexto("REQUIRE_REVERIFIED_EMAIL_OR_REVERIFIED_PHONE"));
    // Um valor novo do Discord ainda pede algo: o aviso genérico, não o silêncio.
    try t.expectEqual(Acao.outra, deTexto("REQUIRE_SOMETHING_NEW"));
    try t.expectEqual(Acao.outra, deTexto("require_verified_email"));
}

test "ação da conta: para onde o botão leva e o que trava" {
    try t.expectEqual(Destino.minha_conta, destino(.email));
    try t.expectEqual(Destino.minha_conta, destino(.email_de_novo));
    try t.expectEqual(Destino.termos, destino(.termos));
    try t.expectEqual(Destino.discord, destino(.telefone));
    try t.expectEqual(Destino.discord, destino(.email_ou_telefone));
    try t.expectEqual(Destino.discord, destino(.captcha));
    try t.expectEqual(Destino.discord, destino(.verificar));
    try t.expectEqual(Destino.discord, destino(.outra));
    try t.expect(!trava(.termos));
    try t.expect(!trava(.nenhuma));
    try t.expect(trava(.telefone));
    try t.expect(trava(.verificar));
}

test "ação da conta: o aviso fechado volta só com outro pedido" {
    try t.expect(!mostra(.nenhuma, .nenhuma));
    try t.expect(mostra(.telefone, .nenhuma));
    try t.expect(!mostra(.telefone, .telefone));
    try t.expect(mostra(.email, .telefone));
}
