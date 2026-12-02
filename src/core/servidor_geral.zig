//! As configurações gerais do servidor que o Store não guarda: o que vem no GET
//! /guilds/{id} (notificações padrão, canal de mensagens do sistema e as mensagens que
//! ele manda, canal inativo, a barra de progresso do impulso, nível de verificação,
//! filtro de conteúdo, 2FA da moderação, canais de regras, de novidades e de alertas
//! de segurança, os recursos e as pausas de convites e DMs) e os pedidos que mudam
//! isso: PATCH /guilds/{id}, POST /guilds/{id}/mfa, PUT /guilds/{id}/incident-actions,
//! ligar a Comunidade, o widget, o link personalizado, o modelo do servidor e a poda
//! de inativos. Tudo puro e testado; a leitura do JSON fica em
//! net/servidor_admin_json.zig e as telas em ui/servidor_geral.zig.
//!
//! Conferido em docs.discord.food (Guild, Auto Moderation, Guild Template).
const std = @import("std");
const types = @import("types.zig");
const conta = @import("conta.zig");
const InviteCode = @import("links.zig").InviteCode;
const Id = types.Id;

// --- Recursos ------------------------------------------------------------------------------

/// Os recursos (`features`) do servidor que as telas olham. Os que dá para ligar e
/// desligar pelo PATCH (Mutable Guild Features): comunidade (com Administrador),
/// convites pausados, alertas de raid desligados e alertas fora da Comunidade.
pub const Recurso = enum(u4) {
    comunidade,
    anuncios,
    vanity,
    tela_boas_vindas,
    triagem,
    onboarding,
    convites_pausados,
    sem_alertas,
    alertas_fora_comunidade,
    poda_so_admin,
    mais_sons,
    descoberta,

    pub fn nome(r: Recurso) []const u8 {
        return switch (r) {
            .comunidade => "COMMUNITY",
            .anuncios => "NEWS",
            .vanity => "VANITY_URL",
            .tela_boas_vindas => "WELCOME_SCREEN_ENABLED",
            .triagem => "MEMBER_VERIFICATION_GATE_ENABLED",
            .onboarding => "GUILD_ONBOARDING",
            .convites_pausados => "INVITES_DISABLED",
            .sem_alertas => "RAID_ALERTS_DISABLED",
            .alertas_fora_comunidade => "NON_COMMUNITY_RAID_ALERTS",
            .poda_so_admin => "PRUNE_REQUIRES_ADMIN",
            .mais_sons => "MORE_SOUNDBOARD",
            .descoberta => "DISCOVERABLE",
        };
    }

    pub fn de(s: []const u8) ?Recurso {
        for (std.enums.values(Recurso)) |r| if (std.mem.eql(u8, s, r.nome())) return r;
        return null;
    }
};

pub const Recursos = std.EnumSet(Recurso);

// --- O que vem no GET /guilds/{id} --------------------------------------------------------

/// O código do link personalizado (até 25 caracteres, a-z, 0-9 e "-").
pub const max_vanity = 25;
pub const min_vanity = 2;

pub const Config = struct {
    guild: Id = 0,
    dono: Id = 0,
    /// 0 a 4 (nenhum, e-mail, 5 min na conta, 10 min no servidor, telefone).
    verificacao: u8 = 0,
    /// 0 desligado, 1 quem não tem cargo, 2 todo mundo.
    filtro: u8 = 0,
    /// 0 nenhum, 1 a moderação precisa de 2FA.
    mfa: u8 = 0,
    /// 0 todas as mensagens, 1 só menções.
    notificacoes: u8 = 0,
    sistema: Id = 0,
    sistema_flags: u32 = 0,
    afk: Id = 0,
    afk_s: u32 = 300,
    barra_impulso: bool = false,
    regras: Id = 0,
    novidades: Id = 0,
    alertas: Id = 0,
    recursos: Recursos = .empty,
    /// `premium_tier`.
    nivel: u8 = 0,
    vanity: InviteCode = .{},
    /// `incidents_data` (s Unix; 0 = não há).
    convites_ate_s: i64 = 0,
    dms_ate_s: i64 = 0,
    raid_s: i64 = 0,
    spam_dm_s: i64 = 0,

    pub fn tem(c: Config, r: Recurso) bool {
        return c.recursos.contains(r);
    }

    /// Os alertas de raid chegam? Na Comunidade, ligados até alguém desligar
    /// (RAID_ALERTS_DISABLED); fora dela, só com NON_COMMUNITY_RAID_ALERTS.
    pub fn alertasLigados(c: Config) bool {
        return if (c.tem(.comunidade)) !c.tem(.sem_alertas) else c.tem(.alertas_fora_comunidade);
    }
};

// --- Mensagens do sistema ----------------------------------------------------------------

/// Os bits de `system_channel_flags`: cada um *esconde* uma mensagem.
pub const sem_entradas: u32 = 1 << 0;
pub const sem_impulsos: u32 = 1 << 1;
pub const sem_dicas: u32 = 1 << 2;
pub const sem_figurinha_resposta: u32 = 1 << 3;

/// O que a tela mostra como "ligado" (a mensagem sai) para cada bit.
pub fn mandaMensagem(flags: u32, bit: u32) bool {
    return flags & bit == 0;
}

pub fn comMensagem(flags: u32, bit: u32, on: bool) u32 {
    return if (on) flags & ~bit else flags | bit;
}

/// Os prazos do canal inativo que o Discord aceita (s).
pub const afk_prazos = [_]u32{ 60, 300, 900, 1800, 3600 };

pub fn afkValido(s: u32) bool {
    return std.mem.indexOfScalar(u32, &afk_prazos, s) != null;
}

pub const Texto = struct { pt: []const u8, en: []const u8 };

pub const niveis_verificacao = [_]struct { t: Texto, d: Texto }{
    .{ .t = .{ .pt = "Nenhum", .en = "None" }, .d = .{ .pt = "Sem restrição.", .en = "Unrestricted." } },
    .{ .t = .{ .pt = "Baixo", .en = "Low" }, .d = .{ .pt = "Precisa ter o e-mail verificado na conta do Discord.", .en = "Must have a verified email on their Discord account." } },
    .{ .t = .{ .pt = "Médio", .en = "Medium" }, .d = .{ .pt = "E estar registrado no Discord há mais de 5 minutos.", .en = "Must also be registered on Discord for longer than 5 minutes." } },
    .{ .t = .{ .pt = "Alto", .en = "High" }, .d = .{ .pt = "E ser membro deste servidor há mais de 10 minutos.", .en = "Must also be a member of this server for longer than 10 minutes." } },
    .{ .t = .{ .pt = "Altíssimo", .en = "Highest" }, .d = .{ .pt = "Precisa ter um telefone verificado na conta do Discord.", .en = "Must have a verified phone on their Discord account." } },
};

pub const filtros = [_]struct { t: Texto, d: Texto }{
    .{ .t = .{ .pt = "Não filtrar", .en = "Don't scan" }, .d = .{ .pt = "Nenhuma mídia é analisada.", .en = "No media is scanned." } },
    .{ .t = .{ .pt = "Quem não tem cargo", .en = "Members without roles" }, .d = .{ .pt = "Analisa a mídia de quem não tem nenhum cargo.", .en = "Scans media from members without a role." } },
    .{ .t = .{ .pt = "Todo mundo", .en = "All members" }, .d = .{ .pt = "Analisa a mídia de todos.", .en = "Scans media from everyone." } },
};

// --- Editar (PATCH /guilds/{id}) ---------------------------------------------------------

/// O que muda (null = fica). Canal 0 = nenhum (`null` no JSON).
pub const Edicao = struct {
    notificacoes: ?u8 = null,
    sistema: ?Id = null,
    sistema_flags: ?u32 = null,
    afk: ?Id = null,
    afk_s: ?u32 = null,
    barra_impulso: ?bool = null,
    verificacao: ?u8 = null,
    filtro: ?u8 = null,
    regras: ?Id = null,
    novidades: ?Id = null,
    alertas: ?Id = null,

    pub fn vazia(e: Edicao) bool {
        inline for (@typeInfo(Edicao).@"struct".field_names) |f| if (@field(e, f) != null) return false;
        return true;
    }
};

/// Só o que é diferente entre o que veio e o formulário.
pub fn diferenca(base: Config, novo: Config) Edicao {
    var e: Edicao = .{};
    if (novo.notificacoes != base.notificacoes) e.notificacoes = novo.notificacoes;
    if (novo.sistema != base.sistema) e.sistema = novo.sistema;
    if (novo.sistema_flags != base.sistema_flags) e.sistema_flags = novo.sistema_flags;
    if (novo.afk != base.afk) e.afk = novo.afk;
    if (novo.afk_s != base.afk_s) e.afk_s = novo.afk_s;
    if (novo.barra_impulso != base.barra_impulso) e.barra_impulso = novo.barra_impulso;
    if (novo.verificacao != base.verificacao) e.verificacao = novo.verificacao;
    if (novo.filtro != base.filtro) e.filtro = novo.filtro;
    if (novo.regras != base.regras) e.regras = novo.regras;
    if (novo.novidades != base.novidades) e.novidades = novo.novidades;
    if (novo.alertas != base.alertas) e.alertas = novo.alertas;
    return e;
}

/// O que o Discord recusaria no formulário.
pub const Problema = enum {
    afk_prazo,
    verificacao,
    filtro,
    notificacoes,
    /// Na Comunidade: verificação ao menos "Baixo", filtro "Todo mundo" e os canais de
    /// regras e de novidades.
    comunidade_verificacao,
    comunidade_filtro,
    comunidade_canais,

    pub fn texto(p: Problema) Texto {
        return switch (p) {
            .afk_prazo => .{ .pt = "O prazo do canal inativo tem de ser 1, 5, 15 ou 30 minutos, ou 1 hora.", .en = "The inactive timeout must be 1, 5, 15 or 30 minutes, or 1 hour." },
            .verificacao => .{ .pt = "Nível de verificação inválido.", .en = "Invalid verification level." },
            .filtro => .{ .pt = "Filtro de conteúdo inválido.", .en = "Invalid content filter." },
            .notificacoes => .{ .pt = "Notificação padrão inválida.", .en = "Invalid default notification setting." },
            .comunidade_verificacao => .{ .pt = "Num servidor da Comunidade a verificação precisa ser ao menos \"Baixo\".", .en = "A Community server needs at least the \"Low\" verification level." },
            .comunidade_filtro => .{ .pt = "Num servidor da Comunidade o filtro de conteúdo precisa valer para todo mundo.", .en = "A Community server must scan media from all members." },
            .comunidade_canais => .{ .pt = "Num servidor da Comunidade os canais de regras e de novidades não podem ficar vazios.", .en = "A Community server can't leave the rules or updates channel empty." },
        };
    }
};

pub fn validar(c: Config) ?Problema {
    if (!afkValido(c.afk_s)) return .afk_prazo;
    if (c.verificacao > 4) return .verificacao;
    if (c.filtro > 2) return .filtro;
    if (c.notificacoes > 1) return .notificacoes;
    if (c.tem(.comunidade)) {
        if (c.verificacao < 1) return .comunidade_verificacao;
        if (c.filtro != 2) return .comunidade_filtro;
        if (c.regras == 0 or c.novidades == 0) return .comunidade_canais;
    }
    return null;
}

fn campo(out: *std.ArrayList(u8), gpa: std.mem.Allocator, first: *bool, key: []const u8) !void {
    if (!first.*) try out.append(gpa, ',');
    first.* = false;
    try out.print(gpa, "\"{s}\":", .{key});
}

fn idOuNull(out: *std.ArrayList(u8), gpa: std.mem.Allocator, id: Id) !void {
    if (id == 0) try out.appendSlice(gpa, "null") else try out.print(gpa, "\"{d}\"", .{id});
}

/// Corpo do PATCH /guilds/{id}: só o que mudou.
pub fn corpoEdicao(gpa: std.mem.Allocator, e: Edicao) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.append(gpa, '{');
    var first = true;
    if (e.notificacoes) |v| {
        try campo(&out, gpa, &first, "default_message_notifications");
        try out.print(gpa, "{d}", .{@min(v, 1)});
    }
    if (e.sistema) |v| {
        try campo(&out, gpa, &first, "system_channel_id");
        try idOuNull(&out, gpa, v);
    }
    if (e.sistema_flags) |v| {
        try campo(&out, gpa, &first, "system_channel_flags");
        try out.print(gpa, "{d}", .{v});
    }
    if (e.afk) |v| {
        try campo(&out, gpa, &first, "afk_channel_id");
        try idOuNull(&out, gpa, v);
    }
    if (e.afk_s) |v| {
        try campo(&out, gpa, &first, "afk_timeout");
        try out.print(gpa, "{d}", .{if (afkValido(v)) v else 300});
    }
    if (e.barra_impulso) |v| {
        try campo(&out, gpa, &first, "premium_progress_bar_enabled");
        try out.print(gpa, "{}", .{v});
    }
    if (e.verificacao) |v| {
        try campo(&out, gpa, &first, "verification_level");
        try out.print(gpa, "{d}", .{@min(v, 4)});
    }
    if (e.filtro) |v| {
        try campo(&out, gpa, &first, "explicit_content_filter");
        try out.print(gpa, "{d}", .{@min(v, 2)});
    }
    if (e.regras) |v| {
        try campo(&out, gpa, &first, "rules_channel_id");
        try idOuNull(&out, gpa, v);
    }
    if (e.novidades) |v| {
        try campo(&out, gpa, &first, "public_updates_channel_id");
        try idOuNull(&out, gpa, v);
    }
    if (e.alertas) |v| {
        try campo(&out, gpa, &first, "safety_alerts_channel_id");
        try idOuNull(&out, gpa, v);
    }
    try out.append(gpa, '}');
    return out.toOwnedSlice(gpa);
}

// --- Recursos: ligar e desligar (PATCH com a lista inteira) ------------------------------------

/// A lista de `features` com `nome` ligado ou desligado (sem repetir), como texto JSON
/// (sem as chaves de fora): `"features":["A","B"]`. Os outros recursos vão como vieram
/// (o Discord só olha os que mudam).
fn listaRecursos(out: *std.ArrayList(u8), gpa: std.mem.Allocator, atuais: []const []const u8, nome: []const u8, on: bool) !void {
    try out.appendSlice(gpa, "\"features\":[");
    var n: usize = 0;
    for (atuais) |f| {
        if (std.mem.eql(u8, f, nome)) continue;
        if (n > 0) try out.append(gpa, ',');
        try conta.writeString(out, gpa, f);
        n += 1;
    }
    if (on) {
        if (n > 0) try out.append(gpa, ',');
        try conta.writeString(out, gpa, nome);
    }
    try out.append(gpa, ']');
}

/// Corpo do PATCH /guilds/{id} que liga ou desliga um recurso.
pub fn corpoRecurso(gpa: std.mem.Allocator, atuais: []const []const u8, r: Recurso, on: bool) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.append(gpa, '{');
    try listaRecursos(&out, gpa, atuais, r.nome(), on);
    try out.append(gpa, '}');
    return out.toOwnedSlice(gpa);
}

/// Ligar ou desligar os alertas de raid: qual recurso muda e para onde.
pub fn recursoAlertas(comunidade: bool, ligar: bool) struct { r: Recurso, on: bool } {
    return if (comunidade) .{ .r = .sem_alertas, .on = !ligar } else .{ .r = .alertas_fora_comunidade, .on = ligar };
}

/// Mudar o 2FA da moderação e ligar ou desligar a Comunidade: só o dono, e a
/// Comunidade com Administrador.
pub fn podeMfa(dono: bool) bool {
    return dono;
}

// --- Comunidade -----------------------------------------------------------------------------

/// "Criar um para mim": o Discord cria o #regras ou o canal de novidades da moderação.
pub const criar_canal: Id = 1;

pub const Comunidade = struct {
    verificacao: u8 = 1,
    filtro: u8 = 2,
    regras: Id = 0,
    novidades: Id = 0,
    /// Notificações padrão só com menções (o que o Discord recomenda ao ligar).
    so_mencoes: bool = true,
};

pub const Falta = packed struct(u4) {
    verificacao: bool = false,
    filtro: bool = false,
    regras: bool = false,
    novidades: bool = false,

    pub fn nada(f: Falta) bool {
        return @as(u4, @bitCast(f)) == 0;
    }
};

/// O que ainda falta para o Discord aceitar ligar a Comunidade.
pub fn falta(c: Comunidade) Falta {
    return .{ .verificacao = c.verificacao < 1 or c.verificacao > 4, .filtro = c.filtro != 2, .regras = c.regras == 0, .novidades = c.novidades == 0 };
}

/// Corpo do PATCH /guilds/{id} que liga a Comunidade, com os requisitos juntos.
pub fn corpoComunidade(gpa: std.mem.Allocator, atuais: []const []const u8, c: Comunidade) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.append(gpa, '{');
    try listaRecursos(&out, gpa, atuais, Recurso.comunidade.nome(), true);
    try out.print(gpa, ",\"verification_level\":{d},\"explicit_content_filter\":{d},\"rules_channel_id\":\"{d}\",\"public_updates_channel_id\":\"{d}\"", .{ std.math.clamp(c.verificacao, 1, 4), c.filtro, c.regras, c.novidades });
    if (c.so_mencoes) try out.appendSlice(gpa, ",\"default_message_notifications\":1");
    try out.append(gpa, '}');
    return out.toOwnedSlice(gpa);
}

// --- 2FA e pausas ---------------------------------------------------------------------------

/// Corpo do POST /guilds/{id}/mfa.
pub fn corpoMfa(buf: []u8, nivel: u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "{{\"level\":{d}}}", .{@min(nivel, 1)});
}

/// Uma pausa (convites ou DMs) dura no máximo 24 h.
pub const max_pausa_s: i64 = 24 * 3600;
pub const pausas = [_]u32{ 3600, 2 * 3600, 6 * 3600, 12 * 3600, 24 * 3600 };

fn iso(buf: []u8, secs: i64) []const u8 {
    const es: std.time.epoch.EpochSeconds = .{ .secs = @intCast(std.math.clamp(secs, 0, 253402300799)) };
    const yd = es.getEpochDay().calculateYearDay();
    const md = yd.calculateMonthDay();
    const ds = es.getDaySeconds();
    return std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.000Z", .{ yd.year, md.month.numeric(), md.day_index + 1, ds.getHoursIntoDay(), ds.getMinutesIntoHour(), ds.getSecondsIntoMinute() }) catch "";
}

/// Corpo do PUT /guilds/{id}/incident-actions: as duas pausas juntas (o PUT troca as
/// duas). 0 ou já passado = sem pausa (`null`); mais de 24 h vira 24 h.
pub fn corpoIncidentes(buf: []u8, convites_ate_s: i64, dms_ate_s: i64, agora_s: i64) ![]const u8 {
    var w = std.Io.Writer.fixed(buf);
    var b1: [32]u8 = undefined;
    var b2: [32]u8 = undefined;
    const lim = agora_s + max_pausa_s;
    try w.writeAll("{\"invites_disabled_until\":");
    if (convites_ate_s > agora_s) try w.print("\"{s}\"", .{iso(&b1, @min(convites_ate_s, lim))}) else try w.writeAll("null");
    try w.writeAll(",\"dms_disabled_until\":");
    if (dms_ate_s > agora_s) try w.print("\"{s}\"", .{iso(&b2, @min(dms_ate_s, lim))}) else try w.writeAll("null");
    try w.writeAll("}");
    return w.buffered();
}

// --- Widget, link personalizado e modelo ----------------------------------------------------

/// Corpo do PATCH /guilds/{id}/widget (`canal` 0 = sem convite).
pub fn corpoWidget(buf: []u8, on: bool, canal: Id) ![]const u8 {
    if (canal == 0) return std.fmt.bufPrint(buf, "{{\"enabled\":{},\"channel_id\":null}}", .{on});
    return std.fmt.bufPrint(buf, "{{\"enabled\":{},\"channel_id\":\"{d}\"}}", .{ on, canal });
}

/// O código do iframe do widget, para colar num site.
pub fn codigoWidget(buf: []u8, guild: Id) ![]const u8 {
    return std.fmt.bufPrint(buf, "<iframe src=\"https://discord.com/widget?id={d}&theme=dark\" width=\"350\" height=\"500\" allowtransparency=\"true\" frameborder=\"0\" sandbox=\"allow-popups allow-popups-to-escape-sandbox allow-same-origin allow-scripts\"></iframe>", .{guild});
}

pub fn jsonWidget(buf: []u8, guild: Id) ![]const u8 {
    return std.fmt.bufPrint(buf, "https://discord.com/api/guilds/{d}/widget.json", .{guild});
}

/// Link personalizado: 2 a 25 de letras, números e "-" (vazio = tirar).
pub fn vanityValido(s: []const u8) bool {
    if (s.len == 0) return true;
    if (s.len < min_vanity or s.len > max_vanity) return false;
    for (s) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '-') return false;
    return true;
}

/// Corpo do PATCH /guilds/{id}/vanity-url, em minúsculas (vazio = `null`, tira).
pub fn corpoVanity(buf: []u8, code: []const u8) ![]const u8 {
    if (code.len == 0) return std.fmt.bufPrint(buf, "{{\"code\":null}}", .{});
    var low: [max_vanity]u8 = undefined;
    const n = @min(code.len, max_vanity);
    for (code[0..n], 0..) |ch, i| low[i] = std.ascii.toLower(ch);
    return std.fmt.bufPrint(buf, "{{\"code\":\"{s}\"}}", .{low[0..n]});
}

/// Um modelo do servidor (GET /guilds/{id}/templates). Textos com o c_allocator.
pub const Modelo = struct {
    code: InviteCode,
    nome: []const u8 = "",
    descricao: []const u8 = "",
    usos: u32 = 0,
    criador: Id = 0,
    /// Quando foi sincronizado por último (s Unix).
    atualizado_s: i64 = 0,
    /// O servidor mudou depois da última sincronização.
    desatualizado: bool = false,

    pub fn deinit(m: Modelo, gpa: std.mem.Allocator) void {
        if (m.nome.len > 0) gpa.free(m.nome);
        if (m.descricao.len > 0) gpa.free(m.descricao);
    }
};

pub fn freeModelos(gpa: std.mem.Allocator, list: []Modelo) void {
    for (list) |m| m.deinit(gpa);
    if (list.len > 0) gpa.free(list);
}

pub const max_nome_modelo = 100;
pub const max_desc_modelo = 120;

pub fn modeloValido(nome: []const u8, descricao: []const u8) bool {
    const n = caracteres(std.mem.trim(u8, nome, " \t\r\n"));
    return n >= 1 and n <= max_nome_modelo and caracteres(std.mem.trim(u8, descricao, " \t\r\n")) <= max_desc_modelo;
}

fn caracteres(s: []const u8) usize {
    return std.unicode.utf8CountCodepoints(s) catch s.len;
}

/// Corpo do POST /guilds/{id}/templates.
pub fn corpoModelo(gpa: std.mem.Allocator, nome: []const u8, descricao: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "{\"name\":");
    try conta.writeString(&out, gpa, std.mem.trim(u8, nome, " \t\r\n"));
    const dsc = std.mem.trim(u8, descricao, " \t\r\n");
    if (dsc.len > 0) {
        try out.appendSlice(gpa, ",\"description\":");
        try conta.writeString(&out, gpa, dsc);
    }
    try out.append(gpa, '}');
    return out.toOwnedSlice(gpa);
}

pub fn urlModelo(buf: []u8, code: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "https://discord.new/{s}", .{code});
}

// --- Poda de inativos -------------------------------------------------------------------------

pub const min_dias_poda = 1;
pub const max_dias_poda = 30;
pub const dias_poda = [_]u8{ 1, 3, 7, 14, 30 };
/// Cargos incluídos numa poda (mais que isso não cabe no caminho do GET).
pub const max_cargos_poda = 32;

/// Quem pode podar: com PRUNE_REQUIRES_ADMIN, só o Administrador; senão, quem tem
/// "Gerenciar servidor" e "Expulsar membros". (`admin`: dono ou Administrador.)
pub fn podePodar(admin: bool, manage_guild: bool, kick: bool, so_admin: bool) bool {
    if (admin) return true;
    if (so_admin) return false;
    return manage_guild and kick;
}

/// O caminho do GET /guilds/{id}/prune (só conta): os dias e os cargos incluídos.
pub fn caminhoContaPoda(buf: []u8, guild: Id, dias: u8, cargos: []const Id) ![]const u8 {
    var w = std.Io.Writer.fixed(buf);
    try w.print("/guilds/{d}/prune?days={d}", .{ guild, std.math.clamp(dias, min_dias_poda, max_dias_poda) });
    if (cargos.len > 0) {
        try w.writeAll("&include_roles=");
        for (cargos[0..@min(cargos.len, max_cargos_poda)], 0..) |r, i| try w.print("{s}{d}", .{ if (i > 0) "," else "", r });
    }
    return w.buffered();
}

/// Corpo do POST /guilds/{id}/prune (espera a conta do Discord, para dizer quantos saíram).
pub fn corpoPoda(gpa: std.mem.Allocator, dias: u8, cargos: []const Id) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.print(gpa, "{{\"days\":{d},\"compute_prune_count\":true,\"include_roles\":[", .{std.math.clamp(dias, min_dias_poda, max_dias_poda)});
    for (cargos[0..@min(cargos.len, max_cargos_poda)], 0..) |r, i| try out.print(gpa, "{s}\"{d}\"", .{ if (i > 0) "," else "", r });
    try out.appendSlice(gpa, "]}");
    return out.toOwnedSlice(gpa);
}

// --- Testes -------------------------------------------------------------------------------------

const t = std.testing;

test "servidor geral: corpo da edição só com o que mudou" {
    const a = t.allocator;
    const base: Config = .{ .sistema = 5, .afk_s = 300, .sistema_flags = 0 };
    var novo = base;
    novo.sistema = 0;
    novo.sistema_flags = comMensagem(0, sem_dicas, false);
    novo.afk = 9;
    novo.afk_s = 900;
    novo.barra_impulso = true;
    novo.notificacoes = 1;
    const e = diferenca(base, novo);
    try t.expect(e.verificacao == null and e.filtro == null and !e.vazia());
    const b = try corpoEdicao(a, e);
    defer a.free(b);
    try t.expectEqualStrings("{\"default_message_notifications\":1,\"system_channel_id\":null,\"system_channel_flags\":4,\"afk_channel_id\":\"9\",\"afk_timeout\":900,\"premium_progress_bar_enabled\":true}", b);
    try t.expect(diferenca(base, base).vazia());
    const b2 = try corpoEdicao(a, .{ .verificacao = 9, .filtro = 2, .alertas = 7, .regras = 3, .novidades = 0 });
    defer a.free(b2);
    try t.expectEqualStrings("{\"verification_level\":4,\"explicit_content_filter\":2,\"rules_channel_id\":\"3\",\"public_updates_channel_id\":null,\"safety_alerts_channel_id\":\"7\"}", b2);
}

test "servidor geral: mensagens do sistema e prazos" {
    try t.expect(mandaMensagem(0, sem_entradas));
    try t.expect(!mandaMensagem(sem_entradas | sem_impulsos, sem_impulsos));
    try t.expectEqual(@as(u32, sem_figurinha_resposta), comMensagem(0, sem_figurinha_resposta, false));
    try t.expectEqual(@as(u32, 0), comMensagem(sem_figurinha_resposta, sem_figurinha_resposta, true));
    try t.expect(afkValido(60) and afkValido(3600) and !afkValido(120) and !afkValido(0));
}

test "servidor geral: validar o formulário" {
    try t.expect(validar(.{}) == null);
    try t.expectEqual(Problema.afk_prazo, validar(.{ .afk_s = 30 }).?);
    var c: Config = .{ .verificacao = 0, .filtro = 2, .regras = 1, .novidades = 2 };
    c.recursos.insert(.comunidade);
    try t.expectEqual(Problema.comunidade_verificacao, validar(c).?);
    c.verificacao = 1;
    c.filtro = 1;
    try t.expectEqual(Problema.comunidade_filtro, validar(c).?);
    c.filtro = 2;
    c.regras = 0;
    try t.expectEqual(Problema.comunidade_canais, validar(c).?);
    c.regras = 3;
    try t.expect(validar(c) == null);
}

test "servidor geral: recursos e alertas" {
    const a = t.allocator;
    try t.expectEqual(Recurso.comunidade, Recurso.de("COMMUNITY").?);
    try t.expect(Recurso.de("NOPE") == null);
    const atuais = [_][]const u8{ "NEWS", "RAID_ALERTS_DISABLED", "ANIMATED_ICON" };
    const b = try corpoRecurso(a, &atuais, .sem_alertas, false);
    defer a.free(b);
    try t.expectEqualStrings("{\"features\":[\"NEWS\",\"ANIMATED_ICON\"]}", b);
    const b2 = try corpoRecurso(a, &atuais, .convites_pausados, true);
    defer a.free(b2);
    try t.expectEqualStrings("{\"features\":[\"NEWS\",\"RAID_ALERTS_DISABLED\",\"ANIMATED_ICON\",\"INVITES_DISABLED\"]}", b2);
    // Ligar o que já está: não repete.
    const b3 = try corpoRecurso(a, &.{"NEWS"}, .anuncios, true);
    defer a.free(b3);
    try t.expectEqualStrings("{\"features\":[\"NEWS\"]}", b3);
    // Na Comunidade, ligar os alertas é tirar RAID_ALERTS_DISABLED; fora, pôr NON_COMMUNITY_RAID_ALERTS.
    const r1 = recursoAlertas(true, true);
    try t.expect(r1.r == .sem_alertas and !r1.on);
    const r2 = recursoAlertas(false, true);
    try t.expect(r2.r == .alertas_fora_comunidade and r2.on);
    var c: Config = .{};
    try t.expect(!c.alertasLigados());
    c.recursos.insert(.comunidade);
    try t.expect(c.alertasLigados());
    c.recursos.insert(.sem_alertas);
    try t.expect(!c.alertasLigados());
}

test "servidor geral: ligar a Comunidade" {
    const a = t.allocator;
    try t.expect(!falta(.{}).nada());
    const f = falta(.{ .verificacao = 0, .filtro = 1, .regras = 5, .novidades = 0 });
    try t.expect(f.verificacao and f.filtro and !f.regras and f.novidades);
    try t.expect(falta(.{ .verificacao = 2, .regras = criar_canal, .novidades = 6 }).nada());
    const b = try corpoComunidade(a, &.{"NEWS"}, .{ .verificacao = 0, .regras = criar_canal, .novidades = 6 });
    defer a.free(b);
    try t.expectEqualStrings("{\"features\":[\"NEWS\",\"COMMUNITY\"],\"verification_level\":1,\"explicit_content_filter\":2,\"rules_channel_id\":\"1\",\"public_updates_channel_id\":\"6\",\"default_message_notifications\":1}", b);
    const b2 = try corpoComunidade(a, &.{}, .{ .verificacao = 3, .regras = 4, .novidades = 6, .so_mencoes = false });
    defer a.free(b2);
    try t.expectEqualStrings("{\"features\":[\"COMMUNITY\"],\"verification_level\":3,\"explicit_content_filter\":2,\"rules_channel_id\":\"4\",\"public_updates_channel_id\":\"6\"}", b2);
}

test "servidor geral: 2FA e pausas" {
    var b: [160]u8 = undefined;
    try t.expectEqualStrings("{\"level\":1}", try corpoMfa(&b, 7));
    try t.expect(podeMfa(true) and !podeMfa(false));
    const agora: i64 = 1_800_000_000; // 2027-01-15T08:00:00Z
    try t.expectEqualStrings("{\"invites_disabled_until\":\"2027-01-15T09:00:00.000Z\",\"dms_disabled_until\":null}", try corpoIncidentes(&b, agora + 3600, 0, agora));
    // Mais de 24 h vira 24 h; o que já passou vira null.
    try t.expectEqualStrings("{\"invites_disabled_until\":null,\"dms_disabled_until\":\"2027-01-16T08:00:00.000Z\"}", try corpoIncidentes(&b, agora - 5, agora + 90_000, agora));
}

test "servidor geral: widget, link personalizado e modelo" {
    const a = t.allocator;
    var b: [400]u8 = undefined;
    try t.expectEqualStrings("{\"enabled\":true,\"channel_id\":\"5\"}", try corpoWidget(&b, true, 5));
    try t.expectEqualStrings("{\"enabled\":false,\"channel_id\":null}", try corpoWidget(&b, false, 0));
    try t.expect(std.mem.indexOf(u8, try codigoWidget(&b, 42), "widget?id=42&") != null);
    try t.expectEqualStrings("https://discord.com/api/guilds/42/widget.json", try jsonWidget(&b, 42));
    try t.expect(vanityValido("larper-cord") and vanityValido("") and !vanityValido("a") and !vanityValido("tem espaço") and !vanityValido("abcdefghijklmnopqrstuvwxyz"));
    try t.expectEqualStrings("{\"code\":\"larper\"}", try corpoVanity(&b, "LarPer"));
    try t.expectEqualStrings("{\"code\":null}", try corpoVanity(&b, ""));
    try t.expect(modeloValido("Meu modelo", "") and !modeloValido("  ", "") and !modeloValido("x", &(@as([121]u8, @splat('a')))));
    const m = try corpoModelo(a, " Modelo ", " um servidor de jogos ");
    defer a.free(m);
    try t.expectEqualStrings("{\"name\":\"Modelo\",\"description\":\"um servidor de jogos\"}", m);
    const m2 = try corpoModelo(a, "Modelo", "");
    defer a.free(m2);
    try t.expectEqualStrings("{\"name\":\"Modelo\"}", m2);
    try t.expectEqualStrings("https://discord.new/abc", try urlModelo(&b, "abc"));
}

test "servidor geral: poda" {
    const a = t.allocator;
    // Quem pode: Administrador sempre; sem ele, as duas permissões, e nada com PRUNE_REQUIRES_ADMIN.
    try t.expect(podePodar(true, false, false, true));
    try t.expect(podePodar(false, true, true, false));
    try t.expect(!podePodar(false, true, false, false));
    try t.expect(!podePodar(false, false, true, false));
    try t.expect(!podePodar(false, true, true, true));
    var b: [200]u8 = undefined;
    try t.expectEqualStrings("/guilds/5/prune?days=7", try caminhoContaPoda(&b, 5, 7, &.{}));
    try t.expectEqualStrings("/guilds/5/prune?days=30&include_roles=8,9", try caminhoContaPoda(&b, 5, 90, &.{ 8, 9 }));
    const p = try corpoPoda(a, 0, &.{8});
    defer a.free(p);
    try t.expectEqualStrings("{\"days\":1,\"compute_prune_count\":true,\"include_roles\":[\"8\"]}", p);
}
