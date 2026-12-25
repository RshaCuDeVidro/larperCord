//! Gateway falso: roda numa thread e se comporta como o do Discord, emitindo
//! READY, histórico sob demanda, mensagens novas, "digitando", presença e
//! latência. Quando o gateway real existir, ele implementa a mesma interface
//! (recebe `Command`, entrega `Event` no `Sink`) e o resto do app não muda.
const std = @import("std");
const timeline = @import("../platform/timeline.zig");
const sys = @import("../platform/sys.zig");
const c = @import("c");
const types = @import("../core/types.zig");
const relogio_gravacao = @import("../core/relogio_gravacao.zig");
const fake_enfeites = @import("fake_enfeites.zig");
const ev = @import("../core/event.zig");
const Queue = @import("queue.zig").Queue;
const i18n = @import("../ui/i18n.zig");
const leitura = @import("../core/leitura.zig");
const jsonx = @import("jsonx.zig");
const envio_json = @import("envio_json.zig");
const envio = @import("../core/envio.zig");
const envio_limpo = @import("envio_limpo.zig");
const subida = @import("../core/subida.zig");
const salvas_sync = @import("../core/salvas_sync.zig");
const polls = @import("../core/polls.zig");
const social = @import("social.zig");
const thread_json = @import("thread_json.zig");
const stickers = @import("../core/stickers.zig");
const media_refresh = @import("../core/media_refresh.zig");
const moderacao = @import("../core/moderacao.zig");
const Id = types.Id;

const alloc = std.heap.c_allocator;

const voice_mod = @import("voice.zig");
const call_json = @import("call_json.zig");
const member_ask = @import("member_ask.zig");
const member_search = @import("member_search.zig");
const gw_budget = @import("gw_budget.zig");
const fake_interactions = @import("fake_interactions.zig");

/// Um envio com arquivos "subindo" devagar na demonstração (`Gateway.subindo`).
const Subindo = struct { channel: Id, nonce: u64, n: u8, sizes: [subida.max_arquivos]u64, start_ms: i64, msg: types.Message };

pub const Sink = struct {
    ctx: *anyopaque,
    push: *const fn (ctx: *anyopaque, event: ev.Event) void,
};
const links = @import("../core/links.zig");
const rpc_proto = @import("rpc_proto.zig");
const conta_net = @import("conta_net.zig");
const entrada = @import("../core/entrada.zig");
const cores_cargo = @import("../core/cores_cargo.zig");

/// Só o QA: a "rede" parada, como o gateway de verdade numa reconexão (os comandos esperam
/// na fila até ela voltar).
pub var qa_parada = std.atomic.Value(bool).init(false);

/// O que a demonstração "mandou para o Discord" (o QA confere; não há servidor
/// para perguntar). Lido da thread da interface.
pub const sent = struct {
    const A = sys.Atomic(u64);
    /// GET /users/{id}/profile pedidos (o QA confere que o cartão e Minha conta abertos
    /// juntos não viram uma tempestade).
    pub var profile_fetches: A = .init(0);
    /// Pedidos de histórico (GET /channels/{id}/messages) e tudo o que saiu do app
    /// para a rede: o QA confere que trocar de conjunto de abas não vira rajada.
    pub var history_fetches: A = .init(0);
    pub var commands: A = .init(0);
    pub var acks: A = .init(0);
    pub var ack_channel: A = .init(0);
    pub var ack_message: A = .init(0);
    pub var ack_viewed: A = .init(0);
    pub var manual_acks: A = .init(0);
    pub var manual_message: A = .init(0);
    pub var bulks: A = .init(0);
    pub var bulk_len: A = .init(0);
    pub var arounds: A = .init(0);
    /// Mensagens pedidas para o cartão de um link de mensagem (core/link_mensagem.zig).
    pub var mensagem_links: A = .init(0);
    pub var pin_ops: A = .init(0);
    pub var pin_fetches: A = .init(0);
    pub var invite_fetches: A = .init(0);
    pub var invite_creates: A = .init(0);
    pub var invite_age: A = .init(0);
    pub var invite_uses: A = .init(0);
    pub var invite_temporary: A = .init(0);
    pub var invite_joins: A = .init(0);
    pub var searches: A = .init(0);
    pub var search_len: A = .init(0);
    /// A última busca pediu para cuidar do próprio ritmo (`paced`: o 429 volta para ela).
    pub var search_paced: A = .init(0);
    /// Mídia (QA_SUITE=midia): pedidos de links novos e quantos links em cada,
    /// buscas dos pacotes de figurinhas e figurinhas enviadas.
    pub var refreshes: A = .init(0);
    pub var refresh_len: A = .init(0);
    pub var sticker_packs: A = .init(0);
    pub var stickers_sent: A = .init(0);
    pub var sticker_last: A = .init(0);
    /// A consulta da última busca (o QA confere o que iria para o Discord).
    pub var search_params: [1100]u8 = undefined;
    /// Envio, votos, listas sob demanda e fixadas: o corpo ou o caminho do
    /// último pedido, montado como o gateway de verdade monta (net/envio_json.zig).
    pub var sends: A = .init(0);
    pub var send_body: [8192]u8 = undefined;
    pub var send_body_len: A = .init(0);
    /// O tipo da parte de cada arquivo do último envio, separados por vírgula
    /// (envio_json.partType, como o de verdade põe no multipart; vazio = o do curl),
    /// e o caminho do primeiro arquivo.
    pub var send_types: [160]u8 = undefined;
    pub var send_types_len: A = .init(0);
    pub var send_file: [512]u8 = undefined;
    pub var send_file_len: A = .init(0);
    /// O que subiria como o primeiro arquivo do último envio (o começo, até caber aqui, e
    /// o tamanho todo): a cópia sem localização (net/envio_limpo.zig) ou o próprio arquivo.
    pub var send_data: [32 * 1024]u8 = undefined;
    pub var send_data_len: A = .init(0);
    pub var send_data_size: A = .init(0);
    /// Quantos envios foram recusados por não dar para tirar a localização.
    pub var strip_failures: A = .init(0);
    /// Envios com arquivos cancelados no meio da subida (LARPER_DEMO_UPLOAD_KBS) e quantos
    /// arquivos que tinham começado a subir seriam apagados (DELETE /attachments/…).
    pub var upload_cancels: A = .init(0);
    pub var upload_deletes: A = .init(0);
    /// As salvas da conta (core/salvas_sync.zig): listas pedidas, PUTs e DELETEs, e o
    /// caminho e o corpo do último.
    pub var salvas_listas: A = .init(0);
    pub var salvas_put: A = .init(0);
    pub var salvas_del: A = .init(0);
    pub var salvas_ultimo: [160]u8 = undefined;
    pub var salvas_ultimo_len: A = .init(0);
    pub var votes: A = .init(0);
    pub var vote_body: [160]u8 = undefined;
    pub var vote_len: A = .init(0);
    pub var people_fetches: A = .init(0);
    pub var people_path: [400]u8 = undefined;
    pub var people_path_len: A = .init(0);
    pub var pin_pages: A = .init(0);
    pub var pins_path: [320]u8 = undefined;
    pub var pins_path_len: A = .init(0);

    fn keep(buf: []u8, len: *A, text: []const u8) void {
        const n = @min(buf.len, text.len);
        @memcpy(buf[0..n], text[0..n]);
        len.store(n, .release);
    }

    pub fn view(buf: []const u8, len: *const A) []const u8 {
        return buf[0..@min(buf.len, len.load(.acquire))];
    }
    /// Pedidos de lista de membros (op 14) e o canal do último.
    pub var subscribes: A = .init(0);
    pub var sub_channel: A = .init(0);
    /// Pedidos do começo das calls (op 43) e o servidor do último.
    pub var channel_infos: A = .init(0);
    pub var channel_info_guild: A = .init(0);
    /// Op 8 (membros dos autores de uma página, net/member_ask.zig), pela mesma fila do
    /// gateway de verdade (net/gw_budget.zig): quantos saíram, o servidor, o tamanho e a
    /// hora (relógio monotônico) do último, as páginas que pediram membros, os pedidos de
    /// página com membros (`member_fetches`), os IDs pedidos de novo, os pedidos com
    /// servidor errado (DM ou grupo pedindo, ou outro servidor) e os que o Discord
    /// recusaria (um segundo do mesmo servidor em menos de 30 s). Os três últimos: 0.
    pub var member_requests: A = .init(0);
    /// Só os do servidor grande (o QA conta um servidor só; os outros seguem no ritmo
    /// deles): quantos, a hora do último e o tamanho do primeiro.
    pub var member_large: A = .init(0);
    pub var member_large_at: A = .init(0);
    pub var member_large_first_n: A = .init(0);
    pub var member_guild: A = .init(0);
    pub var member_n: A = .init(0);
    pub var member_at: A = .init(0);
    pub var member_pages: A = .init(0);
    pub var member_fetches: A = .init(0);
    pub var member_repeats: A = .init(0);
    pub var member_wrong: A = .init(0);
    pub var member_refused: A = .init(0);
    /// Op 8 esperando na fila agora, e pedidos da última página de um canal que já tinha
    /// pedido nesta sessão (o QA confere que nada recarrega à toa).
    pub var member_queued: A = .init(0);
    /// A busca do `@` (op 8 com `query`, net/member_search.zig), pela mesma fila: quantas
    /// saíram, a última (texto, servidor, hora no relógio monotônico) e quantas respostas
    /// voltaram. As que o Discord recusaria (o mesmo servidor em menos de 30 s, contando
    /// o outro op 8) entram em `member_refused`, e as sem servidor em `member_wrong`.
    pub var member_searches: A = .init(0);
    pub var member_query: [member_search.max_len]u8 = undefined;
    pub var member_query_len: A = .init(0);
    pub var member_query_guild: A = .init(0);
    pub var member_query_at: A = .init(0);
    pub var member_answers: A = .init(0);
    pub var history_refetches: A = .init(0);
    pub var create_dms: A = .init(0);
    /// GET /channels/{id}: a DM que apareceu só por uma mensagem, e qual foi a última.
    pub var fetch_channels: A = .init(0);
    pub var fetch_channel: A = .init(0);
    /// Mensagens que o "servidor" aceitou e recusou pelo modo lento.
    pub var messages: A = .init(0);
    pub var slowmode_refusals: A = .init(0);
    /// Calls de DM: pedidos de tocar e de parar de tocar, e o último op 4 e
    /// corpo do stop-ringing, montados como no gateway de verdade.
    pub var rings: A = .init(0);
    pub var ring_channel: A = .init(0);
    pub var stop_rings: A = .init(0);
    pub var op4: [256]u8 = undefined;
    pub var op4_len: A = .init(0);
    /// O último volume mandado para o motor de voz: de quem e o ganho em milésimos
    /// (zero com o "Silenciar para mim").
    pub var gain_user: A = .init(0);
    pub var gain_milli: A = .init(0);
    /// O último "tirar ruído / igualar volume" mandado: a pessoa e os dois bits.
    pub var dsp_user: A = .init(0);
    pub var dsp_bits: A = .init(0);
    pub var stop_body: [64]u8 = undefined;
    pub var stop_body_len: A = .init(0);
    /// Pedidos de mensagem e grupos: quantos e o último ("PUT /channels/…").
    pub var socials: A = .init(0);
    pub var social_len: A = .init(0);
    pub var social_req: [128]u8 = undefined;
    /// Rich Presence: quantos op 3 com atividade iriam para o Discord e o último.
    pub var presences: A = .init(0);
    pub var presence_len: A = .init(0);
    pub var presence: [4096]u8 = undefined;
    /// GIFs favoritos gravados (PATCH) e se o resto das configurações continuou
    /// igual byte a byte depois da última gravação (1) ou não (0).
    pub var gif_favorite_writes: A = .init(0);
    pub var frecency_intact: A = .init(1);
    /// Moderação: quantos pedidos e o último como sairia para o Discord
    /// ("MÉTODO caminho", corpo e a linha do motivo, uma por linha).
    pub var mods: A = .init(0);
    pub var mod_len: A = .init(0);
    pub var mod_req: [moderacao.motivo_buf_len + 256]u8 = undefined;
    pub var bans_fetches: A = .init(0);
    /// Regras e boas-vindas: quantas vezes buscou/enviou, e o último corpo enviado.
    pub var entrada_forms: A = .init(0);
    pub var entrada_form_sends: A = .init(0);
    pub var entrada_onboardings: A = .init(0);
    pub var entrada_onboarding_sends: A = .init(0);
    pub var entrada_onboarding_first: A = .init(0);
    pub var entrada_len: A = .init(0);
    pub var entrada_body: [4096]u8 = undefined;
};

/// O canal das enquetes da demonstração (#geral de "os larpers"): uma de uma
/// escolha, uma de várias, uma mensagem com muitas reações e 60 fixadas.
pub const poll_channel: Id = 503_005;
/// Onde ficam, contando do fim do histórico.
const poll_backs = [_]usize{ 3, 7 };
/// Votos dos outros em cada opção (a primeira tem página a mais de quem votou).
const poll_counts = [_][4]u32{ .{ 30, 3, 2, 1 }, .{ 4, 6, 2, 0 } };
/// Quantas reagiram com 🎉 na última mensagem do canal (e duas super reações).
const party_count = 30;

/// As configurações de frecência da conta da demonstração (o que GET e PATCH
/// /users/@me/settings-proto/2 leem e gravam): campos que não são os favoritos antes e
/// depois deles, para o QA conferir que gravar um favorito não mexe no resto.
const frecency_head = "\x0a\x04\x08\x02\x10\x01" ++ "\x1a\x06\x0a\x04\x0a\x02ab";
const frecency_tail = "\x22\x09\x0a\x07\x0a\x03abc\x10\x07" ++ "\xa2\x06\x02\x08\x01";
const gif_favorites = @import("../core/gif_favorites.zig");

/// O que o Discord responde quando quer um captcha (chave de mentira).
const captcha_body = "{\"captcha_key\":[\"captcha-required\"],\"captcha_sitekey\":\"00000000-0000-0000-0000-000000000000\",\"captcha_service\":\"hcaptcha\"}";

const demo_gifs = [_][]const u8{ "dancing cat", "thumbs up", "good morning", "laughing", "confused", "applause", "typing fast", "shrug" };
/// O tamanho de cada um, de formatos diferentes como os de verdade: o mosaico do seletor
/// mostra a altura de cada GIF pela proporção dele.
const demo_sizes = [_][2]u16{ .{ 480, 270 }, .{ 300, 300 }, .{ 360, 480 }, .{ 480, 360 }, .{ 498, 280 }, .{ 320, 400 }, .{ 480, 200 }, .{ 400, 400 } };

fn demoGifItem(name: []const u8, i: usize) !types.Gif {
    var slug_buf: [32]u8 = undefined;
    const slug = slug_buf[0..name.len];
    for (name, slug) |ch, *o| o.* = if (ch == ' ') '-' else ch;
    return .{
        .url = try std.fmt.allocPrint(alloc, "https://tenor.com/view/{s}-gif-{d}", .{ slug, 1000 + i }),
        .src = try alloc.dupe(u8, "demo:gif"),
        .preview = try std.fmt.allocPrint(alloc, "demo:{d}", .{i % 3 + 1}),
        .title = try alloc.dupe(u8, name),
        .width = demo_sizes[i % demo_sizes.len][0],
        .height = demo_sizes[i % demo_sizes.len][1],
    };
}

fn freeGif(it: types.Gif) void {
    alloc.free(it.url);
    alloc.free(it.src);
    alloc.free(it.preview);
    alloc.free(it.title);
    alloc.free(it.full);
}

pub const Gateway = struct {
    commands: Queue(ev.Command),
    sink: Sink,
    thread: ?*c.SDL_Thread = null,
    live: bool,
    rng: std.Random.DefaultPrng,
    hot_channel: Id = 0,
    last_live: Id = 0,
    last_live_channel: Id = 0,
    next_live_ms: i64 = 0,
    pending_typing: ?struct { channel: Id, user: Id, at_ms: i64 } = null,
    next_latency_ms: i64 = 0,
    search_indexed: bool = false,
    voice: ?*voice_mod.Voice = null,
    voice_channel: ?Id = null,
    /// O servidor da call (0 numa DM ou grupo, e fora de call): vai no op 4.
    voice_guild: Id = 0,
    /// A nossa câmera ligada na call de demonstração (volta pela recepção, net/video_envia.zig Eco).
    camera_on: bool = false,
    voice_mute: bool = false,
    voice_deaf: bool = false,
    /// A call que começou quando entramos num canal de voz vazio (o AFK): acaba
    /// quando saímos, com o VOICE_CHANNEL_START_TIME_UPDATE de cada ponta.
    own_session: ?struct { channel: Id, start_s: i64 } = null,
    /// Calls de DM da demonstração: quem vai atender a que fizemos (e
    /// quando), quem está do outro lado e a conversa que toca para nós.
    call_answer: ?struct { channel: Id, user: Id, at_ms: i64 } = null,
    call_peer: ?struct { channel: Id, user: Id } = null,
    ringing_me: Id = 0,
    nonce_replies: std.ArrayList(struct { at_ms: i64, msg: types.Message }) = .empty,
    /// Envios com arquivos "subindo" devagar (LARPER_DEMO_UPLOAD_KBS), como o de verdade:
    /// o andamento de cada arquivo, o cancelar e a confirmação só no fim.
    subindo: std.ArrayList(Subindo) = .empty,
    history_replies: std.ArrayList(struct { at_ms: i64, channel: Id, members: Id = 0 }) = .empty,
    /// Op 8, como o gateway de verdade: quem já é membro conhecido ou foi pedido, e a
    /// mesma fila (um por servidor a cada 30 s, as páginas se juntando). A resposta
    /// (GUILD_MEMBERS_CHUNK) chega um pouco depois do envio. `asked` e `members_last`
    /// conferem à parte o que saiu: algum ID duas vezes, ou o mesmo servidor em menos
    /// de 30 s (o Discord recusaria).
    members_ask: member_ask.Asker = .{},
    member_out: gw_budget.Outbox = .{},
    member_replies: std.ArrayList(struct { at_ms: i64, req: member_ask.Request }) = .empty,
    /// A busca do `@`, como o gateway de verdade (net/member_search.zig), na mesma fila; a
    /// resposta chega um pouco depois do envio, filtrada pelo começo do nome.
    searcher: member_search.Searcher = .{},
    search_seq: u32 = 0,
    search_replies: std.ArrayList(struct { at_ms: i64, seq: u32 }) = .empty,
    asked: std.AutoHashMapUnmanaged([2]Id, void) = .empty,
    members_last: std.AutoHashMapUnmanaged(Id, i64) = .empty,
    /// Canais que já pediram a última página nesta sessão.
    history_asked: std.AutoHashMapUnmanaged(Id, void) = .empty,
    /// Servidores cujos cargos já foram mandados.
    roles_sent: u64 = 0,
    /// LARPER_FLOOD=N: N trocas de presença por segundo (teste de carga,
    /// como um servidor grande).
    flood_per_s: u32 = 0,
    next_flood_ms: i64 = std.math.maxInt(i64),
    /// Começo da sessão: o histórico de um canal é sempre o mesmo dentro
    /// dela (mesmos IDs, como no Discord), mesmo pedido de novo.
    epoch_ms: i64 = 0,
    /// A mesma fila do gateway de verdade (um ack por canal a cada ~3 s).
    acks: leitura.AckQueue = .{},
    /// Fixadas da demonstração, por canal (preenche ao primeiro uso).
    pins: std.ArrayList(struct { channel: Id, id: Id }) = .empty,
    pins_seeded: std.AutoHashMapUnmanaged(Id, void) = .empty,
    /// As menções recentes que foram mostradas: a busca em volta traz as mesmas.
    mention_log: []types.Message = &.{},
    /// Threads e posts da demonstração: o que cada uma tem de conversa.
    threads: std.AutoHashMapUnmanaged(Id, DemoThread) = .empty,
    /// As notificações de cada thread, como o Discord guardaria (net/fake_extras.zig).
    thread_notifs: std.AutoHashMapUnmanaged(Id, ThreadNotif) = .empty,
    /// Enquetes da demonstração: as mensagens e em que opções votamos (bits).
    poll_ids: [poll_backs.len]Id = @splat(0),
    poll_mine: [poll_backs.len]u16 = @splat(0),
    /// As enquetes criadas nesta sessão (as últimas), para "Encerrar enquete agora".
    made_polls: [8]MadePoll = @splat(.{}),
    made_next: usize = 0,
    party_msg: Id = 0,
    /// Modo lento do lado do "servidor": quando mandamos por último em cada canal.
    slow_sent: std.AutoHashMapUnmanaged(Id, i64) = .empty,
    /// Quem está no grupo agora (entra e sai gente pelo menu do grupo).
    group_now: [social.group_max]Id = blk: {
        var a: [social.group_max]Id = @splat(0);
        @memcpy(a[0..group_members.len], &group_members);
        break :blk a;
    },
    group_n: usize = group_members.len,
    /// Rich Presence: a atividade de agora (como no gateway de verdade) e o
    /// nosso status, que vai junto no op 3.
    presence: rpc_proto.Presence = .{},
    my_status: types.Status = .online,
    /// Até quando vale o status escolhido (0 = até mudar): passou, a demonstração
    /// avisa como o gateway de verdade (net/conta_net.zig).
    status_until: i64 = 0,
    /// O status personalizado de agora (net/fake_conta.zig guarda), que também
    /// vai no op 3, como no gateway de verdade.
    conta: conta_net.NetState = .{},
    /// FrecencyUserSettings da demonstração (vazio até o primeiro pedido).
    frecency: std.ArrayList(u8) = .empty,
    /// Moderação na demonstração: quem saiu (expulso ou banido) de cada
    /// servidor, os banimentos, os castigos (s Unix) e mudo/surdo de quem está em call.
    removed: std.AutoHashMapUnmanaged([2]Id, void) = .empty,
    bans: std.ArrayList(struct { guild: Id, user: Id, motivo: []const u8 }) = .empty,
    bans_seeded: bool = false,
    timeouts: std.AutoHashMapUnmanaged([2]Id, u32) = .empty,
    vflags: std.AutoHashMapUnmanaged(Id, ev.VoiceFlags) = .empty,
    /// A transmissão de mentira que estamos vendo (a thread de voz local como `tela`).
    stream: ?*voice_mod.Voice = null,
    /// A nossa transmissão na demonstração (a thread de voz local como `tela_envio`: a tela de
    /// teste codificada volta pela recepção, sem rede).
    go_live: ?*voice_mod.Voice = null,
    /// O que cada pessoa é da gente agora (amigo, pedido, bloqueado), do que já
    /// saiu: o pedido pelo nome de usuário responde como o Discord (fake_conta.zig).
    rels: std.AutoHashMapUnmanaged(Id, types.Relationship) = .empty,

    pub fn start(g: *Gateway) !void {
        // Navegador: sem thread; a página chama `pump` a cada quadro.
        if (sys.web) return g.begin();
        g.thread = c.SDL_CreateThread(threadMain, "gateway", g) orelse return error.SdlThread;
    }

    /// Navegador (App.webFrame): uma volta do laço da thread, sem esperar.
    pub fn pump(g: *Gateway) void {
        g.run() catch |err| std.log.err("gateway: {t}", .{err});
    }

    /// A transmissão de mentira que estamos vendo: a mesma thread de voz local, como
    /// `tela`, com o padrão VP8 (net/fake_video.zig).
    fn stopStream(g: *Gateway) void {
        const vc = g.stream orelse return;
        vc.stop();
        vc.deinit();
        alloc.destroy(vc);
        g.stream = null;
    }

    fn watchStream(g: *Gateway, a: @import("../core/transmissao.zig").Alvo) void {
        g.stopStream();
        g.emit(.{ .transmissao = .{ .situacao = .{ .user = a.user, .s = .pedindo } } });
        // Só quem está AO VIVO na call em que estamos (o Discord responderia STREAM_DELETE).
        const vf = g.vflags.get(a.user) orelse ev.VoiceFlags{};
        if (!vf.self_stream or g.voice_channel == null or g.voice_channel.? != a.channel or sys.web) {
            g.emit(.{ .transmissao = .{ .situacao = .{ .user = a.user, .s = .acabou, .motivo = .outro } } });
            return;
        }
        g.emit(.{ .transmissao = .{ .espectadores = .{ .user = a.user, .n = 2, .pausada = false } } });
        const vc = alloc.create(voice_mod.Voice) catch return;
        vc.* = voice_mod.Voice.init(g.sink, a.guild, a.channel, me_id, "", "", "", true, false);
        vc.local = true;
        vc.tipo = .tela;
        vc.dono = a.user;
        vc.demo_video = a.user;
        vc.start() catch {
            vc.deinit();
            alloc.destroy(vc);
            return;
        };
        g.stream = vc;
    }

    /// A miniatura de uma transmissão da demonstração: uma das imagens geradas
    /// ("demo:3", 960×540), com uma versão nova a cada minuto, como o endereço que o
    /// Discord devolve muda a cada miniatura nova. Quem não está AO VIVO: não veio.
    fn miniatura(g: *Gateway, a: @import("../core/transmissao.zig").Alvo) void {
        const vf = g.vflags.get(a.user) orelse ev.VoiceFlags{};
        const agora = nowMs();
        var b: [48]u8 = undefined;
        const url: ?[]u8 = if (!vf.self_stream) null else blk: {
            const s = std.fmt.bufPrint(&b, "demo:3?v={d}", .{@divTrunc(agora, 60_000)}) catch break :blk null;
            break :blk alloc.dupe(u8, s) catch null;
        };
        g.emit(.{ .transmissao = .{ .miniatura = .{ .alvo = a, .url = url, .ms = agora } } });
    }

    fn stopGoLive(g: *Gateway) bool {
        const vc = g.go_live orelse return false;
        vc.stop();
        vc.deinit();
        alloc.destroy(vc);
        g.go_live = null;
        return true;
    }

    fn vozEu(g: *Gateway, ao_vivo: bool) void {
        g.emit(.{ .voice_state = .{ .channel = g.voice_channel, .user = me_id, .flags = .{ .self_mute = g.voice_mute, .self_deaf = g.voice_deaf, .self_video = g.camera_on, .self_stream = ao_vivo } } });
    }

    /// Transmitir a nossa tela na call da demonstração: o Discord de mentira responde como o
    /// de verdade (no ar, dois assistindo e o selo AO VIVO na nossa voz).
    fn goLive(g: *Gateway, a: @import("../core/transmissao.zig").Alvo) void {
        _ = g.stopGoLive();
        g.emit(.{ .transmissao = .{ .nossa = .{ .s = .pedindo } } });
        if (g.voice_channel == null or g.voice_channel.? != a.channel or sys.web) {
            g.emit(.{ .transmissao = .{ .nossa = .{ .s = .acabou, .motivo = .outro } } });
            return;
        }
        const vc = alloc.create(voice_mod.Voice) catch return;
        vc.* = voice_mod.Voice.init(g.sink, a.guild, a.channel, me_id, "", "", "", true, false);
        vc.local = true;
        vc.tipo = .tela_envio;
        vc.dono = me_id;
        vc.start() catch {
            vc.deinit();
            alloc.destroy(vc);
            g.emit(.{ .transmissao = .{ .nossa = .{ .s = .acabou, .motivo = .caiu } } });
            return;
        };
        g.go_live = vc;
        g.emit(.{ .transmissao = .{ .nossa_espectadores = .{ .n = 2, .pausada = false } } });
        g.vozEu(true);
    }

    /// A call da demonstração: só o áudio local (net/voice.zig, `local`).
    fn stopVoice(g: *Gateway) void {
        const vc = g.voice orelse return;
        vc.stop();
        vc.deinit();
        alloc.destroy(vc);
        g.voice = null;
    }

    fn startVoice(g: *Gateway, guild: Id, channel: Id, mute: bool, deaf: bool) void {
        g.stopVoice();
        // Navegador: a call aparece, sem microfone nem som (o áudio local precisa de thread).
        if (sys.web) return;
        const vc = alloc.create(voice_mod.Voice) catch return;
        vc.* = voice_mod.Voice.init(g.sink, guild, channel, me_id, "", "", "", mute, deaf);
        vc.local = true;
        // Nas calls com a duda, a câmera dela passa pelo caminho de verdade do vídeo.
        for (0..guilds.len) |gi| if (channel == channelId(gi, 13)) {
            vc.demo_video = demo_camera;
        };
        vc.start() catch {
            vc.deinit();
            alloc.destroy(vc);
            return;
        };
        g.voice = vc;
    }

    /// Os três primeiros GIFs da demonstração já favoritos, o mais novo primeiro.
    fn seedFrecency(g: *Gateway) !void {
        if (g.frecency.items.len > 0) return;
        try g.frecency.appendSlice(alloc, frecency_head ++ "\x12\x00" ++ frecency_tail);
        var i: usize = 3;
        while (i > 0) {
            i -= 1;
            const it = try demoGifItem(demo_gifs[i], i);
            defer freeGif(it);
            const out = (try gif_favorites.edit(alloc, g.frecency.items, .{ .add = .{ .url = it.url, .src = it.src, .width = it.width, .height = it.height } })) orelse continue;
            defer alloc.free(out);
            g.frecency.clearRetainingCapacity();
            try g.frecency.appendSlice(alloc, out);
        }
    }

    fn emitFavorites(g: *Gateway, req: u32) !void {
        const favs = try gif_favorites.parse(alloc, g.frecency.items);
        defer alloc.free(favs);
        const items = try alloc.alloc(types.Gif, favs.len);
        for (favs, items) |f, *it| it.* = .{ .url = try alloc.dupe(u8, f.url), .src = try alloc.dupe(u8, f.src), .width = @intCast(@min(f.width, 65535)), .height = @intCast(@min(f.height, 65535)) };
        g.emit(.{ .gifs = .{ .req = req, .favorites = true, .items = items } });
    }

    pub fn stop(g: *Gateway) void {
        // A rede parada do QA não segura o fim.
        qa_parada.store(false, .release);
        g.commands.push(.shutdown);
        if (g.thread) |t| c.SDL_WaitThread(t, null);
        // Navegador: o que o fim da thread faria (ver `run`).
        if (sys.web) {
            g.stopVoice();
            g.frecency.deinit(alloc);
        }
        g.presence.deinit(alloc);
        g.conta.deinit();
        @import("fake_conta.zig").deinit();
        @import("fake_pastas.zig").deinit();
        g.rels.deinit(alloc);
    }

    /// Rich Presence: o mesmo op 3 que o gateway de verdade mandaria (o QA
    /// confere) e a nossa linha na interface. A aplicação tem nome inventado.
    fn setActivity(g: *Gateway, app: Id, act: ?*rpc_proto.Activity) void {
        defer if (act) |a| alloc.destroy(a);
        if (act != null and !g.presence.known(app)) g.presence.learn(alloc, app, "{\"name\":\"Jogo de Teste\"}", false, "[{\"id\":\"4242\",\"type\":1,\"name\":\"logo\"}]");
        g.presence.set(alloc, app, act);
        g.notePresence();
    }

    /// O jogo aberto (core/jogos.zig): o mesmo op 3, com as duas atividades.
    fn setGame(g: *Gateway, game: ?*rpc_proto.Game) void {
        defer if (game) |x| alloc.destroy(x);
        g.presence.setGame(alloc, game);
        g.notePresence();
    }

    /// A música do Spotify (net/spotify_presenca.zig): o mesmo op 3, no lugar dela.
    fn setMusic(g: *Gateway, act: ?*rpc_proto.Activity) void {
        defer if (act) |a| alloc.destroy(a);
        g.presence.setMusic(alloc, act);
        g.notePresence();
    }

    /// Anota o op 3 que iria para o Discord (o QA confere) e muda a nossa linha.
    fn notePresence(g: *Gateway) void {
        g.recordOp3();
        g.emit(g.presence.meEvent(alloc, me_id, g.my_status));
    }

    fn recordOp3(g: *Gateway) void {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(alloc);
        conta_net.writeOp3(&out, g.my_status, g.conta.away, g.conta.custom, g.presence.activityList()) catch return;
        const n = @min(out.items.len, sent.presence.len);
        @memcpy(sent.presence[0..n], out.items[0..n]);
        sent.presence_len.store(n, .release);
        _ = sent.presences.fetchAdd(1, .release);
    }

    /// Pedidos de mensagem e grupo: anota o pedido que iria para o Discord e
    /// responde com os eventos que o gateway de verdade manda.
    fn socialCmd(g: *Gateway, sc: ev.Social) !void {
        var pb: [96]u8 = undefined;
        if (social.build(&pb, sc)) |rq| {
            const t = std.fmt.bufPrint(&sent.social_req, "{s} {s}", .{ rq.method, rq.path }) catch "";
            sent.social_len.store(t.len, .monotonic);
        }
        _ = sent.socials.fetchAdd(1, .monotonic);
        switch (sc) {
            .accept_request => |ch| g.emit(.{ .channel_upsert = try requestDm(ch, .none) orelse return }),
            .reject_request, .leave_group => |ch| g.emit(.{ .channel_delete = ch }),
            .add_member => |m| {
                if (m.channel != group_id or g.group_n == g.group_now.len) return;
                if (std.mem.indexOfScalar(Id, g.group_now[0..g.group_n], m.user) != null) return;
                g.group_now[g.group_n] = m.user;
                g.group_n += 1;
                g.emit(.{ .recipient = .{ .channel = m.channel, .user = m.user, .add = true } });
            },
            .remove_member => |m| {
                if (m.channel != group_id) return;
                const at = std.mem.indexOfScalar(Id, g.group_now[0..g.group_n], m.user) orelse return;
                std.mem.copyForwards(Id, g.group_now[at .. g.group_n - 1], g.group_now[at + 1 .. g.group_n]);
                g.group_n -= 1;
                g.emit(.{ .recipient = .{ .channel = m.channel, .user = m.user, .add = false } });
            },
        }
    }

    /// Quem atende a call do grupo e quantos tocam: só quem está no grupo agora
    /// (o menu do grupo põe e tira gente).
    fn groupCaller(g: *const Gateway) ?Id {
        return if (g.group_n > 0) g.group_now[0] else null;
    }
    fn groupRinging(g: *const Gateway) u8 {
        return @intCast(@min(g.group_n, 255));
    }

    /// Editar servidor ou grupo: volta como o gateway de verdade, com o
    /// servidor ou canal inteiro. O que não mudou vem da semente.
    fn editPlace(g: *Gateway, e: ev.EditPlace) !void {
        defer {
            if (e.name) |t| alloc.free(t);
            if (e.description) |t| alloc.free(t);
            for ([_]ev.ImageChange{ e.icon, e.banner }) |ch| switch (ch) {
                .path => |p| alloc.free(p),
                else => {},
            };
        }
        const new_image = struct {
            fn f(ch: ev.ImageChange, demo: []const u8) !?[]const u8 {
                return if (ch == .path) try alloc.dupe(u8, demo) else null;
            }
        }.f;
        if (e.group) {
            const now = g.group_now[0..g.group_n];
            g.emit(.{ .channel_upsert = .{
                .id = e.id,
                .guild = 0,
                .name = try alloc.dupe(u8, e.name orelse pick("rolê de sexta", "friday hangout")),
                .topic = try alloc.dupe(u8, ""),
                .position = 2,
                .recipient = if (now.len > 0) now[0] else 0,
                .recipients = if (now.len > 0) try alloc.dupe(Id, now) else &.{},
                .group = true,
                .owner = me_id,
                .icon = try new_image(e.icon, "demo:icon:3"),
            } });
            return;
        }
        const i: usize = @intCast((e.id - guildId(0)) / 1000);
        const seed = guilds[i];
        g.emit(.{ .guild_create = .{
            .guild = .{
                .id = e.id,
                .name = try alloc.dupe(u8, e.name orelse pick(seed.name, seed.name_en)),
                .acronym = try alloc.dupe(u8, pick(seed.acronym, seed.acronym_en)),
                .color = seed.color,
                .icon = try new_image(e.icon, "demo:icon:3"),
                .banner = try new_image(e.banner, "demo:2"),
                .can_banner = i < 2,
                .onboarding = i == entrada_guild,
                .boas_vindas = i == boas_vindas_guild,
                .cores_cargo = i == 0,
                .description = if (e.description) |t| try alloc.dupe(u8, t) else "",
                .owner = if (i == 0) me_id else 1001,
            },
            .channels = try alloc.alloc(types.Channel, 0),
            .voice = try alloc.alloc([2]Id, 0),
        } });
    }

    pub fn emit(g: *Gateway, e: ev.Event) void {
        if (e == .relationship) g.rels.put(alloc, e.relationship.user, e.relationship.kind) catch {};
        g.sink.push(g.sink.ctx, e);
    }

    /// Regras e boas-vindas do servidor de demonstração (`entrada_guild`): responde como o
    /// Discord, e guarda o que foi enviado em `sent` para o QA conferir.
    fn demoEntrada(g: *Gateway, cmd: entrada.Cmd) !void {
        defer entrada.freeCmd(alloc, cmd);
        const target: Id = switch (cmd) {
            .form, .onboarding => |gid| gid,
            .send_form => |x| x.guild,
            .send_onboarding => |x| x.guild,
        };
        const ours = target == guildId(entrada_guild);
        switch (cmd) {
            .form => |gid| {
                _ = sent.entrada_forms.fetchAdd(1, .monotonic);
                if (!ours) return g.emit(.{ .entrada = .{ .form = .{ .guild = gid, .status = .not_found } } });
                g.emit(.{ .entrada = .{ .form = .{ .guild = gid, .status = .ok, .body = try alloc.dupe(u8, pick(demo_form_pt, demo_form_en)) } } });
            },
            .send_form => |sf| {
                _ = sent.entrada_form_sends.fetchAdd(1, .monotonic);
                keepEntrada(sf.body);
                g.emit(.{ .entrada = .{ .form_sent = .{ .guild = sf.guild, .status = if (ours) .ok else .failed, .application = .approved } } });
                // Aprovado: o GUILD_MEMBER_UPDATE chega sem o `pending`.
                if (ours) g.emit(.{ .entrada = .{ .pending = .{ .guild = sf.guild, .pending = false } } });
            },
            .onboarding => |gid| {
                _ = sent.entrada_onboardings.fetchAdd(1, .monotonic);
                if (!ours) return g.emit(.{ .entrada = .{ .onboarding = .{ .guild = gid, .status = .forbidden } } });
                g.emit(.{ .entrada = .{ .onboarding = .{ .guild = gid, .status = .ok, .body = try alloc.dupe(u8, pick(demo_onboarding_pt, demo_onboarding_en)) } } });
            },
            .send_onboarding => |so| {
                _ = sent.entrada_onboarding_sends.fetchAdd(1, .monotonic);
                sent.entrada_onboarding_first.store(@intFromBool(so.first), .monotonic);
                keepEntrada(so.body);
                g.emit(.{ .entrada = .{ .onboarding_sent = .{ .guild = so.guild, .status = if (ours) .ok else .failed } } });
            },
        }
    }

    fn threadMain(data: ?*anyopaque) callconv(.c) c_int {
        const g: *Gateway = @ptrCast(@alignCast(data.?));
        g.run() catch |err| std.log.err("gateway: {t}", .{err});
        return 0;
    }

    /// A abertura: o READY e o resto que o gateway de verdade manda antes de ficar pronto.
    fn begin(g: *Gateway) !void {
        // LARPER_DEMO_READY_MS: o READY demora como o de verdade (rede, TLS, o READY de
        // uma conta grande), para medir e testar a abertura pelo retrato em disco. O
        // que a interface pedir nesse meio-tempo espera na fila, como no gateway real.
        if (c.SDL_getenv("LARPER_DEMO_READY_MS")) |v| c.SDL_Delay(std.fmt.parseInt(u32, std.mem.span(v), 10) catch 0);
        timeline.mark(.gateway);
        // LARPER_DEMO_EPOCH_MS: o começo da sessão vem de fora. O QA da abertura pelo
        // retrato abre a demonstração duas vezes, e as conversas têm de ser as mesmas
        // nas duas (mesmos IDs), como no Discord.
        g.epoch_ms = if (c.SDL_getenv("LARPER_DEMO_EPOCH_MS")) |v| std.fmt.parseInt(i64, std.mem.span(v), 10) catch nowMs() else nowMs();
        g.emit(.{ .ready = try buildReady() });
        g.emit(.{ .read_states = .{ .entries = try demoReadStates(g.epoch_ms) } });
        // Quem está em call na demonstração: um mudo, uma surda, um mudado pelo servidor.
        for (demo_vflags) |vf| {
            try g.vflags.put(alloc, vf.user, vf.flags);
            g.emit(.{ .voice_member_flags = .{ .user = vf.user, .flags = vf.flags } });
        }
        // O @everyone do segundo servidor (que não é nosso): com ele, o #bugs
        // e o AFK de lá aparecem trancados (demoOverwrites).
        {
            const rs = try alloc.alloc(types.Role, 1);
            rs[0] = .{ .id = guildId(1), .guild = guildId(1), .name = try alloc.dupe(u8, "@everyone"), .permissions = types.perm.view_channel | types.perm.send_messages | types.perm.read_history | types.perm.connect };
            g.emit(.{ .roles = .{ .guild = guildId(1), .roles = rs } });
            // Igual no servidor das threads sem permissão: nada de responder
            // nelas nem de criar novas (ver `demoThreads`).
            const rs2 = try alloc.alloc(types.Role, 1);
            rs2[0] = .{ .id = guildId(locked_guild), .guild = guildId(locked_guild), .name = try alloc.dupe(u8, "@everyone"), .permissions = rs[0].permissions };
            g.emit(.{ .roles = .{ .guild = guildId(locked_guild), .roles = rs2 } });
        }
        for (relations, 0..) |rel, i| g.emit(.{ .relationship = .{ .user = rel.user, .kind = rel.kind, .since_ms = nowMs() - @as(i64, @intCast(i + 1)) * 97 * 86_400_000 } });
        // Nosso membro em dois servidores: de castigo por 3 h no "Minecraft SMP" e
        // em quarentena do AutoMod (nome) no "CTF da madrugada".
        g.emit(.{ .my_limits = .{ .guild = guildId(timeout_guild), .timeout_until_ms = nowMs() + 3 * 3_600_000 } });
        g.emit(.{ .my_limits = .{ .guild = guildId(quarantine_guild), .member_flags = 1 << 7 } });
        try g.demoActivities();
        try g.demoFaces();
        // As configurações vão junto no READY (net/fake_pastas.zig): o app guarda a cópia.
        const folders = try demoFolders();
        try @import("fake_pastas.zig").ready(folders);
        g.emit(.{ .guild_folders = folders });
        try g.demoThreads();
        try g.demoEmojis();
        try g.demoStickers();
        g.emit(.{ .status = .ready });
        // LARPER_DEMO_ACAO: o que o Discord exigiria da conta (REQUIRE_VERIFIED_PHONE…), para
        // ver o aviso de ui/acao_conta.zig na demonstração e nos prints.
        if (c.SDL_getenv("LARPER_DEMO_ACAO")) |v| g.emit(.{ .acao_conta = @import("../core/acao_conta.zig").deTexto(std.mem.span(v)) });
        g.next_live_ms = nowMs() + 6000;
        if (c.SDL_getenv("LARPER_FLOOD")) |f| {
            g.flood_per_s = std.fmt.parseInt(u32, std.mem.span(f), 10) catch 0;
            if (g.flood_per_s > 0) g.next_flood_ms = nowMs() + 500;
        }
        g.next_latency_ms = nowMs() + 1500;
    }

    /// O laço da thread. No navegador (sem thread), cada chamada de `pump` é uma volta
    /// sem esperar, e o fim dela fica para `stop`.
    fn run(g: *Gateway) !void {
        if (!sys.web) try g.begin();
        var cmds: std.ArrayList(ev.Command) = .empty;
        defer cmds.deinit(alloc);
        defer if (!sys.web) g.stopVoice();
        defer if (!sys.web) g.stopStream();
        defer if (!sys.web) {
            _ = g.stopGoLive();
        };
        defer if (!sys.web) g.frecency.deinit(alloc);
        // O QA com a rede parada (qa_falso.zig): o que chega espera aqui, como no gateway de
        // verdade reconectando, e sai na ordem quando ela volta. A thread de voz segue sozinha.
        var parados: std.ArrayList(ev.Command) = .empty;
        defer parados.deinit(alloc);
        while (true) {
            const now = nowMs();
            const wait: i32 = if (sys.web) 0 else if (parados.items.len > 0 or qa_parada.load(.acquire)) 20 else @intCast(std.math.clamp(g.nextDeadline() - now, 1, 2000));
            g.commands.waitDrain(&cmds, wait);
            if (!sys.web and qa_parada.load(.acquire)) {
                for (cmds.items) |cmd| if (cmd == .shutdown) return;
                parados.appendSlice(alloc, cmds.items) catch {};
                cmds.clearRetainingCapacity();
                continue;
            }
            if (parados.items.len > 0) {
                cmds.insertSlice(alloc, 0, parados.items) catch {};
                parados.clearRetainingCapacity();
            }
            _ = sent.commands.fetchAdd(@intCast(cmds.items.len), .monotonic);
            for (cmds.items) |cmd| switch (cmd) {
                .shutdown => return,
                .send_message => |m| {
                    // Cancelado ainda na fila, como no de verdade: nada sai.
                    if (m.files.len > 0 and subida.cancelado(m.nonce)) {
                        envio.freeFileOpts(alloc, m.file_opts);
                        for (m.files) |f| alloc.free(f);
                        alloc.free(m.files);
                        alloc.free(m.content);
                        _ = sent.upload_cancels.fetchAdd(1, .monotonic);
                        g.emit(.{ .send_canceled = .{ .channel = m.channel, .nonce = m.nonce } });
                        continue;
                    }
                    // O corpo que iria para o Discord (o QA confere flags,
                    // menções, spoiler e texto alternativo), com os arquivos já
                    // "subidos" (o nome que o armazenamento daria a cada um).
                    var sizes: [subida.max_arquivos]u64 = @splat(0);
                    {
                        var names: [10][]const u8 = undefined;
                        const nf = @min(m.files.len, names.len);
                        for (m.files[0..nf], 0..) |f, i| names[i] = std.fs.path.basename(f);
                        var ub: [10][320]u8 = undefined;
                        var uploaded: [10][]const u8 = undefined;
                        for (names[0..nf], 0..) |nm, i| {
                            const spoiler = i < m.file_opts.len and m.file_opts[i].spoiler;
                            uploaded[i] = envio_json.demoUploaded(&ub[i], i, nm, spoiler);
                            sizes[i] = sys.fileSize(m.files[i].ptr) orelse 0;
                        }
                        var b: std.ArrayList(u8) = .empty;
                        defer b.deinit(alloc);
                        envio_json.messageBody(&b, alloc, .{ .content = m.content, .nonce = m.nonce, .reply_to = m.reply_to, .opts = m.opts, .names = names[0..nf], .files = m.file_opts, .uploaded = uploaded[0..nf] }) catch {};
                        sent.keep(&sent.send_body, &sent.send_body_len, b.items);
                        var tb: [160]u8 = undefined;
                        var tw = std.Io.Writer.fixed(&tb);
                        for (names[0..nf], 0..) |nm, i| tw.print("{s}{s}", .{ if (i > 0) "," else "", envio_json.partType(nm) orelse "" }) catch {};
                        sent.keep(&sent.send_types, &sent.send_types_len, tw.buffered());
                        sent.keep(&sent.send_file, &sent.send_file_len, if (nf > 0) m.files[0] else "");
                    }
                    // Como o de verdade: a cópia limpa no lugar de cada arquivo, apagada no fim
                    // do "pedido". O QA lê os bytes do primeiro, como subiriam.
                    {
                        var limpos: [10]envio_limpo.Preparo = @splat(.original);
                        const nf = @min(m.files.len, limpos.len);
                        defer for (limpos[0..nf]) |lp| envio_limpo.soltar(lp);
                        var recusado = false;
                        if (m.strip_metadata) for (m.files[0..nf], 0..) |f, i| {
                            limpos[i] = envio_limpo.preparar(f);
                            recusado = recusado or limpos[i] == .falhou;
                        };
                        if (nf > 0) {
                            const f = switch (limpos[0]) {
                                .limpo => |l| l,
                                else => m.files[0],
                            };
                            var size: usize = 0;
                            if (c.SDL_LoadFile(f.ptr, &size)) |data| {
                                defer c.SDL_free(data);
                                sent.keep(&sent.send_data, &sent.send_data_len, @as([*]const u8, @ptrCast(data))[0..size]);
                            } else sent.keep(&sent.send_data, &sent.send_data_len, "");
                            sent.send_data_size.store(size, .release);
                        }
                        if (recusado) {
                            _ = sent.strip_failures.fetchAdd(1, .monotonic);
                            envio.freeFileOpts(alloc, m.file_opts);
                            for (m.files) |f| alloc.free(f);
                            if (m.files.len > 0) alloc.free(m.files);
                            alloc.free(m.content);
                            g.emit(.{ .send_failed = .{ .channel = m.channel, .nonce = m.nonce } });
                            continue;
                        }
                    }
                    _ = sent.sends.fetchAdd(1, .monotonic);
                    envio.freeFileOpts(alloc, m.file_opts);
                    const n_files: u8 = @intCast(@min(m.files.len, subida.max_arquivos));
                    // Os arquivos já aparecem na cópia pendente (o Store
                    // mantém os anexos dela na confirmação).
                    for (m.files) |f| alloc.free(f);
                    if (m.files.len > 0) alloc.free(m.files);
                    // Modo lento, como o Discord: cedo demais é 429 (não enviada + quanto falta).
                    if (try g.slowmodeRefuses(m.channel)) |left| {
                        alloc.free(m.content);
                        _ = sent.slowmode_refusals.fetchAdd(1, .monotonic);
                        g.emit(.{ .send_failed = .{ .channel = m.channel, .nonce = m.nonce, .status = 429, .code = 20016, .saiu = true, .retry_ms = left } });
                        g.emit(.{ .send_cooldown = .{ .channel = m.channel, .ms = left } });
                        continue;
                    }
                    _ = sent.messages.fetchAdd(1, .monotonic);
                    // Como o gateway de verdade: emoji personalizado aparece
                    // como `:nome:` e o texto original fica em `raw`.
                    const shown = try jsonx.simplifyContent(alloc, m.content);
                    var raw: []const u8 = "";
                    if (shown.len != m.content.len) raw = m.content else alloc.free(m.content);
                    const reply: types.Message = .{
                        .id = types.makeSnowflake(nowMs(), g.rng.random().int(u22)),
                        .channel = m.channel,
                        .author = me_id,
                        .timestamp = @divTrunc(nowMs(), 1000),
                        .content = shown,
                        .raw = raw,
                        .nonce = m.nonce,
                        .reply_to = m.reply_to,
                        .tts = m.opts.tts,
                    };
                    // Subindo devagar: a confirmação só depois do último arquivo.
                    if (n_files > 0 and uploadKbs() > 0) {
                        try g.subindo.append(alloc, .{ .channel = m.channel, .nonce = m.nonce, .n = n_files, .sizes = sizes, .start_ms = nowMs(), .msg = reply });
                        continue;
                    }
                    // O "servidor" confirma depois de um RTT simulado.
                    try g.nonce_replies.append(alloc, .{ .at_ms = nowMs() + 90, .msg = reply });
                },
                .send_voice => |v| {
                    defer alloc.free(v.path);
                    defer alloc.free(v.wave);
                    if (subida.cancelado(v.nonce)) {
                        g.emit(.{ .send_canceled = .{ .channel = v.channel, .nonce = v.nonce } });
                        continue;
                    }
                    // O corpo do terceiro passo, como iria para o Discord, e o arquivo
                    // como subiria (o QA confere; nada sai daqui).
                    {
                        var b: std.ArrayList(u8) = .empty;
                        defer b.deinit(alloc);
                        envio_json.voiceBody(&b, alloc, .{ .nonce = v.nonce, .uploaded = "demo-upload/0/" ++ envio_json.voice_filename, .ms = v.ms, .wave = v.wave, .reply_to = v.reply_to, .opts = v.opts }) catch {};
                        sent.keep(&sent.send_body, &sent.send_body_len, b.items);
                        sent.keep(&sent.send_types, &sent.send_types_len, "audio/ogg");
                        sent.keep(&sent.send_file, &sent.send_file_len, v.path);
                        var size: usize = 0;
                        if (c.SDL_LoadFile(v.path.ptr, &size)) |data| {
                            defer c.SDL_free(data);
                            sent.keep(&sent.send_data, &sent.send_data_len, @as([*]const u8, @ptrCast(data))[0..size]);
                        } else sent.keep(&sent.send_data, &sent.send_data_len, "");
                        sent.send_data_size.store(size, .release);
                    }
                    _ = sent.sends.fetchAdd(1, .monotonic);
                    if (try g.slowmodeRefuses(v.channel)) |left| {
                        _ = sent.slowmode_refusals.fetchAdd(1, .monotonic);
                        g.emit(.{ .send_failed = .{ .channel = v.channel, .nonce = v.nonce } });
                        g.emit(.{ .send_cooldown = .{ .channel = v.channel, .ms = left } });
                        continue;
                    }
                    _ = sent.messages.fetchAdd(1, .monotonic);
                    // Confirma sem anexos: a cópia pendente fica com o player do arquivo local.
                    try g.nonce_replies.append(alloc, .{ .at_ms = nowMs() + 90, .msg = .{
                        .id = types.makeSnowflake(nowMs(), g.rng.random().int(u22)),
                        .channel = v.channel,
                        .author = me_id,
                        .timestamp = @divTrunc(nowMs(), 1000),
                        .content = try alloc.dupe(u8, ""),
                        .nonce = v.nonce,
                        .reply_to = v.reply_to,
                        .flags = envio_json.voice_flag,
                    } });
                },
                .gif_search => |q| {
                    defer alloc.free(q.query);
                    var items: std.ArrayList(types.Gif) = .empty;
                    for (demo_gifs, 0..) |name, i| {
                        if (q.query.len > 0 and std.ascii.findIgnoreCase(name, q.query) == null) continue;
                        try items.append(alloc, try demoGifItem(name, i));
                    }
                    g.emit(.{ .gifs = .{ .req = q.req, .items = try items.toOwnedSlice(alloc) } });
                },
                .gif_favorites => |req| {
                    try g.seedFrecency();
                    try g.emitFavorites(req);
                },
                .gif_favorite => |f| {
                    defer {
                        alloc.free(f.url);
                        alloc.free(f.src);
                        alloc.free(f.shown);
                    }
                    // Como o de verdade: lê, muda só os favoritos e grava.
                    try g.seedFrecency();
                    const change: gif_favorites.Change = if (f.add) .{ .add = .{ .url = f.url, .src = f.src, .width = f.width, .height = f.height, .format = if (f.video) .video else .image } } else .{ .remove = f.url };
                    const res = gif_favorites.edit(alloc, g.frecency.items, change) catch blk: {
                        g.emit(.{ .notice = try i18n.allocPrint(alloc, "não deu para salvar o GIF favorito", "couldn't save the favorite GIF", .{}) });
                        break :blk null;
                    };
                    if (res) |out| {
                        defer alloc.free(out);
                        g.frecency.clearRetainingCapacity();
                        try g.frecency.appendSlice(alloc, out);
                        _ = sent.gif_favorite_writes.fetchAdd(1, .monotonic);
                    }
                    const items = g.frecency.items;
                    sent.frecency_intact.store(@intFromBool(std.mem.startsWith(u8, items, frecency_head) and std.mem.endsWith(u8, items, frecency_tail)), .monotonic);
                    try g.emitFavorites(f.req);
                },
                .forward_message => |f| {
                    // Como a de verdade: o texto vira um cartão marcado.
                    const cards = try alloc.alloc(types.Embed, 1);
                    cards[0] = .{ .provider = try alloc.dupe(u8, i18n.tr("Encaminhada", "Forwarded")), .description = f.text };
                    g.emit(.{ .message_create = .{
                        .id = types.makeSnowflake(nowMs(), g.rng.random().int(u22)),
                        .channel = f.to,
                        .author = me_id,
                        .timestamp = @divTrunc(nowMs(), 1000),
                        .content = try alloc.dupe(u8, ""),
                        .embeds = cards,
                    } });
                    g.emit(.{ .notice = try i18n.allocPrint(alloc, "mensagem encaminhada", "message forwarded", .{}) });
                },
                .edit_message => |m| {
                    const shown = try jsonx.simplifyContent(alloc, m.content);
                    var raw: ?[]const u8 = null;
                    if (shown.len != m.content.len) raw = m.content else alloc.free(m.content);
                    // Como o de verdade: a edição volta com o `edited_timestamp` (a dica do "(editado)").
                    g.emit(.{ .message_update = .{ .channel = m.channel, .id = m.id, .content = shown, .raw = raw, .edited_at = @intCast(@divTrunc(nowMs(), 1000)) } });
                },
                .delete_message => |m| g.emit(.{ .message_delete = .{ .channel = m.channel, .id = m.id } }),
                // O bot da demonstração (net/fake_interactions.zig).
                .interaction => |ic| {
                    const out = try fake_interactions.handle(ic, nowMs(), g.rng.random().int(u22));
                    for (out.events[0..out.n]) |e| g.emit(e);
                    if (out.reply) |m| try g.nonce_replies.append(alloc, .{ .at_ms = nowMs() + 350, .msg = m });
                },
                .delete_thread => |id| g.emit(.{ .channel_delete = id }),
                .leave_guild => |id| {
                    g.members_ask.forgetGuild(id);
                    g.replySearch(g.searcher.leftGuild(&g.member_out, id));
                    g.member_out.forgetMembers(id);
                    g.emit(.{ .guild_delete = id });
                },
                .edit_place => |e| try g.editPlace(e),
                .social => |sc| try g.socialCmd(sc),
                .react => |r| g.emit(.{ .reaction = .{ .channel = r.channel, .id = r.id, .emoji = r.emoji, .user = me_id, .add = r.add } }),
                .search_messages => |s| {
                    defer alloc.free(s.params);
                    try g.searchPage(s);
                },
                .salvas => |p| try g.fakeSalvas(p),
                .fetch_history => |fh| {
                    _ = sent.history_fetches.fetchAdd(1, .monotonic);
                    if ((try g.history_asked.getOrPut(alloc, fh.channel)).found_existing) _ = sent.history_refetches.fetchAdd(1, .monotonic);
                    g.hot_channel = fh.channel;
                    noteMembersAsk(fh.channel, fh.members);
                    try g.history_replies.append(alloc, .{ .at_ms = nowMs() + 140, .channel = fh.channel, .members = fh.members });
                },
                .fetch_threads => |ft| if (ft.private) try g.privatePage(ft.channel, ft.guild, ft.manage) else try g.threadsPage(ft.channel, ft.guild, ft.archived, ft.offset),
                .edit_thread => |et| {
                    // O corpo que iria para o Discord fica para o QA conferir.
                    var b: std.ArrayList(u8) = .empty;
                    defer b.deinit(alloc);
                    try thread_json.editBody(&b, alloc, et);
                    const n = @min(b.items.len, sent_threads.edit_body.len);
                    @memcpy(sent_threads.edit_body[0..n], b.items[0..n]);
                    sent_threads.edit_len.store(n, .release);
                    _ = sent_threads.edits.fetchAdd(1, .release);
                    g.emit(.{ .thread_edited = et });
                },
                .create_thread => |ct| {
                    // Como no Discord: a thread tem o ID da mensagem que a abriu.
                    try g.threads.put(alloc, ct.message, .{ .count = 0, .members = 1 });
                    g.emit(.{ .channel_upsert = .{
                        .id = ct.message,
                        .guild = guildOfChannel(ct.channel),
                        .parent = ct.channel,
                        .name = ct.name,
                        .topic = try alloc.dupe(u8, ""),
                        .thread = .{ .owner = me_id, .joined = true, .joined_known = true, .member_count = 1 },
                    } });
                    g.emit(.{ .thread_open = ct.message });
                },
                .create_post => |cp| {
                    const id = types.makeSnowflake(nowMs(), g.rng.random().int(u22));
                    try g.threads.put(alloc, id, .{ .count = 0, .members = 1 });
                    g.emit(.{ .channel_upsert = .{
                        .id = id,
                        .guild = guildOfChannel(cp.forum),
                        .parent = cp.forum,
                        .name = cp.name,
                        .topic = try alloc.dupe(u8, ""),
                        .thread = .{ .owner = me_id, .joined = true, .joined_known = true, .member_count = 1, .tags = cp.tags },
                    } });
                    g.emit(.{ .message_create = .{ .id = id, .channel = id, .author = me_id, .timestamp = @divTrunc(nowMs(), 1000), .content = cp.content } });
                    g.emit(.{ .thread_open = id });
                },
                .join_thread => |jt| {
                    g.emit(.{ .thread_joined = .{ .thread = jt.thread, .joined = jt.join } });
                    const list = try alloc.alloc(Id, 1);
                    list[0] = me_id;
                    g.emit(.{ .thread_members = if (jt.join) .{ .thread = jt.thread, .added = list } else .{ .thread = jt.thread, .removed = list } });
                },
                .fetch_thread_members => |tid| {
                    const n: usize = if (g.threads.get(tid)) |t| t.members else 0;
                    // Sem ninguém na lista: a interface usa a do canal pai.
                    if (n == 0) continue;
                    const list = try alloc.alloc(Id, n);
                    for (list, 0..) |*u, i| u.* = users[1 + (i + @as(usize, @intCast(tid % 5))) % 7].id;
                    g.emit(.{ .thread_members = .{ .thread = tid, .replace = true, .added = list } });
                },
                .typing => {},
                .fetch_older => |o| {
                    noteMembersAsk(o.channel, o.members);
                    const msgs = try buildOlder(o.channel, o.before);
                    // Duas semanas para trás é o "começo do canal" na demonstração.
                    const more = @divTrunc(nowMs(), 1000) - msgs[0].timestamp < 14 * 86400;
                    g.emit(.{ .history = .{ .channel = o.channel, .messages = msgs, .older = true, .more = more } });
                    try g.askMembers(o.members, msgs);
                },
                .subscribe_guild => |sg| {
                    _ = sent.subscribes.fetchAdd(1, .monotonic);
                    sent.sub_channel.store(sg.channel, .monotonic);
                    try g.memberList(sg.guild);
                },
                // A busca do `@`: a mesma decisão e a mesma fila do gateway de verdade.
                .search_members => |q| {
                    g.replySearch(g.searcher.ask(&g.member_out, q, monoMs()));
                    try g.flushMembers();
                },
                // Op 43: o CHANNEL_INFO com os canais de voz do servidor que têm call.
                .channel_info => |gid| {
                    _ = sent.channel_infos.fetchAdd(1, .monotonic);
                    sent.channel_info_guild.store(gid, .release);
                    var list: std.ArrayList(ev.VoiceStart) = .empty;
                    if (gid >= guildId(0) and (gid - guildId(0)) % 1000 == 0 and (gid - guildId(0)) / 1000 < guilds.len) {
                        const gi: usize = @intCast((gid - guildId(0)) / 1000);
                        for (13..16) |ci| {
                            const vc = channelId(gi, ci);
                            const st = g.demoVoiceStart(vc);
                            if (st != 0) try list.append(alloc, .{ .channel = vc, .start_s = st });
                        }
                    }
                    g.emit(.{ .channel_info = .{ .guild = gid, .starts = try list.toOwnedSlice(alloc) } });
                },
                .relationship => |r| {
                    @import("fake_conta.zig").noteRelationship(r.user, r.from);
                    g.emit(.{ .relationship = .{ .user = r.user, .kind = if (r.accept) .friend else .none } });
                },
                .fetch_profile => |fp| {
                    _ = sent.profile_fetches.fetchAdd(1, .monotonic);
                    try g.demoProfile(fp.user, fp.guild);
                },
                // O desenho do efeito e o que a conta "tem" da loja (net/fake_enfeites.zig).
                .fetch_effect => |sku| g.emit(.{ .profile_effect = .{ .sku = sku, .efeito = fake_enfeites.efeitoPronto(sku) } }),
                .fetch_colecionaveis => g.emit(.{ .colecionaveis = fake_enfeites.colecionaveis() }),
                .member_role => {},
                .moderate => |m| try g.moderate(m),
                .fetch_bans => |fb| try g.fetchBans(fb.req, fb.guild),
                .set_note => |n| alloc.free(n.text),
                .move_member => |mm| g.emit(.{ .voice_state = .{ .channel = mm.channel, .user = mm.user } }),
                .fetch_app => |app| g.emit(.{ .app_icon = .{ .app = app, .icon = "" } }),
                .set_status => |ss| {
                    // O PATCH das configurações que iria para o Discord (o QA lê o proto).
                    @import("fake_conta.zig").saveStatus(ss.status, ss.expires_ms);
                    g.my_status = ss.status;
                    g.status_until = ss.expires_ms;
                    // O op 3 que o gateway de verdade manda junto, com as atividades de agora.
                    g.recordOp3();
                    g.emit(.{ .presence_update = .{ .user = me_id, .status = ss.status } });
                },
                .set_activity => |sa| g.setActivity(sa.app, sa.activity),
                .set_game => |sg| g.setGame(sg),
                .set_music => |sm| g.setMusic(sm),
                .set_away => |a| {
                    // O mesmo op 3 do gateway de verdade, com "ausente", afk e since.
                    if (g.conta.away.eql(a)) continue;
                    g.conta.away = a;
                    g.recordOp3();
                    g.emit(g.presence.meEvent(alloc, me_id, @import("../core/ausente.zig").shown(g.my_status, a)));
                },
                .fetch_channel => |id| {
                    _ = sent.fetch_channels.fetchAdd(1, .monotonic);
                    sent.fetch_channel.store(id, .release);
                    if (try fetchedDm(id)) |ch| g.emit(.{ .channel_upsert = ch });
                },
                .create_dm => |u| {
                    _ = sent.create_dms.fetchAdd(1, .monotonic);
                    const seed = for (users) |x| {
                        if (x.id == u) break x;
                    } else continue;
                    g.emit(.{ .channel_upsert = .{
                        .id = 900_100 + u,
                        .guild = 0,
                        .name = try alloc.dupe(u8, seed.name),
                        .topic = try alloc.dupe(u8, ""),
                        .recipient = u,
                    } });
                },
                .join_voice => |v| {
                    const fio = call_json.noFio(v.mute, v.deaf, v.fake_mute, v.fake_deaf);
                    if (call_json.voiceState(&sent.op4, v.guild, v.channel, fio.mute, fio.deaf, false)) |p| sent.op4_len.store(p.len, .release);
                    g.camera_on = false;
                    g.voice_guild = if (v.channel != null) v.guild else 0;
                    g.voice_mute = fio.mute;
                    g.voice_deaf = fio.deaf;
                    // Saindo (ou trocando) da call, a nossa transmissão acaba junto.
                    if (g.stopGoLive()) g.emit(.{ .transmissao = .{ .nossa = .{ .s = .nenhuma } } });
                    // E a que víamos.
                    if (g.stream) |sv| if (v.channel == null or v.channel.? != sv.channel.load(.acquire)) {
                        const dono = sv.dono;
                        g.stopStream();
                        g.emit(.{ .transmissao = .{ .situacao = .{ .user = dono, .s = .nenhuma } } });
                    };
                    if (g.voice_channel) |old| if (v.channel != old) g.leaveDemoCall(old);
                    g.emit(.{ .voice_state = .{ .channel = v.channel, .user = me_id, .flags = .{ .self_mute = fio.mute, .self_deaf = fio.deaf } } });
                    // Saímos do canal em que só nós estávamos: a call dele acaba. Entrando
                    // num canal sem call, ela começa agora.
                    if (g.own_session) |os| if (v.channel != os.channel) {
                        g.own_session = null;
                        g.emit(.{ .voice_start = .{ .guild = guildOfChannel(os.channel), .channel = os.channel, .start_s = 0 } });
                    };
                    if (v.channel) |ch| if (v.guild != 0 and g.demoVoiceStart(ch) == 0) {
                        const now_s = @divFloor(nowMs(), 1000);
                        g.own_session = .{ .channel = ch, .start_s = now_s };
                        g.emit(.{ .voice_start = .{ .guild = v.guild, .channel = ch, .start_s = now_s } });
                    };
                    // Atendemos a que tocava: o Discord tira a gente do `ringing`.
                    if (v.channel) |ch| if (ch == g.ringing_me) {
                        g.ringing_me = 0;
                        g.emit(.{ .call = .{ .channel = ch } });
                    };
                    g.emit(.{ .voice_status = .{ .status = if (v.channel != null) .connected else .disconnected, .channel = v.channel orelse 0 } });
                    if (v.channel) |ch| {
                        g.startVoice(v.guild, ch, v.mute, v.deaf);
                        g.voice_channel = ch;
                        g.emit(.{ .voice_ping = 38 + g.rng.random().uintLessThan(u32, 24) });
                    } else {
                        g.stopVoice();
                        g.voice_channel = null;
                    }
                },
                .voice_flags => |f| {
                    const fio = call_json.noFio(f.mute, f.deaf, f.fake_mute, f.fake_deaf);
                    // A conexão de voz só com os de verdade; o op 4 (e o eco) com o falso por cima.
                    if (g.voice) |vc| vc.setFlags(f.mute, f.deaf);
                    g.voice_mute = fio.mute;
                    g.voice_deaf = fio.deaf;
                    if (call_json.voiceState(&sent.op4, g.voice_guild, g.voice_channel, fio.mute, fio.deaf, g.camera_on)) |p| sent.op4_len.store(p.len, .release);
                    g.emit(.{ .voice_state = .{ .channel = g.voice_channel, .user = me_id, .flags = .{ .self_mute = fio.mute, .self_deaf = fio.deaf, .self_video = g.camera_on, .self_stream = g.go_live != null } } });
                },
                .camera => |on| {
                    g.camera_on = on and g.voice_channel != null;
                    if (g.voice) |vc| vc.camera.store(g.camera_on, .release);
                    g.emit(.{ .voice_state = .{ .channel = g.voice_channel, .user = me_id, .flags = .{ .self_mute = g.voice_mute, .self_deaf = g.voice_deaf, .self_video = g.camera_on, .self_stream = g.go_live != null } } });
                },
                .transmissao => |tc| switch (tc) {
                    .assistir => |a| g.watchStream(a),
                    .parar => if (g.stream) |sv| {
                        const dono = sv.dono;
                        g.stopStream();
                        g.emit(.{ .transmissao = .{ .situacao = .{ .user = dono, .s = .nenhuma } } });
                    },
                    .transmitir => |a| g.goLive(a),
                    .pausar => |on| if (g.go_live != null) g.emit(.{ .transmissao = .{ .nossa_espectadores = .{ .n = 2, .pausada = on } } }),
                    .encerrar => if (g.stopGoLive()) {
                        g.emit(.{ .transmissao = .{ .nossa = .{ .s = .nenhuma } } });
                        g.vozEu(false);
                    },
                    .miniatura => |a| g.miniatura(a),
                },
                .voice_volume => |v| {
                    sent.gain_milli.store(@intFromFloat(@round(std.math.clamp(v.volume, 0, 2) * 1000)), .release);
                    sent.gain_user.store(v.user, .release);
                },
                .voice_dsp => |v| {
                    sent.dsp_bits.store(@as(u64, @intFromBool(v.denoise)) | (@as(u64, @intFromBool(v.level)) << 1), .release);
                    sent.dsp_user.store(v.user, .release);
                },
                .call_ring => |ch| {
                    _ = sent.rings.fetchAdd(1, .monotonic);
                    sent.ring_channel.store(ch, .release);
                    const who = dmRecipient(ch) orelse (if (ch == group_id) g.groupCaller() else null) orelse continue;
                    g.emit(.{ .call = .{ .channel = ch, .ringing = if (ch == group_id) g.groupRinging() else 1 } });
                    // Do outro lado atendem logo depois.
                    g.call_answer = .{ .channel = ch, .user = who, .at_ms = nowMs() + 1500 };
                },
                .call_stop_ringing => |ch| {
                    if (call_json.stopRingingBody(&sent.stop_body, me_id)) |b| sent.stop_body_len.store(b.len, .release);
                    _ = sent.stop_rings.fetchAdd(1, .monotonic);
                    if (ch == g.ringing_me) g.ringing_me = 0;
                    g.emit(.{ .call = .{ .channel = ch } });
                },
                .demo_voz => |dv| try g.demoVoz(dv),
                .ask_member => |am| {
                    var r = g.members_ask.page(alloc, am.guild, &.{am.user}) orelse continue;
                    if (!g.member_out.pushMembers(&r, monoMs())) g.members_ask.unmark(&r);
                    sent.member_queued.store(g.member_out.members_n, .release);
                    try g.flushMembers();
                },
                .demo_message => |dm| {
                    const r = g.rng.random();
                    const user = dmRecipient(dm.channel) orelse (if (dm.channel == group_id) g.groupCaller() else null) orelse users[1 + r.uintLessThan(usize, 7)].id;
                    _ = try g.liveMessage(dm.channel, user, 0, dm.mention);
                },
                .demo_call => |dc| {
                    const caller = dmRecipient(dc.channel) orelse (if (dc.channel == group_id) g.groupCaller() else null) orelse continue;
                    if (dc.ring) {
                        g.ringing_me = dc.channel;
                        g.call_peer = .{ .channel = dc.channel, .user = caller };
                        g.emit(.{ .voice_state = .{ .channel = dc.channel, .user = caller } });
                        g.emit(.{ .call = .{ .channel = dc.channel, .ringing_me = true } });
                    } else {
                        // Quem ligou desistiu: sem mais ninguém, a call acaba (CALL_DELETE).
                        if (g.ringing_me == dc.channel) g.ringing_me = 0;
                        g.call_peer = null;
                        g.emit(.{ .voice_state = .{ .channel = null, .user = caller } });
                        if (g.voice_channel != dc.channel) g.emit(.{ .call = .{ .channel = dc.channel, .ended = true } });
                    }
                },
                .fetch_mentions => {
                    const t = nowMs();
                    if (g.mention_log.len > 0) freeMessages(g.mention_log);
                    g.mention_log = try demoMentions(t);
                    g.emit(.{ .recent_mentions = try demoMentions(t) });
                },
                .ack => |a| {
                    if (!a.manual) {
                        g.acks.push(alloc, .{ .channel = a.channel, .message = a.message, .last_viewed = a.last_viewed });
                        continue;
                    }
                    g.acks.cancel(alloc, a.channel, nowMs());
                    _ = sent.manual_acks.fetchAdd(1, .monotonic);
                    sent.manual_message.store(a.message, .monotonic);
                    g.emit(.{ .read = .{ .channel = a.channel, .message = a.message, .mentions = a.mentions, .manual = true } });
                },
                .ack_bulk => |list| {
                    _ = sent.bulks.fetchAdd(1, .monotonic);
                    sent.bulk_len.store(list.len, .monotonic);
                    for (list) |e| {
                        g.acks.cancel(alloc, e[0], nowMs());
                        g.emit(.{ .read = .{ .channel = e[0], .message = e[1] } });
                    }
                    if (list.len > 0) alloc.free(list);
                },
                .fetch_around => |o| {
                    _ = sent.arounds.fetchAdd(1, .monotonic);
                    noteMembersAsk(o.channel, o.members);
                    const page = try buildAround(o.channel, o.id, g.epoch_ms);
                    g.placeMention(page, o.id);
                    g.emit(.{ .history = .{ .channel = o.channel, .messages = page, .around = true, .more = true } });
                    try g.askMembers(o.members, page);
                },
                .fetch_newer => |o| {
                    noteMembersAsk(o.channel, o.members);
                    const page = try buildNewer(o.channel, o.after, g.epoch_ms);
                    g.emit(.{ .history = .{ .channel = o.channel, .messages = page.msgs, .newer = true, .more = page.more } });
                    try g.askMembers(o.members, page.msgs);
                },
                .fetch_pins => |channel| {
                    _ = sent.pin_fetches.fetchAdd(1, .monotonic);
                    try g.seedPins(channel);
                    try g.pinsPage(channel, 0);
                },
                .fetch_more_pins => |mp| {
                    _ = sent.pin_pages.fetchAdd(1, .monotonic);
                    try g.seedPins(mp.channel);
                    // O cursor da demonstração é onde a página começa.
                    try g.pinsPage(mp.channel, std.fmt.parseInt(usize, mp.before.slice(), 10) catch 0);
                },
                .poll_vote => |pv| g.demoVote(pv),
                .send_poll => |sp| try g.demoSendPoll(sp.channel, sp.nonce, sp.draft),
                // Como o Discord: a mensagem ganha a flag de publicada, e seguir avisa.
                .crosspost => |cp| {
                    g.emit(.{ .message_update = .{ .channel = cp.channel, .id = cp.id, .content = null, .flags = types.msg_flag_crossposted } });
                    g.emit(.{ .notice = try i18n.allocPrint(alloc, "publicada nos servidores que seguem o canal", "published to the servers following the channel", .{}) });
                },
                .follow_channel => g.emit(.{ .notice = try i18n.allocPrint(alloc, "canal seguido: as próximas publicações chegam no canal escolhido", "channel followed: new posts will arrive in the channel you picked", .{}) }),
                .end_poll => |ep| try g.demoEndPoll(ep.channel, ep.id),
                .fetch_people => |fp| try g.demoPeople(fp.req, fp.q, fp.after),
                .pin => |p| {
                    _ = sent.pin_ops.fetchAdd(1, .monotonic);
                    try g.seedPins(p.channel);
                    for (g.pins.items, 0..) |x, i| if (x.channel == p.channel and x.id == p.id) {
                        _ = g.pins.orderedRemove(i);
                        break;
                    };
                    if (p.add) try g.pins.append(alloc, .{ .channel = p.channel, .id = p.id });
                    g.emit(.{ .message_update = .{ .channel = p.channel, .id = p.id, .content = null, .pinned = p.add } });
                    g.emit(.{ .pins_changed = p.channel });
                },
                .create_invite => |ci| {
                    const n = sent.invite_creates.fetchAdd(1, .monotonic) + 1;
                    sent.invite_age.store(ci.max_age, .monotonic);
                    sent.invite_uses.store(ci.max_uses, .monotonic);
                    sent.invite_temporary.store(@intFromBool(ci.temporary), .monotonic);
                    // 100 usos faz as vezes da falta de permissão, e 50 a dos convites desligados.
                    if (ci.max_uses == 100) {
                        g.emit(.{ .invite_created = .{ .req = ci.req, .status = .forbidden } });
                    } else if (ci.max_uses == 50) {
                        g.emit(.{ .invite_created = .{ .req = ci.req, .status = .disabled } });
                    } else {
                        var cb: [16]u8 = undefined;
                        g.emit(.{ .invite_created = .{ .req = ci.req, .status = .ok, .code = links.InviteCode.init(std.fmt.bufPrint(&cb, "qa{d}", .{n}) catch "qa") } });
                    }
                },
                // O Discord de mentira nunca pede captcha pelo caminho da janelinha (o
                // "qacaptcha" responde como antes): não há o que repetir.
                .captcha_retry => |r| r.deinit(alloc),
                .join_invite => |code| {
                    _ = sent.invite_joins.fetchAdd(1, .monotonic);
                    const c0 = code.slice();
                    const status: ev.JoinStatus = if (std.mem.eql(u8, c0, "qacaptcha")) .captcha else if (std.mem.eql(u8, c0, "qabanido")) .forbidden else if (std.mem.eql(u8, c0, "qacheio")) .too_many else .ok;
                    // Servidor com regras: como o Discord, a resposta traz `show_verification_form`.
                    if (std.mem.eql(u8, c0, "qaregras")) {
                        g.emit(.{ .entrada = .{ .pending = .{ .guild = guildId(entrada_guild), .pending = true } } });
                        g.emit(.{ .invite_joined = .{ .code = code, .status = .ok, .guild = guildId(entrada_guild) } });
                        continue;
                    }
                    // Um servidor com a tela de boas-vindas (ui/boas_vindas.zig abre ela).
                    if (std.mem.eql(u8, c0, "boasvindas")) {
                        g.emit(.{ .invite_joined = .{ .code = code, .status = .ok, .guild = guildId(boas_vindas_guild) } });
                        continue;
                    }
                    // O captcha passa pelo mesmo caminho de uma resposta de verdade da API.
                    if (status == .captcha) _ = @import("challenge.zig").observe(400, "POST", "/v9/invites/qacaptcha", captcha_body);
                    // Sem servidor novo na demonstração: "entra" num que já está na barra.
                    g.emit(.{ .invite_joined = .{ .code = code, .status = status, .guild = if (status == .ok) guildId(2) else 0 } });
                },
                .conta => |cc| @import("fake_conta.zig").execute(g, cc),
                // A demonstração não tem conta de verdade: as telas da segurança nem
                // aparecem (ui/settings_seguranca.zig), e nada daqui sai.
                .seguranca => |sc| sc.deinit(alloc),
                .servidor => |sc| @import("fake_servidor.zig").execute(g, sc),
                .voz_eventos => |vc| @import("fake_voz_eventos.zig").execute(g, vc),
                .extras => |x| try @import("fake_extras.zig").execute(g, x),
                .folders => |f| {
                    const demo = try demoFolders();
                    defer @import("../core/pastas.zig").freeFolders(alloc, demo);
                    try @import("fake_pastas.zig").execute(g, f, demo);
                },
                .entrada => |e| try g.demoEntrada(e),
                .denuncia => |e| {
                    const dn = @import("../core/denuncia.zig");
                    defer dn.freeCmd(alloc, e);
                    // Um menu pequeno no formato do Discord; o envio sempre dá certo.
                    switch (e) {
                        .menu => |req| g.emit(.{ .denuncia = .{ .menu = .{ .req = req, .status = .ok, .body = try alloc.dupe(u8, pick(demo_report_pt, demo_report_en)) } } }),
                        .enviar => |x| {
                            sent.keep(&sent.send_body, &sent.send_body_len, x.body);
                            g.emit(.{ .denuncia = .{ .enviado = .{ .req = x.req, .status = .ok, .http = 200 } } });
                        },
                    }
                },
                .emoji_fav => |e| {
                    const ef = @import("../core/emoji_favoritos.zig");
                    defer ef.freeCmd(alloc, e);
                    // Como o de verdade: as mesmas configurações dos GIFs, só a lista muda.
                    try g.seedFrecency();
                    switch (e) {
                        .fetch => {},
                        .set => |x| if (ef.edit(alloc, g.frecency.items, if (x.add) .{ .add = x.key } else .{ .remove = x.key }) catch null) |out| {
                            defer alloc.free(out);
                            g.frecency.clearRetainingCapacity();
                            try g.frecency.appendSlice(alloc, out);
                        },
                    }
                    g.emit(.{ .emoji_favs = ef.listaOf(alloc, ef.reqOf(e), g.frecency.items) });
                },
                .fetch_invite => |code| {
                    _ = sent.invite_fetches.fetchAdd(1, .monotonic);
                    g.emit(.{ .invite = .{ .code = code, .invite = try demoInvite(code.slice()) } });
                },
                .refresh_urls => |urls| {
                    // Como o Discord: o mesmo arquivo, com outra assinatura.
                    // "demo:expired:N?ex=…" vira "demo:N?ex=<daqui a um dia>".
                    defer {
                        for (urls) |u| alloc.free(u);
                        alloc.free(urls);
                    }
                    _ = sent.refreshes.fetchAdd(1, .monotonic);
                    _ = sent.refresh_len.fetchAdd(@intCast(urls.len), .monotonic);
                    var pairs: std.ArrayList(media_refresh.Pair) = .empty;
                    for (urls) |u| {
                        // Os arquivos vencidos do QA (qa_exportar.zig): o mesmo, com assinatura nova.
                        if (std.mem.endsWith(u8, u, "?ex=qa&is=qa&hm=qa")) {
                            const novo = try std.fmt.allocPrint(alloc, "{s}?ex={x}&is=1&hm=1", .{ std.mem.sliceTo(u, '?'), @divTrunc(nowMs(), 1000) + 86_400 });
                            try pairs.append(alloc, .{ .original = try alloc.dupe(u8, u), .refreshed = novo });
                            continue;
                        }
                        const rest = if (std.mem.startsWith(u8, u, "demo:expired:")) u["demo:expired:".len..] else continue;
                        const base = std.mem.sliceTo(rest, '?');
                        const fresh = try std.fmt.allocPrint(alloc, "demo:{s}?ex={x}&is={x}&hm=qa", .{ base, @divTrunc(nowMs(), 1000) + 86_400, @divTrunc(nowMs(), 1000) });
                        try pairs.append(alloc, .{ .original = try alloc.dupe(u8, u), .refreshed = fresh });
                    }
                    g.emit(.{ .urls_refreshed = try pairs.toOwnedSlice(alloc) });
                },
                .fetch_sticker_packs => {
                    _ = sent.sticker_packs.fetchAdd(1, .monotonic);
                    g.emit(.{ .sticker_packs = .{ .packs = try demoStickerPacks() } });
                },
                .send_sticker => |sk| {
                    _ = sent.stickers_sent.fetchAdd(1, .monotonic);
                    sent.sticker_last.store(sk.sticker, .monotonic);
                    try g.demoSticker(sk.channel, sk.sticker, sk.nonce, 0);
                },
            };
            cmds.clearRetainingCapacity();
            try g.tick(nowMs());
            if (sys.web) return;
        }
    }

    /// GET messages?around={id}&limit=1 (o cartão de um link de mensagem): a do ID, ou
    /// null quando o canal não tem uma com ele (depois da última, por exemplo).
    pub fn mensagemPorId(g: *Gateway, channel: Id, id: Id) !?types.Message {
        _ = sent.mensagem_links.fetchAdd(1, .monotonic);
        const page = try buildAround(channel, id, g.epoch_ms);
        var achou: ?types.Message = null;
        for (page) |m| {
            if (m.id == id and achou == null) achou = m else freeOne(m);
        }
        alloc.free(page);
        return achou;
    }

    /// Uma figurinha nossa que volta como a de verdade: imagem (ou o nome, se for Lottie).
    /// `reply_to`: o aceno respondendo a uma mensagem de entrada.
    pub fn demoSticker(g: *Gateway, channel: Id, sticker: Id, nonce: u64, reply_to: Id) !void {
        const info = demoStickerInfo(sticker);
        var m: types.Message = .{
            .id = types.makeSnowflake(nowMs(), g.rng.random().int(u22)),
            .channel = channel,
            .author = me_id,
            .timestamp = @divTrunc(nowMs(), 1000),
            .content = undefined,
            .nonce = nonce,
            .reply_to = reply_to,
        };
        if (info.format == stickers.format_lottie) {
            m.content = try i18n.allocPrint(alloc, "[figurinha: {s}]", "[sticker: {s}]", .{info.name});
        } else {
            m.content = try alloc.dupe(u8, "");
            const list = try alloc.alloc(types.Attachment, 1);
            const animated = info.format == stickers.format_apng or info.format == stickers.format_gif;
            list[0] = .{ .url = try std.fmt.allocPrint(alloc, "demo:sticker:{d}:{d}", .{ sticker, @intFromBool(animated) }), .filename = try alloc.dupe(u8, info.name), .width = 160, .height = 160 };
            m.attachments = list;
        }
        try g.nonce_replies.append(alloc, .{ .at_ms = nowMs() + 90, .msg = m });
    }

    pub const ThreadNotif = struct { flags: u32 = 0, mudo: bool = false };

    pub fn threadNotif(g: *Gateway, thread: Id) ThreadNotif {
        return g.thread_notifs.get(thread) orelse .{};
    }

    pub fn setThreadNotif(g: *Gateway, thread: Id, flags: u32, mudo: bool) void {
        g.thread_notifs.put(alloc, thread, .{ .flags = flags, .mudo = mudo }) catch {};
    }

    /// Quanto falta (ms) se ainda não dá para mandar no canal; senão anota o envio.
    /// No nosso servidor (o primeiro, somos donos) o modo lento não vale.
    fn slowmodeRefuses(g: *Gateway, channel: Id) !?u32 {
        const slow = demoSlowmode(channel);
        if (slow == 0 or guildOfChannel(channel) == guildId(0)) return null;
        const now = nowMs();
        if (g.slow_sent.get(channel)) |t| {
            const left = t + @as(i64, slow) * 1000 - now;
            if (left > 0) return @intCast(left);
        }
        try g.slow_sent.put(alloc, channel, now);
        return null;
    }

    /// Threads ativas, como o Discord manda ao abrir o servidor: duas abertas
    /// de mensagens do #zig (o cartão aparece nelas) e uma solta; no servidor
    /// sem permissões, uma no #geral (sem poder responder) e uma no #bugs
    /// (trancado, porque o pai é).
    fn demoThreads(g: *Gateway) !void {
        const zig = channelId(thread_guild, 9);
        const msgs = try buildHistory(zig, g.epoch_ms);
        defer freeMessages(msgs);
        const n = msgs.len;
        const specs = [_]struct { id: Id, name: []const u8, en: []const u8, parent: Id, guild: usize, count: u32, members: u8, joined: bool, unread: bool, first: ?*const types.Message = null, secs: i64 = 0 }{
            .{ .id = msgs[n - 8].id, .name = "quem dá free nisso?", .en = "who frees this?", .parent = zig, .guild = thread_guild, .count = 7, .members = 3, .joined = true, .unread = false, .first = &msgs[n - 8] },
            .{ .id = msgs[n - 34].id, .name = "migração para o zig 0.17", .en = "moving to zig 0.17", .parent = zig, .guild = thread_guild, .count = 12, .members = 0, .joined = false, .unread = true, .first = &msgs[n - 34] },
            .{ .id = 0, .name = "benchmarks do cliente", .en = "client benchmarks", .parent = zig, .guild = thread_guild, .count = 4, .members = 2, .joined = false, .unread = false, .secs = 3 * 3600 },
            .{ .id = 0, .name = "dúvida sobre o tema", .en = "question about the theme", .parent = channelId(locked_guild, 4), .guild = locked_guild, .count = 5, .members = 2, .joined = false, .unread = false, .secs = 2 * 3600 },
            .{ .id = 0, .name = "bug secreto", .en = "secret bug", .parent = channelId(locked_guild, 11), .guild = locked_guild, .count = 2, .members = 0, .joined = false, .unread = false, .secs = 5 * 3600 },
        };
        for ([_]usize{ thread_guild, locked_guild }) |gi| {
            var list: std.ArrayList(types.Channel) = .empty;
            var joined: std.ArrayList(Id) = .empty;
            var parents: std.ArrayList(Id) = .empty;
            for (specs, 0..) |t, si| {
                if (t.guild != gi) continue;
                const id = if (t.id != 0) t.id else types.makeSnowflake(g.epoch_ms - t.secs * 1000, 0x2f0000 + si);
                var rec: DemoThread = .{ .count = t.count, .members = t.members };
                if (t.first) |m| {
                    rec.first_author = m.author;
                    rec.first_text = try alloc.dupe(u8, m.content);
                }
                try g.threads.put(alloc, id, rec);
                try list.append(alloc, .{
                    .id = id,
                    .guild = guildId(gi),
                    .parent = t.parent,
                    .name = try alloc.dupe(u8, pick(t.name, t.en)),
                    .topic = try alloc.dupe(u8, ""),
                    .unread = t.unread,
                    .thread = .{ .owner = 1001, .joined = t.joined, .joined_known = true, .message_count = t.count, .member_count = t.members, .last_message = types.makeSnowflake(g.epoch_ms - 240_000 - @as(i64, @intCast(si)) * 700_000, 0x2e0000 + si) },
                });
                if (std.mem.indexOfScalar(Id, parents.items, t.parent) == null) try parents.append(alloc, t.parent);
                if (t.joined) try joined.append(alloc, id);
            }
            g.emit(.{ .thread_list_sync = .{ .guild = guildId(gi), .parents = try parents.toOwnedSlice(alloc), .threads = try list.toOwnedSlice(alloc), .joined = try joined.toOwnedSlice(alloc) } });
        }
    }

    /// Uma página de threads de um canal da demonstração: nos fóruns, os
    /// posts; num canal de texto, só as arquivadas (as ativas vieram no sync).
    /// A busca do Discord de mentira: 60 resultados para qualquer palavra, em blocos de dois
    /// canais, com palavras que imitam o que o Discord pode responder.
    fn searchPage(g: *Gateway, s: ev.SearchRequest) !void {
        const n = @min(s.params.len, sent.search_params.len);
        @memcpy(sent.search_params[0..n], s.params[0..n]);
        sent.search_len.store(n, .release);
        sent.search_paced.store(@intFromBool(s.paced), .release);
        _ = sent.searches.fetchAdd(1, .monotonic);
        if (s.guild == 0 and s.channel == 0) return g.searchDms(s);
        var term_buf: [120]u8 = undefined;
        const term = searchParam(s.params, "content", &term_buf);
        if (std.mem.eql(u8, term, "falha")) return g.emit(.{ .search_results = .{ .req = s.req, .status = .failed } });
        if (std.mem.eql(u8, term, "proibido")) return g.emit(.{ .search_results = .{ .req = s.req, .status = .forbidden } });
        // O 429 que volta para quem cuida do próprio ritmo (a busca enquanto digita).
        if (std.mem.eql(u8, term, "calma") and s.paced) return g.emit(.{ .search_results = .{ .req = s.req, .status = .rate_limited, .retry_ms = 3000 } });
        if (std.mem.eql(u8, term, "indexando") and !g.search_indexed) {
            g.search_indexed = true;
            return g.emit(.{ .search_results = .{ .req = s.req, .status = .indexing, .retry_ms = 1000, .indexed = 1234 } });
        }
        const total: u32 = if (std.mem.eql(u8, term, "nada")) 0 else 60;
        var num_buf: [16]u8 = undefined;
        const offset = std.fmt.parseInt(u32, searchParam(s.params, "offset", &num_buf), 10) catch 0;
        var id_buf: [24]u8 = undefined;
        const only = std.fmt.parseInt(Id, searchParam(s.params, "channel_id", &id_buf), 10) catch 0;
        // `author_id` (o "from:" da busca e a última mensagem do perfil): tudo dessa pessoa.
        var by_buf: [24]u8 = undefined;
        const by = std.fmt.parseInt(Id, searchParam(s.params, "author_id", &by_buf), 10) catch 0;
        // Antigas de verdade: `fetch_around` monta a conversa em volta de cada uma.
        const base_id: Id = @as(Id, @intCast(nowMs() - 30 * 86_400_000 - 1420070400000)) << 22;
        // A busca da pessoa em todos os servidores (a única que pede include_nsfw): cada
        // servidor com as suas mensagens (IDs diferentes) e a página seguinte pelo `max_id`.
        const por_servidor = std.mem.indexOf(u8, s.params, "include_nsfw=true") != null;
        const desvio: Id = if (por_servidor) ((s.guild % 997) + (s.channel % 991) + 1) * (@as(Id, 600_000) << 22) else 0;
        var max_buf: [24]u8 = undefined;
        const max_id = std.fmt.parseInt(Id, searchParam(s.params, "max_id", &max_buf), 10) catch 0;
        var inicio: u32 = offset;
        while (max_id != 0 and inicio < total and base_id - (@as(Id, inicio) + 1) * (@as(Id, 3_600_000) << 22) - desvio >= max_id) inicio += 1;
        const count = @min(25, total -| inicio);
        const hits = try alloc.alloc(ev.SearchHit, count);
        for (hits, 0..) |*h, i| {
            const at = inicio + i;
            const other = s.guild == guildId(0) and (at / 8) % 2 == 1;
            h.* = .{
                // Na busca da pessoa, o #geral de cada servidor (num canal de verdade).
                .channel = if (only != 0) only else if (other) channelId(0, 5) else if (por_servidor and s.guild >= guildId(0)) channelId(@intCast((s.guild - guildId(0)) / 1000), 4) else s.channel,
                .id = base_id - (@as(Id, @intCast(at)) + 1) * (@as(Id, 3_600_000) << 22) - desvio,
                .author = if (by != 0) by else 1001 + @as(Id, @intCast(at % 2)),
                .author_name = try alloc.dupe(u8, if (by != 0) "" else if (at % 2 == 0) "ana.exe" else "bruno"),
                // Na busca da pessoa, conversa de verdade (o que ela mandaria em cada canto).
                .content = if (por_servidor) blk: {
                    const fala = falas_pessoa[(at + @as(usize, @intCast(s.guild % 7))) % falas_pessoa.len];
                    break :blk try alloc.dupe(u8, pick(fala[0], fala[1]));
                } else try std.fmt.allocPrint(alloc, "resultado {d}: alguém falou de {s} nesta mensagem antiga, e a conversa continuou por um bom tempo depois disso, com mais gente dando opinião", .{ at + 1, if (term.len > 0) term else "isso" }),
                .files = try alloc.dupe(u8, ""),
            };
        }
        g.emit(.{ .search_results = .{ .req = s.req, .status = .ok, .hits = hits, .total = total } });
    }

    /// A busca em todas as DMs e grupos (o corpo JSON das abas, como o de verdade manda):
    /// resultados espalhados pelas DMs da demonstração e pelo grupo, de quem está do outro
    /// lado ou nossos. "nada" não acha nada e "falha" falha, como na busca de um canal.
    fn searchDms(g: *Gateway, s: ev.SearchRequest) !void {
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const root = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), s.params, .{}) catch return g.emit(.{ .search_results = .{ .req = s.req, .status = .failed } });
        const tab = if (jsonx.get(root, "tabs")) |t| jsonx.get(t, "messages") orelse root else root;
        const term = jsonx.str(jsonx.get(tab, "content")) orelse "";
        if (std.mem.eql(u8, term, "falha")) return g.emit(.{ .search_results = .{ .req = s.req, .status = .failed } });
        const offset: u32 = @intCast(std.math.clamp(jsonx.int(jsonx.get(tab, "offset")) orelse 0, 0, 9975));
        const total: u32 = if (std.mem.eql(u8, term, "nada")) 0 else 30;
        const base_id: Id = @as(Id, @intCast(nowMs() - 20 * 86_400_000 - 1420070400000)) << 22;
        const dms = [_]Id{ 900_000, 900_001, 900_002, group_id, 900_003, 900_004 };
        const count = @min(25, total -| offset);
        const hits = try alloc.alloc(ev.SearchHit, count);
        for (hits, 0..) |*h, i| {
            const at = offset + i;
            const ch = dms[at % dms.len];
            const other = dmRecipient(ch) orelse group_members[at % group_members.len];
            const mine = at % 3 == 2;
            h.* = .{
                .channel = ch,
                .id = base_id - (@as(Id, @intCast(at)) + 1) * (@as(Id, 5_400_000) << 22),
                .author = if (mine) me_id else other,
                .author_name = try alloc.dupe(u8, ""),
                .content = try (if (i18n.en())
                    std.fmt.allocPrint(alloc, "dm {d}: we talked about {s} here, a while back", .{ at + 1, if (term.len > 0) term else "this" })
                else
                    std.fmt.allocPrint(alloc, "dm {d}: a gente falou de {s} aqui, faz um tempo", .{ at + 1, if (term.len > 0) term else "isso" })),
                .files = try alloc.dupe(u8, ""),
                .dm_with = dmRecipient(ch) orelse 0,
            };
        }
        g.emit(.{ .search_results = .{ .req = s.req, .status = .ok, .hits = hits, .total = total } });
    }

    fn threadsPage(g: *Gateway, channel: Id, guild: Id, archived: bool, offset: u32) !void {
        const forum = isDemoForum(channel);
        const total: u32 = if (forum) (if (archived) @as(u32, 8) else 60) else if (archived and channel == channelId(thread_guild, 9)) 6 else 0;
        const page: u32 = if (archived) 50 else 25;
        const first = @min(offset, total);
        const last = @min(first + page, total);
        const threads = try alloc.alloc(types.Channel, last - first);
        const previews = try alloc.alloc(types.ThreadPreview, last - first);
        var joined: std.ArrayList(Id) = .empty;
        const tags = demoTags(channel);
        for (first..last) |i| {
            const post = demo_posts[i % demo_posts.len];
            // Um post a cada 7 h para trás; as arquivadas, depois de todas as ativas.
            const age: i64 = @intCast((i + (if (archived) @as(usize, 80) else 0)) * 7 + 1);
            const t_ms = g.epoch_ms - age * 3_600_000;
            const id = types.makeSnowflake(t_ms, 0x100000 + (channel % 512) * 256 + i + (if (archived) @as(usize, 128) else 0));
            const replies: u32 = @intCast((i * 13 + 3) % 40);
            const author = users[1 + (i * 3) % 7].id;
            try g.threads.put(alloc, id, .{ .count = @min(replies, 12), .members = @intCast(i % 4), .first_author = author, .first_text = try alloc.dupe(u8, pick(post.body, post.body_en)) });
            var applied: []Id = &.{};
            if (forum) {
                applied = try alloc.alloc(Id, 1 + i % 2);
                for (applied, 0..) |*a, k| a.* = tags[(i + k) % tags.len];
            }
            const title = pick(post.title, post.title_en);
            threads[i - first] = .{
                .id = id,
                .guild = guild,
                .parent = channel,
                .name = if (i < demo_posts.len) try alloc.dupe(u8, title) else try std.fmt.allocPrint(alloc, "{s} ({d})", .{ title, i / demo_posts.len + 1 }),
                .topic = try alloc.dupe(u8, ""),
                .thread = .{
                    .owner = author,
                    .archived = archived,
                    .locked = archived and i == 2,
                    .joined = !archived and i % 9 == 4,
                    .joined_known = true,
                    .message_count = replies,
                    .member_count = @intCast(i % 4 + 1),
                    .last_message = types.makeSnowflake(t_ms + @as(i64, @intCast((i * 37) % 300)) * 60_000, 0x80000 + i),
                    .archive_ts = if (archived) @divTrunc(t_ms, 1000) else 0,
                    .tags = applied,
                },
            };
            previews[i - first] = .{ .thread = id, .author = author, .text = try alloc.dupe(u8, pick(post.body, post.body_en)) };
            if (!archived and i % 9 == 4) try joined.append(alloc, id);
        }
        g.emit(.{ .threads_page = .{ .channel = channel, .archived = archived, .threads = threads, .previews = previews, .joined = try joined.toOwnedSlice(alloc), .more = last < total } });
    }

    /// Privadas arquivadas do #zig: duas em que estamos e uma que só quem
    /// gerencia threads vê (como os dois caminhos do Discord).
    fn privatePage(g: *Gateway, channel: Id, guild: Id, manage: bool) !void {
        _ = sent_threads.private_fetches.fetchAdd(1, .monotonic);
        sent_threads.private_manage.store(@intFromBool(manage), .monotonic);
        const specs = [_]struct { name: []const u8, en: []const u8, joined: bool }{
            .{ .name = "planejamento secreto", .en = "secret planning", .joined = true },
            .{ .name = "presente da ana", .en = "gift for ana", .joined = true },
            .{ .name = "conversa da moderação", .en = "moderation talk", .joined = false },
        };
        var list: std.ArrayList(types.Channel) = .empty;
        var joined: std.ArrayList(Id) = .empty;
        if (channel == channelId(thread_guild, 9)) for (specs, 0..) |t, i| {
            if (!manage and !t.joined) continue;
            const t_ms = g.epoch_ms - @as(i64, @intCast(i * 9 + 600)) * 3_600_000;
            const id = types.makeSnowflake(t_ms, 0x3d0000 + i);
            try g.threads.put(alloc, id, .{ .count = 3, .members = 2 });
            try list.append(alloc, .{
                .id = id,
                .guild = guild,
                .parent = channel,
                .name = try alloc.dupe(u8, pick(t.name, t.en)),
                .topic = try alloc.dupe(u8, ""),
                .thread = .{ .owner = if (i == 0) me_id else 1002, .archived = true, .private = true, .joined = t.joined, .joined_known = true, .message_count = 3, .member_count = 2, .archive_ts = @divTrunc(t_ms, 1000) + 3600, .auto_archive = 1440, .last_message = types.makeSnowflake(t_ms + 60_000, 0x3d1000 + i) },
            });
            if (t.joined) try joined.append(alloc, id);
        };
        g.emit(.{ .threads_page = .{ .channel = channel, .archived = true, .private = true, .threads = try list.toOwnedSlice(alloc), .joined = try joined.toOwnedSlice(alloc) } });
    }

    /// Jogos da demonstração (com tempo de jogo, para o cartão de perfil).
    /// Os perfis de servidor (`demo_faces`), todos no primeiro servidor.
    fn demoFaces(g: *Gateway) !void {
        for (demo_faces) |f| g.members_ask.see(alloc, guildId(0), f.user);
        for (demo_faces) |f| g.emit(.{ .member_face = .{ .guild = guildId(0), .user = f.user, .face = .{
            .nick = if (f.nick) |n| try alloc.dupe(u8, n) else null,
            .avatar = if (f.avatar) try std.fmt.allocPrint(alloc, "demo:av:{d}", .{demo_face_avatar + f.user}) else null,
        } } });
    }

    fn demoActivities(g: *Gateway) !void {
        const list = [_]struct { user: Id, name: []const u8, details: []const u8, mins: i64 }{
            .{ .user = 1002, .name = "Hollow Knight", .details = "Cidade das Lágrimas", .mins = 68 },
            .{ .user = 1007, .name = "Minecraft", .details = "Survival com a galera", .mins = 23 },
        };
        for (list, 0..) |a, i| {
            const acts = try alloc.alloc(types.Activity, 1);
            acts[0] = .{
                .name = try alloc.dupe(u8, a.name),
                .details = try alloc.dupe(u8, a.details),
                .start_ms = nowMs() - a.mins * 60_000,
                .image = try std.fmt.allocPrint(alloc, "demo:icon:{d}", .{i + 1}),
            };
            const u = for (users) |x| {
                if (x.id == a.user) break x;
            } else continue;
            g.emit(.{ .presence_update = .{ .user = a.user, .status = u.status, .activities = acts } });
        }
    }

    /// Lista de membros de um servidor da demonstração, no formato do
    /// GUILD_MEMBER_LIST_UPDATE: online por cargo em destaque, depois offline.
    fn demoEmojis(g: *Gateway) !void {
        for (0..guilds.len) |gi| {
            var n: usize = 0;
            for (demo_emojis) |e| {
                if (e.guild == gi) n += 1;
            }
            if (n == 0) continue;
            const list = try alloc.alloc(types.Emoji, n);
            n = 0;
            for (demo_emojis) |e| if (e.guild == gi) {
                list[n] = .{ .id = e.id, .guild = guildId(gi), .name = try alloc.dupe(u8, e.name), .animated = e.animated, .available = e.available };
                n += 1;
            };
            g.emit(.{ .guild_emojis = .{ .guild = guildId(gi), .emojis = list } });
        }
    }

    /// Figurinhas dos servidores da demonstração (o primeiro e o segundo).
    fn demoStickers(g: *Gateway) !void {
        for (0..2) |gi| {
            var n: usize = 0;
            for (demo_stickers) |st| {
                if (st.guild == gi) n += 1;
            }
            const list = try alloc.alloc(stickers.Sticker, n);
            n = 0;
            for (demo_stickers) |st| if (st.guild == gi) {
                list[n] = .{ .id = st.id, .guild = guildId(gi), .name = try alloc.dupe(u8, pick(st.name, st.name_en)), .format = st.format };
                n += 1;
            };
            g.emit(.{ .guild_stickers = .{ .guild = guildId(gi), .stickers = list } });
        }
    }

    fn memberList(g: *Gateway, gid: Id) !void {
        if (gid < guildId(0)) return;
        const gi: usize = @intCast((gid - guildId(0)) / 1000);
        if (gi >= guilds.len) return;
        const role_ids = [_]Id{ gid + 901, gid + 902, gid + 903 };
        if (g.roles_sent & (@as(u64, 1) << @intCast(gi)) == 0) {
            g.roles_sent |= @as(u64, 1) << @intCast(gi);
            const rs = try alloc.alloc(types.Role, demo_roles.len);
            for (demo_roles, 0..) |r, i| {
                const cs = demoRoleColors(gi, i);
                rs[i] = .{ .id = role_ids[i], .guild = gid, .name = try alloc.dupe(u8, pick(r.name, r.name_en)), .color = cs.primaria, .color2 = cs.secundaria, .color3 = cs.terciaria, .position = @intCast(3 - i), .mentionable = i != 0, .permissions = if (gi == mod_guild and i == 1) mod_perms else 0, .emoji = if (i == 0 and demoRoleIcons(gi)) try alloc.dupe(u8, "👑") else null };
            }
            g.emit(.{ .roles = .{ .guild = gid, .roles = rs } });
        }
        // Quem está neste servidor e em qual cargo (0 = fundação, 1 = moderação, 2 = membro).
        // No servidor grande, a lista não traz quem está offline (como no Discord).
        var rank: [users.len]?u8 = @splat(null);
        // Quem é de lá mas a lista não traz (offline no servidor grande): conta no total,
        // como o `member_count` do Discord.
        var hidden: u32 = 0;
        for (users, 0..) |u, i| {
            rank[i] = g.demoRank(gi, u.id) orelse continue;
            if (gi == large_guild and u.status == .offline) {
                rank[i] = null;
                hidden += 1;
            } else g.members_ask.see(alloc, gid, u.id);
        }
        var items: std.ArrayList(types.MemberItem) = .empty;
        defer items.deinit(alloc);
        var online: u32 = 0;
        var total: u32 = 0;
        // Grupos online (cargos 0 e 1 em destaque; o 2 cai em "online").
        for ([_]u8{ 0, 1, 2 }) |want| {
            var count: u32 = 0;
            for (users, 0..) |u, i| if (rank[i] == want and u.status != .offline) {
                count += 1;
            };
            if (count == 0) continue;
            try items.append(alloc, .{ .group = .{ .id = if (want == 2) types.group_online else role_ids[want], .count = count } });
            for (users, 0..) |u, i| if (rank[i] == want and u.status != .offline) {
                try items.append(alloc, .{ .member = .{ .user = u.id, .info = g.infoFor(gid, u.id, role_ids, want) } });
            };
            online += count;
        }
        var offline: u32 = 0;
        for (users, 0..) |u, i| if (rank[i] != null and u.status == .offline) {
            offline += 1;
        };
        if (offline > 0) {
            try items.append(alloc, .{ .group = .{ .id = types.group_offline, .count = offline } });
            for (users, 0..) |u, i| if (rank[i] != null and u.status == .offline) {
                try items.append(alloc, .{ .member = .{ .user = u.id, .info = g.infoFor(gid, u.id, role_ids, rank[i].?) } });
            };
        }
        total = online + offline + hidden;
        const ops = try alloc.alloc(types.MemberOp, 1);
        ops[0] = .{ .kind = .sync, .index = 0, .end = 99, .items = try alloc.dupe(types.MemberItem, items.items) };
        // A lista de um canal que todo mundo vê: o Discord chama de "everyone" (o `id` que
        // net/discord.zig passa pelo Wyhash), e o `member_count` dela é o do servidor.
        g.emit(.{ .member_list = .{ .guild = gid, .list_id = std.hash.Wyhash.hash(0, "everyone"), .online = online, .total = total, .ops = ops } });
    }

    /// O cargo de alguém num servidor da demonstração (null = não é membro de lá).
    fn demoRank(g: *Gateway, gi: usize, uid: Id) ?u8 {
        if (uid != me_id and (uid * 7 + gi) % 5 == 0) return null;
        if (g.removed.contains(.{ guildId(gi), uid })) return null;
        return if (uid == 1001 or (uid == me_id and gi == 0)) 0 else if ((uid + gi) % 3 == 0) 1 else 2;
    }

    /// A busca de membros das configurações do servidor (net/fake_servidor.zig): a
    /// pessoa `i` da demonstração, se é do servidor `gi`, com o cargo dela.
    pub fn membroDemo(g: *Gateway, gi: usize, i: usize) ?MembroDemo {
        if (i >= users.len) return null;
        const u = users[i];
        return .{ .id = u.id, .nome = u.name, .rank = g.demoRank(gi, u.id) orelse return null };
    }

    /// A página carregou: os autores que ninguém conhece vão para a fila do op 8, como o
    /// gateway de verdade faz (net/discord.zig, `history` e `queueMembers`).
    fn askMembers(g: *Gateway, guild: Id, msgs: []const types.Message) !void {
        if (guild == 0) return;
        _ = sent.member_pages.fetchAdd(1, .monotonic);
        var authors: [member_ask.max_ids]Id = undefined;
        const n = @min(msgs.len, authors.len);
        for (msgs[0..n], authors[0..n]) |m, *a| a.* = m.author;
        var r = g.members_ask.page(alloc, guild, authors[0..n]) orelse return;
        if (!g.member_out.pushMembers(&r, monoMs())) g.members_ask.unmark(&r);
        sent.member_queued.store(g.member_out.members_n, .release);
        try g.flushMembers();
    }

    /// Solta o op 8 que a fila deixa sair agora e confere o limite do Discord à parte.
    fn flushMembers(g: *Gateway) !void {
        const now = monoMs();
        defer sent.member_queued.store(g.member_out.members_n, .release);
        while (g.member_out.pop(now)) |it| {
            const r = switch (it) {
                .members => |x| x,
                .search => |q| {
                    try g.searchSent(q, now);
                    continue;
                },
                else => continue,
            };
            _ = sent.member_requests.fetchAdd(1, .monotonic);
            if (r.guild == guildId(large_guild)) {
                if (sent.member_large.fetchAdd(1, .monotonic) == 0) sent.member_large_first_n.store(r.n, .release);
                sent.member_large_at.store(@intCast(now), .release);
            }
            sent.member_guild.store(r.guild, .release);
            sent.member_n.store(r.n, .release);
            sent.member_at.store(@intCast(now), .release);
            const last = try g.members_last.getOrPut(alloc, r.guild);
            if (last.found_existing and now - last.value_ptr.* < 30_000) _ = sent.member_refused.fetchAdd(1, .monotonic);
            last.value_ptr.* = now;
            for (r.slice()) |uid| if ((try g.asked.getOrPut(alloc, .{ r.guild, uid })).found_existing) {
                _ = sent.member_repeats.fetchAdd(1, .monotonic);
            };
            try g.member_replies.append(alloc, .{ .at_ms = nowMs() + 120, .req = r });
        }
    }

    fn replySearch(g: *Gateway, out: member_search.Replies) void {
        for (out.slice()) |r| g.emit(.{ .member_search = r });
    }

    /// Uma busca do `@` saiu: conta, confere o limite do Discord (o mesmo servidor em menos
    /// de 30 s, contando o op 8 dos autores) e agenda a resposta.
    fn searchSent(g: *Gateway, q: member_search.Query, now: i64) !void {
        _ = sent.member_searches.fetchAdd(1, .monotonic);
        sent.keep(&sent.member_query, &sent.member_query_len, q.text());
        sent.member_query_guild.store(q.guild, .release);
        sent.member_query_at.store(@intCast(now), .release);
        if (q.guild < guildId(0) or q.guild >= guildId(guilds.len)) _ = sent.member_wrong.fetchAdd(1, .monotonic);
        const last = try g.members_last.getOrPut(alloc, q.guild);
        if (last.found_existing and now - last.value_ptr.* < 30_000) _ = sent.member_refused.fetchAdd(1, .monotonic);
        last.value_ptr.* = now;
        const seq = g.search_seq;
        g.search_seq +%= 1;
        if (g.searcher.wrote(q, seq)) |lost| g.emit(.{ .member_search = lost });
        try g.search_replies.append(alloc, .{ .at_ms = nowMs() + 120, .seq = seq });
    }

    /// O GUILD_MEMBERS_CHUNK de uma busca: os membros do servidor cujo nome de usuário ou
    /// apelido de lá começa com o texto (sem diferenciar maiúsculas), até o `limit`, com
    /// cargos e apelido como no op 8 dos autores; depois, a resposta à caixa.
    fn searchChunk(g: *Gateway, seq: u32) !void {
        const q = g.searcher.query(seq) orelse return;
        _ = sent.member_answers.fetchAdd(1, .monotonic);
        g.member_out.membersAnswered(q.guild);
        var found: usize = 0;
        if (q.guild >= guildId(0) and (q.guild - guildId(0)) % 1000 == 0 and (q.guild - guildId(0)) / 1000 < guilds.len) {
            const gi: usize = @intCast((q.guild - guildId(0)) / 1000);
            const role_ids = [_]Id{ q.guild + 901, q.guild + 902, q.guild + 903 };
            for (users) |u| {
                if (found == member_search.limit) break;
                const rank = g.demoRank(gi, u.id) orelse continue;
                var nick: ?[]const u8 = null;
                for (large_faces) |f| if (gi == large_guild and f.user == u.id) {
                    nick = f.nick;
                };
                if (gi == 0) for (demo_faces) |f| if (f.user == u.id) {
                    nick = f.nick;
                };
                const by_nick = if (nick) |n| std.ascii.startsWithIgnoreCase(n, q.text()) else false;
                if (!std.ascii.startsWithIgnoreCase(u.name, q.text()) and !by_nick) continue;
                found += 1;
                g.emit(.{ .member_info = .{ .guild = q.guild, .user = u.id, .info = g.infoFor(q.guild, u.id, role_ids, rank) } });
                // Como o gateway de verdade: com a cor entregue, o op 8 dos autores não a pede.
                g.members_ask.see(alloc, q.guild, u.id);
                if (gi == large_guild) if (nick) |n| g.emit(.{ .member_face = .{ .guild = q.guild, .user = u.id, .face = .{ .nick = try alloc.dupe(u8, n) } } });
            }
        }
        g.replySearch(g.searcher.answered(&g.member_out, seq, found, true));
    }

    /// O GUILD_MEMBERS_CHUNK: quem é membro vem com cargos e perfil do servidor (os mesmos
    /// eventos que o `member` de verdade gera); quem não é, no `not_found` (nada).
    fn membersChunk(g: *Gateway, r: member_ask.Request) !void {
        g.member_out.membersAnswered(r.guild);
        if (r.guild < guildId(0)) return;
        const gi: usize = @intCast((r.guild - guildId(0)) / 1000);
        if (gi >= guilds.len) return;
        const role_ids = [_]Id{ r.guild + 901, r.guild + 902, r.guild + 903 };
        for (r.slice()) |uid| {
            // Quem está na call do canal que não podemos ver e o app nunca viu: a pessoa
            // vem na resposta, como no GUILD_MEMBERS_CHUNK de verdade.
            if (uid == visitante_voz) {
                g.emit(.{ .user_upsert = .{ .id = uid, .name = try alloc.dupe(u8, "visitante"), .role = 3, .avatar = try std.fmt.allocPrint(alloc, "demo:av:{d}", .{uid}) } });
                g.emit(.{ .member_face = .{ .guild = r.guild, .user = uid, .face = .{ .nick = try alloc.dupe(u8, pick("Visitante da call", "Call visitor")) } } });
                continue;
            }
            const rank = g.demoRank(gi, uid) orelse continue;
            g.emit(.{ .member_info = .{ .guild = r.guild, .user = uid, .info = g.infoFor(r.guild, uid, role_ids, rank) } });
            for (large_faces) |f| if (gi == large_guild and f.user == uid) g.emit(.{ .member_face = .{ .guild = r.guild, .user = uid, .face = .{ .nick = try alloc.dupe(u8, f.nick) } } });
        }
    }

    fn infoFor(g: *Gateway, gid: Id, uid: Id, role_ids: [3]Id, rank: u8) types.MemberInfo {
        var info = demoInfo(role_ids, rank);
        info.color = demoRoleColors(@intCast((gid -| guildId(0)) / 1000), rank).primaria;
        info.timeout_s = g.timeouts.get(.{ gid, uid }) orelse 0;
        return info;
    }

    /// Moderação: anota o pedido como sairia para o Discord e responde como ele.
    /// O zigbot tem cargo de integração acima do nosso: o Discord recusa (50013).
    /// O perfil de alguém da demonstração (GET /users/{id}/profile), também depois que a
    /// nossa conta muda o tema ou o efeito (o Discord de verdade é perguntado de novo).
    pub fn demoProfile(g: *Gateway, user: Id, guild: Id) !void {
        const seed = for (users) |x| {
            if (x.id == user) break x;
        } else return;
        // Servidores em comum: os da demonstração em que a pessoa está.
        var mg: std.ArrayList(Id) = .empty;
        for (guilds, 0..) |_, gi| if (user == me_id or (user * 7 + gi) % 5 != 0) try mg.append(alloc, guildId(gi));
        var mf: std.ArrayList(Id) = .empty;
        for (relations) |rel| if (rel.kind == .friend and rel.user != user and (rel.user + user) % 3 != 0) try mf.append(alloc, rel.user);
        const cns = try alloc.alloc(types.Connection, 2);
        cns[0] = .{ .kind = try alloc.dupe(u8, "github"), .name = try alloc.dupe(u8, seed.name), .url = try std.fmt.allocPrint(alloc, "https://github.com/{s}", .{seed.name}) };
        cns[1] = .{ .kind = try alloc.dupe(u8, "steam"), .name = try alloc.dupe(u8, seed.name), .url = "" };
        const nf: u32 = @intCast(mf.items.len);
        // A ana e a gente têm perfil no primeiro servidor: bio, pronomes e
        // (a ana) banner de lá, à parte dos globais.
        const server = guild == guildId(0) and (user == 1001 or user == me_id);
        g.emit(.{ .profile = .{ .user = user, .profile = .{
            .banner = if (user % 2 == 1) try alloc.dupe(u8, "demo:1") else "",
            .accent = 0x5865F2,
            .bio = try i18n.allocPrint(alloc, "oi! sou **{s}** 👋\nfalo de zig, rice e café.", "hi! I'm **{s}** 👋\ninto zig, ricing and coffee.", .{seed.name}),
            .pronouns = try alloc.dupe(u8, if (user % 3 == 0) "ela/dela" else "ele/dele"),
            .username = try std.fmt.allocPrint(alloc, "{s}_{d}", .{ seed.name, user % 100 }),
            .guild = guild,
            .guild_bio = if (server) try i18n.allocPrint(alloc, "aqui eu cuido dos **temas** do larperCord 🎨", "here I look after larperCord's **themes** 🎨", .{}) else "",
            .guild_pronouns = if (server) try alloc.dupe(u8, "ela/elu") else "",
            .guild_banner = if (server and user == 1001) try alloc.dupe(u8, "demo:3") else "",
            .joined_ms = if (guild != 0) nowMs() - @as(i64, @intCast(user % 40 + 3)) * 30 * 86_400_000 else 0,
            .mutual_guilds = try mg.toOwnedSlice(alloc),
            .mutual_friends = try mf.toOwnedSlice(alloc),
            .mutual_friends_count = nf,
            .connections = cns,
            // Os enfeites do perfil (net/fake_enfeites.zig): o tema, o efeito e, no primeiro
            // servidor, o tema do nosso perfil de lá.
            .tema = fake_enfeites.tema(user, me_id),
            .efeito = fake_enfeites.efeito(user, me_id),
            .guild_tema = if (guild == guildId(0)) fake_enfeites.temaServidor(user, me_id) else null,
        } } });
        if (user == 1001) g.emit(.{ .note = .{ .user = user, .text = try i18n.allocPrint(alloc, "conheci na game jam", "met at the game jam", .{}) } });
    }

    fn moderate(g: *Gateway, m: ev.Moderate) !void {
        defer m.free(alloc);
        {
            var pb: [96]u8 = undefined;
            var bb: [moderacao.corpo_buf_len]u8 = undefined;
            var rb: [moderacao.motivo_buf_len]u8 = undefined;
            const path = moderacao.caminho(&pb, m.acao, m.guild, m.user) catch "";
            const body = (moderacao.corpo(&bb, m.acao, m.apagar_s, m.ate_s, m.apelido) catch null) orelse "";
            const reason = moderacao.cabecalhoMotivo(&rb, m.motivo) orelse "";
            const line = std.fmt.bufPrint(&sent.mod_req, "{s} {s}\n{s}\n{s}", .{ moderacao.metodo(m.acao), path, body, reason }) catch "";
            sent.mod_len.store(line.len, .release);
            _ = sent.mods.fetchAdd(1, .release);
        }
        try g.seedBans();
        var done: ev.Moderated = .{ .req = m.req, .guild = m.guild, .user = m.user, .acao = m.acao, .ok = true, .status = 204, .ate_s = m.ate_s };
        if (m.user == bot_user and m.acao != .unban) {
            done.ok = false;
            done.status = 403;
            done.code = 50013;
            return g.emit(.{ .moderated = done });
        }
        switch (m.acao) {
            .kick, .ban => {
                try g.removed.put(alloc, .{ m.guild, m.user }, {});
                if (m.acao == .ban) try g.bans.append(alloc, .{ .guild = m.guild, .user = m.user, .motivo = try alloc.dupe(u8, m.motivo) });
                g.emit(.{ .moderated = done });
                // Como o Discord: a saída vem pelo gateway, e a lista é refeita sem a pessoa.
                g.emit(.{ .member_remove = .{ .guild = m.guild, .user = m.user } });
                try g.memberList(m.guild);
            },
            .unban => {
                for (g.bans.items, 0..) |b, i| if (b.guild == m.guild and b.user == m.user) {
                    alloc.free(b.motivo);
                    _ = g.bans.orderedRemove(i);
                    return g.emit(.{ .moderated = done });
                };
                done.ok = false;
                done.status = 404;
                done.code = 10026;
                g.emit(.{ .moderated = done });
            },
            .timeout, .untimeout => {
                if (m.acao == .timeout) {
                    try g.timeouts.put(alloc, .{ m.guild, m.user }, @intCast(std.math.clamp(m.ate_s, 0, std.math.maxInt(u32))));
                } else _ = g.timeouts.remove(.{ m.guild, m.user });
                g.emit(.{ .moderated = done });
                try g.memberList(m.guild);
            },
            .mute, .unmute, .deafen, .undeafen => {
                var f = g.vflags.get(m.user) orelse ev.VoiceFlags{};
                switch (m.acao) {
                    .mute => f.mute = true,
                    .unmute => f.mute = false,
                    .deafen => f.deaf = true,
                    .undeafen => f.deaf = false,
                    else => {},
                }
                try g.vflags.put(alloc, m.user, f);
                g.emit(.{ .moderated = done });
                g.emit(.{ .voice_member_flags = .{ .user = m.user, .flags = f } });
            },
            // Como o Discord: o membro com o apelido novo (vazio tira) chega pelo
            // GUILD_MEMBER_UPDATE, que aqui vira o `member_face` dele.
            .nick => {
                if (!moderacao.apelidoValido(m.apelido)) {
                    done.ok = false;
                    done.status = 400;
                    done.code = 50035;
                    return g.emit(.{ .moderated = done });
                }
                const t = moderacao.apelidoLimpo(m.apelido);
                g.emit(.{ .member_face = .{ .guild = m.guild, .user = m.user, .face = .{ .nick = if (t.len > 0) try alloc.dupe(u8, t) else null }, .keep_avatar = true } });
                g.emit(.{ .moderated = done });
            },
        }
    }

    /// Já começa com um banimento no primeiro servidor (o pedro não é membro de lá).
    fn seedBans(g: *Gateway) !void {
        if (g.bans_seeded) return;
        g.bans_seeded = true;
        try g.bans.append(alloc, .{ .guild = guildId(0), .user = banned_user, .motivo = try alloc.dupe(u8, pick("spam de convites", "invite spam")) });
    }

    fn fetchBans(g: *Gateway, req: u32, guild: Id) !void {
        _ = sent.bans_fetches.fetchAdd(1, .monotonic);
        try g.seedBans();
        var n: usize = 0;
        for (g.bans.items) |b| {
            if (b.guild == guild) n += 1;
        }
        const list = try alloc.alloc(ev.Ban, n);
        n = 0;
        for (g.bans.items) |b| if (b.guild == guild) {
            list[n] = .{ .user = b.user, .motivo = if (b.motivo.len > 0) try alloc.dupe(u8, b.motivo) else "" };
            n += 1;
        };
        g.emit(.{ .bans = .{ .req = req, .guild = guild, .ok = true, .list = list } });
    }

    fn demoInfo(role_ids: [3]Id, rank: u8) types.MemberInfo {
        var info: types.MemberInfo = .{ .color = demo_roles[rank].color };
        // Todo mundo tem "Membros"; quem está acima tem também o próprio cargo.
        if (rank < 2) {
            info.roles[0] = role_ids[rank];
            info.n_roles = 1;
        }
        info.roles[info.n_roles] = role_ids[2];
        info.n_roles += 1;
        return info;
    }

    /// Quando começou a call de um canal de voz da demonstração (s Unix; 0 = sem
    /// call). A do primeiro servidor está em 16:42:14 ao abrir; a do segundo, em
    /// mais de um dia. No AFK, só a que começou quando entramos.
    fn demoVoiceStart(g: *const Gateway, ch: Id) i64 {
        if (g.own_session) |os| if (os.channel == ch) return os.start_s;
        if (ch < guildId(0)) return 0;
        const gi: i64 = @intCast((ch - guildId(0)) / 1000);
        if (gi >= guilds.len) return 0;
        const t0 = @divFloor(g.epoch_ms, 1000);
        if (ch == channelId(@intCast(gi), 13)) return t0 - 60134 - gi * 34079;
        if (ch == channelId(@intCast(gi), 14)) return t0 - 2272 - gi * 389;
        return 0;
    }

    /// O QA (`demo_voz`): alguém nos move de canal, como o Discord manda (o nosso
    /// VOICE_STATE_UPDATE com o canal novo, sem op 4 nosso; a conexão de voz segue, agora no
    /// canal novo), e/ou o servidor de voz da call manda um op, que passa pela thread de voz
    /// local como o de verdade (net/voice.zig `demoOp`).
    fn demoVoz(g: *Gateway, dv: @FieldType(ev.Command, "demo_voz")) !void {
        if (dv.movido != 0) if (g.voice_channel != null) {
            // Na ordem do net/discord.zig: o nosso estado de voz sai antes de a conexão de voz
            // saber do canal novo (o que ela anuncia depois já é da call nova).
            g.voice_channel = dv.movido;
            g.emit(.{ .voice_state = .{ .channel = dv.movido, .user = me_id, .flags = .{ .self_mute = g.voice_mute, .self_deaf = g.voice_deaf }, .guild = guildOfChannel(dv.movido) } });
            if (g.voice) |vc| vc.channel.store(dv.movido, .release);
        };
        if (dv.op == 0) return;
        const vc = g.voice orelse return;
        var b: [256]u8 = undefined;
        var w: std.Io.Writer = .fixed(&b);
        const primeiro = dv.users[0];
        switch (dv.op) {
            11 => {
                try w.writeAll("{\"op\":11,\"d\":{\"user_ids\":[");
                var first = true;
                for (dv.users) |u| if (u != 0) {
                    try w.print("{s}\"{d}\"", .{ if (first) "" else ",", u });
                    first = false;
                };
                try w.writeAll("]}}");
            },
            13, 18, 20 => try w.print("{{\"op\":{d},\"d\":{{\"user_id\":\"{d}\"}}}}", .{ dv.op, primeiro }),
            5 => try w.print("{{\"op\":5,\"d\":{{\"user_id\":\"{d}\",\"ssrc\":{d},\"speaking\":1}}}}", .{ primeiro, 7000 + (primeiro % 1000) }),
            else => return,
        }
        vc.demoOp(w.buffered());
    }

    /// Saímos da call de uma DM da demonstração: o outro lado sai junto e a
    /// call acaba (como o Discord, quando não sobra ninguém).
    fn leaveDemoCall(g: *Gateway, ch: Id) void {
        const dm = dmRecipient(ch) != null or ch == group_id;
        if (!dm) return;
        if (g.call_answer) |a| if (a.channel == ch) {
            g.call_answer = null;
        };
        if (g.call_peer) |p| if (p.channel == ch) {
            g.emit(.{ .voice_state = .{ .channel = null, .user = p.user } });
            g.call_peer = null;
        };
        g.emit(.{ .call = .{ .channel = ch, .ended = true } });
    }

    /// Uma mensagem ao vivo de `user` em `channel`, com uma das frases da
    /// demonstração. `mention`: marca a gente, como o Discord manda.
    fn liveMessage(g: *Gateway, channel: Id, user: Id, reply_to: Id, mention: bool) !Id {
        const now = nowMs();
        const r = g.rng.random();
        const id = types.makeSnowflake(now, r.int(u22));
        const text = phrase(r.uintLessThan(usize, phrases.len));
        const content = if (mention) try std.fmt.allocPrint(alloc, "<@{d}> {s}", .{ me_id, text }) else try alloc.dupe(u8, text);
        g.emit(.{ .message_create = .{
            .id = id,
            .channel = channel,
            .author = user,
            .timestamp = @divTrunc(now, 1000),
            .content = content,
            .reply_to = reply_to,
            .mentions_me = mention,
        } });
        g.last_live = id;
        g.last_live_channel = channel;
        return id;
    }

    fn nextDeadline(g: *Gateway) i64 {
        var d = @min(@min(g.next_live_ms, g.next_latency_ms), g.next_flood_ms);
        if (g.call_answer) |a| d = @min(d, a.at_ms);
        if (g.pending_typing) |t| d = @min(d, t.at_ms);
        if (g.status_until != 0) d = @min(d, g.status_until);
        for (g.nonce_replies.items) |r| d = @min(d, r.at_ms);
        // Arquivos subindo: o andamento anda de 100 em 100 ms.
        if (g.subindo.items.len > 0) d = @min(d, nowMs() + subida.intervalo_ms);
        for (g.history_replies.items) |r| d = @min(d, r.at_ms);
        for (g.member_replies.items) |r| d = @min(d, r.at_ms);
        for (g.search_replies.items) |r| d = @min(d, r.at_ms);
        // A fila do op 8 anda no relógio monotônico: aqui só importa quanto falta.
        const mono = monoMs();
        const out_at = g.member_out.due(mono);
        if (out_at != std.math.maxInt(i64)) d = @min(d, nowMs() + (out_at - mono));
        return @min(d, g.acks.nextDue());
    }

    /// Os acks que já podem sair, com o eco que o Discord manda de volta.
    fn flushAcks(g: *Gateway, now: i64) void {
        while (g.acks.take(now)) |a| {
            _ = sent.acks.fetchAdd(1, .monotonic);
            sent.ack_channel.store(a.channel, .monotonic);
            sent.ack_message.store(a.message, .monotonic);
            sent.ack_viewed.store(a.last_viewed, .monotonic);
            g.emit(.{ .read = .{ .channel = a.channel, .message = a.message } });
        }
    }

    /// A menção recente (que não existe no histórico inventado) aparece na
    /// página com o texto que a caixa de entrada mostrou.
    fn placeMention(g: *Gateway, page: []types.Message, id: Id) void {
        for (g.mention_log) |ml| {
            if (ml.id != id) continue;
            var at: usize = 0;
            for (page, 0..) |m, i| if (m.id <= id) {
                at = i;
            };
            if (page.len == 0) return;
            const text = alloc.dupe(u8, ml.content) catch return;
            freeOne(page[at]);
            page[at] = .{ .id = id, .channel = ml.channel, .author = ml.author, .timestamp = ml.timestamp, .content = text };
            return;
        }
    }

    /// Duas recentes e uma antiga (fora do que carrega ao abrir).
    fn seedPins(g: *Gateway, channel: Id) !void {
        const gop = try g.pins_seeded.getOrPut(alloc, channel);
        if (gop.found_existing) return;
        const latest = try buildHistory(channel, g.epoch_ms);
        defer freeMessages(latest);
        try g.pins.append(alloc, .{ .channel = channel, .id = oldPinId(channel, g.epoch_ms) });
        // No canal das enquetes, fixadas que não cabem numa página só.
        if (channel == poll_channel) for (0..57) |k| {
            try g.pins.append(alloc, .{ .channel = channel, .id = types.makeSnowflake(g.epoch_ms - @as(i64, @intCast(41 + k)) * 86_400_000, demoSeq(channel, 2000 + k)) });
        };
        for (pinned_backs) |back| try g.pins.append(alloc, .{ .channel = channel, .id = latest[latest.len - back].id });
    }

    /// Uma página de fixadas (50, como a API), a partir da posição `start`.
    fn pinsPage(g: *Gateway, channel: Id, from: usize) !void {
        var cb: [16]u8 = undefined;
        var pb: [320]u8 = undefined;
        const before = if (from > 0) std.fmt.bufPrint(&cb, "{d}", .{from}) catch "" else "";
        sent.keep(&sent.pins_path, &sent.pins_path_len, envio_json.pinsPath(&pb, channel, before));
        const all = try g.buildPins(channel);
        const lo = @min(from, all.len);
        const hi = @min(lo + envio_json.pins_page, all.len);
        const page = try keepRange(all, lo, hi);
        const next = std.fmt.bufPrint(&cb, "{d}", .{hi}) catch "";
        g.emit(.{ .pins = .{ .channel = channel, .messages = page, .older = from > 0, .more = hi < all.len, .cursor = if (hi < all.len) envio.PinCursor.init(next) else .{} } });
    }

    fn notePollIds(g: *Gateway, msgs: []const types.Message) void {
        const n = msgs.len;
        for (poll_backs, 0..) |back, i| g.poll_ids[i] = msgs[n - back].id;
        g.party_msg = msgs[n - 1].id;
    }

    /// As enquetes e a mensagem cheia de reações do canal delas, depois do histórico.
    fn demoPollExtras(g: *Gateway) !void {
        for (g.poll_ids, 0..) |id, i| g.emit(.{ .poll = .{ .channel = poll_channel, .id = id, .poll = try demoPoll(i, g.poll_mine[i], g.epoch_ms) } });
        for (0..party_count) |k| g.emit(.{ .reaction = .{ .channel = poll_channel, .id = g.party_msg, .emoji = types.Reaction.init("🎉"), .user = demoVoter(k), .add = true } });
        var burst = types.Reaction.init("🎉");
        burst.burst = 1;
        for (users[1..3]) |u| g.emit(.{ .reaction = .{ .channel = poll_channel, .id = g.party_msg, .emoji = burst, .user = u.id, .add = true } });
    }

    /// Voto: como o Discord, um evento por opção que entrou ou saiu.
    /// Enquete criada: volta como a do Discord, uma mensagem nossa com o cartão parado
    /// e a enquete à parte (sem votos). A enquete que veio da interface é liberada aqui.
    fn demoSendPoll(g: *Gateway, channel: Id, nonce: u64, dr: *polls.Draft) !void {
        defer polls.freeDraft(alloc, dr);
        const now_s = @divTrunc(nowMs(), 1000);
        const p = try polls.fromDraft(dr, now_s);
        errdefer polls.destroy(p);
        const id = types.makeSnowflake(nowMs(), g.rng.random().int(u22));
        const e = try alloc.alloc(types.Embed, 1);
        e[0] = try envio_json.pollEmbed(p);
        g.emit(.{ .message_create = .{ .id = id, .channel = channel, .author = me_id, .timestamp = now_s, .content = try alloc.dupe(u8, ""), .nonce = nonce, .embeds = e } });
        // Uma cópia fica aqui para "Encerrar enquete agora"; a mais antiga sai.
        const slot = &g.made_polls[g.made_next % g.made_polls.len];
        g.made_next += 1;
        if (slot.poll) |old| polls.destroy(old);
        slot.* = .{ .id = id, .channel = channel, .poll = try polls.clone(p) };
        g.emit(.{ .poll = .{ .channel = channel, .id = id, .poll = p } });
    }

    /// "Encerrar enquete agora": como o expire do Discord, a enquete volta encerrada.
    fn demoEndPoll(g: *Gateway, channel: Id, id: Id) !void {
        for (&g.made_polls) |*mp| {
            if (mp.id != id or mp.channel != channel) continue;
            const kept = mp.poll orelse return;
            kept.expiry = @divTrunc(nowMs(), 1000);
            kept.finalized = true;
            g.emit(.{ .poll = .{ .channel = channel, .id = id, .poll = try polls.clone(kept) } });
            return;
        }
        g.emit(.{ .notice = try i18n.allocPrint(alloc, "a demonstração só encerra as enquetes criadas nesta sessão", "the demo only ends polls created in this session", .{}) });
    }

    fn demoVote(g: *Gateway, pv: ev.PollVote) void {
        var vb: [160]u8 = undefined;
        sent.keep(&sent.vote_body, &sent.vote_len, envio_json.pollVoteBody(&vb, pv.answers[0..@min(pv.n, pv.answers.len)]));
        _ = sent.votes.fetchAdd(1, .monotonic);
        const i = for (g.poll_ids, 0..) |id, k| {
            if (id == pv.id) break k;
        } else return;
        var want: u16 = 0;
        for (pv.answers[0..@min(pv.n, pv.answers.len)]) |a| if (a >= 1 and a <= 16) {
            want |= @as(u16, 1) << @intCast(a - 1);
        };
        const had = g.poll_mine[i];
        g.poll_mine[i] = want;
        for (0..16) |b| {
            const bit = @as(u16, 1) << @intCast(b);
            if ((had ^ want) & bit == 0) continue;
            g.emit(.{ .poll_vote = .{ .channel = pv.channel, .id = pv.id, .user = me_id, .answer = @intCast(b + 1), .add = want & bit != 0 } });
        }
    }

    /// Quem votou ou reagiu, em páginas de 25 depois de `after`.
    fn demoPeople(g: *Gateway, req: u32, q: ev.PeopleQuery, after: Id) !void {
        var pb: [400]u8 = undefined;
        const path = if (q.answer > 0) envio_json.votersPath(&pb, q.channel, q.id, q.answer, after) else envio_json.reactorsPath(&pb, q.channel, q.id, &q.emoji, q.burst, after);
        sent.keep(&sent.people_path, &sent.people_path_len, path);
        _ = sent.people_fetches.fetchAdd(1, .monotonic);
        var all: std.ArrayList(Id) = .empty;
        defer all.deinit(alloc);
        if (q.answer > 0) {
            const i = for (g.poll_ids, 0..) |id, k| {
                if (id == q.id) break k;
            } else null;
            if (i) |pi| if (q.answer >= 1 and q.answer <= 4) {
                // O nosso ID é o menor: vem primeiro, como na API.
                if (g.poll_mine[pi] & (@as(u16, 1) << @intCast(q.answer - 1)) != 0) try all.append(alloc, me_id);
                for (0..poll_counts[pi][q.answer - 1]) |k| try all.append(alloc, demoVoter(k));
            };
        } else if (q.id == g.party_msg and q.emoji.custom == 0 and std.mem.eql(u8, q.emoji.text(), "🎉")) {
            if (q.burst) {
                for (users[1..3]) |u| try all.append(alloc, u.id);
            } else for (0..party_count) |k| try all.append(alloc, demoVoter(k));
        } else for (users[1..5]) |u| try all.append(alloc, u.id);
        // Como a API: em ordem de ID (a lista já está), a página depois de `after`.
        const page = try alloc.alloc(Id, envio_json.people_page);
        var n: usize = 0;
        for (all.items) |uid| {
            if (uid <= after or n == page.len) continue;
            if (uid >= demo_voter_base) g.emit(.{ .user_upsert = .{ .id = uid, .name = try std.fmt.allocPrint(alloc, "{s}{d}", .{ pick("pessoa", "person"), uid - demo_voter_base + 1 }), .role = @intCast(uid % 8) } });
            page[n] = uid;
            n += 1;
        }
        if (n == 0) alloc.free(page);
        g.emit(.{ .people_page = .{ .req = req, .users = if (n == 0) &.{} else alloc.realloc(page, n) catch page[0..n] } });
    }

    /// As fixadas do canal, da última fixada para a primeira, como a API manda.
    fn buildPins(g: *Gateway, channel: Id) ![]types.Message {
        const latest = try buildHistory(channel, g.epoch_ms);
        defer freeMessages(latest);
        var out: std.ArrayList(types.Message) = .empty;
        var i = g.pins.items.len;
        while (i > 0) {
            i -= 1;
            const p = g.pins.items[i];
            if (p.channel != channel) continue;
            const from = for (latest) |*m| {
                if (m.id == p.id) break m;
            } else null;
            if (from) |m| {
                // Os anexos passam para a cópia, como na API de verdade.
                try out.append(alloc, .{ .id = m.id, .channel = channel, .author = m.author, .timestamp = m.timestamp, .content = try alloc.dupe(u8, m.content), .pinned = true, .attachments = m.attachments, .embeds = m.embeds });
                m.attachments = &.{};
                m.embeds = &.{};
            } else {
                var m = try syntheticAt(channel, p.id, g.epoch_ms);
                m.pinned = true;
                try out.append(alloc, m);
            }
        }
        return out.toOwnedSlice(alloc);
    }

    /// As salvas da conta, como o Discord: a lista (vazia, a não ser com LARPER_DEMO_SALVAS:
    /// uma salva e um lembrete "de outro aparelho"), e cada PUT e DELETE respondido e
    /// ecoado pelo gateway (SAVED_MESSAGE_CREATE e SAVED_MESSAGE_DELETE).
    fn fakeSalvas(g: *Gateway, p: salvas_sync.Pedido) !void {
        var pb: [96]u8 = undefined;
        var bb: [64]u8 = undefined;
        var lb: [160]u8 = undefined;
        switch (p) {
            .buscar => {
                _ = sent.salvas_listas.fetchAdd(1, .monotonic);
                var itens: std.ArrayList(salvas_sync.Item) = .empty;
                if (c.SDL_getenv("LARPER_DEMO_SALVAS") != null) {
                    const ch = channelId(0, 4);
                    try itens.append(alloc, .{ .channel = ch, .message = types.makeSnowflake(g.epoch_ms - 26 * 3_600_000, 7), .guild = guildId(0), .saved_s = @divTrunc(g.epoch_ms, 1000) - 3600, .author = 1001, .timestamp_s = @divTrunc(g.epoch_ms, 1000) - 26 * 3600, .author_name = try alloc.dupe(u8, "Aninha"), .channel_name = try alloc.dupe(u8, "general"), .content = try alloc.dupe(u8, if (i18n.en()) "the release checklist is pinned, read it before tagging" else "o checklist da release está fixado, leiam antes da tag") });
                    try itens.append(alloc, .{ .channel = 900_001, .message = types.makeSnowflake(g.epoch_ms - 3 * 3_600_000, 9), .due_ms = nowMs() + 90_000, .saved_s = @divTrunc(g.epoch_ms, 1000) - 600, .author = dmRecipient(900_001) orelse 0, .timestamp_s = @divTrunc(g.epoch_ms, 1000) - 3 * 3600, .author_name = try alloc.dupe(u8, "duda"), .content = try alloc.dupe(u8, if (i18n.en()) "can you review my PR tonight?" else "consegue revisar meu PR hoje à noite?") });
                }
                g.emit(.{ .salvas = .{ .lista = .{ .ok = true, .itens = try itens.toOwnedSlice(alloc) } } });
            },
            .por => |x| {
                _ = sent.salvas_put.fetchAdd(1, .monotonic);
                const e = if (x.due_ms > 0) salvas_sync.Est.lembrete(x.due_ms) else salvas_sync.Est.salva;
                sent.keep(&sent.salvas_ultimo, &sent.salvas_ultimo_len, std.fmt.bufPrint(&lb, "PUT {s} {s}", .{ salvas_sync.caminho(&pb, x.channel, x.message), salvas_sync.corpo(&bb, e) }) catch "");
                g.emit(.{ .salvas = .{ .feito = .{ .message = x.message, .ok = true } } });
                g.emit(.{ .salvas = .{ .criada = .{ .channel = x.channel, .message = x.message, .guild = guildOfChannel(x.channel), .due_ms = if (e.due_s > 0) e.due_s * 1000 else 0, .saved_s = @divTrunc(nowMs(), 1000) } } });
            },
            .tirar => |x| {
                _ = sent.salvas_del.fetchAdd(1, .monotonic);
                sent.keep(&sent.salvas_ultimo, &sent.salvas_ultimo_len, std.fmt.bufPrint(&lb, "DELETE {s}", .{salvas_sync.caminho(&pb, x.channel, x.message)}) catch "");
                g.emit(.{ .salvas = .{ .feito = .{ .message = x.message, .ok = true } } });
                g.emit(.{ .salvas = .{ .apagada = .{ .channel = x.channel, .message = x.message } } });
            },
        }
    }

    /// LARPER_DEMO_UPLOAD_KBS: a velocidade (KB/s) com que os arquivos da demonstração
    /// "sobem"; sem ela (o normal, e o QA), a confirmação vem na hora.
    fn uploadKbs() u64 {
        const v = c.SDL_getenv("LARPER_DEMO_UPLOAD_KBS") orelse return 0;
        return std.fmt.parseInt(u32, std.mem.span(v), 10) catch 0;
    }

    /// O andamento dos envios subindo devagar, o cancelar e o fim (a mensagem é "pedida").
    fn tickUploads(g: *Gateway, now: i64) !void {
        const kbs = uploadKbs();
        var i: usize = 0;
        while (i < g.subindo.items.len) {
            const u = &g.subindo.items[i];
            const bytes: u64 = @as(u64, @intCast(@max(0, now - u.start_ms))) * @max(kbs, 1) * 1024 / 1000;
            const at = subida.posicao(u.sizes[0..u.n], bytes);
            if (subida.cancelado(u.nonce)) {
                // Os que começaram a subir seriam apagados do armazenamento.
                _ = sent.upload_cancels.fetchAdd(1, .monotonic);
                _ = sent.upload_deletes.fetchAdd(@min(at.arquivo + 1, u.n), .monotonic);
                g.emit(.{ .send_canceled = .{ .channel = u.channel, .nonce = u.nonce } });
                alloc.free(u.msg.content);
                if (u.msg.raw.len > 0) alloc.free(u.msg.raw);
                _ = g.subindo.orderedRemove(i);
                continue;
            }
            if (at.arquivo >= u.n) {
                if (u.n > 0) g.emit(.{ .upload_progress = .{ .channel = u.channel, .nonce = u.nonce, .arquivo = u.n - 1, .n = u.n, .enviados = u.sizes[u.n - 1], .total = u.sizes[u.n - 1] } });
                g.emit(.{ .upload_progress = .{ .channel = u.channel, .nonce = u.nonce, .n = u.n, .fase = .enviando } });
                try g.nonce_replies.append(alloc, .{ .at_ms = now + 90, .msg = u.msg });
                _ = g.subindo.orderedRemove(i);
                continue;
            }
            g.emit(.{ .upload_progress = .{ .channel = u.channel, .nonce = u.nonce, .arquivo = @intCast(at.arquivo), .n = u.n, .enviados = at.enviados, .total = u.sizes[at.arquivo] } });
            i += 1;
        }
    }

    fn tick(g: *Gateway, now: i64) !void {
        g.flushAcks(now);
        try g.tickUploads(now);
        if (g.call_answer) |a| if (now >= a.at_ms) {
            g.call_answer = null;
            g.call_peer = .{ .channel = a.channel, .user = a.user };
            g.emit(.{ .voice_state = .{ .channel = a.channel, .user = a.user } });
            g.emit(.{ .call = .{ .channel = a.channel, .ringing = if (a.channel == group_id) g.groupRinging() -| 1 else 0 } });
        };
        var i: usize = 0;
        while (i < g.nonce_replies.items.len) {
            const r = g.nonce_replies.items[i];
            if (r.at_ms <= now) {
                g.emit(.{ .message_create = r.msg });
                _ = g.nonce_replies.orderedRemove(i);
            } else i += 1;
        }
        i = 0;
        while (i < g.history_replies.items.len) {
            const r = g.history_replies.items[i];
            if (r.at_ms <= now) {
                // Thread ou post: uma conversa curta, que tem começo.
                if (g.threads.get(r.channel)) |t| {
                    const msgs = try buildThreadHistory(r.channel, t, g.epoch_ms);
                    g.emit(.{ .history = .{ .channel = r.channel, .messages = msgs, .more = false } });
                    _ = g.history_replies.orderedRemove(i);
                    try g.askMembers(r.members, msgs);
                    continue;
                }
                const msgs = try buildHistory(r.channel, g.epoch_ms);
                // Os IDs antes de a lista passar para o Store.
                if (r.channel == poll_channel) g.notePollIds(msgs);
                g.emit(.{ .history = .{ .channel = r.channel, .messages = msgs, .more = msgs.len > 0 } });
                try g.askMembers(r.members, msgs);
                // Algumas reações nas mensagens recentes.
                var prng = std.Random.DefaultPrng.init(r.channel ^ 0xABCD);
                const rr = prng.random();
                var k: usize = 0;
                while (k < 24) : (k += 1) {
                    const mi = msgs.len - 1 - rr.uintLessThan(usize, @min(msgs.len, 60));
                    const emoji = reaction_pool[rr.uintLessThan(usize, reaction_pool.len)];
                    const n = 1 + rr.uintLessThan(usize, 4);
                    for (0..n) |u| g.emit(.{ .reaction = .{ .channel = r.channel, .id = msgs[mi].id, .emoji = types.Reaction.init(emoji), .user = users[1 + (u + mi) % 7].id, .add = true } });
                }
                // Reações personalizadas (uma animada) na mensagem com emoji.
                if (r.channel == poll_channel) try g.demoPollExtras();
                if (r.channel == emoji_channel) {
                    const target = msgs[msgs.len - 2].id;
                    for (0..3) |u| g.emit(.{ .reaction = .{ .channel = r.channel, .id = target, .emoji = types.Reaction.initCustom("larper", demo_emojis[0].id, false), .user = users[1 + u].id, .add = true } });
                    g.emit(.{ .reaction = .{ .channel = r.channel, .id = target, .emoji = types.Reaction.initCustom("festa", demo_emojis[3].id, true), .user = users[4].id, .add = true } });
                }
                _ = g.history_replies.orderedRemove(i);
            } else i += 1;
        }
        try g.flushMembers();
        i = 0;
        while (i < g.member_replies.items.len) {
            const r = g.member_replies.items[i];
            if (r.at_ms <= now) {
                _ = g.member_replies.orderedRemove(i);
                try g.membersChunk(r.req);
            } else i += 1;
        }
        i = 0;
        while (i < g.search_replies.items.len) {
            const r = g.search_replies.items[i];
            if (r.at_ms <= now) {
                _ = g.search_replies.orderedRemove(i);
                try g.searchChunk(r.seq);
                // A resposta pode ter coberto a que esperava, ou soltado a fila.
                try g.flushMembers();
            } else i += 1;
        }
        if (now >= g.next_flood_ms) {
            // Em rajadas de 10 ms, como chegam do gateway de verdade.
            const n = @max(1, g.flood_per_s / 100);
            const r = g.rng.random();
            for (0..n) |_| {
                const who = users[1 + r.uintLessThan(usize, users.len - 1)].id;
                const st: types.Status = @enumFromInt(r.uintLessThan(u8, 3));
                g.emit(.{ .presence_update = .{ .user = who, .status = st, .platforms = demoPlatforms(who, st) } });
            }
            g.next_flood_ms = now + 10;
        }
        if (g.status_until != 0 and now >= g.status_until) {
            g.status_until = 0;
            g.emit(.{ .conta = .status_expired });
        }
        if (now >= g.next_latency_ms) {
            g.emit(.{ .latency = 38 + g.rng.random().uintLessThan(u32, 24) });
            g.next_latency_ms = now + 20_000;
            if (g.voice != null) g.emit(.{ .voice_ping = 38 + g.rng.random().uintLessThan(u32, 24) });
        }
        if (!g.live) {
            g.next_live_ms = std.math.maxInt(i64) / 2;
            return;
        }
        // Alguém começa a digitar e, pouco depois, manda a mensagem.
        if (g.pending_typing) |t| {
            if (now >= t.at_ms) {
                const r = g.rng.random();
                // A resposta é a outra ao vivo da mesma conversa.
                const reply_to = if (r.uintLessThan(u8, 3) == 0 and g.last_live_channel == t.channel) g.last_live else 0;
                _ = try g.liveMessage(t.channel, t.user, reply_to, false);
                g.pending_typing = null;
                g.next_live_ms = now + r.intRangeLessThan(i64, 7000, 16000);
            }
        } else if (now >= g.next_live_ms and g.hot_channel != 0) {
            const r = g.rng.random();
            // De vez em quando, um amigo manda DM em outra conversa: a demonstração
            // também mostra o aviso de DM (o som de mensagem nova, o contador, a
            // cartinha do mascote).
            const ch = if (dmRecipient(g.hot_channel) == null and r.uintLessThan(u8, 4) == 0) dmId(r.uintLessThan(usize, 6)) else g.hot_channel;
            const user = if (dmRecipient(ch)) |u| u else users[1 + r.uintLessThan(usize, 7)].id;
            g.emit(.{ .typing_start = .{ .channel = ch, .user = user } });
            g.pending_typing = .{ .channel = ch, .user = user, .at_ms = now + r.intRangeLessThan(i64, 2200, 4000) };
            if (r.uintLessThan(u8, 4) == 0) {
                const who = users[1 + r.uintLessThan(usize, users.len - 1)].id;
                const st: types.Status = @enumFromInt(r.uintLessThan(u8, 3));
                g.emit(.{ .presence_update = .{ .user = who, .status = st, .platforms = demoPlatforms(who, st) } });
            }
        }
    }
};

/// O relógio da fila do op 8 (o mesmo do gateway de verdade).
pub fn monoMs() i64 {
    // Gravando um clipe, o relógio é o de mentira (core/relogio_gravacao.zig).
    if (relogio_gravacao.mono()) |ms| return ms;
    return @intCast(c.SDL_GetTicks());
}

pub fn nowMs() i64 {
    if (relogio_gravacao.parede()) |ms| return ms;
    var t: c.SDL_Time = 0;
    _ = c.SDL_GetCurrentTime(&t);
    return @divTrunc(t, 1_000_000);
}

// --- Dados de demonstração -------------------------------------------------
//
// Os textos têm versão em inglês ao lado (`*_en`), escolhida na hora em que o
// READY ou o histórico é montado. Nomes, ids, ordem e sorteios são os mesmos
// nos dois idiomas: só muda o texto.

/// O texto no idioma atual: `en` quando existir e a interface estiver em inglês.
fn pick(pt: []const u8, en: ?[]const u8) []const u8 {
    return if (i18n.en()) en orelse pt else pt;
}

pub const me_id: Id = 1000;
/// A conta da demonstração (o "rsha").
pub const me_user: Id = me_id;

/// Emojis personalizados da demonstração (a imagem sai do carregador:
/// "demo:emoji:<id>:<animado>"). `guild`: índice do servidor. Sem Nitro na conta
/// da demonstração: os do segundo servidor e os animados ficam travados.
pub const demo_emojis = [_]struct { id: Id, guild: usize, name: []const u8, animated: bool = false, available: bool = true }{
    .{ .id = 900_101, .guild = 0, .name = "larper" },
    .{ .id = 900_102, .guild = 0, .name = "pepe_ok" },
    .{ .id = 900_103, .guild = 0, .name = "ziguana" },
    .{ .id = 900_104, .guild = 0, .name = "festa", .animated = true },
    .{ .id = 900_105, .guild = 0, .name = "cafe" },
    .{ .id = 900_106, .guild = 0, .name = "gato_triste" },
    .{ .id = 900_201, .guild = 1, .name = "hypr_rice" },
    .{ .id = 900_202, .guild = 1, .name = "dance", .animated = true },
    .{ .id = 900_203, .guild = 1, .name = "antigo", .available = false },
    .{ .id = 900_301, .guild = 2, .name = "comptime" },
};

/// Figurinhas da demonstração: do primeiro servidor (uma Lottie, que só tem
/// o nome), do segundo (de fora: pede Nitro) e um pacote padrão.
pub const demo_stickers = [_]struct { id: Id, guild: usize, name: []const u8, name_en: ?[]const u8 = null, format: u8 = 1 }{
    .{ .id = 900_401, .guild = 0, .name = "bom dia", .name_en = "good morning" },
    .{ .id = 900_402, .guild = 0, .name = "festa", .name_en = "party", .format = 2 },
    .{ .id = 900_403, .guild = 0, .name = "wumpus", .format = 3 },
    .{ .id = 900_411, .guild = 1, .name = "ziguana", .format = 1 },
};
const demo_pack = [_]struct { id: Id, name: []const u8, name_en: ?[]const u8 = null, format: u8 = 1 }{
    .{ .id = 900_501, .name = "oi", .name_en = "hi" },
    .{ .id = 900_502, .name = "valeu", .name_en = "thanks", .format = 4 },
    .{ .id = 900_503, .name = "tchau", .name_en = "bye" },
};

fn demoStickerPacks() ![]stickers.Pack {
    const list = try alloc.alloc(stickers.Sticker, demo_pack.len);
    for (demo_pack, list) |p, *st| st.* = .{ .id = p.id, .name = try alloc.dupe(u8, pick(p.name, p.name_en)), .format = p.format };
    const packs = try alloc.alloc(stickers.Pack, 1);
    packs[0] = .{ .id = 900_500, .name = try alloc.dupe(u8, "Wumpus"), .stickers = list };
    return packs;
}

fn demoStickerInfo(id: Id) struct { name: []const u8, format: u8 } {
    for (demo_stickers) |st| if (st.id == id) return .{ .name = pick(st.name, st.name_en), .format = st.format };
    for (demo_pack) |p| if (p.id == id) return .{ .name = pick(p.name, p.name_en), .format = p.format };
    return .{ .name = "?", .format = 1 };
}

/// #música do primeiro servidor: mensagem de voz, spoiler, sensível e uma
/// imagem com o link vencido (QA_SUITE=midia). É o mesmo canal do árabe e do
/// hebraico (`rtl_channel`), em outras mensagens.
pub const media_channel: Id = rtl_channel;

/// A conversa com emoji, figurinha e reações personalizadas: #geral do primeiro servidor.
pub const emoji_channel: Id = 500_005;

const UserSeed = struct { id: Id, name: []const u8, role: u8, status: types.Status, activity: ?[]const u8 = null, activity_en: ?[]const u8 = null, avatar: bool = false, bot: bool = false, verified: bool = false };

const users = [_]UserSeed{
    .{ .id = 1000, .name = "rsha", .role = 0, .status = .online, .activity = "Programando em Zig", .activity_en = "Coding in Zig", .avatar = true },
    .{ .id = 1001, .name = "ana.exe", .role = 1, .status = .online, .activity = "Ouvindo Spotify", .activity_en = "Listening to Spotify", .avatar = true },
    .{ .id = 1002, .name = "brunão", .role = 2, .status = .dnd, .activity = "Jogando Hollow Knight", .activity_en = "Playing Hollow Knight", .avatar = true },
    .{ .id = 1003, .name = "kaique", .role = 3, .status = .online },
    .{ .id = 1004, .name = "lulu", .role = 4, .status = .idle, .activity = "Assistindo YouTube", .activity_en = "Watching YouTube", .avatar = true },
    .{ .id = 1005, .name = "duda", .role = 5, .status = .online, .activity = "No Hyprland 🌸", .activity_en = "On Hyprland 🌸", .avatar = true },
    .{ .id = 1006, .name = "thiaguinho", .role = 6, .status = .idle },
    .{ .id = 1007, .name = "mari", .role = 7, .status = .online, .activity = "Jogando Minecraft", .activity_en = "Playing Minecraft", .avatar = true },
    .{ .id = 1008, .name = "gustavo", .role = 2, .status = .offline },
    .{ .id = 1009, .name = "nanda", .role = 3, .status = .offline, .avatar = true },
    .{ .id = 1010, .name = "pedro", .role = 5, .status = .offline },
    .{ .id = 1011, .name = "joão vitor", .role = 1, .status = .offline },
    // Bots: um verificado (que também tem uma DM com a gente) e um comum.
    .{ .id = 1012, .name = "zigbot", .role = 4, .status = .online, .activity = "Usando /ajuda", .activity_en = "Using /help", .avatar = true, .bot = true, .verified = true },
    .{ .id = 1013, .name = "radinho", .role = 6, .status = .online, .activity = "Tocando na call", .activity_en = "Playing in the call", .bot = true },
};

/// Alguém da demonstração pelo nome de usuário (sem diferenciar maiúsculas),
/// para o pedido de amizade pelo nome (fake_conta.zig).
pub fn demoUserNamed(name: []const u8) ?struct { id: Id, bot: bool } {
    for (users) |u| if (std.ascii.eqlIgnoreCase(u.name, name)) return .{ .id = u.id, .bot = u.bot };
    return null;
}

/// Uma pessoa da demonstração num servidor: o cargo (0 fundação, 1 moderação, 2 membro).
pub const MembroDemo = struct { id: Id, nome: []const u8, rank: u8 };
pub const n_usuarios_demo = users.len;

/// A DM com o bot verificado (canal 900_011 conversa com users[12]).
pub const bot_dm: Id = 900_011;
pub const bot_user: Id = 1012;
pub const plain_bot_user: Id = 1013;
/// O autor de uma mensagem de webhook, como o gateway de verdade monta (ver
/// `authorId` em net/discord.zig).
pub const webhook_user: Id = types.webhook_id_bit | 0x77;

const GuildSeed = struct { name: []const u8, acronym: []const u8, color: u8, name_en: ?[]const u8 = null, acronym_en: ?[]const u8 = null, icon: bool = false };

/// Mudo/surdo de quem já está em call ao conectar.
/// Perfis de servidor da demonstração, no primeiro servidor: apelido e foto
/// (ana.exe), só apelido (kaique) e só foto (brunão). Os três estão na lista de
/// membros e nas calls de lá, e a ana é mencionada no #interface. Nos outros
/// servidores, as mesmas pessoas aparecem com o nome e a foto globais.
pub const demo_faces = [_]struct { user: Id, nick: ?[]const u8 = null, avatar: bool = false }{
    .{ .user = 1001, .nick = "Aninha", .avatar = true },
    .{ .user = 1003, .nick = "Kaká do Zig" },
    .{ .user = 1002, .avatar = true },
};
/// Quem está com a câmera ligada na demonstração (nas calls do canal 13 de cada servidor).
pub const demo_camera: Id = 1005;
/// Alguém que a demonstração não manda no READY: só aparece na call de um canal que não
/// podemos ver, pela conexão de voz, e o nome vem no op 8 (o QA `voz-lista`).
pub const visitante_voz: Id = 1077;
/// A foto do servidor é a "demo:av:N" de outro N: outra cor, outro desenho.
pub const demo_face_avatar: Id = 90_000;

/// O servidor grande da demonstração (Arch Linux BR): a lista de membros não traz quem
/// está offline, como num servidor grande do Discord, e as mensagens antigas também são
/// de gente offline. Quem é de lá só aparece com apelido e cor do cargo depois do op 8.
pub const large_guild = 8;
/// Os apelidos de lá, que só chegam pela resposta do op 8 (a nanda é da Moderação).
pub const large_faces = [_]struct { user: Id, nick: []const u8 }{
    .{ .user = 1009, .nick = "Nanda do Arch" },
};
/// Autora de uma mensagem antiga de cada página do servidor grande.
pub const large_old_author: Id = 1009;

const demo_vflags = [_]struct { user: Id, flags: ev.VoiceFlags }{
    .{ .user = 1001, .flags = .{ .self_mute = true } },
    // A duda está com a câmera ligada (o padrão de teste, net/fake_video.zig).
    .{ .user = 1005, .flags = .{ .self_mute = true, .self_deaf = true, .self_video = true } },
    .{ .user = 1003, .flags = .{ .mute = true, .self_stream = true } },
};

/// Servidor onde somos da Moderação (abaixo da Fundação, acima dos Membros), com
/// as permissões de moderar (e de mudar o próprio apelido e o dos outros): dá para ver o
/// que aparece para quem não é dono.
pub const mod_guild = 2;
pub const mod_perms = types.perm.kick_members | types.perm.ban_members | types.perm.moderate_members | types.perm.mute_members | types.perm.deafen_members |
    types.perm.change_nickname | types.perm.manage_nicknames;
/// Já banido do primeiro servidor quando a demonstração começa.
pub const banned_user: Id = 1010;

/// Cargos de cada servidor da demonstração (cor 0 = sem cor).
/// Ícone nos cargos (ROLE_ICONS): o nosso servidor e os de nível 2 ou 3.
fn demoRoleIcons(i: usize) bool {
    return i == 0 or i % 4 >= 2;
}

/// As cores dos cargos da demonstração: no primeiro servidor (que tem ENHANCED_ROLE_COLORS),
/// a fundação em degradê e a moderação holográfica; nos outros, uma cor só.
fn demoRoleColors(gi: usize, i: usize) cores_cargo.Cores {
    if (gi == 0 and i == 0) return .{ .primaria = demo_roles[0].color, .secundaria = 0xE8467C };
    if (gi == 0 and i == 1) return cores_cargo.holografico;
    return .{ .primaria = demo_roles[i].color };
}

const demo_roles = [_]struct { name: []const u8, name_en: []const u8, color: u32 }{
    .{ .name = "Fundação", .name_en = "Founders", .color = 0xF0B232 },
    .{ .name = "Moderação", .name_en = "Moderators", .color = 0x3BA55C },
    .{ .name = "Membros", .name_en = "Members", .color = 0 },
};

/// Amigos, pedidos e bloqueados da demonstração.
const relations = [_]struct { user: Id, kind: types.Relationship }{
    .{ .user = 1001, .kind = .friend },
    .{ .user = 1002, .kind = .friend },
    .{ .user = 1003, .kind = .friend },
    .{ .user = 1004, .kind = .friend },
    .{ .user = 1005, .kind = .friend },
    .{ .user = 1007, .kind = .friend },
    .{ .user = 1008, .kind = .friend },
    .{ .user = 1010, .kind = .friend },
    .{ .user = 1009, .kind = .incoming },
    .{ .user = 1006, .kind = .outgoing },
    .{ .user = 1011, .kind = .blocked },
};

/// Grupo da demonstração (canal 900_006): DM com três pessoas.
const group_members = [_]Id{ 1001, 1003, 1005 };
const group_id: Id = 900_006;
/// Pedido de mensagem (de quem mandou pedido de amizade) e um bot no spam.
pub const request_dm: Id = 900_012;
pub const spam_dm: Id = 900_013;

/// A DM de um pedido, como chega no READY (ou depois de aceita, `.none`).
fn requestDm(ch: Id, req: types.DmRequest) !?types.Channel {
    const u: Id = dmRecipient(ch) orelse return null;
    const seed = for (users) |x| {
        if (x.id == u) break x;
    } else return null;
    return .{ .id = ch, .guild = 0, .name = try alloc.dupe(u8, seed.name), .topic = try alloc.dupe(u8, ""), .position = 8, .recipient = u, .request = req };
}

const guilds = [_]GuildSeed{
    .{ .name = "larperCord dev", .acronym = "LC", .color = 0 },
    .{ .name = "Rice do Hyprland", .acronym = "RH", .color = 4, .name_en = "Hyprland Rice", .acronym_en = "HR", .icon = true },
    .{ .name = "Zig Brasil", .acronym = "Z", .color = 1, .name_en = "Zig Brazil", .icon = true },
    .{ .name = "os larpers", .acronym = "ol", .color = 3, .name_en = "the larpers", .acronym_en = "tl" },
    .{ .name = "CTF da madrugada", .acronym = "CTF", .color = 6, .name_en = "Late-night CTF", .icon = true },
    .{ .name = "Faculdade 2026", .acronym = "F26", .color = 2, .name_en = "College 2026", .acronym_en = "C26" },
    .{ .name = "Minecraft SMP", .acronym = "MC", .color = 7, .icon = true },
    .{ .name = "Lo-fi & café", .acronym = "☕", .color = 5, .name_en = "Lo-fi & coffee" },
    .{ .name = "Arch Linux BR", .acronym = "A", .color = 4 },
    .{ .name = "Memes", .acronym = "😂", .color = 1 },
};

const ChannelSeed = struct { name: []const u8, kind: types.ChannelKind = .text, topic: []const u8 = "", name_en: ?[]const u8 = null, topic_en: ?[]const u8 = null };

/// O que a demonstração recebeu das threads (o QA confere o que iria ao Discord).
pub const sent_threads = struct {
    const A = sys.Atomic(u64);
    pub var edits: A = .init(0);
    pub var edit_len: A = .init(0);
    /// Corpo do último PATCH /channels/{thread}.
    pub var edit_body: [512]u8 = undefined;
    pub var private_fetches: A = .init(0);
    /// O último pedido de privadas usou o caminho de quem gerencia threads.
    pub var private_manage: A = .init(0);
};

/// O que o gateway falso sabe de uma thread para montar a conversa dela.
const DemoThread = struct {
    count: u32,
    /// Quantas pessoas estão nela (0 = a lista de membros cai na do pai).
    members: u8,
    /// A primeira mensagem: a que abriu a thread, ou o texto do post.
    first_author: Id = 0,
    first_text: []const u8 = "",
};

/// Fórum e canal de mídia entram na categoria "geral", depois do #música, com
/// IDs novos fora da faixa do `channel_tree`: nenhum canal antigo muda de ID.
pub fn forumId(guild_index: usize) Id {
    return channelId(guild_index, 30);
}
pub fn mediaId(guild_index: usize) Id {
    return channelId(guild_index, 31);
}
/// Threads e fóruns ficam em servidores próprios ("Faculdade 2026" e "Lo-fi &
/// café"): os dois primeiros seguem iguais, sem linhas a mais na lista.
pub const thread_guild = 5;
/// Aqui só vale o @everyone: as threads herdam a falta de permissão.
pub const locked_guild = 7;
/// "Minecraft SMP": estamos de castigo. "CTF da madrugada": quarentena do AutoMod.
/// (Em "os larpers" ficam as enquetes, onde é preciso poder escrever.)
pub const timeout_guild = 6;
pub const quarantine_guild = 4;

/// Modo lento da demonstração (s): o #memes do "Rice do Hyprland" (vale para
/// nós) e o #bugs do nosso servidor (somos donos: liberado).
pub fn demoSlowmode(ch: Id) u32 {
    if (ch == channelId(1, 5)) return 5;
    if (ch == channelId(0, 11)) return 30;
    return 0;
}

fn isDemoForum(ch: Id) bool {
    return ch == forumId(thread_guild) or ch == mediaId(thread_guild) or ch == mediaId(locked_guild);
}

fn guildOfChannel(ch: Id) Id {
    return guildId(@intCast((ch - guildId(0)) / 1000));
}

/// O app pediu os membros de uma página: só vale com o servidor da própria conversa
/// (em DM e grupo, nunca). Threads (IDs de mensagem) não dá para conferir aqui.
fn noteMembersAsk(channel: Id, members: Id) void {
    if (members == 0) return;
    _ = sent.member_fetches.fetchAdd(1, .monotonic);
    const dm = channel >= 900_000 and channel < 1_000_000;
    const in_guilds = channel >= guildId(0) and channel < guildId(guilds.len);
    if (dm or (in_guilds and guildOfChannel(channel) != members)) _ = sent.member_wrong.fetchAdd(1, .monotonic);
}

const demo_tags = [_]struct { name: []const u8, en: []const u8, emoji: []const u8 = "" }{
    .{ .name = "Dúvida", .en = "Question", .emoji = "❓" },
    .{ .name = "Tema", .en = "Theme", .emoji = "🎨" },
    .{ .name = "Bug", .en = "Bug", .emoji = "🐛" },
    .{ .name = "Resolvido", .en = "Solved", .emoji = "✅" },
};

fn demoTags(forum: Id) [demo_tags.len]Id {
    var out: [demo_tags.len]Id = undefined;
    for (&out, 0..) |*t, i| t.* = forum * 10 + i;
    return out;
}

fn demoForumTags(forum: Id) ![]const types.ForumTag {
    const list = try alloc.alloc(types.ForumTag, demo_tags.len);
    const ids = demoTags(forum);
    for (demo_tags, 0..) |t, i| list[i] = .{ .id = ids[i], .name = try alloc.dupe(u8, pick(t.name, t.en)), .emoji = try alloc.dupe(u8, t.emoji) };
    return list;
}

const demo_posts = [_]struct { title: []const u8, title_en: []const u8, body: []const u8, body_en: []const u8 }{
    .{ .title = "Como trocar a fonte só das mensagens?", .title_en = "How do I change the font only for messages?", .body = "Queria usar uma fonte monoespaçada na conversa e deixar o resto como está. Dá para fazer pelo tema?", .body_en = "I'd like a monospaced font in the chat and leave the rest alone. Can a theme do that?" },
    .{ .title = "Tema escuro com fundo de estrelas", .title_en = "Dark theme with a starry background", .body = "Fiz um tema com o starfield e cores frias. Segue o arquivo, aceito sugestões de contraste.", .body_en = "Made a theme with the starfield and cold colors. File attached, contrast suggestions welcome." },
    .{ .title = "A barra lateral some ao redimensionar", .title_en = "The sidebar disappears when resizing", .body = "Em janelas muito estreitas a lista de canais desaparece e não volta. Alguém mais vê isso?", .body_en = "In very narrow windows the channel list vanishes and doesn't come back. Anyone else?" },
    .{ .title = "Plugin de lembretes em Lua", .title_en = "Reminder plugin in Lua", .body = "Escrevi um /lembrar que manda uma mensagem depois de um tempo. Está no meu repositório.", .body_en = "Wrote a /remind that sends a message after a while. It's in my repo." },
    .{ .title = "Qual o menor uso de memória que vocês já viram?", .title_en = "What's the lowest memory usage you've seen?", .body = "Aqui fica em 41 MB parado. Curioso para saber o de vocês, com qual driver e quantos servidores.", .body_en = "Mine idles at 41 MB. Curious about yours, with which driver and how many servers." },
    .{ .title = "Atalho para responder à última mensagem", .title_en = "Shortcut to reply to the last message", .body = "Existe? Procurei nas configurações e só achei o de editar.", .body_en = "Is there one? I looked in the settings and only found the edit one." },
    .{ .title = "Guia: montando um tema do zero", .title_en = "Guide: building a theme from scratch", .body = "Passo a passo do layout em KDL até as cores, com os erros mais comuns no caminho.", .body_en = "Step by step from the KDL layout to the colors, with the usual mistakes along the way." },
    .{ .title = "Voz cortando no Wayland", .title_en = "Voice cutting out on Wayland", .body = "O microfone corta a cada poucos segundos no Hyprland. No X11 não acontece.", .body_en = "The mic cuts out every few seconds on Hyprland. It doesn't happen on X11." },
};

/// O que a pessoa da demonstração mandou nos servidores (a busca "Mensagens em todos os
/// servidores"): português e inglês.
const falas_pessoa = [_][2][]const u8{
    .{ "alguém mais usa o tema terminal de noite? fica muito aconchegante", "anyone else using the terminal theme at night? it's so cozy" },
    .{ "subi o conserto da barra lateral, alguém testa no Wayland?", "pushed the sidebar fix, can someone test it on Wayland?" },
    .{ "a mesa de som nova é perigosa, já toquei o vine boom umas 40 vezes", "the new soundboard is dangerous, I already played the vine boom like 40 times" },
    .{ "quem marcou reunião às 8 da manhã de um sábado", "ok who scheduled a meeting at 8am on a saturday" },
    .{ "o zig 0.17 quebrou meu build de novo kkkk", "zig 0.17 broke my build again lol" },
    .{ "vou transmitir a luta do chefe hoje lá pelas 21h", "I'll stream the boss fight tonight around 9" },
    .{ "olhei o seu PR, só dois comentários pequenos", "reviewed your PR, just two small comments" },
    .{ "a call da madrugada tá aberta se alguém quiser colar", "the late-night call is open if anyone wants to hang out" },
    .{ "achei um erro de digitação no canal de regras, já arrumo", "found a typo in the rules channel, fixing it" },
    .{ "meu gato andou no teclado e mandou aquilo ali em cima", "my cat walked over the keyboard and sent that one above" },
    .{ "alguém tem o link do construtor de temas?", "does anyone have the link to the theme builder?" },
    .{ "terminei o mascote novo, amanhã eu mostro", "finished the new mascot, I'll show it tomorrow" },
    .{ "bom dia pessoal, café primeiro e depois eu respondo", "morning everyone, coffee first and then I'll reply" },
};

const channel_tree = [_]ChannelSeed{
    .{ .name = "informações", .kind = .category, .name_en = "info" },
    .{ .name = "regras", .topic = "leia antes de postar", .name_en = "rules", .topic_en = "read before posting" },
    .{ .name = "anúncios", .topic = "novidades do servidor", .name_en = "announcements", .topic_en = "server news" },
    .{ .name = "geral", .kind = .category, .name_en = "general" },
    .{ .name = "geral", .topic = "papo livre, sem spam 🙏", .name_en = "general", .topic_en = "free talk, no spam 🙏" },
    .{ .name = "memes", .topic = "só o suprassumo", .topic_en = "only the finest" },
    .{ .name = "setups", .topic = "mostra o rice", .topic_en = "show off your rice" },
    .{ .name = "música", .topic = "o que vocês estão ouvindo?", .name_en = "music", .topic_en = "what are you all listening to?" },
    .{ .name = "projetos", .kind = .category, .name_en = "projects" },
    .{ .name = "zig", .topic = "allocators, comptime e sofrimento", .topic_en = "allocators, comptime and suffering" },
    .{ .name = "interface", .topic = "design do larperCord", .topic_en = "larperCord's design" },
    .{ .name = "bugs", .topic = "reporte com print", .topic_en = "report with a screenshot" },
    .{ .name = "voz", .kind = .category, .name_en = "voice" },
    .{ .name = "Call da madrugada", .kind = .voice, .name_en = "Late-night call" },
    .{ .name = "Jogando", .kind = .voice, .name_en = "Gaming" },
    .{ .name = "AFK", .kind = .voice },
};

const reaction_pool = [_][]const u8{ "😂", "👍", "❤️", "🔥", "💀", "😭", "🎉", "👀" };

/// Conversas que o QA inventa (QA_SUITE=social): o Discord não mandou
/// CHANNEL_CREATE, só a mensagem, e a interface pede o canal. `user` 0 = não há.
/// Com `group`, um grupo dela com `group_with`, chamado `qa_group_name`.
pub const qa_dm = struct {
    const A = sys.Atomic(u64);
    pub var channel: A = .init(0);
    pub var user: A = .init(0);
    pub var group: A = .init(0);
    pub var group_with: A = .init(0);
};
pub const qa_group_name = "planos de sábado";

/// O que GET /channels/{id} responderia: uma DM da demonstração (a que foi
/// fechada e voltou) ou a que o QA inventou.
fn fetchedDm(id: Id) !?types.Channel {
    if (id == qa_dm.channel.load(.acquire) and qa_dm.user.load(.acquire) != 0) {
        const u = qa_dm.user.load(.acquire);
        if (qa_dm.group.load(.acquire) != 0) {
            const others = [_]Id{ u, qa_dm.group_with.load(.acquire) };
            return .{ .id = id, .guild = 0, .name = try alloc.dupe(u8, qa_group_name), .topic = try alloc.dupe(u8, ""), .recipient = u, .recipients = try alloc.dupe(Id, &others), .group = true, .owner = u };
        }
        const seed = for (users) |x| {
            if (x.id == u) break x;
        } else return null;
        return .{ .id = id, .guild = 0, .name = try alloc.dupe(u8, seed.name), .topic = try alloc.dupe(u8, ""), .recipient = u };
    }
    const u = dmRecipient(id) orelse return null;
    if (id == request_dm or id == spam_dm) return null;
    const seed = for (users) |x| {
        if (x.id == u) break x;
    } else return null;
    return .{ .id = id, .guild = 0, .name = try alloc.dupe(u8, seed.name), .topic = try alloc.dupe(u8, ""), .recipient = u };
}

/// DMs: canal 900_000 + i conversa com users[i + 1].
pub fn dmId(i: usize) Id {
    return 900_000 + @as(Id, i);
}

pub fn dmRecipient(ch: Id) ?Id {
    if (ch == request_dm) return 1009;
    if (ch == spam_dm) return plain_bot_user;
    if (ch < 900_000 or ch >= 900_000 + 6) return null;
    return users[@intCast(ch - 900_000 + 1)].id;
}

/// O valor de um parâmetro da consulta, decodificado (só o que o QA precisa).
fn searchParam(params: []const u8, name: []const u8, out: []u8) []const u8 {
    var it = std.mem.splitScalar(u8, params, '&');
    while (it.next()) |pair| {
        if (!std.mem.startsWith(u8, pair, name) or pair.len <= name.len or pair[name.len] != '=') continue;
        const raw = pair[name.len + 1 ..];
        var n: usize = 0;
        var i: usize = 0;
        while (i < raw.len and n < out.len) : (n += 1) {
            if (raw[i] == '%' and i + 2 < raw.len) {
                out[n] = std.fmt.parseInt(u8, raw[i + 1 .. i + 3], 16) catch '?';
                i += 3;
            } else {
                out[n] = raw[i];
                i += 1;
            }
        }
        return out[0..n];
    }
    return "";
}

/// O servidor com regras e boas-vindas ("Arch Linux BR"). Não é o "Minecraft SMP"
/// (`timeout_guild`): lá estamos de castigo, e quem acabou de entrar não está.
pub const entrada_guild = 8;

/// O servidor com a tela de boas-vindas ("Lo-fi & café"): o convite "boasvindas" entra nele.
pub const boas_vindas_guild = 7;

/// A tela de boas-vindas dele como o GET /guilds/{id}/welcome-screen devolve a quem entra
/// (sem `enabled`), com quatro canais do servidor e um que a conta não vê.
pub fn telaBoasVindas(buf: []u8) []const u8 {
    const gi = boas_vindas_guild;
    return std.fmt.bufPrint(buf,
        \\{{"description":"{s}","welcome_channels":[
        \\{{"channel_id":"{d}","description":"{s}","emoji_id":null,"emoji_name":"📜"}},
        \\{{"channel_id":"{d}","description":"{s}","emoji_id":null,"emoji_name":"☕"}},
        \\{{"channel_id":"{d}","description":"{s}","emoji_id":null,"emoji_name":"🎧"}},
        \\{{"channel_id":"{d}","description":"{s}","emoji_id":null,"emoji_name":"2️⃣"}},
        \\{{"channel_id":"999","description":"{s}","emoji_id":null,"emoji_name":"🔒"}}]}}
    , .{
        pick("Um canto calmo para estudar, trabalhar e trocar playlists. Puxa uma cadeira!", "A quiet corner to study, work and swap playlists. Pull up a chair!"),
        channelId(gi, 1),
        pick("Leia antes de mandar a primeira mensagem", "Read this before your first message"),
        channelId(gi, 4),
        pick("Diga oi e conte o que está ouvindo", "Say hi and tell us what you're listening to"),
        channelId(gi, 7),
        pick("Playlists, discos e achados da semana", "Playlists, records and this week's finds"),
        channelId(gi, 6),
        pick("Mostre a sua mesa de trabalho", "Show off your desk"),
        pick("Só para a moderação", "Moderators only"),
    }) catch "{}";
}

fn keepEntrada(body: []const u8) void {
    const n = @min(body.len, sent.entrada_body.len);
    @memcpy(sent.entrada_body[0..n], body[0..n]);
    sent.entrada_len.store(n, .release);
}

/// O menu de denúncia da demonstração (o formato do GET /reporting/menu/message).
const demo_report_pt =
    \\{"name":"message","variant":"demo","version":"1.0","language":"pt-BR","root_node_id":1,"success_node_id":9,"fail_node_id":8,"nodes":{
    \\"1":{"id":1,"key":"START","header":"Por que você está denunciando esta mensagem?","subheader":"Escolha o que mais se parece.","info":null,"button":null,"elements":[{"name":"message_preview","type":"message_preview","data":null,"should_submit_data":false}],"report_type":null,"children":[["Spam",2],["Assédio ou ameaça",3]],"is_multi_select_required":false,"is_auto_submit":false},
    \\"2":{"id":2,"key":"SPAM","header":"Spam","subheader":"Propaganda não pedida, golpes e links falsos.","info":null,"button":{"type":"submit","target":null},"elements":[{"name":"breadcrumbs","type":"breadcrumbs","data":null,"should_submit_data":false}],"report_type":"spam","children":[],"is_multi_select_required":false,"is_auto_submit":false},
    \\"3":{"id":3,"key":"HARASS","header":"O que aconteceu?","subheader":null,"info":"Se alguém corre perigo agora, procure a emergência local.","button":{"type":"submit","target":null},"elements":[{"name":"breadcrumbs","type":"breadcrumbs","data":null,"should_submit_data":false},{"name":"harass","type":"checkbox","data":[["insult","Insultos",null],["threat","Ameaças","Contra mim ou outra pessoa"]],"should_submit_data":true},{"name":"details","type":"free_text","data":{"title":"Mais detalhes (opcional)","rows":3,"character_limit":200,"placeholder":""},"should_submit_data":true}],"report_type":"harassment","children":[],"is_multi_select_required":true,"is_auto_submit":false},
    \\"8":{"id":8,"key":"FAIL","header":"Não deu para enviar","button":{"type":"done","target":null},"elements":[],"children":[]},
    \\"9":{"id":9,"key":"SUCCESS","header":"Obrigado por denunciar","subheader":"A equipe de segurança vai analisar.","button":{"type":"done","target":null},"elements":[{"name":"success","type":"success","data":null,"should_submit_data":false},{"name":"more","type":"external_link","data":{"url":"https://discord.com/safety","link_text":"Central de segurança"},"should_submit_data":false}],"children":[]}}}
;
const demo_report_en =
    \\{"name":"message","variant":"demo","version":"1.0","language":"en","root_node_id":1,"success_node_id":9,"fail_node_id":8,"nodes":{
    \\"1":{"id":1,"key":"START","header":"Why are you reporting this message?","subheader":"Pick the closest one.","info":null,"button":null,"elements":[{"name":"message_preview","type":"message_preview","data":null,"should_submit_data":false}],"report_type":null,"children":[["Spam",2],["Harassment or threats",3]],"is_multi_select_required":false,"is_auto_submit":false},
    \\"2":{"id":2,"key":"SPAM","header":"Spam","subheader":"Unsolicited ads, scams and fake links.","info":null,"button":{"type":"submit","target":null},"elements":[{"name":"breadcrumbs","type":"breadcrumbs","data":null,"should_submit_data":false}],"report_type":"spam","children":[],"is_multi_select_required":false,"is_auto_submit":false},
    \\"3":{"id":3,"key":"HARASS","header":"What happened?","subheader":null,"info":"If someone is in danger right now, contact local emergency services.","button":{"type":"submit","target":null},"elements":[{"name":"breadcrumbs","type":"breadcrumbs","data":null,"should_submit_data":false},{"name":"harass","type":"checkbox","data":[["insult","Insults",null],["threat","Threats","Against me or someone else"]],"should_submit_data":true},{"name":"details","type":"free_text","data":{"title":"More details (optional)","rows":3,"character_limit":200,"placeholder":""},"should_submit_data":true}],"report_type":"harassment","children":[],"is_multi_select_required":true,"is_auto_submit":false},
    \\"8":{"id":8,"key":"FAIL","header":"Couldn't send it","button":{"type":"done","target":null},"elements":[],"children":[]},
    \\"9":{"id":9,"key":"SUCCESS","header":"Thanks for reporting","subheader":"The safety team will review it.","button":{"type":"done","target":null},"elements":[{"name":"success","type":"success","data":null,"should_submit_data":false},{"name":"more","type":"external_link","data":{"url":"https://discord.com/safety","link_text":"Safety Center"},"should_submit_data":false}],"children":[]}}}
;

const demo_form_pt =
    \\{"version":"2026-10-01T12:00:00.000000+00:00","description":"Comunidade de Arch Linux. Leia com calma antes de falar.",
    \\ "form_fields":[
    \\  {"field_type":"TERMS","label":"Leia e concorde com as regras","values":["Respeite todo mundo.","Sem spam e sem propaganda.","Procure na wiki antes de perguntar."],"required":true,"description":null,"automations":null},
    \\  {"field_type":"TEXT_INPUT","label":"Como quer ser chamado?","required":true,"placeholder":"Tux","description":null,"automations":null},
    \\  {"field_type":"PARAGRAPH","label":"Como conheceu o servidor?","required":false,"placeholder":null,"description":"Opcional.","automations":null},
    \\  {"field_type":"MULTIPLE_CHOICE","label":"Há quanto tempo usa Arch?","choices":["Instalei agora","Uns anos","Desde antes do systemd"],"required":true,"description":null,"automations":null}
    \\ ]}
;
const demo_form_en =
    \\{"version":"2026-10-01T12:00:00.000000+00:00","description":"An Arch Linux community. Take your time reading before you talk.",
    \\ "form_fields":[
    \\  {"field_type":"TERMS","label":"Read and agree to the rules","values":["Respect everyone.","No spam and no ads.","Search the wiki before asking."],"required":true,"description":null,"automations":null},
    \\  {"field_type":"TEXT_INPUT","label":"What should we call you?","required":true,"placeholder":"Tux","description":null,"automations":null},
    \\  {"field_type":"PARAGRAPH","label":"How did you find the server?","required":false,"placeholder":null,"description":"Optional.","automations":null},
    \\  {"field_type":"MULTIPLE_CHOICE","label":"How long have you used Arch?","choices":["Just installed it","A few years","Since before systemd"],"required":true,"description":null,"automations":null}
    \\ ]}
;
const demo_onboarding_pt =
    \\{"guild_id":"508000","enabled":true,"mode":0,"below_requirements":false,"default_channel_ids":[],"responses":[],
    \\ "prompts":[
    \\  {"id":"9100","type":0,"title":"Onde você usa o Arch?","single_select":true,"required":true,"in_onboarding":true,
    \\   "options":[{"id":"9101","title":"No desktop","description":"O computador do dia a dia","emoji":{"id":null,"name":"💻"},"role_ids":[],"channel_ids":[]},
    \\              {"id":"9102","title":"No servidor","description":"Máquinas sem tela","emoji":{"id":null,"name":"🗄"},"role_ids":[],"channel_ids":[]},
    \\              {"id":"9103","title":"Só olhando","description":null,"emoji":null,"role_ids":[],"channel_ids":[]}]},
    \\  {"id":"9200","type":0,"title":"O que mais te interessa?","single_select":false,"required":false,"in_onboarding":true,
    \\   "options":[{"id":"9201","title":"AUR","description":null,"emoji":null,"role_ids":[],"channel_ids":[]},
    \\              {"id":"9202","title":"Eventos","description":"Avisos dos encontros de sábado","emoji":null,"role_ids":[],"channel_ids":[]}]}
    \\ ]}
;
const demo_onboarding_en =
    \\{"guild_id":"508000","enabled":true,"mode":0,"below_requirements":false,"default_channel_ids":[],"responses":[],
    \\ "prompts":[
    \\  {"id":"9100","type":0,"title":"Where do you use Arch?","single_select":true,"required":true,"in_onboarding":true,
    \\   "options":[{"id":"9101","title":"On the desktop","description":"The everyday computer","emoji":{"id":null,"name":"💻"},"role_ids":[],"channel_ids":[]},
    \\              {"id":"9102","title":"On a server","description":"Headless machines","emoji":{"id":null,"name":"🗄"},"role_ids":[],"channel_ids":[]},
    \\              {"id":"9103","title":"Just looking","description":null,"emoji":null,"role_ids":[],"channel_ids":[]}]},
    \\  {"id":"9200","type":0,"title":"What are you into?","single_select":false,"required":false,"in_onboarding":true,
    \\   "options":[{"id":"9201","title":"AUR","description":null,"emoji":null,"role_ids":[],"channel_ids":[]},
    \\              {"id":"9202","title":"Events","description":"Saturday meetup announcements","emoji":null,"role_ids":[],"channel_ids":[]}]}
    \\ ]}
;

pub fn guildId(i: usize) Id {
    return 500_000 + @as(Id, i) * 1000;
}

pub fn channelId(guild_index: usize, i: usize) Id {
    return guildId(guild_index) + 1 + @as(Id, i);
}

/// No segundo servidor (e no das threads sem permissão), o #bugs só a
/// moderação vê e no AFK ninguém entra.
fn demoOverwrites(gi: usize, ci: usize) ![]const types.Overwrite {
    if (gi != 1 and gi != locked_guild) return &.{};
    // #anúncios do "Rice do Hyprland": só lê.
    if (gi == 1 and ci == 2) return demoDeny(gi, types.perm.send_messages);
    const deny: u64 = switch (ci) {
        11 => types.perm.view_channel,
        15 => types.perm.connect,
        else => return &.{},
    };
    return demoDeny(gi, deny);
}

fn demoDeny(gi: usize, deny: u64) ![]const types.Overwrite {
    const o = try alloc.alloc(types.Overwrite, 1);
    o[0] = .{ .id = guildId(gi), .deny = deny };
    return o;
}

/// Pastas da demonstração: soltos, "Programação" e "Jogos".
fn demoFolders() ![]types.GuildFolder {
    const spec = [_]struct { id: u64, name: []const u8, name_en: []const u8, color: u32, guilds: []const usize }{
        .{ .id = 0, .name = "", .name_en = "", .color = 0, .guilds = &.{0} },
        .{ .id = 0, .name = "", .name_en = "", .color = 0, .guilds = &.{1} },
        .{ .id = 77, .name = "Programação", .name_en = "Programming", .color = 0x3BA55C, .guilds = &.{ 2, 8, 4 } },
        .{ .id = 0, .name = "", .name_en = "", .color = 0, .guilds = &.{5} },
        .{ .id = 78, .name = "Jogos", .name_en = "Games", .color = 0xF0B232, .guilds = &.{ 6, 3 } },
        .{ .id = 0, .name = "", .name_en = "", .color = 0, .guilds = &.{7} },
        .{ .id = 0, .name = "", .name_en = "", .color = 0, .guilds = &.{9} },
    };
    const out = try alloc.alloc(types.GuildFolder, spec.len);
    for (spec, 0..) |f, i| {
        const ids = try alloc.alloc(Id, f.guilds.len);
        for (f.guilds, 0..) |gi, k| ids[k] = guildId(gi);
        out[i] = .{ .id = f.id, .name = try alloc.dupe(u8, pick(f.name, f.name_en)), .color = f.color, .guilds = ids };
    }
    return out;
}

/// De onde cada pessoa da demonstração está conectada (os ícones ao lado do status):
/// computador, computador e celular, só o celular, o navegador ou o console.
fn demoPlatforms(id: Id, status: types.Status) u8 {
    const pl = @import("../core/plataformas.zig");
    if (status == .offline) return 0;
    return switch (id % 5) {
        0 => pl.bit(.desktop),
        1 => pl.bit(.desktop) | pl.bit(.mobile),
        2 => pl.bit(.mobile),
        3 => pl.bit(.web),
        else => if (id % 2 == 0) pl.bit(.embedded) else pl.bit(.desktop),
    };
}

fn buildReady() !ev.Ready {
    const us = try alloc.alloc(types.User, users.len + 1);
    for (users, 0..) |u, i| us[i] = .{
        .id = u.id,
        .name = try alloc.dupe(u8, u.name),
        .role = u.role,
        .status = u.status,
        .activity = if (u.activity) |a| try alloc.dupe(u8, pick(a, u.activity_en)) else null,
        .avatar = if (u.avatar) try std.fmt.allocPrint(alloc, "demo:av:{d}", .{u.id}) else null,
        .bot = u.bot,
        .verified_bot = u.verified,
        .platforms = demoPlatforms(u.id, u.status),
        // Decoração, plaquinha, estilo do nome e tag do servidor (net/fake_enfeites.zig).
        .decoration = fake_enfeites.decoracao(u.id, me_id),
        .enfeites = fake_enfeites.deUsuario(u.id, me_id, guildId(0)),
    };
    us[users.len] = .{ .id = webhook_user, .name = try alloc.dupe(u8, "Deploy"), .role = 3, .avatar = try alloc.dupe(u8, "demo:icon:5"), .bot = true, .webhook = true };
    const gs = try alloc.alloc(types.Guild, guilds.len);
    for (guilds, 0..) |g, i| gs[i] = .{
        .id = guildId(i),
        .name = try alloc.dupe(u8, pick(g.name, g.name_en)),
        .acronym = try alloc.dupe(u8, pick(g.acronym, g.acronym_en)),
        .color = g.color,
        .icon = if (g.icon) try std.fmt.allocPrint(alloc, "demo:icon:{d}", .{i}) else null,
        // O segundo servidor mostra o banner (o primeiro, o cabeçalho sem imagem).
        .banner = if (i == 1) try alloc.dupe(u8, "demo:2") else null,
        .can_banner = i < 2,
        .onboarding = i == entrada_guild,
        .boas_vindas = i == boas_vindas_guild,
        .cores_cargo = i == 0,
        // O primeiro servidor é nosso (dá para mexer em cargos e mensagens).
        .owner = if (i == 0) me_id else 1001,
        // O cartão do servidor na barra: impulsos e membros (a lista de membros aberta
        // sabe melhor).
        .boost_tier = @intCast(i % 4),
        .boosts = ([_]u16{ 0, 3, 9, 21 })[i % 4],
        .role_icons = demoRoleIcons(i),
        .member_count = 12 + @as(u32, @intCast(i)) * 157,
    };
    const chs = try alloc.alloc(types.Channel, guilds.len * channel_tree.len + 8 + 3 + 2);
    var n: usize = 0;
    for (0..guilds.len) |gi| {
        var parent: ?Id = null;
        for (channel_tree, 0..) |ch, ci| {
            const id = channelId(gi, ci);
            if (ch.kind == .category) parent = id;
            chs[n] = .{
                .id = id,
                .guild = guildId(gi),
                .parent = if (ch.kind == .category) null else parent,
                .kind = ch.kind,
                .name = try alloc.dupe(u8, pick(ch.name, ch.name_en)),
                .topic = try alloc.dupe(u8, pick(ch.topic, ch.topic_en)),
                .position = @intCast(ci),
                .overwrites = try demoOverwrites(gi, ci),
                .rate_limit_per_user = demoSlowmode(id),
            };
            n += 1;
            // Depois do #música: um fórum e um canal de mídia.
            if (ci == 7 and (gi == thread_guild or gi == locked_guild)) for ([_]Id{ forumId(gi), mediaId(gi) }) |fid| {
                // No servidor sem permissões, só o canal de mídia.
                if (gi == locked_guild and fid == forumId(gi)) continue;
                const media = fid == mediaId(gi);
                chs[n] = .{
                    .id = fid,
                    .guild = guildId(gi),
                    .parent = parent,
                    .kind = .forum,
                    .media = media,
                    .name = try alloc.dupe(u8, if (media) pick("capturas", "screenshots") else pick("ajuda", "help")),
                    .topic = try alloc.dupe(u8, if (media) pick("mostre o seu tema", "show off your theme") else pick("um post por dúvida, com o que você já tentou", "one post per question, with what you've tried")),
                    .position = @intCast(ci),
                    .tags = try demoForumTags(fid),
                    // No canal de mídia de lá ninguém posta.
                    .overwrites = if (gi == locked_guild) try demoDeny(gi, types.perm.send_messages) else &.{},
                };
                n += 1;
            };
        }
    }
    for (0..6) |i| {
        chs[n] = .{
            .id = dmId(i),
            .guild = 0,
            .name = try alloc.dupe(u8, users[i + 1].name),
            .topic = try alloc.dupe(u8, ""),
            .position = @intCast(i),
            .recipient = users[i + 1].id,
        };
        n += 1;
        // O grupo entra em terceiro na lista de DMs.
        if (i == 1) {
            chs[n] = .{
                .id = group_id,
                .guild = 0,
                .name = try alloc.dupe(u8, pick("rolê de sexta", "friday hangout")),
                .topic = try alloc.dupe(u8, ""),
                .position = 2,
                .recipient = group_members[0],
                .recipients = try alloc.dupe(Id, &group_members),
                .group = true,
                .owner = me_id,
            };
            n += 1;
        }
    }
    chs[n] = (try requestDm(request_dm, .pending)).?;
    chs[n + 1] = (try requestDm(spam_dm, .spam)).?;
    n += 2;
    chs[n] = .{
        .id = bot_dm,
        .guild = 0,
        .name = try alloc.dupe(u8, "zigbot"),
        .topic = try alloc.dupe(u8, ""),
        .position = 7,
        .recipient = bot_user,
    };
    n += 1;
    const voice = try alloc.alloc([2]Id, 4 * guilds.len);
    var vn: usize = 0;
    for (0..guilds.len) |gi| {
        const call = channelId(gi, 13);
        for ([_]Id{ 1001, 1005, 1003 }) |u| {
            voice[vn] = .{ call, u };
            vn += 1;
        }
        voice[vn] = .{ channelId(gi, 14), 1002 };
        vn += 1;
    }
    return .{ .me = me_id, .users = us, .guilds = gs, .channels = chs, .voice = voice, .username = try alloc.dupe(u8, "rsha") };
}

/// Quantas não lidas cada canal tem ao abrir a demonstração (0 = nenhuma).
fn demoUnread(channel: Id) usize {
    return switch (channel) {
        channelId(0, 2) => 2,
        channelId(0, 4) => 3,
        channelId(0, 5) => 4,
        channelId(0, 9) => 2,
        // Mais do que cabe na tela: abre na primeira não lida.
        channelId(0, 10) => 60,
        channelId(1, 4) => 5,
        channelId(3, 4) => 6,
        channelId(5, 4) => 40,
        channelId(9, 4) => 2,
        dmId(1) => 2,
        dmId(3) => 1,
        group_id => 3,
        else => 0,
    };
}

/// `read_state` da demonstração: o mesmo formato do READY de verdade. O
/// histórico é sempre o mesmo dentro da sessão, então dá para apontar para uma
/// mensagem dele e contar as menções de verdade.
fn demoReadStates(epoch_ms: i64) ![]types.ReadEntry {
    const list = [_]Id{ channelId(0, 2), channelId(0, 4), channelId(0, 5), channelId(0, 9), channelId(0, 10), channelId(1, 4), channelId(3, 4), channelId(5, 4), channelId(9, 4), dmId(1), dmId(3), group_id };
    const out = try alloc.alloc(types.ReadEntry, list.len);
    for (list, 0..) |ch, i| {
        const msgs = try buildHistory(ch, epoch_ms);
        defer freeMessages(msgs);
        const k = demoUnread(ch);
        var mentions: u16 = 0;
        for (msgs[msgs.len - k..]) |m| {
            const dm = ch >= 900_000;
            if (dm or std.mem.indexOf(u8, m.content, "<@1000>") != null or std.mem.indexOf(u8, m.content, "@everyone") != null) mentions += 1;
        }
        out[i] = .{ .channel = ch, .last_read = msgs[msgs.len - k - 1].id, .mentions = mentions, .last_message = msgs[msgs.len - 1].id };
    }
    return out;
}

/// Cartão de convite da demonstração (sem conta, sem entrar em nada).
fn demoInvite(code: []const u8) !types.Invite {
    if (std.mem.startsWith(u8, code, "qa")) return .{ .state = .ok, .guild = 777_100, .name = try alloc.dupe(u8, "Servidor de teste"), .members = 321, .online = 45 };
    if (std.mem.eql(u8, code, "larper")) return .{ .state = .ok, .guild = guildId(0), .name = try alloc.dupe(u8, pick(guilds[0].name, guilds[0].name_en)), .members = 12, .online = 7 };
    // Um servidor que a conta ainda não tem (a entrada cai no `boas_vindas_guild`).
    if (std.mem.eql(u8, code, "boasvindas")) return .{ .state = .ok, .guild = 777_200, .name = try alloc.dupe(u8, pick(guilds[boas_vindas_guild].name, guilds[boas_vindas_guild].name_en)), .members = 1111, .online = 87 };
    if (std.mem.eql(u8, code, "zigbr")) return .{ .state = .ok, .guild = 777_000, .name = try alloc.dupe(u8, "Zig Brasil (oficial)"), .icon = try alloc.dupe(u8, "demo:icon:2"), .banner = try alloc.dupe(u8, "demo:2"), .members = 4312, .online = 389 };
    return .{ .state = .invalid };
}

fn freeOne(m: types.Message) void {
    alloc.free(m.content);
    types.freeUso(alloc, m.uso);
    if (m.mention_roles.len > 0) alloc.free(m.mention_roles);
    types.freeAttachments(alloc, m.attachments);
    types.freeEmbeds(alloc, m.embeds);
}

/// Copia a fatia `lo..hi` e libera o resto.
fn keepRange(msgs: []types.Message, lo: usize, hi: usize) ![]types.Message {
    const out = try alloc.alloc(types.Message, hi - lo);
    @memcpy(out, msgs[lo..hi]);
    for (msgs[0..lo]) |m| freeOne(m);
    for (msgs[hi..]) |m| freeOne(m);
    alloc.free(msgs);
    return out;
}

/// As mensagens fixadas que ficam dentro do histórico (contando do fim).
const pinned_backs = [_]usize{ 120, 40 };

/// A fixada antiga: 40 dias antes do começo da sessão, longe do que carrega.
pub fn oldPinId(channel: Id, epoch_ms: i64) Id {
    return types.makeSnowflake(epoch_ms - 40 * 86_400_000, demoSeq(channel, 1000));
}

/// Uma mensagem fora do histórico, sempre a mesma para o mesmo ID.
fn syntheticAt(channel: Id, id: Id, epoch_ms: i64) !types.Message {
    var prng = std.Random.DefaultPrng.init(channel ^ id);
    const r = prng.random();
    const text = if (id == oldPinId(channel, epoch_ms)) pick("regra de ouro: sem spam e sem pedir cargo 🙏", "golden rule: no spam and no asking for roles 🙏") else phrase(r.uintLessThan(usize, phrases.len));
    return .{
        .id = id,
        .channel = channel,
        .author = if (dmRecipient(channel)) |u| u else users[1 + r.uintLessThan(usize, 7)].id,
        .timestamp = @divTrunc(types.snowflakeTime(id), 1000),
        .content = try alloc.dupe(u8, text),
    };
}

/// GET messages?around=: 25 de cada lado da mensagem. Dentro do histórico,
/// o próprio; antes dele, uma conversa inventada (sempre a mesma).
fn buildAround(channel: Id, id: Id, epoch_ms: i64) ![]types.Message {
    const latest = try buildHistory(channel, epoch_ms);
    if (id >= latest[0].id) {
        var at: usize = 0;
        for (latest, 0..) |m, i| if (m.id <= id) {
            at = i;
        };
        return keepRange(latest, at -| 25, @min(at + 25, latest.len));
    }
    defer freeMessages(latest);
    const oldest_s = @divTrunc(types.snowflakeTime(latest[0].id), 1000);
    const t0 = @divTrunc(types.snowflakeTime(id), 1000);
    var out: std.ArrayList(types.Message) = .empty;
    for (0..50) |i| {
        const off = (@as(i64, @intCast(i)) - 25) * 90;
        if (t0 + off >= oldest_s) break;
        const mid = if (i == 25) id else types.makeSnowflake((t0 + off) * 1000, demoSeq(channel, i));
        try out.append(alloc, try syntheticAt(channel, mid, epoch_ms));
    }
    return out.toOwnedSlice(alloc);
}

/// GET messages?after=: voltando para o presente, até encostar no histórico.
fn buildNewer(channel: Id, after: Id, epoch_ms: i64) !struct { msgs: []types.Message, more: bool } {
    const latest = try buildHistory(channel, epoch_ms);
    if (after >= latest[0].id) {
        var from = latest.len;
        for (latest, 0..) |m, i| if (m.id > after) {
            from = i;
            break;
        };
        const end = @min(from + 50, latest.len);
        const more = end < latest.len;
        return .{ .msgs = try keepRange(latest, from, end), .more = more };
    }
    const oldest_s = @divTrunc(types.snowflakeTime(latest[0].id), 1000);
    const t0 = @divTrunc(types.snowflakeTime(after), 1000);
    var out: std.ArrayList(types.Message) = .empty;
    // Uma mensagem por hora: de um mês para cá, em algumas páginas.
    for (1..51) |i| {
        const t = t0 + @as(i64, @intCast(i)) * 3600;
        if (t >= oldest_s) break;
        try out.append(alloc, try syntheticAt(channel, types.makeSnowflake(t * 1000, demoSeq(channel, i)), epoch_ms));
    }
    // Encostou: daqui em diante é o histórico.
    if (out.items.len == 0) {
        out.deinit(alloc);
        return .{ .msgs = try keepRange(latest, 0, 50), .more = true };
    }
    freeMessages(latest);
    return .{ .msgs = try out.toOwnedSlice(alloc), .more = true };
}

/// Menções recentes da demonstração (o que o GET /users/@me/mentions
/// devolveria): de horas a dias atrás, em vários servidores e no grupo.
fn demoMentions(now_ms: i64) ![]types.Message {
    const spec = [_]struct { ch: Id, author: Id, hours: i64, pt: []const u8, en: []const u8 }{
        .{ .ch = channelId(3, 4), .author = 1001, .hours = 2, .pt = "<@1000> bora jogar hoje à noite?", .en = "<@1000> gaming tonight?" },
        .{ .ch = channelId(3, 5), .author = 1002, .hours = 5, .pt = "<@1000> olha isso kkkkkk", .en = "<@1000> look at this lmao" },
        .{ .ch = group_id, .author = 1003, .hours = 9, .pt = "<@1000> sexta tá de pé?", .en = "<@1000> still on for friday?" },
        .{ .ch = channelId(5, 4), .author = 1007, .hours = 26, .pt = "<@1000> tu fez o trabalho de cálculo? manda a **questão 3**", .en = "<@1000> did you do the calculus homework? send **question 3**" },
        .{ .ch = channelId(0, 9), .author = 1003, .hours = 49, .pt = "<@1000> o allocator tava vazando mesmo, valeu 🙏", .en = "<@1000> the allocator really was leaking, thanks 🙏" },
        .{ .ch = channelId(2, 4), .author = 1005, .hours = 73, .pt = "@everyone live de zig hoje às 20h", .en = "@everyone zig stream today at 8pm" },
        .{ .ch = channelId(0, 4), .author = 1004, .hours = 120, .pt = "<@1000> e o tema novo, sai quando?", .en = "<@1000> so when's the new theme coming out?" },
    };
    const out = try alloc.alloc(types.Message, spec.len);
    for (spec, 0..) |m, i| {
        const t = now_ms - m.hours * 3_600_000;
        out[i] = .{
            .id = types.makeSnowflake(t, 0x3f0000 + i),
            .channel = m.ch,
            .author = m.author,
            .timestamp = @divTrunc(t, 1000),
            .content = try alloc.dupe(u8, pick(m.pt, m.en)),
        };
    }
    return out;
}

/// Parte baixa do ID: o canal entra junto, senão a mensagem N de canais
/// diferentes teria o mesmo ID (o horário de partida é o mesmo).
fn demoSeq(channel: Id, i: usize) u64 {
    return ((channel % 4096) << 10) | (i & 0x3ff);
}

/// 50 mensagens antes de `before` (rolou para cima na demonstração).
fn buildOlder(channel: Id, before: Id) ![]types.Message {
    var prng = std.Random.DefaultPrng.init(channel ^ before);
    const r = prng.random();
    const n: usize = 50;
    const msgs = try alloc.alloc(types.Message, n);
    var t: i64 = @divTrunc(types.snowflakeTime(before), 1000) - 300;
    var i: usize = n;
    while (i > 0) {
        i -= 1;
        const large = guildOfChannel(channel) == guildId(large_guild) and dmRecipient(channel) == null;
        // No servidor grande, as antigas também são de quem está offline: no #zig a nanda
        // e o pedro, nos outros canais o gustavo (outro canal rolado logo depois traz
        // alguém novo para o op 8).
        const offline: Id = if (channel == channelId(large_guild, 9)) large_old_author else 1008;
        const author = if (dmRecipient(channel)) |u| (if (r.boolean()) u else me_id) else if (large and (i == n / 2 or r.uintLessThan(u8, 5) == 0)) (if (i == n / 2 or r.boolean()) offline else 1010) else users[r.uintLessThan(usize, 8)].id;
        msgs[i] = .{
            .id = types.makeSnowflake(t * 1000, demoSeq(channel, i)),
            .channel = channel,
            .author = author,
            .timestamp = t,
            .content = try alloc.dupe(u8, phrase(r.uintLessThan(usize, phrases.len))),
        };
        t -= if (r.uintLessThan(u8, 6) == 0) r.intRangeLessThan(i64, 3600, 40000) else r.intRangeLessThan(i64, 20, 600);
    }
    return msgs;
}

/// Devolve uma lista de mensagens que ninguém assumiu.
fn freeMessages(msgs: []types.Message) void {
    for (msgs) |m| freeOne(m);
    alloc.free(msgs);
}

/// A conversa de uma thread: a mensagem que a abriu (ou o texto do post, com
/// o ID da própria thread) e respostas de lá até agora.
fn buildThreadHistory(id: Id, t: DemoThread, now_ms: i64) ![]types.Message {
    var prng = std.Random.DefaultPrng.init(id *% 0x9E3779B97F4A7C15);
    const r = prng.random();
    const has_first = t.first_text.len > 0;
    const n: usize = t.count + @intFromBool(has_first);
    const msgs = try alloc.alloc(types.Message, n);
    const start = @divTrunc(types.snowflakeTime(id), 1000);
    const now_s = @divTrunc(now_ms, 1000);
    const step: i64 = @max(@divTrunc(now_s - start, @as(i64, @intCast(n + 1))), 1);
    for (msgs, 0..) |*m, i| {
        const ts = start + step * @as(i64, @intCast(i));
        const first = has_first and i == 0;
        m.* = .{
            .id = if (first) id else types.makeSnowflake((ts + 1) * 1000, demoSeq(id, i)),
            .channel = id,
            .author = if (first) t.first_author else users[r.uintLessThan(usize, 8)].id,
            .timestamp = ts,
            .content = try alloc.dupe(u8, if (first) t.first_text else phrase(r.uintLessThan(usize, phrases.len))),
        };
    }
    return msgs;
}

fn buildHistory(channel: Id, now_ms: i64) ![]types.Message {
    var prng = std.Random.DefaultPrng.init(channel *% 0x9E3779B97F4A7C15);
    const r = prng.random();
    const n: usize = 300;
    const msgs = try alloc.alloc(types.Message, n);
    // Gera de trás para frente a partir de "agora".
    var t: i64 = @divTrunc(now_ms, 1000) - 60 * 3;
    var author: Id = users[1].id;
    var i: usize = n;
    while (i > 0) {
        i -= 1;
        if (i == n - 1 or r.uintLessThan(u8, 3) != 0) author = if (dmRecipient(channel)) |u| (if (r.boolean()) u else me_id) else if (channel == group_id) (if (r.uintLessThan(u8, 4) == 0) me_id else group_members[r.uintLessThan(usize, group_members.len)]) else users[r.uintLessThan(usize, 8)].id;
        msgs[i] = .{
            .id = types.makeSnowflake(t * 1000, demoSeq(channel, i)),
            .channel = channel,
            .author = author,
            .timestamp = t,
            .content = try alloc.dupe(u8, phrase(r.uintLessThan(usize, phrases.len))),
            .edited = r.uintLessThan(u8, 25) == 0,
        };
        // Editada uns minutos (ou horas) depois de mandada: a dica do "(editado)" tem a hora.
        // (Sem tirar número do sorteio: o resto da conversa fica igual.)
        if (msgs[i].edited) msgs[i].edited_at = @intCast(@min(t + 40 + @as(i64, @intCast((channel +% @as(Id, i) *% 7919) % 9000)), @divTrunc(now_ms, 1000)));
        const gap: i64 = if (r.uintLessThan(u8, 10) == 0) r.intRangeLessThan(i64, 1800, 14000) else r.intRangeLessThan(i64, 5, 240);
        t -= gap;
    }
    // Algumas respostas a mensagens um pouco anteriores.
    for (msgs, 0..) |*m, j| {
        if (j > 3 and r.uintLessThan(u8, 9) == 0) m.reply_to = msgs[j - 1 - r.uintLessThan(usize, 3)].id;
    }
    // #anúncios do primeiro servidor termina com uma menção a nós, de outra
    // pessoa: a caixa de entrada da demonstração tem uma menção não lida.
    if (channel == channelId(0, 2)) {
        alloc.free(msgs[n - 2].content);
        msgs[n - 2].content = try alloc.dupe(u8, pick("<@1000> dá uma olhada no anúncio novo quando puder 🙏", "<@1000> take a look at the new announcement when you can 🙏"));
        msgs[n - 2].author = 1001;
        msgs[n - 2].reply_to = 0;
        msgs[n - 1].author = 1002;
    }
    // Quem ainda não foi lido não é nosso (falar é ter lido).
    const unread_k = demoUnread(channel);
    for (msgs[n - unread_k..]) |*m| if (m.author == me_id) {
        m.author = dmRecipient(channel) orelse if (channel == group_id) group_members[0] else 1001;
    };
    // Duas fixadas dentro do histórico (a antiga fica fora: seedPins).
    for (pinned_backs) |back| msgs[n - back].pinned = true;
    if (channel == emoji_channel) try demoEmojiMessages(msgs);
    // Imagens (geradas na hora pelo carregador: "demo:N") e um arquivo.
    const pics = [_]struct { back: usize, text: []const u8, url: []const u8, name: []const u8, w: u16, h: u16, text_en: ?[]const u8 = null, name_en: ?[]const u8 = null }{
        .{ .back = 5, .text = "olha o pôr do sol daqui de casa 🌅", .url = "demo:1", .name = "por-do-sol.png", .w = 900, .h = 560, .text_en = "check out the sunset from my place 🌅", .name_en = "sunset.png" },
        .{ .back = 14, .text = "wallpaper novo, que acharam?", .url = "demo:2", .name = "synthwave.png", .w = 720, .h = 720, .text_en = "new wallpaper, thoughts?" },
        .{ .back = 23, .text = "", .url = "demo:3", .name = "aurora.png", .w = 960, .h = 540 },
        .{ .back = 31, .text = "o relatório que eu falei", .url = "demo:file", .name = "relatorio-de-ram.pdf", .w = 0, .h = 0, .text_en = "the report i mentioned", .name_en = "ram-report.pdf" },
        // Um GIF de link (como os do Tenor): animado e marcado como embed.
        .{ .back = 9, .text = "https://tenor.com/view/larper-loading", .url = "demo:gif", .name = "loading.gif", .w = 480, .h = 270 },
    };
    for (pics) |p| {
        const m = &msgs[n - p.back];
        alloc.free(m.content);
        m.content = try alloc.dupe(u8, pick(p.text, p.text_en));
        m.reply_to = 0;
        const list = try alloc.alloc(types.Attachment, 1);
        const gif = std.mem.eql(u8, p.url, "demo:gif");
        list[0] = .{ .url = try alloc.dupe(u8, p.url), .filename = try alloc.dupe(u8, pick(p.name, p.name_en)), .width = p.w, .height = p.h, .size = if (p.w == 0) 482_133 else 0, .animated = gif, .embed = gif };
        m.attachments = list;
    }
    // Um vídeo anexado (toca aqui com o FFmpeg do sistema; a prévia é um
    // quadro qualquer) e um GIF que só existe em MP4, como os antigos do
    // Tenor (anima pelo FFmpeg; sem ele, fica a prévia parada).
    {
        const m = &msgs[n - 12];
        alloc.free(m.content);
        m.content = try alloc.dupe(u8, pick("gravei a tela rapidinho", "quick screen recording"));
        m.reply_to = 0;
        const list = try alloc.alloc(types.Attachment, 1);
        list[0] = .{ .url = try alloc.dupe(u8, "demo:3"), .filename = try alloc.dupe(u8, "gravacao.mp4"), .width = 426, .height = 240, .size = 48_435, .video = true, .link = try alloc.dupe(u8, "demo:video") };
        m.attachments = list;
    }
    {
        const m = &msgs[n - 20];
        alloc.free(m.content);
        m.content = try alloc.dupe(u8, "https://tenor.com/view/larper-antigo");
        m.reply_to = 0;
        const list = try alloc.alloc(types.Attachment, 1);
        list[0] = .{ .url = try alloc.dupe(u8, "demo:mp4"), .filename = try alloc.dupe(u8, "antigo.gif"), .width = 426, .height = 240, .animated = true, .still = try alloc.dupe(u8, "demo:2"), .embed = true };
        m.attachments = list;
    }
    // Embeds: prévia de link, cartão de bot com campos e um vídeo.
    {
        const m = &msgs[n - 3];
        alloc.free(m.content);
        m.content = try alloc.dupe(u8, "https://ziglang.org");
        m.reply_to = 0;
        const e = try alloc.alloc(types.Embed, 1);
        e[0] = .{
            .provider = try alloc.dupe(u8, "ziglang.org"),
            .title = try alloc.dupe(u8, "Zig Programming Language"),
            .url = try alloc.dupe(u8, "https://ziglang.org"),
            .description = try alloc.dupe(u8, pick("Zig é uma linguagem de uso geral para software **robusto**, **ótimo** e **reutilizável**.", "Zig is a general-purpose language for **robust**, **optimal** and **reusable** software.")),
            .color = 0xF7A41D,
            .has_color = true,
            .thumb = try alloc.dupe(u8, "demo:icon:2"),
        };
        m.embeds = e;
    }
    {
        const m = &msgs[n - 18];
        alloc.free(m.content);
        m.content = try alloc.dupe(u8, "");
        m.reply_to = 0;
        const fields = try alloc.alloc(types.EmbedField, 2);
        fields[0] = .{ .name = try alloc.dupe(u8, pick("Membros", "Members")), .value = try alloc.dupe(u8, "**12** (7 online)") };
        fields[1] = .{ .name = try alloc.dupe(u8, pick("Ping", "Ping")), .value = try alloc.dupe(u8, "`42 ms`") };
        const e = try alloc.alloc(types.Embed, 1);
        e[0] = .{
            .author = try alloc.dupe(u8, "larperBot"),
            .title = try alloc.dupe(u8, pick("Status do servidor", "Server status")),
            .description = try alloc.dupe(u8, pick("Tudo funcionando. Use `/ajuda` para ver os comandos.", "All systems go. Use `/help` to see the commands.")),
            .fields = fields,
            .footer = try alloc.dupe(u8, pick("atualizado agora", "updated just now")),
            .color = 0x5865F2,
            .has_color = true,
        };
        m.embeds = e;
    }
    {
        const m = &msgs[n - 27];
        alloc.free(m.content);
        m.content = try alloc.dupe(u8, pick("esse vídeo explica tudo", "this video explains everything"));
        m.reply_to = 0;
        const e = try alloc.alloc(types.Embed, 1);
        e[0] = .{
            .provider = try alloc.dupe(u8, "YouTube"),
            .author = try alloc.dupe(u8, "Zig SHOWTIME"),
            .title = try alloc.dupe(u8, pick("Comptime sem medo", "Comptime without fear")),
            .url = try alloc.dupe(u8, "https://www.youtube.com/"),
            .image = try alloc.dupe(u8, "demo:3"),
            .image_w = 960,
            .image_h = 540,
            .video = true,
            .color = 0xFF0000,
            .has_color = true,
        };
        m.embeds = e;
    }
    // Na primeira DM, um link antigo direto para um vídeo no CDN (de antes das
    // assinaturas, sem miniatura): o Discord manda um embed `video` só com o arquivo, e o
    // gateway de verdade monta este anexo (`embedAttachments`, mensagem_json.videoDireto).
    // O link vencido da demonstração faz o papel do sem assinatura (o CDN recusa os dois
    // do mesmo jeito): o quadro falha, pede um link novo (o refresh_urls daqui) e carrega
    // com ele; o play espera o link novo do arquivo e toca o vídeo da demonstração.
    if (channel == dmId(0)) {
        const m = &msgs[n - demo_video_link_back];
        alloc.free(m.content);
        m.content = try alloc.dupe(u8, demo_video_link);
        m.reply_to = 0;
        m.author = dmRecipient(channel).?;
        types.freeEmbeds(alloc, m.embeds);
        m.embeds = &.{};
        types.freeAttachments(alloc, m.attachments);
        const list = try alloc.alloc(types.Attachment, 1);
        list[0] = .{
            .url = try alloc.dupe(u8, "demo:expired:3?ex=1&is=0&hm=qa"),
            .filename = try alloc.dupe(u8, "VID-20200614-WA0007.mp4"),
            .width = 640,
            .height = 360,
            .video = true,
            .embed = true,
            .link = try alloc.dupe(u8, "demo:expired:video?ex=1&is=0&hm=qa"),
        };
        m.attachments = list;
    }
    // Quem escreve como bot: um aviso do bot verificado e um webhook, nos canais.
    if (dmRecipient(channel) == null and channel != group_id and channel != emoji_channel) {
        const bot = &msgs[n - 4];
        alloc.free(bot.content);
        bot.content = try alloc.dupe(u8, pick("✅ build #412 passou em 38 s", "✅ build #412 passed in 38 s"));
        bot.author = bot_user;
        bot.reply_to = 0;
        const hook = &msgs[n - 10];
        alloc.free(hook.content);
        hook.content = try alloc.dupe(u8, pick("🚀 versão nova no ar", "🚀 new version is live"));
        hook.author = webhook_user;
        hook.reply_to = 0;
    }
    // Mensagens de bot só com componentes (Components V2).
    {
        const m = &msgs[n - 22];
        if (dmRecipient(channel) == null and channel != group_id) m.author = plain_bot_user;
        alloc.free(m.content);
        m.content = try alloc.dupe(u8, "");
        m.reply_to = 0;
        const thumb = try alloc.alloc(types.EmbedMedia, 1);
        thumb[0] = .{ .url = try alloc.dupe(u8, "demo:icon:2"), .w = 640, .h = 640 };
        const gallery_items = try alloc.alloc(types.EmbedMedia, 2);
        gallery_items[0] = .{ .url = try alloc.dupe(u8, "demo:1"), .w = 900, .h = 560 };
        gallery_items[1] = .{ .url = try alloc.dupe(u8, "demo:3"), .w = 960, .h = 540 };
        const btn = try alloc.alloc(types.EmbedMedia, 1);
        btn[0] = .{ .link = try alloc.dupe(u8, "https://ziglang.org"), .label = try alloc.dupe(u8, pick("Abrir", "Open")) };
        const blocks = try alloc.alloc(types.EmbedBlock, 5);
        blocks[0] = .{ .text = try alloc.dupe(u8, pick("### Na fila, posição 1\n[Comptime sem medo](https://ziglang.org) por [Zig SHOWTIME](https://ziglang.org) [03:48]", "### Queued at position 1\n[Comptime without fear](https://ziglang.org) by [Zig SHOWTIME](https://ziglang.org) [03:48]")), .media = thumb };
        blocks[1] = .{ .kind = .separator, .divider = true };
        blocks[2] = .{ .text = try alloc.dupe(u8, pick("-# Música errada? Use `/buscar`", "-# Wrong track? Use `/search`")) };
        blocks[3] = .{ .kind = .gallery, .media = gallery_items };
        blocks[4] = .{ .kind = .buttons, .media = btn };
        const e = try alloc.alloc(types.Embed, 1);
        e[0] = .{ .color = 0xFFA500, .has_color = true, .blocks = blocks };
        m.embeds = e;
    }
    if (channel == media_channel) try demoMediaMessages(msgs);
    if (channel == reply_preview_channel) try demoReplyPreviews(msgs);
    // #bugs: o bot com botões, menus, modal e comandos de barra.
    if (channel == fake_interactions.channel()) {
        try fake_interactions.demoMessage(&msgs[n - 1]);
        try fake_interactions.demoUsed(&msgs[n - 2]);
    }
    // #interface: links do Discord, convites e menções clicáveis.
    if (channel == channelId(0, 10)) {
        const set = struct {
            fn f(m: *types.Message, text: []const u8) !void {
                alloc.free(m.content);
                m.content = text;
                m.reply_to = 0;
            }
        }.f;
        try set(&msgs[n - 1], try i18n.allocPrint(alloc, "entra lá: https://discord.gg/larper", "join us: https://discord.gg/larper", .{}));
        try set(&msgs[n - 2], try i18n.allocPrint(alloc, "o pessoal do zig também: https://discord.gg/zigbr", "the zig folks too: https://discord.gg/zigbr", .{}));
        try set(&msgs[n - 4], try i18n.allocPrint(alloc, "a regra fixada é esta: https://discord.com/channels/{d}/{d}/{d}", "the pinned rule is this one: https://discord.com/channels/{d}/{d}/{d}", .{ guildId(0), channel, oldPinId(channel, now_ms) }));
        try set(&msgs[n - 6], try i18n.allocPrint(alloc, "vejam <#{d}> e falem com <@1001>; o outro canal: https://ptb.discord.com/channels/{d}/{d}", "check <#{d}> and talk to <@1001>; the other channel: https://ptb.discord.com/channels/{d}/{d}", .{ channelId(0, 4), guildId(0), channelId(0, 5) }));
    }
    if (channel == code_channel) try demoCodeMessages(msgs);
    if (channel == rtl_channel) try demoRtlMessages(msgs);
    if (channel == rtl_rules_channel) try demoRtlRules(msgs);
    if (channel == scripts_channel) for (scripts_texts, 1..) |text, back| {
        const m = &msgs[n - back];
        alloc.free(m.content);
        m.content = try alloc.dupe(u8, text);
        m.reply_to = 0;
    };
    // As enquetes: sem texto, com o cartão parado (o de votar usa a enquete
    // que vem à parte, ver `demoPollExtras`).
    if (channel == poll_channel) for (poll_backs, 0..) |back, pi| {
        const m = &msgs[n - back];
        alloc.free(m.content);
        m.content = try alloc.dupe(u8, "");
        m.reply_to = 0;
        m.author = users[1 + pi].id;
        const p = try demoPoll(pi, 0, now_ms);
        defer polls.destroy(p);
        types.freeEmbeds(alloc, m.embeds);
        const e = try alloc.alloc(types.Embed, 1);
        e[0] = try envio_json.pollEmbed(p);
        m.embeds = e;
    };
    if (channel == mention_channel) try demoMentionMessages(msgs);
    return msgs;
}

/// #música do "Zig Brasil": tailandês, devanágari, georgiano, armênio, grego, cirílico e
/// amárico. A fonte do tema não tem várias dessas letras, e elas vêm das fontes do sistema
/// (ui/fonts.zig, por bloco do Unicode; tailandês e etíope costumam sair do mesmo arquivo). O
/// QA confere que nenhuma vira "?" (qa_fontes.zig).
pub const scripts_channel: Id = 502_008;
pub const scripts_texts = [_][]const u8{
    "Հայերեն: Բարեւ ձեզ · Ελληνικά: Καλημέρα · Русский: Привет, мир · አማርኛ: ሰላም",
    "ไทย: สวัสดีครับ · हिन्दी: नमस्ते दुनिया · ქართული: გამარჯობა · ♡ ⛧",
};

/// #setups do "Zig Brasil" (onde somos da Moderação): uma mensagem de cada jeito
/// de chamar a gente, mais duas que não chamam (QA da bateria por tema,
/// qa_mencao.zig). Os campos vêm preenchidos como o servidor preencheria.
pub const mention_channel: Id = channelId(mod_guild, 6);
/// Cargos do servidor (os de `memberList`): o nosso e um que não temos.
pub const mention_my_role: Id = guildId(mod_guild) + 902;
pub const mention_other_role: Id = guildId(mod_guild) + 901;
/// O que cada uma das últimas mensagens do canal é, da mais antiga para a mais nova.
pub const MentionCase = enum { mine, direct, reply_ping, everyone, here, my_role, other_role, normal };

fn demoMentionMessages(msgs: []types.Message) !void {
    const cases = std.enums.values(MentionCase);
    const base = msgs.len - cases.len;
    const reply_to = msgs[base].id;
    for (cases, 0..) |k, i| {
        const m = &msgs[base + i];
        var role_buf: [64]u8 = undefined;
        const text: []const u8 = switch (k) {
            .mine => pick("alguém revisa o meu PR do allocator?", "can someone review my allocator PR?"),
            .direct => pick("<@1000> revisei, ficou ótimo", "<@1000> reviewed it, looks great"),
            // A resposta que marca: estamos no `mentions`, sem nada no texto.
            .reply_ping => pick("concordo, manda ver", "agreed, ship it"),
            .everyone => pick("@everyone live de Zig hoje às 20h", "@everyone Zig stream tonight at 8pm"),
            .here => pick("@here alguém para testar o build novo?", "@here anyone around to test the new build?"),
            .my_role => try std.fmt.bufPrint(&role_buf, "<@&{d}> {s}", .{ mention_my_role, pick("podem fixar as regras?", "can you pin the rules?") }),
            .other_role => try std.fmt.bufPrint(&role_buf, "<@&{d}> {s}", .{ mention_other_role, pick("votação do logo novo", "vote on the new logo") }),
            .normal => pick("valeu, <@1001>! bom dia ☕", "thanks, <@1001>! good morning ☕"),
        };
        const content = try alloc.dupe(u8, text);
        errdefer alloc.free(content);
        const role: Id = switch (k) {
            .my_role => mention_my_role,
            .other_role => mention_other_role,
            else => 0,
        };
        const roles: []const Id = if (role != 0) try alloc.dupe(Id, &.{role}) else &.{};
        const old = m.*;
        freeOne(old);
        m.* = .{
            .id = old.id,
            .channel = old.channel,
            .author = switch (k) {
                .mine => me_id,
                .direct, .my_role => 1001,
                .reply_ping => 1003,
                .everyone => 1002,
                .here => 1005,
                .other_role => 1006,
                .normal => 1007,
            },
            .timestamp = old.timestamp,
            .content = content,
            .reply_to = if (k == .reply_ping) reply_to else 0,
            .mentions_me = k == .direct or k == .reply_ping,
            .mention_everyone = k == .everyone or k == .here,
            .mention_roles = roles,
        };
    }
}

/// #zig do "Zig Brasil": um bloco de código com linhas compridas (numa janela estreita elas
/// quebram em fileiras, com o realce e a coluna dos números, ui/quebra_linha.zig) e um
/// comando de uma linha só, depois de um `código` maior que a linha. Fora do #zig do primeiro
/// servidor, onde o QA geral olha as imagens e o vídeo do fim da conversa.
pub const code_channel: Id = channelId(mod_guild, 9);
pub const code_block_msg = "```zig\n" ++
    "const std = @import(\"std\");\n" ++
    "\n" ++
    "pub fn guardar(cache: *Cache, gpa: std.mem.Allocator, chave: []const u8, valor: []const u8) !void {\n" ++
    "    // antes: o valor velho ficava no mapa e a cópia nova vazava a cada atualização do canal\n" ++
    "    const entrada = try cache.mapa.getOrPut(gpa, chave);\n" ++
    "    if (entrada.found_existing) gpa.free(entrada.value_ptr.*);\n" ++
    "    entrada.value_ptr.* = try gpa.dupe(u8, valor);\n" ++
    "    std.log.info(\"cache: {d} entradas, {d} bytes guardados depois de atualizar\", .{ cache.mapa.count(), cache.bytes });\n" ++
    "}\n" ++
    "```";
pub const code_block_msg_en = "```zig\n" ++
    "const std = @import(\"std\");\n" ++
    "\n" ++
    "pub fn store(cache: *Cache, gpa: std.mem.Allocator, key: []const u8, value: []const u8) !void {\n" ++
    "    // before: the old value stayed in the map and the new copy leaked on every channel update\n" ++
    "    const entry = try cache.map.getOrPut(gpa, key);\n" ++
    "    if (entry.found_existing) gpa.free(entry.value_ptr.*);\n" ++
    "    entry.value_ptr.* = try gpa.dupe(u8, value);\n" ++
    "    std.log.info(\"cache: {d} entries, {d} bytes kept after the update\", .{ cache.map.count(), cache.bytes });\n" ++
    "}\n" ++
    "```";

/// #zig do servidor da moderação: uma mensagem longa (um bloco de código de mais de 25
/// linhas), que a conversa mostra recolhida, com "Mostrar mais".
pub const long_code_msg = "a fila circular inteira, pra quem pediu ontem:\n```zig\n" ++
    "const std = @import(\"std\");\n" ++
    "\n" ++
    "/// Guarda as últimas `n` coisas; a mais velha sai quando a fila enche.\n" ++
    "pub fn Fila(comptime T: type, comptime n: usize) type {\n" ++
    "    return struct {\n" ++
    "        itens: [n]T = undefined,\n" ++
    "        inicio: usize = 0,\n" ++
    "        tamanho: usize = 0,\n" ++
    "\n" ++
    "        const Self = @This();\n" ++
    "\n" ++
    "        pub fn poe(f: *Self, x: T) void {\n" ++
    "            const fim = (f.inicio + f.tamanho) % n;\n" ++
    "            f.itens[fim] = x;\n" ++
    "            if (f.tamanho < n) {\n" ++
    "                f.tamanho += 1;\n" ++
    "            } else {\n" ++
    "                f.inicio = (f.inicio + 1) % n;\n" ++
    "            }\n" ++
    "        }\n" ++
    "\n" ++
    "        pub fn tira(f: *Self) ?T {\n" ++
    "            if (f.tamanho == 0) return null;\n" ++
    "            const x = f.itens[f.inicio];\n" ++
    "            f.inicio = (f.inicio + 1) % n;\n" ++
    "            f.tamanho -= 1;\n" ++
    "            return x;\n" ++
    "        }\n" ++
    "    };\n" ++
    "}\n" ++
    "\n" ++
    "test \"a mais velha sai primeiro\" {\n" ++
    "    var f: Fila(u8, 3) = .{};\n" ++
    "    for ([_]u8{ 1, 2, 3, 4 }) |x| f.poe(x);\n" ++
    "    try std.testing.expectEqual(@as(?u8, 2), f.tira());\n" ++
    "}\n" ++
    "```\nsem alocar nada, cabe no stack de boa";
pub const long_code_msg_en = "the whole ring buffer, for whoever asked yesterday:\n```zig\n" ++
    "const std = @import(\"std\");\n" ++
    "\n" ++
    "/// Keeps the last `n` things; the oldest goes when it's full.\n" ++
    "pub fn Ring(comptime T: type, comptime n: usize) type {\n" ++
    "    return struct {\n" ++
    "        items: [n]T = undefined,\n" ++
    "        head: usize = 0,\n" ++
    "        len: usize = 0,\n" ++
    "\n" ++
    "        const Self = @This();\n" ++
    "\n" ++
    "        pub fn push(f: *Self, x: T) void {\n" ++
    "            const tail = (f.head + f.len) % n;\n" ++
    "            f.items[tail] = x;\n" ++
    "            if (f.len < n) {\n" ++
    "                f.len += 1;\n" ++
    "            } else {\n" ++
    "                f.head = (f.head + 1) % n;\n" ++
    "            }\n" ++
    "        }\n" ++
    "\n" ++
    "        pub fn pop(f: *Self) ?T {\n" ++
    "            if (f.len == 0) return null;\n" ++
    "            const x = f.items[f.head];\n" ++
    "            f.head = (f.head + 1) % n;\n" ++
    "            f.len -= 1;\n" ++
    "            return x;\n" ++
    "        }\n" ++
    "    };\n" ++
    "}\n" ++
    "\n" ++
    "test \"the oldest goes first\" {\n" ++
    "    var f: Ring(u8, 3) = .{};\n" ++
    "    for ([_]u8{ 1, 2, 3, 4 }) |x| f.push(x);\n" ++
    "    try std.testing.expectEqual(@as(?u8, 2), f.pop());\n" ++
    "}\n" ++
    "```\nno allocations, fits on the stack just fine";

fn demoCodeMessages(msgs: []types.Message) !void {
    const n = msgs.len;
    const texts = [_]struct { back: usize, pt: []const u8, en: []const u8 }{
        .{ .back = 6, .pt = long_code_msg, .en = long_code_msg_en },
        .{ .back = 2, .pt = "achei o vazamento, era o cache:\n" ++ code_block_msg, .en = "found the leak, it was the cache:\n" ++ code_block_msg_en },
        .{ .back = 1, .pt = "pra medir: `valgrind --tool=massif --massif-out-file=massif.out ./zig-out/bin/larpercord --demo --no-live` e depois\n```sh\nzig build -Doptimize=ReleaseFast && ms_print massif.out | head -n 60 > relatorio-de-memoria-do-larpercord.txt\n```", .en = "to measure: `valgrind --tool=massif --massif-out-file=massif.out ./zig-out/bin/larpercord --demo --no-live` and then\n```sh\nzig build -Doptimize=ReleaseFast && ms_print massif.out | head -n 60 > larpercord-memory-report.txt\n```" },
    };
    for (texts) |t| {
        const m = &msgs[n - t.back];
        // Uma que chamava a gente continua chamando (a contagem de menções não muda).
        const mention = std.mem.indexOf(u8, m.content, "<@1000>") != null;
        const text = try std.mem.concat(alloc, u8, &.{ if (mention) "<@1000> " else "", pick(t.pt, t.en) });
        alloc.free(m.content);
        m.content = text;
        m.author = 1003;
        m.reply_to = 0;
    }
}

/// #música: árabe e hebraico (texto da direita para a esquerda, ui/bidi.zig), um deles no
/// meio de uma frase em português e outro num embed, e uma mensagem com um parágrafo latino e
/// outro em árabe, com um link no meio. O QA confere que aparecem, cada parágrafo com o seu
/// alinhamento (qa_rtl.zig).
pub const rtl_channel: Id = 500_008;
pub const rtl_arabic = "السلام عليكم ورحمة الله **وبركاته** 🌙 هل سمعتم الأغنية الجديدة؟";
pub const rtl_hebrew = "שלום לכולם! השיר הזה מושלם, 10 מתוך 10 🔥";
pub const rtl_link = "https://fairuz.example/kifak-inta";
/// O segundo parágrafo da mensagem mista: "a letra da música em <link> com a tradução".
pub const rtl_mixed_arabic = "كلمات الأغنية على " ++ rtl_link ++ " مع الترجمة";

fn demoRtlMessages(msgs: []types.Message) !void {
    const n = msgs.len;
    const texts = [_]struct { back: usize, text: []const u8 }{
        .{ .back = 1, .text = rtl_hebrew },
        .{ .back = 2, .text = rtl_arabic },
        .{ .back = 5, .text = pick("letra e tradução:\n" ++ rtl_mixed_arabic, "lyrics and translation:\n" ++ rtl_mixed_arabic) },
        .{ .back = 6, .text = pick("ouvindo agora: فيروز - كيفك إنت 🎶", "listening now: فيروز - كيفك إنت 🎶") },
    };
    for (texts) |t| {
        const m = &msgs[n - t.back];
        alloc.free(m.content);
        m.content = try alloc.dupe(u8, t.text);
        m.reply_to = 0;
    }
    // A mista é só texto (o que a mensagem tinha de anexo ou prévia sai junto).
    types.freeEmbeds(alloc, msgs[n - 5].embeds);
    msgs[n - 5].embeds = &.{};
    types.freeAttachments(alloc, msgs[n - 5].attachments);
    msgs[n - 5].attachments = &.{};
    const e = try alloc.alloc(types.Embed, 1);
    e[0] = .{
        .provider = try alloc.dupe(u8, "YouTube"),
        .author = try alloc.dupe(u8, "فيروز"),
        .title = try alloc.dupe(u8, "كيفك إنت"),
        .url = try alloc.dupe(u8, "https://www.youtube.com/"),
        .description = try alloc.dupe(u8, "أغنية من ألبوم **كيفك إنت** (1991)"),
        .color = 0xFF0000,
        .has_color = true,
    };
    msgs[n - 6].embeds = e;
}

/// #regras de "os larpers": o que um leitor de árabe mandou no issue #9, como chegou. Lista
/// numerada e com marcador, número com ponto ou traço antes do texto, parênteses, árabe com
/// inglês no meio e o "؟" no fim, emoji no meio do árabe, barra invertida do markdown
/// (`\.`, `\~`), urdu (o heh goal, U+06C1) e os embeds: o de um post do X, o de um bot com
/// título em árabe e as regras em itálico, uma delas citada. O QA confere ordem, alinhamento e
/// fonte (qa_rtl.zig).
pub const rtl_rules_channel: Id = channelId(3, 1);
pub const rtl_list = "- مرحبا\n- مرحبا 😃";
pub const rtl_parens = "السلام عليكم (تجربة)";
pub const rtl_question = "مساء الخير what is the problem؟";
pub const rtl_dash = "12- السلام عليكم";
pub const rtl_ordered_latin = "1. Hello";
pub const rtl_ordered = "1. السلام عليكم";
/// Números de dois e três algarismos: num parágrafo RTL saem ".10", ".12", ".123".
pub const rtl_ordered_wide = "10. مرحبا\n12. السلام عليكم\n123. نص قصير";
pub const ltr_ordered_wide = "10. Hello\n1000. World";
/// Código em árabe: sai pela primeira letra forte, e a seleção acompanha.
pub const rtl_code = "`مرحبا بالعالم`";
pub const rtl_period = "1.يمنع تجاهل الإدارة. إن طلب منك مشرف التوقف عن نقاش موضوع معين، أو نقل الحديث لقناة معينة، فلا تتعمد تجاهله.";
pub const rtl_warning = "⚠️ جميع الانتهاكات المتكررة قد تؤدي إلى 🔨 حظر دائم 🔨";
pub const rtl_urdu = "اردو: یہ ہماری کتاب ہے، اور وہ بھی۔";
pub const rtl_rules_text = "• 11- لا تكرر نفس الرسائل أو ترسل رسائل قصيرة بغرض \"جمع نقاط XP للمستويات\"، بما في ذلك المنشورات غير الجادة بهدف كسب XP.\n" ++
    "• 12- يُمنع تمامًا مشاركة روابط تحتوي على مشاهد مفاجئة (JumpScare/Screamer) في أي قناة.\n" ++
    "• 13- لا تحاول دفع الآخرين لكسر القواعد، ستتعرض لنفس العقوبة.\n\n" ++
    "أي محاولة للتحايل على هذه القواعد ستؤدي أيضًا إلى الحظر.\n\n" ++ rtl_warning;
/// O embed do post do X (o Discord mostra `\.` e `12\~24` como `.` e `12~24`).
pub const rtl_x_author = "الحلم المتجدد للتعريب ✨ (@EternalDreamAR)";
pub const rtl_x_description = "الموقع قيد الصيانة، ولهذا قررنا غلقه مؤقتا\\.\n\n" ++
    "كل محتويات الموقع بخير وفريق الإدارة بخير\\.\n" ++
    "الإجراء احتياط لا أكثر\\.\n" ++
    "نرجو أن نعود لأنشطتنا المعتادة في غضون 12\\~24 ساعة إن شاء الله\\.\n\n" ++
    "إن أردتم دعم الفريق\\.\\.\\.";
pub const rtl_bot_title = "هل توافق على القوانين؟";
pub const rtl_bot_description = "يرجى ضغط الزر الأخضر ( ✔️ ) إن قرأت القوانين ووافقت عليها كي تتمكن من تصفح باقي قنوات السيرفر والمشاركة فيها.";
pub const rtl_rules_embed = "https://discord.com/guidelines\n\n" ++
    "*" ++ rtl_period ++ "*\n" ++
    "*2.يمنع شتم الأعضاء، مضايقتهم، تهديدهم، أو إزعاجهم على العام أو على الخاص بالرسائل أو المنشنات.*\n" ++
    "> *3.يمنع النقاش في الدين، السياسة، المذاهب، الميولات. ليس مكان هذه النقاشات هنا.*\n\n" ++
    "يحتفظ الإشراف بحق حذف رسائل / حظر من يشاء دون تبرير إن رأى أنه أثر على جو الألفة، بث السلبية الزائدة في هذا السرفر أو اتضح أنه لا ينوي على خير.";

fn demoRtlRules(msgs: []types.Message) !void {
    const n = msgs.len;
    const Slot = struct { back: usize, text: []const u8, author: Id = 1004 };
    const slots = [_]Slot{
        .{ .back = 1, .text = rtl_ordered },
        .{ .back = 2, .text = rtl_ordered_latin },
        .{ .back = 3, .text = rtl_dash },
        .{ .back = 4, .text = rtl_question, .author = 1005 },
        .{ .back = 5, .text = rtl_parens, .author = 1005 },
        .{ .back = 6, .text = rtl_list, .author = 1005 },
        .{ .back = 7, .text = "", .author = plain_bot_user },
        .{ .back = 8, .text = rtl_rules_text, .author = 1006 },
        .{ .back = 9, .text = "", .author = plain_bot_user },
        .{ .back = 10, .text = rtl_urdu, .author = 1006 },
        .{ .back = 11, .text = "https://x.com/EternalDreamAR/status/2112831450412417505", .author = webhook_user },
        .{ .back = 12, .text = rtl_ordered_wide, .author = 1005 },
        .{ .back = 13, .text = ltr_ordered_wide, .author = 1005 },
        .{ .back = 14, .text = rtl_code, .author = 1006 },
    };
    for (slots) |s| {
        const m = &msgs[n - s.back];
        freeOne(m.*);
        m.content = try alloc.dupe(u8, s.text);
        m.attachments = &.{};
        m.embeds = &.{};
        m.mention_roles = &.{};
        m.reply_to = 0;
        m.author = s.author;
    }
    {
        // O bot das regras: título em árabe e um emoji entre parênteses na descrição.
        const fields = try alloc.alloc(types.EmbedField, 2);
        fields[0] = .{ .name = try alloc.dupe(u8, "القوانين"), .value = try alloc.dupe(u8, "اقرأ القوانين قبل المشاركة") };
        fields[1] = .{ .name = try alloc.dupe(u8, "الأعضاء"), .value = try alloc.dupe(u8, "1,234 عضو") };
        const e = try alloc.alloc(types.Embed, 1);
        e[0] = .{
            .author = try alloc.dupe(u8, "EDA ✨"),
            .title = try alloc.dupe(u8, rtl_bot_title),
            .description = try alloc.dupe(u8, rtl_bot_description),
            .fields = fields,
            .color = 0x00FF00,
            .has_color = true,
        };
        msgs[n - 7].embeds = e;
    }
    {
        const e = try alloc.alloc(types.Embed, 1);
        e[0] = .{ .description = try alloc.dupe(u8, rtl_rules_embed), .color = 0xFF5555, .has_color = true };
        msgs[n - 9].embeds = e;
    }
    {
        const e = try alloc.alloc(types.Embed, 1);
        e[0] = .{
            .author = try alloc.dupe(u8, rtl_x_author),
            .url = try alloc.dupe(u8, "https://x.com/EternalDreamAR/status/2112831450412417505"),
            .description = try alloc.dupe(u8, rtl_x_description),
            .footer = try alloc.dupe(u8, "X"),
            .color = 0x1DA1F2,
            .has_color = true,
        };
        msgs[n - 11].embeds = e;
    }
}

/// Quem vota e reage na demonstração além do pessoal de sempre: pessoas
/// inventadas (o nome chega junto com a página).
const demo_voter_base: Id = 40_000;
fn demoVoter(k: usize) Id {
    return demo_voter_base + k;
}

const MadePoll = struct { id: Id = 0, channel: Id = 0, poll: ?*polls.Poll = null };

/// As duas enquetes do canal delas. `mine`: em que opções votamos (bits).
fn demoPoll(which: usize, mine: u16, epoch_ms: i64) !*polls.Poll {
    const p = try polls.create();
    errdefer polls.destroy(p);
    const Seed = struct { q: []const u8, q_en: []const u8, a: [4][]const u8, a_en: [4][]const u8, emoji: [4][]const u8 };
    const seeds = [_]Seed{
        .{ .q = "Qual tema vocês mais usam?", .q_en = "Which theme do you use the most?", .a = .{ "vidro", "terminal", "zen", "papel" }, .a_en = .{ "glass", "terminal", "zen", "paper" }, .emoji = .{ "🪟", "💻", "🍃", "📄" } },
        .{ .q = "Que dias ficam bons para a call?", .q_en = "Which days work for the call?", .a = .{ "sexta", "sábado", "domingo", "segunda" }, .a_en = .{ "friday", "saturday", "sunday", "monday" }, .emoji = .{ "", "", "", "" } },
    };
    const sd = seeds[which];
    var texts: [4][]const u8 = undefined;
    for (0..4) |k| {
        const a = &p.answers[k];
        a.id = @intCast(k + 1);
        a.count = poll_counts[which][k];
        a.me = mine & (@as(u16, 1) << @intCast(k)) != 0;
        if (a.me) a.count += 1;
        if (sd.emoji[k].len > 0) a.emoji = types.Reaction.init(sd.emoji[k]);
        texts[k] = pick(sd.a[k], sd.a_en[k]);
    }
    p.n = 4;
    p.multi = which == 1;
    p.known = true;
    p.expiry = @divTrunc(epoch_ms, 1000) + if (which == 0) @as(i64, 2 * 86400 + 3600) else 5 * 3600;
    try p.setTexts(pick(sd.q, sd.q_en), &texts);
    return p;
}

/// O link antigo direto para um vídeo no CDN, na primeira DM (o texto da mensagem; os IDs
/// são de mentira e nada baixa daqui), e a posição dela contando do fim.
pub const demo_video_link = "https://cdn.discordapp.com/attachments/100000000000000001/100000000000000002/VID-20200614-WA0007.mp4";
pub const demo_video_link_back = 2;

/// O GIF do Klipy da demonstração (QA_SUITE=midia): a página dele e o nome do anexo.
pub const klipy_page = "https://klipy.com/gifs/larper-dance";
pub const klipy_file = "larper-dance";

/// Mensagem de voz (o Ogg é feito na hora pelo player), anexo com spoiler,
/// anexo marcado como sensível, uma imagem antiga com o link vencido, um GIF do
/// Klipy e quatro anexos de áudio. O #música também tem o árabe e o hebraico
/// (`demoRtlMessages`, nas posições 1, 2, 5 e 6 contando do fim): estas ficam nas
/// 3, 4, 8, 7 e 11, e os áudios nas 9, 10, 12 e 13.
fn demoMediaMessages(msgs: []types.Message) !void {
    const n = msgs.len;
    const set = struct {
        fn f(m: *types.Message, text: []const u8, a: types.Attachment) !void {
            alloc.free(m.content);
            m.content = try alloc.dupe(u8, text);
            m.reply_to = 0;
            // Só o anexo: a prévia de link que a mensagem tinha sai junto.
            types.freeEmbeds(alloc, m.embeds);
            m.embeds = &.{};
            types.freeAttachments(alloc, m.attachments);
            const list = try alloc.alloc(types.Attachment, 1);
            list[0] = a;
            m.attachments = list;
        }
    }.f;
    var wave: [types.wave_bars]u8 = undefined;
    for (&wave, 0..) |*b, i| {
        const t: f32 = @floatFromInt(i);
        b.* = @intFromFloat(40 + 200 * @abs(@sin(t * 0.45)) * (0.6 + 0.4 * @abs(@sin(t * 0.13))));
    }
    try set(&msgs[n - 3], "", .{ .url = try alloc.dupe(u8, "demo:voice"), .filename = try alloc.dupe(u8, "voice-message.ogg"), .size = 9_800, .voice = true, .voice_ms = 4000, .wave = wave });
    try set(&msgs[n - 4], pick("final da série 👀 (spoiler!)", "series finale 👀 (spoiler!)"), .{ .url = try alloc.dupe(u8, "demo:2"), .filename = try alloc.dupe(u8, "SPOILER_final.png"), .width = 720, .height = 720, .spoiler = true });
    try set(&msgs[n - 8], "", .{ .url = try alloc.dupe(u8, "demo:3"), .filename = try alloc.dupe(u8, "foto.png"), .width = 960, .height = 540, .sensitive = true });
    try set(&msgs[n - 7], pick("foto de ontem", "yesterday's photo"), .{ .url = try alloc.dupe(u8, "demo:expired:1?ex=1&is=0&hm=qa"), .filename = try alloc.dupe(u8, "ontem.png"), .width = 900, .height = 560 });
    // Link do Klipy: o Discord manda um embed "gifv" e o anexo sai como o gateway de
    // verdade monta (`embedAttachments`): a miniatura animada pelo proxy, sem prévia
    // parada à parte, e a página como chave dos favoritos. Longo, como muitos do Klipy:
    // passa do limite de cada GIF e toca aos poucos (ui/gif_stream.zig).
    try set(&msgs[n - 11], klipy_page, .{ .url = try alloc.dupe(u8, "demo:longgif"), .filename = try alloc.dupe(u8, klipy_file), .width = 400, .height = 240, .animated = true, .embed = true, .link = try alloc.dupe(u8, klipy_page) });
    // Anexos de áudio (o player de ui/audio_card.zig; os arquivos saem de
    // ui/audio_demo.zig na hora do play). O MP3 vem sem o tipo: a extensão basta.
    // Fora das posições das fotos, do vídeo e do GIF que buildHistory põe em todo
    // canal (5, 9, 12, 14, 23, 31) e da mensagem com o cartão do link (10).
    try set(&msgs[n - 15], pick("a demo nova 🎧", "the new demo 🎧"), .{ .url = try alloc.dupe(u8, "demo:audio:mp3"), .filename = try alloc.dupe(u8, audio_mp3), .size = 12_407 });
    try set(&msgs[n - 19], "", .{ .url = try alloc.dupe(u8, "demo:audio:wav"), .filename = try alloc.dupe(u8, audio_wav), .size = 132_344, .audio = true });
    try set(&msgs[n - 24], pick("gravei aqui, escuta", "recorded this, listen"), .{ .url = try alloc.dupe(u8, "demo:audio:ogg"), .filename = try alloc.dupe(u8, audio_ogg), .size = 158_000, .audio = true });
    try set(&msgs[n - 13], "", .{ .url = try alloc.dupe(u8, "demo:audio:flac"), .filename = try alloc.dupe(u8, audio_flac), .size = 96_174, .audio = true });
}

/// Os anexos de áudio da demonstração (QA_SUITE=midia).
pub const audio_mp3 = "arpejo-demo.mp3";
pub const audio_wav = "batida.wav";
pub const audio_ogg = "violao.ogg";
pub const audio_flac = "pad.flac";

/// #zig do primeiro servidor: respostas a mensagens sem texto, para a prévia
/// mostrar o ícone e o que a original tem (QA_SUITE=tema, qa_temas.zig).
pub const reply_preview_channel: Id = 500_010;
/// O arquivo sozinho da demonstração (a resposta a ele vem logo depois).
pub const reply_preview_file = "prototipo-do-tema.html";

/// Contando do fim: um arquivo só (8) respondido no 7; uma mensagem de voz (16)
/// respondida no 6; uma figurinha (21) no 11; a imagem da aurora (23, de todo
/// canal) no 13; e o cartão do bot (18, de todo canal) no 17. As duas não lidas
/// do fim ficam como estão (a contagem de menções delas não muda).
fn demoReplyPreviews(msgs: []types.Message) !void {
    const n = msgs.len;
    const only = struct {
        fn f(m: *types.Message, a: types.Attachment) !void {
            alloc.free(m.content);
            m.content = try alloc.dupe(u8, "");
            m.reply_to = 0;
            types.freeEmbeds(alloc, m.embeds);
            m.embeds = &.{};
            types.freeAttachments(alloc, m.attachments);
            const list = try alloc.alloc(types.Attachment, 1);
            list[0] = a;
            m.attachments = list;
        }
    }.f;
    var wave: [types.wave_bars]u8 = undefined;
    for (&wave, 0..) |*b, i| b.* = @intCast(60 + (i * 53) % 170);
    try only(&msgs[n - 8], .{ .url = try alloc.dupe(u8, "demo:file"), .filename = try alloc.dupe(u8, reply_preview_file), .size = 18_412 });
    try only(&msgs[n - 16], .{ .url = try alloc.dupe(u8, "demo:voice"), .filename = try alloc.dupe(u8, "voice-message.ogg"), .size = 7_300, .voice = true, .voice_ms = 3000, .wave = wave });
    try only(&msgs[n - 21], .{ .url = try alloc.dupe(u8, "demo:sticker:900401:0"), .filename = try alloc.dupe(u8, pick("bom dia", "good morning")), .width = 160, .height = 160 });
    const replies = [_]struct { back: usize, to: usize, text: []const u8, text_en: []const u8 }{
        .{ .back = 7, .to = 8, .text = "abri aqui no navegador, ficou muito bom 👀", .text_en = "opened it in the browser, looks great 👀" },
        .{ .back = 6, .to = 16, .text = "kkkk o finalzinho do áudio", .text_en = "lol the end of the audio" },
        .{ .back = 11, .to = 21, .text = "bom dia pra você também", .text_en = "good morning to you too" },
        .{ .back = 13, .to = 23, .text = "essa aurora é de onde?", .text_en = "where is this aurora from?" },
        .{ .back = 17, .to = 18, .text = "42 ms tá ótimo", .text_en = "42 ms is great" },
    };
    for (replies) |r| {
        const m = &msgs[n - r.back];
        alloc.free(m.content);
        m.content = try alloc.dupe(u8, pick(r.text, r.text_en));
        m.reply_to = msgs[n - r.to].id;
    }
}

/// Emoji personalizado no meio do texto, mensagens só de emoji (grandes) e
/// figurinhas. Passa pelo mesmo caminho do gateway de verdade.
fn demoEmojiMessages(msgs: []types.Message) !void {
    const n = msgs.len;
    const texts = [_]struct { back: usize, raw: []const u8, raw_en: []const u8 }{
        .{ .back = 2, .raw = "ficou muito bom <:larper:900101> o tema novo <:pepe_ok:900102>", .raw_en = "the new theme looks so good <:larper:900101> <:pepe_ok:900102>" },
        .{ .back = 4, .raw = "<:ziguana:900103> <a:festa:900104>", .raw_en = "<:ziguana:900103> <a:festa:900104>" },
        .{ .back = 6, .raw = "🔥🔥😂", .raw_en = "🔥🔥😂" },
    };
    for (texts) |t| {
        const m = &msgs[n - t.back];
        alloc.free(m.content);
        const raw = pick(t.raw, t.raw_en);
        m.content = try jsonx.simplifyContent(alloc, raw);
        m.raw = if (m.content.len != raw.len) try alloc.dupe(u8, raw) else "";
        m.reply_to = 0;
    }
    // Figurinhas: uma imagem e uma animada; a de Lottie só tem o nome.
    {
        const m = &msgs[n - 7];
        alloc.free(m.content);
        m.content = try alloc.dupe(u8, "");
        m.reply_to = 0;
        const list = try alloc.alloc(types.Attachment, 1);
        list[0] = .{ .url = try alloc.dupe(u8, "demo:sticker:900401:1"), .filename = try alloc.dupe(u8, pick("bom dia", "good morning")), .width = 160, .height = 160 };
        m.attachments = list;
    }
    {
        const m = &msgs[n - 8];
        alloc.free(m.content);
        m.content = try i18n.allocPrint(alloc, "[figurinha: {s}]", "[sticker: {s}]", .{"wumpus"});
        m.reply_to = 0;
    }
}

const phrases = [_][]const u8{
    "bom dia rapaziada ☀️",
    "alguém vai jogar hoje à noite?",
    "kkkkkkkkkkkkk",
    "olha o `ps aux` do vesktop: **1.28 GB** de RAM pra mandar mensagem 💀",
    "<@1000> viu isso aqui?",
    "acabei de atualizar pro zig 0.17 e quebrou tudo de novo 🙃",
    "mano o hyprland novo tá *muito* liso",
    "**finalmente** consegui compilar",
    "alguém tem um wallpaper bom aí? to cansado do meu",
    "isso é muito larper kkkk",
    "vou dormir, amanhã cedo tenho prova 😴",
    "tá, mas e o allocator? quem dá `free` nisso?",
    "manda o print",
    "que isso, ficou lindo demais 😍",
    "eu acho que o problema é o cache, tenta limpar com `rm -rf ~/.cache/zig` e compila de novo",
    "imagina um cliente de discord que abre em 200ms e gasta 30MB. seria o sonho né",
    "<@1005> tu usa qual tema no kitty?",
    "brabo",
    "sim",
    "não sei, mas confia",
    "joguei aquele jogo que tu falou, viciei demais. fiquei até 4 da manhã e nem vi o tempo passar, agora tô um zumbi no trabalho 🧟",
    "**urgente**: alguém tem carregador de notebook usb-c aí na sala?",
    "😂😂😂",
    "o segredo é dormir quando nada acontece. cpu em 0% parado é outro nível",
    "ok",
    "eu mudaria o raio das bordas pra uns 8px, fica mais moderno",
    "tô ouvindo lo-fi e programando, vibe perfeita ☕",
    "quem roubou meu energético da geladeira 😤",
    "amanhã tem call?",
    "fiz um script que troca as cores do sistema inteiro com o wallpaper, depois mando o repo",
    "<@1003> bora?",
    "pior que faz sentido",
    "vou testar aqui e já falo",
    "funcionou!!! 🎉",
    "o final da série é ||o cachorro era o vilão o tempo todo|| 😭",
    "~~não~~ sim, eu admito",
    "docs aqui: https://ziglang.org/documentation/master",
    "temas em KDL que mudam o layout inteiro? isso é *outro* nível",
};

/// As mesmas frases em inglês, na mesma ordem (o sorteio é pelo índice).
const phrases_en = [_][]const u8{
    "morning everyone ☀️",
    "anyone gaming tonight?",
    "LMAOOOOOOOOO",
    "look at vesktop's `ps aux`: **1.28 GB** of RAM just to send a message 💀",
    "<@1000> did you see this?",
    "just updated to zig 0.17 and everything broke again 🙃",
    "dude the new hyprland is *so* smooth",
    "**finally** got it to compile",
    "anyone got a good wallpaper? i'm sick of mine",
    "this is so larper lmao",
    "going to bed, got an exam early tomorrow 😴",
    "ok, but what about the allocator? who calls `free` on this?",
    "send a screenshot",
    "whoa, that looks way too good 😍",
    "i think the problem is the cache, try clearing it with `rm -rf ~/.cache/zig` and build again",
    "imagine a discord client that opens in 200ms and uses 30MB. that'd be the dream huh",
    "<@1005> which theme do you use in kitty?",
    "based",
    "yes",
    "no idea, but trust me",
    "played that game you told me about, got completely hooked. stayed up till 4am without noticing, now i'm a zombie at work 🧟",
    "**urgent**: anyone got a usb-c laptop charger in the room?",
    "😂😂😂",
    "the secret is sleeping when nothing's happening. 0% cpu when idle is next level",
    "ok",
    "i'd bump the border radius to like 8px, looks more modern",
    "listening to lo-fi and coding, perfect vibe ☕",
    "who stole my energy drink from the fridge 😤",
    "call tomorrow?",
    "wrote a script that recolors the whole system to match the wallpaper, i'll send the repo later",
    "<@1003> you in?",
    "annoyingly, that makes sense",
    "gonna test it here and get back to you",
    "it works!!! 🎉",
    "the show's ending is ||the dog was the villain the whole time|| 😭",
    "~~no~~ yes, i admit it",
    "docs here: https://ziglang.org/documentation/master",
    "KDL themes that change the whole layout? that's *next* level",
};

comptime {
    std.debug.assert(phrases.len == phrases_en.len);
}

fn phrase(i: usize) []const u8 {
    return if (i18n.en()) phrases_en[i] else phrases[i];
}
