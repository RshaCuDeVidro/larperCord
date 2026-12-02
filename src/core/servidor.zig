//! Configurações do servidor: canais, cargos, convites, registro de auditoria,
//! emojis e figurinhas, e criar um servidor. Aqui ficam as regras (quem mexe no
//! quê, a hierarquia dos cargos), as tabelas (as permissões agrupadas como o
//! Discord mostra, as ações do registro), os pedidos que vão para a API e os
//! tipos que andam entre a interface e a rede, tudo puro e testado no `zig build
//! test`. A rede fica em net/servidor_net.zig (na demonstração, em
//! net/fake_servidor.zig) e as telas em ui/servidor*.zig.
//!
//! Tudo sai de um clique: um clique, um pedido, nada em lote nem repetido sozinho.
const std = @import("std");
const types = @import("types.zig");
const conta = @import("conta.zig");
const InviteCode = @import("links.zig").InviteCode;
const Id = types.Id;

// --- Permissões ----------------------------------------------------------------------

/// Todas as permissões que o editor de cargos mostra (os bits do Discord).
pub const bit = struct {
    pub const create_instant_invite: u64 = 1 << 0;
    pub const kick_members: u64 = 1 << 1;
    pub const ban_members: u64 = 1 << 2;
    pub const administrator: u64 = 1 << 3;
    pub const manage_channels: u64 = 1 << 4;
    pub const manage_guild: u64 = 1 << 5;
    pub const add_reactions: u64 = 1 << 6;
    pub const view_audit_log: u64 = 1 << 7;
    pub const priority_speaker: u64 = 1 << 8;
    pub const stream: u64 = 1 << 9;
    pub const view_channel: u64 = 1 << 10;
    pub const send_messages: u64 = 1 << 11;
    pub const send_tts_messages: u64 = 1 << 12;
    pub const manage_messages: u64 = 1 << 13;
    pub const embed_links: u64 = 1 << 14;
    pub const attach_files: u64 = 1 << 15;
    pub const read_message_history: u64 = 1 << 16;
    pub const mention_everyone: u64 = 1 << 17;
    pub const use_external_emojis: u64 = 1 << 18;
    pub const view_guild_insights: u64 = 1 << 19;
    pub const connect: u64 = 1 << 20;
    pub const speak: u64 = 1 << 21;
    pub const mute_members: u64 = 1 << 22;
    pub const deafen_members: u64 = 1 << 23;
    pub const move_members: u64 = 1 << 24;
    pub const use_vad: u64 = 1 << 25;
    pub const change_nickname: u64 = 1 << 26;
    pub const manage_nicknames: u64 = 1 << 27;
    pub const manage_roles: u64 = 1 << 28;
    pub const manage_webhooks: u64 = 1 << 29;
    pub const manage_expressions: u64 = 1 << 30;
    pub const use_application_commands: u64 = 1 << 31;
    pub const request_to_speak: u64 = 1 << 32;
    pub const manage_events: u64 = 1 << 33;
    pub const manage_threads: u64 = 1 << 34;
    pub const create_public_threads: u64 = 1 << 35;
    pub const create_private_threads: u64 = 1 << 36;
    pub const use_external_stickers: u64 = 1 << 37;
    pub const send_messages_in_threads: u64 = 1 << 38;
    pub const use_embedded_activities: u64 = 1 << 39;
    pub const moderate_members: u64 = 1 << 40;
    pub const use_soundboard: u64 = 1 << 42;
    pub const create_expressions: u64 = 1 << 43;
    pub const create_events: u64 = 1 << 44;
    pub const use_external_sounds: u64 = 1 << 45;
    pub const send_voice_messages: u64 = 1 << 46;
    pub const set_voice_channel_status: u64 = 1 << 48;
    pub const send_polls: u64 = 1 << 49;
    pub const use_external_apps: u64 = 1 << 50;
    pub const pin_messages: u64 = 1 << 51;
    pub const bypass_slowmode: u64 = 1 << 52;
};

/// Onde a permissão vale: só no servidor (fora das exceções de canal), em
/// canais de texto, em canais de voz, ou em qualquer canal.
pub const Onde = enum(u2) { servidor, texto, voz, todos };

/// `pt` é também a marca do QA; `en` vai pelo i18n.
pub const Permissao = struct { valor: u64, pt: []const u8, en: []const u8, onde: Onde };
pub const Grupo = struct { pt: []const u8, en: []const u8, itens: []const Permissao };

/// Os grupos e a ordem do editor de cargos do Discord.
pub const grupos = [_]Grupo{
    .{ .pt = "Permissões gerais do servidor", .en = "General Server Permissions", .itens = &.{
        .{ .valor = bit.view_channel, .pt = "Ver canais", .en = "View Channels", .onde = .todos },
        .{ .valor = bit.manage_channels, .pt = "Gerenciar canais", .en = "Manage Channels", .onde = .todos },
        .{ .valor = bit.manage_roles, .pt = "Gerenciar cargos", .en = "Manage Roles", .onde = .todos },
        .{ .valor = bit.create_expressions, .pt = "Criar expressões", .en = "Create Expressions", .onde = .servidor },
        .{ .valor = bit.manage_expressions, .pt = "Gerenciar expressões", .en = "Manage Expressions", .onde = .servidor },
        .{ .valor = bit.view_audit_log, .pt = "Ver registro de auditoria", .en = "View Audit Log", .onde = .servidor },
        .{ .valor = bit.view_guild_insights, .pt = "Ver análises do servidor", .en = "View Server Insights", .onde = .servidor },
        .{ .valor = bit.manage_webhooks, .pt = "Gerenciar webhooks", .en = "Manage Webhooks", .onde = .todos },
        .{ .valor = bit.manage_guild, .pt = "Gerenciar servidor", .en = "Manage Server", .onde = .servidor },
    } },
    .{ .pt = "Permissões de membros", .en = "Membership Permissions", .itens = &.{
        .{ .valor = bit.create_instant_invite, .pt = "Criar convite", .en = "Create Invite", .onde = .todos },
        .{ .valor = bit.change_nickname, .pt = "Mudar apelido", .en = "Change Nickname", .onde = .servidor },
        .{ .valor = bit.manage_nicknames, .pt = "Gerenciar apelidos", .en = "Manage Nicknames", .onde = .servidor },
        .{ .valor = bit.kick_members, .pt = "Expulsar membros", .en = "Kick Members", .onde = .servidor },
        .{ .valor = bit.ban_members, .pt = "Banir membros", .en = "Ban Members", .onde = .servidor },
        .{ .valor = bit.moderate_members, .pt = "Castigar membros", .en = "Timeout Members", .onde = .servidor },
    } },
    .{ .pt = "Permissões de canal de texto", .en = "Text Channel Permissions", .itens = &.{
        .{ .valor = bit.send_messages, .pt = "Enviar mensagens e criar posts", .en = "Send Messages and Create Posts", .onde = .todos },
        .{ .valor = bit.send_messages_in_threads, .pt = "Enviar mensagens em threads e posts", .en = "Send Messages in Threads and Posts", .onde = .texto },
        .{ .valor = bit.create_public_threads, .pt = "Criar threads públicas", .en = "Create Public Threads", .onde = .texto },
        .{ .valor = bit.create_private_threads, .pt = "Criar threads privadas", .en = "Create Private Threads", .onde = .texto },
        .{ .valor = bit.embed_links, .pt = "Inserir links", .en = "Embed Links", .onde = .todos },
        .{ .valor = bit.attach_files, .pt = "Anexar arquivos", .en = "Attach Files", .onde = .todos },
        .{ .valor = bit.add_reactions, .pt = "Adicionar reações", .en = "Add Reactions", .onde = .todos },
        .{ .valor = bit.use_external_emojis, .pt = "Usar emojis externos", .en = "Use External Emoji", .onde = .todos },
        .{ .valor = bit.use_external_stickers, .pt = "Usar figurinhas externas", .en = "Use External Stickers", .onde = .todos },
        .{ .valor = bit.mention_everyone, .pt = "Mencionar @everyone, @here e todos os cargos", .en = "Mention @everyone, @here, and All Roles", .onde = .todos },
        .{ .valor = bit.manage_messages, .pt = "Gerenciar mensagens", .en = "Manage Messages", .onde = .todos },
        .{ .valor = bit.pin_messages, .pt = "Fixar mensagens", .en = "Pin Messages", .onde = .todos },
        .{ .valor = bit.bypass_slowmode, .pt = "Ignorar o modo lento", .en = "Bypass Slowmode", .onde = .todos },
        .{ .valor = bit.manage_threads, .pt = "Gerenciar threads e posts", .en = "Manage Threads and Posts", .onde = .texto },
        .{ .valor = bit.read_message_history, .pt = "Ver histórico de mensagens", .en = "Read Message History", .onde = .todos },
        .{ .valor = bit.send_tts_messages, .pt = "Enviar mensagens de texto para voz", .en = "Send Text-to-Speech Messages", .onde = .todos },
        .{ .valor = bit.send_voice_messages, .pt = "Enviar mensagens de voz", .en = "Send Voice Messages", .onde = .todos },
        .{ .valor = bit.send_polls, .pt = "Criar enquetes", .en = "Create Polls", .onde = .todos },
    } },
    .{ .pt = "Permissões de canal de voz", .en = "Voice Channel Permissions", .itens = &.{
        .{ .valor = bit.connect, .pt = "Conectar", .en = "Connect", .onde = .voz },
        .{ .valor = bit.speak, .pt = "Falar", .en = "Speak", .onde = .voz },
        .{ .valor = bit.stream, .pt = "Vídeo", .en = "Video", .onde = .voz },
        .{ .valor = bit.use_soundboard, .pt = "Usar a mesa de som", .en = "Use Soundboard", .onde = .voz },
        .{ .valor = bit.use_external_sounds, .pt = "Usar sons externos", .en = "Use External Sounds", .onde = .voz },
        .{ .valor = bit.use_vad, .pt = "Usar detecção de voz", .en = "Use Voice Activity", .onde = .voz },
        .{ .valor = bit.priority_speaker, .pt = "Voz prioritária", .en = "Priority Speaker", .onde = .voz },
        .{ .valor = bit.mute_members, .pt = "Silenciar membros", .en = "Mute Members", .onde = .voz },
        .{ .valor = bit.deafen_members, .pt = "Ensurdecer membros", .en = "Deafen Members", .onde = .voz },
        .{ .valor = bit.move_members, .pt = "Mover membros", .en = "Move Members", .onde = .voz },
        .{ .valor = bit.set_voice_channel_status, .pt = "Definir status do canal de voz", .en = "Set Voice Channel Status", .onde = .voz },
    } },
    .{ .pt = "Permissões de apps", .en = "Apps Permissions", .itens = &.{
        .{ .valor = bit.use_application_commands, .pt = "Usar comandos de aplicativos", .en = "Use Application Commands", .onde = .todos },
        .{ .valor = bit.use_embedded_activities, .pt = "Usar atividades", .en = "Use Activities", .onde = .voz },
        .{ .valor = bit.use_external_apps, .pt = "Usar apps externos", .en = "Use External Apps", .onde = .todos },
    } },
    .{ .pt = "Permissões de canal de palco", .en = "Stage Channel Permissions", .itens = &.{
        .{ .valor = bit.request_to_speak, .pt = "Pedir para falar", .en = "Request to Speak", .onde = .voz },
    } },
    .{ .pt = "Permissões de eventos", .en = "Events Permissions", .itens = &.{
        .{ .valor = bit.create_events, .pt = "Criar eventos", .en = "Create Events", .onde = .voz },
        .{ .valor = bit.manage_events, .pt = "Gerenciar eventos", .en = "Manage Events", .onde = .voz },
    } },
    .{ .pt = "Permissões avançadas", .en = "Advanced Permissions", .itens = &.{
        .{ .valor = bit.administrator, .pt = "Administrador", .en = "Administrator", .onde = .servidor },
    } },
};

/// A permissão aparece nas exceções deste tipo de canal? (Categoria: as de texto e as de voz.)
pub fn valeNoCanal(onde: Onde, kind: types.ChannelKind) bool {
    return switch (onde) {
        .servidor => false,
        .todos => true,
        .texto => kind != .voice,
        .voz => kind == .voice or kind == .category,
    };
}

// --- Quem pode -------------------------------------------------------------------------

/// O que a regra precisa saber da gente, já tirado do Store.
pub const Eu = struct {
    dono: bool = false,
    /// Nossas permissões no servidor (o dono e o administrador têm todas).
    perms: u64 = 0,
    /// O nosso cargo mais alto (sem cargo nenhum: o @everyone, posição 0).
    topo_pos: i32 = 0,
    topo_id: Id = 0,

    pub fn tem(eu: Eu, b: u64) bool {
        return eu.dono or eu.perms & bit.administrator != 0 or eu.perms & b == b;
    }
};

/// O cargo `a` fica acima de `b`? Posição maior; empatados, o de ID menor (o mais
/// antigo), como o Discord desempata.
pub fn acima(a_pos: i32, a_id: Id, b_pos: i32, b_id: Id) bool {
    if (a_pos != b_pos) return a_pos > b_pos;
    return a_id < b_id;
}

/// Ordem da lista de cargos: de cima para baixo.
pub fn ordemCargos(_: void, a: types.Role, b: types.Role) bool {
    return acima(a.position, a.id, b.position, b.id);
}

/// Editar um cargo (nome, cor, permissões, ordem): precisa de "Gerenciar cargos" e
/// de um cargo estritamente acima dele. O dono mexe em todos. Vale para o
/// administrador também: o Discord recusa mexer num cargo do mesmo nível ou acima.
pub fn podeEditarCargo(eu: Eu, pos: i32, id: Id) bool {
    if (eu.dono) return true;
    if (!eu.tem(bit.manage_roles)) return false;
    return acima(eu.topo_pos, eu.topo_id, pos, id);
}

/// Apagar: o mesmo, menos o @everyone (ID do servidor) e cargo de bot/integração.
pub fn podeApagarCargo(eu: Eu, r: types.Role) bool {
    return r.id != r.guild and !r.managed and podeEditarCargo(eu, r.position, r.id);
}

/// Dar ou tirar um bit (num cargo ou numa exceção de canal): só o que a gente tem.
/// O dono e o administrador têm tudo.
pub fn podeMudarBit(eu: Eu, b: u64) bool {
    return eu.tem(b);
}

/// A mudança de `antes` para `depois` só mexe em bits que a gente tem?
pub fn mudancaPermitida(eu: Eu, antes: u64, depois: u64) bool {
    if (eu.dono or eu.perms & bit.administrator != 0) return true;
    return (antes ^ depois) & ~eu.perms == 0;
}

/// Uma posição na lista de cargos (de cima para baixo, sem o @everyone).
pub const Pos = struct { id: Id, pos: i32 };

/// Move o cargo do índice `de` para `para` na lista (de cima para baixo, sem o
/// @everyone) e escreve em `out` só as posições que mudam, o corpo do PATCH
/// /guilds/{id}/roles. `livre`: o índice do primeiro cargo que dá para mexer (os de
/// cima são o nosso e os acima dele). null = o movimento mexeria num cargo travado.
/// As posições do pedaço livre são as que ele já tinha; repetidas (o Discord deixa
/// acontecer), o pedaço é renumerado de 1 para cima, se couber embaixo do travado.
pub fn reordenar(lista: []const Pos, de: usize, para: usize, livre: usize, out: []Pos) ?[]Pos {
    const n = lista.len;
    if (de >= n or para >= n or de < livre or para < livre or de == para) return null;
    const janela = lista[livre..];
    var distintas = true;
    for (janela[1..], 0..) |p, i| {
        if (p.pos >= janela[i].pos) distintas = false;
    }
    if (!distintas and livre > 0 and lista[livre - 1].pos <= @as(i32, @intCast(janela.len))) return null;
    var k: usize = 0;
    for (janela, 0..) |_, j| {
        // Quem fica no lugar j da janela depois de mover.
        const idx = livre + j;
        const src = if (idx == para) de else if (de < para and idx >= de and idx < para) idx + 1 else if (de > para and idx > para and idx <= de) idx - 1 else idx;
        const nova: i32 = if (distintas) janela[j].pos else @intCast(janela.len - j);
        if (lista[src].pos == nova) continue;
        if (k == out.len) return null;
        out[k] = .{ .id = lista[src].id, .pos = nova };
        k += 1;
    }
    return out[0..k];
}

// --- Exceções de canal -------------------------------------------------------------

/// Cada permissão numa exceção: herda do servidor, permite ou nega.
pub const Tri = enum(u2) { herda, permite, nega };

pub fn triDe(allow: u64, deny: u64, b: u64) Tri {
    if (allow & b != 0) return .permite;
    if (deny & b != 0) return .nega;
    return .herda;
}

pub fn comTri(allow: *u64, deny: *u64, b: u64, t: Tri) void {
    allow.* &= ~b;
    deny.* &= ~b;
    switch (t) {
        .herda => {},
        .permite => allow.* |= b,
        .nega => deny.* |= b,
    }
}

// --- Canais --------------------------------------------------------------------------

/// O `type` do Discord para cada canal que dá para criar aqui.
pub const TipoCanal = enum(u8) { texto = 0, voz = 2, categoria = 4, anuncios = 5, forum = 15 };

pub const max_nome = 100;
/// Tópico: 1024 num canal de texto, 4096 nas diretrizes de um fórum.
pub const max_topico = 1024;
pub const max_topico_forum = 4096;
pub const max_modo_lento: u32 = 21_600;
pub const max_limite_voz: u16 = 99;
/// Taxa de bits (bps): de 8 kbps aos 96 kbps de um servidor sem impulso; com
/// impulso vai até 384 kbps (o Discord recusa o que passar do nível dele).
pub const min_bitrate: u32 = 8_000;
pub const max_bitrate: u32 = 384_000;
pub const max_bitrate_sem_impulso: u32 = 96_000;

/// Os prazos do modo lento que o Discord oferece (s; 0 = desligado).
pub const modos_lentos = [_]u32{ 0, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 21_600 };

/// Até `max` caracteres (não bytes), sem partir um caractere no meio.
pub fn ateCaracteres(s: []const u8, max: usize) []const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len and n < max) : (n += 1) {
        const len = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        if (i + len > s.len) break;
        i += len;
    }
    return s[0..i];
}

/// Quantos caracteres (não bytes).
pub fn caracteres(s: []const u8) usize {
    return std.unicode.utf8CountCodepoints(s) catch s.len;
}

/// O nome como o Discord guarda: canal de texto, anúncios e fórum em minúsculas,
/// com hífen no lugar dos espaços (sem hífens repetidos nem nas pontas); voz e
/// categoria como escritos. Sem espaços nas pontas, até 100 caracteres. `out`
/// precisa de pelo menos `nome.len` bytes.
pub fn nomeCanal(out: []u8, tipo: TipoCanal, nome: []const u8) []const u8 {
    const t = std.mem.trim(u8, nome, " \t\r\n");
    const texto = tipo == .texto or tipo == .anuncios or tipo == .forum;
    var n: usize = 0;
    for (t) |ch| {
        if (n == out.len) break;
        if (!texto) {
            out[n] = if (ch == '\n' or ch == '\r' or ch == '\t') ' ' else ch;
            n += 1;
            continue;
        }
        const c = if (ch == ' ' or ch == '\t' or ch == '\n' or ch == '\r') '-' else std.ascii.toLower(ch);
        if (c == '-' and (n == 0 or out[n - 1] == '-')) continue;
        out[n] = c;
        n += 1;
    }
    var s: []const u8 = out[0..n];
    if (texto) s = std.mem.trimEnd(u8, s, "-");
    return ateCaracteres(s, max_nome);
}

/// Corpo do POST /guilds/{id}/channels. `parent` 0 = fora de categoria (categoria
/// nunca vai dentro de outra). Alocado com `gpa`.
pub fn corpoCriarCanal(gpa: std.mem.Allocator, nome: []const u8, tipo: TipoCanal, parent: Id) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "{\"name\":");
    try conta.writeString(&out, gpa, nome);
    try out.print(gpa, ",\"type\":{d}", .{@intFromEnum(tipo)});
    if (parent != 0 and tipo != .categoria) try out.print(gpa, ",\"parent_id\":\"{d}\"", .{parent});
    try out.append(gpa, '}');
    return out.toOwnedSlice(gpa);
}

/// O que muda num canal (null = fica como está). Textos alocados com o c_allocator.
pub const CanalEdicao = struct {
    nome: ?[]const u8 = null,
    topico: ?[]const u8 = null,
    nsfw: ?bool = null,
    modo_lento: ?u32 = null,
    bitrate: ?u32 = null,
    limite: ?u16 = null,

    pub fn vazia(e: CanalEdicao) bool {
        return e.nome == null and e.topico == null and e.nsfw == null and e.modo_lento == null and e.bitrate == null and e.limite == null;
    }

    pub fn deinit(e: CanalEdicao, gpa: std.mem.Allocator) void {
        if (e.nome) |t| gpa.free(t);
        if (e.topico) |t| gpa.free(t);
    }
};

/// Corpo do PATCH /channels/{id}: só o que mudou, já nos limites do Discord.
pub fn corpoEditarCanal(gpa: std.mem.Allocator, e: CanalEdicao) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.append(gpa, '{');
    var first = true;
    const sep = struct {
        fn f(o: *std.ArrayList(u8), a: std.mem.Allocator, primeiro: *bool, key: []const u8) !void {
            if (!primeiro.*) try o.append(a, ',');
            primeiro.* = false;
            try o.print(a, "\"{s}\":", .{key});
        }
    }.f;
    if (e.nome) |v| {
        try sep(&out, gpa, &first, "name");
        try conta.writeString(&out, gpa, ateCaracteres(v, max_nome));
    }
    if (e.topico) |v| {
        try sep(&out, gpa, &first, "topic");
        try conta.writeString(&out, gpa, ateCaracteres(v, max_topico_forum));
    }
    if (e.nsfw) |v| {
        try sep(&out, gpa, &first, "nsfw");
        try out.print(gpa, "{}", .{v});
    }
    if (e.modo_lento) |v| {
        try sep(&out, gpa, &first, "rate_limit_per_user");
        try out.print(gpa, "{d}", .{@min(v, max_modo_lento)});
    }
    if (e.bitrate) |v| {
        try sep(&out, gpa, &first, "bitrate");
        try out.print(gpa, "{d}", .{std.math.clamp(v, min_bitrate, max_bitrate)});
    }
    if (e.limite) |v| {
        try sep(&out, gpa, &first, "user_limit");
        try out.print(gpa, "{d}", .{@min(v, max_limite_voz)});
    }
    try out.append(gpa, '}');
    return out.toOwnedSlice(gpa);
}

/// Corpo do PUT /channels/{id}/permissions/{alvo}: `type` 0 = cargo, 1 = pessoa.
pub fn corpoPermissao(buf: []u8, membro: bool, allow: u64, deny: u64) ![]const u8 {
    return std.fmt.bufPrint(buf, "{{\"type\":{d},\"allow\":\"{d}\",\"deny\":\"{d}\"}}", .{ @intFromBool(membro), allow, deny });
}

/// O que o editor de um canal mostra e o Store não guarda (GET /channels/{id}).
pub const CanalInfo = struct {
    tipo: u8 = 0,
    nsfw: bool = false,
    bitrate: u32 = 64_000,
    limite: u16 = 0,
};

// --- Cargos ----------------------------------------------------------------------------

pub const max_nome_cargo = 100;
pub const max_cargos = 250;

/// O que muda num cargo (null = fica). O nome alocado com o c_allocator.
pub const CargoEdicao = struct {
    nome: ?[]const u8 = null,
    cor: ?u32 = null,
    separado: ?bool = null,
    mencionavel: ?bool = null,
    permissoes: ?u64 = null,

    pub fn vazia(e: CargoEdicao) bool {
        return e.nome == null and e.cor == null and e.separado == null and e.mencionavel == null and e.permissoes == null;
    }

    pub fn deinit(e: CargoEdicao, gpa: std.mem.Allocator) void {
        if (e.nome) |t| gpa.free(t);
    }
};

/// Corpo do POST (cargo novo) e do PATCH /guilds/{id}/roles/{cargo}: só o que veio.
/// As permissões vão como texto (64 bits não cabem num número do JavaScript).
pub fn corpoCargo(gpa: std.mem.Allocator, e: CargoEdicao) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.append(gpa, '{');
    var first = true;
    if (e.nome) |v| {
        try out.appendSlice(gpa, "\"name\":");
        try conta.writeString(&out, gpa, ateCaracteres(std.mem.trim(u8, v, " \t\r\n"), max_nome_cargo));
        first = false;
    }
    if (e.cor) |v| {
        try out.print(gpa, "{s}\"color\":{d}", .{ if (first) "" else ",", v & 0xffffff });
        first = false;
    }
    if (e.separado) |v| {
        try out.print(gpa, "{s}\"hoist\":{}", .{ if (first) "" else ",", v });
        first = false;
    }
    if (e.mencionavel) |v| {
        try out.print(gpa, "{s}\"mentionable\":{}", .{ if (first) "" else ",", v });
        first = false;
    }
    if (e.permissoes) |v| try out.print(gpa, "{s}\"permissions\":\"{d}\"", .{ if (first) "" else ",", v });
    try out.append(gpa, '}');
    return out.toOwnedSlice(gpa);
}

/// Corpo do PATCH /guilds/{id}/roles (a ordem): [{"id":"…","position":N},…].
pub fn corpoPosicoes(gpa: std.mem.Allocator, lista: []const Pos) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.append(gpa, '[');
    for (lista, 0..) |p, i| try out.print(gpa, "{s}{{\"id\":\"{d}\",\"position\":{d}}}", .{ if (i > 0) "," else "", p.id, p.pos });
    try out.append(gpa, ']');
    return out.toOwnedSlice(gpa);
}

/// As cores prontas do editor de cargos (as do Discord).
pub const cores = [_]u32{ 0x1abc9c, 0x2ecc71, 0x3498db, 0x9b59b6, 0xe91e63, 0xf1c40f, 0xe67e22, 0xe74c3c, 0x95a5a6, 0x607d8b, 0x11806a, 0x1f8b4c, 0x206694, 0x71368a, 0xad1457, 0xc27c0e, 0xa84300, 0x992d22, 0x979c9f, 0x546e7a };

/// "#RRGGBB" ou "RRGGBB" (ou "#RGB") -> cor; null = não é uma cor.
pub fn corDeTexto(s_in: []const u8) ?u32 {
    var s = std.mem.trim(u8, s_in, " \t");
    if (s.len > 0 and s[0] == '#') s = s[1..];
    if (s.len == 3) {
        var v: u32 = 0;
        for (s) |ch| {
            const x = std.fmt.charToDigit(ch, 16) catch return null;
            v = (v << 8) | (@as(u32, x) * 17);
        }
        return v;
    }
    if (s.len != 6) return null;
    return std.fmt.parseInt(u32, s, 16) catch null;
}

// --- Convites ----------------------------------------------------------------------------

/// Um convite do servidor (GET /guilds/{id}/invites).
pub const Convite = struct {
    code: InviteCode,
    canal: Id = 0,
    autor: Id = 0,
    usos: u32 = 0,
    /// 0 = sem limite.
    max_usos: u32 = 0,
    /// Quando vence (s Unix; 0 = nunca).
    vence_s: i64 = 0,
    temporario: bool = false,
};

// --- Entre a interface e a rede ----------------------------------------------------------------

/// Pedidos (interface -> rede). Textos e caminhos alocados com o c_allocator; a rede
/// libera (`freeCmd`). `req` volta na resposta.
pub const Cmd = union(enum) {
    /// GET /channels/{id}: o que o editor precisa e o Store não guarda.
    canal: struct { req: u32, channel: Id },
    convites: struct { req: u32, guild: Id },
    criar_canal: struct { req: u32, guild: Id, parent: Id = 0, tipo: TipoCanal, nome: []const u8 },
    editar_canal: struct { req: u32, channel: Id, e: CanalEdicao },
    apagar_canal: struct { req: u32, channel: Id },
    permissao: struct { req: u32, channel: Id, alvo: Id, membro: bool, allow: u64, deny: u64 },
    tirar_permissao: struct { req: u32, channel: Id, alvo: Id },
    criar_cargo: struct { req: u32, guild: Id, e: CargoEdicao },
    editar_cargo: struct { req: u32, guild: Id, role: Id, e: CargoEdicao },
    apagar_cargo: struct { req: u32, guild: Id, role: Id },
    posicoes: struct { req: u32, guild: Id, lista: []const Pos },
    revogar_convite: struct { req: u32, code: InviteCode },

    pub fn reqDe(c: Cmd) u32 {
        return switch (c) {
            inline else => |x| x.req,
        };
    }
};

pub fn freeCmd(gpa: std.mem.Allocator, cmd: Cmd) void {
    switch (cmd) {
        .criar_canal => |x| gpa.free(x.nome),
        .editar_canal => |x| x.e.deinit(gpa),
        .criar_cargo => |x| x.e.deinit(gpa),
        .editar_cargo => |x| x.e.deinit(gpa),
        .posicoes => |x| gpa.free(x.lista),
        else => {},
    }
}

/// Como um pedido de mudança terminou: `status` HTTP (0 = nem chegou), o `code` do
/// erro do Discord e o ID do que nasceu (canal, cargo, servidor).
pub const Feito = struct { req: u32, ok: bool, status: u16 = 0, code: u32 = 0, id: Id = 0 };

/// Respostas (rede -> interface). As listas passam para quem recebe.
pub const Event = union(enum) {
    feito: Feito,
    canal: struct { req: u32, channel: Id, ok: bool, info: CanalInfo = .{} },
    convites: struct { req: u32, guild: Id, ok: bool, list: []Convite = &.{} },
};

/// Libera as listas de uma resposta que ninguém quis.
pub fn freeEvent(gpa: std.mem.Allocator, e: Event) void {
    switch (e) {
        .convites => |x| if (x.list.len > 0) gpa.free(x.list),
        else => {},
    }
}

/// O pedido que a rede manda para o Discord: método, caminho e corpo JSON. Os de
/// leitura e os que leem um arquivo (emoji, figurinha, servidor com ícone) a rede
/// monta à parte; os outros saem todos daqui. `caminho` e `corpo` com `gpa`.
pub const Pedido = struct {
    metodo: [:0]const u8,
    caminho: []u8,
    corpo: ?[]u8 = null,

    pub fn deinit(p: Pedido, gpa: std.mem.Allocator) void {
        gpa.free(p.caminho);
        if (p.corpo) |b| gpa.free(b);
    }
};

pub fn pedido(gpa: std.mem.Allocator, cmd: Cmd) !?Pedido {
    const P = std.fmt.allocPrint;
    return switch (cmd) {
        .criar_canal => |x| .{ .metodo = "POST", .caminho = try P(gpa, "/guilds/{d}/channels", .{x.guild}), .corpo = try corpoCriarCanal(gpa, x.nome, x.tipo, x.parent) },
        .editar_canal => |x| .{ .metodo = "PATCH", .caminho = try P(gpa, "/channels/{d}", .{x.channel}), .corpo = try corpoEditarCanal(gpa, x.e) },
        .apagar_canal => |x| .{ .metodo = "DELETE", .caminho = try P(gpa, "/channels/{d}", .{x.channel}) },
        .permissao => |x| blk: {
            var b: [96]u8 = undefined;
            break :blk .{ .metodo = "PUT", .caminho = try P(gpa, "/channels/{d}/permissions/{d}", .{ x.channel, x.alvo }), .corpo = try gpa.dupe(u8, try corpoPermissao(&b, x.membro, x.allow, x.deny)) };
        },
        .tirar_permissao => |x| .{ .metodo = "DELETE", .caminho = try P(gpa, "/channels/{d}/permissions/{d}", .{ x.channel, x.alvo }) },
        .criar_cargo => |x| .{ .metodo = "POST", .caminho = try P(gpa, "/guilds/{d}/roles", .{x.guild}), .corpo = try corpoCargo(gpa, x.e) },
        .editar_cargo => |x| .{ .metodo = "PATCH", .caminho = try P(gpa, "/guilds/{d}/roles/{d}", .{ x.guild, x.role }), .corpo = try corpoCargo(gpa, x.e) },
        .apagar_cargo => |x| .{ .metodo = "DELETE", .caminho = try P(gpa, "/guilds/{d}/roles/{d}", .{ x.guild, x.role }) },
        .posicoes => |x| .{ .metodo = "PATCH", .caminho = try P(gpa, "/guilds/{d}/roles", .{x.guild}), .corpo = try corpoPosicoes(gpa, x.lista) },
        .revogar_convite => |x| .{ .metodo = "DELETE", .caminho = try P(gpa, "/invites/{s}", .{x.code.slice()}) },
        .canal => null,
        .convites => null,
    };
}

/// O ID do que a demonstração cria no pedido `req`: o app (que já põe no Store) e o
/// gateway falso (que responde) chegam ao mesmo sem combinar nada.
pub fn idDemo(req: u32) Id {
    return (@as(Id, 1) << 58) | req;
}

/// Por que o Discord recusou, em palavras (status HTTP e o `code` do JSON).
pub fn erro(status: u16, code: u32) struct { pt: []const u8, en: []const u8 } {
    return switch (code) {
        50013 => .{ .pt = "Falta permissão para isso (ou o cargo está acima do seu).", .en = "Missing permissions (or the role is above yours)." },
        50001 => .{ .pt = "Sem acesso a isso.", .en = "Missing access." },
        50035 => .{ .pt = "O Discord não aceitou um dos campos (nome, tamanho ou formato).", .en = "Discord rejected one of the fields (name, size or format)." },
        50045 => .{ .pt = "O arquivo é grande demais.", .en = "The file is too large." },
        30005 => .{ .pt = "O servidor chegou ao máximo de cargos.", .en = "The server has reached the maximum number of roles." },
        30008 => .{ .pt = "O servidor chegou ao máximo de emojis.", .en = "The server has reached the maximum number of emoji." },
        30013 => .{ .pt = "O servidor chegou ao máximo de canais.", .en = "The server has reached the maximum number of channels." },
        30039 => .{ .pt = "O servidor chegou ao máximo de figurinhas.", .en = "The server has reached the maximum number of stickers." },
        30001 => .{ .pt = "Esta conta já está no máximo de servidores.", .en = "This account is already in the maximum number of servers." },
        10003 => .{ .pt = "Esse canal não existe mais.", .en = "That channel no longer exists." },
        10006 => .{ .pt = "Esse convite não existe mais.", .en = "That invite no longer exists." },
        10011 => .{ .pt = "Esse cargo não existe mais.", .en = "That role no longer exists." },
        10014 => .{ .pt = "Esse emoji não existe mais.", .en = "That emoji no longer exists." },
        10060 => .{ .pt = "Essa figurinha não existe mais.", .en = "That sticker no longer exists." },
        60003 => .{ .pt = "Este servidor pede autenticação em dois fatores para isso.", .en = "This server requires two-factor authentication for this." },
        else => switch (status) {
            0 => .{ .pt = "Sem conexão com o Discord.", .en = "No connection to Discord." },
            401 => .{ .pt = "O Discord não aceitou a sessão.", .en = "Discord rejected the session." },
            403 => .{ .pt = "O Discord recusou: sem permissão.", .en = "Discord refused: forbidden." },
            404 => .{ .pt = "Não encontrado no Discord.", .en = "Not found on Discord." },
            429 => .{ .pt = "Muitas ações seguidas: tente daqui a pouco.", .en = "Too many actions in a row: try again shortly." },
            else => .{ .pt = "O Discord recusou o pedido.", .en = "Discord refused the request." },
        },
    };
}

// --- Testes -------------------------------------------------------------------------------

const testing = std.testing;

test "servidor: hierarquia dos cargos" {
    const mod_role: Eu = .{ .perms = bit.manage_roles | bit.kick_members, .topo_pos = 5, .topo_id = 50 };
    // Abaixo: pode; mesmo nível ou acima: não.
    try testing.expect(podeEditarCargo(mod_role, 4, 40));
    try testing.expect(!podeEditarCargo(mod_role, 5, 50));
    try testing.expect(!podeEditarCargo(mod_role, 7, 70));
    // Empate de posição: o de ID menor fica acima.
    try testing.expect(podeEditarCargo(mod_role, 5, 51));
    try testing.expect(!podeEditarCargo(mod_role, 5, 49));
    // Sem "Gerenciar cargos", nada.
    var sem = mod_role;
    sem.perms = bit.kick_members;
    try testing.expect(!podeEditarCargo(sem, 1, 10));
    // Administrador tem a permissão, mas a hierarquia vale para ele também.
    const adm: Eu = .{ .perms = bit.administrator, .topo_pos = 3, .topo_id = 30 };
    try testing.expect(podeEditarCargo(adm, 2, 20));
    try testing.expect(!podeEditarCargo(adm, 3, 30));
    // O dono mexe em tudo.
    const dono: Eu = .{ .dono = true };
    try testing.expect(podeEditarCargo(dono, 100, 1));
    // Apagar: nunca o @everyone nem cargo de integração.
    try testing.expect(!podeApagarCargo(dono, .{ .id = 9, .guild = 9, .name = "@everyone" }));
    try testing.expect(!podeApagarCargo(dono, .{ .id = 10, .guild = 9, .name = "bot", .managed = true, .position = 1 }));
    try testing.expect(podeApagarCargo(mod_role, .{ .id = 40, .guild = 9, .name = "x", .position = 4 }));
}

test "servidor: só dá ou tira o que tem" {
    const eu: Eu = .{ .perms = bit.manage_roles | bit.send_messages | bit.view_channel, .topo_pos = 5 };
    try testing.expect(podeMudarBit(eu, bit.send_messages));
    try testing.expect(!podeMudarBit(eu, bit.ban_members));
    try testing.expect(!podeMudarBit(eu, bit.administrator));
    try testing.expect(mudancaPermitida(eu, bit.view_channel, bit.view_channel | bit.send_messages));
    try testing.expect(!mudancaPermitida(eu, 0, bit.ban_members));
    // Tirar o que a gente não tem também não pode.
    try testing.expect(!mudancaPermitida(eu, bit.ban_members, 0));
    // Mexer em outro bit deixando um que não temos como estava: pode.
    try testing.expect(mudancaPermitida(eu, bit.ban_members, bit.ban_members | bit.send_messages));
    const adm: Eu = .{ .perms = bit.administrator };
    try testing.expect(mudancaPermitida(adm, 0, std.math.maxInt(u64)));
    try testing.expect(podeMudarBit(adm, bit.ban_members));
    try testing.expect(podeMudarBit(.{ .dono = true }, bit.administrator));
}

test "servidor: reordenar cargos" {
    // De cima para baixo: 5 (o nosso, travado), 4, 3, 2, 1.
    const lista = [_]Pos{ .{ .id = 50, .pos = 5 }, .{ .id = 40, .pos = 4 }, .{ .id = 30, .pos = 3 }, .{ .id = 20, .pos = 2 }, .{ .id = 10, .pos = 1 } };
    var out: [8]Pos = undefined;
    // O de baixo vai para o topo do pedaço livre: 10 fica em 4, os outros descem um.
    const m = reordenar(&lista, 4, 1, 1, &out).?;
    try testing.expectEqual(@as(usize, 4), m.len);
    try testing.expectEqual(Pos{ .id = 10, .pos = 4 }, m[0]);
    try testing.expectEqual(Pos{ .id = 40, .pos = 3 }, m[1]);
    try testing.expectEqual(Pos{ .id = 30, .pos = 2 }, m[2]);
    try testing.expectEqual(Pos{ .id = 20, .pos = 1 }, m[3]);
    // Um degrau para baixo: só os dois trocam.
    const m2 = reordenar(&lista, 2, 3, 1, &out).?;
    try testing.expectEqual(@as(usize, 2), m2.len);
    try testing.expectEqual(Pos{ .id = 20, .pos = 3 }, m2[0]);
    try testing.expectEqual(Pos{ .id = 30, .pos = 2 }, m2[1]);
    // Nada acima do nosso cargo: nem sair de lá nem ir para lá.
    try testing.expect(reordenar(&lista, 0, 2, 1, &out) == null);
    try testing.expect(reordenar(&lista, 3, 0, 1, &out) == null);
    try testing.expect(reordenar(&lista, 2, 2, 1, &out) == null);
    // Posições repetidas: o pedaço livre é renumerado de 1 para cima.
    const rep = [_]Pos{ .{ .id = 50, .pos = 9 }, .{ .id = 40, .pos = 2 }, .{ .id = 30, .pos = 2 }, .{ .id = 20, .pos = 1 } };
    const m3 = reordenar(&rep, 3, 1, 1, &out).?;
    try testing.expectEqual(@as(usize, 2), m3.len);
    try testing.expectEqual(Pos{ .id = 20, .pos = 3 }, m3[0]);
    try testing.expectEqual(Pos{ .id = 30, .pos = 1 }, m3[1]);
    // Repetidas sem espaço embaixo do travado: não arrisca.
    const apertado = [_]Pos{ .{ .id = 50, .pos = 2 }, .{ .id = 40, .pos = 1 }, .{ .id = 30, .pos = 1 } };
    try testing.expect(reordenar(&apertado, 2, 1, 1, &out) == null);
    // O dono (livre = 0) move o de cima.
    const m4 = reordenar(&lista, 0, 4, 0, &out).?;
    try testing.expectEqual(@as(usize, 5), m4.len);
    try testing.expectEqual(Pos{ .id = 40, .pos = 5 }, m4[0]);
    try testing.expectEqual(Pos{ .id = 50, .pos = 1 }, m4[4]);
}

test "servidor: exceções com três estados" {
    var allow: u64 = bit.send_messages;
    var deny: u64 = bit.attach_files;
    try testing.expectEqual(Tri.permite, triDe(allow, deny, bit.send_messages));
    try testing.expectEqual(Tri.nega, triDe(allow, deny, bit.attach_files));
    try testing.expectEqual(Tri.herda, triDe(allow, deny, bit.view_channel));
    comTri(&allow, &deny, bit.send_messages, .nega);
    try testing.expectEqual(@as(u64, 0), allow);
    try testing.expectEqual(bit.send_messages | bit.attach_files, deny);
    comTri(&allow, &deny, bit.attach_files, .herda);
    try testing.expectEqual(bit.send_messages, deny);
    var b: [96]u8 = undefined;
    try testing.expectEqualStrings("{\"type\":0,\"allow\":\"2048\",\"deny\":\"0\"}", try corpoPermissao(&b, false, 2048, 0));
    try testing.expectEqualStrings("{\"type\":1,\"allow\":\"0\",\"deny\":\"1024\"}", try corpoPermissao(&b, true, 0, 1024));
    // Na exceção de canal só entra o que vale no canal.
    try testing.expect(!valeNoCanal(.servidor, .text));
    try testing.expect(valeNoCanal(.voz, .voice) and !valeNoCanal(.voz, .text) and valeNoCanal(.voz, .category));
    try testing.expect(valeNoCanal(.texto, .forum) and !valeNoCanal(.texto, .voice));
}

test "servidor: nome de canal" {
    var b: [256]u8 = undefined;
    try testing.expectEqualStrings("bate-papo-geral", nomeCanal(&b, .texto, "  Bate Papo   Geral "));
    try testing.expectEqualStrings("avisos", nomeCanal(&b, .anuncios, "--Avisos--"));
    try testing.expectEqualStrings("Sala de Voz", nomeCanal(&b, .voz, " Sala de Voz "));
    try testing.expectEqualStrings("Categoria Ação", nomeCanal(&b, .categoria, "Categoria Ação"));
    // Acentos ficam (só o ASCII vira minúscula).
    try testing.expectEqualStrings("ação", nomeCanal(&b, .texto, "ação"));
    var long: [150]u8 = undefined;
    @memset(&long, 'a');
    try testing.expectEqual(@as(usize, 100), nomeCanal(&b, .texto, &long).len);
    try testing.expectEqualStrings("", nomeCanal(&b, .texto, "   "));
    try testing.expectEqual(@as(usize, 3), caracteres("açã"));
    try testing.expectEqualStrings("aç", ateCaracteres("açã", 2));
}

test "servidor: corpos de canal" {
    const a = testing.allocator;
    const c1 = try corpoCriarCanal(a, "geral", .texto, 77);
    defer a.free(c1);
    try testing.expectEqualStrings("{\"name\":\"geral\",\"type\":0,\"parent_id\":\"77\"}", c1);
    const c2 = try corpoCriarCanal(a, "Coisas", .categoria, 77);
    defer a.free(c2);
    try testing.expectEqualStrings("{\"name\":\"Coisas\",\"type\":4}", c2);
    const c3 = try corpoCriarCanal(a, "Voz \"1\"", .voz, 0);
    defer a.free(c3);
    try testing.expectEqualStrings("{\"name\":\"Voz \\\"1\\\"\",\"type\":2}", c3);
    const e1 = try corpoEditarCanal(a, .{ .nome = "novo", .nsfw = true, .modo_lento = 99_999 });
    defer a.free(e1);
    try testing.expectEqualStrings("{\"name\":\"novo\",\"nsfw\":true,\"rate_limit_per_user\":21600}", e1);
    const e2 = try corpoEditarCanal(a, .{ .bitrate = 1000, .limite = 500, .topico = "a\nb" });
    defer a.free(e2);
    try testing.expectEqualStrings("{\"topic\":\"a\\nb\",\"bitrate\":8000,\"user_limit\":99}", e2);
    try testing.expect((CanalEdicao{}).vazia() and !(CanalEdicao{ .nsfw = false }).vazia());
}

test "servidor: corpos de cargo e de ordem" {
    const a = testing.allocator;
    const c1 = try corpoCargo(a, .{ .nome = "  mods ", .cor = 0x1abc9c, .separado = true, .mencionavel = false, .permissoes = (1 << 40) | 2 });
    defer a.free(c1);
    try testing.expectEqualStrings("{\"name\":\"mods\",\"color\":1752220,\"hoist\":true,\"mentionable\":false,\"permissions\":\"1099511627778\"}", c1);
    const c2 = try corpoCargo(a, .{ .permissoes = 0 });
    defer a.free(c2);
    try testing.expectEqualStrings("{\"permissions\":\"0\"}", c2);
    const p = try corpoPosicoes(a, &.{ .{ .id = 1, .pos = 3 }, .{ .id = 2, .pos = 2 } });
    defer a.free(p);
    try testing.expectEqualStrings("[{\"id\":\"1\",\"position\":3},{\"id\":\"2\",\"position\":2}]", p);
    try testing.expectEqual(@as(?u32, 0xff8800), corDeTexto("#FF8800"));
    try testing.expectEqual(@as(?u32, 0xff8800), corDeTexto("ff8800"));
    try testing.expectEqual(@as(?u32, 0xffaa00), corDeTexto("#fa0"));
    try testing.expect(corDeTexto("#12345") == null and corDeTexto("zzzzzz") == null);
}

test "servidor: pedidos de canal" {
    const a = testing.allocator;
    const p2 = (try pedido(a, .{ .permissao = .{ .req = 1, .channel = 3, .alvo = 5, .membro = false, .allow = 1024, .deny = 0 } })).?;
    defer p2.deinit(a);
    try testing.expectEqualStrings("PUT", p2.metodo);
    try testing.expectEqualStrings("/channels/3/permissions/5", p2.caminho);
    try testing.expectEqualStrings("{\"type\":0,\"allow\":\"1024\",\"deny\":\"0\"}", p2.corpo.?);
    try testing.expect(try pedido(a, .{ .canal = .{ .req = 1, .channel = 3 } }) == null);
    try testing.expect(std.mem.indexOf(u8, erro(403, 50013).en, "Missing permissions") != null);
}

test "servidor: pedidos de cargo" {
    const a = testing.allocator;
    const p1 = (try pedido(a, .{ .apagar_cargo = .{ .req = 1, .guild = 5, .role = 9 } })).?;
    defer p1.deinit(a);
    try testing.expectEqualStrings("DELETE", p1.metodo);
    try testing.expectEqualStrings("/guilds/5/roles/9", p1.caminho);
    try testing.expect(p1.corpo == null);
}

test "servidor: pedidos de convite" {
    const a = testing.allocator;
    const p3 = (try pedido(a, .{ .revogar_convite = .{ .req = 1, .code = InviteCode.init("abc") } })).?;
    defer p3.deinit(a);
    try testing.expectEqualStrings("DELETE", p3.metodo);
    try testing.expectEqualStrings("/invites/abc", p3.caminho);
    try testing.expect(try pedido(a, .{ .convites = .{ .req = 1, .guild = 5 } }) == null);
}
