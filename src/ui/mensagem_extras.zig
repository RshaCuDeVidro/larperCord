//! Três detalhes da lista de mensagens (ui/comp_messages.zig) que não dependem da tela,
//! testados em `zig build test`:
//!
//!   - quando uma mensagem longa aparece recolhida e quanto dela fica à vista
//!     (Configurações → Recursos → Recolher mensagens longas);
//!   - quando o duplo clique responde (ou edita, na nossa) em vez de selecionar a palavra
//!     (Configurações → Recursos → Duplo clique responde);
//!   - o texto da dica do "(editado)", com a hora da edição no formato de quem lê.
const std = @import("std");
const i18n = @import("i18n.zig");

// --- Mensagem longa --------------------------------------------------------------------

/// Passou desta altura (em linhas de texto), a mensagem aparece recolhida.
pub const linhas_max: f32 = 18;
/// Um bloco de código com mais linhas que isto recolhe a mensagem, mesmo que as linhas de
/// código (mais baixas que as do texto) não passem de `linhas_max`.
pub const codigo_max: usize = 25;
/// Quanto da recolhida fica à vista, em linhas.
pub const linhas_vistas: f32 = 12;
/// Cortar para esconder menos que isto (em linhas) não vale o botão: fica inteira.
const sobra_min: f32 = 3;

/// A altura do texto que fica à vista na mensagem recolhida, ou null: ela aparece inteira.
/// `altura`: a do texto inteiro; `linha`: a de uma linha de texto; `maior_bloco`: as linhas
/// do maior bloco de código (`maiorBloco`).
pub fn corte(altura: f32, linha: f32, maior_bloco: usize) ?f32 {
    if (linha <= 0 or altura <= 0) return null;
    const alta = altura > linhas_max * linha + 0.5;
    if (!alta and maior_bloco <= codigo_max) return null;
    const vista = linhas_vistas * linha;
    if (altura - vista < sobra_min * linha) return null;
    return vista;
}

/// Quantas linhas tem o maior bloco de código (entre ```) do texto. A primeira linha do
/// bloco, a da linguagem (```zig), não conta; um bloco numa linha só (```x```) tem uma.
pub fn maiorBloco(texto: []const u8) usize {
    var maior: usize = 0;
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, texto, i, "```")) |a| {
        const ini = a + 3;
        const b = std.mem.indexOfPos(u8, texto, ini, "```") orelse break;
        const corpo = texto[ini..b];
        const quebras = std.mem.count(u8, corpo, "\n");
        const linhas = if (quebras == 0) 1 else quebras - 1 + @intFromBool(corpo[corpo.len - 1] != '\n');
        maior = @max(maior, linhas);
        i = b + 3;
    }
    return maior;
}

// --- Duplo clique ----------------------------------------------------------------------

pub const Duplo = enum { selecionar, responder, editar };

/// O que o duplo clique numa mensagem faz. A regra que não quebra a seleção de palavra:
/// em cima de uma palavra (`sobre_texto`: o mouse no trecho de texto de uma linha, ou numa
/// linha de bloco de código) ele continua selecionando a palavra, como sempre. Só fora do
/// texto, dentro da área do corpo da mensagem (`na_area`: o cabeçalho e as linhas do texto,
/// não os anexos, os cartões nem as reações) e sem nada clicável embaixo (quem chama já
/// descartou links, menções, botões e imagens: eles pegam o clique antes), ele responde, ou
/// edita, se a mensagem é nossa (`nossa`). `pode`: a mensagem aceita isso (enviada, não é de
/// sistema nem apagada, na janela principal).
pub fn duploClique(ligado: bool, sobre_texto: bool, na_area: bool, nossa: bool, pode: bool) Duplo {
    if (!ligado or sobre_texto or !na_area or !pode) return .selecionar;
    return if (nossa) .editar else .responder;
}

// --- "(editado)" -----------------------------------------------------------------------

/// A dica do "(editado)": "editado em 21/12 às 14:32" (com o ano, se não é o de agora), na
/// ordem de data do idioma e com a hora (`hora`) já no formato de 12 ou 24 horas de quem lê.
pub fn editadoEm(buf: []u8, dia: u32, mes: u32, ano: u32, mesmo_ano: bool, hora: []const u8) []const u8 {
    if (mesmo_ano) return i18n.fmt(buf, "editado em {d:0>2}/{d:0>2} às {s}", "edited on {1d:0>2}/{0d:0>2} at {2s}", .{ dia, mes, hora });
    return i18n.fmt(buf, "editado em {d:0>2}/{d:0>2}/{d} às {s}", "edited on {1d:0>2}/{0d:0>2}/{2d} at {3s}", .{ dia, mes, ano, hora });
}

const tt = std.testing;

test "mensagem longa: recolhe passando de 18 linhas ou com código de mais de 25, e não por pouco" {
    const l: f32 = 22;
    // Curta, e no limite: inteira.
    try tt.expectEqual(@as(?f32, null), corte(5 * l, l, 0));
    try tt.expectEqual(@as(?f32, null), corte(18 * l, l, 0));
    // Alta: as primeiras 12 linhas à vista.
    try tt.expectEqual(@as(?f32, 12 * l), corte(30 * l, l, 0));
    try tt.expectEqual(@as(?f32, 12 * l), corte(19 * l, l, 0));
    // Bloco de código comprido numa mensagem que não passa das 18 linhas de texto.
    try tt.expectEqual(@as(?f32, 12 * l), corte(17 * l, l, 26));
    try tt.expectEqual(@as(?f32, null), corte(17 * l, l, 25));
    // Esconderia menos de 3 linhas: não vale o botão.
    try tt.expectEqual(@as(?f32, null), corte(14 * l, l, 40));
    // Medida estranha (sem altura de linha): inteira.
    try tt.expectEqual(@as(?f32, null), corte(30 * l, 0, 0));
}

test "mensagem longa: as linhas do maior bloco de código" {
    try tt.expectEqual(@as(usize, 0), maiorBloco("sem código nenhum, nem `inline`"));
    try tt.expectEqual(@as(usize, 2), maiorBloco("olha:\n```zig\nconst a = 1;\nconst b = 2;\n```\nfim"));
    try tt.expectEqual(@as(usize, 2), maiorBloco("```\nx\ny```"));
    try tt.expectEqual(@as(usize, 1), maiorBloco("```uma linha só```"));
    try tt.expectEqual(@as(usize, 3), maiorBloco("```\na\n```\nentre\n```py\n1\n2\n3\n```"));
    // Bloco sem fechar: não conta (o markdown também não faz dele um bloco).
    try tt.expectEqual(@as(usize, 0), maiorBloco("```zig\na\nb\nc"));
}

test "duplo clique: palavra seleciona, espaço vazio responde ou edita" {
    // Em cima do texto, sempre a seleção da palavra.
    try tt.expectEqual(Duplo.selecionar, duploClique(true, true, true, false, true));
    try tt.expectEqual(Duplo.selecionar, duploClique(true, true, true, true, true));
    // Fora do texto, no corpo: responde na dos outros, edita na nossa.
    try tt.expectEqual(Duplo.responder, duploClique(true, false, true, false, true));
    try tt.expectEqual(Duplo.editar, duploClique(true, false, true, true, true));
    // Fora do corpo (anexo, cartão, reações), desligado ou mensagem que não aceita: nada novo.
    try tt.expectEqual(Duplo.selecionar, duploClique(true, false, false, false, true));
    try tt.expectEqual(Duplo.selecionar, duploClique(false, false, true, false, true));
    try tt.expectEqual(Duplo.selecionar, duploClique(true, false, true, true, false));
}

test "editado em: dia e mês na ordem do idioma, a hora como veio e o ano só se não é o de agora" {
    var b: [96]u8 = undefined;
    defer i18n.set("pt");
    i18n.set("pt");
    try tt.expectEqualStrings("editado em 21/12 às 14:32", editadoEm(&b, 21, 12, 2026, true, "14:32"));
    try tt.expectEqualStrings("editado em 03/01/2025 às 09:05", editadoEm(&b, 3, 1, 2025, false, "09:05"));
    i18n.set("en");
    try tt.expectEqualStrings("edited on 12/21 at 2:32 PM", editadoEm(&b, 21, 12, 2026, true, "2:32 PM"));
    try tt.expectEqualStrings("edited on 01/03/2025 at 9:05 AM", editadoEm(&b, 3, 1, 2025, false, "9:05 AM"));
    // As traduções põem cada número no lugar dele.
    i18n.set("ja");
    try tt.expectEqualStrings("12/21 14:32に編集", editadoEm(&b, 21, 12, 2026, true, "14:32"));
    try tt.expectEqualStrings("2025/01/03 09:05に編集", editadoEm(&b, 3, 1, 2025, false, "09:05"));
    i18n.set("ru");
    try tt.expectEqualStrings("изменено 21.12 в 14:32", editadoEm(&b, 21, 12, 2026, true, "14:32"));
    try tt.expectEqualStrings("изменено 03.01.2025 в 09:05", editadoEm(&b, 3, 1, 2025, false, "09:05"));
}
