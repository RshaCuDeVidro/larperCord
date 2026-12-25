//! Estado que só a interface usa: o que está selecionado, abas, rolagem,
//! paleta. Os dados em si ficam no Store.
const std = @import("std");
const Id = @import("../core/types.zig").Id;
const i18n = @import("i18n.zig");
pub const Settings = @import("settings_state.zig").Settings;

/// `voice_move`: os canais de voz para onde dá para mover alguém (id = a pessoa).
/// `plugin_choices`: a segunda lista de uma entrada de plugin (id = a mensagem ou a pessoa).
/// `tabs`: o botão direito na barra de abas, com os conjuntos de abas (ui/conjuntos.zig).
/// `folder`: o botão direito numa pasta da barra (id = a pasta); `folder_pick`: as
/// pastas de "Adicionar à pasta…" (id = o servidor; ui/pastas.zig).
/// `home`: o botão das mensagens diretas, no começo da barra de servidores.
/// `attach`: o "+" da caixa de texto (arquivo ou enquete; `id` é a conversa).
/// `attach_remove`: a confirmação de tirar um arquivo da nossa mensagem (ui/extras.zig).
pub const MenuKind = enum { message, user, channel, guild, status, voice_move, thread_delete, guild_leave, plugin_choices, notif, block_confirm, group_leave, pet, tabs, folder, folder_pick, home, attach, category, autodestruir, apps, attach_remove };

/// As janelas da segurança da conta (ui/seguranca_dialogos.zig).
pub const SegurancaDialogo = enum(u8) { mfa, nome, email, senha, totp_ativar, totp_desativar, codigos, sms_ligar, sms_desligar, desativar, excluir, dados };

/// Os diálogos das configurações do servidor (ui/servidor_dialogos.zig).
pub const ServidorDialogo = enum(u8) {
    criar_canal,
    criar_categoria,
    apagar_canal,
    apagar_cargo,
    criar_servidor,
    mover_canal,
    explorar_canais,
    /// Só o dono: excluir o servidor (`id` = o servidor) e passar para outra pessoa
    /// (`id` = a pessoa; o servidor é o aberto).
    apagar_servidor,
    transferir,
    /// Quem tem cada cargo (`id` = o servidor; ui/membros_cargo.zig).
    membros_cargo,
};

/// O que o menu rápido de dispositivos mostra (ui/device_menu.zig).
pub const DeviceMenu = enum { mic, out, both };

pub const HistoricoKind = enum { calls, mensagens };

pub const Popup = union(enum) {
    none,
    menu: struct { kind: MenuKind, id: Id, x: f32, y: f32 },
    /// `guild`: o servidor de onde o cartão abriu (null = o selecionado).
    profile: struct { user: Id, x: f32, y: f32, guild: ?Id = null },
    /// Perfil grande, no meio da tela (aba em `profile_tab`).
    profile_full: struct { user: Id, guild: ?Id = null },
    /// Denunciar uma mensagem pelo menu de denúncia do Discord (ui/denuncia.zig).
    denuncia: struct { message: Id },
    /// As sugestões da correção ortográfica para a palavra sob o botão direito, na caixa
    /// de mensagem (ui/corretor.zig guarda qual).
    corretor: struct { x: f32, y: f32 },
    /// `target` = mensagem que vai receber a reação (0 = caixa de texto). `burst`: a
    /// reação escolhida vai como super reação (ui/emoji_picker.zig).
    emoji: struct { target: Id, x: f32, y: f32, burst: bool = false },
    /// Seletor de GIFs da caixa de texto.
    gif: struct { x: f32, y: f32 },
    /// Mixer da call: volume individual de cada pessoa.
    mixer: struct { x: f32, y: f32 },
    /// A mesa de som da faixa de voz (ui/mesa_som.zig).
    mesa_som: struct { x: f32, y: f32 },
    /// Caixa de entrada (aba 0 = não lidas, 1 = menções) e mensagens salvas.
    inbox: struct { tab: u8 = 0 },
    saved,
    /// "Me lembrar…" de uma mensagem, ou editar o lembrete `edit` (ui/lembretes.zig).
    lembrete: struct { message: Id, edit: u32 = 0 },
    /// "Enviar depois…": agendar o texto da caixa, ou editar (e reagendar) a agendada
    /// `edit` (ui/agendadas.zig).
    agendar: struct { edit: u32 = 0 },
    /// Mensagens fixadas de um canal.
    pins: struct { channel: Id },
    /// Threads de um canal de texto, ativas ou arquivadas (ui/forum.zig).
    /// `private`: a aba das privadas arquivadas.
    threads: struct { parent: Id, archived: bool = false, private: bool = false },
    /// "Editar thread": nome, tags e auto-arquivar (ui/thread_settings.zig).
    edit_thread: struct { thread: Id },
    /// "Criar thread" a partir de uma mensagem e "Novo post" num fórum.
    new_thread: struct { message: Id },
    new_post: struct { forum: Id },
    /// Editar um servidor ou um grupo de DM (ui/edit_place.zig).
    edit_place: struct { id: Id, group: bool },
    /// Entrar por convite e criar um (ui/invites.zig).
    join_invite,
    create_invite: struct { channel: Id },
    /// Quem reagiu a uma mensagem (ui/reactors.zig; o emoji escolhido fica lá).
    reactions: struct { message: Id, x: f32, y: f32 },
    /// Quem votou numa opção de uma enquete (ui/reactors.zig).
    poll_voters: struct { message: Id, answer: u32, x: f32, y: f32 },
    /// Opções da próxima mensagem, ao lado dos botões da caixa (ui/compose_opts.zig).
    compose_options: struct { x: f32, y: f32 },
    /// Texto alternativo de um arquivo da bandeja (ui/upload_opts.zig).
    upload_alt: struct { index: u8, x: f32, y: f32 },
    /// Cortar e esconder pedaços de uma imagem da bandeja (ui/editor_imagem.zig).
    editar_imagem: struct { index: u8 },
    /// Recortar a foto da conta antes de mandar (ui/recorte_foto.zig).
    recorte_foto,
    /// Legendar um GIF do seletor (ui/legenda_gif.zig; o estado fica lá).
    legenda_gif,
    /// Comprimir anexos (ui/comprimir.zig; o estado fica lá).
    comprimir,
    /// "Editar perfil do servidor": apelido, pronomes, bio, foto e banner de lá
    /// (ui/perfil_servidor.zig).
    perfil_servidor: struct { guild: Id },
    /// Status personalizado: texto, emoji e até quando (ui/custom_status.zig).
    custom_status: struct { x: f32, y: f32 },
    /// Pessoas de um grupo de DM: tirar e pôr gente (ui/group_dm.zig).
    group_members: struct { channel: Id },
    /// Confirmar expulsar/banir/castigar alguém, ou (`user` 0) a lista de
    /// banimentos do servidor (ui/moderacao.zig).
    moderacao: struct { guild: Id, user: Id = 0 },
    /// Regras de um servidor que pede antes de deixar falar, e as boas-vindas (ui/entrada.zig).
    server_rules: struct { guild: Id },
    onboarding: struct { guild: Id },
    /// A tela de boas-vindas de um servidor em que a pessoa acabou de entrar (ui/boas_vindas.zig).
    boas_vindas: struct { guild: Id },
    /// Menu rápido do microfone e da saída; `x, y` = canto de cima de quem abriu.
    devices: struct { which: DeviceMenu, x: f32, y: f32 },
    /// O nome de um conjunto de abas novo, ou do conjunto `rename` (ui/conjuntos.zig).
    tab_set_name: struct { rename: ?usize = null },
    /// "Exportar conversa…" (ui/exportar.zig).
    exportar: struct { channel: Id },
    /// Nome e cor de uma pasta da barra de servidores (ui/pastas.zig).
    folder_settings: struct { folder: u64 },
    /// Um plugin pediu para apagar uma mensagem ou anexar um arquivo: a pessoa confirma
    /// (o pedido fica em ui/plugin_confirm.zig).
    plugin_confirm,
    /// "Criar enquete" numa conversa (ui/poll_form.zig).
    poll_create: struct { channel: Id },
    /// "Seguir canal…" de um canal de anúncios: para onde (ui/seguir_canal.zig).
    follow_channel: struct { channel: Id },
    /// Criar canal ou categoria (`id`: o servidor, ou a categoria onde o canal entra),
    /// excluir canal ou cargo, criar servidor (ui/servidor_dialogos.zig).
    servidor: struct { kind: ServidorDialogo, id: Id },
    /// As versões guardadas de uma mensagem editada, com o que mudou (ui/edicoes.zig).
    edicoes: struct { message: Id, x: f32, y: f32 },
    /// Quanto cada um falou na call em que estamos (ui/tempo_fala.zig).
    tempo_fala: struct { x: f32, y: f32 },
    /// Os históricos (ui/historicos.zig): as calls de um canal de voz (`id` = o canal) ou
    /// as mensagens de alguém em todos os servidores (`id` = a pessoa).
    historicos: struct { kind: HistoricoKind, id: Id },
    /// O Discord pediu um captcha e a janelinha dele está aberta (ui/verificacao.zig).
    verificacao,
    /// Senha, e-mail, nome, 2FA, desativar e excluir a conta, e a autenticação que o
    /// Discord pede num pedido sensível (ui/seguranca_dialogos.zig).
    seguranca: struct { kind: SegurancaDialogo },
    /// Começar o palco, mudar o tema ou encerrar (ui/palco.zig).
    palco: struct { channel: Id },
    /// A mesa de sons do Discord, pela barra da call (ui/sons_discord.zig).
    sons_discord: struct { x: f32, y: f32 },
    /// A fileira de reações da call (ui/efeitos_voz.zig).
    efeitos_voz: struct { x: f32, y: f32 },
    /// Compartilhar a tela (Go Live), pela barra da call (ui/tela_ui.zig).
    tela: struct { x: f32, y: f32 },
    /// O status de um canal de voz (ui/status_voz.zig).
    status_voz: struct { channel: Id },
    /// Os eventos marcados de um servidor: a lista, um evento e o formulário (ui/eventos.zig).
    eventos: struct { guild: Id },
    /// "Saindo do larperCord": um link mascarado ou de um cartão, antes do navegador (o
    /// endereço fica em ui/link_confirm.zig).
    link_confirm,
    /// "Enviar mesmo assim?": o texto tem um cartão, CPF, chave ou token (ui/caixa_ajudas.zig).
    sensivel,
    /// O apelido que damos a um amigo (ui/extras.zig).
    apelido_amigo: struct { user: Id },
    /// "Mudar apelido…": o nosso (`user` = nós) ou o de alguém num servidor
    /// (ui/apelido_servidor.zig).
    apelido_servidor: struct { guild: Id, user: Id },
    /// De onde é um emoji personalizado clicado numa mensagem (ui/extras.zig).
    emoji_origem: struct { emoji: Id, x: f32, y: f32 },
    /// "Outro tempo…" do apagar sozinha: para uma mensagem, ou (`message` 0) para a
    /// próxima da caixa no canal `channel` (ui/autodestruir.zig).
    autodestruir_outro: struct { message: Id, channel: Id },
};

/// Seleção de texto entre mensagens: âncora e cabeça (mensagem + byte).
pub const Selection = struct {
    channel: Id = 0,
    a_id: Id = 0,
    a_off: u32 = 0,
    b_id: Id = 0,
    b_off: u32 = 0,
    dragging: bool = false,

    pub fn empty(s: *const Selection) bool {
        return s.channel == 0 or (s.a_id == s.b_id and s.a_off == s.b_off);
    }
};

/// Imagem aberta em tela cheia (cópia da URL: a mensagem pode sumir).
pub const Viewer = struct {
    url: [1024]u8 = undefined,
    url_len: u16 = 0,
    name: [128]u8 = undefined,
    name_len: u8 = 0,
    w: u16 = 0,
    h: u16 = 0,
    /// Banner, ícone ou foto: o CDN não diz o tamanho antes. `w` e `h` são um
    /// palpite até a imagem chegar, e ela é pedida inteira.
    original: bool = false,
    /// Aberta de um anexo da conversa: a mensagem e o anexo (as setas andam pelas outras
    /// imagens da mesma conversa). 0 = de outro lugar (foto de perfil, banner).
    msg: Id = 0,
    index: u8 = 0,
    /// Ampliação em cima do tamanho que cabe na janela, e para onde a imagem foi arrastada.
    zoom: f32 = 1,
    pan_x: f32 = 0,
    pan_y: f32 = 0,
};

/// Arquivo escolhido para ir junto com a próxima mensagem.
pub const Upload = struct {
    /// Caminho completo (c_allocator).
    path: [:0]u8,
    size: u64,
    /// Tamanho da imagem (0 = não é imagem).
    width: u16 = 0,
    height: u16 = 0,
    /// Vai como spoiler (SPOILER_ no nome).
    spoiler: bool = false,
    /// Texto alternativo (c_allocator; vazio = nenhum).
    alt: []u8 = &.{},
    /// Uma imagem parada que o editor abre (JPEG, PNG sem animação, BMP): ganha o
    /// botão Editar no cartão (ui/editor_imagem.zig).
    editavel: bool = false,
    /// Um tipo que a compressão conhece (core/compressao.zig): ganha o botão no cartão.
    comprime: bool = false,

    pub fn name(u: *const Upload) []const u8 {
        return std.fs.path.basename(u.path);
    }
};

pub const Scroll = struct {
    pos: f32 = -1,
    target: f32 = 0,
    stick_bottom: bool = true,
    /// Primeira mensagem visível da última vez e onde ela estava: se algo em
    /// cima mudou de altura (antigas chegaram, uma prévia abriu, cortou), a
    /// rolagem anda junto e o que a pessoa está lendo não pula.
    anchor_id: Id = 0,
    anchor_off: f32 = 0,
    /// O botão de voltar ao fim fica no canto esquerdo: no quadro anterior, um texto
    /// alinhado à direita (árabe, hebraico), que começa justamente no canto direito,
    /// passava embaixo dele.
    jump_left: bool = false,
};

pub const Toast = struct {
    buf: [160]u8 = undefined,
    len: usize = 0,
    until_ms: i64 = 0,
    is_error: bool = false,

    pub fn text(t: *const Toast) []const u8 {
        return t.buf[0..t.len];
    }
};

pub const PaletteItem = struct {
    label: []const u8,
    hint: []const u8 = "",
    /// `setting`: índice em settings_state.fields(); `page`: página das configurações.
    /// `plugin`: índice em `Engine.list` (abre o painel). `tab_set`: índice em
    /// `State.conjuntos.sets` (troca para ele).
    kind: enum { channel, guild, theme, action, setting, page, plugin, tab_set },
    id: Id = 0,
    index: usize = 0,
    score: i32 = 0,
};

pub const Palette = struct {
    open: bool = false,
    query: [128]u8 = @splat(0),
    selected: usize = 0,
    focus: bool = false,
    /// Encaminhando esta mensagem: a paleta só mostra e escolhe o destino.
    forward: Id = 0,
    items: std.ArrayList(PaletteItem) = .empty,
    /// Textos montados para os itens (liberados ao reconstruir a lista).
    arena: std.heap.ArenaAllocator = .init(std.heap.c_allocator),
};

pub const State = struct {
    gpa: std.mem.Allocator,
    guild: Id = 0,
    /// Canais abertos em abas; `tab` é a ativa.
    tabs: std.ArrayList(Id) = .empty,
    tab: usize = 0,
    /// Conjuntos de abas da conta e o em uso (app_conjuntos.zig).
    conjuntos: @import("../core/conjuntos.zig").List = .{},
    /// Último canal aberto em cada servidor.
    last_channel: std.AutoHashMapUnmanaged(Id, Id) = .empty,
    /// Tela de amigos aberta (no lugar da conversa, nas mensagens diretas).
    friends: bool = false,
    /// Aba da tela de amigos: 0 online, 1 todos, 2 pendentes, 3 bloqueados.
    friends_tab: u8 = 0,
    /// DM pedida ao Discord: abre quando o canal chegar.
    pending_dm: Id = 0,
    /// Com `pending_dm`: a mensagem para ir quando a DM abrir (um resultado da busca em
    /// todas as DMs numa DM fechada).
    pending_dm_jump: Id = 0,
    voice: ?Id = null,
    voice_guild: Id = 0,
    voice_status: @import("../core/event.zig").VoiceStatus = .disconnected,
    /// Mixer aberto na barra de voz.
    voice_mixer: bool = false,
    /// A nossa câmera ligada na call (nunca liga sozinha; sair da call desliga).
    camera: bool = false,
    /// A prévia da câmera aberta em Configurações → Voz → Vídeo.
    camera_previa: bool = false,
    /// A nossa transmissão em foco no lugar da grade (ui/tela_ui.zig).
    tela_foco: bool = false,
    /// A tela da call (a grade com cada um) no lugar da conversa; só vale com
    /// `voice` numa call de servidor (ui/call_grid.zig).
    call_view: bool = false,
    /// O que estava na tela antes de abrir a tela da call (o servidor, ou os amigos):
    /// voltar para a conversa devolve.
    call_prev_guild: Id = 0,
    call_prev_friends: bool = false,
    /// Volume de cada pessoa na call (0..2) e o "Silenciar para mim", separados.
    volumes: @import("../core/volumes.zig").Volumes = .{},
    /// Os atalhos trocados em Configurações → Atalhos de teclado (ui/atalhos.zig).
    teclas: @import("atalhos.zig").Personalizados = .{},
    voice_save_ms: i64 = 0,
    /// Ping da call (heartbeat do gateway de voz); 0 = ainda não mediu.
    voice_ping_ms: u32 = 0,
    /// O microfone ou a saída da call não abriram (a barra de voz avisa).
    voice_mic_failed: bool = false,
    voice_out_failed: bool = false,
    muted: bool = false,
    deafened: bool = false,
    /// Falso mudo / falso ensurdecido: parece mutado/surdo na call mas continua ouvindo e falando.
    fake_muted: bool = false,
    fake_deafened: bool = false,
    collapsed: std.AutoHashMapUnmanaged(Id, void) = .empty,
    /// Pastas de servidores abertas na barra.
    open_folders: std.AutoHashMapUnmanaged(u64, void) = .empty,
    /// A caixa de mensagem. Cabe mais que o limite do Discord (2000 caracteres, 4000 com
    /// o Nitro, até 4 bytes cada): o que passar dele vai em várias com "Enviar em N
    /// mensagens" (core/dividir.zig).
    input: [16384]u8 = @splat(0),
    /// O app recusou o Enter por passar do limite depois de as menções virarem <@id>: a
    /// caixa oferece dividir mesmo com o texto dela abaixo do limite. Sai ao editar.
    split_offer: bool = false,
    /// "Enviar em N mensagens" andando (app_dividir.zig): em que conversa e quantas já
    /// foram de quantas. A caixa daquela conversa mostra.
    split_status: ?struct { channel: Id, sent: u16, total: u16 } = null,
    focus_input: bool = true,
    scroll: std.AutoHashMapUnmanaged(Id, Scroll) = .empty,
    palette: Palette = .{},
    settings: Settings = .{},
    popup: Popup = .none,
    /// Aba do perfil grande: 0 atividade, 1 amigos em comum, 2 servidores em comum.
    profile_tab: u8 = 0,
    /// Editando a nota do perfil (texto em `note_input`).
    note_editing: bool = false,
    /// Até 256 caracteres (4 bytes cada, no pior caso): editar não corta o fim.
    note_input: [1025]u8 = @splat(0),
    /// Caixa de texto do cartão de perfil ("Mensagem @fulano").
    popup_input: [256]u8 = @splat(0),
    reply_to: Id = 0,
    /// Respondendo, o autor é mencionado (o "@ LIGADO" da barra). A última
    /// escolha vale até fechar o app.
    reply_ping: bool = true,
    /// Opções da próxima mensagem (silenciosa, sem prévias, sem menções):
    /// voltam ao normal depois de enviar.
    send_opts: @import("../core/envio.zig").SendOpts = .{},
    editing: Id = 0,
    /// O conteúdo de `input` mudou por fora: a caixa de texto deve recarregar.
    input_sync: bool = false,
    edit_last: bool = false,
    selection: Selection = .{},
    jump: Id = 0,
    /// A busca em volta de `jump` já foi pedida (a lista espera a resposta).
    jump_asked: Id = 0,
    jump_until_ms: i64 = 0,
    /// A janela está em foco neste quadro.
    window_focused: bool = true,
    muted_channels: std.AutoHashMapUnmanaged(Id, void) = .empty,
    /// DMs fixadas no topo (por conta) e os servidores que escondem os canais
    /// silenciados: só neste computador, no settings.kdl (core/locais.zig).
    locais: @import("../core/locais.zig").Locais = .{},
    /// Palavras de alerta, filtro, ignorados e modo foco (core/filtros.zig).
    filtros: @import("../core/filtros.zig").Filtros = .{},
    /// Os jogos do "Jogando …" pelo processo aberto (core/jogos.zig).
    jogos: @import("../core/jogos.zig").Lista = .{},
    /// Os gatilhos e as listas "sempre notificar" e "não tocar" (core/gatilhos.zig).
    gatilhos: @import("../core/gatilhos.zig").Lista = .{},
    /// Notificações, status personalizado e o resto da conta no Discord.
    conta: @import("../core/conta.zig").State = .{},
    /// Segurança e privacidade da conta no Discord (core/seguranca.zig).
    seguranca: @import("../core/seguranca.zig").State = .{},
    /// Rascunho de cada canal (ui/rascunhos.zig).
    drafts: @import("rascunhos.zig").Drafts = .{},
    toast: Toast = .{},
    viewer: ?Viewer = null,
    uploads: std.ArrayList(Upload) = .empty,
    /// Quanto pode ter um arquivo na conversa aberta (app_comprimir.zig mantém).
    limite_anexo: u64 = @import("../core/compressao.zig").limite_base,
    /// Contador de "geração" do tema (invalida caches de layout).
    theme_gen: u8 = 0,
    nonce: u64 = 1,
    /// Último "digitando" enviado (o Discord pede no máximo um a cada 8 s).
    typing_sent_ms: i64 = 0,
    /// Mensagens salvas da conta (ui/saved.zig lê e grava o arquivo).
    saved: @import("../core/saved.zig").List = .{},
    /// Lembretes da conta (ui/lembretes.zig lê e grava o arquivo).
    lembretes: @import("../core/lembretes.zig").List = .{},
    /// Mensagens nossas marcadas para se apagar (ui/autodestruir.zig lê e grava o arquivo).
    autodestruir: @import("../core/autodestruir.zig").Lista = .{},
    /// Mensagens agendadas da conta (ui/agendadas.zig lê e grava o arquivo).
    agendadas: @import("../core/agendadas.zig").Lista = .{},
    /// Tempo de fala da call em que estamos (app_tempo_fala.zig), e o da última que
    /// acabou, para o resumo (`tempo_fala_resumo`: o cartão está na tela).
    tempo_fala: @import("../core/tempo_fala.zig").Contagem = .{},
    tempo_fala_ultimo: @import("../core/tempo_fala.zig").Contagem = .{},
    tempo_fala_resumo: bool = false,
    /// Quando o cartão apareceu pela primeira vez (ms; 0 = ainda não): ele sai sozinho
    /// `ui/tempo_fala.zig` `resumo_ms` depois.
    tempo_fala_resumo_ms: i64 = 0,
    /// Buffers reaproveitados a cada quadro pela lista de mensagens.
    offsets: std.ArrayList(f32) = .empty,
    groups: std.ArrayList(u8) = .empty,

    pub fn activeChannel(s: *const State) ?Id {
        return if (s.tab < s.tabs.items.len) s.tabs.items[s.tab] else null;
    }

    /// GIFs e emojis animados tocam sozinhos só com a janela em foco, como no
    /// Discord: visível sem foco (outro monitor, atrás de um jogo) cada quadro
    /// deles redesenharia o app inteiro. Com o mouse em cima, tocam mesmo assim.
    pub fn autoplayGifs(s: *const State) bool {
        return s.settings.autoplay_gifs and s.window_focused;
    }

    pub fn scrollOf(s: *State, ch: Id) *Scroll {
        const gop = s.scroll.getOrPut(s.gpa, ch) catch @panic("OOM");
        if (!gop.found_existing) gop.value_ptr.* = .{};
        return gop.value_ptr;
    }

    /// Aviso rápido no topo, nos dois idiomas: showToast(now, false, "copiado ✓", "copied ✓", .{}).
    pub fn showToast(s: *State, now_ms: i64, is_error: bool, comptime pt: []const u8, comptime en: []const u8, args: anytype) void {
        const out = i18n.fmt(&s.toast.buf, pt, en, args);
        s.toast.len = out.len;
        s.toast.until_ms = now_ms + if (is_error) @as(i64, 6000) else 1800;
        s.toast.is_error = is_error;
    }
};
