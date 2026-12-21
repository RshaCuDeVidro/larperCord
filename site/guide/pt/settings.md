# Configurações e arquivos

Abra as configurações com `Ctrl+,`. As mudanças valem na hora e são salvas no `settings.kdl`, na pasta do larperCord: `~/.config/larpercord/` no Linux e `%APPDATA%\larpercord\` no Windows. São 25 páginas, em três grupos: o seu usuário, o app e o próprio larperCord.

## Buscar nas configurações

O campo no alto do menu busca em todas as páginas de uma vez: o nome das opções e a descrição delas, os títulos das seções, as escolhas de um seletor, os cartões de Recursos, os temas, os idiomas e os plugins. Acento e maiúscula não importam ("notificacao" acha "Notificações"), os nomes em inglês valem em qualquer idioma da interface, e cada palavra digitada precisa aparecer em algum lugar. Os resultados vêm agrupados por página, o melhor primeiro, com o trecho achado aceso. Clique num, ou ande com `↑` e `↓` e aperte `Enter`, e a página abre já na opção, que pulsa um instante (com Reduzir movimento, ela só fica acesa). O `Ctrl+F` põe o foco no campo com as configurações abertas (ele segue a tecla de **Buscar mensagens**: trocar aquela troca as duas) e o `Esc` limpa.

## As páginas

| Página | O que tem |
|---|---|
| **Minha conta** | Dados da conta, o nome que aparece, os pronomes e o Sobre mim, a foto, o banner e a cor do banner, as cores do tema do perfil, o estilo do nome, a decoração, o efeito e a plaquinha que você tem, com uma prévia ao vivo do seu cartão de perfil; o nome de usuário, o e-mail e a senha; a autenticação em duas etapas (app autenticador, códigos de backup, SMS); pedir os seus dados; desativar ou excluir a conta; e sair. Veja [A segurança da conta](page:account#a-seguranca-da-conta) |
| **Privacidade** | Indicador de digitação, animação do Tenor e do Giphy, modo streamer, registro de mensagens, guardar mensagens no disco, limpar o cache, Rich Presence, o Spotify local, o jogo aberto (a sua lista e a do Discord), o aviso antes de entrar num servidor, o texto dentro das imagens (com o Tesseract instalado) e um botão para a página Rede |
| **Privacidade e segurança** | A privacidade guardada na sua conta do Discord: o filtro de spam nas DMs, a mídia sensível, as DMs de membros de servidores, os pedidos de mensagem, quem pode mandar pedido de amizade e mostrar a atividade |
| **Apps autorizados** | Apps e sites em que você entrou com o Discord, o que cada um vê, e **Desautorizar** |
| **Dispositivos** | Onde a sua conta está aberta, com **Sair** em cada um e em todos os outros |
| **Conexões** | Contas ligadas (Steam, GitHub, Spotify…) com a visibilidade, **Remover** e conectar uma nova pelo navegador |
| **Alertas e filtros** | Palavras de alerta, filtro de palavras, pessoas ignoradas (na conta ou neste computador) e modo foco |
| **Aparência** | Modo (escuro, claro, seguir o sistema), tema com miniaturas e as opções dele, tamanho do texto, tamanho da interface (75 a 200%), modo compacto, avatares, relógio de 24 horas, status em anel, cor de destaque, cantos, cores personalizadas do tema, restaurar a largura dos painéis, lista de membros, barra de status, os contadores na barra de servidores, os ícones de plataforma, e o tempo da call nos canais de voz com o formato dele |
| **Mascote** | Terminal ou Clássico, com a prévia ao vivo, a abertura (o Terminal tem cinco, ou Sortear) e **Ver a abertura de novo**, o mascote no canto, o quanto ele se mexe, as chaves dele e a plantinha. Veja [O mascote](page:mascot) |
| **Acessibilidade** | Reduzir movimento, cores dos cargos, sublinhar links |
| **Animações** | Uma prévia ao vivo, o interruptor **Animações** (a mesma opção do Reduzir movimento, ao contrário), seguir o sistema, velocidade, estilo e um interruptor por grupo (abaixo) |
| **Chat** | Reproduzir GIFs automaticamente, imagens de links, procurar imagens na web (e o site), modo economia, vídeo, ver dentro de .zip, sempre mostrar spoilers, emojis e figurinhas do Nitro como imagem, prévia do markdown, a barra de formatação, dividir mensagens longas, o botão de mencionar, mensagens que se apagam, o que mudou na edição, abrir na primeira não lida, digitando na lista de canais, a última mensagem no perfil. **Escolher a pasta do FFmpeg…** aponta o app para um FFmpeg 7, 8 ou 9 "shared" que você já tem. Sem o FFmpeg, a parte de vídeo diz por que ele não foi encontrado, qual pacote instalar no Linux, e tem um botão **Baixar FFmpeg** no Windows |
| **Voz** | Microfone e saída, volumes, detecção de voz ou aperte para falar, teste do microfone, filtros, supressão de ruído, tempo de fala, um som para cada evento da call, a mesa de som, o vídeo (a câmera dos outros, a placa de vídeo, o volume das transmissões) e a sua câmera (qual, a resolução, os quadros por segundo, a placa de vídeo, a prévia). Veja [Chamadas de voz](page:voice) |
| **Notificações** | Notificações na área de trabalho (com a foto de quem mandou e o texto da mensagem, ou não), avisos dentro do app, piscar na barra de tarefas, o som de mensagem nova, ficar ausente sozinho (desligado, ou depois de 5, 10, 15 ou 30 minutos), os pacotes de sons (Suave, Clássico, 8 bits) com Exportar e Importar, os [gatilhos](page:features#gatilhos), e as pessoas que sempre notificam ou cujas chamadas não tocam |
| **Atalhos de teclado** | A navegação estilo vim e a lista de atalhos. Clique num atalho que dá para trocar e aperte as teclas novas; **Padrão** volta. Veja [Trocar um atalho](page:shortcuts#trocar-um-atalho) |
| **Idioma** | Seguir o sistema, Português (Brasil), English (US), 日本語 (japonês), Русский (russo), ou qualquer idioma de um arquivo na pasta de traduções, cada um com quanto do app ele traduz. Botões abrem a pasta de traduções e o [editor de traduções](translate:new) |
| **Rede** | O proxy (tipo, endereço, porta, login e senha) e **Usar o proxy em tudo**. A tela de entrada tem o mesmo formulário em **Conectar por um proxy**. Veja [Proxy](page:privacy#proxy) |
| **Avançado** | Modo desenvolvedor (IDs das mensagens, "Copiar ID"), recarregar temas ao salvar, fechar para a bandeja, abrir quando o computador ligar (também minimizado na bandeja), peso do texto, o registro de depuração e quantas vezes o Discord pediu captcha ou verificação |
| **Recursos** | Todos os recursos opcionais num lugar só, com busca, em cartões por área: o interruptor de cada cartão é a mesma opção da página dele, **Ajustar…** abre essa página na opção, e os que entraram nesta versão dizem **Novo** |
| **Desempenho** | RAM ao vivo, CPU por quadro, quadros pulados porque nada mudou, CPU parado e mensagens por canal; para onde vai a memória; limites de memória para imagens, cada GIF e mensagens; e o **Renderizador** (abaixo) |
| **Erros no código** | Um servidor de linguagem que confere o bloco de código que você está digitando, desligado por padrão. Veja [Erros no código](page:lsp) |
| **Plugins** | Um cartão para cada plugin (o que ele é e o que pede), ligar e desligar, erros, aprovação de hosts, o painel dele, Recarregar e Instalar os incluídos |
| **Atualizações** | A versão atual, **Verificar atualizações**, **Verificar ao abrir**, **Baixar e instalar** quando há versão nova, e **Reiniciar o larperCord** |
| **Novidades** | O que mudou em cada versão, **Fazer o passeio pelo app** e, quando a versão tem um próprio, o cartão "O que há de novo" de novo |
| **Sobre** | Versão e com o que foi feito. Clique no mascote e ele reage |

**Animações** começa com uma faixa que repete três amostras (uma mensagem chegando, um interruptor, um painel abrindo) com o que está escolhido agora; ela só anda com a página na tela. **Seguir o sistema** para as animações quando o GNOME está com "Animações" desligado (lido pelo portal de configurações), o KDE com a velocidade das animações no mínimo (`AnimationDurationFactor=0` no `kdeglobals`) ou o Windows com "Mostrar animações no Windows" desligado; confere de novo quando a janela volta ao foco. **Velocidade** (0,5× a 2×) multiplica o `motion-speed` do tema, e **Estilo** (Seguir o tema, Suave, Mola, Nenhum) passa por cima do `motion-style` do tema quando não é Seguir o tema. Os grupos são Conversa, Navegação e painéis, Popups e menus, Voz e calls, Detalhes do mouse, Enfeites e Fundo; desligar um faz só aquilo aparecer e sumir na hora. O mesmo interruptor é um cartão em Configurações → Recursos.

O **Renderizador**, em Configurações → Desempenho, é **Automático** ou um dos backends de renderização que o SDL tem no seu computador (Vulkan, OpenGL, Direct3D…). Ele é lido antes de a janela abrir, então vale na próxima vez que o app abrir. Se o escolhido não abrir, o app abre no automático e a página avisa. Serve para quando um deles se dá mal com o driver da sua placa de vídeo. A variável `LARPER_RENDERER` vale mais que essa escolha ([Variáveis de ambiente](page:shortcuts#variaveis-de-ambiente)).

**Fechar para a bandeja** vem ligado: o ícone do larperCord fica na bandeja do sistema da abertura até sair, com **Abrir o larperCord** e **Sair** no menu dele mesmo com a janela aberta, e fechar a janela deixa o app conectado lá. O clique esquerdo no ícone traz a janela para a frente, ou a esconde na bandeja se ela já está aberta na frente, e o direito abre o menu. Desligado, não há ícone nenhum e fechar a janela encerra o app. O Windows sempre tem bandeja. No Linux ela precisa de um painel com bandeja StatusNotifier: sem ele a opção fica apagada, com o motivo, e fechar a janela encerra o app. No Linux o ícone mora num processo pequeno à parte (cerca de 6 MB, sem despertar nenhum parado), que volta sozinho se cair.

**Abrir o larperCord quando o computador ligar**, em **Sistema** na mesma página, vem desligado. No Linux ele grava `dev.larpercord.desktop` em `~/.config/autostart/` (ou `$XDG_CONFIG_HOME/autostart/`), que o ambiente gráfico abre no login, apontando para o larperCord que você está usando; desligar apaga o arquivo. No Windows é o valor `larperCord` em `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`, que os Aplicativos de inicialização do Gerenciador de Tarefas também mostram e desligam. O interruptor mostra o que está lá de verdade, então desligar pelas configurações do ambiente ou do Windows aparece aqui também. **Começar minimizado na bandeja** acrescenta `--hidden`: o app abre só com o ícone na bandeja, já conectado. Ele precisa de **Fechar para a bandeja** e de uma bandeja: quando não há nenhuma no login (ele espera o painel até 15 s), ou a conta precisa entrar de novo, a janela aparece. A mesma opção é um cartão em Configurações → Recursos. Desinstalar pelos scripts tira a entrada.

**Abrir links discord:// com o larperCord**, logo abaixo, faz do larperCord o app dos links `discord://`, os que o "Abrir no app" do navegador e outros programas usam. Nada muda até você clicar. No Linux ele garante uma entrada de app que aceita links (a do `install.sh` ou do pacote do AUR tem `MimeType=x-scheme-handler/discord` e `%u`; com uma antiga, ou nenhuma, ele grava `~/.local/share/applications/dev.larpercord.desktop` apontando para a cópia que você está usando) e roda `xdg-mime default dev.larpercord.desktop x-scheme-handler/discord`, ou escreve essa linha no `~/.config/mimeapps.list` ele mesmo quando não há `xdg-mime`. No Windows ele grava `HKCU\Software\Classes\discord` com este `larpercord.exe`; o `install.ps1` já faz isso quando nenhum outro app (como o Discord) tem os links. A nota embaixo do botão diz quem abre os links agora. Quando um link chega com o larperCord já aberto, até só na bandeja, ele vai para essa janela em vez de abrir uma segunda cópia. Links de canal e de mensagem abrem o canal na mensagem (`discord://-/channels/…`, threads também), convites abrem o cartão de entrar (entrar continua sendo um clique seu), links de pessoa abrem o perfil, e as páginas do Discord que o app não tem (a loja, as configurações da conta, a descoberta) abrem no navegador; links de login e de autorização são ignorados.

**Salvar registro de depuração** grava o `debug.log` na pasta de cache (`~/.cache/larpercord/` no Linux, `%LOCALAPPDATA%\larpercord\` no Windows) até você desligar ou fechar o app. **Abrir a pasta do registro** e **Copiar o caminho do arquivo** levam até ele. O token nunca entra no arquivo. No Windows é assim que se vê o registro do app, porque a versão para Windows não tem console.

**Apagar todos os dados…**, no fim da mesma página, apaga tudo o que o larperCord guarda neste computador sem desinstalar: as pastas de configurações e de cache (configurações, os seus temas, mascotes, sons e plugins, rascunhos, mensagens salvas, o cache de mensagens, o FFmpeg baixado e os registros) e as contas salvas, com os tokens do chaveiro ou do Gerenciador de Credenciais. Ele pergunta antes, com o **Cancelar** ao lado; depois de confirmar, o app fecha e nada é gravado de volta na saída. A sua conta do Discord não é tocada.

## Escolhas de privacidade que valem conhecer

| Opção | Padrão | Efeito |
|---|---|---|
| Enviar indicador de digitação | ligado | Os outros veem "digitando…" enquanto você escreve |
| Última mensagem no perfil | ligado | Abrir o perfil de alguém num servidor pergunta à busca do Discord pela última mensagem dela ali, uma vez por pessoa e servidor |
| Animar GIFs do Tenor e do Giphy | desligado | Baixa do site deles, que vê o seu IP. Desligado, você recebe uma prévia parada pelo Discord |
| Modo streamer | desligado | Esconde o seu e-mail e o seu nome de usuário nas configurações |
| Registro de mensagens | desligado | As mensagens apagadas continuam visíveis, marcadas, e as edições guardam o original. Só local |
| Guardar mensagens no disco | ligado | As conversas abrem na hora e o `Ctrl+F` funciona offline. Só o seu usuário lê os arquivos |

## Arquivos no disco

Tudo fica em duas pastas:

| | Linux | Windows |
|---|---|---|
| Configurações e seus arquivos | `~/.config/larpercord/` | `%APPDATA%\larpercord\` |
| Cache e registro | `~/.cache/larpercord/` | `%LOCALAPPDATA%\larpercord\` |

`XDG_CONFIG_HOME` e `XDG_CACHE_HOME` substituem a primeira parte quando estão definidas, nos dois sistemas. No Windows, digite `%APPDATA%\larpercord` na barra de endereço do Explorador de Arquivos (ou no `Win+R`) para abrir a pasta. Configurações → Plugins mostra o caminho completo da pasta de plugins.

Na pasta de configurações:

| Arquivo | O que é |
|---|---|
| `settings.kdl` | Configurações, incluindo as opções e cores de cada tema, os atalhos que você trocou (linhas `keybind`), o renderizador, o volume, o Silenciar para mim, o Tirar ruído e o Igualar volume de cada pessoa na call (pelo ID dela), as DMs fixadas no topo e os servidores que escondem os canais silenciados, e os sons da mesa de som (linhas `soundboard-sound`) |
| `themes/*.kdl` | Seus temas. Crie a pasta antes de abrir o app, ou reinicie ele uma vez (Configurações → Atualizações → Reiniciar o larperCord) |
| `plugins/*.lua` | Seus plugins |
| `plugins.kdl` | Quais plugins estão desligados, os hosts aprovados e o painel lateral |
| `plugin-data/` | O que cada plugin guarda, por conta |
| `drafts.kdl` | Rascunhos não enviados por canal |
| `saved-<conta>.json` | Mensagens salvas e anotações |
| `historico/<conta>/` | Histórico de nomes (`perfis.lph`), das calls (`calls-AAAA-MM.lch`, um por mês) e o visto por último (`visto.lpv`), só o que o app viu; Configurações → Privacidade desliga e apaga |
| `accounts` | Contas guardadas: só ID, nome e foto |
| `tokens/<ID>` | Tokens lembrados, só quando não há chaveiro (Linux) ou o Gerenciador de Credenciais falha (Windows) |
| `sons/` | Cópias dos arquivos de som escolhidos em Configurações → Voz |
| `mesa/` | Cópias dos arquivos de som da mesa de som |
| `instance.lock`, `instance.port` | Impedem uma segunda cópia do app de abrir; ela traz a primeira para a frente |

Na pasta de cache:

| Arquivo | O que é |
|---|---|
| `messages/` | Cache de mensagens: 200 mensagens por canal, teto de 50 MB |
| `debug.log` | Só é gravado com Configurações → Avançado → Salvar registro de depuração ligado. Recomeça depois de 4 MB |
| `lsp-scratch/` | Pasta onde roda o servidor de [erros no código](page:lsp); esvaziada antes de cada início |
| `ffmpeg/` | Só no Windows: o que Configurações → Chat → Baixar FFmpeg instala |

No Linux, as pastas do app ficam com `700` e os arquivos com os seus dados com `600`, então só o seu usuário lê. No Windows, elas ficam dentro do seu perfil de usuário, que os outros usuários não abrem.

Mais dois, que ficam na sua pasta pessoal mesmo com `XDG_CONFIG_HOME` ou `XDG_CACHE_HOME` definida:

| Caminho | O que é |
|---|---|
| `~/.config/larpercord/token` | Só no Linux: arquivo de token opcional (`chmod 600`), de antes das várias contas |
| `~/.cache/wal/colors` | Só leitura: a paleta do pywal, para os temas que a usam. No Windows só é lida quando `HOME` existe (`%HOME%\.cache\wal\colors`), e as mudanças não são acompanhadas |

No Linux, escolher o mascote Clássico grava o ícone do menu de aplicativos em `~/.local/share/icons/hicolor/128x128/apps/larpercord.png` (dentro de `XDG_DATA_HOME` quando ela existe), e voltar para o Terminal põe o Terminal lá, para o menu e as barras de tarefas do Wayland mostrarem o mascote escolhido.

Para voltar ao padrão, encerre o app e apague o `settings.kdl` da pasta de configurações (`~/.config/larpercord/` no Linux, `%APPDATA%\larpercord\` no Windows). Fechar a janela não basta enquanto o app fica na bandeja: use **Sair** no menu do ícone da bandeja. Para tirar o app e tudo o que ele guardou, veja [Desinstalar](page:getting-started#desinstalar).
