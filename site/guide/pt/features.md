# Tour de recursos

Tudo aqui funciona no modo demonstração, exceto onde precisa da rede de verdade. Para o que falta ou está parcial, veja [Estado e roadmap](page:status).

## Conversas

- **Mensagens**: enviar, editar (`↑` na caixa vazia edita a última), excluir, e mensagens pendentes confirmadas pelo servidor. As mensagens são agrupadas, com separadores de dia.
- **Respostas**, com a curvinha e um clique que pula até a original. O "@ LIGADO / @ DESLIGADO" da barra da resposta escolhe se o autor recebe a menção, e a resposta a uma mensagem sem texto mostra o que ela tinha (um arquivo, uma figurinha, uma mensagem de voz, uma enquete).
- **Opções de envio** ao lado do botão de GIF: mensagem silenciosa (ou `@silent ` no começo), sem prévia de links ou sem mencionar ninguém. Cada arquivo da bandeja de envio pode virar spoiler e ter texto alternativo.
- **Reações**, um seletor de emoji e uma barra de ações ao passar o mouse em cada mensagem. Botão direito numa reação, ou Ver reações, mostra quem reagiu.
- **Enquetes**: vote, tire o voto ou veja o resultado antes, e clique numa resposta para ver quem votou nela.
- **Seleção de texto** entre várias mensagens com o mouse, depois `Ctrl+C`.
- **Caixa de texto com várias linhas**: quebra o texto longo e cresce até 10 linhas. `Enter` envia e `Shift+Enter` abre uma linha nova. Árabe e hebraico digitados aparecem na ordem certa e alinhados à direita, como nas mensagens enviadas, e o cursor, o clique, a seleção, o `Backspace`, o `←` e o `→` seguem o texto na tela.
- **Mensagens longas**: passou do limite da sua conta (2000 caracteres, 4000 com o Nitro), **Enviar em N mensagens**, em cima da caixa, manda o texto em várias partes, cortadas entre parágrafos, depois linhas, frases e palavras. Um bloco de código só é partido quando não tem outro jeito, e aí ele fecha e reabre com a linguagem; negrito, sublinhado, riscado e spoiler também fecham e reabrem. As partes vão na ordem, cada uma depois de a anterior ser confirmada, esperando o modo lento. De 80% do limite em diante, um contador (`1850/2000`) aparece em cima da caixa, vermelho quando passa.
- **Barra de formatação**: selecione um texto na caixa e uma barra aparece em cima dele com negrito, itálico, sublinhado, riscado, spoiler, código, bloco de código, citação e link. O mesmo botão tira a formatação.
- **Correção ortográfica**: as palavras erradas na caixa ganham um zigue-zague vermelho quando você para de digitar; o botão direito numa delas mostra as sugestões do dicionário ou **Adicionar ao dicionário**. Código, links, menções e emoji ficam de fora. No Linux usa o Hunspell com os dicionários instalados (Configurações → Chat diz qual pacote instalar quando não há nenhum); no Windows, o corretor do próprio Windows.
- **Botão de mencionar**: o **@** na barra que aparece com o mouse em cima da mensagem de outra pessoa põe a menção de verdade dela na caixa, onde está o cursor.
- **Texto em voz alta**: `/tts texto` manda uma mensagem para ser lida em voz alta, e as que chegam assim são lidas pela voz do sistema (Configurações → Acessibilidade → Texto em voz alta: nunca, no canal aberto ou em todos os canais, as suas também, voz, velocidade e volume). **Ler em voz alta** no menu de uma mensagem lê qualquer uma. No Linux usa o espeak-ng (ou o speech-dispatcher); no Windows, as vozes do SAPI.
- **Denunciar mensagem…**: no menu da mensagem de outra pessoa, o fluxo de denúncia do próprio Discord (as telas, escolhas e caixas dele, depois **Enviar denúncia**). Nada sai antes desse clique.
- **Rascunhos** por canal: o texto não enviado volta quando você retorna ao canal, mesmo depois de fechar o app.
- **Histórico** carregado conforme você rola para cima, sem a tela pular, numa lista virtualizada.
- **Mensagens de sistema**: entradas, calls, fixadas, boosts.
- **Registro de mensagens** (opcional): as mensagens apagadas continuam na tela, marcadas, e as edições guardam o original. Só local.
- **Mensagens que se apagam sozinhas**: **Apagar depois de…** no menu da sua mensagem (5 min, 1 h, 8 h, 24 h ou 7 dias), ou **Apagar depois de** nas opções de envio, para a próxima mensagem. Uma ampulheta com o tempo que falta aparece na mensagem, e **Cancelar autodestruição** fica no mesmo menu. O app apaga na hora com a janela aberta, minimizada ou na bandeja; se estava fechado nessa hora, apaga assim que conectar de novo. A que já sumiu sai calada (o registro de depuração diz). A lista fica por conta, só neste computador.
- **Enviar depois**: **Enviar depois…** nas opções de envio, ao lado do botão de GIF, agenda o que está na caixa: em 30 minutos, em 1 hora, amanhã às 9:00, ou na data e hora que você escolher ou escrever (`18:30`, `9pm`, `2h`, `amanhã 9:00`, `25/12 14:00`), na ordem de data do seu idioma e no seu formato de 12/24 horas. Sem conexão, **Quando conectar** manda assim que a conexão voltar. O Discord não agenda mensagens de usuário, então quem manda na hora é o larperCord, aberto e conectado, pelo mesmo caminho do Enter. Se o app estava fechado ou sem conexão nessa hora, ele não manda atrasado sozinho: um aviso pergunta sobre cada uma (enviar agora, outro horário ou cancelar). A que o Discord recusar (sem permissão, modo lento, canal apagado, sessão que não vale mais) fica na lista com o motivo. Uma faixa em cima da caixa mostra quantas estão agendadas naquele canal, e a aba **Agendadas**, ao lado das salvas, lista todas, para editar o texto ou a hora, enviar agora ou cancelar. Só texto (sem anexos); a lista fica por conta, só neste computador. Configurações → Recursos → Enviar depois desliga: as agendadas ficam guardadas, pausadas.
- **O que mudou na edição**: quando alguém edita uma mensagem que o app já tinha visto, o mouse em cima do "(editado)" mostra a última edição palavra por palavra, o que saiu riscado em vermelho e o que entrou sublinhado em verde, e um clique mostra todas as versões guardadas (as 3 últimas, só na memória). Mensagem que o app não viu antes da edição só diz "(editado)", como antes.

## Threads e fóruns

- **Threads** ficam abaixo do canal pai, recolhíveis e com contagem de não lidas. Abrem como qualquer conversa, com abas, tela dividida, rascunho, cache e busca.
- A mensagem que abriu a thread mostra um cartão com o número de mensagens e a última atividade. Criar, entrar, sair e ver as arquivadas ficam no menu.
- **Editar thread…**, no menu dela ou clicando no título, muda o nome, as tags de um post de fórum e o auto-arquivar; arquivar e trancar são um clique. Só aparece o que você pode fazer. O painel de threads tem a aba **Privadas**, com as threads privadas arquivadas.
- **Fóruns e canais de mídia** mostram a lista de posts no lugar da conversa, com busca local, ordem por atividade, mais páginas sob demanda e **Novo post** com título, tags e texto.
- As permissões vêm do canal pai, e a lista de membros mostra quem está na thread.

![Uma thread aberta como conversa](shot:f-threads)

![A lista de posts de um fórum](shot:f-forum)

## Emoji e autocompletar

- **Emoji personalizado** aparece como imagem, animado inclusive, grande quando a mensagem é só emoji, e nas reações. **Figurinhas** PNG, APNG e GIF viram imagem, e a aba **Figurinhas** do seletor de GIFs envia.
- **O seletor** tem a lista Unicode inteira, busca em português e inglês, recentes e os emojis dos seus servidores, e avisa quando um emoji precisa de Nitro.
- **Emojis e figurinhas do Nitro como imagem** (Configurações → Chat, desligado de começo): sem Nitro, o emoji animado ou de outro servidor vai como um link da imagem dele no CDN do Discord, que o Discord mostra como a figura (sozinho na mensagem, aparece só a figura), e a figurinha de outro servidor, ou de um servidor que perdeu os impulsos, vai como uma imagem anexada de até 160 px (o PNG animado vira WebP animado). Só vale para o que o Nitro liberaria: emojis e figurinhas que o canal ou o servidor bloqueia (de fora proibidos, emoji só para alguns cargos, canal sem links com prévia ou sem anexos) continuam trancados, e o seletor diz o porquê. Reação continua pedindo Nitro.
- **Emojis favoritos**: a estrela no emoji sob o mouse no seletor (ou o botão direito nele) põe nos favoritos da sua conta, a mesma lista que o Discord mostra nos seus outros aparelhos, e eles ficam numa fileira **Favoritos** no topo do seletor.
- **Autocompletar**: na caixa de texto, `@`, `#`, `:ab` e `/` abrem uma lista (o `/` lista os comandos de barra dos bots do servidor e dos seus apps). Use as setas e depois `Tab` ou `Enter`, `Esc` ou um clique. Nomes com espaço viram menção de verdade ao enviar.
- **Super reações**: **Adicionar super reação** no menu da mensagem, o botão **Super** no topo do seletor ao reagir, ou **Super reação** no pé da lista de quem reagiu. Elas ganham um chip só delas, na cor que o Discord manda, e a que chega enquanto você olha estoura em faíscas (não com "Reduzir movimento"). O Discord só aceita de contas com Nitro ou com super reações sobrando, e o motivo dele aparece quando recusa.
- **O modo economia** mostra o emoji personalizado como `:nome:` e não baixa nada.

![O seletor de emoji](shot:f-emoji)

![O autocompletar na caixa de texto](shot:f-autocompletar)

## Leitura e fixadas

- **Leitura sincronizada com o Discord**: não lidos e menções certos ao abrir o app, e ler em outro aparelho limpa aqui. As confirmações de leitura funcionam como as do cliente oficial, no máximo uma por canal a cada 3 segundos, e nenhuma sozinha com a janela sem foco.
- **Marcar como lido** por canal e por servidor, e **marcar como não lida** a partir de qualquer mensagem.
- **A linha de novas mensagens** vem com um botão que pula para a primeira. O canal abre na primeira não lida, o que dá para desligar em Configurações → Chat.
- **Mensagens fixadas**: o alfinete no cabeçalho, e fixar ou desafixar pelo menu. Ir para qualquer mensagem antiga carrega o histórico em volta dela, com **Voltar ao presente** para retornar. O painel de fixadas carrega mais de 50 com **Carregar mais**.
- **Links do Discord abrem no app**, inclusive os de `ptb.` e `canary.`. Convites viram um cartão com o servidor e os membros e um botão **Entrar**. Entrar avisa antes que entrar ou sair de muitos servidores rápido é o motivo mais comum para contas em clientes de terceiros serem bloqueadas.
- Clicar em `@alguém` abre o perfil, clicar em `#canal` abre o canal, e o horário mostra a data completa ao passar o mouse.

![O painel de mensagens fixadas](shot:f-fixadas)

## Markdown

**Negrito**, *itálico*, ~~riscado~~, `código`, spoilers, menções `<@id>` e `<#id>`, links e emoji colorido. Os blocos de código ganham realce nas cores do tema a partir da etiqueta do bloco (zig, c/cpp, js/ts, py, rust, go, sh, json, lua, java/kotlin, c#, diff) e um botão **Copiar**. Opcionalmente, uma prévia ao vivo fica acima da caixa de texto enquanto você digita.

Também: títulos com `#`, `##` e `###`, texto pequeno com `-#`, citações com `>` e `>>>`, listas e links `[texto](url)`, que mostram o endereço real ao passar o mouse. Blocos de código com mais de uma linha têm número de linha (que fica fora do que você copia). Enquanto você digita um bloco, um [servidor de linguagem à sua escolha](page:lsp) pode apontar erros.

## Bots e cartões

Bots e webhooks levam a etiqueta BOT ao lado do nome, com um ✓ nos bots verificados. Cada mensagem de webhook fica com o nome e a foto com que foi enviada, e o cartão dele não tem a caixa "Mensagem", porque webhook não é uma conta.

Embeds e as mensagens com componentes novos do Discord mostram texto, miniaturas, separadores, galerias, arquivos e botões de link. O texto deles pode ser selecionado e copiado com Ctrl+C. Encaminhadas aparecem como cartões.

Botões e menus de seleção falam com o bot, com um indicador de carregando e "Esta interação falhou" quando ele não responde. Os formulários dos bots (modais) abrem no app, e digitar `/` abre um painel para os subcomandos, as opções e os arquivos de um comando de barra. Respostas que só você vê avisam isso e podem ser dispensadas. Comandos de apps no botão direito e arquivos dentro dos formulários de bots ainda não têm suporte.

## Mídia

- **Imagens** e **GIFs**, com cache de tamanho fixo, visualização em tela cheia e envio pelo seletor, arrastando e soltando ou com `Ctrl+V`. WebP e APNG animado também são decodificados. GIFs longos tocam todos os quadros, e a estrela em qualquer GIF, vídeo ou imagem da conversa põe nos seus favoritos, guardados como o Discord guarda (GIF do Tenor ou do Giphy pelo link da página, anexo pelo arquivo).
- **Seletor de GIFs**: Em alta, busca, Favoritos e Figurinhas. Os GIFs ficam num mosaico como o do Discord, cada um com a altura do formato dele, e só os que estão na tela baixam e animam (com a janela em foco; com "Reduzir movimento", só o que está sob o mouse). **−** e **+** ao lado da busca, ou Ctrl + roda do mouse, dão zoom de 2 a 6 colunas, guardado nas configurações. O botão ao lado deles abre uma vista grande que ocupa quase a janela inteira, com mais colunas e a mesma busca; o botão ou o Esc voltam.
- **Spoilers e mídias sensíveis** ficam atrás de uma capa até você clicar, sem baixar nada antes. Imagens com o link do Discord vencido são renovadas sozinhas.
- **Mensagens de voz** têm um player com a onda para pular. Gravar ainda não tem suporte.
- **Embeds** como cartões: cor, autor, título, descrição em markdown, campos, imagem, miniatura e rodapé.
- **Vídeo na conversa** para anexos e links diretos `.mp4`/`.webm`, pelo FFmpeg 7, 8 ou 9, que só é carregado no primeiro play. No Linux é o FFmpeg do sistema (distros antigas trazem um mais velho, que é ignorado). No Windows, Configurações → Chat → **Baixar FFmpeg** baixa e instala (cerca de 80 MB, conferidos por SHA-256), ou o app usa as DLLs do FFmpeg que achar ao lado do `larpercord.exe` ou em qualquer pasta do `PATH`. Nos dois sistemas, **Escolher a pasta do FFmpeg…** no mesmo lugar aceita uma versão "shared" do FFmpeg que você já tem, e sem o FFmpeg a página diz o porquê: um `ffmpeg` estático no `PATH`, sem as bibliotecas (é o que o winget, o choco e o gyan.dev instalam), uma versão que o app não usa ou uma biblioteca que não carregou, com o motivo dado pelo sistema. Play e pausa, barra de progresso e som, até 854×480 a cerca de 30 qps. O vídeo fora da tela pausa, e 30 segundos depois tudo é liberado. Sem o FFmpeg, ele abre no navegador.
- **Modo economia**: imagens, fotos de perfil e anexos só baixam quando você clica.
- **Salvar no disco**: botão direito numa imagem, GIF, vídeo ou arquivo (ou os botões da tela cheia) → **Salvar…** ou **Salvar em Downloads**. Fica o arquivo original, não a prévia reduzida, com outro nome se já existe um igual.
- **A tela cheia** passa pelas outras imagens da conversa com as setas na tela ou as teclas `←` `→`, com "3 / 12" em cima, e tem **Copiar link** e **Procurar na web**: a busca reversa da imagem no navegador (Google Lens, Bing, Yandex ou TinEye, escolhido em Configurações → Recursos). Só o endereço da imagem vai para esse site, e só no clique.
- **Dentro de um .zip**: **Ver conteúdo** num .zip da conversa baixa só o fim do arquivo, onde o zip guarda a lista, e mostra as pastas e os arquivos com os tamanhos. **Baixar** num arquivo salva só ele, buscando só o pedaço dele. Arquivos guardados e com deflate funcionam; zip64, arquivos criptografados e outros métodos de compressão aparecem com o nome do problema.

## Achando as coisas

- **Paleta de comandos** (`Ctrl+K`, ou `Ctrl+Shift+P` para ações primeiro): busca aproximada em canais, DMs, servidores, temas, status, páginas de configurações e todas as opções liga/desliga.
- **Busca** (`Ctrl+F`): responde a cada tecla com um índice local das mensagens que já estão no seu computador (as da memória e as do cache de mensagens), sem internet. O Enter também pergunta ao Discord, que tem o histórico inteiro, e o que ele acha entra junto com o daqui, cada mensagem uma vez. Os resultados pulam até a mensagem.

| Filtro | Encontra |
|---|---|
| `from:nome` | mensagens dessa pessoa |
| `in:canal` | mensagens nesse canal |
| `mentions:nome` | mensagens que mencionam essa pessoa |
| `has:link` | mensagens com um link |
| `has:imagem` | mensagens com uma imagem (`has:image` também funciona) |
| `has:arquivo` | mensagens com um arquivo (`has:file` também funciona) |
| `has:video`, `has:som` | mensagens com um vídeo ou um som |
| `before:`, `after:`, `during:` | mensagens dessas datas (`2026-11-06` ou `06/11/2026`) |
| `"frase exata"` | essa frase |

A busca ignora maiúsculas e acentos, então `nao` encontra `não`, e enquanto você digita a última palavra vale como começo de palavra, então `hypr` encontra `hyprland`. `pinned:`, `has:embed` e `has:sticker` só funcionam na busca do Discord (Enter).

- **Texto dentro das imagens**: com o [Tesseract](https://github.com/tesseract-ocr/tesseract) instalado, Configurações → Privacidade → "Achar texto dentro das imagens" (desligado de começo) lê as imagens que a conversa já baixou, uma de cada vez com o app parado e fora de call, e a busca acha o texto delas. Um resultado achado numa imagem mostra o nome dela e o texto em volta do que casou (`🖼 print.png · …Internal Server Error`). Nada é baixado de novo para isso; "Ler as imagens desta conversa", na mesma página, baixa de novo as carregadas num tamanho bom, de propósito. Spoilers e imagens sensíveis ficam de fora. **Copiar texto da imagem**, no visualizador, copia o que está escrito em qualquer imagem, e **Ler um pedaço** (ou a tecla T) lê só o retângulo que você arrastar sobre ela, com o texto num cartão com Copiar. Configurações → Privacidade diz se o Tesseract foi achado, quais idiomas estão instalados e como instalar (Arch `tesseract tesseract-data-por`, Debian/Ubuntu `tesseract-ocr tesseract-ocr-por`, Fedora `tesseract tesseract-langpack-por`; o instalador da UB Mannheim no Windows).

- **Caixa de entrada** (`Ctrl+I`): DMs e menções não lidas de todos os servidores, agrupadas por canal, com prévia, ir até a mensagem e "Marcar tudo como lido". Uma segunda aba mostra as menções recentes do Discord.
- **Mensagens salvas** (`Ctrl+Shift+S`, ou botão direito → Salvar mensagem): até 500, com uma anotação de até 1.000 caracteres. Ficam só no seu computador, e nada vai para o Discord.
- **Lembretes de mensagens** (botão direito → Me lembrar…): em 20 minutos, 1 hora, 3 horas, amanhã às 9:00, semana que vem, ou na data e hora que você escolher, com uma anotação opcional. Na hora, um aviso fica na tela até você ir para a mensagem, adiar 10 minutos ou concluir; o mascote do canto leva o bilhete, e com a janela sem foco ou na bandeja sai uma notificação do sistema (fora do "Não perturbe"). O que venceu com o app fechado aparece como atrasado ao abrir. A aba Lembretes, ao lado das salvas, mostra o que venceu, o que vem e o que foi concluído, com editar e excluir. Só no seu computador.
- **Exportar uma conversa**: botão direito num canal ou numa DM, ou no nome da conversa no cabeçalho → **Exportar conversa…**, em HTML (uma página só, que abre sem internet, com as cores do seu tema), Markdown ou JSON, num período de dias. Só usa o que já está no computador e não pede nada ao Discord; role para cima antes para incluir mensagens mais antigas. A mídia é opcional e só copia arquivos que o app já baixou.

## Layout

- **Abas** para os canais abertos. `Ctrl+Clique` abre um em nova aba, e o clique do meio fecha.
- **Tela dividida**: "Abrir ao lado" no menu de um canal coloca até 3 conversas lado a lado, cada uma com o próprio histórico e posição de rolagem. A caixa de texto e o cabeçalho seguem o painel em foco.
- **Painéis ajustáveis**: arraste a borda da lista de canais, da lista de membros ou dos painéis da tela dividida. Duplo clique volta à largura do tema. A escolha fica salva, vale nos outros temas e cede quando a janela fica pequena demais para a conversa; Configurações → Aparência restaura tudo.
- **Esconder a lista de membros ou a barra de status** em Configurações → Aparência, e a conversa ocupa o espaço.
- **Pastas de servidores** das suas configurações do Discord, atualizadas ao vivo.
- **A lista de DMs** deixa a conversa mais recente em cima, ao vivo: uma mensagem que chega ou que você manda sobe a DM na hora, e uma DM que você fechou volta quando chega mensagem nova nela.
- **Fixar DMs no topo**: botão direito numa DM ou grupo → **Fixar no topo**. As fixadas ficam acima das outras, embaixo do título **Fixadas**, na ordem em que foram fixadas, e **Desafixar** devolve. Guardado por conta só neste computador.
- **Digitando na lista**: pontinhos animados na linha do canal ou da DM onde outra pessoa está digitando, com quem é com o mouse em cima. Só andam enquanto a linha aparece e ficam parados com Reduzir movimento. Configurações → Chat → **Digitando na lista de canais** desliga.
- **Contadores** embaixo do botão das mensagens diretas: quantos amigos estão online (o clique abre a aba Online) e em quantos servidores você está. Configurações → Aparência → **Contadores na barra de servidores** desliga.
- **Tamanho da interface** de 75 a 200% em Configurações → Aparência, ou `Ctrl` `+`, `Ctrl` `-` e `Ctrl` `0` de qualquer lugar. `F11` ou `Alt+Enter` liga e desliga a tela cheia.
- **Tela de amigos**: pedidos, aceitar e cancelar, começar DMs e uma aba **Adicionar amigo** que aceita o nome de usuário. DMs de quem não é seu amigo vão para **Pedidos de mensagem**, com uma aba de Spam, e não notificam.

## Pessoas

- **Cartão de perfil** com banner, cor de destaque, bio em markdown, pronomes, amigos e servidores em comum, jogo atual com o tempo decorrido, e a call em que a pessoa está, com um botão Entrar.
- **Perfil do servidor**: num servidor, cada pessoa aparece com o apelido e a foto que escolheu para ele, no lugar dos globais, em todo lugar: mensagens, respostas e menções, a lista de membros, a lista da call no canal de voz, a tela da call e o mixer, e a lista do `@` na caixa de mensagem, que acha pelos dois nomes. O cartão de perfil mostra o apelido do servidor com o nome global menor embaixo, e a bio, os pronomes e o banner do servidor quando a pessoa tem. Em DM e grupo continuam o nome e a foto globais.
- **Perfil completo** com abas: atividade, amigos e servidores em comum, conexões, emblemas e a sua nota privada.
- **Perfis como os do Discord**: um perfil com as cores de tema do Nitro pinta o cartão e o perfil completo nas duas cores, com o texto sempre legível em cima delas; o efeito do perfil toca por cima do cartão quando ele abre e quando o mouse volta, e para (só a imagem parada com "Reduzir movimento"). As cores e o efeito do perfil de um servidor aparecem nele, e o perfil mostra os emblemas do servidor depois dos globais e o ícone de cada cargo na lista de cargos.
- **Plaquinhas, nomes com estilo e tags de servidor**: a arte da plaquinha atrás do nome na lista de membros e na de DMs, o estilo do nome do Nitro (a fonte sempre; as cores e o efeito com o mouse na linha, e sempre nos perfis) e a tag do servidor ao lado do nome no chat, na lista de membros e nos perfis. O dono do servidor ganha uma coroa na lista de membros. Os temas podem atenuar ou esconder cada um (`profile.theme`, `member.nameplate`, `name.style`, `name.tag`).
- **De onde está conectada**: um monitor, um celular, um globo ou um controle pequenos ao lado do nome na lista de membros e na de DMs, e embaixo da foto nos perfis, na cor do status; com o mouse em cima, a lista. Configurações → Aparência → **Ícones de plataforma** desliga.
- **Histórico de nomes**: o perfil mostra os nomes que a pessoa já usou, em **Nomes anteriores**: nomes de exibição, nomes de usuário e apelidos em cada servidor, com a data em que cada um deixou de valer, e as fotos antigas numa fileira (o clique abre). O perfil completo tem também **Quem já se chamou…**: escreva um nome antigo e aperte Enter para achar quem usou. Só tem o que o app viu (os nomes chegam com o READY, as mensagens, as listas de membros e as atualizações de membros): a primeira vez que alguém aparece é o ponto de partida, depois só as mudanças ficam guardadas. É um arquivo por conta que só cresce no fim, na pasta das configurações, então o Apagar cache não leva; Configurações → Privacidade → **Histórico de nomes** desliga e apaga.
- **Mensagens em todos os servidores**, no menu do botão direito de alguém: tudo o que a pessoa mandou nos servidores em comum e na DM com ela, numa lista só, da mais nova para a mais antiga; o clique leva até a mensagem. Usa a busca do Discord um lugar de cada vez, com uma pausa entre eles, espera quando o Discord ainda está indexando um servidor ou pede calma, e carrega mais conforme você rola. Nada é pedido antes de você abrir, e um servidor que não deixa buscar fica de fora.
- **Última mensagem no servidor**: dentro de um servidor, o cartão de perfil e o perfil completo mostram "Última mensagem: há 3 dias em #geral", e o clique leva até ela. Pergunta à busca do Discord uma vez por pessoa e servidor quando o perfil abre, e não mostra nada onde o servidor não deixa buscar. Configurações → Chat → **Última mensagem no perfil** desliga.
- **Ver maior**: clique no banner ou na foto de um perfil para abrir a imagem inteira. O banner de um servidor abre do mesmo jeito na lista de canais, e os menus do servidor e da pessoa têm Ver ícone e Ver foto de perfil.
- **Seletor de status**: online, ausente, não perturbe, invisível, de 15 minutos a 3 dias ou até você mudar, gravado na sua conta. Clique no seu nome para um **status personalizado** com emoji e quando ele some.
- **Ausente sozinho**, como no app do computador: depois de 10 minutos sem mexer no computador (Configurações → Notificações → Ausente: desligado, 5, 10, 15 ou 30 minutos) você aparece como Ausente, a não ser que tenha escolhido Não perturbe ou Invisível, e volta no primeiro toque. O status gravado na conta não muda. Ausente, ou com a janela escondida na bandeja, o Discord manda as notificações para o celular. No Windows, e no Linux com o GNOME, mexer em qualquer programa conta; nos outros, só a janela do larperCord.
- **Bloquear, desbloquear e Adicionar amigo** pelo menu ou pelo perfil da pessoa. Configurações → Minha conta edita o nome que aparece, os pronomes e o Sobre mim, com uma prévia ao vivo do seu cartão de perfil ao lado dos campos, e também as cores do tema do perfil, o estilo do nome (fonte, efeito, cores) e, dos itens da loja que a conta tem, a decoração do avatar, o efeito do perfil e a plaquinha. O Discord recusa quase tudo isso sem Nitro, e o motivo dele aparece embaixo de cada um.
- **Rich Presence** (desligado por padrão, em Configurações → Privacidade): jogos com suporte mostram o que você está jogando.
- **O jogo aberto** (desligado por padrão, em Configurações → Privacidade): jogos sem Rich Presence aparecem como "Jogando …" pelo programa aberto, de uma lista que você monta. **Detectar jogos sozinho** soma os jogos da própria lista do Discord, como no app do computador, com o nome e a imagem do jogo: a lista (alguns MB) só é baixada com a opção ligada, no máximo uma vez por dia, e comparada com os programas abertos no seu computador. A sua lista vence a do Discord, e o Rich Presence do jogo vence as duas.
- **Spotify** (desligado por padrão, Configurações → Privacidade → Detectar o Spotify local): o que toca no Spotify do computador aparece como "Ouvindo Spotify", com a faixa e o artista, ao lado de um jogo. No Linux lê o player do Spotify pelo MPRIS (o app oficial, o spotifyd, o spotify-player ou o ncspot), no Windows o título da janela do Spotify.
- **Cargos**: lista de membros por cargo com as cores reais, e dar ou tirar cargos quando você tem permissão.

![Um cartão de perfil num servidor: o apelido do servidor, com o nome global embaixo](shot:f-perfil-servidor)

## Atenção

- **Palavras de alerta** contam como menções. Até 64 palavras, procuradas como palavra inteira, sem diferenciar maiúsculas.
- **Filtro de palavras** recolhe as mensagens que combinam atrás de um clique, e elas nunca notificam.
- **Ignorar** esconde as mensagens de alguém sem bloquear, gravado na sua conta do Discord. Quem foi ignorado antes da 0.6.2 continua ignorado só neste computador.
- **Modo foco**: por 15 minutos, 30 minutos, 1 hora ou até você desligar, só DMs e menções notificam e marcam como não lido.
- **Notificações na área de trabalho**, só com a janela fora de foco ou escondida na bandeja, mais a barra de tarefas piscando. No Linux elas passam pelo `notify-send` (da libnotify), e no Windows são notificações do Windows, pela área da bandeja. Canais silenciados nunca notificam, nem mensagens mandadas com @silent. Silenciar e o nível das notificações (todas, menções, nada, suprimir @everyone ou menções de cargo) sincronizam com a sua conta. A notificação mostra a foto de quem mandou quando a conversa já mostrou essa foto, e **Mostrar o texto da mensagem** (desligado, e sempre no modo streamer) deixa só quem mandou e onde.
- **Avisos dentro do app** (Configurações → Notificações, desligado de começo): com a janela à vista e outra conversa aberta, uma DM ou menção aparece num cartão no canto de cima; o clique abre a mensagem.
- **Pessoas que sempre notificam**: as DMs e menções delas notificam e tocam mesmo no Não perturbe e com a conversa ou o servidor silenciados (as mensagens @silent continuam quietas). **Não tocar chamadas de…**: uma chamada dessas pessoas não toca, não aparece por cima e não notifica. As duas ficam em Configurações → Notificações e no menu da pessoa.

## Gatilhos

Configurações → Notificações → **Gatilhos** tem regras que só avisam você, aqui no computador, quando acontece algo que o app já recebe:

- uma mensagem bate: palavras inteiras separadas por vírgula, ou uma expressão regular (sem diferenciar maiúsculas, conferida em tempo linear, então um padrão ruim não trava o app), de certas pessoas, num canal, DM ou servidor, com um tipo de menção (a mim, @everyone, cargo meu, qualquer uma);
- certas pessoas ficam juntas na mesma call (uma pessoa só: ela entrou numa call);
- N ou mais pessoas estão num canal de voz, ou abre vaga num canal de voz cheio (um com limite de pessoas);
- alguém começa uma transmissão, um amigo fica online, N amigos estão jogando o mesmo jogo, ou alguém reage à sua mensagem.

Cada regra escolhe o que fazer: uma notificação do sistema, um aviso dentro do app (que aparece mesmo com a janela em foco), o som de gatilho, o mascote reagindo, abrir o canal, piscar a janela ou rodar um programa deste computador. Comandos só rodam com **Comandos nos gatilhos** ligado; eles levam o programa e os argumentos, sem shell, e `{titulo}` e `{texto}` viram o texto do aviso, sempre como um argumento só. A lista tem ordem: a primeira regra ligada que bate com um acontecimento é a que avisa. Cada regra tem o seu interruptor, uma espera depois de avisar (nenhuma, de 1 minuto a 1 hora) e **Só quando eu não estiver nesse canal** (olhando a conversa, ou dentro da call). **Testar** faz o que a regra pede com um texto de exemplo. **Criar gatilho…** no menu de uma pessoa ou de um canal começa uma regra com ela.

Um gatilho nunca faz nada na sua conta do Discord: não entra em call, não manda mensagem, não reage. Isso é o que os self-bots fazem, e o Discord bane contas por isso. Sem regras, nada é olhado; logo depois de conectar, "ficou online" e "jogando" esperam 20 segundos, para quem já estava online não contar.

## Canais que você não pode abrir

O app calcula as exceções de permissão de cada canal do jeito que o Discord faz (`@everyone`, seus cargos, você). Um canal sem acesso aparece apagado, com cadeado e uma dica, e clicar só avisa isso, em vez de perguntar ao servidor. Canais de voz em que você não pode entrar têm o mesmo tratamento. Quando você não pode enviar, a caixa de mensagem diz por quê: sem permissão, thread trancada, castigo ou quarentena do AutoMod. Ela também mostra o modo lento, com contagem regressiva depois do envio.

## Servidores e grupos

Com a permissão de gerenciar o servidor, clique com o botão direito nele para editar nome, descrição, ícone e banner.

**Configurações do servidor…**, no menu do servidor, abre uma tela como a das Configurações, só com as abas que o seu cargo permite: Visão geral, Cargos, Emojis, Figurinhas, Mesa de som, Widget, Modelo do servidor, Link personalizado, Webhooks, Integrações, Segurança, AutoMod, Registro de auditoria, Banimentos, Comunidade (e, com ela ligada, Boas-vindas e regras e Perguntas de entrada), Membros e Convites. O menu rola quando não cabe. Cargos mostra a lista na ordem do Discord, com as permissões agrupadas do mesmo jeito; os cargos no nível do seu mais alto ou acima têm um cadeado, e uma permissão que você não tem não dá para dar nem tirar. As mudanças esperam na barra de "mudanças não salvas" até você salvar. Convites lista os links ativos com usos e validade, e revoga; o Registro de auditoria se lê como "ana baniu brunão — motivo", filtrado por pessoa ou ação. Emojis e Figurinhas enviam, renomeiam e excluem (um segundo clique confirma). Nos servidores com nível 2 de impulso, um cargo pode ter um ícone (uma imagem de até 256 KB ou um emoji), que aparece ao lado do nome no chat e na lista de membros e dentro da menção do cargo.

**AutoMod** lista as regras do servidor, cada uma com o seu interruptor, e edita: palavras personalizadas (com expressões regulares e palavras permitidas), spam, as listas do Discord de palavrões, conteúdo sexual e ofensas, menções em excesso (com a proteção contra raid) e nomes de perfil; as ações bloqueiam a mensagem com um texto seu, mandam um alerta num canal, castigam ou bloqueiam a pessoa de interagir; e dá para deixar cargos e canais de fora. Os limites do Discord são conferidos antes de mandar, e quando o Discord recusa, o porquê dele aparece. **Webhooks** lista por canal, cria um com nome, canal e foto, edita e exclui, e **Copiar URL** põe o endereço na área de transferência e em nenhum outro lugar (o Inspetor e o registro de depuração escondem o token dos webhooks); **Canais seguidos** lista os canais de anúncios de outros servidores que postam aqui. **Integrações** lista bots, aplicativos e ligações com a Twitch ou o YouTube; remover um bot também o expulsa.

**Visão geral** também muda as notificações padrão (todas as mensagens ou só @menções), o canal de mensagens do sistema e o que ele manda (boas-vindas aleatórias, a figurinha de resposta a elas, impulsos, dicas de configuração), o canal inativo com o prazo e a barra de progresso do impulso. **Segurança** tem o nível de verificação, o filtro de mídia explícita, o 2FA para moderar (só o dono; quando o Discord pede o código de dois fatores do dono, a janela [Confirme que é você](page:account#a-seguranca-da-conta) abre e a mudança sai de novo com ele, como em qualquer configuração do servidor para a qual o Discord peça; uma conta sem a autenticação em dois fatores é avisada para ativar em Minha conta), os alertas de raid com o canal dos alertas de segurança e as pausas de convites ou de DMs de 1 a 24 horas (os convites também sem prazo). **Membros** usa a busca de membros do Discord, 50 por vez com **Carregar mais**: busca pelo nome ou pelo ID, filtra por cargo, ordena pela entrada, mostra quando cada um entrou, os cargos, castigo e regras ainda não aceitas, dá e tira os cargos abaixo do seu e castiga, expulsa ou bane pelo diálogo de sempre. **Remover inativos…** mostra quantos membros sem aparecer há 1 a 30 dias (incluindo, se quiser, alguns cargos) vão sair antes de você confirmar; pede Gerenciar servidor e Expulsar membros, ou Administrador quando o servidor exige.

**Comunidade** lista o que o Discord pede antes de ligar (verificação "Baixo" ou acima, o filtro de mídia para todo mundo, um canal de regras e um canal para as novidades do Discord à moderação, que o Discord pode criar) e liga, com Administrador; ligada, muda esses dois canais e pode desligar a Comunidade. Os servidores da Comunidade ganham **Boas-vindas e regras**: a descrição da tela de boas-vindas e até 5 canais, cada um com descrição e emoji, e a triagem com até 16 regras (as outras perguntas do formulário ficam como estão). **Perguntas de entrada** (com Gerenciar cargos também) edita os canais padrão, contando em quantos o @everyone manda mensagens, e as perguntas, cada opção dando cargos e canais. **Widget** liga o widget do servidor, escolhe o canal do convite e copia o link da API JSON e o código para um site. **Link personalizado** vem com o nível 3 de impulso; sem ele, a aba avisa e ainda tira um link que sobrou. **Modelo do servidor** cria um modelo com nome e descrição, copia o link discord.new, sincroniza com o servidor de agora e exclui. **Mesa de som** lista os sons do servidor e as vagas do nível de impulso, envia um som MP3 ou Ogg de até 512 KB e 5,2 segundos com nome, emoji e volume, e edita ou exclui (só com Criar expressões, só os seus). Todo limite é conferido antes de mandar, e quando o Discord recusa, o porquê dele aparece.

**Criar canal…** e **Criar categoria…** ficam no menu do servidor, e **Criar canal…** no botão direito de uma categoria. Botão direito num canal → **Editar canal…** para nome, tópico, modo lento, restrição de idade, taxa de bits e limite de pessoas, e a aba Permissões para permitir, herdar ou negar por cargo ou pessoa (**Adicionar pessoa** busca no servidor); um canal dentro de categoria mostra se está sincronizado com ela, e **Sincronizar agora** copia as permissões da categoria. **Excluir canal…** pergunta antes. Com Gerenciar canais, arraste canais e categorias na lista de canais para reordenar ou levar um canal para outra categoria (uma linha mostra onde ele cai), ou use **Mover para a categoria…** no menu dele; indo para uma categoria com outras permissões, uma janela pergunta se sincroniza. O chat de um canal de voz tem **Entrar na voz** (ou Sair) no topo. O "+" no fim da barra de servidores cria um servidor seu ou entra num com convite. Qualquer membro pode renomear um grupo de DM e trocar o ícone. Excluir uma thread pede confirmação e exige a permissão de gerenciar threads. O banner do servidor aparece no topo da lista de canais e nos cartões de convite.

**Explicar permissões…**, no menu de um membro (botão direito, dentro de um servidor) e na aba Permissões de um canal, responde "por que fulano não vê o #canal?": escolha a pessoa e o canal e ele mostra a conta do Discord passo a passo, do @everyone e de cada cargo, do dono e do Administrador, de o canal seguir a categoria ou não, da exceção do @everyone, das dos cargos juntas e da própria pessoa, até as regras implícitas (sem Ver canal, sem Enviar mensagens, canal de voz sem Conectar, castigo). No fim, sim ou não para as permissões que importam naquele tipo de canal e o passo que decidiu cada uma. Só lê o que o app já tem.

**Moderação**: expulsar, banir, castigar, e silenciar ou ensurdecer no servidor pelo menu da pessoa, ou pelo ⋯ do cartão de perfil, só quando o seu cargo permite. Expulsar, banir e castigar pedem confirmação e aceitam um motivo para o registro de auditoria, e quem está de castigo aparece com um reloginho. **Banimentos**, no menu do servidor, lista quem está banido e revoga.

O mouse em cima de um servidor na barra mostra um cartão com o dono, quando ele foi criado, quantos membros e quantos online (quando o app sabe), o dia em que você entrou e o nível de impulso. **Esconder canais silenciados**, no menu do servidor, tira da lista os canais e categorias silenciados, como no app oficial, menos um canal com menção não lida, o aberto e a sua call; fica guardado por servidor neste computador. A lista de membros começa com quantos estão online e quantos membros são.

Se um servidor pede para aceitar as regras, a caixa de mensagem avisa e abre as regras; servidores com boas-vindas têm **Boas-vindas do servidor…** e **Explorar canais…** no menu. Explorar canais escolhe quais canais e categorias aparecem na sua lista, ou **Mostrar todos os canais**; desligado, só o que você escolheu aparece (o canal aberto e a sua call ficam). Botão direito num grupo de DM → **Pessoas do grupo…** adiciona amigos ou, para quem é dono, tira alguém.

**Eventos marcados**: quando o servidor tem eventos por vir, **Eventos** no topo da lista de canais mostra quantos e abre a lista: a capa, a hora no seu fuso e quanto falta, onde é (um canal de voz ou de palco, ou outro lugar), quantos têm interesse e o **Tenho interesse**. Um evento abre com a descrição, a repetição e quem criou, e **Entrar** enquanto está ao vivo. Com Criar eventos ou Gerenciar eventos, **Criar evento…** no menu do servidor (ou na lista) cria um (o lugar, o nome, a descrição, o começo e o fim, a imagem de capa e as repetições simples), e um evento aberto pode ser editado, começado, encerrado, cancelado ou excluído. Um evento ao vivo põe o selo AO VIVO no canal dele, e tudo segue o Discord na hora.

## Calls

Voz de verdade com criptografia de ponta a ponta, nos canais de voz dos servidores e nas calls em DM e grupo. Clicar num canal de voz abre a **tela da call**, com um quadro por pessoa no estilo do tema. O **mixer** tem um volume para cada pessoa, e mais **Tirar ruído** e **Igualar volume** por pessoa, desligados de começo. Os canais de voz mostram há quanto tempo a call está rolando. Também tem seletor de dispositivo, aperte para falar e filtros, e uma **mesa de som** que toca os seus próprios sons na call. A **câmera** dos outros aparece em vídeo no quadro de cada um (clique para foco ou tela cheia), **Assistir transmissão** abre o Go Live de alguém no lugar da grade, o botão da câmera na barra da call manda **a sua câmera**, e **Compartilhar a tela** transmite uma tela ou janela, com o som dela se quiser; precisa do FFmpeg, e só o que está na tela é decodificado. Veja [Chamadas de voz](page:voice#cameras-e-transmissoes).

**Canais de palco** têm um ícone próprio e, ao vivo, o selo vermelho AO VIVO com o tema embaixo do nome. A tela da call se divide em Falando e Plateia, e a barra da call tem Pedir para falar, Baixar a mão, Aceitar ou Recusar o convite e Ir para a plateia; moderadores começam e encerram o palco e convidam gente para falar. A barra da call também tem a **mesa de sons do Discord** (os sons padrão dele e os do servidor, tocados para todo mundo na call) e **reações com emoji** que sobem em cima de quem mandou. O **status** de um canal de voz aparece embaixo do nome e muda pelo menu dele ou pela tela da call. Veja [Chamadas de voz](page:voice).

**Histórico das calls**: botão direito num canal de voz → **Histórico da call** lista quem entrou e saiu, quando e por quanto tempo, por dia e por call, com quem está nela agora em cima. Só tem o que o app viu enquanto estava aberto, e diz isso: quem já estava na call quando o app viu fica marcado (a entrada é aproximada), e também quem saiu com o app desconectado e quem ainda estava lá quando ele fechou (a saída é essa hora). Um arquivo por mês na pasta das configurações, guardado por 90 dias e abaixo de 8 MB no total; Configurações → Privacidade → **Histórico das calls** desliga e apaga.

**Tempo de fala**: numa call, o app conta quanto cada um fala, você também, pelo anel verde de quem fala. Ao sair, um cartão mostra "Call de 47 min" e todo mundo em ordem, com barras, até você fechar, entrar em outra call ou passarem dois minutos; durante a call, o botão das barrinhas na barra da call mostra o mesmo, ao vivo. Fica só na memória e não vai para lugar nenhum (Configurações → Voz → Tempo de fala).

![A tela da call](shot:f-call)

## O mascote

O Terminal, o mascote principal, faz uma abertura enquanto o app conecta (cinco para escolher), cochila onde uma lista está vazia e, como **mascote no canto**, senta em cima da caixa de mensagem: segue o mouse, reage ao que você escreve, dá para pegar e jogar, e faz coisas sozinho quando você deixa ele à toa. Configurações → Mascote troca para o mascote Clássico, escolhe o quanto ele se mexe ou desliga o mascote no canto. Veja [O mascote](page:mascot).

![O mascote no canto, em cima da caixa de mensagem](shot:f-mascote)

## Rede e idiomas

- **Proxy** para HTTP, HTTPS, SOCKS5 e SOCKS5h (Tor em `127.0.0.1:9050`), com campos separados para endereço, porta, login e senha, só para mídia externa ou para tudo menos as calls de voz, que sempre conectam direto. Fica em Configurações → Rede e na tela de entrada, que oferece o proxy quando não chega ao Discord.
- **Inglês e português** em toda a interface, nos avisos de rede, nos dados de demonstração e nas opções dos temas, e a interface inteira em **japonês** e em **russo**, inclusive as descrições e as opções dos temas embutidos. Os horários do Discord, os relativos também ("3日前", "3 дня назад"), seguem o idioma. As traduções ficam num arquivo por idioma (`i18n/ja.kdl`, `i18n/ru.kdl`), então um idioma novo não precisa de código: um `.kdl` na pasta de traduções aparece em Configurações → Idioma com quanto ele traduz, e salvar atualiza o app na hora. Textos com contagem usam as formas de plural de cada idioma. Por padrão, segue o seu sistema. [Traduzindo o larperCord](page:translating) tem os passos e um editor de traduções que roda no navegador.
- **Texto em qualquer idioma**: as letras árabes saem ligadas e o texto da direita para a esquerda vem na ordem certa, nas mensagens e na caixa de mensagem. Uma letra que falta na fonte do tema, em qualquer escrita, vem de uma fonte do sistema que a tenha. Escritas que precisam de composição, como devanágari ou tailandês, mostram as letras uma a uma.

## Deixe do seu jeito

- Os [temas](page:themes) reorganizam a interface inteira e recarregam ao salvar. No Linux, temas com `palette "wal"` acompanham o seu wallpaper pelo pywal, e o fundo transparente do tema `vidro` é desfocado pelo seu compositor (Hyprland, KDE…). No Windows não tem blur, e as cores do pywal só são lidas quando a variável `HOME` existe, sem acompanhar o wallpaper ao vivo.
- Os [plugins](page:plugins) em Lua somam painéis, entradas no botão direito, notas embaixo das mensagens, comandos e atalhos. Anti-golpe, radar de CVE, cartões do GitHub, o que perdi, tradução, lembretes, destaques, links limpos, e links e arquivos vêm com o app.
- **Atalhos do seu jeito**: paleta, busca, configurações, caixa de entrada, salvas, temas, tela cheia, abas, mudo e ensurdecer aceitam outras teclas em Configurações → Atalhos de teclado. Veja [Trocar um atalho](page:shortcuts#trocar-um-atalho).
- **Navegação estilo vim opcional**: veja [Atalhos](page:shortcuts).
- **[O mascote](page:mascot)**: escolha o Terminal ou o Clássico, a abertura e o quanto ele se mexe, ou desligue o mascote no canto.
