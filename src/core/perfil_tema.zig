//! As cores dos enfeites do perfil, sem desenho (dá para testar): o tema do perfil do
//! Nitro (as duas cores, o véu que o Discord põe por cima e o texto que dá para ler em
//! cima delas), o fundo de cada paleta de plaquinha e as cores do estilo do nome.
const std = @import("std");
const Rgba = @import("../theme/color.zig").Rgba;

/// O véu do Discord sobre as duas cores: 60% de preto no tema escuro e 60% de branco no
/// claro. Sem ele o cartão seria as cores cruas, e o texto quase nunca daria para ler.
pub const veu: f32 = 0.6;

/// Contraste mínimo do texto (WCAG AA) e o do que é só enfeite (datas, o "•").
pub const contraste_texto: f32 = 4.5;
pub const contraste_enfeite: f32 = 3.0;

/// As cores do cartão de um perfil com tema. `cima_cru`/`baixo_cru` são as que a pessoa
/// escolheu (a moldura); `cima`/`baixo`, com o véu (o fundo). O resto é o que se desenha
/// por cima: o texto e o fraco sempre legíveis nas duas pontas do degradê.
pub const Tema = struct {
    claro: bool,
    cima_cru: Rgba,
    baixo_cru: Rgba,
    cima: Rgba,
    baixo: Rgba,
    texto: Rgba,
    fraco: Rgba,
    apagado: Rgba,
    link: Rgba,
    /// Os blocos de dentro (atividade, a nota), os botões e chips, a borda e o hover.
    painel: Rgba,
    botao: Rgba,
    borda: Rgba,
    hover: Rgba,
};

/// Claro ou escuro pela média das duas cores (o brilho que o olho vê, sem linearizar):
/// o laranja vai para o claro, o vermelho puro para o escuro, como no Discord.
pub fn claro(cores: [2]u32) bool {
    return (Rgba.hex(cores[0]).luma() + Rgba.hex(cores[1]).luma()) / 2 > 0.5;
}

/// O tema de um perfil com as cores `cores` (0xRRGGBB, a de cima e a de baixo).
pub fn de(cores: [2]u32) Tema {
    const cl = claro(cores);
    const cima_cru = Rgba.hex(cores[0]);
    const baixo_cru = Rgba.hex(cores[1]);
    const alvo = if (cl) Rgba.white else Rgba.black;
    const cima = cima_cru.mix(alvo, veu);
    const baixo = baixo_cru.mix(alvo, veu);
    const fundos = [_]Rgba{ cima, baixo };
    const texto = legivel(if (cl) Rgba.hex(0x18191c) else Rgba.hex(0xf2f3f5), &fundos, contraste_texto, if (cl) Rgba.black else Rgba.white);
    const fraco = legivel(if (cl) Rgba.hex(0x4e5058) else Rgba.hex(0xb5bac1), &fundos, contraste_texto, texto);
    const apagado = legivel(if (cl) Rgba.hex(0x6d6f78) else Rgba.hex(0x949ba4), &fundos, contraste_enfeite, texto);
    const link = legivel(if (cl) Rgba.hex(0x005fb0) else Rgba.hex(0x00a8fc), &fundos, contraste_texto, texto);
    const tinta = if (cl) Rgba.black else Rgba.white;
    return .{
        .claro = cl,
        .cima_cru = cima_cru,
        .baixo_cru = baixo_cru,
        .cima = cima,
        .baixo = baixo,
        .texto = texto,
        .fraco = fraco,
        .apagado = apagado,
        .link = link,
        // Os blocos vão para o lado que aumenta o contraste (mais escuro no escuro).
        .painel = if (cl) Rgba.white.alpha(0.38) else Rgba.black.alpha(0.28),
        .botao = tinta.alpha(if (cl) 0.08 else 0.1),
        .borda = tinta.alpha(if (cl) 0.16 else 0.14),
        .hover = tinta.alpha(0.08),
    };
}

/// `cor` empurrada para `para` até ter `alvo` de contraste com todos os `fundos` (ou
/// chegar em `para`, que quem chama escolhe já legível).
pub fn legivel(cor: Rgba, fundos: []const Rgba, alvo: f32, para: Rgba) Rgba {
    var c = cor;
    var k: f32 = 0;
    while (k < 1) : (k += 0.1) {
        c = cor.mix(para, k);
        if (pior(c, fundos) >= alvo) return c;
    }
    return para;
}

/// O menor contraste de `cor` com os `fundos`.
pub fn pior(cor: Rgba, fundos: []const Rgba) f32 {
    var m: f32 = 21;
    for (fundos) |f| m = @min(m, cor.contrast(f));
    return m;
}

/// A cor do degradê de cima para baixo em `t` (0 em cima, 1 embaixo).
pub fn noDegrade(t: Tema, k: f32) Rgba {
    return t.cima.mix(t.baixo, std.math.clamp(k, 0, 1));
}

// --- Plaquinha ------------------------------------------------------------------------

/// O fundo de cada plaquinha (`collectibles.nameplate.palette`): a cor no tema escuro e
/// no claro, como o app oficial pinta. `none` (e a que não conhecemos) não tem fundo,
/// só a arte.
pub const Paleta = enum(u8) { none, crimson, berry, sky, teal, forest, bubble_gum, violet, cobalt, clover, lemon, white, black };

pub fn paleta(nome: []const u8) Paleta {
    inline for (@typeInfo(Paleta).@"enum".field_names, 0..) |f, i| if (std.mem.eql(u8, nome, f)) return @enumFromInt(i);
    return .none;
}

/// A cor do fundo da plaquinha (null = sem fundo).
pub fn corDaPaleta(p: Paleta, escuro: bool) ?u32 {
    const par: [2]u32 = switch (p) {
        .none => return null,
        .crimson => .{ 0x900007, 0xE7040F },
        .berry => .{ 0x893A99, 0xB11FCF },
        .sky => .{ 0x0080B7, 0x56CCFF },
        .teal => .{ 0x086460, 0x7DEED7 },
        .forest => .{ 0x2D5401, 0x6AA624 },
        .bubble_gum => .{ 0xDC3E97, 0xF957B3 },
        .violet => .{ 0x730BC8, 0x972FED },
        .cobalt => .{ 0x0131C2, 0x4278FF },
        .clover => .{ 0x047B20, 0x63CD5A },
        .lemon => .{ 0xF6CD12, 0xFED400 },
        .white => .{ 0xFFFFFF, 0xFFFFFF },
        .black => .{ 0x000000, 0x000000 },
    };
    return if (escuro) par[0] else par[1];
}

// --- Estilo do nome -------------------------------------------------------------------

/// Os efeitos do estilo do nome, com os números do Discord (`display_name_styles.effect_id`).
/// O de teste e o que não conhecemos ficam como cor sólida.
pub const EfeitoNome = enum(u8) { solido = 1, degrade = 2, neon = 3, toon = 4, pop = 5, brilho = 6, prisma = 7, gummy = 8 };

pub fn efeitoNome(id: u8) EfeitoNome {
    return if (id >= 1 and id <= 8) @enumFromInt(id) else .solido;
}

/// Quantas cores cada efeito leva no app oficial (o resto é ignorado ao desenhar).
pub fn coresDoEfeito(e: EfeitoNome) u8 {
    return switch (e) {
        .solido, .neon, .toon, .pop => 1,
        .degrade, .brilho, .prisma, .gummy => 2,
    };
}

/// As fontes do estilo do nome (`display_name_styles.font_id`), com o nome que o app
/// oficial mostra. As que ele aposentou (1, 2, 5 e 9) aparecem como a de sempre.
pub const FonteNome = enum(u8) { padrao = 11, sakura = 3, jellybean = 4, modern = 6, medieval = 7, bit8 = 8, vampyre = 10, tempo = 12, monkey_bars = 13, mainframe = 14, headbang = 15, journal = 16 };

pub fn fonteNome(id: u8) FonteNome {
    return std.enums.fromInt(FonteNome, id) orelse .padrao;
}

/// A ordem das fontes na escolha, como no app oficial.
pub const fontes_na_ordem = [_]FonteNome{ .padrao, .sakura, .jellybean, .modern, .medieval, .bit8, .vampyre, .tempo, .monkey_bars, .mainframe, .headbang, .journal };

/// A família de verdade de cada fonte (se estiver instalada e carregada, é ela que vai).
pub fn familiaDe(f: FonteNome) []const u8 {
    return switch (f) {
        .padrao => "",
        .sakura => "Cherry Bomb One",
        .jellybean => "Chicle",
        .modern => "MuseoModerno",
        .medieval => "Neo Castel",
        .bit8 => "Pixelify Sans",
        .vampyre => "Sinistre",
        .tempo => "Zilla Slab",
        .monkey_bars => "Playpen Sans",
        .mainframe => "Orbitron",
        .headbang => "New Rocker",
        .journal => "Kalam",
    };
}

/// A cor do nome em `t` (0 no começo, 1 no fim), passando por todas as `cores` em
/// distâncias iguais.
pub fn corNoNome(cores: []const u32, t: f32) Rgba {
    if (cores.len == 0) return Rgba.white;
    if (cores.len == 1) return Rgba.hex(cores[0]);
    const k = std.math.clamp(t, 0, 1) * @as(f32, @floatFromInt(cores.len - 1));
    const i: usize = @min(@as(usize, @intFromFloat(@floor(k))), cores.len - 2);
    return Rgba.hex(cores[i]).mix(Rgba.hex(cores[i + 1]), k - @as(f32, @floatFromInt(i)));
}

/// A cor do nome estilizado para ler num fundo: igual, ou puxada para `texto` até ter
/// contraste de enfeite (um nome preto num tema escuro some).
pub fn corDoNomeEm(cor: Rgba, fundo: Rgba, texto: Rgba) Rgba {
    return legivel(cor, &.{fundo}, contraste_enfeite, texto);
}

// --- Testes ---------------------------------------------------------------------------

fn hexOf(c: Rgba) u32 {
    const q = struct {
        fn f(x: f32) u32 {
            return @intFromFloat(std.math.clamp(x, 0, 1) * 255 + 0.5);
        }
    }.f;
    return (q(c.r) << 16) | (q(c.g) << 8) | q(c.b);
}

test "tema do perfil: claro ou escuro, o véu de 60% e o texto legível nas duas pontas" {
    // Escuro: azul-marinho e roxo. O véu preto deixa o fundo bem mais escuro.
    const esc = de(.{ 0x1f3a4d, 0x3b2a5e });
    try std.testing.expect(!esc.claro);
    try std.testing.expectEqual(@as(u32, 0x0c171f), hexOf(esc.cima));
    try std.testing.expect(esc.texto.luminance() > 0.8);
    // Claro: laranja e salmão. O véu é branco e o texto, escuro.
    const cl = de(.{ 0xffb02e, 0xf16e38 });
    try std.testing.expect(cl.claro);
    try std.testing.expect(cl.texto.luminance() < 0.05);
    try std.testing.expect(hexOf(cl.cima) != hexOf(cl.baixo));
    // O vermelho puro é escuro (brilho 0,21), o amarelo e o branco são claros.
    try std.testing.expect(!claro(.{ 0xff0000, 0xff0000 }));
    try std.testing.expect(claro(.{ 0xffff00, 0xffffff }));
    // Todo texto passa de 4,5 nas duas pontas; o enfeite, de 3.
    for ([_][2]u32{ .{ 0x1f3a4d, 0x3b2a5e }, .{ 0xffb02e, 0xf16e38 }, .{ 0x808080, 0x7f7f7f }, .{ 0x000000, 0xffffff }, .{ 0x00ff00, 0x0000ff }, .{ 0xff00ff, 0x101010 } }) |cores| {
        const t = de(cores);
        const fundos = [_]Rgba{ t.cima, t.baixo };
        for ([_]Rgba{ t.texto, t.fraco, t.link }) |c| try std.testing.expect(pior(c, &fundos) >= contraste_texto - 0.01);
        try std.testing.expect(pior(t.apagado, &fundos) >= contraste_enfeite - 0.01);
    }
}

test "legível: empurra até o contraste e nunca passa do alvo" {
    const fundo = [_]Rgba{Rgba.hex(0x202020)};
    // Cinza escuro em fundo escuro: vira algo bem mais claro.
    const c = legivel(Rgba.hex(0x303030), &fundo, 4.5, Rgba.white);
    try std.testing.expect(c.contrast(fundo[0]) >= 4.5);
    // Já legível: fica igual.
    const w = legivel(Rgba.hex(0xeeeeee), &fundo, 4.5, Rgba.white);
    try std.testing.expectEqual(@as(u32, 0xeeeeee), hexOf(w));
    // Impossível (o alvo é o próprio fundo): devolve o alvo.
    try std.testing.expectEqual(@as(u32, 0x202020), hexOf(legivel(Rgba.hex(0x202020), &fundo, 4.5, Rgba.hex(0x202020))));
}

test "paletas da plaquinha" {
    try std.testing.expectEqual(Paleta.bubble_gum, paleta("bubble_gum"));
    try std.testing.expectEqual(Paleta.none, paleta("custom_palette"));
    try std.testing.expectEqual(Paleta.none, paleta(""));
    try std.testing.expectEqual(@as(?u32, 0xDC3E97), corDaPaleta(.bubble_gum, true));
    try std.testing.expectEqual(@as(?u32, 0xF957B3), corDaPaleta(.bubble_gum, false));
    try std.testing.expectEqual(@as(?u32, null), corDaPaleta(.none, true));
}

test "estilo do nome: efeitos, fontes e as cores do degradê" {
    try std.testing.expectEqual(EfeitoNome.neon, efeitoNome(3));
    try std.testing.expectEqual(EfeitoNome.solido, efeitoNome(0));
    try std.testing.expectEqual(EfeitoNome.solido, efeitoNome(201));
    try std.testing.expectEqual(@as(u8, 2), coresDoEfeito(.degrade));
    try std.testing.expectEqual(FonteNome.bit8, fonteNome(8));
    // Aposentada e desconhecida: a de sempre.
    try std.testing.expectEqual(FonteNome.padrao, fonteNome(1));
    try std.testing.expectEqual(FonteNome.padrao, fonteNome(99));
    try std.testing.expectEqualStrings("Orbitron", familiaDe(.mainframe));
    // Duas cores: as pontas e o meio.
    const cores = [_]u32{ 0xff0000, 0x0000ff };
    try std.testing.expectEqual(@as(u32, 0xff0000), hexOf(corNoNome(&cores, 0)));
    try std.testing.expectEqual(@as(u32, 0x0000ff), hexOf(corNoNome(&cores, 1)));
    try std.testing.expectEqual(@as(u32, 0x800080), hexOf(corNoNome(&cores, 0.5)));
    // Três cores: o meio é a do meio, e fora de 0..1 fica nas pontas.
    const tres = [_]u32{ 0x000000, 0x00ff00, 0xffffff };
    try std.testing.expectEqual(@as(u32, 0x00ff00), hexOf(corNoNome(&tres, 0.5)));
    try std.testing.expectEqual(@as(u32, 0xffffff), hexOf(corNoNome(&tres, 7)));
    try std.testing.expectEqual(@as(u32, 0x000000), hexOf(corNoNome(&tres, -1)));
    try std.testing.expectEqual(@as(u32, 0x123456), hexOf(corNoNome(&.{0x123456}, 0.3)));
    // Nome preto num fundo escuro: puxado para o texto até dar 3:1.
    const fundo = Rgba.hex(0x1e1f22);
    try std.testing.expect(corDoNomeEm(Rgba.hex(0x000000), fundo, Rgba.white).contrast(fundo) >= 3);
}
