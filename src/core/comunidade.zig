//! O lado de quem administra a Comunidade: a tela de boas-vindas (PATCH
//! /guilds/{id}/welcome-screen), a triagem de regras (PATCH
//! /guilds/{id}/member-verification, o campo TERMS com a lista de regras) e o editor
//! das boas-vindas com perguntas (PUT /guilds/{id}/onboarding: os canais padrão e as
//! perguntas, cada opção dando cargos e canais). O que quem entra vê e responde fica
//! em core/entrada.zig; aqui só se monta e confere o que o dono manda.
//!
//! Os limites (docs.discord.food, Guild): tela com descrição de até 140 e até 5
//! canais, cada um com descrição de 1 a 50; triagem com descrição de até 300 e até 16
//! regras de até 300; nas boas-vindas, pelo menos um canal padrão onde o @everyone
//! escreve. O número de perguntas (15) e de opções (50) e o tamanho dos títulos (100
//! na pergunta, 50 na opção, descrição de 100) são os do cliente oficial.
//!
//! Os formulários guardam o texto em buffers fixos (a interface edita ali mesmo).
const std = @import("std");
const types = @import("types.zig");
const conta = @import("conta.zig");
const Id = types.Id;

pub const Texto = struct { pt: []const u8, en: []const u8 };

pub fn txt(buf: []const u8) []const u8 {
    return std.mem.trim(u8, std.mem.sliceTo(buf, 0), " \t\r\n");
}

fn caracteres(s: []const u8) usize {
    return std.unicode.utf8CountCodepoints(s) catch s.len;
}

pub fn copia(buf: []u8, s: []const u8) void {
    @memset(buf, 0);
    var n = @min(s.len, buf.len - 1);
    while (n > 0 and n < s.len and s[n] & 0xC0 == 0x80) n -= 1;
    @memcpy(buf[0..n], s[0..n]);
}

/// Um emoji comum digitado (sem letras nem espaços do ASCII), como no ícone de cargo.
pub fn emojiOk(s_in: []const u8) bool {
    const s = std.mem.trim(u8, s_in, " \t\r\n");
    if (s.len == 0) return true;
    if (s.len > 32) return false;
    if (s[0] < 0x80 and !((std.ascii.isDigit(s[0]) or s[0] == '#' or s[0] == '*') and s.len > 1 and s[1] >= 0x80)) return false;
    for (s[1..]) |ch| if (std.ascii.isAlphanumeric(ch) or ch == ' ') return false;
    _ = std.unicode.utf8CountCodepoints(s) catch return false;
    return true;
}

fn idOuNull(out: *std.ArrayList(u8), gpa: std.mem.Allocator, id: Id) !void {
    if (id == 0) try out.appendSlice(gpa, "null") else try out.print(gpa, "\"{d}\"", .{id});
}

fn textoOuNull(out: *std.ArrayList(u8), gpa: std.mem.Allocator, s: []const u8) !void {
    if (s.len == 0) try out.appendSlice(gpa, "null") else try conta.writeString(out, gpa, s);
}

/// `"emoji_id":…,"emoji_name":…` (o do servidor ganha do comum).
fn emojiCampos(out: *std.ArrayList(u8), gpa: std.mem.Allocator, id: Id, nome: []const u8) !void {
    try out.appendSlice(gpa, "\"emoji_id\":");
    try idOuNull(out, gpa, id);
    try out.appendSlice(gpa, ",\"emoji_name\":");
    try textoOuNull(out, gpa, if (id != 0) "" else nome);
}

fn ids(out: *std.ArrayList(u8), gpa: std.mem.Allocator, list: []const Id) !void {
    try out.append(gpa, '[');
    for (list, 0..) |id, i| try out.print(gpa, "{s}\"{d}\"", .{ if (i > 0) "," else "", id });
    try out.append(gpa, ']');
}

// --- Tela de boas-vindas ------------------------------------------------------------------

pub const max_desc_tela = 140;
pub const max_canais_tela = 5;
pub const max_desc_canal_tela = 50;

pub const CanalTela = struct {
    canal: Id = 0,
    descricao: [max_desc_canal_tela * 4 + 1]u8 = @splat(0),
    emoji: [33]u8 = @splat(0),
    /// Emoji do servidor que veio (fica enquanto o campo do emoji comum está vazio).
    emoji_id: Id = 0,
};

pub const Tela = struct {
    ligada: bool = false,
    descricao: [max_desc_tela * 4 + 1]u8 = @splat(0),
    canais: [max_canais_tela]CanalTela = @splat(.{}),
    n: u8 = 0,

    pub fn lista(tl: *const Tela) []const CanalTela {
        return tl.canais[0..tl.n];
    }
};

pub const ProblemaTela = enum {
    descricao,
    sem_canais,
    canal_vazio,
    canal_repetido,
    desc_canal,
    emoji,

    pub fn texto(p: ProblemaTela) Texto {
        return switch (p) {
            .descricao => .{ .pt = "A descrição tem até 140 caracteres.", .en = "The description is up to 140 characters." },
            .sem_canais => .{ .pt = "Ponha ao menos um canal para ligar a tela de boas-vindas.", .en = "Add at least one channel to enable the welcome screen." },
            .canal_vazio => .{ .pt = "Escolha o canal de cada linha.", .en = "Pick the channel for every row." },
            .canal_repetido => .{ .pt = "Um canal aparece duas vezes.", .en = "A channel shows up twice." },
            .desc_canal => .{ .pt = "Cada canal precisa de uma descrição de 1 a 50 caracteres.", .en = "Each channel needs a description of 1 to 50 characters." },
            .emoji => .{ .pt = "Um dos emojis não é um emoji.", .en = "One of the emoji isn't an emoji." },
        };
    }
};

pub fn validarTela(tl: *const Tela) ?ProblemaTela {
    if (caracteres(txt(&tl.descricao)) > max_desc_tela) return .descricao;
    if (tl.ligada and tl.n == 0) return .sem_canais;
    for (tl.lista(), 0..) |c, i| {
        if (c.canal == 0) return .canal_vazio;
        for (tl.lista()[0..i]) |o| if (o.canal == c.canal) return .canal_repetido;
        const n = caracteres(txt(&c.descricao));
        if (n < 1 or n > max_desc_canal_tela) return .desc_canal;
        if (!emojiOk(txt(&c.emoji))) return .emoji;
    }
    return null;
}

/// Corpo do PATCH /guilds/{id}/welcome-screen.
pub fn corpoTela(gpa: std.mem.Allocator, tl: *const Tela) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.print(gpa, "{{\"enabled\":{},\"description\":", .{tl.ligada});
    try textoOuNull(&out, gpa, txt(&tl.descricao));
    try out.appendSlice(gpa, ",\"welcome_channels\":[");
    for (tl.lista(), 0..) |c, i| {
        if (i > 0) try out.append(gpa, ',');
        try out.print(gpa, "{{\"channel_id\":\"{d}\",\"description\":", .{c.canal});
        try conta.writeString(&out, gpa, txt(&c.descricao));
        try out.append(gpa, ',');
        const em = txt(&c.emoji);
        try emojiCampos(&out, gpa, if (em.len > 0) 0 else c.emoji_id, em);
        try out.append(gpa, '}');
    }
    try out.appendSlice(gpa, "]}");
    return out.toOwnedSlice(gpa);
}

// --- A tela de boas-vindas de quem entra ------------------------------------------------------

/// Quem acabou de entrar vê a tela de boas-vindas: o servidor tem ela ligada
/// (WELCOME_SCREEN_ENABLED) e não usa as boas-vindas com perguntas (GUILD_ONBOARDING),
/// que o Discord mostra no lugar dela.
pub fn mostraTela(tem_tela: bool, onboarding: bool) bool {
    return tem_tela and !onboarding;
}

/// Os canais da tela que aparecem para quem entra, na ordem dela: só os que a conta conhece
/// (`ve.ve(id)`: o canal chegou pelo gateway, ou seja, ela pode ver), sem repetir. O Discord
/// manda a tela inteira, também com canais fechados para quem acabou de entrar. Devolve os
/// índices em `tl.canais`.
pub fn canaisVisiveis(tl: *const Tela, ve: anytype, out: *[max_canais_tela]u8) []const u8 {
    var n: usize = 0;
    for (tl.lista(), 0..) |c, i| {
        if (c.canal == 0 or !ve.ve(c.canal)) continue;
        const repetido = for (out[0..n]) |k| {
            if (tl.canais[k].canal == c.canal) break true;
        } else false;
        if (repetido) continue;
        out[n] = @intCast(i);
        n += 1;
    }
    return out[0..n];
}

// --- Triagem de regras (verificação de membro) ---------------------------------------------

pub const max_regras = 16;
pub const max_regra = 300;
pub const max_desc_triagem = 300;
/// O rótulo que o Discord põe no campo das regras.
pub const rotulo_padrao = "Read and agree to the server rules";

/// O formulário que veio. Textos com o c_allocator; `outros` é o JSON de cada campo que
/// não é o das regras (perguntas de candidatura), que volta como veio.
pub const Triagem = struct {
    ligada: bool = false,
    descricao: []const u8 = "",
    rotulo: []const u8 = "",
    regras: []const []const u8 = &.{},
    outros: []const []const u8 = &.{},

    pub fn deinit(f: Triagem, gpa: std.mem.Allocator) void {
        if (f.descricao.len > 0) gpa.free(f.descricao);
        if (f.rotulo.len > 0) gpa.free(f.rotulo);
        for (f.regras) |r| gpa.free(r);
        if (f.regras.len > 0) gpa.free(f.regras);
        for (f.outros) |r| gpa.free(r);
        if (f.outros.len > 0) gpa.free(f.outros);
    }
};

pub const ProblemaTriagem = enum {
    descricao,
    sem_regras,
    muitas,
    regra,

    pub fn texto(p: ProblemaTriagem) Texto {
        return switch (p) {
            .descricao => .{ .pt = "A descrição tem até 300 caracteres.", .en = "The description is up to 300 characters." },
            .sem_regras => .{ .pt = "Escreva ao menos uma regra para ligar a triagem.", .en = "Write at least one rule to turn screening on." },
            .muitas => .{ .pt = "São no máximo 16 regras.", .en = "There are at most 16 rules." },
            .regra => .{ .pt = "Cada regra tem de 1 a 300 caracteres.", .en = "Each rule is 1 to 300 characters." },
        };
    }
};

pub fn validarTriagem(ligada: bool, descricao: []const u8, regras: []const []const u8) ?ProblemaTriagem {
    if (caracteres(std.mem.trim(u8, descricao, " \t\r\n")) > max_desc_triagem) return .descricao;
    if (regras.len > max_regras) return .muitas;
    if (ligada and regras.len == 0) return .sem_regras;
    for (regras) |r| {
        const n = caracteres(std.mem.trim(u8, r, " \t\r\n"));
        if (n < 1 or n > max_regra) return .regra;
    }
    return null;
}

/// Corpo do PATCH /guilds/{id}/member-verification: o campo das regras (se há regras)
/// e os outros campos como vieram.
pub fn corpoTriagem(gpa: std.mem.Allocator, ligada: bool, descricao: []const u8, rotulo: []const u8, regras: []const []const u8, outros: []const []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.print(gpa, "{{\"enabled\":{},\"description\":", .{ligada});
    try textoOuNull(&out, gpa, std.mem.trim(u8, descricao, " \t\r\n"));
    try out.appendSlice(gpa, ",\"form_fields\":[");
    var n: usize = 0;
    if (regras.len > 0) {
        try out.appendSlice(gpa, "{\"field_type\":\"TERMS\",\"label\":");
        try conta.writeString(&out, gpa, if (rotulo.len > 0) rotulo else rotulo_padrao);
        try out.appendSlice(gpa, ",\"values\":[");
        for (regras, 0..) |r, i| {
            if (i > 0) try out.append(gpa, ',');
            try conta.writeString(&out, gpa, std.mem.trim(u8, r, " \t\r\n"));
        }
        try out.appendSlice(gpa, "],\"required\":true}");
        n += 1;
    }
    for (outros) |o| {
        if (n > 0) try out.append(gpa, ',');
        try out.appendSlice(gpa, o);
        n += 1;
    }
    try out.appendSlice(gpa, "]}");
    return out.toOwnedSlice(gpa);
}

// --- Boas-vindas (onboarding) --------------------------------------------------------------

pub const max_perguntas = 15;
pub const max_opcoes = 50;
pub const max_titulo_pergunta = 100;
pub const max_titulo_opcao = 50;
pub const max_desc_opcao = 100;
pub const max_padrao = 250;

pub const Opcao = struct {
    id: Id = 0,
    titulo: [max_titulo_opcao * 4 + 1]u8 = @splat(0),
    descricao: [max_desc_opcao * 4 + 1]u8 = @splat(0),
    emoji: [33]u8 = @splat(0),
    emoji_id: Id = 0,
    emoji_animado: bool = false,
    cargos: std.ArrayList(Id) = .empty,
    canais: std.ArrayList(Id) = .empty,

    pub fn deinit(o: *Opcao, gpa: std.mem.Allocator) void {
        o.cargos.deinit(gpa);
        o.canais.deinit(gpa);
    }
};

pub const Pergunta = struct {
    id: Id = 0,
    titulo: [max_titulo_pergunta * 4 + 1]u8 = @splat(0),
    /// `type` 1: lista suspensa; 0: múltipla escolha.
    lista: bool = false,
    unica: bool = false,
    obrigatoria: bool = false,
    /// false: só aparece em "Canais e cargos", não na entrada.
    na_entrada: bool = true,
    opcoes: std.ArrayList(Opcao) = .empty,

    pub fn deinit(p: *Pergunta, gpa: std.mem.Allocator) void {
        for (p.opcoes.items) |*o| o.deinit(gpa);
        p.opcoes.deinit(gpa);
    }
};

pub const Onboarding = struct {
    ligado: bool = false,
    /// 0: só os canais padrão contam nos requisitos; 1: as perguntas também.
    modo: u8 = 0,
    padrao: std.ArrayList(Id) = .empty,
    perguntas: std.ArrayList(Pergunta) = .empty,

    pub fn deinit(o: *Onboarding, gpa: std.mem.Allocator) void {
        o.padrao.deinit(gpa);
        for (o.perguntas.items) |*p| p.deinit(gpa);
        o.perguntas.deinit(gpa);
    }
};

/// O @everyone vê e escreve no canal? (As permissões do @everyone com a exceção dele no
/// canal; com Administrador, sim.)
pub fn todosEscrevem(base: u64, excecoes: []const types.Overwrite, guild: Id) bool {
    const adm: u64 = 1 << 3;
    const ver: u64 = 1 << 10;
    const escrever: u64 = 1 << 11;
    if (base & adm != 0) return true;
    var p = base;
    for (excecoes) |o| if (!o.member and o.id == guild) {
        p = (p & ~o.deny) | o.allow;
    };
    return p & ver != 0 and p & escrever != 0;
}

pub const ProblemaOnboarding = enum {
    muitas_perguntas,
    titulo_pergunta,
    sem_opcoes,
    muitas_opcoes,
    titulo_opcao,
    desc_opcao,
    opcao_vazia,
    emoji,
    sem_padrao,
    padrao_sem_escrever,
    muitos_padrao,

    pub fn texto(p: ProblemaOnboarding) Texto {
        return switch (p) {
            .muitas_perguntas => .{ .pt = "São no máximo 15 perguntas.", .en = "There are at most 15 questions." },
            .titulo_pergunta => .{ .pt = "Cada pergunta precisa de um título de até 100 caracteres.", .en = "Each question needs a title of up to 100 characters." },
            .sem_opcoes => .{ .pt = "Cada pergunta precisa de ao menos uma opção.", .en = "Each question needs at least one option." },
            .muitas_opcoes => .{ .pt = "Uma pergunta tem no máximo 50 opções.", .en = "A question has at most 50 options." },
            .titulo_opcao => .{ .pt = "Cada opção precisa de um título de até 50 caracteres.", .en = "Each option needs a title of up to 50 characters." },
            .desc_opcao => .{ .pt = "A descrição de uma opção tem até 100 caracteres.", .en = "An option's description is up to 100 characters." },
            .opcao_vazia => .{ .pt = "Cada opção precisa dar ao menos um cargo ou um canal.", .en = "Each option needs to give at least one role or channel." },
            .emoji => .{ .pt = "Um dos emojis não é um emoji.", .en = "One of the emoji isn't an emoji." },
            .sem_padrao => .{ .pt = "Escolha os canais padrão para ligar as boas-vindas.", .en = "Pick the default channels to turn onboarding on." },
            .padrao_sem_escrever => .{ .pt = "Ao menos um canal padrão precisa deixar o @everyone mandar mensagens.", .en = "At least one default channel must let @everyone send messages." },
            .muitos_padrao => .{ .pt = "Canais padrão demais.", .en = "Too many default channels." },
        };
    }
};

/// `escrevem`: dos canais padrão, os em que o @everyone escreve (`todosEscrevem`).
pub fn validarOnboarding(o: *const Onboarding, escrevem: usize) ?ProblemaOnboarding {
    if (o.perguntas.items.len > max_perguntas) return .muitas_perguntas;
    if (o.padrao.items.len > max_padrao) return .muitos_padrao;
    for (o.perguntas.items) |*p| {
        const nt = caracteres(txt(&p.titulo));
        if (nt < 1 or nt > max_titulo_pergunta) return .titulo_pergunta;
        if (p.opcoes.items.len == 0) return .sem_opcoes;
        if (p.opcoes.items.len > max_opcoes) return .muitas_opcoes;
        for (p.opcoes.items) |*op| {
            const n = caracteres(txt(&op.titulo));
            if (n < 1 or n > max_titulo_opcao) return .titulo_opcao;
            if (caracteres(txt(&op.descricao)) > max_desc_opcao) return .desc_opcao;
            if (op.cargos.items.len == 0 and op.canais.items.len == 0) return .opcao_vazia;
            if (!emojiOk(txt(&op.emoji))) return .emoji;
        }
    }
    if (o.ligado) {
        if (o.padrao.items.len == 0) return .sem_padrao;
        if (escrevem == 0) return .padrao_sem_escrever;
    }
    return null;
}

/// IDs para perguntas e opções novas: snowflakes da hora, como o cliente oficial faz.
pub fn novoId(agora_ms: i64, seq: *u64) Id {
    seq.* +%= 1;
    return types.makeSnowflake(agora_ms, seq.*);
}

/// Corpo do PUT /guilds/{id}/onboarding: tudo (o PUT troca as perguntas inteiras).
pub fn corpoOnboarding(gpa: std.mem.Allocator, o: *const Onboarding) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "{\"prompts\":[");
    for (o.perguntas.items, 0..) |*p, i| {
        if (i > 0) try out.append(gpa, ',');
        try out.print(gpa, "{{\"id\":\"{d}\",\"type\":{d},\"title\":", .{ p.id, @intFromBool(p.lista) });
        try conta.writeString(&out, gpa, txt(&p.titulo));
        try out.print(gpa, ",\"single_select\":{},\"required\":{},\"in_onboarding\":{},\"options\":[", .{ p.unica, p.obrigatoria, p.na_entrada });
        for (p.opcoes.items, 0..) |*op, k| {
            if (k > 0) try out.append(gpa, ',');
            try out.print(gpa, "{{\"id\":\"{d}\",\"title\":", .{op.id});
            try conta.writeString(&out, gpa, txt(&op.titulo));
            try out.appendSlice(gpa, ",\"description\":");
            try textoOuNull(&out, gpa, txt(&op.descricao));
            try out.append(gpa, ',');
            const em = txt(&op.emoji);
            const eid: Id = if (em.len > 0) 0 else op.emoji_id;
            try emojiCampos(&out, gpa, eid, em);
            try out.print(gpa, ",\"emoji_animated\":{},\"role_ids\":", .{eid != 0 and op.emoji_animado});
            try ids(&out, gpa, op.cargos.items);
            try out.appendSlice(gpa, ",\"channel_ids\":");
            try ids(&out, gpa, op.canais.items);
            try out.append(gpa, '}');
        }
        try out.appendSlice(gpa, "]}");
    }
    try out.appendSlice(gpa, "],\"default_channel_ids\":");
    try ids(&out, gpa, o.padrao.items);
    try out.print(gpa, ",\"enabled\":{},\"mode\":{d}}}", .{ o.ligado, @min(o.modo, 1) });
    return out.toOwnedSlice(gpa);
}

// --- Testes ---------------------------------------------------------------------------------

const t = std.testing;

test "comunidade: tela de boas-vindas" {
    const a = t.allocator;
    var tela: Tela = .{ .ligada = true };
    try t.expectEqual(ProblemaTela.sem_canais, validarTela(&tela).?);
    copia(&tela.descricao, "Bem-vindo ao servidor");
    tela.n = 2;
    tela.canais[0].canal = 10;
    copia(&tela.canais[0].descricao, "Leia as regras");
    copia(&tela.canais[0].emoji, "📜");
    tela.canais[1].canal = 11;
    try t.expectEqual(ProblemaTela.desc_canal, validarTela(&tela).?);
    copia(&tela.canais[1].descricao, "Converse");
    tela.canais[1].emoji_id = 99;
    try t.expect(validarTela(&tela) == null);
    const b = try corpoTela(a, &tela);
    defer a.free(b);
    try t.expectEqualStrings("{\"enabled\":true,\"description\":\"Bem-vindo ao servidor\",\"welcome_channels\":[{\"channel_id\":\"10\",\"description\":\"Leia as regras\",\"emoji_id\":null,\"emoji_name\":\"📜\"},{\"channel_id\":\"11\",\"description\":\"Converse\",\"emoji_id\":\"99\",\"emoji_name\":null}]}", b);
    tela.canais[1].canal = 10;
    try t.expectEqual(ProblemaTela.canal_repetido, validarTela(&tela).?);
    tela.canais[1].canal = 11;
    copia(&tela.canais[1].emoji, "abc");
    try t.expectEqual(ProblemaTela.emoji, validarTela(&tela).?);
    var longa: [200]u8 = @splat('a');
    longa[199] = 0;
    copia(&tela.descricao, &longa);
    try t.expectEqual(ProblemaTela.descricao, validarTela(&tela).?);
    // Desligada e vazia: vai sem canais e sem descrição.
    const vazia: Tela = .{};
    const b2 = try corpoTela(a, &vazia);
    defer a.free(b2);
    try t.expectEqualStrings("{\"enabled\":false,\"description\":null,\"welcome_channels\":[]}", b2);
}

test "comunidade: tela de boas-vindas para quem entra" {
    try t.expect(mostraTela(true, false));
    // Com as boas-vindas com perguntas, elas aparecem no lugar.
    try t.expect(!mostraTela(true, true));
    try t.expect(!mostraTela(false, false));
    var tela: Tela = .{ .n = 4 };
    tela.canais[0].canal = 10;
    tela.canais[1].canal = 20; // fechado para quem entra
    tela.canais[2].canal = 30;
    tela.canais[3].canal = 10; // repetido
    const Conhece = struct {
        fn ve(_: @This(), id: Id) bool {
            return id != 20;
        }
    };
    var buf: [max_canais_tela]u8 = undefined;
    try t.expectEqualSlices(u8, &.{ 0, 2 }, canaisVisiveis(&tela, Conhece{}, &buf));
    const vazia: Tela = .{};
    try t.expectEqual(@as(usize, 0), canaisVisiveis(&vazia, Conhece{}, &buf).len);
}

test "comunidade: triagem de regras" {
    const a = t.allocator;
    try t.expectEqual(ProblemaTriagem.sem_regras, validarTriagem(true, "", &.{}).?);
    try t.expect(validarTriagem(false, "", &.{}) == null);
    try t.expectEqual(ProblemaTriagem.regra, validarTriagem(true, "", &.{ "Seja gentil", "  " }).?);
    var muitas: [17][]const u8 = @splat("x");
    try t.expectEqual(ProblemaTriagem.muitas, validarTriagem(true, "", &muitas).?);
    try t.expect(validarTriagem(true, "oi", muitas[0..16]) == null);
    const b = try corpoTriagem(a, true, " Leia antes ", "", &.{ "Seja gentil", "Sem spam" }, &.{"{\"field_type\":\"TEXT_INPUT\",\"label\":\"Por quê?\"}"});
    defer a.free(b);
    try t.expectEqualStrings("{\"enabled\":true,\"description\":\"Leia antes\",\"form_fields\":[{\"field_type\":\"TERMS\",\"label\":\"Read and agree to the server rules\",\"values\":[\"Seja gentil\",\"Sem spam\"],\"required\":true},{\"field_type\":\"TEXT_INPUT\",\"label\":\"Por quê?\"}]}", b);
    const b2 = try corpoTriagem(a, false, "", "Regras", &.{}, &.{});
    defer a.free(b2);
    try t.expectEqualStrings("{\"enabled\":false,\"description\":null,\"form_fields\":[]}", b2);
}

test "comunidade: quem escreve num canal" {
    const g: Id = 5;
    const ver: u64 = 1 << 10;
    const esc: u64 = 1 << 11;
    try t.expect(todosEscrevem(ver | esc, &.{}, g));
    try t.expect(!todosEscrevem(ver | esc, &.{.{ .id = g, .deny = esc }}, g));
    try t.expect(todosEscrevem(ver, &.{.{ .id = g, .allow = esc }}, g));
    // Exceção de outro cargo ou de uma pessoa não conta para o @everyone.
    try t.expect(!todosEscrevem(ver, &.{ .{ .id = 9, .allow = esc }, .{ .id = g, .member = true, .allow = esc } }, g));
    try t.expect(todosEscrevem(1 << 3, &.{.{ .id = g, .deny = ver }}, g));
}

test "comunidade: boas-vindas com perguntas" {
    const a = t.allocator;
    var o: Onboarding = .{ .ligado = true };
    defer o.deinit(a);
    try t.expectEqual(ProblemaOnboarding.sem_padrao, validarOnboarding(&o, 0).?);
    try o.padrao.appendSlice(a, &.{ 10, 11 });
    try t.expectEqual(ProblemaOnboarding.padrao_sem_escrever, validarOnboarding(&o, 0).?);
    try t.expect(validarOnboarding(&o, 1) == null);
    var p: Pergunta = .{ .id = 100, .unica = true };
    copia(&p.titulo, "Do que você gosta?");
    try o.perguntas.append(a, p);
    try t.expectEqual(ProblemaOnboarding.sem_opcoes, validarOnboarding(&o, 1).?);
    var op: Opcao = .{ .id = 200 };
    copia(&op.titulo, "Jogos");
    copia(&op.emoji, "🎮");
    try o.perguntas.items[0].opcoes.append(a, op);
    try t.expectEqual(ProblemaOnboarding.opcao_vazia, validarOnboarding(&o, 1).?);
    try o.perguntas.items[0].opcoes.items[0].cargos.append(a, 7);
    try o.perguntas.items[0].opcoes.items[0].canais.append(a, 12);
    try t.expect(validarOnboarding(&o, 1) == null);
    var op2: Opcao = .{ .id = 201, .emoji_id = 55, .emoji_animado = true };
    copia(&op2.titulo, "Arte");
    copia(&op2.descricao, "desenho e pintura");
    try op2.cargos.append(a, 8);
    try o.perguntas.items[0].opcoes.append(a, op2);
    const b = try corpoOnboarding(a, &o);
    defer a.free(b);
    try t.expectEqualStrings("{\"prompts\":[{\"id\":\"100\",\"type\":0,\"title\":\"Do que você gosta?\",\"single_select\":true,\"required\":false,\"in_onboarding\":true,\"options\":[" ++
        "{\"id\":\"200\",\"title\":\"Jogos\",\"description\":null,\"emoji_id\":null,\"emoji_name\":\"🎮\",\"emoji_animated\":false,\"role_ids\":[\"7\"],\"channel_ids\":[\"12\"]}," ++
        "{\"id\":\"201\",\"title\":\"Arte\",\"description\":\"desenho e pintura\",\"emoji_id\":\"55\",\"emoji_name\":null,\"emoji_animated\":true,\"role_ids\":[\"8\"],\"channel_ids\":[]}]}]," ++
        "\"default_channel_ids\":[\"10\",\"11\"],\"enabled\":true,\"mode\":0}", b);
    copia(&o.perguntas.items[0].titulo, "");
    try t.expectEqual(ProblemaOnboarding.titulo_pergunta, validarOnboarding(&o, 1).?);
    var seq: u64 = 0;
    const id1 = novoId(1_800_000_000_000, &seq);
    const id2 = novoId(1_800_000_000_000, &seq);
    try t.expect(id1 != id2 and types.snowflakeTime(id1) == 1_800_000_000_000);
}
