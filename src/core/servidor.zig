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
const ordem = @import("canais_ordem.zig");
pub const automod = @import("automod.zig");
pub const geral = @import("servidor_geral.zig");
pub const membros = @import("membros_admin.zig");
pub const comunidade = @import("comunidade.zig");
pub const sons = @import("sons_servidor.zig");
pub const cores_cargo = @import("cores_cargo.zig");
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

/// O ícone de um cargo (recurso ROLE_ICONS): tirar, um emoji ou uma imagem (o caminho
/// do arquivo; a rede lê e manda como `data:` URI). Textos com o c_allocator.
pub const Icone = union(enum) {
    tirar,
    emoji: []const u8,
    imagem: [:0]const u8,
};

/// A imagem de um ícone de cargo: até 256 KB, como a de um emoji.
pub const max_icone_bytes: u64 = 256 * 1024;

/// Um emoji (não um texto): sem letras, números nem espaços do ASCII, até 32 bytes. O
/// Discord confere o resto ("Invalid emoji").
pub fn emojiValido(s_in: []const u8) bool {
    const s = std.mem.trim(u8, s_in, " \t\r\n");
    if (s.len == 0 or s.len > 32) return false;
    // Um dígito ou # só vale como tecla (1️⃣, #️⃣): com o seletor de variação depois.
    if (s[0] < 0x80 and !((std.ascii.isDigit(s[0]) or s[0] == '#' or s[0] == '*') and s.len > 1 and s[1] >= 0x80)) return false;
    for (s[1..]) |ch| if (std.ascii.isAlphanumeric(ch) or ch == ' ') return false;
    _ = std.unicode.utf8CountCodepoints(s) catch return false;
    return true;
}

/// O que muda num cargo (null = fica). O nome alocado com o c_allocator.
pub const CargoEdicao = struct {
    nome: ?[]const u8 = null,
    cor: ?u32 = null,
    /// As cores com degradê (só nos servidores com ENHANCED_ROLE_COLORS): vão no `colors`
    /// no lugar do `cor`.
    cores: ?cores_cargo.Cores = null,
    separado: ?bool = null,
    mencionavel: ?bool = null,
    permissoes: ?u64 = null,
    icone: ?Icone = null,

    pub fn vazia(e: CargoEdicao) bool {
        return e.nome == null and e.cor == null and e.cores == null and e.separado == null and e.mencionavel == null and e.permissoes == null and e.icone == null;
    }

    pub fn deinit(e: CargoEdicao, gpa: std.mem.Allocator) void {
        if (e.nome) |t| gpa.free(t);
        if (e.icone) |ic| switch (ic) {
            .tirar => {},
            .emoji => |t| gpa.free(t),
            .imagem => |t| gpa.free(t),
        };
    }
};

/// Corpo do POST (cargo novo) e do PATCH /guilds/{id}/roles/{cargo}: só o que veio.
/// As permissões vão como texto (64 bits não cabem num número do JavaScript). Com uma
/// imagem de ícone, quem monta é `corpoCargoCom` (a rede lê o arquivo).
pub fn corpoCargo(gpa: std.mem.Allocator, e: CargoEdicao) ![]u8 {
    return corpoCargoCom(gpa, e, null);
}

/// `imagem`: o `data:` URI do ícone novo (quando `e.icone` é `.imagem`).
pub fn corpoCargoCom(gpa: std.mem.Allocator, e: CargoEdicao, imagem: ?[]const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.append(gpa, '{');
    var first = true;
    if (e.nome) |v| {
        try out.appendSlice(gpa, "\"name\":");
        try conta.writeString(&out, gpa, ateCaracteres(std.mem.trim(u8, v, " \t\r\n"), max_nome_cargo));
        first = false;
    }
    if (e.cores) |v| {
        if (!first) try out.append(gpa, ',');
        try cores_cargo.escrever(&out, gpa, v);
        first = false;
    } else if (e.cor) |v| {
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
    if (e.permissoes) |v| {
        try out.print(gpa, "{s}\"permissions\":\"{d}\"", .{ if (first) "" else ",", v });
        first = false;
    }
    // Um ícone tira o outro: imagem e emoji não convivem.
    if (e.icone) |ic| {
        try out.appendSlice(gpa, if (first) "" else ",");
        switch (ic) {
            .tirar => try out.appendSlice(gpa, "\"icon\":null,\"unicode_emoji\":null"),
            .emoji => |t| {
                try out.appendSlice(gpa, "\"icon\":null,\"unicode_emoji\":");
                try conta.writeString(&out, gpa, std.mem.trim(u8, t, " \t\r\n"));
            },
            .imagem => {
                try out.appendSlice(gpa, "\"unicode_emoji\":null,\"icon\":");
                if (imagem) |u| try conta.writeString(&out, gpa, u) else try out.appendSlice(gpa, "null");
            },
        }
    }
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

// --- Emojis e figurinhas -------------------------------------------------------------------

pub const max_emoji_bytes: u64 = 256 * 1024;
pub const max_figurinha_bytes: u64 = 512 * 1024;

/// Nome de emoji: 2 a 32 de letras, números e "_" (o resto vira "_", como o cliente
/// oficial faz ao subir um arquivo). `out` com pelo menos 32 bytes.
pub fn nomeEmoji(out: []u8, nome: []const u8) []const u8 {
    const base = std.fs.path.stem(std.mem.trim(u8, nome, " \t\r\n"));
    var n: usize = 0;
    for (base) |ch| {
        if (n == out.len or n == 32) break;
        // Um caractere de vários bytes vira um "_" só.
        if (ch & 0xC0 == 0x80) continue;
        out[n] = if (std.ascii.isAlphanumeric(ch) or ch == '_') ch else '_';
        n += 1;
    }
    return out[0..n];
}

pub fn nomeEmojiValido(nome: []const u8) bool {
    if (nome.len < 2 or nome.len > 32) return false;
    for (nome) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_') return false;
    return true;
}

/// Figurinha: nome de 2 a 30, descrição vazia ou de 2 a 100, tags de 1 a 200.
pub fn figurinhaValida(nome: []const u8, descricao: []const u8, tags: []const u8) bool {
    const n = caracteres(std.mem.trim(u8, nome, " "));
    const dsc = caracteres(std.mem.trim(u8, descricao, " "));
    const t = caracteres(std.mem.trim(u8, tags, " "));
    return n >= 2 and n <= 30 and (dsc == 0 or (dsc >= 2 and dsc <= 100)) and t >= 1 and t <= 200;
}

/// O tipo do arquivo de uma figurinha pela extensão (PNG/APNG e GIF; Lottie só para
/// servidores verificados ou parceiros, fora daqui).
pub fn tipoFigurinha(path: []const u8) ?[]const u8 {
    const ext = std.fs.path.extension(path);
    if (std.ascii.eqlIgnoreCase(ext, ".png") or std.ascii.eqlIgnoreCase(ext, ".apng")) return "image/png";
    if (std.ascii.eqlIgnoreCase(ext, ".gif")) return "image/gif";
    return null;
}

/// Corpo do POST /guilds/{id}/emojis (`imagem`: o `data:` URI).
pub fn corpoEmoji(gpa: std.mem.Allocator, nome: []const u8, imagem: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "{\"name\":");
    try conta.writeString(&out, gpa, nome);
    try out.appendSlice(gpa, ",\"image\":");
    try conta.writeString(&out, gpa, imagem);
    try out.append(gpa, '}');
    return out.toOwnedSlice(gpa);
}

/// Corpo do PATCH de uma figurinha (e o de um emoji, só com o nome).
pub fn corpoFigurinha(gpa: std.mem.Allocator, nome: []const u8, descricao: ?[]const u8, tags: ?[]const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "{\"name\":");
    try conta.writeString(&out, gpa, std.mem.trim(u8, nome, " "));
    if (descricao) |v| {
        try out.appendSlice(gpa, ",\"description\":");
        try conta.writeString(&out, gpa, std.mem.trim(u8, v, " "));
    }
    if (tags) |v| {
        try out.appendSlice(gpa, ",\"tags\":");
        try conta.writeString(&out, gpa, std.mem.trim(u8, v, " "));
    }
    try out.append(gpa, '}');
    return out.toOwnedSlice(gpa);
}

// --- Criar servidor --------------------------------------------------------------------

/// O modelo "Criar o meu" do cliente oficial (os canais padrão de um servidor novo).
pub const modelo_padrao = "2TffvPucqHkN";

/// Corpo do POST /guilds. Nome de 2 a 100 (sem os espaços das pontas); `icone`:
/// o `data:` URI, ou null.
pub fn corpoCriarServidor(gpa: std.mem.Allocator, nome: []const u8, icone: ?[]const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "{\"name\":");
    try conta.writeString(&out, gpa, ateCaracteres(std.mem.trim(u8, nome, " \t\r\n"), max_nome));
    try out.appendSlice(gpa, ",\"icon\":");
    if (icone) |u| try conta.writeString(&out, gpa, u) else try out.appendSlice(gpa, "null");
    try out.appendSlice(gpa, ",\"channels\":[],\"system_channel_id\":null,\"guild_template_code\":\"" ++ modelo_padrao ++ "\"}");
    return out.toOwnedSlice(gpa);
}

pub fn nomeServidorValido(nome: []const u8) bool {
    const n = caracteres(std.mem.trim(u8, nome, " \t\r\n"));
    return n >= 2 and n <= max_nome;
}

// --- Excluir e passar o servidor ----------------------------------------------------------

/// Excluir o servidor pede o nome digitado, como no Discord: igual ao de agora (sem os
/// espaços das pontas, com as maiúsculas como estão).
pub fn nomeConfere(digitado: []const u8, nome: []const u8) bool {
    const t = std.mem.trim(u8, digitado, " \t\r\n");
    return t.len > 0 and std.mem.eql(u8, t, std.mem.trim(u8, nome, " \t\r\n"));
}

/// O código do e-mail para passar o servidor: só números (o Discord manda 6).
pub fn codigoDonoValido(code: []const u8) bool {
    const t = std.mem.trim(u8, code, " ");
    if (t.len < 4 or t.len > 10) return false;
    for (t) |ch| if (!std.ascii.isDigit(ch)) return false;
    return true;
}

/// O corpo do PATCH que passa o servidor: o novo dono e, sem 2FA, o código do e-mail.
pub fn corpoTransferir(buf: []u8, user: Id, code: []const u8) []const u8 {
    const t = std.mem.trim(u8, code, " ");
    if (t.len == 0) return std.fmt.bufPrint(buf, "{{\"owner_id\":\"{d}\"}}", .{user}) catch "";
    return std.fmt.bufPrint(buf, "{{\"owner_id\":\"{d}\",\"code\":\"{s}\"}}", .{ user, t }) catch "";
}

test "excluir e passar o servidor: o nome digitado, o código e o corpo" {
    try std.testing.expect(nomeConfere("Meu Servidor", "Meu Servidor"));
    try std.testing.expect(nomeConfere("  Meu Servidor ", "Meu Servidor"));
    // As maiúsculas contam, e vazio nunca confere.
    try std.testing.expect(!nomeConfere("meu servidor", "Meu Servidor"));
    try std.testing.expect(!nomeConfere("", ""));
    try std.testing.expect(!nomeConfere("Meu", "Meu Servidor"));
    try std.testing.expect(codigoDonoValido("123456"));
    try std.testing.expect(!codigoDonoValido("12a456"));
    try std.testing.expect(!codigoDonoValido("12"));
    var b: [96]u8 = undefined;
    try std.testing.expectEqualStrings("{\"owner_id\":\"42\"}", corpoTransferir(&b, 42, ""));
    try std.testing.expectEqualStrings("{\"owner_id\":\"42\",\"code\":\"123456\"}", corpoTransferir(&b, 42, " 123456 "));
    const gpa = std.testing.allocator;
    const del = (try pedido(gpa, .{ .apagar_servidor = .{ .req = 1, .guild = 9 } })).?;
    defer del.deinit(gpa);
    try std.testing.expectEqualStrings("DELETE", del.metodo);
    try std.testing.expectEqualStrings("/guilds/9", del.caminho);
    const pin = (try pedido(gpa, .{ .codigo_dono = .{ .req = 1, .guild = 9 } })).?;
    defer pin.deinit(gpa);
    try std.testing.expectEqualStrings("PUT", pin.metodo);
    try std.testing.expectEqualStrings("/guilds/9/pincode", pin.caminho);
    const tr = (try pedido(gpa, .{ .transferir = .{ .req = 1, .guild = 9, .user = 42, .code = InviteCode.init("654321") } })).?;
    defer tr.deinit(gpa);
    try std.testing.expectEqualStrings("PATCH", tr.metodo);
    try std.testing.expectEqualStrings("{\"owner_id\":\"42\",\"code\":\"654321\"}", tr.corpo.?);
    // Sem nada alocado: os três esperam a janela da autenticação, se o Discord pedir.
    try std.testing.expect(copiavel(.{ .apagar_servidor = .{ .req = 1, .guild = 9 } }));
    try std.testing.expect(copiavel(.{ .transferir = .{ .req = 1, .guild = 9, .user = 42 } }));
}

// --- Registro de auditoria ----------------------------------------------------------------

/// O que o alvo de uma ação é (para achar o nome dele).
pub const Alvo = enum { nada, pessoa, canal, cargo, convite, emoji, figurinha, outro };

/// Uma ação do registro como frase: `{s}` é quem fez e, com `alvo` diferente de
/// `nada`, o segundo `{s}` é o alvo.
pub const Acao = struct { tipo: u16, alvo: Alvo, pt: []const u8, en: []const u8 };

pub const acoes = [_]Acao{
    .{ .tipo = 1, .alvo = .nada, .pt = "{s} atualizou o servidor", .en = "{s} updated the server" },
    .{ .tipo = 10, .alvo = .canal, .pt = "{s} criou o canal {s}", .en = "{s} created the channel {s}" },
    .{ .tipo = 11, .alvo = .canal, .pt = "{s} editou o canal {s}", .en = "{s} edited the channel {s}" },
    .{ .tipo = 12, .alvo = .canal, .pt = "{s} apagou o canal {s}", .en = "{s} deleted the channel {s}" },
    .{ .tipo = 13, .alvo = .canal, .pt = "{s} criou permissões no canal {s}", .en = "{s} added permissions to {s}" },
    .{ .tipo = 14, .alvo = .canal, .pt = "{s} mudou as permissões do canal {s}", .en = "{s} changed the permissions of {s}" },
    .{ .tipo = 15, .alvo = .canal, .pt = "{s} tirou permissões do canal {s}", .en = "{s} removed permissions from {s}" },
    .{ .tipo = 20, .alvo = .pessoa, .pt = "{s} expulsou {s}", .en = "{s} kicked {s}" },
    .{ .tipo = 21, .alvo = .nada, .pt = "{s} removeu membros inativos", .en = "{s} pruned inactive members" },
    .{ .tipo = 22, .alvo = .pessoa, .pt = "{s} baniu {s}", .en = "{s} banned {s}" },
    .{ .tipo = 23, .alvo = .pessoa, .pt = "{s} revogou o banimento de {s}", .en = "{s} unbanned {s}" },
    .{ .tipo = 24, .alvo = .pessoa, .pt = "{s} atualizou {s}", .en = "{s} updated {s}" },
    .{ .tipo = 25, .alvo = .pessoa, .pt = "{s} mudou os cargos de {s}", .en = "{s} changed the roles of {s}" },
    .{ .tipo = 26, .alvo = .nada, .pt = "{s} moveu membros de canal de voz", .en = "{s} moved members between voice channels" },
    .{ .tipo = 27, .alvo = .nada, .pt = "{s} desconectou membros da call", .en = "{s} disconnected members from voice" },
    .{ .tipo = 28, .alvo = .pessoa, .pt = "{s} adicionou o bot {s}", .en = "{s} added the bot {s}" },
    .{ .tipo = 30, .alvo = .cargo, .pt = "{s} criou o cargo {s}", .en = "{s} created the role {s}" },
    .{ .tipo = 31, .alvo = .cargo, .pt = "{s} editou o cargo {s}", .en = "{s} edited the role {s}" },
    .{ .tipo = 32, .alvo = .cargo, .pt = "{s} apagou o cargo {s}", .en = "{s} deleted the role {s}" },
    .{ .tipo = 40, .alvo = .convite, .pt = "{s} criou o convite {s}", .en = "{s} created the invite {s}" },
    .{ .tipo = 41, .alvo = .convite, .pt = "{s} editou o convite {s}", .en = "{s} edited the invite {s}" },
    .{ .tipo = 42, .alvo = .convite, .pt = "{s} revogou o convite {s}", .en = "{s} revoked the invite {s}" },
    .{ .tipo = 50, .alvo = .outro, .pt = "{s} criou o webhook {s}", .en = "{s} created the webhook {s}" },
    .{ .tipo = 51, .alvo = .outro, .pt = "{s} editou o webhook {s}", .en = "{s} edited the webhook {s}" },
    .{ .tipo = 52, .alvo = .outro, .pt = "{s} apagou o webhook {s}", .en = "{s} deleted the webhook {s}" },
    .{ .tipo = 60, .alvo = .emoji, .pt = "{s} criou o emoji {s}", .en = "{s} created the emoji {s}" },
    .{ .tipo = 61, .alvo = .emoji, .pt = "{s} editou o emoji {s}", .en = "{s} edited the emoji {s}" },
    .{ .tipo = 62, .alvo = .emoji, .pt = "{s} apagou o emoji {s}", .en = "{s} deleted the emoji {s}" },
    .{ .tipo = 72, .alvo = .pessoa, .pt = "{s} apagou uma mensagem de {s}", .en = "{s} deleted a message by {s}" },
    .{ .tipo = 73, .alvo = .canal, .pt = "{s} apagou mensagens em massa em {s}", .en = "{s} bulk deleted messages in {s}" },
    .{ .tipo = 74, .alvo = .pessoa, .pt = "{s} fixou uma mensagem de {s}", .en = "{s} pinned a message by {s}" },
    .{ .tipo = 75, .alvo = .pessoa, .pt = "{s} desafixou uma mensagem de {s}", .en = "{s} unpinned a message by {s}" },
    .{ .tipo = 80, .alvo = .nada, .pt = "{s} adicionou uma integração", .en = "{s} added an integration" },
    .{ .tipo = 81, .alvo = .nada, .pt = "{s} editou uma integração", .en = "{s} edited an integration" },
    .{ .tipo = 82, .alvo = .nada, .pt = "{s} removeu uma integração", .en = "{s} removed an integration" },
    .{ .tipo = 83, .alvo = .nada, .pt = "{s} abriu um palco", .en = "{s} started a stage" },
    .{ .tipo = 84, .alvo = .nada, .pt = "{s} editou um palco", .en = "{s} edited a stage" },
    .{ .tipo = 85, .alvo = .nada, .pt = "{s} encerrou um palco", .en = "{s} ended a stage" },
    .{ .tipo = 90, .alvo = .figurinha, .pt = "{s} criou a figurinha {s}", .en = "{s} created the sticker {s}" },
    .{ .tipo = 91, .alvo = .figurinha, .pt = "{s} editou a figurinha {s}", .en = "{s} edited the sticker {s}" },
    .{ .tipo = 92, .alvo = .figurinha, .pt = "{s} apagou a figurinha {s}", .en = "{s} deleted the sticker {s}" },
    .{ .tipo = 100, .alvo = .outro, .pt = "{s} criou o evento {s}", .en = "{s} created the event {s}" },
    .{ .tipo = 101, .alvo = .outro, .pt = "{s} editou o evento {s}", .en = "{s} edited the event {s}" },
    .{ .tipo = 102, .alvo = .outro, .pt = "{s} cancelou o evento {s}", .en = "{s} cancelled the event {s}" },
    .{ .tipo = 110, .alvo = .canal, .pt = "{s} criou a thread {s}", .en = "{s} created the thread {s}" },
    .{ .tipo = 111, .alvo = .canal, .pt = "{s} editou a thread {s}", .en = "{s} edited the thread {s}" },
    .{ .tipo = 112, .alvo = .canal, .pt = "{s} apagou a thread {s}", .en = "{s} deleted the thread {s}" },
    .{ .tipo = 121, .alvo = .nada, .pt = "{s} mudou as permissões de comandos", .en = "{s} changed command permissions" },
    .{ .tipo = 130, .alvo = .outro, .pt = "{s} criou o som {s}", .en = "{s} created the sound {s}" },
    .{ .tipo = 131, .alvo = .outro, .pt = "{s} editou o som {s}", .en = "{s} edited the sound {s}" },
    .{ .tipo = 132, .alvo = .outro, .pt = "{s} apagou o som {s}", .en = "{s} deleted the sound {s}" },
    .{ .tipo = 140, .alvo = .outro, .pt = "{s} criou a regra do AutoMod {s}", .en = "{s} created the AutoMod rule {s}" },
    .{ .tipo = 141, .alvo = .outro, .pt = "{s} editou a regra do AutoMod {s}", .en = "{s} edited the AutoMod rule {s}" },
    .{ .tipo = 142, .alvo = .outro, .pt = "{s} apagou a regra do AutoMod {s}", .en = "{s} deleted the AutoMod rule {s}" },
    .{ .tipo = 143, .alvo = .pessoa, .pt = "O AutoMod bloqueou uma mensagem de {s}", .en = "AutoMod blocked a message by {s}" },
    .{ .tipo = 144, .alvo = .pessoa, .pt = "O AutoMod sinalizou uma mensagem de {s}", .en = "AutoMod flagged a message by {s}" },
    .{ .tipo = 145, .alvo = .pessoa, .pt = "O AutoMod castigou {s}", .en = "AutoMod timed out {s}" },
    .{ .tipo = 146, .alvo = .pessoa, .pt = "O AutoMod pôs {s} em quarentena", .en = "AutoMod quarantined {s}" },
    .{ .tipo = 163, .alvo = .nada, .pt = "{s} criou uma pergunta das boas-vindas", .en = "{s} created an onboarding question" },
    .{ .tipo = 164, .alvo = .nada, .pt = "{s} editou uma pergunta das boas-vindas", .en = "{s} edited an onboarding question" },
    .{ .tipo = 165, .alvo = .nada, .pt = "{s} apagou uma pergunta das boas-vindas", .en = "{s} deleted an onboarding question" },
    .{ .tipo = 166, .alvo = .nada, .pt = "{s} criou as boas-vindas", .en = "{s} set up onboarding" },
    .{ .tipo = 167, .alvo = .nada, .pt = "{s} editou as boas-vindas", .en = "{s} edited onboarding" },
    .{ .tipo = 171, .alvo = .nada, .pt = "{s} destacou uma mensagem no início do servidor", .en = "{s} featured a message in the server home" },
    .{ .tipo = 172, .alvo = .nada, .pt = "{s} tirou uma mensagem do início do servidor", .en = "{s} removed a message from the server home" },
    .{ .tipo = 190, .alvo = .nada, .pt = "{s} criou as boas-vindas para membros novos", .en = "{s} set up the new member welcome" },
    .{ .tipo = 191, .alvo = .nada, .pt = "{s} editou as boas-vindas para membros novos", .en = "{s} edited the new member welcome" },
    .{ .tipo = 192, .alvo = .canal, .pt = "{s} mudou o status do canal {s}", .en = "{s} set the status of {s}" },
    .{ .tipo = 193, .alvo = .canal, .pt = "{s} limpou o status do canal {s}", .en = "{s} cleared the status of {s}" },
    .{ .tipo = 200, .alvo = .nada, .pt = "{s} criou uma exceção num evento que se repete", .en = "{s} created an exception for a recurring event" },
    .{ .tipo = 201, .alvo = .nada, .pt = "{s} editou uma exceção num evento que se repete", .en = "{s} edited an exception for a recurring event" },
    .{ .tipo = 202, .alvo = .nada, .pt = "{s} apagou uma exceção num evento que se repete", .en = "{s} deleted an exception for a recurring event" },
    .{ .tipo = 210, .alvo = .nada, .pt = "{s} mudou a verificação de membros", .en = "{s} updated member verification" },
    .{ .tipo = 211, .alvo = .nada, .pt = "{s} atualizou o perfil do servidor", .en = "{s} updated the server profile" },
    .{ .tipo = 212, .alvo = .nada, .pt = "{s} passou o \"Gerenciar mensagens\" para a nova permissão \"Fixar mensagens\"", .en = "{s} moved Manage Messages to the new Pin Messages permission" },
    .{ .tipo = 213, .alvo = .nada, .pt = "{s} passou o \"Gerenciar mensagens\", o \"Gerenciar canais\" e o \"Gerenciar threads e posts\" para a nova permissão \"Ignorar o modo lento\"", .en = "{s} moved Manage Messages, Manage Channels and Manage Threads and Posts to the new Bypass Slowmode permission" },
};

/// As ações do AutoMod não têm quem fez: a frase só cita o alvo (o autor da mensagem).
pub fn semAutor(tipo: u16) bool {
    return tipo >= 143 and tipo <= 146;
}

pub fn acao(tipo: u16) ?*const Acao {
    for (&acoes) |*a| if (a.tipo == tipo) return a;
    return null;
}

/// O filtro "Ação" do registro: as mais procuradas, na ordem do Discord.
pub const filtro_acoes = [_]u16{ 1, 10, 11, 12, 14, 20, 22, 23, 24, 25, 26, 27, 28, 30, 31, 32, 40, 42, 50, 60, 62, 72, 73, 74, 90, 92, 110, 140, 143 };

/// Uma linha do registro (net/servidor_net.zig lê do JSON). Textos alocados com o
/// c_allocator; `alvo_nome` é o nome que as mudanças trazem (o canal ou cargo
/// apagado já não está no Store), ou o `role_name` de uma exceção de canal.
pub const Registro = struct {
    id: Id,
    autor: Id = 0,
    alvo: Id = 0,
    tipo: u16,
    motivo: []const u8 = "",
    alvo_nome: []const u8 = "",
    /// "nome: velho → novo; …" das mudanças, curto (até 240 bytes).
    resumo: []const u8 = "",
    /// options.count (mensagens apagadas, gente movida) e options.channel_id.
    quantos: u32 = 0,
    canal: Id = 0,
    /// As mudanças, campo por campo, para os cartões do registro (core/auditoria.zig).
    mudancas: []const @import("auditoria.zig").Mudanca = &.{},

    pub fn deinit(r: Registro, gpa: std.mem.Allocator) void {
        if (r.motivo.len > 0) gpa.free(r.motivo);
        if (r.alvo_nome.len > 0) gpa.free(r.alvo_nome);
        if (r.resumo.len > 0) gpa.free(r.resumo);
        @import("auditoria.zig").free(gpa, r.mudancas);
    }
};

pub fn freeRegistros(gpa: std.mem.Allocator, list: []Registro) void {
    for (list) |r| r.deinit(gpa);
    if (list.len > 0) gpa.free(list);
}

/// Uma página tem até 50; com 50, pode haver mais antes da mais velha (`before`).
pub const pagina_auditoria = 50;

/// O caminho do GET /guilds/{id}/audit-logs com os filtros (0 = sem filtro).
pub fn caminhoAuditoria(buf: []u8, guild: Id, before: Id, user: Id, tipo: u16) ![]const u8 {
    var wr = std.Io.Writer.fixed(buf);
    try wr.print("/guilds/{d}/audit-logs?limit={d}", .{ guild, pagina_auditoria });
    if (before != 0) try wr.print("&before={d}", .{before});
    if (user != 0) try wr.print("&user_id={d}", .{user});
    if (tipo != 0) try wr.print("&action_type={d}", .{tipo});
    return wr.buffered();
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

// --- Expressões ----------------------------------------------------------------------------

/// Um emoji ou figurinha, com quem subiu (o `user` que o Discord manda a quem
/// pode gerenciar). Textos alocados com o c_allocator.
pub const Expressao = struct {
    id: Id,
    nome: []const u8,
    autor: Id = 0,
    animado: bool = false,
    /// Figurinha: formato (core/stickers.zig), descrição e tags.
    formato: u8 = 0,
    descricao: []const u8 = "",
    tags: []const u8 = "",

    pub fn deinit(e: Expressao, gpa: std.mem.Allocator) void {
        gpa.free(e.nome);
        if (e.descricao.len > 0) gpa.free(e.descricao);
        if (e.tags.len > 0) gpa.free(e.tags);
    }
};

pub fn freeExpressoes(gpa: std.mem.Allocator, list: []Expressao) void {
    for (list) |e| e.deinit(gpa);
    if (list.len > 0) gpa.free(list);
}

/// Editar ou apagar a expressão: com "Gerenciar expressões", qualquer uma; com
/// só "Criar expressões", as que a gente subiu.
pub fn podeMexerExpressao(eu: Eu, autor: Id, me: Id) bool {
    if (eu.tem(bit.manage_expressions)) return true;
    return autor != 0 and autor == me and eu.tem(bit.create_expressions);
}

pub fn podeCriarExpressao(eu: Eu) bool {
    return eu.tem(bit.create_expressions) or eu.tem(bit.manage_expressions);
}

// --- Webhooks e integrações ----------------------------------------------------------------------

/// Um webhook do servidor (GET /guilds/{id}/webhooks). Textos com o c_allocator. O `token`
/// é segredo: só vai para a área de transferência num clique ("Copiar URL do webhook"),
/// nunca para o registro nem para a tela.
pub const Webhook = struct {
    id: Id,
    /// 1 = de entrada (tem URL), 2 = de canal seguido, 3 = de aplicativo.
    tipo: u8 = 1,
    canal: Id = 0,
    nome: []const u8 = "",
    avatar: ?[]const u8 = null,
    /// Quem criou.
    autor: Id = 0,
    token: ?[]const u8 = null,
    /// Canal seguido: de que servidor e canal vêm as mensagens.
    origem_servidor: []const u8 = "",
    origem_canal: []const u8 = "",

    pub fn deinit(w: Webhook, gpa: std.mem.Allocator) void {
        if (w.nome.len > 0) gpa.free(w.nome);
        if (w.avatar) |x| gpa.free(x);
        if (w.token) |x| {
            // Segredo: zerado antes de devolver a memória.
            std.crypto.secureZero(u8, @constCast(x));
            gpa.free(x);
        }
        if (w.origem_servidor.len > 0) gpa.free(w.origem_servidor);
        if (w.origem_canal.len > 0) gpa.free(w.origem_canal);
    }
};

/// Uma cópia (textos novos com `gpa`).
pub fn copiaWebhook(gpa: std.mem.Allocator, w: Webhook) !Webhook {
    var c = w;
    c.nome = if (w.nome.len > 0) try gpa.dupe(u8, w.nome) else "";
    c.avatar = if (w.avatar) |x| try gpa.dupe(u8, x) else null;
    c.token = if (w.token) |x| try gpa.dupe(u8, x) else null;
    c.origem_servidor = if (w.origem_servidor.len > 0) try gpa.dupe(u8, w.origem_servidor) else "";
    c.origem_canal = if (w.origem_canal.len > 0) try gpa.dupe(u8, w.origem_canal) else "";
    return c;
}

pub fn freeWebhooks(gpa: std.mem.Allocator, list: []Webhook) void {
    for (list) |w| w.deinit(gpa);
    if (list.len > 0) gpa.free(list);
}

pub const max_nome_webhook = 80;

/// Nome de webhook: 1 a 80 caracteres, sem "clyde" nem "discord" (o Discord recusa).
pub fn nomeWebhookValido(nome_in: []const u8) bool {
    const nome = std.mem.trim(u8, nome_in, " \t\r\n");
    const n = caracteres(nome);
    if (n == 0 or n > max_nome_webhook) return false;
    for ([_][]const u8{ "clyde", "discord" }) |proibido| {
        if (nome.len < proibido.len) continue;
        var i: usize = 0;
        while (i + proibido.len <= nome.len) : (i += 1) if (std.ascii.eqlIgnoreCase(nome[i .. i + proibido.len], proibido)) return false;
    }
    return true;
}

/// A URL de um webhook (a que se cola num bot ou serviço).
pub fn urlWebhook(buf: []u8, id: Id, token: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "https://discord.com/api/webhooks/{d}/{s}", .{ id, token });
}

/// Corpo do POST /channels/{id}/webhooks e do PATCH /webhooks/{id}: só o que veio.
/// `avatar`: o `data:` URI, "" para tirar, null para deixar.
pub fn corpoWebhook(gpa: std.mem.Allocator, nome: ?[]const u8, canal: Id, avatar: ?[]const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.append(gpa, '{');
    var first = true;
    if (nome) |v| {
        try out.appendSlice(gpa, "\"name\":");
        try conta.writeString(&out, gpa, ateCaracteres(std.mem.trim(u8, v, " \t\r\n"), max_nome_webhook));
        first = false;
    }
    if (canal != 0) {
        try out.print(gpa, "{s}\"channel_id\":\"{d}\"", .{ if (first) "" else ",", canal });
        first = false;
    }
    if (avatar) |a| {
        try out.appendSlice(gpa, if (first) "\"avatar\":" else ",\"avatar\":");
        if (a.len == 0) try out.appendSlice(gpa, "null") else try conta.writeString(&out, gpa, a);
    }
    try out.append(gpa, '}');
    return out.toOwnedSlice(gpa);
}

/// Uma integração (GET /guilds/{id}/integrations): um bot ou aplicativo, Twitch, YouTube…
pub const Integracao = struct {
    id: Id,
    nome: []const u8 = "",
    /// "discord" (bot/aplicativo), "twitch", "youtube", "guild_subscription".
    tipo: []const u8 = "",
    ligada: bool = true,
    /// A conta do outro lado (o nome do canal da Twitch, o do bot).
    conta: []const u8 = "",
    /// O bot do aplicativo (0 = não tem).
    bot: Id = 0,
    /// Quem adicionou.
    quem: Id = 0,
    /// O cargo que a integração gerencia (0 = nenhum).
    cargo: Id = 0,

    pub fn deinit(i: Integracao, gpa: std.mem.Allocator) void {
        if (i.nome.len > 0) gpa.free(i.nome);
        if (i.tipo.len > 0) gpa.free(i.tipo);
        if (i.conta.len > 0) gpa.free(i.conta);
    }
};

pub fn copiaIntegracao(gpa: std.mem.Allocator, i: Integracao) !Integracao {
    var c = i;
    c.nome = if (i.nome.len > 0) try gpa.dupe(u8, i.nome) else "";
    c.tipo = if (i.tipo.len > 0) try gpa.dupe(u8, i.tipo) else "";
    c.conta = if (i.conta.len > 0) try gpa.dupe(u8, i.conta) else "";
    return c;
}

pub fn freeIntegracoes(gpa: std.mem.Allocator, list: []Integracao) void {
    for (list) |i| i.deinit(gpa);
    if (list.len > 0) gpa.free(list);
}

// --- Entre a interface e a rede ----------------------------------------------------------------

/// Pedidos (interface -> rede). Textos e caminhos alocados com o c_allocator; a rede
/// libera (`freeCmd`). `req` volta na resposta.
pub const Cmd = union(enum) {
    /// GET /channels/{id}: o que o editor precisa e o Store não guarda.
    canal: struct { req: u32, channel: Id },
    convites: struct { req: u32, guild: Id },
    auditoria: struct { req: u32, guild: Id, before: Id = 0, user: Id = 0, tipo: u16 = 0 },
    /// GET dos emojis (ou figurinhas) com quem subiu cada um.
    expressoes: struct { req: u32, guild: Id, figurinhas: bool },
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
    criar_emoji: struct { req: u32, guild: Id, nome: []const u8, arquivo: [:0]const u8 },
    renomear_emoji: struct { req: u32, guild: Id, emoji: Id, nome: []const u8 },
    apagar_emoji: struct { req: u32, guild: Id, emoji: Id },
    criar_figurinha: struct { req: u32, guild: Id, nome: []const u8, descricao: []const u8, tags: []const u8, arquivo: [:0]const u8 },
    editar_figurinha: struct { req: u32, guild: Id, sticker: Id, nome: []const u8, descricao: []const u8, tags: []const u8 },
    apagar_figurinha: struct { req: u32, guild: Id, sticker: Id },
    criar_servidor: struct { req: u32, nome: []const u8, icone: ?[:0]const u8 = null },
    /// Reordenar canais e categorias, ou mudar um canal de categoria (core/canais_ordem.zig).
    mover_canais: struct { req: u32, guild: Id, lista: []const ordem.Mudanca },
    /// "Sincronizar agora": o canal fica com as permissões da categoria (`excecoes`).
    sincronizar: struct { req: u32, channel: Id, excecoes: []const types.Overwrite },
    /// AutoMod (core/automod.zig): a lista, salvar (nova: `id` 0), ligar e apagar.
    regras: struct { req: u32, guild: Id },
    salvar_regra: struct { req: u32, guild: Id, regra: automod.Regra },
    ligar_regra: struct { req: u32, guild: Id, rule: Id, on: bool },
    apagar_regra: struct { req: u32, guild: Id, rule: Id },
    /// Webhooks: a lista, criar (num canal, com nome e foto opcional), editar (nome,
    /// canal e foto: `avatar` "" tira), apagar. A foto é o caminho; a rede lê.
    webhooks: struct { req: u32, guild: Id },
    criar_webhook: struct { req: u32, channel: Id, nome: []const u8, avatar: ?[:0]const u8 = null },
    editar_webhook: struct { req: u32, webhook: Id, nome: ?[]const u8 = null, canal: Id = 0, avatar: ?[:0]const u8 = null },
    apagar_webhook: struct { req: u32, webhook: Id },
    /// Integrações: a lista e tirar (o Discord expulsa o bot junto).
    integracoes: struct { req: u32, guild: Id },
    tirar_integracao: struct { req: u32, guild: Id, integration: Id },
    /// O servidor inteiro (GET /guilds/{id}) e mudar o que as abas Visão geral e
    /// Segurança mostram (core/servidor_geral.zig).
    config: struct { req: u32, guild: Id },
    salvar_config: struct { req: u32, guild: Id, e: geral.Edicao },
    /// Ligar ou desligar um recurso: a rede lê a lista de agora e manda com ele mudado.
    recurso: struct { req: u32, guild: Id, r: geral.Recurso, on: bool },
    /// Ligar a Comunidade com os requisitos (a rede lê os recursos de agora, como acima).
    comunidade: struct { req: u32, guild: Id, c: geral.Comunidade },
    /// 2FA da moderação (só o dono) e as pausas de convites e DMs (até 24 h).
    mfa: struct { req: u32, guild: Id, nivel: u8 },
    pausas: struct { req: u32, guild: Id, convites_ate_s: i64, dms_ate_s: i64, agora_s: i64 },
    widget: struct { req: u32, guild: Id },
    salvar_widget: struct { req: u32, guild: Id, on: bool, canal: Id },
    vanity: struct { req: u32, guild: Id },
    salvar_vanity: struct { req: u32, guild: Id, code: InviteCode },
    modelos: struct { req: u32, guild: Id },
    criar_modelo: struct { req: u32, guild: Id, nome: []const u8, descricao: []const u8 },
    sincronizar_modelo: struct { req: u32, guild: Id, code: InviteCode },
    apagar_modelo: struct { req: u32, guild: Id, code: InviteCode },
    /// Uma página da busca de membros (core/membros_admin.zig) e dar ou tirar um cargo.
    membros: struct { req: u32, guild: Id, busca: membros.Busca },
    cargo_membro: struct { req: u32, guild: Id, user: Id, role: Id, dar: bool },
    /// A poda: contar (GET) e podar de verdade (POST). `cargos` com o c_allocator.
    contar_poda: struct { req: u32, guild: Id, dias: u8, cargos: []const Id = &.{} },
    podar: struct { req: u32, guild: Id, dias: u8, cargos: []const Id = &.{} },
    /// A Comunidade (core/comunidade.zig): ler a tela de boas-vindas, a triagem de regras
    /// e as boas-vindas com perguntas; salvar manda o corpo já montado e conferido.
    tela: struct { req: u32, guild: Id },
    triagem: struct { req: u32, guild: Id, ligada: bool },
    onboarding: struct { req: u32, guild: Id },
    salvar_tela: struct { req: u32, guild: Id, corpo: []const u8 },
    salvar_triagem: struct { req: u32, guild: Id, corpo: []const u8 },
    salvar_onboarding: struct { req: u32, guild: Id, corpo: []const u8 },
    /// Os sons do servidor (core/sons_servidor.zig). Enviar: a rede lê o arquivo, confere
    /// tamanho e duração e manda como `data:` URI. `emoji` vazio com `emoji_id` 0: sem emoji.
    sons: struct { req: u32, guild: Id },
    criar_som: struct { req: u32, guild: Id, nome: []const u8, volume: f32, emoji: []const u8, arquivo: [:0]const u8 },
    editar_som: struct { req: u32, guild: Id, som: Id, nome: []const u8, volume: f32, emoji: []const u8, emoji_id: Id = 0 },
    apagar_som: struct { req: u32, guild: Id, som: Id },
    /// Só o dono: excluir o servidor (DELETE /guilds/{id}; a autenticação em dois fatores,
    /// se a conta tem, pela janela de sempre) e passar o servidor para outra pessoa. Sem
    /// 2FA, o Discord pede o código que manda por e-mail (`codigo_dono`, PUT .../pincode),
    /// que vai junto em `transferir`.
    apagar_servidor: struct { req: u32, guild: Id },
    codigo_dono: struct { req: u32, guild: Id },
    transferir: struct { req: u32, guild: Id, user: Id, code: InviteCode = .{} },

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
        .criar_emoji => |x| {
            gpa.free(x.nome);
            gpa.free(x.arquivo);
        },
        .renomear_emoji => |x| gpa.free(x.nome),
        .criar_figurinha => |x| {
            gpa.free(x.nome);
            gpa.free(x.descricao);
            gpa.free(x.tags);
            gpa.free(x.arquivo);
        },
        .editar_figurinha => |x| {
            gpa.free(x.nome);
            gpa.free(x.descricao);
            gpa.free(x.tags);
        },
        .criar_servidor => |x| {
            gpa.free(x.nome);
            if (x.icone) |p| gpa.free(p);
        },
        .mover_canais => |x| gpa.free(x.lista),
        .sincronizar => |x| if (x.excecoes.len > 0) gpa.free(x.excecoes),
        .salvar_regra => |x| x.regra.deinit(gpa),
        .criar_webhook => |x| {
            gpa.free(x.nome);
            if (x.avatar) |p| gpa.free(p);
        },
        .editar_webhook => |x| {
            if (x.nome) |t| gpa.free(t);
            if (x.avatar) |p| gpa.free(p);
        },
        .criar_modelo => |x| {
            gpa.free(x.nome);
            gpa.free(x.descricao);
        },
        inline .contar_poda, .podar => |x| if (x.cargos.len > 0) gpa.free(x.cargos),
        inline .salvar_tela, .salvar_triagem, .salvar_onboarding => |x| gpa.free(x.corpo),
        .criar_som => |x| {
            gpa.free(x.nome);
            gpa.free(x.emoji);
            gpa.free(x.arquivo);
        },
        .editar_som => |x| {
            gpa.free(x.nome);
            gpa.free(x.emoji);
        },
        else => {},
    }
}

/// O comando não leva nada alocado: a cópia é o próprio valor. Só estes esperam a
/// autenticação que o Discord pede (net/seguranca_net.zig guarda a cópia até a janela
/// responder); os outros ficam com o erro (60003) como antes. A lista é a de `freeCmd`.
pub fn copiavel(cmd: Cmd) bool {
    return switch (cmd) {
        .criar_canal, .editar_canal, .criar_cargo, .editar_cargo, .posicoes, .criar_emoji, .renomear_emoji, .criar_figurinha, .editar_figurinha, .criar_servidor, .mover_canais, .sincronizar, .salvar_regra, .criar_webhook, .editar_webhook, .criar_modelo, .contar_poda, .podar, .salvar_tela, .salvar_triagem, .salvar_onboarding, .criar_som, .editar_som => false,
        else => true,
    };
}

/// O porquê que o Discord escreveu numa recusa (o `_errors` do campo, ou o `message`), em
/// inglês como ele manda, cortado sem partir caractere.
pub const Motivo = struct {
    buf: [120]u8 = undefined,
    len: u8 = 0,

    pub fn de(s: []const u8) Motivo {
        var m: Motivo = .{};
        const t = ateCaracteres(std.mem.trim(u8, s, " \t\r\n"), m.buf.len / 4);
        @memcpy(m.buf[0..t.len], t);
        m.len = @intCast(t.len);
        return m;
    }

    pub fn texto(m: *const Motivo) []const u8 {
        return m.buf[0..m.len];
    }
};

/// Como um pedido de mudança terminou: `status` HTTP (0 = nem chegou), o `code` do
/// erro do Discord, o porquê dele e o ID do que nasceu (canal, cargo, servidor).
/// `sem_autenticacao`: o Discord pediu a autenticação em duas etapas e ela não foi
/// confirmada na janela (cancelada ou recusada; net/seguranca_net.zig).
pub const Feito = struct { req: u32, ok: bool, status: u16 = 0, code: u32 = 0, id: Id = 0, motivo: Motivo = .{}, sem_autenticacao: bool = false };

/// Respostas (rede -> interface). As listas passam para quem recebe.
pub const Event = union(enum) {
    feito: Feito,
    canal: struct { req: u32, channel: Id, ok: bool, info: CanalInfo = .{} },
    convites: struct { req: u32, guild: Id, ok: bool, list: []Convite = &.{} },
    auditoria: struct { req: u32, guild: Id, ok: bool, list: []Registro = &.{}, more: bool = false },
    expressoes: struct { req: u32, guild: Id, figurinhas: bool, ok: bool, list: []Expressao = &.{} },
    regras: struct { req: u32, guild: Id, ok: bool, list: []automod.Regra = &.{} },
    webhooks: struct { req: u32, guild: Id, ok: bool, list: []Webhook = &.{} },
    integracoes: struct { req: u32, guild: Id, ok: bool, list: []Integracao = &.{} },
    config: struct { req: u32, guild: Id, ok: bool, cfg: geral.Config = .{} },
    widget: struct { req: u32, guild: Id, ok: bool, on: bool = false, canal: Id = 0 },
    vanity: struct { req: u32, guild: Id, ok: bool, code: InviteCode = .{}, usos: u32 = 0 },
    modelos: struct { req: u32, guild: Id, ok: bool, list: []geral.Modelo = &.{} },
    /// Uma página da busca. `veio`: quantos o Discord mandou (para saber se há mais);
    /// `indexando`: o Discord ainda monta o índice do servidor (HTTP 202).
    membros: struct { req: u32, guild: Id, ok: bool, list: []membros.Membro = &.{}, veio: usize = 0, total: u32 = 0, indexando: bool = false, status: u16 = 0, code: u32 = 0 },
    /// A conta (ou o resultado) de uma poda: quantos saem (ou saíram).
    poda: struct { f: Feito, quantos: ?u32 = null },
    tela: struct { req: u32, guild: Id, ok: bool, tela: ?*comunidade.Tela = null },
    triagem: struct { req: u32, guild: Id, ok: bool, form: comunidade.Triagem = .{} },
    onboarding: struct { req: u32, guild: Id, ok: bool, ob: ?*comunidade.Onboarding = null },
    sons: struct { req: u32, guild: Id, ok: bool, list: []sons.Som = &.{} },
};

/// Libera as listas de uma resposta que ninguém quis.
pub fn freeEvent(gpa: std.mem.Allocator, e: Event) void {
    switch (e) {
        .convites => |x| if (x.list.len > 0) gpa.free(x.list),
        .auditoria => |x| freeRegistros(gpa, x.list),
        .expressoes => |x| freeExpressoes(gpa, x.list),
        .regras => |x| automod.freeRegras(gpa, x.list),
        .webhooks => |x| freeWebhooks(gpa, x.list),
        .integracoes => |x| freeIntegracoes(gpa, x.list),
        .modelos => |x| geral.freeModelos(gpa, x.list),
        .membros => |x| membros.freeMembros(gpa, x.list),
        .tela => |x| if (x.tela) |p| gpa.destroy(p),
        .triagem => |x| x.form.deinit(gpa),
        .onboarding => |x| if (x.ob) |p| {
            p.deinit(gpa);
            gpa.destroy(p);
        },
        .sons => |x| sons.freeSons(gpa, x.list),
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
        // Com imagem de ícone, a rede lê o arquivo e monta à parte.
        .editar_cargo => |x| if (x.e.icone != null and x.e.icone.? == .imagem) null else .{ .metodo = "PATCH", .caminho = try P(gpa, "/guilds/{d}/roles/{d}", .{ x.guild, x.role }), .corpo = try corpoCargo(gpa, x.e) },
        .apagar_cargo => |x| .{ .metodo = "DELETE", .caminho = try P(gpa, "/guilds/{d}/roles/{d}", .{ x.guild, x.role }) },
        .posicoes => |x| .{ .metodo = "PATCH", .caminho = try P(gpa, "/guilds/{d}/roles", .{x.guild}), .corpo = try corpoPosicoes(gpa, x.lista) },
        .revogar_convite => |x| .{ .metodo = "DELETE", .caminho = try P(gpa, "/invites/{s}", .{x.code.slice()}) },
        .renomear_emoji => |x| .{ .metodo = "PATCH", .caminho = try P(gpa, "/guilds/{d}/emojis/{d}", .{ x.guild, x.emoji }), .corpo = try corpoFigurinha(gpa, x.nome, null, null) },
        .apagar_emoji => |x| .{ .metodo = "DELETE", .caminho = try P(gpa, "/guilds/{d}/emojis/{d}", .{ x.guild, x.emoji }) },
        .editar_figurinha => |x| .{ .metodo = "PATCH", .caminho = try P(gpa, "/guilds/{d}/stickers/{d}", .{ x.guild, x.sticker }), .corpo = try corpoFigurinha(gpa, x.nome, x.descricao, x.tags) },
        .apagar_figurinha => |x| .{ .metodo = "DELETE", .caminho = try P(gpa, "/guilds/{d}/stickers/{d}", .{ x.guild, x.sticker }) },
        .mover_canais => |x| .{ .metodo = "PATCH", .caminho = try P(gpa, "/guilds/{d}/channels", .{x.guild}), .corpo = try ordem.corpo(gpa, x.lista) },
        .sincronizar => |x| .{ .metodo = "PATCH", .caminho = try P(gpa, "/channels/{d}", .{x.channel}), .corpo = try ordem.corpoExcecoes(gpa, x.excecoes) },
        .salvar_regra => |x| if (x.regra.id == 0)
            .{ .metodo = "POST", .caminho = try P(gpa, "/guilds/{d}/auto-moderation/rules", .{x.guild}), .corpo = try automod.corpo(gpa, &x.regra) }
        else
            .{ .metodo = "PATCH", .caminho = try P(gpa, "/guilds/{d}/auto-moderation/rules/{d}", .{ x.guild, x.regra.id }), .corpo = try automod.corpo(gpa, &x.regra) },
        .ligar_regra => |x| blk: {
            var b: [32]u8 = undefined;
            break :blk .{ .metodo = "PATCH", .caminho = try P(gpa, "/guilds/{d}/auto-moderation/rules/{d}", .{ x.guild, x.rule }), .corpo = try gpa.dupe(u8, automod.corpoLigar(&b, x.on)) };
        },
        .apagar_regra => |x| .{ .metodo = "DELETE", .caminho = try P(gpa, "/guilds/{d}/auto-moderation/rules/{d}", .{ x.guild, x.rule }) },
        // Com foto, a rede lê o arquivo e monta à parte.
        .criar_webhook => |x| if (x.avatar != null) null else .{ .metodo = "POST", .caminho = try P(gpa, "/channels/{d}/webhooks", .{x.channel}), .corpo = try corpoWebhook(gpa, x.nome, 0, null) },
        .editar_webhook => |x| if (x.avatar != null and x.avatar.?.len > 0) null else .{ .metodo = "PATCH", .caminho = try P(gpa, "/webhooks/{d}", .{x.webhook}), .corpo = try corpoWebhook(gpa, x.nome, x.canal, if (x.avatar != null) "" else null) },
        .apagar_webhook => |x| .{ .metodo = "DELETE", .caminho = try P(gpa, "/webhooks/{d}", .{x.webhook}) },
        .tirar_integracao => |x| .{ .metodo = "DELETE", .caminho = try P(gpa, "/guilds/{d}/integrations/{d}", .{ x.guild, x.integration }) },
        .salvar_config => |x| .{ .metodo = "PATCH", .caminho = try P(gpa, "/guilds/{d}", .{x.guild}), .corpo = try geral.corpoEdicao(gpa, x.e) },
        .mfa => |x| blk: {
            var b: [32]u8 = undefined;
            break :blk .{ .metodo = "POST", .caminho = try P(gpa, "/guilds/{d}/mfa", .{x.guild}), .corpo = try gpa.dupe(u8, try geral.corpoMfa(&b, x.nivel)) };
        },
        .pausas => |x| blk: {
            var b: [160]u8 = undefined;
            break :blk .{ .metodo = "PUT", .caminho = try P(gpa, "/guilds/{d}/incident-actions", .{x.guild}), .corpo = try gpa.dupe(u8, try geral.corpoIncidentes(&b, x.convites_ate_s, x.dms_ate_s, x.agora_s)) };
        },
        .salvar_widget => |x| blk: {
            var b: [96]u8 = undefined;
            break :blk .{ .metodo = "PATCH", .caminho = try P(gpa, "/guilds/{d}/widget", .{x.guild}), .corpo = try gpa.dupe(u8, try geral.corpoWidget(&b, x.on, x.canal)) };
        },
        .salvar_vanity => |x| blk: {
            var b: [64]u8 = undefined;
            break :blk .{ .metodo = "PATCH", .caminho = try P(gpa, "/guilds/{d}/vanity-url", .{x.guild}), .corpo = try gpa.dupe(u8, try geral.corpoVanity(&b, x.code.slice())) };
        },
        .criar_modelo => |x| .{ .metodo = "POST", .caminho = try P(gpa, "/guilds/{d}/templates", .{x.guild}), .corpo = try geral.corpoModelo(gpa, x.nome, x.descricao) },
        .sincronizar_modelo => |x| .{ .metodo = "PUT", .caminho = try P(gpa, "/guilds/{d}/templates/{s}", .{ x.guild, x.code.slice() }) },
        .apagar_modelo => |x| .{ .metodo = "DELETE", .caminho = try P(gpa, "/guilds/{d}/templates/{s}", .{ x.guild, x.code.slice() }) },
        .cargo_membro => |x| .{ .metodo = if (x.dar) "PUT" else "DELETE", .caminho = try P(gpa, "/guilds/{d}/members/{d}/roles/{d}", .{ x.guild, x.user, x.role }) },
        .contar_poda => |x| blk: {
            var b: [800]u8 = undefined;
            break :blk .{ .metodo = "GET", .caminho = try gpa.dupe(u8, try geral.caminhoContaPoda(&b, x.guild, x.dias, x.cargos)) };
        },
        .podar => |x| .{ .metodo = "POST", .caminho = try P(gpa, "/guilds/{d}/prune", .{x.guild}), .corpo = try geral.corpoPoda(gpa, x.dias, x.cargos) },
        .salvar_tela => |x| .{ .metodo = "PATCH", .caminho = try P(gpa, "/guilds/{d}/welcome-screen", .{x.guild}), .corpo = try gpa.dupe(u8, x.corpo) },
        .salvar_triagem => |x| .{ .metodo = "PATCH", .caminho = try P(gpa, "/guilds/{d}/member-verification", .{x.guild}), .corpo = try gpa.dupe(u8, x.corpo) },
        .salvar_onboarding => |x| .{ .metodo = "PUT", .caminho = try P(gpa, "/guilds/{d}/onboarding", .{x.guild}), .corpo = try gpa.dupe(u8, x.corpo) },
        .editar_som => |x| .{ .metodo = "PATCH", .caminho = try P(gpa, "/guilds/{d}/soundboard-sounds/{d}", .{ x.guild, x.som }), .corpo = try sons.corpo(gpa, x.nome, x.volume, .{ .id = if (std.mem.trim(u8, x.emoji, " ").len > 0) 0 else x.emoji_id, .nome = x.emoji }, null) },
        .apagar_som => |x| .{ .metodo = "DELETE", .caminho = try P(gpa, "/guilds/{d}/soundboard-sounds/{d}", .{ x.guild, x.som }) },
        .apagar_servidor => |x| .{ .metodo = "DELETE", .caminho = try P(gpa, "/guilds/{d}", .{x.guild}) },
        .codigo_dono => |x| .{ .metodo = "PUT", .caminho = try P(gpa, "/guilds/{d}/pincode", .{x.guild}) },
        .transferir => |x| blk: {
            var b: [96]u8 = undefined;
            break :blk .{ .metodo = "PATCH", .caminho = try P(gpa, "/guilds/{d}", .{x.guild}), .corpo = try gpa.dupe(u8, corpoTransferir(&b, x.user, x.code.slice())) };
        },
        // Leem uma lista, ou a rede monta à parte (os recursos de agora, o arquivo do som).
        .config, .widget, .vanity, .modelos, .membros, .tela, .triagem, .onboarding, .sons => null,
        .recurso, .comunidade, .criar_som => null,
        .regras => null,
        .webhooks, .integracoes => null,
        .canal => null,
        .convites => null,
        .auditoria => null,
        .expressoes, .criar_emoji, .criar_figurinha => null,
        .criar_servidor => null,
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
        10007 => .{ .pt = "Essa pessoa não está mais no servidor.", .en = "That member is no longer in the server." },
        10057 => .{ .pt = "Esse modelo não existe mais.", .en = "That template no longer exists." },
        30031 => .{ .pt = "O servidor já tem um modelo.", .en = "The server already has a template." },
        50074 => .{ .pt = "Esse canal é obrigatório num servidor da Comunidade.", .en = "That channel is required for Community servers." },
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

test "servidor: ícone do cargo" {
    const a = testing.allocator;
    const e1 = try corpoCargo(a, .{ .icone = .{ .emoji = " 🔥 " } });
    defer a.free(e1);
    try testing.expectEqualStrings("{\"icon\":null,\"unicode_emoji\":\"🔥\"}", e1);
    const e2 = try corpoCargo(a, .{ .nome = "vip", .icone = .tirar });
    defer a.free(e2);
    try testing.expectEqualStrings("{\"name\":\"vip\",\"icon\":null,\"unicode_emoji\":null}", e2);
    const e3 = try corpoCargoCom(a, .{ .icone = .{ .imagem = "a.png" } }, "data:image/png;base64,AA==");
    defer a.free(e3);
    try testing.expectEqualStrings("{\"unicode_emoji\":null,\"icon\":\"data:image/png;base64,AA==\"}", e3);
    // A imagem é da rede: o pedido comum não sai sem ela.
    try testing.expect(try pedido(a, .{ .editar_cargo = .{ .req = 1, .guild = 5, .role = 9, .e = .{ .icone = .{ .imagem = "a.png" } } } }) == null);
    try testing.expect(!(CargoEdicao{ .icone = .tirar }).vazia());
    try testing.expect(emojiValido("🔥") and emojiValido("👍🏽") and emojiValido("1️⃣") and emojiValido(" 🇧🇷 "));
    try testing.expect(!emojiValido("") and !emojiValido("abc") and !emojiValido("🔥 fogo") and !emojiValido("1") and !emojiValido(":fire:"));
}

test "servidor: corpos de cargo e de ordem" {
    const a = testing.allocator;
    const c1 = try corpoCargo(a, .{ .nome = "  mods ", .cor = 0x1abc9c, .separado = true, .mencionavel = false, .permissoes = (1 << 40) | 2 });
    defer a.free(c1);
    try testing.expectEqualStrings("{\"name\":\"mods\",\"color\":1752220,\"hoist\":true,\"mentionable\":false,\"permissions\":\"1099511627778\"}", c1);
    const c2 = try corpoCargo(a, .{ .permissoes = 0 });
    defer a.free(c2);
    try testing.expectEqualStrings("{\"permissions\":\"0\"}", c2);
    // Degradê: só o `colors` (com os dois, o Discord fica com ele).
    const c3 = try corpoCargo(a, .{ .cor = 0x111111, .cores = .{ .primaria = 0xff0000, .secundaria = 0x0000ff }, .separado = false });
    defer a.free(c3);
    try testing.expectEqualStrings("{\"colors\":{\"primary_color\":16711680,\"secondary_color\":255,\"tertiary_color\":null},\"hoist\":false}", c3);
    const p = try corpoPosicoes(a, &.{ .{ .id = 1, .pos = 3 }, .{ .id = 2, .pos = 2 } });
    defer a.free(p);
    try testing.expectEqualStrings("[{\"id\":\"1\",\"position\":3},{\"id\":\"2\",\"position\":2}]", p);
    try testing.expectEqual(@as(?u32, 0xff8800), corDeTexto("#FF8800"));
    try testing.expectEqual(@as(?u32, 0xff8800), corDeTexto("ff8800"));
    try testing.expectEqual(@as(?u32, 0xffaa00), corDeTexto("#fa0"));
    try testing.expect(corDeTexto("#12345") == null and corDeTexto("zzzzzz") == null);
}

test "servidor: emojis e figurinhas" {
    const a = testing.allocator;
    var b: [64]u8 = undefined;
    try testing.expectEqualStrings("gato_feliz", nomeEmoji(&b, "gato feliz.png"));
    try testing.expectEqualStrings("a__b", nomeEmoji(&b, "a-çb"));
    try testing.expect(nomeEmojiValido("ok_1") and !nomeEmojiValido("a") and !nomeEmojiValido("tem espaço"));
    try testing.expect(figurinhaValida("gato", "", "cat") and !figurinhaValida("g", "", "cat") and !figurinhaValida("gato", "x", "cat") and !figurinhaValida("gato", "", ""));
    try testing.expectEqualStrings("image/png", tipoFigurinha("a.APNG").?);
    try testing.expect(tipoFigurinha("a.webp") == null);
    const e = try corpoEmoji(a, "gato", "data:image/png;base64,AA==");
    defer a.free(e);
    try testing.expectEqualStrings("{\"name\":\"gato\",\"image\":\"data:image/png;base64,AA==\"}", e);
    const f = try corpoFigurinha(a, " gato ", "um gato", "cat");
    defer a.free(f);
    try testing.expectEqualStrings("{\"name\":\"gato\",\"description\":\"um gato\",\"tags\":\"cat\"}", f);
    // Só quem pode gerenciar mexe nas dos outros.
    const criar: Eu = .{ .perms = bit.create_expressions };
    try testing.expect(podeMexerExpressao(criar, 7, 7) and !podeMexerExpressao(criar, 8, 7) and !podeMexerExpressao(criar, 0, 7));
    try testing.expect(podeMexerExpressao(.{ .perms = bit.manage_expressions }, 8, 7));
    try testing.expect(podeCriarExpressao(criar) and !podeCriarExpressao(.{ .perms = bit.send_messages }));
    const p = (try pedido(a, .{ .apagar_emoji = .{ .req = 1, .guild = 5, .emoji = 7 } })).?;
    defer p.deinit(a);
    try testing.expectEqualStrings("DELETE /guilds/5/emojis/7", try std.fmt.bufPrint(&b, "{s} {s}", .{ p.metodo, p.caminho }));
}

test "servidor: servidor novo" {
    const a = testing.allocator;
    const s = try corpoCriarServidor(a, "  Meu servidor ", null);
    defer a.free(s);
    try testing.expectEqualStrings("{\"name\":\"Meu servidor\",\"icon\":null,\"channels\":[],\"system_channel_id\":null,\"guild_template_code\":\"2TffvPucqHkN\"}", s);
    try testing.expect(nomeServidorValido("ab") and !nomeServidorValido(" a "));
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

test "servidor: pedidos de mover canais e sincronizar" {
    const a = testing.allocator;
    const p = (try pedido(a, .{ .mover_canais = .{ .req = 1, .guild = 5, .lista = &.{.{ .id = 7, .pos = 2, .muda_pai = true, .pai = 9, .sincronizar = true }} } })).?;
    defer p.deinit(a);
    try testing.expectEqualStrings("PATCH", p.metodo);
    try testing.expectEqualStrings("/guilds/5/channels", p.caminho);
    try testing.expectEqualStrings("[{\"id\":\"7\",\"position\":2,\"parent_id\":\"9\",\"lock_permissions\":true}]", p.corpo.?);
    const s = (try pedido(a, .{ .sincronizar = .{ .req = 2, .channel = 7, .excecoes = &.{} } })).?;
    defer s.deinit(a);
    try testing.expectEqualStrings("/channels/7", s.caminho);
    try testing.expectEqualStrings("{\"permission_overwrites\":[]}", s.corpo.?);
}

test "servidor: pedidos do AutoMod" {
    const a = testing.allocator;
    const bloq = [_]automod.Acao{.{ .tipo = .bloquear }};
    const p1 = (try pedido(a, .{ .salvar_regra = .{ .req = 1, .guild = 5, .regra = .{ .nome = "x", .gatilho = .spam, .acoes = &bloq } } })).?;
    defer p1.deinit(a);
    try testing.expectEqualStrings("POST", p1.metodo);
    try testing.expectEqualStrings("/guilds/5/auto-moderation/rules", p1.caminho);
    const p2 = (try pedido(a, .{ .salvar_regra = .{ .req = 1, .guild = 5, .regra = .{ .id = 9, .nome = "x", .gatilho = .spam, .acoes = &bloq } } })).?;
    defer p2.deinit(a);
    try testing.expectEqualStrings("PATCH", p2.metodo);
    try testing.expectEqualStrings("/guilds/5/auto-moderation/rules/9", p2.caminho);
    const p3 = (try pedido(a, .{ .ligar_regra = .{ .req = 1, .guild = 5, .rule = 9, .on = true } })).?;
    defer p3.deinit(a);
    try testing.expectEqualStrings("{\"enabled\":true}", p3.corpo.?);
    const p4 = (try pedido(a, .{ .apagar_regra = .{ .req = 1, .guild = 5, .rule = 9 } })).?;
    defer p4.deinit(a);
    try testing.expectEqualStrings("DELETE", p4.metodo);
    try testing.expect(try pedido(a, .{ .regras = .{ .req = 1, .guild = 5 } }) == null);
}

test "servidor: webhooks e integrações" {
    const a = testing.allocator;
    try testing.expect(nomeWebhookValido("Avisos do build") and !nomeWebhookValido("  ") and !nomeWebhookValido("meu Discord bot") and !nomeWebhookValido("CLYDE"));
    const n81: [81]u8 = @splat('a');
    try testing.expect(!nomeWebhookValido(&n81) and nomeWebhookValido(n81[0..80]));
    var ub: [128]u8 = undefined;
    try testing.expectEqualStrings("https://discord.com/api/webhooks/3/abc", try urlWebhook(&ub, 3, "abc"));
    const c1 = try corpoWebhook(a, " Builds ", 0, null);
    defer a.free(c1);
    try testing.expectEqualStrings("{\"name\":\"Builds\"}", c1);
    const c2 = try corpoWebhook(a, null, 4, "");
    defer a.free(c2);
    try testing.expectEqualStrings("{\"channel_id\":\"4\",\"avatar\":null}", c2);
    const c3 = try corpoWebhook(a, "x", 4, "data:image/png;base64,AA==");
    defer a.free(c3);
    try testing.expectEqualStrings("{\"name\":\"x\",\"channel_id\":\"4\",\"avatar\":\"data:image/png;base64,AA==\"}", c3);
    const p1 = (try pedido(a, .{ .criar_webhook = .{ .req = 1, .channel = 4, .nome = "Builds" } })).?;
    defer p1.deinit(a);
    try testing.expectEqualStrings("POST /channels/4/webhooks", try std.fmt.bufPrint(&ub, "{s} {s}", .{ p1.metodo, p1.caminho }));
    // Com foto, a rede lê o arquivo: o pedido comum não sai.
    try testing.expect(try pedido(a, .{ .criar_webhook = .{ .req = 1, .channel = 4, .nome = "B", .avatar = "a.png" } }) == null);
    const p2 = (try pedido(a, .{ .editar_webhook = .{ .req = 1, .webhook = 3, .canal = 6 } })).?;
    defer p2.deinit(a);
    try testing.expectEqualStrings("/webhooks/3", p2.caminho);
    try testing.expectEqualStrings("{\"channel_id\":\"6\"}", p2.corpo.?);
    const p3 = (try pedido(a, .{ .tirar_integracao = .{ .req = 1, .guild = 2, .integration = 5 } })).?;
    defer p3.deinit(a);
    try testing.expectEqualStrings("DELETE /guilds/2/integrations/5", try std.fmt.bufPrint(&ub, "{s} {s}", .{ p3.metodo, p3.caminho }));
    const m = Motivo.de("  Invalid regex  ");
    try testing.expectEqualStrings("Invalid regex", m.texto());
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

test "servidor: o caminho e as frases do registro" {
    var b: [160]u8 = undefined;
    try testing.expectEqualStrings("/guilds/5/audit-logs?limit=50", try caminhoAuditoria(&b, 5, 0, 0, 0));
    try testing.expectEqualStrings("/guilds/5/audit-logs?limit=50&before=99&user_id=7&action_type=22", try caminhoAuditoria(&b, 5, 99, 7, 22));
    // Toda ação do filtro tem frase.
    for (filtro_acoes) |tp| try testing.expect(acao(tp) != null);
    try testing.expectEqualStrings("{s} banned {s}", acao(22).?.en);
    try testing.expect(semAutor(143) and !semAutor(22));
    // Os tipos que faltavam (resources/audit-log): todos com frase, e cada um uma vez só.
    for ([_]u16{ 163, 164, 165, 171, 172, 190, 191, 200, 201, 202, 210, 211, 212, 213 }) |tp| {
        const a = acao(tp) orelse return error.SemFrase;
        try testing.expect(a.alvo == .nada and std.mem.count(u8, a.en, "{s}") == 1 and std.mem.count(u8, a.pt, "{s}") == 1);
    }
    for (acoes, 0..) |a, i| for (acoes[i + 1 ..]) |o| try testing.expect(a.tipo != o.tipo);
}

test "servidor: pedidos de visão geral, segurança, membros, comunidade e sons" {
    const a = testing.allocator;
    var b: [256]u8 = undefined;
    const P = struct {
        fn linha(buf: []u8, p: Pedido) []const u8 {
            return std.fmt.bufPrint(buf, "{s} {s} {s}", .{ p.metodo, p.caminho, p.corpo orelse "" }) catch "";
        }
    };
    const casos = [_]struct { cmd: Cmd, linha: []const u8 }{
        .{ .cmd = .{ .salvar_config = .{ .req = 1, .guild = 5, .e = .{ .afk_s = 60 } } }, .linha = "PATCH /guilds/5 {\"afk_timeout\":60}" },
        .{ .cmd = .{ .mfa = .{ .req = 1, .guild = 5, .nivel = 1 } }, .linha = "POST /guilds/5/mfa {\"level\":1}" },
        .{ .cmd = .{ .pausas = .{ .req = 1, .guild = 5, .convites_ate_s = 0, .dms_ate_s = 0, .agora_s = 100 } }, .linha = "PUT /guilds/5/incident-actions {\"invites_disabled_until\":null,\"dms_disabled_until\":null}" },
        .{ .cmd = .{ .salvar_widget = .{ .req = 1, .guild = 5, .on = true, .canal = 9 } }, .linha = "PATCH /guilds/5/widget {\"enabled\":true,\"channel_id\":\"9\"}" },
        .{ .cmd = .{ .salvar_vanity = .{ .req = 1, .guild = 5, .code = InviteCode.init("Larper") } }, .linha = "PATCH /guilds/5/vanity-url {\"code\":\"larper\"}" },
        .{ .cmd = .{ .sincronizar_modelo = .{ .req = 1, .guild = 5, .code = InviteCode.init("abc") } }, .linha = "PUT /guilds/5/templates/abc " },
        .{ .cmd = .{ .apagar_modelo = .{ .req = 1, .guild = 5, .code = InviteCode.init("abc") } }, .linha = "DELETE /guilds/5/templates/abc " },
        .{ .cmd = .{ .cargo_membro = .{ .req = 1, .guild = 5, .user = 7, .role = 8, .dar = true } }, .linha = "PUT /guilds/5/members/7/roles/8 " },
        .{ .cmd = .{ .cargo_membro = .{ .req = 1, .guild = 5, .user = 7, .role = 8, .dar = false } }, .linha = "DELETE /guilds/5/members/7/roles/8 " },
        .{ .cmd = .{ .contar_poda = .{ .req = 1, .guild = 5, .dias = 7, .cargos = &.{8} } }, .linha = "GET /guilds/5/prune?days=7&include_roles=8 " },
        .{ .cmd = .{ .podar = .{ .req = 1, .guild = 5, .dias = 30 } }, .linha = "POST /guilds/5/prune {\"days\":30,\"compute_prune_count\":true,\"include_roles\":[]}" },
        .{ .cmd = .{ .salvar_tela = .{ .req = 1, .guild = 5, .corpo = "{}" } }, .linha = "PATCH /guilds/5/welcome-screen {}" },
        .{ .cmd = .{ .salvar_triagem = .{ .req = 1, .guild = 5, .corpo = "{}" } }, .linha = "PATCH /guilds/5/member-verification {}" },
        .{ .cmd = .{ .salvar_onboarding = .{ .req = 1, .guild = 5, .corpo = "{}" } }, .linha = "PUT /guilds/5/onboarding {}" },
        .{ .cmd = .{ .editar_som = .{ .req = 1, .guild = 5, .som = 3, .nome = "oi", .volume = 1, .emoji = "", .emoji_id = 77 } }, .linha = "PATCH /guilds/5/soundboard-sounds/3 {\"name\":\"oi\",\"volume\":1.00,\"emoji_id\":\"77\",\"emoji_name\":null}" },
        .{ .cmd = .{ .apagar_som = .{ .req = 1, .guild = 5, .som = 3 } }, .linha = "DELETE /guilds/5/soundboard-sounds/3 " },
    };
    for (casos) |cs| {
        const p = (try pedido(a, cs.cmd)).?;
        defer p.deinit(a);
        try testing.expectEqualStrings(cs.linha, P.linha(&b, p));
    }
    // Um emoji comum digitado ganha do emoji do servidor que estava.
    const e = (try pedido(a, .{ .editar_som = .{ .req = 1, .guild = 5, .som = 3, .nome = "oi", .volume = 0.5, .emoji = "📯", .emoji_id = 77 } })).?;
    defer e.deinit(a);
    try testing.expect(std.mem.indexOf(u8, e.corpo.?, "\"emoji_id\":null,\"emoji_name\":\"📯\"") != null);
    // As leituras e os que leem algo antes (recursos de agora, o arquivo do som) saem da rede.
    try testing.expect(try pedido(a, .{ .config = .{ .req = 1, .guild = 5 } }) == null);
    try testing.expect(try pedido(a, .{ .recurso = .{ .req = 1, .guild = 5, .r = .comunidade, .on = true } }) == null);
    try testing.expect(try pedido(a, .{ .membros = .{ .req = 1, .guild = 5, .busca = .{} } }) == null);
    try testing.expect(try pedido(a, .{ .criar_som = .{ .req = 1, .guild = 5, .nome = "x", .volume = 1, .emoji = "", .arquivo = "a.mp3" } }) == null);
    try testing.expect(std.mem.indexOf(u8, erro(400, 50074).en, "Community") != null);
}

test "servidor: só o comando sem textos alocados espera a autenticação" {
    try testing.expect(copiavel(.{ .mfa = .{ .req = 1, .guild = 2, .nivel = 1 } }));
    try testing.expect(copiavel(.{ .salvar_vanity = .{ .req = 1, .guild = 2, .code = InviteCode.init("x") } }));
    try testing.expect(copiavel(.{ .apagar_canal = .{ .req = 1, .channel = 3 } }));
    try testing.expect(copiavel(.{ .recurso = .{ .req = 1, .guild = 2, .r = std.meta.tags(geral.Recurso)[0], .on = true } }));
    try testing.expect(!copiavel(.{ .criar_canal = .{ .req = 1, .guild = 2, .tipo = .texto, .nome = "x" } }));
    try testing.expect(!copiavel(.{ .salvar_tela = .{ .req = 1, .guild = 2, .corpo = "{}" } }));
    // Todo comando que `freeCmd` solta fica de fora (a cópia dividiria a memória).
    const info = @typeInfo(Cmd).@"union";
    inline for (info.field_names, info.field_types) |nome, T| {
        var tem_fatia = false;
        inline for (@typeInfo(T).@"struct".field_types) |FT| {
            switch (@typeInfo(FT)) {
                .pointer => |pt| if (pt.size == .slice) {
                    tem_fatia = true;
                },
                .optional => |o| if (@typeInfo(o.child) == .pointer) {
                    tem_fatia = true;
                },
                .@"struct" => if (@hasDecl(FT, "deinit")) {
                    tem_fatia = true;
                },
                else => {},
            }
        }
        // `copiavel` só olha a etiqueta: o conteúdo nem é lido.
        if (tem_fatia) try testing.expect(!copiavel(@unionInit(Cmd, nome, undefined)));
    }
}
