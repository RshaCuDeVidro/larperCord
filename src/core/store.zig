//! Estado do cliente: tudo que veio do Discord, indexado por ID.
//! A interface só lê daqui; quem escreve é `apply` (eventos da rede) e
//! `addPending` (mensagem que acabamos de enviar).
//!
//! Cada canal guarda no máximo `max_messages`; as mais antigas são liberadas.
const std = @import("std");
const types = @import("types.zig");
const markdown = @import("markdown.zig");
const Event = @import("event.zig").Event;
const event = @import("event.zig");
const polls_mod = @import("polls.zig");
const envio = @import("envio.zig");
const thread_edit = @import("thread_edit.zig");
const mencao = @import("mencao.zig");
const dm_order = @import("dm_order.zig");
const enfeites_json = @import("../net/enfeites_json.zig");
const canais_ordem = @import("canais_ordem.zig");
const pastas = @import("pastas.zig");
const permissoes = @import("permissoes.zig");
const Id = types.Id;

/// LARPER_READ_DEBUG: conta no log por que cada canal ficou não lido (só IDs).
pub var read_debug = false;

/// Strings que chegam em eventos são alocadas com o c_allocator (podem vir
/// de outra thread) e liberadas com ele também.
const ev_alloc = std.heap.c_allocator;
/// Pessoas por página nas listas de quem reagiu ou votou (net/envio_json.zig).
const people_page = 25;
/// Quantas mensagens a mais um canal pode ter antes de cortar para `max_messages`.
const trim_slack = 128;

pub const StoredMessage = struct {
    msg: types.Message,
    spans: []const markdown.Span,
    /// Markdown dos embeds: para cada embed, a descrição e depois o valor de
    /// cada campo, nessa ordem.
    embed_spans: []const []const markdown.Span = &.{},
    pending: bool = false,
    /// O envio falhou (continua `pending`: sem ID, fora do cache e da busca).
    failed: bool = false,
    /// Cache de layout (preenchido pela interface).
    layout_w: f32 = -1,
    layout_variant: u32 = 0xffff_ffff,
    height: f32 = 0,
    /// Largura da linha mais longa (usada pelas bolhas).
    natural_w: f32 = 0,
    /// Mensagem longa (ui/mensagem_extras.zig): a altura do texto que aparece recolhida,
    /// medida junto com o resto; 0 = curta, aparece sempre inteira.
    corte: f32 = 0,
    /// Registro de mensagens: apagada pelo autor (fica na tela, marcada) e o
    /// texto de antes da primeira edição (ev_alloc).
    deleted: bool = false,
    original: ?[]const u8 = null,
    /// As versões de antes das últimas edições que o app viu (`Edicoes`), para o
    /// "(editado)" mostrar o que mudou. Só existe numa mensagem editada.
    edicoes: ?*Edicoes = null,
    /// Dia local da mensagem (para os separadores), calculado uma vez pela interface.
    day: i64 = std.math.minInt(i64),
    /// As reações (até `max_reactions`), num bloco próprio que só existe quando a mensagem
    /// tem alguma (`Store.addReaction`): a maioria não tem, e as oito guardadas no lugar
    /// custavam 384 bytes em cada mensagem na memória.
    reacoes: ?*[max_reactions]types.Reaction = null,
    n_reactions: u8 = 0,
    /// Cache das palavras de alerta/filtro que o texto contém (core/filtros.zig).
    flt_key: u32 = 0,
    flt: u8 = 0,
    /// Cache das regras de decoração dos plugins (plugins/deco.zig) e assinatura
    /// da decoração da última vez que a altura foi medida.
    dc_key: u32 = 0,
    dc_ver: u32 = 0,
    dc_rule: u16 = 0,
    /// "Chama a gente" (core/mencao.zig): calculado ao guardar e refeito só
    /// quando a chave muda (nossos cargos, as supressões do servidor, o texto).
    mm_key: u32 = 0,
    mm: bool = false,
    /// Veio do cache em disco (ver `loadCached`), não do servidor.
    from_cache: bool = false,

    pub const max_reactions = 8;

    pub fn reactionSlice(m: *const StoredMessage) []const types.Reaction {
        const r = m.reacoes orelse return &.{};
        return r[0..m.n_reactions];
    }

    fn reactionsMut(m: *StoredMessage) []types.Reaction {
        const r = m.reacoes orelse return &.{};
        return r[0..m.n_reactions];
    }

    /// Tira a reação `i` (a ordem das outras fica).
    fn removeReaction(m: *StoredMessage, i: usize) void {
        const r = m.reacoes orelse return;
        std.mem.copyForwards(types.Reaction, r[i .. m.n_reactions - 1], r[i + 1 .. m.n_reactions]);
        m.n_reactions -= 1;
    }
};

/// O texto de antes de cada edição que o app viu numa mensagem (só na memória): as
/// últimas `max`, da mais velha para a mais nova. Os textos são do ev_alloc.
pub const Edicoes = struct {
    pub const max = 3;
    textos: [max][]const u8 = undefined,
    n: u8 = 0,

    pub fn slice(e: *const Edicoes) []const []const u8 {
        return e.textos[0..e.n];
    }
};

pub const History = enum { none, loading, loaded, failed };

/// Uma mensagem que chegou ao vivo (`Store.arrivals`). A nossa, ainda sem ID, vale pelo nonce.
pub const Arrival = struct { channel: Id = 0, id: Id = 0, nonce: u64 = 0, at_ms: i64 = 0 };

pub const Typing = struct { user: Id, until_ms: i64 };

/// Páginas de threads já buscadas de um canal (ativas ou arquivadas).
pub const ThreadPage = struct {
    state: History = .none,
    more: bool = true,
    /// Quantas já vieram: é assim que as ativas paginam.
    offset: u32 = 0,
    /// A mais antiga já vista (s): é assim que as arquivadas paginam.
    before: i64 = 0,
    /// O menor ID já visto: as privadas em que estamos paginam assim.
    before_id: Id = 0,
};

/// Quantas threads um canal mostra na lista de canais (o resto: "mais N").
pub const thread_rows_cap = 6;

/// As threads de um canal pai. Refeito só quando algo muda (`dirty`), para a
/// lista de canais não varrer nada a cada quadro.
pub const ThreadIndex = struct {
    /// Todas as que conhecemos, ativas e arquivadas. Mais recente primeiro
    /// depois de `Store.threadIndex`.
    all: std.ArrayList(Id) = .empty,
    dirty: bool = true,
    /// O recorte da lista de canais (fórum: só as nossas e as não lidas).
    shown: [thread_rows_cap]Id = @splat(0),
    n_shown: u8 = 0,
    /// Ativas de um canal de texto que não couberam em `shown`.
    more: u32 = 0,
    /// Alguma das mostradas não foi lida.
    unread: bool = false,
};

pub const ChannelState = struct {
    info: types.Channel,
    messages: std.ArrayList(StoredMessage) = .empty,
    history: History = .none,
    /// Mensagens mais antigas (rolando para cima).
    older: enum { idle, loading, done } = .idle,
    /// Falhou ao buscar as antigas: não tenta de novo antes disso.
    older_retry_ms: i64 = 0,
    /// A pessoa rolou para cima: as que ela está lendo não são cortadas.
    reading: bool = false,
    /// Última vez que a conversa apareceu na tela (a interface marca). As
    /// esquecidas há mais tempo são as primeiras a sair da memória.
    seen_ms: i64 = 0,
    typing: std.ArrayList(Typing) = .empty,
    voice_members: std.ArrayList(Id) = .empty,
    /// Canal de voz: quando a call começou (s Unix; 0 = sem call, ou ainda não
    /// se sabe). Vem do CHANNEL_INFO e do VOICE_CHANNEL_START_TIME_UPDATE.
    voice_start_s: i64 = 0,
    /// Muda sempre que a lista de mensagens muda (invalida offsets na UI).
    version: u32 = 0,
    /// Marcador de leitura: a última mensagem quando o canal foi lido
    /// (0 = não foi lido nesta sessão). A caixa de entrada usa.
    read_id: Id = 0,
    /// Mostrando o cache do disco enquanto o histórico de verdade não chega.
    cached: bool = false,
    /// Linha "NOVAS MENSAGENS": começa depois desta mensagem (0 = sem linha).
    /// Fica até sair do canal, mesmo depois de lido.
    divider_after: Id = 0,
    /// A linha já apareceu na tela: o botão do topo não precisa mais.
    divider_seen: bool = false,
    /// Ao mostrar, posiciona na primeira não lida.
    pos_unread: bool = false,
    /// Marcada como não lida à mão: não confirma leitura sozinho até sair e voltar.
    hold_unread: bool = false,
    /// A lista não chega no presente: é uma página do passado (mensagens ao
    /// vivo não entram, o fim da lista busca as mais novas).
    detached: bool = false,
    newer: enum { idle, loading } = .idle,
    newer_retry_ms: i64 = 0,
    /// Busca em volta de uma mensagem (GET messages?around=).
    around: enum { idle, loading, done, failed } = .idle,
    /// Threads deste canal buscadas sob demanda (ui/forum.zig).
    active_page: ThreadPage = .{},
    archived_page: ThreadPage = .{},
    /// Privadas arquivadas (só canal de texto; vêm ao abrir a aba).
    private_page: ThreadPage = .{},
    /// Post de fórum: a primeira mensagem, para a lista (ev_alloc; vazio = não veio).
    preview: []const u8 = "",
    preview_author: Id = 0,
    /// Thread: quem está nela já foi pedido nesta sessão.
    members_asked: bool = false,
};

/// Mensagens fixadas de um canal, como vieram da última vez.
pub const PinList = struct {
    state: History = .none,
    items: std.ArrayList(StoredMessage) = .empty,
    /// O Discord tem mais (páginas de 50), a partir de `cursor`. `more_state`:
    /// a página seguinte, pedida pelo "Carregar mais".
    more: bool = false,
    cursor: envio.PinCursor = .{},
    more_state: History = .none,
};

/// Quem reagiu ou votou: só a lista aberta agora, buscada quando abre.
/// `req` diz de qual pedido são as páginas (as de um pedido velho são ignoradas).
pub const PeopleList = struct {
    req: u32 = 0,
    state: History = .none,
    users: std.ArrayList(Id) = .empty,
    /// Veio a página cheia: pode ter mais.
    more: bool = false,
};

/// Lista de membros de um servidor, no formato do Discord: posições fixas
/// (a faixa 0..99 que pedimos), com cabeçalhos de grupo no meio.
pub const MemberList = struct {
    list_id: u64 = 0,
    online: u32 = 0,
    total: u32 = 0,
    items: std.ArrayList(types.MemberItem) = .empty,
    /// Já chegou o primeiro SYNC (antes disso, "carregando").
    synced: bool = false,
};

pub const GifList = struct {
    req: u32 = 0,
    state: enum { none, loading, ready, failed } = .none,
    items: []types.Gif = &.{},

    pub fn has(list: *const GifList, url: []const u8) bool {
        for (list.items) |g| if (std.mem.eql(u8, g.url, url)) return true;
        return false;
    }

    /// A estrela muda a lista na hora (o novo vai na frente, como o mais novo, com o
    /// tamanho `w`×`h` que dá a altura dele no seletor); a resposta do Discord, com o
    /// mesmo `req`, substitui depois. Respostas mais velhas (de antes do clique) não
    /// valem mais.
    pub fn toggleLocal(list: *GifList, url: []const u8, shown: []const u8, w: u16, h: u16, add: bool) void {
        list.req +%= 1;
        if (list.state != .ready) return;
        if (add) {
            if (list.has(url) or shown.len == 0) return;
            const items = ev_alloc.alloc(types.Gif, list.items.len + 1) catch return;
            const u = ev_alloc.dupe(u8, url) catch {
                ev_alloc.free(items);
                return;
            };
            const s = ev_alloc.dupe(u8, shown) catch {
                ev_alloc.free(u);
                ev_alloc.free(items);
                return;
            };
            items[0] = .{ .url = u, .src = s, .width = w, .height = h };
            @memcpy(items[1..], list.items);
            if (list.items.len > 0) ev_alloc.free(list.items);
            list.items = items;
            return;
        }
        var n: usize = 0;
        for (list.items) |g| {
            if (!std.mem.eql(u8, g.url, url)) n += 1;
        }
        if (n == list.items.len) return;
        const items: []types.Gif = if (n == 0) &.{} else ev_alloc.alloc(types.Gif, n) catch return;
        var i: usize = 0;
        for (list.items) |g| {
            if (std.mem.eql(u8, g.url, url)) {
                freeGif(g);
                continue;
            }
            items[i] = g;
            i += 1;
        }
        ev_alloc.free(list.items);
        list.items = items;
    }
};

test "a estrela muda a lista de favoritos na hora" {
    var l: GifList = .{ .state = .ready };
    defer freeGifs(l.items);
    l.toggleLocal("a", "sa", 480, 270, true);
    l.toggleLocal("b", "sb", 0, 0, true);
    l.toggleLocal("a", "sa", 1, 1, true);
    try std.testing.expectEqual(2, l.items.len);
    try std.testing.expectEqualStrings("b", l.items[0].url);
    try std.testing.expectEqualStrings("sa", l.items[1].src);
    try std.testing.expectEqual(480, l.items[1].width);
    try std.testing.expectEqual(270, l.items[1].height);
    try std.testing.expectEqual(3, l.req);
    l.toggleLocal("a", "", 0, 0, false);
    try std.testing.expectEqual(1, l.items.len);
    try std.testing.expect(!l.has("a") and l.has("b"));
    l.toggleLocal("b", "", 0, 0, false);
    try std.testing.expectEqual(0, l.items.len);
    // Lista ainda não carregada: só deixa velhas as respostas pendentes.
    var none: GifList = .{};
    none.toggleLocal("a", "sa", 0, 0, true);
    try std.testing.expectEqual(0, none.items.len);
    try std.testing.expectEqual(1, none.req);
}

fn freeGif(g: types.Gif) void {
    ev_alloc.free(g.url);
    ev_alloc.free(g.src);
    ev_alloc.free(g.preview);
    ev_alloc.free(g.title);
    ev_alloc.free(g.full);
}

fn freeGifs(items: []types.Gif) void {
    for (items) |g| freeGif(g);
    if (items.len > 0) ev_alloc.free(items);
}

pub const PendingFolderOp = struct { seq: u32, op: pastas.Op };

pub const Store = struct {
    gpa: std.mem.Allocator,
    me: Id = 0,
    ready: bool = false,
    /// A tela mostra o retrato da conta em disco (net/state_cache.zig) até o READY de
    /// verdade, que passa por cima e tira o que sumiu nesse meio-tempo (`dropStale`).
    from_cache: bool = false,
    /// Limite por canal das que chegam ao vivo; o que veio rolando para cima
    /// não é cortado (a pessoa está lendo).
    max_messages: usize = 1500,
    /// Teto de mensagens na memória somando todos os canais (Configurações → Desempenho).
    /// Passando dele, descarrega a conversa esquecida há mais tempo, que é buscada de novo
    /// quando voltar para a tela.
    message_budget: usize = 2000,
    latency_ms: u32 = 0,
    connection: @import("event.zig").Connection = .connecting,
    /// Dados de demonstração (sem conta conectada).
    demo: bool = false,
    /// Configurações → Privacidade → Registro de mensagens.
    keep_log: bool = false,
    /// Guarda o texto de antes de cada edição (`Edicoes`; Configurações → Chat → Ver o
    /// que mudou na edição).
    keep_edits: bool = true,
    /// Da nossa conta (Configurações → Minha conta).
    me_username: ?[]const u8 = null,
    me_email: ?[]const u8 = null,
    /// O que o Discord exige da conta agora (ui/acao_conta.zig mostra o aviso).
    acao_conta: @import("acao_conta.zig").Acao = .nenhuma,
    /// `premium_type` da conta: 0 = sem Nitro (emoji de outro servidor e
    /// animado são recusados pelo Discord).
    premium_type: u8 = 0,
    /// Emojis personalizados de cada servidor (nomes com o ev_alloc) e todos
    /// eles pelo ID (as cópias apontam para os mesmos nomes).
    guild_emojis: std.AutoHashMapUnmanaged(Id, []types.Emoji) = .empty,
    emoji_by_id: std.AutoHashMapUnmanaged(Id, types.Emoji) = .empty,
    /// Figurinhas dos servidores e os pacotes padrão (core/stickers.zig).
    stickers: @import("stickers.zig").Book = .{},
    users: std.AutoHashMapUnmanaged(Id, types.User) = .empty,
    guilds: std.ArrayList(types.Guild) = .empty,
    channels: std.AutoHashMapUnmanaged(Id, *ChannelState) = .empty,
    /// Canais de cada servidor, na ordem de exibição (categorias incluídas).
    /// Threads não entram aqui: ficam em `threads`, por canal pai.
    guild_channels: std.AutoHashMapUnmanaged(Id, std.ArrayList(Id)) = .empty,
    threads: std.AutoHashMapUnmanaged(Id, ThreadIndex) = .empty,
    /// Quem está em cada thread (só as que já abrimos).
    thread_members: std.AutoHashMapUnmanaged(Id, std.ArrayList(Id)) = .empty,
    /// Muda quando alguma lista de threads muda (invalida a lista do fórum).
    threads_rev: u32 = 0,
    /// Cargos de todos os servidores (o ID do cargo é único no Discord).
    roles: std.AutoHashMapUnmanaged(Id, types.Role) = .empty,
    member_lists: std.AutoHashMapUnmanaged(Id, MemberList) = .empty,
    /// (servidor, usuário) -> cor do nome e cargos.
    members: std.AutoHashMapUnmanaged([2]Id, types.MemberInfo) = .empty,
    /// (servidor, usuário) -> apelido e foto do perfil do servidor; só de quem
    /// tem algum (os outros aparecem com o nome e a foto globais).
    faces: std.AutoHashMapUnmanaged([2]Id, types.Face) = .empty,
    /// Muda quando um apelido do servidor muda: a menção a essa pessoa numa
    /// mensagem de lá muda de largura, e a altura medida deixa de valer (só a das
    /// mensagens daquele servidor).
    nick_gens: std.AutoHashMapUnmanaged(Id, u32) = .empty,
    /// Alguém já apareceu de castigo nesta sessão: sem isso, a lista de membros
    /// nem procura o reloginho.
    algum_castigo: bool = false,
    /// Algum cargo chegou com cor em degradê: sem isso, os nomes nem procuram.
    algum_degrade: bool = false,
    relationships: std.AutoHashMapUnmanaged(Id, types.Relationship) = .empty,
    /// Pastas e ordem dos servidores como a barra mostra (vazio = a ordem em que
    /// vieram): as da conta com as mudanças feitas aqui que ainda não voltaram gravadas.
    folders: []types.GuildFolder = &.{},
    /// As pastas como a conta guarda: o último que veio do Discord (READY, outro
    /// aparelho, a resposta de uma gravação).
    folders_server: []types.GuildFolder = &.{},
    /// Mudanças nas pastas feitas aqui e ainda sem resposta (app_pastas.zig), em ordem.
    folder_ops: std.ArrayList(PendingFolderOp) = .empty,
    folder_seq: u32 = 0,
    /// Perfis completos já buscados (e a bio já interpretada).
    profiles: std.AutoHashMapUnmanaged([2]Id, types.Profile) = .empty,
    /// Muda quando `profiles` é esvaziado (dá para pedir os perfis de novo).
    profiles_gen: u32 = 0,
    bios: std.AutoHashMapUnmanaged([2]Id, []const markdown.Span) = .empty,
    /// A bio do perfil do servidor já interpretada (só de quem tem).
    guild_bios: std.AutoHashMapUnmanaged([2]Id, []const markdown.Span) = .empty,
    /// Atividades de cada um (jogo, música…), da presença; só quem tem alguma.
    activities: std.AutoHashMapUnmanaged(Id, []types.Activity) = .empty,
    /// Até quando cada pessoa conta como "falando" (o gateway de voz manda
    /// curtinho; o anel verde some sozinho se o pacote de parar se perder).
    speaking: std.AutoHashMapUnmanaged(Id, i64) = .empty,
    /// As últimas mensagens que chegaram ao vivo (pelo gateway ou pela caixa de texto), com a
    /// hora: a conversa anima a entrada só delas (ui/anim.zig `entering`). O histórico, os
    /// pulos, as páginas novas e o cache do disco nunca passam por aqui.
    arrivals: [8]Arrival = @splat(.{}),
    arrival_next: u8 = 0,
    /// Mudo/surdo de quem está em alguma call.
    voice_flags: std.AutoHashMapUnmanaged(Id, event.VoiceFlags) = .empty,
    /// Quem está na lista da nossa call só porque a conexão de voz disse (`voice_peer`), sem
    /// o estado de voz do gateway (um canal que não podemos ver): a pessoa, o canal e de onde
    /// ela saiu para vir (`VozConexao`). O estado de voz dela que chegar vale mais; sair da
    /// call ou mudar de canal esquece.
    voz_conexao: std.AutoHashMapUnmanaged(Id, VozConexao) = .empty,
    /// Amigos desde (ms), das relações.
    friend_since: std.AutoHashMapUnmanaged(Id, i64) = .empty,
    /// O apelido que demos a cada amigo (só nosso; textos com o c_allocator).
    friend_nicks: std.AutoHashMapUnmanaged(Id, []const u8) = .empty,
    /// Notas que só a gente vê (buscadas ao abrir o perfil).
    notes: std.AutoHashMapUnmanaged(Id, []const u8) = .empty,
    /// As mensagens respondidas que vieram junto das respostas (`referenced_message`): a
    /// prévia da resposta usa quando a original não está carregada (ui/comp_messages.zig).
    reply_refs: std.AutoHashMapUnmanaged(Id, event.ReplyRef) = .empty,
    /// Todos os nossos cargos em cada servidor (para as exceções dos canais).
    my_roles: std.AutoHashMapUnmanaged(Id, []Id) = .empty,
    /// "Ver o servidor como este cargo" (ui/ver_como.zig): só a tela muda. O cargo igual ao
    /// servidor é o @everyone.
    ver_como: ?struct { guild: Id, cargo: Id } = null,
    /// Servidores onde o nosso membro está pendente: falta passar pelas regras (core/entrada.zig).
    pending_guilds: std.AutoHashMapUnmanaged(Id, void) = .empty,
    /// Servidores cujo começo das calls já foi pedido nesta sessão (op 43), e se o
    /// CHANNEL_INFO já chegou (ver `askChannelInfo`).
    info_asked: std.AutoHashMapUnmanaged(Id, bool) = .empty,
    /// Ícone (hash) de cada aplicação; "" = não tem ou não deu.
    app_icons: std.AutoHashMapUnmanaged(Id, []const u8) = .empty,
    /// O desenho de cada efeito de perfil já pedido (null = não veio; não pede de novo).
    efeitos: std.AutoHashMapUnmanaged(Id, ?types.Efeito) = .empty,
    /// O que a conta tem da loja (null = ainda não veio ou não deu; ver `colecionaveis_ok`).
    colecionaveis: ?[]types.Colecionavel = null,
    /// A lista da loja veio (mesmo vazia) / o pedido falhou.
    colecionaveis_ok: bool = false,
    colecionaveis_falhou: bool = false,
    /// Menções recentes (GET /users/@me/mentions), da mais nova para a mais
    /// antiga, e quando chegaram (as que vierem depois entram pela conversa).
    recent_mentions: std.ArrayList(StoredMessage) = .empty,
    mentions_state: History = .none,
    mentions_ms: i64 = 0,
    /// `read_state` do último READY, por canal (o servidor que chega depois
    /// usa também).
    read_index: std.AutoHashMapUnmanaged(Id, types.ReadEntry) = .empty,
    pins: std.AutoHashMapUnmanaged(Id, PinList) = .empty,
    /// Enquetes das mensagens, por ID da mensagem (core/polls.zig).
    polls: polls_mod.Map = .{},
    /// A lista de quem reagiu ou votou que está aberta (ui/reactors.zig).
    people: PeopleList = .{},
    /// Opções das nossas mensagens pendentes, para o "tentar de novo" (core/envio.zig).
    outbox: envio.Outbox = .{},
    /// O que o seletor de GIFs mostra.
    gif_results: GifList = .{},
    gif_favorites: GifList = .{},
    /// Cartões de convite já pedidos, por código (chave alocada).
    invites: std.StringHashMapUnmanaged(types.Invite) = .empty,
    /// Canais silenciados aqui: não acendem o servidor na barra.
    muted: ?*const std.AutoHashMapUnmanaged(Id, void) = null,
    /// Chamado antes de uma conversa sair da memória (o cache em disco
    /// guarda o que ela tinha).
    on_evict: ?*const fn (*Store, *ChannelState) void = null,
    /// Muda quando algo que a caixa de entrada mostra pode ter mudado
    /// (mensagens, não lidas, marcador de leitura, menções dos servidores):
    /// ela só se refaz quando isto muda, sem olhar todos os canais a cada quadro.
    rev: u32 = 0,
    /// "Suprimir @everyone e @here" e "Suprimir menções a cargos" de cada
    /// servidor, das configurações da conta (app_conta.zig mantém em dia).
    suppress: std.AutoHashMapUnmanaged(Id, mencao.Supressao) = .empty,
    /// Muda quando nós, os nossos cargos ou as supressões mudam (invalida `mm`
    /// das mensagens).
    me_rev: u32 = 1,
    /// Muda quando a presença de alguém ou os amigos mudam (os contadores da barra de
    /// servidores, core/contadores.zig, só recontam então).
    people_rev: u32 = 0,
    /// Palcos ao vivo, status dos canais de voz, os sons da mesa do Discord, os eventos
    /// marcados e as reações recentes nas calls (core/voz_eventos.zig).
    ve: @import("voz_eventos.zig").Estado = .{},
    /// A transmissão (Go Live) que estamos vendo (core/transmissao.zig).
    tr: @import("transmissao.zig").Estado = .{},

    pub fn init(gpa: std.mem.Allocator) Store {
        return .{ .gpa = gpa };
    }

    pub fn deinit(s: *Store) void {
        s.ve.deinit(s.gpa);
        var gei = s.guild_emojis.valueIterator();
        while (gei.next()) |list| freeEmojis(list.*);
        s.guild_emojis.deinit(s.gpa);
        s.emoji_by_id.deinit(s.gpa);
        s.stickers.deinit();
        var it = s.channels.valueIterator();
        while (it.next()) |cs| {
            for (cs.*.messages.items) |*m| s.freeMessage(m);
            cs.*.messages.deinit(s.gpa);
            cs.*.typing.deinit(s.gpa);
            cs.*.voice_members.deinit(s.gpa);
            freeChannelInfo(&cs.*.info);
            ev_alloc.free(cs.*.preview);
            s.gpa.destroy(cs.*);
        }
        s.channels.deinit(s.gpa);
        s.read_index.deinit(s.gpa);
        var pli = s.pins.valueIterator();
        while (pli.next()) |pl| s.freePins(pl);
        s.pins.deinit(s.gpa);
        s.polls.deinit(s.gpa);
        s.people.users.deinit(s.gpa);
        s.outbox.deinit(s.gpa);
        freeGifs(s.gif_results.items);
        freeGifs(s.gif_favorites.items);
        s.clearInvites();
        s.invites.deinit(s.gpa);
        var thi = s.threads.valueIterator();
        while (thi.next()) |ti| ti.all.deinit(s.gpa);
        s.threads.deinit(s.gpa);
        var tmi = s.thread_members.valueIterator();
        while (tmi.next()) |tm| tm.deinit(s.gpa);
        s.thread_members.deinit(s.gpa);
        var ri = s.roles.valueIterator();
        while (ri.next()) |r| freeRole(r.*);
        s.roles.deinit(s.gpa);
        var mi = s.member_lists.valueIterator();
        while (mi.next()) |ml| ml.items.deinit(s.gpa);
        s.member_lists.deinit(s.gpa);
        s.members.deinit(s.gpa);
        var fi = s.faces.valueIterator();
        while (fi.next()) |f| freeFace(f.*);
        s.faces.deinit(s.gpa);
        s.relationships.deinit(s.gpa);
        freeFolders(s.folders);
        freeFolders(s.folders_server);
        s.folder_ops.deinit(s.gpa);
        var pi = s.profiles.valueIterator();
        while (pi.next()) |pr| freeProfile(pr.*);
        s.profiles.deinit(s.gpa);
        var bi = s.bios.valueIterator();
        while (bi.next()) |b| s.gpa.free(b.*);
        s.bios.deinit(s.gpa);
        var gbi = s.guild_bios.valueIterator();
        while (gbi.next()) |b| s.gpa.free(b.*);
        s.guild_bios.deinit(s.gpa);
        s.nick_gens.deinit(s.gpa);
        var ai = s.activities.valueIterator();
        while (ai.next()) |a| freeActivities(a.*);
        s.activities.deinit(s.gpa);
        s.speaking.deinit(s.gpa);
        s.voice_flags.deinit(s.gpa);
        s.voz_conexao.deinit(s.gpa);
        s.friend_since.deinit(s.gpa);
        s.clearFriendNicks();
        s.friend_nicks.deinit(s.gpa);
        var ni = s.notes.valueIterator();
        while (ni.next()) |n| ev_alloc.free(n.*);
        s.notes.deinit(s.gpa);
        s.clearReplyRefs();
        s.reply_refs.deinit(s.gpa);
        var ii = s.app_icons.valueIterator();
        while (ii.next()) |n| if (n.len > 0) ev_alloc.free(n.*);
        s.app_icons.deinit(s.gpa);
        var efi = s.efeitos.valueIterator();
        while (efi.next()) |e| if (e.*) |x| enfeites_json.freeEfeito(ev_alloc, x);
        s.efeitos.deinit(s.gpa);
        s.freeColecionaveis();
        var mri = s.my_roles.valueIterator();
        while (mri.next()) |r| ev_alloc.free(r.*);
        s.my_roles.deinit(s.gpa);
        s.pending_guilds.deinit(s.gpa);
        s.info_asked.deinit(s.gpa);
        s.suppress.deinit(s.gpa);
        for (s.recent_mentions.items) |*m| s.freeMessage(m);
        s.recent_mentions.deinit(s.gpa);
        var gc = s.guild_channels.valueIterator();
        while (gc.next()) |l| l.deinit(s.gpa);
        s.guild_channels.deinit(s.gpa);
        for (s.guilds.items) |g| freeGuildInfo(g);
        s.guilds.deinit(s.gpa);
        var ui = s.users.valueIterator();
        while (ui.next()) |u| freeUser(u.*);
        s.users.deinit(s.gpa);
        if (s.me_username) |x| ev_alloc.free(x);
        if (s.me_email) |x| ev_alloc.free(x);
    }

    fn freePins(s: *Store, pl: *PinList) void {
        for (pl.items.items) |*m| s.freeMessage(m);
        pl.items.deinit(s.gpa);
    }

    fn clearInvites(s: *Store) void {
        var it = s.invites.iterator();
        while (it.next()) |e| {
            ev_alloc.free(e.key_ptr.*);
            freeInvite(e.value_ptr.*);
        }
        s.invites.clearRetainingCapacity();
    }

    fn freeInvite(i: types.Invite) void {
        if (i.name.len > 0) ev_alloc.free(i.name);
        if (i.icon) |x| ev_alloc.free(x);
        if (i.banner) |x| ev_alloc.free(x);
    }

    /// Guarda o cartão de um convite (com um teto: passando, esquece todos e
    /// eles são pedidos de novo se voltarem à tela).
    /// Teto de mensagens respondidas guardadas: passou, começa de novo (as das conversas
    /// abertas voltam com o próximo histórico).
    pub const max_reply_refs = 4096;

    fn putReplyRef(s: *Store, r: event.ReplyRef) void {
        if (s.reply_refs.count() >= max_reply_refs and !s.reply_refs.contains(r.id)) s.clearReplyRefs();
        const gop = s.reply_refs.getOrPut(s.gpa, r.id) catch {
            if (r.text.len > 0) ev_alloc.free(r.text);
            return;
        };
        if (gop.found_existing and gop.value_ptr.text.len > 0) ev_alloc.free(gop.value_ptr.text);
        gop.value_ptr.* = r;
    }

    fn clearReplyRefs(s: *Store) void {
        var it = s.reply_refs.valueIterator();
        while (it.next()) |r| if (r.text.len > 0) ev_alloc.free(r.text);
        s.reply_refs.clearRetainingCapacity();
    }

    /// A mensagem respondida que veio junto de uma resposta (null = não veio).
    pub fn replyRef(s: *const Store, id: Id) ?*const event.ReplyRef {
        return s.reply_refs.getPtr(id);
    }

    pub fn putInvite(s: *Store, code: []const u8, inv: types.Invite) void {
        if (s.invites.getPtr(code)) |old| {
            freeInvite(old.*);
            old.* = inv;
            return;
        }
        if (s.invites.count() >= 128) s.clearInvites();
        const key = ev_alloc.dupe(u8, code) catch return freeInvite(inv);
        s.invites.put(s.gpa, key, inv) catch {
            ev_alloc.free(key);
            freeInvite(inv);
        };
    }

    fn freeUser(u: types.User) void {
        ev_alloc.free(u.name);
        if (u.username) |a| ev_alloc.free(a);
        if (u.activity) |a| ev_alloc.free(a);
        if (u.avatar) |a| ev_alloc.free(a);
        if (u.decoration) |a| ev_alloc.free(a);
        if (u.enfeites) |e| e.deinit(ev_alloc);
    }

    /// Os enfeites que vieram (`fresh`): null mantém os de antes, o vazio tira.
    fn takeEnfeites(old: *types.User, fresh: ?*const types.Enfeites) void {
        const f = fresh orelse return;
        // O mesmo de antes (o autor de cada mensagem traz de novo): fica o que já havia.
        if (old.enfeites) |e| if (e != f and mesmosEnfeites(e, f)) return f.deinit(ev_alloc);
        if (old.enfeites) |e| if (e != f) e.deinit(ev_alloc);
        old.enfeites = if (f == &types.enfeites_vazio) null else f;
    }

    fn mesmosEnfeites(a: *const types.Enfeites, b: *const types.Enfeites) bool {
        return a.paleta == b.paleta and a.fonte == b.fonte and a.efeito == b.efeito and a.n_cores == b.n_cores and
            a.tag_servidor == b.tag_servidor and std.mem.eql(u32, &a.cores, &b.cores) and
            std.mem.eql(u8, a.plaquinha, b.plaquinha) and std.mem.eql(u8, a.tag, b.tag) and std.mem.eql(u8, a.tag_emblema, b.tag_emblema);
    }

    /// Quem chega pela primeira vez: o "tirou tudo" é só não ter.
    fn fresco(u: types.User) types.User {
        var x = u;
        if (x.enfeites == &types.enfeites_vazio) x.enfeites = null;
        if (x.decoration) |dd| if (dd.len == 0) {
            x.decoration = null;
        };
        return x;
    }

    /// A decoração que veio: null mantém, "" (`sem_decoracao`) tira.
    fn takeDeco(old: *types.User, fresh: ?[]const u8) void {
        const f = fresh orelse return;
        if (f.len > 0) return takeOpt(&old.decoration, f);
        if (old.decoration) |a| ev_alloc.free(a);
        old.decoration = null;
    }

    fn freeColecionaveis(s: *Store) void {
        const list = s.colecionaveis orelse return;
        enfeites_json.freeColecionaveis(ev_alloc, list);
        ev_alloc.free(list);
        s.colecionaveis = null;
    }

    /// O efeito de perfil `sku`, se já veio.
    pub fn efeito(s: *const Store, sku: Id) ?types.Efeito {
        return (s.efeitos.get(sku) orelse return null) orelse null;
    }

    /// Os enfeites de alguém (null = não tem).
    pub fn enfeites(s: *const Store, user_id: Id) ?*const types.Enfeites {
        const u = s.users.getPtr(user_id) orelse return null;
        return u.enfeites;
    }

    fn freeFolders(list: []const types.GuildFolder) void {
        for (list) |f| {
            ev_alloc.free(f.name);
            ev_alloc.free(f.guilds);
        }
        if (list.len > 0) ev_alloc.free(list);
    }

    fn freeProfile(p: types.Profile) void {
        for ([_][]const u8{ p.banner, p.bio, p.pronouns, p.username, p.guild_bio, p.guild_pronouns, p.guild_banner }) |t| if (t.len > 0) ev_alloc.free(t);
        if (p.mutual_guilds.len > 0) ev_alloc.free(p.mutual_guilds);
        if (p.mutual_friends.len > 0) ev_alloc.free(p.mutual_friends);
        for (p.connections) |cn| for ([_][]const u8{ cn.kind, cn.name, cn.url }) |t| if (t.len > 0) ev_alloc.free(t);
        if (p.connections.len > 0) ev_alloc.free(p.connections);
        for (p.badges) |b| for ([_][]const u8{ b.icon, b.description }) |t| if (t.len > 0) ev_alloc.free(t);
        if (p.badges.len > 0) ev_alloc.free(p.badges);
        for (p.guild_badges) |b| for ([_][]const u8{ b.icon, b.description }) |t| if (t.len > 0) ev_alloc.free(t);
        if (p.guild_badges.len > 0) ev_alloc.free(p.guild_badges);
    }

    pub fn freeActivities(list: []types.Activity) void {
        for (list) |a| for ([_][]const u8{ a.name, a.details, a.state, a.image }) |t| if (t.len > 0) ev_alloc.free(t);
        if (list.len > 0) ev_alloc.free(list);
    }

    /// Canal de voz em que a pessoa está (0 = nenhum); se houver mais de um
    /// (contas de bot, a demonstração), o do servidor `prefer` primeiro.
    pub fn voiceChannelOf(s: *const Store, user_id: Id, prefer: Id) Id {
        var found: Id = 0;
        var it = s.channels.valueIterator();
        while (it.next()) |cs| {
            if (cs.*.voice_members.items.len == 0 or std.mem.indexOfScalar(Id, cs.*.voice_members.items, user_id) == null) continue;
            if (cs.*.info.guild == prefer) return cs.*.info.id;
            if (found == 0) found = cs.*.info.id;
        }
        return found;
    }

    /// O canal de voz do servidor `gid` em que o gateway (ou a conexão de voz) pôs a pessoa; 0 =
    /// nenhum. Só esse servidor: um bot pode estar numa call de cada servidor.
    pub fn voiceChannelIn(s: *const Store, user_id: Id, gid: Id) Id {
        var it = s.channels.valueIterator();
        while (it.next()) |cs| {
            if (cs.*.info.guild != gid or cs.*.voice_members.items.len == 0) continue;
            if (std.mem.indexOfScalar(Id, cs.*.voice_members.items, user_id) != null) return cs.*.info.id;
        }
        return 0;
    }

    /// Quem só a conexão de voz pôs na nossa call: o canal, e o canal do mesmo servidor de
    /// onde a regra abaixo a tirou (0 = de nenhum).
    pub const VozConexao = struct { canal: Id, de: Id = 0 };

    /// A conexão de voz da nossa call disse quem está nela (`voice_peer`, net/voice.zig). Só
    /// entra na lista quem o gateway não pôs nela (num canal que não podemos ver, ele não
    /// manda o estado de voz de ninguém), uma vez, sem mudo nem surdo inventados, e só na
    /// call em que o gateway diz que estamos. Quem o gateway deixou noutro canal do mesmo
    /// servidor (foi para o canal escondido sem o Discord avisar) sai de lá: ninguém está em
    /// duas calls do mesmo servidor, e a conexão de voz é o que está acontecendo agora. Ela
    /// volta para lá quando a conexão esquece dela (`tiraDaConexao`): numa troca de canal, o
    /// `voice_peer` que saiu com o canal de antes pode chegar antes do nosso estado de voz
    /// novo, e sem isso a pessoa, que o gateway pôs no canal novo, ficava sem canal nenhum.
    /// `user` 0 sem `present`: a conexão recomeçou.
    fn voicePeer(s: *Store, canal: Id, quem: Id, present: bool) !void {
        if (quem == 0) {
            if (!present) s.esqueceConexao();
            return;
        }
        if (!present) {
            const kv = s.voz_conexao.fetchRemove(quem) orelse return;
            s.tiraDaConexao(quem, kv.value);
            return;
        }
        if (quem == s.me or s.me == 0 or s.voz_conexao.contains(quem)) return;
        const cs = s.channel(canal) orelse return;
        if (std.mem.indexOfScalar(Id, cs.voice_members.items, s.me) == null) return;
        // Já na nossa call pelo gateway: vale o estado dele (e as flags).
        if (std.mem.indexOfScalar(Id, cs.voice_members.items, quem) != null) return;
        const onde = s.voiceChannelIn(quem, cs.info.guild);
        if (onde != 0) if (s.channel(onde)) |outro| tiraDaLista(&outro.voice_members, quem);
        try s.voz_conexao.put(s.gpa, quem, .{ .canal = canal, .de = onde });
        try cs.voice_members.append(s.gpa, quem);
    }

    fn tiraDaLista(list: *std.ArrayList(Id), quem: Id) void {
        if (std.mem.indexOfScalar(Id, list.items, quem)) |i| _ = list.orderedRemove(i);
    }

    /// Tira da nossa call quem só a conexão de voz punha nela. Quem ela tinha tirado de outro
    /// canal do servidor volta para ele, se o gateway não a pôs em outro lugar depois (o
    /// estado de voz dela apaga a entrada antes): é o que o gateway sabe dela.
    fn tiraDaConexao(s: *Store, quem: Id, vc: VozConexao) void {
        if (s.channel(vc.canal)) |cs| tiraDaLista(&cs.voice_members, quem);
        _ = s.speaking.remove(quem);
        if (vc.de == 0) return;
        const de = s.channel(vc.de) orelse return;
        if (s.voiceChannelIn(quem, de.info.guild) != 0) return;
        de.voice_members.append(s.gpa, quem) catch {};
    }

    /// Tira da lista quem só a conexão de voz conhecia (saímos da call, mudamos de canal,
    /// a conexão acabou ou recomeçou).
    fn esqueceConexao(s: *Store) void {
        var it = s.voz_conexao.iterator();
        while (it.next()) |e| s.tiraDaConexao(e.key_ptr.*, e.value_ptr.*);
        s.voz_conexao.clearRetainingCapacity();
    }

    /// O mesmo, só quem está em `channel` (o canal saiu, a call da DM acabou).
    fn esqueceConexaoEm(s: *Store, canal: Id) void {
        var tirar: [16]Id = undefined;
        while (true) {
            var n: usize = 0;
            var it = s.voz_conexao.iterator();
            while (it.next()) |e| if (e.value_ptr.canal == canal and n < tirar.len) {
                tirar[n] = e.key_ptr.*;
                n += 1;
            };
            if (n == 0) return;
            for (tirar[0..n]) |u| if (s.voz_conexao.fetchRemove(u)) |kv| s.tiraDaConexao(u, kv.value);
        }
    }

    /// O GUILD_CREATE do servidor `gid` refez as listas dos canais dele: quem só a conexão de voz
    /// conhecia volta para a nossa call, e quem veio no retrato do servidor passa a ser do
    /// gateway (uma call de outro servidor, como a de um bot em duas, não conta).
    fn refazConexao(s: *Store, gid: Id, channels: []const types.Channel) !void {
        var do_gateway: std.ArrayList(Id) = .empty;
        defer do_gateway.deinit(s.gpa);
        var it = s.voz_conexao.iterator();
        while (it.next()) |e| {
            const ch = e.value_ptr.canal;
            for (channels) |c| {
                if (c.id != ch) continue;
                const u = e.key_ptr.*;
                if (s.voiceChannelIn(u, gid) != 0) {
                    try do_gateway.append(s.gpa, u);
                } else if (s.channel(ch)) |cs| try cs.voice_members.append(s.gpa, u);
                break;
            }
        }
        for (do_gateway.items) |u| _ = s.voz_conexao.remove(u);
    }

    /// Mudo/surdo de quem está numa call (o que o último VOICE_STATE disse).
    pub fn voiceFlags(s: *const Store, user_id: Id) event.VoiceFlags {
        return s.voice_flags.get(user_id) orelse .{};
    }

    /// A pessoa está falando agora? (o anel verde some sozinho)
    pub fn isSpeaking(s: *Store, user_id: Id, now_ms: i64) bool {
        const ptr = s.speaking.getPtr(user_id) orelse return false;
        if (ptr.* < now_ms) {
            _ = s.speaking.remove(user_id);
            return false;
        }
        return true;
    }

    fn freeGuildInfo(g: types.Guild) void {
        ev_alloc.free(g.name);
        ev_alloc.free(g.acronym);
        if (g.icon) |i| ev_alloc.free(i);
        if (g.banner) |b| ev_alloc.free(b);
        if (g.description.len > 0) ev_alloc.free(g.description);
    }

    /// O nome e o ícone de um cargo (alocados com o c_allocator).
    pub fn freeRole(r: types.Role) void {
        ev_alloc.free(r.name);
        if (r.icon) |x| ev_alloc.free(x);
        if (r.emoji) |x| ev_alloc.free(x);
    }

    fn freeChannelInfo(ch: *const types.Channel) void {
        if (ch.overwrites.len > 0) ev_alloc.free(ch.overwrites);
        ev_alloc.free(ch.name);
        ev_alloc.free(ch.topic);
        if (ch.recipients.len > 0) ev_alloc.free(ch.recipients);
        if (ch.icon) |i| ev_alloc.free(i);
        if (ch.thread) |t| if (t.tags.len > 0) ev_alloc.free(t.tags);
        for (ch.tags) |t| {
            ev_alloc.free(t.name);
            if (t.emoji.len > 0) ev_alloc.free(t.emoji);
        }
        if (ch.tags.len > 0) ev_alloc.free(ch.tags);
    }

    /// Troca o avatar e a decoração guardados pelos novos, se vieram
    /// (fica com eles ou os libera).
    fn takeAvatar(old: *types.User, fresh: ?[]const u8) void {
        takeOpt(&old.avatar, fresh);
    }

    fn freeFace(f: types.Face) void {
        if (f.nick) |t| ev_alloc.free(t);
        if (f.avatar) |t| ev_alloc.free(t);
    }

    fn sameOpt(a: ?[]const u8, b: ?[]const u8) bool {
        const x = a orelse return b == null;
        const y = b orelse return false;
        return std.mem.eql(u8, x, y);
    }

    fn takeOpt(slot: *?[]const u8, fresh: ?[]const u8) void {
        const f = fresh orelse return;
        if (slot.*) |a| {
            if (std.mem.eql(u8, a, f)) return ev_alloc.free(f);
            ev_alloc.free(a);
        }
        slot.* = f;
    }

    fn freeMessage(s: *Store, m: *StoredMessage) void {
        ev_alloc.free(m.msg.content);
        ev_alloc.free(m.msg.raw);
        types.freeUso(ev_alloc, m.msg.uso);
        m.msg.uso = null;
        if (m.msg.mention_roles.len > 0) ev_alloc.free(m.msg.mention_roles);
        types.freeAttachments(ev_alloc, m.msg.attachments);
        types.freeEmbeds(ev_alloc, m.msg.embeds);
        s.gpa.free(m.spans);
        s.freeEmbedSpans(m.embed_spans);
        if (m.original) |o| ev_alloc.free(o);
        if (m.edicoes) |e| {
            for (e.slice()) |t| ev_alloc.free(t);
            s.gpa.destroy(e);
            m.edicoes = null;
        }
        if (m.reacoes) |r| s.gpa.destroy(r);
        m.reacoes = null;
        m.n_reactions = 0;
    }

    /// Guarda uma cópia do texto de antes da edição (as `Edicoes.max` últimas; a mais
    /// velha sai). Sem memória, fica sem: a mensagem aparece como antes, só "(editado)".
    fn guardarEdicao(s: *Store, m: *StoredMessage, antes: []const u8) void {
        const e = m.edicoes orelse blk: {
            const b = s.gpa.create(Edicoes) catch return;
            b.* = .{};
            m.edicoes = b;
            break :blk b;
        };
        const copia = ev_alloc.dupe(u8, antes) catch return;
        if (e.n == Edicoes.max) {
            ev_alloc.free(e.textos[0]);
            std.mem.copyForwards([]const u8, e.textos[0 .. Edicoes.max - 1], e.textos[1..]);
            e.n -= 1;
        }
        e.textos[e.n] = copia;
        e.n += 1;
    }

    /// Põe mais uma reação na mensagem (o bloco delas nasce com a primeira). false = já tem
    /// `max_reactions` (como antes, a nona não aparece) ou faltou memória.
    pub fn addReaction(s: *Store, m: *StoredMessage, r: types.Reaction) bool {
        if (m.n_reactions >= StoredMessage.max_reactions) return false;
        const block = m.reacoes orelse blk: {
            const b = s.gpa.create([StoredMessage.max_reactions]types.Reaction) catch return false;
            m.reacoes = b;
            break :blk b;
        };
        block[m.n_reactions] = r;
        m.n_reactions += 1;
        return true;
    }

    fn freeRaw(m: types.Message) void {
        ev_alloc.free(m.content);
        ev_alloc.free(m.raw);
        types.freeUso(ev_alloc, m.uso);
        if (m.mention_roles.len > 0) ev_alloc.free(m.mention_roles);
        types.freeAttachments(ev_alloc, m.attachments);
        types.freeEmbeds(ev_alloc, m.embeds);
    }

    /// As amostras de cor ligadas de novo (app.zig `syncCores`): as mensagens que chegaram
    /// com elas desligadas são lidas outra vez, para os códigos de cor ganharem a marca
    /// (core/markdown.zig `cores`). Só as que podem ter algum; sem memória, fica como estava.
    pub fn refazCores(s: *Store) void {
        var it = s.channels.valueIterator();
        while (it.next()) |cs| for (cs.*.messages.items) |*m| s.refazTrechos(m);
        for (s.recent_mentions.items) |*m| s.refazTrechos(m);
        var pi = s.pins.valueIterator();
        while (pi.next()) |pl| for (pl.items.items) |*m| s.refazTrechos(m);
    }

    fn refazTrechos(s: *Store, m: *StoredMessage) void {
        const codigo_cor = @import("codigo_cor.zig");
        if (codigo_cor.talvez(m.msg.content)) if (markdown.parseRaw(s.gpa, m.msg.content, m.msg.raw)) |spans| {
            s.gpa.free(m.spans);
            m.spans = spans;
        } else |_| {};
        if (m.msg.embeds.len > 0) if (s.parseEmbeds(m.msg.embeds)) |es| {
            s.freeEmbedSpans(m.embed_spans);
            m.embed_spans = es;
        } else |_| {};
    }

    fn freeEmbedSpans(s: *Store, list: []const []const markdown.Span) void {
        for (list) |sp| s.gpa.free(sp);
        if (list.len > 0) s.gpa.free(list);
    }

    fn parseEmbeds(s: *Store, embeds: []const types.Embed) ![]const []const markdown.Span {
        var n: usize = 0;
        for (embeds) |e| n += 1 + e.fields.len + e.blocks.len;
        if (n == 0) return &.{};
        const out = try s.gpa.alloc([]const markdown.Span, n);
        var k: usize = 0;
        for (embeds) |e| {
            out[k] = try markdown.parse(s.gpa, e.description);
            k += 1;
            for (e.fields) |f| {
                out[k] = try markdown.parse(s.gpa, f.value);
                k += 1;
            }
            for (e.blocks) |b| {
                out[k] = try markdown.parse(s.gpa, b.text);
                k += 1;
            }
        }
        return out;
    }

    /// Mensagem pronta para guardar: o markdown já interpretado.
    fn stored(s: *Store, m_in: types.Message) !StoredMessage {
        var m = m_in;
        // A thread aberta de uma mensagem tem o ID dela: vale também para o
        // que volta do cache em disco. (Um post de fórum é a própria conversa.)
        if (m.thread == 0 and m.id != m.channel and s.channels.contains(m.id)) m.thread = m.id;
        var sm: StoredMessage = .{ .msg = m, .spans = try markdown.parseRaw(s.gpa, m.content, m.raw), .embed_spans = try s.parseEmbeds(m.embeds) };
        // "Chama a gente" já sai pronto: a conversa só lê o resultado.
        _ = s.mentionsMeCached(s.guildOfChannel(m.channel), &sm);
        return sm;
    }

    /// Quem é bot não deixa de ser: nem todo objeto de usuário diz (a presença, por
    /// exemplo, costuma trazer pouco).
    fn takeBot(old: *types.User, u: types.User) void {
        old.bot = old.bot or u.bot;
        old.verified_bot = old.verified_bot or u.verified_bot;
        old.webhook = old.webhook or u.webhook;
    }

    /// READY pode chegar mais de uma vez (sessão nova depois de uma queda).
    /// Funde por ID em vez de duplicar servidores, canais e usuários.
    fn mergeUser(s: *Store, u: types.User) !void {
        if (s.users.getPtr(u.id)) |old| {
            ev_alloc.free(u.name);
            if (u.activity) |a| ev_alloc.free(a);
            takeOpt(&old.username, u.username);
            takeAvatar(old, u.avatar);
            takeDeco(old, u.decoration);
            takeEnfeites(old, u.enfeites);
            takeBot(old, u);
            if (old.status == .offline and u.status != .offline) old.status = u.status;
            return;
        }
        try s.users.put(s.gpa, u.id, fresco(u));
    }

    /// Substitui um usuário existente (nome/atividade novos), preservando o
    /// status e a atividade que o evento de update não carrega.
    fn putUser(s: *Store, u: types.User) !void {
        if (s.users.getPtr(u.id)) |old| {
            const old_status = old.status;
            const old_activity = old.activity;
            const old_avatar = old.avatar;
            const old_deco = old.decoration;
            const old_enf = old.enfeites;
            const old_username = old.username;
            const was: types.User = old.*;
            ev_alloc.free(old.name);
            old.* = u;
            old.username = old_username;
            old.avatar = old_avatar;
            old.decoration = old_deco;
            old.enfeites = old_enf;
            takeOpt(&old.username, u.username);
            takeBot(old, was);
            takeAvatar(old, u.avatar);
            takeDeco(old, u.decoration);
            takeEnfeites(old, u.enfeites);
            if (u.status == .offline) old.status = old_status;
            // Só a presença diz de onde a pessoa está conectada.
            old.platforms = was.platforms;
            if (u.activity == null) {
                old.activity = old_activity;
            } else if (old_activity) |a| {
                ev_alloc.free(a);
            }
            return;
        }
        try s.users.put(s.gpa, u.id, fresco(u));
    }

    fn mergeGuild(s: *Store, g: types.Guild) !void {
        for (s.guilds.items) |*old| {
            if (old.id != g.id) continue;
            ev_alloc.free(old.name);
            ev_alloc.free(old.acronym);
            if (old.icon) |i| ev_alloc.free(i);
            if (old.banner) |b| ev_alloc.free(b);
            if (old.description.len > 0) ev_alloc.free(old.description);
            old.name = g.name;
            old.acronym = g.acronym;
            old.color = g.color;
            old.icon = g.icon;
            old.banner = g.banner;
            old.can_banner = g.can_banner;
            old.onboarding = g.onboarding;
            old.boas_vindas = g.boas_vindas;
            old.cores_cargo = g.cores_cargo;
            old.description = g.description;
            if (g.owner != 0) old.owner = g.owner;
            if (g.joined_id != 0) old.joined_id = g.joined_id;
            // O GUILD_UPDATE não traz quantos membros: fica o do READY.
            if (g.member_count != 0) old.member_count = g.member_count;
            old.boost_tier = g.boost_tier;
            old.boosts = g.boosts;
            old.role_icons = g.role_icons;
            return;
        }
        try s.guilds.append(s.gpa, g);
    }

    fn mergeChannel(s: *Store, ch_in: types.Channel) !void {
        var ch = ch_in;
        var was_known = false;
        if (s.channels.get(ch.id)) |cs| {
            was_known = true;
            const unread = cs.info.unread or ch.unread;
            const last = @max(cs.info.last_message, ch.last_message);
            // THREAD_UPDATE não repete tudo: fica com o que ele não trouxe.
            if (cs.info.thread) |old| if (ch.thread) |*t| {
                if (!t.joined_known) {
                    t.joined = old.joined;
                    t.joined_known = old.joined_known;
                    t.member_flags = old.member_flags;
                    t.muted = old.muted;
                }
                t.last_message = @max(t.last_message, old.last_message);
                if (t.member_count == 0) t.member_count = old.member_count;
            };
            // Mudou de pai (não acontece no Discord, mas a lista não pode mentir).
            if (cs.info.thread != null and cs.info.parent != ch.parent) s.dropFromIndex(ch.id, cs.info.parent);
            freeChannelInfo(&cs.info);
            cs.info = ch;
            cs.info.unread = unread;
            cs.info.last_message = last;
        } else {
            const cs = try s.gpa.create(ChannelState);
            cs.* = .{ .info = ch };
            try s.channels.put(s.gpa, ch.id, cs);
        }
        if (ch.thread != null) return s.indexThread(ch.id, ch.parent, was_known);
        const gop = try s.guild_channels.getOrPut(s.gpa, ch.guild);
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        if (std.mem.indexOfScalar(Id, gop.value_ptr.items, ch.id) == null) {
            try gop.value_ptr.append(s.gpa, ch.id);
        }
    }

    /// Uma DM teve atividade nova: sobe na lista até o lugar dela (core/dm_order.zig).
    fn raiseDm(s: *Store, id: Id) void {
        const list = s.guild_channels.getPtr(0) orelse return;
        const at = std.mem.indexOfScalar(Id, list.items, id) orelse return;
        const cs = s.channel(id) orelse return;
        const K = struct {
            fn of(st: *const Store, x: Id) Id {
                return if (st.channel(x)) |c| dm_order.activity(&c.info) else 0;
            }
        };
        _ = dm_order.raise(list.items, at, dm_order.activity(&cs.info), @as(*const Store, s), K.of);
    }

    fn dmToFront(s: *Store, id: Id) void {
        const list = s.guild_channels.getPtr(0) orelse return;
        _ = dm_order.toFront(list.items, std.mem.indexOfScalar(Id, list.items, id) orelse return);
    }

    /// Mensagem numa DM que a lista não tem (nova sem CHANNEL_CREATE, ou fechada
    /// antes e reaberta pela mensagem): entra uma provisória com quem escreveu,
    /// para a mensagem não se perder. O canal inteiro (nome do grupo, todos que
    /// estão nele, pedido de mensagem) vem logo depois (`fetch_channel`).
    fn noteDmMessage(s: *Store, ch_id: Id, author: Id, group: bool) !void {
        if (s.channels.contains(ch_id)) return;
        // Mandada por nós de outro aparelho: a outra pessoa só vem com o canal.
        const other: Id = if (author != s.me) author else 0;
        const name = if (s.users.get(other)) |u| u.name else "";
        const owned = try ev_alloc.dupe(u8, name);
        const recipients: []Id = if (group and other != 0) ev_alloc.dupe(Id, &.{other}) catch &.{} else &.{};
        try s.mergeChannel(.{ .id = ch_id, .guild = 0, .name = owned, .topic = "", .recipient = other, .recipients = recipients, .group = group });
        s.raiseDm(ch_id);
    }

    /// CHANNEL_RECIPIENT_ADD/REMOVE: alguém entrou ou saiu de um grupo. A
    /// resposta do pedido e o evento do gateway dizem o mesmo: repetir não muda
    /// nada. Tirarem a gente é perder o grupo.
    fn recipientChange(s: *Store, ch_id: Id, uid: Id, add: bool) !void {
        if (uid == s.me and s.me != 0) {
            if (!add) s.removeChannel(ch_id);
            return;
        }
        const cs = s.channel(ch_id) orelse return;
        if (!cs.info.group) return;
        const old = cs.info.recipients;
        const at = std.mem.indexOfScalar(Id, old, uid);
        if (add == (at != null)) return;
        var list: []Id = &.{};
        if (add) {
            list = try ev_alloc.alloc(Id, old.len + 1);
            @memcpy(list[0..old.len], old);
            list[old.len] = uid;
        } else if (old.len > 1) {
            list = try ev_alloc.alloc(Id, old.len - 1);
            @memcpy(list[0..at.?], old[0..at.?]);
            @memcpy(list[at.?..], old[at.? + 1 ..]);
        }
        if (old.len > 0) ev_alloc.free(old);
        cs.info.recipients = list;
        if (add and cs.info.recipient == 0) cs.info.recipient = uid;
        if (!add and cs.info.recipient == uid) cs.info.recipient = if (list.len > 0) list[0] else 0;
    }

    /// Thread nova ou atualizada: entra na lista do pai, e a mensagem que a
    /// abriu passa a mostrar o cartão.
    fn indexThread(s: *Store, id: Id, parent: ?Id, was_known: bool) !void {
        const pid = parent orelse return;
        const gop = try s.threads.getOrPut(s.gpa, pid);
        if (!gop.found_existing) gop.value_ptr.* = .{};
        if (!was_known or std.mem.indexOfScalar(Id, gop.value_ptr.all.items, id) == null) {
            try gop.value_ptr.all.append(s.gpa, id);
            if (s.channel(pid)) |pcs| if (s.find(pcs, id)) |m| {
                m.msg.thread = id;
                m.layout_w = -1;
                pcs.version +%= 1;
            };
        }
        s.touchThreads(pid);
    }

    fn touchThreads(s: *Store, parent: ?Id) void {
        s.threads_rev +%= 1;
        if (s.threads.getPtr(parent orelse return)) |ti| ti.dirty = true;
    }

    fn dropFromIndex(s: *Store, id: Id, parent: ?Id) void {
        const ti = s.threads.getPtr(parent orelse return) orelse return;
        if (std.mem.indexOfScalar(Id, ti.all.items, id)) |i| _ = ti.all.orderedRemove(i);
        s.touchThreads(parent);
    }

    /// Mensagem nova numa thread: contagem, "última há…" e a prévia do post.
    fn noteThreadMessage(s: *Store, cs: *ChannelState, m: types.Message) void {
        const t = if (cs.info.thread) |*t| t else return;
        // A primeira mensagem de um post não conta (o Discord também não).
        if (m.id != cs.info.id) t.message_count +|= 1;
        t.last_message = @max(t.last_message, m.id);
        if (m.id == cs.info.id and cs.preview.len == 0) {
            if (ev_alloc.dupe(u8, m.content)) |text| {
                cs.preview = text;
                cs.preview_author = m.author;
            } else |_| {}
        }
        s.touchThreads(cs.info.parent);
    }

    fn removeChannel(s: *Store, id: Id) void {
        const kv = s.channels.fetchRemove(id) orelse return;
        const cs = kv.value;
        if (s.pins.fetchRemove(id)) |pk| {
            var pl = pk.value;
            s.freePins(&pl);
        }
        const parent = cs.info.parent;
        const is_thread = cs.info.thread != null;
        for (cs.messages.items) |*m| s.freeMessage(m);
        cs.messages.deinit(s.gpa);
        cs.typing.deinit(s.gpa);
        cs.voice_members.deinit(s.gpa);
        freeChannelInfo(&cs.info);
        ev_alloc.free(cs.preview);
        s.gpa.destroy(cs);
        if (s.thread_members.fetchRemove(id)) |tm| {
            var list = tm.value;
            list.deinit(s.gpa);
        }
        // Foi embora junto com as threads dele.
        if (s.threads.fetchRemove(id)) |ti| {
            var idx = ti.value;
            for (idx.all.items) |tid| s.removeChannel(tid);
            idx.all.deinit(s.gpa);
            s.threads_rev +%= 1;
        }
        if (is_thread) {
            s.dropFromIndex(id, parent);
            // O cartão some da mensagem que abriu a thread.
            if (parent) |pid| if (s.channel(pid)) |pcs| for (pcs.messages.items) |*m| if (m.msg.thread == id) {
                m.msg.thread = 0;
                m.layout_w = -1;
                pcs.version +%= 1;
            };
            return;
        }
        var it = s.guild_channels.valueIterator();
        while (it.next()) |list| {
            if (std.mem.indexOfScalar(Id, list.items, id)) |i| _ = list.orderedRemove(i);
        }
    }

    /// O READY de verdade chegou com a tela mostrando o retrato do disco: sai o servidor
    /// de que saímos, o canal apagado (de um servidor que veio com canais: um que veio
    /// indisponível chega depois, no GUILD_CREATE) e a DM fechada. As amizades vêm de
    /// novo, uma a uma, logo depois do READY: a lista recomeça.
    fn dropStale(s: *Store, r: @import("event.zig").Ready) void {
        var guilds: std.AutoHashMapUnmanaged(Id, void) = .empty;
        defer guilds.deinit(s.gpa);
        var filled: std.AutoHashMapUnmanaged(Id, void) = .empty;
        defer filled.deinit(s.gpa);
        var chans: std.AutoHashMapUnmanaged(Id, void) = .empty;
        defer chans.deinit(s.gpa);
        for (r.guilds) |g| guilds.put(s.gpa, g.id, {}) catch return;
        filled.put(s.gpa, 0, {}) catch return;
        for (r.channels) |ch| {
            chans.put(s.gpa, ch.id, {}) catch return;
            filled.put(s.gpa, ch.guild, {}) catch return;
        }
        var gone: std.ArrayList(Id) = .empty;
        defer gone.deinit(s.gpa);
        for (s.guilds.items) |g| if (!guilds.contains(g.id)) gone.append(s.gpa, g.id) catch return;
        for (gone.items) |id| {
            s.removeGuild(id);
            _ = s.info_asked.remove(id);
            s.forgetFaces(id);
        }
        gone.clearRetainingCapacity();
        var it = s.channels.valueIterator();
        while (it.next()) |cs| if (filled.contains(cs.*.info.guild) and !chans.contains(cs.*.info.id)) gone.append(s.gpa, cs.*.info.id) catch return;
        // (Um canal leva as threads dele: a que já foi junto não está mais lá.)
        for (gone.items) |id| s.removeChannel(id);
        s.relationships.clearRetainingCapacity();
        s.friend_since.clearRetainingCapacity();
        s.clearFriendNicks();
    }

    fn clearFriendNicks(s: *Store) void {
        var it = s.friend_nicks.valueIterator();
        while (it.next()) |n| ev_alloc.free(n.*);
        s.friend_nicks.clearRetainingCapacity();
    }

    /// Troca (ou tira, `nick` null) o apelido de um amigo; o Store assume `nick`.
    fn setFriendNick(s: *Store, uid: Id, nick: ?[]const u8) !void {
        if (s.friend_nicks.fetchRemove(uid)) |kv| ev_alloc.free(kv.value);
        if (nick) |n| s.friend_nicks.put(s.gpa, uid, n) catch |e| {
            ev_alloc.free(n);
            return e;
        };
        s.bumpNick(0);
    }

    /// O apelido que demos a esse amigo (null = nenhum).
    pub fn friendNick(s: *const Store, uid: Id) ?[]const u8 {
        if (s.friend_nicks.count() == 0) return null;
        return s.friend_nicks.get(uid);
    }

    fn removeGuild(s: *Store, id: Id) void {
        if (s.guild_channels.fetchRemove(id)) |kv| {
            var list = kv.value;
            for (list.items) |ch| s.removeChannel(ch);
            list.deinit(s.gpa);
        }
        // Thread de um canal que não conhecemos (sem acesso) também vai embora.
        var orphans: std.ArrayList(Id) = .empty;
        defer orphans.deinit(s.gpa);
        var oit = s.channels.valueIterator();
        while (oit.next()) |cs| if (cs.*.info.guild == id and id != 0) orphans.append(s.gpa, cs.*.info.id) catch {};
        for (orphans.items) |ch| s.removeChannel(ch);
        for (s.guilds.items, 0..) |g, i| {
            if (g.id != id) continue;
            freeGuildInfo(g);
            _ = s.guilds.orderedRemove(i);
            if (s.member_lists.fetchRemove(id)) |kv| {
                var ml = kv.value;
                ml.items.deinit(s.gpa);
            }
            // Cargos e membros daquele servidor também saem.
            var gone: std.ArrayList(Id) = .empty;
            defer gone.deinit(s.gpa);
            var ri = s.roles.iterator();
            while (ri.next()) |e| if (e.value_ptr.guild == id) gone.append(s.gpa, e.key_ptr.*) catch {};
            for (gone.items) |rid| if (s.roles.fetchRemove(rid)) |kv| freeRole(kv.value);
            var keys: std.ArrayList([2]Id) = .empty;
            defer keys.deinit(s.gpa);
            var mi = s.members.keyIterator();
            while (mi.next()) |k| if (k.*[0] == id) keys.append(s.gpa, k.*) catch {};
            for (keys.items) |k| _ = s.members.remove(k);
            s.setEmojis(id, &.{});
            var no_stickers: [0]@import("stickers.zig").Sticker = .{};
            s.stickers.setGuild(id, &no_stickers);
            return;
        }
    }

    fn freeEmojis(list: []types.Emoji) void {
        for (list) |e| ev_alloc.free(e.name);
        if (list.len > 0) ev_alloc.free(list);
    }

    /// Troca os emojis de um servidor (assume a lista e os nomes).
    fn setEmojis(s: *Store, guild_id: Id, list: []types.Emoji) void {
        if (s.guild_emojis.fetchRemove(guild_id)) |kv| {
            for (kv.value) |e| _ = s.emoji_by_id.remove(e.id);
            freeEmojis(kv.value);
        }
        if (list.len == 0) return;
        s.guild_emojis.put(s.gpa, guild_id, list) catch return freeEmojis(list);
        for (list) |*e| {
            e.guild = guild_id;
            s.emoji_by_id.put(s.gpa, e.id, e.*) catch {};
        }
    }

    pub const EmojiUse = enum { ok, needs_nitro, unavailable };

    /// Dá para usar este emoji numa conversa de `guild_id` (0 = DM)? Sem Nitro
    /// só os do próprio servidor e nenhum animado; o Discord recusa o resto. A regra
    /// mora em core/artwork.zig, junto com a de mandar como imagem.
    pub fn emojiUse(s: *const Store, e: *const types.Emoji, guild_id: Id) EmojiUse {
        return switch (@import("artwork.zig").emoji(.{ .animated = e.animated, .available = e.available, .guild = e.guild, .here = guild_id, .premium = s.premium_type })) {
            .nativo => .ok,
            .indisponivel => .unavailable,
            else => .needs_nitro,
        };
    }

    pub fn user(s: *const Store, id: Id) ?*const types.User {
        return s.users.getPtr(id);
    }

    pub fn channel(s: *const Store, id: Id) ?*ChannelState {
        return s.channels.get(id);
    }

    pub fn guild(s: *const Store, id: Id) ?*types.Guild {
        // Cada linha da lista de canais pergunta pelo mesmo servidor: o último
        // achado responde sem varrer (só confere o ID, então nunca fica velho).
        const items = s.guilds.items;
        if (guild_hint < items.len and items[guild_hint].id == id) return &items[guild_hint];
        for (items, 0..) |*g, i| if (g.id == id) {
            guild_hint = i;
            return g;
        };
        return null;
    }

    /// Temos esse cargo no servidor? (Todos: os do cartão de membro são só os 6 maiores.)
    pub fn hasRole(s: *const Store, guild_id: Id, role: Id) bool {
        if (s.my_roles.get(guild_id)) |list| return std.mem.indexOfScalar(Id, list, role) != null;
        const mi = s.memberInfo(guild_id, s.me) orelse return false;
        return std.mem.indexOfScalar(Id, mi.roleSlice(), role) != null;
    }

    /// O servidor de uma conversa (0 = DM, grupo ou canal que não conhecemos).
    pub fn guildOfChannel(s: *const Store, channel_id: Id) Id {
        return if (s.channels.get(channel_id)) |cs| cs.info.guild else 0;
    }

    const Cargos = struct {
        s: *const Store,
        guild: Id,
        pub fn tem(c: Cargos, role: Id) bool {
            return c.guild != 0 and c.s.hasRole(c.guild, role);
        }
    };

    /// O que a mensagem chama, antes das supressões (core/mencao.zig).
    pub fn mentionFacts(s: *const Store, guild_id: Id, m: *const types.Message) mencao.Chamado {
        return mencao.chamado(m, s.me, s.demo, Cargos{ .s = s, .guild = guild_id });
    }

    /// A mensagem chama a gente, pela regra do Discord (core/mencao.zig):
    /// destaque, contador de menções, caixa de entrada e notificação.
    pub fn mentionsMe(s: *const Store, guild_id: Id, m: *const types.Message) bool {
        const sup: mencao.Supressao = if (guild_id != 0) s.suppress.get(guild_id) orelse .{} else .{};
        return mencao.destaca(s.mentionFacts(guild_id, m), sup);
    }

    /// `mentionsMe` guardado na mensagem: só olha de novo quando o texto, os
    /// nossos cargos ou as supressões mudam.
    pub fn mentionsMeCached(s: *const Store, guild_id: Id, m: *StoredMessage) bool {
        const key = (s.me_rev *% 2654435761 ^ @as(u32, @truncate(@intFromPtr(m.msg.content.ptr) ^ m.msg.content.len))) | 1;
        if (m.mm_key == key) return m.mm;
        m.mm_key = key;
        m.mm = s.mentionsMe(guild_id, &m.msg);
        return m.mm;
    }

    /// As supressões de um servidor mudaram (configurações da conta).
    pub fn setSuppress(s: *Store, guild_id: Id, sup: mencao.Supressao) void {
        const old: mencao.Supressao = s.suppress.get(guild_id) orelse .{};
        if (old.everyone == sup.everyone and old.roles == sup.roles) return;
        if (!sup.everyone and !sup.roles) {
            _ = s.suppress.remove(guild_id);
        } else s.suppress.put(s.gpa, guild_id, sup) catch return;
        s.me_rev +%= 1;
        s.rev +%= 1;
    }

    /// Pedir agora o começo das calls de `guild` (op 43)? Uma vez por servidor e
    /// sessão: true marca como pedido e quem chama manda. Servidor sem canal de voz
    /// nunca pede (e não procura de novo a cada quadro).
    pub fn askChannelInfo(s: *Store, gid: Id) bool {
        if (gid == 0 or s.info_asked.contains(gid)) return false;
        const has_voice = for (s.channelsOf(gid)) |id| {
            if (s.channel(id)) |cs| if (cs.info.kind == .voice) break true;
        } else false;
        s.info_asked.put(s.gpa, gid, !has_voice) catch return false;
        return has_voice;
    }

    pub fn channelsOf(s: *const Store, guild_id: Id) []const Id {
        return if (s.guild_channels.get(guild_id)) |l| l.items else &.{};
    }

    /// Os canais de um servidor de novo na ordem do Discord (core/canais_ordem.zig): um
    /// canal novo, outra posição ou outra categoria (CHANNEL_UPDATE, arrastar na lista).
    pub fn sortGuildChannels(s: *Store, guild_id: Id) void {
        if (guild_id == 0) return;
        const list = s.guild_channels.getPtr(guild_id) orelse return;
        const tmp = s.gpa.alloc(canais_ordem.Canal, list.items.len) catch return;
        defer s.gpa.free(tmp);
        var n: usize = 0;
        for (list.items) |id| if (s.channel(id)) |cs| {
            tmp[n] = .{ .id = id, .parent = cs.info.parent orelse 0, .kind = cs.info.kind, .pos = cs.info.position };
            n += 1;
        };
        canais_ordem.ordenar(s.gpa, tmp[0..n]) catch return;
        for (tmp[0..n], 0..) |ch, i| list.items[i] = ch.id;
        list.shrinkRetainingCapacity(n);
        s.rev +%= 1;
    }

    /// Todas as threads conhecidas de um canal, sem ordem garantida.
    pub fn threadsOf(s: *const Store, parent: Id) []const Id {
        return if (s.threads.getPtr(parent)) |ti| ti.all.items else &.{};
    }

    /// O índice de um canal pai, pronto para a lista de canais: a mais recente
    /// primeiro e o recorte refeito se algo mudou. Sem mudança, não custa nada.
    pub fn threadIndex(s: *Store, parent: Id) ?*ThreadIndex {
        const ti = s.threads.getPtr(parent) orelse return null;
        if (ti.dirty) s.refreshIndex(parent, ti);
        return ti;
    }

    /// Mais recente primeiro: a última mensagem, ou o ID (a criação) sem nenhuma.
    pub fn threadActivity(info: *const types.Channel) Id {
        return @max(info.id, if (info.thread) |t| t.last_message else 0);
    }

    fn refreshIndex(s: *Store, parent: Id, ti: *ThreadIndex) void {
        ti.dirty = false;
        const Sort = struct {
            s: *const Store,
            fn key(c: @This(), id: Id) Id {
                return if (c.s.channel(id)) |cs| threadActivity(&cs.info) else 0;
            }
            fn lt(c: @This(), a: Id, b: Id) bool {
                return c.key(a) > c.key(b);
            }
        };
        @import("sort.zig").stable(Id, ti.all.items, Sort{ .s = s }, Sort.lt);
        // Num fórum, cada post seria uma linha: só as nossas e as não lidas.
        const forum = if (s.channel(parent)) |p| p.info.kind == .forum else false;
        ti.n_shown = 0;
        ti.more = 0;
        ti.unread = false;
        for (ti.all.items) |id| {
            const cs = s.channel(id) orelse continue;
            const t = cs.info.thread orelse continue;
            if (t.archived) continue;
            if (forum and !t.joined and !cs.info.unread) continue;
            if (ti.n_shown == ti.shown.len) {
                if (!forum) ti.more += 1;
                continue;
            }
            ti.shown[ti.n_shown] = id;
            ti.n_shown += 1;
            ti.unread = ti.unread or cs.info.unread;
        }
    }

    /// Quem está na thread (vazio = não sabemos: a lista do pai vale).
    pub fn threadMembers(s: *const Store, thread: Id) []const Id {
        return if (s.thread_members.getPtr(thread)) |l| l.items else &.{};
    }

    /// Aplica um evento vindo da rede. O Store assume as alocações do evento.
    pub fn apply(s: *Store, ev: Event, now_ms: i64) !void {
        // O que chega o tempo todo e não aparece na caixa de entrada não conta.
        switch (ev) {
            .typing_start, .presence_update, .member_face, .voice_state, .voice_member_flags, .voice_peer, .voice_speaking, .voice_ping, .voice_audio, .voice_status, .call, .channel_info, .voice_start, .latency, .status, .net_fail, .notice, .member_list, .profile, .relationship, .note, .app_icon, .profile_effect, .colecionaveis, .pins, .pins_changed, .invite, .read, .thread_members, .thread_joined, .thread_open, .threads_page, .conta, .seguranca, .member_search, .servidor, .voz_eventos, .transmissao, .ban_live, .acao_conta, .extras => {},
            else => s.rev +%= 1,
        }
        if (ev == .presence_update or ev == .relationship or ev == .ready) s.people_rev +%= 1;
        switch (ev) {
            // Quem cuida é a busca (ver App.afterEvent).
            .search_results, .invite_joined, .invite_created, .conta, .seguranca, .bans, .ban_live => {},
            .reply_ref => |r| s.putReplyRef(r),
            // Quem cuida é a janelinha do captcha (app_verificacao.zig, pelo App.afterEvent).
            .captcha => {},
            // O 40002 de uma resposta não apaga o pedido do READY (que diz qual é).
            .acao_conta => |a| if (a != .verificar or s.acao_conta == .nenhuma) {
                s.acao_conta = a;
            },
            // Quem cuida é ui/servidor.zig (App.drainEvents); aqui só chega o que sobrou.
            .servidor => |x| @import("servidor.zig").freeEvent(ev_alloc, x),
            // Quem cuida é o autocompletar (ui/autocomplete.zig): os membros já vieram antes.
            .member_search => {},
            // Quem cuida é o seletor de emoji (ui/emoji_fav.zig, pelo App.drainEvents); aqui
            // só chega o que sobrou.
            .emoji_favs => |l| @import("emoji_favoritos.zig").freeLista(ev_alloc, l),
            .denuncia => |x| @import("denuncia.zig").freeEvent(ev_alloc, x),
            // Quem cuida é app_extras.zig (App.drainEvents); aqui só chega o que sobrou.
            .extras => |x| @import("extras.zig").freeEvent(ev_alloc, x),
            // O castigo aparece na hora (a lista de membros confirma depois).
            .moderated => |m| if (m.ok and (m.acao == .timeout or m.acao == .untimeout))
                s.setTimeout(m.guild, m.user, if (m.acao == .timeout) m.ate_s else 0),
            // O resto é da janela das regras e das boas-vindas (ver App.afterEvent).
            .entrada => |e| if (e == .pending) {
                if (e.pending.pending) try s.pending_guilds.put(s.gpa, e.pending.guild, {}) else _ = s.pending_guilds.remove(e.pending.guild);
            },
            // Quem cuida é ui/interact.zig; aqui só chega o que sobrou da conexão que acabou.
            .interaction => |x| @import("interaction.zig").freeEvent(x),
            .ready => |r| {
                // O READY de verdade em cima do retrato do disco: some o que deixou de
                // existir enquanto o app estava fechado.
                if (!r.cached and s.from_cache) s.dropStale(r);
                s.me = r.me;
                s.me_rev +%= 1;
                if (r.username) |x| {
                    if (s.me_username) |old| ev_alloc.free(old);
                    s.me_username = x;
                }
                if (r.email) |x| {
                    if (s.me_email) |old| ev_alloc.free(old);
                    s.me_email = x;
                }
                s.premium_type = r.premium_type;
                // Palcos, status, sons e eventos: os da sessão nova vêm logo atrás do READY.
                s.ve.limpar(s.gpa);
                for (r.users) |u| try s.mergeUser(u);
                for (r.guilds) |g| try s.mergeGuild(g);
                for (r.channels) |ch| try s.mergeChannel(ch);
                // As DMs na ordem do READY (o gateway já pôs a mais recente em
                // cima). Numa reconexão, o que chegou enquanto estava fora conta.
                if (s.guild_channels.getPtr(0)) |dms| dm_order.adopt(s.gpa, dms.items, r.channels) catch {};
                // READY é o retrato atual da conta: refaz os estados de voz
                // em vez de empilhar em cima do que sobrou da sessão anterior.
                var vit = s.channels.valueIterator();
                while (vit.next()) |cs| {
                    cs.*.voice_members.clearRetainingCapacity();
                    cs.*.voice_start_s = 0;
                }
                s.voice_flags.clearRetainingCapacity();
                // A call volta com outra conexão de voz, que conta de novo quem está nela.
                s.voz_conexao.clearRetainingCapacity();
                // O começo das calls também: cada servidor pede de novo ao aparecer.
                s.info_asked.clearRetainingCapacity();
                for (r.voice) |pair| {
                    if (s.channel(pair[0])) |cs| {
                        if (std.mem.indexOfScalar(Id, cs.voice_members.items, pair[1]) == null) {
                            try cs.voice_members.append(s.gpa, pair[1]);
                        }
                    }
                }
                ev_alloc.free(r.users);
                ev_alloc.free(r.guilds);
                ev_alloc.free(r.channels);
                ev_alloc.free(r.voice);
                s.from_cache = r.cached;
                s.ready = !r.cached;
            },
            .message_create => |m| {
                if (m.nonce != 0 and m.author == s.me) s.outbox.remove(s.gpa, m.nonce);
                try s.addMessage(m, now_ms);
                budget_tick +%= 1;
                if (budget_tick % 100 == 0) s.enforceBudget(now_ms);
            },
            .history => |h| {
                defer ev_alloc.free(h.messages);
                const cs = s.channel(h.channel) orelse {
                    for (h.messages) |m| freeRaw(m);
                    return;
                };
                // Vazia e com `more` é falha (sem rede, 5xx...): uma página de
                // verdade sem nada diz `more = false`. Nada do que está na tela
                // (nem o cache do disco) se perde por causa disso.
                if (h.messages.len == 0 and h.more) {
                    if (h.around) {
                        cs.around = .failed;
                    } else if (h.newer) {
                        cs.newer = .idle;
                        cs.newer_retry_ms = now_ms + 5000;
                    } else if (h.older) {
                        cs.older = .idle;
                        cs.older_retry_ms = now_ms + 5000;
                    } else if (cs.detached) {
                        // Pediu para voltar ao presente e não veio: fica onde está.
                        cs.newer = .idle;
                        cs.newer_retry_ms = now_ms + 5000;
                    } else if (!cs.cached and cs.history != .loaded) {
                        cs.history = .failed;
                        cs.version +%= 1;
                    }
                    return;
                }
                if (h.around) return s.applyAround(cs, h.messages, now_ms);
                if (h.newer) return s.applyNewer(cs, h.messages, h.more, now_ms);
                // Página nova por cima do cache do disco: troca o cache pelo
                // que veio, mas fica com as do cache mais antigas que a página
                // quando as duas se encostam (a conversa não pula).
                var keep_before: Id = 0;
                const replacing = !h.older and cs.cached;
                if (replacing) {
                    cs.cached = false;
                    cs.older = .idle;
                    var newest_cached: Id = 0;
                    for (cs.messages.items) |m| if (m.from_cache) {
                        newest_cached = @max(newest_cached, m.msg.id);
                    };
                    if (h.messages.len > 0 and newest_cached >= h.messages[0].id) keep_before = h.messages[0].id;
                }
                const newest_page: Id = if (h.messages.len > 0) h.messages[h.messages.len - 1].id else 0;
                cs.info.last_message = @max(cs.info.last_message, newest_page);
                // Última página: voltou ao presente.
                if (!h.older) {
                    cs.detached = false;
                    cs.newer = .idle;
                }
                // O histórico vem antes do que já temos.
                var fresh: std.ArrayList(StoredMessage) = .empty;
                try fresh.ensureTotalCapacity(s.gpa, h.messages.len + cs.messages.items.len);
                if (replacing) for (cs.messages.items) |m| if (m.from_cache and m.msg.id < keep_before) fresh.appendAssumeCapacity(m);
                for (h.messages) |m| fresh.appendAssumeCapacity(try s.stored(m));
                for (cs.messages.items) |*m| {
                    if (replacing and m.from_cache) {
                        if (m.msg.id >= keep_before) s.freeMessage(m);
                        continue;
                    }
                    // Chegou ao vivo enquanto a página carregava e veio nela também.
                    if (!h.older and m.msg.id != 0 and m.msg.id <= newest_page) {
                        s.freeMessage(m);
                        continue;
                    }
                    fresh.appendAssumeCapacity(m.*);
                }
                cs.messages.deinit(s.gpa);
                cs.messages = fresh;
                cs.history = .loaded;
                cs.seen_ms = now_ms;
                defer s.enforceBudget(now_ms);
                if (h.older) {
                    cs.older = if (h.more and h.messages.len > 0) .idle else .done;
                } else {
                    if (!h.more) cs.older = .done;
                    s.trim(cs);
                }
                cs.version +%= 1;
            },
            .typing_start => |t| {
                const cs = s.channel(t.channel) orelse return;
                for (cs.typing.items) |*ty| if (ty.user == t.user) {
                    ty.until_ms = now_ms + 8000;
                    return;
                };
                try cs.typing.append(s.gpa, .{ .user = t.user, .until_ms = now_ms + 8000 });
            },
            .presence_update => |p| {
                if (s.users.getPtr(p.user)) |u| {
                    u.status = p.status;
                    // De onde está conectado (core/plataformas.zig); offline não tem nenhum.
                    if (p.platforms) |pl| u.platforms = pl;
                    if (p.status == .offline) u.platforms = 0;
                    if (p.activity) |a| {
                        if (u.activity) |old| ev_alloc.free(old);
                        u.activity = if (a.len == 0) null else a;
                    }
                } else if (p.activity) |a| {
                    // Usuário desconhecido: o texto veio alocado, não vaza.
                    if (a.len > 0) ev_alloc.free(@constCast(a));
                }
                if (p.activities) |list| {
                    if (list.len == 0 or s.users.get(p.user) == null) {
                        if (s.activities.fetchRemove(p.user)) |kv| freeActivities(kv.value);
                        freeActivities(list);
                    } else {
                        const gop = try s.activities.getOrPut(s.gpa, p.user);
                        if (gop.found_existing) freeActivities(gop.value_ptr.*);
                        gop.value_ptr.* = list;
                    }
                }
            },
            .voice_state => |v| {
                // O gateway mandou o estado de voz dessa pessoa: vale ele, não o que a
                // conexão de voz disse (o lugar na lista fica, as flags passam a valer). O
                // de uma call de outro servidor (um bot em duas calls) não mexe na nossa.
                if (s.voz_conexao.get(v.user)) |vc| if (v.guild == 0 or s.guildOfChannel(vc.canal) == v.guild) {
                    _ = s.voz_conexao.remove(v.user);
                };
                // Saímos da call ou mudamos de canal: quem só a conexão de voz conhecia
                // era da call de antes.
                if (v.user == s.me and s.me != 0 and s.voz_conexao.count() > 0) {
                    const antes = s.voiceChannelOf(s.me, 0);
                    if (antes == 0 or v.channel == null or v.channel.? != antes) s.esqueceConexao();
                }
                var it = s.channels.valueIterator();
                var stayed = false;
                while (it.next()) |cs| {
                    // Cada servidor tem a sua call: um bot pode estar numa de cada.
                    if (v.guild != 0 and cs.*.info.guild != v.guild) continue;
                    const list = &cs.*.voice_members;
                    for (list.items, 0..) |id, i| if (id == v.user) {
                        // Só mudou mudo/surdo: continua no mesmo lugar da lista.
                        if (v.channel == cs.*.info.id) {
                            stayed = true;
                        } else _ = list.orderedRemove(i);
                        break;
                    };
                }
                if (!stayed) if (v.channel) |id| if (s.channel(id)) |cs| try cs.voice_members.append(s.gpa, v.user);
                if (v.channel == null) {
                    _ = s.speaking.remove(v.user);
                    _ = s.voice_flags.remove(v.user);
                } else try s.voice_flags.put(s.gpa, v.user, v.flags);
            },
            .voice_member_flags => |v| try s.voice_flags.put(s.gpa, v.user, v.flags),
            .voice_peer => |p| try s.voicePeer(p.channel, p.user, p.present),
            .voice_ping, .voice_audio => {},
            // A call da DM acabou: ninguém mais está nela (por garantia, se
            // algum VOICE_STATE_UPDATE de saída se perdeu).
            .call => |cl| if (cl.ended) if (s.channel(cl.channel)) |cs| {
                cs.voice_members.clearRetainingCapacity();
                s.esqueceConexaoEm(cl.channel);
            },
            .channel_info => |ci| {
                defer ev_alloc.free(ci.starts);
                s.info_asked.put(s.gpa, ci.guild, true) catch {};
                // A resposta é o retrato do servidor: o canal que não veio não tem call.
                for (s.channelsOf(ci.guild)) |id| if (s.channel(id)) |cs| {
                    cs.voice_start_s = 0;
                };
                for (ci.starts) |vs| if (s.channel(vs.channel)) |cs| if (cs.info.guild == ci.guild and cs.info.kind == .voice) {
                    cs.voice_start_s = vs.start_s;
                };
            },
            .voice_start => |vs| if (s.channel(vs.channel)) |cs| if (cs.info.kind == .voice) {
                cs.voice_start_s = vs.start_s;
            },
            .voice_speaking => |v| {
                if (v.speaking) {
                    try s.speaking.put(s.gpa, v.user, now_ms + 4000);
                } else _ = s.speaking.remove(v.user);
            },
            .voice_status => |v| {
                if (v.status == .disconnected) {
                    s.speaking.clearRetainingCapacity();
                    // A conexão de voz acabou: o que só ela sabia não vale mais.
                    s.esqueceConexao();
                }
            },
            .latency => |l| s.latency_ms = l,
            .status => |st| {
                s.connection = st;
                // Voltou depois de uma queda (RESUMED): o RESUME repete o que o Discord
                // mandou enquanto estava fora, mas um op 43 escrito bem na hora da
                // queda pode não ter chegado. O que não teve resposta é pedido de novo.
                if (st == .ready) {
                    var it = s.info_asked.iterator();
                    var stale: [16]Id = undefined;
                    var n: usize = 0;
                    while (it.next()) |e| if (!e.value_ptr.* and n < stale.len) {
                        stale[n] = e.key_ptr.*;
                        n += 1;
                    };
                    for (stale[0..n]) |g| _ = s.info_asked.remove(g);
                }
            },
            .net_fail => {},
            // O andamento dos arquivos fica com a interface (core/subida.zig); a cópia do
            // envio cancelado sai pelo app (que também apaga a imagem colada).
            .upload_progress, .send_canceled => {},
            // O POST aceito: a cópia pendente espera o MESSAGE_CREATE (as agendadas
            // confirmam por aqui, app_agendadas.zig).
            .message_posted => {},
            // As salvas da conta ficam com o app (app_salvas.zig), que solta os textos.
            .salvas => {},
            .notice => |n| ev_alloc.free(n),
            .send_failed => |f| if (s.pendingByNonce(f.channel, f.nonce)) |m| {
                m.failed = true;
                m.layout_w = -1;
                s.rev +%= 1;
            },
            .reaction_set => |rs| {
                const cs = s.channel(rs.channel) orelse return;
                const m = s.find(cs, rs.id) orelse return;
                for (m.reactionsMut()) |*r| if (r.same(&rs.reaction)) {
                    r.* = rs.reaction;
                    m.layout_w = -1;
                    return;
                };
                if (s.addReaction(m, rs.reaction)) m.layout_w = -1;
            },
            .user_upsert => |u| {
                if (s.users.getPtr(u.id)) |old| {
                    ev_alloc.free(u.name);
                    if (u.activity) |a| ev_alloc.free(a);
                    takeOpt(&old.username, u.username);
                    takeAvatar(old, u.avatar);
                    takeDeco(old, u.decoration);
                    takeEnfeites(old, u.enfeites);
                    takeBot(old, u);
                    return;
                }
                try s.users.put(s.gpa, u.id, fresco(u));
            },
            .user_update => |u| try s.putUser(u),
            .guild_create => |gc| {
                defer {
                    ev_alloc.free(gc.channels);
                    ev_alloc.free(gc.voice);
                }
                try s.mergeGuild(gc.guild);
                for (gc.channels) |ch| try s.mergeChannel(ch);
                // O servidor que volta pode ter mudado a ordem enquanto estava fora.
                s.sortGuildChannels(gc.guild.id);
                for (gc.channels) |ch| {
                    if (s.channel(ch.id)) |cs| cs.voice_members.clearRetainingCapacity();
                }
                // Servidor que voltou (ou em que acabamos de entrar): o começo das
                // calls é pedido de novo quando ele aparecer.
                _ = s.info_asked.remove(gc.guild.id);
                for (gc.voice) |pair| {
                    if (s.channel(pair[0])) |cs| {
                        if (std.mem.indexOfScalar(Id, cs.voice_members.items, pair[1]) == null) {
                            try cs.voice_members.append(s.gpa, pair[1]);
                        }
                    }
                }
                // Quem só a conexão de voz conhecia continua na nossa call (o retrato do
                // servidor não traz essa gente); quem veio nele passa a ser do gateway.
                if (gc.channels.len > 0) try s.refazConexao(gc.guild.id, gc.channels);
            },
            .guild_delete => |id| {
                for (s.channelsOf(id)) |ch| s.esqueceConexaoEm(ch);
                s.removeGuild(id);
                _ = s.info_asked.remove(id);
                s.forgetFaces(id);
            },
            .channel_upsert => |ch| {
                const before: ?Id = if (s.channel(ch.id)) |cs| dm_order.activity(&cs.info) else null;
                // Canal de servidor novo, ou com outra posição ou categoria: a lista se reordena.
                const reorder = ch.guild != 0 and ch.thread == null and if (s.channel(ch.id)) |cs|
                    cs.info.position != ch.position or !std.meta.eql(cs.info.parent, ch.parent) or cs.info.kind != ch.kind
                else
                    true;
                try s.mergeChannel(ch);
                if (reorder) s.sortGuildChannels(ch.guild);
                // DM nova (alguém começou a conversa, ou uma fechada voltou) ou
                // com mensagem mais nova: sobe. Renomear um grupo não mexe.
                if (s.channel(ch.id)) |cs| if (dm_order.isDm(&cs.info) and (before == null or dm_order.activity(&cs.info) > before.?)) s.raiseDm(ch.id);
            },
            .dm_message => |dm| try s.noteDmMessage(dm.channel, dm.author, dm.group),
            .channel_delete => |id| {
                s.esqueceConexaoEm(id);
                s.removeChannel(id);
            },
            .recipient => |r| try s.recipientChange(r.channel, r.user, r.add),
            .read => |r| s.applyAck(r.channel, r.message, r.manual),
            .read_states => |rs| {
                defer ev_alloc.free(rs.entries);
                s.read_index.clearRetainingCapacity();
                for (rs.entries) |e| try s.read_index.put(s.gpa, e.channel, e);
            },
            .gifs => |g| {
                const list = if (g.favorites) &s.gif_favorites else &s.gif_results;
                // A pessoa continuou digitando: esta resposta já é velha.
                if (g.req != list.req) return freeGifs(g.items);
                freeGifs(list.items);
                list.items = g.items;
                list.state = if (g.ok) .ready else .failed;
            },
            .pins => |p| {
                defer ev_alloc.free(p.messages);
                if (s.channel(p.channel) == null) {
                    for (p.messages) |m| freeRaw(m);
                    return;
                }
                const gop = try s.pins.getOrPut(s.gpa, p.channel);
                if (!gop.found_existing) gop.value_ptr.* = .{};
                const pl = gop.value_ptr;
                if (!p.ok) {
                    if (p.older) pl.more_state = .failed else pl.state = .failed;
                    return;
                }
                // A página seguinte só vale em cima da lista de onde saiu.
                if (p.older and (pl.state != .loaded or pl.more_state != .loading)) {
                    for (p.messages) |m| freeRaw(m);
                    return;
                }
                if (!p.older) {
                    for (pl.items.items) |*m| s.freeMessage(m);
                    pl.items.clearRetainingCapacity();
                }
                pl.more = p.more;
                pl.cursor = p.cursor;
                pl.more_state = .none;
                for (p.messages, 0..) |m, i| {
                    // Alguém fixou entre uma página e outra: a mesma não entra duas vezes.
                    const dup = p.older and for (pl.items.items) |*x| {
                        if (x.msg.id == m.id) break true;
                    } else false;
                    if (dup) {
                        freeRaw(m);
                        continue;
                    }
                    const sm = s.stored(m) catch |err| {
                        for (p.messages[i..]) |rest| freeRaw(rest);
                        return err;
                    };
                    try pl.items.append(s.gpa, sm);
                }
                pl.state = .loaded;
            },
            .poll => |pe| {
                try s.polls.put(s.gpa, pe.id, pe.poll);
                s.pollChanged(pe.channel, pe.id);
            },
            .poll_vote => |v| {
                const p = s.polls.get(v.id) orelse return;
                p.vote(v.answer, v.add, v.user == s.me);
                s.pollChanged(v.channel, v.id);
            },
            .people_page => |pg| {
                defer if (pg.users.len > 0) ev_alloc.free(pg.users);
                if (pg.req != s.people.req) return;
                if (!pg.ok) {
                    s.people.state = .failed;
                    return;
                }
                try s.people.users.appendSlice(s.gpa, pg.users);
                s.people.more = pg.users.len >= people_page;
                s.people.state = .loaded;
            },
            .pins_changed => |id| if (s.pins.getPtr(id)) |pl| {
                if (pl.state != .loading) pl.state = .none;
            },
            .invite => |inv| s.putInvite(inv.code.slice(), inv.invite),
            .reaction_clear => |rc| {
                const cs = s.channel(rc.channel) orelse return;
                const m = s.find(cs, rc.id) orelse return;
                if (rc.emoji) |e| {
                    for (m.reactionsMut(), 0..) |*r, i| {
                        if (!r.same(&e)) continue;
                        m.removeReaction(i);
                        break;
                    }
                } else {
                    m.n_reactions = 0;
                }
                m.layout_w = -1;
                cs.version +%= 1;
            },
            .message_update => |up| {
                const found = if (s.channel(up.channel)) |cs| if (s.find(cs, up.id)) |m| .{ cs, m } else null else null;
                const cs, const m = found orelse {
                    if (up.pinned != null) if (s.pins.getPtr(up.channel)) |pl| {
                        if (pl.state == .loaded) pl.state = .none;
                    };
                    if (up.content) |t| ev_alloc.free(t);
                    if (up.raw) |t| ev_alloc.free(t);
                    if (up.embeds) |e| types.freeEmbeds(ev_alloc, e);
                    if (up.attachments) |a| types.freeAttachments(ev_alloc, a);
                    if (up.mentions) |mn| if (mn.roles.len > 0) ev_alloc.free(mn.roles);
                    return;
                };
                if (up.pinned) |p| m.msg.pinned = p;
                if (up.flags) |f| m.msg.flags = f;
                // A hora da edição (a dica do "(editado)"), quando o Discord manda.
                if (up.edited_at) |t| {
                    m.msg.edited_at = t;
                    m.msg.edited = true;
                }
                // Editada: quem ela chama pode ter mudado.
                if (up.mentions) |mn| {
                    if (m.msg.mention_roles.len > 0) ev_alloc.free(m.msg.mention_roles);
                    m.msg.mentions_me = mn.me;
                    m.msg.mention_everyone = mn.everyone;
                    m.msg.mention_roles = mn.roles;
                    m.mm_key = 0;
                }
                if (up.content) |t| {
                    const spans = markdown.parseRaw(s.gpa, t, up.raw orelse "") catch {
                        ev_alloc.free(t);
                        if (up.raw) |x| ev_alloc.free(x);
                        return;
                    };
                    // Registro: guarda o texto de antes da primeira edição.
                    const same = std.mem.eql(u8, t, m.msg.content);
                    if (s.keep_edits and !same and m.msg.id != 0) s.guardarEdicao(m, m.msg.content);
                    if (s.keep_log and !up.local and !same and m.original == null) {
                        m.original = m.msg.content;
                    } else ev_alloc.free(m.msg.content);
                    s.gpa.free(m.spans);
                    m.msg.content = t;
                    ev_alloc.free(m.msg.raw);
                    m.msg.raw = up.raw orelse "";
                    // Fixar também manda o texto, igual: isso não é edição. Sem a hora do
                    // Discord (a nossa edição, antes da resposta), vale a de agora.
                    if (!same) {
                        m.msg.edited = true;
                        if (up.edited_at == null and now_ms > 0) m.msg.edited_at = @intCast(@min(@divTrunc(now_ms, 1000), std.math.maxInt(u32)));
                    }
                    m.spans = spans;
                }
                if (up.embeds) |e| {
                    types.freeEmbeds(ev_alloc, m.msg.embeds);
                    s.freeEmbedSpans(m.embed_spans);
                    m.msg.embeds = e;
                    m.embed_spans = s.parseEmbeds(e) catch &.{};
                }
                if (up.attachments) |a| merge: {
                    // Só imagens de embed (a atualização não trouxe os anexos):
                    // fica com os anexos de verdade que já tinha.
                    const only_embeds = !up.atts_full and for (a) |x| {
                        if (!x.embed) break false;
                    } else true;
                    if (only_embeds) {
                        var keep: usize = 0;
                        for (m.msg.attachments) |x| if (!x.embed) {
                            keep += 1;
                        };
                        const merged = ev_alloc.alloc(types.Attachment, keep + a.len) catch break :merge;
                        var k: usize = 0;
                        for (m.msg.attachments) |x| {
                            if (x.embed) {
                                types.freeAttachment(ev_alloc, x);
                                continue;
                            }
                            merged[k] = x;
                            k += 1;
                        }
                        @memcpy(merged[k..], a);
                        if (m.msg.attachments.len > 0) ev_alloc.free(m.msg.attachments);
                        if (a.len > 0) ev_alloc.free(a);
                        m.msg.attachments = merged;
                    } else {
                        types.freeAttachments(ev_alloc, m.msg.attachments);
                        m.msg.attachments = a;
                    }
                }
                _ = s.mentionsMeCached(cs.info.guild, m);
                m.layout_w = -1;
                cs.version +%= 1;
            },
            .message_delete => |del| {
                s.polls.remove(s.gpa, del.id);
                const cs = s.channel(del.channel) orelse return;
                for (cs.messages.items, 0..) |*m, i| if (m.msg.id == del.id) {
                    // Registro: apagada por alguém, continua na tela marcada.
                    if (s.keep_log and !del.local and m.msg.author != s.me) {
                        m.deleted = true;
                        m.layout_w = -1;
                        cs.version +%= 1;
                        return;
                    }
                    s.freeMessage(m);
                    _ = cs.messages.orderedRemove(i);
                    cs.version +%= 1;
                    if (cs.info.thread) |*t| {
                        t.message_count -|= 1;
                        s.touchThreads(cs.info.parent);
                    }
                    return;
                };
            },
            .reaction => |r| {
                const cs = s.channel(r.channel) orelse return;
                const m = s.find(cs, r.id) orelse return;
                s.react(m, r.emoji, r.user == s.me, r.add);
            },
            .guild_emojis => |ge| s.setEmojis(ge.guild, ge.emojis),
            .guild_stickers => |gs| s.stickers.setGuild(gs.guild, gs.stickers),
            .sticker_packs => |sp| s.stickers.setPacks(sp.packs, sp.ok),
            .urls_refreshed => |pairs| @import("media_refresh.zig").global.deliver(pairs),
            .premium => |p| s.premium_type = p,
            .roles => |rs| {
                defer ev_alloc.free(rs.roles);
                for (rs.roles) |r| {
                    // Um cargo em degradê: os nomes passam a procurar o degradê (ui/widgets.zig).
                    if (r.color2 != null) s.algum_degrade = true;
                    const gop = try s.roles.getOrPut(s.gpa, r.id);
                    if (gop.found_existing) freeRole(gop.value_ptr.*);
                    gop.value_ptr.* = r;
                }
            },
            .member_list => |ml| {
                defer {
                    for (ml.ops) |op| if (op.items.len > 0) ev_alloc.free(op.items);
                    ev_alloc.free(ml.ops);
                    if (ml.counts.len > 0) ev_alloc.free(ml.counts);
                }
                try s.applyMemberList(ml.guild, ml.list_id, ml.online, ml.total, ml.ops);
                // Quantos em cada grupo (os cabeçalhos "CARGO — N").
                if (s.member_lists.getPtr(ml.guild)) |list| for (list.items.items) |*it| if (it.* == .group) {
                    for (ml.counts) |gc| if (gc[0] == it.group.id) {
                        it.group.count = @intCast(@min(gc[1], std.math.maxInt(u32)));
                    };
                };
            },
            .member_info => |mi| try s.putMember(mi.guild, mi.user, mi.info),
            .member_face => |mf| try s.putFace(mf.guild, mf.user, mf.face, mf.keep_nick, mf.keep_avatar),
            .my_roles => |mr| {
                const gop = try s.my_roles.getOrPut(s.gpa, mr.guild);
                if (gop.found_existing) ev_alloc.free(gop.value_ptr.*);
                gop.value_ptr.* = mr.roles;
                // Menção a um cargo nosso pode ter mudado.
                s.me_rev +%= 1;
                s.rev +%= 1;
            },
            .role_delete => |rid| if (s.roles.fetchRemove(rid)) |kv| freeRole(kv.value),
            .member_remove => |mr| {
                if (mr.user == s.me) s.me_rev +%= 1;
                _ = s.members.remove(.{ mr.guild, mr.user });
                try s.putFace(mr.guild, mr.user, .{}, false, false);
            },
            .guild_folders => |list| {
                freeFolders(s.folders_server);
                s.folders_server = list;
                s.refreshFolders();
            },
            .folders_saved => |fs| {
                // As mudanças até `seq` já foram (gravadas ou não): saem da fila.
                var k: usize = 0;
                while (k < s.folder_ops.items.len and s.folder_ops.items[k].seq <= fs.seq) k += 1;
                s.folder_ops.replaceRangeAssumeCapacity(0, k, &.{});
                if (fs.folders) |list| {
                    freeFolders(s.folders_server);
                    s.folders_server = list;
                }
                s.refreshFolders();
            },
            .profile => |pr| {
                // Teto de perfis guardados: passando, esquece todos (são
                // buscados de novo ao abrir o cartão).
                if (s.profiles.count() >= 256) {
                    var pit = s.profiles.valueIterator();
                    while (pit.next()) |old| freeProfile(old.*);
                    s.profiles.clearRetainingCapacity();
                    s.profiles_gen +%= 1;
                    var bit = s.bios.valueIterator();
                    while (bit.next()) |b| s.gpa.free(b.*);
                    s.bios.clearRetainingCapacity();
                    var gbit = s.guild_bios.valueIterator();
                    while (gbit.next()) |b| s.gpa.free(b.*);
                    s.guild_bios.clearRetainingCapacity();
                }
                // Um perfil por pessoa e servidor do pedido (0 = o global): o cartão em
                // dois servidores e Minha conta não pedem um por cima do outro.
                const key: [2]Id = .{ pr.user, pr.profile.guild };
                const gop = try s.profiles.getOrPut(s.gpa, key);
                if (gop.found_existing) freeProfile(gop.value_ptr.*);
                gop.value_ptr.* = pr.profile;
                const spans = try markdown.parse(s.gpa, pr.profile.bio);
                const bg = try s.bios.getOrPut(s.gpa, key);
                if (bg.found_existing) s.gpa.free(bg.value_ptr.*);
                bg.value_ptr.* = spans;
                if (s.guild_bios.fetchRemove(key)) |kv| s.gpa.free(kv.value);
                if (pr.profile.guild_bio.len > 0) try s.guild_bios.put(s.gpa, key, try markdown.parse(s.gpa, pr.profile.guild_bio));
            },
            .relationship => |r| {
                // O apelido só vale para amigo: com qualquer outra relação ele sai.
                try s.setFriendNick(r.user, if (r.kind == .friend) r.nickname else null);
                if (r.kind != .friend) if (r.nickname) |n| ev_alloc.free(n);
                if (r.kind == .none) {
                    _ = s.relationships.remove(r.user);
                    _ = s.friend_since.remove(r.user);
                } else try s.relationships.put(s.gpa, r.user, r.kind);
                if (r.kind == .friend and r.since_ms != 0) try s.friend_since.put(s.gpa, r.user, r.since_ms);
            },
            .note => |n| {
                const gop = try s.notes.getOrPut(s.gpa, n.user);
                if (gop.found_existing) ev_alloc.free(gop.value_ptr.*);
                gop.value_ptr.* = n.text;
            },
            .app_icon => |ai| {
                const gop = try s.app_icons.getOrPut(s.gpa, ai.app);
                if (gop.found_existing and gop.value_ptr.len > 0) ev_alloc.free(gop.value_ptr.*);
                gop.value_ptr.* = ai.icon;
            },
            .profile_effect => |pe| {
                const gop = s.efeitos.getOrPut(s.gpa, pe.sku) catch |err| {
                    if (pe.efeito) |x| enfeites_json.freeEfeito(ev_alloc, x);
                    return err;
                };
                if (gop.found_existing) if (gop.value_ptr.*) |x| enfeites_json.freeEfeito(ev_alloc, x);
                gop.value_ptr.* = pe.efeito;
            },
            .colecionaveis => |list| {
                s.freeColecionaveis();
                s.colecionaveis = list;
                s.colecionaveis_ok = list != null;
                s.colecionaveis_falhou = list == null;
            },
            .recent_mentions => |list| {
                defer ev_alloc.free(list);
                for (s.recent_mentions.items) |*m| s.freeMessage(m);
                s.recent_mentions.clearRetainingCapacity();
                for (list, 0..) |m, i| {
                    const sm = s.stored(m) catch |err| {
                        for (list[i..]) |rest| freeRaw(rest);
                        return err;
                    };
                    try s.recent_mentions.append(s.gpa, sm);
                }
                @import("sort.zig").stable(StoredMessage, s.recent_mentions.items, {}, struct {
                    fn lt(_: void, a: StoredMessage, b: StoredMessage) bool {
                        return a.msg.id > b.msg.id;
                    }
                }.lt);
                s.mentions_state = .loaded;
                s.mentions_ms = now_ms;
            },
            .thread_list_sync => |sy| {
                defer {
                    ev_alloc.free(sy.threads);
                    ev_alloc.free(sy.joined);
                    if (sy.parents) |p| ev_alloc.free(p);
                }
                // A que não veio não está mais ativa. Fica como arquivada, não
                // some: pode estar aberta numa aba.
                var alive: std.AutoHashMapUnmanaged(Id, void) = .empty;
                defer alive.deinit(s.gpa);
                for (sy.threads) |ch| try alive.put(s.gpa, ch.id, {});
                if (sy.parents) |list| {
                    for (list) |p| s.archiveMissing(p, &alive);
                } else for (s.channelsOf(sy.guild)) |p| s.archiveMissing(p, &alive);
                for (sy.threads) |ch| try s.mergeChannel(ch);
                for (sy.joined) |id| s.setJoined(id, true);
            },
            .threads_page => |pg| {
                defer {
                    ev_alloc.free(pg.threads);
                    ev_alloc.free(pg.joined);
                    ev_alloc.free(pg.previews);
                }
                for (pg.threads) |ch| try s.mergeChannel(ch);
                for (pg.joined) |id| s.setJoined(id, true);
                for (pg.previews) |p| {
                    const cs = s.channel(p.thread) orelse {
                        ev_alloc.free(p.text);
                        continue;
                    };
                    ev_alloc.free(cs.preview);
                    cs.preview = p.text;
                    cs.preview_author = p.author;
                }
                s.threads_rev +%= 1;
                const cs = s.channel(pg.channel) orelse return;
                const page = if (pg.private) &cs.private_page else if (pg.archived) &cs.archived_page else &cs.active_page;
                if (pg.failed) {
                    page.state = .failed;
                    return;
                }
                page.state = .loaded;
                page.more = pg.more;
                page.offset += @intCast(pg.threads.len);
                for (pg.threads) |ch| if (ch.thread) |t| {
                    if (t.archive_ts != 0 and (page.before == 0 or t.archive_ts < page.before)) page.before = t.archive_ts;
                    if (page.before_id == 0 or ch.id < page.before_id) page.before_id = ch.id;
                };
            },
            .thread_joined => |tj| {
                s.setJoined(tj.thread, tj.joined);
                if (!tj.joined) s.dropLostPrivate(tj.thread);
            },
            .thread_members => |tm| {
                defer {
                    ev_alloc.free(tm.added);
                    ev_alloc.free(tm.removed);
                }
                const cs = s.channel(tm.thread) orelse return;
                const gop = try s.thread_members.getOrPut(s.gpa, tm.thread);
                if (!gop.found_existing) gop.value_ptr.* = .empty;
                const list = gop.value_ptr;
                if (tm.replace) list.clearRetainingCapacity();
                for (tm.added) |u| if (std.mem.indexOfScalar(Id, list.items, u) == null) try list.append(s.gpa, u);
                for (tm.removed) |u| if (std.mem.indexOfScalar(Id, list.items, u)) |i| {
                    _ = list.orderedRemove(i);
                };
                if (cs.info.thread) |*t| t.member_count = tm.count orelse @intCast(list.items.len);
                if (std.mem.indexOfScalar(Id, tm.added, s.me) != null) s.setJoined(tm.thread, true);
                if (std.mem.indexOfScalar(Id, tm.removed, s.me) != null) {
                    s.setJoined(tm.thread, false);
                    s.dropLostPrivate(tm.thread);
                }
            },
            // Quem abre é o app (só depois de o canal estar aqui).
            .thread_open => {},
            // Quem guarda é a caixa de texto (ui/composer_limits.zig, pelo App.afterEvent).
            .my_limits, .account_flags, .send_cooldown => {},
            .thread_edited => |e| s.applyThreadEdit(e, now_ms),
            // O som que chegou o app já mandou tocar (app_voz_eventos.zig, antes daqui).
            .voz_eventos => |x| _ = s.ve.apply(s.gpa, x, s.me, now_ms),
            .transmissao => |x| s.tr.apply(x),
        }
    }

    /// Edição confirmada de uma thread: só o que mudou (o nome passa a ser nosso).
    fn applyThreadEdit(s: *Store, e: thread_edit.Edit, now_ms: i64) void {
        const cs = s.channel(e.thread) orelse {
            if (e.name) |n| ev_alloc.free(n);
            return;
        };
        const t = if (cs.info.thread) |*t| t else {
            if (e.name) |n| ev_alloc.free(n);
            return;
        };
        if (e.name) |n| {
            ev_alloc.free(cs.info.name);
            cs.info.name = n;
        }
        if (e.archived) |a| {
            if (a and !t.archived) t.archive_ts = @divTrunc(now_ms, 1000);
            t.archived = a;
        }
        if (e.locked) |l| t.locked = l;
        if (e.auto_archive) |m| t.auto_archive = m;
        if (e.tags) |tg| {
            const copy: []const Id = if (tg.n == 0) &.{} else ev_alloc.dupe(Id, tg.slice()) catch t.tags;
            if (copy.ptr != t.tags.ptr) {
                if (t.tags.len > 0) ev_alloc.free(t.tags);
                t.tags = copy;
            }
        }
        s.touchThreads(cs.info.parent);
    }

    /// Saímos (ou nos tiraram) de uma thread privada: sem gerenciar threads,
    /// não a vemos mais, e o Discord não manda mais nada dela. Sai da lista.
    fn dropLostPrivate(s: *Store, thread: Id) void {
        const cs = s.channel(thread) orelse return;
        const t = cs.info.thread orelse return;
        if (!t.private or t.joined) return;
        if (s.channelPermissions(&cs.info) & types.perm.manage_threads != 0) return;
        s.removeChannel(thread);
    }

    /// As notificações da thread em que estamos (core/extras.zig: o THREAD_MEMBER_UPDATE).
    pub fn setThreadNotif(s: *Store, thread: Id, flags: u32, muted: bool) void {
        const cs = s.channel(thread) orelse return;
        const t = if (cs.info.thread) |*t| t else return;
        t.member_flags = flags;
        t.muted = muted;
        s.rev +%= 1;
    }

    fn setJoined(s: *Store, thread: Id, joined: bool) void {
        const cs = s.channel(thread) orelse return;
        const t = if (cs.info.thread) |*t| t else return;
        t.joined = joined;
        t.joined_known = true;
        s.touchThreads(cs.info.parent);
    }

    fn archiveMissing(s: *Store, parent: Id, alive: *const std.AutoHashMapUnmanaged(Id, void)) void {
        for (s.threadsOf(parent)) |id| {
            if (alive.contains(id)) continue;
            const cs = s.channel(id) orelse continue;
            if (cs.info.thread) |*t| t.archived = true;
        }
        s.touchThreads(parent);
    }

    fn applyMemberList(s: *Store, guild_id: Id, list_id: u64, online: u32, total: u32, ops: []const types.MemberOp) !void {
        const gop = try s.member_lists.getOrPut(s.gpa, guild_id);
        if (!gop.found_existing) gop.value_ptr.* = .{};
        const ml = gop.value_ptr;
        // Lista de outro canal: só um SYNC novo vale (o resto é de antes).
        if (ml.list_id != list_id) {
            var has_sync = false;
            for (ops) |op| if (op.kind == .sync) {
                has_sync = true;
            };
            if (!has_sync and ml.synced) return;
            ml.items.clearRetainingCapacity();
            ml.list_id = list_id;
        }
        ml.online = online;
        ml.total = total;
        const items = &ml.items;
        for (ops) |op| switch (op.kind) {
            .sync => {
                const end: usize = @as(usize, op.index) + op.items.len;
                if (items.items.len < end) try items.appendNTimes(s.gpa, .none, end - items.items.len);
                @memcpy(items.items[op.index..end], op.items);
                ml.synced = true;
            },
            .invalidate => {
                const end = @min(items.items.len, @as(usize, op.end) + 1);
                if (op.index < end) @memset(items.items[op.index..end], .none);
            },
            .insert => if (op.items.len > 0) {
                if (op.index >= items.items.len) {
                    try items.appendNTimes(s.gpa, .none, op.index - items.items.len);
                    try items.append(s.gpa, op.items[0]);
                } else try items.insert(s.gpa, op.index, op.items[0]);
            },
            .update => if (op.items.len > 0 and op.index < items.items.len) {
                items.items[op.index] = op.items[0];
            },
            .delete => if (op.index < items.items.len) {
                _ = items.orderedRemove(op.index);
            },
        };
        // Guarda cor e cargos de quem apareceu (nome nas mensagens, perfil).
        for (items.items) |it| if (it == .member)
            try s.putMember(guild_id, it.member.user, it.member.info);
    }

    /// Os nossos cargos mudaram: menções a cargo podem ter mudado.
    fn putMember(s: *Store, guild_id: Id, user_id: Id, info: types.MemberInfo) !void {
        if (user_id == s.me) {
            const same = if (s.members.get(.{ guild_id, user_id })) |old| std.mem.eql(Id, old.roleSlice(), info.roleSlice()) else false;
            if (!same) {
                s.me_rev +%= 1;
                s.rev +%= 1;
            }
        }
        if (info.timeout_s != 0) s.algum_castigo = true;
        try s.members.put(s.gpa, .{ guild_id, user_id }, info);
    }

    /// Castigo de alguém (s Unix; 0 tira), no que guardamos e na linha da lista.
    pub fn setTimeout(s: *Store, guild_id: Id, user_id: Id, until_s: i64) void {
        const v: u32 = @intCast(std.math.clamp(until_s, 0, std.math.maxInt(u32)));
        if (v != 0) s.algum_castigo = true;
        if (s.members.getPtr(.{ guild_id, user_id })) |mi| mi.timeout_s = v;
        if (s.member_lists.getPtr(guild_id)) |ml| for (ml.items.items) |*it| {
            if (it.* == .member and it.member.user == user_id) it.member.info.timeout_s = v;
        };
    }

    pub fn memberList(s: *const Store, guild_id: Id) ?*MemberList {
        return s.member_lists.getPtr(guild_id);
    }

    /// Cor do nome de alguém num servidor (0 = sem cor de cargo).
    pub fn nameColor(s: *const Store, guild_id: Id, user_id: Id) u32 {
        return if (s.memberInfo(guild_id, user_id)) |m| m.color else 0;
    }

    pub fn memberInfo(s: *const Store, guild_id: Id, user_id: Id) ?types.MemberInfo {
        if (guild_id == 0) return null;
        return s.members.get(.{ guild_id, user_id });
    }

    /// Apelido e foto de alguém num servidor, se tem (0 = DM ou grupo: nunca).
    pub fn face(s: *const Store, guild_id: Id, user_id: Id) ?*const types.Face {
        if (guild_id == 0 or s.faces.count() == 0) return null;
        return s.faces.getPtr(.{ guild_id, user_id });
    }

    /// O @ de alguém, quando o app sabe: o que veio com a pessoa, o da nossa conta ou o
    /// do perfil que já abriu (null = não sabe).
    pub fn usernameOf(s: *const Store, user_id: Id) ?[]const u8 {
        if (s.users.getPtr(user_id)) |u| if (u.username) |n| if (n.len > 0) return n;
        if (user_id == s.me) if (s.me_username) |n| if (n.len > 0) return n;
        if (s.profiles.count() > 0) if (s.profile(user_id, 0)) |p| if (p.username.len > 0) return p.username;
        return null;
    }

    /// Como alguém aparece num servidor: o apelido de lá, ou o nome de sempre
    /// (null = não conhecemos a pessoa).
    pub fn nameIn(s: *const Store, guild_id: Id, user_id: Id) ?[]const u8 {
        if (s.face(guild_id, user_id)) |f| if (f.nick) |n| return n;
        // Fora dos servidores (DMs, grupos, Amigos), o apelido que demos ao amigo.
        if (guild_id == 0) if (s.friendNick(user_id)) |n| return n;
        return if (s.users.getPtr(user_id)) |u| u.name else null;
    }

    /// O perfil de alguém como veio no pedido com o servidor `guild` (0 = o global).
    pub fn profile(s: *const Store, user_id: Id, guild_id: Id) ?types.Profile {
        return s.profiles.get(.{ user_id, guild_id });
    }

    /// Já veio algum perfil desta pessoa (de qualquer servidor)?
    pub fn hasProfile(s: *const Store, user_id: Id) bool {
        var it = s.profiles.keyIterator();
        while (it.next()) |k| if (k[0] == user_id) return true;
        return false;
    }

    /// A geração dos apelidos de um servidor (entra na chave da medida das mensagens).
    pub fn nickGen(s: *const Store, guild_id: Id) u32 {
        return s.nick_gens.get(guild_id) orelse 0;
    }

    fn bumpNick(s: *Store, guild_id: Id) void {
        const gop = s.nick_gens.getOrPut(s.gpa, guild_id) catch return;
        gop.value_ptr.* = if (gop.found_existing) gop.value_ptr.* +% 1 else 1;
    }

    /// Guarda o apelido e a foto de alguém num servidor: `keep_*` mantém o campo de
    /// antes (o objeto não falou dele); null tira; os dois vazios tiram a pessoa.
    fn putFace(s: *Store, guild_id: Id, user_id: Id, f: types.Face, keep_nick: bool, keep_avatar: bool) !void {
        const key: [2]Id = .{ guild_id, user_id };
        // O campo mantido não vem no evento (se vier, sobra e é solto aqui).
        if (keep_nick) if (f.nick) |t| ev_alloc.free(t);
        if (keep_avatar) if (f.avatar) |t| ev_alloc.free(t);
        const cur = s.faces.getPtr(key);
        const old: types.Face = if (cur) |o| o.* else .{};
        const new: types.Face = .{
            .nick = if (keep_nick) old.nick else f.nick,
            .avatar = if (keep_avatar) old.avatar else f.avatar,
        };
        if (!sameOpt(old.nick, new.nick)) s.bumpNick(guild_id);
        if (!keep_nick) if (old.nick) |t| ev_alloc.free(t);
        if (!keep_avatar) if (old.avatar) |t| ev_alloc.free(t);
        if (new.nick == null and new.avatar == null) {
            _ = s.faces.remove(key);
            return;
        }
        if (cur) |o| {
            o.* = new;
        } else s.faces.put(s.gpa, key, new) catch |e| {
            freeFace(new);
            return e;
        };
    }

    /// Saímos do servidor: os apelidos e fotos de lá vão embora.
    fn forgetFaces(s: *Store, guild_id: Id) void {
        var it = s.faces.iterator();
        while (it.next()) |e| {
            if (e.key_ptr[0] != guild_id) continue;
            freeFace(e.value_ptr.*);
            s.faces.removeByPtr(e.key_ptr);
            it = s.faces.iterator();
        }
        _ = s.nick_gens.remove(guild_id);
    }

    /// Os servidores na ordem em que vieram (alocado com o c_allocator).
    fn guildIds(s: *const Store) ![]Id {
        const out = try ev_alloc.alloc(Id, s.guilds.items.len);
        for (s.guilds.items, out) |g, *o| o.* = g.id;
        return out;
    }

    /// A barra de novo: as pastas da conta com as mudanças daqui que ainda esperam
    /// resposta (sem memória, fica como estava).
    fn refreshFolders(s: *Store) void {
        const next = blk: {
            if (s.folder_ops.items.len == 0) {
                const out = ev_alloc.alloc(types.GuildFolder, s.folders_server.len) catch return;
                var n: usize = 0;
                for (s.folders_server) |f| {
                    const name = ev_alloc.dupe(u8, f.name) catch break;
                    const guilds = ev_alloc.dupe(Id, f.guilds) catch {
                        ev_alloc.free(name);
                        break;
                    };
                    out[n] = .{ .id = f.id, .name = name, .color = f.color, .guilds = guilds };
                    n += 1;
                }
                if (n < out.len) {
                    freeFolders(out[0..n]);
                    if (n == 0) ev_alloc.free(out);
                    return;
                }
                break :blk out;
            }
            const known = s.guildIds() catch return;
            defer ev_alloc.free(known);
            const ops = ev_alloc.alloc(pastas.Op, s.folder_ops.items.len) catch return;
            defer ev_alloc.free(ops);
            for (s.folder_ops.items, ops) |p, *o| o.* = p.op;
            break :blk pastas.applyAll(ev_alloc, s.folders_server, known, ops) catch return;
        };
        freeFolders(s.folders);
        s.folders = next;
    }

    /// Uma mudança feita aqui (arrastar, menus): a barra muda na hora. Devolve o número
    /// dela, ou null se não muda nada (nada a gravar).
    pub fn editFolders(s: *Store, op: pastas.Op) !?u32 {
        const known = try s.guildIds();
        defer ev_alloc.free(known);
        const cur = try pastas.applyAll(ev_alloc, s.folders, known, &.{});
        defer freeFolders(cur);
        const next = try pastas.applyAll(ev_alloc, s.folders, known, &.{op});
        if (pastas.same(cur, next)) {
            freeFolders(next);
            return null;
        }
        s.folder_ops.append(s.gpa, .{ .seq = s.folder_seq +% 1, .op = op }) catch |e| {
            freeFolders(next);
            return e;
        };
        s.folder_seq +%= 1;
        freeFolders(s.folders);
        s.folders = next;
        return s.folder_seq;
    }

    /// A pasta onde o servidor está na barra (0 = solto).
    pub fn folderOf(s: *const Store, g: Id) u64 {
        return pastas.folderOf(s.folders, g);
    }

    pub fn folderById(s: *const Store, id: u64) ?*const types.GuildFolder {
        if (id == 0) return null;
        for (s.folders) |*f| if (f.id == id) return f;
        return null;
    }

    /// Servidores na ordem da barra lateral: primeiro os que não estão na
    /// lista de pastas (novos, como faz o Discord), depois a ordem dela.
    /// Cada item é um servidor solto ou uma pasta.
    pub const RailItem = union(enum) { guild: *types.Guild, folder: *const types.GuildFolder };

    pub fn railOrder(s: *const Store, out: []RailItem) []RailItem {
        var n: usize = 0;
        for (s.guilds.items) |*g| {
            if (n == out.len) break;
            const listed = for (s.folders) |f| {
                if (std.mem.indexOfScalar(Id, f.guilds, g.id) != null) break true;
            } else false;
            if (!listed) {
                out[n] = .{ .guild = g };
                n += 1;
            }
        }
        for (s.folders) |*f| {
            if (n == out.len) break;
            if (f.id == 0) {
                for (f.guilds) |gid| if (s.guild(gid)) |g| if (n < out.len) {
                    out[n] = .{ .guild = g };
                    n += 1;
                };
                continue;
            }
            // Pasta sem nenhum servidor que ainda existe: some.
            const any = for (f.guilds) |gid| {
                if (s.guild(gid) != null) break true;
            } else false;
            if (!any) continue;
            out[n] = .{ .folder = f };
            n += 1;
        }
        return out[0..n];
    }

    /// Quantos cargos de uma pessoa entram na conta das permissões (o Discord deixa 250).
    pub const max_cargos_perm = 256;

    /// A pessoa `uid` no servidor para a conta das permissões (core/permissoes.zig): o
    /// dono, o @everyone e os cargos dela com o que cada um dá. Os nossos vêm da lista
    /// inteira (`my_roles`) quando já veio; os dos outros, do cartão de membro. `buf`
    /// guarda os cargos. O castigo fica de fora (quem quer, confere a hora).
    pub fn entradaPerm(s: *const Store, guild_id: Id, uid: Id, buf: []permissoes.Cargo) permissoes.Entrada {
        var mi_copy: types.MemberInfo = .{};
        const list: []const Id = blk: {
            if (uid == s.me) if (s.my_roles.get(guild_id)) |l| break :blk l;
            if (s.memberInfo(guild_id, uid)) |mi| {
                mi_copy = mi;
                break :blk mi_copy.roleSlice();
            }
            break :blk &.{};
        };
        var n: usize = 0;
        for (list) |rid| {
            if (n == buf.len) break;
            buf[n] = .{ .id = rid, .perms = if (s.roles.get(rid)) |r| r.permissions else null };
            n += 1;
        }
        return .{
            .guild = guild_id,
            .dono = if (s.guild(guild_id)) |g| g.owner else 0,
            .membro = uid,
            // @everyone tem o mesmo ID do servidor.
            .everyone = if (s.roles.get(guild_id)) |r| r.permissions else null,
            .cargos = buf[0..n],
        };
    }

    /// O canal para a conta das permissões, com a categoria dele (para dizer se segue
    /// as exceções dela).
    pub fn canalPerm(s: *const Store, ch: *const types.Channel) permissoes.Canal {
        const cat: ?permissoes.Categoria = if (ch.parent) |pid| if (s.channel(pid)) |pcs| (if (pcs.info.kind == .category) permissoes.Categoria{ .id = pid, .overwrites = pcs.info.overwrites } else null) else null else null;
        return .{ .kind = ch.kind, .overwrites = ch.overwrites, .categoria = cat };
    }

    /// Nossas permissões no servidor (sem contar as exceções por canal).
    pub fn permissions(s: *const Store, guild_id: Id) u64 {
        if (s.guild(guild_id) == null) return 0;
        var buf: [max_cargos_perm]permissoes.Cargo = undefined;
        const minhas = permissoes.base(s.entradaPerm(guild_id, s.me, &buf), null);
        const e = s.entradaComo(guild_id, &buf) orelse return minhas;
        return minhas & permissoes.base(e, null);
    }

    /// Alguém só com o cargo de "ver como", se é neste servidor. O resultado nunca passa do
    /// que a gente pode de verdade (quem chama junta os dois).
    fn entradaComo(s: *const Store, guild_id: Id, buf: []permissoes.Cargo) ?permissoes.Entrada {
        const v = s.ver_como orelse return null;
        if (v.guild != guild_id) return null;
        const n: usize = if (v.cargo == guild_id) 0 else 1;
        if (n == 1) buf[0] = .{ .id = v.cargo, .perms = if (s.roles.get(v.cargo)) |r| r.permissions else null };
        return .{ .guild = guild_id, .membro = 0, .everyone = if (s.roles.get(guild_id)) |r| r.permissions else null, .cargos = buf[0..n] };
    }

    /// Nossas permissões num canal: as do servidor com as exceções do canal
    /// (@everyone, depois os nossos cargos juntos, depois a gente), como o
    /// Discord calcula (core/permissoes.zig, a mesma conta da janela "Explicar
    /// permissões…"). Sem saber os cargos do servidor ainda, libera tudo
    /// (melhor não trancar um canal à toa).
    pub fn channelPermissions(s: *const Store, ch: *const types.Channel) u64 {
        const all = std.math.maxInt(u64);
        if (ch.guild == 0) return all;
        // Thread não tem exceções próprias: vale o que vale no canal pai.
        if (ch.thread != null) if (ch.parent) |pid| if (s.channel(pid)) |pcs| return s.channelPermissions(&pcs.info);
        var buf: [max_cargos_perm]permissoes.Cargo = undefined;
        const canal: permissoes.Canal = .{ .kind = ch.kind, .overwrites = ch.overwrites };
        const minhas = permissoes.noCanal(s.entradaPerm(ch.guild, s.me, &buf), canal, null).canal;
        const e = s.entradaComo(ch.guild, &buf) orelse return minhas;
        return minhas & permissoes.noCanal(e, canal, null).canal;
    }

    /// Num canal de voz ou de palco, sem "Conectar" o resto também não vale (as
    /// permissões implícitas do Discord): o chat dele não abre, não lê nem manda.
    /// Só o "Ver canal" fica, para o canal aparecer trancado na lista.
    pub fn implicitVoice(kind: types.ChannelKind, p: u64) u64 {
        return permissoes.implicitVoice(kind, p);
    }

    /// Dá para abrir o canal? (ver; e, num de voz, também entrar)
    pub fn canAccess(s: *const Store, ch: *const types.Channel) bool {
        // Escondido pelo Discord (core/canal_oculto.zig): à vista, mas nunca dá para entrar.
        if (ch.hidden) return false;
        const p = s.channelPermissions(ch);
        if (p & types.perm.view_channel == 0) return false;
        if (ch.kind == .voice and p & types.perm.connect == 0) return false;
        return true;
    }

    /// Entramos, mas o servidor ainda pede as regras antes de deixar falar.
    pub fn isPending(s: *const Store, gid: Id) bool {
        return gid != 0 and s.pending_guilds.contains(gid);
    }

    pub fn canSend(s: *const Store, ch: *const types.Channel) bool {
        const p = s.channelPermissions(ch);
        // Numa thread a permissão é outra; trancada, só quem gerencia threads.
        if (ch.thread) |t| {
            if (p & types.perm.send_messages_in_threads == 0) return false;
            return !t.locked or p & types.perm.manage_threads != 0;
        }
        return p & types.perm.send_messages != 0;
    }

    /// Criar uma enquete aqui: poder mandar mensagem e ter "Enviar enquetes" (numa DM
    /// ou grupo, sempre).
    pub fn canSendPoll(s: *const Store, ch: *const types.Channel) bool {
        if (!ch.hasChat() or !s.canSend(ch)) return false;
        return s.channelPermissions(ch) & types.perm.send_polls != 0;
    }

    /// A gravação da caixa vai como mensagem de voz: "Enviar mensagens de voz" (numa DM
    /// ou grupo, sempre), além de poder mandar.
    pub fn canSendVoice(s: *const Store, ch: *const types.Channel) bool {
        if (!ch.hasChat() or !s.canSend(ch)) return false;
        return s.channelPermissions(ch) & types.perm.send_voice_messages != 0;
    }

    /// "Publicar" uma mensagem de um canal de anúncios nos servidores que o seguem: a
    /// nossa com "Enviar mensagens", a dos outros também com "Gerenciar mensagens". Uma
    /// vez só por mensagem, e a de sistema ou a que já é cópia de outro canal, não.
    pub fn canCrosspost(s: *const Store, ch: *const types.Channel, m: *const types.Message) bool {
        if (!ch.news or ch.thread != null or ch.guild == 0 or m.id == 0 or m.system != .none) return false;
        if (m.flags & (types.msg_flag_crossposted | types.msg_flag_is_crosspost) != 0) return false;
        const p = s.channelPermissions(ch);
        if (p & types.perm.send_messages == 0) return false;
        return m.author == s.me or p & types.perm.manage_messages != 0;
    }

    /// Dá para seguir um canal de anúncios mandando para este: canal de texto comum de
    /// servidor (não thread nem outro de anúncios), que vemos, com "Gerenciar webhooks"
    /// nele (o seguir cria um webhook ali).
    pub fn canFollowInto(s: *const Store, ch: *const types.Channel) bool {
        if (ch.guild == 0 or ch.kind != .text or ch.thread != null or ch.news) return false;
        if (!s.canAccess(ch)) return false;
        return s.channelPermissions(ch) & types.perm.manage_webhooks != 0;
    }

    /// Algum canal de algum servidor serve para seguir `source` (o item do menu só
    /// aparece então). Para no primeiro.
    pub fn hasFollowTarget(s: *const Store, source: Id) bool {
        for (s.guilds.items) |g| for (s.channelsOf(g.id)) |id| {
            if (id == source) continue;
            const cs = s.channel(id) orelse continue;
            if (s.canFollowInto(&cs.info)) return true;
        };
        return false;
    }

    /// "Criar thread" a partir de uma mensagem deste canal.
    pub fn canCreateThread(s: *const Store, ch: *const types.Channel) bool {
        if (ch.guild == 0 or ch.thread != null or ch.kind != .text) return false;
        return s.channelPermissions(ch) & types.perm.create_public_threads != 0;
    }

    /// Post novo: num fórum, quem pode "enviar mensagens" é quem pode postar.
    pub fn canPost(s: *const Store, forum: *const types.Channel) bool {
        return forum.kind == .forum and s.channelPermissions(forum) & types.perm.send_messages != 0;
    }

    pub fn can(s: *const Store, guild_id: Id, bit: u64) bool {
        return guild_id != 0 and s.permissions(guild_id) & bit != 0;
    }

    /// Posição do nosso cargo mais alto (só se mexe em cargos abaixo dele).
    pub fn topRolePosition(s: *const Store, guild_id: Id) i32 {
        const g = s.guild(guild_id) orelse return 0;
        if (g.owner == s.me) return std.math.maxInt(i32);
        var top: i32 = 0;
        if (s.memberInfo(guild_id, s.me)) |mi| for (mi.roleSlice()) |rid| {
            if (s.roles.get(rid)) |r| top = @max(top, r.position);
        };
        return top;
    }

    /// Dar/tirar um cargo, na hora (o servidor confirma depois).
    pub fn memberRoleLocal(s: *Store, guild_id: Id, user_id: Id, role: Id, add: bool) !void {
        const gop = try s.members.getOrPut(s.gpa, .{ guild_id, user_id });
        if (!gop.found_existing) gop.value_ptr.* = .{};
        const mi = gop.value_ptr;
        const has = std.mem.indexOfScalar(Id, mi.roleSlice(), role);
        if (add and has == null and mi.n_roles < mi.roles.len) {
            mi.roles[mi.n_roles] = role;
            mi.n_roles += 1;
        } else if (!add) if (has) |i| {
            std.mem.copyForwards(Id, mi.roles[i .. mi.n_roles - 1], mi.roles[i + 1 .. mi.n_roles]);
            mi.n_roles -= 1;
        };
        // Cor do nome: a do cargo mais alto com cor.
        var best: i32 = std.math.minInt(i32);
        mi.color = 0;
        for (mi.roleSlice()) |rid| if (s.roles.get(rid)) |r| if (r.color != 0 and r.position > best) {
            best = r.position;
            mi.color = r.color;
        };
    }

    pub fn relationship(s: *const Store, user_id: Id) types.Relationship {
        return s.relationships.get(user_id) orelse .none;
    }

    pub fn find(s: *const Store, cs: *ChannelState, id: Id) ?*StoredMessage {
        _ = s;
        const items = cs.messages.items;
        // As últimas podem estar pendentes (id 0, confirmadas fora de ordem);
        // o resto está em ordem de ID: busca binária.
        const tail_start = items.len -| 16;
        var i = items.len;
        while (i > tail_start) {
            i -= 1;
            if (items[i].msg.id == id) return &items[i];
        }
        var lo: usize = 0;
        var hi: usize = tail_start;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            // Uma que não foi enviada (id 0) pode ter ficado aqui no meio.
            var k = mid;
            while (k < hi and items[k].msg.id == 0) k += 1;
            if (k == hi) {
                hi = mid;
                continue;
            }
            const v = items[k].msg.id;
            if (v == id) return &items[k];
            if (v < id) lo = k + 1 else hi = mid;
        }
        return null;
    }

    /// Procura primeiro no canal dado (uma resposta quase sempre cita o
    /// próprio canal) e depois em todos.
    pub fn findNear(s: *const Store, channel_id: Id, id: Id) ?struct { cs: *ChannelState, m: *StoredMessage } {
        if (s.channel(channel_id)) |cs| if (s.find(cs, id)) |m| return .{ .cs = cs, .m = m };
        const f = s.findAny(id) orelse return null;
        return .{ .cs = f.cs, .m = f.m };
    }

    /// Procura uma mensagem em qualquer canal carregado.
    pub fn findAny(s: *const Store, id: Id) ?struct { cs: *ChannelState, m: *StoredMessage } {
        var it = s.channels.valueIterator();
        while (it.next()) |cs| if (s.find(cs.*, id)) |m| return .{ .cs = cs.*, .m = m };
        return null;
    }

    /// Soma ou tira uma reação. `mine` indica se foi a gente.
    pub fn react(s: *Store, m: *StoredMessage, emoji: types.Reaction, mine: bool, add: bool) void {
        // Super reação: conta no total e nas super, sem mexer no nosso `me` (o da normal).
        // A nossa tem a marca dela (`me_burst`): o eco do gateway não conta duas vezes.
        const burst = emoji.burst > 0;
        for (m.reactionsMut(), 0..) |*r, i| if (r.same(&emoji)) {
            if (add) {
                if (mine and !burst and r.me) return;
                if (mine and burst and r.me_burst) return;
                r.count +|= 1;
                if (burst) r.burst +|= 1 else if (mine) r.me = true;
                if (burst and mine) r.me_burst = true;
                if (burst and emoji.burst_rgb != 0) r.burst_rgb = emoji.burst_rgb;
            } else {
                if (mine and !burst and !r.me) return;
                if (mine and burst and !r.me_burst) return;
                r.count -|= 1;
                if (burst) r.burst -|= 1 else if (mine) r.me = false;
                if (burst and mine) r.me_burst = false;
                if (r.count == 0) m.removeReaction(i);
            }
            m.layout_w = -1;
            return;
        };
        if (!add) return;
        var r = emoji;
        r.count = 1;
        r.me = mine and !burst;
        r.me_burst = mine and burst;
        r.burst = @intFromBool(burst);
        if (s.addReaction(m, r)) m.layout_w = -1;
    }

    /// A enquete mudou: a mensagem refaz a altura (o cartão de votar troca o parado).
    fn pollChanged(s: *Store, channel_id: Id, id: Id) void {
        const cs = s.channel(channel_id) orelse return;
        const m = s.find(cs, id) orelse return;
        m.layout_w = -1;
        cs.version +%= 1;
    }

    /// Edição local imediata (o servidor confirma depois).
    /// `raw`: o texto de verdade, se difere do que aparece.
    pub fn editLocal(s: *Store, channel_id: Id, id: Id, content: []const u8, raw: ?[]const u8) !void {
        const owned = try ev_alloc.dupe(u8, content);
        errdefer ev_alloc.free(owned);
        const raw_owned = if (raw) |t| try ev_alloc.dupe(u8, t) else null;
        try s.apply(.{ .message_update = .{ .channel = channel_id, .id = id, .content = owned, .raw = raw_owned, .local = true } }, 0);
    }

    /// A cópia local de uma mensagem nossa ainda sem confirmação.
    pub fn pendingByNonce(s: *const Store, channel_id: Id, nonce: u64) ?*StoredMessage {
        const cs = s.channel(channel_id) orelse return null;
        var i = cs.messages.items.len;
        while (i > 0) {
            i -= 1;
            const m = &cs.messages.items[i];
            if (m.pending and m.msg.nonce == nonce) return m;
        }
        return null;
    }

    /// Joga fora uma mensagem que não foi enviada.
    pub fn discardPending(s: *Store, channel_id: Id, nonce: u64) void {
        const cs = s.channel(channel_id) orelse return;
        const m = s.pendingByNonce(channel_id, nonce) orelse return;
        s.outbox.remove(s.gpa, nonce);
        const i = (@intFromPtr(m) - @intFromPtr(cs.messages.items.ptr)) / @sizeOf(StoredMessage);
        s.freeMessage(m);
        _ = cs.messages.orderedRemove(i);
        cs.version +%= 1;
        s.rev +%= 1;
    }

    fn addMessage(s: *Store, m: types.Message, now_ms: i64) !void {
        const cs = s.channel(m.channel) orelse return freeRaw(m);
        // Já temos (o histórico trouxe antes de o evento ser lido, ou um
        // RESUME repetiu): duas cópias deixariam um fantasma ao apagar.
        if (m.id != 0 and s.find(cs, m.id) != null) return freeRaw(m);
        s.noteThreadMessage(cs, m);
        // Quem mandou parou de digitar.
        for (cs.typing.items, 0..) |ty, i| if (ty.user == m.author) {
            _ = cs.typing.swapRemove(i);
            break;
        };
        const prev_last = cs.info.last_message;
        cs.info.last_message = @max(prev_last, m.id);
        // Mensagem nova numa DM, de quem for (a nossa também): vai para o topo da lista.
        if (cs.info.last_message > prev_last and dm_order.isDm(&cs.info)) s.raiseDm(cs.info.id);
        // Falar é ter lido: o Discord marca sozinho quando mandamos.
        if (m.author == s.me and m.id != 0) {
            cs.read_id = @max(cs.read_id, m.id);
            cs.info.unread = false;
            cs.hold_unread = false;
            // A linha fica no lugar (a conversa não pula); o botão do topo sai.
            cs.divider_seen = true;
            s.refreshGuildUnread(cs.info.guild);
        }
        // Confirmação de uma mensagem nossa: troca a cópia pendente.
        if (m.nonce != 0) {
            for (cs.messages.items, 0..) |*sm, at| if (sm.pending and sm.msg.nonce == m.nonce) {
                var msg = m;
                // Sem anexos na confirmação (demonstração): fica com os locais.
                if (msg.attachments.len == 0) {
                    msg.attachments = sm.msg.attachments;
                    sm.msg.attachments = &.{};
                }
                const fresh = try s.stored(msg);
                s.freeMessage(sm);
                sm.* = fresh;
                // Upload demorado: outras chegaram depois dela. A busca conta
                // com a ordem por ID, então ela vai para o lugar certo.
                var k = at;
                const items = cs.messages.items;
                while (k + 1 < items.len and items[k + 1].msg.id != 0 and items[k + 1].msg.id < items[k].msg.id) : (k += 1) {
                    std.mem.swap(StoredMessage, &items[k], &items[k + 1]);
                }
                cs.version +%= 1;
                return;
            };
        }
        if (m.author != s.me and m.channel != 0) {
            // Estava tudo lido: o marcador é a última de antes desta.
            if (!cs.info.unread and prev_last > cs.read_id) cs.read_id = prev_last;
            if (!cs.info.unread) {
                if (read_debug) std.log.info("leitura: canal {d} (servidor {d}) acendeu: mensagem nova {d}", .{ m.channel, cs.info.guild, m.id });
                cs.info.unread = true;
                s.refreshGuildUnread(cs.info.guild);
            }
        }
        // A conversa na tela é do passado: a nova fica só na contagem (o
        // caminho de volta traz ela).
        if (cs.detached) {
            freeRaw(m);
            cs.version +%= 1;
            return;
        }
        try cs.messages.append(s.gpa, try s.stored(m));
        s.noteArrival(m.channel, m.id, m.nonce, now_ms);
        s.trim(cs);
        cs.version +%= 1;
    }

    fn noteArrival(s: *Store, ch: Id, id: Id, nonce: u64, now_ms: i64) void {
        s.arrivals[s.arrival_next] = .{ .channel = ch, .id = id, .nonce = nonce, .at_ms = now_ms };
        s.arrival_next = @intCast((@as(usize, s.arrival_next) + 1) % s.arrivals.len);
    }

    /// Quando a mensagem chegou ao vivo; 0 = não chegou assim (histórico, cache, pulo) ou
    /// já saiu da lista das últimas. A nossa confirmada continua valendo pelo nonce.
    pub fn arrivedAt(s: *const Store, m: *const StoredMessage) i64 {
        for (s.arrivals) |a| {
            if (a.at_ms == 0 or a.channel != m.msg.channel) continue;
            if (m.msg.id != 0 and a.id == m.msg.id) return a.at_ms;
            if (a.nonce != 0 and a.nonce == m.msg.nonce and m.msg.author == s.me) return a.at_ms;
        }
        return 0;
    }

    /// Página em volta de uma mensagem: substitui a lista (as pendentes ficam).
    /// Se não chega na última mensagem do canal, a conversa fica fora do presente.
    fn applyAround(s: *Store, cs: *ChannelState, msgs: []const types.Message, now_ms: i64) !void {
        cs.around = .done;
        if (msgs.len == 0) return;
        var fresh: std.ArrayList(StoredMessage) = .empty;
        errdefer fresh.deinit(s.gpa);
        try fresh.ensureTotalCapacity(s.gpa, msgs.len + cs.messages.items.len);
        for (msgs) |m| fresh.appendAssumeCapacity(try s.stored(m));
        for (cs.messages.items) |*m| {
            if (m.pending) {
                fresh.appendAssumeCapacity(m.*);
            } else s.freeMessage(m);
        }
        cs.messages.deinit(s.gpa);
        cs.messages = fresh;
        const newest = msgs[msgs.len - 1].id;
        cs.info.last_message = @max(cs.info.last_message, newest);
        cs.detached = newest < cs.info.last_message;
        cs.history = .loaded;
        cs.cached = false;
        cs.older = .idle;
        cs.older_retry_ms = 0;
        cs.newer = .idle;
        cs.newer_retry_ms = 0;
        cs.seen_ms = now_ms;
        cs.version +%= 1;
        s.enforceBudget(now_ms);
    }

    /// Página depois da mais nova que temos. Acabou (e não chegou nada depois
    /// do que ela traz): de volta ao presente.
    fn applyNewer(s: *Store, cs: *ChannelState, msgs: []const types.Message, more: bool, now_ms: i64) !void {
        cs.newer = .idle;
        // Depois das que têm ID, antes das pendentes.
        var at: usize = cs.messages.items.len;
        while (at > 0 and cs.messages.items[at - 1].msg.id == 0) at -= 1;
        var newest: Id = if (at > 0) cs.messages.items[at - 1].msg.id else 0;
        for (msgs) |m| {
            if (m.id <= newest) {
                freeRaw(m);
                continue;
            }
            try cs.messages.insert(s.gpa, at, try s.stored(m));
            at += 1;
            newest = m.id;
        }
        cs.info.last_message = @max(cs.info.last_message, newest);
        // Sem nada novo, a última mensagem que o Discord disse foi apagada.
        if (msgs.len == 0) {
            cs.detached = false;
        } else cs.detached = more or newest < cs.info.last_message;
        cs.seen_ms = now_ms;
        cs.version +%= 1;
    }

    /// Conversa lida do cache em disco, mostrada enquanto o histórico de
    /// verdade não chega (ele substitui o cache em `.history`). Assume os
    /// textos de cada mensagem (ev_alloc), não a lista; `reactions[i]` vai
    /// para `msgs[i]`.
    pub fn loadCached(s: *Store, cs: *ChannelState, msgs: []const types.Message, reactions: []const []const types.Reaction) !void {
        if (cs.history == .loaded) {
            for (msgs) |m| freeRaw(m);
            return;
        }
        const newest: Id = if (msgs.len > 0) msgs[msgs.len - 1].id else 0;
        var fresh: std.ArrayList(StoredMessage) = .empty;
        errdefer fresh.deinit(s.gpa);
        try fresh.ensureTotalCapacity(s.gpa, msgs.len + cs.messages.items.len);
        for (msgs, 0..) |m, i| {
            var sm = s.stored(m) catch {
                freeRaw(m);
                continue;
            };
            sm.from_cache = true;
            if (i < reactions.len) for (reactions[i]) |r| {
                if (!s.addReaction(&sm, r)) break;
            };
            fresh.appendAssumeCapacity(sm);
        }
        // As que chegaram ao vivo antes de abrir ficam depois (sem repetir).
        for (cs.messages.items) |*m| {
            if (m.msg.id != 0 and m.msg.id <= newest) {
                s.freeMessage(m);
                continue;
            }
            fresh.appendAssumeCapacity(m.*);
        }
        cs.messages.deinit(s.gpa);
        cs.messages = fresh;
        cs.history = .loaded;
        cs.cached = true;
        cs.version +%= 1;
        s.rev +%= 1;
    }

    /// Mostra na hora uma mensagem que acabamos de enviar.
    /// `attachments` passa a pertencer ao Store (alocado com o c_allocator).
    pub fn addPending(s: *Store, channel_id: Id, content: []const u8, nonce: u64, reply_to: Id, now_ms: i64, attachments: []const types.Attachment) !void {
        const cs = s.channel(channel_id) orelse return types.freeAttachments(ev_alloc, attachments);
        const owned = try ev_alloc.dupe(u8, content);
        // As fatias dos trechos apontam para `owned`, que vira o conteúdo.
        try cs.messages.append(s.gpa, .{
            .msg = .{ .id = 0, .channel = channel_id, .author = s.me, .timestamp = @divTrunc(now_ms, 1000), .content = owned, .nonce = nonce, .reply_to = reply_to, .attachments = attachments },
            .spans = try markdown.parse(s.gpa, owned),
            .pending = true,
        });
        s.noteArrival(channel_id, 0, nonce, now_ms);
        // A DM sobe na hora, como no Discord (a confirmação acerta o lugar).
        if (dm_order.isDm(&cs.info)) s.dmToFront(channel_id);
        s.trim(cs);
        cs.version +%= 1;
        s.rev +%= 1;
    }

    var guild_hint: usize = 0;
    var budget_tick: u32 = 0;

    fn enforceBudget(s: *Store, now_ms: i64) void {
        s.compactar(now_ms);
        while (true) {
            var total: usize = 0;
            var victim: ?*ChannelState = null;
            var it = s.channels.valueIterator();
            while (it.next()) |cs| {
                total += cs.*.messages.items.len;
                // Só o que não aparece há pelo menos 30 s.
                if (cs.*.messages.items.len == 0 or now_ms - cs.*.seen_ms < 30_000) continue;
                if (victim == null or cs.*.seen_ms < victim.?.seen_ms) victim = cs.*;
            }
            if (total <= s.message_budget) return;
            s.unload(victim orelse return);
        }
    }

    /// A lista de mensagens das conversas fora da tela há 30 s fica do tamanho exato: o que
    /// chega ao vivo cresce a lista em 50% de cada vez, e essa folga ficava reservada para
    /// sempre (com centenas de canais abertos numa sessão, megabytes).
    fn compactar(s: *Store, now_ms: i64) void {
        var it = s.channels.valueIterator();
        while (it.next()) |p| {
            const cs = p.*;
            const n = cs.messages.items.len;
            if (now_ms - cs.seen_ms < 30_000 or cs.messages.capacity <= n + n / 8 + 4) continue;
            cs.messages.shrinkAndFree(s.gpa, n);
        }
    }

    /// Tira a conversa da memória (é buscada de novo quando voltar para a tela).
    pub fn unload(s: *Store, cs: *ChannelState) void {
        if (s.on_evict) |f| f(s, cs);
        for (cs.messages.items) |*m| s.freeMessage(m);
        cs.messages.clearAndFree(s.gpa);
        cs.history = .none;
        cs.older = .idle;
        cs.cached = false;
        cs.detached = false;
        cs.newer = .idle;
        cs.around = .idle;
        cs.version +%= 1;
        s.rev +%= 1;
    }

    fn trim(s: *Store, cs: *ChannelState) void {
        // Em lote: tirar uma de cada vez deslocaria o canal inteiro a cada
        // mensagem nova num canal movimentado.
        if (cs.reading or cs.messages.items.len <= s.max_messages + @min(trim_slack, s.max_messages / 8)) return;
        const drop = cs.messages.items.len - s.max_messages;
        // As cortadas podem ser buscadas de novo rolando para cima.
        if (cs.older == .done) cs.older = .idle;
        for (cs.messages.items[0..drop]) |*m| s.freeMessage(m);
        cs.messages.replaceRangeAssumeCapacity(0, drop, &.{});
    }

    /// Remove indicadores de "digitando" vencidos. Retorna true se mudou algo.
    pub fn expireTyping(s: *Store, now_ms: i64) bool {
        var changed = false;
        var it = s.channels.valueIterator();
        while (it.next()) |cs| {
            var i: usize = 0;
            while (i < cs.*.typing.items.len) {
                if (cs.*.typing.items[i].until_ms <= now_ms) {
                    _ = cs.*.typing.swapRemove(i);
                    changed = true;
                } else i += 1;
            }
        }
        return changed;
    }

    pub fn markRead(s: *Store, channel_id: Id) void {
        const cs = s.channel(channel_id) orelse return;
        if (cs.info.unread) {
            s.rev +%= 1;
            if (cs.info.thread != null) s.touchThreads(cs.info.parent);
        }
        cs.info.unread = false;
        cs.hold_unread = false;
        s.refreshGuildUnread(cs.info.guild);
        if (cs.info.last_message > cs.read_id) {
            cs.read_id = cs.info.last_message;
            s.rev +%= 1;
        }
        // Marcador: a última que já veio do servidor (a pendente não tem ID).
        var i = cs.messages.items.len;
        while (i > 0) {
            i -= 1;
            if (cs.messages.items[i].msg.id != 0) {
                if (cs.messages.items[i].msg.id > cs.read_id) {
                    cs.read_id = cs.messages.items[i].msg.id;
                    s.rev +%= 1;
                }
                return;
            }
        }
    }

    /// MESSAGE_ACK: lido até `message` (0 = até o fim). O eco atrasado de um
    /// ack nosso não volta o marcador; só o manual volta.
    pub fn applyAck(s: *Store, channel_id: Id, message: Id, manual: bool) void {
        if (message == 0) {
            s.rev +%= 1;
            return s.markRead(channel_id);
        }
        const cs = s.channel(channel_id) orelse return;
        const new_read = if (manual) message else @max(cs.read_id, message);
        const unread = cs.info.last_message > new_read;
        cs.hold_unread = manual and unread;
        if (new_read == cs.read_id and unread == cs.info.unread) return;
        if (read_debug and unread and !cs.info.unread) std.log.info("leitura: canal {d} (servidor {d}) acendeu: ack até {d}, última conhecida {d}, manual {}", .{ channel_id, cs.info.guild, message, cs.info.last_message, manual });
        cs.read_id = new_read;
        cs.info.unread = unread;
        s.refreshGuildUnread(cs.info.guild);
        s.rev +%= 1;
    }

    /// O ponto do servidor na barra: algum canal não lido e não silenciado.
    pub fn refreshGuildUnread(s: *Store, guild_id: Id) void {
        if (guild_id == 0) return;
        const g = s.guild(guild_id) orelse return;
        g.unread = false;
        for (s.channelsOf(guild_id)) |id| {
            const cs = s.channel(id) orelse continue;
            if (!cs.info.hasChat() or !cs.info.unread) continue;
            if (s.muted) |set| if (set.contains(id)) continue;
            g.unread = true;
            return;
        }
    }
};

test "menção numa thread: cargo que chega depois, @everyone e as supressões" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    const users = try c_alloc.alloc(types.User, 1);
    users[0] = .{ .id = 1, .name = try c_alloc.dupe(u8, "eu") };
    const chans = try c_alloc.alloc(types.Channel, 2);
    chans[0] = .{ .id = 10, .guild = 5, .name = try c_alloc.dupe(u8, "geral"), .topic = try c_alloc.dupe(u8, "") };
    chans[1] = .{ .id = 11, .guild = 5, .parent = 10, .name = try c_alloc.dupe(u8, "thread"), .topic = try c_alloc.dupe(u8, ""), .thread = .{} };
    try s.apply(.{ .ready = .{ .me = 1, .users = users, .guilds = try c_alloc.alloc(types.Guild, 0), .channels = chans, .voice = try c_alloc.alloc([2]Id, 0) } }, 0);
    try s.apply(.{ .message_create = .{ .id = 100, .channel = 11, .author = 2, .timestamp = 0, .content = try c_alloc.dupe(u8, "<@&77> olhem"), .mention_roles = try c_alloc.dupe(Id, &.{77}) } }, 0);
    try s.apply(.{ .message_create = .{ .id = 101, .channel = 11, .author = 2, .timestamp = 0, .content = try c_alloc.dupe(u8, "@here bora"), .mention_everyone = true } }, 0);
    try s.apply(.{ .message_create = .{ .id = 102, .channel = 11, .author = 2, .timestamp = 0, .content = try c_alloc.dupe(u8, "<@&77> sem marcar") } }, 0);
    const items = s.channel(11).?.messages.items;
    // Já sai calculado ao guardar (a conversa só lê).
    try std.testing.expect(items[1].mm_key != 0 and items[1].mm);
    try std.testing.expect(!s.mentionsMeCached(5, &items[0]));
    // Os nossos cargos chegam (READY ou GUILD_MEMBER_UPDATE): a menção vale.
    try s.apply(.{ .my_roles = .{ .guild = 5, .roles = try c_alloc.dupe(Id, &.{77}) } }, 0);
    try std.testing.expect(s.mentionsMeCached(5, &items[0]));
    // `<@&77>` no texto sem estar no `mention_roles`: não chama.
    try std.testing.expect(!s.mentionsMeCached(5, &items[2]));
    s.setSuppress(5, .{ .roles = true });
    try std.testing.expect(!s.mentionsMeCached(5, &items[0]) and s.mentionsMeCached(5, &items[1]));
    s.setSuppress(5, .{ .everyone = true });
    try std.testing.expect(s.mentionsMeCached(5, &items[0]) and !s.mentionsMeCached(5, &items[1]));
    s.setSuppress(5, .{});
    try std.testing.expect(s.mentionsMeCached(5, &items[1]) and s.suppress.count() == 0);
    // Editada para não chamar mais ninguém.
    try s.apply(.{ .message_update = .{ .channel = 11, .id = 101, .content = null, .mentions = .{} } }, 0);
    try std.testing.expect(!s.mentionsMeCached(5, &items[1]));
}

test "perfil do servidor: apelido e foto por servidor, parcial mantém, vazio e saída tiram" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    const users = try c_alloc.alloc(types.User, 1);
    users[0] = .{ .id = 2, .name = try c_alloc.dupe(u8, "ana.exe"), .avatar = try c_alloc.dupe(u8, "global") };
    try s.apply(.{ .ready = .{ .me = 1, .users = users, .guilds = try c_alloc.alloc(types.Guild, 0), .channels = try c_alloc.alloc(types.Channel, 0), .voice = try c_alloc.alloc([2]Id, 0) } }, 0);
    try std.testing.expectEqualStrings("ana.exe", s.nameIn(5, 2).?);
    try std.testing.expect(s.nameIn(5, 3) == null);

    const dup = struct {
        fn f(t: ?[]const u8) ?[]const u8 {
            return if (t) |x| std.heap.c_allocator.dupe(u8, x) catch null else null;
        }
    }.f;
    try s.apply(.{ .member_face = .{ .guild = 5, .user = 2, .face = .{ .nick = dup("Aninha"), .avatar = dup("guilds/5/users/2/avatars/x") } } }, 0);
    try std.testing.expectEqualStrings("Aninha", s.nameIn(5, 2).?);
    try std.testing.expectEqualStrings("guilds/5/users/2/avatars/x", s.face(5, 2).?.avatar.?);
    // Em outro servidor e em DM (0), o nome global.
    try std.testing.expectEqualStrings("ana.exe", s.nameIn(6, 2).?);
    try std.testing.expectEqualStrings("ana.exe", s.nameIn(0, 2).?);
    const gen = s.nickGen(5);
    try std.testing.expect(gen != 0 and s.nickGen(6) == 0);
    // O mesmo apelido de novo, ou só a foto mudando: a medida das mensagens vale.
    try s.apply(.{ .member_face = .{ .guild = 5, .user = 2, .face = .{ .nick = dup("Aninha"), .avatar = dup("guilds/5/users/2/avatars/y") } } }, 0);
    try std.testing.expectEqual(gen, s.nickGen(5));
    try std.testing.expectEqualStrings("guilds/5/users/2/avatars/y", s.face(5, 2).?.avatar.?);
    // Um GUILD_MEMBER_UPDATE parcial (sem `nick`, foto tirada): o apelido fica.
    try s.apply(.{ .member_face = .{ .guild = 5, .user = 2, .keep_nick = true } }, 0);
    try std.testing.expectEqualStrings("Aninha", s.nameIn(5, 2).?);
    try std.testing.expect(s.face(5, 2).?.avatar == null);
    try std.testing.expectEqual(gen, s.nickGen(5));
    // Tirou o apelido também: some, e só a geração do servidor 5 muda.
    try s.apply(.{ .member_face = .{ .guild = 5, .user = 2, .keep_avatar = true } }, 0);
    try std.testing.expect(s.face(5, 2) == null);
    try std.testing.expect(s.nickGen(5) != gen and s.nickGen(6) == 0);
    // Sair do servidor (alguém ou nós) tira o que era de lá.
    try s.apply(.{ .member_face = .{ .guild = 6, .user = 2, .face = .{ .nick = dup("Ana no 6") } } }, 0);
    try std.testing.expectEqualStrings("Ana no 6", s.nameIn(6, 2).?);
    try s.apply(.{ .member_remove = .{ .guild = 6, .user = 2 } }, 0);
    try std.testing.expect(s.face(6, 2) == null);
    try s.apply(.{ .member_face = .{ .guild = 7, .user = 2, .face = .{ .nick = dup("Ana no 7") } } }, 0);
    try s.apply(.{ .guild_delete = 7 }, 0);
    try std.testing.expect(s.face(7, 2) == null);
    try std.testing.expectEqual(@as(u32, 0), s.faces.count());
}

test "limite de mensagens por canal libera as antigas" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    s.max_messages = 3;

    const users = try c_alloc.alloc(types.User, 1);
    users[0] = .{ .id = 1, .name = try c_alloc.dupe(u8, "eu") };
    const guilds = try c_alloc.alloc(types.Guild, 0);
    const chans = try c_alloc.alloc(types.Channel, 1);
    chans[0] = .{ .id = 10, .guild = 5, .name = try c_alloc.dupe(u8, "geral"), .topic = try c_alloc.dupe(u8, "") };
    const voice = try c_alloc.alloc([2]Id, 0);
    try s.apply(.{ .ready = .{ .me = 1, .users = users, .guilds = guilds, .channels = chans, .voice = voice } }, 0);

    var i: u64 = 0;
    while (i < 5) : (i += 1) {
        const content = try c_alloc.dupe(u8, "oi");
        try s.apply(.{ .message_create = .{ .id = 100 + i, .channel = 10, .author = 2, .timestamp = 0, .content = content } }, 0);
    }
    const cs = s.channel(10).?;
    try std.testing.expectEqual(@as(usize, 3), cs.messages.items.len);
    try std.testing.expectEqual(@as(Id, 102), cs.messages.items[0].msg.id);
}

test "passando do teto de mensagens, sai a conversa esquecida há mais tempo" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    s.message_budget = 3;
    const users = try c_alloc.alloc(types.User, 1);
    users[0] = .{ .id = 1, .name = try c_alloc.dupe(u8, "eu") };
    const guilds = try c_alloc.alloc(types.Guild, 0);
    const chans = try c_alloc.alloc(types.Channel, 2);
    chans[0] = .{ .id = 10, .guild = 5, .name = try c_alloc.dupe(u8, "velho"), .topic = try c_alloc.dupe(u8, "") };
    chans[1] = .{ .id = 20, .guild = 5, .name = try c_alloc.dupe(u8, "aberto"), .topic = try c_alloc.dupe(u8, "") };
    try s.apply(.{ .ready = .{ .me = 1, .users = users, .guilds = guilds, .channels = chans, .voice = try c_alloc.alloc([2]Id, 0) } }, 0);
    for ([_]Id{ 10, 10, 20, 20 }, 0..) |ch, i| {
        try s.apply(.{ .message_create = .{ .id = 100 + i, .channel = ch, .author = 2, .timestamp = 0, .content = try c_alloc.dupe(u8, "oi") } }, 0);
    }
    const velho = s.channel(10).?;
    const aberto = s.channel(20).?;
    velho.seen_ms = 0;
    // O que apareceu há menos de 30 s não sai.
    aberto.seen_ms = 50_000;
    s.enforceBudget(60_000);
    try std.testing.expectEqual(@as(usize, 0), velho.messages.items.len);
    try std.testing.expectEqual(History.none, velho.history);
    try std.testing.expectEqual(@as(usize, 2), aberto.messages.items.len);
}

test "READY repetido funde estado e CHANNEL/GUILD_DELETE limpam" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();

    const us1 = try c_alloc.alloc(types.User, 1);
    us1[0] = .{ .id = 1, .name = try c_alloc.dupe(u8, "eu") };
    const g1 = try c_alloc.alloc(types.Guild, 1);
    g1[0] = .{ .id = 5, .name = try c_alloc.dupe(u8, "g"), .acronym = try c_alloc.dupe(u8, "G") };
    const c1 = try c_alloc.alloc(types.Channel, 1);
    c1[0] = .{ .id = 10, .guild = 5, .name = try c_alloc.dupe(u8, "geral"), .topic = try c_alloc.dupe(u8, "") };
    try s.apply(.{ .ready = .{ .me = 1, .users = us1, .guilds = g1, .channels = c1, .voice = try c_alloc.alloc([2]Id, 0) } }, 0);
    try s.apply(.{ .message_create = .{
        .id = 100,
        .channel = 10,
        .author = 2,
        .timestamp = 0,
        .content = try c_alloc.dupe(u8, "oi"),
    } }, 0);

    // Uma segunda sessão manda o mesmo servidor/canal + um canal novo.
    const us2 = try c_alloc.alloc(types.User, 1);
    us2[0] = .{ .id = 1, .name = try c_alloc.dupe(u8, "eu") };
    const g2 = try c_alloc.alloc(types.Guild, 1);
    g2[0] = .{ .id = 5, .name = try c_alloc.dupe(u8, "g"), .acronym = try c_alloc.dupe(u8, "G") };
    const c2 = try c_alloc.alloc(types.Channel, 2);
    c2[0] = .{ .id = 10, .guild = 5, .name = try c_alloc.dupe(u8, "geral"), .topic = try c_alloc.dupe(u8, "") };
    c2[1] = .{ .id = 11, .guild = 5, .name = try c_alloc.dupe(u8, "novo"), .topic = try c_alloc.dupe(u8, "") };
    try s.apply(.{ .ready = .{ .me = 1, .users = us2, .guilds = g2, .channels = c2, .voice = try c_alloc.alloc([2]Id, 0) } }, 0);

    try std.testing.expectEqual(@as(usize, 1), s.guilds.items.len);
    try std.testing.expectEqual(@as(usize, 2), s.channelsOf(5).len);
    try std.testing.expectEqual(@as(usize, 1), s.channel(10).?.messages.items.len);

    try s.apply(.{ .channel_delete = 11 }, 0);
    try std.testing.expect(s.channel(11) == null);
    try std.testing.expectEqual(@as(usize, 1), s.channelsOf(5).len);

    try s.apply(.{ .guild_delete = 5 }, 0);
    try std.testing.expect(s.channel(10) == null);
    try std.testing.expectEqual(@as(usize, 0), s.guilds.items.len);
}

test "presença, atividade e troca de nome não vazam" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();

    const us = try c_alloc.alloc(types.User, 1);
    us[0] = .{ .id = 1, .name = try c_alloc.dupe(u8, "eu") };
    try s.apply(.{ .ready = .{
        .me = 1,
        .users = us,
        .guilds = try c_alloc.alloc(types.Guild, 0),
        .channels = try c_alloc.alloc(types.Channel, 0),
        .voice = try c_alloc.alloc([2]Id, 0),
    } }, 0);

    try s.apply(.{ .presence_update = .{
        .user = 1,
        .status = .online,
        .activity = try c_alloc.dupe(u8, "Jogando X"),
    } }, 0);
    try std.testing.expectEqualStrings("Jogando X", s.user(1).?.activity.?);

    try s.apply(.{ .presence_update = .{ .user = 1, .status = .idle, .activity = "" } }, 0);
    try std.testing.expect(s.user(1).?.activity == null);

    try s.apply(.{ .user_update = .{
        .id = 1,
        .name = try c_alloc.dupe(u8, "novo"),
        .role = 2,
        .status = .offline,
    } }, 0);
    try std.testing.expectEqualStrings("novo", s.user(1).?.name);
    try std.testing.expectEqual(types.Status.idle, s.user(1).?.status);
}

test "mensagem pendente é confirmada pelo nonce" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    const chans = try c_alloc.alloc(types.Channel, 1);
    chans[0] = .{ .id = 10, .guild = 5, .name = try c_alloc.dupe(u8, "g"), .topic = try c_alloc.dupe(u8, "") };
    try s.apply(.{ .ready = .{ .me = 1, .users = try c_alloc.alloc(types.User, 0), .guilds = try c_alloc.alloc(types.Guild, 0), .channels = chans, .voice = try c_alloc.alloc([2]Id, 0) } }, 0);

    try s.addPending(10, "olá", 77, 0, 0, &.{});
    try std.testing.expect(s.channel(10).?.messages.items[0].pending);
    try s.apply(.{ .message_create = .{ .id = 5, .channel = 10, .author = 1, .timestamp = 0, .content = try c_alloc.dupe(u8, "olá"), .nonce = 77 } }, 0);
    const cs = s.channel(10).?;
    try std.testing.expectEqual(@as(usize, 1), cs.messages.items.len);
    try std.testing.expect(!cs.messages.items[0].pending);
}

test "reações, edição e exclusão" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    const chans = try c_alloc.alloc(types.Channel, 1);
    chans[0] = .{ .id = 10, .guild = 5, .name = try c_alloc.dupe(u8, "g"), .topic = try c_alloc.dupe(u8, "") };
    try s.apply(.{ .ready = .{ .me = 1, .users = try c_alloc.alloc(types.User, 0), .guilds = try c_alloc.alloc(types.Guild, 0), .channels = chans, .voice = try c_alloc.alloc([2]Id, 0) } }, 0);
    try s.apply(.{ .message_create = .{ .id = 7, .channel = 10, .author = 2, .timestamp = 0, .content = try c_alloc.dupe(u8, "oi") } }, 0);

    const r = types.Reaction.init("👍");
    try s.apply(.{ .reaction = .{ .channel = 10, .id = 7, .emoji = r, .user = 2, .add = true } }, 0);
    try s.apply(.{ .reaction = .{ .channel = 10, .id = 7, .emoji = r, .user = 1, .add = true } }, 0);
    const m = s.find(s.channel(10).?, 7).?;
    try std.testing.expectEqual(@as(u16, 2), m.reactionSlice()[0].count);
    try std.testing.expect(m.reactionSlice()[0].me);

    try s.editLocal(10, 7, "editado **agora**", null);
    try std.testing.expect(m.msg.edited);
    try std.testing.expectEqualStrings("editado **agora**", m.msg.content);

    try s.apply(.{ .message_delete = .{ .channel = 10, .id = 7 } }, 0);
    try std.testing.expectEqual(@as(usize, 0), s.channel(10).?.messages.items.len);
}

test "hora da edição: a do Discord vale; sem ela, a de agora; fixar não é edição" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    _ = try testStore(&s);
    try s.apply(.{ .message_create = .{ .id = 7, .channel = 10, .author = 2, .timestamp = 0, .content = try c_alloc.dupe(u8, "v0") } }, 0);
    const m = s.find(s.channel(10).?, 7).?;
    try std.testing.expectEqual(@as(u32, 0), m.msg.edited_at);
    // Editada sem a hora (a nossa, antes da resposta do Discord): a de agora.
    try s.apply(.{ .message_update = .{ .channel = 10, .id = 7, .content = try c_alloc.dupe(u8, "v1") } }, 1_797_000_000_500);
    try std.testing.expect(m.msg.edited);
    try std.testing.expectEqual(@as(u32, 1_797_000_000), m.msg.edited_at);
    // A do Discord chega e fica no lugar.
    try s.apply(.{ .message_update = .{ .channel = 10, .id = 7, .content = try c_alloc.dupe(u8, "v1"), .edited_at = 1_797_000_042 } }, 1_797_000_060_000);
    try std.testing.expectEqual(@as(u32, 1_797_000_042), m.msg.edited_at);
    // Fixar manda o mesmo texto, sem hora: não mexe.
    try s.apply(.{ .message_update = .{ .channel = 10, .id = 7, .content = try c_alloc.dupe(u8, "v1"), .pinned = true } }, 1_797_000_999_000);
    try std.testing.expectEqual(@as(u32, 1_797_000_042), m.msg.edited_at);
}

test "edições: o texto de antes das 3 últimas, sem repetir o mesmo, e desligado não guarda" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    _ = try testStore(&s);
    try s.apply(.{ .message_create = .{ .id = 7, .channel = 10, .author = 2, .timestamp = 0, .content = try c_alloc.dupe(u8, "v0") } }, 0);
    const m = s.find(s.channel(10).?, 7).?;
    try std.testing.expect(m.edicoes == null);
    const textos = [_][]const u8{ "v1", "v1", "v2", "v3", "v4" };
    for (textos) |t| try s.apply(.{ .message_update = .{ .channel = 10, .id = 7, .content = try c_alloc.dupe(u8, t) } }, 0);
    // O "v1" repetido (fixar manda o texto igual) não é edição; das quatro, ficam as três últimas.
    const e = m.edicoes.?;
    try std.testing.expectEqual(@as(u8, 3), e.n);
    try std.testing.expectEqualStrings("v1", e.slice()[0]);
    try std.testing.expectEqualStrings("v2", e.slice()[1]);
    try std.testing.expectEqualStrings("v3", e.slice()[2]);
    try std.testing.expectEqualStrings("v4", m.msg.content);
    // Desligado: a mensagem nova editada fica como hoje.
    s.keep_edits = false;
    try s.apply(.{ .message_create = .{ .id = 8, .channel = 10, .author = 2, .timestamp = 0, .content = try c_alloc.dupe(u8, "a") } }, 0);
    try s.apply(.{ .message_update = .{ .channel = 10, .id = 8, .content = try c_alloc.dupe(u8, "b") } }, 0);
    const m8 = s.find(s.channel(10).?, 8).?;
    try std.testing.expect(m8.edicoes == null and m8.msg.edited);
    // Apagar solta o bloco (o alocador do teste confere).
    try s.apply(.{ .message_delete = .{ .channel = 10, .id = 7 } }, 0);
}

test "anexos: a lista inteira do Discord tira o arquivo; só imagens de link juntam" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    _ = try testStore(&s);
    const atts = try c_alloc.alloc(types.Attachment, 2);
    atts[0] = .{ .url = try c_alloc.dupe(u8, "https://cdn/a.png"), .filename = try c_alloc.dupe(u8, "a.png"), .id = 11 };
    atts[1] = .{ .url = try c_alloc.dupe(u8, "https://cdn/b.png"), .filename = try c_alloc.dupe(u8, "b.png"), .id = 22 };
    try s.apply(.{ .message_create = .{ .id = 7, .channel = 10, .author = 2, .timestamp = 0, .content = try c_alloc.dupe(u8, "oi"), .attachments = atts } }, 0);
    const m = s.find(s.channel(10).?, 7).?;
    // A prévia de um link chegando depois: os dois arquivos ficam, a imagem entra.
    const prev = try c_alloc.alloc(types.Attachment, 1);
    prev[0] = .{ .url = try c_alloc.dupe(u8, "https://media/x.png"), .filename = try c_alloc.dupe(u8, "x.png"), .embed = true };
    try s.apply(.{ .message_update = .{ .channel = 10, .id = 7, .content = null, .attachments = prev } }, 0);
    try std.testing.expectEqual(@as(usize, 3), m.msg.attachments.len);
    // Tiraram os dois arquivos (o campo veio, só com a imagem do link): só ela fica.
    const so = try c_alloc.alloc(types.Attachment, 1);
    so[0] = .{ .url = try c_alloc.dupe(u8, "https://media/x.png"), .filename = try c_alloc.dupe(u8, "x.png"), .embed = true };
    try s.apply(.{ .message_update = .{ .channel = 10, .id = 7, .content = null, .attachments = so, .atts_full = true } }, 0);
    try std.testing.expectEqual(@as(usize, 1), m.msg.attachments.len);
    try std.testing.expect(m.msg.attachments[0].embed);
}

test "apelido de amigo: aparece fora dos servidores e sai com a amizade" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    _ = try testStore(&s);
    const u: Id = 2;
    try s.apply(.{ .user_upsert = .{ .id = u, .name = try c_alloc.dupe(u8, "bia") } }, 0);
    const antes = s.nameIn(0, u).?;
    try s.apply(.{ .relationship = .{ .user = u, .kind = .friend, .nickname = try c_alloc.dupe(u8, "Bibi") } }, 0);
    try std.testing.expectEqualStrings("Bibi", s.nameIn(0, u).?);
    try std.testing.expectEqualStrings("Bibi", s.friendNick(u).?);
    // Num servidor, o nome de lá continua.
    try std.testing.expectEqualStrings(antes, s.nameIn(5, u).?);
    // Tirou o apelido (o RELATIONSHIP_UPDATE vem com `nickname` null).
    try s.apply(.{ .relationship = .{ .user = u, .kind = .friend } }, 0);
    try std.testing.expect(s.friendNick(u) == null);
    try std.testing.expectEqualStrings(antes, s.nameIn(0, u).?);
    // Desfez a amizade: o apelido não fica (nem o que viesse junto).
    try s.apply(.{ .relationship = .{ .user = u, .kind = .friend, .nickname = try c_alloc.dupe(u8, "Bibi") } }, 0);
    try s.apply(.{ .relationship = .{ .user = u, .kind = .blocked, .nickname = try c_alloc.dupe(u8, "x") } }, 0);
    try std.testing.expect(s.friendNick(u) == null);
}

fn pollStore(s: *Store) !void {
    const c_alloc = std.heap.c_allocator;
    const chans = try c_alloc.alloc(types.Channel, 1);
    chans[0] = .{ .id = 10, .guild = 5, .name = try c_alloc.dupe(u8, "g"), .topic = try c_alloc.dupe(u8, "") };
    try s.apply(.{ .ready = .{ .me = 1, .users = try c_alloc.alloc(types.User, 0), .guilds = try c_alloc.alloc(types.Guild, 0), .channels = chans, .voice = try c_alloc.alloc([2]Id, 0) } }, 0);
    try s.apply(.{ .message_create = .{ .id = 7, .channel = 10, .author = 2, .timestamp = 0, .content = try c_alloc.dupe(u8, "oi") } }, 0);
}

test "reações num bloco próprio: só a mensagem com reação paga, e o bloco sai junto com ela" {
    const c_alloc = std.heap.c_allocator;
    // A lista guarda uma StoredMessage por mensagem: as reações fora dela (antes eram 384 bytes
    // de oito reações em cada uma, quase sempre vazias).
    try std.testing.expect(@sizeOf(StoredMessage) <= 288);
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    const chans = try c_alloc.alloc(types.Channel, 1);
    chans[0] = .{ .id = 10, .guild = 5, .name = try c_alloc.dupe(u8, "g"), .topic = try c_alloc.dupe(u8, "") };
    try s.apply(.{ .ready = .{ .me = 1, .users = try c_alloc.alloc(types.User, 0), .guilds = try c_alloc.alloc(types.Guild, 0), .channels = chans, .voice = try c_alloc.alloc([2]Id, 0) } }, 0);
    try s.apply(.{ .message_create = .{ .id = 7, .channel = 10, .author = 2, .timestamp = 0, .content = try c_alloc.dupe(u8, "oi") } }, 0);
    try s.apply(.{ .message_create = .{ .id = 8, .channel = 10, .author = 2, .timestamp = 0, .content = try c_alloc.dupe(u8, "sem reação") } }, 0);
    const emojis = [_][]const u8{ "👍", "😂", "❤️", "🔥", "😭", "👀", "🎉", "💀", "🙏" };
    for (emojis) |e| try s.apply(.{ .reaction = .{ .channel = 10, .id = 7, .emoji = types.Reaction.init(e), .user = 2, .add = true } }, 0);
    const cs = s.channel(10).?;
    const m = s.find(cs, 7).?;
    // Até oito, como antes: a nona não entra.
    try std.testing.expectEqual(@as(usize, StoredMessage.max_reactions), m.reactionSlice().len);
    for (m.reactionSlice()) |r| try std.testing.expect(!std.mem.eql(u8, r.text(), "🙏"));
    try std.testing.expect(s.find(cs, 8).?.reacoes == null);
    // Tirar uma do meio mantém a ordem das outras.
    try s.apply(.{ .reaction_clear = .{ .channel = 10, .id = 7, .emoji = types.Reaction.init("😂") } }, 0);
    try std.testing.expectEqual(@as(usize, 7), m.reactionSlice().len);
    try std.testing.expectEqualStrings("👍", m.reactionSlice()[0].text());
    try std.testing.expectEqualStrings("❤️", m.reactionSlice()[1].text());
    // Apagada, a mensagem leva o bloco (o alocador do teste acusa se sobrar).
    try s.apply(.{ .message_delete = .{ .channel = 10, .id = 7 } }, 0);
    try std.testing.expect(s.find(cs, 7) == null);
}

test "conversa fora da tela há 30 s fica com a lista de mensagens do tamanho exato" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    const chans = try c_alloc.alloc(types.Channel, 2);
    chans[0] = .{ .id = 10, .guild = 5, .name = try c_alloc.dupe(u8, "a"), .topic = try c_alloc.dupe(u8, "") };
    chans[1] = .{ .id = 11, .guild = 5, .name = try c_alloc.dupe(u8, "b"), .topic = try c_alloc.dupe(u8, "") };
    try s.apply(.{ .ready = .{ .me = 1, .users = try c_alloc.alloc(types.User, 0), .guilds = try c_alloc.alloc(types.Guild, 0), .channels = chans, .voice = try c_alloc.alloc([2]Id, 0) } }, 0);
    // Ao vivo, uma por uma: a lista cresce com folga.
    for (0..45) |i| {
        try s.apply(.{ .message_create = .{ .id = 100 + i, .channel = 10, .author = 2, .timestamp = 0, .content = try c_alloc.dupe(u8, "x") } }, 0);
        try s.apply(.{ .message_create = .{ .id = 200 + i, .channel = 11, .author = 2, .timestamp = 0, .content = try c_alloc.dupe(u8, "y") } }, 0);
    }
    const a = s.channel(10).?;
    const b = s.channel(11).?;
    try std.testing.expect(a.messages.capacity > a.messages.items.len + 4);
    // A 10 apareceu na tela agora; a 11, há um minuto.
    a.seen_ms = 60_000;
    b.seen_ms = 0;
    s.enforceBudget(60_000);
    try std.testing.expectEqual(b.messages.items.len, b.messages.capacity);
    try std.testing.expectEqual(@as(usize, 45), b.messages.items.len);
    try std.testing.expect(a.messages.capacity > a.messages.items.len + 4);
    try std.testing.expectEqualStrings("y", b.messages.items[44].msg.content);
}

test "super reações contam à parte e não mexem no nosso voto normal" {
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    try pollStore(&s);
    var burst = types.Reaction.init("🔥");
    burst.burst = 1;
    try s.apply(.{ .reaction = .{ .channel = 10, .id = 7, .emoji = burst, .user = 1, .add = true } }, 0);
    try s.apply(.{ .reaction = .{ .channel = 10, .id = 7, .emoji = types.Reaction.init("🔥"), .user = 1, .add = true } }, 0);
    const m = s.find(s.channel(10).?, 7).?;
    try std.testing.expectEqual(@as(u16, 2), m.reactionSlice()[0].count);
    try std.testing.expectEqual(@as(u16, 1), m.reactionSlice()[0].burst);
    try std.testing.expect(m.reactionSlice()[0].me);
    try std.testing.expect(m.reactionSlice()[0].me_burst);
    try s.apply(.{ .reaction = .{ .channel = 10, .id = 7, .emoji = burst, .user = 1, .add = false } }, 0);
    try std.testing.expectEqual(@as(u16, 1), m.reactionSlice()[0].count);
    try std.testing.expectEqual(@as(u16, 0), m.reactionSlice()[0].burst);
    try std.testing.expect(m.reactionSlice()[0].me);
    try std.testing.expect(!m.reactionSlice()[0].me_burst);
}

test "super reações: o eco da nossa não conta duas vezes, a de outro guarda a cor" {
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    try pollStore(&s);
    var burst = types.Reaction.init("⭐");
    burst.burst = 1;
    burst.burst_rgb = 0xf0ca59;
    // A nossa (o gateway manda de volta a mesma: só a primeira conta).
    try s.apply(.{ .reaction = .{ .channel = 10, .id = 7, .emoji = burst, .user = 1, .add = true } }, 0);
    try s.apply(.{ .reaction = .{ .channel = 10, .id = 7, .emoji = burst, .user = 1, .add = true } }, 0);
    const m = s.find(s.channel(10).?, 7).?;
    const r = &m.reactionSlice()[0];
    try std.testing.expectEqual(@as(u16, 1), r.count);
    try std.testing.expectEqual(@as(u16, 1), r.burst);
    try std.testing.expect(r.me_burst and !r.me);
    try std.testing.expectEqual(@as(u32, 0xf0ca59), r.burst_rgb);
    // A de outra pessoa soma, sem mexer na nossa marca.
    try s.apply(.{ .reaction = .{ .channel = 10, .id = 7, .emoji = burst, .user = 2, .add = true } }, 0);
    try std.testing.expectEqual(@as(u16, 2), m.reactionSlice()[0].burst);
    // Tirar a nossa duas vezes (o clique e o eco) tira uma só.
    try s.apply(.{ .reaction = .{ .channel = 10, .id = 7, .emoji = burst, .user = 1, .add = false } }, 0);
    try s.apply(.{ .reaction = .{ .channel = 10, .id = 7, .emoji = burst, .user = 1, .add = false } }, 0);
    try std.testing.expectEqual(@as(u16, 1), m.reactionSlice()[0].burst);
    try std.testing.expectEqual(@as(u16, 1), m.reactionSlice()[0].count);
    try std.testing.expect(!m.reactionSlice()[0].me_burst);
}

test "enquete: chega à parte, conta os votos e some com a mensagem" {
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    try pollStore(&s);
    const p = try polls_mod.create();
    p.n = 2;
    p.answers[0].id = 1;
    p.answers[1].id = 2;
    p.known = true;
    try p.setTexts("?", &.{ "a", "b" });
    const m = s.find(s.channel(10).?, 7).?;
    m.layout_w = 100;
    try s.apply(.{ .poll = .{ .channel = 10, .id = 7, .poll = p } }, 0);
    try std.testing.expect(m.layout_w < 0);
    try s.apply(.{ .poll_vote = .{ .channel = 10, .id = 7, .user = 2, .answer = 2, .add = true } }, 0);
    try s.apply(.{ .poll_vote = .{ .channel = 10, .id = 7, .user = 1, .answer = 1, .add = true } }, 0);
    try s.apply(.{ .poll_vote = .{ .channel = 10, .id = 7, .user = 1, .answer = 1, .add = true } }, 0);
    const got = s.polls.get(7).?;
    try std.testing.expectEqual(@as(u32, 1), got.answers[0].count);
    try std.testing.expect(got.answers[0].me and !got.answers[1].me);
    try std.testing.expectEqual(@as(u32, 2), got.total());
    try s.apply(.{ .message_delete = .{ .channel = 10, .id = 7 } }, 0);
    try std.testing.expect(s.polls.get(7) == null);
}

test "lista de pessoas: só as páginas do pedido atual" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    s.people.req = 3;
    s.people.state = .loading;
    const old = try c_alloc.alloc(Id, 1);
    old[0] = 9;
    try s.apply(.{ .people_page = .{ .req = 2, .users = old } }, 0);
    try std.testing.expectEqual(@as(usize, 0), s.people.users.items.len);
    const page = try c_alloc.alloc(Id, people_page);
    for (page, 0..) |*u, i| u.* = 100 + i;
    try s.apply(.{ .people_page = .{ .req = 3, .users = page } }, 0);
    try std.testing.expect(s.people.state == .loaded and s.people.more);
    const last = try c_alloc.alloc(Id, 2);
    last[0] = 200;
    last[1] = 201;
    try s.apply(.{ .people_page = .{ .req = 3, .users = last } }, 0);
    try std.testing.expectEqual(@as(usize, people_page + 2), s.people.users.items.len);
    try std.testing.expect(!s.people.more);
    try s.apply(.{ .people_page = .{ .req = 3, .ok = false } }, 0);
    try std.testing.expect(s.people.state == .failed);
}

test "fixadas em páginas: a seguinte vai no fim, sem repetir" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    try pollStore(&s);
    const one = try c_alloc.alloc(types.Message, 1);
    one[0] = .{ .id = 50, .channel = 10, .author = 2, .timestamp = 0, .content = try c_alloc.dupe(u8, "a") };
    try s.apply(.{ .pins = .{ .channel = 10, .messages = one, .more = true, .cursor = envio.PinCursor.init("2026-01-01T00:00:00+00:00") } }, 0);
    const pl = s.pins.getPtr(10).?;
    try std.testing.expect(pl.more and pl.state == .loaded);
    try std.testing.expectEqualStrings("2026-01-01T00:00:00+00:00", pl.cursor.slice());
    // Página seguinte sem ter pedido: ignorada.
    const stray = try c_alloc.alloc(types.Message, 1);
    stray[0] = .{ .id = 51, .channel = 10, .author = 2, .timestamp = 0, .content = try c_alloc.dupe(u8, "b") };
    try s.apply(.{ .pins = .{ .channel = 10, .messages = stray, .older = true } }, 0);
    try std.testing.expectEqual(@as(usize, 1), pl.items.items.len);
    pl.more_state = .loading;
    const two = try c_alloc.alloc(types.Message, 2);
    two[0] = .{ .id = 50, .channel = 10, .author = 2, .timestamp = 0, .content = try c_alloc.dupe(u8, "a") };
    two[1] = .{ .id = 52, .channel = 10, .author = 2, .timestamp = 0, .content = try c_alloc.dupe(u8, "c") };
    try s.apply(.{ .pins = .{ .channel = 10, .messages = two, .older = true } }, 0);
    try std.testing.expectEqual(@as(usize, 2), pl.items.items.len);
    try std.testing.expectEqual(@as(Id, 52), pl.items.items[1].msg.id);
    try std.testing.expect(!pl.more and pl.more_state == .none);
}

test "opções da pendente somem quando ela é confirmada ou descartada" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    try pollStore(&s);
    try s.outbox.put(s.gpa, 77, .{ .silent = true }, &.{});
    try s.outbox.put(s.gpa, 78, .{ .no_embeds = true }, &.{});
    try s.addPending(10, "a", 77, 0, 0, &.{});
    try s.addPending(10, "b", 78, 0, 0, &.{});
    try s.apply(.{ .message_create = .{ .id = 90, .channel = 10, .author = 1, .timestamp = 0, .content = try c_alloc.dupe(u8, "a"), .nonce = 77 } }, 0);
    try std.testing.expect(s.outbox.get(77) == null and s.outbox.get(78) != null);
    s.discardPending(10, 78);
    try std.testing.expect(s.outbox.get(78) == null);
}

fn testMsgs(ids: []const Id, channel: Id) ![]types.Message {
    const c_alloc = std.heap.c_allocator;
    const out = try c_alloc.alloc(types.Message, ids.len);
    for (ids, out) |id, *m| m.* = .{ .id = id, .channel = channel, .author = 2, .timestamp = @intCast(id), .content = try c_alloc.dupe(u8, "x") };
    return out;
}

test "cache do disco aparece na hora e o histórico funde sem pular" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    const chans = try c_alloc.alloc(types.Channel, 1);
    chans[0] = .{ .id = 10, .guild = 5, .name = try c_alloc.dupe(u8, "g"), .topic = try c_alloc.dupe(u8, "") };
    try s.apply(.{ .ready = .{ .me = 1, .users = try c_alloc.alloc(types.User, 0), .guilds = try c_alloc.alloc(types.Guild, 0), .channels = chans, .voice = try c_alloc.alloc([2]Id, 0) } }, 0);
    const cs = s.channel(10).?;
    cs.history = .loading;

    // Cache: 100..105. Uma ao vivo (104, repetida) chegou antes de abrir.
    try s.apply(.{ .message_create = .{ .id = 104, .channel = 10, .author = 2, .timestamp = 0, .content = try c_alloc.dupe(u8, "ao vivo") } }, 0);
    const cached = try testMsgs(&.{ 100, 101, 102, 103, 104, 105 }, 10);
    defer c_alloc.free(cached);
    try s.loadCached(cs, cached, &.{});
    try std.testing.expect(cs.cached and cs.history == .loaded);
    try std.testing.expectEqual(@as(usize, 6), cs.messages.items.len);
    try std.testing.expect(cs.messages.items[0].from_cache);

    // Página do servidor 103..108: as do cache antes de 103 ficam, o resto troca.
    try s.apply(.{ .history = .{ .channel = 10, .messages = try testMsgs(&.{ 103, 104, 105, 106, 107, 108 }, 10) } }, 0);
    try std.testing.expect(!cs.cached);
    const ids = [_]Id{ 100, 101, 102, 103, 104, 105, 106, 107, 108 };
    try std.testing.expectEqual(ids.len, cs.messages.items.len);
    for (ids, cs.messages.items) |id, m| try std.testing.expectEqual(id, m.msg.id);
    try std.testing.expect(cs.messages.items[0].from_cache and !cs.messages.items[3].from_cache);

    // Mais antigas depois disso não apagam as do cache que ficaram.
    try s.apply(.{ .history = .{ .channel = 10, .messages = try testMsgs(&.{ 90, 91 }, 10), .older = true } }, 0);
    try std.testing.expectEqual(ids.len + 2, cs.messages.items.len);
    try std.testing.expectEqual(@as(Id, 100), cs.messages.items[2].msg.id);
}

test "cache sem encostar no histórico é trocado; sem rede, fica" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    const chans = try c_alloc.alloc(types.Channel, 1);
    chans[0] = .{ .id = 10, .guild = 5, .name = try c_alloc.dupe(u8, "g"), .topic = try c_alloc.dupe(u8, "") };
    try s.apply(.{ .ready = .{ .me = 1, .users = try c_alloc.alloc(types.User, 0), .guilds = try c_alloc.alloc(types.Guild, 0), .channels = chans, .voice = try c_alloc.alloc([2]Id, 0) } }, 0);
    const cs = s.channel(10).?;
    const cached = try testMsgs(&.{ 1, 2, 3 }, 10);
    defer c_alloc.free(cached);
    try s.loadCached(cs, cached, &.{});
    // Pedido falhou (página vazia, "pode ter mais"): o cache continua.
    try s.apply(.{ .history = .{ .channel = 10, .messages = &.{} } }, 0);
    try std.testing.expect(cs.cached);
    try std.testing.expectEqual(@as(usize, 3), cs.messages.items.len);
    // Página bem mais nova, sem encostar: o cache sai inteiro.
    try s.apply(.{ .history = .{ .channel = 10, .messages = try testMsgs(&.{ 50, 51 }, 10) } }, 0);
    try std.testing.expectEqual(@as(usize, 2), cs.messages.items.len);
    try std.testing.expectEqual(@as(Id, 50), cs.messages.items[0].msg.id);
}

fn testStore(s: *Store) !*ChannelState {
    const c_alloc = std.heap.c_allocator;
    const chans = try c_alloc.alloc(types.Channel, 1);
    chans[0] = .{ .id = 10, .guild = 5, .name = try c_alloc.dupe(u8, "g"), .topic = try c_alloc.dupe(u8, "") };
    try s.apply(.{ .ready = .{ .me = 1, .users = try c_alloc.alloc(types.User, 0), .guilds = try c_alloc.alloc(types.Guild, 0), .channels = chans, .voice = try c_alloc.alloc([2]Id, 0) } }, 0);
    return s.channel(10).?;
}

test "histórico que falhou não finge conversa vazia" {
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    const cs = try testStore(&s);
    cs.history = .loading;
    try s.apply(.{ .history = .{ .channel = 10, .messages = &.{} } }, 0);
    try std.testing.expectEqual(History.failed, cs.history);
    // Vazia de verdade (o Discord disse que acabou).
    cs.history = .loading;
    try s.apply(.{ .history = .{ .channel = 10, .messages = &.{}, .more = false } }, 0);
    try std.testing.expectEqual(History.loaded, cs.history);
    try s.apply(.{ .history = .{ .channel = 10, .messages = try testMsgs(&.{ 5, 6 }, 10), .more = true } }, 0);
    // Falha ao buscar de novo ou as antigas: o que está na tela fica.
    try s.apply(.{ .history = .{ .channel = 10, .messages = &.{} } }, 0);
    try std.testing.expectEqual(@as(usize, 2), cs.messages.items.len);
    try std.testing.expectEqual(History.loaded, cs.history);
    cs.older = .loading;
    try s.apply(.{ .history = .{ .channel = 10, .messages = &.{}, .older = true } }, 1000);
    try std.testing.expect(cs.older == .idle);
    try std.testing.expect(cs.older_retry_ms > 1000);
}

test "envio que falhou fica marcado e a busca continua achando as outras" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    const cs = try testStore(&s);
    cs.history = .loading;
    try s.apply(.{ .history = .{ .channel = 10, .messages = try testMsgs(&.{ 1, 2, 3 }, 10) } }, 0);
    try s.addPending(10, "oi", 77, 0, 0, &.{});
    try s.apply(.{ .send_failed = .{ .channel = 10, .nonce = 77 } }, 0);
    try std.testing.expect(s.pendingByNonce(10, 77).?.failed);
    // A que não foi (id 0) fica para trás, no meio da parte em ordem.
    var id: Id = 100;
    while (id < 140) : (id += 1) {
        try s.apply(.{ .message_create = .{ .id = id, .channel = 10, .author = 2, .timestamp = 1, .content = try c_alloc.dupe(u8, "x") } }, 0);
    }
    id = 100;
    while (id < 140) : (id += 1) try std.testing.expect(s.find(cs, id) != null);
    try std.testing.expect(s.find(cs, 1) != null);
    try std.testing.expect(s.find(cs, 99) == null);
    s.discardPending(10, 77);
    try std.testing.expect(s.pendingByNonce(10, 77) == null);
    try std.testing.expectEqual(@as(usize, 43), cs.messages.items.len);
}

test "voz: mudar mudo/surdo não muda o lugar na lista; sair esquece" {
    const gpa = std.testing.allocator;
    var s: Store = .{ .gpa = gpa };
    defer s.deinit();
    const c_alloc = std.heap.c_allocator;
    const chans = try c_alloc.alloc(types.Channel, 2);
    chans[0] = .{ .id = 10, .guild = 1, .name = try c_alloc.dupe(u8, "a"), .topic = try c_alloc.dupe(u8, ""), .kind = .voice };
    chans[1] = .{ .id = 11, .guild = 1, .name = try c_alloc.dupe(u8, "b"), .topic = try c_alloc.dupe(u8, ""), .kind = .voice };
    try s.apply(.{ .ready = .{ .me = 1, .users = try c_alloc.alloc(types.User, 0), .guilds = try c_alloc.alloc(types.Guild, 0), .channels = chans, .voice = try c_alloc.alloc([2]Id, 0) } }, 0);
    try s.apply(.{ .voice_state = .{ .channel = 10, .user = 5 } }, 0);
    try s.apply(.{ .voice_state = .{ .channel = 10, .user = 6 } }, 0);
    try s.apply(.{ .voice_state = .{ .channel = 10, .user = 5, .flags = .{ .mute = true } } }, 0);
    const list = s.channel(10).?.voice_members.items;
    try std.testing.expectEqualSlices(Id, &.{ 5, 6 }, list);
    try std.testing.expect(s.voiceFlags(5).serverMuted());
    try std.testing.expect(!s.voiceFlags(6).muted());
    // Mudou de canal: sai de um e entra no outro.
    try s.apply(.{ .voice_state = .{ .channel = 11, .user = 5, .flags = .{ .self_deaf = true } } }, 0);
    try std.testing.expectEqualSlices(Id, &.{6}, s.channel(10).?.voice_members.items);
    try std.testing.expectEqualSlices(Id, &.{5}, s.channel(11).?.voice_members.items);
    try std.testing.expect(s.voiceFlags(5).deafened() and s.voiceFlags(5).muted());
    // Saiu da call: esquece.
    try s.apply(.{ .voice_state = .{ .channel = null, .user = 5 } }, 0);
    try std.testing.expect(!s.voiceFlags(5).muted());
    try std.testing.expectEqual(@as(usize, 0), s.channel(11).?.voice_members.items.len);
    // Quem já estava na call ao conectar.
    try s.apply(.{ .voice_member_flags = .{ .user = 6, .flags = .{ .self_mute = true } } }, 0);
    try std.testing.expect(s.voiceFlags(6).self_mute);
}

test "começo das calls: pedido uma vez por servidor e sessão, retrato e atualizações" {
    const gpa = std.testing.allocator;
    var s: Store = .{ .gpa = gpa };
    defer s.deinit();
    const c_alloc = std.heap.c_allocator;
    const readyEv = struct {
        fn f() !Event {
            const ca = std.heap.c_allocator;
            const chans = try ca.alloc(types.Channel, 4);
            chans[0] = .{ .id = 10, .guild = 1, .name = try ca.dupe(u8, "a"), .topic = try ca.dupe(u8, ""), .kind = .voice };
            chans[1] = .{ .id = 11, .guild = 1, .name = try ca.dupe(u8, "b"), .topic = try ca.dupe(u8, ""), .kind = .voice };
            chans[2] = .{ .id = 12, .guild = 1, .name = try ca.dupe(u8, "c"), .topic = try ca.dupe(u8, "") };
            chans[3] = .{ .id = 20, .guild = 2, .name = try ca.dupe(u8, "d"), .topic = try ca.dupe(u8, "") };
            return .{ .ready = .{ .me = 1, .users = try ca.alloc(types.User, 0), .guilds = try ca.alloc(types.Guild, 0), .channels = chans, .voice = try ca.alloc([2]Id, 0) } };
        }
    }.f;
    try s.apply(try readyEv(), 0);
    // Uma vez só; servidor sem canal de voz nunca pede.
    try std.testing.expect(s.askChannelInfo(1));
    try std.testing.expect(!s.askChannelInfo(1));
    try std.testing.expect(!s.askChannelInfo(2));
    try std.testing.expect(!s.askChannelInfo(2));
    try std.testing.expect(!s.askChannelInfo(0));
    // A resposta: só o canal 10 tem call; o 11 tinha e não veio, então acabou.
    s.channel(11).?.voice_start_s = 5;
    const starts = try c_alloc.alloc(event.VoiceStart, 3);
    starts[0] = .{ .channel = 10, .start_s = 1_762_780_000 };
    starts[1] = .{ .channel = 12, .start_s = 1_762_780_000 }; // canal de texto: ignorado
    starts[2] = .{ .channel = 20, .start_s = 1_762_780_000 }; // de outro servidor: ignorado
    try s.apply(.{ .channel_info = .{ .guild = 1, .starts = starts } }, 0);
    try std.testing.expectEqual(@as(i64, 1_762_780_000), s.channel(10).?.voice_start_s);
    try std.testing.expectEqual(@as(i64, 0), s.channel(11).?.voice_start_s);
    try std.testing.expectEqual(@as(i64, 0), s.channel(12).?.voice_start_s);
    try std.testing.expectEqual(@as(i64, 0), s.channel(20).?.voice_start_s);
    // Começou no 11, acabou no 10.
    try s.apply(.{ .voice_start = .{ .guild = 1, .channel = 11, .start_s = 1_762_790_000 } }, 0);
    try s.apply(.{ .voice_start = .{ .guild = 1, .channel = 10, .start_s = 0 } }, 0);
    try std.testing.expectEqual(@as(i64, 0), s.channel(10).?.voice_start_s);
    try std.testing.expectEqual(@as(i64, 1_762_790_000), s.channel(11).?.voice_start_s);
    // Voltou de uma queda (RESUMED): o que já tinha resposta não pede de novo.
    try s.apply(.{ .status = .ready }, 0);
    try std.testing.expect(!s.askChannelInfo(1));
    // Sessão nova (READY): esquece o começo e pede de novo.
    try s.apply(try readyEv(), 0);
    try std.testing.expectEqual(@as(i64, 0), s.channel(11).?.voice_start_s);
    try std.testing.expect(s.askChannelInfo(1));
    // Caiu antes da resposta: ao voltar, pede de novo.
    try s.apply(.{ .status = .reconnecting }, 0);
    try s.apply(.{ .status = .ready }, 0);
    try std.testing.expect(s.askChannelInfo(1));
    try std.testing.expect(!s.askChannelInfo(1));
    // O servidor sumiu e voltou (GUILD_DELETE, GUILD_CREATE): pede de novo.
    try s.apply(.{ .guild_delete = 1 }, 0);
    try std.testing.expect(!s.info_asked.contains(1));
}

test "voz: quem só a conexão de voz conhece entra na lista da nossa call" {
    const gpa = std.testing.allocator;
    var s: Store = .{ .gpa = gpa };
    defer s.deinit();
    const ca = std.heap.c_allocator;
    const chans = try ca.alloc(types.Channel, 3);
    chans[0] = .{ .id = 10, .guild = 1, .name = try ca.dupe(u8, "oculto"), .topic = try ca.dupe(u8, ""), .kind = .voice, .hidden = true };
    chans[1] = .{ .id = 11, .guild = 1, .name = try ca.dupe(u8, "b"), .topic = try ca.dupe(u8, ""), .kind = .voice };
    chans[2] = .{ .id = 20, .guild = 2, .name = try ca.dupe(u8, "c"), .topic = try ca.dupe(u8, ""), .kind = .voice };
    try s.apply(.{ .ready = .{ .me = 1, .users = try ca.alloc(types.User, 0), .guilds = try ca.alloc(types.Guild, 0), .channels = chans, .voice = try ca.alloc([2]Id, 0) } }, 0);
    // Antes de o gateway nos pôr na call, a conexão não põe ninguém.
    try s.apply(.{ .voice_peer = .{ .channel = 10, .user = 5, .present = true } }, 0);
    try std.testing.expectEqual(@as(usize, 0), s.channel(10).?.voice_members.items.len);
    try s.apply(.{ .voice_state = .{ .channel = 10, .user = 1 } }, 0);
    // O 6 já está na nossa call pelo gateway: não aparece duas vezes. O 3 o gateway deixou
    // noutro canal do servidor: vem para a nossa. O 4 está numa call de outro servidor (um
    // bot): fica lá também.
    try s.apply(.{ .voice_state = .{ .channel = 10, .user = 6, .flags = .{ .mute = true } } }, 0);
    try s.apply(.{ .voice_state = .{ .channel = 11, .user = 3 } }, 0);
    try s.apply(.{ .voice_state = .{ .channel = 20, .user = 4 } }, 0);
    for ([_]Id{ 5, 6, 7, 1, 5, 3, 4 }) |u| try s.apply(.{ .voice_peer = .{ .channel = 10, .user = u, .present = true } }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 1, 6, 5, 7, 3, 4 }, s.channel(10).?.voice_members.items);
    try std.testing.expectEqual(@as(usize, 0), s.channel(11).?.voice_members.items.len);
    try std.testing.expectEqualSlices(Id, &.{4}, s.channel(20).?.voice_members.items);
    try std.testing.expect(!s.voz_conexao.contains(6) and s.voiceFlags(6).serverMuted());
    // Sem flags inventadas; o anel de quem fala vale.
    try std.testing.expect(!s.voiceFlags(5).muted());
    try s.apply(.{ .voice_speaking = .{ .user = 5, .speaking = true } }, 0);
    try std.testing.expect(s.isSpeaking(5, 10));
    // Op 13: saiu.
    try s.apply(.{ .voice_peer = .{ .channel = 10, .user = 5, .present = false } }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 1, 6, 7, 3, 4 }, s.channel(10).?.voice_members.items);
    try std.testing.expect(!s.isSpeaking(5, 10));
    // O gateway mandou o estado do 7: fica no mesmo lugar, com as flags dele, e o op 13
    // da conexão não tira mais.
    try s.apply(.{ .voice_state = .{ .channel = 10, .user = 7, .flags = .{ .self_mute = true } } }, 0);
    try std.testing.expect(s.voiceFlags(7).self_mute and !s.voz_conexao.contains(7));
    try s.apply(.{ .voice_peer = .{ .channel = 10, .user = 7, .present = false } }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 1, 6, 7, 3, 4 }, s.channel(10).?.voice_members.items);
    // Mudo/surdo nosso não muda nada; mudar de canal esquece quem só a conexão conhecia, e
    // o 3, que ela tinha tirado do 11, volta para onde o gateway o deixou.
    try s.apply(.{ .voice_state = .{ .channel = 10, .user = 1, .flags = .{ .self_mute = true } } }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 1, 6, 7, 3, 4 }, s.channel(10).?.voice_members.items);
    try s.apply(.{ .voice_state = .{ .channel = 11, .user = 1 } }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 6, 7 }, s.channel(10).?.voice_members.items);
    try std.testing.expectEqualSlices(Id, &.{ 3, 1 }, s.channel(11).?.voice_members.items);
    try std.testing.expectEqualSlices(Id, &.{4}, s.channel(20).?.voice_members.items);
    // A conexão recomeçou (user 0) ou acabou: esquece também.
    try s.apply(.{ .voice_peer = .{ .channel = 11, .user = 9, .present = true } }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 3, 1, 9 }, s.channel(11).?.voice_members.items);
    try s.apply(.{ .voice_peer = .{ .channel = 11, .user = 0, .present = false } }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 3, 1 }, s.channel(11).?.voice_members.items);
    try s.apply(.{ .voice_peer = .{ .channel = 11, .user = 9, .present = true } }, 0);
    try s.apply(.{ .voice_status = .{ .status = .disconnected, .channel = 11 } }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 3, 1 }, s.channel(11).?.voice_members.items);
    // Sair da call esquece.
    try s.apply(.{ .voice_peer = .{ .channel = 11, .user = 9, .present = true } }, 0);
    try s.apply(.{ .voice_state = .{ .channel = null, .user = 1 } }, 0);
    try std.testing.expectEqualSlices(Id, &.{3}, s.channel(11).?.voice_members.items);
    try std.testing.expectEqual(@as(usize, 0), s.voz_conexao.count());
}

/// Um READY com os canais de voz 10 (escondido) e 11 do servidor 1 e o 20 do servidor 2, e
/// a gente (1) no 10.
fn vozTeste(s: *Store) !void {
    const ca = std.heap.c_allocator;
    const chans = try ca.alloc(types.Channel, 3);
    chans[0] = .{ .id = 10, .guild = 1, .name = try ca.dupe(u8, "oculto"), .topic = try ca.dupe(u8, ""), .kind = .voice, .hidden = true };
    chans[1] = .{ .id = 11, .guild = 1, .name = try ca.dupe(u8, "b"), .topic = try ca.dupe(u8, ""), .kind = .voice };
    chans[2] = .{ .id = 20, .guild = 2, .name = try ca.dupe(u8, "c"), .topic = try ca.dupe(u8, ""), .kind = .voice };
    try s.apply(.{ .ready = .{ .me = 1, .users = try ca.alloc(types.User, 0), .guilds = try ca.alloc(types.Guild, 0), .channels = chans, .voice = try ca.alloc([2]Id, 0) } }, 0);
    try s.apply(.{ .voice_state = .{ .channel = 10, .user = 1, .guild = 1 } }, 0);
}

fn guildCreateVoz(s: *Store, guild: Id, ids: []const Id, voz: []const [2]Id) !void {
    const ca = std.heap.c_allocator;
    const gch = try ca.alloc(types.Channel, ids.len);
    for (ids, gch) |id, *ch| ch.* = .{ .id = id, .guild = guild, .name = try ca.dupe(u8, "v"), .topic = try ca.dupe(u8, ""), .kind = .voice, .hidden = id == 10 };
    const gv = try ca.dupe([2]Id, voz);
    try s.apply(.{ .guild_create = .{ .guild = .{ .id = guild, .name = try ca.dupe(u8, "g"), .acronym = try ca.dupe(u8, "g") }, .channels = gch, .voice = gv } }, 0);
}

test "voz: a troca de canal entre o gateway e a conexão de voz não deixa ninguém sem canal" {
    const gpa = std.testing.allocator;
    var s: Store = .{ .gpa = gpa };
    defer s.deinit();
    try vozTeste(&s);
    // O 3 está no 11 pelo gateway. Somos movidos para o 11: a conexão de voz, que já via o 3
    // na call nova, avisou com o canal de antes (o 10), e o aviso chegou antes do nosso estado
    // de voz novo.
    try s.apply(.{ .voice_state = .{ .channel = 11, .user = 3, .guild = 1 } }, 0);
    try s.apply(.{ .voice_peer = .{ .channel = 10, .user = 3, .present = true } }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 1, 3 }, s.channel(10).?.voice_members.items);
    try s.apply(.{ .voice_state = .{ .channel = 11, .user = 1, .guild = 1 } }, 0);
    // O 3 volta para o 11, uma vez, e a conexão não conta mais com ele.
    try std.testing.expectEqualSlices(Id, &.{ 3, 1 }, s.channel(11).?.voice_members.items);
    try std.testing.expectEqual(@as(usize, 0), s.channel(10).?.voice_members.items.len);
    try std.testing.expectEqual(@as(usize, 0), s.voz_conexao.count());
    // A conexão anuncia de novo, já com o canal novo: o gateway vale, nada muda.
    try s.apply(.{ .voice_peer = .{ .channel = 11, .user = 3, .present = true } }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 3, 1 }, s.channel(11).?.voice_members.items);
    try std.testing.expect(!s.voz_conexao.contains(3));
    // Op 13 de quem a conexão tirou de outro canal: volta para lá.
    try s.apply(.{ .voice_state = .{ .channel = 10, .user = 1, .guild = 1 } }, 0);
    try s.apply(.{ .voice_peer = .{ .channel = 10, .user = 3, .present = true } }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 1, 3 }, s.channel(10).?.voice_members.items);
    try s.apply(.{ .voice_peer = .{ .channel = 10, .user = 3, .present = false } }, 0);
    try std.testing.expectEqualSlices(Id, &.{1}, s.channel(10).?.voice_members.items);
    try std.testing.expectEqualSlices(Id, &.{3}, s.channel(11).?.voice_members.items);
}

test "voz: um bot numa call de outro servidor não sai da nossa call escondida" {
    const gpa = std.testing.allocator;
    var s: Store = .{ .gpa = gpa };
    defer s.deinit();
    try vozTeste(&s);
    // O bot 4 está na nossa call (só a conexão de voz sabe) e entra numa call do servidor 2.
    try s.apply(.{ .voice_peer = .{ .channel = 10, .user = 4, .present = true } }, 0);
    try s.apply(.{ .voice_state = .{ .channel = 20, .user = 4, .guild = 2 } }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 1, 4 }, s.channel(10).?.voice_members.items);
    try std.testing.expectEqualSlices(Id, &.{4}, s.channel(20).?.voice_members.items);
    try std.testing.expect(s.voz_conexao.contains(4));
    // O servidor 1 volta (GUILD_CREATE): o retrato dele não traz o bot, que continua na nossa
    // call pela conexão (a call do servidor 2 não faz dele alguém "do gateway" aqui).
    try guildCreateVoz(&s, 1, &.{ 10, 11 }, &.{.{ 10, 1 }});
    try std.testing.expectEqualSlices(Id, &.{ 1, 4 }, s.channel(10).?.voice_members.items);
    try std.testing.expect(s.voz_conexao.contains(4));
    // O op 13 tira da nossa; a call do servidor 2 fica.
    try s.apply(.{ .voice_peer = .{ .channel = 10, .user = 4, .present = false } }, 0);
    try std.testing.expectEqualSlices(Id, &.{1}, s.channel(10).?.voice_members.items);
    try std.testing.expectEqualSlices(Id, &.{4}, s.channel(20).?.voice_members.items);
    // Gente do servidor 1 continua saindo de um canal ao entrar em outro dele.
    try s.apply(.{ .voice_state = .{ .channel = 11, .user = 5, .guild = 1 } }, 0);
    try s.apply(.{ .voice_state = .{ .channel = 10, .user = 5, .guild = 1 } }, 0);
    try std.testing.expectEqual(@as(usize, 0), s.channel(11).?.voice_members.items.len);
    try std.testing.expectEqualSlices(Id, &.{ 1, 5 }, s.channel(10).?.voice_members.items);
}

test "voz: o GUILD_CREATE passa para o gateway todo mundo que veio no retrato, sem limite" {
    const gpa = std.testing.allocator;
    var s: Store = .{ .gpa = gpa };
    defer s.deinit();
    try vozTeste(&s);
    var voz: [41][2]Id = undefined;
    voz[0] = .{ 10, 1 };
    for (0..40) |i| {
        const u: Id = 100 + i;
        try s.apply(.{ .voice_peer = .{ .channel = 10, .user = u, .present = true } }, 0);
        voz[i + 1] = .{ 11, u };
    }
    try std.testing.expectEqual(@as(usize, 40), s.voz_conexao.count());
    // O retrato traz os 40 no 11: todos passam a ser do gateway, e a nossa call fica só com
    // a gente.
    try guildCreateVoz(&s, 1, &.{ 10, 11 }, &voz);
    try std.testing.expectEqual(@as(usize, 0), s.voz_conexao.count());
    try std.testing.expectEqualSlices(Id, &.{1}, s.channel(10).?.voice_members.items);
    try std.testing.expectEqual(@as(usize, 40), s.channel(11).?.voice_members.items.len);
}

test "voz: o GUILD_CREATE refaz a lista sem perder quem só a conexão de voz conhece" {
    const gpa = std.testing.allocator;
    var s: Store = .{ .gpa = gpa };
    defer s.deinit();
    const ca = std.heap.c_allocator;
    const chans = try ca.alloc(types.Channel, 1);
    chans[0] = .{ .id = 10, .guild = 1, .name = try ca.dupe(u8, "a"), .topic = try ca.dupe(u8, ""), .kind = .voice };
    try s.apply(.{ .ready = .{ .me = 1, .users = try ca.alloc(types.User, 0), .guilds = try ca.alloc(types.Guild, 0), .channels = chans, .voice = try ca.alloc([2]Id, 0) } }, 0);
    try s.apply(.{ .voice_state = .{ .channel = 10, .user = 1 } }, 0);
    try s.apply(.{ .voice_peer = .{ .channel = 10, .user = 5, .present = true } }, 0);
    try s.apply(.{ .voice_peer = .{ .channel = 10, .user = 6, .present = true } }, 0);
    // O servidor voltou: o retrato traz a gente e o 6, não o 5.
    const gch = try ca.alloc(types.Channel, 1);
    gch[0] = .{ .id = 10, .guild = 1, .name = try ca.dupe(u8, "a"), .topic = try ca.dupe(u8, ""), .kind = .voice };
    const gv = try ca.alloc([2]Id, 2);
    gv[0] = .{ 10, 1 };
    gv[1] = .{ 10, 6 };
    try s.apply(.{ .guild_create = .{ .guild = .{ .id = 1, .name = try ca.dupe(u8, "g"), .acronym = try ca.dupe(u8, "g") }, .channels = gch, .voice = gv } }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 1, 6, 5 }, s.channel(10).?.voice_members.items);
    try std.testing.expect(s.voz_conexao.contains(5) and !s.voz_conexao.contains(6));
    // O canal saiu: nada fica apontando para ele.
    try s.apply(.{ .channel_delete = 10 }, 0);
    try std.testing.expectEqual(@as(usize, 0), s.voz_conexao.count());
}

test "call de DM: quem está nela e o fim da call" {
    const gpa = std.testing.allocator;
    var s: Store = .{ .gpa = gpa };
    defer s.deinit();
    const c_alloc = std.heap.c_allocator;
    const chans = try c_alloc.alloc(types.Channel, 1);
    chans[0] = .{ .id = 900, .guild = 0, .name = try c_alloc.dupe(u8, "ana"), .topic = try c_alloc.dupe(u8, ""), .recipient = 5 };
    try s.apply(.{ .ready = .{ .me = 1, .users = try c_alloc.alloc(types.User, 0), .guilds = try c_alloc.alloc(types.Guild, 0), .channels = chans, .voice = try c_alloc.alloc([2]Id, 0) } }, 0);
    try s.apply(.{ .voice_state = .{ .channel = 900, .user = 5 } }, 0);
    try s.apply(.{ .call = .{ .channel = 900, .ringing_me = true } }, 0);
    try std.testing.expectEqualSlices(Id, &.{5}, s.channel(900).?.voice_members.items);
    // CALL_DELETE: a lista esvazia mesmo sem os VOICE_STATE_UPDATE de saída.
    try s.apply(.{ .call = .{ .channel = 900, .ended = true } }, 0);
    try std.testing.expectEqual(@as(usize, 0), s.channel(900).?.voice_members.items.len);
}

test "confirmação atrasada vai para o lugar certo e nada duplica" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    const cs = try testStore(&s);
    cs.history = .loaded;
    try s.addPending(10, "com anexo", 9, 0, 0, &.{});
    try s.apply(.{ .message_create = .{ .id = 50, .channel = 10, .author = 2, .timestamp = 1, .content = try c_alloc.dupe(u8, "a") } }, 0);
    try s.apply(.{ .message_create = .{ .id = 60, .channel = 10, .author = 1, .timestamp = 1, .content = try c_alloc.dupe(u8, "com anexo"), .nonce = 9 } }, 0);
    try std.testing.expectEqual(@as(Id, 50), cs.messages.items[0].msg.id);
    try std.testing.expectEqual(@as(Id, 60), cs.messages.items[1].msg.id);
    // O evento chega depois de a mesma mensagem já ter vindo no histórico.
    try s.apply(.{ .message_create = .{ .id = 60, .channel = 10, .author = 1, .timestamp = 1, .content = try c_alloc.dupe(u8, "com anexo") } }, 0);
    try std.testing.expectEqual(@as(usize, 2), cs.messages.items.len);
}

test "editar guarda o texto de verdade (emoji personalizado)" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    const cs = try testStore(&s);
    cs.history = .loaded;
    try s.apply(.{ .message_create = .{ .id = 7, .channel = 10, .author = 1, .timestamp = 1, .content = try c_alloc.dupe(u8, ":pepe:"), .raw = try c_alloc.dupe(u8, "<:pepe:123>") } }, 0);
    const m = s.find(cs, 7).?;
    try std.testing.expectEqualStrings("<:pepe:123>", m.msg.editable());
    try s.editLocal(10, 7, "oi :pepe:", "oi <:pepe:123>");
    try std.testing.expectEqualStrings("oi :pepe:", m.msg.content);
    try std.testing.expectEqualStrings("oi <:pepe:123>", m.msg.editable());
    try s.editLocal(10, 7, "sem emoji", null);
    try std.testing.expectEqualStrings("sem emoji", m.msg.editable());
}

test "quem está lendo lá em cima não perde mensagens; cortadas voltam a ser buscáveis" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    s.max_messages = 8;
    const cs = try testStore(&s);
    cs.history = .loaded;
    cs.older = .done;
    cs.reading = true;
    var id: Id = 1;
    while (id <= 20) : (id += 1) {
        try s.apply(.{ .message_create = .{ .id = id, .channel = 10, .author = 2, .timestamp = 1, .content = try c_alloc.dupe(u8, "x") } }, 0);
    }
    try std.testing.expectEqual(@as(usize, 20), cs.messages.items.len);
    cs.reading = false;
    try s.apply(.{ .message_create = .{ .id = 21, .channel = 10, .author = 2, .timestamp = 1, .content = try c_alloc.dupe(u8, "x") } }, 0);
    try std.testing.expect(cs.messages.items.len < 21);
    try std.testing.expect(cs.older == .idle);
}

fn testThread(id: Id, parent: Id, last: Id) !types.Channel {
    const c_alloc = std.heap.c_allocator;
    return .{ .id = id, .guild = 5, .parent = parent, .name = try c_alloc.dupe(u8, "fio"), .topic = try c_alloc.dupe(u8, ""), .thread = .{ .last_message = last } };
}

test "thread fica fora da lista de canais, no índice do pai, e sai junto com ele" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    _ = try testStore(&s);
    try s.apply(.{ .channel_upsert = try testThread(100, 10, 7) }, 0);
    try s.apply(.{ .channel_upsert = try testThread(101, 10, 9) }, 0);
    try std.testing.expectEqual(@as(usize, 1), s.channelsOf(5).len);
    const ti = s.threadIndex(10).?;
    try std.testing.expectEqual(@as(u8, 2), ti.n_shown);
    // Sem mensagem, conta o ID (a criação): 101 é a mais recente.
    try std.testing.expectEqual(@as(Id, 101), ti.shown[0]);
    // Mensagem nova na 100: conta, sobe e marca não lida no recorte.
    try s.apply(.{ .message_create = .{ .id = 500, .channel = 100, .author = 2, .timestamp = 1, .content = try c_alloc.dupe(u8, "oi") } }, 0);
    const ti2 = s.threadIndex(10).?;
    try std.testing.expectEqual(@as(Id, 100), ti2.shown[0]);
    try std.testing.expect(ti2.unread);
    try std.testing.expectEqual(@as(u32, 1), s.channel(100).?.info.thread.?.message_count);
    // Pai apagado leva as threads.
    try s.apply(.{ .channel_delete = 10 }, 0);
    try std.testing.expect(s.channel(100) == null and s.channel(101) == null);
    try std.testing.expect(s.threadIndex(10) == null);
}

test "THREAD_LIST_SYNC arquiva o que não veio e THREAD_UPDATE não esquece que estamos nela" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    _ = try testStore(&s);
    try s.apply(.{ .channel_upsert = try testThread(100, 10, 0) }, 0);
    try s.apply(.{ .channel_upsert = try testThread(101, 10, 0) }, 0);
    const parents = try c_alloc.alloc(Id, 1);
    parents[0] = 10;
    const list = try c_alloc.alloc(types.Channel, 1);
    list[0] = try testThread(101, 10, 0);
    const joined = try c_alloc.alloc(Id, 1);
    joined[0] = 101;
    try s.apply(.{ .thread_list_sync = .{ .guild = 5, .parents = parents, .threads = list, .joined = joined } }, 0);
    try std.testing.expect(s.channel(100).?.info.thread.?.archived);
    try std.testing.expect(s.channel(101).?.info.thread.?.joined);
    try std.testing.expectEqual(@as(u8, 1), s.threadIndex(10).?.n_shown);
    try s.apply(.{ .channel_upsert = try testThread(101, 10, 0) }, 0);
    try std.testing.expect(s.channel(101).?.info.thread.?.joined);
    try s.apply(.{ .thread_joined = .{ .thread = 101, .joined = false } }, 0);
    try std.testing.expect(!s.channel(101).?.info.thread.?.joined);
}

test "permissões da thread vêm do pai" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    s.me = 1;
    const cs = try testStore(&s);
    const g = try c_alloc.alloc(types.Guild, 1);
    g[0] = .{ .id = 5, .name = try c_alloc.dupe(u8, "g"), .acronym = try c_alloc.dupe(u8, "G"), .owner = 9 };
    try s.apply(.{ .ready = .{ .me = 1, .users = try c_alloc.alloc(types.User, 0), .guilds = g, .channels = try c_alloc.alloc(types.Channel, 0), .voice = try c_alloc.alloc([2]Id, 0) } }, 0);
    const roles = try c_alloc.alloc(types.Role, 1);
    roles[0] = .{ .id = 5, .guild = 5, .name = try c_alloc.dupe(u8, "@everyone"), .permissions = types.perm.view_channel | types.perm.send_messages };
    try s.apply(.{ .roles = .{ .guild = 5, .roles = roles } }, 0);
    try s.apply(.{ .channel_upsert = try testThread(100, 10, 0) }, 0);
    const th = &s.channel(100).?.info;
    try std.testing.expect(s.canAccess(th));
    try std.testing.expect(!s.canSend(th));
    try std.testing.expect(!s.canCreateThread(&cs.info));
    // O pai trancado tranca a thread.
    const ow = try c_alloc.alloc(types.Overwrite, 1);
    ow[0] = .{ .id = 5, .deny = types.perm.view_channel };
    cs.info.overwrites = ow;
    try std.testing.expect(!s.canAccess(th));
}

test "permissões: as nossas e as de outro membro saem da mesma conta, com a categoria" {
    const c_alloc = std.heap.c_allocator;
    const perm_mod = @import("permissoes.zig");
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    s.me = 1;
    const cs = try testStore(&s);
    const g = try c_alloc.alloc(types.Guild, 1);
    g[0] = .{ .id = 5, .name = try c_alloc.dupe(u8, "g"), .acronym = try c_alloc.dupe(u8, "G"), .owner = 9 };
    try s.apply(.{ .ready = .{ .me = 1, .users = try c_alloc.alloc(types.User, 0), .guilds = g, .channels = try c_alloc.alloc(types.Channel, 0), .voice = try c_alloc.alloc([2]Id, 0) } }, 0);
    const roles = try c_alloc.alloc(types.Role, 2);
    roles[0] = .{ .id = 5, .guild = 5, .name = try c_alloc.dupe(u8, "@everyone"), .permissions = types.perm.view_channel | types.perm.send_messages };
    roles[1] = .{ .id = 70, .guild = 5, .name = try c_alloc.dupe(u8, "staff"), .permissions = types.perm.manage_messages };
    try s.apply(.{ .roles = .{ .guild = 5, .roles = roles } }, 0);
    // Nós com o cargo 70 (a lista inteira), a pessoa 2 só pelo cartão de membro, sem cargo.
    try s.apply(.{ .my_roles = .{ .guild = 5, .roles = try c_alloc.dupe(Id, &.{70}) } }, 0);
    try s.members.put(s.gpa, .{ 5, 2 }, .{});
    // A categoria 30 tranca o @everyone e libera o staff; o canal 10 segue ela.
    try s.apply(.{ .channel_upsert = .{ .id = 30, .guild = 5, .kind = .category, .name = try c_alloc.dupe(u8, "cat"), .topic = try c_alloc.dupe(u8, "") } }, 0);
    const cat_ow = try c_alloc.alloc(types.Overwrite, 2);
    cat_ow[0] = .{ .id = 5, .deny = types.perm.view_channel };
    cat_ow[1] = .{ .id = 70, .allow = types.perm.view_channel };
    s.channel(30).?.info.overwrites = cat_ow;
    const ow = try c_alloc.alloc(types.Overwrite, 2);
    ow[0] = cat_ow[1];
    ow[1] = cat_ow[0];
    cs.info.overwrites = ow;
    cs.info.parent = 30;
    try std.testing.expect(s.canAccess(&cs.info));
    var buf: [8]perm_mod.Cargo = undefined;
    var ps: perm_mod.Passos = .{};
    const nos = perm_mod.noCanal(s.entradaPerm(5, 1, &buf), s.canalPerm(&cs.info), &ps);
    try std.testing.expectEqual(s.channelPermissions(&cs.info), nos.canal);
    try std.testing.expect(ps.itens[2].tipo == .categoria and ps.itens[2].sincronizado);
    // A pessoa 2 não vê: decidido pela exceção do @everyone.
    ps.n = 0;
    const outra = perm_mod.noCanal(s.entradaPerm(5, 2, &buf), s.canalPerm(&cs.info), &ps);
    try std.testing.expectEqual(@as(u64, 0), outra.final);
    try std.testing.expectEqual(perm_mod.Tipo.ow_everyone, ps.itens[perm_mod.decisivo(ps.slice(), types.perm.view_channel).?].tipo);
    // O dono vê tudo.
    try std.testing.expectEqual(std.math.maxInt(u64), perm_mod.noCanal(s.entradaPerm(5, 9, &buf), s.canalPerm(&cs.info), null).final);
}

test "chat do canal de voz: abrir, ler e mandar seguem o Conectar, e a não lida acende o servidor" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    s.me = 1;
    _ = try testStore(&s);
    const g = try c_alloc.alloc(types.Guild, 1);
    g[0] = .{ .id = 5, .name = try c_alloc.dupe(u8, "g"), .acronym = try c_alloc.dupe(u8, "G"), .owner = 9 };
    try s.apply(.{ .ready = .{ .me = 1, .users = try c_alloc.alloc(types.User, 0), .guilds = g, .channels = try c_alloc.alloc(types.Channel, 0), .voice = try c_alloc.alloc([2]Id, 0) } }, 0);
    const roles = try c_alloc.alloc(types.Role, 1);
    const base = types.perm.view_channel | types.perm.send_messages | types.perm.read_history | types.perm.connect;
    roles[0] = .{ .id = 5, .guild = 5, .name = try c_alloc.dupe(u8, "@everyone"), .permissions = base };
    try s.apply(.{ .roles = .{ .guild = 5, .roles = roles } }, 0);
    try s.apply(.{ .channel_upsert = .{ .id = 20, .guild = 5, .kind = .voice, .name = try c_alloc.dupe(u8, "voz"), .topic = try c_alloc.dupe(u8, "") } }, 0);
    const vc = s.channel(20).?;
    try std.testing.expect(vc.info.hasChat());
    try std.testing.expect(s.canAccess(&vc.info));
    try std.testing.expect(s.canSend(&vc.info));
    // Sem "Conectar": o canal aparece (trancado), mas o chat não abre nem manda.
    const ow = try c_alloc.alloc(types.Overwrite, 1);
    ow[0] = .{ .id = 5, .deny = types.perm.connect };
    vc.info.overwrites = ow;
    try std.testing.expectEqual(types.perm.view_channel, s.channelPermissions(&vc.info));
    try std.testing.expect(!s.canAccess(&vc.info));
    try std.testing.expect(!s.canSend(&vc.info));
    // Num canal de texto o Conectar não muda nada.
    try std.testing.expectEqual(base & ~types.perm.connect, Store.implicitVoice(.text, base & ~types.perm.connect));
    // Com Conectar de volta, só o "Enviar mensagens" negado: lê, mas não manda.
    ow[0] = .{ .id = 5, .deny = types.perm.send_messages };
    try std.testing.expect(s.canAccess(&vc.info));
    try std.testing.expect(!s.canSend(&vc.info));
    // Mensagem de voz: "Enviar mensagens de voz", com a mesma regra.
    try std.testing.expect(!s.canSendVoice(&vc.info));
    ow[0] = .{ .id = 5, .allow = types.perm.send_voice_messages };
    try std.testing.expect(s.canSendVoice(&vc.info));
    // Enquete: "Enviar enquetes" além de poder mandar.
    try std.testing.expect(!s.canSendPoll(&vc.info));
    ow[0] = .{ .id = 5, .allow = types.perm.send_polls };
    try std.testing.expect(s.canSendPoll(&vc.info));
    ow[0] = .{ .id = 5, .allow = types.perm.send_polls, .deny = types.perm.connect };
    try std.testing.expect(!s.canSendPoll(&vc.info));
    // A não lida do chat acende o servidor, como a de um canal de texto.
    vc.info.unread = true;
    s.refreshGuildUnread(5);
    try std.testing.expect(s.guild(5).?.unread);
    s.markRead(20);
    try std.testing.expect(!s.guild(5).?.unread);
}

test "canal de anúncios: publicar e seguir seguem as permissões" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    s.me = 1;
    _ = try testStore(&s);
    const g = try c_alloc.alloc(types.Guild, 1);
    g[0] = .{ .id = 5, .name = try c_alloc.dupe(u8, "g"), .acronym = try c_alloc.dupe(u8, "G"), .owner = 9 };
    try s.apply(.{ .ready = .{ .me = 1, .users = try c_alloc.alloc(types.User, 0), .guilds = g, .channels = try c_alloc.alloc(types.Channel, 0), .voice = try c_alloc.alloc([2]Id, 0) } }, 0);
    const roles = try c_alloc.alloc(types.Role, 1);
    roles[0] = .{ .id = 5, .guild = 5, .name = try c_alloc.dupe(u8, "@everyone"), .permissions = types.perm.view_channel | types.perm.send_messages };
    try s.apply(.{ .roles = .{ .guild = 5, .roles = roles } }, 0);
    try s.apply(.{ .channel_upsert = .{ .id = 30, .guild = 5, .news = true, .name = try c_alloc.dupe(u8, "anúncios"), .topic = try c_alloc.dupe(u8, "") } }, 0);
    try s.apply(.{ .channel_upsert = .{ .id = 31, .guild = 5, .name = try c_alloc.dupe(u8, "geral"), .topic = try c_alloc.dupe(u8, "") } }, 0);
    const news = &s.channel(30).?.info;
    const plain = &s.channel(31).?.info;
    var mine: types.Message = .{ .id = 100, .channel = 30, .author = 1, .timestamp = 0, .content = "" };
    const other: types.Message = .{ .id = 101, .channel = 30, .author = 2, .timestamp = 0, .content = "" };
    // A nossa: basta mandar mensagens. A dos outros pede gerenciar mensagens.
    try std.testing.expect(s.canCrosspost(news, &mine));
    try std.testing.expect(!s.canCrosspost(news, &other));
    // Só em canal de anúncios, e uma vez.
    try std.testing.expect(!s.canCrosspost(plain, &mine));
    mine.flags = types.msg_flag_crossposted;
    try std.testing.expect(!s.canCrosspost(news, &mine));
    mine.flags = 0;
    const ow = try c_alloc.alloc(types.Overwrite, 1);
    ow[0] = .{ .id = 5, .allow = types.perm.manage_messages };
    news.overwrites = ow;
    try std.testing.expect(s.canCrosspost(news, &other));
    // Seguir: precisa de gerenciar webhooks no canal de destino, comum e de texto.
    try std.testing.expect(!s.canFollowInto(plain));
    try std.testing.expect(!s.hasFollowTarget(30));
    const ow2 = try c_alloc.alloc(types.Overwrite, 1);
    ow2[0] = .{ .id = 5, .allow = types.perm.manage_webhooks };
    plain.overwrites = ow2;
    try std.testing.expect(s.canFollowInto(plain));
    try std.testing.expect(s.hasFollowTarget(30));
    try std.testing.expect(!s.canFollowInto(news));
}

test "grupo: gente entra e sai (repetido não muda nada) e pedido aceito sai do pedido" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    s.me = 1;
    const rs = try c_alloc.alloc(Id, 2);
    rs[0] = 2;
    rs[1] = 3;
    try s.apply(.{ .channel_upsert = .{ .id = 60, .guild = 0, .name = try c_alloc.dupe(u8, "g"), .topic = try c_alloc.dupe(u8, ""), .recipient = 2, .recipients = rs, .group = true, .owner = 1 } }, 0);
    try s.apply(.{ .recipient = .{ .channel = 60, .user = 4, .add = true } }, 0);
    try s.apply(.{ .recipient = .{ .channel = 60, .user = 4, .add = true } }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 2, 3, 4 }, s.channel(60).?.info.recipients);
    try s.apply(.{ .recipient = .{ .channel = 60, .user = 2, .add = false } }, 0);
    try s.apply(.{ .recipient = .{ .channel = 60, .user = 2, .add = false } }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 3, 4 }, s.channel(60).?.info.recipients);
    try std.testing.expectEqual(@as(Id, 3), s.channel(60).?.info.recipient);
    try s.apply(.{ .recipient = .{ .channel = 60, .user = 3, .add = false } }, 0);
    try s.apply(.{ .recipient = .{ .channel = 60, .user = 4, .add = false } }, 0);
    try std.testing.expectEqual(@as(usize, 0), s.channel(60).?.info.recipients.len);
    // Evento de canal que não é grupo, ou que não conhecemos: nada.
    try s.apply(.{ .recipient = .{ .channel = 99, .user = 4, .add = true } }, 0);
    // Pedido de mensagem: o CHANNEL_UPDATE depois de aceitar tira a marca.
    try s.apply(.{ .channel_upsert = .{ .id = 61, .guild = 0, .name = try c_alloc.dupe(u8, "d"), .topic = try c_alloc.dupe(u8, ""), .recipient = 5, .request = .pending } }, 0);
    try s.apply(.{ .recipient = .{ .channel = 61, .user = 4, .add = true } }, 0);
    try std.testing.expectEqual(@as(usize, 0), s.channel(61).?.info.recipients.len);
    try s.apply(.{ .channel_upsert = .{ .id = 61, .guild = 0, .name = try c_alloc.dupe(u8, "d"), .topic = try c_alloc.dupe(u8, ""), .recipient = 5 } }, 0);
    try std.testing.expectEqual(types.DmRequest.none, s.channel(61).?.info.request);
    // Tirarem a gente: o grupo some.
    try s.apply(.{ .recipient = .{ .channel = 60, .user = 1, .add = false } }, 0);
    try std.testing.expect(s.channel(60) == null);
}

test "editar thread: nome, tags, arquivar e trancar; privadas arquivadas paginam à parte" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    _ = try testStore(&s);
    try s.apply(.{ .channel_upsert = try testThread(100, 10, 0) }, 0);
    try s.apply(.{ .thread_edited = .{ .thread = 100, .name = try c_alloc.dupe(u8, "novo nome"), .tags = thread_edit.Tags.from(&.{ 3, 4 }), .auto_archive = 60 } }, 0);
    const t = s.channel(100).?.info.thread.?;
    try std.testing.expectEqualStrings("novo nome", s.channel(100).?.info.name);
    try std.testing.expectEqualSlices(Id, &.{ 3, 4 }, t.tags);
    try std.testing.expectEqual(@as(u16, 60), t.auto_archive);
    // Arquivar tira do recorte e guarda quando; trancar fica.
    try s.apply(.{ .thread_edited = .{ .thread = 100, .archived = true, .locked = true, .tags = .{} } }, 90_000);
    const t2 = s.channel(100).?.info.thread.?;
    try std.testing.expect(t2.archived and t2.locked and t2.tags.len == 0);
    try std.testing.expectEqual(@as(i64, 90), t2.archive_ts);
    try std.testing.expectEqual(@as(u8, 0), s.threadIndex(10).?.n_shown);
    // Thread que não conhecemos: o nome não vaza.
    try s.apply(.{ .thread_edited = .{ .thread = 999, .name = try c_alloc.dupe(u8, "x") } }, 0);
    // Página de privadas: estado e "antes de" próprios.
    var priv = try testThread(150, 10, 0);
    priv.thread.?.private = true;
    priv.thread.?.archived = true;
    priv.thread.?.archive_ts = 1000;
    const list = try c_alloc.alloc(types.Channel, 1);
    list[0] = priv;
    try s.apply(.{ .threads_page = .{ .channel = 10, .archived = true, .private = true, .threads = list, .more = true } }, 0);
    const cs = s.channel(10).?;
    try std.testing.expect(cs.private_page.state == .loaded and cs.private_page.more);
    try std.testing.expectEqual(@as(Id, 150), cs.private_page.before_id);
    try std.testing.expectEqual(@as(i64, 1000), cs.private_page.before);
    try std.testing.expect(cs.archived_page.state == .none);
    try std.testing.expect(s.channel(150).?.info.thread.?.private);
}

test "privada: quem sai sem gerenciar threads deixa de vê-la; quem gerencia continua" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    s.me = 1;
    _ = try testStore(&s);
    var priv = try testThread(100, 10, 0);
    priv.thread.?.private = true;
    priv.thread.?.joined = true;
    priv.thread.?.joined_known = true;
    try s.apply(.{ .channel_upsert = priv }, 0);
    // Sem os cargos do servidor, tudo liberado: quem gerencia continua vendo.
    try s.apply(.{ .thread_joined = .{ .thread = 100, .joined = false } }, 0);
    try std.testing.expect(s.channel(100) != null);
    const roles = try c_alloc.alloc(types.Role, 1);
    roles[0] = .{ .id = 5, .guild = 5, .name = try c_alloc.dupe(u8, "@everyone"), .permissions = types.perm.view_channel | types.perm.send_messages_in_threads };
    try s.apply(.{ .roles = .{ .guild = 5, .roles = roles } }, 0);
    try s.apply(.{ .thread_joined = .{ .thread = 100, .joined = true } }, 0);
    const removed = try c_alloc.alloc(Id, 1);
    removed[0] = 1;
    try s.apply(.{ .thread_members = .{ .thread = 100, .removed = removed } }, 0);
    try std.testing.expect(s.channel(100) == null);
    try std.testing.expectEqual(@as(usize, 0), s.threadsOf(10).len);
    // Pública: sair não tira da lista.
    try s.apply(.{ .channel_upsert = try testThread(101, 10, 0) }, 0);
    try s.apply(.{ .thread_joined = .{ .thread = 101, .joined = false } }, 0);
    try std.testing.expect(s.channel(101) != null);
}

test "membro pendente: entra e sai do conjunto só pelo campo que veio" {
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    try std.testing.expect(!s.isPending(7));
    try s.apply(.{ .entrada = .{ .pending = .{ .guild = 7, .pending = true } } }, 0);
    try std.testing.expect(s.isPending(7));
    try std.testing.expect(!s.isPending(0));
    // O resto (formulário, envio) não mexe no conjunto.
    try s.apply(.{ .entrada = .{ .form_sent = .{ .guild = 7, .status = .ok, .application = .approved } } }, 0);
    try std.testing.expect(s.isPending(7));
    try s.apply(.{ .entrada = .{ .pending = .{ .guild = 7, .pending = false } } }, 0);
    try std.testing.expect(!s.isPending(7));
}

fn testDm(id: Id, recipient: Id, last: Id) !types.Channel {
    const c_alloc = std.heap.c_allocator;
    return .{ .id = id, .guild = 0, .name = try c_alloc.dupe(u8, "dm"), .topic = try c_alloc.dupe(u8, ""), .recipient = recipient, .last_message = last };
}

fn testMsg(id: Id, channel: Id, author: Id) !types.Message {
    return .{ .id = id, .channel = channel, .author = author, .timestamp = 0, .content = try std.heap.c_allocator.dupe(u8, "oi") };
}

test "lista de DMs: mensagem nova (recebida ou nossa) sobe; apagar e renomear não mexem" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    const chans = try c_alloc.alloc(types.Channel, 4);
    chans[0] = try testDm(10, 2, 400);
    chans[1] = try testDm(11, 3, 300);
    chans[2] = .{ .id = 50, .guild = 5, .name = try c_alloc.dupe(u8, "geral"), .topic = try c_alloc.dupe(u8, ""), .last_message = 900 };
    chans[3] = try testDm(12, 4, 200);
    try s.apply(.{ .ready = .{ .me = 1, .users = try c_alloc.alloc(types.User, 0), .guilds = try c_alloc.alloc(types.Guild, 0), .channels = chans, .voice = try c_alloc.alloc([2]Id, 0) } }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 10, 11, 12 }, s.channelsOf(0));
    // Recebida na do fim: topo.
    try s.apply(.{ .message_create = try testMsg(500, 12, 4) }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 12, 10, 11 }, s.channelsOf(0));
    // Mensagem num servidor não mexe nas DMs.
    try s.apply(.{ .message_create = try testMsg(950, 50, 2) }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 12, 10, 11 }, s.channelsOf(0));
    // A nossa: sobe na hora (pendente) e a confirmação mantém lá.
    try s.addPending(11, "eu", 77, 0, 0, &.{});
    try std.testing.expectEqualSlices(Id, &.{ 11, 12, 10 }, s.channelsOf(0));
    var mine = try testMsg(600, 11, 1);
    mine.nonce = 77;
    try s.apply(.{ .message_create = mine }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 11, 12, 10 }, s.channelsOf(0));
    // A nossa de outro aparelho (sem pendente) também sobe.
    try s.apply(.{ .message_create = try testMsg(700, 10, 1) }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 10, 11, 12 }, s.channelsOf(0));
    // Apagar a última não reordena (o Discord também não).
    try s.apply(.{ .message_delete = .{ .channel = 10, .id = 700 } }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 10, 11, 12 }, s.channelsOf(0));
    // Mensagem velha chegando atrasada (ID menor que a última): fica onde está.
    try s.apply(.{ .message_create = try testMsg(450, 12, 4) }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 10, 11, 12 }, s.channelsOf(0));
    // CHANNEL_UPDATE sem mensagem nova (nome, ícone): não sobe.
    try s.apply(.{ .channel_upsert = try testDm(12, 4, 0) }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 10, 11, 12 }, s.channelsOf(0));
}

test "lista de DMs: conversa nova entra no topo; só a mensagem traz a provisória" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    const users = try c_alloc.alloc(types.User, 1);
    users[0] = .{ .id = 8, .name = try c_alloc.dupe(u8, "gustavo") };
    const chans = try c_alloc.alloc(types.Channel, 2);
    chans[0] = try testDm(types.makeSnowflake(1_700_000_002_000, 0), 2, types.makeSnowflake(1_700_000_005_000, 0));
    chans[1] = try testDm(types.makeSnowflake(1_700_000_001_000, 0), 3, types.makeSnowflake(1_700_000_004_000, 0));
    const a = chans[0].id;
    const b = chans[1].id;
    try s.apply(.{ .ready = .{ .me = 1, .users = users, .guilds = try c_alloc.alloc(types.Guild, 0), .channels = chans, .voice = try c_alloc.alloc([2]Id, 0) } }, 0);
    // CHANNEL_CREATE de uma DM nova, ainda sem mensagem: vale quando foi criada.
    const fresh = types.makeSnowflake(1_700_000_009_000, 0);
    try s.apply(.{ .channel_upsert = try testDm(fresh, 5, 0) }, 0);
    try std.testing.expectEqualSlices(Id, &.{ fresh, a, b }, s.channelsOf(0));
    // Reaberta (CHANNEL_CREATE de uma antiga, com a última mensagem dela): no lugar dela.
    const old = types.makeSnowflake(1_699_000_000_000, 0);
    try s.apply(.{ .channel_upsert = try testDm(old, 6, types.makeSnowflake(1_700_000_004_500, 0)) }, 0);
    try std.testing.expectEqualSlices(Id, &.{ fresh, a, old, b }, s.channelsOf(0));
    // Só a mensagem, de uma DM que a lista não tem: provisória com quem escreveu, no topo.
    const unknown = types.makeSnowflake(1_699_500_000_000, 0);
    try s.apply(.{ .dm_message = .{ .channel = unknown, .author = 8 } }, 0);
    try s.apply(.{ .message_create = try testMsg(types.makeSnowflake(1_700_000_010_000, 0), unknown, 8) }, 0);
    try std.testing.expectEqual(unknown, s.channelsOf(0)[0]);
    const cs = s.channel(unknown).?;
    try std.testing.expectEqual(@as(Id, 8), cs.info.recipient);
    try std.testing.expectEqualStrings("gustavo", cs.info.name);
    try std.testing.expect(cs.info.unread and cs.messages.items.len == 1);
    // A segunda mensagem não recria nada; o canal inteiro (GET) completa sem mexer na ordem.
    try s.apply(.{ .dm_message = .{ .channel = unknown, .author = 8 } }, 0);
    try std.testing.expectEqual(@as(usize, 1), s.channel(unknown).?.messages.items.len);
    try s.apply(.{ .channel_upsert = try testDm(unknown, 8, 0) }, 0);
    try std.testing.expectEqual(unknown, s.channelsOf(0)[0]);
    try std.testing.expect(s.channel(unknown).?.messages.items.len == 1);
    // Grupo só pela mensagem: provisória de grupo com quem escreveu.
    const grp = types.makeSnowflake(1_699_600_000_000, 0);
    try s.apply(.{ .dm_message = .{ .channel = grp, .author = 8, .group = true } }, 0);
    try std.testing.expect(s.channel(grp).?.info.group);
    try std.testing.expectEqualSlices(Id, &.{8}, s.channel(grp).?.info.recipients);
    // Mandada por nós de outro aparelho: sem a outra pessoa até o canal chegar.
    const ours = types.makeSnowflake(1_699_700_000_000, 0);
    try s.apply(.{ .dm_message = .{ .channel = ours, .author = 1 } }, 0);
    try std.testing.expectEqual(@as(Id, 0), s.channel(ours).?.info.recipient);
    // Fechada em outro aparelho (CHANNEL_DELETE) e reaberta por uma mensagem.
    try s.apply(.{ .channel_delete = a }, 0);
    try std.testing.expect(std.mem.indexOfScalar(Id, s.channelsOf(0), a) == null);
    try s.apply(.{ .dm_message = .{ .channel = a, .author = 8 } }, 0);
    try s.apply(.{ .message_create = try testMsg(types.makeSnowflake(1_700_000_020_000, 0), a, 8) }, 0);
    try std.testing.expectEqual(a, s.channelsOf(0)[0]);
}

test "lista de DMs: o READY de uma reconexão traz a ordem nova" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    var chans = try c_alloc.alloc(types.Channel, 3);
    chans[0] = try testDm(10, 2, 400);
    chans[1] = try testDm(11, 3, 300);
    chans[2] = try testDm(12, 4, 200);
    try s.apply(.{ .ready = .{ .me = 1, .users = try c_alloc.alloc(types.User, 0), .guilds = try c_alloc.alloc(types.Guild, 0), .channels = chans, .voice = try c_alloc.alloc([2]Id, 0) } }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 10, 11, 12 }, s.channelsOf(0));
    // Fora do ar, 12 recebeu mensagem: o READY novo já vem com ela em cima.
    chans = try c_alloc.alloc(types.Channel, 3);
    chans[0] = try testDm(12, 4, 800);
    chans[1] = try testDm(10, 2, 400);
    chans[2] = try testDm(11, 3, 300);
    try s.apply(.{ .ready = .{ .me = 1, .users = try c_alloc.alloc(types.User, 0), .guilds = try c_alloc.alloc(types.Guild, 0), .channels = chans, .voice = try c_alloc.alloc([2]Id, 0) } }, 0);
    try std.testing.expectEqualSlices(Id, &.{ 12, 10, 11 }, s.channelsOf(0));
}

test "chegada ao vivo: só o gateway e a caixa de texto marcam a hora da mensagem" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    const chans = try c_alloc.alloc(types.Channel, 1);
    chans[0] = .{ .id = 10, .guild = 5, .name = try c_alloc.dupe(u8, "g"), .topic = try c_alloc.dupe(u8, "") };
    try s.apply(.{ .ready = .{ .me = 1, .users = try c_alloc.alloc(types.User, 0), .guilds = try c_alloc.alloc(types.Guild, 0), .channels = chans, .voice = try c_alloc.alloc([2]Id, 0) } }, 0);
    const cs = s.channel(10).?;
    cs.history = .loading;
    // O histórico (e o que vem do disco ou de um pulo) não tem hora de chegada.
    try s.apply(.{ .history = .{ .channel = 10, .messages = try testMsgs(&.{ 100, 101 }, 10) } }, 5000);
    try std.testing.expectEqual(@as(i64, 0), s.arrivedAt(s.find(cs, 101).?));
    // Ao vivo: a hora em que chegou.
    try s.apply(.{ .message_create = .{ .id = 102, .channel = 10, .author = 2, .timestamp = 0, .content = try c_alloc.dupe(u8, "oi") } }, 6000);
    try std.testing.expectEqual(@as(i64, 6000), s.arrivedAt(s.find(cs, 102).?));
    // A nossa: na hora em que foi para a lista, e a confirmação continua com a mesma hora.
    try s.addPending(10, "olá", 77, 0, 7000, &.{});
    const pend = &cs.messages.items[cs.messages.items.len - 1];
    try std.testing.expect(pend.pending);
    try std.testing.expectEqual(@as(i64, 7000), s.arrivedAt(pend));
    try s.apply(.{ .message_create = .{ .id = 103, .channel = 10, .author = 1, .timestamp = 0, .content = try c_alloc.dupe(u8, "olá"), .nonce = 77 } }, 7400);
    const sent = s.find(cs, 103).?;
    try std.testing.expect(!sent.pending);
    try std.testing.expectEqual(@as(i64, 7000), s.arrivedAt(sent));
    // Só as últimas oito ficam: a mais velha sai da lista.
    var id: Id = 200;
    while (id < 208) : (id += 1) try s.apply(.{ .message_create = .{ .id = id, .channel = 10, .author = 2, .timestamp = 0, .content = try c_alloc.dupe(u8, "x") } }, 8000);
    try std.testing.expectEqual(@as(i64, 0), s.arrivedAt(s.find(cs, 102).?));
    try std.testing.expectEqual(@as(i64, 8000), s.arrivedAt(s.find(cs, 207).?));
}

test "lista de canais: canal novo, outra posição ou outra categoria entram no lugar do Discord" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    s.me = 1;
    const up = struct {
        fn f(st: *Store, id: Id, parent: ?Id, kind: types.ChannelKind, pos: u16) !void {
            try st.apply(.{ .channel_upsert = .{ .id = id, .guild = 5, .parent = parent, .kind = kind, .position = pos, .name = try c_alloc.dupe(u8, "c"), .topic = try c_alloc.dupe(u8, "") } }, 0);
        }
    }.f;
    try up(&s, 10, null, .category, 0);
    try up(&s, 20, null, .category, 1);
    try up(&s, 11, 10, .text, 0);
    try up(&s, 21, 20, .text, 0);
    // A voz chega antes do texto, com posição menor: fica embaixo dele mesmo assim.
    try up(&s, 12, 10, .voice, 0);
    try up(&s, 13, 10, .text, 1);
    try std.testing.expectEqualSlices(Id, &.{ 10, 11, 13, 12, 20, 21 }, s.channelsOf(5));
    // Outra categoria (CHANNEL_UPDATE depois de arrastar): vai para baixo dela.
    try up(&s, 11, 20, .text, 1);
    try std.testing.expectEqualSlices(Id, &.{ 10, 13, 12, 20, 21, 11 }, s.channelsOf(5));
    // A categoria 20 sobe: ela e os seus vêm primeiro.
    try up(&s, 20, null, .category, 0);
    try up(&s, 10, null, .category, 1);
    try std.testing.expectEqualSlices(Id, &.{ 20, 21, 11, 10, 13, 12 }, s.channelsOf(5));
}

test "enfeites e decoração: ausente mantém, o vazio tira, o igual fica o de antes" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    const novo = struct {
        fn f(tag: []const u8) !*const types.Enfeites {
            const e = try c_alloc.create(types.Enfeites);
            e.* = .{ .tag = try c_alloc.dupe(u8, tag), .tag_servidor = 5, .n_cores = 1, .cores = .{ 0xff0000, 0, 0, 0 } };
            return e;
        }
    }.f;
    // Chega com enfeites e decoração.
    try s.apply(.{ .user_upsert = .{ .id = 7, .name = try c_alloc.dupe(u8, "ana"), .decoration = try c_alloc.dupe(u8, "a_deco"), .enfeites = try novo("ZIG") } }, 0);
    const first = s.enfeites(7).?;
    try std.testing.expectEqualStrings("ZIG", first.tag);
    try std.testing.expectEqualStrings("a_deco", s.user(7).?.decoration.?);
    // Um objeto que não fala de nenhum dos dois (a presença, uma resposta parcial): mantém.
    try s.apply(.{ .user_upsert = .{ .id = 7, .name = try c_alloc.dupe(u8, "ana") } }, 0);
    try std.testing.expect(s.enfeites(7).? == first);
    try std.testing.expectEqualStrings("a_deco", s.user(7).?.decoration.?);
    // O mesmo de novo (o autor de cada mensagem): fica o de antes, sem trocar o ponteiro.
    try s.apply(.{ .user_upsert = .{ .id = 7, .name = try c_alloc.dupe(u8, "ana"), .enfeites = try novo("ZIG") } }, 0);
    try std.testing.expect(s.enfeites(7).? == first);
    // Outra tag: troca. Pelo USER_UPDATE também.
    try s.apply(.{ .user_update = .{ .id = 7, .name = try c_alloc.dupe(u8, "ana"), .enfeites = try novo("BR") } }, 0);
    try std.testing.expectEqualStrings("BR", s.enfeites(7).?.tag);
    // Tirou tudo: o vazio e a decoração "" tiram.
    try s.apply(.{ .user_upsert = .{ .id = 7, .name = try c_alloc.dupe(u8, "ana"), .decoration = types.sem_decoracao, .enfeites = &types.enfeites_vazio } }, 0);
    try std.testing.expect(s.enfeites(7) == null);
    try std.testing.expect(s.user(7).?.decoration == null);
    // Quem chega pela primeira vez já sem nada não guarda o vazio.
    try s.apply(.{ .user_upsert = .{ .id = 8, .name = try c_alloc.dupe(u8, "bia"), .decoration = types.sem_decoracao, .enfeites = &types.enfeites_vazio } }, 0);
    try std.testing.expect(s.enfeites(8) == null and s.user(8).?.decoration == null);
    // O efeito do perfil: guardado por SKU, e o que não veio também (não pede de novo).
    try s.apply(.{ .profile_effect = .{ .sku = 9, .efeito = null } }, 0);
    try std.testing.expect(s.efeitos.contains(9) and s.efeito(9) == null);
    try s.apply(.{ .colecionaveis = null }, 0);
    try std.testing.expect(s.colecionaveis_falhou and !s.colecionaveis_ok);
}

test "o @ de cada pessoa: chega com ela, o objeto que não fala dele mantém, e o da nossa conta" {
    const c_alloc = std.heap.c_allocator;
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    try s.apply(.{ .user_upsert = .{ .id = 7, .name = try c_alloc.dupe(u8, "Rsha"), .username = try c_alloc.dupe(u8, "rshacudevidro") } }, 0);
    try std.testing.expectEqualStrings("rshacudevidro", s.usernameOf(7).?);
    // O autor de uma mensagem do cache (sem o @): fica o que já sabia.
    try s.apply(.{ .user_upsert = .{ .id = 7, .name = try c_alloc.dupe(u8, "Rsha") } }, 0);
    try std.testing.expectEqualStrings("rshacudevidro", s.usernameOf(7).?);
    try s.apply(.{ .user_update = .{ .id = 7, .name = try c_alloc.dupe(u8, "Rsha") } }, 0);
    try std.testing.expectEqualStrings("rshacudevidro", s.usernameOf(7).?);
    // Trocou de @: o novo.
    try s.apply(.{ .user_update = .{ .id = 7, .name = try c_alloc.dupe(u8, "Rsha"), .username = try c_alloc.dupe(u8, "rsha.dev") } }, 0);
    try std.testing.expectEqualStrings("rsha.dev", s.usernameOf(7).?);
    try s.apply(.{ .user_upsert = .{ .id = 7, .name = try c_alloc.dupe(u8, "Rsha"), .username = try c_alloc.dupe(u8, "rsha.dev") } }, 0);
    try std.testing.expectEqualStrings("rsha.dev", s.usernameOf(7).?);
    // Sem o @ no objeto, o da nossa conta (READY) vale para nós.
    try s.apply(.{ .user_upsert = .{ .id = 8, .name = try c_alloc.dupe(u8, "eu") } }, 0);
    try std.testing.expect(s.usernameOf(8) == null);
    s.me = 8;
    s.me_username = try c_alloc.dupe(u8, "eu.mesmo");
    try std.testing.expectEqualStrings("eu.mesmo", s.usernameOf(8).?);
}
