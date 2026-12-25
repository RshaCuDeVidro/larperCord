//! Mensagens entre as threads.
//! - `Event`: rede -> app (o que o gateway do Discord manda).
//! - `Command`: app -> rede (o que a gente pede).
//! - `Action`: interface -> app (o que o usuário fez).
//! Strings dentro de `Event` são alocadas com `std.heap.c_allocator` e
//! passam a pertencer ao Store.
const std = @import("std");
const types = @import("types.zig");
const envio = @import("envio.zig");
const polls = @import("polls.zig");
const InviteCode = @import("links.zig").InviteCode;
const ThreadEdit = @import("thread_edit.zig").Edit;
const stickers = @import("stickers.zig");
const UrlPair = @import("media_refresh.zig").Pair;
const moderacao = @import("moderacao.zig");
const servidor = @import("servidor.zig");
const voz_eventos = @import("voz_eventos.zig");
const transmissao = @import("transmissao.zig");
const entrada = @import("entrada.zig");
const interaction = @import("interaction.zig");
const member_search = @import("../net/member_search.zig");
const pastas = @import("pastas.zig");
const Id = types.Id;

pub const Ready = struct {
    me: Id,
    users: []types.User,
    guilds: []types.Guild,
    channels: []types.Channel,
    /// Pares (canal de voz, usuário).
    voice: []const [2]Id,
    /// Da nossa conta: @usuário e e-mail (alocados; null = não veio).
    username: ?[]const u8 = null,
    email: ?[]const u8 = null,
    /// `premium_type` da conta: 0 = sem Nitro.
    premium_type: u8 = 0,
    /// Veio do retrato da conta em disco (net/state_cache.zig), não do Discord: a tela
    /// aparece, mas a sessão ainda não está pronta (`store.ready` continua falso).
    cached: bool = false,
    /// O READY trouxe um token novo (`auth_token`) e a conexão já usa ele: o app guarda
    /// onde o de antes estava (app_accounts.zig `tokenRenovado`).
    token_novo: bool = false,
};

/// A busca do Discord (`GET .../messages/search`). `params` já é a consulta em URL, alocada
/// com o c_allocator. Com `guild` 0, busca só na conversa `channel`; com os dois 0, em todas
/// as DMs e grupos (POST /users/@me/messages/search/tabs), e `params` é o corpo JSON
/// (core/search_query.zig `tabsBody`). `paced`: quem pediu cuida do próprio ritmo
/// (core/busca_pessoa.zig): o 429 volta como `rate_limited` em vez de esperar e repetir
/// sozinho.
pub const SearchRequest = struct { req: u32, guild: Id, channel: Id, params: []const u8, paced: bool = false };
/// Um resultado. Os textos são alocados com o c_allocator e passam para quem recebe.
/// `dm_with`: na busca em todas as DMs, a outra pessoa da DM do resultado (uma DM fechada
/// abre por ela no clique); 0 = grupo, servidor ou não veio.
pub const SearchHit = struct { channel: Id, id: Id, author: Id, author_name: []const u8, content: []const u8, files: []const u8, dm_with: Id = 0 };
pub const SearchStatus = enum { ok, indexing, forbidden, failed, rate_limited };
pub const SearchResults = struct {
    req: u32,
    status: SearchStatus,
    hits: []SearchHit = &.{},
    total: u32 = 0,
    /// Em `indexing` (e no `rate_limited`): quando tentar de novo, e quantas mensagens já
    /// estão prontas.
    retry_ms: u32 = 0,
    indexed: u32 = 0,
};

/// Entrar por convite: como terminou. `idle` e `joining` são só da tela.
pub const JoinStatus = enum { idle, joining, ok, captcha, invalid, forbidden, too_many, failed };
pub const InviteJoined = struct { code: InviteCode, status: JoinStatus, guild: Id = 0 };
pub const InviteStatus = enum { ok, forbidden, disabled, failed };
pub const InviteCreated = struct { req: u32, status: InviteStatus, code: InviteCode = .{} };
pub const CreateInvite = struct { req: u32, channel: Id, max_age: u32, max_uses: u8, temporary: bool };

/// Voto numa enquete (`n` = 0 tira o voto): PUT /channels/{c}/polls/{m}/answers/@me.
pub const PollVote = struct { channel: Id, id: Id, answers: [polls.max_answers]u32 = @splat(0), n: u8 = 0 };
/// Lista de pessoas buscada só quando aberta: quem reagiu com `emoji` (super
/// reações com `burst`) ou, com `answer` > 0, quem votou nessa opção da enquete.
pub const PeopleQuery = struct { channel: Id, id: Id, emoji: types.Reaction = .{}, burst: bool = false, answer: u32 = 0 };
/// Moderação (core/moderacao.zig). `apagar_s`: mensagens apagadas ao banir;
/// `ate_s`: fim do castigo (s Unix). `motivo` (registro de auditoria) e `apelido` (o
/// novo, no `nick`; vazio tira) são alocados com o c_allocator; vazio = sem.
pub const Moderate = struct {
    req: u32,
    guild: Id,
    user: Id,
    acao: moderacao.Acao,
    apagar_s: u32 = 0,
    ate_s: i64 = 0,
    motivo: []const u8 = "",
    apelido: []const u8 = "",

    /// Solta os textos (`gpa`: o c_allocator de quem montou).
    pub fn free(m: Moderate, gpa: std.mem.Allocator) void {
        if (m.motivo.len > 0) gpa.free(m.motivo);
        if (m.apelido.len > 0) gpa.free(m.apelido);
    }

    /// Uma cópia com os próprios textos. Sem memória, o motivo (opcional) vai vazio, mas
    /// o apelido não: vazio tiraria o apelido em vez de mudar.
    pub fn copia(m: Moderate, gpa: std.mem.Allocator) !Moderate {
        var x = m;
        x.apelido = if (m.apelido.len > 0) try gpa.dupe(u8, m.apelido) else "";
        x.motivo = if (m.motivo.len > 0) gpa.dupe(u8, m.motivo) catch "" else "";
        return x;
    }
};
/// Como terminou: `status` HTTP (0 = nem chegou) e o `code` do erro do Discord.
pub const Moderated = struct { req: u32, guild: Id, user: Id, acao: moderacao.Acao, ok: bool, status: u16 = 0, code: u32 = 0, ate_s: i64 = 0 };
/// Um banimento: quem (já no Store como usuário) e o motivo (alocado).
pub const Ban = struct { user: Id, motivo: []const u8 = "" };
/// GET /guilds/{id}/bans (a lista passa para quem recebe).
pub const Bans = struct { req: u32, guild: Id, ok: bool, list: []Ban = &.{} };

/// Um banimento que chegou pelo gateway (GUILD_BAN_ADD, GUILD_BAN_REMOVE): a lista de
/// banidos aberta muda junto (ui/moderacao.zig).
pub const BanLive = struct { guild: Id, user: Id, add: bool };

/// A mensagem respondida, como a prévia da resposta mostra (net/discord.zig `emitReplyRef`):
/// quem escreveu, o que mostrar e o texto (c_allocator; o Store fica com ele), ou que ela
/// foi apagada (o `referenced_message` veio nulo).
pub const ReplyRef = struct {
    id: Id,
    author: Id = 0,
    kind: @import("reply_preview.zig").Kind = .empty,
    text: []const u8 = "",
    deleted: bool = false,
};

/// Um canal de voz com call e quando ela começou (s Unix), do CHANNEL_INFO.
pub const VoiceStart = struct { channel: Id, start_s: i64 };

/// O captcha num envio de mensagem (`send_failed`).
pub const CaptchaEnvio = enum(u2) {
    nao,
    /// O Discord pediu: o pedido ficou guardado e sai de novo se a pessoa resolver.
    pediu,
    /// A pessoa largou (ou a janelinha não abriu, ou outro captcha tomou o lugar): nada saiu.
    desistiu,
};

pub const Event = union(enum) {
    ready: Ready,
    invite_joined: InviteJoined,
    /// Um pedido levou um captcha (core/captcha.zig): a interface abre a janelinha e manda
    /// a resposta de volta em `captcha_retry`. Alocado; quem recebe solta.
    captcha: @import("captcha.zig").Pedido,
    /// O que o Discord exige da conta (`required_action` do READY, USER_REQUIRED_ACTION_UPDATE)
    /// ou o 40002 de uma resposta da API (core/acao_conta.zig). `.nenhuma`: já resolveu.
    acao_conta: @import("acao_conta.zig").Acao,
    invite_created: InviteCreated,
    moderated: Moderated,
    bans: Bans,
    ban_live: BanLive,
    reply_ref: ReplyRef,
    search_results: SearchResults,
    message_create: types.Message,
    /// `older`: página antes da mais antiga que já temos (rolou para cima).
    /// `more`: o Discord ainda tem mais antigas (ou, em `newer`, mais novas).
    /// `around`: página em volta de uma mensagem; substitui a lista, que pode
    /// ficar fora do presente. `newer`: página depois da mais nova que temos.
    history: struct { channel: Id, messages: []types.Message, older: bool = false, more: bool = true, around: bool = false, newer: bool = false },
    typing_start: struct { channel: Id, user: Id },
    /// `content` null = não mudou. `embeds`/`attachments` não nulos trocam os
    /// anteriores (a prévia de um link chega assim, segundos depois).
    /// `local`: edição nossa, aplicada na hora (não vai para o registro).
    /// `raw`: o texto como o Discord guarda, quando difere de `content`
    /// (emoji personalizado); passa a pertencer ao Store.
    /// `pinned`: mudou o estado de fixada (null = não mudou).
    /// `mentions`: quem a mensagem chama, quando a atualização traz a mensagem
    /// inteira (uma edição); os cargos alocados com o c_allocator.
    /// `atts_full`: `attachments` é a lista inteira (o Discord mandou o campo, mesmo vazio);
    /// sem ela, uma lista só com imagens de links junta com os arquivos que já havia.
    message_update: struct { channel: Id, id: Id, content: ?[]const u8, raw: ?[]const u8 = null, edited_at: ?u32 = null, embeds: ?[]types.Embed = null, attachments: ?[]types.Attachment = null, atts_full: bool = false, local: bool = false, pinned: ?bool = null, flags: ?u32 = null, mentions: ?struct { me: bool = false, everyone: bool = false, roles: []const Id = &.{} } = null },
    /// O Discord não aceitou (ou não recebeu) uma mensagem nossa. `status`: o HTTP da
    /// recusa (0 = sem resposta, ou nem chegou a pedir); `code`: o do corpo do erro (0 = sem).
    /// `saiu`: o POST chegou a ser feito (sem resposta, pode ter ido); false, nem saiu da
    /// fila. `captcha`: o Discord pediu um captcha e o pedido ficou guardado para repetir
    /// (`pediu`: ainda pode sair; `desistiu`: a pessoa largou, nada saiu). `retry_ms`: o
    /// quanto esperar de um 429.
    send_failed: struct { channel: Id, nonce: u64, status: u16 = 0, code: u32 = 0, saiu: bool = false, captcha: CaptchaEnvio = .nao, retry_ms: u32 = 0 },
    /// O Discord aceitou o POST da mensagem nossa com este nonce (a resposta 2xx, antes do
    /// MESSAGE_CREATE, que pode demorar ou não vir): as agendadas confirmam por aqui.
    message_posted: struct { channel: Id, nonce: u64 },
    /// Quanto de cada arquivo de um envio já subiu (core/subida.zig).
    upload_progress: @import("subida.zig").Progresso,
    /// O envio cancelado parou antes de a mensagem ser pedida (e o que tinha subido foi
    /// apagado): a cópia pendente sai.
    send_canceled: struct { channel: Id, nonce: u64 },
    /// As salvas e os lembretes da conta do Discord (core/salvas_sync.zig). Os textos são
    /// do c_allocator; quem solta é o app (app_salvas.zig).
    salvas: @import("salvas_sync.zig").Evento,
    /// `local`: apagada por nós (some de vez, mesmo com o registro ligado).
    message_delete: struct { channel: Id, id: Id, local: bool = false },
    reaction: struct { channel: Id, id: Id, emoji: types.Reaction, user: Id, add: bool, message_author: Id = 0 },
    /// Usuário visto pela primeira vez (ex.: autor de uma mensagem).
    user_upsert: types.User,
    /// Nome/avatar de um usuário mudou (GUILD_MEMBER_UPDATE, USER_UPDATE).
    user_update: types.User,
    /// Servidor que ficou disponível depois do READY (GUILD_CREATE).
    guild_create: struct { guild: types.Guild, channels: []types.Channel, voice: []const [2]Id },
    guild_delete: Id,
    /// CHANNEL_CREATE / CHANNEL_UPDATE.
    channel_upsert: types.Channel,
    /// Vem antes do `message_create` de uma DM ou grupo (MESSAGE_CREATE sem
    /// servidor). Se a lista não tem a conversa (nova, sem CHANNEL_CREATE, ou
    /// fechada antes), o Store põe uma provisória no topo, com quem escreveu,
    /// e a interface pede o canal inteiro (`fetch_channel`). `group`: o
    /// `channel_type` disse que é grupo.
    dm_message: struct { channel: Id, author: Id, group: bool = false },
    channel_delete: Id,
    /// CHANNEL_RECIPIENT_ADD / REMOVE: alguém entrou ou saiu de um grupo.
    recipient: struct { channel: Id, user: Id, add: bool },
    /// MESSAGE_ACK: um dispositivo (este ou outro) leu o canal até `message`
    /// (0 = até o fim). `manual`: "marcar como não lida". `mentions`: menções
    /// não lidas, quando o Discord manda.
    read: struct { channel: Id, message: Id = 0, mentions: ?u16 = null, manual: bool = false },
    /// `read_state` do READY: a interface refaz os não lidos e as menções.
    /// `muted`: servidores, categorias e canais silenciados no Discord (alocado;
    /// quem trata é o app). As entradas passam para o Store.
    read_states: struct { entries: []types.ReadEntry, muted: []Id = &.{} },
    /// GET /channels/{id}/messages/pins (`ok` = false: não deu para buscar).
    /// `older`: a página seguinte (vai no fim da lista). `more`: há mais, a
    /// partir de `cursor`.
    pins: struct { channel: Id, messages: []types.Message, ok: bool = true, older: bool = false, more: bool = false, cursor: envio.PinCursor = .{} },
    /// A enquete de uma mensagem (histórico, mensagem nova ou atualizada).
    /// Passa a pertencer ao Store.
    poll: struct { channel: Id, id: Id, poll: *polls.Poll },
    /// MESSAGE_POLL_VOTE_ADD / MESSAGE_POLL_VOTE_REMOVE.
    poll_vote: struct { channel: Id, id: Id, user: Id, answer: u32, add: bool },
    /// Uma página de pessoas (quem reagiu, quem votou) do pedido `req`.
    /// `users` é alocado com o c_allocator e passa para o Store.
    people_page: struct { req: u32, users: []Id = &.{}, ok: bool = true },
    /// GIFs em alta, de uma busca ou favoritos (`req` = o pedido que isto responde).
    gifs: struct { req: u32, favorites: bool = false, items: []types.Gif = &.{}, ok: bool = true },
    /// CHANNEL_PINS_UPDATE: a lista guardada ficou velha.
    pins_changed: Id,
    /// Resposta de GET /invites/{code}.
    invite: struct { code: InviteCode, invite: types.Invite },
    /// Regras e boas-vindas de um servidor (core/entrada.zig).
    entrada: entrada.Event,
    /// Os emojis favoritos da conta (core/emoji_favoritos.zig), para ui/emoji_fav.zig.
    emoji_favs: @import("emoji_favoritos.zig").Lista,
    /// O menu de denúncia e a resposta do envio (core/denuncia.zig), para ui/denuncia.zig.
    denuncia: @import("denuncia.zig").Event,
    /// Reações removidas de uma vez (emoji = null limpa todas).
    reaction_clear: struct { channel: Id, id: Id, emoji: ?types.Reaction },
    /// Estado da conexão, para a barra de status.
    status: Connection,
    /// A conexão com o Discord nem abriu (DNS, recusa, tempo, TLS, proxy): a tela de
    /// entrada oferece o proxy. O gateway segue tentando.
    net_fail: @import("../net/proxy.zig").NetFail,
    /// Reação já existente (ao carregar o histórico).
    reaction_set: struct { channel: Id, id: Id, reaction: types.Reaction },
    /// Aviso para mostrar ao usuário (texto alocado).
    notice: []const u8,
    /// `activity` vazio limpa a atividade; null mantém a anterior.
    /// `activities`: null mantém as anteriores, vazio limpa (o Store assume).
    /// `platforms`: os bits de core/plataformas.zig (null = a presença não trouxe
    /// `client_status`: fica o que era).
    presence_update: struct { user: Id, status: types.Status, activity: ?[]const u8 = null, activities: ?[]types.Activity = null, platforms: ?u8 = null },
    /// `guild`: o servidor do VOICE_STATE_UPDATE (0 = não veio; a saída de uma call sem
    /// ele vale para todas).
    voice_state: struct { channel: ?Id, user: Id, flags: VoiceFlags = .{}, guild: Id = 0 },
    /// Mudo/surdo de quem já estava na call ao conectar (READY, GUILD_CREATE
    /// trazem a lista de membros à parte).
    voice_member_flags: struct { user: Id, flags: VoiceFlags },
    /// A conexão de voz da nossa call (net/voice.zig: ops 11, 18, 20 e 5 do gateway de voz)
    /// diz que `user` está nela (`present`), ou que saiu (op 13). O gateway principal não
    /// manda o estado de voz de quem está num canal que não podemos ver: é por aqui que essa
    /// gente aparece na lista da call. `user` 0 sem `present`: a conexão recomeçou, esquece
    /// quem ela tinha dito.
    voice_peer: struct { channel: Id, user: Id, present: bool },
    /// Estado da nossa conexão de voz (a barra "Voz conectada").
    voice_status: struct { status: VoiceStatus, channel: Id = 0 },
    /// Alguém começou/parou de falar na call (o anel verde).
    voice_speaking: struct { user: Id, speaking: bool },
    /// Ping do gateway de voz (o heartbeat dá o RTT).
    voice_ping: u32,
    /// O microfone ou a saída da call abriram? (a barra de voz avisa)
    voice_audio: struct { mic_ok: bool, out_ok: bool },
    /// CALL_CREATE / CALL_UPDATE / CALL_DELETE de uma DM ou grupo.
    call: Call,
    /// CHANNEL_INFO (resposta ao op 43): os canais de voz do servidor que têm call
    /// agora; os que não vieram não têm. A lista é alocada e passa para o Store.
    channel_info: struct { guild: Id, starts: []VoiceStart },
    /// Como terminou um `search_members` (net/member_search.zig): respondido (os membros
    /// já vieram antes, nos `member_info`/`member_face` de sempre), coberto por uma
    /// resposta anterior, ou sem resposta.
    member_search: member_search.Reply,
    /// VOICE_CHANNEL_START_TIME_UPDATE: a call de um canal começou (`start_s`, s
    /// Unix) ou acabou (0).
    voice_start: struct { guild: Id, channel: Id, start_s: i64 },
    latency: u32,
    /// Os emojis de um servidor, todos de uma vez (READY, GUILD_CREATE,
    /// GUILD_EMOJIS_UPDATE). O Store assume a lista e os nomes.
    guild_emojis: struct { guild: Id, emojis: []types.Emoji },
    /// Nossa assinatura mudou (USER_UPDATE).
    premium: u8,
    /// Cargos de um servidor (nomes alocados), para os grupos da lista de membros.
    roles: struct { guild: Id, roles: []types.Role },
    /// GUILD_MEMBER_LIST_UPDATE: a lista de membros do servidor como o
    /// Discord monta (online por cargo, depois offline). `list_id` muda
    /// quando a lista é de outro canal (permissões diferentes).
    /// `counts`: (grupo, quantos) de todos os grupos, que o Discord manda à parte.
    member_list: struct { guild: Id, list_id: u64, online: u32, total: u32, ops: []types.MemberOp, counts: []const [2]u64 = &.{} },
    /// Cargo apagado / alguém saiu do servidor (GUILD_ROLE_DELETE, GUILD_MEMBER_REMOVE).
    role_delete: Id,
    member_remove: struct { guild: Id, user: Id },
    /// Todos os nossos cargos num servidor (o `member_info` guarda só os 6
    /// mais altos; as exceções dos canais podem citar qualquer um).
    my_roles: struct { guild: Id, roles: []Id },
    /// Cargos e cor do nome de alguém num servidor.
    member_info: struct { guild: Id, user: Id, info: types.MemberInfo },
    /// Apelido e foto de alguém num servidor (null: não tem mais). `keep_*`: o
    /// objeto não falou desse campo (um GUILD_MEMBER_UPDATE parcial), fica o de antes.
    member_face: struct { guild: Id, user: Id, face: types.Face = .{}, keep_nick: bool = false, keep_avatar: bool = false },
    /// Ordem dos servidores e pastas (READY / mudança nas configurações).
    guild_folders: []types.GuildFolder,
    /// Terminou a gravação das pastas até a mudança `seq` (`Command.folders`). `folders`:
    /// como ficaram na conta (a resposta do PATCH, ou o que estava lá se não deu para
    /// gravar); null = não deu nem para ler (a barra volta ao que o Store sabia).
    folders_saved: struct { seq: u32, ok: bool, folders: ?[]types.GuildFolder = null },
    /// Perfil completo de alguém (o Store assume os textos).
    profile: struct { user: Id, profile: types.Profile },
    /// Amizade/pedido/bloqueio (`none` = deixou de existir).
    /// `nickname`: o apelido que demos ao amigo (só amizade; alocado, o Store assume; null = sem).
    relationship: struct { user: Id, kind: types.Relationship, since_ms: i64 = 0, nickname: ?[]const u8 = null },
    /// Nota que só a gente vê sobre alguém (texto alocado; vazio = sem).
    note: struct { user: Id, text: []const u8 },
    /// Ícone de uma aplicação (jogo), para a atividade sem imagem.
    app_icon: struct { app: Id, icon: []const u8 },
    /// O efeito de perfil vendido como `sku` (GET /collectibles-products/{sku}); null =
    /// não veio (não pergunta de novo nesta sessão). O Store assume os textos.
    profile_effect: struct { sku: Id, efeito: ?types.Efeito },
    /// O que a conta tem da loja (GET /users/@me/collectibles-purchases); null = não
    /// veio. O Store assume a lista e os textos.
    colecionaveis: ?[]types.Colecionavel,
    /// Menções recentes (GET /users/@me/mentions), para a caixa de entrada.
    recent_mentions: []types.Message,
    /// THREAD_LIST_SYNC: todas as threads ativas de `parents` (null = do
    /// servidor inteiro). A que não veio foi arquivada ou sumiu para nós.
    /// `joined`: em quais delas estamos.
    thread_list_sync: struct { guild: Id, parents: ?[]Id = null, threads: []types.Channel, joined: []Id = &.{} },
    /// Uma página de threads de um canal, sob demanda (fórum ou arquivadas).
    /// `failed`: não veio; nada do que já há na lista se perde.
    /// `private`: as privadas arquivadas (a terceira aba do painel).
    threads_page: struct { channel: Id, archived: bool, private: bool = false, threads: []types.Channel = &.{}, previews: []types.ThreadPreview = &.{}, joined: []Id = &.{}, more: bool = false, failed: bool = false },
    /// Entramos ou saímos de uma thread (THREAD_MEMBER_UPDATE, ou o REST confirmou).
    thread_joined: struct { thread: Id, joined: bool },
    /// Quem está numa thread. `replace`: `added` é a lista inteira.
    thread_members: struct { thread: Id, replace: bool = false, count: ?u32 = null, added: []Id = &.{}, removed: []Id = &.{} },
    /// A thread que acabamos de criar existe: abre ela.
    thread_open: Id,
    /// O nosso membro num servidor (READY, GUILD_MEMBER_UPDATE…): castigo e
    /// flags de quarentena. null = o objeto não trouxe; `timeout_until_ms` 0 = sem castigo.
    my_limits: struct { guild: Id, timeout_until_ms: ?i64 = null, member_flags: ?u64 = null },
    /// As flags da nossa conta (READY, USER_UPDATE).
    account_flags: u64,
    /// O Discord segura o envio neste canal por `ms` (429 do envio, ou o POST de
    /// "digitando" dizendo quanto falta do modo lento).
    send_cooldown: struct { channel: Id, ms: u32 },
    /// Notificações, ignorar, status personalizado, perfil (core/conta.zig).
    conta: @import("conta.zig").Event,
    /// Segurança e privacidade da conta: 2FA, aparelhos, apps, conexões (core/seguranca.zig).
    seguranca: @import("seguranca.zig").Event,
    /// A edição de uma thread valeu (o Store assume o `name`). O Discord
    /// confirma com a thread inteira (`channel_upsert`); a demonstração, com isto.
    thread_edited: ThreadEdit,
    /// As figurinhas de um servidor, todas de uma vez (READY, GUILD_CREATE,
    /// GUILD_STICKERS_UPDATE). O Store assume a lista e os nomes.
    guild_stickers: struct { guild: Id, stickers: []stickers.Sticker },
    /// GET /sticker-packs (`ok` = false: não veio). O Store assume a lista.
    sticker_packs: struct { packs: []stickers.Pack = &.{}, ok: bool = true },
    /// POST /attachments/refresh-urls: os links novos (vazio = não veio).
    urls_refreshed: []UrlPair,
    /// Botões, menus, modais e comandos de barra (core/interaction.zig).
    interaction: interaction.Event,
    /// Configurações do servidor: listas e como terminou cada mudança (core/servidor.zig).
    servidor: servidor.Event,
    /// Palcos, a mesa de sons do Discord, reações na call, status do canal de voz e
    /// eventos marcados (core/voz_eventos.zig).
    voz_eventos: voz_eventos.Event,
    /// A transmissão que estamos vendo (core/transmissao.zig).
    transmissao: transmissao.Event,
    /// As respostas dos pedidos pequenos: presentes e o resgate (core/extras.zig).
    extras: @import("extras.zig").Event,
};

/// `rejected`: o Discord recusou o token (4004). Vem logo antes de `failed`.
pub const Connection = enum { connecting, ready, reconnecting, rejected, failed, offline };

pub const VoiceStatus = enum { disconnected, connecting, connected };

pub const CameraAcao = enum { alternar, desligar, previa_abrir, previa_fechar };

/// O seletor do pacote de sons: escolher um .zip para importar, ou onde salvar o exportado.
pub const PacoteSonsAcao = enum { importar, exportar };

/// A nossa tela (ui/tela_ui.zig): transmitir (a fonte escolhida no painel), pausar, voltar
/// e encerrar.
pub const TelaAcao = enum { transmitir, pausar, voltar, encerrar };

/// Call numa DM ou grupo. `ringing_me`: está tocando para nós; `ringing`:
/// quantos outros ainda estão sendo chamados. `ended`: a call acabou.
pub const Call = struct { channel: Id, ringing_me: bool = false, ringing: u8 = 0, ended: bool = false };

/// O que o VOICE_STATE_UPDATE diz de cada pessoa na call. `mute` e `deaf` são
/// impostos pelo servidor; `suppress` é a plateia de um palco.
pub const VoiceFlags = packed struct(u8) {
    self_mute: bool = false,
    self_deaf: bool = false,
    mute: bool = false,
    deaf: bool = false,
    suppress: bool = false,
    /// Transmitindo a tela (`self_stream`): a tela da call mostra só o selo AO VIVO.
    self_stream: bool = false,
    /// Num palco, `request_to_speak_timestamp` não é null: a mão levantada na plateia ou,
    /// sem `suppress`, o convite para falar ainda sem resposta (core/palco.zig).
    hand: bool = false,
    /// Câmera ligada (`self_video`): o quadro da pessoa mostra o vídeo dela.
    self_video: bool = false,

    pub fn serverMuted(f: VoiceFlags) bool {
        return f.mute or f.suppress;
    }

    pub fn muted(f: VoiceFlags) bool {
        return f.self_mute or f.self_deaf or f.mute or f.deaf or f.suppress;
    }

    pub fn deafened(f: VoiceFlags) bool {
        return f.self_deaf or f.deaf;
    }

    /// Vale mandar as flags de alguém que já estava na call quando conectamos? Sim se
    /// tem alguma: mudo, surdo ou transmitindo (o selo AO VIVO).
    pub fn worthSending(f: VoiceFlags) bool {
        return @as(u8, @bitCast(f)) != 0;
    }
};

test "flags iniciais da call: transmitir sem estar mudo também vai" {
    try std.testing.expect((VoiceFlags{ .self_stream = true }).worthSending());
    // A mão levantada num palco também (a plateia vê quem pediu para falar).
    try std.testing.expect((VoiceFlags{ .hand = true }).worthSending());
    try std.testing.expect((VoiceFlags{ .self_video = true }).worthSending());
    try std.testing.expect((VoiceFlags{ .self_mute = true }).worthSending());
    try std.testing.expect(!(VoiceFlags{}).worthSending());
}

pub const EditPlace = struct {
    id: Id,
    group: bool,
    name: ?[]const u8 = null,
    description: ?[]const u8 = null,
    icon: ImageChange = .keep,
    banner: ImageChange = .keep,
};

/// Pedidos de mensagem e grupos de DM: um clique, um pedido (net/social.zig
/// monta o caminho e o corpo).
pub const Social = union(enum) {
    /// Aceita (PUT .../recipients/@me) ou recusa (DELETE) um pedido de mensagem.
    accept_request: Id,
    reject_request: Id,
    /// Põe ou tira alguém de um grupo (tirar: só o dono).
    add_member: struct { channel: Id, user: Id },
    remove_member: struct { channel: Id, user: Id },
    /// Sai do grupo (DELETE /channels/{id}).
    leave_group: Id,
};

/// O que fazer com uma imagem ao editar (o caminho é alocado).
pub const ImageChange = union(enum) {
    keep,
    remove,
    path: [:0]const u8,
};

/// Um GIF que entra ou sai dos favoritos. `url` é a chave (o link da mensagem);
/// `src` é o que fica guardado (o MP4 com `video`, como o app oficial guarda) e
/// `shown`, o que a lista mostra até a resposta chegar.
/// Pastas da barra mudadas aqui (core/pastas.zig): as operações desde a última
/// gravação, até a de número `seq`, e os servidores do app na ordem dele (`known`;
/// os que a conta não cita entram na lista). As listas com o c_allocator.
pub const FolderEdit = struct { seq: u32, ops: []const pastas.Op, known: []const Id };

pub const GifFavorite = struct {
    req: u32 = 0,
    add: bool,
    url: []const u8,
    src: []const u8 = "",
    shown: []const u8 = "",
    width: u16 = 0,
    height: u16 = 0,
    video: bool = false,
};

/// Uma gravação da caixa de texto: o caminho do Ogg, a duração e a forma de onda (até
/// 256 bytes de 0 a 255), os dois alocados com o c_allocator.
pub const Recording = struct { path: [:0]u8, ms: u32, wave: []u8 };

pub const Command = union(enum) {
    /// `files`: caminhos dos arquivos a enviar (alocados, terminados em 0).
    /// `opts`: silenciosa, sem prévias, menções. `file_opts`: spoiler e texto
    /// alternativo de cada arquivo (alocados; pode ter menos que `files`).
    /// `strip_metadata`: foto e vídeo vão numa cópia sem localização nem dados da câmera
    /// (Configurações → Privacidade; net/envio_limpo.zig).
    send_message: struct { channel: Id, content: []const u8, nonce: u64, reply_to: Id = 0, files: []const [:0]const u8 = &.{}, opts: envio.SendOpts = .{}, file_opts: []const envio.FileOpt = &.{}, strip_metadata: bool = false },
    edit_message: struct { channel: Id, id: Id, content: []const u8 },
    leave_guild: Id,
    /// `text`: cópia do conteúdo, só para a demonstração (o Discord já tem a original).
    forward_message: struct { from: Id, id: Id, to: Id, nonce: u64, text: []const u8 },
    /// `quiet`: a exclusão da mensagem que se apaga sozinha (app_autodestruir.zig): se
    /// falhar (já apagada, sem permissão), só uma linha no registro de depuração.
    delete_message: struct { channel: Id, id: Id, quiet: bool = false },
    delete_thread: Id,
    /// Editar servidor ou grupo: só o que mudou (null/keep = deixa como está).
    edit_place: EditPlace,
    react: struct { channel: Id, id: Id, emoji: types.Reaction, add: bool },
    /// A última página de um canal. `members`: o servidor da conversa que se está vendo;
    /// o gateway pede (op 8) os membros dos autores da página que ainda não conhece,
    /// para o apelido e a cor do cargo nas mensagens antigas (0 = não pede: DM, grupo,
    /// a caixa de entrada carregando por baixo). O mesmo nas outras páginas.
    fetch_history: struct { channel: Id, members: Id = 0 },
    search_messages: SearchRequest,
    /// Mais 50 mensagens antes de `before` (rolagem para cima).
    fetch_older: struct { channel: Id, before: Id, members: Id = 0 },
    /// "fulano está digitando" (o Discord limita a um a cada ~8 s).
    typing: Id,
    /// Entrar (channel != null) ou sair da call.
    join_voice: struct { guild: Id, channel: ?Id, mute: bool = false, deaf: bool = false, fake_mute: bool = false, fake_deaf: bool = false },
    /// Mudou mudo/ensurdecer com a call já conectada.
    voice_flags: struct { mute: bool, deaf: bool, fake_mute: bool = false, fake_deaf: bool = false },
    /// A nossa câmera ligou ou desligou na call (`self_video` no op 4; a conexão de voz manda).
    camera: bool,
    /// Volume individual de quem está falando (0..2).
    voice_volume: struct { user: Id, volume: f32 },
    /// "Tirar ruído" e "Igualar volume" de uma pessoa (mixer da call).
    voice_dsp: struct { user: Id, denoise: bool, level: bool },
    /// Call de DM/grupo: toca para os outros (POST .../call/ring) ou para de
    /// tocar só para nós, que é recusar (POST .../call/stop-ringing).
    call_ring: Id,
    call_stop_ringing: Id,
    /// Só a demonstração: alguém liga para nós nesta conversa (`ring`) ou
    /// desliga a call (o QA usa; o gateway de verdade ignora).
    demo_call: struct { channel: Id, ring: bool },
    /// Só a demonstração: alguém manda agora nesta conversa uma mensagem como as
    /// que chegam ao vivo (`mention`: marcando a gente). O QA usa (o som de
    /// mensagem nova); o gateway de verdade ignora.
    demo_message: struct { channel: Id, mention: bool = false },
    /// Só a demonstração (o QA usa; o gateway de verdade ignora): alguém nos move para o
    /// canal `movido` (o VOICE_STATE_UPDATE sem um op 4 nosso), e/ou o servidor de voz da
    /// call manda o op `op` com estes `users` (11: chegaram; 13, 18, 20 e 5: o primeiro
    /// saiu, mudou as flags, a plataforma, ou anunciou o SSRC).
    demo_voz: struct { movido: Id = 0, op: u8 = 0, users: [4]Id = @splat(0) },
    /// Quem a conexão de voz diz que está na nossa call sem o estado de voz do gateway: o
    /// membro (nome, foto, apelido) vem no op 8, pela mesma fila e com os mesmos limites
    /// dos autores das páginas (net/member_ask.zig). Nunca em DM ou grupo.
    ask_member: struct { guild: Id, user: Id },
    /// Pede a lista de membros de um servidor, vista do canal aberto (op 14).
    /// `channel` é sempre um canal de verdade (o pai, se for thread); `thread`
    /// pede também a lista de quem está nela.
    subscribe_guild: struct { guild: Id, channel: Id, thread: Id = 0 },
    /// Quando começou a call de cada canal de voz de um servidor (op 43, Request
    /// Channel Info): chega como `channel_info`. Uma vez por servidor e sessão.
    channel_info: Id,
    /// A busca do `@` na caixa de texto (op 8 com `query`, net/member_search.zig): só a
    /// última vale, e sai depois de uma pausa na digitação, no ritmo do op 8 daquele
    /// servidor. `len` 0 cancela a que espera. Cada uma volta como `member_search`.
    search_members: member_search.Query,
    /// Aceita um pedido de amizade (true) ou remove/recusa/cancela (false).
    /// `from`: de onde foi o clique (o `X-Context-Properties`, core/conta.zig).
    relationship: struct { user: Id, accept: bool, from: @import("conta.zig").Origin },
    /// Abre (ou acha) a DM com alguém; chega como CHANNEL_CREATE.
    create_dm: Id,
    /// Uma DM ou grupo inteiro (GET /channels/{id}); chega como `channel_upsert`.
    /// É o que completa a conversa que apareceu só por uma mensagem (`dm_message`).
    fetch_channel: Id,
    /// Perfil completo (banner, bio…) ao abrir o cartão de alguém.
    fetch_profile: struct { user: Id, guild: Id },
    /// Dá (add) ou tira um cargo de alguém.
    member_role: struct { guild: Id, user: Id, role: Id, add: bool },
    /// Nosso status (offline = invisível): grava nas configurações da conta
    /// (o guardado lá vence o op 3) e manda o op 3. `expires_ms` 0 = até
    /// mudar; `auto`: o prazo passou e ele volta sozinho a online (sem aviso
    /// se outro aparelho gravou antes).
    set_status: struct { status: types.Status, expires_ms: i64 = 0, auto: bool = false },
    /// Sem mexer no computador ou com a janela na bandeja (app_ausente.zig): o op 3
    /// vai com "ausente" no lugar do "online" e com `afk`/`since`. O status
    /// escolhido não muda.
    set_away: @import("ausente.zig").Away,
    /// Guarda a nota sobre alguém (PUT /users/@me/notes/{id}).
    set_note: struct { user: Id, text: []const u8 },
    /// Ícone de uma aplicação (GET /applications/{id}/rpc).
    fetch_app: Id,
    /// O desenho de um efeito de perfil (GET /collectibles-products/{sku}).
    fetch_effect: Id,
    /// O que a conta tem da loja (GET /users/@me/collectibles-purchases).
    fetch_colecionaveis,
    /// Rich Presence: a atividade de um jogo (`app` = client_id). Alocada com o
    /// c_allocator, passa para quem recebe; null limpa.
    set_activity: struct { app: Id, activity: ?*@import("../net/rpc_proto.zig").Activity },
    /// O jogo aberto, achado pelo processo (core/jogos.zig): vai junto com a
    /// atividade do Rich Presence. Alocado com o c_allocator, passa para quem
    /// recebe; null limpa.
    set_game: ?*@import("../net/rpc_proto.zig").Game,
    /// O que toca no Spotify do computador (net/spotify_presenca.zig): "Ouvindo", ao
    /// lado das outras atividades. Alocada com o c_allocator, passa para quem
    /// recebe; null limpa.
    set_music: ?*@import("../net/rpc_proto.zig").Activity,
    /// Move alguém para outro canal de voz (null = desconecta da call).
    move_member: struct { guild: Id, user: Id, channel: ?Id },
    /// Expulsar, banir, castigar, silenciar… (chega como `moderated`).
    moderate: Moderate,
    /// A lista de banimentos de um servidor (chega como `bans`).
    fetch_bans: struct { req: u32, guild: Id },
    /// As 25 menções mais recentes (só leitura), chegam como `recent_mentions`.
    fetch_mentions,
    /// Canal lido até `message`. Sem `manual`, a thread de rede segura no máximo
    /// um por canal a cada ~3 s, juntando. `manual`: "marcar como não lida",
    /// sai na hora com o `mention_count`.
    ack: struct { channel: Id, message: Id, last_viewed: u32 = 0, manual: bool = false, mentions: u16 = 0 },
    /// Vários canais de uma vez, (canal, mensagem): POST /read-states/ack-bulk.
    /// Alocado com o c_allocator.
    ack_bulk: []const [2]Id,
    /// 50 mensagens em volta de `id` (chega como `history` com `around`).
    fetch_around: struct { channel: Id, id: Id, members: Id = 0 },
    /// Mais 50 depois de `after`, voltando para o presente.
    fetch_newer: struct { channel: Id, after: Id, members: Id = 0 },
    fetch_pins: Id,
    /// A próxima página de fixadas (as de antes de `before`).
    fetch_more_pins: struct { channel: Id, before: envio.PinCursor },
    poll_vote: PollVote,
    /// As salvas e os lembretes na conta do Discord (core/salvas_sync.zig).
    salvas: @import("salvas_sync.zig").Pedido,
    /// Mensagem de voz (net/envio_json.zig): pede o lugar, sobe o Ogg e manda a mensagem.
    /// `path` e `wave` alocados com o c_allocator; o arquivo é nosso e sai depois de enviado.
    send_voice: struct { channel: Id, nonce: u64, path: [:0]const u8, ms: u32, wave: []const u8, reply_to: Id = 0, opts: envio.SendOpts = .{} },
    /// Manda uma enquete nova (POST .../messages com `poll`). A enquete é do
    /// c_allocator e a rede libera (polls.freeDraft).
    send_poll: struct { channel: Id, nonce: u64, draft: *polls.Draft },
    /// Acaba agora a enquete que criamos (POST .../polls/{m}/expire).
    end_poll: struct { channel: Id, id: Id },
    /// Publica a mensagem de um canal de anúncios nos que o seguem (POST .../crosspost).
    crosspost: struct { channel: Id, id: Id },
    /// Segue o canal de anúncios `channel` mandando para `target` (POST .../followers).
    follow_channel: struct { channel: Id, target: Id },
    /// Uma página de quem reagiu ou votou (depois de `after`), para o pedido `req`.
    fetch_people: struct { req: u32, q: PeopleQuery, after: Id = 0 },
    /// GET /gifs/search (`query` vazio = em alta).
    gif_search: struct { req: u32, query: []const u8 },
    gif_favorites: u32,
    /// Liga ou desliga um GIF favorito: lê as configurações da conta de novo, muda só
    /// os favoritos e grava (PATCH). Volta como `gifs` com `favorites`. Textos alocados.
    gif_favorite: GifFavorite,
    /// Pastas da barra: o gateway lê as configurações (tipo 1) de novo, aplica as
    /// operações e grava só o campo das pastas (PATCH), como as estrelas dos GIFs.
    /// Volta como `folders_saved`.
    folders: FolderEdit,
    pin: struct { channel: Id, id: Id, add: bool },
    fetch_invite: InviteCode,
    join_invite: InviteCode,
    /// O pedido que levou um captcha sai de novo com a resposta (ou é largado, sem ela).
    captcha_retry: @import("captcha.zig").Resposta,
    create_invite: CreateInvite,
    /// Regras e boas-vindas de um servidor, sempre de um clique (core/entrada.zig).
    entrada: entrada.Cmd,
    /// Emojis favoritos: ler ou ligar/desligar uma estrela (core/emoji_favoritos.zig).
    emoji_fav: @import("emoji_favoritos.zig").Cmd,
    /// Denunciar uma mensagem: o menu do Discord e o envio (core/denuncia.zig).
    denuncia: @import("denuncia.zig").Cmd,
    /// Uma página de threads de um canal. Ativas: por `offset`; arquivadas:
    /// as de antes de `before` (s; 0 = as mais recentes).
    /// `private`: as privadas arquivadas; com `manage` (gerenciar threads),
    /// todas, senão só aquelas em que estamos (paginam por `before_id`).
    fetch_threads: struct { channel: Id, guild: Id, archived: bool, offset: u32 = 0, before: i64 = 0, private: bool = false, manage: bool = false, before_id: Id = 0 },
    /// Thread a partir de uma mensagem (nome alocado).
    create_thread: struct { channel: Id, message: Id, name: []const u8 },
    /// Post novo num fórum (textos e tags alocados).
    create_post: struct { forum: Id, name: []const u8, content: []const u8, tags: []const Id },
    /// Entrar (true) ou sair de uma thread.
    join_thread: struct { thread: Id, join: bool },
    /// Quem está na thread, pelo REST (a lista do op 14 pode não vir).
    fetch_thread_members: Id,
    /// Bloquear, ignorar, amizade, notificações, status, perfil (core/conta.zig).
    conta: @import("conta.zig").Cmd,
    /// Senha, e-mail, 2FA, aparelhos, apps, conexões, privacidade (core/seguranca.zig).
    seguranca: @import("seguranca.zig").Cmd,
    /// Pedido de mensagem ou grupo de DM.
    social: Social,
    /// PATCH /channels/{thread}: só o que muda (nome alocado com o c_allocator).
    edit_thread: ThreadEdit,
    /// Links de anexo vencidos que a tela tentou mostrar (até 50; a lista e os
    /// textos com o c_allocator).
    refresh_urls: []const []const u8,
    /// Os pacotes de figurinhas padrão (a aba de figurinhas abriu).
    fetch_sticker_packs,
    /// Manda uma figurinha (`sticker_ids`) na conversa.
    send_sticker: struct { channel: Id, sticker: Id, nonce: u64 },
    /// Interação com um bot ou o índice de comandos (core/interaction.zig).
    interaction: interaction.Cmd,
    /// Canais, cargos, convites, registro, emojis e figurinhas, criar servidor
    /// (core/servidor.zig; textos no c_allocator).
    servidor: servidor.Cmd,
    /// Palcos, sons, reações, status do canal de voz e eventos (core/voz_eventos.zig).
    voz_eventos: voz_eventos.Cmd,
    /// Assistir ou parar de assistir a transmissão de alguém da call (core/transmissao.zig).
    transmissao: transmissao.Cmd,
    /// Pedidos pequenos de um clique: cartões e arquivos de uma mensagem (core/extras.zig).
    extras: @import("extras.zig").Cmd,
    shutdown,
};

pub const Action = union(enum) {
    search_messages: SearchRequest,
    /// A busca do `@` (ui/autocomplete.zig) para a rede: `Command.search_members`.
    search_members: member_search.Query,
    /// Aceitar/recusar pedido de mensagem, pôr/tirar gente do grupo, sair dele.
    social: Social,
    select_guild: Id,
    select_channel: Id,
    close_tab: usize,
    focus_tab: usize,
    next_tab: i32,
    send_message: []const u8,
    /// "Enviar em N mensagens": o texto da caixa, passado do limite da conta, vai em
    /// pedaços (core/dividir.zig, app_dividir.zig).
    send_split: []const u8,
    toggle_voice: Id,
    /// A tela da call `id` (a nossa) no lugar da conversa; 0 volta para a conversa.
    /// Numa call de DM ou grupo, abre a conversa dela (a grade fica em cima).
    show_call: Id,
    leave_voice,
    toggle_mute,
    toggle_deafen,
    toggle_fake_deafen,
    toggle_fake_mute,
    /// Volume individual de alguém na call (0 = mudo, 1 = normal, 2 = dobro).
    set_voice_volume: struct { user: Id, volume: f32 },
    /// "Silenciar para mim": não mexe no volume guardado (core/volumes.zig).
    set_voice_mute: struct { user: Id, mute: bool },
    /// "Tirar ruído" e "Igualar volume" de uma pessoa, no mixer da call.
    set_voice_dsp: struct { user: Id, denoise: bool, level: bool },
    /// Abre/fecha o mixer de voz (a lista de quem está na call com volumes).
    toggle_voice_mixer,
    /// Call na DM ou grupo: começa (ou entra na que já existe), atende e
    /// recusa a que está tocando.
    start_call: Id,
    accept_call,
    decline_call,
    typing: Id,
    toggle_category: Id,
    set_theme: usize,
    next_theme: i32,
    open_palette,
    close_palette,
    open_settings,
    close_settings,
    toggle_fullscreen,
    /// A janela entra (ou sai) da tela cheia do sistema pelo vídeo em tela cheia, e
    /// volta como estava (ui/video.zig, `janela`).
    video_tela_cheia: bool,
    /// A câmera de alguém ou a transmissão em tela cheia (ui/video_chamada.zig): a janela
    /// do sistema vai para a tela cheia junto, e volta como estava.
    video_call_tela_cheia: bool,
    /// A nossa câmera (ui/camera_ui.zig): ligar ou desligar na call, e a prévia das
    /// Configurações (só quando a pessoa clica).
    camera: CameraAcao,
    /// A nossa tela (app_tela.zig).
    tela: TelaAcao,
    /// Grava as configurações (uma mudança que não passa pela tela delas).
    save_settings,
    /// "Testar" de um gatilho (o índice na lista de app.st.gatilhos; app_gatilhos.zig).
    gatilho_teste: usize,
    /// Exportar ou importar o pacote de sons: abre o seletor do sistema (ui/sons_pacote.zig).
    pacote_sons: PacoteSonsAcao,
    reply: Id,
    edit_message: Id,
    save_edit: []const u8,
    cancel_compose,
    delete_message: Id,
    delete_thread: Id,
    edit_place: EditPlace,
    pick_image,
    /// Abre o seletor para o som de um evento (ui/settings_voz.zig sabe qual).
    pick_sound,
    /// Abre o seletor para um som novo da mesa de som (ui/mesa_som.zig).
    pick_board_sound,
    /// Abre o seletor de pasta para o FFmpeg (ui/settings_video.zig).
    pick_ffmpeg_dir,
    /// Abre o seletor de imagem para o papel de parede (ui/wallpaper.zig).
    pick_wallpaper,
    /// Abre o seletor de arquivo para legendar (ui/legenda_gif.zig).
    pick_caption_file,
    /// Abre o seletor para o executável de um jogo (ui/settings_jogos.zig).
    pick_game_exe,
    /// Abre o seletor para a foto da conta (ui/conta_menu.zig).
    pick_avatar,
    restart,
    /// "Apagar todos os dados", confirmado (ui/settings.zig): apaga e fecha o app.
    wipe_data,
    react: struct { id: Id, emoji: types.Reaction },
    /// "Ler em voz alta" no menu da mensagem (app_fala.zig); 0 = parar de ler.
    speak_message: Id,
    /// Põe ou tira a nossa super reação com esse emoji (a contagem muda quando o
    /// gateway confirma: sem Nitro, o Discord recusa e nada muda).
    super_react: struct { id: Id, emoji: types.Reaction },
    open_dm: Id,
    send_dm: struct { user: Id, text: []const u8 },
    /// A caixa da janela flutuante: manda na conversa que ela segue, seja qual for a
    /// aba aberta na principal (texto alocado com o gpa da interface).
    send_to: struct { channel: Id, text: []const u8 },
    /// A janela flutuante (app_flutuante.zig): abrir, fechar, voltar para a principal.
    flutuante: @import("flutuante.zig").Pedido,
    copy: []const u8,
    jump_to: Id,
    /// Abre o canal e vai até a mensagem (buscando em volta dela se preciso).
    /// `id` 0 só abre o canal.
    open_message: struct { channel: Id, id: Id },
    mark_read: Id,
    /// "Marcar pasta como lida": os servidores da pasta `id` (core/pastas.zig).
    mark_folder_read: u64,
    /// "Marcar tudo como lido": todos os servidores e DMs num ack-bulk só.
    mark_all_read,
    /// A conversa está no fim e a janela em foco: lida de verdade.
    channel_seen: Id,
    /// O "×" numa nota de plugin embaixo da mensagem.
    deco_dismiss: struct { run: u32, id: Id },
    /// "Marcar como não lida" a partir desta mensagem.
    mark_unread: Id,
    /// "Marcar como não lida" no menu de um canal ou conversa: a partir da última mensagem.
    mark_channel_unread: Id,
    /// Busca em volta da mensagem (a conversa carregada não chega nela).
    fetch_around: struct { channel: Id, id: Id },
    /// Fora do presente, chegando no fim do que está carregado.
    load_newer: Id,
    /// "Voltar ao presente": a última página no lugar do que está na tela.
    jump_present: Id,
    /// "ir para a primeira" não lida.
    jump_first_unread: Id,
    /// Painel de mensagens fixadas do canal.
    open_pins: Id,
    /// Busca GIFs (texto alocado em `st.gpa`; vazio = em alta).
    gif_search: []const u8,
    gif_favorites,
    /// Estrela de um GIF (na conversa ou no seletor). Textos alocados em `st.gpa`.
    gif_favorite: GifFavorite,
    /// Mudou as pastas da barra (arrastando ou pelos menus): a tela muda na hora e a
    /// conta grava (app_pastas.zig).
    pasta: pastas.Op,
    want_pins: Id,
    /// "Carregar mais" no fim das fixadas.
    more_pins: Id,
    pin_message: struct { channel: Id, id: Id, add: bool },
    /// Votar (ou tirar o voto) numa enquete.
    poll_vote: PollVote,
    /// O formulário de criar enquete (ui/poll_form.zig): a enquete vai alocada com o
    /// c_allocator e passa para a rede.
    send_poll: struct { channel: Id, draft: *polls.Draft },
    /// "Encerrar enquete agora" na mensagem `id` (nossa).
    end_poll: Id,
    /// "Publicar" a mensagem `id` de um canal de anúncios.
    crosspost: Id,
    /// "Seguir canal": o canal de anúncios e o nosso canal que vai receber.
    follow_channel: struct { channel: Id, target: Id },
    /// Abriu a lista de quem reagiu ou votou (`more`: a próxima página).
    want_people: struct { q: PeopleQuery, more: bool = false },
    leave_guild: Id,
    /// Abre a paleta para escolher para onde encaminhar a mensagem.
    forward_pick: Id,
    forward_to: struct { id: Id, to: Id },
    join_invite: InviteCode,
    create_invite: CreateInvite,
    /// Buscar ou enviar as regras e as boas-vindas (o corpo vai alocado com o c_allocator).
    entrada: entrada.Cmd,
    /// Emojis favoritos (ui/emoji_fav.zig; o nome vai alocado com o c_allocator).
    emoji_fav: @import("emoji_favoritos.zig").Cmd,
    /// Denúncia (ui/denuncia.zig; o corpo vai alocado com o c_allocator).
    denuncia: @import("denuncia.zig").Cmd,
    /// Link de convite na tela: busca o cartão (uma vez por código).
    want_invite: InviteCode,
    /// Liga/desliga uma opção do tema atual (índice em `Theme.options`).
    set_theme_option: struct { index: usize, value: bool },
    /// Cor personalizada do tema atual/modo atual; rgba null limpa.
    set_theme_color: struct { slot: u8, rgba: ?u32 },
    /// Família de fonte escolhida nas Configurações (settings.font_ui/font_mono): recarrega.
    apply_font,
    /// Esquece todas as cores personalizadas do tema atual.
    reset_theme_colors,
    /// "Sair": esquece o token e volta para a tela de login.
    logout,
    /// Abre o seletor de arquivos para anexar.
    pick_files,
    /// "Salvar como" de uma exportação ou de uma mídia (o nome sugerido fica em
    /// ui/exportar.zig, que recebe a resposta).
    save_dialog,
    /// Um arquivo só, para a opção de anexo de um comando de bot (ui/interact.zig).
    pick_file,
    remove_upload: usize,
    /// O editor da bandeja (ui/editor_imagem.zig) terminou: o arquivo `index` passa a ser
    /// o PNG editado em `path` (c_allocator, na pasta temporária nossa).
    replace_upload: struct { index: usize, path: [:0]u8, size: u64, width: u16, height: u16 },
    /// O botão "Comprimir" de um arquivo da bandeja (ui/comprimir.zig).
    comprimir_upload: usize,
    /// Ctrl+V com uma imagem na área de transferência.
    paste_image,
    /// Um texto colado que não cabe numa mensagem: vira um .txt na bandeja (c_allocator).
    paste_text_file: []u8,
    /// Um arquivo da nossa pasta temporária que vai para a bandeja (o caminho é do gpa).
    anexar_temporario: [:0]u8,
    /// O áudio gravado na caixa (ui/gravar_audio.zig), já salvo no arquivo
    /// temporário: vai como mensagem de voz onde dá, senão como um anexo comum.
    send_recording: Recording,
    /// Tela de amigos (no lugar da conversa, dentro das mensagens diretas).
    open_friends,
    /// Chegou perto do topo da conversa: busca as mais antigas.
    load_older: Id,
    /// A conversa não carregou: pede de novo.
    retry_history: Id,
    /// Mensagem que não foi: manda de novo ou joga fora.
    resend_message: struct { channel: Id, nonce: u64 },
    discard_message: struct { channel: Id, nonce: u64 },
    /// "Cancelar" na mensagem cujos arquivos estão subindo (core/subida.zig).
    cancel_upload: struct { channel: Id, nonce: u64 },
    /// Um resultado da busca numa DM que não está na lista (fechada): abre a DM com `user`
    /// e vai até a mensagem `id` quando ela chegar.
    open_dm_message: struct { user: Id, id: Id },
    /// O cartão de perfil abriu: busca o perfil completo (uma vez por pessoa).
    /// O perfil de alguém, como aparece no servidor `guild` (0 = o global).
    want_profile: struct { user: Id, guild: Id },
    /// Online, ausente, não perturbe ou invisível (offline), até mudar.
    set_status: types.Status,
    /// O mesmo, por um tempo (`minutes`; 0 = até mudar), escolhido no submenu.
    set_status_for: struct { status: types.Status, minutes: u32 },
    member_role: struct { guild: Id, user: Id, role: Id, add: bool },
    /// Muda uma configuração (índice em settings_state.fields(); booleano
    /// 0/1 ou byte) e salva. Usado pela paleta de comandos.
    set_setting: struct { index: usize, value: u8 },
    /// `from`: de onde foi o clique (o `X-Context-Properties`, core/conta.zig).
    accept_friend: struct { user: Id, from: @import("conta.zig").Origin },
    /// Recusa um pedido, cancela o nosso, desfaz a amizade ou desbloqueia.
    remove_relationship: struct { user: Id, from: @import("conta.zig").Origin },
    /// Perfil grande (o cartão com abas); `tab`: 0 atividade, 1 amigos, 2 servidores.
    open_full_profile: struct { user: Id, tab: u8 = 0, guild: ?Id = null },
    set_note: struct { user: Id, text: []const u8 },
    /// Atividade sem imagem: busca o ícone do jogo (uma vez por aplicação).
    want_app_icon: Id,
    /// Um perfil com efeito abriu: busca o desenho dele (uma vez por efeito).
    want_effect: Id,
    /// Minha conta abriu os enfeites: busca o que a conta tem da loja (uma vez; `again`:
    /// o clique em "Tentar de novo" depois de uma falha).
    want_colecionaveis: bool,
    move_member: struct { guild: Id, user: Id, channel: ?Id },
    moderate: Moderate,
    fetch_bans: struct { req: u32, guild: Id },
    /// Abre/fecha a caixa de entrada (Ctrl+I) e as mensagens salvas.
    toggle_inbox,
    toggle_saved,
    /// Busca (de novo) as menções recentes da aba "Menções".
    fetch_mentions,
    /// Mensagens salvas: no arquivo daqui e na conta do Discord (app_salvas.zig).
    save_message: Id,
    unsave_message: Id,
    /// Troca a anotação (texto alocado com o gpa da interface).
    saved_note: struct { id: Id, text: []const u8 },
    /// Lembretes de mensagens: também só locais (app_lembretes.zig).
    lembrete: @import("lembretes.zig").Action,
    /// Mensagens que se apagam sozinhas: marcar e cancelar (app_autodestruir.zig).
    autodestruir: @import("autodestruir.zig").Action,
    /// Mensagens agendadas: agendar o texto da caixa, editar, reagendar, enviar agora,
    /// cancelar e a lista (app_agendadas.zig).
    agendada: @import("agendadas.zig").Action,
    /// "Cor do servidor": destaque enquanto o servidor está aberto; null limpa.
    set_guild_color: struct { guild: Id, rgb: ?u32 },
    /// Várias contas: troca (desconecta e entra na outra), volta à tela de
    /// login sem esquecer as guardadas, esquece uma conta.
    switch_account: Id,
    add_account,
    remove_account: Id,
    /// Configurações → Privacidade → Apagar cache.
    clear_cache,
    /// Textos alocados com o gpa da interface.
    create_thread: struct { message: Id, name: []const u8 },
    create_post: struct { forum: Id, name: []const u8, content: []const u8, tags: []const Id },
    join_thread: struct { thread: Id, join: bool },
    /// A primeira página (se ainda não veio ou falhou) ou a próxima.
    fetch_threads: struct { channel: Id, archived: bool, private: bool = false },
    /// O que mexe na conta no Discord (app_conta.zig).
    conta: @import("conta.zig").Action,
    /// Segurança e privacidade da conta (app_seguranca.zig; os segredos como `Segredo`).
    seguranca: @import("seguranca.zig").Cmd,
    /// Conjuntos de abas: salvar, trocar, renomear, excluir, sair (app_conjuntos.zig).
    conjunto: @import("conjuntos.zig").Action,
    /// Editar uma thread (nome alocado com o gpa da interface).
    edit_thread: ThreadEdit,
    /// Mídia à vista com o link vencido: manda o lote de core/media_refresh.zig.
    refresh_media,
    /// A aba de figurinhas abriu: busca os pacotes padrão (uma vez).
    fetch_sticker_packs,
    /// Um clique numa figurinha do seletor: manda na conversa.
    send_sticker: struct { channel: Id, sticker: Id },
    /// Um clique numa figurinha que só iria com Nitro, com "Emojis e figurinhas do Nitro
    /// como imagem" ligado: vai como imagem anexada (ui/figurinha_imagem.zig).
    send_sticker_image: struct { channel: Id, sticker: Id, format: u8 },
    /// Um clique num botão, uma escolha num menu, um modal ou um comando:
    /// sempre um pedido só (ui/interact.zig). Textos no c_allocator.
    interaction: interaction.Cmd,
    /// Configurações do servidor (app_servidor.zig). Textos no c_allocator.
    servidor: servidor.Cmd,
    /// Voz e eventos (app_voz_eventos.zig). Textos no c_allocator.
    voz_eventos: voz_eventos.Cmd,
    /// Assistir à transmissão de alguém da call, ou parar (core/transmissao.zig).
    transmissao: transmissao.Cmd,
    /// Pedidos pequenos de um clique (app_extras.zig; listas no c_allocator).
    extras: @import("extras.zig").Cmd,
};
