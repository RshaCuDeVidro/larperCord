//! Valores das configurações. Todas têm efeito de verdade (o que ainda não
//! existe não aparece aqui até existir).
//! São salvos em ~/.config/larpercord/settings.kdl.
const std = @import("std");
const L = @import("../core/lsp.zig");
const sons = @import("../core/sons.zig");
const kdl_file = @import("../theme/kdl.zig");
const anim = @import("anim.zig");

pub const Page = enum {
    conta,
    privacidade,
    filtros,
    aparencia,
    mascote,
    acessibilidade,
    chat,
    voz,
    notificacoes,
    atalhos,
    idioma,
    rede,
    avancado,
    desempenho,
    lsp,
    /// O catálogo dos recursos que dá para ligar e desligar (ui/recursos.zig).
    recursos,
    plugins,
    atualizacoes,
    novidades,
    sobre,
    /// A privacidade da conta no Discord (ui/settings_privacidade_discord.zig).
    privacidade_discord,
    /// Os apps autorizados, os aparelhos conectados e as conexões da conta.
    apps,
    dispositivos,
    conexoes,
    /// Animações: o interruptor geral, seguir o sistema, velocidade, estilo e os grupos
    /// (ui/settings_animacoes.zig).
    animacoes,
};

/// Texto curto salvo nas configurações (o proxy). Tamanho fixo: as
/// configurações são copiadas e comparadas byte a byte.
pub const Text = struct {
    len: u8 = 0,
    buf: [255]u8 = @splat(0),

    pub fn slice(t: *const Text) []const u8 {
        return t.buf[0..t.len];
    }

    pub fn set(t: *Text, s: []const u8) void {
        const n = @min(s.len, t.buf.len);
        // `s` pode ser o próprio texto (o nome guardado de um dispositivo que sumiu):
        // zerar antes de copiar apagaria a origem.
        var tmp: [255]u8 = undefined;
        @memcpy(tmp[0..n], s[0..n]);
        t.* = .{};
        @memcpy(t.buf[0..n], tmp[0..n]);
        t.len = @intCast(n);
    }
};

pub const split_two_default: i16 = 500;
pub const split_three_a_default: i16 = 333;
pub const split_three_b_default: i16 = 667;

pub const Settings = struct {
    open: bool = false,
    page: Page = .aparencia,

    // Aparência / acessibilidade
    font_scale: f32 = 1.0,
    /// Tamanho de toda a interface, por cima da escala do sistema.
    ui_scale: f32 = 1.0,
    /// Traço e encaixe das letras nos pixels (ui/fonts.zig).
    text_weight: f32 = 1,
    text_hinting: u8 = 0,
    /// Famílias escolhidas nas Configurações entre as instaladas no dispositivo
    /// (vazia = a que o tema pede; a lista vem de ui/fonts.zig).
    font_ui: Text = .{},
    font_mono: Text = .{},
    /// Limites de memória, em Desempenho: imagens e cada GIF (MB), e mensagens somando os canais.
    image_cache_mb: f32 = 32,
    gif_limit_mb: f32 = 32,
    message_budget: f32 = 2000,
    /// Revisão dos limites no arquivo: sem ela, ele é de antes da 0.6.2 (ver `migrateLimits`).
    limits_rev: u8 = 1,
    compact: bool = false,
    show_avatars: bool = true,
    reduce_motion: bool = false,
    /// Configurações → Animações (ui/settings_animacoes.zig). O interruptor geral é o
    /// `reduce_motion` ao contrário. Seguir o sistema (GNOME, KDE, Windows), a velocidade
    /// (0,5 a 2, vezes a do tema), o estilo (anim.Choice: 0 = o do tema, 1 = suave, 2 = mola,
    /// 3 = nenhum) e um interruptor por grupo (anim.Group).
    anim_follow_system: bool = false,
    anim_speed: f32 = 1,
    anim_style: u8 = 0,
    anim_conversa: bool = true,
    anim_navegacao: bool = true,
    anim_popups: bool = true,
    anim_voz: bool = true,
    anim_hover: bool = true,
    anim_enfeites: bool = true,
    anim_fundo: bool = true,
    /// A linha escolhida nas listas (canais, DMs, o menu das Configurações): 0 = um fundo só
    /// que desliza até a nova (ui/realce.zig), 1 = cada linha esmaece o dela.
    anim_selecao: u8 = 0,
    clock_24h: bool = true,
    show_member_list: bool = true,
    show_status_bar: bool = true,
    underline_links: bool = true,
    role_colors: bool = true,
    /// Status como um anel em volta da foto (em vez da bolinha).
    status_ring: bool = false,
    /// Cor de destaque: 0 = a do tema, 1..8 = as da paleta.
    accent: u8 = 0,
    /// Cantos: 0 = os do tema, 1 = retos, 2 = suaves, 3 = redondos.
    corners: u8 = 0,
    /// Papel de parede (ui/wallpaper.zig): o caminho de uma imagem do disco, escolhida
    /// no seletor (vazio = nenhuma), o quanto ela escurece em direção ao fundo do
    /// tema, em porcentagem (0 a 90), e como ela ocupa o espaço: 0 = o `fit=` do tema
    /// (`cover` num tema sem `wallpaper`), 1 = cover, 2 = contain, 3 = tile, 4 = center.
    wallpaper: Text = .{},
    wallpaper_dim: u8 = 45,
    wallpaper_fit: u8 = 0,
    /// O mascote do app (ui/mascote.zig): a abertura, o "Sobre" e o ícone da janela,
    /// da bandeja e do menu de aplicativos. 0 = Terminal (o principal), 1 = Clássico.
    mascot: u8 = 0,
    /// A abertura do Terminal (ui/mascote_terminal.zig `Opening`): 0 = boot de terminal,
    /// 1 = chuva de código, 2 = TV sintonizando, 3 = pixels, 4 = portal, 5 = sortear a cada vez.
    mascot_opening: u8 = 0,
    /// O mascote que mora no canto, em cima da caixa de mensagem (ui/mascote_pet.zig).
    mascot_pet: bool = true,
    /// A vida própria dele (ui/mascote_pet.zig): 0 = desligada, 1 = calma, 2 = normal,
    /// 3 = agitada (de quanto em quanto tempo ele faz alguma coisa sozinho).
    mascot_life: u8 = 2,
    /// Passeia pela janela e pula junto quando você troca de canal.
    mascot_roam: bool = true,
    /// Brinca com a interface: "digitando…", mensagem apagada e editada, o botão de
    /// voltar ao fim, a janela redimensionada e a DM que chega.
    mascot_ui: bool = true,
    /// Brinca com a setinha do mouse parada perto dele.
    mascot_cursor: bool = true,
    /// Espera você com a janela sem foco, acampa quando você some e comemora a volta.
    mascot_away: bool = true,
    /// Reage ao que você digita (ui/mascote_reacoes.zig): tudo em maiúsculas, spoiler,
    /// bloco de código, mensagem longa, "@", "#" e "/", apagar muito e os segredos.
    mascot_typing: bool = true,
    /// Brincadeiras: o d20 do envio, o emoji, o link e a imagem soltos em cima dele, o
    /// esconde-esconde e as teclas Ctrl+K, Ctrl+S, Ctrl+P, Ctrl+X, Ctrl+V e Esc.
    mascot_games: bool = true,
    /// A plantinha do lado dele, os dias em que ela cresceu e o último dia de uso
    /// (dias desde 1970, no fuso daqui).
    mascot_plant: bool = true,
    mascot_plant_days: u8 = 0,
    mascot_plant_day: i16 = 0,
    mascot_plant_wilted: bool = false,
    /// O visual do Terminal (Configurações → Mascote → Personalizar) em uma linha
    /// (ui/mascote_visual.zig `writeCompact`: só o que não é o padrão); vazio = o de sempre.
    mascot_look: Text = .{},
    /// As posições, os tamanhos e o formato do Terminal (Personalizar: as alturas e os
    /// Mais ajustes) em uma linha (ui/mascote_visual.zig `writeTweaks`); vazio = os de
    /// sempre. À parte de `mascot_look` para os dois caberem.
    mascot_tweaks: Text = .{},
    /// O nome dele (Personalizar → Nome), que aparece com o mouse em cima do mascote do
    /// canto; vazio = sem nome.
    mascot_name: Text = .{},
    /// O arquivo de mascote escolhido (<config>/larpercord/mascots/<nome>.kdl, sem o
    /// ".kdl"); vazio = o visual de `mascot_look`.
    mascot_file: Text = .{},
    /// O chapéu das datas especiais no mascote do canto, quando ele não tem um escolhido.
    mascot_date_hats: bool = true,
    /// O renderizador do SDL (Configurações → Desempenho): "" = automático, ou o nome
    /// de um que o SDL lista ("vulkan", "opengl", "direct3d11"…). Vale no próximo
    /// início; o que não abrir volta para o automático (platform/window.zig).
    renderer: Text = .{},
    /// O tempo da call ao lado de cada canal de voz (ui/voice_timer.zig): ligado, o
    /// formato (um de core/voice_timer.zig `presets`, ou `custom_index` com o
    /// `voice_timer_pattern` da pessoa).
    voice_timer: bool = true,
    voice_timer_format: u8 = 0,
    voice_timer_pattern: Text = .{},
    /// Os contadores embaixo do botão das mensagens diretas: amigos online e servidores
    /// (ui/contadores.zig).
    rail_counters: bool = true,
    /// Os canais de voz que o Discord esconde, com gente dentro (core/canal_oculto.zig).
    show_hidden_channels: bool = false,
    /// As mensagens salvas e os lembretes também na conta do Discord, junto com o app
    /// oficial (app_salvas.zig); desligado, ficam só neste computador.
    saved_sync: bool = true,
    /// Os prazos do "Apagar depois de…" ("5m 1h 8h 24h 7d"; vazio = esses de sempre;
    /// core/autodestruir.zig `lerPresets`), editados em Configurações → Recursos.
    self_destruct_presets: Text = .{},
    /// Os ícones de onde cada pessoa está conectada (ui/plataformas.zig).
    platform_icons: bool = true,
    /// Os pontinhos de "digitando" nas listas de canais e de DMs.
    channel_typing: bool = true,
    /// A última mensagem de alguém no servidor, no perfil (ui/ultima_msg.zig, que pergunta
    /// à busca do Discord quando o perfil abre).
    profile_last_message: bool = true,
    /// "Membros por cargo" no menu do servidor e o clique numa menção de cargo
    /// (ui/membros_cargo.zig). Desligado, a entrada some e a menção fica como antes.
    role_members: bool = true,
    /// A busca de mensagens pergunta ao Discord sozinha depois de um segundo sem digitar
    /// (ui/search.zig). Desligado, só o Enter pergunta.
    search_discord_typing: bool = true,
    /// Quanto cada um falou na call (core/tempo_fala.zig): o resumo ao sair e o botão na
    /// barra da call. Só na memória.
    talk_time: bool = true,
    /// Falso ensurdecido (e falso mudo): aparece surdo/mutado para os outros na call mas
    /// continua ouvindo e falando normalmente.
    fake_deafen: bool = true,
    /// Os nomes e fotos antigos de quem o app viu (core/historico_perfis.zig), no perfil.
    /// Desligado, nada é anotado nem lido.
    profile_history: bool = true,
    /// Quem entrou e saiu de cada canal de voz com o app aberto (core/historico_calls.zig).
    call_history: bool = true,
    /// "Visto por último" (core/visto.zig, ui/visto.zig): quando o app viu cada amigo (e
    /// cada pessoa de DM) online pela última vez, no perfil e no topo da DM. Desligado,
    /// nada é anotado, lido nem gravado.
    last_seen: bool = true,
    /// Os menus do botão direito (mensagem, pessoa, canal e servidor) juntam o que se usa
    /// menos em submenus (ui/submenu.zig); desligado, cada um é a lista de sempre.
    menu_submenus: bool = true,

    // Chat
    show_spoilers: bool = false,
    autoplay_gifs: bool = true,
    /// Imagens e GIFs que vêm de links (embeds).
    show_embeds: bool = true,
    /// Emoji e figurinha que só o Nitro mandaria vão como imagem: o emoji como link do
    /// CDN, a figurinha como imagem anexada (core/artwork.zig). Desligado de começo; o
    /// que o canal ou o servidor bloqueia fica trancado de qualquer jeito.
    nitro_as_image: bool = false,
    /// Modo economia: imagens, avatares e anexos só baixam ao clicar.
    data_saver: bool = false,
    /// Prévia do markdown acima da caixa de texto, quando tem formatação.
    md_preview: bool = true,
    /// Barra de formatação: com texto selecionado na caixa, os botões põem e tiram o
    /// Markdown do Discord em volta dele (core/formatar.zig).
    md_bar: bool = true,
    /// Mensagem maior que o limite da conta: a caixa oferece mandar em várias, cortadas
    /// entre parágrafos e frases (core/dividir.zig, app_dividir.zig).
    split_long: bool = true,
    /// Texto colado que não cabe numa mensagem vira um .txt na bandeja (ui/caixa_ajudas.zig).
    paste_to_file: bool = true,
    /// Tabela copiada de uma planilha vira um bloco alinhado (core/tabela_texto.zig).
    paste_table: bool = true,
    /// "=350*12" e Tab na caixa: o resultado (core/conta.zig).
    calc_tab: bool = true,
    /// Pergunta antes de mandar um cartão, CPF, chave ou token (core/sensivel.zig).
    sensitive_warning: bool = true,
    /// O @ na barra que aparece com o mouse em cima da mensagem de outra pessoa: a
    /// menção dela vai para a caixa, onde está o cursor.
    mention_button: bool = true,
    /// Um quadradinho da cor antes de cada código de cor nas mensagens (`#ff5500`, `rgb(…)`,
    /// `hsl(…)`; core/codigo_cor.zig, ui/rich.zig). Desligado, nada é procurado nem desenhado.
    color_swatches: bool = true,
    /// Embaixo de uma mensagem com link para outra mensagem do Discord, um cartão com quem
    /// escreveu e o começo do texto (core/link_mensagem.zig, ui/link_mensagem.zig). Desligado,
    /// nada é pedido nem desenhado.
    message_link_previews: bool = true,
    /// Os botões à direita da caixa de texto (microfone, opções de envio, GIF, emoji) ficam
    /// atrás de um botão só, e o texto ganha o lugar (ui/comp_messages.zig). Desligado de
    /// começo: a caixa de sempre. `composer_icons_hover`: com o mouse em cima da caixa, a
    /// fileira aparece sozinha (só vale com a de cima).
    composer_hide_icons: bool = false,
    composer_icons_hover: bool = false,
    /// Texto em voz alta (core/fala.zig, platform/fala.zig): `tts` é o "Permitir a
    /// reprodução e o uso do /tts" do Discord; `tts_receive`, quando ler as mensagens que
    /// vêm com TTS (0 nunca, 1 no canal aberto, 2 em todos); `tts_own`, ler também as
    /// nossas; a voz (vazia = a do idioma da interface), a velocidade e o volume (0 a 100).
    tts: bool = true,
    tts_receive: u8 = 1,
    tts_own: bool = false,
    tts_voice: Text = .{},
    tts_rate: u8 = 50,
    tts_volume: u8 = 100,
    /// Correção ortográfica na caixa de mensagem, com o dicionário do sistema
    /// (ui/corretor.zig, platform/corretor.zig). Desligada, nada é carregado.
    spellcheck: bool = true,
    /// "Procurar na web" no visualizador de imagens, e em qual site (core/busca_imagem.zig
    /// `Engine`: 0 Google Lens, 1 Bing, 2 Yandex, 3 TinEye). Só o endereço vai, no clique.
    image_search: bool = true,
    image_search_engine: u8 = 0,
    /// "Ver o que tem dentro" nos .zip da conversa: só o fim do arquivo é baixado
    /// (core/zip.zig, net/zip_rede.zig).
    zip_peek: bool = true,
    /// "Ver" nos arquivos de texto, planilhas e PDFs da conversa (ui/ver_arquivo.zig).
    file_view: bool = true,
    /// O clique num arquivo baixa aqui, com o andamento (ui/exportar.zig), em vez do navegador.
    download_inside: bool = true,
    /// Onde: 0 = Downloads, 1 = uma pasta por servidor, 2 = uma por tipo (em Downloads/larperCord).
    download_folders: u8 = 0,
    /// Arrastar imagens e arquivos da conversa para outro programa (ui/arrastar_fora.zig).
    drag_out: bool = true,
    /// "Imagem" nos blocos de código (ui/codigo_imagem.zig).
    code_image: bool = true,
    /// "Apagar depois de…" no menu da nossa mensagem e na caixa (core/autodestruir.zig).
    /// Desligado, nada novo é marcado; as já marcadas continuam até a hora.
    self_destruct: bool = true,
    /// "Enviar depois…" nas opções da caixa (core/agendadas.zig). Desligado, a opção, a faixa
    /// em cima da caixa e a lista somem, nada sai e o laço não acorda por elas; as que já
    /// estavam agendadas ficam guardadas no arquivo, pausadas.
    send_later: bool = true,
    /// O "(editado)" mostra o que mudou, palavra por palavra, nas edições que o app viu
    /// (core/diff_palavras.zig). Desligado, nada é guardado.
    edit_diff: bool = true,
    /// Duplo clique no espaço vazio de uma mensagem (ui/comp_messages.zig): na de outra
    /// pessoa responde, na nossa edita. Na palavra continua selecionando.
    double_click_reply: bool = true,
    /// Mensagem com mais de 18 linhas (ou um bloco de código com mais de 25) aparece cortada,
    /// com "Mostrar mais" (ui/mensagem_extras.zig). Desligado, todas inteiras.
    collapse_long: bool = true,
    /// O botão do microfone na caixa de texto (e o atalho dele): grava um áudio e
    /// manda como um anexo .ogg comum (ui/gravar_audio.zig).
    record_audio: bool = true,
    /// Canal com não lidas abre na primeira delas, como no Discord (senão, no fim).
    open_at_unread: bool = true,
    /// As barrinhas que acompanham o som enquanto um áudio da conversa toca
    /// (ui/audio_player.zig). Desligado, só a barra de progresso anda (menos quadros).
    audio_visualizer: bool = true,
    /// Pasta com as bibliotecas do FFmpeg escolhida à mão (vazia = procurar sozinho;
    /// platform/ffmpeg.zig). Só entra uma pasta conferida.
    ffmpeg_dir: Text = .{},

    // Largura dos painéis (ui/resize.zig): quanto a pessoa alargou em relação ao
    // que o tema pede, em pixels, e as divisas da tela dividida, em milésimos.
    width_channels: i16 = 0,
    width_members: i16 = 0,
    split_two: i16 = split_two_default,
    split_three_a: i16 = split_three_a_default,
    split_three_b: i16 = split_three_b_default,
    /// A janela flutuante (app_flutuante.zig): onde e de que tamanho ela estava, nas
    /// coordenadas do SDL. Largura 0 = nunca aberta; no Wayland a posição não vale.
    pip_x: i16 = 0,
    pip_y: i16 = 0,
    pip_w: i16 = 0,
    pip_h: i16 = 0,

    /// Pergunta ao GitHub se há versão nova ao abrir o app.
    check_updates: bool = true,
    /// Achou versão nova: baixa e instala sozinho (ela abre na próxima vez). Desligado
    /// de começo: tem quem prefira escolher a hora.
    auto_update: bool = false,
    /// A versão mais nova cujo cartão "O que há de novo" já apareceu (core/novidades.zig):
    /// vale para qualquer jeito de atualizar (o app, o pacman, o AUR, o instalador).
    whats_new_seen: Text = .{},

    // Privacidade (o proxy fica na página Rede)
    send_typing: bool = true,
    /// Foto e vídeo vão sem a localização e os dados da câmera: a rede manda uma cópia
    /// limpa (net/envio_limpo.zig) e o arquivo da pessoa não muda.
    strip_metadata: bool = true,
    /// Mensagens apagadas ficam na tela (marcadas) e as editadas guardam o
    /// texto original. Só neste computador.
    message_log: bool = false,
    /// GIFs do Tenor/Giphy direto do site deles (eles veem o IP).
    gif_hosts: bool = false,
    /// Colunas do mosaico do seletor de GIFs na vista pequena, de 2 a 6 (o zoom: Ctrl+roda
    /// ou os botões − e + dele). A vista grande mostra GIFs do mesmo tamanho, em mais colunas.
    gif_columns: u8 = 2,
    /// O botão "Aa" em cada GIF do seletor: legendar o GIF (a barra de meme ou o balão de fala)
    /// e mandar o GIF novo como anexo (ui/legenda_gif.zig). Desligado, o botão some.
    gif_caption: bool = true,
    /// A aparência e a saída da última legenda numa linha (core/legenda_projeto.zig
    /// `escreverAjustes`); vazio = o padrão. Os textos nunca vão para cá.
    gif_caption_look: Text = .{},
    /// Um anexo acima do limite do Discord abre a janela de comprimir, e os da bandeja ganham
    /// o botão (ui/comprimir.zig). Desligado, o arquivo grande só é recusado.
    comprimir_anexos: bool = true,
    /// Acima do limite, comprime com o padrão sem abrir a janela.
    comprimir_sozinho: bool = false,
    /// Esconde o e-mail e o @usuário na conta.
    streamer_mode: bool = false,
    /// Aviso antes de entrar num servidor por convite (ui/entrada.zig).
    join_warning: bool = true,
    /// Domínios em que a pessoa confia: os links mascarados e os dos cartões abrem sem
    /// perguntar (core/link_seguro.zig). Separados por espaço, o mais novo primeiro.
    trusted_domains: Text = .{},
    /// Proxy (socks5h://127.0.0.1:9050…): vazio = conexão direta. Só a mídia
    /// de fora passa por ele, ou tudo com `proxy_all` (net/proxy.zig).
    proxy: Text = .{},
    proxy_all: bool = false,
    /// Emojis usados há pouco, do mais novo para o mais velho (ui/emoji_picker.zig).
    emoji_recent: Text = .{},
    /// Últimas mensagens de cada canal em disco (abrir na hora, busca offline).
    message_cache: bool = true,
    /// Texto dentro das imagens (app_ocr.zig): com o Tesseract instalado, as imagens que a
    /// conversa já baixou são lidas com o app parado e o texto entra na busca local. Só
    /// neste computador; desligado de começo.
    ocr_images: bool = false,
    /// Rich Presence: jogos e apps mostram a atividade pelo discord-ipc
    /// (net/rpc_ipc.zig). Desligado, nada escuta.
    rich_presence: bool = false,
    /// "Jogando …" pelo processo aberto: a lista de jogos (core/jogos.zig) é
    /// conferida de tempos em tempos (app_presenca.zig). Desligado, nada olha os
    /// processos. Começa desligado: mostra o que a pessoa tem aberto.
    show_game: bool = false,
    /// Com `show_game`: os jogos da lista do Discord (core/detectaveis.zig) também
    /// aparecem, sem estar na lista da pessoa. A lista (uns MB) só é baixada com isto
    /// ligado, no máximo uma vez por dia (net/detectaveis_net.zig).
    detect_games: bool = false,
    /// Spotify local: o que está tocando nele vira a atividade (Listening to
    /// …), sem aplicação nenhuma (net/spotify_presenca.zig). Desligado, nada
    /// é detectado.
    spotify_presence: bool = false,

    /// Nosso status: 0 online, 1 ausente, 2 não perturbe, 3 invisível.
    /// Reaplicado ao conectar.
    my_status: u8 = 0,
    /// "Ausente" sozinho (app_ausente.zig): depois de `idle_minutes` sem mexer, o
    /// status que vai para o Discord vira ausente (não com "não perturbe" nem
    /// "invisível") e o celular passa a receber as notificações. Desligado, nunca
    /// (a bandeja continua mandando as notificações para o celular).
    auto_idle: bool = true,
    idle_minutes: u8 = 10,

    // Notificações (DMs e menções)
    desktop_notifs: bool = true,
    /// "Marcar como lida" e "Responder" nas notificações de mensagens (app_notificacao.zig).
    notif_reply: bool = true,
    /// O texto da mensagem na notificação, no aviso dentro do app e no dos gatilhos.
    /// Desligado (ou no modo streamer), só quem mandou e onde, com "Mensagem nova".
    notif_content: bool = true,
    /// A foto de quem mandou na notificação do sistema, no lugar do ícone do app.
    notif_avatar: bool = true,
    /// O aviso dentro do app (ui/avisos_app.zig) para DMs e menções que chegam com a
    /// janela à vista e outra conversa aberta. Desligado de começo.
    notif_inapp: bool = false,
    taskbar_flash: bool = true,
    /// O som de mensagem nova (core/aviso.zig decide quando; o som em si é o
    /// `sound_message` abaixo, com os da call).
    message_sound: bool = true,
    /// Os gatilhos (core/gatilhos.zig, a lista no settings.kdl): desligado, nenhuma
    /// regra é olhada.
    triggers: bool = true,
    /// O "Comando" dos gatilhos roda um programa deste computador. Desligado de começo:
    /// é coisa de quem sabe o que está rodando.
    trigger_commands: bool = false,

    // Voz (net/voz_audio.zig, core/voz.zig)
    /// Nome do microfone e da saída; vazio = padrão do sistema. Se o dispositivo
    /// sumiu, usa o padrão e o nome fica guardado para quando ele voltar.
    voice_mic: Text = .{},
    voice_out: Text = .{},
    /// Volumes em % (0..200).
    voice_in_gain: u8 = 100,
    voice_out_gain: u8 = 100,
    /// Limiar da detecção de voz: posição na barra (0..100; -80..0 dB).
    voice_sens: u8 = 39,
    /// O limiar segue o ruído de fundo em vez de `voice_sens`.
    voice_auto: bool = false,
    /// Aperte para falar, com a tecla ou o botão em `voice_key` ("k:44", "m:4").
    voice_ptt: bool = false,
    voice_key: Text = .{},
    voice_highpass: bool = true,
    voice_gate: bool = false,
    /// Supressão de ruído: o número de `core/ruido.zig` Mode (0 desligada, 1 RNNoise).
    voice_denoise: u8 = 1,
    /// Cancelamento de eco na call (core/eco.zig): ligado de começo, como no Discord (o app
    /// não tem como saber se é fone ou caixa de som).
    voice_echo: bool = true,
    /// Liga os avisos da call (o toque de chamada tem a escolha dele, abaixo).
    voice_sounds: bool = true,
    /// A mesa de som (ui/mesa_som.zig): os sons da pessoa para dentro do microfone. A
    /// lista em si vai em `soundboard-sound` (core/mesa_som.zig). "Ouvir também": numa
    /// call, o som toca também nos fones; "um por cima do outro": sons juntos.
    voice_soundboard: bool = true,
    soundboard_monitor: bool = true,
    soundboard_overlap: bool = false,
    /// Um som novo espera o que toca acabar (com o "um por cima do outro" desligado).
    soundboard_queue: bool = false,
    /// Baixar o seu microfone enquanto um som toca na call, e quanto dele fica (%).
    soundboard_duck: bool = false,
    soundboard_duck_level: u8 = 30,
    /// Contar quando cada som tocou, para "Recentes" e "Mais tocados" (só neste computador).
    soundboard_history: bool = true,
    /// Guardar na memória os últimos segundos de cada pessoa da call ("Gravar vozes").
    soundboard_record: bool = false,
    /// O painel: em lista em vez de grade, e o tamanho que a pessoa deixou.
    soundboard_list: bool = false,
    soundboard_w: i16 = 780,
    soundboard_h: i16 = 600,
    /// O volume geral da mesa (0 a 100%): o que vai para o microfone numa call (o que os
    /// outros ouvem) e o que você ouve (o "ouvir também", o som fora da call e as prévias de
    /// Buscar sons). O de cada som continua no dele.
    soundboard_volume: u8 = 100,
    soundboard_monitor_volume: u8 = 100,
    /// Buscar sons (ui/sons_busca_ui.zig): o site (0 MyInstants, 1 SoundButtonsWorld) e a
    /// região do MyInstants (0: Brasil com o app em português, senão Estados Unidos; 1…: o
    /// índice + 1 em core/sons_busca.zig `regioes`).
    soundboard_find_source: u8 = 0,
    soundboard_find_region: u8 = 0,
    /// Os sons da mesa de sons do Discord que chegam na call (ui/sons_discord.zig): tocam
    /// aqui, na saída da call, com este volume (0 a 100%).
    discord_sounds: bool = true,
    discord_sounds_volume: u8 = 100,
    /// O vídeo das calls (ui/video_chamada.zig): a câmera de quem está na call no quadro
    /// dele e a decodificação pela placa de vídeo quando o FFmpeg oferece.
    video_cameras: bool = true,
    video_hw: bool = true,
    /// O volume do som das transmissões que assistimos, em % (0..200).
    video_stream_volume: u8 = 100,
    /// A nossa câmera (ui/camera_ui.zig): qual (o caminho no Linux, o link no Windows;
    /// vazio = a primeira), o nome dela para mostrar, a resolução (0 = 480p, 1 = 720p), os
    /// quadros por segundo (0 = 15, 1 = 30) e se codifica pela placa de vídeo.
    video_camera: Text = .{},
    video_camera_nome: Text = .{},
    video_res: u8 = 1,
    video_fps: u8 = 1,
    video_hw_encode: bool = true,
    /// A nossa tela (ui/tela_ui.zig): a resolução (core/tela_formato.zig `daConfig`: 0 =
    /// automática, 1 = 720p, 2 = 1080p, 3 = 1440p, 4 = o tamanho da tela), os quadros por
    /// segundo (15, 30 ou 60), compartilhar o som junto e o token da escolha lembrada pelo
    /// portal (Linux; vazio: nenhum). O `tela_qualidade` de antes vira os dois (`apply`).
    tela_res: u8 = 0,
    tela_qps: u8 = 30,
    tela_som: bool = false,
    /// O som de um programa só (Configurações → Recursos): no Windows 11 a janela
    /// compartilhada manda só o som do programa dela, no Linux o painel deixa escolher um
    /// programa. Desligado, como na 0.8.3: tudo menos o larperCord no Windows 11, a saída
    /// inteira no Windows 10, todo o som no Linux, e sem a escolha.
    tela_som_app: bool = true,
    tela_token: Text = .{},
    /// Codificar a tela com (platform/codificador.zig `Modo`): 0 = automático (a placa de
    /// vídeo e, se ela não abrir, o processador), 1 = só a placa, 2 = só o processador. A
    /// qualidade automática (core/tela_auto.zig) cai para 30 q/s e depois a resolução
    /// quando o computador não dá conta. E o cursor na imagem.
    tela_codificar: u8 = 0,
    tela_auto: bool = true,
    tela_cursor: bool = true,
    /// Mudo da última vez: entrar numa call começa como estava ao sair da anterior
    /// (o atalho, o botão e o menu do dispositivo gravam aqui ao trocar).
    mute_me: bool = false,
    /// Cada som (core/sons.zig Event): a variante (Variant: 0 desligado,
    /// 1 clássico, 2..4 e 6..7 embutidos, 5 o arquivo da pessoa), o volume em %
    /// (0..200) e o arquivo copiado para <config>/larpercord/sons (só o nome).
    /// Os padrões são o pacote Suave (6); alguém entrando ou saindo da call, sem som.
    /// `sound_rev`: sem ele, o arquivo é de antes dos pacotes (ver `migrateSounds`).
    sound_rev: u8 = 1,
    sound_join: u8 = 6,
    sound_join_vol: u8 = 100,
    sound_join_file: Text = .{},
    sound_leave: u8 = 6,
    sound_leave_vol: u8 = 100,
    sound_leave_file: Text = .{},
    sound_user_join: u8 = 0,
    sound_user_join_vol: u8 = 100,
    sound_user_join_file: Text = .{},
    sound_user_leave: u8 = 0,
    sound_user_leave_vol: u8 = 100,
    sound_user_leave_file: Text = .{},
    sound_mute: u8 = 6,
    sound_mute_vol: u8 = 100,
    sound_mute_file: Text = .{},
    sound_unmute: u8 = 6,
    sound_unmute_vol: u8 = 100,
    sound_unmute_file: Text = .{},
    sound_deafen: u8 = 6,
    sound_deafen_vol: u8 = 100,
    sound_deafen_file: Text = .{},
    sound_undeafen: u8 = 6,
    sound_undeafen_vol: u8 = 100,
    sound_undeafen_file: Text = .{},
    sound_ring: u8 = 6,
    sound_ring_vol: u8 = 100,
    sound_ring_file: Text = .{},
    sound_message: u8 = 6,
    sound_message_vol: u8 = 100,
    sound_message_file: Text = .{},
    sound_trigger: u8 = 6,
    sound_trigger_vol: u8 = 100,
    sound_trigger_file: Text = .{},

    /// Volume dos vídeos em % (0..100; 0 = mudo).
    video_volume: u8 = 100,
    /// Volume dos áudios da conversa (o cartão com a forma de onda) em % (0..100; 0 = mudo).
    audio_volume: u8 = 100,

    // Erros no código (ui/settings_lsp.zig): uma linguagem de core/lsp.zig `known`
    // em cada par. Tudo desligado por padrão; ligar é sempre a pessoa quem faz.
    lsp_on_zig: bool = false,
    lsp_cmd_zig: Text = .{},
    lsp_on_python: bool = false,
    lsp_cmd_python: Text = .{},
    lsp_on_rust: bool = false,
    lsp_cmd_rust: Text = .{},
    lsp_on_cpp: bool = false,
    lsp_cmd_cpp: Text = .{},
    lsp_on_go: bool = false,
    lsp_cmd_go: Text = .{},
    lsp_on_typescript: bool = false,
    lsp_cmd_typescript: Text = .{},
    lsp_on_lua: bool = false,
    lsp_cmd_lua: Text = .{},
    /// Servidores propostos por plugins que a pessoa liberou (ver `approvalKey`).
    lsp_plugins_ok: Text = .{},

    // Atalhos
    /// Navegação estilo vim com a caixa de texto sem foco (ui/vim.zig).
    vim_keys: bool = false,

    // Avançado
    developer_mode: bool = false,
    hot_reload: bool = true,
    /// O ícone fica na bandeja da abertura até sair, como no Discord (Abrir e Sair no
    /// menu, até com a janela aberta), e fechar a janela deixa o app lá. Desligado:
    /// nenhum ícone nem processo dele, e fechar sai. Sem bandeja, fechar sai igual.
    /// (O `tray_always` de um build de desenvolvimento da 0.6.2 virou esta opção: num
    /// arquivo que ainda o tenha, ele é ignorado.)
    close_to_tray: bool = true,
    /// `larpercord ctl`: scripts e atalhos do sistema controlam o app aberto (app_ctl.zig).
    /// Desligado, não há porta nenhuma escutando.
    external_control: bool = true,
    /// O idioma: "" = seguir o sistema, "pt", "en" ou o código de um arquivo de tradução
    /// ("ja", "ru", um da pasta larpercord/i18n/). Ver ui/i18n.zig.
    language_code: Text = .{},
    /// O idioma como as versões até a 0.6 salvavam (0 = sistema, 1 = português, 2 = inglês,
    /// 3 = japonês, 4 = russo): lido de um arquivo antigo, e mantido junto com o código para
    /// uma versão antiga que abra o mesmo arquivo (os outros idiomas são 0 para ela).
    language: u8 = 0,
    /// 0 = escuro, 1 = claro, 2 = seguir o sistema.
    color_mode: u8 = 0,

    /// Os painéis estão como o tema pede?
    pub fn panelsAtDefault(s: *const Settings) bool {
        return s.width_channels == 0 and s.width_members == 0 and s.split_two == split_two_default and
            s.split_three_a == split_three_a_default and s.split_three_b == split_three_b_default;
    }

    pub fn resetPanels(s: *Settings) void {
        s.width_channels = 0;
        s.width_members = 0;
        s.split_two = split_two_default;
        s.split_three_a = split_three_a_default;
        s.split_three_b = split_three_b_default;
    }

    /// Muda quando algo que afeta o layout das mensagens muda.
    pub fn layoutKey(s: *const Settings) u32 {
        var h: u32 = @intFromFloat(s.font_scale * 100);
        h = h *% 31 +% @intFromBool(s.compact);
        h = h *% 31 +% @intFromBool(s.show_avatars);
        h = h *% 31 +% @intFromBool(s.show_embeds);
        // No modo economia, emoji personalizado vira `:nome:` (ui/rich.zig).
        h = h *% 31 +% @intFromBool(s.data_saver);
        // A amostra de cor ocupa lugar antes do código (ui/rich.zig).
        h = h *% 31 +% @intFromBool(s.color_swatches);
        // O cartão de um link de mensagem ocupa lugar embaixo dela (ui/link_mensagem.zig).
        h = h *% 31 +% @intFromBool(s.message_link_previews);
        // A mensagem longa recolhida é mais baixa (ui/comp_messages.zig).
        h = h *% 31 +% @intFromBool(s.collapse_long);
        return h;
    }
};

/// Volume do slider para o ganho do som. O ouvido é logarítmico: ao quadrado, o
/// meio da barra soa como metade do volume, e não quase igual ao máximo.
pub fn videoGain(volume: u8) f32 {
    const k = @as(f32, @floatFromInt(@min(volume, 100))) / 100;
    return k * k;
}

pub fn lspOn(s: *Settings, i: usize) *bool {
    return switch (i) {
        inline 0...L.known.len - 1 => |k| &@field(s, "lsp_on_" ++ L.known[k].key),
        else => unreachable,
    };
}
pub fn lspOnC(s: *const Settings, i: usize) *const bool {
    return switch (i) {
        inline 0...L.known.len - 1 => |k| &@field(s, "lsp_on_" ++ L.known[k].key),
        else => unreachable,
    };
}
pub fn lspCmd(s: *Settings, i: usize) *Text {
    return switch (i) {
        inline 0...L.known.len - 1 => |k| &@field(s, "lsp_cmd_" ++ L.known[k].key),
        else => unreachable,
    };
}
pub fn lspCmdC(s: *const Settings, i: usize) *const Text {
    return switch (i) {
        inline 0...L.known.len - 1 => |k| &@field(s, "lsp_cmd_" ++ L.known[k].key),
        else => unreachable,
    };
}

/// Os campos de cada som (sound_<evento>, _vol e _file).
pub fn soundVariant(s: *Settings, e: sons.Event) *u8 {
    return switch (e) {
        inline else => |k| &@field(s, "sound_" ++ @tagName(k)),
    };
}
pub fn soundVariantC(s: *const Settings, e: sons.Event) u8 {
    return switch (e) {
        inline else => |k| @field(s, "sound_" ++ @tagName(k)),
    };
}
pub fn soundVolume(s: *Settings, e: sons.Event) *u8 {
    return switch (e) {
        inline else => |k| &@field(s, "sound_" ++ @tagName(k) ++ "_vol"),
    };
}
pub fn soundVolumeC(s: *const Settings, e: sons.Event) u8 {
    return switch (e) {
        inline else => |k| @field(s, "sound_" ++ @tagName(k) ++ "_vol"),
    };
}
pub fn soundFile(s: *Settings, e: sons.Event) *Text {
    return switch (e) {
        inline else => |k| &@field(s, "sound_" ++ @tagName(k) ++ "_file"),
    };
}
pub fn soundFileC(s: *const Settings, e: sons.Event) *const Text {
    return switch (e) {
        inline else => |k| &@field(s, "sound_" ++ @tagName(k) ++ "_file"),
    };
}

/// O interruptor do grupo de animações `grp` (anim.Group).
pub fn animGroup(s: *Settings, grp: anim.Group) *bool {
    return switch (grp) {
        inline else => |k| &@field(s, "anim_" ++ @tagName(k)),
    };
}

/// O que as Configurações → Animações pedem, com o que o sistema diz (`system_reduced`).
pub fn animPrefs(s: *const Settings, system_reduced: bool) anim.Prefs {
    var p: anim.Prefs = .{
        .on = !s.reduce_motion,
        .follow_system = s.anim_follow_system,
        .system_reduced = system_reduced,
        .speed = s.anim_speed,
        .choice = @enumFromInt(@min(s.anim_style, 3)),
    };
    inline for (@typeInfo(anim.Group).@"enum".field_names, 0..) |name, i| p.groups[i] = @field(s, "anim_" ++ name);
    return p;
}

/// Todos os sons como vêm de fábrica (as cópias continuam na pasta).
pub fn resetSounds(s: *Settings) void {
    for (std.enums.values(sons.Event)) |e| {
        soundVariant(s, e).* = @backingInt(e.defaultVariant());
        soundVolume(s, e).* = 100;
        soundFile(s, e).* = .{};
    }
}

/// Alguma linguagem ligada? Falso é o caso comum: o caminho de quem não usa.
pub fn lspAnyOn(s: *const Settings) bool {
    if (s.lsp_plugins_ok.len > 0) return true;
    for (0..L.known.len) |i| if (lspOnC(s, i).*) return true;
    return false;
}

pub const Field = struct { name: []const u8, kind: enum { boolean, float, byte, int, text }, offset: usize };

/// Campos persistidos (todos menos `open` e `page`).
pub fn fields() []const Field {
    const S = struct {
        const list = blk: {
            const info = @typeInfo(Settings).@"struct";
            var out: [info.field_names.len]Field = undefined;
            var n: usize = 0;
            for (info.field_names, info.field_types) |fname, ftype| {
                if (std.mem.eql(u8, fname, "open") or std.mem.eql(u8, fname, "page")) continue;
                // Só estes tipos são salvos byte a byte; outro tipo aqui
                // corromperia o arquivo (ou a memória) ao ler.
                if (ftype != bool and ftype != f32 and ftype != u8 and ftype != i16 and ftype != Text) @compileError("configuração com tipo não suportado: " ++ fname);
                out[n] = .{
                    .name = fname,
                    .kind = if (ftype == bool) .boolean else if (ftype == f32) .float else if (ftype == Text) .text else if (ftype == i16) .int else .byte,
                    .offset = @offsetOf(Settings, fname),
                };
                n += 1;
            }
            const final = out[0..n].*;
            break :blk final;
        };
    };
    return &S.list;
}

/// Lê um campo booleano ou de um byte pelo índice em `fields()` (para a
/// paleta de comandos). Número quebrado ou maior que um byte não tem como ler
/// assim: null.
pub fn getByte(s: *const Settings, index: usize) ?u8 {
    const fs = fields();
    if (index >= fs.len or fs[index].kind == .float or fs[index].kind == .int or fs[index].kind == .text) return null;
    return (@as([*]const u8, @ptrCast(s)) + fs[index].offset)[0];
}

/// Muda um campo booleano (0/1) ou de um byte pelo índice em `fields()`.
pub fn setByte(s: *Settings, index: usize, value: u8) bool {
    const fs = fields();
    if (index >= fs.len) return false;
    const p = @as([*]u8, @ptrCast(s)) + fs[index].offset;
    switch (fs[index].kind) {
        .boolean => @as(*bool, @ptrCast(p)).* = value != 0,
        .byte => p[0] = value,
        .float, .int, .text => return false,
    }
    return true;
}

/// Índice do campo em `fields()` (para tabelas montadas em tempo de compilação).
pub fn fieldIndex(comptime name: []const u8) usize {
    @setEvalBranchQuota(20_000);
    if (!@hasField(Settings, name)) @compileError("configuração inexistente: " ++ name);
    @setEvalBranchQuota(20_000);
    for (fields(), 0..) |f, i| if (std.mem.eql(u8, f.name, name)) return i;
    unreachable;
}

/// Serializa em KDL: `settings theme="vidro" compact=#true font_scale=1.1 …`
pub fn write(s: *const Settings, theme_name: []const u8, out: *std.ArrayList(u8), gpa: std.mem.Allocator) !void {
    try out.print(gpa, "// gerado pelo larperCord\nsettings theme=\"{s}\"", .{theme_name});
    const base: [*]const u8 = @ptrCast(s);
    for (fields()) |f| {
        switch (f.kind) {
            .boolean => try out.print(gpa, " {s}={s}", .{ f.name, if (@as(*const bool, @ptrCast(base + f.offset)).*) "#true" else "#false" }),
            .float => try out.print(gpa, " {s}={d:.3}", .{ f.name, @as(*const f32, @ptrCast(@alignCast(base + f.offset))).* }),
            .byte => try out.print(gpa, " {s}={d}", .{ f.name, (base + f.offset)[0] }),
            .int => try out.print(gpa, " {s}={d}", .{ f.name, @as(*const i16, @ptrCast(@alignCast(base + f.offset))).* }),
            .text => {
                // Comandos têm aspas, e caminhos do Windows têm barras.
                try out.print(gpa, " {s}=\"", .{f.name});
                for (@as(*const Text, @ptrCast(@alignCast(base + f.offset))).slice()) |ch| {
                    if (ch == '"' or ch == '\\') try out.append(gpa, '\\');
                    if (ch >= 0x20) try out.append(gpa, ch);
                }
                try out.append(gpa, '"');
            },
        }
    }
    try out.append(gpa, '\n');
}

/// Faixa aceita ao ler cada número quebrado. Escalas e pesos ficam entre 0,5 e 3; os
/// limites de memória (MB, mensagens) não são escala (o app ainda aperta cada um no uso).
fn floatRange(name: []const u8) [2]f64 {
    if (std.mem.endsWith(u8, name, "_mb") or std.mem.eql(u8, name, "message_budget")) return .{ 0, 100_000 };
    return .{ 0.5, 3 };
}

/// Arquivo de antes da 0.6.2. A 0.6.1 baixou o limite de cada GIF de 32 para 12 MB (as
/// animações longas pulavam quadros) e, ao ler, apertava todo número quebrado entre 0,5
/// e 3: reabrindo o app, os limites viravam o mínimo de cada um (4 MB por GIF, 16 MB de
/// imagens, 500 mensagens). O padrão antigo e o que ficou estragado voltam ao padrão.
/// Arquivo de antes da 0.8.1: o som que estava no Clássico de começo passa para o Suave
/// (o pacote novo). Quem tinha escolhido outro embutido, um arquivo ou desligado fica
/// como estava; o Clássico continua a um clique, em Notificações → Sons.
fn migrateSounds(s: *Settings) void {
    for (std.enums.values(sons.Event)) |e| {
        const v = soundVariant(s, e);
        if (v.* == @backingInt(sons.Variant.classic)) v.* = @backingInt(sons.padrao);
    }
    s.sound_rev = (Settings{}).sound_rev;
}

fn migrateLimits(s: *Settings) void {
    const defaults: Settings = .{};
    if (s.gif_limit_mb == 12 or s.gif_limit_mb < 4) s.gif_limit_mb = defaults.gif_limit_mb;
    if (s.image_cache_mb < 16) s.image_cache_mb = defaults.image_cache_mb;
    if (s.message_budget < 500) s.message_budget = defaults.message_budget;
    s.limits_rev = defaults.limits_rev;
}

pub fn apply(s: *Settings, node: anytype) void {
    const base: [*]u8 = @ptrCast(s);
    for (fields()) |f| {
        switch (f.kind) {
            .boolean => if (node.flag(f.name)) |v| {
                @as(*bool, @ptrCast(base + f.offset)).* = v;
            },
            .float => if (node.num(f.name)) |v| {
                const range = floatRange(f.name);
                @as(*f32, @ptrCast(@alignCast(base + f.offset))).* = @floatCast(std.math.clamp(v, range[0], range[1]));
            },
            .byte => if (node.num(f.name)) |v| {
                (base + f.offset)[0] = @intFromFloat(std.math.clamp(v, 0, 255));
            },
            .int => if (node.num(f.name)) |v| {
                @as(*i16, @ptrCast(@alignCast(base + f.offset))).* = @intFromFloat(std.math.clamp(v, -32768, 32767));
            },
            .text => if (node.str(f.name)) |v| {
                @as(*Text, @ptrCast(@alignCast(base + f.offset))).set(v);
            },
        }
    }
    if (node.num("limits_rev") == null) migrateLimits(s);
    if (node.num("sound_rev") == null) migrateSounds(s);
    // Arquivo de antes da 0.8.1: a qualidade da tela num número só (core/tela_formato.zig `migra`).
    if (node.num("tela_res") == null) if (node.num("tela_qualidade")) |v| {
        const m = @import("../core/tela_formato.zig").migra(@intFromFloat(std.math.clamp(v, 0, 255)));
        s.tela_res = m.res;
        s.tela_qps = m.qps;
    };
    // Arquivo de antes da 0.7: só o número do idioma.
    if (node.str("language_code") == null) s.language_code.set(switch (s.language) {
        1 => "pt",
        2 => "en",
        3 => "ja",
        4 => "ru",
        else => "",
    });
}

test "limites de memória voltam do arquivo como estavam e o arquivo da 0.6.1 é corrigido" {
    const kdl = @import("../theme/kdl.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var s: Settings = .{};
    s.gif_limit_mb = 20;
    s.image_cache_mb = 64;
    s.message_budget = 3000;
    s.font_scale = 1.2;
    s.mute_me = true;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try write(&s, "vidro", &out, std.testing.allocator);
    const nodes = try kdl.parse(arena.allocator(), out.items, null);
    var back: Settings = .{};
    apply(&back, &nodes[0]);
    try std.testing.expectEqual(@as(f32, 20), back.gif_limit_mb);
    try std.testing.expectEqual(@as(f32, 64), back.image_cache_mb);
    try std.testing.expectEqual(@as(f32, 3000), back.message_budget);
    try std.testing.expectApproxEqAbs(@as(f32, 1.2), back.font_scale, 0.001);
    try std.testing.expectEqual(true, back.mute_me);
    // 0.6.1: o padrão antigo de cada GIF e os limites que o arredondamento estragou.
    const old = try kdl.parse(arena.allocator(), "settings gif_limit_mb=12.000 image_cache_mb=3.000 message_budget=3.000 font_scale=9\n", null);
    var fixed: Settings = .{};
    apply(&fixed, &old[0]);
    try std.testing.expectEqual(@as(f32, 32), fixed.gif_limit_mb);
    try std.testing.expectEqual(@as(f32, 32), fixed.image_cache_mb);
    try std.testing.expectEqual(@as(f32, 2000), fixed.message_budget);
    try std.testing.expectEqual(@as(f32, 3), fixed.font_scale);
    // 0.6.1 com escolhas que não são o padrão nem estragadas: ficam.
    const chosen = try kdl.parse(arena.allocator(), "settings gif_limit_mb=24.000 image_cache_mb=96.000\n", null);
    var kept: Settings = .{};
    apply(&kept, &chosen[0]);
    try std.testing.expectEqual(@as(f32, 24), kept.gif_limit_mb);
    try std.testing.expectEqual(@as(f32, 96), kept.image_cache_mb);
    // Depois da migração, 12 escolhido de propósito fica 12.
    const now = try kdl.parse(arena.allocator(), "settings gif_limit_mb=12.000 limits_rev=1\n", null);
    var later: Settings = .{};
    apply(&later, &now[0]);
    try std.testing.expectEqual(@as(f32, 12), later.gif_limit_mb);
}

test "a qualidade da tela de antes da 0.8.1 (tela_qualidade) vira resolução e qps" {
    const kdl = @import("../theme/kdl.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const cases = [_]struct { []const u8, u8, u8 }{
        // O 0 era o padrão: automático. 1 e 2 eram 1080p 30 e 1080p 60.
        .{ "settings tela_qualidade=0\n", 0, 30 },
        .{ "settings tela_qualidade=1\n", 2, 30 },
        .{ "settings tela_qualidade=2\n", 2, 60 },
        // Já no formato novo: o antigo que sobrou no arquivo não manda.
        .{ "settings tela_qualidade=2 tela_res=3 tela_qps=15\n", 3, 15 },
        // Nenhum dos dois: o padrão.
        .{ "settings mute_me=#true\n", 0, 30 },
    };
    for (cases) |cs| {
        const nodes = try kdl.parse(arena.allocator(), cs[0], null);
        var s: Settings = .{};
        apply(&s, &nodes[0]);
        try std.testing.expectEqual(cs[1], s.tela_res);
        try std.testing.expectEqual(cs[2], s.tela_qps);
    }
    // E volta do arquivo como foi gravado.
    var s: Settings = .{};
    s.tela_res = 4;
    s.tela_qps = 60;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try write(&s, "vidro", &out, std.testing.allocator);
    const nodes = try kdl.parse(arena.allocator(), out.items, null);
    var back: Settings = .{};
    apply(&back, &nodes[0]);
    try std.testing.expectEqual(@as(u8, 4), back.tela_res);
    try std.testing.expectEqual(@as(u8, 60), back.tela_qps);
}

test "as opções da tela de antes da 0.8.1 (sem codificar com, automática, cursor) ficam no padrão e voltam do arquivo" {
    const kdl = @import("../theme/kdl.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    // Um arquivo de antes: nada delas.
    const velho = try kdl.parse(arena.allocator(), "settings tela_res=2 tela_qps=60\n", null);
    var s: Settings = .{};
    apply(&s, &velho[0]);
    try std.testing.expectEqual(@as(u8, 0), s.tela_codificar);
    try std.testing.expect(s.tela_auto);
    try std.testing.expect(s.tela_cursor);
    // Gravadas e lidas de volta.
    s.tela_codificar = 2;
    s.tela_auto = false;
    s.tela_cursor = false;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try write(&s, "vidro", &out, std.testing.allocator);
    const nodes = try kdl.parse(arena.allocator(), out.items, null);
    var back: Settings = .{};
    apply(&back, &nodes[0]);
    try std.testing.expectEqual(@as(u8, 2), back.tela_codificar);
    try std.testing.expect(!back.tela_auto);
    try std.testing.expect(!back.tela_cursor);
    // Um número que não existe vira o automático.
    try std.testing.expectEqual(@import("../platform/codificador.zig").Modo.auto, @import("../platform/codificador.zig").Modo.de(7));
}

test "idioma de um arquivo de antes da 0.7 (só o número) vira o código" {
    const kdl = @import("../theme/kdl.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "settings language=3\n", "ja" },
        .{ "settings language=4\n", "ru" },
        .{ "settings language=1\n", "pt" },
        .{ "settings language=0\n", "" },
        // Com o código, o código manda.
        .{ "settings language=3 language_code=\"xx\"\n", "xx" },
        .{ "settings language=0 language_code=\"\"\n", "" },
    };
    for (cases) |cs| {
        const nodes = try kdl.parse(arena.allocator(), cs[0], null);
        var s: Settings = .{};
        apply(&s, &nodes[0]);
        try std.testing.expectEqualStrings(cs[1], s.language_code.slice());
    }
}

test "configurações vão e voltam pelo KDL" {
    const kdl = @import("../theme/kdl.zig");
    var s: Settings = .{};
    s.compact = true;
    s.font_scale = 1.2;
    s.language = 2;
    s.language_code.set("xx-YY");
    s.proxy.set("socks5h://127.0.0.1:9050");
    s.emoji_recent.set("😀 ❤️ pepe:12");
    s.ffmpeg_dir.set("C:\\Program Files\\ffmpeg \"shared\"\\bin");
    s.wallpaper.set("C:\\Users\\Zé\\Pictures\\praia à tarde.jpg");
    s.wallpaper_dim = 60;
    s.wallpaper_fit = 3;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try write(&s, "vidro", &out, std.testing.allocator);

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const nodes = try kdl.parse(arena.allocator(), out.items, null);
    var back: Settings = .{};
    apply(&back, &nodes[0]);
    try std.testing.expect(back.compact);
    try std.testing.expectApproxEqAbs(@as(f32, 1.2), back.font_scale, 0.001);
    try std.testing.expectEqual(@as(u8, 2), back.language);
    try std.testing.expectEqualStrings("xx-YY", back.language_code.slice());
    try std.testing.expectEqualStrings("socks5h://127.0.0.1:9050", back.proxy.slice());
    try std.testing.expectEqualStrings("😀 ❤️ pepe:12", back.emoji_recent.slice());
    try std.testing.expectEqualStrings("C:\\Program Files\\ffmpeg \"shared\"\\bin", back.ffmpeg_dir.slice());
    try std.testing.expectEqualStrings("C:\\Users\\Zé\\Pictures\\praia à tarde.jpg", back.wallpaper.slice());
    try std.testing.expectEqual(@as(u8, 60), back.wallpaper_dim);
    try std.testing.expectEqual(@as(u8, 3), back.wallpaper_fit);
    try std.testing.expectEqualStrings("vidro", nodes[0].str("theme").?);
}

test "configurações de voz vão e voltam (volume acima de 3x e nome com acento)" {
    const kdl = @import("../theme/kdl.zig");
    var s: Settings = .{};
    s.voice_mic.set("Microfone do headset (USB) ção");
    s.voice_out.set("Saída HDMI");
    s.voice_in_gain = 180;
    s.voice_out_gain = 0;
    s.voice_sens = 12;
    s.voice_auto = true;
    s.voice_ptt = true;
    s.voice_key.set("k:44");
    s.voice_highpass = false;
    s.voice_gate = true;
    s.voice_denoise = 0;
    s.voice_echo = false;
    s.voice_sounds = false;
    s.soundboard_volume = 35;
    s.soundboard_queue = true;
    s.soundboard_duck_level = 55;
    s.soundboard_w = 910;
    s.soundboard_monitor_volume = 0;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try write(&s, "vidro", &out, std.testing.allocator);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const nodes = try kdl.parse(arena.allocator(), out.items, null);
    var back: Settings = .{};
    apply(&back, &nodes[0]);
    try std.testing.expectEqualStrings("Microfone do headset (USB) ção", back.voice_mic.slice());
    try std.testing.expectEqualStrings("Saída HDMI", back.voice_out.slice());
    try std.testing.expectEqual(@as(u8, 180), back.voice_in_gain);
    try std.testing.expectEqual(@as(u8, 0), back.voice_out_gain);
    try std.testing.expectEqual(@as(u8, 12), back.voice_sens);
    try std.testing.expect(back.voice_auto and back.voice_ptt and back.voice_gate);
    try std.testing.expect(!back.voice_highpass and !back.voice_sounds);
    try std.testing.expectEqualStrings("k:44", back.voice_key.slice());
    try std.testing.expectEqual(@as(u8, 0), back.voice_denoise);
    try std.testing.expect(!back.voice_echo);
    try std.testing.expectEqual(@as(u8, 35), back.soundboard_volume);
    try std.testing.expect(back.soundboard_queue);
    try std.testing.expectEqual(@as(u8, 55), back.soundboard_duck_level);
    try std.testing.expectEqual(@as(i16, 910), back.soundboard_w);
    try std.testing.expectEqual(@as(u8, 0), back.soundboard_monitor_volume);
    // Arquivo antigo, sem nada disso: os padrões.
    const old = try kdl.parse(arena.allocator(), "settings compact=#true\n", null);
    var fresh: Settings = .{};
    apply(&fresh, &old[0]);
    try std.testing.expectEqual(@as(u8, 100), fresh.voice_in_gain);
    try std.testing.expectEqual(@as(usize, 0), fresh.voice_mic.slice().len);
    try std.testing.expect(fresh.voice_highpass and fresh.voice_sounds and !fresh.voice_ptt);
    try std.testing.expectEqual(@as(u8, 1), fresh.voice_denoise);
    try std.testing.expect(fresh.voice_echo);
    // A mesa de som de antes dos volumes: cheios.
    try std.testing.expectEqual(@as(u8, 100), fresh.soundboard_volume);
    try std.testing.expectEqual(@as(u8, 100), fresh.soundboard_monitor_volume);
}

test "texto copiado dele mesmo não se apaga" {
    var t: Text = .{};
    t.set("Fone USB (sumiu)");
    t.set(t.slice());
    try std.testing.expectEqualStrings("Fone USB (sumiu)", t.slice());
    // Um pedaço do próprio texto também vale.
    t.set(t.slice()[5..8]);
    try std.testing.expectEqualStrings("USB", t.slice());
}

test "sons por evento vão e voltam, e o arquivo antigo toca o de antes" {
    const kdl = @import("../theme/kdl.zig");
    // De fábrica: o que tocava antes de dar para escolher.
    var fresh: Settings = .{};
    for (std.enums.values(sons.Event)) |e| {
        try std.testing.expectEqual(@backingInt(e.defaultVariant()), soundVariantC(&fresh, e));
        try std.testing.expectEqual(@as(u8, 100), soundVolumeC(&fresh, e));
        try std.testing.expectEqual(@as(usize, 0), soundFileC(&fresh, e).len);
    }
    var s: Settings = .{};
    soundVariant(&s, .join).* = @backingInt(sons.Variant.glass);
    soundVolume(&s, .join).* = 35;
    soundVariant(&s, .ring).* = @backingInt(sons.Variant.custom);
    soundFile(&s, .ring).set("ring-meu \"toque\".ogg");
    soundVariant(&s, .user_leave).* = @backingInt(sons.Variant.retro);
    soundVolume(&s, .mute).* = 200;
    // O de mensagem nova mora com os outros; a chave dele, nas notificações.
    soundVariant(&s, .message).* = @backingInt(sons.Variant.soft);
    soundVolume(&s, .message).* = 60;
    s.message_sound = false;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try write(&s, "vidro", &out, std.testing.allocator);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const nodes = try kdl.parse(arena.allocator(), out.items, null);
    var back: Settings = .{};
    apply(&back, &nodes[0]);
    try std.testing.expectEqual(@as(u8, 2), back.sound_message);
    try std.testing.expectEqual(@as(u8, 60), back.sound_message_vol);
    try std.testing.expect(!back.message_sound);
    try std.testing.expectEqual(@as(u8, 3), back.sound_join);
    try std.testing.expectEqual(@as(u8, 35), back.sound_join_vol);
    try std.testing.expectEqual(@as(u8, 5), back.sound_ring);
    try std.testing.expectEqualStrings("ring-meu \"toque\".ogg", back.sound_ring_file.slice());
    try std.testing.expectEqual(@as(u8, 4), back.sound_user_leave);
    try std.testing.expectEqual(@as(u8, 200), back.sound_mute_vol);
    try std.testing.expectEqual(@backingInt(sons.padrao), back.sound_leave);
    // Arquivo de antes dos sons: os padrões.
    const old = try kdl.parse(arena.allocator(), "settings voice_sounds=#true\n", null);
    var older: Settings = .{};
    apply(&older, &old[0]);
    try std.testing.expectEqual(@backingInt(sons.padrao), older.sound_join);
    try std.testing.expectEqual(@as(u8, 0), older.sound_user_join);
    // Quem atualiza ganha o som de mensagem nova ligado, no de começo.
    try std.testing.expect(older.message_sound);
    try std.testing.expectEqual(@backingInt(sons.padrao), older.sound_message);
    resetSounds(&back);
    try std.testing.expectEqual(@backingInt(sons.padrao), back.sound_join);
    try std.testing.expectEqual(@as(usize, 0), back.sound_ring_file.len);
}

test "sons de antes dos pacotes: o Clássico de começo vira o Suave, o resto fica" {
    const kdl = @import("../theme/kdl.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const old = try kdl.parse(arena.allocator(), "settings sound_join=1 sound_ring=3 sound_message=1 sound_mute=0 sound_leave=5 sound_leave_file=\"leave-x.wav\"\n", null);
    var s: Settings = .{};
    apply(&s, &old[0]);
    try std.testing.expectEqual(@as(u8, 6), s.sound_join);
    try std.testing.expectEqual(@as(u8, 3), s.sound_ring);
    try std.testing.expectEqual(@as(u8, 6), s.sound_message);
    try std.testing.expectEqual(@as(u8, 0), s.sound_mute);
    try std.testing.expectEqual(@as(u8, 5), s.sound_leave);
    try std.testing.expectEqual(@as(u8, 6), s.sound_trigger);
    try std.testing.expectEqual(@as(u8, 1), s.sound_rev);
    // Depois dos pacotes, o Clássico escolhido fica Clássico.
    const novo = try kdl.parse(arena.allocator(), "settings sound_rev=1 sound_join=1\n", null);
    var n: Settings = .{};
    apply(&n, &novo[0]);
    try std.testing.expectEqual(@as(u8, 1), n.sound_join);
    // E os interruptores novos das notificações nascem como devem.
    try std.testing.expect(n.notif_content and n.notif_avatar and !n.notif_inapp and n.triggers and !n.trigger_commands);
}

test "volume dos vídeos e fechar para a bandeja vão e voltam" {
    const kdl = @import("../theme/kdl.zig");
    var s: Settings = .{};
    try std.testing.expect(s.close_to_tray);
    try std.testing.expectEqual(@as(u8, 100), s.video_volume);
    s.video_volume = 35;
    try std.testing.expectEqual(@as(u8, 100), s.audio_volume);
    s.audio_volume = 40;
    s.close_to_tray = false;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try write(&s, "vidro", &out, std.testing.allocator);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const nodes = try kdl.parse(arena.allocator(), out.items, null);
    var back: Settings = .{};
    apply(&back, &nodes[0]);
    try std.testing.expectEqual(@as(u8, 35), back.video_volume);
    try std.testing.expectEqual(@as(u8, 40), back.audio_volume);
    try std.testing.expect(!back.close_to_tray);
    // Arquivo antigo: os padrões. Volta para a bandeja ligada e som cheio.
    const old = try kdl.parse(arena.allocator(), "settings compact=#true\n", null);
    var fresh: Settings = .{};
    apply(&fresh, &old[0]);
    try std.testing.expect(fresh.close_to_tray);
    try std.testing.expectEqual(@as(u8, 100), fresh.video_volume);
}

test "o tray_always de antes é ignorado e sai do arquivo ao salvar" {
    const kdl = @import("../theme/kdl.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    // As duas combinações: quem manda é só o close_to_tray.
    for ([_]bool{ true, false }) |ctt| {
        const text = if (ctt) "settings tray_always=#false close_to_tray=#true\n" else "settings close_to_tray=#false tray_always=#true\n";
        const nodes = try kdl.parse(arena.allocator(), text, null);
        var s: Settings = .{};
        apply(&s, &nodes[0]);
        try std.testing.expectEqual(ctt, s.close_to_tray);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(std.testing.allocator);
        try write(&s, "classico", &out, std.testing.allocator);
        try std.testing.expect(std.mem.indexOf(u8, out.items, "tray_always") == null);
        try std.testing.expect(std.mem.indexOf(u8, out.items, if (ctt) "close_to_tray=#true" else "close_to_tray=#false") != null);
    }
}

test "largura dos painéis vai e volta, e um arquivo editado à mão não estoura" {
    const kdl = @import("../theme/kdl.zig");
    var s: Settings = .{};
    s.width_channels = 90;
    s.width_members = -40;
    s.split_two = 620;
    s.split_three_a = 250;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try write(&s, "vidro", &out, std.testing.allocator);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const nodes = try kdl.parse(arena.allocator(), out.items, null);
    var back: Settings = .{};
    apply(&back, &nodes[0]);
    try std.testing.expectEqual(@as(i16, 90), back.width_channels);
    try std.testing.expectEqual(@as(i16, -40), back.width_members);
    try std.testing.expectEqual(@as(i16, 620), back.split_two);
    try std.testing.expectEqual(@as(i16, 250), back.split_three_a);
    try std.testing.expectEqual(split_three_b_default, back.split_three_b);
    // Número fora do que cabe vira o maior que cabe (a tela limita depois).
    const big = try kdl.parse(arena.allocator(), "settings width_channels=999999 width_members=-999999\n", null);
    var fresh: Settings = .{};
    apply(&fresh, &big[0]);
    try std.testing.expectEqual(@as(i16, 32767), fresh.width_channels);
    try std.testing.expectEqual(@as(i16, -32768), fresh.width_members);
    // Arquivo antigo: como o tema pede.
    const old = try kdl.parse(arena.allocator(), "settings compact=#true\n", null);
    var older: Settings = .{};
    apply(&older, &old[0]);
    try std.testing.expectEqual(@as(i16, 0), older.width_channels);
    try std.testing.expectEqual(split_two_default, older.split_two);
}

test "o lugar e o tamanho da janela flutuante vão e voltam (posição negativa: monitor à esquerda)" {
    const kdl = @import("../theme/kdl.zig");
    const fl = @import("../core/flutuante.zig");
    var s: Settings = .{};
    // Nunca aberta: nada guardado, abre no canto.
    try std.testing.expectEqual(@as(?fl.Geo, null), fl.lida(s.pip_x, s.pip_y, s.pip_w, s.pip_h));
    s.pip_x = -1500;
    s.pip_y = 40;
    s.pip_w = 380;
    s.pip_h = 520;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try write(&s, "vidro", &out, std.testing.allocator);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const nodes = try kdl.parse(arena.allocator(), out.items, null);
    var back: Settings = .{};
    apply(&back, &nodes[0]);
    try std.testing.expectEqual(fl.Geo{ .x = -1500, .y = 40, .w = 380, .h = 520 }, fl.lida(back.pip_x, back.pip_y, back.pip_w, back.pip_h).?);
}

test "ganho do vídeo: mudo em 0, cheio em 100, e um arquivo editado à mão não estoura" {
    try std.testing.expectEqual(@as(f32, 0), videoGain(0));
    try std.testing.expectEqual(@as(f32, 1), videoGain(100));
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), videoGain(50), 0.001);
    try std.testing.expectEqual(@as(f32, 1), videoGain(255));
}

test "comandos de LSP vão e voltam, com aspas e barras" {
    const kdl = @import("../theme/kdl.zig");
    var s: Settings = .{};
    try std.testing.expect(!lspAnyOn(&s));
    s.lsp_on_python = true;
    s.lsp_cmd_python.set("\"/opt/meu servidor/ruff\" server");
    s.lsp_cmd_zig.set("C:\\tools\\zls.exe --flag");
    s.lsp_plugins_ok.set("0123456789abcdef");
    try std.testing.expect(lspAnyOn(&s));
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try write(&s, "vidro", &out, std.testing.allocator);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const nodes = try kdl.parse(arena.allocator(), out.items, null);
    var back: Settings = .{};
    apply(&back, &nodes[0]);
    try std.testing.expect(back.lsp_on_python and !back.lsp_on_zig);
    try std.testing.expectEqualStrings("\"/opt/meu servidor/ruff\" server", back.lsp_cmd_python.slice());
    try std.testing.expectEqualStrings("C:\\tools\\zls.exe --flag", back.lsp_cmd_zig.slice());
    try std.testing.expectEqualStrings("0123456789abcdef", back.lsp_plugins_ok.slice());
    // Cada linguagem conhecida tem o seu par de campos, e o padrão é desligado.
    var fresh: Settings = .{};
    for (0..L.known.len) |i| {
        try std.testing.expect(!lspOn(&fresh, i).*);
        try std.testing.expectEqual(@as(usize, 0), lspCmd(&fresh, i).slice().len);
    }
}

test "tempo das calls: ligado por padrão, formato e padrão da pessoa vão e voltam" {
    const kdl = @import("../theme/kdl.zig");
    const fresh: Settings = .{};
    try std.testing.expect(fresh.voice_timer);
    try std.testing.expectEqual(@as(u8, 0), fresh.voice_timer_format);
    var s: Settings = .{};
    s.voice_timer = false;
    s.voice_timer_format = 10;
    s.voice_timer_pattern.set("{ss}:{mm}:{H} \"call\" {x}");
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try write(&s, "classico", &out, std.testing.allocator);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const nodes = try kdl.parse(arena.allocator(), out.items, null);
    var back: Settings = .{};
    apply(&back, &nodes[0]);
    try std.testing.expect(!back.voice_timer);
    try std.testing.expectEqual(@as(u8, 10), back.voice_timer_format);
    try std.testing.expectEqualStrings("{ss}:{mm}:{H} \"call\" {x}", back.voice_timer_pattern.slice());
    // Arquivo antigo: ligado, no primeiro formato.
    const old = try kdl.parse(arena.allocator(), "settings compact=#true\n", null);
    var older: Settings = .{};
    apply(&older, &old[0]);
    try std.testing.expect(older.voice_timer);
    try std.testing.expectEqual(@as(u8, 0), older.voice_timer_format);
    try std.testing.expectEqual(@as(usize, 0), older.voice_timer_pattern.len);
}

test "campos pelo índice (paleta de comandos)" {
    var s: Settings = .{};
    const i = fieldIndex("compact");
    try std.testing.expectEqual(@as(?u8, 0), getByte(&s, i));
    try std.testing.expect(setByte(&s, i, 1));
    try std.testing.expect(s.compact);
    try std.testing.expect(setByte(&s, fieldIndex("color_mode"), 2));
    try std.testing.expectEqual(@as(u8, 2), s.color_mode);
    try std.testing.expect(!setByte(&s, fieldIndex("font_scale"), 1));
    try std.testing.expect(!s.vim_keys and s.md_preview);
}

/// O renderizador escolhido, lido do settings.kdl antes de a janela abrir (o resto das
/// configurações só é lido depois dela). "" = automático. Só letras, números e "_"
/// passam: outra coisa não é nome de renderizador do SDL.
pub fn peekRenderer(gpa: std.mem.Allocator, text: []const u8, out: []u8) []const u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const nodes = kdl_file.parse(arena.allocator(), text, null) catch return "";
    for (nodes) |*n| if (std.mem.eql(u8, n.name, "settings")) {
        const v = n.str("renderer") orelse return "";
        if (v.len == 0 or v.len > out.len) return "";
        for (v) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_') return "";
        @memcpy(out[0..v.len], v);
        return out[0..v.len];
    };
    return "";
}

test "o renderizador sai do settings.kdl antes de tudo, e nome estranho vira automático" {
    const gpa = std.testing.allocator;
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("vulkan", peekRenderer(gpa, "// x\nsettings theme=\"zen\" renderer=\"vulkan\" font_scale=1.000\n", &buf));
    try std.testing.expectEqualStrings("", peekRenderer(gpa, "settings theme=\"zen\"\n", &buf));
    try std.testing.expectEqualStrings("", peekRenderer(gpa, "settings renderer=\"../../x\"\n", &buf));
    try std.testing.expectEqualStrings("", peekRenderer(gpa, "settings renderer=\"\"\n", &buf));
    try std.testing.expectEqualStrings("", peekRenderer(gpa, "isso não é kdl {{{", &buf));
    // Escrito e lido de volta pelo caminho normal das configurações.
    var s: Settings = .{};
    s.renderer.set("opengl");
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try write(&s, "zen", &out, gpa);
    try std.testing.expectEqualStrings("opengl", peekRenderer(gpa, out.items, &buf));
}
