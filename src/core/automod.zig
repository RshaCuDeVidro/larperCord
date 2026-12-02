//! AutoMod do servidor: as regras (GET/POST/PATCH/DELETE
//! /guilds/{id}/auto-moderation/rules), os limites do Discord conferidos antes de
//! mandar e o corpo do pedido. Tudo puro e testado aqui; a leitura do JSON fica em
//! net/servidor_json.zig e a tela em ui/servidor_automod.zig. Só com "Gerenciar servidor".
//!
//! Os números e os limites são os do Discord (docs.discord.food, Auto Moderation).
const std = @import("std");
const types = @import("types.zig");
const conta = @import("conta.zig");
const Id = types.Id;

/// O que dispara a regra (`trigger_type`).
pub const Gatilho = enum(u8) {
    /// Palavras, expressões regulares e exceções.
    palavras = 1,
    /// Conteúdo suspeito de spam.
    spam = 3,
    /// As listas prontas do Discord (palavrões, conteúdo sexual, ofensas).
    predefinidas = 4,
    /// Menções demais numa mensagem (e a proteção contra raid de menções).
    mencoes = 5,
    /// Nome, apelido e "sobre mim" de quem entra ou muda o perfil.
    perfil = 6,

    /// `event_type`: o perfil é olhado quando a pessoa entra ou muda (2); o resto, ao
    /// mandar mensagem (1).
    pub fn evento(g: Gatilho) u8 {
        return if (g == .perfil) 2 else 1;
    }

    /// Quantas regras desse tipo o servidor pode ter.
    pub fn maximo(g: Gatilho) usize {
        return if (g == .palavras) 6 else 1;
    }

    pub fn temPalavras(g: Gatilho) bool {
        return g == .palavras or g == .perfil;
    }

    pub fn temPermitidas(g: Gatilho) bool {
        return g == .palavras or g == .perfil or g == .predefinidas;
    }

    /// A ação vale para esse gatilho? Castigo só em palavras e menções; o perfil bloqueia
    /// a pessoa (quarentena) em vez da mensagem.
    pub fn aceita(g: Gatilho, a: TipoAcao) bool {
        return switch (a) {
            .bloquear => g != .perfil,
            .alerta => true,
            .castigo => g == .palavras or g == .mencoes,
            .quarentena => g == .perfil,
        };
    }
};

/// As listas prontas (`presets`).
pub const Lista = enum(u8) { palavroes = 1, sexual = 2, ofensas = 3 };

pub const TipoAcao = enum(u8) { bloquear = 1, alerta = 2, castigo = 3, quarentena = 4 };

pub const Acao = struct {
    tipo: TipoAcao,
    /// Bloquear: a mensagem que quem foi bloqueado vê (`custom_message`; vazio = a padrão).
    texto: []const u8 = "",
    /// Alerta: onde o aviso cai.
    canal: Id = 0,
    /// Castigo: por quanto tempo (s).
    segundos: u32 = 0,
};

// --- Limites ---------------------------------------------------------------------------

pub const max_nome = 100;
pub const max_palavras = 1000;
pub const max_palavra = 60;
pub const max_regex = 10;
pub const max_regex_len = 260;
pub const max_permitidas = 100;
pub const max_permitidas_listas = 1000;
pub const max_mencoes: u8 = 50;
pub const max_mensagem = 150;
/// Castigo: até 4 semanas.
pub const max_castigo: u32 = 2_419_200;
pub const max_cargos_isentos = 20;
pub const max_canais_isentos = 50;

/// Os prazos de castigo que o Discord oferece (s).
pub const castigos = [_]u32{ 60, 300, 600, 3600, 86_400, 604_800 };

/// Uma regra. Textos e listas alocados com o mesmo alocador (ver `deinit`).
pub const Regra = struct {
    id: Id = 0,
    nome: []const u8 = "",
    criador: Id = 0,
    gatilho: Gatilho = .palavras,
    ligada: bool = true,
    palavras: []const []const u8 = &.{},
    regex: []const []const u8 = &.{},
    permitidas: []const []const u8 = &.{},
    /// As listas prontas ligadas (bit 1 << Lista).
    listas: u8 = 0,
    limite_mencoes: u8 = 0,
    anti_raid: bool = false,
    acoes: []const Acao = &.{},
    cargos_isentos: []const Id = &.{},
    canais_isentos: []const Id = &.{},

    pub fn temLista(r: *const Regra, l: Lista) bool {
        return r.listas & (@as(u8, 1) << @intCast(@intFromEnum(l))) != 0;
    }

    pub fn acao(r: *const Regra, t: TipoAcao) ?*const Acao {
        for (r.acoes) |*a| if (a.tipo == t) return a;
        return null;
    }

    pub fn deinit(r: Regra, gpa: std.mem.Allocator) void {
        if (r.nome.len > 0) gpa.free(r.nome);
        freeLista(gpa, r.palavras);
        freeLista(gpa, r.regex);
        freeLista(gpa, r.permitidas);
        for (r.acoes) |a| if (a.texto.len > 0) gpa.free(a.texto);
        if (r.acoes.len > 0) gpa.free(r.acoes);
        if (r.cargos_isentos.len > 0) gpa.free(r.cargos_isentos);
        if (r.canais_isentos.len > 0) gpa.free(r.canais_isentos);
    }
};

pub fn bitLista(l: Lista) u8 {
    return @as(u8, 1) << @intCast(@intFromEnum(l));
}

fn freeLista(gpa: std.mem.Allocator, l: []const []const u8) void {
    for (l) |s| gpa.free(s);
    if (l.len > 0) gpa.free(l);
}

pub fn freeRegras(gpa: std.mem.Allocator, list: []Regra) void {
    for (list) |r| r.deinit(gpa);
    if (list.len > 0) gpa.free(list);
}

fn copiaLista(gpa: std.mem.Allocator, l: []const []const u8) ![]const []const u8 {
    if (l.len == 0) return &.{};
    const out = try gpa.alloc([]const u8, l.len);
    var n: usize = 0;
    errdefer {
        for (out[0..n]) |x| gpa.free(x);
        gpa.free(out);
    }
    for (l) |x| {
        out[n] = try gpa.dupe(u8, x);
        n += 1;
    }
    return out;
}

/// Uma cópia funda (textos e listas novos com `gpa`).
pub fn copiar(gpa: std.mem.Allocator, r: *const Regra) !Regra {
    var c: Regra = r.*;
    c.nome = "";
    c.palavras = &.{};
    c.regex = &.{};
    c.permitidas = &.{};
    c.acoes = &.{};
    c.cargos_isentos = &.{};
    c.canais_isentos = &.{};
    errdefer c.deinit(gpa);
    if (r.nome.len > 0) c.nome = try gpa.dupe(u8, r.nome);
    c.palavras = try copiaLista(gpa, r.palavras);
    c.regex = try copiaLista(gpa, r.regex);
    c.permitidas = try copiaLista(gpa, r.permitidas);
    if (r.acoes.len > 0) {
        const acoes = try gpa.alloc(Acao, r.acoes.len);
        for (acoes, r.acoes) |*d, a| d.* = .{ .tipo = a.tipo, .canal = a.canal, .segundos = a.segundos };
        c.acoes = acoes;
        for (acoes, r.acoes) |*d, a| if (a.texto.len > 0) {
            d.texto = try gpa.dupe(u8, a.texto);
        };
    }
    if (r.cargos_isentos.len > 0) c.cargos_isentos = try gpa.dupe(Id, r.cargos_isentos);
    if (r.canais_isentos.len > 0) c.canais_isentos = try gpa.dupe(Id, r.canais_isentos);
    return c;
}

/// Uma lista digitada ("a, b, c" ou uma por linha) em itens: sem espaços nas pontas,
/// sem vazios e sem repetidos. `regex` separa só por linha (a vírgula é da expressão).
pub fn separar(gpa: std.mem.Allocator, texto: []const u8, regex: bool) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (out.items) |s| gpa.free(s);
        out.deinit(gpa);
    }
    var it = std.mem.tokenizeAny(u8, texto, if (regex) "\n\r" else ",\n\r");
    outer: while (it.next()) |p| {
        const t = std.mem.trim(u8, p, " \t");
        if (t.len == 0) continue;
        for (out.items) |o| if (std.mem.eql(u8, o, t)) continue :outer;
        try out.append(gpa, try gpa.dupe(u8, t));
    }
    return out.toOwnedSlice(gpa);
}

/// Os itens de volta em texto (", " ou uma por linha), para o campo de edição.
pub fn juntar(buf: []u8, l: []const []const u8, regex: bool) []const u8 {
    var n: usize = 0;
    for (l, 0..) |s, i| {
        const sep: []const u8 = if (i == 0) "" else if (regex) "\n" else ", ";
        if (n + sep.len + s.len > buf.len) break;
        @memcpy(buf[n..][0..sep.len], sep);
        n += sep.len;
        @memcpy(buf[n..][0..s.len], s);
        n += s.len;
    }
    return buf[0..n];
}

fn chars(s: []const u8) usize {
    return std.unicode.utf8CountCodepoints(s) catch s.len;
}

/// Por que a regra não pode ir (antes de mandar). null = pode.
pub const Problema = enum {
    sem_nome,
    nome_longo,
    sem_palavras,
    palavras_demais,
    palavra_longa,
    regex_demais,
    regex_longa,
    permitidas_demais,
    permitida_longa,
    sem_lista,
    mencoes_fora,
    sem_acao,
    acao_invalida,
    mensagem_longa,
    sem_canal_alerta,
    castigo_fora,
    cargos_demais,
    canais_demais,
    regras_demais,

    pub fn texto(p: Problema) struct { pt: []const u8, en: []const u8 } {
        return switch (p) {
            .sem_nome => .{ .pt = "Dê um nome à regra.", .en = "Give the rule a name." },
            .nome_longo => .{ .pt = "O nome passa de 100 caracteres.", .en = "The name is over 100 characters." },
            .sem_palavras => .{ .pt = "Ponha pelo menos uma palavra ou expressão regular.", .en = "Add at least one keyword or regular expression." },
            .palavras_demais => .{ .pt = "No máximo 1000 palavras.", .en = "At most 1000 keywords." },
            .palavra_longa => .{ .pt = "Cada palavra tem até 60 caracteres.", .en = "Each keyword is at most 60 characters." },
            .regex_demais => .{ .pt = "No máximo 10 expressões regulares.", .en = "At most 10 regular expressions." },
            .regex_longa => .{ .pt = "Cada expressão regular tem até 260 caracteres.", .en = "Each regular expression is at most 260 characters." },
            .permitidas_demais => .{ .pt = "Exceções demais (100 nesta regra, 1000 nas listas prontas).", .en = "Too many allowed words (100 in this rule, 1000 for preset lists)." },
            .permitida_longa => .{ .pt = "Cada exceção tem até 60 caracteres.", .en = "Each allowed word is at most 60 characters." },
            .sem_lista => .{ .pt = "Ligue pelo menos uma lista.", .en = "Turn on at least one list." },
            .mencoes_fora => .{ .pt = "O limite de menções vai de 1 a 50.", .en = "The mention limit is 1 to 50." },
            .sem_acao => .{ .pt = "Escolha pelo menos uma ação.", .en = "Pick at least one action." },
            .acao_invalida => .{ .pt = "Uma das ações não vale para este tipo de regra.", .en = "One of the actions isn't allowed for this kind of rule." },
            .mensagem_longa => .{ .pt = "A mensagem de bloqueio passa de 150 caracteres.", .en = "The block message is over 150 characters." },
            .sem_canal_alerta => .{ .pt = "Escolha o canal do alerta.", .en = "Pick the alert channel." },
            .castigo_fora => .{ .pt = "O castigo vai de 1 segundo a 4 semanas.", .en = "The timeout is 1 second to 4 weeks." },
            .cargos_demais => .{ .pt = "No máximo 20 cargos isentos.", .en = "At most 20 exempt roles." },
            .canais_demais => .{ .pt = "No máximo 50 canais isentos.", .en = "At most 50 exempt channels." },
            .regras_demais => .{ .pt = "O servidor já tem o máximo de regras deste tipo (6 de palavras, 1 das outras).", .en = "The server already has the most rules of this kind (6 keyword rules, 1 of the others)." },
        };
    }
};

fn listaOk(l: []const []const u8, max_itens: usize, max_len: usize) ?enum { demais, longa } {
    if (l.len > max_itens) return .demais;
    for (l) |s| if (s.len == 0 or chars(s) > max_len) return .longa;
    return null;
}

/// Confere a regra contra os limites do Discord. `outras`: quantas regras do mesmo tipo
/// o servidor já tem, sem contar esta (para uma nova).
pub fn validar(r: *const Regra, outras: usize) ?Problema {
    const nome = std.mem.trim(u8, r.nome, " \t\r\n");
    if (nome.len == 0) return .sem_nome;
    if (chars(nome) > max_nome) return .nome_longo;
    if (r.id == 0 and outras >= r.gatilho.maximo()) return .regras_demais;
    if (r.gatilho.temPalavras()) {
        if (r.palavras.len == 0 and r.regex.len == 0) return .sem_palavras;
        if (listaOk(r.palavras, max_palavras, max_palavra)) |e| return if (e == .demais) .palavras_demais else .palavra_longa;
        if (listaOk(r.regex, max_regex, max_regex_len)) |e| return if (e == .demais) .regex_demais else .regex_longa;
    }
    if (r.gatilho.temPermitidas()) {
        const max: usize = if (r.gatilho == .predefinidas) max_permitidas_listas else max_permitidas;
        if (listaOk(r.permitidas, max, max_palavra)) |e| return if (e == .demais) .permitidas_demais else .permitida_longa;
    }
    if (r.gatilho == .predefinidas and r.listas == 0) return .sem_lista;
    if (r.gatilho == .mencoes and (r.limite_mencoes == 0 or r.limite_mencoes > max_mencoes)) return .mencoes_fora;
    if (r.acoes.len == 0) return .sem_acao;
    for (r.acoes) |a| {
        if (!r.gatilho.aceita(a.tipo)) return .acao_invalida;
        switch (a.tipo) {
            .bloquear => if (chars(a.texto) > max_mensagem) return .mensagem_longa,
            .alerta => if (a.canal == 0) return .sem_canal_alerta,
            .castigo => if (a.segundos == 0 or a.segundos > max_castigo) return .castigo_fora,
            .quarentena => {},
        }
    }
    if (r.cargos_isentos.len > max_cargos_isentos) return .cargos_demais;
    if (r.canais_isentos.len > max_canais_isentos) return .canais_demais;
    return null;
}

// --- O corpo do pedido ---------------------------------------------------------------------

fn strings(out: *std.ArrayList(u8), gpa: std.mem.Allocator, l: []const []const u8) !void {
    try out.append(gpa, '[');
    for (l, 0..) |s, i| {
        if (i > 0) try out.append(gpa, ',');
        try conta.writeString(out, gpa, s);
    }
    try out.append(gpa, ']');
}

fn ids(out: *std.ArrayList(u8), gpa: std.mem.Allocator, l: []const Id) !void {
    try out.append(gpa, '[');
    for (l, 0..) |id, i| try out.print(gpa, "{s}\"{d}\"", .{ if (i > 0) "," else "", id });
    try out.append(gpa, ']');
}

/// Corpo do POST (regra nova, com o `trigger_type`) ou do PATCH (sem ele: o Discord não
/// deixa trocar o tipo de uma regra).
pub fn corpo(gpa: std.mem.Allocator, r: *const Regra) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "{\"name\":");
    try conta.writeString(&out, gpa, std.mem.trim(u8, r.nome, " \t\r\n"));
    try out.print(gpa, ",\"event_type\":{d}", .{r.gatilho.evento()});
    if (r.id == 0) try out.print(gpa, ",\"trigger_type\":{d}", .{@intFromEnum(r.gatilho)});
    try out.appendSlice(gpa, ",\"trigger_metadata\":{");
    switch (r.gatilho) {
        .palavras, .perfil => {
            try out.appendSlice(gpa, "\"keyword_filter\":");
            try strings(&out, gpa, r.palavras);
            try out.appendSlice(gpa, ",\"regex_patterns\":");
            try strings(&out, gpa, r.regex);
            try out.appendSlice(gpa, ",\"allow_list\":");
            try strings(&out, gpa, r.permitidas);
        },
        .predefinidas => {
            try out.appendSlice(gpa, "\"presets\":[");
            var first = true;
            for ([_]Lista{ .palavroes, .sexual, .ofensas }) |l| if (r.temLista(l)) {
                try out.print(gpa, "{s}{d}", .{ if (first) "" else ",", @intFromEnum(l) });
                first = false;
            };
            try out.appendSlice(gpa, "],\"allow_list\":");
            try strings(&out, gpa, r.permitidas);
        },
        .mencoes => try out.print(gpa, "\"mention_total_limit\":{d},\"mention_raid_protection_enabled\":{}", .{ r.limite_mencoes, r.anti_raid }),
        .spam => {},
    }
    try out.appendSlice(gpa, "},\"actions\":[");
    for (r.acoes, 0..) |a, i| {
        try out.print(gpa, "{s}{{\"type\":{d},\"metadata\":{{", .{ if (i > 0) "," else "", @intFromEnum(a.tipo) });
        switch (a.tipo) {
            .bloquear => if (a.texto.len > 0) {
                try out.appendSlice(gpa, "\"custom_message\":");
                try conta.writeString(&out, gpa, a.texto);
            },
            .alerta => try out.print(gpa, "\"channel_id\":\"{d}\"", .{a.canal}),
            .castigo => try out.print(gpa, "\"duration_seconds\":{d}", .{a.segundos}),
            .quarentena => {},
        }
        try out.appendSlice(gpa, "}}");
    }
    try out.print(gpa, "],\"enabled\":{},\"exempt_roles\":", .{r.ligada});
    try ids(&out, gpa, r.cargos_isentos);
    try out.appendSlice(gpa, ",\"exempt_channels\":");
    try ids(&out, gpa, r.canais_isentos);
    try out.append(gpa, '}');
    return out.toOwnedSlice(gpa);
}

/// Corpo do PATCH que só liga ou desliga.
pub fn corpoLigar(buf: []u8, on: bool) []const u8 {
    return std.fmt.bufPrint(buf, "{{\"enabled\":{}}}", .{on}) catch "";
}

/// Quantas regras de cada tipo há na lista (para o limite de criar).
pub fn contar(list: []const Regra, g: Gatilho, menos: Id) usize {
    var n: usize = 0;
    for (list) |r| {
        if (r.gatilho == g and r.id != menos) n += 1;
    }
    return n;
}

// --- Testes -----------------------------------------------------------------------------------

const testing = std.testing;

test "automod: separar e juntar listas" {
    const a = testing.allocator;
    const l = try separar(a, " spam , golpe,\n,golpe , pix grátis\n", false);
    defer freeLista(a, l);
    try testing.expectEqual(@as(usize, 3), l.len);
    try testing.expectEqualStrings("spam", l[0]);
    try testing.expectEqualStrings("pix grátis", l[2]);
    var b: [64]u8 = undefined;
    try testing.expectEqualStrings("spam, golpe, pix grátis", juntar(&b, l, false));
    // Expressão regular: a vírgula é dela.
    const rx = try separar(a, "a{1,3}\n  b+  \n", true);
    defer freeLista(a, rx);
    try testing.expectEqual(@as(usize, 2), rx.len);
    try testing.expectEqualStrings("a{1,3}", rx[0]);
    try testing.expectEqualStrings("a{1,3}\nb+", juntar(&b, rx, true));
}

test "automod: cópia funda" {
    const a = testing.allocator;
    const acoes = [_]Acao{ .{ .tipo = .bloquear, .texto = "não" }, .{ .tipo = .alerta, .canal = 4 } };
    const r: Regra = .{ .id = 3, .nome = "x", .palavras = &.{ "a", "b" }, .acoes = &acoes, .canais_isentos = &.{9} };
    const c = try copiar(a, &r);
    defer c.deinit(a);
    try testing.expect(c.nome.ptr != r.nome.ptr and c.palavras[1].ptr != r.palavras[1].ptr);
    try testing.expectEqualStrings("b", c.palavras[1]);
    try testing.expectEqualStrings("não", c.acoes[0].texto);
    try testing.expectEqual(@as(Id, 4), c.acoes[1].canal);
    try testing.expectEqualSlices(Id, &.{9}, c.canais_isentos);
}

test "automod: limites antes de mandar" {
    const bloq = [_]Acao{.{ .tipo = .bloquear }};
    var r: Regra = .{ .nome = "golpes", .gatilho = .palavras, .palavras = &.{"pix"}, .acoes = &bloq };
    try testing.expect(validar(&r, 0) == null);
    // A sexta de palavras ainda vai; a sétima não. Das outras, só uma.
    try testing.expect(validar(&r, 5) == null);
    try testing.expectEqual(Problema.regras_demais, validar(&r, 6).?);
    // Editar uma que já existe não conta como nova.
    r.id = 77;
    try testing.expect(validar(&r, 6) == null);
    r.id = 0;
    r.nome = "  ";
    try testing.expectEqual(Problema.sem_nome, validar(&r, 0).?);
    r.nome = "x";
    r.palavras = &.{};
    try testing.expectEqual(Problema.sem_palavras, validar(&r, 0).?);
    // Só a expressão regular já basta.
    r.regex = &.{"p[i1]x"};
    try testing.expect(validar(&r, 0) == null);
    const longa: [61]u8 = @splat('a');
    r.palavras = &.{&longa};
    try testing.expectEqual(Problema.palavra_longa, validar(&r, 0).?);
    r.palavras = &.{"ok"};
    const rx11: [11][]const u8 = @splat("a");
    r.regex = &rx11;
    try testing.expectEqual(Problema.regex_demais, validar(&r, 0).?);
    const rx_longa: [261]u8 = @splat('a');
    r.regex = &.{&rx_longa};
    try testing.expectEqual(Problema.regex_longa, validar(&r, 0).?);
    r.regex = &.{};
    const perm101: [101][]const u8 = @splat("a");
    r.permitidas = &perm101;
    try testing.expectEqual(Problema.permitidas_demais, validar(&r, 0).?);
    r.permitidas = &.{};
    // Ações: castigo só em palavras e menções, e com prazo.
    const castigo = [_]Acao{.{ .tipo = .castigo, .segundos = 60 }};
    r.acoes = &castigo;
    try testing.expect(validar(&r, 0) == null);
    const castigo_longo = [_]Acao{.{ .tipo = .castigo, .segundos = max_castigo + 1 }};
    r.acoes = &castigo_longo;
    try testing.expectEqual(Problema.castigo_fora, validar(&r, 0).?);
    const alerta = [_]Acao{.{ .tipo = .alerta }};
    r.acoes = &alerta;
    try testing.expectEqual(Problema.sem_canal_alerta, validar(&r, 0).?);
    const msg_longa: [151]u8 = @splat('x');
    const msg = [_]Acao{.{ .tipo = .bloquear, .texto = &msg_longa }};
    r.acoes = &msg;
    try testing.expectEqual(Problema.mensagem_longa, validar(&r, 0).?);
    r.acoes = &.{};
    try testing.expectEqual(Problema.sem_acao, validar(&r, 0).?);
    // Spam não castiga; perfil não bloqueia mensagem, põe em quarentena.
    var s: Regra = .{ .nome = "spam", .gatilho = .spam, .acoes = &castigo };
    try testing.expectEqual(Problema.acao_invalida, validar(&s, 0).?);
    s.acoes = &bloq;
    try testing.expect(validar(&s, 0) == null);
    try testing.expectEqual(Problema.regras_demais, validar(&s, 1).?);
    const quar = [_]Acao{.{ .tipo = .quarentena }};
    var pf: Regra = .{ .nome = "perfil", .gatilho = .perfil, .palavras = &.{"golpe"}, .acoes = &bloq };
    try testing.expectEqual(Problema.acao_invalida, validar(&pf, 0).?);
    pf.acoes = &quar;
    try testing.expect(validar(&pf, 0) == null);
    // Listas prontas: pelo menos uma; exceções até 1000.
    var lp: Regra = .{ .nome = "listas", .gatilho = .predefinidas, .acoes = &bloq };
    try testing.expectEqual(Problema.sem_lista, validar(&lp, 0).?);
    lp.listas = bitLista(.ofensas);
    lp.permitidas = &perm101;
    try testing.expect(validar(&lp, 0) == null);
    // Menções: de 1 a 50.
    var mn: Regra = .{ .nome = "menções", .gatilho = .mencoes, .acoes = &bloq };
    try testing.expectEqual(Problema.mencoes_fora, validar(&mn, 0).?);
    mn.limite_mencoes = 51;
    try testing.expectEqual(Problema.mencoes_fora, validar(&mn, 0).?);
    mn.limite_mencoes = 20;
    try testing.expect(validar(&mn, 0) == null);
    const cargos21: [21]Id = @splat(1);
    mn.cargos_isentos = &cargos21;
    try testing.expectEqual(Problema.cargos_demais, validar(&mn, 0).?);
}

test "automod: o corpo do pedido" {
    const a = testing.allocator;
    const acoes = [_]Acao{
        .{ .tipo = .bloquear, .texto = "sem \"golpe\" aqui" },
        .{ .tipo = .alerta, .canal = 42 },
        .{ .tipo = .castigo, .segundos = 600 },
    };
    const r: Regra = .{ .nome = " golpes ", .gatilho = .palavras, .palavras = &.{ "pix", "grátis" }, .regex = &.{"p[i1]x"}, .permitidas = &.{"pixel"}, .acoes = &acoes, .cargos_isentos = &.{7}, .canais_isentos = &.{ 8, 9 } };
    const b = try corpo(a, &r);
    defer a.free(b);
    try testing.expectEqualStrings("{\"name\":\"golpes\",\"event_type\":1,\"trigger_type\":1,\"trigger_metadata\":{\"keyword_filter\":[\"pix\",\"grátis\"],\"regex_patterns\":[\"p[i1]x\"],\"allow_list\":[\"pixel\"]},\"actions\":[{\"type\":1,\"metadata\":{\"custom_message\":\"sem \\\"golpe\\\" aqui\"}},{\"type\":2,\"metadata\":{\"channel_id\":\"42\"}},{\"type\":3,\"metadata\":{\"duration_seconds\":600}}],\"enabled\":true,\"exempt_roles\":[\"7\"],\"exempt_channels\":[\"8\",\"9\"]}", b);
    // Editar: sem o tipo. Listas prontas e menções com os campos delas; perfil é evento 2.
    const bloq = [_]Acao{.{ .tipo = .bloquear }};
    const lp: Regra = .{ .id = 5, .nome = "listas", .gatilho = .predefinidas, .listas = bitLista(.palavroes) | bitLista(.ofensas), .acoes = &bloq, .ligada = false };
    const b2 = try corpo(a, &lp);
    defer a.free(b2);
    try testing.expectEqualStrings("{\"name\":\"listas\",\"event_type\":1,\"trigger_metadata\":{\"presets\":[1,3],\"allow_list\":[]},\"actions\":[{\"type\":1,\"metadata\":{}}],\"enabled\":false,\"exempt_roles\":[],\"exempt_channels\":[]}", b2);
    const mn: Regra = .{ .nome = "m", .gatilho = .mencoes, .limite_mencoes = 20, .anti_raid = true, .acoes = &bloq };
    const b3 = try corpo(a, &mn);
    defer a.free(b3);
    try testing.expect(std.mem.indexOf(u8, b3, "\"trigger_metadata\":{\"mention_total_limit\":20,\"mention_raid_protection_enabled\":true}") != null);
    const quar = [_]Acao{.{ .tipo = .quarentena }};
    const pf: Regra = .{ .nome = "p", .gatilho = .perfil, .palavras = &.{"x"}, .acoes = &quar };
    const b4 = try corpo(a, &pf);
    defer a.free(b4);
    try testing.expect(std.mem.indexOf(u8, b4, "\"event_type\":2,\"trigger_type\":6") != null);
    try testing.expect(std.mem.indexOf(u8, b4, "{\"type\":4,\"metadata\":{}}") != null);
    var lb: [32]u8 = undefined;
    try testing.expectEqualStrings("{\"enabled\":false}", corpoLigar(&lb, false));
    const list = [_]Regra{ .{ .id = 1, .gatilho = .palavras }, .{ .id = 2, .gatilho = .palavras }, .{ .id = 3, .gatilho = .spam } };
    try testing.expectEqual(@as(usize, 2), contar(&list, .palavras, 0));
    try testing.expectEqual(@as(usize, 1), contar(&list, .palavras, 2));
}
