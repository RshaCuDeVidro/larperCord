//! Configurações → Recursos: a lista dos recursos que dá para ligar e desligar, numa
//! tabela só (a página é ui/recursos.zig). Um recurso novo é uma linha aqui: o nome e
//! uma frase, a área, a configuração que ele usa (o mesmo campo das outras páginas,
//! nada duplicado), a página onde ficam as outras opções dele e a versão em que entrou.
//!
//! `setting` null: sempre ligado (o cartão diz isso em vez de mostrar um interruptor),
//! a não ser que seja `externo`: um estado que mora fora do settings.kdl (o arquivo do
//! início automático, o registro), lido e gravado pela página (ui/recursos.zig).
//! `page` null: não tem mais opções além do cartão.
const std = @import("std");
const S = @import("settings_state.zig");

pub const Area = enum { mensagens, pessoas, sistema };

/// Ligado e desligado fora das configurações (platform/iniciar.zig).
pub const Externo = enum { iniciar_com_sistema };

pub const Recurso = struct {
    /// Nome curto e estável (a marca do QA e a chave das opções do cartão).
    id: []const u8,
    pt: []const u8,
    en: []const u8,
    desc_pt: []const u8,
    desc_en: []const u8,
    area: Area,
    setting: ?[]const u8 = null,
    externo: ?Externo = null,
    /// O interruptor do cartão é o contrário da configuração (Animações liga o que o
    /// "Reduzir movimento" desliga: o mesmo campo, sem um segundo).
    inverted: bool = false,
    page: ?S.Page = null,
    since: []const u8,
};

pub const lista = [_]Recurso{
    // --- Mensagens ---------------------------------------------------------------------
    .{ .id = "dividir", .pt = "Dividir mensagens longas", .en = "Split long messages", .desc_pt = "Passou do limite da sua conta: em vez de recusar, oferece mandar em várias mensagens, cortando entre parágrafos e frases.", .desc_en = "Over your account's limit: instead of refusing, offers to send it as several messages, cut between paragraphs and sentences.", .area = .mensagens, .setting = "split_long", .page = .chat, .since = "0.8.0" },
    .{ .id = "colar-arquivo", .pt = "Texto grande vira arquivo", .en = "Long text becomes a file", .desc_pt = "Colou mais do que cabe numa mensagem: vira um .txt anexado, com um botão para colar como texto mesmo assim.", .desc_en = "Paste more than fits in a message and it becomes an attached .txt, with a button to paste it as text anyway.", .area = .mensagens, .setting = "paste_to_file", .page = .chat, .since = "0.8.5" },
    .{ .id = "colar-tabela", .pt = "Colar tabela de planilha", .en = "Paste spreadsheet tables", .desc_pt = "Células copiadas do Excel, LibreOffice ou Google Planilhas viram uma tabela alinhada na mensagem.", .desc_en = "Cells copied from Excel, LibreOffice or Google Sheets become an aligned table in the message.", .area = .mensagens, .setting = "paste_table", .page = .chat, .since = "0.8.5" },
    .{ .id = "conta", .pt = "Conta na caixa", .en = "Math in the box", .desc_pt = "Escreva =350*12 e aperte Tab: a conta vira o resultado. Entende porcentagem (=200+10%) e parênteses.", .desc_en = "Type =350*12 and press Tab: the math becomes the result. Understands percentages (=200+10%) and parentheses.", .area = .mensagens, .setting = "calc_tab", .page = .chat, .since = "0.8.5" },
    .{ .id = "dado-sensivel", .pt = "Avisar sobre dados sensíveis", .en = "Warn about sensitive data", .desc_pt = "Pergunta antes de mandar um número de cartão, CPF, CNPJ, chave privada ou token. A conferência é só neste computador.", .desc_en = "Asks before sending a card number, ID number, private key or token. The check happens only on this computer.", .area = .mensagens, .setting = "sensitive_warning", .page = .chat, .since = "0.8.5" },
    .{ .id = "contador", .pt = "Contador de caracteres", .en = "Character counter", .desc_pt = "Perto do limite, mostra quanto já foi escrito (1850/2000), em vermelho quando passa.", .desc_en = "Near the limit, shows how much you've written (1850/2000), in red when it's over.", .area = .mensagens, .since = "0.8.0" },
    .{ .id = "formatar", .pt = "Barra de formatação", .en = "Formatting bar", .desc_pt = "Com texto selecionado na caixa: negrito, itálico, sublinhado, riscado, spoiler, código, citação e link.", .desc_en = "With text selected in the box: bold, italic, underline, strikethrough, spoiler, code, quote and link.", .area = .mensagens, .setting = "md_bar", .page = .chat, .since = "0.8.0" },
    .{ .id = "ortografia", .pt = "Correção ortográfica", .en = "Spellcheck", .desc_pt = "Marca as palavras erradas na caixa de mensagem, com sugestões no botão direito. Usa o dicionário do sistema.", .desc_en = "Marks misspelled words in the message box, with suggestions on right-click. Uses the system dictionary.", .area = .mensagens, .setting = "spellcheck", .page = .chat, .since = "0.8.0" },
    .{ .id = "mencionar", .pt = "Botão de mencionar", .en = "Mention button", .desc_pt = "Um @ na barra da mensagem põe a menção de quem escreveu na caixa, onde está o cursor.", .desc_en = "An @ on the message bar puts a mention of whoever wrote it in the box, at the cursor.", .area = .mensagens, .setting = "mention_button", .page = .chat, .since = "0.8.0" },
    .{ .id = "busca-imagem", .pt = "Procurar imagens na web", .en = "Search images on the web", .desc_pt = "No visualizador de imagens: abre a busca reversa no navegador. Só o endereço vai, e só no clique.", .desc_en = "In the image viewer: opens a reverse image search in your browser. Only the address goes, and only when you click.", .area = .mensagens, .setting = "image_search", .page = .chat, .since = "0.8.0" },
    .{ .id = "ver-arquivo", .pt = "Ver arquivos na conversa", .en = "View files in the chat", .desc_pt = "Texto e código com busca, Markdown formatado, planilhas (.csv e .xlsx) com cópia para o Excel e páginas de PDF.", .desc_en = "Text and code with search, formatted Markdown, spreadsheets (.csv and .xlsx) you can copy to Excel, and PDF pages.", .area = .mensagens, .setting = "file_view", .page = .chat, .since = "0.8.5" },
    .{ .id = "zip", .pt = "Ver dentro de .zip", .en = "Look inside .zip files", .desc_pt = "Lista o que tem num .zip da conversa e baixa um arquivo só, sem baixar o zip inteiro.", .desc_en = "Lists what's in a .zip in the chat and downloads a single file, without downloading the whole zip.", .area = .mensagens, .setting = "zip_peek", .page = .chat, .since = "0.8.0" },
    .{ .id = "nitro-imagem", .pt = "Emojis e figurinhas do Nitro como imagem", .en = "Nitro emoji and stickers as images", .desc_pt = "Sem Nitro, o emoji de fora ou animado vai como link e a figurinha como imagem anexada. O que o canal bloqueia fica trancado.", .desc_en = "Without Nitro, outside or animated emoji go as a link and stickers as an attached image. What the channel blocks stays locked.", .area = .mensagens, .setting = "nitro_as_image", .page = .chat, .since = "0.8.0" },
    .{ .id = "autodestruir", .pt = "Mensagens que se apagam", .en = "Self-destructing messages", .desc_pt = "\"Apagar depois de…\" nas suas mensagens: os prazos abaixo, outro tempo ou sempre num canal. Apaga na hora, mesmo na bandeja.", .desc_en = "\"Delete after…\" on your messages: the times below, a custom one, or always on in a channel. Deletes on time, even in the tray.", .area = .mensagens, .setting = "self_destruct", .page = .chat, .since = "0.8.0" },
    .{ .id = "mandar-depois", .pt = "Enviar depois", .en = "Send later", .desc_pt = "Agende o texto da caixa pelas opções de envio. O app manda na hora, aberto e conectado: o Discord não agenda.", .desc_en = "Schedule a message from the box's send options. The app sends it on time while open and connected: Discord can't.", .area = .mensagens, .setting = "send_later", .since = "0.8.4" },
    .{ .id = "busca-digitando", .pt = "Buscar no Discord enquanto digita", .en = "Search Discord as you type", .desc_pt = "A busca de mensagens pergunta ao Discord sozinha depois de um segundo sem digitar. Desligado, só o Enter pergunta.", .desc_en = "Message search asks Discord on its own after a second without typing. Off, only Enter asks.", .area = .mensagens, .setting = "search_discord_typing", .since = "0.8.4" },
    .{ .id = "amostras-cor", .pt = "Amostras de cor", .en = "Color swatches", .desc_pt = "Um quadradinho com a cor antes de #ff5500, rgb(…) e hsl(…) nas mensagens. O clique copia o código.", .desc_en = "A small square with the color before #ff5500, rgb(…) and hsl(…) in messages. Clicking it copies the code.", .area = .mensagens, .setting = "color_swatches", .page = .chat, .since = "0.8.4" },
    .{ .id = "links-mensagem", .pt = "Prévia de links de mensagem", .en = "Message link previews", .desc_pt = "Um link para outra mensagem do Discord mostra quem escreveu e o começo do texto num cartão. O clique leva até ela.", .desc_en = "A link to another Discord message shows who wrote it and the start of the text in a card. Clicking jumps to it.", .area = .mensagens, .setting = "message_link_previews", .page = .chat, .since = "0.8.4" },
    .{ .id = "baixar-app", .pt = "Baixar pelo app", .en = "Download inside the app", .desc_pt = "O clique num arquivo baixa ele aqui, com andamento e fila, em Downloads ou numa pasta por servidor ou por tipo.", .desc_en = "Clicking a file downloads it here, with progress and a queue, to Downloads or a folder per server or per type.", .area = .mensagens, .setting = "download_inside", .page = .chat, .since = "0.8.5" },
    .{ .id = "arrastar-fora", .pt = "Arrastar para fora", .en = "Drag out", .desc_pt = "Segure uma imagem ou um arquivo da conversa e solte em outro programa ou numa pasta. No Linux, só no Wayland.", .desc_en = "Hold an image or a file in the chat and drop it on another program or a folder. On Linux, Wayland only.", .area = .mensagens, .setting = "drag_out", .page = .chat, .since = "0.8.5" },
    .{ .id = "codigo-imagem", .pt = "Código como imagem", .en = "Code as an image", .desc_pt = "O botão Imagem nos blocos de código faz um PNG com as cores do tema, para copiar, anexar ou salvar.", .desc_en = "The Image button on code blocks makes a PNG with your theme's colors, to copy, attach or save.", .area = .mensagens, .setting = "code_image", .page = .chat, .since = "0.8.5" },
    .{ .id = "comprimir", .pt = "Comprimir anexos grandes", .en = "Compress large attachments", .desc_pt = "Uma imagem, um GIF ou um vídeo acima do limite do Discord abre uma janela que diminui o arquivo aqui mesmo.", .desc_en = "An image, GIF or video over Discord's limit opens a window that shrinks the file right here.", .area = .mensagens, .setting = "comprimir_anexos", .since = "0.8.5" },
    .{ .id = "legenda-gif", .pt = "Legenda nos GIFs", .en = "Caption GIFs", .desc_pt = "Legendar GIFs e imagens: o botão Aa em cada GIF do seletor e nos anexos, e Legendar no menu de uma imagem. Barras, balões, textos soltos, corte e tempo.", .desc_en = "Caption GIFs and images: the Aa button on each GIF in the picker and on attachments, and Caption in an image's menu. Bars, bubbles, loose texts, cropping and timing.", .area = .mensagens, .setting = "gif_caption", .since = "0.8.4" },
    .{ .id = "esconder-icones", .pt = "Esconder os ícones da caixa", .en = "Hide the message box icons", .desc_pt = "Microfone, opções de envio, GIF e emoji ficam atrás de um botão só, e o texto ganha o lugar.", .desc_en = "Microphone, send options, GIF and emoji go behind a single button, and the text gets the room.", .area = .mensagens, .setting = "composer_hide_icons", .page = .chat, .since = "0.8.4" },
    .{ .id = "duplo-clique", .pt = "Duplo clique responde", .en = "Double-click to reply", .desc_pt = "Duplo clique no espaço vazio de uma mensagem responde a ela; na sua, edita. Na palavra, continua selecionando.", .desc_en = "Double-click a message's empty space to reply to it; on your own, to edit it. On a word, it still selects it.", .area = .mensagens, .setting = "double_click_reply", .page = .chat, .since = "0.8.4" },
    .{ .id = "recolher-longas", .pt = "Recolher mensagens longas", .en = "Collapse long messages", .desc_pt = "Mais de 18 linhas (ou um código de mais de 25) aparece cortada, com \"Mostrar mais\". A que você abriu num pulo vem inteira.", .desc_en = "Over 18 lines (or code over 25) shows cut, with \"Show more\". One you jumped to shows in full.", .area = .mensagens, .setting = "collapse_long", .page = .chat, .since = "0.8.4" },
    .{ .id = "edicoes", .pt = "Ver o que mudou na edição", .en = "Show what changed in edits", .desc_pt = "O \"(editado)\" mostra o que saiu e o que entrou, palavra por palavra. Só na memória.", .desc_en = "\"(edited)\" shows what was removed and what was added, word by word. In memory only.", .area = .mensagens, .setting = "edit_diff", .page = .chat, .since = "0.8.0" },
    .{ .id = "previa-md", .pt = "Prévia do markdown", .en = "Markdown preview", .desc_pt = "Mostra acima da caixa como o texto com formatação vai ficar.", .desc_en = "Shows above the box how formatted text will look.", .area = .mensagens, .setting = "md_preview", .page = .chat, .since = "0.6.8" },
    .{ .id = "salvas-conta", .pt = "Salvas na conta do Discord", .en = "Saved messages on your Discord account", .desc_pt = "As salvas e os lembretes vão e vêm com o app oficial (\"Salvar para depois\"). As anotações ficam só aqui.", .desc_en = "Saved messages and reminders sync with the official app (\"Save for later\"). Notes stay on this computer.", .area = .mensagens, .setting = "saved_sync", .since = "0.8.1" },
    .{ .id = "gravar", .pt = "Gravar áudio", .en = "Record audio", .desc_pt = "O microfone na caixa grava e manda uma mensagem de voz.", .desc_en = "The microphone in the box records and sends a voice message.", .area = .mensagens, .setting = "record_audio", .page = .chat, .since = "0.6.7" },
    .{ .id = "registro", .pt = "Registro de mensagens", .en = "Message log", .desc_pt = "Apagadas continuam na tela, marcadas, e editadas guardam o original. Só neste computador.", .desc_en = "Deleted messages stay visible, marked, and edits keep the original. Only on this computer.", .area = .mensagens, .setting = "message_log", .page = .privacidade, .since = "0.6.4" },
    .{ .id = "economia", .pt = "Modo economia", .en = "Data saver", .desc_pt = "Imagens e anexos só baixam quando você clica.", .desc_en = "Images and attachments only download when you click.", .area = .mensagens, .setting = "data_saver", .page = .chat, .since = "0.6.8" },
    .{ .id = "ocr", .pt = "Texto dentro das imagens", .en = "Text inside images", .desc_pt = "Com o Tesseract instalado, a busca local acha o texto dos prints que a conversa já baixou. Lido só aqui, com o app parado.", .desc_en = "With Tesseract installed, local search finds the text in screenshots the chat already downloaded. Read only here, while idle.", .area = .mensagens, .setting = "ocr_images", .page = .privacidade, .since = "0.8.0" },
    .{ .id = "vim", .pt = "Navegação estilo vim", .en = "Vim-style navigation", .desc_pt = "Com a caixa de texto sem foco, j e k andam pelas mensagens.", .desc_en = "With the text box unfocused, j and k move through messages.", .area = .mensagens, .setting = "vim_keys", .page = .atalhos, .since = "0.6.1" },

    // --- Pessoas e servidores ------------------------------------------------------------
    .{ .id = "ver-como", .pt = "Ver o servidor como um cargo", .en = "View server as a role", .desc_pt = "Em Configurações do servidor → Cargos: os canais e botões aparecem como para quem só tem aquele cargo.", .desc_en = "In Server Settings → Roles: channels and buttons appear as they do for someone with only that role.", .area = .pessoas, .since = "0.8.5" },
    .{ .id = "permissoes", .pt = "Explicar permissões", .en = "Explain permissions", .desc_pt = "Por que alguém vê (ou não) um canal: a conta do Discord passo a passo, no menu do membro.", .desc_en = "Why someone can (or can't) see a channel: Discord's math step by step, from the member's menu.", .area = .pessoas, .since = "0.8.0" },
    .{ .id = "digitando", .pt = "Enviar indicador de digitação", .en = "Send typing indicator", .desc_pt = "Os outros veem \"digitando…\" enquanto você escreve.", .desc_en = "Others see \"typing…\" while you write.", .area = .pessoas, .setting = "send_typing", .page = .privacidade, .since = "0.6.0" },
    .{ .id = "streamer", .pt = "Modo streamer", .en = "Streamer Mode", .desc_pt = "Esconde o e-mail e o nome de usuário nas configurações.", .desc_en = "Hides your email and username in settings.", .area = .pessoas, .setting = "streamer_mode", .page = .privacidade, .since = "0.6.0" },
    .{ .id = "aviso-entrar", .pt = "Avisar antes de entrar num servidor", .en = "Warn before joining a server", .desc_pt = "Uma pergunta antes de aceitar um convite.", .desc_en = "A question before accepting an invite.", .area = .pessoas, .setting = "join_warning", .page = .privacidade, .since = "0.6.2" },
    .{ .id = "cores-cargos", .pt = "Cores dos cargos", .en = "Role colors", .desc_pt = "Pinta os nomes com a cor do cargo no servidor.", .desc_en = "Shows names in their server role color.", .area = .pessoas, .setting = "role_colors", .page = .acessibilidade, .since = "0.6.5" },
    .{ .id = "membros", .pt = "Lista de membros", .en = "Member list", .desc_pt = "Mostra quem está no servidor, quando o tema tem uma.", .desc_en = "Shows who's in the server, when the theme has one.", .area = .pessoas, .setting = "show_member_list", .page = .aparencia, .since = "0.6.0" },
    .{ .id = "atividade", .pt = "Compartilhar minha atividade", .en = "Share my activity", .desc_pt = "Jogos e apps com Rich Presence mostram o que você está fazendo.", .desc_en = "Games and apps with Rich Presence show what you're doing.", .area = .pessoas, .setting = "rich_presence", .page = .privacidade, .since = "0.6.2" },
    .{ .id = "jogo", .pt = "Mostrar o jogo aberto", .en = "Show the game you're running", .desc_pt = "\"Jogando …\" pelo jogo aberto no computador.", .desc_en = "\"Playing …\" from the game open on your computer.", .area = .pessoas, .setting = "show_game", .page = .privacidade, .since = "0.6.7" },
    .{ .id = "spotify", .pt = "Detectar o Spotify local", .en = "Detect the local Spotify", .desc_pt = "O que toca no Spotify do computador aparece como \"Ouvindo Spotify\".", .desc_en = "What's playing in Spotify on your computer shows as \"Listening to Spotify\".", .area = .pessoas, .setting = "spotify_presence", .page = .privacidade, .since = "0.8.0" },
    .{ .id = "detectar-jogos", .pt = "Detectar jogos sozinho", .en = "Detect games automatically", .desc_pt = "Os jogos que o Discord conhece aparecem como \"Jogando …\" sem você pôr na lista.", .desc_en = "Games Discord knows show as \"Playing …\" without adding them to your list.", .area = .pessoas, .setting = "detect_games", .page = .privacidade, .since = "0.8.0" },
    .{ .id = "canais-ocultos", .pt = "Mostrar canais ocultos", .en = "Show hidden channels", .desc_pt = "Canais de voz que você não pode ver, com gente dentro: o cadeado, \"Canal oculto\" e quem está lá. Ligar vale depois de reabrir o app.", .desc_en = "Voice channels you can't see, with people inside: a lock, \"Hidden channel\" and who's there. Turning it on applies after restarting.", .area = .pessoas, .setting = "show_hidden_channels", .since = "0.8.1" },
    .{ .id = "contadores", .pt = "Contadores na barra de servidores", .en = "Counters in the server bar", .desc_pt = "Quantos amigos estão online e em quantos servidores você está, embaixo do botão das mensagens diretas.", .desc_en = "How many friends are online and how many servers you're in, under the Direct Messages button.", .area = .pessoas, .setting = "rail_counters", .page = .aparencia, .since = "0.8.0" },
    .{ .id = "plataformas", .pt = "Ícones de plataforma", .en = "Platform icons", .desc_pt = "Um monitor, um celular, um globo ou um controle ao lado do nome: de onde cada pessoa está conectada.", .desc_en = "A monitor, phone, globe or gamepad next to the name: where each person is connected from.", .area = .pessoas, .setting = "platform_icons", .page = .aparencia, .since = "0.8.0" },
    .{ .id = "digitando-lista", .pt = "Digitando na lista de canais", .en = "Typing in the channel list", .desc_pt = "Pontinhos no canal ou na DM onde alguém está digitando.", .desc_en = "Dots on the channel or DM where someone is typing.", .area = .pessoas, .setting = "channel_typing", .page = .chat, .since = "0.8.0" },
    .{ .id = "ultima-msg", .pt = "Última mensagem no perfil", .en = "Last message in profiles", .desc_pt = "Quando foi a última mensagem da pessoa no servidor, com um clique que leva até ela; pergunta à busca do Discord quando o perfil abre.", .desc_en = "When they last wrote in the server, with a click that jumps to it; asks Discord's search when the profile opens.", .area = .pessoas, .setting = "profile_last_message", .page = .chat, .since = "0.8.0" },
    .{ .id = "visto", .pt = "Visto por último", .en = "Last seen", .desc_pt = "No perfil e no topo da DM de um amigo offline: quando o app o viu online pela última vez. Invisível parece offline. Neste computador.", .desc_en = "On an offline friend's profile and DM header: when the app last saw them online. Invisible people look offline. Kept on this computer.", .area = .pessoas, .setting = "last_seen", .page = .privacidade, .since = "0.8.4" },
    .{ .id = "historico-perfis", .pt = "Histórico de nomes", .en = "Name history", .desc_pt = "Nomes de exibição, @usuários, apelidos e fotos antigos de cada pessoa no perfil, com as datas, e quem já se chamou assim. Neste computador.", .desc_en = "Old display names, usernames, nicknames and pictures in each profile, with dates, and who used to go by a name. Kept on this computer.", .area = .pessoas, .setting = "profile_history", .page = .privacidade, .since = "0.8.1" },
    .{ .id = "membros-cargo", .pt = "Membros por cargo", .en = "Role members", .desc_pt = "Quem tem cada cargo, pelo menu do servidor ou clicando numa menção de cargo. Com \"Gerenciar servidor\", a lista inteira do Discord.", .desc_en = "Who has each role, from the server menu or by clicking a role mention. With Manage Server, the full list from Discord.", .area = .pessoas, .setting = "role_members", .since = "0.8.4" },
    .{ .id = "mensagens-pessoa", .pt = "Mensagens em todos os servidores", .en = "Messages in all servers", .desc_pt = "No menu de alguém: tudo o que a pessoa mandou nos servidores em comum e na DM, numa lista, pela busca do Discord, só quando você abre.", .desc_en = "From someone's menu: everything they sent in your mutual servers and DM, in one list, via Discord's search, only when you open it.", .area = .pessoas, .since = "0.8.1" },

    // --- Voz e sistema -------------------------------------------------------------------
    .{ .id = "tts", .pt = "Texto em voz alta", .en = "Text-to-speech", .desc_pt = "Lê as mensagens mandadas com /tts e as do \"Ler em voz alta\" do menu, pela voz do sistema. O /tts manda as suas.", .desc_en = "Reads messages sent with /tts and the ones you pick with \"Read Aloud\", in the system voice. /tts sends yours.", .area = .sistema, .setting = "tts", .page = .acessibilidade, .since = "0.8.0" },
    .{ .id = "eco", .pt = "Cancelamento de eco", .en = "Echo cancellation", .desc_pt = "Na call, tira do seu microfone a voz dos outros que sai da sua caixa de som. Só neste computador.", .desc_en = "In calls, removes from your mic the others' voices coming out of your speakers. Runs on this computer.", .area = .sistema, .setting = "voice_echo", .page = .voz, .since = "0.8.0" },
    .{ .id = "tempo-fala", .pt = "Tempo de fala nas calls", .en = "Talk time in calls", .desc_pt = "Quanto cada um falou, com barras, ao sair da call e no botão da barra dela. Só na memória.", .desc_en = "How long each person talked, with bars, when you leave a call and from its bar. In memory only.", .area = .sistema, .setting = "talk_time", .page = .voz, .since = "0.8.0" },
    .{ .id = "ensurdecer-falso", .pt = "Falso ensurdecido", .en = "Fake Deafen", .desc_pt = "Botão e atalho (Ctrl+Shift+F) para parecer ensurdecido ou mutado na call enquanto continua ouvindo e falando.", .desc_en = "Button and shortcut (Ctrl+Shift+F) to appear deafened or muted in voice calls while still hearing and speaking.", .area = .sistema, .setting = "fake_deafen", .page = .voz, .since = "0.8.4" },
    .{ .id = "historico-calls", .pt = "Histórico das calls", .en = "Call history", .desc_pt = "No menu de um canal de voz: quem entrou e saiu, quando e por quanto tempo. Só o que o app viu aberto; 90 dias, neste computador.", .desc_en = "From a voice channel's menu: who joined and left, when and for how long. Only what the app saw while open; 90 days, on this computer.", .area = .sistema, .setting = "call_history", .page = .privacidade, .since = "0.8.1" },
    .{ .id = "tempo-call", .pt = "Tempo da call", .en = "Call timer", .desc_pt = "Há quanto tempo a call de cada canal de voz está rolando.", .desc_en = "How long the call in each voice channel has been going.", .area = .sistema, .setting = "voice_timer", .page = .aparencia, .since = "0.6.2" },
    .{ .id = "som-por-app", .pt = "Som de um programa só na transmissão", .en = "One app's sound when streaming", .desc_pt = "Com Compartilhar o som, só o de um programa: o da janela no Windows 11, o escolhido no Linux. Desligado, vai todo o som.", .desc_en = "With Share sound, only one app's: the shared window's on Windows 11, the one you pick on Linux. Off, all sound goes.", .area = .sistema, .setting = "tela_som_app", .since = "0.8.4" },
    .{ .id = "mesa-som", .pt = "Mesa de som", .en = "Soundboard", .desc_pt = "Os seus sons tocados para dentro do microfone numa call, pela faixa de voz, por atalhos ou pelo larpercord ctl.", .desc_en = "Your own sounds played into your microphone in a call, from the voice bar, shortcuts or larpercord ctl.", .area = .sistema, .setting = "voice_soundboard", .page = .voz, .since = "0.8.0" },
    .{ .id = "mesa-fila", .pt = "Fila na mesa de som", .en = "Soundboard queue", .desc_pt = "Um som novo espera o que está tocando acabar, em vez de cortar.", .desc_en = "A new sound waits for the one playing to finish, instead of cutting it.", .area = .sistema, .setting = "soundboard_queue", .page = .voz, .since = "0.8.5" },
    .{ .id = "mesa-microfone", .pt = "Baixar o microfone com a mesa de som", .en = "Lower the mic during sounds", .desc_pt = "Numa call, o seu microfone fica mais baixo enquanto um som da mesa toca, e volta sozinho.", .desc_en = "In a call, your mic gets quieter while a soundboard sound plays, then comes back.", .area = .sistema, .setting = "soundboard_duck", .page = .voz, .since = "0.8.5" },
    .{ .id = "mesa-vozes", .pt = "Gravar vozes na mesa de som", .en = "Record voices on the soundboard", .desc_pt = "Salva os últimos segundos de uma pessoa da call, separada das outras, como um som da mesa.", .desc_en = "Saves the last seconds of one person in the call, apart from the others, as a soundboard sound.", .area = .sistema, .setting = "soundboard_record", .page = .voz, .since = "0.8.5" },
    .{ .id = "mesa-uso", .pt = "Recentes e mais tocados da mesa", .en = "Recent and most played sounds", .desc_pt = "A mesa de som conta o que você toca para montar essas duas listas. Só neste computador.", .desc_en = "The soundboard counts what you play to build these two lists. Only on this computer.", .area = .sistema, .setting = "soundboard_history", .page = .voz, .since = "0.8.5" },
    .{ .id = "ausente", .pt = "Ficar ausente sozinho", .en = "Go idle automatically", .desc_pt = "Sem mexer no computador por um tempo, o status vira Ausente.", .desc_en = "After a while without using your computer, your status turns Idle.", .area = .sistema, .setting = "auto_idle", .page = .notificacoes, .since = "0.8.0" },
    .{ .id = "notificacoes", .pt = "Notificações na área de trabalho", .en = "Desktop notifications", .desc_pt = "Mensagens diretas e menções com a janela fora de foco.", .desc_en = "Direct messages and mentions while the window is unfocused.", .area = .sistema, .setting = "desktop_notifs", .page = .notificacoes, .since = "0.6.0" },
    .{ .id = "som", .pt = "Som de mensagem nova", .en = "New message sound", .desc_pt = "Um aviso curto com mensagem direta e menção.", .desc_en = "A short cue for direct messages and mentions.", .area = .sistema, .setting = "message_sound", .page = .notificacoes, .since = "0.6.7" },
    .{ .id = "gatilhos", .pt = "Gatilhos", .en = "Triggers", .desc_pt = "Regras que só avisam você: uma palavra, duas pessoas juntas numa call, vaga num canal cheio, um amigo online. Nada na sua conta.", .desc_en = "Rules that only alert you: a word in a message, two people together in a call, a free slot, a friend online. Nothing on your account.", .area = .sistema, .setting = "triggers", .page = .notificacoes, .since = "0.8.1" },
    .{ .id = "avisos-app", .pt = "Avisos dentro do app", .en = "In-app notices", .desc_pt = "DMs e menções num cartão no canto, também com a janela em foco e outra conversa aberta.", .desc_en = "DMs and mentions in a card in the corner, also with the window focused and another conversation open.", .area = .sistema, .setting = "notif_inapp", .page = .notificacoes, .since = "0.8.1" },
    .{ .id = "iniciar", .pt = "Abrir com o computador", .en = "Open at startup", .desc_pt = "Abre o larperCord quando o computador liga, se quiser já minimizado na bandeja.", .desc_en = "Opens larperCord when the computer starts, optionally minimized to the tray.", .area = .sistema, .externo = .iniciar_com_sistema, .page = .avancado, .since = "0.8.0" },
    .{ .id = "bandeja", .pt = "Fechar para a bandeja", .en = "Close to tray", .desc_pt = "Fechar a janela deixa o app na bandeja do sistema.", .desc_en = "Closing the window keeps the app in the system tray.", .area = .sistema, .setting = "close_to_tray", .page = .avancado, .since = "0.5.0" },
    .{ .id = "ctl", .pt = "Controle externo", .en = "External control", .desc_pt = "Scripts e atalhos do sistema controlam o app com o larpercord ctl.", .desc_en = "Scripts and system shortcuts control the app with larpercord ctl.", .area = .sistema, .setting = "external_control", .page = .avancado, .since = "0.6.8" },
    .{ .id = "submenus", .pt = "Menus com submenus", .en = "Menus with submenus", .desc_pt = "Os menus do botão direito juntam o que se usa menos em submenus: Reagir, Guardar, Copiar, Mais… Desligado, cada menu é uma lista só.", .desc_en = "Right-click menus tuck the less used items into submenus: React, Save, Copy, More… Off, each menu is a single list.", .area = .sistema, .setting = "menu_submenus", .since = "0.8.4" },
    .{ .id = "animacoes", .pt = "Animações", .en = "Animations", .desc_pt = "Painéis que deslizam, botões, a call e a conversa em movimento, com velocidade, estilo e cada grupo à parte.", .desc_en = "Sliding panels, buttons, the call and the chat in motion, with speed, style and each group on its own.", .area = .sistema, .setting = "reduce_motion", .inverted = true, .page = .animacoes, .since = "0.8.0" },
    .{ .id = "mascote", .pt = "Mascote no canto", .en = "Corner mascot", .desc_pt = "Senta em cima da caixa de mensagem e reage ao que você faz.", .desc_en = "Sits on top of the message box and reacts to what you do.", .area = .sistema, .setting = "mascot_pet", .page = .mascote, .since = "0.6.5" },
    .{ .id = "atualizacoes", .pt = "Procurar atualizações", .en = "Check for updates", .desc_pt = "Pergunta ao GitHub se há versão nova ao abrir o app.", .desc_en = "Asks GitHub for a new version when the app opens.", .area = .sistema, .setting = "check_updates", .page = .atualizacoes, .since = "0.5.0" },
};

/// O título de cada área, na ordem da página.
pub const areas = [_]struct { area: Area, pt: []const u8, en: []const u8 }{
    .{ .area = .mensagens, .pt = "Mensagens", .en = "Messages" },
    .{ .area = .pessoas, .pt = "Pessoas e servidores", .en = "People and servers" },
    .{ .area = .sistema, .pt = "Voz e sistema", .en = "Voice and system" },
};

/// O índice do campo em `settings_state.fields()` de cada recurso (null: sempre ligado).
pub const field_index: [lista.len]?usize = blk: {
    @setEvalBranchQuota(200_000);
    var out: [lista.len]?usize = undefined;
    for (lista, 0..) |r, i| {
        out[i] = if (r.setting) |name| S.fieldIndex(name) else null;
        if (r.setting) |name| if (@FieldType(S.Settings, name) != bool) @compileError("recurso com configuração que não é liga/desliga: " ++ name);
    }
    break :blk out;
};

/// Ligado agora? (sempre ligado: true)
pub fn isOn(s: *const S.Settings, i: usize) bool {
    const f = field_index[i] orelse return true;
    return ((S.getByte(s, f) orelse 0) != 0) != lista[i].inverted;
}

pub fn set(s: *S.Settings, i: usize, on: bool) void {
    const f = field_index[i] orelse return;
    _ = S.setByte(s, f, @intFromBool(on != lista[i].inverted));
}

/// Entrou na versão que está rodando (ou depois dela: um build de desenvolvimento).
pub fn isNew(r: Recurso, running: []const u8) bool {
    const version = @import("../core/version.zig");
    return std.mem.eql(u8, r.since, running) or version.newer(r.since, running);
}

/// O texto de busca casa com o nome ou a descrição (nas duas línguas do cartão: quem
/// procura em inglês com o app em português também acha). Sem diferença de maiúscula
/// nem de acento.
pub fn matches(r: Recurso, shown_name: []const u8, shown_desc: []const u8, query: []const u8) bool {
    const q = std.mem.trim(u8, query, " ");
    if (q.len == 0) return true;
    for ([_][]const u8{ shown_name, shown_desc, r.pt, r.en, r.desc_pt, r.desc_en, r.id }) |hay| {
        if (containsFolded(hay, q)) return true;
    }
    return false;
}

fn containsFolded(hay: []const u8, needle: []const u8) bool {
    const fold = @import("../core/busca_indice.zig").foldText;
    var hb: [512]u8 = undefined;
    var nb: [128]u8 = undefined;
    const h = fold(&hb, hay[0..@min(hay.len, hb.len)]);
    const n = fold(&nb, needle[0..@min(needle.len, nb.len)]);
    if (n.len == 0) return true;
    return std.mem.indexOf(u8, h, n) != null;
}

const tt = std.testing;

test "recursos: a tabela tem ids únicos, frases curtas e configurações que existem" {
    for (lista, 0..) |r, i| {
        for (lista[i + 1 ..]) |o| try tt.expect(!std.mem.eql(u8, r.id, o.id));
        try tt.expect(r.pt.len > 0 and r.en.len > 0 and r.desc_pt.len > 0 and r.desc_en.len > 0);
        // Uma linha de descrição: cabe no cartão sem virar parágrafo.
        try tt.expect(std.unicode.utf8CountCodepoints(r.desc_en) catch 0 <= 140);
        try tt.expect(std.unicode.utf8CountCodepoints(r.desc_pt) catch 0 <= 140);
        _ = @import("../core/version.zig").newer(r.since, "0.0.0") or return error.VersaoRuim;
        // Um estado de fora não divide o interruptor com uma configuração.
        try tt.expect(r.externo == null or r.setting == null);
    }
    // Cada área tem pelo menos um.
    for (areas) |a| {
        var n: usize = 0;
        for (lista) |r| n += @intFromBool(r.area == a.area);
        try tt.expect(n > 0);
    }
}

test "recursos: o interruptor do cartão é a mesma configuração da página" {
    var s: S.Settings = .{};
    for (lista, 0..) |r, i| {
        const name = r.setting orelse {
            try tt.expect(isOn(&s, i));
            continue;
        };
        const before = isOn(&s, i);
        set(&s, i, !before);
        try tt.expectEqual(!before, isOn(&s, i));
        // O campo de verdade mudou junto.
        const info = @typeInfo(S.Settings).@"struct";
        inline for (info.field_names, info.field_types) |fname, ftype| if (ftype == bool and std.mem.eql(u8, fname, name)) {
            try tt.expectEqual(!before != r.inverted, @field(s, fname));
        };
        set(&s, i, before);
    }
}

test "recursos: busca sem maiúscula nem acento, nas duas línguas, e o selo de novo" {
    const r = lista[0];
    try tt.expect(matches(r, r.pt, r.desc_pt, "DIVIDIR"));
    try tt.expect(matches(r, r.pt, r.desc_pt, "split"));
    try tt.expect(matches(r, r.pt, r.desc_pt, "paragrafos"));
    try tt.expect(matches(r, r.pt, r.desc_pt, "  "));
    try tt.expect(!matches(r, r.pt, r.desc_pt, "spotify"));
    try tt.expect(isNew(.{ .id = "x", .pt = "x", .en = "x", .desc_pt = "x", .desc_en = "x", .area = .mensagens, .since = "0.8.0" }, "0.8.0"));
    try tt.expect(isNew(.{ .id = "x", .pt = "x", .en = "x", .desc_pt = "x", .desc_en = "x", .area = .mensagens, .since = "0.8.0" }, "0.7.0"));
    try tt.expect(!isNew(.{ .id = "x", .pt = "x", .en = "x", .desc_pt = "x", .desc_en = "x", .area = .mensagens, .since = "0.6.0" }, "0.8.0"));
}
