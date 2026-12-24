//! Conexão real com o Discord: gateway (WebSocket) + REST, numa thread.
//! Implementa a mesma interface do gateway falso: recebe `Command` e entrega
//! `Event` no `Sink`, então o resto do app não sabe a diferença.
//!
//! Fala como o cliente web do Discord: zlib-stream com sufixo 00 00 FF FF,
//! RESUME, IDENTIFY de navegador e os cabeçalhos dele.
//!
//! Cuidados:
//!  - o token nunca vai para log, erro ou arquivo; é zerado ao sair;
//!  - sessão com RESUME (op 6): uma queda de rede não perde o estado nem as
//!    mensagens que chegaram durante a reconexão, como no cliente oficial;
//!  - gateway comprimido com zlib-stream, também como o cliente oficial;
//!  - uma requisição REST por vez, respeitando os cabeçalhos de rate limit;
//!  - reconexão com espera crescente; erros de autenticação não reconectam.
const std = @import("std");
const builtin = @import("builtin");
const sys = @import("../platform/sys.zig");
const c = @import("c");
const web = @import("web_client.zig");
const identidade = @import("identidade.zig");
const types = @import("../core/types.zig");
const ev = @import("../core/event.zig");
const Queue = @import("queue.zig").Queue;
const Sink = @import("fake_gateway.zig").Sink;
const nowMs = @import("fake_gateway.zig").nowMs;
/// Relógio da fila do teto: monotônico (o de parede pode andar para trás ou pular, e a
/// janela de 30 s do op 8 não pode encurtar por isso).
const monoMs = @import("fake_gateway.zig").monoMs;
const j = @import("jsonx.zig");
const moderacao = @import("../core/moderacao.zig");
const retry_mod = @import("retry.zig");
const rede_mudou = @import("rede_mudou.zig");
const Retry = retry_mod.Retry;
const timeline = @import("../platform/timeline.zig");
const i18n = @import("../ui/i18n.zig");
const image_uri = @import("../core/image_uri.zig");
const media_url = @import("media_url.zig");
const proxy = @import("proxy.zig");
const challenge = @import("challenge.zig");
const acao_conta = @import("../core/acao_conta.zig");
const captcha = @import("../core/captcha.zig");
const settings_proto = @import("settings_proto.zig");
const pastas_net = @import("pastas_net.zig");
const status_proto = @import("status_proto.zig");
const leitura = @import("../core/leitura.zig");
const read_json = @import("read_state_json.zig");
const cores_cargo = @import("../core/cores_cargo.zig");
const plataformas = @import("../core/plataformas.zig");
const voice_mod = @import("voice.zig");
const voz_movido = @import("voz_movido.zig");
const call_json = @import("call_json.zig");
const voice_info = @import("voice_info_json.zig");
const canal_oculto = @import("../core/canal_oculto.zig");
const thread_json = @import("thread_json.zig");
const user_json = @import("user_json.zig");
const face_json = @import("face_json.zig");
const gif_json = @import("gif_json.zig");
const enfeites_json = @import("enfeites_json.zig");
const member_ask = @import("member_ask.zig");
const member_search = @import("member_search.zig");
const envio_json = @import("envio_json.zig");
const envio = @import("../core/envio.zig");
const envio_limpo = @import("envio_limpo.zig");
const temporarios = @import("../platform/temporarios.zig");
const subida = @import("../core/subida.zig");
const salvas_sync = @import("../core/salvas_sync.zig");
const gw_budget = @import("gw_budget.zig");
const saida = @import("saida_servidor.zig");
const registro = @import("registro_rede.zig");
const insp = @import("../inspect/registros.zig");
const insp_curl = @import("../inspect/curl_insp.zig");
const limits_json = @import("limits_json.zig");
const historico_obs = @import("historico_obs.zig");
const debug_log = @import("../platform/debug_log.zig");
const secret_tool = @import("../platform/secret_tool.zig");
const conta_net = @import("conta_net.zig");
const conta_json = @import("conta_json.zig");
const mensagem_json = @import("mensagem_json.zig");
const servidor_admin_json = @import("servidor_admin_json.zig");
const seguranca_net = @import("seguranca_net.zig");
const seguranca = @import("../core/seguranca.zig");
const servidor_net = @import("servidor_net.zig");
const voz_eventos_net = @import("voz_eventos_net.zig");
const transmissao_net = @import("transmissao_net.zig");
const voz_eventos_json = @import("voz_eventos_json.zig");
const servidor = @import("../core/servidor.zig");
const social = @import("social.zig");
const dm_order = @import("../core/dm_order.zig");
const media_flags = @import("../core/media_flags.zig");
const audio_formato = @import("../core/audio_formato.zig");
const media_refresh = @import("../core/media_refresh.zig");
const stickers = @import("../core/stickers.zig");
const rpc_proto = @import("rpc_proto.zig");
const interaction = @import("../core/interaction.zig");
const Id = types.Id;
const Value = std.json.Value;

const alloc = std.heap.c_allocator;
const links = @import("../core/links.zig");
const entrada = @import("../core/entrada.zig");
const emoji_fav = @import("../core/emoji_favoritos.zig");
const denuncia = @import("../core/denuncia.zig");
/// A API e o gateway (fixos; no executável do QA, o Discord de mentira local).
const enderecos = @import("enderecos.zig");
/// Query do gateway: JSON + compressão zlib-stream (a mesma do cliente oficial).
const gateway_query = "v=10&encoding=json&compress=zlib-stream";
/// Identifica-se como o cliente web do Discord (UA, IDENTIFY e `X-Super-Properties`
/// saem do mesmo lugar: net/web_client.zig e net/identidade.zig).
const web_user_agent = web.user_agent;
const client_state_json =
    \\{"guild_hashes":{},"highest_last_message_id":"0","read_state_version":0,"user_guild_settings_version":-1,"user_settings_version":-1}
;

pub const Gateway = struct {
    commands: Queue(ev.Command),
    sink: Sink,
    token: [:0]u8,
    thread: ?*c.SDL_Thread = null,
    ws: ?*c.CURL = null,
    rest: ?*c.CURL = null,
    seq: ?i64 = null,
    hb_interval: i64 = 41250,
    next_hb: i64 = 0,
    hb_sent_at: i64 = 0,
    acked: bool = true,
    me: Id = 0,
    frame: std.ArrayList(u8) = .empty,
    stopping: bool = false,
    /// Pedido de encerrar visto também de dentro de uma transferência do
    /// libcurl (que pode levar até 180 s): o app fecha sem esperar.
    abort: std.atomic.Value(bool) = .init(false),
    /// Confirmações de leitura esperando a vez (core/leitura.zig).
    acks: leitura.AckQueue = .{},
    /// Fechando: até quando os últimos acks podem demorar (0 = não está).
    flush_until: i64 = 0,
    /// Call em andamento (dona da thread de voz).
    voice: ?*voice_mod.Voice = null,
    voice_guild: Id = 0,
    voice_channel: Id = 0,
    voice_mute: bool = false,
    voice_deaf: bool = false,
    /// Falso mudo / falso surdo: manda self_mute/self_deaf no op 4 sem desligar o áudio local.
    voice_fake_mute: bool = false,
    voice_fake_deaf: bool = false,
    /// A nossa câmera ligada na call (`self_video` no op 4; a conexão de voz manda o vídeo).
    voice_video: bool = false,
    voice_session: [128]u8 = @splat(0),
    voice_session_len: usize = 0,
    voice_endpoint: [256]u8 = @splat(0),
    voice_endpoint_len: usize = 0,
    voice_token: [256]u8 = @splat(0),
    voice_token_len: usize = 0,
    /// Volume individual por pessoa (0..2), mantido entre calls.
    voice_volumes: std.AutoHashMapUnmanaged(Id, f32) = .empty,
    /// "Tirar ruído" e "Igualar volume" por pessoa (mixer da call), para cada call nova.
    voice_dsp: std.AutoHashMapUnmanaged(Id, voice_mod.Dsp) = .empty,
    /// O último op 4 escrito, até o VOICE_STATE_UPDATE da conta confirmar que chegou.
    /// Escrito pouco antes de a conexão cair, pode ter se perdido: vai de novo no RESUMED.
    voice_unconfirmed: ?gw_budget.Voice = null,
    /// A thread de voz parou com 4014 (movido / servidor trocado): até
    /// quando espera o VOICE_SERVER_UPDATE novo antes de desistir.
    voice_wait_until: i64 = 0,
    /// Alguém nos moveu de canal há pouco: uma queda agora pede o canal de novo.
    voice_moved: voz_movido.Movido = .{},
    /// A call caiu por causa da rede (net/rede_mudou.zig): pede o canal de novo.
    voz_volta: rede_mudou.Volta = .{},
    rede: rede_mudou.Vigia = .{},
    /// A conexão morreu com a rede: a do REST, aberta pela mesma rede, também não serve.
    rede_morta: bool = false,
    /// Status escolhido (também vai no IDENTIFY de uma sessão nova).
    status: types.Status = .online,
    /// Status personalizado e o resto da conta (net/conta_net.zig).
    conta: conta_net.NetState = .{},
    /// Os servidores esperando o op 31 (os sons da mesa de sons do Discord).
    sons_op31: voz_eventos_net.Op31 = .{},
    /// A transmissão que estamos vendo e a conexão de voz dela (net/transmissao_net.zig).
    tr: transmissao_net.Estado = .{},
    /// O próximo pedido não repete sozinho nem com rate limit (pedido de amizade).
    no_retry: bool = false,
    /// Rich Presence: a atividade de agora, que vai junto com o status.
    presence: rpc_proto.Presence = .{},
    /// Cargo -> cor e posição, para a cor do nome de cada membro.
    role_info: std.AutoHashMapUnmanaged(Id, RoleInfo) = .empty,
    /// O apelido e a foto do servidor já mandados ao Store (net/face_json.zig).
    faces: face_json.Tracker = .{},
    /// Quem já tem membro conhecido ou pedido (op 8) em cada servidor (net/member_ask.zig).
    members_ask: member_ask.Asker = .{},
    /// Os últimos op 8 que saíram, com o número do `nonce`: um RATE_LIMITED devolve o
    /// pedido recusado para a fila (achado pelo nonce, ou o mais novo daquele servidor).
    /// Do tamanho da fila: um RESUMED que solta tudo de uma vez não sobrescreve nenhum.
    members_sent: [16]member_ask.Sent = @splat(.{}),
    /// O número do próximo op 8 (dos autores e da busca: o `nonce` diz qual é qual).
    members_seq: u32 = 0,
    /// A busca do `@` (op 8 com `query`, net/member_search.zig): o que a caixa quer, o que
    /// já veio e o que saiu. A fila e a janela são as do `outbox`.
    search: member_search.Searcher = .{},
    /// Última lista de membros pedida (op 14): repetida depois de um READY.
    sub_guild: Id = 0,
    sub_channel: Id = 0,
    sub_thread: Id = 0,
    /// Sessão do gateway, para o RESUME (op 6).
    session_id: [64]u8 = @splat(0),
    session_len: u8 = 0,
    resume_base: [192]u8 = @splat(0),
    resume_len: u8 = 0,
    /// Descompressão zlib-stream (o gateway manda binário comprimido).
    z: c.z_stream = std.mem.zeroes(c.z_stream),
    z_on: bool = false,
    zout: std.ArrayList(u8) = .empty,
    /// Rate limit do REST, lido dos cabeçalhos X-RateLimit-*.
    rate_until: i64 = 0,
    global_until: i64 = 0,
    /// `X-Audit-Log-Reason` do próximo pedido (moderação), já em URL.
    audit_reason: ?[:0]const u8 = null,
    /// Prazo do próximo pedido (interação com bot): uma espera de rate limit que passe
    /// dele desiste em vez de mandar atrasado (0 = sem prazo).
    deadline_ms: i64 = 0,
    /// `X-Context-Properties` do próximo pedido: de onde foi o clique numa
    /// relação (core/conta.zig `Origin.header`; net/conta_net.zig `context`).
    context_props: ?[:0]const u8 = null,
    /// Comandos que chegaram enquanto o gateway estava reconectando ou
    /// esperando rate limit. São enviados quando a conexão volta.
    pending: std.ArrayList(ev.Command) = .empty,
    /// Estrelas de GIF esperando o fim da volta do laço (`flushFavorites`).
    fav_batch: std.ArrayList(ev.GifFavorite) = .empty,
    /// A última cópia das configurações gerais (READY, USER_SETTINGS_PROTO_UPDATE,
    /// respostas do PATCH): as pastas gravam a partir dela (net/pastas_net.zig).
    settings1: pastas_net.Cache = .{},
    /// Comandos que vão pelo próprio gateway (op 3, 4, 14): só valem depois
    /// do READY/RESUMED (antes, o Discord fecha com 4003 e o pedido se perde).
    held: std.ArrayList(ev.Command) = .empty,
    /// O handshake acabou: dá para ler e escrever no WebSocket.
    ws_live: bool = false,
    /// O gateway já respondeu READY ou RESUMED nesta conexão.
    ws_ready: bool = false,
    ws_ready_ms: i64 = 0,
    /// Hash do token do IDENTIFY que abriu a sessão (net/retry.zig `tokenTrocado`): num
    /// 4004, diz se o token de agora é outro — o que o READY renovou no meio da sessão.
    token_apresentado: u64 = 0,
    /// 4004 seguidos com a API aceitando o token, sem um READY no meio (net/retry.zig
    /// `depois4004`).
    seguidos_4004: u8 = 0,
    /// Como a conexão acabou, visto de dentro de uma espera do REST.
    ws_end: ?End = null,
    servicing: bool = false,
    serviced_ms: i64 = 0,
    /// Sem HELLO até aqui: a conexão ficou muda, abre outra.
    hello_until: i64 = 0,
    /// Último bloqueio longo avisado (para não repetir o aviso a cada comando).
    block_noticed: i64 = 0,
    /// Quando o pacote em andamento começou e acabou de chegar e de descomprimir
    /// (--stats: a linha do tempo só sabe que era o READY depois de ler).
    frame_t0: u64 = 0,
    frame_t1: u64 = 0,
    frame_t2: u64 = 0,
    frame_len: usize = 0,
    /// Acorda o poll do gateway quando chega comando (leitura, escrita).
    wake: sys.Wake = .{},
    /// Teto de envio do WebSocket (net/gw_budget.zig): op 3, 4 e 14 esperam vez
    /// aqui; heartbeat, IDENTIFY e RESUME passam direto.
    outbox: gw_budget.Outbox = .{},
    /// Já avisou no registro que a fila está esperando o teto (uma vez por aperto).
    outbox_noted: bool = false,
    /// Envio de mensagem: o 429 volta para quem pediu em vez de esperar e tentar
    /// de novo (vira a contagem do modo lento na caixa de texto).
    pass_429: bool = false,
    /// O próximo pedido é a repetição de um que deu captcha: leva estas linhas
    /// (`X-Captcha-Key` e cia., core/captcha.zig), uma vez.
    captcha_linhas: ?[]const ?[:0]const u8 = null,
    /// Quem fez o próximo pedido trata o captcha dele (convite, amizade): o desafio fica em
    /// `desafio` em vez de virar o "repetir" genérico.
    captcha_proprio: bool = false,
    /// O desafio do último pedido com `captcha_proprio` que deu captcha (de quem pegar).
    desafio: ?captcha.Desafio = null,
    /// O pedido que deu captcha e espera a pessoa resolver para sair de novo (um por vez).
    repetir: ?Repetir = null,
    /// O último `requestEx`: se o pedido chegou a sair (sem resposta, pode ter chegado ao
    /// Discord) e, largado por um bloqueio longo do rate limit, quanto falta para ele acabar.
    ultimo_pedido: struct { saiu: bool = false, bloqueio_ms: u32 = 0 } = .{},
    repetir_seq: u32 = 0,
    /// Segurança da conta (net/seguranca_net.zig): o pedido que espera a autenticação.
    seguranca: seguranca_net.NetState = .{},
    /// O próximo pedido é a repetição de um que pediu autenticação: leva esta linha
    /// (`X-Discord-MFA-Authorization`, core/seguranca.zig), uma vez.
    mfa_linha: ?[:0]const u8 = null,

    pub fn start(g: *Gateway) !void {
        g.wake = sys.Wake.open();
        g.commands.wake_fd = g.wake.write;
        g.thread = c.SDL_CreateThread(threadMain, "discord", g) orelse {
            g.closeWakePipe();
            return error.SdlThread;
        };
    }

    fn closeWakePipe(g: *Gateway) void {
        g.commands.wake_fd = sys.no_socket;
        g.wake.close();
    }

    pub fn stop(g: *Gateway) void {
        g.abort.store(true, .release);
        g.commands.push(.shutdown);
        if (g.thread) |t| c.SDL_WaitThread(t, null);
        g.closeWakePipe();
        g.stopVoice();
        std.crypto.secureZero(u8, g.token);
        alloc.free(g.token);
        @memset(&g.session_id, 0);
        @memset(&g.resume_base, 0);
        for (g.pending.items) |cmd| g.dropCommand(cmd);
        g.pending.deinit(alloc);
        for (g.held.items) |cmd| freeCommand(cmd);
        g.held.deinit(alloc);
        g.presence.deinit(alloc);
        g.frame.deinit(alloc);
        g.zout.deinit(alloc);
        g.role_info.deinit(alloc);
        g.faces.deinit(alloc);
        g.members_ask.deinit(alloc);
        g.voice_volumes.deinit(alloc);
        g.voice_dsp.deinit(alloc);
        g.acks.deinit(alloc);
        g.conta.deinit();
        g.sons_op31.deinit();
        for (g.fav_batch.items) |f| freeCommand(.{ .gif_favorite = f });
        g.fav_batch.deinit(alloc);
        g.settings1.deinit();
        if (g.desafio) |d| d.deinit(alloc);
        g.desafio = null;
        if (g.repetir) |r| r.deinit();
        g.repetir = null;
        g.seguranca.deinit();
    }

    /// Um pedido guardado para repetir depois do captcha (o método é uma constante).
    /// `envio`: era o POST de uma mensagem nossa (quem espera a confirmação fica sabendo de
    /// como acabou: aceito, recusado ou largado).
    const Repetir = struct {
        id: u32,
        method: [:0]const u8,
        path: []u8,
        body: ?[]u8,
        context: ?[:0]const u8,
        envio: ?struct { channel: Id, nonce: u64 } = null,

        fn deinit(r: Repetir) void {
            alloc.free(r.path);
            if (r.body) |b| {
                std.crypto.secureZero(u8, b);
                alloc.free(b);
            }
        }
    };

    /// O desafio do último pedido com `captcha_proprio` (uma vez).
    pub fn takeDesafio(g: *Gateway) ?captcha.Desafio {
        const d = g.desafio orelse return null;
        g.desafio = null;
        return d;
    }

    /// Guarda o desafio de uma resposta: de quem pediu (`proprio`) ou, num pedido que
    /// muda algo e sai de um clique, o pedido inteiro para repetir quando a pessoa resolver.
    fn guardarDesafio(g: *Gateway, proprio: bool, repeticao: bool, method: [:0]const u8, path: []const u8, body: ?[]const u8, multipart: bool, context: ?[:0]const u8, resp: *const Response) void {
        if (resp.status < 400) return;
        const d = captcha.ler(alloc, resp.status, resp.body.items) orelse return;
        if (proprio) {
            if (g.desafio) |old| old.deinit(alloc);
            g.desafio = d;
            return;
        }
        // A própria repetição que levou outro captcha, arquivo (não dá para mandar de novo
        // daqui) ou pedido automático: fica o erro de quem pediu.
        if (repeticao or multipart or !captcha.repetivel(method, path)) return d.deinit(alloc);
        const path_copy = alloc.dupe(u8, path) catch return d.deinit(alloc);
        const body_copy: ?[]u8 = if (body) |b| alloc.dupe(u8, b) catch {
            alloc.free(path_copy);
            return d.deinit(alloc);
        } else null;
        const rota = alloc.dupe(u8, path[0 .. std.mem.indexOfScalar(u8, path, '?') orelse path.len]) catch "";
        if (g.repetir) |old| {
            // Um captcha novo toma o lugar: o envio que esperava o de antes não sai mais.
            g.largarEnvio(old);
            old.deinit();
        }
        g.repetir_seq +%= 1;
        g.repetir = .{ .id = g.repetir_seq, .method = method, .path = path_copy, .body = body_copy, .context = context };
        g.emit(.{ .captcha = .{ .alvo = .{ .repetir = g.repetir_seq }, .desafio = d, .rota = rota } });
    }

    /// A resposta do captcha voltou da interface: o mesmo pedido sai de novo, uma vez, com
    /// os cabeçalhos dela. Sem resposta (a pessoa cancelou), só larga o que estava guardado.
    fn captchaRetry(g: *Gateway, r: captcha.Resposta) void {
        const chave = r.chave orelse {
            if (r.alvo == .repetir) if (g.repetir) |rp| if (rp.id == r.alvo.repetir) {
                g.largarEnvio(rp);
                rp.deinit();
                g.repetir = null;
            };
            if (r.alvo == .seguranca) seguranca_net.captchaCancel(g, r.alvo.seguranca);
            return;
        };
        var linhas: captcha.Linhas = .{};
        defer linhas.limpar();
        const hs = captcha.cabecalhos(&linhas, &r.desafio, chave.slice()) orelse {
            g.notice("a resposta do captcha não pode ir no pedido", "the captcha answer can't go in the request", .{});
            if (r.alvo == .repetir) if (g.repetir) |rp| if (rp.id == r.alvo.repetir) {
                g.largarEnvio(rp);
                rp.deinit();
                g.repetir = null;
            };
            return;
        };
        switch (r.alvo) {
            .convite => |code| g.joinInvite(code, hs),
            .amizade => |a| conta_net.friendRequest(g, a.user, a.from, hs),
            .amizade_nome => |body| conta_net.friendByName(g, body, hs),
            .seguranca => |id| seguranca_net.captchaRetry(g, id, hs),
            .repetir => |id| {
                const rp = g.repetir orelse return g.notice("o pedido do captcha já tinha sido largado", "the request for that captcha was already dropped", .{});
                if (rp.id != id) return g.notice("o pedido do captcha já tinha sido largado", "the request for that captcha was already dropped", .{});
                g.repetir = null;
                defer rp.deinit();
                g.captcha_linhas = hs;
                g.context_props = rp.context;
                var resp = g.request(rp.method, rp.path, rp.body) orelse {
                    if (rp.envio) |e| g.emit(.{ .send_failed = .{ .channel = e.channel, .nonce = e.nonce, .saiu = g.ultimo_pedido.saiu } });
                    return;
                };
                defer resp.body.deinit(alloc);
                if (resp.status >= 300) {
                    // O mesmo pedido levou outro captcha (não fica guardado de novo): nada saiu.
                    if (rp.envio) |e| g.emit(.{ .send_failed = .{ .channel = e.channel, .nonce = e.nonce, .status = @intCast(std.math.clamp(resp.status, 0, 999)), .code = codigoErro(&resp), .saiu = true, .captcha = if (captcha.ler(alloc, resp.status, resp.body.items)) |d| blk: {
                        d.deinit(alloc);
                        break :blk .desistiu;
                    } else .nao, .retry_ms = resp.retry_ms } });
                    return g.noticeHttp(i18n.tr("o Discord recusou depois da verificação", "Discord refused it after the check"), &resp);
                }
                if (rp.envio) |e| g.emit(.{ .message_posted = .{ .channel = e.channel, .nonce = e.nonce } });
                g.notice("feito: o Discord aceitou depois da verificação", "done: Discord accepted it after the check", .{});
            },
        }
    }

    /// O pedido guardado para o captcha vai embora sem sair: se era o envio de uma
    /// mensagem nossa, quem espera fica sabendo que nada saiu.
    fn largarEnvio(g: *Gateway, rp: Repetir) void {
        const e = rp.envio orelse return;
        g.emit(.{ .send_failed = .{ .channel = e.channel, .nonce = e.nonce, .captcha = .desistiu } });
    }

    /// POST /invites/{code}. `captcha_hs`: a repetição depois do captcha.
    fn joinInvite(g: *Gateway, code: links.InviteCode, captcha_hs: ?[]const ?[:0]const u8) void {
        const failed: ev.Event = .{ .invite_joined = .{ .code = code, .status = .failed } };
        var body_buf: [128]u8 = undefined;
        var path_buf: [96]u8 = undefined;
        const body = std.fmt.bufPrint(&body_buf, "{{\"session_id\":\"{s}\"}}", .{std.mem.sliceTo(&g.session_id, 0)}) catch return g.emit(failed);
        const path = std.fmt.bufPrint(&path_buf, "/v9/invites/{s}", .{code.slice()}) catch return g.emit(failed);
        g.captcha_proprio = true;
        g.captcha_linhas = captcha_hs;
        var resp = g.request("POST", path, body) orelse return g.emit(failed);
        defer resp.body.deinit(alloc);
        // Captcha (na primeira vez): a interface abre a janelinha e manda de volta a
        // resposta; o erro só aparece se a pessoa desistir.
        if (g.takeDesafio()) |d| {
            if (captcha_hs == null) return g.emit(.{ .captcha = .{ .alvo = .{ .convite = code }, .desafio = d } });
            d.deinit(alloc);
        }
        g.inviteJoined(code, &resp) catch g.emit(failed);
    }

    pub fn settingsCache(g: *Gateway) *pastas_net.Cache {
        return &g.settings1;
    }

    const RoleInfo = struct { color: u32, pos: i64 };

    fn canResume(g: *const Gateway) bool {
        return g.session_len > 0 and g.seq != null;
    }

    fn clearSession(g: *Gateway) void {
        g.session_len = 0;
        @memset(&g.session_id, 0);
        g.resume_len = 0;
        @memset(&g.resume_base, 0);
        g.seq = null;
    }

    pub fn emit(g: *Gateway, e: ev.Event) void {
        g.sink.push(g.sink.ctx, e);
    }

    /// Aviso para a interface, nos dois idiomas.
    pub fn notice(g: *Gateway, comptime pt: []const u8, comptime en: []const u8, args: anytype) void {
        const s = i18n.allocPrint(alloc, pt, en, args) catch return;
        g.emit(.{ .notice = s });
    }

    fn threadMain(data: ?*anyopaque) callconv(.c) c_int {
        const g: *Gateway = @ptrCast(@alignCast(data.?));
        g.run();
        return 0;
    }

    fn run(g: *Gateway) void {
        timeline.mark(.gateway);
        // Aqui, não na thread da UI: carregar o OpenSSL leva dezenas de ms.
        @import("../ui/images.zig").curlGlobalInit();
        timeline.mark(.curl);
        // Os cookies desta conta, o build do cliente web e uma sessão de uso nova.
        identidade.comecar(g.token);
        g.rest = c.curl_easy_init();
        if (g.rest) |r| sys.curlTls(r);
        defer if (g.rest) |h| c.curl_easy_cleanup(h);
        var retry: Retry = .{};
        var prng = std.Random.DefaultPrng.init(@bitCast(nowMs()));
        const random = prng.random();
        while (!g.stopping) {
            // Com sessão válida o cliente oficial mostra "reconectando", não
            // "conectando": ele está retomando uma sessão, não abrindo outra.
            g.emit(.{ .status = if (g.canResume()) .reconnecting else .connecting });
            var result = g.session();
            g.ws_live = false;
            if (g.ws) |h| {
                c.curl_easy_cleanup(h);
                g.ws = null;
            }
            if (g.stopping) break;
            // Fora do socket (já fechado): a pergunta à API não roda de dentro do serviceWs.
            if (result == .token_em_duvida) result = g.decide4004();
            if (g.rede_morta) g.novoRest();
            const lived: ?i64 = if (g.ws_ready) nowMs() - g.ws_ready_ms else null;
            g.ws_ready = false;
            retry.sessionEnded(lived);
            // Recusa de vez (4004, 4010-4014): não há tentativa nenhuma depois, e o aviso de
            // "vou tentar com mais calma" tomaria o lugar do motivo na tela de entrada.
            if (retry.justStartedFlapping() and lived != null and result != .fatal) g.notice("a conexão está caindo logo depois de conectar; vou tentar com mais calma", "the connection keeps dropping right after connecting; retrying more slowly", .{});
            switch (result) {
                .fatal => {
                    g.emit(.{ .status = .failed });
                    // Não há mais para onde mandar os comandos pendentes.
                    for (g.pending.items) |cmd| g.dropCommand(cmd);
                    g.pending.clearRetainingCapacity();
                    g.held.clearRetainingCapacity();
                    g.outbox.clear();
                    g.dropFavorites();
                    // Fica só atendendo o encerramento.
                    var cmds: std.ArrayList(ev.Command) = .empty;
                    defer cmds.deinit(alloc);
                    while (!g.stopping) {
                        g.commands.waitDrain(&cmds, 1000);
                        for (cmds.items) |cmd| if (cmd == .shutdown) {
                            g.stopping = true;
                        } else g.dropCommand(cmd);
                        cmds.clearRetainingCapacity();
                    }
                    break;
                },
                .retry => {
                    g.emit(.{ .status = .reconnecting });
                    const proxy_gen = proxy.generation();
                    const rede_nova = g.esperaRede(enderecos.espera(retry.next(random)));
                    // Proxy novo, ou a rede mudou ou voltou: as esperas começam de novo do mínimo.
                    if (rede_nova or proxy.generation() != proxy_gen) retry = .{};
                },
                .reconnect => {
                    g.emit(.{ .status = .reconnecting });
                    // O Discord pediu depois de uma sessão estável: volta logo. Caindo sem parar:
                    // nada de um IDENTIFY por segundo.
                    if (g.esperaRede(enderecos.espera(if (retry.fresh) 1000 + random.uintLessThan(u32, 500) else retry.next(random)))) retry = .{};
                },
                .new_session => {
                    // Sessão inválida/expirada: o Discord manda esperar de
                    // 1 a 5 segundos antes de abrir uma nova.
                    g.clearSession();
                    g.emit(.{ .status = .reconnecting });
                    g.sleepServing(enderecos.espera(1000 + random.uintLessThan(u32, 4000) + (if (retry.fresh) 0 else retry.next(random))));
                },
                // Já decidido acima (`decide4004`).
                .token_em_duvida => unreachable,
            }
        }
        g.flushAcksOnExit();
    }

    /// Um 4004 que nem a troca de senha nem a renovação do token explicam: a API diz se o
    /// token de agora morreu (GET /users/@me). Só o 401 dela esquece a conta; com o token
    /// vivo, sessão nova, e depois de `retry_mod.max_4004` seguidos o app para sem esquecer.
    fn decide4004(g: *Gateway) End {
        const api: retry_mod.Api4004 = if (g.request("GET", "/users/@me", null)) |resp| r: {
            var rr = resp;
            defer rr.body.deinit(alloc);
            break :r switch (rr.status) {
                200...299 => .vivo,
                401 => .morto,
                else => .sem_resposta,
            };
        } else .sem_resposta;
        const depois = retry_mod.depois4004(api, g.seguidos_4004);
        if (debug_log.isOn()) std.log.info("gateway: 4004 sem troca de token; a API diz {t} (4004 seguidos antes deste: {d}): {t}", .{ api, g.seguidos_4004, depois });
        switch (depois) {
            .esquece => {
                g.emit(.{ .status = .rejected });
                g.notice("token inválido ou expirado (4004). Atualize o token e reinicie.", "invalid or expired token (4004). Update the token and restart.", .{});
                return .fatal;
            },
            .sessao_nova => {
                g.seguidos_4004 += 1;
                return .new_session;
            },
            .desiste => {
                g.notice("o Discord recusou a conexão {d} vezes seguidas (4004), mas o token ainda vale: a conta continua guardada. Tente entrar de novo daqui a pouco.", "Discord refused the connection {d} times in a row (4004), but the token still works: the account stays saved. Try signing in again in a while.", .{retry_mod.max_4004});
                return .fatal;
            },
        }
    }

    /// Monta a URL do gateway com a query que o cliente oficial usa.
    fn gatewayUrl(buf: []u8, base: []const u8) ?[:0]const u8 {
        const b = std.mem.trimEnd(u8, base, "/");
        const sep: []const u8 = if (std.mem.indexOfScalar(u8, b, '?')) |_| "&" else "/?";
        return std.fmt.bufPrintSentinel(buf, "{s}{s}{s}", .{ b, sep, gateway_query }, 0) catch null;
    }

    /// Espera atendendo comandos (para não perder o pedido de encerrar). Trocar o
    /// proxy do Discord encerra a espera: a próxima tentativa já vai por ele.
    fn sleepServing(g: *Gateway, ms: u32) void {
        const until = nowMs() + ms;
        const proxy_gen = proxy.generation();
        var cmds: std.ArrayList(ev.Command) = .empty;
        defer cmds.deinit(alloc);
        while (!g.stopping and nowMs() < until and proxy.generation() == proxy_gen) {
            g.commands.waitDrain(&cmds, 200);
            for (cmds.items) |cmd| switch (cmd) {
                .shutdown => g.stopping = true,
                // Mudo/surdo apertado com a conexão caída: vale já para a voz (o op 4 espera).
                .voice_flags => |f| {
                    g.applyVoiceFlags(f);
                    g.pending.append(alloc, cmd) catch freeCommand(cmd);
                },
                else => g.pending.append(alloc, cmd) catch freeCommand(cmd),
            };
            cmds.clearRetainingCapacity();
            // Uma espera de rate limit não pode deixar o gateway surdo.
            g.serviceWs();
        }
    }

    /// A espera entre duas tentativas de conectar. Acaba antes (true) quando a rede do
    /// computador muda ou volta: a VPN trocou, e não faz sentido esperar até um minuto.
    fn esperaRede(g: *Gateway, ms: u32) bool {
        const until = nowMs() + ms;
        const proxy_gen = proxy.generation();
        while (!g.stopping and proxy.generation() == proxy_gen) {
            const falta = until - nowMs();
            if (falta <= 0) break;
            g.sleepServing(@intCast(@min(falta, rede_mudou.intervalo_ms)));
            if (g.rede.passo(nowMs()) != .nada) {
                g.novoRest();
                return true;
            }
        }
        return false;
    }

    /// Larga as conexões guardadas do REST: um pedido por uma que morreu com a rede de antes
    /// só falhava no limite de 20 s. Só fora de um pedido.
    fn novoRest(g: *Gateway) void {
        g.rede_morta = false;
        _ = rede_mudou.geracao.fetchAdd(1, .release);
        if (g.rest) |h| c.curl_easy_cleanup(h);
        g.rest = c.curl_easy_init();
        if (g.rest) |h| sys.curlTls(h);
    }

    /// Executa o que ficou na fila durante a reconexão/rate limit.
    fn runPending(g: *Gateway) ?End {
        while (g.pending.items.len > 0) {
            const cmd = g.pending.orderedRemove(0);
            if (cmd == .shutdown) {
                g.stopping = true;
                return .reconnect;
            }
            g.execute(cmd);
            if (g.stopping) return .reconnect;
        }
        return null;
    }

    /// Comando que não vai mais ser executado. Quem espera resposta fica sabendo.
    fn dropCommand(g: *Gateway, cmd: ev.Command) void {
        switch (cmd) {
            .send_message => |m| g.emit(.{ .send_failed = .{ .channel = m.channel, .nonce = m.nonce } }),
            .send_voice => |v| g.emit(.{ .send_failed = .{ .channel = v.channel, .nonce = v.nonce } }),
            .salvas => |p| g.emit(.{ .salvas = switch (p) {
                .buscar => .{ .lista = .{ .ok = false } },
                .por => |x| .{ .feito = .{ .message = x.message, .ok = false } },
                .tirar => |x| .{ .feito = .{ .message = x.message, .ok = false } },
            } }),
            .fetch_history => |fh| g.emit(.{ .history = .{ .channel = fh.channel, .messages = &.{} } }),
            .search_messages => |s| g.emit(.{ .search_results = .{ .req = s.req, .status = .failed } }),
            .fetch_older => |o| g.emit(.{ .history = .{ .channel = o.channel, .messages = &.{}, .older = true } }),
            .fetch_around => |o| g.emit(.{ .history = .{ .channel = o.channel, .messages = &.{}, .around = true } }),
            .fetch_newer => |o| g.emit(.{ .history = .{ .channel = o.channel, .messages = &.{}, .newer = true } }),
            .fetch_pins => |ch| g.emit(.{ .pins = .{ .channel = ch, .messages = &.{}, .ok = false } }),
            .fetch_more_pins => |mp| g.emit(.{ .pins = .{ .channel = mp.channel, .messages = &.{}, .ok = false, .older = true } }),
            .fetch_people => |fp| g.emit(.{ .people_page = .{ .req = fp.req, .ok = false } }),
            .gif_search => |q| g.emit(.{ .gifs = .{ .req = q.req, .ok = false } }),
            .gif_favorites => |req| g.emit(.{ .gifs = .{ .req = req, .favorites = true, .ok = false } }),
            .gif_favorite => |f| g.emit(.{ .gifs = .{ .req = f.req, .favorites = true, .ok = false } }),
            .folders => |f| g.emit(.{ .folders_saved = .{ .seq = f.seq, .ok = false } }),
            .refresh_urls => g.emit(.{ .urls_refreshed = &.{} }),
            .fetch_sticker_packs => g.emit(.{ .sticker_packs = .{ .ok = false } }),
            .fetch_invite => |code| g.emit(.{ .invite = .{ .code = code, .invite = .{ .state = .failed } } }),
            .join_invite => |code| g.emit(.{ .invite_joined = .{ .code = code, .status = .failed } }),
            .create_invite => |ci| g.emit(.{ .invite_created = .{ .req = ci.req, .status = .failed } }),
            .moderate => |m| g.emit(.{ .moderated = .{ .req = m.req, .guild = m.guild, .user = m.user, .acao = m.acao, .ok = false } }),
            .fetch_bans => |fb| g.emit(.{ .bans = .{ .req = fb.req, .guild = fb.guild, .ok = false } }),
            .fetch_threads => |ft| g.emit(.{ .threads_page = .{ .channel = ft.channel, .archived = ft.archived, .private = ft.private, .failed = true } }),
            .entrada => |e| g.emit(.{ .entrada = entrada.dropped(e) }),
            .emoji_fav => |e| g.emit(.{ .emoji_favs = .{ .req = emoji_fav.reqOf(e), .ok = false } }),
            .denuncia => |e| g.emit(.{ .denuncia = denuncia.dropped(e) }),
            .extras => |x| if (@import("../core/extras.zig").dropped(x)) |e| g.emit(.{ .extras = e }),
            .servidor => |sc| g.emit(.{ .servidor = servidor_net.dropped(sc) }),
            .seguranca => |sc| g.emit(.{ .seguranca = .{ .feito = .{ .op = sc.op(), .ok = false } } }),
            .voz_eventos => |vc| if (voz_eventos_net.dropped(vc)) |e| g.emit(.{ .voz_eventos = e }),
            // A nossa transmissão pedida sem gateway: a tela conta que não deu.
            .transmissao => |tc| switch (tc) {
                .transmitir => g.emit(.{ .transmissao = .{ .nossa = .{ .s = .acabou, .motivo = .caiu } } }),
                // A miniatura não veio: a prévia pode pedir de novo mais tarde.
                .miniatura => |a| g.emit(.{ .transmissao = .{ .miniatura = .{ .alvo = a, .url = null, .ms = nowMs() } } }),
                else => {},
            },
            .search_members => |q| if (q.len > 0) g.emit(.{ .member_search = .{ .q = q, .result = .dropped } }),
            .interaction => |ic| switch (ic) {
                .send => |s| g.emit(.{ .interaction = .{ .failed = .{ .nonce = s.nonce } } }),
                .fetch_commands => |sc| g.emit(.{ .interaction = .{ .commands = .{ .key = sc.key(), .index = null } } }),
            },
            else => {},
        }
        freeCommand(cmd);
    }

    /// Lê o que chegou no WebSocket e cuida do heartbeat. Também roda de dentro
    /// das esperas do REST (upload, rate limit): o gateway não fica surdo.
    fn serviceWs(g: *Gateway) void {
        if (!g.ws_live or g.servicing or g.ws_end != null) return;
        const h = g.ws orelse return;
        g.servicing = true;
        defer g.servicing = false;
        var buf: [64 * 1024]u8 = undefined;
        while (true) {
            var got: usize = 0;
            var meta: [*c]const c.struct_curl_ws_frame = null;
            const rc = c.curl_ws_recv(h, &buf, buf.len, &got, &meta);
            if (rc == c.CURLE_AGAIN) break;
            if (rc != c.CURLE_OK) {
                g.rede_morta = true;
                g.ws_end = .retry;
                return;
            }
            if (meta == null) break;
            if (meta.*.flags & c.CURLWS_CLOSE != 0) {
                const code: u16 = if (got >= 2) (@as(u16, buf[0]) << 8) | buf[1] else 0;
                // O código e o motivo que o Discord deu, e em que pé estava a sessão: sem
                // isso, um "deslogou logo depois de entrar" não tinha por onde começar (#62).
                if (debug_log.isOn()) {
                    const motivo = if (got > 2) buf[2..@min(got, 2 + 120)] else "";
                    std.log.info("gateway: o Discord fechou com {d} ({s}), {s}; token {s} desde o IDENTIFY", .{
                        code,
                        motivo,
                        if (g.ws_ready) "depois do READY ou RESUMED" else "antes do READY",
                        if (retry_mod.tokenTrocado(g.token_apresentado, g.token)) "renovado" else "o mesmo",
                    });
                }
                g.ws_end = g.onClose(code);
                return;
            }
            // Ping/pong são tratados pelo libcurl; não são payload do gateway.
            if (meta.*.flags & (c.CURLWS_PING | c.CURLWS_PONG) != 0) continue;
            if (got > 0) {
                if (g.frame.items.len == 0) g.frame_t0 = timeline.now();
                g.frame.appendSlice(alloc, buf[0..got]) catch {
                    g.ws_end = .retry;
                    return;
                };
            }
            if (meta.*.bytesleft == 0 and meta.*.flags & c.CURLWS_CONT == 0) {
                // O Discord fecha cada payload com 00 00 FF FF. Se ainda
                // não veio, guarda o pedaço e espera o resto.
                if (g.inflateFrame()) |e| {
                    g.ws_end = e;
                    return;
                }
            }
        }
        const now = nowMs();
        if (g.next_hb == std.math.maxInt(i64)) {
            if (now >= g.hello_until) g.ws_end = .retry;
        } else if (now >= g.next_hb or (g.ws_ready and !g.acked and now - g.hb_sent_at >= ack_max_ms)) {
            if (!g.acked) {
                g.rede_morta = true;
                g.ws_end = .reconnect; // conexão "zumbi"
                return;
            }
            g.heartbeat();
        }
        g.usoTick();
        // O que esperava o teto de envio e já tem vez.
        g.flushOutbox();
    }

    /// Um heartbeat sem resposta há tanto tempo: a conexão morreu, sem esperar o próximo
    /// (são ~41 s entre eles).
    const ack_max_ms: i64 = 20_000;

    const End = enum {
        /// Falha passageira (rede, 429...): tenta de novo com espera crescente.
        retry,
        /// O socket caiu: volta já e tenta RESUME.
        reconnect,
        /// Sessão inválida/expirada: espera 1–5 s e faz um IDENTIFY novo.
        new_session,
        /// Token errado ou conexão recusada: não adianta insistir.
        fatal,
        /// 4004 sem explicação: quem decide é a API (`decide4004`), já com o socket fechado.
        token_em_duvida,
    };

    fn session(g: *Gateway) End {
        // A compressão é por conexão: começa um stream zlib novo a cada uma.
        if (g.z_on) {
            _ = c.inflateEnd(&g.z);
            g.z_on = false;
        }
        g.z = std.mem.zeroes(c.z_stream);
        // MAX_WBITS + 32 = aceita zlib e gzip.
        if (c.inflateInit2_(&g.z, c.MAX_WBITS + 32, c.ZLIB_VERSION, @sizeOf(c.z_stream)) != c.Z_OK) return .retry;
        g.z_on = true;
        defer {
            _ = c.inflateEnd(&g.z);
            g.z_on = false;
        }

        const h = c.curl_easy_init() orelse return .retry;
        sys.curlTlsWebSocket(h);
        g.ws = h;
        var url_buf: [512]u8 = undefined;
        const base = if (g.resume_len > 0) g.resume_base[0..@as(usize, g.resume_len)] else enderecos.gateway();
        const url = gatewayUrl(&url_buf, base) orelse return .retry;
        _ = c.curl_easy_setopt(h, c.CURLOPT_URL, url.ptr);
        _ = c.curl_easy_setopt(h, c.CURLOPT_CONNECT_ONLY, @as(c_long, 2));
        _ = c.curl_easy_setopt(h, c.CURLOPT_USERAGENT, web_user_agent.ptr);
        _ = c.curl_easy_setopt(h, c.CURLOPT_CONNECTTIMEOUT, @as(c_long, 15));
        // A rede que some sem avisar (a VPN trocou de servidor com o mesmo endereço): o sistema
        // confere a conexão calada e a derruba em ~30 s. (Um curl sem o KEEPCNT só o ignora.)
        _ = c.curl_easy_setopt(h, c.CURLOPT_TCP_KEEPALIVE, @as(c_long, 1));
        _ = c.curl_easy_setopt(h, c.CURLOPT_TCP_KEEPIDLE, @as(c_long, 15));
        _ = c.curl_easy_setopt(h, c.CURLOPT_TCP_KEEPINTVL, @as(c_long, 5));
        if (@hasDecl(c, "CURLOPT_TCP_KEEPCNT")) _ = c.curl_easy_setopt(h, c.CURLOPT_TCP_KEEPCNT, @as(c_long, 3));
        // Navegador manda Origin também no handshake do WebSocket.
        {
            var hs_headers: ?*c.struct_curl_slist = null;
            hs_headers = c.curl_slist_append(hs_headers, "Origin: https://discord.com");
            defer if (hs_headers) |list| c.curl_slist_free_all(list);
            if (hs_headers) |list| _ = c.curl_easy_setopt(h, c.CURLOPT_HTTPHEADER, list);
            _ = c.curl_easy_setopt(h, c.CURLOPT_PROTOCOLS_STR, enderecos.protocolosWs());
            _ = c.curl_easy_setopt(h, c.CURLOPT_REDIR_PROTOCOLS_STR, enderecos.protocolosWs());
            const via_proxy = useProxy(h);
            g.abortable(h);
            const rc = c.curl_easy_perform(h);
            if (rc != c.CURLE_OK) {
                // Nem abriu: a tela de entrada diz o porquê e oferece o proxy.
                if (!g.stopping) if (proxy.classify(@intCast(rc), via_proxy)) |why| {
                    if (debug_log.isOn()) std.log.info("gateway: não conectou ({t}{s}): {s}", .{ why, if (via_proxy) ", pelo proxy" else "", c.curl_easy_strerror(rc) });
                    g.emit(.{ .net_fail = why });
                };
                return .retry;
            }
        }
        timeline.mark(.websocket);
        var sock: sys.Socket = sys.no_socket;
        _ = c.curl_easy_getinfo(h, c.CURLINFO_ACTIVESOCKET, &sock);
        // `seq` e `session_id` sobrevivem à queda: é isso que permite o RESUME.
        g.acked = true;
        g.next_hb = std.math.maxInt(i64);
        g.hello_until = nowMs() + 30_000;
        g.hb_sent_at = 0;
        g.ws_end = null;
        g.ws_live = true;
        // O teto do Discord é por conexão: começa do zero.
        g.outbox.newConnection();
        g.frame.clearRetainingCapacity();
        g.zout.clearRetainingCapacity();
        g.shrinkBuffers();
        // O HELLO pode vir junto com a resposta do aperto de mão: aí o curl já o leu para
        // dentro dele, o socket não tem mais nada e o poll lá embaixo só acordaria no teto
        // de 1 s (o IDENTIFY ou o RESUME saíam 1 s atrasados a cada conexão).
        g.serviceWs();
        if (g.ws_end) |e| return e;

        var cmds: std.ArrayList(ev.Command) = .empty;
        defer cmds.deinit(alloc);
        while (true) {
            // Primeiro o que ficou esperando a conexão voltar.
            if (g.runPending()) |e| return e;
            // Depois os comandos novos do app (REST).
            g.commands.drain(&cmds);
            for (cmds.items, 0..) |cmd, i| {
                if (cmd == .shutdown) {
                    g.stopping = true;
                    for (cmds.items[i + 1..]) |rest| freeCommand(rest);
                    cmds.clearRetainingCapacity();
                    return .reconnect;
                }
                // Uma espera lá dentro (rate limit) pode ter visto o pedido de parar.
                if (g.stopping) freeCommand(cmd) else g.execute(cmd);
            }
            cmds.clearRetainingCapacity();
            if (g.stopping) return .reconnect;
            g.flushFavorites();
            if (g.stopping) return .reconnect;
            g.flushAcks();
            if (g.stopping) return .reconnect;
            g.voiceTick();
            if (g.ws_end) |e| return e;
            if (g.rede.passo(nowMs()) == .mudou) {
                if (debug_log.isOn()) std.log.info("gateway: a rede do computador mudou; conectando de novo", .{});
                g.rede_morta = true;
                return .reconnect;
            }

            // Dorme até chegar algo no socket, um comando ou o próximo
            // heartbeat. Em call, a thread de voz é conferida 20x por segundo.
            const now = nowMs();
            const voice_busy = g.voice != null or g.voice_wait_until != 0 or g.tr.voice != null or g.tr.fila.n > 0 or g.tr.espera_ate != 0 or g.tr.envio.voice != null or g.tr.envio.espera_ate != 0;
            const cap: i64 = if (voice_busy or !sys.valid(g.wake.read)) 50 else 1000;
            // (A fila vai no relógio monotônico: aqui só importa quanto falta.)
            const queued = if (g.ws_ready) blk: {
                const mono = monoMs();
                const at = g.outbox.due(mono);
                break :blk if (at == std.math.maxInt(i64)) at else now + (at - mono);
            } else std.math.maxInt(i64);
            const due = @min(@min(if (g.next_hb == std.math.maxInt(i64)) g.hello_until else g.next_hb, g.acks.nextDue()), queued);
            const wait: c_int = @intCast(std.math.clamp(due - now, 0, cap));
            var pfd = [2]sys.PollFd{
                .{ .fd = sock, .events = c.POLLIN, .revents = 0 },
                .{ .fd = g.wake.read, .events = c.POLLIN, .revents = 0 },
            };
            sys.poll(&pfd, if (sys.valid(g.wake.read)) 2 else 1, wait);
            if (sys.valid(g.wake.read) and pfd[1].revents & c.POLLIN != 0) g.wake.drain();

            g.serviceWs();
            if (g.ws_end) |e| return e;
        }
    }

    /// Depois de um READY grande os buffers ficam com vários MB reservados: devolve o que
    /// passar de 64 KiB. Fora o READY e as listas de membros, um evento cabe nisso; com o
    /// limite de 1 MiB de antes, os dois buffers seguravam ~1,7 MB a sessão inteira numa conta
    /// grande (tools/ram_conta_grande.sh).
    fn shrinkBuffers(g: *Gateway) void {
        const limit = 64 * 1024;
        if (g.frame.capacity > limit and g.frame.items.len == 0) g.frame.clearAndFree(alloc);
        if (g.zout.capacity > limit and g.zout.items.len == 0) g.zout.clearAndFree(alloc);
    }

    /// Descomprime uma mensagem inteira do zlib-stream e entrega ao gateway.
    /// O Discord fecha cada payload com 00 00 FF FF (Z_SYNC_FLUSH): é esse
    /// sufixo que diz quando o pacote está completo.
    fn inflateFrame(g: *Gateway) ?End {
        const buf = g.frame.items;
        if (!g.z_on or buf.len < 4) return null;
        if (!std.mem.eql(u8, buf[buf.len - 4 ..], "\x00\x00\xff\xff")) return null;
        g.frame_t1 = timeline.now();
        g.frame_len = buf.len;
        g.zout.clearRetainingCapacity();
        g.z.next_in = buf.ptr;
        g.z.avail_in = @intCast(buf.len);
        var out: [32 * 1024]u8 = undefined;
        var guard: usize = 0;
        while (guard < 4096) : (guard += 1) {
            g.z.next_out = @ptrCast(&out);
            g.z.avail_out = @intCast(out.len);
            const rc = c.inflate(&g.z, c.Z_SYNC_FLUSH);
            const produced: usize = out.len - @as(usize, g.z.avail_out);
            if (produced > 0) g.zout.appendSlice(alloc, out[0..produced]) catch return .retry;
            if (rc == c.Z_STREAM_END) {
                _ = c.inflateReset(&g.z);
                break;
            }
            if (rc != c.Z_OK and !(rc == c.Z_BUF_ERROR and produced == 0 and g.z.avail_in == 0)) {
                g.notice("não consegui descomprimir o gateway (zlib {d})", "couldn't decompress the gateway (zlib {d})", .{rc});
                return .retry;
            }
            if (g.z.avail_in == 0 and produced < out.len) break;
        } else {
            // 4096 voltas de 32 KiB (128 MiB) sem acabar o quadro: não é um payload do
            // Discord. Entregar o que saiu até ali seria um JSON pela metade; a conexão volta.
            g.notice("o gateway mandou um quadro grande demais para descomprimir", "the gateway sent a frame too large to decompress", .{});
            return .retry;
        }
        g.frame.clearRetainingCapacity();
        if (g.zout.items.len == 0) return null;
        g.frame_t2 = timeline.now();
        const end = g.onPayload(g.zout.items);
        g.zout.clearRetainingCapacity();
        g.shrinkBuffers();
        return end;
    }

    fn onClose(g: *Gateway, code: u16) End {
        switch (code) {
            4004 => {
                // A senha (ou a 2FA) acabou de mudar aqui: o token de antes deixou de valer e
                // a conexão volta com o novo (net/seguranca_net.zig).
                if (g.seguranca.tokenNovo(nowMs())) return .new_session;
                // O READY renovou o token no meio da sessão e o RESUME saiu com o novo
                // contra a sessão aberta com o velho: o 4004 recusa a sessão, não prova
                // que o token de agora morreu. Sessão nova com ele.
                if (retry_mod.tokenTrocado(g.token_apresentado, g.token)) {
                    if (debug_log.isOn()) std.log.info("gateway: 4004 com o token trocado no meio da sessão; sessão nova com o token de agora", .{});
                    return .new_session;
                }
                // Nem isso: a API diz se o token morreu (`decide4004`, com o socket já
                // fechado). Na 0.8.2, todo 4004 daqui esquecia a conta (#62).
                return .token_em_duvida;
            },
            4010...4014 => {
                g.notice("o Discord recusou a conexão (código {d}).", "Discord refused the connection (code {d}).", .{code});
                return .fatal;
            },
            // Sessão caiu de vez: esquece o ID e começa outra.
            4007, 4009 => return .new_session,
            // Rate limit no gateway: espera crescente antes de voltar.
            4008 => return .retry,
            else => return .reconnect,
        }
    }

    /// Heartbeat, IDENTIFY e RESUME: saem sempre e na hora, e contam no teto
    /// (o resto passa por `queueOp`).
    fn send(g: *Gateway, payload: []const u8) void {
        if (g.ws == null or !g.ws_live) return;
        g.outbox.budget.note(monoMs());
        // Falhando, a conexão cai (`writeWs`) e o RESUME/IDENTIFY sai de novo na próxima.
        _ = g.writeWs(payload);
    }

    /// Op 3, 4 e 14: entram na fila do teto e saem assim que houver vez
    /// (presença e lista de membros se juntam; voz sai na ordem, sem perder nenhum).
    pub fn queueOp(g: *Gateway, it: gw_budget.Op) void {
        switch (g.outbox.push(it)) {
            .queued, .coalesced => {},
            .merged => if (debug_log.isOn()) std.log.info("gateway: fila do op 4 cheia; o último estado de voz ficou no lugar do anterior", .{}),
            .replaced_oldest => if (debug_log.isOn()) std.log.info("gateway: op 14 ou 43 de muitos servidores na fila; o mais antigo deu lugar ao novo", .{}),
        }
        g.flushOutbox();
    }

    /// O op 31 (os sons dos servidores em `sons_op31`) entra na fila: sai uma vez, com todos.
    pub fn queueSons(g: *Gateway) void {
        g.queueOp(.soundboard);
    }

    /// Um op 8 entra na fila, que solta no máximo um por servidor a cada 30 s e junta as
    /// páginas que chegam enquanto isso (net/gw_budget.zig). Fila cheia: quem não entrou
    /// volta a poder ser pedido numa próxima página.
    fn queueMembers(g: *Gateway, r: member_ask.Request) void {
        var rest = r;
        if (!g.outbox.pushMembers(&rest, monoMs())) {
            g.members_ask.unmark(&rest);
            if (debug_log.isOn()) std.log.info("gateway: fila do op 8 cheia; {d} pessoa(s) ficam para depois", .{rest.n});
        }
        g.flushOutbox();
    }

    /// A busca do `@` (net/member_search.zig): entra na fila no lugar da que esperava, ou
    /// nem entra (já respondida, coberta, a caminho, op 8 de lá acabado). Cada pedido da
    /// caixa recebe uma resposta (`member_search`).
    fn searchMembers(g: *Gateway, q: member_search.Query) void {
        g.replySearch(g.search.ask(&g.outbox, q, monoMs()));
        g.flushOutbox();
    }

    fn replySearch(g: *Gateway, out: member_search.Replies) void {
        for (out.slice()) |r| g.emit(.{ .member_search = r });
    }

    /// Manda o que tem vez agora (só depois do READY/RESUMED: antes, o Discord
    /// fecha com 4003).
    fn flushOutbox(g: *Gateway) void {
        if (!g.ws_live or !g.ws_ready or g.ws_end != null) return;
        const now = monoMs();
        // Uma escrita que falha derruba a conexão: o item volta para a frente da fila e
        // sai depois do RESUME, com o que estava atrás dele (nada vai para um socket morto).
        g.outbox.drainTo(now, OutboxWriter{ .g = g });
        const left = g.outbox.pending();
        if (left == 0) {
            g.outbox_noted = false;
        } else if (!g.outbox_noted and !g.outbox.budget.allows(now)) {
            // (Só o teto: o op 8 esperando o lote ou a janela do servidor é o normal.)
            g.outbox_noted = true;
            if (debug_log.isOn()) std.log.info("gateway: teto de envio ({d} em 60 s); {d} op(s) esperando, o próximo em {d} ms", .{ g.outbox.budget.used(now), left, @max(g.outbox.due(now) - now, 0) });
        }
    }

    const OutboxWriter = struct {
        g: *Gateway,

        pub fn write(w: OutboxWriter, it: gw_budget.Item) bool {
            return w.g.writeItem(it);
        }
    };

    /// false = não saiu inteiro (a conexão vai cair). Um item que nem dá para montar
    /// conta como saído: tentar de novo daria no mesmo.
    fn writeItem(g: *Gateway, it: gw_budget.Item) bool {
        switch (it) {
            // Com o status personalizado, se vale agora (net/conta_net.zig).
            .presence => return conta_net.writePresence(g, g.status),
            .lazy => |l| {
                var tb: [32]u8 = undefined;
                const lists = if (l.thread != 0) std.fmt.bufPrint(&tb, "\"{d}\"", .{l.thread}) catch "" else "";
                var buf: [360]u8 = undefined;
                const payload = std.fmt.bufPrint(&buf, "{{\"op\":14,\"d\":{{\"guild_id\":\"{d}\",\"typing\":true,\"threads\":true,\"activities\":true,\"members\":[],\"channels\":{{\"{d}\":[[0,99]]}},\"thread_member_lists\":[{s}]}}}}", .{ l.guild, l.channel, lists }) catch return true;
                return g.writeWs(payload);
            },
            // Os membros dos autores de uma página de histórico (net/member_ask.zig).
            .members => |r| {
                var buf: [2600]u8 = undefined;
                const seq = g.members_seq;
                const p = member_ask.payload(&buf, &r, seq) orelse return true;
                if (debug_log.isOn()) std.log.info("gateway: op 8 com {d} pessoa(s) do servidor {d}", .{ r.n, r.guild });
                if (!g.writeWs(p)) return false;
                // A janela conta do fim da escrita (o writeWs pode esperar o socket).
                const sent_at = monoMs();
                _ = g.outbox.hold(r.guild, sent_at + gw_budget.members_window_ms, sent_at);
                // A vaga ainda tinha um pedido sem resposta: quem estava nele pode ser
                // pedido de novo (não fica marcado para sempre).
                const slot = &g.members_sent[seq % g.members_sent.len];
                if (slot.req.guild != 0) g.members_ask.unmark(&slot.req);
                slot.* = .{ .seq = seq, .req = r };
                g.members_seq +%= 1;
                return true;
            },
            // A busca do `@` (net/member_search.zig), na janela do op 8 daquele servidor.
            .search => |q| {
                var buf: [512]u8 = undefined;
                const seq = g.members_seq;
                const p = member_search.payload(&buf, &q, seq) orelse return true;
                if (debug_log.isOn()) std.log.info("gateway: op 8 buscando \"{s}\" no servidor {d}", .{ q.text(), q.guild });
                if (!g.writeWs(p)) return false;
                const sent_at = monoMs();
                _ = g.outbox.hold(q.guild, sent_at + gw_budget.members_window_ms, sent_at);
                if (g.search.wrote(q, seq)) |lost| g.emit(.{ .member_search = lost });
                g.members_seq +%= 1;
                return true;
            },
            // Os sons da mesa de sons do Discord dos servidores pedidos (net/voz_eventos_net.zig).
            .soundboard => {
                const p = g.sons_op31.payload() orelse return true;
                defer alloc.free(p);
                if (!g.writeWs(p)) return false;
                g.sons_op31.sent();
                return true;
            },
            // Quando começou a call de cada canal de voz (net/voice_info_json.zig).
            .channel_info => |gid| {
                var buf: [160]u8 = undefined;
                const p = voice_info.request(&buf, gid) orelse return true;
                return g.writeWs(p);
            },
            .voice => |v| {
                // Numa DM ou grupo (`guild` 0) o guild_id vai null (net/call_json.zig).
                var out: [256]u8 = undefined;
                const p = call_json.voiceState(&out, v.guild, v.channel, v.mute, v.deaf, v.video) orelse return true;
                std.log.debug("voz: op4 canal={d}", .{v.channel orelse 0});
                if (!g.writeWs(p)) return false;
                g.voice_unconfirmed = v;
                return true;
            },
        }
    }

    /// true = o quadro saiu inteiro. Falhando, marca a conexão para reconectar.
    pub fn writeWs(g: *Gateway, payload: []const u8) bool {
        const h = g.ws orelse return false;
        if (!g.ws_live) return false;
        var off: usize = 0;
        var first = true;
        var waited: u8 = 0;
        while (off < payload.len) {
            var sent: usize = 0;
            const flags: c_uint = if (first) c.CURLWS_TEXT else c.CURLWS_CONT;
            const rc = c.curl_ws_send(h, payload.ptr + off, payload.len - off, &sent, 0, flags);
            if (rc == c.CURLE_AGAIN) {
                waited += 1;
                if (waited > 50) break;
                var sock: sys.Socket = sys.no_socket;
                _ = c.curl_easy_getinfo(h, c.CURLINFO_ACTIVESOCKET, &sock);
                var pfd: sys.PollFd = .{ .fd = sock, .events = c.POLLOUT, .revents = 0 };
                sys.poll(@ptrCast(&pfd), 1, 20);
                continue;
            }
            if (rc != c.CURLE_OK or sent == 0) break;
            off += sent;
            first = false;
        }
        // Metade de um quadro não tem conserto: reconecta (o RESUME recupera).
        if (off < payload.len) {
            if (g.ws_end == null) g.ws_end = .reconnect;
            return false;
        }
        if (debug_log.isOn()) {
            var lb: [64]u8 = undefined;
            if (registro.opLine(&lb, payload)) |line| std.log.info("gateway: saiu {s}", .{line});
        }
        insp.gwOut(.main, payload);
        return true;
    }

    fn heartbeat(g: *Gateway) void {
        g.beat(null);
        g.acked = false;
        g.hb_sent_at = nowMs();
        g.next_hb = g.hb_sent_at + g.hb_interval;
        conta_net.tick(g);
    }

    /// O heartbeat do cliente web: op 40, com o uso do app (net/identidade.zig). Os de
    /// fora do intervalo (o que acompanha o op 41 e o de quando o app volta a ser usado)
    /// não mexem no relógio nem na espera do ACK: o ACK deles só confirma que a conexão vive.
    fn beat(g: *Gateway, agora: ?web.Motivos) void {
        var b: [160]u8 = undefined;
        g.send(identidade.heartbeat(&b, g.seq, agora) orelse return);
    }

    /// Foco, call e a sessão de uso a cada volta do laço, como o cliente web: um
    /// heartbeat na hora quando o app volta a ser usado e o op 41 quando nasce outra sessão.
    fn usoTick(g: *Gateway) void {
        if (g.ws == null or !g.ws_live) return;
        const t = identidade.tick(g.voice != null, g.ws_ready);
        if (t.beat) |m| g.beat(m);
        if (t.op41) g.anunciarUso();
    }

    /// Op 41 (a sessão de uso) e o heartbeat que o cliente web manda junto.
    fn anunciarUso(g: *Gateway) void {
        var b: [256]u8 = undefined;
        g.send(identidade.op41(&b) orelse return);
        g.beat(null);
    }

    /// Primeiro heartbeat com atraso aleatório, como manda a documentação.
    fn scheduleHeartbeat(g: *Gateway) void {
        var prng = std.Random.DefaultPrng.init(@bitCast(nowMs()));
        g.next_hb = nowMs() + @as(i64, @intFromFloat(@as(f64, @floatFromInt(g.hb_interval)) * prng.random().float(f64)));
    }

    fn identify(g: *Gateway) void {
        // IDENTIFY abre uma sessão nova: o seq antigo não vale mais.
        g.seq = null;
        var out: std.ArrayList(u8) = .empty;
        defer {
            std.crypto.secureZero(u8, out.items);
            out.deinit(alloc);
        }
        var props_buf: [1600]u8 = undefined;
        const props = identidade.identifyProperties(&props_buf) orelse return;
        out.appendSlice(alloc, "{\"op\":2,\"d\":{\"token\":") catch return;
        j.writeString(&out, alloc, g.token) catch return;
        out.print(alloc, ",\"capabilities\":4605,\"properties\":", .{}) catch return;
        out.appendSlice(alloc, props) catch return;
        // A mesma lista do op 3: status personalizado e Rich Presence (net/conta_net.zig).
        out.appendSlice(alloc, ",\"presence\":{") catch return;
        conta_net.writeActivities(g, &out) catch return;
        conta_net.writeIdentifyStatus(&out, g.status, g.conta.away) catch return;
        out.appendSlice(alloc, "},\"compress\":false,\"client_state\":") catch return;
        out.appendSlice(alloc, client_state_json) catch return;
        out.appendSlice(alloc, "}}") catch return;
        g.token_apresentado = retry_mod.hashToken(g.token);
        g.send(out.items);
    }

    /// Tira da espera os comandos do mesmo tipo de `cmd` (só o mais novo vale).
    fn dropHeld(g: *Gateway, cmd: ev.Command) void {
        var i: usize = 0;
        while (i < g.held.items.len) {
            if (std.meta.activeTag(g.held.items[i]) == std.meta.activeTag(cmd)) freeCommand(g.held.orderedRemove(i)) else i += 1;
        }
    }

    /// Nome e imagens de uma aplicação do Rich Presence (sem o nome, a atividade
    /// não vai: o Discord não aceita uma sem nome).
    fn learnApp(g: *Gateway, app: Id) void {
        var pb: [96]u8 = undefined;
        var rpc_resp = g.request("GET", std.fmt.bufPrint(&pb, "/applications/{d}/rpc", .{app}) catch return, null);
        defer if (rpc_resp) |*r| r.body.deinit(alloc);
        const rpc_ok = if (rpc_resp) |r| r.status == 200 else false;
        const missing = if (rpc_resp) |r| r.status == 404 else false;
        var assets_resp = if (rpc_ok) g.request("GET", std.fmt.bufPrint(&pb, "/oauth2/applications/{d}/assets", .{app}) catch return, null) else null;
        defer if (assets_resp) |*r| r.body.deinit(alloc);
        const assets: ?[]const u8 = if (assets_resp) |r| (if (r.status == 200) r.body.items else null) else null;
        g.presence.learn(alloc, app, if (rpc_ok) rpc_resp.?.body.items else null, missing, assets);
    }

    fn sendResume(g: *Gateway) void {
        if (!g.canResume()) return g.identify();
        var out: std.ArrayList(u8) = .empty;
        defer {
            std.crypto.secureZero(u8, out.items);
            out.deinit(alloc);
        }
        out.appendSlice(alloc, "{\"op\":6,\"d\":{\"token\":") catch return;
        j.writeString(&out, alloc, g.token) catch return;
        out.appendSlice(alloc, ",\"session_id\":") catch return;
        j.writeString(&out, alloc, g.session_id[0..@as(usize, g.session_len)]) catch return;
        out.print(alloc, ",\"seq\":{d}}}}}", .{g.seq.?}) catch return;
        // O RESUME não anota o token: o hash guardado é o do IDENTIFY que abriu a sessão.
        // Se este RESUME levar 4004 com o token já trocado, é a sessão velha recusada.
        g.send(out.items);
    }

    fn beginSession(g: *Gateway) void {
        if (g.canResume()) g.sendResume() else g.identify();
    }

    /// Trata um payload do gateway. Retorna como encerrar, se for o caso.
    fn onPayload(g: *Gateway, text: []const u8) ?End {
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const root = std.json.parseFromSliceLeaky(Value, arena.allocator(), text, .{}) catch return null;
        const parsed_at = timeline.now();
        const op = j.int(j.get(root, "op")) orelse return null;
        if (insp.gravando()) insp.gw.add(.main, .in, text, op, j.int(j.get(root, "s")), j.str(j.get(root, "t")));
        switch (op) {
            10 => {
                const d = j.get(root, "d") orelse return null;
                timeline.mark(.hello);
                g.hb_interval = j.int(j.get(d, "heartbeat_interval")) orelse 41250;
                g.scheduleHeartbeat();
                // Se já existe sessão, o cliente oficial retoma (RESUME);
                // só abre uma nova quando não há nada para retomar.
                g.beginSession();
                timeline.mark(.identify);
            },
            11 => {
                g.acked = true;
                if (g.hb_sent_at > 0) {
                    g.emit(.{ .latency = @intCast(@max(0, nowMs() - g.hb_sent_at)) });
                }
            },
            1 => g.heartbeat(),
            7 => return .reconnect,
            9 => {
                const d = j.get(root, "d");
                const resumable = if (d) |v| switch (v) {
                    .bool => |b| b,
                    else => false,
                } else false;
                if (resumable and g.canResume()) return .reconnect;
                g.clearSession();
                return .new_session;
            },
            0 => {
                if (j.int(j.get(root, "s"))) |s| g.seq = s;
                const t = j.str(j.get(root, "t")) orelse return null;
                const d = j.get(root, "d") orelse return null;
                const is_ready = timeline.enabled and std.mem.eql(u8, t, "READY");
                if (is_ready) {
                    timeline.markAt(.ready_1o_byte, g.frame_t0);
                    timeline.markAt(.ready_ultimo_byte, g.frame_t1);
                    timeline.markAt(.ready_inflate, g.frame_t2);
                    timeline.markAt(.ready_json, parsed_at);
                    timeline.readySizes(g.frame_len, text.len);
                }
                g.dispatch(t, d, arena.allocator()) catch {};
                if (is_ready) timeline.mark(.ready_eventos);
            },
            else => {},
        }
        return null;
    }

    fn dupe(s: ?[]const u8) []u8 {
        return alloc.dupe(u8, s orelse "") catch @constCast("");
    }

    fn userName(u: Value) []const u8 {
        if (j.str(j.get(u, "global_name"))) |n| if (n.len > 0) return n;
        return j.str(j.get(u, "username")) orelse "?";
    }

    /// O @ da pessoa (a busca separa dois com o mesmo nome por ele).
    fn handleOf(u: Value) ?[]u8 {
        return optDupe(j.str(j.get(u, "username")));
    }

    /// Cópia de um texto opcional (null se vier vazio).
    fn optDupe(v: ?[]const u8) ?[]u8 {
        const t = v orelse return null;
        if (t.len == 0) return null;
        return alloc.dupe(u8, t) catch null;
    }

    fn avatarOf(u: Value) ?[]u8 {
        return optDupe(j.str(j.get(u, "avatar")));
    }

    /// Decoração do avatar ("asset" da loja de colecionáveis).
    fn decorationOf(u: Value) ?[]const u8 {
        const dd = j.get(u, "avatar_decoration_data") orelse return null;
        // null: tirou a decoração (o "" diz isso ao Store, que nunca guarda o "").
        return optDupe(j.str(j.get(dd, "asset"))) orelse types.sem_decoracao;
    }

    /// A plaquinha, o estilo do nome e a tag do servidor (net/enfeites_json.zig).
    fn enfeitesOf(u: Value) ?*const types.Enfeites {
        return enfeites_json.enfeites(alloc, u, @divTrunc(nowMs(), 1000));
    }

    /// Dono do servidor (no READY pode vir dentro de `properties`).
    fn ownerOf(v: Value) Id {
        if (j.id(j.get(v, "owner_id"))) |o| return o;
        if (j.get(v, "properties")) |p| return j.id(j.get(p, "owner_id")) orelse 0;
        return 0;
    }

    fn guildBanner(v: Value) ?[]u8 {
        if (j.str(j.get(v, "banner"))) |b| return optDupe(b);
        if (j.get(v, "properties")) |p| return optDupe(j.str(j.get(p, "banner")));
        return null;
    }

    /// O campo vem no servidor ou, no READY, dentro de `properties`.
    fn guildField(v: Value, key: []const u8) ?Value {
        if (j.get(v, key)) |x| return x;
        return if (j.get(v, "properties")) |p| j.get(p, key) else null;
    }

    fn canBanner(v: Value) bool {
        const list = guildField(v, "features") orelse return false;
        for (j.array(list)) |f| {
            const s = j.str(f) orelse continue;
            if (std.mem.eql(u8, s, "BANNER") or std.mem.eql(u8, s, "ANIMATED_BANNER")) return true;
        }
        return false;
    }

    /// Nível de impulso (0 a 3) e quantos impulsos (no READY, dentro de `properties`).
    fn boostTier(v: Value) u8 {
        return @intCast(std.math.clamp(j.int(guildField(v, "premium_tier")) orelse 0, 0, 3));
    }

    fn boostCount(v: Value) u16 {
        return @intCast(std.math.clamp(j.int(guildField(v, "premium_subscription_count")) orelse 0, 0, std.math.maxInt(u16)));
    }

    /// Quantos membros (READY e GUILD_CREATE; 0 = não veio).
    fn memberCount(v: Value) u32 {
        return @intCast(std.math.clamp(j.int(guildField(v, "member_count")) orelse 0, 0, std.math.maxInt(u32)));
    }

    fn guildDescription(v: Value) []const u8 {
        return dupeOpt(if (guildField(v, "description")) |x| j.str(x) orelse "" else "") catch "";
    }

    fn guildIcon(v: Value) ?[]u8 {
        if (j.str(j.get(v, "icon"))) |i| return optDupe(i);
        if (j.get(v, "properties")) |p| return optDupe(j.str(j.get(p, "icon")));
        return null;
    }

    /// Guarda as cores dos cargos e manda os nomes para o Store (grupos da
    /// lista de membros).
    fn ingestRoles(g: *Gateway, gid: Id, list: []const Value) void {
        var out: std.ArrayList(types.Role) = .empty;
        for (list) |rv| {
            const rid = j.id(j.get(rv, "id")) orelse continue;
            // `colors` (o degradê) quando veio, senão o `color` antigo.
            const cores = cores_cargo.ler(rv);
            const color = cores.primaria;
            const pos = j.int(j.get(rv, "position")) orelse 0;
            g.role_info.put(alloc, rid, .{ .color = color, .pos = pos }) catch {};
            const perms = std.fmt.parseInt(u64, j.str(j.get(rv, "permissions")) orelse "0", 10) catch 0;
            const managed = if (j.get(rv, "managed")) |mv| mv == .bool and mv.bool else false;
            const mentionable = if (j.get(rv, "mentionable")) |mv| mv == .bool and mv.bool else false;
            const hoist = if (j.get(rv, "hoist")) |hv| hv == .bool and hv.bool else false;
            const icon = j.str(j.get(rv, "icon"));
            const emoji = j.str(j.get(rv, "unicode_emoji"));
            out.append(alloc, .{
                .id = rid,
                .guild = gid,
                .name = dupe(j.str(j.get(rv, "name")) orelse "?"),
                .color = color,
                .color2 = if (cores.degrade()) cores.secundaria else null,
                .color3 = if (cores.holografico()) cores.terciaria else null,
                .position = @intCast(std.math.clamp(pos, -1000, 100000)),
                .permissions = perms,
                .managed = managed,
                .mentionable = mentionable,
                .hoist = hoist,
                .icon = if (icon) |x| (if (x.len > 0) dupe(x) else null) else null,
                .emoji = if (emoji) |x| (if (x.len > 0) dupe(x) else null) else null,
            }) catch {};
        }
        g.emit(.{ .roles = .{ .guild = gid, .roles = out.toOwnedSlice(alloc) catch return } });
    }

    /// Emojis de um servidor (READY, GUILD_CREATE, GUILD_EMOJIS_UPDATE).
    fn ingestEmojis(g: *Gateway, gid: Id, list: []const Value) void {
        const out = alloc.alloc(types.Emoji, list.len) catch return;
        var n: usize = 0;
        for (list) |em| {
            const eid = j.id(j.get(em, "id")) orelse continue;
            out[n] = .{
                .id = eid,
                .guild = gid,
                .name = dupe(j.str(j.get(em, "name")) orelse "?"),
                .animated = if (j.get(em, "animated")) |a| a == .bool and a.bool else false,
                .available = if (j.get(em, "available")) |a| a != .bool or a.bool else true,
                .restricted = j.array(j.get(em, "roles")).len > 0,
            };
            n += 1;
        }
        g.emit(.{ .guild_emojis = .{ .guild = gid, .emojis = if (n > 0) (alloc.realloc(out, n) catch out[0..n]) else blk: {
            alloc.free(out);
            break :blk &.{};
        } } });
    }

    /// Figurinhas de um servidor (READY, GUILD_CREATE, GUILD_STICKERS_UPDATE).
    fn ingestStickers(g: *Gateway, gid: Id, list: []const Value) void {
        const items = list[0..@min(list.len, 500)];
        const out = alloc.alloc(stickers.Sticker, items.len) catch return;
        var n: usize = 0;
        for (items) |sv| {
            const sid = j.id(j.get(sv, "id")) orelse continue;
            out[n] = .{
                .id = sid,
                .guild = gid,
                .name = dupe(j.str(j.get(sv, "name")) orelse "?"),
                .format = @intCast(std.math.clamp(j.int(j.get(sv, "format_type")) orelse 1, 0, 255)),
                .available = if (j.get(sv, "available")) |a| a != .bool or a.bool else true,
            };
            n += 1;
        }
        g.emit(.{ .guild_stickers = .{ .guild = gid, .stickers = if (n > 0) (alloc.realloc(out, n) catch out[0..n]) else blk: {
            alloc.free(out);
            break :blk &.{};
        } } });
    }

    /// GET /sticker-packs: os pacotes padrão com as figurinhas de cada um.
    fn stickerPacks(body: []const u8) ![]stickers.Pack {
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const v = try std.json.parseFromSliceLeaky(Value, arena.allocator(), body, .{});
        const found = j.array(j.get(v, "sticker_packs"));
        var packs: std.ArrayList(stickers.Pack) = .empty;
        errdefer stickers.freePacks(packs.toOwnedSlice(alloc) catch &.{});
        for (found[0..@min(found.len, 200)]) |pv| {
            const pid = j.id(j.get(pv, "id")) orelse continue;
            const list = j.array(j.get(pv, "stickers"));
            const items = try alloc.alloc(stickers.Sticker, @min(list.len, 200));
            var n: usize = 0;
            for (list[0..items.len]) |sv| {
                const sid = j.id(j.get(sv, "id")) orelse continue;
                items[n] = .{
                    .id = sid,
                    .name = dupe(j.str(j.get(sv, "name")) orelse "?"),
                    .format = @intCast(std.math.clamp(j.int(j.get(sv, "format_type")) orelse 1, 0, 255)),
                    .available = if (j.get(sv, "available")) |a| a != .bool or a.bool else true,
                };
                n += 1;
            }
            var owned: []stickers.Sticker = items[0..n];
            if (n == 0) {
                alloc.free(items);
                owned = &.{};
            }
            packs.append(alloc, .{ .id = pid, .name = dupe(j.str(j.get(pv, "name")) orelse "?"), .stickers = owned }) catch |e| {
                for (owned) |st| alloc.free(st.name);
                if (owned.len > 0) alloc.free(items);
                return e;
            };
        }
        return packs.toOwnedSlice(alloc);
    }

    /// Cargos de um membro, do mais alto para o mais baixo, e a cor do
    /// nome (a do cargo mais alto que tem cor).
    fn infoOf(g: *const Gateway, roles: []const Value) types.MemberInfo {
        const R = struct { id: Id, pos: i64, color: u32 };
        var tmp: [32]R = undefined;
        var n: usize = 0;
        for (roles) |rv| {
            if (n == tmp.len) break;
            const rid = j.id(rv) orelse continue;
            const info = g.role_info.get(rid) orelse continue;
            tmp[n] = .{ .id = rid, .pos = info.pos, .color = info.color };
            n += 1;
        }
        @import("../core/sort.zig").stable(R, tmp[0..n], {}, struct {
            fn f(_: void, a: R, b: R) bool {
                return a.pos > b.pos;
            }
        }.f);
        var out: types.MemberInfo = .{};
        for (tmp[0..n]) |r| {
            if (out.color == 0 and r.color != 0) out.color = r.color;
            if (out.n_roles < out.roles.len) {
                out.roles[out.n_roles] = r.id;
                out.n_roles += 1;
            }
        }
        return out;
    }

    /// Objeto `member` de uma mensagem/digitando: guarda cor e cargos.
    pub fn memberColor(g: *Gateway, gid: Id, uid: Id, m: Value) void {
        if (gid == 0 or uid == 0) return;
        if (uid == g.me) {
            var list: std.ArrayList(Id) = .empty;
            for (j.array(j.get(m, "roles"))) |rv| if (j.id(rv)) |rid| list.append(alloc, rid) catch {};
            if (list.toOwnedSlice(alloc)) |roles| g.emit(.{ .my_roles = .{ .guild = gid, .roles = roles } }) else |_| {}
            g.myLimits(gid, m);
            g.emitPending(gid, m);
        }
        var info = g.infoOf(j.array(j.get(m, "roles")));
        info.timeout_s = timeoutOf(m);
        g.emit(.{ .member_info = .{ .guild = gid, .user = uid, .info = info } });
        // Com os cargos (a cor) entregues: o op 8 não precisa pedir esta pessoa.
        g.members_ask.see(alloc, gid, uid);
        g.memberFace(gid, uid, m);
    }

    /// Apelido e foto do servidor de um objeto `member` (perfil do servidor). Sozinho
    /// (menção, perfil, os `merged_members`) não marca a pessoa como conhecida para o
    /// op 8: a cor do cargo não veio junto.
    pub fn memberFace(g: *Gateway, gid: Id, uid: Id, m: Value) void {
        // O apelido e a foto de lá, para o histórico de perfis (só o objeto inteiro conta).
        historico_obs.membro(gid, uid, m);
        var pb: [128]u8 = undefined;
        const read = face_json.read(&pb, gid, uid, m) orelse return;
        const ch = g.faces.filter(alloc, gid, uid, read) orelse return;
        const o = face_json.owned(alloc, ch);
        g.emit(.{ .member_face = .{ .guild = gid, .user = uid, .face = o.face, .keep_nick = o.keep_nick, .keep_avatar = o.keep_avatar } });
    }

    /// `communication_disabled_until` de um membro, em s Unix (0 = sem castigo).
    fn timeoutOf(m: Value) u32 {
        const iso = j.str(j.get(m, "communication_disabled_until")) orelse return 0;
        return @intCast(std.math.clamp(j.isoTime(iso), 0, std.math.maxInt(u32)));
    }

    /// Castigo e quarentena do nosso membro (só o que o objeto trouxe).
    fn myLimits(g: *Gateway, gid: Id, m: Value) void {
        const l = limits_json.memberLimitsOf(m);
        if (l.timeout_until_ms == null and l.flags == null) return;
        g.emit(.{ .my_limits = .{ .guild = gid, .timeout_until_ms = l.timeout_until_ms, .member_flags = l.flags } });
    }

    /// Passa as pastas para o Store (só se vieram: uma atualização parcial
    /// sem pastas não apaga as que já temos).
    fn emitFolders(g: *Gateway, layout: settings_proto.Layout) void {
        g.emit(.{ .guild_folders = pastas_net.toFolders(layout, false) orelse return });
    }

    /// Grupo da lista de membros: "online", "offline" ou o ID de um cargo.
    fn groupId(s: []const u8) Id {
        if (std.mem.eql(u8, s, "online")) return types.group_online;
        if (std.mem.eql(u8, s, "offline")) return types.group_offline;
        return std.fmt.parseInt(Id, s, 10) catch types.group_online;
    }

    /// Uma linha de GUILD_MEMBER_LIST_UPDATE.
    fn memberItem(g: *Gateway, guild: Id, it: Value) types.MemberItem {
        if (j.get(it, "group")) |gv| {
            const gid = groupId(j.str(j.get(gv, "id")) orelse "");
            return .{ .group = .{ .id = gid, .count = @intCast(std.math.clamp(j.int(j.get(gv, "count")) orelse 0, 0, std.math.maxInt(u32))) } };
        }
        const m = j.get(it, "member") orelse return .none;
        const u = j.get(m, "user") orelse return .none;
        const uid = j.id(j.get(u, "id")) orelse return .none;
        g.upsert(u);
        if (j.get(m, "presence")) |p| g.emit(.{ .presence_update = .{ .user = uid, .status = statusOf(p), .activity = presenceActivity(p), .activities = presenceActivities(p), .platforms = platformsOf(p) } });
        g.memberFace(guild, uid, m);
        // A linha da lista leva os cargos: conhecida para o op 8.
        g.members_ask.see(alloc, guild, uid);
        var info = g.infoOf(j.array(j.get(m, "roles")));
        info.timeout_s = timeoutOf(m);
        return .{ .member = .{ .user = uid, .info = info } };
    }

    fn onMemberList(g: *Gateway, d: Value) !void {
        const gid = j.id(j.get(d, "guild_id")) orelse return;
        var ops: std.ArrayList(types.MemberOp) = .empty;
        errdefer {
            for (ops.items) |op| if (op.items.len > 0) alloc.free(op.items);
            ops.deinit(alloc);
        }
        for (j.array(j.get(d, "ops"))) |ov| {
            const name = j.str(j.get(ov, "op")) orelse continue;
            const range = j.array(j.get(ov, "range"));
            const r0: u32 = if (range.len > 0) @intCast(std.math.clamp(j.int(range[0]) orelse 0, 0, 100_000)) else 0;
            const r1: u32 = if (range.len > 1) @intCast(std.math.clamp(j.int(range[1]) orelse 0, 0, 100_000)) else r0;
            const index: u32 = @intCast(std.math.clamp(j.int(j.get(ov, "index")) orelse 0, 0, 100_000));
            if (std.mem.eql(u8, name, "SYNC")) {
                const src = j.array(j.get(ov, "items"));
                const items = try alloc.alloc(types.MemberItem, src.len);
                for (src, 0..) |it, i| items[i] = g.memberItem(gid, it);
                try ops.append(alloc, .{ .kind = .sync, .index = r0, .end = r1, .items = items });
            } else if (std.mem.eql(u8, name, "INSERT") or std.mem.eql(u8, name, "UPDATE")) {
                const items = try alloc.alloc(types.MemberItem, 1);
                items[0] = g.memberItem(gid, j.get(ov, "item") orelse .null);
                try ops.append(alloc, .{ .kind = if (name[0] == 'I') .insert else .update, .index = index, .items = items });
            } else if (std.mem.eql(u8, name, "DELETE")) {
                try ops.append(alloc, .{ .kind = .delete, .index = index });
            } else if (std.mem.eql(u8, name, "INVALIDATE")) {
                try ops.append(alloc, .{ .kind = .invalidate, .index = r0, .end = r1 });
            }
        }
        var counts: std.ArrayList([2]u64) = .empty;
        for (j.array(j.get(d, "groups"))) |gv| {
            counts.append(alloc, .{ groupId(j.str(j.get(gv, "id")) orelse ""), @intCast(@max(0, j.int(j.get(gv, "count")) orelse 0)) }) catch {};
        }
        g.emit(.{ .member_list = .{
            .counts = counts.toOwnedSlice(alloc) catch &.{},
            .guild = gid,
            .list_id = std.hash.Wyhash.hash(0, j.str(j.get(d, "id")) orelse ""),
            .online = @intCast(std.math.clamp(j.int(j.get(d, "online_count")) orelse 0, 0, std.math.maxInt(u32))),
            .total = @intCast(std.math.clamp(j.int(j.get(d, "member_count")) orelse 0, 0, std.math.maxInt(u32))),
            .ops = try ops.toOwnedSlice(alloc),
        } });
    }

    /// Pede a lista de membros de um servidor vista de um canal (op 14):
    /// os primeiros 100 itens, com presença e "digitando".
    /// Numa thread, a lista é a do canal pai (`channel`) e `thread` pede também
    /// quem está nela, em THREAD_MEMBER_LIST_UPDATE.
    fn subscribe(g: *Gateway, guild: Id, channel: Id, thread: Id) void {
        if (guild == 0 or channel == 0) return;
        g.sub_guild = guild;
        g.sub_channel = channel;
        g.sub_thread = thread;
        g.queueOp(.{ .lazy = .{ .guild = guild, .channel = channel, .thread = thread } });
    }

    /// Saímos do servidor (kick, ban, ou saímos nós; net/saida_servidor.zig): a lista
    /// de membros não é pedida de novo na reconexão, o que dele esperava na fila ou a
    /// conexão voltar não sai, e a call de lá acaba aqui também. Do lado do Discord ela
    /// já acabou: sem op 4 para sair, e sem tentar voltar com o token velho.
    fn leftGuild(g: *Gateway, id: Id) void {
        g.replySearch(g.search.leftGuild(&g.outbox, id));
        g.outbox.forgetGuild(id);
        if (g.sub_guild == id) {
            g.sub_guild = 0;
            g.sub_channel = 0;
            g.sub_thread = 0;
        }
        // Num RESUME, o GUILD_DELETE perdido chega antes do RESUMED, com o que foi
        // pedido sem conexão ainda guardado (e o op 4 sem resposta, que iria de novo).
        var i: usize = g.held.items.len;
        while (i > 0) {
            i -= 1;
            if (saida.heldGuild(g.held.items[i]) == id) freeCommand(g.held.orderedRemove(i));
        }
        if (g.voice_unconfirmed) |v| if (v.guild == id) {
            g.voice_unconfirmed = null;
        };
        if (g.voice_guild == id and g.voice_channel != 0) {
            g.stopVoice();
            g.voice_channel = 0;
            // O app sai da call sem mandar nada (como quando alguém nos desconecta).
            g.emit(.{ .voice_state = .{ .channel = null, .user = g.me } });
        }
    }

    /// Nome do status no gateway (offline = invisível para os outros): o
    /// mesmo das configurações da conta.
    const statusName = status_proto.statusName;

    /// "since" da relação (ISO) em ms; 0 = não veio.
    fn sinceMs(rv: Value) i64 {
        const t = j.str(j.get(rv, "since")) orelse return 0;
        return j.isoTime(t) * 1000;
    }

    fn relationshipKind(v: ?Value) types.Relationship {
        return switch (j.int(v) orelse 0) {
            1 => .friend,
            2 => .blocked,
            3 => .incoming,
            4 => .outgoing,
            else => .none,
        };
    }

    fn roleFor(uid: Id) u8 {
        return @intCast((uid >> 22) % 8);
    }

    fn dispatch(g: *Gateway, t: []const u8, d: Value, arena: std.mem.Allocator) !void {
        if (std.mem.eql(u8, t, "READY")) return g.onReady(d, arena);
        // Palcos, a mesa de sons, reações na call, status dos canais de voz e eventos
        // marcados (net/voz_eventos_net.zig).
        if (voz_eventos_net.dispatch(g, t, d)) return;
        // As transmissões (Go Live) que estamos vendo (net/transmissao_net.zig).
        if (transmissao_net.dispatch(g, t, d)) return;
        // Limite de um op específico: o op 8 volta para a fila e espera; o resto só registra.
        if (std.mem.eql(u8, t, "RATE_LIMITED")) {
            const op = j.int(j.get(d, "opcode")) orelse -1;
            if (debug_log.isOn()) std.log.info("gateway: o Discord limitou o op {d}; esperar {d} ms", .{ op, member_ask.limited(d).wait_ms });
            if (op == 8) g.membersLimited(d);
            return;
        }
        if (std.mem.eql(u8, t, "RESUMED")) {
            // Um op 8 escrito logo antes da queda pode não ter chegado: quem estava nos
            // pedidos sem resposta volta a poder ser pedido (no ritmo da fila).
            member_ask.releaseSent(&g.members_ask, &g.members_sent);
            g.replySearch(g.search.lost());
            // O gateway reenviou o que perdemos; o estado local continua válido. O op 4
            // escrito pouco antes da queda que não teve resposta nesses eventos se perdeu:
            // vai de novo, antes do que ainda espera na fila.
            if (g.voice_unconfirmed) |v| {
                g.voice_unconfirmed = null;
                g.outbox.unpop(.{ .voice = v });
            }
            g.gatewayReady();
            g.emit(.{ .status = .ready });
            // Um pedido de lista feito bem na hora da queda se perdeu.
            if (g.sub_guild != 0) g.subscribe(g.sub_guild, g.sub_channel, g.sub_thread);
            return;
        }
        if (std.mem.startsWith(u8, t, "INTERACTION_") or std.mem.eql(u8, t, "APPLICATION_COMMAND_AUTOCOMPLETE_RESPONSE")) return g.onInteraction(t, d);
        if (std.mem.eql(u8, t, "MESSAGE_CREATE")) {
            g.upsertUsers(d);
            if (j.get(d, "member")) |m| g.memberColor(j.id(j.get(d, "guild_id")) orelse 0, j.id(j.get(j.get(d, "author") orelse .null, "id")) orelse 0, m);
            // Quem foi mencionado vem com o membro dele: o apelido aparece na menção.
            if (j.id(j.get(d, "guild_id"))) |gid| for (j.array(j.get(d, "mentions"))) |mu| {
                if (j.get(mu, "member")) |mm| g.memberFace(gid, j.id(j.get(mu, "id")) orelse 0, mm);
            };
            g.messageThread(d);
            if (try g.message(d)) |m| {
                // DM ou grupo: a conversa pode não estar na lista (nova sem
                // CHANNEL_CREATE, ou fechada antes); o Store cuida disso antes.
                const ct = j.int(j.get(d, "channel_type"));
                if (j.id(j.get(d, "guild_id")) == null and (ct == null or ct == 1 or ct == 3)) {
                    g.emit(.{ .dm_message = .{ .channel = m.channel, .author = m.author, .group = ct == 3 } });
                }
                g.emit(.{ .message_create = m });
                g.emitPoll(d);
            }
            return;
        }
        if (std.mem.eql(u8, t, "MESSAGE_UPDATE")) {
            // Pode vir só com os embeds (a prévia de um link, segundos depois).
            const ch = j.id(j.get(d, "channel_id")) orelse return;
            const id = j.id(j.get(d, "id")) orelse return;
            const text = j.str(j.get(d, "content"));
            const content: ?[]const u8 = if (text) |t2| try j.simplifyContent(alloc, t2) else null;
            const raw: ?[]const u8 = if (text != null and content.?.len != text.?.len) try alloc.dupe(u8, text.?) else null;
            const has_embeds = j.get(d, "embeds") != null or j.get(d, "components") != null;
            var atts: ?[]types.Attachment = null;
            if (j.get(d, "attachments") != null) {
                atts = try attachmentsOf(d);
            } else if (has_embeds) {
                // Só os embeds de imagem: o Store junta com os anexos que já tinha.
                var list: std.ArrayList(types.Attachment) = .empty;
                try embedAttachments(d, &list);
                atts = try list.toOwnedSlice(alloc);
            }
            // A edição traz a mensagem inteira, com quem ela chama; a que só
            // completa os embeds não traz `mentions`.
            const full = j.get(d, "mentions") != null;
            g.emit(.{ .message_update = .{
                .channel = ch,
                .id = id,
                .content = content,
                .raw = raw,
                // A hora da edição (a dica do "(editado)"); a que só completa os embeds não traz.
                .edited_at = mensagem_json.editadaEm(d),
                .embeds = if (has_embeds) try embedsOf(d) else null,
                .attachments = atts,
                // Um arquivo tirado da mensagem: a lista que veio é a de agora.
                .atts_full = j.get(d, "attachments") != null,
                .pinned = if (j.get(d, "pinned")) |p| p == .bool and p.bool else null,
                // Publicada no canal de anúncios: o "Publicar" do menu some.
                .flags = envio_json.flagsOf(d),
                .mentions = if (full) .{ .me = g.mentionedMe(d), .everyone = mentionEveryone(d), .roles = try mentionRolesOf(d) } else null,
            } });
            // A enquete acabou (a contagem final chega assim).
            g.emitPoll(d);
            return;
        }
        const vote_add = std.mem.eql(u8, t, "MESSAGE_POLL_VOTE_ADD");
        if (vote_add or std.mem.eql(u8, t, "MESSAGE_POLL_VOTE_REMOVE")) {
            g.emit(.{ .poll_vote = .{
                .channel = j.id(j.get(d, "channel_id")) orelse return,
                .id = j.id(j.get(d, "message_id")) orelse return,
                .user = j.id(j.get(d, "user_id")) orelse return,
                .answer = @intCast(std.math.clamp(j.int(j.get(d, "answer_id")) orelse return, 0, std.math.maxInt(u32))),
                .add = vote_add,
            } });
            return;
        }
        if (std.mem.eql(u8, t, "MESSAGE_DELETE")) {
            g.emit(.{ .message_delete = .{ .channel = j.id(j.get(d, "channel_id")) orelse return, .id = j.id(j.get(d, "id")) orelse return } });
            return;
        }
        if (std.mem.eql(u8, t, "MESSAGE_DELETE_BULK")) {
            const ch = j.id(j.get(d, "channel_id")) orelse return;
            for (j.array(j.get(d, "ids"))) |idv| {
                const id = j.id(idv) orelse continue;
                g.emit(.{ .message_delete = .{ .channel = ch, .id = id } });
            }
            return;
        }
        if (std.mem.eql(u8, t, "GUILD_CREATE")) {
            try g.onGuildCreate(d);
            return;
        }
        if (std.mem.eql(u8, t, "GUILD_DELETE")) {
            // `unavailable`: queda do Discord, não saída. O servidor volta com
            // um GUILD_CREATE, e as mensagens em memória continuam valendo.
            if (j.get(d, "unavailable")) |u| if (u == .bool and u.bool) return;
            if (j.id(j.get(d, "id"))) |id| {
                g.faces.forgetGuild(id);
                // O op 8 de lá sai da fila (a espera do servidor fica: o limite é por
                // sessão), e um RATE_LIMITED atrasado não o traz de volta.
                g.members_ask.forgetGuild(id);
                for (&g.members_sent) |*x| if (x.req.guild == id) {
                    x.req.guild = 0;
                };
                g.leftGuild(id);
                g.emit(.{ .guild_delete = id });
            }
            return;
        }
        if (std.mem.eql(u8, t, "GUILD_UPDATE")) {
            const gid = j.id(j.get(d, "id")) orelse return;
            const name = guildName(d);
            // Reaproveita o merge do GUILD_CREATE para atualizar o nome.
            if (j.get(d, "roles")) |rl| g.ingestRoles(gid, j.array(rl));
            if (j.get(d, "emojis")) |el| g.ingestEmojis(gid, j.array(el));
            if (j.get(d, "stickers")) |sl| g.ingestStickers(gid, j.array(sl));
            g.emit(.{ .guild_create = .{
                .guild = .{
                    .id = gid,
                    .name = dupe(name),
                    .acronym = try j.acronym(alloc, name),
                    .color = @intCast((gid >> 22) % 8),
                    .icon = guildIcon(d),
                    .banner = guildBanner(d),
                    .can_banner = canBanner(d),
                    .description = guildDescription(d),
                    .onboarding = hasFeature(d, "GUILD_ONBOARDING"),
                    .boas_vindas = hasFeature(d, "WELCOME_SCREEN_ENABLED"),
                    .cores_cargo = hasFeature(d, "ENHANCED_ROLE_COLORS"),
                    .boost_tier = boostTier(d),
                    .boosts = boostCount(d),
                    .role_icons = hasFeature(d, "ROLE_ICONS"),
                },
                .channels = try alloc.alloc(types.Channel, 0),
                .voice = try alloc.alloc([2]Id, 0),
            } });
            return;
        }
        if (std.mem.eql(u8, t, "GUILD_EMOJIS_UPDATE")) {
            g.ingestEmojis(j.id(j.get(d, "guild_id")) orelse return, j.array(j.get(d, "emojis")));
            return;
        }
        if (std.mem.eql(u8, t, "GUILD_STICKERS_UPDATE")) {
            g.ingestStickers(j.id(j.get(d, "guild_id")) orelse return, j.array(j.get(d, "stickers")));
            return;
        }
        if (std.mem.eql(u8, t, "CHANNEL_CREATE") or std.mem.eql(u8, t, "CHANNEL_UPDATE")) {
            // Escondido pelo Discord (perdeu o acesso): sai da lista, como num CHANNEL_DELETE
            // (com "Mostrar canais ocultos", o de voz fica, marcado: core/canal_oculto.zig).
            // O da nossa call nunca sai: fica, oculto, enquanto estamos nele.
            const kind_i = j.int(j.get(d, "type")) orelse 0;
            const cid = j.id(j.get(d, "id")) orelse 0;
            const nosso = cid != 0 and cid == g.voice_channel;
            switch (canal_oculto.destinoNaCall(j.int(j.get(d, "flags")), kind_i, canal_oculto.mostrar.load(.monotonic), nosso)) {
                .fora => {
                    if (cid != 0) g.emit(.{ .channel_delete = cid });
                    return;
                },
                .oculto => if (nosso) {
                    if (ocultoValue(d, 0, kind_i)) |ch| g.emit(.{ .channel_upsert = ch });
                    return;
                },
                .normal => {},
            }
            if (try g.channelValue(d, 0)) |ch| g.emit(.{ .channel_upsert = ch });
            return;
        }
        if (std.mem.eql(u8, t, "CHANNEL_DELETE") or std.mem.eql(u8, t, "THREAD_DELETE")) {
            if (j.id(j.get(d, "id"))) |id| g.emit(.{ .channel_delete = id });
            return;
        }
        if (std.mem.eql(u8, t, "THREAD_CREATE") or std.mem.eql(u8, t, "THREAD_UPDATE")) {
            if (try g.channelValue(d, 0)) |ch| g.emit(.{ .channel_upsert = ch });
            return;
        }
        if (std.mem.eql(u8, t, "THREAD_LIST_SYNC")) return g.onThreadListSync(d);
        if (std.mem.eql(u8, t, "THREAD_MEMBER_UPDATE")) {
            // É o nosso (o Discord só manda este sobre a própria conta).
            if (j.id(j.get(d, "user_id"))) |uid| if (uid != g.me) return;
            const tid = j.id(j.get(d, "id")) orelse return;
            g.emit(.{ .thread_joined = .{ .thread = tid, .joined = true } });
            // Silenciada e o nível de notificação dela (o menu da thread mostra).
            @import("extras_net.zig").emitThreadMember(g, tid, d);
            return;
        }
        if (std.mem.eql(u8, t, "THREAD_MEMBERS_UPDATE")) return g.onThreadMembersUpdate(d);
        if (std.mem.eql(u8, t, "THREAD_MEMBER_LIST_UPDATE")) {
            const tid = j.id(j.get(d, "thread_id")) orelse return;
            g.ingestPresences(j.array(j.get(d, "presences")));
            return g.emitThreadMembers(tid, j.array(j.get(d, "members")));
        }
        if (std.mem.eql(u8, t, "USER_REQUIRED_ACTION_UPDATE")) {
            g.emit(.{ .acao_conta = acao_conta.deTexto(j.str(j.get(d, "required_action"))) });
            return;
        }
        if (std.mem.eql(u8, t, "GUILD_MEMBER_UPDATE") or std.mem.eql(u8, t, "USER_UPDATE")) {
            const u = j.get(d, "user") orelse d;
            const uid = j.id(j.get(u, "id")) orelse return;
            historico_obs.usuario(u);
            if (uid == g.me and std.mem.eql(u8, t, "USER_UPDATE")) {
                if (j.int(j.get(u, "premium_type"))) |p| g.emit(.{ .premium = @intCast(std.math.clamp(p, 0, 255)) });
                if (limits_json.userFlagsOf(u)) |f| g.emit(.{ .account_flags = f });
                seguranca_net.onUserUpdate(g, u);
            }
            g.emit(.{ .user_update = .{ .id = uid, .name = dupe(userName(u)), .username = handleOf(u), .role = roleFor(uid), .status = .offline, .avatar = avatarOf(u), .decoration = decorationOf(u), .enfeites = enfeitesOf(u), .bot = user_json.isBot(u), .verified_bot = user_json.isVerifiedBot(u) } });
            if (j.id(j.get(d, "guild_id"))) |gid| g.memberColor(gid, uid, d);
            return;
        }
        if (std.mem.eql(u8, t, "GUILD_ROLE_CREATE") or std.mem.eql(u8, t, "GUILD_ROLE_UPDATE")) {
            const gid = j.id(j.get(d, "guild_id")) orelse return;
            const role = j.get(d, "role") orelse return;
            g.ingestRoles(gid, &.{role});
            return;
        }
        if (std.mem.eql(u8, t, "USER_SETTINGS_PROTO_UPDATE")) {
            // Mudou a pasta/ordem em outro dispositivo (tipo 1 = configurações gerais).
            const st = j.get(d, "settings") orelse return;
            if ((j.int(j.get(st, "type")) orelse 0) != 1) return;
            const b64 = j.str(j.get(st, "proto")) orelse return;
            const partial = if (j.get(d, "partial")) |pv| pv == .bool and pv.bool else false;
            g.settings1.update(b64, partial);
            conta_net.onProtoUpdate(g, b64, partial);
            seguranca_net.emitirPrivacidade(g);
            if (settings_proto.fromProtoBase64(alloc, b64)) |layout| g.emitFolders(layout) else |_| {}
            return;
        }
        if (std.mem.eql(u8, t, "USER_GUILD_SETTINGS_UPDATE")) return conta_net.onGuildSettingsUpdate(g, d);
        if (std.mem.eql(u8, t, "GUILD_ROLE_DELETE")) {
            if (j.id(j.get(d, "role_id"))) |rid| g.emit(.{ .role_delete = rid });
            return;
        }
        // Banido ou desbanido agora: a lista de banidos aberta muda junto (ui/moderacao.zig).
        if (std.mem.eql(u8, t, "GUILD_BAN_ADD") or std.mem.eql(u8, t, "GUILD_BAN_REMOVE")) {
            const gid = j.id(j.get(d, "guild_id")) orelse return;
            const u = j.get(d, "user") orelse return;
            const uid = j.id(j.get(u, "id")) orelse return;
            const add = std.mem.eql(u8, t, "GUILD_BAN_ADD");
            if (add) g.upsert(u);
            g.emit(.{ .ban_live = .{ .guild = gid, .user = uid, .add = add } });
            return;
        }
        if (std.mem.eql(u8, t, "GUILD_MEMBER_REMOVE")) {
            const gid = j.id(j.get(d, "guild_id")) orelse return;
            const u = j.get(d, "user") orelse return;
            const uid = j.id(j.get(u, "id")) orelse return;
            // O Store solta o apelido de quem saiu: voltando com o mesmo, ele vai de novo.
            g.faces.forget(gid, uid);
            g.emit(.{ .member_remove = .{ .guild = gid, .user = uid } });
            return;
        }
        if (std.mem.eql(u8, t, "GUILD_MEMBER_LIST_UPDATE")) {
            try g.onMemberList(d);
            return;
        }
        if (std.mem.eql(u8, t, "RELATIONSHIP_ADD") or std.mem.eql(u8, t, "RELATIONSHIP_UPDATE")) {
            if (j.get(d, "user")) |u| g.upsert(u);
            conta_net.onRelationship(g, d, false);
            const uid = j.id(j.get(d, "id")) orelse return;
            g.emit(.{ .relationship = .{ .user = uid, .kind = relationshipKind(j.get(d, "type")), .since_ms = sinceMs(d), .nickname = optDupe(j.str(j.get(d, "nickname"))) } });
            return;
        }
        // As salvas da conta mudaram (aqui ou em outro aparelho): core/salvas_sync.zig.
        if (std.mem.eql(u8, t, "SAVED_MESSAGE_CREATE")) {
            const it = (salvas_sync.itemDe(alloc, d) catch return) orelse return;
            g.emit(.{ .salvas = .{ .criada = it } });
            return;
        }
        if (std.mem.eql(u8, t, "SAVED_MESSAGE_DELETE")) {
            const ch = j.id(j.get(d, "channel_id")) orelse return;
            const msg = j.id(j.get(d, "message_id")) orelse return;
            g.emit(.{ .salvas = .{ .apagada = .{ .channel = ch, .message = msg } } });
            return;
        }
        if (std.mem.eql(u8, t, "RELATIONSHIP_REMOVE")) {
            conta_net.onRelationship(g, d, true);
            const uid = j.id(j.get(d, "id")) orelse return;
            g.emit(.{ .relationship = .{ .user = uid, .kind = .none } });
            return;
        }
        if (std.mem.eql(u8, t, "CHANNEL_RECIPIENT_ADD") or std.mem.eql(u8, t, "CHANNEL_RECIPIENT_REMOVE")) {
            const u = j.get(d, "user") orelse return;
            const add = std.mem.eql(u8, t, "CHANNEL_RECIPIENT_ADD");
            if (add) g.upsert(u);
            g.emit(.{ .recipient = .{ .channel = j.id(j.get(d, "channel_id")) orelse return, .user = j.id(j.get(u, "id")) orelse return, .add = add } });
            return;
        }
        if (std.mem.eql(u8, t, "MESSAGE_ACK")) {
            const a = read_json.ack(d) orelse return;
            g.emit(.{ .read = .{ .channel = a.channel, .message = a.message, .mentions = a.mentions, .manual = a.manual } });
            return;
        }
        if (std.mem.eql(u8, t, "CHANNEL_PINS_UPDATE")) {
            if (j.id(j.get(d, "channel_id"))) |id| g.emit(.{ .pins_changed = id });
            return;
        }
        if (std.mem.eql(u8, t, "VOICE_STATE_UPDATE")) {
            const user = j.id(j.get(d, "user_id")) orelse return;
            const chan = j.id(j.get(d, "channel_id"));
            // Quem entra na call vem com o membro: a pessoa em si (sem ela a lista da call
            // pula quem o app nunca viu, como um bot de música que nunca escreveu), o
            // apelido, a foto e a cor do servidor.
            if (j.get(d, "member")) |m| {
                if (j.get(m, "user")) |u| g.upsert(u);
                g.memberColor(j.id(j.get(d, "guild_id")) orelse 0, user, m);
            }
            g.emit(.{ .voice_state = .{ .channel = chan, .user = user, .flags = voiceFlagsOf(d), .guild = j.id(j.get(d, "guild_id")) orelse 0 } });
            if (user == g.me) {
                // O registro de depuração: para onde o Discord diz que fomos, de onde, se foi
                // pedido nosso (op 4) ou alguém nos moveu, e se a sessão de voz mudou (o id
                // dela não vai para o registro).
                if (debug_log.isOn()) {
                    const sid_novo = if (j.str(j.get(d, "session_id"))) |sid| !std.mem.eql(u8, sid, g.voice_session[0..g.voice_session_len]) else false;
                    const pedido = if (g.voice_unconfirmed) |v| std.meta.eql(v.channel, chan) else false;
                    const como = if (pedido) "pedido nosso (op 4)" else if (chan == null) "saída sem op 4 nosso" else if (g.voice_channel != 0 and chan.? != g.voice_channel) "movidos por alguém" else "sem op 4 nosso";
                    std.log.info("voz: nosso estado de voz: canal {d} (antes {d}), {s}, sessão de voz {s}, conexão de voz {s}", .{ chan orelse 0, g.voice_channel, como, if (sid_novo) "nova" else "a mesma", if (g.voice != null) "aberta" else "fechada" });
                    // Mudo/surdo diferente do último op 4, sem nenhum nosso esperando resposta:
                    // outro aparelho (que tomou a call) ou o Discord. Fica só no registro.
                    const vf = voiceFlagsOf(d);
                    const nosso = call_json.noFio(g.voice_mute, g.voice_deaf, g.voice_fake_mute, g.voice_fake_deaf);
                    if (g.voice_unconfirmed == null and chan != null and (vf.self_mute != nosso.mute or vf.self_deaf != nosso.deaf))
                        std.log.info("voz: o Discord diz mudo {} e surdo {}, e o nosso último op 4 disse {} e {}: aqui continua valendo o deste aparelho", .{ vf.self_mute, vf.self_deaf, nosso.mute, nosso.deaf });
                }
                if (g.voice_unconfirmed) |v| {
                    const vf = voiceFlagsOf(d);
                    if (v.confirmedBy(chan, vf.self_mute, vf.self_deaf)) g.voice_unconfirmed = null;
                }
                if (j.str(j.get(d, "session_id"))) |sid| {
                    // Sessão de voz nova (outro dispositivo, reconexão): a
                    // conexão antiga não vale mais.
                    if (g.voice != null and !std.mem.eql(u8, sid, g.voice_session[0..g.voice_session_len])) g.killVoice();
                    g.voice_session_len = @min(sid.len, g.voice_session.len - 1);
                    @memcpy(g.voice_session[0..g.voice_session_len], sid[0..g.voice_session_len]);
                }
                if (chan) |ch| {
                    // Alguém nos moveu: a conexão segue (o servidor de voz
                    // manda o grupo novo do DAVE) ou cai com 4014/4022 e
                    // volta pelo VOICE_SERVER_UPDATE. Trocar de canal por
                    // aqui já mudou `voice_channel` antes do op 4.
                    if (g.voice_channel != 0 and ch != g.voice_channel) {
                        g.voice_moved.moved(nowMs());
                        // O "pronta" que vale é o da conexão depois da troca: o da conexão
                        // de antes limparia a troca no tick seguinte, e uma queda logo depois
                        // não pediria o canal de novo.
                        if (g.voice) |vc| vc.ready.store(false, .release);
                    }
                    if (g.voice) |vc| vc.channel.store(ch, .release);
                    g.voice_channel = ch;
                    // O self_mute/self_deaf daqui nunca vira o mudo/surdo de verdade: quem
                    // manda é o app (join_voice/voice_flags). Um eco atrasado do op 4 do falso
                    // ligado chegava depois do desliga e deixava a conexão (e a próxima, numa
                    // reconexão) muda e surda de verdade. E outro aparelho só muda o daqui
                    // tomando a call (sessão de voz nova): o mudo dele é dele, não deste.
                    g.tryStartVoice();
                } else {
                    g.stopVoice();
                    g.voice_channel = 0;
                }
            }
            return;
        }
        // O começo da call de cada canal de voz (o tempo ao lado do canal).
        if (std.mem.eql(u8, t, "CHANNEL_INFO")) {
            // O mesmo op 43 traz o status de cada canal de voz.
            voz_eventos_net.onChannelInfo(g, d);
            const ci = (voice_info.channelInfo(alloc, d) catch return) orelse return;
            g.emit(.{ .channel_info = .{ .guild = ci.guild, .starts = ci.starts } });
            return;
        }
        if (std.mem.eql(u8, t, "VOICE_CHANNEL_START_TIME_UPDATE")) {
            const su = voice_info.startUpdate(d) orelse return;
            g.emit(.{ .voice_start = .{ .guild = su.guild, .channel = su.channel, .start_s = su.start_s } });
            return;
        }
        if (std.mem.eql(u8, t, "VOICE_SERVER_UPDATE")) {
            if (debug_log.isOn()) std.log.info("voz: VOICE_SERVER_UPDATE (servidor {s}, estamos no canal {d})", .{ if (j.str(j.get(d, "endpoint")) != null) "novo" else "nenhum ainda", g.voice_channel });
            if (g.voice_channel == 0) return;
            const gid = j.id(j.get(d, "guild_id")) orelse g.voice_guild;
            // Call de DM/grupo: vem sem servidor e com o canal da conversa.
            if (g.voice_guild == 0) if (j.id(j.get(d, "channel_id"))) |cid| if (cid != g.voice_channel) return;
            if (gid == g.voice_guild or g.voice_guild == 0) {
                // Servidor de voz novo (ou nenhum ainda, endpoint null): a
                // conexão atual morre; abre outra quando vier o endereço.
                g.killVoice();
                g.voice_endpoint_len = 0;
                g.voice_wait_until = nowMs() + 8000;
                if (j.str(j.get(d, "endpoint"))) |ep| {
                    g.voice_endpoint_len = @min(ep.len, g.voice_endpoint.len - 1);
                    @memcpy(g.voice_endpoint[0..g.voice_endpoint_len], ep[0..g.voice_endpoint_len]);
                }
                if (j.str(j.get(d, "token"))) |tk| {
                    std.log.debug("voz: server update endpoint={s} token={d}", .{ g.voice_endpoint[0..g.voice_endpoint_len], tk.len });
                    g.voice_token_len = @min(tk.len, g.voice_token.len - 1);
                    @memcpy(g.voice_token[0..g.voice_token_len], tk[0..g.voice_token_len]);
                }
                g.tryStartVoice();
            }
            return;
        }
        // Calls de DM e grupo: quem está tocando e quem já está na call.
        if (std.mem.eql(u8, t, "CALL_CREATE") or std.mem.eql(u8, t, "CALL_UPDATE") or std.mem.eql(u8, t, "CALL_DELETE")) {
            const ended = std.mem.eql(u8, t, "CALL_DELETE");
            const cl = call_json.parse(d, g.me, ended) orelse return;
            for (j.array(j.get(d, "voice_states"))) |vs| {
                const uid = j.id(j.get(vs, "user_id")) orelse continue;
                g.emit(.{ .voice_state = .{ .channel = j.id(j.get(vs, "channel_id")) orelse cl.channel, .user = uid, .flags = voiceFlagsOf(vs) } });
            }
            g.emit(.{ .call = cl });
            return;
        }
        if (std.mem.eql(u8, t, "READY_SUPPLEMENTAL")) {
            g.onReadySupplemental(d);
            return;
        }
        if (std.mem.eql(u8, t, "GUILD_MEMBERS_CHUNK")) {
            // Respondido: um RATE_LIMITED atrasado não manda este pedido de novo, e as
            // recusas seguidas daquele servidor recomeçam.
            if (j.str(j.get(d, "nonce"))) |nonce| if (member_ask.nonceSeq(nonce)) |seq| for (&g.members_sent) |*x| if (x.seq == seq) {
                x.req.guild = 0;
            };
            if (j.id(j.get(d, "guild_id"))) |gid| g.outbox.membersAnswered(gid);
            g.ingestMembers(j.id(j.get(d, "guild_id")) orelse 0, d);
            // A resposta de uma busca do `@`: depois dos membros (a lista se refaz com eles).
            if (j.str(j.get(d, "nonce"))) |nonce| if (member_search.nonceSeq(nonce)) |seq| {
                const last = (j.int(j.get(d, "chunk_index")) orelse 0) + 1 >= (j.int(j.get(d, "chunk_count")) orelse 1);
                g.replySearch(g.search.answered(&g.outbox, seq, j.array(j.get(d, "members")).len, last));
                g.flushOutbox();
            };
            return;
        }
        if (std.mem.eql(u8, t, "MESSAGE_REACTION_REMOVE_ALL")) {
            g.emit(.{ .reaction_clear = .{
                .channel = j.id(j.get(d, "channel_id")) orelse return,
                .id = j.id(j.get(d, "message_id")) orelse return,
                .emoji = null,
            } });
            return;
        }
        if (std.mem.eql(u8, t, "MESSAGE_REACTION_REMOVE_EMOJI")) {
            const emoji = j.get(d, "emoji") orelse return;
            g.emit(.{ .reaction_clear = .{
                .channel = j.id(j.get(d, "channel_id")) orelse return,
                .id = j.id(j.get(d, "message_id")) orelse return,
                .emoji = emojiOf(emoji),
            } });
            return;
        }
        const add = std.mem.eql(u8, t, "MESSAGE_REACTION_ADD");
        if (add or std.mem.eql(u8, t, "MESSAGE_REACTION_REMOVE")) {
            const user = j.id(j.get(d, "user_id")) orelse return;
            // A nossa volta aqui também: o Store ignora o que já aplicou na
            // hora, e o que veio de outro aparelho entra.
            const emoji = j.get(d, "emoji") orelse return;
            var r = emojiOf(emoji);
            // type 1 = super reação (BURST), com a cor dela.
            if (j.int(j.get(d, "type")) == 1) {
                r.burst = 1;
                r.burst_rgb = envio_json.burstColor(d);
            }
            g.emit(.{ .reaction = .{
                .channel = j.id(j.get(d, "channel_id")) orelse return,
                .id = j.id(j.get(d, "message_id")) orelse return,
                .emoji = r,
                .user = user,
                .add = add,
                // Só no ADD: de quem é a mensagem (o gatilho "reagiram à minha mensagem").
                .message_author = j.id(j.get(d, "message_author_id")) orelse 0,
            } });
            return;
        }
        if (std.mem.eql(u8, t, "TYPING_START")) {
            const user = j.id(j.get(d, "user_id")) orelse return;
            if (user == g.me) return;
            if (j.get(d, "member")) |m| {
                if (j.get(m, "user")) |u| g.upsert(u);
                g.memberColor(j.id(j.get(d, "guild_id")) orelse 0, user, m);
            }
            g.emit(.{ .typing_start = .{ .channel = j.id(j.get(d, "channel_id")) orelse return, .user = user } });
            return;
        }
        if (std.mem.eql(u8, t, "PRESENCE_UPDATE")) {
            const u = j.get(d, "user") orelse return;
            // A presença costuma trazer só o ID: sem nome não há o que atualizar.
            if (j.get(u, "username") != null) g.upsert(u);
            const st = statusOf(d);
            g.emit(.{ .presence_update = .{
                .user = j.id(j.get(u, "id")) orelse return,
                .status = st,
                .activity = presenceActivity(d),
                .activities = presenceActivities(d),
                .platforms = platformsOf(d),
            } });
            return;
        }
    }

    /// O limite de pessoas de um canal de voz (0 = sem; o Discord vai até 99).
    fn userLimitOf(cv: Value) u16 {
        return @intCast(std.math.clamp(j.int(j.get(cv, "user_limit")) orelse 0, 0, 99));
    }

    fn statusOf(v: Value) types.Status {
        return std.meta.stringToEnum(types.Status, j.str(j.get(v, "status")) orelse "offline") orelse .offline;
    }

    fn guildName(v: Value) []const u8 {
        if (j.str(j.get(v, "name"))) |n| if (n.len > 0) return n;
        if (j.get(v, "properties")) |p| if (j.str(j.get(p, "name"))) |n| return n;
        return i18n.tr("servidor", "server");
    }

    fn emojiOf(e: Value) types.Reaction {
        const name = j.str(j.get(e, "name")) orelse "?";
        if (j.isNull(j.get(e, "id"))) return types.Reaction.init(name);
        const animated = if (j.get(e, "animated")) |a| a == .bool and a.bool else false;
        return types.Reaction.initCustom(name, j.id(j.get(e, "id")) orelse 0, animated);
    }

    pub fn upsert(g: *Gateway, u: Value) void {
        const uid = j.id(j.get(u, "id")) orelse return;
        // O histórico de perfis compara com o último visto (desligado, nada).
        historico_obs.usuario(u);
        g.emit(.{ .user_upsert = .{ .id = uid, .name = dupe(userName(u)), .username = handleOf(u), .role = roleFor(uid), .status = .offline, .avatar = avatarOf(u), .decoration = decorationOf(u), .enfeites = enfeitesOf(u), .bot = user_json.isBot(u), .verified_bot = user_json.isVerifiedBot(u) } });
    }

    pub fn upsertUsers(g: *Gateway, m: Value) void {
        if (j.get(m, "author")) |a| {
            const id = user_json.authorId(m);
            if (id & types.webhook_id_bit == 0) {
                g.upsert(a);
            } else {
                var ub: [160]u8 = undefined;
                g.emit(.{ .user_upsert = .{ .id = id, .name = dupe(userName(a)), .role = roleFor(id), .status = .offline, .avatar = optDupe(user_json.webhookAvatar(&ub, a)), .bot = true, .webhook = true } });
            }
        }
        for (j.array(j.get(m, "mentions"))) |u| g.upsert(u);
        // Quem usou o comando que a mensagem responde (a linha "fulano usou /comando").
        for ([_][]const u8{ "interaction_metadata", "interaction" }) |k| if (j.get(m, k)) |iv| if (j.get(iv, "user")) |u| {
            g.upsert(u);
            break;
        };
    }

    fn presenceStatus(p: Value) types.Status {
        if (j.get(p, "presence")) |inner| return statusOf(inner);
        return statusOf(p);
    }

    /// Monta o texto que a interface mostra ("Jogando …", "Ouvindo …").
    /// Retorna "" quando a pessoa não está fazendo nada (limpa o anterior).
    fn presenceActivity(p: Value) ?[]const u8 {
        const acts = if (j.get(p, "presence")) |inner| j.array(j.get(inner, "activities")) else j.array(j.get(p, "activities"));
        if (acts.len == 0) return "";
        const a = acts[0];
        const kind = j.int(j.get(a, "type")) orelse 0;
        const name = j.str(j.get(a, "name")) orelse "";
        if (kind == 4) {
            // Status personalizado: o texto fica em `state`.
            const state = j.str(j.get(a, "state")) orelse name;
            if (state.len == 0) return "";
            return std.fmt.allocPrint(alloc, "{s}", .{state}) catch null;
        }
        if (kind == 6) {
            // Status da call (HANG): "Relaxando", "Já volto"… ou o texto de quem pôs; nunca
            // "Jogando Hang Status".
            const hang = user_json.hangText(j.str(j.get(a, "state")) orelse "", j.str(j.get(a, "details")) orelse "");
            if (hang.len == 0) return "";
            return std.fmt.allocPrint(alloc, "{s}", .{hang}) catch null;
        }
        if (name.len == 0) return "";
        const prefix: []const u8 = switch (kind) {
            1 => i18n.tr("Transmitindo ", "Streaming "),
            2 => i18n.tr("Ouvindo ", "Listening to "),
            3 => i18n.tr("Assistindo ", "Watching "),
            5 => i18n.tr("Competindo em ", "Competing in "),
            else => i18n.tr("Jogando ", "Playing "),
        };
        return std.fmt.allocPrint(alloc, "{s}{s}", .{ prefix, name }) catch null;
    }

    /// As atividades com nome (jogo, música, transmissão…), sem o status
    /// personalizado (esse já vira o texto de `presenceActivity`). Até 3.
    fn presenceActivities(p: Value) ?[]types.Activity {
        const acts = if (j.get(p, "presence")) |inner| j.array(j.get(inner, "activities")) else j.array(j.get(p, "activities"));
        var out: std.ArrayList(types.Activity) = .empty;
        for (acts) |a| {
            const kind = j.int(j.get(a, "type")) orelse 0;
            const name = j.str(j.get(a, "name")) orelse "";
            // O status personalizado e o da call (HANG) já são o texto de `presenceActivity`.
            if (kind == 4 or kind == 6 or name.len == 0 or out.items.len == 3) continue;
            const ts = j.get(a, "timestamps");
            const app = j.id(j.get(a, "application_id")) orelse 0;
            var ib: [512]u8 = undefined;
            const img = if (j.get(a, "assets")) |as| activityImage(&ib, app, j.str(j.get(as, "large_image")) orelse "") else "";
            out.append(alloc, .{
                .kind = @intCast(std.math.clamp(kind, 0, 255)),
                .name = dupeOpt(name) catch "",
                .details = dupeOpt(j.str(j.get(a, "details")) orelse "") catch "",
                .state = dupeOpt(j.str(j.get(a, "state")) orelse "") catch "",
                .start_ms = if (ts) |t| j.int(j.get(t, "start")) orelse 0 else 0,
                .end_ms = if (ts) |t| j.int(j.get(t, "end")) orelse 0 else 0,
                .image = dupeOpt(img) catch "",
                .app = app,
            }) catch break;
        }
        return out.toOwnedSlice(alloc) catch null;
    }

    /// De onde a pessoa está conectada: o `client_status` da presença (no MergedPresence
    /// do READY_SUPPLEMENTAL vem dentro de `presence`). null = não veio, fica o de antes.
    fn platformsOf(p: Value) ?u8 {
        const src = j.get(p, "presence") orelse p;
        const cs = j.get(src, "client_status") orelse return null;
        return plataformas.fromStatuses(j.str(j.get(cs, "desktop")), j.str(j.get(cs, "mobile")), j.str(j.get(cs, "web")), j.str(j.get(cs, "embedded")), j.str(j.get(cs, "vr")));
    }

    /// Imagem grande da atividade como URL que o cache de imagens aceita. As regras
    /// ("mp:external/…" pelo proxy de mídia, o número como asset da aplicação no CDN
    /// e a capa do Spotify "spotify:<id>" direto na CDN deles, i.scdn.co) ficam no
    /// `media_url`, testadas no `zig build test`.
    fn activityImage(buf: []u8, app: Id, key: []const u8) []const u8 {
        return media_url.activityImage(buf, app, key);
    }

    /// Presenças podem vir como PresenceUpdate (com `user`) ou como
    /// MergedPresence do READY_SUPPLEMENTAL (com `user_id` e `presence`).
    fn ingestPresences(g: *Gateway, list: []const Value) void {
        for (list) |p| {
            var uid: Id = 0;
            if (j.get(p, "user")) |u| {
                if (j.get(u, "username") != null) g.upsert(u);
                uid = j.id(j.get(u, "id")) orelse 0;
            }
            if (uid == 0) uid = j.id(j.get(p, "user_id")) orelse continue;
            g.emit(.{ .presence_update = .{
                .user = uid,
                .status = presenceStatus(p),
                .activity = presenceActivity(p),
                .activities = presenceActivities(p),
                .platforms = platformsOf(p),
            } });
        }
    }

    /// Um op 8 nosso foi recusado: o servidor dele (meta.guild_id) não pede nada pelo
    /// `retry_after`, nunca menos que a janela de 30 s, com ou sem nonce. O pedido
    /// recusado (pelo nonce, ou o mais novo daquele servidor) volta para a fila; sem
    /// servidor nenhum, todo op 8 espera.
    fn membersLimited(g: *Gateway, d: Value) void {
        var lim = member_ask.limited(d);
        // Uma busca do `@` (nonce "s…"): o servidor espera do mesmo jeito, e ela só volta se
        // a caixa ainda a quer (net/member_search.zig `limited`).
        if (j.str(j.get(j.get(d, "meta") orelse Value.null, "nonce"))) |nonce| if (member_search.nonceSeq(nonce)) |seq| {
            g.replySearch(g.search.limited(&g.outbox, monoMs(), seq, lim.guild, lim.wait_ms));
            g.flushOutbox();
            return;
        };
        var back: ?member_ask.Request = null;
        if (member_ask.pickSent(&g.members_sent, lim)) |x| {
            back = x.req;
            if (lim.guild == 0) lim.guild = x.req.guild;
            // Um segundo RATE_LIMITED do mesmo pedido não o põe na fila duas vezes.
            x.req.guild = 0;
        }
        if (!g.outbox.holdMembers(monoMs(), lim.guild, lim.wait_ms, if (back) |*r| r else null)) g.members_ask.unmark(&back.?);
        // Sem o nosso nonce, pode ter sido uma busca daquele servidor: fica sem resposta.
        g.replySearch(if (lim.seq == null) g.search.limitedUnknown(&g.outbox, lim.guild) else g.search.afterRefusal(&g.outbox));
        g.flushOutbox();
    }

    /// Os `members` de um GUILD_CREATE ou da resposta de um op 8 (GUILD_MEMBERS_CHUNK):
    /// o mesmo caminho do `member` de uma mensagem (cargos e cor do nome, apelido e foto).
    fn ingestMembers(g: *Gateway, gid: Id, v: Value) void {
        for (j.array(j.get(v, "members"))) |m| {
            const u = j.get(m, "user") orelse continue;
            g.upsert(u);
            g.memberColor(gid, j.id(j.get(u, "id")) orelse 0, m);
        }
        g.ingestPresences(j.array(j.get(v, "presences")));
    }

    fn onReadySupplemental(g: *Gateway, d: Value) void {
        g.emitReadStates(d);
        if (j.get(d, "merged_presences")) |mp| {
            g.ingestPresences(j.array(j.get(mp, "friends")));
            for (j.array(j.get(mp, "guilds"))) |list| g.ingestPresences(j.array(list));
        }
        for (j.array(j.get(d, "guilds"))) |gv| {
            for (j.array(j.get(gv, "voice_states"))) |vs| {
                const ch = j.id(j.get(vs, "channel_id")) orelse continue;
                const uid = j.id(j.get(vs, "user_id")) orelse continue;
                g.emit(.{ .voice_state = .{ .channel = ch, .user = uid, .flags = voiceFlagsOf(vs) } });
            }
        }
        // Os membros de quem está nas presenças e nas calls, na ordem de `guilds`:
        // é daqui que sai o apelido de quem aparece na lista da call.
        for (j.array(j.get(d, "merged_members")), 0..) |members, gi| {
            const gid = face_json.mergedGuild(d, gi) orelse continue;
            for (j.array(members)) |m| g.memberFace(gid, face_json.ownerOf(m) orelse continue, m);
        }
        for (j.array(j.get(d, "guilds"))) |gv| g.askVoiceMembers(j.id(j.get(gv, "id")) orelse continue, j.array(j.get(gv, "voice_states")));
    }

    /// Quem já estava nas calls de um servidor quando a sessão abriu chega só com o ID
    /// (os `merged_members` não trazem a pessoa): quem o app ainda não viu (um bot de
    /// música que nunca escreveu) vai num op 8, pela mesma fila e com os mesmos limites
    /// das páginas de histórico. Sem a pessoa, a lista da call a pula.
    fn askVoiceMembers(g: *Gateway, gid: Id, states: []const Value) void {
        if (gid == 0 or g.members_ask.full()) return;
        var ids: [member_ask.max_ids]Id = undefined;
        var n: usize = 0;
        for (states) |vs| {
            if (n == ids.len) break;
            if (j.id(j.get(vs, "channel_id")) == null) continue;
            const uid = j.id(j.get(vs, "user_id")) orelse continue;
            if (uid == g.me) continue;
            ids[n] = uid;
            n += 1;
        }
        if (g.members_ask.page(alloc, gid, ids[0..n])) |r| g.queueMembers(r);
    }

    fn channelValue(g: *Gateway, cv: Value, guild_hint: Id) !?types.Channel {
        const cid = j.id(j.get(cv, "id")) orelse return null;
        // Canal que o Discord esconde de você (core/canal_oculto.zig): não entra, a não ser
        // o de voz (e a categoria) com "Mostrar canais ocultos", marcado.
        const kind_i = j.int(j.get(cv, "type")) orelse 0;
        const destino = canal_oculto.destino(j.int(j.get(cv, "flags")), kind_i, canal_oculto.mostrar.load(.monotonic));
        if (destino == .fora) return null;
        if (destino == .oculto) return ocultoValue(cv, guild_hint, kind_i);
        const kind: types.ChannelKind = switch (kind_i) {
            0, 5 => .text,
            1, 3 => .text,
            2, 13 => .voice,
            4 => .category,
            // Thread abre como conversa; o que muda fica em `.thread`.
            10, 11, 12 => .text,
            15, 16 => .forum,
            else => return null,
        };
        var gid = j.id(j.get(cv, "guild_id")) orelse guild_hint;
        if (kind_i == 1 or kind_i == 3) gid = 0;

        var name: []const u8 = j.str(j.get(cv, "name")) orelse "";
        var recipient: Id = 0;
        var recipients: []Id = &.{};
        var names: [96]u8 = undefined;
        if (kind_i == 1 or kind_i == 3) {
            var list: std.ArrayList(Id) = .empty;
            for (j.array(j.get(cv, "recipient_ids"))) |v| if (j.id(v)) |x| list.append(alloc, x) catch {};
            var nn: usize = 0;
            for (j.array(j.get(cv, "recipients"))) |u| {
                g.upsert(u);
                const uid = j.id(j.get(u, "id")) orelse continue;
                if (std.mem.indexOfScalar(Id, list.items, uid) == null) list.append(alloc, uid) catch {};
                // Grupo sem nome: "ana, bruno, kaique", como no Discord.
                const un = userName(u);
                if (nn + un.len + 2 < names.len) {
                    if (nn > 0) {
                        @memcpy(names[nn..][0..2], ", ");
                        nn += 2;
                    }
                    @memcpy(names[nn..][0..un.len], un);
                    nn += un.len;
                }
            }
            if (list.items.len > 0) recipient = list.items[0];
            if (kind_i == 3) recipients = list.toOwnedSlice(alloc) catch &.{} else list.deinit(alloc);
            if (name.len == 0) name = if (nn > 0) names[0..nn] else if (kind_i == 3) i18n.tr("grupo", "group") else "?";
        }
        if (name.len == 0) name = "?";

        const parent = j.id(j.get(cv, "parent_id")) orelse 0;
        const pos: u16 = @intCast(std.math.clamp(j.int(j.get(cv, "position")) orelse 0, 0, 65535));
        return .{
            .id = cid,
            .guild = gid,
            .parent = if (parent == 0) null else parent,
            .kind = kind,
            .name = dupe(name),
            .topic = dupe(j.str(j.get(cv, "topic")) orelse ""),
            .position = pos,
            .recipient = recipient,
            .recipients = recipients,
            .group = kind_i == 3,
            .icon = optDupe(j.str(j.get(cv, "icon"))),
            .overwrites = overwritesOf(cv),
            .last_message = j.id(j.get(cv, "last_message_id")) orelse 0,
            .thread = thread_json.threadInfo(cv, kind_i),
            .tags = thread_json.forumTags(cv),
            .media = kind_i == 16,
            .news = kind_i == 5,
            .stage = kind_i == 13,
            .require_tag = thread_json.requiresTag(cv),
            .rate_limit_per_user = limits_json.slowmodeOf(cv),
            .user_limit = userLimitOf(cv),
            .request = if (kind_i == 1 or kind_i == 3) social.requestOf(cv) else .none,
            .owner = social.ownerOf(cv, kind_i),
        };
    }

    /// Um canal escondido que fica (core/canal_oculto.zig): só o que vale (id, tipo,
    /// posição, pai), com o nome traduzido no lugar do `__hidden__` e sem exceções.
    fn ocultoValue(cv: Value, guild_hint: Id, kind_i: i64) ?types.Channel {
        const cid = j.id(j.get(cv, "id")) orelse return null;
        const parent = j.id(j.get(cv, "parent_id")) orelse 0;
        return .{
            .id = cid,
            .guild = j.id(j.get(cv, "guild_id")) orelse guild_hint,
            .parent = if (parent == 0) null else parent,
            .kind = if (kind_i == 4) .category else .voice,
            .name = dupe(if (kind_i == 4) i18n.tr("Categoria oculta", "Hidden category") else i18n.tr("Canal oculto", "Hidden channel")),
            .position = @intCast(std.math.clamp(j.int(j.get(cv, "position")) orelse 0, 0, 65535)),
            .stage = kind_i == 13,
            .hidden = true,
        };
    }

    /// Mensagem que abriu uma thread traz a thread junto: é assim que o cartão
    /// tem o que mostrar mesmo arquivada, fora da lista das ativas.
    fn messageThread(g: *Gateway, m: Value) void {
        const tv = j.get(m, "thread") orelse return;
        if (g.channelValue(tv, j.id(j.get(m, "guild_id")) orelse 0) catch null) |ch| g.emit(.{ .channel_upsert = ch });
    }

    /// THREAD_LIST_SYNC: as ativas de alguns canais (ou de todos, sem `channel_ids`).
    fn onThreadListSync(g: *Gateway, d: Value) !void {
        const gid = j.id(j.get(d, "guild_id")) orelse return;
        var parents: ?[]Id = null;
        if (j.get(d, "channel_ids")) |ids| {
            var list: std.ArrayList(Id) = .empty;
            for (j.array(ids)) |v| if (j.id(v)) |x| try list.append(alloc, x);
            parents = try list.toOwnedSlice(alloc);
        }
        const threads = try g.threadList(j.array(j.get(d, "threads")), gid);
        g.emit(.{ .thread_list_sync = .{ .guild = gid, .parents = parents, .threads = threads, .joined = memberThreads(j.array(j.get(d, "members"))) } });
        // Dá para mostrar o último autor sem esperar ninguém abrir.
        for (j.array(j.get(d, "most_recent_messages"))) |m| g.upsertUsers(m);
    }

    fn threadList(g: *Gateway, list: []const Value, gid: Id) ![]types.Channel {
        var out: std.ArrayList(types.Channel) = .empty;
        for (list) |tv| if (try g.channelValue(tv, gid)) |ch| try out.append(alloc, ch);
        return out.toOwnedSlice(alloc);
    }

    /// Objetos "thread member" nossos: em quais threads estamos.
    fn memberThreads(list: []const Value) []Id {
        var out: std.ArrayList(Id) = .empty;
        for (list) |mv| if (j.id(j.get(mv, "id"))) |x| out.append(alloc, x) catch {};
        return out.toOwnedSlice(alloc) catch &.{};
    }

    /// Lista inteira de quem está numa thread (THREAD_MEMBER_LIST_UPDATE e o REST).
    fn emitThreadMembers(g: *Gateway, thread: Id, members: []const Value) void {
        var out: std.ArrayList(Id) = .empty;
        for (members) |mv| {
            const uid = g.threadMemberUser(mv) orelse continue;
            out.append(alloc, uid) catch {};
        }
        g.emit(.{ .thread_members = .{ .thread = thread, .replace = true, .added = out.toOwnedSlice(alloc) catch &.{} } });
    }

    /// Quem é um "thread member", guardando o nome e a presença se vieram.
    fn threadMemberUser(g: *Gateway, mv: Value) ?Id {
        const uid = j.id(j.get(mv, "user_id")) orelse return null;
        if (j.get(mv, "member")) |m| if (j.get(m, "user")) |u| g.upsert(u);
        if (j.get(mv, "presence")) |p| g.emit(.{ .presence_update = .{ .user = uid, .status = statusOf(p), .activity = presenceActivity(p), .activities = presenceActivities(p), .platforms = platformsOf(p) } });
        return uid;
    }

    fn onThreadMembersUpdate(g: *Gateway, d: Value) !void {
        const tid = j.id(j.get(d, "id")) orelse return;
        var added: std.ArrayList(Id) = .empty;
        for (j.array(j.get(d, "added_members"))) |mv| if (g.threadMemberUser(mv)) |uid| try added.append(alloc, uid);
        var removed: std.ArrayList(Id) = .empty;
        for (j.array(j.get(d, "removed_member_ids"))) |v| if (j.id(v)) |x| try removed.append(alloc, x);
        g.emit(.{ .thread_members = .{
            .thread = tid,
            .count = if (j.int(j.get(d, "member_count"))) |n| @intCast(std.math.clamp(n, 0, std.math.maxInt(u32))) else null,
            .added = try added.toOwnedSlice(alloc),
            .removed = try removed.toOwnedSlice(alloc),
        } });
    }

    /// Resposta com threads (busca do fórum, ativas, arquivadas): vira uma
    /// página. `parent` != 0 filtra (a lista do servidor traz todos os canais).
    fn emitThreadsPage(g: *Gateway, channel: Id, guild: Id, archived: bool, body: []const u8, parent: Id, private: bool) !void {
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const root = try std.json.parseFromSliceLeaky(Value, arena.allocator(), body, .{});
        var threads: std.ArrayList(types.Channel) = .empty;
        for (j.array(j.get(root, "threads"))) |tv| {
            if (parent != 0 and j.id(j.get(tv, "parent_id")) != parent) continue;
            if (try g.channelValue(tv, guild)) |ch| try threads.append(alloc, ch);
        }
        var previews: std.ArrayList(types.ThreadPreview) = .empty;
        for (j.array(j.get(root, "first_messages"))) |m| {
            g.upsertUsers(m);
            if (j.get(m, "author") == null) continue;
            const text = try j.simplifyContent(alloc, j.str(j.get(m, "content")) orelse "");
            try previews.append(alloc, .{ .thread = j.id(j.get(m, "channel_id")) orelse j.id(j.get(m, "id")) orelse 0, .author = user_json.authorId(m), .text = text });
        }
        const more = if (j.get(root, "has_more")) |v| v == .bool and v.bool else false;
        g.emit(.{ .threads_page = .{
            .channel = channel,
            .archived = archived,
            .private = private,
            .threads = try threads.toOwnedSlice(alloc),
            .previews = try previews.toOwnedSlice(alloc),
            .joined = memberThreads(j.array(j.get(root, "members"))),
            .more = more,
        } });
    }

    /// `read_state` e `user_guild_settings` (no READY ou no suplementar).
    fn emitReadStates(g: *Gateway, d: Value) void {
        const rs = j.get(d, "read_state") orelse return;
        const list = read_json.entries(alloc, rs) catch return;
        const quiet: []Id = if (j.get(d, "user_guild_settings")) |ugs| read_json.muted(alloc, ugs, nowMs()) catch &.{} else &.{};
        g.emit(.{ .read_states = .{ .entries = list, .muted = quiet } });
    }

    /// Exceções de permissão de um canal (o Store fica com a lista).
    fn overwritesOf(cv: Value) []const types.Overwrite {
        var ows: std.ArrayList(types.Overwrite) = .empty;
        for (j.array(j.get(cv, "permission_overwrites"))) |ov| {
            const oid = j.id(j.get(ov, "id")) orelse continue;
            ows.append(alloc, .{
                .id = oid,
                .member = (j.int(j.get(ov, "type")) orelse 0) == 1,
                .allow = permBits(j.get(ov, "allow")),
                .deny = permBits(j.get(ov, "deny")),
            }) catch {};
        }
        return ows.toOwnedSlice(alloc) catch &.{};
    }

    /// Permissões vêm como texto ("1024") nas versões novas da API.
    fn permBits(v: ?Value) u64 {
        const x = v orelse return 0;
        return switch (x) {
            .string => |s| std.fmt.parseInt(u64, s, 10) catch 0,
            .integer => |n| @bitCast(n),
            else => 0,
        };
    }

    fn onGuildCreate(g: *Gateway, d: Value) !void {
        const gid = j.id(j.get(d, "id")) orelse return;
        if (j.get(d, "unavailable")) |u| {
            if (u == .bool and u.bool) return;
        }
        const name = guildName(d);
        var channels: std.ArrayList(types.Channel) = .empty;
        errdefer {
            for (channels.items) |ch| {
                alloc.free(ch.name);
                alloc.free(ch.topic);
            }
            channels.deinit(alloc);
        }
        try appendChannels(&channels, gid, j.array(j.get(d, "channels")));
        for (j.array(j.get(d, "threads"))) |tv| if (try g.channelValue(tv, gid)) |ch| try channels.append(alloc, ch);
        var voice: std.ArrayList([2]Id) = .empty;
        errdefer voice.deinit(alloc);
        for (j.array(j.get(d, "voice_states"))) |vs| {
            const ch = j.id(j.get(vs, "channel_id")) orelse continue;
            const uid = j.id(j.get(vs, "user_id")) orelse continue;
            try voice.append(alloc, .{ ch, uid });
        }
        // Os cargos antes dos membros: a cor de cada um sai deles. (O nosso membro, num
        // servidor em que acabamos de entrar, vem na lista: os nossos cargos, limites e
        // o "pendente" saem por ali, no memberColor.)
        g.ingestRoles(gid, j.array(j.get(d, "roles")));
        g.ingestMembers(gid, d);
        g.ingestEmojis(gid, j.array(j.get(d, "emojis")));
        g.ingestStickers(gid, j.array(j.get(d, "stickers")));
        g.emit(.{ .guild_create = .{
            .guild = .{
                .id = gid,
                .name = dupe(name),
                .acronym = try j.acronym(alloc, name),
                .color = @intCast((gid >> 22) % 8),
                .icon = guildIcon(d),
                .banner = guildBanner(d),
                .can_banner = canBanner(d),
                .description = guildDescription(d),
                .onboarding = hasFeature(d, "GUILD_ONBOARDING"),
                .boas_vindas = hasFeature(d, "WELCOME_SCREEN_ENABLED"),
                .cores_cargo = hasFeature(d, "ENHANCED_ROLE_COLORS"),
                .owner = ownerOf(d),
                .joined_id = read_json.joinedId(d),
                .boost_tier = boostTier(d),
                .boosts = boostCount(d),
                .member_count = memberCount(d),
                .role_icons = hasFeature(d, "ROLE_ICONS"),
            },
            .channels = try channels.toOwnedSlice(alloc),
            .voice = try voice.toOwnedSlice(alloc),
        } });
        g.emitVoiceFlags(j.array(j.get(d, "voice_states")));
        voz_eventos_net.onGuild(g, gid, d);
        // Os `members` acima já marcaram quem veio com a pessoa; o resto das calls, no op 8.
        g.askVoiceMembers(gid, j.array(j.get(d, "voice_states")));
    }

    /// Mensagem da API -> nosso tipo (conteúdo alocado).
    pub fn message(g: *Gateway, m: Value) !?types.Message {
        const author = j.get(m, "author") orelse return null;
        const msg_id = j.id(j.get(m, "id")) orelse return null;
        const msg_type = j.int(j.get(m, "type")) orelse 0;
        // Primeira linha de uma thread aberta de uma mensagem: vem vazia, com a
        // mensagem original em `referenced_message`. Mostra a original.
        if (msg_type == 21) if (j.get(m, "referenced_message")) |ref| if (ref != .null) {
            g.upsertUsers(ref);
            var out = (try g.message(ref)) orelse return null;
            out.id = msg_id;
            out.channel = j.id(j.get(m, "channel_id")) orelse out.channel;
            out.thread = 0;
            return out;
        };
        const raw_text = j.str(j.get(m, "content")) orelse "";
        var content = try j.simplifyContent(alloc, raw_text);
        errdefer alloc.free(content);
        const raw: []const u8 = if (content.len != raw_text.len) try alloc.dupe(u8, raw_text) else "";
        errdefer alloc.free(raw);
        const atts = try attachmentsOf(m);
        errdefer types.freeAttachments(alloc, atts);
        // Figurinha que vira imagem está nos anexos (`attachmentsOf`); a de
        // Lottie (animação vetorial) a gente não desenha: fica o nome.
        for (j.array(j.get(m, "sticker_items"))) |s| {
            var sb: [128]u8 = undefined;
            if (media_url.stickerUrl(&sb, j.id(j.get(s, "id")) orelse 0, j.int(j.get(s, "format_type")) orelse 0) != null) continue;
            const more = try i18n.allocPrint(alloc, "{s} [figurinha: {s}]", "{s} [sticker: {s}]", .{ content, j.str(j.get(s, "name")) orelse "?" });
            alloc.free(content);
            content = more;
        }
        const embeds = try embedsOf(m);
        errdefer types.freeEmbeds(alloc, embeds);
        const roles = try mentionRolesOf(m);
        errdefer if (roles.len > 0) alloc.free(roles);
        // Mensagens de sistema vêm sem texto: monta o que o Discord mostra.
        const sys_msg = try systemText(m, author, g.me);
        if (sys_msg.text) |t| {
            alloc.free(content);
            content = t;
        }
        const nonce: u64 = if (j.get(m, "nonce")) |n| @bitCast(j.int(n) orelse 0) else 0;
        var reply: Id = 0;
        if (j.get(m, "message_reference")) |ref| {
            if (msg_type == 19) reply = j.id(j.get(ref, "message_id")) orelse 0;
        }
        // A original vem junto (`referenced_message`): a prévia da resposta não depende de ela
        // estar carregada, e nula quer dizer apagada.
        if (reply != 0) g.emitReplyRef(reply, m);
        // Quem abriu a thread: o cartão na própria mensagem, ou na linha de
        // sistema "fulano criou uma thread" (que aponta para ela).
        var thread: Id = if (j.get(m, "thread")) |tv| j.id(j.get(tv, "id")) orelse 0 else 0;
        if (msg_type == 18) if (j.get(m, "message_reference")) |ref| {
            thread = j.id(j.get(ref, "channel_id")) orelse thread;
        };
        return .{
            .id = msg_id,
            .channel = j.id(j.get(m, "channel_id")) orelse 0,
            .author = user_json.authorId(m),
            .timestamp = j.isoTime(j.str(j.get(m, "timestamp")) orelse ""),
            .content = content,
            .raw = raw,
            .nonce = nonce,
            .reply_to = reply,
            .edited = !j.isNull(j.get(m, "edited_timestamp")),
            .edited_at = mensagem_json.editadaEm(m) orelse 0,
            .attachments = atts,
            .embeds = embeds,
            .system = sys_msg.kind,
            .pinned = if (j.get(m, "pinned")) |p| p == .bool and p.bool else false,
            .mention_everyone = mentionEveryone(m),
            .mentions_me = g.mentionedMe(m),
            .mention_roles = roles,
            .thread = thread,
            .flags = @truncate(@as(u64, @bitCast(j.int(j.get(m, "flags")) orelse 0))),
            .app = j.id(j.get(m, "application_id")) orelse 0,
            .tts = if (j.get(m, "tts")) |t| t == .bool and t.bool else false,
            .uso = usoBlock(m),
        };
    }

    /// O bloco da linha "fulano usou /comando" (core/interaction.zig `usoOf`), só nas
    /// respostas a comandos. Sem memória, a mensagem fica sem a linha.
    fn usoBlock(m: Value) ?*const types.Interacao {
        const u = interaction.usoOf(m) orelse return null;
        const p = alloc.create(types.Interacao) catch return null;
        p.* = u;
        return p;
    }

    /// A mensagem respondida, do jeito que a prévia da resposta mostra (core/store.zig
    /// `reply_refs`): quem escreveu e o começo do texto (ou o que ela tem), ou que foi apagada.
    fn emitReplyRef(g: *Gateway, id: Id, m: Value) void {
        switch (mensagem_json.referenced(m)) {
            .desconhecida => {},
            .apagada => g.emit(.{ .reply_ref = .{ .id = id, .deleted = true } }),
            .veio => |rv| {
                g.upsertUsers(rv);
                const lb = mensagem_json.previa(rv);
                const raw = mensagem_json.corte(lb.text, 400);
                // O emoji personalizado vira `:nome:`, como na mensagem.
                const simple = j.simplifyContent(alloc, raw) catch return;
                defer alloc.free(simple);
                const text = alloc.dupe(u8, mensagem_json.corte(simple, 240)) catch return;
                g.emit(.{ .reply_ref = .{ .id = id, .author = user_json.authorId(rv), .kind = lb.kind, .text = text } });
            },
        }
    }

    /// Estamos no `mentions` da mensagem: menção direta ou a resposta que marca
    /// quem foi respondido (core/mencao.zig).
    fn mentionedMe(g: *const Gateway, m: Value) bool {
        for (j.array(j.get(m, "mentions"))) |u| if (j.id(j.get(u, "id")) == g.me) return true;
        return false;
    }

    fn mentionEveryone(m: Value) bool {
        return if (j.get(m, "mention_everyone")) |me| me == .bool and me.bool else false;
    }

    /// Os cargos do `mention_roles` (vazio, sem alocar, na maioria das mensagens).
    fn mentionRolesOf(m: Value) ![]const Id {
        const list = j.array(j.get(m, "mention_roles"));
        if (list.len == 0) return &.{};
        var out: std.ArrayList(Id) = .empty;
        errdefer out.deinit(alloc);
        for (list) |r| if (j.id(r)) |id| try out.append(alloc, id);
        if (out.items.len == 0) {
            out.deinit(alloc);
            return &.{};
        }
        return try out.toOwnedSlice(alloc);
    }

    /// Texto das mensagens de sistema (tipos do Discord), com os nomes em
    /// negrito: "**ana** adicionou **bruno** ao grupo."
    fn systemText(m: Value, author: Value, me: Id) !struct { kind: types.SystemKind = .none, text: ?[]u8 = null } {
        const kind = j.int(j.get(m, "type")) orelse 0;
        const who = userName(author);
        const mentions = j.array(j.get(m, "mentions"));
        const other = if (mentions.len > 0) userName(mentions[0]) else "?";
        const same = mentions.len > 0 and j.id(j.get(mentions[0], "id")) == j.id(j.get(author, "id"));
        const content = j.str(j.get(m, "content")) orelse "";
        return switch (kind) {
            1 => .{ .kind = .join, .text = try i18n.allocPrint(alloc, "**{s}** adicionou **{s}** ao grupo.", "**{s}** added **{s}** to the group.", .{ who, other }) },
            2 => if (same or mentions.len == 0)
                .{ .kind = .leave, .text = try i18n.allocPrint(alloc, "**{s}** saiu do grupo.", "**{s}** left the group.", .{who}) }
            else
                .{ .kind = .leave, .text = try i18n.allocPrint(alloc, "**{s}** removeu **{s}** do grupo.", "**{s}** removed **{s}** from the group.", .{ who, other }) },
            3 => .{ .kind = .call, .text = try callText(m, who, me) },
            4 => .{ .kind = .edit, .text = try i18n.allocPrint(alloc, "**{s}** mudou o nome do canal para **{s}**.", "**{s}** changed the channel name to **{s}**.", .{ who, content }) },
            5 => .{ .kind = .edit, .text = try i18n.allocPrint(alloc, "**{s}** mudou o ícone do grupo.", "**{s}** changed the group icon.", .{who}) },
            6 => .{ .kind = .pin, .text = try i18n.allocPrint(alloc, "**{s}** fixou uma mensagem neste canal.", "**{s}** pinned a message to this channel.", .{who}) },
            7 => .{ .kind = .join, .text = try i18n.allocPrint(alloc, "**{s}** entrou no servidor.", "**{s}** joined the server.", .{who}) },
            8 => .{ .kind = .boost, .text = try i18n.allocPrint(alloc, "**{s}** deu um impulso no servidor!", "**{s}** just boosted the server!", .{who}) },
            9, 10, 11 => .{ .kind = .boost, .text = try i18n.allocPrint(alloc, "**{s}** deu um impulso no servidor! Ele chegou ao **nível {d}**!", "**{s}** just boosted the server! It reached **Level {d}**!", .{ who, kind - 8 }) },
            12 => .{ .kind = .other, .text = try i18n.allocPrint(alloc, "**{s}** passou a seguir um canal de anúncios aqui.", "**{s}** followed an announcement channel here.", .{who}) },
            18 => .{ .kind = .other, .text = try i18n.allocPrint(alloc, "**{s}** criou um tópico: **{s}**", "**{s}** started a thread: **{s}**", .{ who, content }) },
            24 => .{ .kind = .other, .text = try autoModText(m, who) },
            // Palco: começou, acabou, alguém passou a falar, pediu a palavra, mudou o assunto.
            27 => .{ .kind = .other, .text = try i18n.allocPrint(alloc, "**{s}** começou **{s}**", "**{s}** started **{s}**", .{ who, content }) },
            28 => .{ .kind = .other, .text = try i18n.allocPrint(alloc, "**{s}** encerrou **{s}**", "**{s}** ended **{s}**", .{ who, content }) },
            29 => .{ .kind = .other, .text = try i18n.allocPrint(alloc, "**{s}** agora pode falar.", "**{s}** is now a speaker.", .{who}) },
            30 => .{ .kind = .other, .text = try i18n.allocPrint(alloc, "**{s}** pediu para falar.", "**{s}** requested to speak.", .{who}) },
            31 => .{ .kind = .edit, .text = try i18n.allocPrint(alloc, "**{s}** mudou o assunto do palco: **{s}**", "**{s}** changed the Stage topic: **{s}**", .{ who, content }) },
            // Segurança do servidor: o bloqueio de atividade (até quando: `content`) e os alertas.
            36 => blk: {
                const ate = j.isoTime(content);
                break :blk .{ .kind = .other, .text = if (ate > 0)
                    try i18n.allocPrint(alloc, "**{s}** ligou as ações de segurança até <t:{d}:f>.", "**{s}** enabled security actions until <t:{d}:f>.", .{ who, ate })
                else
                    try i18n.allocPrint(alloc, "**{s}** ligou as ações de segurança.", "**{s}** enabled security actions.", .{who}) };
            },
            37 => .{ .kind = .other, .text = try i18n.allocPrint(alloc, "**{s}** desligou as ações de segurança.", "**{s}** disabled security actions.", .{who}) },
            38 => .{ .kind = .other, .text = try i18n.allocPrint(alloc, "**{s}** avisou de uma invasão (raid) neste servidor.", "**{s}** reported a raid in this server.", .{who}) },
            39 => .{ .kind = .other, .text = try i18n.allocPrint(alloc, "**{s}** avisou que foi alarme falso neste servidor.", "**{s}** reported a false alarm in this server.", .{who}) },
            46 => .{ .kind = .other, .text = try pollResultText(m, who) },
            // Pedidos para entrar no servidor: o nome do servidor em `content`; quem pediu, se veio.
            52, 53, 54 => .{ .kind = if (kind == 52) .join else .other, .text = try joinRequestText(kind, mentions, content) },
            else => .{},
        };
    }

    /// "12 minutos", "1 hora e 5 minutos", "alguns segundos".
    fn durationText(buf: []u8, secs: i64) []const u8 {
        if (secs < 60) return i18n.tr("alguns segundos", "a few seconds");
        const min: u64 = @intCast(@divTrunc(secs, 60));
        if (min < 60) return i18n.plural(buf, min, "{d} minuto", "{d} minutos", "{d} minute", "{d} minutes", .{min});
        const h = min / 60;
        return i18n.plural(buf, h, "{d} hora", "{d} horas", "{d} hour", "{d} hours", .{h});
    }

    /// DM ou grupo: a chamada (perdida, encerrada com a duração, ou em andamento).
    fn callText(m: Value, who: []const u8, me: Id) ![]u8 {
        const ch = mensagem_json.chamada(m, me);
        var db: [64]u8 = undefined;
        if (!ch.participou) {
            if (ch.duracao_s) |s| return i18n.allocPrint(alloc, "Você perdeu uma chamada de **{s}** que durou {s}.", "You missed a call from **{s}** that lasted {s}.", .{ who, durationText(&db, s) });
            return i18n.allocPrint(alloc, "Você perdeu uma chamada de **{s}**.", "You missed a call from **{s}**.", .{who});
        }
        if (ch.duracao_s) |s| return i18n.allocPrint(alloc, "**{s}** começou uma chamada que durou {s}.", "**{s}** started a call that lasted {s}.", .{ who, durationText(&db, s) });
        return i18n.allocPrint(alloc, "**{s}** começou uma chamada.", "**{s}** started a call.", .{who});
    }

    /// O alerta do AutoMod: quem, onde, a regra, a palavra e o que foi escrito.
    fn autoModText(m: Value, who: []const u8) ![]u8 {
        const e = mensagem_json.cartao(m, "auto_moderation_message") orelse
            return i18n.allocPrint(alloc, "O AutoMod agiu numa mensagem de **{s}**.", "AutoMod acted on a message from **{s}**.", .{who});
        const al = mensagem_json.alertaAutoMod(e);
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(alloc);
        var cb: [32]u8 = undefined;
        const canal = if (al.canal != 0) std.fmt.bufPrint(&cb, "<#{d}>", .{al.canal}) catch "" else "";
        var lb: [512]u8 = undefined;
        try out.appendSlice(alloc, if (al.bloqueada)
            (if (canal.len > 0) i18n.fmt(&lb, "O AutoMod bloqueou uma mensagem de **{s}** em {s}", "AutoMod blocked a message from **{s}** in {s}", .{ who, canal }) else i18n.fmt(&lb, "O AutoMod bloqueou uma mensagem de **{s}**", "AutoMod blocked a message from **{s}**", .{who}))
        else
            (if (canal.len > 0) i18n.fmt(&lb, "O AutoMod sinalizou uma mensagem de **{s}** em {s}", "AutoMod flagged a message from **{s}** in {s}", .{ who, canal }) else i18n.fmt(&lb, "O AutoMod sinalizou uma mensagem de **{s}**", "AutoMod flagged a message from **{s}**", .{who})));
        if (al.regra.len > 0) try out.appendSlice(alloc, i18n.fmt(&lb, " · regra: **{s}**", " · rule: **{s}**", .{mensagem_json.corte(al.regra, 200)}));
        if (al.palavra.len > 0) try out.appendSlice(alloc, i18n.fmt(&lb, " · palavra: **{s}**", " · keyword: **{s}**", .{mensagem_json.corte(al.palavra, 200)}));
        if (al.conteudo.len > 0) {
            // O texto que disparou, citado (uma linha por linha dele).
            var it = std.mem.splitScalar(u8, mensagem_json.corte(al.conteudo, 600), '\n');
            while (it.next()) |line| {
                try out.appendSlice(alloc, "\n> ");
                try out.appendSlice(alloc, line);
            }
        }
        return out.toOwnedSlice(alloc);
    }

    /// O resultado de uma enquete: a vencedora com os votos, ou que não teve vencedora.
    fn pollResultText(m: Value, who: []const u8) ![]u8 {
        const e = mensagem_json.cartao(m, "poll_result") orelse
            return i18n.allocPrint(alloc, "A enquete de **{s}** terminou.", "**{s}**'s poll has ended.", .{who});
        const r = mensagem_json.resultadoEnquete(e);
        const q = mensagem_json.corte(r.pergunta, 300);
        if (r.vencedora.len == 0) return i18n.allocPrint(alloc, "A enquete **{s}** de **{s}** terminou sem vencedora ({d} votos).", "**{s}**'s poll **{s}** has ended with no winner ({d} votes).", .{ who, q, r.total });
        var ab: [400]u8 = undefined;
        const answer = if (r.emoji.len == 0)
            mensagem_json.corte(r.vencedora, 300)
        else if (r.emoji_custom)
            std.fmt.bufPrint(&ab, ":{s}: {s}", .{ mensagem_json.corte(r.emoji, 40), mensagem_json.corte(r.vencedora, 300) }) catch r.vencedora
        else
            std.fmt.bufPrint(&ab, "{s} {s}", .{ mensagem_json.corte(r.emoji, 40), mensagem_json.corte(r.vencedora, 300) }) catch r.vencedora;
        return i18n.allocPrint(alloc, "A enquete **{s}** de **{s}** terminou: venceu **{s}**, com {d} de {d} votos.", "**{s}**'s poll **{s}** has ended: **{s}** won with {d} of {d} votes.", .{ who, q, answer, r.votos, r.total });
    }

    /// Pedido para entrar no servidor aceito (52), recusado (53) ou retirado (54).
    fn joinRequestText(kind: i64, mentions: []const Value, guild_name: []const u8) ![]u8 {
        if (mentions.len > 0) {
            const u = userName(mentions[0]);
            return switch (kind) {
                52 => i18n.allocPrint(alloc, "O pedido de **{s}** para entrar em **{s}** foi aceito! Boas-vindas!", "**{s}**'s application to **{s}** was approved! Welcome!", .{ u, guild_name }),
                53 => i18n.allocPrint(alloc, "O pedido de **{s}** para entrar em **{s}** foi recusado.", "**{s}**'s application to **{s}** was rejected.", .{ u, guild_name }),
                else => i18n.allocPrint(alloc, "O pedido de **{s}** para entrar em **{s}** foi retirado.", "**{s}**'s application to **{s}** has been withdrawn.", .{ u, guild_name }),
            };
        }
        return switch (kind) {
            52 => i18n.allocPrint(alloc, "O pedido para entrar em **{s}** foi aceito! Boas-vindas!", "The application to **{s}** was approved! Welcome!", .{guild_name}),
            53 => i18n.allocPrint(alloc, "O pedido para entrar em **{s}** foi recusado.", "The application to **{s}** was rejected.", .{guild_name}),
            else => i18n.allocPrint(alloc, "O pedido para entrar em **{s}** foi retirado.", "The application to **{s}** has been withdrawn.", .{guild_name}),
        };
    }

    /// URL de mídia que veio do servidor: `file://` é só para o que a própria
    /// pessoa anexou, nunca para o que vem da rede.
    fn isHttp(u: []const u8) bool {
        return std.mem.startsWith(u8, u, "https://") or std.mem.startsWith(u8, u, "http://");
    }

    /// Anexos e imagens de links (embeds de imagem/GIF) de uma mensagem.
    /// Imagens usam o `proxy_url` (media.discordapp.net), que sabe reduzir.
    fn attachmentsOf(m: Value) ![]types.Attachment {
        var list: std.ArrayList(types.Attachment) = .empty;
        errdefer types.freeAttachments(alloc, list.toOwnedSlice(alloc) catch &.{});
        const voice_msg = media_flags.flagsValue(j.int(j.get(m, "flags"))) & media_flags.msg_voice != 0;
        // Nos componentes, os arquivos aparecem nos próprios blocos.
        if (!isComponentsV2(m)) for (j.array(j.get(m, "attachments"))) |a| {
            if (list.items.len >= 10) break;
            const w = j.int(j.get(a, "width")) orelse 0;
            const h = j.int(j.get(a, "height")) orelse 0;
            const name = j.str(j.get(a, "filename")) orelse i18n.tr("arquivo", "file");
            const ctype = j.str(j.get(a, "content_type")) orelse "";
            const gif = std.mem.eql(u8, ctype, "image/gif") or std.ascii.endsWithIgnoreCase(name, ".gif");
            const video = std.mem.startsWith(u8, ctype, "video/");
            const image = w > 0 and h > 0;
            const cdn = j.str(j.get(a, "url")) orelse continue;
            // Imagem pelo proxy (que reduz); GIF do arquivo original (o proxy
            // pode devolver parado); vídeo: um quadro pelo proxy, e o link.
            const url = if (image and !gif) j.str(j.get(a, "proxy_url")) orelse cdn else cdn;
            if (!isHttp(url)) continue;
            const aflags = media_flags.flagsValue(j.int(j.get(a, "flags")));
            // Mensagem de voz: o Ogg Opus com a duração e a forma de onda.
            const voice = voice_msg and std.mem.startsWith(u8, ctype, "audio/");
            // Outro áudio (música, gravação): o player de ui/audio_card.zig.
            const audio = !voice and !image and audio_formato.tipoDeAudio(ctype);
            var att: types.Attachment = .{
                .url = try alloc.dupe(u8, url),
                .filename = undefined,
                .id = j.id(j.get(a, "id")) orelse 0,
                .width = @intCast(std.math.clamp(w, 0, 65535)),
                .height = @intCast(std.math.clamp(h, 0, 65535)),
                .size = @intCast(std.math.clamp(j.int(j.get(a, "size")) orelse 0, 0, std.math.maxInt(u32))),
                .animated = gif,
                .video = video and image,
                .link = "",
                .spoiler = media_flags.spoilerAttachment(name, aflags),
                .sensitive = media_flags.sensitive(aflags),
                .voice = voice,
                .audio = audio,
            };
            errdefer alloc.free(att.url);
            att.filename = try alloc.dupe(u8, name);
            errdefer alloc.free(att.filename);
            // O vídeo toca daqui (ui/video.zig): só do CDN do Discord.
            if (video and image and media_url.discordHost(cdn)) att.link = try alloc.dupe(u8, cdn);
            errdefer if (att.link.len > 0) alloc.free(att.link);
            if (voice) {
                att.voice_ms = media_flags.secondsToMs(floatOf(j.get(a, "duration_secs")));
                _ = media_flags.waveBars(j.str(j.get(a, "waveform")) orelse "", &att.wave);
            }
            try list.append(alloc, att);
        };
        for (j.array(j.get(m, "sticker_items"))) |s| {
            if (list.items.len >= 10) break;
            var sb: [128]u8 = undefined;
            const url = media_url.stickerUrl(&sb, j.id(j.get(s, "id")) orelse continue, j.int(j.get(s, "format_type")) orelse 0) orelse continue;
            try list.append(alloc, .{
                .url = try alloc.dupe(u8, url),
                .filename = try alloc.dupe(u8, j.str(j.get(s, "name")) orelse i18n.tr("figurinha", "sticker")),
                .width = 160,
                .height = 160,
            });
        }
        try embedAttachments(m, &list);
        return list.toOwnedSlice(alloc);
    }

    /// Embeds que são só uma imagem, um GIF (link direto, Tenor…) ou um arquivo de
    /// vídeo aparecem como anexo; os outros viram cartão (`embedsOf`).
    fn embedAttachments(m: Value, list: *std.ArrayList(types.Attachment)) !void {
        for (j.array(j.get(m, "embeds"))) |e| {
            if (list.items.len >= 10) break;
            // Link direto para um vídeo: como um vídeo anexado (um quadro pelo proxy, toca
            // aqui, o menu de mídia, e o link vencido ou sem assinatura se renova).
            var vb: [2048]u8 = undefined;
            if (mensagem_json.videoDireto(&vb, e)) |v| {
                const att = try linkVideo(m, e, v);
                list.append(alloc, att) catch |err| {
                    types.freeAttachment(alloc, att);
                    return err;
                };
                continue;
            }
            const kind = j.str(j.get(e, "type")) orelse "";
            if (!std.mem.eql(u8, kind, "image") and !std.mem.eql(u8, kind, "gifv")) continue;
            const iv = j.get(e, "image") orelse j.get(e, "thumbnail") orelse continue;
            const url = j.str(j.get(iv, "proxy_url")) orelse continue;
            if (!isHttp(url)) continue;
            const w = j.int(j.get(iv, "width")) orelse 0;
            const h = j.int(j.get(iv, "height")) orelse 0;
            if (w <= 0 or h <= 0) continue;
            // GIF do Tenor/Giphy: o Discord manda MP4; o GIF vem do site deles,
            // com a miniatura do proxy de reserva.
            var gb: [512]u8 = undefined;
            var gif: ?[]const u8 = if (std.mem.eql(u8, kind, "gifv")) if (j.get(e, "video")) |v| media_url.gifFromVideo(&gb, j.str(j.get(v, "url")) orelse "") else null else null;
            // Tenor antigo (media.tenor.co, só MP4): vai pela página do GIF.
            var pb: [600]u8 = undefined;
            if (gif == null and std.mem.eql(u8, kind, "gifv")) if (j.str(j.get(e, "url"))) |page| {
                if (std.mem.startsWith(u8, page, "https://tenor.com/")) gif = std.fmt.bufPrint(&pb, "{s}{s}", .{ media_url.tenor_page, page }) catch null;
            };
            try list.append(alloc, .{
                .url = try alloc.dupe(u8, gif orelse url),
                .filename = try alloc.dupe(u8, j.str(j.get(e, "title")) orelse i18n.tr("imagem", "image")),
                .width = @intCast(@min(w, 65535)),
                .height = @intCast(@min(h, 65535)),
                .animated = std.mem.eql(u8, kind, "gifv"),
                .still = if (gif != null) try alloc.dupe(u8, url) else "",
                .embed = true,
                .spoiler = media_flags.urlInSpoiler(j.str(j.get(m, "content")) orelse "", j.str(j.get(e, "url")) orelse ""),
                .sensitive = media_flags.sensitive(media_flags.flagsValue(j.int(j.get(e, "flags")))),
                // O link da mensagem (a página do GIF do Tenor/Giphy, o endereço da imagem) é a
                // chave dela nos favoritos (`link` só vale como vídeo quando `video`).
                .link = if (j.str(j.get(e, "url"))) |page| (if (isHttp(page)) try alloc.dupe(u8, page) else "") else "",
            });
        }
    }

    /// O anexo de um link direto para um vídeo (mensagem_json.videoDireto): `url` é o
    /// quadro pelo proxy e `link` o arquivo, como num vídeo anexado (`attachmentsOf`).
    fn linkVideo(m: Value, e: Value, v: mensagem_json.VideoDireto) !types.Attachment {
        const url = try alloc.dupe(u8, v.quadro);
        errdefer alloc.free(url);
        const filename = try alloc.dupe(u8, if (v.nome.len > 0) v.nome else i18n.tr("vídeo", "video"));
        errdefer alloc.free(filename);
        return .{
            .url = url,
            .filename = filename,
            .width = v.w,
            .height = v.h,
            .video = true,
            .link = try alloc.dupe(u8, v.link),
            .embed = true,
            .spoiler = media_flags.urlInSpoiler(j.str(j.get(m, "content")) orelse "", j.str(j.get(e, "url")) orelse v.link),
            .sensitive = media_flags.sensitive(media_flags.flagsValue(j.int(j.get(e, "flags")))),
        };
    }

    /// Número com fração do JSON (inteiro também vale); 0 = não veio.
    fn floatOf(v: ?Value) f64 {
        return switch (v orelse return 0) {
            .float => |f| f,
            .integer => |i| @floatFromInt(i),
            .number_string, .string => |t| std.fmt.parseFloat(f64, t) catch 0,
            else => 0,
        };
    }

    fn isComponentsV2(m: Value) bool {
        return (j.int(j.get(m, "flags")) orelse 0) & (1 << 15) != 0;
    }

    /// Um item de mídia de um componente. Imagem pelo proxy (que reduz); GIF do
    /// arquivo original (o proxy pode devolver parado); vídeo: um quadro pelo
    /// via_proxy, e o arquivo no clique.
    fn mediaItem(media: Value, label: []const u8, spoiler: bool) !?types.EmbedMedia {
        const cdn = j.str(j.get(media, "url")) orelse "";
        const via_proxy = j.str(j.get(media, "proxy_url")) orelse cdn;
        const ctype = j.str(j.get(media, "content_type")) orelse "";
        const video = std.mem.startsWith(u8, ctype, "video/");
        const shown = if (std.mem.eql(u8, ctype, "image/gif") and isHttp(cdn)) cdn else via_proxy;
        if (!isHttp(shown)) return null;
        return .{
            .url = try alloc.dupe(u8, shown),
            .link = try dupeOpt(if (isHttp(cdn)) cdn else ""),
            .label = try dupeOpt(label),
            .w = @intCast(std.math.clamp(j.int(j.get(media, "width")) orelse 0, 0, 65535)),
            .h = @intCast(std.math.clamp(j.int(j.get(media, "height")) orelse 0, 0, 65535)),
            .size = @intCast(std.math.clamp(j.int(j.get(media, "size")) orelse 0, 0, std.math.maxInt(u32))),
            .video = video,
            .spoiler = spoiler,
        };
    }

    fn isTrue(v: ?Value) bool {
        return if (v) |x| x == .bool and x.bool else false;
    }

    /// Botão de link (abre o endereço) ou de interação (manda o `custom_id`
    /// ao bot, ui/interact.zig). O de compra (estilo 6) fica de fora.
    fn linkButton(btn: Value, out: *std.ArrayList(types.EmbedMedia)) !void {
        var lb: [128]u8 = undefined;
        const label = interaction.buttonLabel(&lb, btn);
        const style = j.int(j.get(btn, "style")) orelse 0;
        if (style >= 1 and style <= 4) {
            const cid = j.str(j.get(btn, "custom_id")) orelse return;
            if (cid.len == 0 or cid.len > 100) return;
            const owned = try alloc.dupe(u8, cid);
            errdefer alloc.free(owned);
            try out.append(alloc, .{ .custom_id = owned, .label = try dupeOpt(label), .style = @intCast(style), .disabled = isTrue(j.get(btn, "disabled")) });
            return;
        }
        const url = j.str(j.get(btn, "url")) orelse return;
        if (!isHttp(url)) return;
        try out.append(alloc, .{ .link = try alloc.dupe(u8, url), .label = try dupeOpt(if (label.len > 0) label else url) });
    }

    /// Menu de seleção de uma fileira: vira um bloco só dele.
    fn selectBlock(out: *std.ArrayList(types.EmbedBlock), v: Value) !void {
        const sel = (try interaction.parseOwnedSelect(alloc, v)) orelse return;
        errdefer interaction.freeOwnedSelect(sel);
        try out.append(alloc, .{ .kind = .select, .select = sel });
    }

    /// Um componente vira um bloco (a seção com botão vira dois).
    fn appendBlock(out: *std.ArrayList(types.EmbedBlock), cv: Value) !void {
        var media: std.ArrayList(types.EmbedMedia) = .empty;
        defer media.deinit(alloc);
        switch (j.int(j.get(cv, "type")) orelse 0) {
            // Texto.
            10 => if (j.str(j.get(cv, "content"))) |t| {
                try out.append(alloc, .{ .text = try dupeOpt(t) });
            },
            // Seção: textos, com miniatura ou botão ao lado.
            9 => {
                var text: std.ArrayList(u8) = .empty;
                defer text.deinit(alloc);
                for (j.array(j.get(cv, "components"))) |tv| {
                    const t = j.str(j.get(tv, "content")) orelse continue;
                    if (text.items.len > 0) try text.append(alloc, '\n');
                    try text.appendSlice(alloc, t);
                }
                var buttons: std.ArrayList(types.EmbedMedia) = .empty;
                defer buttons.deinit(alloc);
                if (j.get(cv, "accessory")) |acc| {
                    if (j.get(acc, "media")) |mv| {
                        if (try mediaItem(mv, j.str(j.get(acc, "description")) orelse "", isTrue(j.get(acc, "spoiler")))) |it| try media.append(alloc, it);
                    } else try linkButton(acc, &buttons);
                }
                try out.append(alloc, .{ .text = try dupeOpt(text.items), .media = try media.toOwnedSlice(alloc) });
                if (buttons.items.len > 0) try out.append(alloc, .{ .kind = .buttons, .media = try buttons.toOwnedSlice(alloc) });
            },
            // Galeria.
            12 => {
                for (j.array(j.get(cv, "items"))) |iv| {
                    if (media.items.len >= 10) break;
                    const mv = j.get(iv, "media") orelse continue;
                    if (try mediaItem(mv, j.str(j.get(iv, "description")) orelse "", isTrue(j.get(iv, "spoiler")))) |it| try media.append(alloc, it);
                }
                if (media.items.len > 0) try out.append(alloc, .{ .kind = .gallery, .media = try media.toOwnedSlice(alloc) });
            },
            // Arquivo.
            13 => if (j.get(cv, "file")) |fv| {
                var it = (try mediaItem(fv, j.str(j.get(cv, "name")) orelse j.str(j.get(fv, "filename")) orelse i18n.tr("arquivo", "file"), isTrue(j.get(cv, "spoiler")))) orelse return;
                if (it.size == 0) it.size = @intCast(std.math.clamp(j.int(j.get(cv, "size")) orelse 0, 0, std.math.maxInt(u32)));
                try media.append(alloc, it);
                try out.append(alloc, .{ .kind = .file, .media = try media.toOwnedSlice(alloc) });
            },
            // Separador.
            14 => try out.append(alloc, .{ .kind = .separator, .divider = if (j.get(cv, "divider")) |dv| dv == .bool and dv.bool else true, .large = (j.int(j.get(cv, "spacing")) orelse 1) == 2 }),
            // Fileira de botões (ou um menu de seleção).
            1 => {
                for (j.array(j.get(cv, "components"))) |btn| {
                    const k = j.int(j.get(btn, "type")) orelse 0;
                    if (k == 2) try linkButton(btn, &media) else if (k >= 0 and k <= 255 and interaction.isSelect(@intCast(k))) try selectBlock(out, btn);
                }
                if (media.items.len > 0) try out.append(alloc, .{ .kind = .buttons, .media = try media.toOwnedSlice(alloc) });
            },
            else => {},
        }
    }

    /// Components V2: `content` e `embeds` vêm vazios e a mensagem é uma árvore
    /// de componentes. Cada contêiner vira um cartão; o que vem solto, um
    /// cartão sem fundo. Bots do jeito antigo só têm a fileira de botões.
    fn componentCards(m: Value, list: *std.ArrayList(types.Embed)) !void {
        var loose: std.ArrayList(types.EmbedBlock) = .empty;
        errdefer types.freeBlocks(alloc, loose.toOwnedSlice(alloc) catch &.{});
        for (j.array(j.get(m, "components"))) |cv| {
            if (list.items.len >= 12) break;
            if ((j.int(j.get(cv, "type")) orelse 0) != 17) {
                try appendBlock(&loose, cv);
                continue;
            }
            if (loose.items.len > 0) try list.append(alloc, .{ .bare = true, .blocks = try loose.toOwnedSlice(alloc) });
            var blocks: std.ArrayList(types.EmbedBlock) = .empty;
            errdefer types.freeBlocks(alloc, blocks.toOwnedSlice(alloc) catch &.{});
            for (j.array(j.get(cv, "components"))) |inner| try appendBlock(&blocks, inner);
            var card: types.Embed = .{ .spoiler = isTrue(j.get(cv, "spoiler")) };
            if (j.int(j.get(cv, "accent_color"))) |col| {
                card.color = @intCast(std.math.clamp(col, 0, 0xffffff));
                card.has_color = true;
            }
            card.blocks = try blocks.toOwnedSlice(alloc);
            try list.append(alloc, card);
        }
        if (loose.items.len > 0) try list.append(alloc, .{ .bare = true, .blocks = try loose.toOwnedSlice(alloc) });
    }

    /// Mensagem encaminhada: a original vem em `message_snapshots`, com o
    /// `content` da nossa vazio. Vira um cartão marcado.
    fn forwardCards(m: Value, list: *std.ArrayList(types.Embed)) error{OutOfMemory}!void {
        const snaps = j.array(j.get(m, "message_snapshots"));
        if (snaps.len == 0) return;
        const sm = j.get(snaps[0], "message") orelse return;
        var images: std.ArrayList(types.EmbedMedia) = .empty;
        defer images.deinit(alloc);
        var blocks: std.ArrayList(types.EmbedBlock) = .empty;
        errdefer types.freeBlocks(alloc, blocks.toOwnedSlice(alloc) catch &.{});
        for (j.array(j.get(sm, "attachments"))) |a| {
            const name = j.str(j.get(a, "filename")) orelse i18n.tr("arquivo", "file");
            const af = media_flags.flagsValue(j.int(j.get(a, "flags")));
            const it = (try mediaItem(a, name, media_flags.spoilerAttachment(name, af) or media_flags.sensitive(af))) orelse continue;
            if (it.w > 0 and it.h > 0) {
                if (images.items.len < 10) try images.append(alloc, it);
                continue;
            }
            const one = try alloc.alloc(types.EmbedMedia, 1);
            one[0] = it;
            try blocks.append(alloc, .{ .kind = .file, .media = one });
        }
        // Um link direto para um vídeo na original (que lá viraria anexo): na grade, junto
        // com os vídeos anexados, em vez de sumir com o cartão que ele não é.
        for (j.array(j.get(sm, "embeds"))) |e| {
            if (images.items.len >= 10) break;
            var vb: [2048]u8 = undefined;
            const v = mensagem_json.videoDireto(&vb, e) orelse continue;
            const url = try alloc.dupe(u8, v.quadro);
            errdefer alloc.free(url);
            const link = try alloc.dupe(u8, v.link);
            errdefer alloc.free(link);
            const label = try dupeOpt(v.nome);
            errdefer if (label.len > 0) alloc.free(label);
            const hidden = media_flags.urlInSpoiler(j.str(j.get(sm, "content")) orelse "", j.str(j.get(e, "url")) orelse v.link) or
                media_flags.sensitive(media_flags.flagsValue(j.int(j.get(e, "flags"))));
            try images.append(alloc, .{ .url = url, .link = link, .label = label, .w = v.w, .h = v.h, .video = true, .spoiler = hidden });
        }
        if (images.items.len > 0) try blocks.append(alloc, .{ .kind = .gallery, .media = try images.toOwnedSlice(alloc) });
        try list.append(alloc, .{
            .provider = try alloc.dupe(u8, i18n.tr("Encaminhada", "Forwarded")),
            .description = try dupeOpt(j.str(j.get(sm, "content")) orelse ""),
            .blocks = try blocks.toOwnedSlice(alloc),
        });
        const inner = try embedsOf(sm);
        defer if (inner.len > 0) alloc.free(inner);
        for (inner) |e| try list.append(alloc, e);
    }

    /// Enquete: o cartão parado (a pergunta, as opções e os votos). Votar é
    /// no cartão da conversa, que usa a enquete que vem à parte (`emitPoll`).
    fn pollCard(m: Value, list: *std.ArrayList(types.Embed)) !void {
        const pv = j.get(m, "poll") orelse return;
        if (pv != .object) return;
        const p = envio_json.parsePoll(pv) catch return error.OutOfMemory;
        defer @import("../core/polls.zig").destroy(p);
        const e = try envio_json.pollEmbed(p);
        list.append(alloc, e) catch |err| {
            types.freeEmbed(alloc, e);
            return err;
        };
    }

    /// A enquete da mensagem, para o Store (o cartão de votar). Só a da própria
    /// mensagem: a de uma encaminhada não é dela para votar.
    fn emitPoll(g: *Gateway, m: Value) void {
        const pv = j.get(m, "poll") orelse return;
        if (pv != .object) return;
        const id = j.id(j.get(m, "id")) orelse return;
        const ch = j.id(j.get(m, "channel_id")) orelse return;
        const p = envio_json.parsePoll(pv) catch return;
        g.emit(.{ .poll = .{ .channel = ch, .id = id, .poll = p } });
    }

    /// Cartões (embeds de bots, prévias de links, componentes, encaminhadas, enquetes).
    fn embedsOf(m: Value) error{OutOfMemory}![]types.Embed {
        var list: std.ArrayList(types.Embed) = .empty;
        errdefer types.freeEmbeds(alloc, list.toOwnedSlice(alloc) catch &.{});
        try forwardCards(m, &list);
        try pollCard(m, &list);
        for (j.array(j.get(m, "embeds"))) |e| {
            if (list.items.len >= 6) break;
            const kind = j.str(j.get(e, "type")) orelse "rich";
            if (std.mem.eql(u8, kind, "image") or std.mem.eql(u8, kind, "gifv")) continue;
            // O link direto para um vídeo virou anexo (`embedAttachments`): sem o cartão
            // repetindo o mesmo vídeo.
            var vb: [2048]u8 = undefined;
            if (mensagem_json.videoDireto(&vb, e) != null) continue;
            // O resultado da enquete e o alerta do AutoMod viram o texto da mensagem de sistema
            // (`systemText`): os campos crus deles não são para ler.
            if (std.mem.eql(u8, kind, "poll_result") or std.mem.eql(u8, kind, "auto_moderation_message")) continue;
            var out: types.Embed = .{};
            if (j.int(j.get(e, "color"))) |col| {
                out.color = @intCast(std.math.clamp(col, 0, 0xffffff));
                out.has_color = true;
            }
            const sub = struct {
                fn f(v: Value, obj: []const u8, key: []const u8) []const u8 {
                    return if (j.get(v, obj)) |o| j.str(j.get(o, key)) orelse "" else "";
                }
            }.f;
            out.provider = try dupeOpt(sub(e, "provider", "name"));
            out.author = try dupeOpt(sub(e, "author", "name"));
            out.author_icon = try dupeOpt(mensagem_json.icone(j.get(e, "author")));
            out.author_url = try dupeOpt(mensagem_json.linkAutor(e));
            out.title = try dupeOpt(j.str(j.get(e, "title")) orelse "");
            out.url = try dupeOpt(j.str(j.get(e, "url")) orelse "");
            // Link escondido num ||spoiler||: a prévia fica coberta também.
            out.spoiler = media_flags.urlInSpoiler(j.str(j.get(m, "content")) orelse "", out.url);
            out.sensitive = media_flags.sensitive(media_flags.flagsValue(j.int(j.get(e, "flags"))));
            out.description = try dupeOpt(j.str(j.get(e, "description")) orelse "");
            out.footer = try dupeOpt(sub(e, "footer", "text"));
            out.footer_icon = try dupeOpt(mensagem_json.icone(j.get(e, "footer")));
            out.timestamp = mensagem_json.horario(e);
            // Os campos, com o `inline` (lado a lado, até 3 por linha: ui/embeds.zig).
            out.fields = try mensagem_json.campos(alloc, e);
            // Vídeo (YouTube…): a miniatura grande vira a imagem, com play.
            out.video = j.get(e, "video") != null;
            // Só o arquivo pelo proxy do Discord toca aqui (o do YouTube é uma página).
            if (j.get(e, "video")) |vv| if (j.str(j.get(vv, "proxy_url"))) |pu| {
                if (media_url.discordHost(pu)) out.video_url = try alloc.dupe(u8, pu);
            };
            const big = j.get(e, "image") orelse if (out.video) j.get(e, "thumbnail") else null;
            if (big) |iv| if (j.str(j.get(iv, "proxy_url"))) |u| if (isHttp(u)) {
                out.image = try alloc.dupe(u8, u);
                out.image_w = @intCast(std.math.clamp(j.int(j.get(iv, "width")) orelse 400, 1, 65535));
                out.image_h = @intCast(std.math.clamp(j.int(j.get(iv, "height")) orelse 225, 1, 65535));
            };
            if (!out.video) if (j.get(e, "thumbnail")) |tv| {
                const u = j.str(j.get(tv, "proxy_url")) orelse "";
                out.thumb = try dupeOpt(if (isHttp(u)) u else "");
            };
            const empty = out.title.len == 0 and out.description.len == 0 and out.author.len == 0 and out.fields.len == 0 and out.image.len == 0 and out.thumb.len == 0;
            if (empty) {
                types.freeEmbed(alloc, out);
                continue;
            }
            try list.append(alloc, out);
        }
        try componentCards(m, &list);
        return list.toOwnedSlice(alloc);
    }

    /// Eventos das nossas interações (topics/gateway-events): o Discord aceitou,
    /// o bot respondeu, falhou, abriu um modal ou mandou sugestões.
    fn onInteraction(g: *Gateway, t: []const u8, d: Value) !void {
        const nonce = j.id(j.get(d, "nonce")) orelse 0;
        const id = j.id(j.get(d, "id")) orelse 0;
        const e: interaction.Event = if (std.mem.eql(u8, t, "INTERACTION_CREATE"))
            .{ .created = .{ .nonce = nonce, .id = id } }
        else if (std.mem.eql(u8, t, "INTERACTION_SUCCESS"))
            .{ .succeeded = .{ .nonce = nonce, .id = id } }
        else if (std.mem.eql(u8, t, "INTERACTION_FAILURE"))
            .{ .failed = .{ .nonce = nonce, .reason = @intCast(std.math.clamp(j.int(j.get(d, "reason_code")) orelse 0, 0, 255)) } }
        else if (std.mem.eql(u8, t, "INTERACTION_MODAL_CREATE"))
            .{ .modal = (try interaction.parseModal(alloc, d)) orelse return }
        else if (std.mem.eql(u8, t, "APPLICATION_COMMAND_AUTOCOMPLETE_RESPONSE"))
            .{ .autocomplete = try interaction.parseChoices(alloc, d) }
        else
            // INTERACTION_IFRAME_MODAL_CREATE (atividade embutida): não abrimos.
            return;
        g.emit(.{ .interaction = e });
    }

    /// POST /interactions (multipart quando há anexo) e o índice de comandos.
    fn interact(g: *Gateway, cmd: interaction.Cmd) void {
        var path_buf: [96]u8 = undefined;
        switch (cmd) {
            .send => |s| {
                const failed: ev.Event = .{ .interaction = .{ .failed = .{ .nonce = s.nonce } } };
                // Esperou demais na fila (reconexão, rate limit, upload em andamento): a
                // interface já mostrou "falhou" e o botão pode ter sido clicado de novo.
                if (interaction.expired(s, nowMs())) return g.emit(failed);
                const body = interaction.payload(alloc, s, g.session_id[0..g.session_len]) catch return g.emit(failed);
                defer alloc.free(body);
                var mime: ?*c.curl_mime = null;
                defer if (mime) |mp| c.curl_mime_free(mp);
                if (s.files.len > 0) {
                    mime = c.curl_mime_init(g.rest);
                    const mp = mime orelse return g.emit(failed);
                    const pj = c.curl_mime_addpart(mp);
                    _ = c.curl_mime_name(pj, "payload_json");
                    _ = c.curl_mime_data(pj, body.ptr, body.len);
                    _ = c.curl_mime_type(pj, "application/json");
                    for (s.files, 0..) |f, i| {
                        var nbuf: [32]u8 = undefined;
                        const field = std.fmt.bufPrintSentinel(&nbuf, "files[{d}]", .{i}, 0) catch return g.emit(failed);
                        const fp = c.curl_mime_addpart(mp);
                        _ = c.curl_mime_name(fp, field.ptr);
                        _ = c.curl_mime_filedata(fp, f.ptr);
                    }
                }
                g.deadline_ms = interaction.deadline(s);
                var resp = g.requestEx("POST", "/interactions", if (mime == null) body else null, mime) orelse return g.emit(failed);
                defer resp.body.deinit(alloc);
                if (resp.status >= 300) {
                    g.emit(failed);
                    g.noticeHttp(i18n.tr("a interação falhou", "the interaction failed"), &resp);
                }
            },
            .fetch_commands => |sc| {
                const key = sc.key();
                const failed: ev.Event = .{ .interaction = .{ .commands = .{ .key = key, .index = null } } };
                const path = (if (sc.user)
                    std.fmt.bufPrint(&path_buf, "/users/@me/application-command-index", .{})
                else if (sc.guild != 0)
                    std.fmt.bufPrint(&path_buf, "/guilds/{d}/application-command-index", .{sc.guild})
                else
                    std.fmt.bufPrint(&path_buf, "/channels/{d}/application-command-index", .{sc.channel})) catch return g.emit(failed);
                var resp = g.request("GET", path, null) orelse return g.emit(failed);
                defer resp.body.deinit(alloc);
                if (resp.status != 200) return g.emit(failed);
                var arena = std.heap.ArenaAllocator.init(alloc);
                defer arena.deinit();
                const root = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return g.emit(failed);
                const ix = interaction.parseIndex(alloc, root) catch return g.emit(failed);
                g.emit(.{ .interaction = .{ .commands = .{ .key = key, .index = ix } } });
            },
        }
    }

    /// GET /users/{id}/profile: banner, bio, desde quando está no servidor,
    /// servidores e amigos em comum, contas ligadas e insígnias.
    fn onProfile(g: *Gateway, uid: Id, guild: Id, body: []const u8) void {
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), body, .{}) catch return;
        const u = j.get(v, "user") orelse return;
        g.upsert(u);
        for (j.array(j.get(v, "mutual_friends"))) |f| g.upsert(f);
        // A bio e os pronomes globais e os do servidor, sempre à parte (face_json).
        const tx = face_json.profileTexts(v);
        const now_s = @divTrunc(nowMs(), 1000);
        const up = j.get(v, "user_profile");
        const gp = j.get(v, "guild_member_profile");
        var pf: types.Profile = .{
            .banner = dupeOpt(j.str(j.get(u, "banner")) orelse "") catch "",
            .accent = @intCast(std.math.clamp(j.int(j.get(u, "accent_color")) orelse 0, 0, 0xffffff)),
            .bio = dupeOpt(tx.bio) catch "",
            .pronouns = dupeOpt(tx.pronouns) catch "",
            .username = dupeOpt(j.str(j.get(u, "username")) orelse "") catch "",
            .guild = guild,
            // O tema e o efeito (net/enfeites_json.zig), o global e o do servidor.
            .tema = enfeites_json.temaDe(up),
            .efeito = enfeites_json.efeitoDe(up, now_s),
            .guild_tema = if (guild != 0) enfeites_json.temaDe(gp) else null,
            .guild_efeito = if (guild != 0) enfeites_json.efeitoDe(gp, now_s) else 0,
        };
        if (j.get(v, "guild_member")) |gm| {
            pf.joined_ms = j.isoTime(j.str(j.get(gm, "joined_at")) orelse "") * 1000;
            pf.boost_ms = j.isoTime(j.str(j.get(gm, "premium_since")) orelse "") * 1000;
            g.memberFace(guild, uid, gm);
        }
        // O perfil do servidor fica à parte dos globais (o cartão mostra o de lá; as
        // Configurações, os globais).
        if (guild != 0) {
            const sp = tx.server;
            var bb: [128]u8 = undefined;
            pf.guild_bio = dupeOpt(sp.bio) catch "";
            pf.guild_pronouns = dupeOpt(sp.pronouns) catch "";
            pf.guild_banner = dupeOpt(user_json.guildPath(&bb, guild, uid, "banners", sp.banner) orelse "") catch "";
        }
        var mg: std.ArrayList(Id) = .empty;
        for (j.array(j.get(v, "mutual_guilds"))) |m| if (j.id(j.get(m, "id"))) |id| mg.append(alloc, id) catch {};
        pf.mutual_guilds = mg.toOwnedSlice(alloc) catch &.{};
        var mf: std.ArrayList(Id) = .empty;
        for (j.array(j.get(v, "mutual_friends"))) |f| if (j.id(j.get(f, "id"))) |id| mf.append(alloc, id) catch {};
        pf.mutual_friends = mf.toOwnedSlice(alloc) catch &.{};
        pf.mutual_friends_count = @intCast(std.math.clamp(j.int(j.get(v, "mutual_friends_count")) orelse @as(i64, @intCast(pf.mutual_friends.len)), 0, 1 << 30));
        var cns: std.ArrayList(types.Connection) = .empty;
        for (j.array(j.get(v, "connected_accounts"))) |ca| {
            const kind = j.str(j.get(ca, "type")) orelse continue;
            const name = j.str(j.get(ca, "name")) orelse continue;
            var ub: [256]u8 = undefined;
            cns.append(alloc, .{
                .kind = dupeOpt(kind) catch continue,
                .name = dupeOpt(name) catch continue,
                .url = dupeOpt(connectionUrl(&ub, kind, name, j.str(j.get(ca, "id")) orelse "")) catch "",
            }) catch {};
        }
        pf.connections = cns.toOwnedSlice(alloc) catch &.{};
        pf.badges = badgesOf(j.array(j.get(v, "badges")));
        // As do servidor (o `guild_badges`), depois das globais.
        if (guild != 0) pf.guild_badges = badgesOf(j.array(j.get(v, "guild_badges")));
        g.emit(.{ .profile = .{ .user = uid, .profile = pf } });
    }

    fn badgesOf(list: []const Value) []const types.Badge {
        var bds: std.ArrayList(types.Badge) = .empty;
        for (list) |bv| {
            const icon = j.str(j.get(bv, "icon")) orelse continue;
            if (!enfeites_json.hashValido(icon)) continue;
            bds.append(alloc, .{
                .icon = dupeOpt(icon) catch continue,
                .description = dupeOpt(j.str(j.get(bv, "description")) orelse "") catch "",
            }) catch {};
        }
        return bds.toOwnedSlice(alloc) catch &.{};
    }

    /// Link público da conta ligada (só os serviços com endereço conhecido).
    pub fn connectionUrl(buf: []u8, kind: []const u8, name: []const u8, id: []const u8) []const u8 {
        const safe = struct {
            fn f(t: []const u8) bool {
                if (t.len == 0) return false;
                for (t) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '-' or ch == '.')) return false;
                return true;
            }
        }.f;
        const eq = std.mem.eql;
        if (eq(u8, kind, "github") and safe(name)) return std.fmt.bufPrint(buf, "https://github.com/{s}", .{name}) catch "";
        if (eq(u8, kind, "twitch") and safe(name)) return std.fmt.bufPrint(buf, "https://twitch.tv/{s}", .{name}) catch "";
        if (eq(u8, kind, "reddit") and safe(name)) return std.fmt.bufPrint(buf, "https://reddit.com/u/{s}", .{name}) catch "";
        if (eq(u8, kind, "twitter") and safe(name)) return std.fmt.bufPrint(buf, "https://x.com/{s}", .{name}) catch "";
        if (eq(u8, kind, "tiktok") and safe(name)) return std.fmt.bufPrint(buf, "https://tiktok.com/@{s}", .{name}) catch "";
        if (eq(u8, kind, "instagram") and safe(name)) return std.fmt.bufPrint(buf, "https://instagram.com/{s}", .{name}) catch "";
        if (eq(u8, kind, "bluesky") and safe(name)) return std.fmt.bufPrint(buf, "https://bsky.app/profile/{s}", .{name}) catch "";
        if (eq(u8, kind, "domain") and safe(name)) return std.fmt.bufPrint(buf, "https://{s}", .{name}) catch "";
        if (eq(u8, kind, "youtube") and safe(id)) return std.fmt.bufPrint(buf, "https://youtube.com/channel/{s}", .{id}) catch "";
        if (eq(u8, kind, "steam") and safe(id)) return std.fmt.bufPrint(buf, "https://steamcommunity.com/profiles/{s}", .{id}) catch "";
        if (eq(u8, kind, "spotify") and safe(id)) return std.fmt.bufPrint(buf, "https://open.spotify.com/user/{s}", .{id}) catch "";
        return "";
    }

    fn dupeOpt(t: []const u8) ![]const u8 {
        return if (t.len == 0) "" else try alloc.dupe(u8, t);
    }

    fn onReady(g: *Gateway, d: Value, arena: std.mem.Allocator) !void {
        _ = arena;
        const me = j.get(d, "user") orelse return;
        g.me = j.id(j.get(me, "id")) orelse return;
        // AUTH_TOKEN_REFRESH (bit 8 das capacidades do IDENTIFY): um `auth_token` no READY
        // substitui o token de agora, que deve ser jogado fora. A troca vem antes do evento
        // `ready`: quem guarda o token (app_accounts.zig) lê o da conexão depois dele.
        const token_novo = g.refreshToken(conta_json.authToken(d));
        // Entrou: os 4004 de antes não contam mais seguidos.
        g.seguidos_4004 = 0;
        // Sessão nova: o que esperava o teto de envio era da anterior (o que
        // ainda vale sai de novo logo abaixo e no fim). Quem estava num op 8 que
        // não saiu volta a poder ser pedido.
        for (g.outbox.members[0..g.outbox.members_n]) |*w| g.members_ask.unmark(&w.req);
        // O que saiu na sessão velha e não teve resposta não vai ter mais.
        member_ask.releaseSent(&g.members_ask, &g.members_sent);
        g.replySearch(g.search.newSession(&g.outbox));
        g.outbox.forgetPending();
        g.voice_unconfirmed = null;
        // Servidores que deixamos com a conexão caída (kick, ban): o READY não os traz e
        // GUILD_DELETE nenhum vem. A lista de membros, a call e o que esperava a conexão
        // ficam por aqui.
        if (g.sub_guild != 0 and !saida.readyHas(d, g.sub_guild)) g.leftGuild(g.sub_guild);
        if (g.voice_guild != 0 and g.voice_channel != 0 and !saida.readyHas(d, g.voice_guild)) g.leftGuild(g.voice_guild);
        var hi: usize = g.held.items.len;
        while (hi > 0) {
            hi -= 1;
            const gid = saida.heldGuild(g.held.items[hi]) orelse continue;
            if (!saida.readyHas(d, gid)) freeCommand(g.held.orderedRemove(hi));
        }
        // O pedido de voz pode ter chegado antes do READY; agora o gateway
        // já aceita o op 4. Numa sessão nova a call antiga não vale mais.
        if (g.voice_channel != 0) {
            g.stopVoice();
            g.sendVoiceState(g.voice_channel);
        }
        // Guarda os dados de retomada: a próxima queda de rede usa RESUME.
        // Um READY é sempre sessão nova; não deixa sobrar a anterior.
        g.session_len = 0;
        @memset(&g.session_id, 0);
        g.resume_len = 0;
        @memset(&g.resume_base, 0);
        if (j.str(j.get(d, "session_id"))) |sid| {
            const n: u8 = @intCast(@min(sid.len, g.session_id.len));
            g.session_id = @splat(0);
            @memcpy(g.session_id[0..n], sid[0..n]);
            g.session_len = n;
        }
        if (j.str(j.get(d, "resume_gateway_url"))) |base| if (enderecos.retomadaAceita(base)) {
            const n: u8 = @intCast(@min(base.len, g.resume_base.len));
            g.resume_base = @splat(0);
            @memcpy(g.resume_base[0..n], base[0..n]);
            g.resume_len = n;
        };

        var users: std.ArrayList(types.User) = .empty;
        var seen: std.AutoHashMapUnmanaged(Id, void) = .empty;
        defer seen.deinit(alloc);
        const addUser = struct {
            fn f(list: *std.ArrayList(types.User), set: *std.AutoHashMapUnmanaged(Id, void), u: Value, status: types.Status) void {
                const uid = j.id(j.get(u, "id")) orelse return;
                if (set.contains(uid)) return;
                set.put(alloc, uid, {}) catch return;
                historico_obs.usuario(u);
                list.append(alloc, .{ .id = uid, .name = dupe(userName(u)), .username = handleOf(u), .role = roleFor(uid), .status = status, .avatar = avatarOf(u), .decoration = decorationOf(u), .enfeites = enfeitesOf(u), .bot = user_json.isBot(u), .verified_bot = user_json.isVerifiedBot(u) }) catch {};
            }
        }.f;
        addUser(&users, &seen, me, .online);
        for (j.array(j.get(d, "users"))) |u| addUser(&users, &seen, u, .offline);
        // Contas de usuário recebem os membros de todos os servidores aqui;
        // é o que abastece a lista de membros (o bot recebe via GUILD_CREATE).
        for (j.array(j.get(d, "merged_members"))) |members| {
            for (j.array(members)) |m| {
                if (j.get(m, "user")) |u| addUser(&users, &seen, u, .offline);
            }
        }

        var guilds: std.ArrayList(types.Guild) = .empty;
        var channels: std.ArrayList(types.Channel) = .empty;
        var voice: std.ArrayList([2]Id) = .empty;
        for (j.array(j.get(d, "guilds"))) |gv| {
            const gid = j.id(j.get(gv, "id")) orelse continue;
            const props = j.get(gv, "properties");
            const name = j.str(j.get(gv, "name")) orelse (if (props) |p| j.str(j.get(p, "name")) else null) orelse i18n.tr("servidor", "server");
            try guilds.append(alloc, .{ .id = gid, .name = dupe(name), .acronym = try j.acronym(alloc, name), .color = @intCast((gid >> 22) % 8), .icon = guildIcon(gv), .banner = guildBanner(gv), .can_banner = canBanner(gv), .description = guildDescription(gv), .onboarding = hasFeature(gv, "GUILD_ONBOARDING"), .boas_vindas = hasFeature(gv, "WELCOME_SCREEN_ENABLED"), .cores_cargo = hasFeature(gv, "ENHANCED_ROLE_COLORS"), .owner = ownerOf(gv), .joined_id = read_json.joinedId(gv), .boost_tier = boostTier(gv), .boosts = boostCount(gv), .member_count = memberCount(gv), .role_icons = hasFeature(gv, "ROLE_ICONS") });
            g.ingestRoles(gid, j.array(j.get(gv, "roles")));
            g.ingestEmojis(gid, j.array(j.get(gv, "emojis")));
            g.ingestStickers(gid, j.array(j.get(gv, "stickers")));
            try appendChannels(&channels, gid, j.array(j.get(gv, "channels")));
            for (j.array(j.get(gv, "threads"))) |tv| if (try g.channelValue(tv, gid)) |ch| try channels.append(alloc, ch);
            for (j.array(j.get(gv, "voice_states"))) |vs| {
                const ch = j.id(j.get(vs, "channel_id")) orelse continue;
                const uid = j.id(j.get(vs, "user_id")) orelse continue;
                try voice.append(alloc, .{ ch, uid });
            }
        }
        // Os nossos cargos em cada servidor (merged_members vem na mesma ordem
        // dos servidores): é o que decide o que podemos fazer em cada um.
        for (j.array(j.get(d, "merged_members")), 0..) |members, gi| {
            const gv = j.array(j.get(d, "guilds"));
            if (gi >= gv.len) break;
            const gid = j.id(j.get(gv[gi], "id")) orelse continue;
            for (j.array(members)) |m| {
                const uid = face_json.ownerOf(m) orelse continue;
                // O nosso passa pelo memberColor, que também lê o apelido.
                if (uid != g.me) {
                    g.memberFace(gid, uid, m);
                    continue;
                }
                g.memberColor(gid, uid, m);
                // No formato novo, o `joined_at` vem aqui e não no servidor.
                for (guilds.items) |*gd| if (gd.id == gid and gd.joined_id == 0) {
                    gd.joined_id = read_json.joinedId(m);
                };
            }
        }
        // DMs e grupos (os participantes vêm em `users`, pelo ID).
        for (j.array(j.get(d, "private_channels")), 0..) |pc, pos| {
            for (j.array(j.get(pc, "recipients"))) |u| addUser(&users, &seen, u, .offline);
            var ch = (try g.channelValue(pc, 0)) orelse continue;
            if (ch.recipient == 0 and !ch.group) {
                alloc.free(ch.name);
                alloc.free(ch.topic);
                continue;
            }
            ch.position = @intCast(@min(pos, 65535));
            // Sem nome e sem `recipients` completos: monta com os nomes conhecidos.
            if (j.str(j.get(pc, "name")) == null or j.str(j.get(pc, "name")).?.len == 0) {
                var nb: std.ArrayList(u8) = .empty;
                const ids: []const Id = if (ch.recipients.len > 0) ch.recipients else &.{ch.recipient};
                for (ids) |rid| for (users.items) |u| if (u.id == rid) {
                    if (nb.items.len > 0) nb.appendSlice(alloc, ", ") catch {};
                    nb.appendSlice(alloc, u.name) catch {};
                    break;
                };
                if (nb.items.len > 0 and nb.items.len < 96) {
                    alloc.free(ch.name);
                    ch.name = nb.toOwnedSlice(alloc) catch dupe("?");
                } else nb.deinit(alloc);
            }
            try channels.append(alloc, ch);
        }
        // DMs mais recentes primeiro (o id da última mensagem cresce com o tempo).
        sortDms(channels.items);

        for (j.array(j.get(d, "relationships"))) |rv| {
            if (j.get(rv, "user")) |u| addUser(&users, &seen, u, .offline);
        }
        g.emit(.{ .ready = .{
            .me = g.me,
            .users = try users.toOwnedSlice(alloc),
            .guilds = try guilds.toOwnedSlice(alloc),
            .channels = try channels.toOwnedSlice(alloc),
            .voice = try voice.toOwnedSlice(alloc),
            .username = optDupe(j.str(j.get(me, "username"))),
            .email = optDupe(j.str(j.get(me, "email"))),
            .premium_type = @intCast(std.math.clamp(j.int(j.get(me, "premium_type")) orelse 0, 0, 255)),
            .token_novo = token_novo,
        } });
        g.emitReadStates(d);
        g.emit(.{ .account_flags = limits_json.userFlagsOf(me) orelse 0 });
        // O que o Discord exige da conta (verificar o e-mail, pôr um telefone…): o aviso
        // de ui/acao_conta.zig. Sem o campo, nada pedido (apaga o de uma sessão antiga).
        g.emit(.{ .acao_conta = acao_conta.deTexto(j.str(j.get(d, "required_action"))) });
        for (j.array(j.get(d, "guilds"))) |gv| g.emitVoiceFlags(j.array(j.get(gv, "voice_states")));
        for (j.array(j.get(d, "relationships"))) |rv| {
            const uid = j.id(j.get(rv, "user_id")) orelse j.id(j.get(rv, "id")) orelse continue;
            g.emit(.{ .relationship = .{ .user = uid, .kind = relationshipKind(j.get(rv, "type")), .since_ms = sinceMs(rv), .nickname = optDupe(j.str(j.get(rv, "nickname"))) } });
        }
        // Pastas e ordem dos servidores: protobuf das configurações (contas
        // atuais) ou o JSON antigo.
        if (j.str(j.get(d, "user_settings_proto"))) |b64| {
            g.settings1.remember(b64);
            if (settings_proto.fromProtoBase64(alloc, b64)) |layout| g.emitFolders(layout) else |_| {}
        } else if (j.get(d, "user_settings")) |us| if (j.get(us, "guild_folders")) |gf| {
            if (settings_proto.fromJson(alloc, gf)) |layout| g.emitFolders(layout) else |_| {}
        };
        conta_net.onReady(g, d);
        seguranca_net.onReady(g, d);
        // Palcos ao vivo, status dos canais de voz e eventos marcados de cada servidor.
        voz_eventos_net.onReady(g, d);
        g.emit(.{ .status = .ready });
        g.gatewayReady();
        // Sessão aberta: a sessão de uso dela, se o app está em uso (op 41).
        if (identidade.conectou()) g.anunciarUso();
        // Sessão nova: a lista de membros que estava aberta precisa ser pedida de novo.
        if (g.sub_guild != 0) g.subscribe(g.sub_guild, g.sub_channel, g.sub_thread);
    }

    /// O token novo do READY passa a valer na conexão; o velho é zerado e solto. true = trocou.
    fn refreshToken(g: *Gateway, novo: ?[]const u8) bool {
        const t = novo orelse return false;
        if (std.mem.eql(u8, t, g.token)) return false;
        const z = alloc.dupeSentinel(u8, t, 0) catch return false;
        std.crypto.secureZero(u8, g.token);
        alloc.free(g.token);
        g.token = z;
        if (debug_log.isOn()) std.log.info("gateway: o READY trouxe um token novo (o de antes foi descartado)", .{});
        return true;
    }

    /// READY/RESUMED: o que esperava o gateway volta para a fila.
    fn gatewayReady(g: *Gateway) void {
        g.ws_ready = true;
        g.ws_ready_ms = nowMs();
        g.pending.appendSlice(alloc, g.held.items) catch {};
        g.held.clearRetainingCapacity();
    }

    /// Comando que é escrito no WebSocket (não passa pelo REST).
    fn usesGateway(cmd: ev.Command) bool {
        return switch (cmd) {
            .subscribe_guild, .channel_info, .set_status, .set_activity, .set_game, .set_music, .join_voice, .voice_flags, .camera => true,
            // Os sons dos servidores saem pelo op 31.
            .voz_eventos => |vc| vc == .sons,
            // Os eventos da interação vão para a sessão do READY (session_id).
            .interaction => |ic| ic == .send,
            else => false,
        };
    }

    /// As DMs vêm depois dos canais dos servidores, cada uma já com a última
    /// mensagem (`last_message_id`): a mais recente em cima e, sem mensagem
    /// nenhuma, pela data em que a conversa foi criada (core/dm_order.zig).
    fn sortDms(chs: []types.Channel) void {
        var first_dm: usize = chs.len;
        for (chs, 0..) |ch, i| if (ch.guild == 0) {
            first_dm = i;
            break;
        };
        @import("../core/sort.zig").stable(types.Channel, chs[first_dm..], {}, dm_order.newerFirst);
    }

    /// Canais de um servidor na ordem do Discord: soltos primeiro, depois
    /// cada categoria com os seus (texto antes de voz).
    fn appendChannels(out: *std.ArrayList(types.Channel), gid: Id, list: []const Value) !void {
        const Ch = struct { id: Id, parent: Id, kind: types.ChannelKind, pos: i64, name: []const u8, topic: []const u8, source: Value, hidden: bool = false };
        var tmp: std.ArrayList(Ch) = .empty;
        defer tmp.deinit(alloc);
        for (list) |cv| {
            const kind: types.ChannelKind = switch (j.int(j.get(cv, "type")) orelse 0) {
                0, 5 => .text,
                2, 13 => .voice,
                4 => .category,
                15, 16 => .forum,
                else => continue,
            };
            const destino = canal_oculto.destino(j.int(j.get(cv, "flags")), j.int(j.get(cv, "type")) orelse 0, canal_oculto.mostrar.load(.monotonic));
            if (destino == .fora) continue;
            try tmp.append(alloc, .{
                .id = j.id(j.get(cv, "id")) orelse continue,
                .parent = j.id(j.get(cv, "parent_id")) orelse 0,
                .kind = kind,
                .pos = j.int(j.get(cv, "position")) orelse 0,
                .name = j.str(j.get(cv, "name")) orelse "?",
                .topic = j.str(j.get(cv, "topic")) orelse "",
                .source = cv,
                .hidden = destino == .oculto,
            });
        }
        const lt = struct {
            fn f(_: void, a: Ch, b: Ch) bool {
                const ka: u8 = if (a.kind == .voice) 1 else 0;
                const kb: u8 = if (b.kind == .voice) 1 else 0;
                if (ka != kb) return ka < kb;
                return if (a.pos != b.pos) a.pos < b.pos else a.id < b.id;
            }
        }.f;
        @import("../core/sort.zig").stable(Ch, tmp.items, {}, lt);
        // A posição fica a do Discord: é com ela que a lista se reordena quando um canal
        // muda de lugar (CHANNEL_UPDATE, arrastar; core/canais_ordem.zig).
        const push = struct {
            fn f(o: *std.ArrayList(types.Channel), g: Id, ch: Ch) !void {
                // Escondido (core/canal_oculto.zig): só o lugar, com o nome traduzido.
                if (ch.hidden) return o.append(alloc, .{ .id = ch.id, .guild = g, .parent = if (ch.parent == 0) null else ch.parent, .kind = ch.kind, .name = dupe(if (ch.kind == .category) i18n.tr("Categoria oculta", "Hidden category") else i18n.tr("Canal oculto", "Hidden channel")), .position = @intCast(std.math.clamp(ch.pos, 0, 65535)), .stage = (j.int(j.get(ch.source, "type")) orelse 0) == 13, .hidden = true });
                try o.append(alloc, .{ .id = ch.id, .guild = g, .parent = if (ch.parent == 0) null else ch.parent, .kind = ch.kind, .name = dupe(ch.name), .topic = dupe(ch.topic), .position = @intCast(std.math.clamp(ch.pos, 0, 65535)), .overwrites = overwritesOf(ch.source), .last_message = j.id(j.get(ch.source, "last_message_id")) orelse 0, .tags = thread_json.forumTags(ch.source), .media = (j.int(j.get(ch.source, "type")) orelse 0) == 16, .news = (j.int(j.get(ch.source, "type")) orelse 0) == 5, .stage = (j.int(j.get(ch.source, "type")) orelse 0) == 13, .require_tag = thread_json.requiresTag(ch.source), .rate_limit_per_user = limits_json.slowmodeOf(ch.source), .user_limit = userLimitOf(ch.source) });
            }
        }.f;
        for (tmp.items) |ch| if (ch.kind != .category and ch.parent == 0) try push(out, gid, ch);
        for (tmp.items) |cat| {
            if (cat.kind != .category) continue;
            try push(out, gid, cat);
            for (tmp.items) |ch| if (ch.kind != .category and ch.parent == cat.id) try push(out, gid, ch);
        }
    }

    // --- REST ------------------------------------------------------------------

    /// `retry_ms`: o 429 que voltou para quem pediu (`pass_429`).
    const Response = struct { status: c_long, body: std.ArrayList(u8), retry_ms: u32 = 0 };

    /// Cabeçalhos de rate limit que o Discord manda em toda resposta.
    const RateInfo = struct {
        remaining: ?u32 = null,
        reset_after_ms: ?u32 = null,
        retry_after_ms: ?u32 = null,
        global: bool = false,
        /// Os cabeçalhos da resposta inteiros, para a aba Rede do Inspetor (só gravando).
        insp: ?*std.ArrayList(u8) = null,
        /// Para os `Set-Cookie`: a URL pedida e a conta (net/identidade.zig).
        cookie_url: []const u8 = "",
        cookie_conta: u64 = 0,
    };

    /// Configurações → Rede com "em tudo": gateway e API também pelo proxy (o
    /// gateway muda na próxima conexão). true = vai pelo proxy.
    fn useProxy(h: *c.CURL) bool {
        // O Discord de mentira do QA é local: nem o proxy das configurações nem o do ambiente.
        if (enderecos.local()) {
            _ = c.curl_easy_setopt(h, c.CURLOPT_PROXY, "");
            return false;
        }
        var pb: proxy.Buf = undefined;
        const p = proxy.forDiscord(&pb) orelse return false;
        _ = c.curl_easy_setopt(h, c.CURLOPT_PROXY, p.ptr);
        return true;
    }

    /// As salvas e os lembretes da conta (core/salvas_sync.zig): a lista inteira, salvar
    /// (com ou sem a hora do lembrete) e tirar. A resposta volta como `salvas`.
    fn salvas(g: *Gateway, p: salvas_sync.Pedido) void {
        var pb: [96]u8 = undefined;
        switch (p) {
            .buscar => {
                const failed: ev.Event = .{ .salvas = .{ .lista = .{ .ok = false } } };
                var resp = g.request("GET", salvas_sync.caminho_lista, null) orelse return g.emit(failed);
                defer resp.body.deinit(alloc);
                if (resp.status != 200) return g.emit(failed);
                var arena = std.heap.ArenaAllocator.init(alloc);
                defer arena.deinit();
                const root = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return g.emit(failed);
                const itens = salvas_sync.lista(alloc, root) catch return g.emit(failed);
                g.emit(.{ .salvas = .{ .lista = .{ .ok = true, .itens = itens } } });
            },
            .por => |x| {
                var bb: [64]u8 = undefined;
                const e = if (x.due_ms > 0) salvas_sync.Est.lembrete(x.due_ms) else salvas_sync.Est.salva;
                var resp = g.request("PUT", salvas_sync.caminho(&pb, x.channel, x.message), salvas_sync.corpo(&bb, e)) orelse return g.emit(.{ .salvas = .{ .feito = .{ .message = x.message, .ok = false } } });
                defer resp.body.deinit(alloc);
                const st: u16 = @intCast(std.math.clamp(resp.status, 0, 999));
                g.emit(.{ .salvas = .{ .feito = .{ .message = x.message, .ok = st >= 200 and st < 300, .de_vez = salvas_sync.recusaDeVez(st) } } });
            },
            .tirar => |x| {
                var resp = g.request("DELETE", salvas_sync.caminho(&pb, x.channel, x.message), null) orelse return g.emit(.{ .salvas = .{ .feito = .{ .message = x.message, .ok = false } } });
                defer resp.body.deinit(alloc);
                const st: u16 = @intCast(std.math.clamp(resp.status, 0, 999));
                // Já não estava lá: é o que se queria.
                const ok = (st >= 200 and st < 300) or st == 404;
                g.emit(.{ .salvas = .{ .feito = .{ .message = x.message, .ok = ok, .de_vez = !ok and salvas_sync.recusaDeVez(st) } } });
            },
        }
    }

    /// Uma mensagem nossa (POST /channels/{c}/messages). Com arquivos, eles sobem antes,
    /// cada um direto para o armazenamento do Discord (`uploadFiles`), com o andamento
    /// indo para a interface; a mensagem só aponta para eles. Cancelado (core/subida.zig)
    /// antes de a mensagem ser pedida, nada sai e o que subiu é apagado.
    fn sendMessage(g: *Gateway, m: @FieldType(ev.Command, "send_message")) void {
        var path_buf: [96]u8 = undefined;
        const failed: ev.Event = .{ .send_failed = .{ .channel = m.channel, .nonce = m.nonce } };
        // Cancelado ainda na fila: nem o lugar dos arquivos é pedido.
        if (m.files.len > 0 and subida.cancelado(m.nonce)) return g.emit(.{ .send_canceled = .{ .channel = m.channel, .nonce = m.nonce } });
        var names: [subida.max_arquivos][]const u8 = undefined;
        const nf = @min(m.files.len, names.len);
        for (m.files[0..nf], 0..) |f, i| names[i] = std.fs.path.basename(f);
        // Foto e vídeo sem a localização e os dados da câmera: sobe uma cópia limpa,
        // apagada quando o envio acaba (net/envio_limpo.zig).
        var limpos: [subida.max_arquivos]envio_limpo.Preparo = @splat(.original);
        defer for (limpos[0..nf]) |lp| envio_limpo.soltar(lp);
        if (m.strip_metadata) for (m.files[0..nf], 0..) |f, i| {
            limpos[i] = envio_limpo.preparar(f);
            if (limpos[i] == .falhou) {
                g.emit(failed);
                return g.notice("não deu para tirar a localização de {s}; a mensagem não foi enviada", "couldn't remove the location from {s}; the message wasn't sent", .{names[i]});
            }
        };
        var paths: [subida.max_arquivos][:0]const u8 = undefined;
        for (m.files[0..nf], 0..) |f, i| paths[i] = switch (limpos[i]) {
            .limpo => |l| l,
            else => f,
        };
        var up: Subidos = .{};
        defer up.deinit();
        if (nf > 0) switch (g.uploadFiles(m.channel, m.nonce, paths[0..nf], names[0..nf], m.file_opts, &up)) {
            .ok => {},
            .cancelado => return g.emit(.{ .send_canceled = .{ .channel = m.channel, .nonce = m.nonce } }),
            .falhou => return g.emit(failed),
        };
        var b: std.ArrayList(u8) = .empty;
        defer b.deinit(alloc);
        envio_json.messageBody(&b, alloc, .{
            .content = m.content,
            .nonce = m.nonce,
            .reply_to = m.reply_to,
            .opts = m.opts,
            .names = names[0..nf],
            .files = m.file_opts,
            .uploaded = up.nomes(),
        }) catch {
            g.apagarSubidos(&up);
            return g.emit(failed);
        };
        if (nf > 0) {
            // A última chance de cancelar: depois do pedido da mensagem, não dá mais.
            if (subida.cancelado(m.nonce)) {
                g.apagarSubidos(&up);
                return g.emit(.{ .send_canceled = .{ .channel = m.channel, .nonce = m.nonce } });
            }
            g.emit(.{ .upload_progress = .{ .channel = m.channel, .nonce = m.nonce, .n = @intCast(nf), .fase = .enviando } });
        }
        const path = std.fmt.bufPrint(&path_buf, "/channels/{d}/messages", .{m.channel}) catch {
            g.apagarSubidos(&up);
            return g.emit(failed);
        };
        g.pass_429 = true;
        const seq_antes = g.repetir_seq;
        const got = g.request("POST", path, b.items);
        g.pass_429 = false;
        var resp = got orelse {
            g.apagarSubidos(&up);
            // Largado por um bloqueio longo do rate limit: como um 429 (quem agendou espera).
            const bloq = g.ultimo_pedido.bloqueio_ms;
            return g.emit(.{ .send_failed = .{ .channel = m.channel, .nonce = m.nonce, .saiu = g.ultimo_pedido.saiu, .status = if (bloq > 0) 429 else 0, .retry_ms = bloq } });
        };
        defer resp.body.deinit(alloc);
        if (resp.status >= 300) {
            // Os arquivos que subiram não vão ser usados ("Reenviar" sobe de novo).
            g.apagarSubidos(&up);
            // O captcha deste pedido ficou guardado para repetir (texto só: com arquivos não
            // repete): não é uma recusa, a mensagem ainda pode sair quando a pessoa resolver.
            const guardado = g.repetir_seq != seq_antes and g.repetir != null and g.repetir.?.id == g.repetir_seq;
            if (guardado) g.repetir.?.envio = .{ .channel = m.channel, .nonce = m.nonce };
            // Com o motivo: a mensagem agendada diz por que não saiu (core/agendadas.zig).
            g.emit(.{ .send_failed = .{ .channel = m.channel, .nonce = m.nonce, .status = @intCast(std.math.clamp(resp.status, 0, 999)), .code = codigoErro(&resp), .saiu = true, .captcha = if (guardado) .pediu else .nao, .retry_ms = resp.retry_ms } });
        } else {
            // Aceito: quem agendou confirma já (o MESSAGE_CREATE pode demorar, ou nem vir).
            g.emit(.{ .message_posted = .{ .channel = m.channel, .nonce = m.nonce } });
        }
        // Modo lento (ou o limite do canal): nada de esperar e tentar sozinho.
        // A mensagem fica como "não enviada" e a caixa mostra quanto falta.
        if (resp.status == 429) return g.emit(.{ .send_cooldown = .{ .channel = m.channel, .ms = resp.retry_ms } });
        if (grandeDemais(&resp)) return g.notice("arquivo grande demais para o Discord (limite de 10 MB sem Nitro)", "file too large for Discord (10 MB limit without Nitro)", .{});
        if (resp.status >= 300) return g.noticeHttp(i18n.tr("não foi possível enviar", "couldn't send"), &resp);
        // A imagem colada (ou editada) era um arquivo temporário nosso: já foi.
        for (m.files) |f| if (types.isPastedFile(f)) temporarios.apagar(f);
    }

    /// O `code` do corpo de um erro do Discord (50013 "Missing Permissions", 10003
    /// "Unknown Channel"…); 0 = sem corpo, ou sem o campo.
    fn codigoErro(resp: *const Response) u32 {
        if (resp.status < 400 or resp.body.items.len == 0) return 0;
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const root = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return 0;
        return @intCast(std.math.clamp(j.int(j.get(root, "code")) orelse 0, 0, std.math.maxInt(u32)));
    }

    /// O Discord recusou pelo tamanho: 413, ou o erro 40005 ("Request entity too large").
    fn grandeDemais(resp: *const Response) bool {
        if (resp.status == 413) return true;
        if (resp.status < 400 or resp.body.items.len == 0) return false;
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const root = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return false;
        return (j.int(j.get(root, "code")) orelse 0) == 40005;
    }

    /// Os `upload_filename` dos arquivos de um envio (alocados) e quantos já começaram a
    /// subir (esses são apagados se o envio não chega ao fim).
    const Subidos = struct {
        lista: [subida.max_arquivos][]u8 = undefined,
        n: usize = 0,
        comecados: usize = 0,

        fn nomes(s: *const Subidos) []const []const u8 {
            return s.lista[0..s.n];
        }

        fn deinit(s: *Subidos) void {
            for (s.lista[0..s.n]) |t| alloc.free(t);
            s.n = 0;
            s.comecados = 0;
        }
    };

    const Subiu = enum { ok, falhou, cancelado };

    /// O passo dos arquivos: os lugares de todos num pedido só, cada endereço conferido e
    /// um PUT por arquivo, um de cada vez, com o andamento e o cancelar. Cancelado ou
    /// falhou no meio: o que já tinha começado a subir é apagado.
    fn uploadFiles(g: *Gateway, channel: Id, nonce: u64, paths: []const [:0]const u8, names: []const []const u8, fopts: []const envio.FileOpt, out: *Subidos) Subiu {
        var files: [subida.max_arquivos]envio_json.SlotFile = undefined;
        var sizes: [subida.max_arquivos]u64 = undefined;
        for (paths, 0..) |p, i| {
            sizes[i] = sys.fileSize(p.ptr) orelse {
                g.notice("o arquivo {s} sumiu antes de subir", "the file {s} disappeared before uploading", .{names[i]});
                return .falhou;
            };
            files[i] = .{ .name = names[i], .size = sizes[i], .spoiler = i < fopts.len and fopts[i].spoiler };
        }
        // A barra aparece já com o tamanho de cada um, antes do primeiro byte.
        for (paths, 0..) |_, i| g.emit(.{ .upload_progress = .{ .channel = channel, .nonce = nonce, .arquivo = @intCast(i), .n = @intCast(paths.len), .total = sizes[i] } });
        var b: std.ArrayList(u8) = .empty;
        defer b.deinit(alloc);
        envio_json.slotsBody(&b, alloc, files[0..paths.len]) catch return .falhou;
        var path_buf: [96]u8 = undefined;
        const slot_path = std.fmt.bufPrint(&path_buf, "/channels/{d}/attachments", .{channel}) catch return .falhou;
        var resp = g.request("POST", slot_path, b.items) orelse return .falhou;
        defer resp.body.deinit(alloc);
        if (grandeDemais(&resp)) {
            g.notice("arquivo grande demais para o Discord (limite de 10 MB sem Nitro)", "file too large for Discord (10 MB limit without Nitro)", .{});
            return .falhou;
        }
        if (resp.status >= 300) {
            g.noticeHttp(i18n.tr("não deu para enviar os arquivos", "couldn't upload the files"), &resp);
            return .falhou;
        }
        const parsed = std.json.parseFromSlice(Value, alloc, resp.body.items, .{}) catch return .falhou;
        defer parsed.deinit();
        var slots: [subida.max_arquivos]envio_json.UploadSlot = undefined;
        if (!envio_json.uploadSlots(parsed.value, slots[0..paths.len])) {
            g.notice("o Discord não deu um lugar para os arquivos", "Discord didn't give the files a place to upload", .{});
            return .falhou;
        }
        for (slots[0..paths.len]) |sl| if (!envio_json.uploadUrlOk(sl.url, enderecos.local())) {
            g.notice("endereço de upload recusado: os arquivos não subiram", "upload address refused: the files weren't uploaded", .{});
            return .falhou;
        };
        for (slots[0..paths.len]) |sl| {
            out.lista[out.n] = alloc.dupe(u8, sl.name) catch {
                g.apagarSubidos(out);
                return .falhou;
            };
            out.n += 1;
        }
        for (paths, 0..) |p, i| {
            if (subida.cancelado(nonce)) {
                g.apagarSubidos(out);
                return .cancelado;
            }
            out.comecados = i + 1;
            var sub: Subindo = .{ .g = g, .channel = channel, .nonce = nonce, .arquivo = @intCast(i), .n = @intCast(paths.len), .total = sizes[i] };
            switch (g.putUpload(slots[i].url, p, &sub)) {
                .ok => {},
                .cancelado => {
                    g.apagarSubidos(out);
                    return .cancelado;
                },
                .falhou => {
                    g.apagarSubidos(out);
                    g.notice("{s} não subiu: a mensagem não foi enviada", "{s} didn't upload: the message wasn't sent", .{names[i]});
                    return .falhou;
                },
            }
        }
        return .ok;
    }

    /// Apaga do armazenamento do Discord o que começou a subir e não vai ser usado
    /// (DELETE /attachments/{upload_filename}). Uma falha aqui só fica no registro: o
    /// Discord apaga sozinho o que nenhuma mensagem usa.
    fn apagarSubidos(g: *Gateway, s: *Subidos) void {
        for (s.lista[0..@min(s.comecados, s.n)]) |nome| {
            var pb: [1300]u8 = undefined;
            const path = envio_json.deleteUploadPath(&pb, nome) orelse continue;
            var resp = g.request("DELETE", path, null) orelse {
                std.log.info("envio: não deu para apagar um arquivo que subiu (sem conexão)", .{});
                continue;
            };
            defer resp.body.deinit(alloc);
            if (resp.status >= 300 and resp.status != 404) std.log.info("envio: o Discord não apagou um arquivo que subiu (HTTP {d})", .{resp.status});
        }
        s.comecados = 0;
    }

    /// Mensagem de voz, como o cliente oficial (net/envio_json.zig): o lugar do arquivo,
    /// o Ogg subindo direto para o armazenamento do Discord e a mensagem com a flag de
    /// voz, a duração e a forma de onda. Qualquer passo que falha deixa a cópia pendente
    /// como "não enviada" (dá para tentar de novo), e nada sai pela metade: sem o
    /// arquivo no lugar, a mensagem não é pedida. Sobe com o andamento e o cancelar
    /// como qualquer arquivo (core/subida.zig).
    fn sendVoice(g: *Gateway, v: @FieldType(ev.Command, "send_voice")) void {
        var path_buf: [96]u8 = undefined;
        const failed: ev.Event = .{ .send_failed = .{ .channel = v.channel, .nonce = v.nonce } };
        const canceled: ev.Event = .{ .send_canceled = .{ .channel = v.channel, .nonce = v.nonce } };
        if (subida.cancelado(v.nonce)) return g.emit(canceled);
        const size = sys.fileSize(v.path.ptr) orelse {
            g.emit(failed);
            return g.notice("o áudio gravado sumiu antes de subir", "the recorded audio disappeared before uploading", .{});
        };
        g.emit(.{ .upload_progress = .{ .channel = v.channel, .nonce = v.nonce, .total = size } });
        var sb: [256]u8 = undefined;
        const slot_path = std.fmt.bufPrint(&path_buf, "/channels/{d}/attachments", .{v.channel}) catch return g.emit(failed);
        var slot_resp = g.request("POST", slot_path, envio_json.voiceSlotBody(&sb, size)) orelse return g.emit(failed);
        defer slot_resp.body.deinit(alloc);
        if (slot_resp.status >= 300) {
            g.emit(failed);
            return g.noticeHttp(i18n.tr("não deu para enviar a mensagem de voz", "couldn't send the voice message"), &slot_resp);
        }
        const parsed = std.json.parseFromSlice(Value, alloc, slot_resp.body.items, .{}) catch return g.emit(failed);
        defer parsed.deinit();
        const slot = envio_json.uploadSlot(parsed.value) orelse {
            g.emit(failed);
            return g.notice("o Discord não deu um lugar para o áudio", "Discord didn't give the audio a place to upload", .{});
        };
        if (!envio_json.uploadUrlOk(slot.url, enderecos.local())) {
            g.emit(failed);
            return g.notice("endereço de upload recusado: o áudio não subiu", "upload address refused: the audio wasn't uploaded", .{});
        }
        var up: Subidos = .{};
        defer up.deinit();
        up.lista[0] = alloc.dupe(u8, slot.name) catch return g.emit(failed);
        up.n = 1;
        up.comecados = 1;
        var sub: Subindo = .{ .g = g, .channel = v.channel, .nonce = v.nonce, .total = size };
        switch (g.putUpload(slot.url, v.path, &sub)) {
            .ok => {},
            .cancelado => {
                g.apagarSubidos(&up);
                return g.emit(canceled);
            },
            .falhou => {
                g.apagarSubidos(&up);
                g.emit(failed);
                return g.notice("o áudio não subiu: a mensagem de voz não foi enviada", "the audio didn't upload: the voice message wasn't sent", .{});
            },
        }
        if (subida.cancelado(v.nonce)) {
            g.apagarSubidos(&up);
            return g.emit(canceled);
        }
        g.emit(.{ .upload_progress = .{ .channel = v.channel, .nonce = v.nonce, .fase = .enviando } });
        var b: std.ArrayList(u8) = .empty;
        defer b.deinit(alloc);
        envio_json.voiceBody(&b, alloc, .{ .nonce = v.nonce, .uploaded = slot.name, .ms = v.ms, .wave = v.wave, .reply_to = v.reply_to, .opts = v.opts }) catch return g.emit(failed);
        const msg_path = std.fmt.bufPrint(&path_buf, "/channels/{d}/messages", .{v.channel}) catch return g.emit(failed);
        g.pass_429 = true;
        const got = g.request("POST", msg_path, b.items);
        g.pass_429 = false;
        var resp = got orelse {
            g.apagarSubidos(&up);
            return g.emit(failed);
        };
        defer resp.body.deinit(alloc);
        if (resp.status >= 300) g.apagarSubidos(&up);
        if (resp.status == 429) {
            g.emit(failed);
            return g.emit(.{ .send_cooldown = .{ .channel = v.channel, .ms = resp.retry_ms } });
        }
        if (resp.status >= 300) {
            g.emit(failed);
            return g.noticeHttp(i18n.tr("não deu para enviar a mensagem de voz", "couldn't send the voice message"), &resp);
        }
        // A cópia que chega pelo gateway tem o arquivo do Discord: o nosso já foi.
        if (types.isPastedFile(v.path)) temporarios.apagar(v.path);
    }

    /// Um arquivo subindo (`putUpload`): o andamento que vai para a interface e se foi
    /// cancelado.
    const Subindo = struct {
        g: *Gateway,
        channel: Id,
        nonce: u64,
        arquivo: u8 = 0,
        n: u8 = 1,
        total: u64,
        ultimo_ms: i64 = 0,
        ultimo_env: u64 = std.math.maxInt(u64),
        cancelado: bool = false,

        fn avisar(s: *Subindo, enviados: u64) void {
            s.ultimo_env = enviados;
            s.g.emit(.{ .upload_progress = .{ .channel = s.channel, .nonce = s.nonce, .arquivo = s.arquivo, .n = s.n, .enviados = enviados, .total = s.total } });
        }
    };

    /// O PUT do arquivo no endereço de upload (já conferido): sem o token nem os
    /// cabeçalhos da API, como o navegador manda para o armazenamento. O arquivo vai
    /// sendo lido aos pedaços (um de centenas de MB não passa pela memória inteiro), e o
    /// andamento sai no máximo 10 vezes por segundo. Sem prazo total (um arquivo grande
    /// numa rede lenta demora): para se ficar 60 s sem andar.
    fn putUpload(g: *Gateway, url: []const u8, file: [:0]const u8, sub: *Subindo) Subiu {
        const h = g.rest orelse return .falhou;
        const io = c.SDL_IOFromFile(file.ptr, "rb") orelse return .falhou;
        defer _ = c.SDL_CloseIO(io);
        var ub: [4200]u8 = undefined;
        const z = std.fmt.bufPrintSentinel(&ub, "{s}", .{url}, 0) catch return .falhou;
        var headers: ?*c.struct_curl_slist = null;
        headers = c.curl_slist_append(headers, "Content-Type: application/octet-stream");
        headers = c.curl_slist_append(headers, "Origin: https://discord.com");
        headers = c.curl_slist_append(headers, "Referer: https://discord.com/");
        // Sem o "Expect: 100-continue" do curl para corpos grandes.
        headers = c.curl_slist_append(headers, "Expect:");
        defer c.curl_slist_free_all(headers);
        var body: std.ArrayList(u8) = .empty;
        defer body.deinit(alloc);
        c.curl_easy_reset(h);
        sys.curlTls(h);
        _ = c.curl_easy_setopt(h, c.CURLOPT_PROTOCOLS_STR, enderecos.protocolosRest());
        _ = c.curl_easy_setopt(h, c.CURLOPT_REDIR_PROTOCOLS_STR, enderecos.protocolosRest());
        _ = c.curl_easy_setopt(h, c.CURLOPT_FOLLOWLOCATION, @as(c_long, 0));
        _ = c.curl_easy_setopt(h, c.CURLOPT_URL, z.ptr);
        _ = c.curl_easy_setopt(h, c.CURLOPT_HTTPHEADER, headers);
        _ = c.curl_easy_setopt(h, c.CURLOPT_USERAGENT, web_user_agent.ptr);
        // UPLOAD = PUT, com o corpo vindo de `readUpload`.
        _ = c.curl_easy_setopt(h, c.CURLOPT_UPLOAD, @as(c_long, 1));
        _ = c.curl_easy_setopt(h, c.CURLOPT_READFUNCTION, readUpload);
        _ = c.curl_easy_setopt(h, c.CURLOPT_READDATA, io);
        _ = c.curl_easy_setopt(h, c.CURLOPT_INFILESIZE_LARGE, @as(c.curl_off_t, @intCast(sub.total)));
        _ = c.curl_easy_setopt(h, c.CURLOPT_CONNECTTIMEOUT, @as(c_long, 20));
        _ = c.curl_easy_setopt(h, c.CURLOPT_LOW_SPEED_LIMIT, @as(c_long, 1));
        _ = c.curl_easy_setopt(h, c.CURLOPT_LOW_SPEED_TIME, @as(c_long, 60));
        _ = c.curl_easy_setopt(h, c.CURLOPT_WRITEFUNCTION, writeCb);
        _ = c.curl_easy_setopt(h, c.CURLOPT_WRITEDATA, &body);
        _ = useProxy(h);
        _ = c.curl_easy_setopt(h, c.CURLOPT_NOSIGNAL, @as(c_long, 1));
        _ = c.curl_easy_setopt(h, c.CURLOPT_NOPROGRESS, @as(c_long, 0));
        _ = c.curl_easy_setopt(h, c.CURLOPT_XFERINFOFUNCTION, uploadCb);
        _ = c.curl_easy_setopt(h, c.CURLOPT_XFERINFODATA, sub);
        sub.avisar(0);
        const rc = c.curl_easy_perform(h);
        if (sub.cancelado) return .cancelado;
        if (rc != c.CURLE_OK) return .falhou;
        var status: c_long = 0;
        _ = c.curl_easy_getinfo(h, c.CURLINFO_RESPONSE_CODE, &status);
        if (status < 200 or status >= 300) return .falhou;
        if (sub.ultimo_env != sub.total) sub.avisar(sub.total);
        return .ok;
    }

    fn readUpload(ptr: [*c]u8, size: usize, n: usize, ud: ?*anyopaque) callconv(.c) usize {
        const io: *c.SDL_IOStream = @ptrCast(ud.?);
        const got = c.SDL_ReadIO(io, ptr, size * n);
        if (got == 0 and c.SDL_GetIOStatus(io) == c.SDL_IO_STATUS_ERROR) return c.CURL_READFUNC_ABORT;
        return got;
    }

    /// O de `abortCb` (encerrar, o WebSocket atendido), mais o andamento e o cancelar.
    fn uploadCb(ud: ?*anyopaque, dltotal: c.curl_off_t, dlnow: c.curl_off_t, ultotal: c.curl_off_t, ulnow: c.curl_off_t) callconv(.c) c_int {
        const sub: *Subindo = @ptrCast(@alignCast(ud.?));
        if (abortCb(sub.g, dltotal, dlnow, ultotal, ulnow) != 0) return 1;
        if (subida.cancelado(sub.nonce)) {
            sub.cancelado = true;
            return 1;
        }
        const env: u64 = if (ulnow <= 0) 0 else @min(@as(u64, @intCast(ulnow)), sub.total);
        const now = nowMs();
        if (env != sub.ultimo_env and subida.deveAvisar(sub.ultimo_ms, now, env, sub.total)) {
            sub.ultimo_ms = now;
            sub.avisar(env);
        }
        return 0;
    }

    /// Transferência que para assim que o app pede para encerrar.
    fn abortable(g: *Gateway, h: *c.CURL) void {
        _ = c.curl_easy_setopt(h, c.CURLOPT_NOSIGNAL, @as(c_long, 1));
        _ = c.curl_easy_setopt(h, c.CURLOPT_NOPROGRESS, @as(c_long, 0));
        _ = c.curl_easy_setopt(h, c.CURLOPT_XFERINFOFUNCTION, abortCb);
        _ = c.curl_easy_setopt(h, c.CURLOPT_XFERINFODATA, g);
    }

    fn abortCb(ud: ?*anyopaque, _: c.curl_off_t, _: c.curl_off_t, _: c.curl_off_t, _: c.curl_off_t) callconv(.c) c_int {
        const g: *Gateway = @ptrCast(@alignCast(ud.?));
        if (g.flush_until != 0) return if (nowMs() > g.flush_until) 1 else 0;
        if (g.abort.load(.acquire)) return 1;
        // Transferência longa (upload): o WebSocket é outro handle e continua
        // sendo atendido, senão o Discord derruba a sessão por falta de heartbeat.
        const now = nowMs();
        if (now - g.serviced_ms >= 200) {
            g.serviced_ms = now;
            g.serviceWs();
        }
        return 0;
    }

    fn writeCb(ptr: [*c]u8, size: usize, n: usize, user: ?*anyopaque) callconv(.c) usize {
        const body: *std.ArrayList(u8) = @ptrCast(@alignCast(user.?));
        body.appendSlice(alloc, ptr[0 .. size * n]) catch return 0;
        return size * n;
    }

    fn secondsToMs(s: []const u8) ?u32 {
        const f = std.fmt.parseFloat(f64, s) catch return null;
        return floatSecondsToMs(f);
    }

    /// Segundos vindos do servidor: nada de negativo, NaN ou infinito. Um
    /// bloqueio longo (Cloudflare: até horas) vale inteiro.
    fn floatSecondsToMs(f: f64) ?u32 {
        if (!(f >= 0) or f > 86_400) return null;
        return @intFromFloat(f * 1000);
    }

    fn headerCb(ptr: [*c]u8, size: usize, n: usize, user: ?*anyopaque) callconv(.c) usize {
        const total = size * n;
        const rh: *RateInfo = @ptrCast(@alignCast(user.?));
        const line = ptr[0..total];
        if (rh.insp) |out| insp_curl.responseHeader(out, line);
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse return total;
        const name = std.mem.trim(u8, line[0..colon], " \t");
        const value = std.mem.trim(u8, line[colon + 1 ..], " \r\n\t ");
        if (std.ascii.eqlIgnoreCase(name, "x-ratelimit-remaining")) {
            if (std.fmt.parseInt(u32, value, 10)) |v| {
                rh.remaining = v;
            } else |_| {}
        } else if (std.ascii.eqlIgnoreCase(name, "x-ratelimit-reset-after")) {
            rh.reset_after_ms = secondsToMs(value);
        } else if (std.ascii.eqlIgnoreCase(name, "retry-after")) {
            rh.retry_after_ms = secondsToMs(value);
        } else if (std.ascii.eqlIgnoreCase(name, "x-ratelimit-global")) {
            rh.global = std.ascii.eqlIgnoreCase(value, "true");
        } else if (std.ascii.eqlIgnoreCase(name, "set-cookie")) {
            identidade.takeCookie(rh.cookie_url, rh.cookie_conta, value);
        }
        return total;
    }

    fn applyRate(g: *Gateway, rh: RateInfo) void {
        if (rh.reset_after_ms) |ms| {
            if (rh.remaining != null and rh.remaining.? == 0) {
                const until = nowMs() + @as(i64, ms) + 100;
                if (rh.global) {
                    g.global_until = @max(g.global_until, until);
                } else {
                    g.rate_until = @max(g.rate_until, until);
                }
            }
        }
    }

    /// Mostra o erro que o Discord mandou ("Missing Access", "Unknown Message"...).
    pub fn noticeHttp(g: *Gateway, what: []const u8, resp: *const Response) void {
        // "Verifique a sua conta" (40002): o mesmo texto do aviso da conta (ui/acao_conta.zig).
        if (challenge.classify(resp.status, resp.body.items) == .verification) {
            g.notice("{s}: o Discord pede que você verifique a sua conta antes disso", "{s}: Discord wants you to verify your account first", .{what});
            return;
        }
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        var detail: []const u8 = "";
        if (resp.body.items.len > 0) {
            if (std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{})) |root| {
                if (j.str(j.get(root, "message"))) |m| detail = m;
            } else |_| {}
        }
        if (detail.len > 0) {
            g.notice("{s}: {s}", "{s}: {s}", .{ what, detail });
        } else {
            g.notice("{s} (HTTP {d})", "{s} (HTTP {d})", .{ what, resp.status });
        }
    }

    pub fn request(g: *Gateway, method: [:0]const u8, path: []const u8, body: ?[]const u8) ?Response {
        return g.requestEx(method, path, body, null);
    }

    /// Token vai dentro de uma linha de cabeçalho: nada de controle, espaço
    /// ou quebra de linha, senão um token colado errado vira injeção de
    /// cabeçalho (e o pedido sai errado para o Discord).
    fn validToken(t: []const u8) bool {
        if (t.len == 0 or t.len > 200) return false;
        for (t) |ch| if (ch < 0x21 or ch > 0x7e) return false;
        return true;
    }

    /// `mime`: corpo multipart (envio de arquivos) no lugar do JSON.
    pub fn requestEx(g: *Gateway, method: [:0]const u8, path: []const u8, body: ?[]const u8, mime: ?*c.curl_mime) ?Response {
        // O motivo, o prazo e o lugar são só deste pedido: um pedido feito durante uma
        // espera não os herda.
        const audit = g.audit_reason;
        g.audit_reason = null;
        const deadline = g.deadline_ms;
        g.deadline_ms = 0;
        const context = g.context_props;
        g.context_props = null;
        const captcha_hs = g.captcha_linhas;
        g.captcha_linhas = null;
        const captcha_proprio = g.captcha_proprio;
        g.captcha_proprio = false;
        const mfa_linha = g.mfa_linha;
        g.mfa_linha = null;
        g.ultimo_pedido = .{};
        const h = g.rest orelse return null;
        if (!validToken(g.token)) {
            g.notice("token inválido", "invalid token", .{});
            return null;
        }
        var url_buf: [1400]u8 = undefined;
        const url = std.fmt.bufPrintSentinel(&url_buf, "{s}{s}", .{ if (std.mem.startsWith(u8, path, "/v9/")) enderecos.apiRaiz() else enderecos.api(), path }, 0) catch return null;
        var auth_buf: [256]u8 = undefined;
        defer std.crypto.secureZero(u8, &auth_buf);
        const auth = std.fmt.bufPrintSentinel(&auth_buf, "Authorization: {s}", .{g.token}, 0) catch return null;
        // Os cabeçalhos do cliente web.
        var super_buf: [2200]u8 = undefined;
        const super_line = identidade.superPropertiesLine(&super_buf, true) orelse return null;
        var tz_buf: [64]u8 = undefined;
        var tz_line_buf: [96]u8 = undefined;
        const tz = identidade.timezone(&tz_buf);
        // Os cookies vão só para o discord.com, e só os da conta deste token.
        const conta = identidade.contaDoToken(g.token);
        var failed_buf: [40]u8 = undefined;

        var attempt: u8 = 0;
        // Para o Inspetor: quanto este pedido esperou o rate limit antes de sair.
        var waited_ms: i64 = 0;
        while (attempt < 3) : (attempt += 1) {
            // O cliente oficial só dispara a próxima requisição quando o
            // balde do rate limit libera; fazemos o mesmo.
            const now = nowMs();
            const until = @max(g.rate_until, g.global_until);
            if (until > now) {
                // Bloqueio longo: insistir só aumenta a pena. Falha na hora e
                // quem pediu fica sabendo (a fila não trava por minutos).
                if (until - now > long_block_ms) {
                    g.noticeBlocked(until);
                    g.ultimo_pedido.bloqueio_ms = @intCast(std.math.clamp(until - now, 1, std.math.maxInt(u32)));
                    return null;
                }
                // Com prazo: a espera passaria dele, e o pedido sairia depois de a interface
                // já ter desistido.
                if (deadline != 0 and until >= deadline) return null;
                g.sleepServing(@intCast(until - now));
                waited_ms += until - now;
                if (g.stopping) return null;
            }
            if (deadline != 0 and nowMs() >= deadline) return null;

            var headers: ?*c.struct_curl_slist = null;
            headers = c.curl_slist_append(headers, auth.ptr);
            headers = c.curl_slist_append(headers, super_line.ptr);
            // Navegador só manda Content-Type quando há corpo JSON. Sem corpo,
            // o `Content-Type:` vazio impede o curl de inventar
            // `application/x-www-form-urlencoded` no POST/PUT vazio.
            if (mime == null) {
                headers = c.curl_slist_append(headers, if (body != null) "Content-Type: application/json" else "Content-Type:");
            }
            headers = c.curl_slist_append(headers, "Accept: */*");
            headers = c.curl_slist_append(headers, "Priority: u=1, i");
            headers = c.curl_slist_append(headers, "Sec-CH-UA: " ++ web.sec_ch_ua);
            headers = c.curl_slist_append(headers, "Sec-CH-UA-Mobile: ?0");
            headers = c.curl_slist_append(headers, "Sec-CH-UA-Platform: \"Windows\"");
            // Pedido da mesma origem: o Chrome só manda o Origin quando não é GET nem HEAD.
            if (!std.mem.eql(u8, method, "GET") and !std.mem.eql(u8, method, "HEAD")) headers = c.curl_slist_append(headers, "Origin: https://discord.com");
            headers = c.curl_slist_append(headers, "Referer: https://discord.com/channels/@me");
            headers = c.curl_slist_append(headers, "Sec-Fetch-Dest: empty");
            headers = c.curl_slist_append(headers, "Sec-Fetch-Mode: cors");
            headers = c.curl_slist_append(headers, "Sec-Fetch-Site: same-origin");
            headers = c.curl_slist_append(headers, "X-Debug-Options: bugReporterEnabled");
            headers = c.curl_slist_append(headers, "X-Discord-Locale: " ++ web.locale);
            headers = c.curl_slist_append(headers, "Accept-Language: " ++ web.accept_language);
            if (tz) |z| {
                if (std.fmt.bufPrintSentinel(&tz_line_buf, "X-Discord-Timezone: {s}", .{z}, 0)) |line| {
                    headers = c.curl_slist_append(headers, line.ptr);
                } else |_| {}
            }
            if (audit) |line| headers = c.curl_slist_append(headers, line.ptr);
            if (context) |line| headers = c.curl_slist_append(headers, line.ptr);
            // A repetição de um pedido que deu captcha: a resposta e o resto do desafio.
            if (captcha_hs) |hs| for (hs) |line| if (line) |l| {
                headers = c.curl_slist_append(headers, l.ptr);
            };
            // A repetição de um pedido que pediu autenticação (core/seguranca.zig).
            if (mfa_linha) |l| headers = c.curl_slist_append(headers, l.ptr);
            if (attempt > 0) {
                if (std.fmt.bufPrintSentinel(&failed_buf, "X-Failed-Requests: {d}", .{attempt}, 0)) |line| {
                    headers = c.curl_slist_append(headers, line.ptr);
                } else |_| {}
            }
            identidade.addCookies(&headers, url, conta);
            defer c.curl_slist_free_all(headers);
            var rate: RateInfo = .{ .cookie_url = url, .cookie_conta = conta };
            var resp: Response = .{ .status = 0, .body = .empty };
            // A aba Rede do Inspetor: o pedido como saiu (sem o Authorization) e, no fim, a resposta.
            var insp_resp_h: std.ArrayList(u8) = .empty;
            defer insp_resp_h.deinit(alloc);
            const insp_id = if (insp.gravando()) blk: {
                var req_h: std.ArrayList(u8) = .empty;
                defer req_h.deinit(alloc);
                insp_curl.requestHeaders(&req_h, headers, web_user_agent);
                rate.insp = &insp_resp_h;
                const shown: ?[]const u8 = if (mime != null) "(multipart: arquivos enviados)" else body;
                break :blk insp.net.begin(.api, method, url, req_h.items, shown, "gateway");
            } else 0;
            c.curl_easy_reset(h);
            sys.curlTls(h);
            // A URL é fixa (discord.com/api), mas restringir o protocolo
            // impede que um redirect ou proxy mal configurado vire http (só o
            // Discord de mentira do QA, em 127.0.0.1, fala http).
            _ = c.curl_easy_setopt(h, c.CURLOPT_PROTOCOLS_STR, enderecos.protocolosRest());
            _ = c.curl_easy_setopt(h, c.CURLOPT_REDIR_PROTOCOLS_STR, enderecos.protocolosRest());
            _ = c.curl_easy_setopt(h, c.CURLOPT_URL, url.ptr);
            _ = c.curl_easy_setopt(h, c.CURLOPT_HTTPHEADER, headers);
            _ = c.curl_easy_setopt(h, c.CURLOPT_USERAGENT, web_user_agent.ptr);
            _ = c.curl_easy_setopt(h, c.CURLOPT_CUSTOMREQUEST, method.ptr);
            _ = useProxy(h);
            _ = c.curl_easy_setopt(h, c.CURLOPT_WRITEFUNCTION, writeCb);
            _ = c.curl_easy_setopt(h, c.CURLOPT_WRITEDATA, &resp.body);
            _ = c.curl_easy_setopt(h, c.CURLOPT_HEADERFUNCTION, headerCb);
            _ = c.curl_easy_setopt(h, c.CURLOPT_HEADERDATA, &rate);
            _ = c.curl_easy_setopt(h, c.CURLOPT_TIMEOUT, @as(c_long, if (mime != null) 180 else 20));
            // Com prazo, a conexão também: sem isso uma rede travada mandaria o pedido depois dele.
            if (deadline != 0) _ = c.curl_easy_setopt(h, c.CURLOPT_CONNECTTIMEOUT_MS, @as(c_long, @intCast(std.math.clamp(deadline - nowMs(), 1, 60_000))));
            // Na ordem do Chrome (o curl, sozinho, põe "deflate, gzip, br, zstd").
            _ = c.curl_easy_setopt(h, c.CURLOPT_ACCEPT_ENCODING, sys.acceptEncoding());
            g.abortable(h);
            if (mime) |mp| {
                _ = c.curl_easy_setopt(h, c.CURLOPT_MIMEPOST, mp);
            } else if (body) |b| {
                _ = c.curl_easy_setopt(h, c.CURLOPT_POSTFIELDS, b.ptr);
                _ = c.curl_easy_setopt(h, c.CURLOPT_POSTFIELDSIZE, @as(c_long, @intCast(b.len)));
            } else if (std.mem.eql(u8, method, "PUT") or std.mem.eql(u8, method, "POST")) {
                _ = c.curl_easy_setopt(h, c.CURLOPT_POSTFIELDS, "");
                _ = c.curl_easy_setopt(h, c.CURLOPT_POSTFIELDSIZE, @as(c_long, 0));
            }
            // Daqui em diante o pedido pode chegar ao Discord, mesmo sem a resposta voltar.
            g.ultimo_pedido.saiu = true;
            const perform_rc = c.curl_easy_perform(h);
            if (insp_id != 0) {
                var e: insp.NetLog.End = .{ .attempt = attempt, .resp_headers = insp_resp_h.items, .waited_ms = @intCast(std.math.clamp(waited_ms, 0, std.math.maxInt(u32))) };
                insp_curl.endInfo(h, &e);
                if (perform_rc != c.CURLE_OK) {
                    e.failed = true;
                    e.note = std.mem.span(c.curl_easy_strerror(perform_rc));
                } else e.resp_body = resp.body.items;
                insp.net.end(insp_id, e);
            }
            if (perform_rc != c.CURLE_OK) {
                resp.body.deinit(alloc);
                // Sem o endereço ou sem a conexão: nada chegou ao Discord. As outras falhas
                // (a resposta que não veio a tempo, a conexão que caiu no meio) podem ter chegado.
                if (perform_rc == c.CURLE_COULDNT_RESOLVE_HOST or perform_rc == c.CURLE_COULDNT_RESOLVE_PROXY or perform_rc == c.CURLE_COULDNT_CONNECT) g.ultimo_pedido.saiu = false;
                g.notice("sem conexão com a API do Discord", "no connection to the Discord API", .{});
                return null;
            }
            _ = c.curl_easy_getinfo(h, c.CURLINFO_RESPONSE_CODE, &resp.status);
            // Envio de mensagem: o 429 é do canal (modo lento), não da conta. Volta
            // para quem pediu, sem segurar os outros pedidos nem tentar de novo.
            if (resp.status == 429 and g.pass_429) {
                const lim = limits_json.rateLimited(resp.body.items, rate.retry_after_ms, rate.global);
                if (!lim.global) {
                    resp.retry_ms = lim.ms;
                    return resp;
                }
            }
            applyRate(g, rate);
            // Captcha, verificação ou 401: conta e vai para o registro de depuração.
            // A verificação (40002) também vira o aviso da conta (ui/acao_conta.zig).
            if (challenge.observe(resp.status, method, path, resp.body.items) == .verification) g.emit(.{ .acao_conta = .verificar });
            // Captcha: a interface abre a janelinha (de quem pediu, ou o pedido guardado).
            g.guardarDesafio(captcha_proprio, captcha_hs != null, method, path, body, mime != null, context, &resp);
            if (debug_log.isOn()) std.log.info("api: {s} {s} -> {d}", .{ method, registro.pathOnly(path), resp.status });
            if (resp.status == 429) {
                // Rate limit: espera o que o Discord pediu e tenta de novo.
                var wait_ms: u32 = rate.retry_after_ms orelse 1000;
                if (std.json.parseFromSlice(Value, alloc, resp.body.items, .{})) |parsed| {
                    defer parsed.deinit();
                    if (j.get(parsed.value, "retry_after")) |ra| switch (ra) {
                        .float => |f| wait_ms = floatSecondsToMs(f) orelse wait_ms,
                        .integer => |i| wait_ms = floatSecondsToMs(@floatFromInt(i)) orelse wait_ms,
                        else => {},
                    };
                    if (j.get(parsed.value, "global")) |gv| {
                        if (gv == .bool and gv.bool) rate.global = true;
                    }
                } else |_| {}
                const retry_at = nowMs() + @as(i64, wait_ms) + 100;
                if (rate.global) {
                    g.global_until = @max(g.global_until, retry_at);
                } else {
                    g.rate_until = @max(g.rate_until, retry_at);
                }
                // Quem pediu não quer repetição: devolve o 429 para ele explicar.
                if (g.no_retry) return resp;
                resp.body.deinit(alloc);
                if (deadline != 0 and retry_at >= deadline) return null;
                if (wait_ms > long_block_ms) {
                    g.noticeBlocked(retry_at);
                    return null;
                }
                g.notice("o Discord pediu calma: esperando {d} ms", "Discord asked us to slow down: waiting {d} ms", .{wait_ms});
                g.sleepServing(wait_ms + 100);
                waited_ms += wait_ms + 100;
                if (g.stopping) return null;
                continue;
            }
            // 5xx passageiro: o cliente oficial tenta de novo só em leituras.
            if (resp.status >= 500 and std.mem.eql(u8, method, "GET") and attempt < 2) {
                resp.body.deinit(alloc);
                g.sleepServing(500 * (@as(u32, attempt) + 1));
                continue;
            }
            return resp;
        }
        return null;
    }

    /// Espera de rate limit a partir da qual o comando falha em vez de esperar.
    const long_block_ms = 30_000;

    fn noticeBlocked(g: *Gateway, until: i64) void {
        if (g.block_noticed == until) return;
        g.block_noticed = until;
        const mins = @max(@divFloor(until - nowMs() + 30_000, 60_000), 1);
        g.notice("o Discord bloqueou os pedidos por {d} min; tentando de novo depois disso", "Discord blocked requests for {d} min; will try again after that", .{mins});
    }

    /// Moderação (core/moderacao.zig monta o pedido). A resposta volta como
    /// `moderated`; a saída da lista vem pelo gateway (GUILD_MEMBER_REMOVE). O apelido
    /// novo de alguém aparece já, pelo membro que a resposta traz (o GUILD_MEMBER_UPDATE
    /// confirma depois).
    fn moderate(g: *Gateway, m: ev.Moderate) void {
        g.moderateEx(m, null);
    }

    /// `mfa`: a repetição depois da autenticação (o servidor exige 2FA para moderar); na
    /// primeira vez, o desafio guarda o pedido e abre a janela (net/seguranca_net.zig).
    pub fn moderateEx(g: *Gateway, m: ev.Moderate, mfa: ?[:0]const u8) void {
        var done: ev.Moderated = .{ .req = m.req, .guild = m.guild, .user = m.user, .acao = m.acao, .ok = false, .ate_s = m.ate_s };
        var esperando = false;
        defer if (!esperando) g.emit(.{ .moderated = done });
        var pb: [96]u8 = undefined;
        var bb: [moderacao.corpo_buf_len]u8 = undefined;
        const path = moderacao.caminho(&pb, m.acao, m.guild, m.user) catch return;
        const body = moderacao.corpo(&bb, m.acao, m.apagar_s, m.ate_s, m.apelido) catch return;
        var rb: [moderacao.motivo_buf_len]u8 = undefined;
        g.audit_reason = moderacao.cabecalhoMotivo(&rb, m.motivo);
        g.mfa_linha = mfa;
        var resp = g.request(moderacao.metodo(m.acao), path, body) orelse return;
        defer resp.body.deinit(alloc);
        if (mfa == null) if (seguranca.lerMfa(alloc, resp.status, resp.body.items)) |dm| {
            if (seguranca_net.guardarModeracao(g, m, dm)) {
                esperando = true;
                return;
            }
        };
        done.status = @intCast(std.math.clamp(resp.status, 0, std.math.maxInt(u16)));
        if (resp.status >= 200 and resp.status < 300) {
            done.ok = true;
            if (m.acao == .nick) g.apelidoMudou(m, resp.body.items);
            return;
        }
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        if (std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{})) |v| {
            done.code = @intCast(std.math.clamp(j.int(j.get(v, "code")) orelse 0, 0, std.math.maxInt(u32)));
        } else |_| {}
    }

    /// O apelido que mudamos: o membro da resposta vai para o Store como um
    /// GUILD_MEMBER_UPDATE; sem ele (corpo vazio ou estranho), o apelido que pedimos.
    fn apelidoMudou(g: *Gateway, m: ev.Moderate, body: []const u8) void {
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        if (std.json.parseFromSliceLeaky(Value, arena.allocator(), body, .{})) |v| {
            if (v == .object and v.object.get("nick") != null) return g.memberFace(m.guild, m.user, v);
        } else |_| {}
        const t = moderacao.apelidoLimpo(m.apelido);
        const nick: ?[]const u8 = if (t.len > 0) (alloc.dupe(u8, t) catch return) else null;
        g.emit(.{ .member_face = .{ .guild = m.guild, .user = m.user, .face = .{ .nick = nick }, .keep_avatar = true } });
    }

    /// GET /guilds/{id}/bans: quem está banido e por quê, de 1000 em 1000 pelo `after`
    /// (servidor_admin_json.zig) até a página que vem incompleta.
    fn fetchBans(g: *Gateway, req: u32, guild: Id) void {
        var out: ev.Bans = .{ .req = req, .guild = guild, .ok = false };
        defer g.emit(.{ .bans = out });
        var list: std.ArrayList(ev.Ban) = .empty;
        var after: Id = 0;
        // Teto de páginas: 100 mil banidos, e nunca um laço sem fim se o Discord repetir.
        var pages: usize = 0;
        while (pages < 100) : (pages += 1) {
            var pb: [128]u8 = undefined;
            const path = servidor_admin_json.bansPath(&pb, guild, after) orelse break;
            var resp = g.request("GET", path, null) orelse break;
            defer resp.body.deinit(alloc);
            if (resp.status != 200) break;
            var arena = std.heap.ArenaAllocator.init(alloc);
            defer arena.deinit();
            const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch break;
            const src = j.array(v);
            list.ensureUnusedCapacity(alloc, src.len) catch break;
            for (src) |bv| {
                const u = j.get(bv, "user") orelse continue;
                const uid = j.id(j.get(u, "id")) orelse continue;
                g.upsert(u);
                const why = j.str(j.get(bv, "reason")) orelse "";
                list.appendAssumeCapacity(.{ .user = uid, .motivo = if (why.len > 0) alloc.dupe(u8, why) catch "" else "" });
            }
            after = servidor_admin_json.bansProxima(src, after) orelse {
                out.ok = true;
                break;
            };
        }
        // Uma página do meio falhou: o que veio até ali não é a lista inteira.
        if (!out.ok) {
            for (list.items) |b| if (b.motivo.len > 0) alloc.free(b.motivo);
            list.deinit(alloc);
            return;
        }
        out.list = list.toOwnedSlice(alloc) catch blk: {
            for (list.items) |b| if (b.motivo.len > 0) alloc.free(b.motivo);
            list.deinit(alloc);
            out.ok = false;
            break :blk &.{};
        };
    }

    fn freeCommand(cmd: ev.Command) void {
        switch (cmd) {
            .search_messages => |s| alloc.free(s.params),
            .set_note => |n| alloc.free(n.text),
            .send_message => |m| {
                alloc.free(m.content);
                for (m.files) |f| alloc.free(f);
                if (m.files.len > 0) alloc.free(m.files);
                envio.freeFileOpts(alloc, m.file_opts);
            },
            .edit_message => |m| alloc.free(m.content),
            .gif_search => |q| alloc.free(q.query),
            .gif_favorite => |f| {
                alloc.free(f.url);
                alloc.free(f.src);
                alloc.free(f.shown);
            },
            .forward_message => |f| alloc.free(f.text),
            .folders => |f| pastas_net.free(f),
            .ack_bulk => |list| if (list.len > 0) alloc.free(list),
            .send_poll => |sp| @import("../core/polls.zig").freeDraft(alloc, sp.draft),
            .send_voice => |v| {
                alloc.free(v.path);
                alloc.free(v.wave);
            },
            .refresh_urls => |list| {
                for (list) |u| alloc.free(u);
                if (list.len > 0) alloc.free(list);
            },
            .set_activity => |sa| if (sa.activity) |a| alloc.destroy(a),
            .set_game => |sg| if (sg) |x| alloc.destroy(x),
            .set_music => |sm| if (sm) |x| alloc.destroy(x),
            .interaction => |ic| interaction.freeCmd(alloc, ic),
            .create_thread => |m| alloc.free(m.name),
            .edit_thread => |e| if (e.name) |n| alloc.free(n),
            .moderate => |m| m.free(alloc),
            .captcha_retry => |r| r.deinit(alloc),
            .edit_place => |e| freeEdit(e),
            .conta => |cc| cc.deinit(alloc),
            .seguranca => |sc| sc.deinit(alloc),
            .servidor => |sc| servidor.freeCmd(alloc, sc),
            .voz_eventos => |vc| vc.deinit(),
            .create_post => |m| {
                alloc.free(m.name);
                alloc.free(m.content);
                alloc.free(m.tags);
            },
            .entrada => |e| entrada.freeCmd(alloc, e),
            .emoji_fav => |e| emoji_fav.freeCmd(alloc, e),
            .denuncia => |e| denuncia.freeCmd(alloc, e),
            .extras => |x| @import("../core/extras.zig").freeCmd(alloc, x),
            else => {},
        }
    }

    fn shrinkGifs(items: []types.Gif, n: usize) []types.Gif {
        if (n == items.len) return items;
        return alloc.realloc(items, n) catch items[0..n];
    }

    fn freeEdit(e: ev.EditPlace) void {
        if (e.name) |t| alloc.free(t);
        if (e.description) |t| alloc.free(t);
        for ([_]ev.ImageChange{ e.icon, e.banner }) |ch| switch (ch) {
            .path => |p| alloc.free(p),
            else => {},
        };
    }

    /// Uma imagem no corpo do PATCH: o `data:` URI, ou null para remover.
    fn writeImage(b: *std.ArrayList(u8), key: []const u8, change: ev.ImageChange) !void {
        switch (change) {
            .keep => return,
            .remove => {
                try fieldStart(b, key);
                try b.appendSlice(alloc, "null");
            },
            .path => |path| {
                const mime = image_uri.mimeOf(path) orelse return error.BadImage;
                const bytes = try readFile(path, image_uri.max_bytes);
                defer alloc.free(bytes);
                const uri = try image_uri.encode(alloc, mime, bytes);
                defer alloc.free(uri);
                try fieldStart(b, key);
                try j.writeString(b, alloc, uri);
            },
        }
    }

    fn fieldStart(b: *std.ArrayList(u8), key: []const u8) !void {
        if (b.items.len > 1) try b.append(alloc, ',');
        try b.print(alloc, "\"{s}\":", .{key});
    }

    fn editBody(b: *std.ArrayList(u8), e: ev.EditPlace) !void {
        try b.append(alloc, '{');
        if (e.name) |t| {
            try fieldStart(b, "name");
            if (e.group and t.len == 0) try b.appendSlice(alloc, "null") else try j.writeString(b, alloc, t);
        }
        if (e.description) |t| {
            try fieldStart(b, "description");
            try j.writeString(b, alloc, t);
        }
        try writeImage(b, "icon", e.icon);
        try writeImage(b, "banner", e.banner);
        try b.append(alloc, '}');
    }

    fn readFile(path: [:0]const u8, max: u64) ![]u8 {
        var size: usize = 0;
        const data = c.SDL_LoadFile(path.ptr, &size) orelse return error.ReadFailed;
        defer c.SDL_free(data);
        if (size > max) return error.TooBig;
        const bytes: [*]const u8 = @ptrCast(data);
        return alloc.dupe(u8, bytes[0..size]);
    }

    /// FrecencyUserSettings (GIFs favoritos, emojis recentes…) como estão agora na conta,
    /// já decodificado do base64. null = não veio.
    fn frecency(g: *Gateway, a: std.mem.Allocator) ?[]u8 {
        var resp = g.request("GET", "/users/@me/settings-proto/2", null) orelse return null;
        defer resp.body.deinit(alloc);
        if (resp.status != 200) return null;
        const v = std.json.parseFromSliceLeaky(Value, a, resp.body.items, .{}) catch return null;
        return decodeSettings(a, j.str(j.get(v, "settings")) orelse return null);
    }

    fn decodeSettings(a: std.mem.Allocator, b64: []const u8) ?[]u8 {
        const dec = std.base64.standard.Decoder;
        const raw = a.alloc(u8, dec.calcSizeForSlice(b64) catch return null) catch return null;
        dec.decode(raw, b64) catch return null;
        return raw;
    }

    /// A lista de favoritos de `raw` para a tela (`gifs` com `favorites`).
    fn emitFavorites(g: *Gateway, req: u32, raw: []const u8) void {
        const failed: ev.Event = .{ .gifs = .{ .req = req, .favorites = true, .ok = false } };
        const favs = @import("../core/gif_favorites.zig").parse(alloc, raw) catch return g.emit(failed);
        defer alloc.free(favs);
        const items = alloc.alloc(types.Gif, favs.len) catch return g.emit(failed);
        for (favs, items) |f, *it| {
            // Vídeo do Tenor: o app desenha a versão WebP dele. O tamanho dá a altura do GIF
            // no seletor.
            var wb: [512]u8 = undefined;
            it.* = .{
                .url = dupe(f.url),
                .src = dupe(media_url.gifFromVideo(&wb, f.src) orelse f.src),
                .width = @intCast(@min(f.width, 65535)),
                .height = @intCast(@min(f.height, 65535)),
            };
        }
        g.emit(.{ .gifs = .{ .req = req, .favorites = true, .items = items } });
    }

    /// Estrelas de GIF que chegaram nesta volta do laço: gravadas juntas no fim dela
    /// (`flushFavorites`), na ordem dos cliques. Cada gravação é um GET e um PATCH; as
    /// estrelas clicadas enquanto uma gravação anda vão todas na próxima.
    fn queueFavorite(g: *Gateway, f: ev.GifFavorite) void {
        g.fav_batch.append(alloc, f) catch g.dropCommand(.{ .gif_favorite = f });
    }

    fn flushFavorites(g: *Gateway) void {
        if (g.fav_batch.items.len == 0) return;
        defer {
            for (g.fav_batch.items) |f| freeCommand(.{ .gif_favorite = f });
            g.fav_batch.clearRetainingCapacity();
        }
        g.gifFavorites(g.fav_batch.items);
    }

    /// Sem conexão de vez: quem espera a lista fica sabendo.
    fn dropFavorites(g: *Gateway) void {
        for (g.fav_batch.items) |f| g.dropCommand(.{ .gif_favorite = f });
        g.fav_batch.clearRetainingCapacity();
    }

    /// Estrelas de GIF: sempre uma cópia nova das configurações (outro aparelho pode ter
    /// mudado algo) e só os favoritos vão no PATCH, com a versão lida. Se outro aparelho
    /// gravou no meio, o Discord recusa em vez de voltar a mudança dele, e as estrelas são
    /// aplicadas de novo sobre o que ficou lá (uma vez). Dando errado, a lista volta ao que
    /// está na conta.
    fn gifFavorites(g: *Gateway, batch: []const ev.GifFavorite) void {
        const gf = @import("../core/gif_favorites.zig");
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const a = arena.allocator();
        // A resposta vai com o pedido mais novo: a tela ignora as dos anteriores.
        const req = batch[batch.len - 1].req;
        const changes = a.alloc(gf.Change, batch.len) catch return g.emit(.{ .gifs = .{ .req = req, .favorites = true, .ok = false } });
        for (changes, batch) |*ch, f| {
            ch.* = if (f.add) .{ .add = .{ .url = f.url, .src = f.src, .width = f.width, .height = f.height, .format = if (f.video) .video else .image } } else .{ .remove = f.url };
        }
        var tries: u8 = 0;
        while (true) : (tries += 1) {
            const raw = g.frecency(a) orelse {
                g.notice("não deu para salvar o GIF favorito", "couldn't save the favorite GIF", .{});
                return g.emit(.{ .gifs = .{ .req = req, .favorites = true, .ok = false } });
            };
            const out = gf.editAll(a, raw, changes) catch {
                g.notice("{s}: as configurações da conta vieram num formato que o app não entende", "{s}: the account settings came in a format the app doesn't understand", .{i18n.tr("não deu para salvar o GIF favorito", "couldn't save the favorite GIF")});
                return g.emitFavorites(req, raw);
            } orelse return g.emitFavorites(req, raw);
            // Sem a versão (o formato mudou), o corpo vai sem ela.
            const version = status_proto.dataVersion(raw) catch null;
            const body = gf.patchBody(a, out, version) catch return g.emitFavorites(req, raw);
            var resp = g.request("PATCH", "/users/@me/settings-proto/2", body) orelse {
                g.notice("não deu para salvar o GIF favorito", "couldn't save the favorite GIF", .{});
                return g.emitFavorites(req, raw);
            };
            defer resp.body.deinit(alloc);
            if (resp.status >= 300) {
                g.noticeHttp(i18n.tr("não deu para salvar o GIF favorito", "couldn't save the favorite GIF"), &resp);
                return g.emitFavorites(req, raw);
            }
            const v = std.json.parseFromSliceLeaky(Value, a, resp.body.items, .{}) catch null;
            const stale = if (v) |x| if (j.get(x, "out_of_date")) |o| o == .bool and o.bool else false else false;
            if (stale) {
                // Outro aparelho gravou entre o GET e o PATCH: lê de novo e refaz as estrelas.
                if (tries == 0) continue;
                g.notice("as configurações mudaram em outro aparelho: tente de novo", "the settings changed on another device: try again", .{});
                return g.emitFavorites(req, g.frecency(a) orelse raw);
            }
            // A resposta traz o arquivo como ficou; sem ele, vale o que foi mandado.
            const saved = if (v) |x| if (j.str(j.get(x, "settings"))) |st| decodeSettings(a, st) else null else null;
            return g.emitFavorites(req, saved orelse out);
        }
    }

    /// Denunciar uma mensagem (core/denuncia.zig): o menu de denúncia de mensagens do
    /// Discord e o envio do caminho escolhido. Só de um clique na janela da denúncia.
    fn denunciar(g: *Gateway, cmd: denuncia.Cmd) void {
        switch (cmd) {
            .menu => |req| {
                var resp = g.request("GET", "/reporting/menu/message", null) orelse return g.emit(.{ .denuncia = denuncia.dropped(cmd) });
                if (resp.status != 200 or resp.body.items.len == 0) {
                    resp.body.deinit(alloc);
                    return g.emit(.{ .denuncia = denuncia.dropped(cmd) });
                }
                const body = resp.body.toOwnedSlice(alloc) catch {
                    resp.body.deinit(alloc);
                    return g.emit(.{ .denuncia = denuncia.dropped(cmd) });
                };
                g.emit(.{ .denuncia = .{ .menu = .{ .req = req, .status = .ok, .body = body } } });
            },
            .enviar => |e| {
                var resp = g.request("POST", "/reporting/message", e.body) orelse return g.emit(.{ .denuncia = denuncia.dropped(cmd) });
                defer resp.body.deinit(alloc);
                if (resp.status < 300) return g.emit(.{ .denuncia = .{ .enviado = .{ .req = e.req, .status = .ok, .http = @intCast(resp.status) } } });
                // O porquê do Discord (e-mail não verificado, denúncia repetida…).
                var arena = std.heap.ArenaAllocator.init(alloc);
                defer arena.deinit();
                var motivo: []const u8 = "";
                if (std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{})) |root| {
                    if (j.str(j.get(root, "message"))) |msg| motivo = alloc.dupe(u8, msg[0..@min(msg.len, 300)]) catch "";
                } else |_| {}
                g.emit(.{ .denuncia = .{ .enviado = .{ .req = e.req, .status = .failed, .http = @intCast(@min(resp.status, 999)), .motivo = motivo } } });
            },
        }
    }

    /// Emojis favoritos: como as estrelas dos GIFs, sempre uma cópia nova das configurações
    /// (outro aparelho pode ter mudado algo), só a lista no PATCH, com a versão lida, e uma
    /// segunda volta se outro aparelho gravou no meio. A resposta é a lista como ficou (ou
    /// como está na conta, se não deu para gravar).
    fn emojiFavorites(g: *Gateway, cmd: emoji_fav.Cmd) void {
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const a = arena.allocator();
        const req = emoji_fav.reqOf(cmd);
        const failed: ev.Event = .{ .emoji_favs = .{ .req = req, .ok = false } };
        const set = switch (cmd) {
            .fetch => {
                const raw = g.frecency(a) orelse return g.emit(failed);
                return g.emit(.{ .emoji_favs = emoji_fav.listaOf(alloc, req, raw) });
            },
            .set => |x| x,
        };
        const what = i18n.tr("não deu para salvar o emoji favorito", "couldn't save the favorite emoji");
        var tries: u8 = 0;
        while (true) : (tries += 1) {
            const raw = g.frecency(a) orelse {
                g.notice("{s}", "{s}", .{what});
                return g.emit(failed);
            };
            const out = emoji_fav.edit(a, raw, if (set.add) .{ .add = set.key } else .{ .remove = set.key }) catch {
                g.notice("{s}: as configurações da conta vieram num formato que o app não entende", "{s}: the account settings came in a format the app doesn't understand", .{what});
                return g.emit(.{ .emoji_favs = emoji_fav.listaOf(alloc, req, raw) });
            } orelse return g.emit(.{ .emoji_favs = emoji_fav.listaOf(alloc, req, raw) });
            const version = status_proto.dataVersion(raw) catch null;
            const body = emoji_fav.patchBody(a, out, version) catch return g.emit(.{ .emoji_favs = emoji_fav.listaOf(alloc, req, raw) });
            var resp = g.request("PATCH", "/users/@me/settings-proto/2", body) orelse {
                g.notice("{s}", "{s}", .{what});
                return g.emit(.{ .emoji_favs = emoji_fav.listaOf(alloc, req, raw) });
            };
            defer resp.body.deinit(alloc);
            if (resp.status >= 300) {
                g.noticeHttp(what, &resp);
                return g.emit(.{ .emoji_favs = emoji_fav.listaOf(alloc, req, raw) });
            }
            const v = std.json.parseFromSliceLeaky(Value, a, resp.body.items, .{}) catch null;
            const stale = if (v) |x| if (j.get(x, "out_of_date")) |o| o == .bool and o.bool else false else false;
            if (stale) {
                if (tries == 0) continue;
                g.notice("as configurações mudaram em outro aparelho: tente de novo", "the settings changed on another device: try again", .{});
                return g.emit(.{ .emoji_favs = emoji_fav.listaOf(alloc, req, g.frecency(a) orelse raw) });
            }
            const saved = if (v) |x| if (j.str(j.get(x, "settings"))) |st| decodeSettings(a, st) else null else null;
            return g.emit(.{ .emoji_favs = emoji_fav.listaOf(alloc, req, saved orelse out) });
        }
    }

    /// PATCH /guilds/{id} ou /channels/{id} (grupo). A tela muda quando o
    /// gateway avisa (GUILD_UPDATE, CHANNEL_UPDATE), como em outro cliente.
    fn editPlace(g: *Gateway, e: ev.EditPlace) void {
        var b: std.ArrayList(u8) = .empty;
        defer b.deinit(alloc);
        editBody(&b, e) catch return g.notice("não consegui ler a imagem", "couldn't read the image", .{});
        var path_buf: [64]u8 = undefined;
        const path = (if (e.group) std.fmt.bufPrint(&path_buf, "/channels/{d}", .{e.id}) else std.fmt.bufPrint(&path_buf, "/guilds/{d}", .{e.id})) catch return;
        var resp = g.request("PATCH", path, b.items) orelse return g.notice("sem conexão: não salvou", "no connection: not saved", .{});
        defer resp.body.deinit(alloc);
        if (resp.status >= 300) return g.noticeHttp(if (e.group) i18n.tr("não foi possível editar o grupo", "couldn't edit the group") else i18n.tr("não foi possível editar o servidor", "couldn't edit the server"), &resp);
        g.notice("salvo ✓", "saved ✓", .{});
    }

    /// Pedido de mensagem ou grupo: um pedido por clique. Dando certo, a lista
    /// muda na hora; o evento que o gateway manda depois repete o mesmo.
    fn runSocial(g: *Gateway, s: ev.Social) void {
        var path_buf: [96]u8 = undefined;
        const rq = social.build(&path_buf, s) orelse return;
        var resp = g.request(rq.method, rq.path, rq.body) orelse return g.notice("sem conexão: nada mudou", "no connection: nothing changed", .{});
        defer resp.body.deinit(alloc);
        if (resp.status >= 300) return g.noticeHttp(social.failText(s), &resp);
        switch (s) {
            // A resposta é a DM já aceita; sem os participantes, fica para o CHANNEL_UPDATE.
            .accept_request => {
                var arena = std.heap.ArenaAllocator.init(alloc);
                defer arena.deinit();
                const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return;
                const ch = (g.channelValue(v, 0) catch null) orelse return;
                if (ch.recipient != 0 or ch.group) return g.emit(.{ .channel_upsert = ch });
                alloc.free(ch.name);
                alloc.free(ch.topic);
            },
            .reject_request, .leave_group => |id| g.emit(.{ .channel_delete = id }),
            .add_member => |m| g.emit(.{ .recipient = .{ .channel = m.channel, .user = m.user, .add = true } }),
            .remove_member => |m| g.emit(.{ .recipient = .{ .channel = m.channel, .user = m.user, .add = false } }),
        }
    }

    /// POST /channels/{id}/messages/{mid}/ack, como o cliente oficial. Falha
    /// não incomoda ninguém: a próxima leitura confirma de novo.
    fn sendAck(g: *Gateway, channel: Id, msg_id: Id, last_viewed: u32) void {
        var path_buf: [96]u8 = undefined;
        var body_buf: [64]u8 = undefined;
        const path = std.fmt.bufPrint(&path_buf, "/channels/{d}/messages/{d}/ack", .{ channel, msg_id }) catch return;
        const body = std.fmt.bufPrint(&body_buf, "{{\"token\":null,\"last_viewed\":{d}}}", .{last_viewed}) catch return;
        var resp = g.request("POST", path, body) orelse return;
        resp.body.deinit(alloc);
    }

    fn flushAcks(g: *Gateway) void {
        while (g.acks.take(nowMs())) |a| {
            g.sendAck(a.channel, a.message, a.last_viewed);
            if (g.stopping) return;
        }
    }

    /// O app está fechando: o que ainda esperava a vez vai agora, sem demorar
    /// a sair (senão, ao abrir, o que foi lido voltaria como não lido).
    fn flushAcksOnExit(g: *Gateway) void {
        g.flush_until = nowMs() + 1500;
        defer g.flush_until = 0;
        while (g.acks.takeAny()) |a| {
            if (nowMs() > g.flush_until) return;
            g.sendAck(a.channel, a.message, a.last_viewed);
        }
    }

    /// Mudo/surdo de um objeto voice state do Discord.
    fn voiceFlagsOf(vs: Value) ev.VoiceFlags {
        const on = struct {
            fn f(o: Value, key: []const u8) bool {
                const b = j.get(o, key) orelse return false;
                return b == .bool and b.bool;
            }
        }.f;
        return .{
            .self_mute = on(vs, "self_mute"),
            .self_deaf = on(vs, "self_deaf"),
            .mute = on(vs, "mute"),
            .deaf = on(vs, "deaf"),
            .suppress = on(vs, "suppress"),
            .self_stream = on(vs, "self_stream"),
            .self_video = on(vs, "self_video"),
            .hand = voz_eventos_json.maoLevantada(vs),
        };
    }

    /// Quem já está na call ao conectar: a lista vai no READY/GUILD_CREATE e
    /// o mudo/surdo logo depois (só de quem tem algum).
    fn emitVoiceFlags(g: *Gateway, states: []const Value) void {
        for (states) |vs| {
            const uid = j.id(j.get(vs, "user_id")) orelse continue;
            if (j.id(j.get(vs, "channel_id")) == null) continue;
            const flags = voiceFlagsOf(vs);
            if (flags.worthSending()) g.emit(.{ .voice_member_flags = .{ .user = uid, .flags = flags } });
        }
    }

    /// Op 4 do gateway principal: entra/sai do canal de voz (numa DM ou
    /// grupo, `guild_id` vai null).
    fn sendVoiceState(g: *Gateway, channel: ?Id) void {
        const f = call_json.noFio(g.voice_mute, g.voice_deaf, g.voice_fake_mute, g.voice_fake_deaf);
        g.queueOp(.{ .voice = .{ .guild = g.voice_guild, .channel = channel, .mute = f.mute, .deaf = f.deaf, .video = g.voice_video and channel != null } });
    }

    /// Mudo/surdo (de verdade e falso) que o app mandou: a conexão de voz obedece na hora.
    fn applyVoiceFlags(g: *Gateway, f: @FieldType(ev.Command, "voice_flags")) void {
        g.voice_mute = f.mute;
        g.voice_deaf = f.deaf;
        g.voice_fake_mute = f.fake_mute;
        g.voice_fake_deaf = f.fake_deaf;
        if (g.voice) |vc| vc.setFlags(f.mute, f.deaf);
    }

    /// O gateway de voz só abre quando já temos endpoint, token e session_id.
    fn tryStartVoice(g: *Gateway) void {
        // Navegador: sem voz (e sem rede), então a conexão de voz fica fora do wasm.
        if (sys.web) return;
        if (g.voice != null or g.voice_channel == 0 or g.me == 0) return;
        if (g.voice_endpoint_len == 0 or g.voice_token_len == 0 or g.voice_session_len == 0) return;
        const vc = alloc.create(voice_mod.Voice) catch return;
        vc.* = voice_mod.Voice.init(
            g.sink,
            g.voice_guild,
            g.voice_channel,
            g.me,
            g.voice_endpoint[0..g.voice_endpoint_len],
            g.voice_token[0..g.voice_token_len],
            g.voice_session[0..g.voice_session_len],
            g.voice_mute,
            g.voice_deaf,
        );
        var it = g.voice_volumes.iterator();
        while (it.next()) |kv| vc.setVolume(kv.key_ptr.*, kv.value_ptr.*);
        var dit = g.voice_dsp.iterator();
        while (dit.next()) |kv| vc.setDsp(kv.key_ptr.*, kv.value_ptr.*);
        vc.camera.store(g.voice_video, .release);
        vc.start() catch {
            vc.deinit();
            alloc.destroy(vc);
            g.emit(.{ .voice_status = .{ .status = .disconnected, .channel = g.voice_channel } });
            return;
        };
        g.voice = vc;
        g.voice_wait_until = 0;
    }

    /// Para a thread de voz mas guarda o que precisa para abrir de novo.
    fn killVoice(g: *Gateway) void {
        if (g.voice) |vc| {
            vc.stop();
            vc.deinit();
            alloc.destroy(vc);
            g.voice = null;
        }
    }

    /// Recolhe a thread de voz que terminou sozinha. Movido (4014/4022): espera
    /// o servidor novo por alguns segundos; se não vier, avisa que caiu (ou pede
    /// o canal de novo, uma vez, se a queda foi logo depois de sermos movidos).
    fn voiceTick(g: *Gateway) void {
        transmissao_net.tick(g);
        if (g.voice) |vc| {
            // A conexão nova já abriu: a partir daqui uma queda não é mais a troca
            // de canal que nos trouxe aqui (não pode pedir o canal de novo à toa).
            if (vc.isReady()) g.voice_moved.clear();
            switch (vc.ended.load(.acquire)) {
                .running => return,
                .moved => {
                    g.killVoice();
                    // 4014/4022 invalidam o endpoint e o token antigos: o servidor
                    // novo (se houver) vem pelo VOICE_SERVER_UPDATE. Reusar os velhos
                    // só dava 4006.
                    g.voice_endpoint_len = 0;
                    std.crypto.secureZero(u8, &g.voice_token);
                    g.voice_token_len = 0;
                    if (g.voice_wait_until == 0) g.voice_wait_until = nowMs() + 5000;
                },
                .fatal => {
                    if (vc.caiu_rede.load(.acquire)) {
                        // O pedido do canal precisa do gateway de pé: espera ele voltar (numa
                        // sessão nova, o READY já entra na call de novo).
                        if (!g.ws_ready) return;
                        g.voz_volta.caiu(nowMs());
                    }
                    g.killVoice();
                    g.voice_wait_until = 0;
                    g.voiceLost();
                },
                .stopped => {
                    g.killVoice();
                    g.voice_wait_until = 0;
                },
            }
        }
        if (g.voice_wait_until != 0 and g.ws_ready and nowMs() >= g.voice_wait_until) {
            g.voice_wait_until = 0;
            if (g.voice == null and g.voice_channel != 0) {
                g.voice_endpoint_len = 0;
                std.crypto.secureZero(u8, &g.voice_token);
                g.voice_token_len = 0;
                g.voiceLost();
            }
        }
    }

    /// A voz terminou de vez. Logo depois de alguém nos mover, pede o canal
    /// novo de novo (op 4) e espera o VOICE_SERVER_UPDATE que vem em resposta;
    /// caindo por causa da rede, também (algumas vezes). Senão avisa o app, que sai da call.
    fn voiceLost(g: *Gateway) void {
        if (g.voice_channel != 0 and g.me != 0 and (g.voice_moved.takeRejoin(nowMs()) or g.voz_volta.pede(nowMs()))) {
            std.log.info("voz: caiu com a rede ou logo depois de sermos movidos; pedindo o canal de novo", .{});
            g.voice_endpoint_len = 0;
            std.crypto.secureZero(u8, &g.voice_token);
            g.voice_token_len = 0;
            g.sendVoiceState(g.voice_channel);
            g.voice_wait_until = nowMs() + 8000;
            g.emit(.{ .voice_status = .{ .status = .connecting, .channel = g.voice_channel } });
            return;
        }
        g.emit(.{ .voice_status = .{ .status = .disconnected, .channel = g.voice_channel } });
    }

    fn stopVoice(g: *Gateway) void {
        // A transmissão que estávamos vendo é desta call: acaba junto.
        transmissao_net.saiuDaCall(g);
        g.killVoice();
        g.voice_wait_until = 0;
        g.voice_moved.clear();
        std.crypto.secureZero(u8, &g.voice_token);
        std.crypto.secureZero(u8, &g.voice_session);
        g.voice_token_len = 0;
        g.voice_session_len = 0;
        g.voice_endpoint_len = 0;
    }

    fn execute(g: *Gateway, cmd: ev.Command) void {
        // Grava no fim da volta do laço, junto com as outras estrelas que chegaram.
        if (cmd == .gif_favorite) return g.queueFavorite(cmd.gif_favorite);
        // Ausente sozinho (app_ausente.zig): vale até desconectado, para o IDENTIFY.
        if (cmd == .set_away) return conta_net.setAway(g, cmd.set_away);
        if (!g.ws_ready and usesGateway(cmd)) {
            // Rich Presence e jogo aberto: só o mais novo de cada espera a conexão voltar.
            if (cmd == .set_activity or cmd == .set_game or cmd == .set_music) g.dropHeld(cmd);
            // Mudo/surdo: só o op 4 espera. A conexão de voz já obedece (a thread dela também
            // lê os botões do app em voz_audio.sh), e o op 4 do READY sai com eles.
            if (cmd == .voice_flags) g.applyVoiceFlags(cmd.voice_flags);
            g.held.append(alloc, cmd) catch freeCommand(cmd);
            return;
        }
        defer freeCommand(cmd);
        var path_buf: [256]u8 = undefined;
        switch (cmd) {
            .interaction => |ic| g.interact(ic),
            .fetch_history => |fh| {
                const ch = fh.channel;
                const path = std.fmt.bufPrint(&path_buf, "/channels/{d}/messages?limit=50", .{ch}) catch return;
                var resp = g.request("GET", path, null) orelse return g.emit(.{ .history = .{ .channel = ch, .messages = &.{} } });
                defer resp.body.deinit(alloc);
                if (resp.status != 200) {
                    if (resp.status == 403) {
                        g.notice("sem permissão para ler esse canal", "you don't have permission to read this channel", .{});
                    } else if (resp.status != 404) {
                        g.noticeHttp(i18n.tr("não consegui carregar o histórico", "couldn't load the history"), &resp);
                    }
                    return g.emit(.{ .history = .{ .channel = ch, .messages = &.{} } });
                }
                g.history(ch, resp.body.items, .latest, fh.members) catch g.emit(.{ .history = .{ .channel = ch, .messages = &.{} } });
            },
            .search_messages => |s| {
                const failed: ev.Event = .{ .search_results = .{ .req = s.req, .status = .failed } };
                var search_path: [1200]u8 = undefined;
                // Em todas as DMs e grupos: as abas, com a consulta no corpo.
                const all_dms = s.guild == 0 and s.channel == 0;
                const path = (if (all_dms)
                    std.fmt.bufPrint(&search_path, "/v9/users/@me/messages/search/tabs", .{})
                else if (s.guild != 0)
                    std.fmt.bufPrint(&search_path, "/v9/guilds/{d}/messages/search?{s}", .{ s.guild, s.params })
                else
                    std.fmt.bufPrint(&search_path, "/v9/channels/{d}/messages/search?{s}", .{ s.channel, s.params })) catch return g.emit(failed);
                // Quem cuida do próprio ritmo (core/busca_pessoa.zig, a busca enquanto digita)
                // recebe o 429 de volta na hora: sem esperar e repetir aqui, sem o aviso e sem
                // segurar os outros pedidos (o limite da busca é só dela).
                g.no_retry = s.paced;
                g.pass_429 = s.paced;
                var resp = (if (all_dms) g.request("POST", path, s.params) else g.request("GET", path, null)) orelse {
                    g.no_retry = false;
                    g.pass_429 = false;
                    return g.emit(failed);
                };
                g.no_retry = false;
                g.pass_429 = false;
                defer resp.body.deinit(alloc);
                if (resp.status == 429) {
                    const lim = limits_json.rateLimited(resp.body.items, null, false);
                    return g.emit(.{ .search_results = .{ .req = s.req, .status = .rate_limited, .retry_ms = lim.ms } });
                }
                if (resp.status == 403) return g.emit(.{ .search_results = .{ .req = s.req, .status = .forbidden } });
                if (resp.status != 200 and resp.status != 202) {
                    g.noticeHttp(i18n.tr("não consegui buscar no Discord", "couldn't search Discord"), &resp);
                    return g.emit(failed);
                }
                g.searchResults(s.req, s.guild, &resp) catch g.emit(failed);
            },
            .fetch_older => |o| {
                const path = std.fmt.bufPrint(&path_buf, "/channels/{d}/messages?before={d}&limit=50", .{ o.channel, o.before }) catch return;
                // Falha não é "acabou o histórico": `more` fica ligado (ver Store).
                const none: ev.Event = .{ .history = .{ .channel = o.channel, .messages = &.{}, .older = true } };
                var resp = g.request("GET", path, null) orelse return g.emit(none);
                defer resp.body.deinit(alloc);
                if (resp.status != 200) return g.emit(none);
                g.history(o.channel, resp.body.items, .older, o.members) catch g.emit(none);
            },
            .fetch_around => |o| {
                const path = std.fmt.bufPrint(&path_buf, "/channels/{d}/messages?around={d}&limit=50", .{ o.channel, o.id }) catch return;
                const none: ev.Event = .{ .history = .{ .channel = o.channel, .messages = &.{}, .around = true } };
                var resp = g.request("GET", path, null) orelse return g.emit(none);
                defer resp.body.deinit(alloc);
                if (resp.status != 200) return g.emit(none);
                g.history(o.channel, resp.body.items, .around, o.members) catch g.emit(none);
            },
            .fetch_newer => |o| {
                const path = std.fmt.bufPrint(&path_buf, "/channels/{d}/messages?after={d}&limit=50", .{ o.channel, o.after }) catch return;
                const none: ev.Event = .{ .history = .{ .channel = o.channel, .messages = &.{}, .newer = true } };
                var resp = g.request("GET", path, null) orelse return g.emit(none);
                defer resp.body.deinit(alloc);
                if (resp.status != 200) return g.emit(none);
                g.history(o.channel, resp.body.items, .newer, o.members) catch g.emit(none);
            },
            .ack => |a| {
                if (!a.manual) return g.acks.push(alloc, .{ .channel = a.channel, .message = a.message, .last_viewed = a.last_viewed });
                // "Marcar como não lida" sai na hora, e o que esperava a vez não
                // pode passar por cima dele.
                g.acks.cancel(alloc, a.channel, nowMs());
                const path = std.fmt.bufPrint(&path_buf, "/channels/{d}/messages/{d}/ack", .{ a.channel, a.message }) catch return;
                var b: [64]u8 = undefined;
                const body = std.fmt.bufPrint(&b, "{{\"manual\":true,\"mention_count\":{d}}}", .{a.mentions}) catch return;
                var resp = g.request("POST", path, body) orelse return;
                defer resp.body.deinit(alloc);
                if (resp.status >= 300) g.noticeHttp(i18n.tr("não deu para marcar como não lida", "couldn't mark as unread"), &resp);
            },
            .ack_bulk => |list| {
                for (list) |e| g.acks.cancel(alloc, e[0], nowMs());
                // O cliente oficial manda de 100 em 100 (net/read_state_json.zig).
                for (0..read_json.ackBulkRequests(list.len)) |k| {
                    var b: std.ArrayList(u8) = .empty;
                    defer b.deinit(alloc);
                    read_json.ackBulkBody(&b, alloc, list, k) catch return;
                    var resp = g.request("POST", "/read-states/ack-bulk", b.items) orelse return;
                    defer resp.body.deinit(alloc);
                    if (@import("../core/store.zig").read_debug) std.log.info("leitura: ack-bulk de {d} canais respondeu HTTP {d}", .{ @min(read_json.ack_bulk_chunk, list.len - k * read_json.ack_bulk_chunk), resp.status });
                    if (resp.status >= 300) return g.noticeHttp(i18n.tr("não deu para marcar como lido", "couldn't mark as read"), &resp);
                    if (g.stopping) return;
                }
            },
            .fetch_pins => |ch| {
                // O caminho atual (o /channels/{id}/pins está marcado como obsoleto).
                const path = envio_json.pinsPath(&path_buf, ch, "");
                const none: ev.Event = .{ .pins = .{ .channel = ch, .messages = &.{}, .ok = false } };
                var resp = g.request("GET", path, null) orelse return g.emit(none);
                defer resp.body.deinit(alloc);
                if (resp.status != 200) return g.emit(none);
                g.pinList(ch, resp.body.items, false) catch g.emit(none);
            },
            .fetch_more_pins => |mp| {
                const path = envio_json.pinsPath(&path_buf, mp.channel, mp.before.slice());
                const none: ev.Event = .{ .pins = .{ .channel = mp.channel, .messages = &.{}, .ok = false, .older = true } };
                var resp = g.request("GET", path, null) orelse return g.emit(none);
                defer resp.body.deinit(alloc);
                if (resp.status != 200) {
                    g.noticeHttp(i18n.tr("não consegui carregar mais fixadas", "couldn't load more pinned messages"), &resp);
                    return g.emit(none);
                }
                g.pinList(mp.channel, resp.body.items, true) catch g.emit(none);
            },
            .poll_vote => |pv| {
                var body_buf: [160]u8 = undefined;
                const body = envio_json.pollVoteBody(&body_buf, pv.answers[0..@min(pv.n, pv.answers.len)]);
                const path = std.fmt.bufPrint(&path_buf, "/channels/{d}/polls/{d}/answers/@me", .{ pv.channel, pv.id }) catch return;
                var resp = g.request("PUT", path, body) orelse return g.notice("sem conexão: o voto não foi", "no connection: the vote didn't go through", .{});
                defer resp.body.deinit(alloc);
                // Os votos mudam quando o gateway confirma (MESSAGE_POLL_VOTE_*).
                if (resp.status >= 300) g.noticeHttp(if (pv.n == 0) i18n.tr("não deu para tirar o voto", "couldn't remove the vote") else i18n.tr("não deu para votar", "couldn't vote"), &resp);
            },
            .send_poll => |sp| {
                var b: std.ArrayList(u8) = .empty;
                defer b.deinit(alloc);
                envio_json.pollBody(&b, alloc, sp.draft, sp.nonce) catch return;
                const path = std.fmt.bufPrint(&path_buf, "/channels/{d}/messages", .{sp.channel}) catch return;
                // A enquete chega pelo gateway (MESSAGE_CREATE), como as outras mensagens; o
                // modo lento volta para cá, como no envio de texto.
                g.pass_429 = true;
                const got = g.request("POST", path, b.items);
                g.pass_429 = false;
                var resp = got orelse return g.notice("sem conexão: a enquete não foi", "no connection: the poll wasn't sent", .{});
                defer resp.body.deinit(alloc);
                if (resp.status == 429) {
                    g.notice("a enquete não foi enviada", "the poll wasn't sent", .{});
                    return g.emit(.{ .send_cooldown = .{ .channel = sp.channel, .ms = resp.retry_ms } });
                }
                if (resp.status >= 300) g.noticeHttp(i18n.tr("não deu para criar a enquete", "couldn't create the poll"), &resp);
            },
            .end_poll => |ep| {
                var pb: [96]u8 = undefined;
                const path = envio_json.pollExpirePath(&pb, ep.channel, ep.id);
                var resp = g.request("POST", path, null) orelse return g.notice("sem conexão: a enquete não foi encerrada", "no connection: the poll wasn't ended", .{});
                defer resp.body.deinit(alloc);
                if (resp.status >= 300) return g.noticeHttp(i18n.tr("não deu para encerrar a enquete", "couldn't end the poll"), &resp);
                // A resposta é a mensagem com a enquete já encerrada; o MESSAGE_UPDATE
                // traz o mesmo, mas assim o cartão muda na hora.
                const parsed = std.json.parseFromSlice(Value, alloc, resp.body.items, .{}) catch return;
                defer parsed.deinit();
                g.emitPoll(parsed.value);
            },
            .crosspost => |cp| {
                var pb: [96]u8 = undefined;
                const path = envio_json.crosspostPath(&pb, cp.channel, cp.id);
                var resp = g.request("POST", path, null) orelse return g.notice("sem conexão: a mensagem não foi publicada", "no connection: the message wasn't published", .{});
                defer resp.body.deinit(alloc);
                if (resp.status >= 300) return g.noticeHttp(i18n.tr("não deu para publicar a mensagem", "couldn't publish the message"), &resp);
                // A resposta já traz a flag de publicada: o menu muda sem esperar o MESSAGE_UPDATE.
                const parsed = std.json.parseFromSlice(Value, alloc, resp.body.items, .{}) catch return;
                defer parsed.deinit();
                const fl = envio_json.flagsOf(parsed.value) orelse types.msg_flag_crossposted;
                g.emit(.{ .message_update = .{ .channel = cp.channel, .id = cp.id, .content = null, .flags = fl } });
                g.notice("publicada nos servidores que seguem o canal", "published to the servers following the channel", .{});
            },
            .follow_channel => |fc| {
                var pb: [64]u8 = undefined;
                var bb: [64]u8 = undefined;
                const path = envio_json.followPath(&pb, fc.channel);
                var resp = g.request("POST", path, envio_json.followBody(&bb, fc.target)) orelse return g.notice("sem conexão: o canal não foi seguido", "no connection: the channel wasn't followed", .{});
                defer resp.body.deinit(alloc);
                if (resp.status >= 300) return g.noticeHttp(i18n.tr("não deu para seguir o canal", "couldn't follow the channel"), &resp);
                g.notice("canal seguido: as próximas publicações chegam no canal escolhido", "channel followed: new posts will arrive in the channel you picked", .{});
            },
            .fetch_people => |fp| {
                const failed: ev.Event = .{ .people_page = .{ .req = fp.req, .ok = false } };
                var big: [400]u8 = undefined;
                const voters = fp.q.answer > 0;
                const path = if (voters)
                    envio_json.votersPath(&big, fp.q.channel, fp.q.id, fp.q.answer, fp.after)
                else
                    envio_json.reactorsPath(&big, fp.q.channel, fp.q.id, &fp.q.emoji, fp.q.burst, fp.after);
                if (path.len == 0) return g.emit(failed);
                var resp = g.request("GET", path, null) orelse return g.emit(failed);
                defer resp.body.deinit(alloc);
                if (resp.status != 200) {
                    g.noticeHttp(if (voters) i18n.tr("não consegui ver quem votou", "couldn't load who voted") else i18n.tr("não consegui ver quem reagiu", "couldn't load who reacted"), &resp);
                    return g.emit(failed);
                }
                g.peoplePage(fp.req, resp.body.items, voters) catch g.emit(failed);
            },
            .pin => |p| {
                const path = std.fmt.bufPrint(&path_buf, "/channels/{d}/messages/pins/{d}", .{ p.channel, p.id }) catch return;
                var resp = g.request(if (p.add) "PUT" else "DELETE", path, null) orelse return g.pinFailed(p.channel, p.id, p.add);
                defer resp.body.deinit(alloc);
                if (resp.status < 300) return;
                g.noticeHttp(if (p.add) i18n.tr("não deu para fixar", "couldn't pin") else i18n.tr("não deu para desafixar", "couldn't unpin"), &resp);
                g.pinFailed(p.channel, p.id, p.add);
            },
            .gif_search => |q| {
                const failed: ev.Event = .{ .gifs = .{ .req = q.req, .ok = false } };
                var enc: [300]u8 = undefined;
                var url_buf: [420]u8 = undefined;
                const locale = i18n.tr("pt-BR", "en-US");
                const path = (if (q.query.len == 0)
                    std.fmt.bufPrint(&url_buf, "/gifs/trending-gifs?media_format=tinywebp&limit=50&locale={s}", .{locale})
                else
                    std.fmt.bufPrint(&url_buf, "/gifs/search?q={s}&media_format=tinywebp&limit=50&locale={s}", .{ j.urlEncode(&enc, q.query), locale })) catch return g.emit(failed);
                var resp = g.request("GET", path, null) orelse return g.emit(failed);
                defer resp.body.deinit(alloc);
                if (resp.status != 200) return g.emit(failed);
                var arena = std.heap.ArenaAllocator.init(alloc);
                defer arena.deinit();
                const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return g.emit(failed);
                // Os endereços que o quadrado do seletor desenha (net/gif_json.zig: o KLIPY
                // manda MP4 e o GIF inteiro onde o Tenor mandava WebP e PNG).
                const found = gif_json.items(v);
                const items = alloc.alloc(types.Gif, found.len) catch return g.emit(failed);
                var n: usize = 0;
                for (found) |it| {
                    const f = gif_json.fields(it) orelse continue;
                    items[n] = .{
                        .url = dupe(f.url),
                        .src = dupe(f.src),
                        .preview = dupe(f.preview),
                        .title = dupe(f.title),
                        .full = dupe(f.full),
                        .width = f.width,
                        .height = f.height,
                    };
                    n += 1;
                }
                g.emit(.{ .gifs = .{ .req = q.req, .items = shrinkGifs(items, n) } });
            },
            .refresh_urls => |urls| {
                const none: ev.Event = .{ .urls_refreshed = &.{} };
                const body = media_refresh.body(alloc, urls) catch return g.emit(none);
                defer alloc.free(body);
                var resp = g.request("POST", "/attachments/refresh-urls", body) orelse return g.emit(none);
                defer resp.body.deinit(alloc);
                if (resp.status != 200) return g.emit(none);
                g.emit(.{ .urls_refreshed = media_refresh.parse(resp.body.items) catch return g.emit(none) });
            },
            .fetch_sticker_packs => {
                const failed: ev.Event = .{ .sticker_packs = .{ .ok = false } };
                var resp = g.request("GET", "/sticker-packs", null) orelse return g.emit(failed);
                defer resp.body.deinit(alloc);
                if (resp.status != 200) {
                    g.noticeHttp(i18n.tr("não deu para carregar as figurinhas", "couldn't load the stickers"), &resp);
                    return g.emit(failed);
                }
                g.emit(.{ .sticker_packs = .{ .packs = stickerPacks(resp.body.items) catch return g.emit(failed) } });
            },
            .send_sticker => |sk| {
                var b: [128]u8 = undefined;
                const body = stickers.sendBody(&b, sk.sticker, sk.nonce) orelse return;
                const path = std.fmt.bufPrint(&path_buf, "/channels/{d}/messages", .{sk.channel}) catch return;
                // A mensagem chega pelo gateway (MESSAGE_CREATE), como as outras.
                // Modo lento: como no envio de texto, o 429 volta para cá (nada de
                // segurar a fila esperando) e a caixa mostra quanto falta.
                g.pass_429 = true;
                const got = g.request("POST", path, body);
                g.pass_429 = false;
                var resp = got orelse return g.notice("a figurinha não foi enviada", "the sticker wasn't sent", .{});
                defer resp.body.deinit(alloc);
                if (resp.status == 429) {
                    g.notice("a figurinha não foi enviada", "the sticker wasn't sent", .{});
                    return g.emit(.{ .send_cooldown = .{ .channel = sk.channel, .ms = resp.retry_ms } });
                }
                if (resp.status >= 300) g.noticeHttp(i18n.tr("não deu para enviar a figurinha", "couldn't send the sticker"), &resp);
            },
            .gif_favorites => |req| {
                // Estrelas clicadas antes deste pedido gravam antes: a lista que volta já as tem.
                g.flushFavorites();
                var arena = std.heap.ArenaAllocator.init(alloc);
                defer arena.deinit();
                const raw = g.frecency(arena.allocator()) orelse return g.emit(.{ .gifs = .{ .req = req, .favorites = true, .ok = false } });
                g.emitFavorites(req, raw);
            },
            // Vai para `fav_batch` antes deste switch (`queueFavorite`).
            .gif_favorite => unreachable,
            .folders => |f| pastas_net.save(g, f),
            .fetch_invite => |code| {
                const failed: ev.Event = .{ .invite = .{ .code = code, .invite = .{ .state = .failed } } };
                const path = std.fmt.bufPrint(&path_buf, "/invites/{s}?with_counts=true&with_expiration=true", .{code.slice()}) catch return;
                var resp = g.request("GET", path, null) orelse return g.emit(failed);
                defer resp.body.deinit(alloc);
                if (resp.status == 404) return g.emit(.{ .invite = .{ .code = code, .invite = .{ .state = .invalid } } });
                if (resp.status != 200) return g.emit(failed);
                var arena = std.heap.ArenaAllocator.init(alloc);
                defer arena.deinit();
                const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return g.emit(failed);
                const gv = j.get(v, "guild");
                // Convite de grupo: não tem servidor, só o nome do canal.
                const name = (if (gv) |x| j.str(j.get(x, "name")) else null) orelse (if (j.get(v, "channel")) |x| j.str(j.get(x, "name")) else null) orelse "?";
                g.emit(.{ .invite = .{ .code = code, .invite = .{
                    .state = .ok,
                    .guild = if (gv) |x| j.id(j.get(x, "id")) orelse 0 else 0,
                    .name = dupe(name),
                    .icon = if (gv) |x| optDupe(j.str(j.get(x, "icon"))) else null,
                    .banner = if (gv) |x| optDupe(j.str(j.get(x, "banner")) orelse j.str(j.get(x, "splash"))) else null,
                    .splash = if (gv) |x| j.str(j.get(x, "banner")) == null else false,
                    .members = @intCast(std.math.clamp(j.int(j.get(v, "approximate_member_count")) orelse 0, 0, std.math.maxInt(u32))),
                    .online = @intCast(std.math.clamp(j.int(j.get(v, "approximate_presence_count")) orelse 0, 0, std.math.maxInt(u32))),
                } } });
            },
            .join_invite => |code| g.joinInvite(code, null),
            .captcha_retry => |r| g.captchaRetry(r),
            .entrada => |e| g.entradaCmd(e),
            // (O nome e o corpo saem no `freeCommand` do fim.)
            .emoji_fav => |e| g.emojiFavorites(e),
            .denuncia => |e| g.denunciar(e),
            .extras => |x| @import("extras_net.zig").execute(g, x),
            .create_invite => |ci| {
                const failed: ev.Event = .{ .invite_created = .{ .req = ci.req, .status = .failed } };
                var body_buf: [128]u8 = undefined;
                const body = std.fmt.bufPrint(&body_buf, "{{\"max_age\":{d},\"max_uses\":{d},\"target_type\":null,\"temporary\":{s},\"flags\":0}}", .{ ci.max_age, ci.max_uses, if (ci.temporary) "true" else "false" }) catch return g.emit(failed);
                const path = std.fmt.bufPrint(&path_buf, "/v9/channels/{d}/invites", .{ci.channel}) catch return g.emit(failed);
                var resp = g.request("POST", path, body) orelse return g.emit(failed);
                defer resp.body.deinit(alloc);
                if (resp.status == 403) return g.emit(.{ .invite_created = .{ .req = ci.req, .status = .forbidden } });
                // O Discord desligou os convites desse servidor: responde 204, sem corpo.
                if (resp.status == 204) return g.emit(.{ .invite_created = .{ .req = ci.req, .status = .disabled } });
                if (resp.status >= 300) {
                    g.noticeHttp(i18n.tr("não consegui criar o convite", "couldn't create the invite"), &resp);
                    return g.emit(failed);
                }
                var arena = std.heap.ArenaAllocator.init(alloc);
                defer arena.deinit();
                const root = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return g.emit(failed);
                const new_code = j.str(j.get(root, "code")) orelse return g.emit(failed);
                g.emit(.{ .invite_created = .{ .req = ci.req, .status = .ok, .code = links.InviteCode.init(new_code) } });
            },
            .forward_message => |f| {
                var body_buf: [256]u8 = undefined;
                const body = std.fmt.bufPrint(&body_buf, "{{\"content\":\"\",\"nonce\":\"{d}\",\"tts\":false,\"message_reference\":{{\"type\":1,\"message_id\":\"{d}\",\"channel_id\":\"{d}\"}}}}", .{ f.nonce, f.id, f.from }) catch return;
                const path = std.fmt.bufPrint(&path_buf, "/channels/{d}/messages", .{f.to}) catch return;
                var resp = g.request("POST", path, body) orelse return g.notice("sem conexão: a mensagem não foi encaminhada", "no connection: the message wasn't forwarded", .{});
                defer resp.body.deinit(alloc);
                if (resp.status >= 300) return g.noticeHttp(i18n.tr("não deu para encaminhar a mensagem", "couldn't forward the message"), &resp);
                g.notice("mensagem encaminhada", "message forwarded", .{});
            },
            .send_message => |m| g.sendMessage(m),
            .send_voice => |v| g.sendVoice(v),
            .salvas => |p| g.salvas(p),
            .edit_message => |m| {
                var b: std.ArrayList(u8) = .empty;
                defer b.deinit(alloc);
                b.appendSlice(alloc, "{\"content\":") catch return;
                j.writeString(&b, alloc, m.content) catch return;
                b.append(alloc, '}') catch return;
                const path = std.fmt.bufPrint(&path_buf, "/channels/{d}/messages/{d}", .{ m.channel, m.id }) catch return;
                var resp = g.request("PATCH", path, b.items) orelse return;
                defer resp.body.deinit(alloc);
                if (resp.status >= 300) g.noticeHttp(i18n.tr("não foi possível editar", "couldn't edit"), &resp);
            },
            // (Quem solta o nome e o caminho da imagem é o `freeCommand` do fim.)
            .edit_place => |e| g.editPlace(e),
            .leave_guild => |id| {
                const path = std.fmt.bufPrint(&path_buf, "/users/@me/guilds/{d}", .{id}) catch return;
                var resp = g.request("DELETE", path, "{\"lease\":false}") orelse return g.notice("sem conexão: você não saiu do servidor", "no connection: you didn't leave the server", .{});
                defer resp.body.deinit(alloc);
                // Quem tira o servidor da lista é o GUILD_DELETE que o gateway manda.
                if (resp.status >= 300) g.noticeHttp(i18n.tr("não deu para sair do servidor", "couldn't leave the server"), &resp);
            },
            .delete_thread => |id| {
                const path = std.fmt.bufPrint(&path_buf, "/channels/{d}", .{id}) catch return;
                var resp = g.request("DELETE", path, null) orelse return;
                defer resp.body.deinit(alloc);
                // Quem some da lista é o THREAD_DELETE que o gateway manda.
                if (resp.status >= 300) g.noticeHttp(i18n.tr("não foi possível excluir a thread", "couldn't delete the thread"), &resp);
            },
            .delete_message => |m| {
                const path = std.fmt.bufPrint(&path_buf, "/channels/{d}/messages/{d}", .{ m.channel, m.id }) catch return;
                var resp = g.request("DELETE", path, null) orelse {
                    if (m.quiet) std.log.info("autodestruir: {d} não saiu (sem conexão)", .{m.id});
                    return;
                };
                defer resp.body.deinit(alloc);
                // A que se apaga sozinha e já não existe (ou não dá mais): fica só no registro.
                if (resp.status >= 300 and m.quiet) {
                    std.log.info("autodestruir: o Discord recusou apagar {d} (HTTP {d})", .{ m.id, resp.status });
                } else if (resp.status >= 300) g.noticeHttp(i18n.tr("não foi possível apagar", "couldn't delete"), &resp);
            },
            .react => |r| {
                // Personalizado: a API pede `nome:id`; o nome só tem letras,
                // números e _, e os dois-pontos vão como estão. A super reação
                // (`burst`) é outro tipo: sem Nitro ou sem super reações sobrando, o
                // Discord recusa, e o porquê dele aparece no aviso.
                var big: [320]u8 = undefined;
                const rq = envio_json.reactRequest(&big, r.channel, r.id, &r.emoji, r.add);
                if (rq.path.len == 0) return;
                var resp = g.request(rq.method, rq.path, null) orelse return;
                defer resp.body.deinit(alloc);
                if (resp.status >= 300 and resp.status != 404) g.noticeHttp(if (r.emoji.burst > 0) i18n.tr("não deu para dar a super reação", "couldn't add the super reaction") else i18n.tr("não foi possível reagir", "couldn't react"), &resp);
            },
            .typing => |ch| {
                const path = std.fmt.bufPrint(&path_buf, "/channels/{d}/typing", .{ch}) catch return;
                var resp = g.request("POST", path, null) orelse return;
                defer resp.body.deinit(alloc);
                // 200 (e não 204): o modo lento ainda corre, e o corpo diz quanto falta.
                if (resp.status == 200) if (limits_json.typingCooldownMs(resp.body.items)) |ms| g.emit(.{ .send_cooldown = .{ .channel = ch, .ms = ms } });
            },
            .subscribe_guild => |sg| {
                if (sg.guild == g.sub_guild and sg.channel == g.sub_channel and sg.thread == g.sub_thread) return;
                g.subscribe(sg.guild, sg.channel, sg.thread);
            },
            .channel_info => |gid| g.queueOp(.{ .channel_info = gid }),
            .search_members => |q| g.searchMembers(q),
            .relationship => |r| {
                const path = std.fmt.bufPrint(&path_buf, "/users/@me/relationships/{d}", .{r.user}) catch return;
                // De onde foi o clique, como o cliente oficial manda.
                conta_net.context(g, r.from);
                var resp = g.request(if (r.accept) "PUT" else "DELETE", path, if (r.accept) "{}" else null) orelse return;
                defer resp.body.deinit(alloc);
                if (resp.status >= 300) g.noticeHttp(i18n.tr("não deu para mudar a amizade", "couldn't update the friendship"), &resp);
            },
            .fetch_profile => |fp| {
                const path = if (fp.guild != 0)
                    std.fmt.bufPrint(&path_buf, "/users/{d}/profile?with_mutual_guilds=true&with_mutual_friends=true&with_mutual_friends_count=true&guild_id={d}", .{ fp.user, fp.guild }) catch return
                else
                    std.fmt.bufPrint(&path_buf, "/users/{d}/profile?with_mutual_guilds=true&with_mutual_friends=true&with_mutual_friends_count=true", .{fp.user}) catch return;
                var resp = g.request("GET", path, null) orelse return;
                defer resp.body.deinit(alloc);
                if (resp.status == 200) g.onProfile(fp.user, fp.guild, resp.body.items);
                // A nota (404 = não tem). Só a nossa, ninguém mais vê.
                if (fp.user == g.me) return;
                const npath = std.fmt.bufPrint(&path_buf, "/users/@me/notes/{d}", .{fp.user}) catch return;
                var nresp = g.request("GET", npath, null) orelse return;
                defer nresp.body.deinit(alloc);
                if (nresp.status != 200) return;
                var arena = std.heap.ArenaAllocator.init(alloc);
                defer arena.deinit();
                const nv = std.json.parseFromSliceLeaky(Value, arena.allocator(), nresp.body.items, .{}) catch return;
                g.emit(.{ .note = .{ .user = fp.user, .text = dupeOpt(j.str(j.get(nv, "note")) orelse "") catch return } });
            },
            .set_note => |n| {
                const path = std.fmt.bufPrint(&path_buf, "/users/@me/notes/{d}", .{n.user}) catch return;
                var out: std.ArrayList(u8) = .empty;
                defer out.deinit(alloc);
                out.print(alloc, "{{\"note\":{f}}}", .{std.json.fmt(n.text, .{})}) catch return;
                var resp = g.request("PUT", path, out.items) orelse return;
                defer resp.body.deinit(alloc);
                if (resp.status >= 300) g.noticeHttp(i18n.tr("não deu para salvar a nota", "couldn't save the note"), &resp);
            },
            .move_member => |mm| {
                const path = std.fmt.bufPrint(&path_buf, "/guilds/{d}/members/{d}", .{ mm.guild, mm.user }) catch return;
                var b: [64]u8 = undefined;
                const body = if (mm.channel) |ch| std.fmt.bufPrint(&b, "{{\"channel_id\":\"{d}\"}}", .{ch}) catch return else "{\"channel_id\":null}";
                var resp = g.request("PATCH", path, body) orelse return;
                defer resp.body.deinit(alloc);
                if (resp.status >= 300) g.noticeHttp(i18n.tr("não deu para mover da call", "couldn't move the member"), &resp);
            },
            .fetch_app => |app| {
                const path = std.fmt.bufPrint(&path_buf, "/applications/{d}/rpc", .{app}) catch return;
                var resp = g.request("GET", path, null) orelse return;
                defer resp.body.deinit(alloc);
                var icon: []const u8 = "";
                if (resp.status == 200) {
                    var arena = std.heap.ArenaAllocator.init(alloc);
                    defer arena.deinit();
                    if (std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{})) |v| {
                        icon = dupeOpt(j.str(j.get(v, "icon")) orelse "") catch "";
                    } else |_| {}
                }
                // Vazio também: não pergunta de novo.
                g.emit(.{ .app_icon = .{ .app = app, .icon = icon } });
            },
            // O desenho do efeito do perfil: o produto da loja (net/enfeites_json.zig).
            .fetch_effect => |sku| {
                const path = std.fmt.bufPrint(&path_buf, "/collectibles-products/{d}", .{sku}) catch return;
                var efeito: ?types.Efeito = null;
                if (g.request("GET", path, null)) |resp_c| {
                    var resp = resp_c;
                    defer resp.body.deinit(alloc);
                    if (resp.status == 200) {
                        var arena = std.heap.ArenaAllocator.init(alloc);
                        defer arena.deinit();
                        if (std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{})) |v| {
                            efeito = enfeites_json.efeitoDoProduto(alloc, v, sku, @bitCast(nowMs()));
                        } else |_| {}
                    }
                }
                g.emit(.{ .profile_effect = .{ .sku = sku, .efeito = efeito } });
            },
            .fetch_colecionaveis => {
                var list: ?[]types.Colecionavel = null;
                if (g.request("GET", "/users/@me/collectibles-purchases", null)) |resp_c| {
                    var resp = resp_c;
                    defer resp.body.deinit(alloc);
                    if (resp.status == 200) {
                        var arena = std.heap.ArenaAllocator.init(alloc);
                        defer arena.deinit();
                        if (std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{})) |v| {
                            list = enfeites_json.colecionaveis(alloc, v, @divTrunc(nowMs(), 1000)) catch null;
                        } else |_| {}
                    }
                }
                g.emit(.{ .colecionaveis = list });
            },
            // Já tratado no começo (vale até desconectado).
            .set_away => {},
            .set_status => |ss| {
                if (ss.status == g.status and ss.expires_ms == g.conta.status_expires_ms) return;
                // O status guardado na conta vence o op 3: grava lá primeiro, como
                // o cliente oficial (net/conta_net.zig).
                conta_net.saveStatus(g, ss.status, ss.expires_ms, ss.auto);
                g.status = ss.status;
                g.conta.status_expires_ms = ss.expires_ms;
                // Sai com o status do momento em que tiver vez (só o último vale).
                conta_net.sendPresence(g);
            },
            .set_activity => |sa| {
                // Rich Presence: nome e imagens da aplicação, uma vez por aplicação.
                if (sa.activity != null and !g.presence.known(sa.app)) g.learnApp(sa.app);
                g.presence.set(alloc, sa.app, sa.activity);
                // O op 3 sai pela fila do teto, montado na hora com o status
                // personalizado e esta atividade (net/conta_net.zig).
                conta_net.sendPresence(g);
                // O Discord não manda a nossa presença de volta: a nossa linha muda aqui.
                g.emit(g.presence.meEvent(alloc, g.me, conta_net.shownStatus(g)));
            },
            .set_game => |sg| {
                // O jogo aberto vai ao lado da atividade do Rich Presence, no mesmo op 3.
                g.presence.setGame(alloc, sg);
                conta_net.sendPresence(g);
                g.emit(g.presence.meEvent(alloc, g.me, conta_net.shownStatus(g)));
            },
            .set_music => |sm| {
                // A música do Spotify também, no lugar dela.
                g.presence.setMusic(alloc, sm);
                conta_net.sendPresence(g);
                g.emit(g.presence.meEvent(alloc, g.me, conta_net.shownStatus(g)));
            },
            .conta => |cc| conta_net.execute(g, cc),
            .seguranca => |sc| seguranca_net.execute(g, sc),
            .servidor => |sc| servidor_net.execute(g, sc),
            .voz_eventos => |vc| voz_eventos_net.execute(g, vc),
            .transmissao => |tc| transmissao_net.execute(g, tc),
            .moderate => |m| g.moderate(m),
            .fetch_bans => |fb| g.fetchBans(fb.req, fb.guild),
            .member_role => |mr| {
                const path = std.fmt.bufPrint(&path_buf, "/guilds/{d}/members/{d}/roles/{d}", .{ mr.guild, mr.user, mr.role }) catch return;
                var resp = g.request(if (mr.add) "PUT" else "DELETE", path, null) orelse return;
                defer resp.body.deinit(alloc);
                if (resp.status >= 300) g.noticeHttp(i18n.tr("não deu para mudar o cargo", "couldn't change the role"), &resp);
            },
            .create_dm => |user| {
                var b: [64]u8 = undefined;
                const body = std.fmt.bufPrint(&b, "{{\"recipients\":[\"{d}\"]}}", .{user}) catch return;
                var resp = g.request("POST", "/users/@me/channels", body) orelse return;
                defer resp.body.deinit(alloc);
                if (resp.status >= 300) return g.noticeHttp(i18n.tr("não deu para abrir a conversa", "couldn't open the conversation"), &resp);
                var arena = std.heap.ArenaAllocator.init(alloc);
                defer arena.deinit();
                const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return;
                if (g.channelValue(v, 0) catch null) |ch| g.emit(.{ .channel_upsert = ch });
            },
            .fetch_channel => |id| {
                // Só leitura: a conversa que apareceu por uma mensagem, inteira.
                var b: [48]u8 = undefined;
                const path = std.fmt.bufPrint(&b, "/channels/{d}", .{id}) catch return;
                var resp = g.request("GET", path, null) orelse return;
                defer resp.body.deinit(alloc);
                if (resp.status != 200) return;
                var arena = std.heap.ArenaAllocator.init(alloc);
                defer arena.deinit();
                const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return;
                if (g.channelValue(v, 0) catch null) |ch| g.emit(.{ .channel_upsert = ch });
            },
            .fetch_mentions => {
                // Só leitura: as mesmas menções da caixa de entrada do cliente oficial.
                const none: ev.Event = .{ .recent_mentions = &.{} };
                var resp = g.request("GET", "/users/@me/mentions?limit=25", null) orelse return g.emit(none);
                defer resp.body.deinit(alloc);
                if (resp.status != 200) {
                    g.noticeHttp(i18n.tr("não consegui carregar as menções", "couldn't load the mentions"), &resp);
                    return g.emit(none);
                }
                g.mentionList(resp.body.items) catch g.emit(none);
            },
            .fetch_threads => |ft| {
                const failed: ev.Event = .{ .threads_page = .{ .channel = ft.channel, .archived = ft.archived, .private = ft.private, .failed = true } };
                var path_big: [320]u8 = undefined;
                if (ft.private) {
                    // Privadas arquivadas: só quando a pessoa abre a aba delas.
                    const ppath = thread_json.privateArchivedPath(&path_big, ft.channel, ft.manage, ft.before, ft.before_id) orelse return g.emit(failed);
                    var presp = g.request("GET", ppath, null) orelse return g.emit(failed);
                    defer presp.body.deinit(alloc);
                    if (presp.status != 200) {
                        g.noticeHttp(i18n.tr("não consegui carregar as threads privadas", "couldn't load the private threads"), &presp);
                        return g.emit(failed);
                    }
                    return g.emitThreadsPage(ft.channel, ft.guild, true, presp.body.items, 0, true) catch g.emit(failed);
                }
                var iso: [32]u8 = undefined;
                const path = if (ft.archived)
                    (if (ft.before != 0)
                        std.fmt.bufPrint(&path_big, "/channels/{d}/threads/archived/public?limit=50&before={s}", .{ ft.channel, thread_json.isoFromUnix(&iso, ft.before) }) catch return
                    else
                        std.fmt.bufPrint(&path_big, "/channels/{d}/threads/archived/public?limit=50", .{ft.channel}) catch return)
                else
                    std.fmt.bufPrint(&path_big, "/channels/{d}/threads/search?archived=false&sort_by=last_message_time&sort_order=desc&limit=25&tag_setting=match_some&offset={d}", .{ ft.channel, ft.offset }) catch return;
                var resp = g.request("GET", path, null) orelse return g.emit(failed);
                defer resp.body.deinit(alloc);
                if (resp.status == 200) return g.emitThreadsPage(ft.channel, ft.guild, ft.archived, resp.body.items, 0, false) catch g.emit(failed);
                // A busca não respondeu (202 = índice ainda não pronto): as ativas
                // do servidor, filtradas, são o plano B (só tem uma página).
                if (ft.archived or ft.offset != 0) {
                    g.noticeHttp(i18n.tr("não consegui carregar as threads", "couldn't load the threads"), &resp);
                    return g.emit(failed);
                }
                const gpath = std.fmt.bufPrint(&path_big, "/guilds/{d}/threads/active", .{ft.guild}) catch return g.emit(failed);
                var gresp = g.request("GET", gpath, null) orelse return g.emit(failed);
                defer gresp.body.deinit(alloc);
                if (gresp.status != 200) {
                    g.noticeHttp(i18n.tr("não consegui carregar as threads", "couldn't load the threads"), &gresp);
                    return g.emit(failed);
                }
                g.emitThreadsPage(ft.channel, ft.guild, false, gresp.body.items, ft.channel, false) catch g.emit(failed);
            },
            .edit_thread => |et| {
                if (et.empty()) return;
                var b: std.ArrayList(u8) = .empty;
                defer b.deinit(alloc);
                thread_json.editBody(&b, alloc, et) catch return;
                const path = std.fmt.bufPrint(&path_buf, "/channels/{d}", .{et.thread}) catch return;
                var resp = g.request("PATCH", path, b.items) orelse return;
                defer resp.body.deinit(alloc);
                if (resp.status >= 300) return g.noticeHttp(i18n.tr("não deu para editar a thread", "couldn't edit the thread"), &resp);
                // A resposta é a thread inteira: vale como um THREAD_UPDATE.
                var arena = std.heap.ArenaAllocator.init(alloc);
                defer arena.deinit();
                const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return;
                if (g.channelValue(v, 0) catch null) |ch| g.emit(.{ .channel_upsert = ch });
            },
            .create_thread => |ct| {
                var b: std.ArrayList(u8) = .empty;
                defer b.deinit(alloc);
                b.appendSlice(alloc, "{\"name\":") catch return;
                j.writeString(&b, alloc, ct.name) catch return;
                b.appendSlice(alloc, ",\"auto_archive_duration\":1440}") catch return;
                const path = std.fmt.bufPrint(&path_buf, "/channels/{d}/messages/{d}/threads", .{ ct.channel, ct.message }) catch return;
                var resp = g.request("POST", path, b.items) orelse return;
                defer resp.body.deinit(alloc);
                if (resp.status >= 300) return g.noticeHttp(i18n.tr("não deu para criar a thread", "couldn't create the thread"), &resp);
                g.threadCreated(resp.body.items);
            },
            .create_post => |cp| {
                var b: std.ArrayList(u8) = .empty;
                defer b.deinit(alloc);
                b.appendSlice(alloc, "{\"name\":") catch return;
                j.writeString(&b, alloc, cp.name) catch return;
                b.appendSlice(alloc, ",\"auto_archive_duration\":4320,\"applied_tags\":[") catch return;
                for (cp.tags, 0..) |tag, i| b.print(alloc, "{s}\"{d}\"", .{ if (i > 0) "," else "", tag }) catch return;
                b.appendSlice(alloc, "],\"message\":{\"content\":") catch return;
                j.writeString(&b, alloc, cp.content) catch return;
                b.appendSlice(alloc, "}}") catch return;
                const path = std.fmt.bufPrint(&path_buf, "/channels/{d}/threads", .{cp.forum}) catch return;
                var resp = g.request("POST", path, b.items) orelse return;
                defer resp.body.deinit(alloc);
                if (resp.status >= 300) return g.noticeHttp(i18n.tr("não deu para publicar o post", "couldn't publish the post"), &resp);
                g.threadCreated(resp.body.items);
            },
            .join_thread => |jt| {
                const path = std.fmt.bufPrint(&path_buf, "/channels/{d}/thread-members/@me", .{jt.thread}) catch return;
                var resp = g.request(if (jt.join) "PUT" else "DELETE", path, null) orelse return;
                defer resp.body.deinit(alloc);
                if (resp.status >= 300) return g.noticeHttp(if (jt.join) i18n.tr("não deu para entrar na thread", "couldn't join the thread") else i18n.tr("não deu para sair da thread", "couldn't leave the thread"), &resp);
                g.emit(.{ .thread_joined = .{ .thread = jt.thread, .joined = jt.join } });
            },
            .social => |s| g.runSocial(s),
            .fetch_thread_members => |tid| {
                const path = std.fmt.bufPrint(&path_buf, "/channels/{d}/thread-members?with_member=true&limit=100", .{tid}) catch return;
                var resp = g.request("GET", path, null) orelse return;
                defer resp.body.deinit(alloc);
                // Sem resposta, a lista de membros continua sendo a do canal pai.
                if (resp.status != 200) return;
                var arena = std.heap.ArenaAllocator.init(alloc);
                defer arena.deinit();
                const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch return;
                g.emitThreadMembers(tid, j.array(v));
            },
            .join_voice => |v| {
                if (g.voice != null) g.stopVoice();
                g.voice_moved.clear();
                g.voice_guild = v.guild;
                g.voice_mute = v.mute;
                g.voice_deaf = v.deaf;
                g.voice_fake_mute = v.fake_mute;
                g.voice_fake_deaf = v.fake_deaf;
                // Entrar noutra call ou sair: a câmera nunca vai junto.
                g.voice_video = false;
                if (v.channel) |ch| {
                    g.voice_channel = ch;
                    g.voice_session_len = 0;
                    @memset(&g.voice_session, 0);
                    g.voice_endpoint_len = 0;
                    g.voice_token_len = 0;
                    if (g.me != 0) g.sendVoiceState(ch);
                } else {
                    if (g.me != 0) g.sendVoiceState(null);
                    g.stopVoice();
                    g.voice_channel = 0;
                }
            },
            .voice_flags => |f| {
                g.applyVoiceFlags(f);
                if (g.voice_channel != 0) g.sendVoiceState(g.voice_channel);
            },
            .camera => |on| {
                g.voice_video = on and g.voice_channel != 0;
                if (g.voice) |vc| vc.camera.store(g.voice_video, .release);
                if (g.voice_channel != 0) g.sendVoiceState(g.voice_channel);
            },
            .voice_volume => |v| {
                g.voice_volumes.put(alloc, v.user, std.math.clamp(v.volume, 0, 2)) catch {};
                if (g.voice) |vc| vc.setVolume(v.user, v.volume);
            },
            .voice_dsp => |v| {
                const dsp: voice_mod.Dsp = .{ .denoise = v.denoise, .level = v.level };
                if (dsp.denoise or dsp.level) g.voice_dsp.put(alloc, v.user, dsp) catch {} else _ = g.voice_dsp.remove(v.user);
                if (g.voice) |vc| vc.setDsp(v.user, dsp);
            },
            .call_ring => |ch| {
                const path = std.fmt.bufPrint(&path_buf, "/channels/{d}/call/ring", .{ch}) catch return;
                var resp = g.request("POST", path, call_json.ring_body) orelse return;
                defer resp.body.deinit(alloc);
                if (resp.status >= 300) g.noticeHttp(i18n.tr("não deu para chamar", "couldn't ring"), &resp);
            },
            .call_stop_ringing => |ch| {
                var bb: [48]u8 = undefined;
                const body = call_json.stopRingingBody(&bb, g.me) orelse return;
                const path = std.fmt.bufPrint(&path_buf, "/channels/{d}/call/stop-ringing", .{ch}) catch return;
                var resp = g.request("POST", path, body) orelse return;
                resp.body.deinit(alloc);
            },
            .demo_call, .demo_message, .demo_voz => {},
            // Quem está na nossa call só pela conexão de voz (um canal que não podemos ver): o
            // membro vem no op 8, pela fila de sempre (um por servidor a cada 30 s, sem repetir
            // quem já foi pedido ou já tem membro).
            .ask_member => |am| {
                if (g.members_ask.full()) return;
                const r = g.members_ask.page(alloc, am.guild, &.{am.user}) orelse return;
                if (debug_log.isOn()) std.log.info("voz: alguém está na call só pela conexão de voz; pedindo o membro (op 8)", .{});
                g.queueMembers(r);
            },
            .shutdown => {},
        }
    }

    /// Resposta de "criar thread" ou "novo post": a thread e o pedido de abrir.
    fn threadCreated(g: *Gateway, body: []const u8) void {
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const v = std.json.parseFromSliceLeaky(Value, arena.allocator(), body, .{}) catch return;
        const ch = (g.channelValue(v, 0) catch null) orelse return;
        const id = ch.id;
        g.emit(.{ .channel_upsert = ch });
        g.emit(.{ .thread_open = id });
    }

    /// GET /users/@me/mentions: lista de mensagens (da mais nova para a mais
    /// antiga), cada uma com o `channel_id` de onde veio.
    fn mentionList(g: *Gateway, body: []const u8) !void {
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const root = try std.json.parseFromSliceLeaky(Value, arena.allocator(), body, .{});
        var list: std.ArrayList(types.Message) = .empty;
        for (j.array(root)) |m| {
            g.upsertUsers(m);
            if (try g.message(m)) |msg| try list.append(alloc, msg);
        }
        g.emit(.{ .recent_mentions = try list.toOwnedSlice(alloc) });
    }

    /// Fixar falhou: desfaz o que já apareceu e a lista é buscada de novo.
    fn pinFailed(g: *Gateway, channel: Id, id: Id, add: bool) void {
        g.emit(.{ .message_update = .{ .channel = channel, .id = id, .content = null, .pinned = !add } });
        g.emit(.{ .pins_changed = channel });
    }

    /// GET pins: uma lista de mensagens, ou `{items:[{message}]}` no formato novo.
    fn pinList(g: *Gateway, ch: Id, body: []const u8, older: bool) !void {
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const root = try std.json.parseFromSliceLeaky(Value, arena.allocator(), body, .{});
        var list: std.ArrayList(types.Message) = .empty;
        const page = envio_json.pinsPageOf(root);
        const items = page.items;
        for (items) |it| {
            const m = j.get(it, "message") orelse it;
            g.upsertUsers(m);
            if (try g.message(m)) |msg| {
                var one = msg;
                one.channel = ch;
                one.pinned = true;
                try list.append(alloc, one);
            }
        }
        g.emit(.{ .pins = .{ .channel = ch, .messages = try list.toOwnedSlice(alloc), .older = older, .more = page.more, .cursor = page.cursor } });
    }

    /// Uma página de quem reagiu ou votou: os nomes e avatares entram como
    /// usuários, e a lista só com os IDs.
    fn peoplePage(g: *Gateway, req: u32, body: []const u8, voters: bool) !void {
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const root = try std.json.parseFromSliceLeaky(Value, arena.allocator(), body, .{});
        const items = envio_json.peopleItems(root, voters);
        const ids = try alloc.alloc(Id, @min(items.len, envio_json.people_page * 4));
        var n: usize = 0;
        for (items) |u| {
            if (n == ids.len) break;
            const uid = j.id(j.get(u, "id")) orelse continue;
            g.upsert(u);
            ids[n] = uid;
            n += 1;
        }
        g.emit(.{ .people_page = .{ .req = req, .users = if (n == 0) blk: {
            alloc.free(ids);
            break :blk &.{};
        } else alloc.realloc(ids, n) catch ids[0..n] } });
    }

    /// Como terminou a entrada por convite. Captcha não é erro de rede: quem pede é o Discord,
    /// e a resposta é abrir o convite no navegador (ver ui/invites.zig).
    fn inviteJoined(g: *Gateway, code: links.InviteCode, resp: *const Response) !void {
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const root = std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{}) catch Value{ .null = {} };
        const err = j.int(j.get(root, "code")) orelse 0;
        const status: ev.JoinStatus = if (resp.status < 300)
            .ok
        else if (j.get(root, "captcha_key") != null)
            .captcha
        else if (resp.status == 404 or err == 10006)
            .invalid
        else if (err == 30001)
            .too_many
        else if (resp.status == 403)
            .forbidden
        else
            .failed;
        const guild = j.id(j.get(root, "guild_id")) orelse (if (j.get(root, "guild")) |gv| j.id(j.get(gv, "id")) else null) orelse 0;
        // O servidor pede as regras antes de deixar falar: a caixa de texto explica.
        if (status == .ok and guild != 0) if (j.get(root, "show_verification_form")) |sv| if (sv == .bool and sv.bool) {
            g.emit(.{ .entrada = .{ .pending = .{ .guild = guild, .pending = true } } });
        };
        g.emit(.{ .invite_joined = .{ .code = code, .status = status, .guild = guild } });
    }

    /// O `pending` do nosso membro, se veio (sem o campo, nada muda).
    fn emitPending(g: *Gateway, gid: Id, m: Value) void {
        const p = j.get(m, "pending") orelse return;
        if (p != .bool) return;
        g.emit(.{ .entrada = .{ .pending = .{ .guild = gid, .pending = p.bool } } });
    }

    fn hasFeature(v: Value, name: []const u8) bool {
        const list = guildField(v, "features") orelse return false;
        for (j.array(list)) |f| if (j.str(f)) |x| if (std.mem.eql(u8, x, name)) return true;
        return false;
    }

    fn entradaEvent(g: *Gateway, e: entrada.Event) void {
        g.emit(.{ .entrada = e });
    }

    /// Regras e boas-vindas (core/entrada.zig). Cada pedido sai de um clique de quem usa; a
    /// resposta vai crua para a janela, que lê.
    fn entradaCmd(g: *Gateway, cmd: entrada.Cmd) void {
        var path_buf: [128]u8 = undefined;
        switch (cmd) {
            .form, .onboarding => |gid| {
                const path = (if (cmd == .form)
                    std.fmt.bufPrint(&path_buf, "/guilds/{d}/member-verification?with_guild=false", .{gid})
                else
                    std.fmt.bufPrint(&path_buf, "/guilds/{d}/onboarding", .{gid})) catch return g.entradaEvent(entrada.dropped(cmd));
                var resp = g.request("GET", path, null) orelse return g.entradaEvent(entrada.dropped(cmd));
                const status = entrada.statusOf(@as(i64, resp.status));
                var body: []const u8 = "";
                if (status == .ok and resp.body.items.len > 0) {
                    body = resp.body.toOwnedSlice(alloc) catch blk: {
                        resp.body.deinit(alloc);
                        break :blk "";
                    };
                } else resp.body.deinit(alloc);
                if (status == .ok and body.len == 0) return g.entradaEvent(entrada.dropped(cmd));
                g.entradaEvent(if (cmd == .form) .{ .form = .{ .guild = gid, .status = status, .body = body } } else .{ .onboarding = .{ .guild = gid, .status = status, .body = body } });
            },
            .send_form => |sf| {
                const path = std.fmt.bufPrint(&path_buf, "/guilds/{d}/requests/@me", .{sf.guild}) catch return g.entradaEvent(entrada.dropped(cmd));
                var resp = g.request("PUT", path, sf.body) orelse return g.entradaEvent(entrada.dropped(cmd));
                defer resp.body.deinit(alloc);
                const status = entrada.statusOf(@as(i64, resp.status));
                if (status != .ok) g.noticeHttp(i18n.tr("não consegui enviar as respostas das regras", "couldn't send the answers to the rules"), &resp);
                g.entradaEvent(.{ .form_sent = .{ .guild = sf.guild, .status = status, .application = if (status == .ok) entrada.applicationStatus(alloc, resp.body.items) else .unknown } });
            },
            .send_onboarding => |so| {
                const path = std.fmt.bufPrint(&path_buf, "/guilds/{d}/onboarding-responses", .{so.guild}) catch return g.entradaEvent(entrada.dropped(cmd));
                var resp = g.request(if (so.first) "POST" else "PUT", path, so.body) orelse return g.entradaEvent(entrada.dropped(cmd));
                defer resp.body.deinit(alloc);
                const status = entrada.statusOf(@as(i64, resp.status));
                if (status != .ok) g.noticeHttp(i18n.tr("não consegui salvar as boas-vindas", "couldn't save the onboarding answers"), &resp);
                g.entradaEvent(.{ .onboarding_sent = .{ .guild = so.guild, .status = status } });
            },
        }
    }

    /// A página de uma busca. 202: o Discord ainda está indexando esse lugar, e diz quando
    /// tentar de novo. Cada item de `messages` é uma lista; a mensagem que casou vem com `hit`.
    fn searchResults(g: *Gateway, req: u32, guild: Id, resp: *const Response) !void {
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const root = try std.json.parseFromSliceLeaky(Value, arena.allocator(), resp.body.items, .{});
        if (resp.status == 202) {
            var retry_ms: u32 = 2000;
            if (j.get(root, "retry_after")) |ra| switch (ra) {
                .float => |f| retry_ms = floatSecondsToMs(f) orelse retry_ms,
                .integer => |i| retry_ms = floatSecondsToMs(@floatFromInt(i)) orelse retry_ms,
                else => {},
            };
            const indexed = std.math.clamp(j.int(j.get(root, "documents_indexed")) orelse 0, 0, std.math.maxInt(u32));
            return g.emit(.{ .search_results = .{ .req = req, .status = .indexing, .retry_ms = retry_ms, .indexed = @intCast(indexed) } });
        }
        // A busca em todas as DMs responde por abas: a de mensagens.
        const res = if (j.get(root, "tabs")) |t| j.get(t, "messages") orelse root else root;
        // Resultado dentro de uma thread que ainda não conhecemos: pular até ele precisa dela.
        for (j.array(j.get(res, "threads"))) |tv| {
            if (g.channelValue(tv, guild) catch null) |ch| g.emit(.{ .channel_upsert = ch });
        }
        // As DMs dos resultados: quem está do outro lado (a fechada abre pela pessoa no
        // clique, sem voltar para a lista antes disso).
        const dms = j.array(j.get(res, "channels"));
        for (dms) |cv| for (j.array(j.get(cv, "recipients"))) |u| g.upsert(u);
        var hits: std.ArrayList(ev.SearchHit) = .empty;
        for (j.array(j.get(res, "messages"))) |group| {
            const items = j.array(group);
            if (items.len == 0) continue;
            var m = items[0];
            for (items) |it| {
                const h = j.get(it, "hit") orelse continue;
                if (h == .bool and h.bool) m = it;
            }
            g.upsertUsers(m);
            const id = j.id(j.get(m, "id")) orelse continue;
            const channel = j.id(j.get(m, "channel_id")) orelse continue;
            var files: std.ArrayList(u8) = .empty;
            for (j.array(j.get(m, "attachments"))) |a| {
                try files.appendSlice(alloc, j.str(j.get(a, "filename")) orelse continue);
                try files.append(alloc, ' ');
            }
            var content = j.str(j.get(m, "content")) orelse "";
            // Só uma prévia de link, sem texto: mostra o título dela.
            if (content.len == 0) for (j.array(j.get(m, "embeds"))) |e| {
                content = j.str(j.get(e, "title")) orelse j.str(j.get(e, "description")) orelse continue;
                break;
            };
            try hits.append(alloc, .{
                .channel = channel,
                .id = id,
                .author = user_json.authorId(m),
                .author_name = dupe(if (j.get(m, "author")) |a| userName(a) else ""),
                .content = dupe(content),
                .files = try files.toOwnedSlice(alloc),
                .dm_with = user_json.dmWith(dms, channel),
            });
        }
        const total = std.math.clamp(j.int(j.get(res, "total_results")) orelse 0, 0, std.math.maxInt(u32));
        g.emit(.{ .search_results = .{ .req = req, .status = .ok, .hits = try hits.toOwnedSlice(alloc), .total = @intCast(total) } });
    }

    const HistoryKind = enum { latest, older, around, newer };

    /// Uma página de histórico. `members`: o servidor da conversa vista (0 = não pede
    /// membros): um op 8, no máximo, com os autores da página que ninguém conhece.
    fn history(g: *Gateway, ch: Id, body: []const u8, kind: HistoryKind, members: Id) !void {
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const root = try std.json.parseFromSliceLeaky(Value, arena.allocator(), body, .{});
        const items = j.array(root);
        var list: std.ArrayList(types.Message) = .empty;
        // A API manda do mais novo para o mais antigo.
        var i = items.len;
        while (i > 0) {
            i -= 1;
            g.upsertUsers(items[i]);
            g.messageThread(items[i]);
            if (try g.message(items[i])) |m| try list.append(alloc, m);
        }
        // A ordem de `after` e `around` não é garantida; a lista conta com ela.
        if (kind == .around or kind == .newer) @import("../core/sort.zig").stable(types.Message, list.items, {}, struct {
            fn lt(_: void, a: types.Message, b: types.Message) bool {
                return a.id < b.id;
            }
        }.lt);
        const msgs = try list.toOwnedSlice(alloc);
        // Veio a página cheia: pode ter mais.
        g.emit(.{ .history = .{ .channel = ch, .messages = msgs, .older = kind == .older, .around = kind == .around, .newer = kind == .newer, .more = items.len >= 50 } });
        // Reações e enquetes já existentes.
        for (items) |m| {
            const mid = j.id(j.get(m, "id")) orelse continue;
            for (j.array(j.get(m, "reactions"))) |rv| {
                var r = emojiOf(j.get(rv, "emoji") orelse continue);
                r.count = @intCast(std.math.clamp(j.int(j.get(rv, "count")) orelse 1, 0, 65535));
                r.me = if (j.get(rv, "me")) |me| me == .bool and me.bool else false;
                r.burst = @min(envio_json.burstCount(rv), r.count);
                r.me_burst = if (j.get(rv, "me_burst")) |mb| mb == .bool and mb.bool else false;
                r.burst_rgb = envio_json.burstColor(rv);
                g.emit(.{ .reaction_set = .{ .channel = ch, .id = mid, .reaction = r } });
            }
            g.emitPoll(m);
        }
        if (members != 0) {
            // A página tem até 50 (o `limit` do pedido).
            var authors: [member_ask.max_ids]Id = undefined;
            const n = @min(items.len, authors.len);
            for (items[0..n], authors[0..n]) |m, *a| a.* = user_json.authorId(m);
            // Passou do teto do Asker: o op 8 para na sessão (limpar faria pedir de novo
            // quem já foi respondido).
            if (!g.members_ask.full()) if (g.members_ask.page(alloc, members, authors[0..n])) |r| g.queueMembers(r);
        }
    }
};

/// Procura o token, nesta ordem:
///   1. variável LARPER_TOKEN
///   2. chaveiro do sistema: `secret-tool lookup service larpercord` (platform/secret_tool.zig)
///   3. ~/.config/larpercord/token (precisa ter permissão 600)
/// Retorna null se não houver (o app usa o modo demonstração).
pub fn loadToken() ?[:0]u8 {
    return envToken() orelse loadSavedToken();
}

/// Só a variável LARPER_TOKEN (nunca é guardada em lugar nenhum). Ela já saiu do
/// ambiente ao abrir: esta é a cópia lida naquela hora (platform/token_env.zig).
pub fn envToken() ?[:0]u8 {
    return @import("../platform/token_env.zig").copia();
}

/// Só o token guardado na entrada antiga (chaveiro, depois o arquivo).
pub fn loadSavedToken() ?[:0]u8 {
    if (sys.windows) return null; // A entrada antiga só existe no Linux.
    switch (secret_tool.lookup(&.{ "service", "larpercord" }, secret_tool.max_token)) {
        .ok => |v| {
            defer {
                std.crypto.secureZero(u8, v);
                alloc.free(v);
            }
            const s = std.mem.trim(u8, v, " \n\r\t");
            if (s.len > 20) return alloc.dupeSentinel(u8, s, 0) catch null;
        },
        .grande => return null,
        .nada => {},
    }
    var pbuf: [512]u8 = undefined;
    const path = tokenFilePath(&pbuf) orelse return null;
    if (!sys.exists(path.ptr)) return null;
    if (!sys.ownerOnly(path.ptr)) {
        std.log.warn("~/.config/larpercord/token está legível por outros usuários; rode: chmod 600 ~/.config/larpercord/token", .{});
        return null;
    }
    var size: usize = 0;
    const data = c.SDL_LoadFile(path.ptr, &size) orelse return null;
    defer {
        std.crypto.secureZero(u8, @as([*]u8, @ptrCast(data))[0..size]);
        c.SDL_free(data);
    }
    const s = std.mem.trim(u8, @as([*]const u8, @ptrCast(data))[0..size], " \n\r\t");
    if (s.len <= 20) return null;
    return alloc.dupeSentinel(u8, s, 0) catch null;
}

fn tokenFilePath(buf: []u8) ?[:0]const u8 {
    const home = c.SDL_getenv("HOME") orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/.config/larpercord/token", .{std.mem.span(home)}, 0) catch null;
}

/// "Sair": apaga o token do chaveiro e do arquivo.
pub fn forgetToken() void {
    if (sys.windows) return;
    secret_tool.clear(&.{ "service", "larpercord" });
    var pbuf: [512]u8 = undefined;
    if (tokenFilePath(&pbuf)) |p| _ = c.unlink(p.ptr);
}
