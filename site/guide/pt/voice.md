# Chamadas de voz

O larperCord entra em canais de voz de verdade do Discord e em calls de DM e grupo, com criptografia de ponta a ponta. Tudo que é de voz roda numa thread própria, criada só quando você entra numa call. Fora de uma call, o módulo não usa CPU e o app não inicializa o áudio, a não ser que você abra Configurações → Voz, que lê o microfone para o medidor enquanto estiver aberta.

## Usando

Clique num canal de voz para entrar. O painel acima do seu usuário mostra a call, com mudo, ensurdecer e desconectar. Você também pode sair por "Sair da call", clicando com o botão direito no canal de voz. Quem está falando ganha um anel em volta do avatar. Se alguém mover você para outro canal de voz, o larperCord vai junto.

Os canais de voz com call mostram há quanto tempo ela está rolando, como no Discord (`16:42:14`). Configurações → Aparência → **Canais de voz** escolhe o formato ou desliga, e dá para escrever o seu com `{H}`, `{mm}`, `{ss}` e os outros campos. O app só acorda para isso enquanto um tempo está na tela, e só quando o texto muda: uma vez por segundo com segundos, no máximo uma vez por minuto sem.

Numa DM ou grupo, o botão de telefone no cabeçalho começa uma call; os temas de terminal mostram `[ligar]`. O cabeçalho mostra quem está na call e quem ainda está sendo chamado. Uma chamada chegando mostra um cartão com **Atender** e **Recusar** e toca até você responder, com uma notificação do sistema e a barra de tarefas piscando, mesmo com o app na bandeja. No Não perturbe, ou numa conversa silenciada, o cartão vem sem o toque. O toque para quando você atende em outro aparelho ou quem ligou desiste.

Botão direito no microfone ou no fone, ou na setinha que aparece ao passar o mouse, troca o dispositivo e o volume, mesmo no meio da call; numa call, o botão direito na faixa de voz mostra os dois. `Ctrl+Shift+M` muta, `Ctrl+Shift+D` ensurdece e `Ctrl+Shift+F` alterna o **Falso ensurdecido** (aparece surdo ou mutado para os outros enquanto continua ouvindo e falando; também no botão de fantasma na barra da call — botão direito para Falso mudo — e no menu de dispositivos, configurável em Configurações → Voz ou Configurações → Recursos). As três teclas podem ser trocadas em [Configurações → Atalhos de teclado](page:shortcuts#trocar-um-atalho).

## A tela da call

Clicar num canal de voz abre a call no lugar da conversa: um quadro por pessoa, com a foto e o nome dela (num servidor, os que ela escolheu para ele), o anel verde enquanto fala, o microfone e o som quando estão desligados, o que está jogando e o selo **AO VIVO** de quem transmite, com **Assistir transmissão** embaixo. Clique num quadro para o menu da pessoa (num quadro com câmera, o clique põe em foco e o botão direito abre o menu). O seu microfone, som, câmera, compartilhar a tela, mixer e sair ficam numa barra com o tempo da call, no lugar da caixa de mensagem. Passe o mouse no seu quadro para ver o nível do seu microfone com a marca do limiar da detecção de voz; só então esse medidor gasta algo.

![A tela da call num canal de voz de servidor](shot:f-call)

`Esc`, **Voltar à conversa**, trocar de aba ou abrir um canal de texto voltam para a conversa, e clicar no status da call na faixa de voz abre a tela da call de novo. Calls em DM e grupo ganham a mesma grade em cima da conversa. Nos temas de terminal, ela aparece em texto.

Sozinho na call, o seu quadro fica menor, e embaixo dele o mascote cochila ao lado de "Só você por aqui" e do botão **Convidar pessoas**.

![Sozinho numa call](shot:f-call-sozinho)

Os quadros seguem o tema: as cores, os cantos e o estilo de cartão dele (vidro no `vidro`, papel no `papel`, recorte de jornal no `editorial`…), com um toque da cor da foto de cada pessoa, e o texto troca de cor quando ficaria difícil de ler. Quem faz tema escolhe isso com `call-style` e `call-tint` no componente `messages`; veja [A tela da call](page:themes#a-tela-da-call) no guia de temas.

## Câmeras e transmissões

Quando alguém liga a câmera, o quadro dele mostra o vídeo no lugar da foto, do tamanho que cabe sem distorcer, com o nome por cima. Clique para pôr essa câmera em foco no lugar da grade (**Voltar à grade** ou `Esc` volta), e o botão do canto vai para a tela cheia. Quem está **AO VIVO** (Go Live) ganha **Assistir transmissão** no quadro; o selo AO VIVO embaixo do canal de voz e o menu do botão direito fazem o mesmo. A transmissão toma o lugar da grade, com quantos assistem, o volume dela, a tela cheia e **Parar de assistir**. Ela avisa enquanto conecta, quando quem transmite pausa e quando acaba, com o motivo do Discord. Sair da call também acaba com ela.

O vídeo precisa do FFmpeg, o mesmo dos vídeos da conversa (Configurações → Chat → Vídeos); sem ele, o quadro avisa. H.264, VP8 e AV1 são decodificados numa thread para cada vídeo, no tamanho em que ele é desenhado. Só o que está na tela é decodificado: o quadro rolado para fora, outra conversa, a janela minimizada ou a bandeja pausam, e o Discord é avisado para parar de mandar vídeo enquanto nenhum aparece. Com a câmera de ninguém ligada, nada roda.

Configurações → Voz → **Vídeo** tem **Mostrar a câmera dos outros** (desligado, o Discord para de mandar vídeo; ligar durante uma call reconecta a call uma vez), **Decodificar pela placa de vídeo** (VA-API no Linux, D3D11VA ou DXVA2 no Windows, para H.264 e VP8 acima de 720p; abrir a placa carrega o driver dela, que custa memória, então os vídeos menores ficam no processador; no driver VA-API da NVIDIA, no Linux, que carrega o CUDA de vez, só um vídeo mostrado grande, como a transmissão no lugar da grade ou em tela cheia, vai para a placa) e o volume das transmissões. Na demonstração, a duda está com a câmera ligada e o Kaká está transmitindo, com padrões de teste que passam pelo mesmo caminho de uma call de verdade.

### Sua câmera

O botão da câmera na barra da call, ao lado do fone (`[câmera]` nos temas de terminal), liga e desliga a sua câmera. Ela nunca liga sozinha e desliga quando você sai da call. O seu quadro mostra a sua câmera espelhada, como no Discord; os outros veem do jeito certo. Quando não dá para ligar, o botão fica apagado e a dica dele diz por quê (a call ainda está conectando, não tem FFmpeg, o servidor de voz não deu lugar para vídeo nesta call); quando a câmera ou o codificador falha, ele fica vermelho com o motivo.

A captura é V4L2 no Linux (MJPEG, YUYV ou NV12, no modo mais perto do que você escolheu) e Media Foundation no Windows. Ela é codificada no codec que o Discord escolheu para a call: H.264 pela placa de vídeo com os codificadores do próprio larperCord (NVENC na NVIDIA, no Linux e no Windows; VA-API na Intel e na AMD no Linux; Media Foundation no Windows), senão o libopenh264 ou o libx264 no processador pelo FFmpeg, ou VP8 pelo libvpx. Cada quadro ganha a criptografia de ponta a ponta do DAVE antes de virar pacotes. Pacotes perdidos vão de novo quando pedem, um quadro-chave sai quando alguém pede, e a taxa desce quando a rede perde pacotes e volta a subir quando ela limpa. Com a câmera desligada, nada roda: nenhuma thread, nenhum aparelho aberto.

Configurações → Voz → **Sua câmera** tem qual câmera (a lista só é procurada quando você abre a escolha), **480p** ou **720p**, **15** ou **30** quadros por segundo, **Codificar pela placa de vídeo** e **Ver a prévia**, que só abre a câmera quando você clica. Na demonstração, uma câmera com um padrão de teste passa pelo codificador, pelo empacotador, pela montagem e pelo decodificador de verdade, e é isso que o seu quadro mostra.

### Compartilhar a tela

O botão **Compartilhar a tela** na barra da call, ao lado da câmera (`[tela]` nos temas de terminal), abre um painel pequeno. **O que mostrar**: no Linux a escolha do próprio sistema pergunta qual tela ou janela quando você transmite, e pode lembrar para a próxima vez (**Perguntar de novo da próxima vez** esquece); no Windows o painel lista as suas telas e janelas. **Qualidade**: a resolução (**Auto**, 720p, 1080p, 1440p ou **Original**, o tamanho da sua tela ou janela até 4K) e 15, 30 ou 60 qps, em qualquer conta. O Auto é 1080p quando o codificador de H.264 da placa de vídeo abre e 720p quando não; acima de 1080p 30 sem a placa, um aviso diz que o processador pode não dar conta e a voz dos outros falha. **Codificar com**: **Automático** (a placa de vídeo e, se ela não abrir, o processador), só a **Placa de vídeo** ou só o **Processador**. A **Qualidade automática** baixa os 60 qps para 30 e depois a resolução, um degrau por vez, quando o computador não dá conta, fica num degrau só se ele ajudou e volta com folga. **Mostrar o cursor** desenha o cursor do mouse na imagem (no Linux, quando o portal deixa escondê-lo). **Compartilhar o som** manda o som junto com a tela: no Windows uma janela compartilhada manda só o som do programa dela e uma tela inteira tudo menos o larperCord (no Windows mais antigo que o build 20348, todo o som, com a call junto), e uma linha embaixo da opção diz qual; no Linux, **Som de** escolhe **Todo o som** ou um dos programas tocando agora. Configurações → Recursos → **Som de um programa só na transmissão** desliga isso: aí uma janela no Windows manda tudo menos o larperCord, como uma tela inteira, e o Linux manda todo o som. Depois, **Transmitir**. No Windows, uma tela inteira é capturada pela Duplicação do DXGI (sem a borda amarela em nenhum Windows) e uma janela pelo Windows Graphics Capture (sem a borda no Windows 11); com uma placa da NVIDIA, a tela vai da captura ao NVENC sem passar pelo processador, e com Intel ou AMD pelo processador de vídeo do Direct3D 11 até o Media Foundation. A transmissão só é criada depois que você escolhe a tela, então cancelar a escolha não cria nada.

No ar, o painel diz **Você está ao vivo** com quantos assistem, a qualidade que sai e o codificador em uso, **Pausar**/**Voltar** e **Parar de transmitir**, e a sua transmissão toma o lugar da grade para você ver o que está mostrando (**Voltar à grade** volta; o **Sua transmissão** do seu quadro traz de novo). Nunca começa sozinha e para quando você sai da call. Quando o Discord encerra (cheia, sem permissão, limitada) ou o sistema para a captura (o botão de parar dele, a janela que fecha), ela diz por quê. Com **Compartilhar o som** ligado, uma linha embaixo do resumo diz o que está indo (**Som de** o programa, **Todo o som menos o larperCord** ou **Todo o som, com a call junto**); no Linux, quando o programa escolhido para de tocar ou fecha o som, a linha avisa, e o som dele volta quando ele tocar de novo. Quando o som não abre, ou para e não consegue voltar, essa linha diz por quê, com o passo do sistema e o código do erro. Desligada, nada roda: nenhuma thread, nenhum portal, nenhuma captura.

A captura no Linux é o portal ScreenCast (o cursor desenhado na imagem quando o portal deixa) com o PipeWire, carregado em tempo de execução, em memória comum; ainda não há o caminho do DMA-BUF, e numa sessão X11 pura sem o portal não dá para capturar. No Windows é a Duplicação da Área de Trabalho do DXGI para telas (com o GDI de reserva) e o Windows Graphics Capture para janelas (com o PrintWindow de reserva), com o cursor desenhado na imagem; a captura volta depois de um jogo em tela cheia, da tela de bloqueio ou do driver reiniciar, e uma janela compartilhada que fecha é seguida até a nova do mesmo programa. Cada quadro vai para o codificador como veio quando a placa de vídeo codifica no mesmo tamanho, é reduzido na placa da NVIDIA quando a qualidade é menor, ou vai para o tamanho da qualidade em I420 para o processador; é codificado como a sua câmera, ajustado para tela (um quadro-chave a cada 3 segundos, o texto mais nítido); tela parada manda o último quadro de novo a cada segundo. Um vigia abre o codificador de novo (e, se repetir, tira a captura da placa) quando os quadros continuam chegando mas nenhum é codificado por 2 segundos. **Compartilhar o som** no Linux é o monitor da sua saída padrão, que inclui a call (deixe desligado se a call vai voltar para quem assiste), ou, com um programa escolhido, uma captura que o gerenciador da sessão não liga em nada: o larperCord liga nela cada porta de saída dos streams desse programa (achados pelo `application.name` ou pelo executável), conforme aparecem, então o programa continua tocando nas suas caixas e nenhum outro som entra. Se essa captura não abre, o painel diz por quê, e todo o som nunca vai no lugar dela. No Windows é o loopback do WASAPI, numa thread só dele que espera os eventos de áudio do Windows. Do build 20348 em diante é o loopback de processos: uma janela compartilhada manda a árvore de processos do programa dela (num app da loja, o processo de dentro da moldura do ApplicationFrameHost), e uma tela inteira, ou uma janela cuja captura do programa falha, manda tudo menos a árvore do próprio larperCord. Nos mais antigos, ou quando isso falha em qualquer passo, vai a saída padrão inteira, com a call junto. Quando a saída padrão muda no meio da transmissão (um fone Bluetooth conecta, você escolhe outro dispositivo), a captura do som abre de novo na nova, no máximo a cada 2 segundos, e desiste depois de 3 falhas seguidas.

Na demonstração, **Transmitir** compartilha uma tela de teste e um tom baixinho pelo codificador, pelo empacotador, pela montagem e pelo decodificador de verdade, e é isso que a tela da sua transmissão mostra.

## Volume por pessoa

O **mixer** dá a cada pessoa o próprio volume, e mais dois botões desligados de começo que só mexem naquela pessoa:

- **Tirar ruído** usa no som dela o mesmo supressor de ruído do seu microfone (RNNoise). Gasta um pouco de CPU enquanto ela fala, por isso é por pessoa, e só existe enquanto o botão está ligado.
- **Igualar volume** sobe quem fala baixo e desce quem fala alto, para perto do volume dos outros, sem subir o chiado das pausas. Fica entre um quarto e quatro vezes o volume original.

As escolhas ficam guardadas e valem em toda call.

![O mixer da call, com Tirar ruído e Igualar volume para cada pessoa](shot:f-voz)

Botão direito em alguém da sua call, onde a pessoa aparecer (o canal de voz, a lista de membros, uma mensagem, uma call de DM), mostra **Volume do usuário**, de 0 a 200% (100% é o normal), e **Silenciar para mim**. É a mesma configuração do mixer, então os dois andam juntos. Silenciar guarda o volume, então tirar o silêncio volta ao mesmo nível.

## A faixa de voz

A faixa de voz mostra o ping, a qualidade da conexão por cor e quando você está transmitindo, e avisa se o microfone não abrir ou se o servidor te mutou ou ensurdeceu. Mudo e surdo dos outros aparecem na lista da call.

Os canais em que você não tem permissão para conectar aparecem com cadeado, e o app nem tenta.

## Configurações → Voz

- **Microfone e saída**: lembrados pelo nome, voltam ao padrão se sumirem, e dá para trocar no meio de uma call.
- **Volumes, nível do microfone ao vivo** e **Testar microfone**, que toca de volta o que você fala, com os filtros. Use fones.
- **Detecção de voz**: limiar ajustável sobre o medidor, ou **Sensibilidade automática**, que aprende o ruído de fundo.
- **Aperte para falar**: uma tecla ou um botão do mouse. O envio segue por um instante depois de soltar, para não cortar a última palavra. No Linux, só funciona com a janela em foco. No Windows, funciona também com outra janela em foco, como um jogo, e o outro programa continua recebendo a tecla: o app lê sem gancho de teclado. Vale para a maioria das teclas (letras, `F13` a `F24`, os botões laterais do mouse…), e a página avisa quando a escolhida só funciona com a janela em foco.
- **Filtros**: um passa-altas que tira o ronco abaixo de 90 Hz e uma porta de ruído. Cada um pode ser desligado.
- **Supressão de ruído**: Desligada ou RNNoise, ligada por padrão e trocável em plena call. Roda no seu computador, atrasa o microfone em 20 ms e custa de 2% a 3,5% de um núcleo num Core i5 de 2011 com o microfone aberto, e menos em processadores mais novos. Desligada, no mudo ou com a tecla do aperte para falar solta, não custa nada.
- **Cancelamento de eco**: ligado por padrão e trocável em plena call. Na call ele tira do seu microfone o que a call toca na sua caixa de som, para quem usa caixa de som não devolver a call. Leva um ou dois segundos dos outros falando para aprender a sala, acrescenta 10 ms ao microfone e custa cerca de 2% de um núcleo num Core i5 de 2011 durante a call. Desligado ou fora de call não custa nada; com fone não faz diferença. Configurações → Recursos tem o mesmo interruptor.
- **Tempo de fala**: conta quanto cada um fala na call, você também, pelo anel verde de quem fala, e mostra com barras quando você sai e pelo botão das barrinhas na barra da call durante ela. Só na memória; desliga aqui.
- **Sons**: uma linha por evento (você entra ou sai, alguém entra ou sai da sua call, mudo, desmudo, ensurdecer, desensurdecer e o toque). Cada um pode ser Desligado, Suave, Clássico, Marimba, Cristal, Retrô, 8 bits ou um arquivo seu em WAV ou Ogg Opus (até 2 MB e 5 s, 15 s para o toque), com prévia e volume. Todos são feitos pelo próprio app (sintetizados, nenhum arquivo de áudio de lugar nenhum). **Sons da call** continua ligando ou desligando todos os curtos. Configurações → Notificações troca todos os sons para um pacote num clique (Suave, o padrão, Clássico ou 8 bits) e exporta ou importa o conjunto inteiro num .zip.

![A página de configurações de voz](shot:f-vozcfg)

## Mesa de som

O botão de quatro quadradinhos na faixa de voz (`[sons]` no tema de terminal) abre a **mesa de som**: uma grade com os seus próprios sons. Clique num e, numa call, ele vai para dentro do seu microfone, misturado depois da supressão de ruído e dos filtros, para eles não comerem o som. Tocar um som conta como transmitir: sai mesmo com a detecção de voz parada ou a tecla do aperte para falar solta, e o seu anel acende enquanto toca. Mudo, surdo ou mutado pelo servidor, nada sai e a grade avisa. Fora de uma call, só você ouve.

- **Adicionar som…** (ou arrastar um arquivo de áudio direto para o painel; solto em qualquer outro lugar, vai para onde iria sem o painel) aceita WAV, MP3 ou Ogg Opus de até 10 MB e 60 s (até 120 sons). O arquivo é copiado para a pasta `mesa` na pasta de configurações (`~/.config/larpercord/mesa/` no Linux, `%APPDATA%\larpercord\mesa\` no Windows) e a lista vai para o `settings.kdl`, então vale para todas as contas.
- Clique com o botão direito em qualquer cartão da grade para ouvir só pra você, ligar ou desligar o **Loop**, fixar nos favoritos, remover ou abrir **Editar som…** (nome, volume de 0 a 200%, atalho com Ctrl, Alt ou tecla F, menos os de editar texto, como Ctrl+C ou Ctrl+V, e Ctrl+Alt com letra, que é o AltGr em muitos teclados, loop, cor, emoji, categoria e **recorte** de início e fim). Também dá para buscar nos seus sons, filtrar por **Favoritos** ou categorias, arrastar cartões para reordenar e clicar no quadradinho de parar no cartão que está tocando para parar só ele.
- O botão de velocidade ao lado do alto-falante ("1x") abre **Pitch / Velocidade** (50%–200%), que muda também os sons que já estão tocando. Um som com **Loop** toca de novo até você parar: o símbolo de repetir acende no cartão e no botão da faixa de voz, e o atalho dele para o loop; pedir de novo recomeça em vez de empilhar outra cópia. **Ouvir também** toca o som nos seus fones também durante a call. **Um por cima do outro** deixa um som novo tocar junto com o que já está tocando (até 8); desligado, ele corta o anterior. **Parar tudo** para tudo; ele também está na aba **Buscar sons**, o botão direito no botão da faixa de voz faz o mesmo, e Configurações → Atalhos de teclado tem **Parar os sons da mesa de som** (sem atalho de fábrica).
- O botão do alto-falante ao lado das abas do painel abre dois volumes, também em Configurações → Voz → Mesa de som: **Na call** é o dos sons que vão para o seu microfone (o que os outros ouvem) e **Para você** é o que você ouve (o **Ouvir também**, os sons fora de uma call e as prévias de Buscar sons). Cada som continua com o volume dele por cima desses.
- Cada som da grade mostra a duração na velocidade de agora (nos sons postos antes da 0.8.0, depois de tocar uma vez) e o atalho; tocando, quanto já tocou. Em Configurações → Voz, o botão de tocar de um som que está tocando vira parar.
- Para um atalho que funciona com outra janela em foco, ligue o `larpercord ctl sound-play <nome>` no seu sistema (veja o [`larpercord ctl`](https://github.com/RshaCuDeVidro/larperCord/blob/main/docs/ctl.pt-BR.md)).
- Os arquivos são decodificados antes de tocar, só o trecho do recorte, numa thread só para isso: nem a thread que toca para você nem a da call decodificam, só somam as amostras. Sem nada tocando, a mesa não custa nada.
- Configurações → Recursos → Mesa de som esconde o botão e desliga os atalhos.
- **Buscar sons**, a segunda aba do painel, mostra o MyInstants (os do momento numa região que você escolhe; Brasil de começo com o app em português, senão Estados Unidos) ou o SoundButtonsWorld, por categoria ou busca, com **Carregar mais**. Clique na bolinha colorida de um som para ouvir uma prévia que só você escuta (nunca na call); ela gira enquanto carrega e, se não der para tocar, fica vermelha com o motivo na dica (clique de novo para tentar outra vez); numa call, o botão de microfone toca o som direto na call sem precisar salvar; o **+** baixa o som para a pasta `mesa` com o nome do site (mostrando ✓ se já estiver na sua mesa, pelo endereço do som no site), dentro dos mesmos 10 MB e 60 s. Um som mandado para a call que chega depois de você sair dela não toca. Nada vai para esses sites antes de você abrir a aba, e fechar cancela o que está carregando.

## Canais de palco

Um canal de palco tem um ícone próprio na lista de canais e, enquanto está ao vivo, o selo vermelho **AO VIVO** com o tema do palco embaixo do nome. Entrar é como em qualquer canal de voz, mas você começa na plateia: a tela da call se divide em **Falando**, com os quadros de sempre, e **Plateia**, com fotos menores, um ✋ nas mãos levantadas e um 🎙️ em quem foi convidado para falar.

- A barra da call mostra o que dá para fazer onde você está: **Pedir para falar** (precisa da permissão Pedir para falar do servidor) e **Baixar a mão** na plateia, **Aceitar convite para falar** ou **Recusar** quando um moderador te convida, e **Ir para a plateia** enquanto você fala. Com Silenciar membros, dá para **Falar** direto.
- Moderadores (Gerenciar canais, Silenciar membros e Mover membros no palco) têm **Começar palco…** na barra da call e no menu do canal: um tema de até 120 caracteres e, com Mencionar todos, um aviso para o @everyone. Ao vivo, o mesmo lugar muda o tema ou encerra o palco.
- No menu de uma pessoa, quem tem Silenciar membros vê **Convidar para falar** (para quem está na plateia) ou **Mandar para a plateia** (para quem fala).
- Nada muda na conexão de voz em si: na plateia, o app não transmite, como quando o servidor te muta.

## A mesa de sons do Discord

À parte da sua mesa de som, o botão da forma de onda na barra da call (`[sons]` no tema de terminal) abre a **mesa de sons do Discord**: os sons padrão do Discord, os do servidor e, com Nitro, os dos seus outros servidores. Sem Nitro esses aparecem com um cadeado e, se você tentar, a resposta do próprio Discord diz por quê. Tem uma busca no topo.

- Um clique pede ao Discord para tocar o som. O Discord avisa todo mundo na call, você também, e o app de cada um toca.
- Aqui, o som é baixado uma vez do CDN do Discord e fica no cache (`~/.cache/larpercord/soundboard/` no Linux), e toca na saída da call, somado com a call. Nunca vai para o seu microfone.
- Ensurdecido, nada toca, e o que estava tocando para. **Configurações → Voz → Sons do Discord** desliga os sons ou acerta o volume (0 a 100%), por cima do volume de cada som.
- O Discord não deixa tocar com você mutado ou ensurdecido pelo servidor, ensurdecido ou na plateia de um palco; o seletor avisa antes do clique.

## Reações na call

O botão do rostinho na barra da call abre uma fileira de emojis rápidos. A reação de qualquer um na call sobe em cima do quadro dessa pessoa na tela da call e ao lado do nome dela embaixo do canal de voz, por uns 2,4 segundos. Só redesenha enquanto uma reação está viva, e com **Reduzir movimento** as reações não aparecem. O Discord aceita com as mesmas regras da mesa de sons.

## Status do canal de voz

A frase que o Discord mostra embaixo do nome de um canal de voz (o que está rolando ali) aparece na lista de canais, atualizada na hora enquanto você está conectado. Com a permissão Definir status do canal de voz, **Definir status do canal…** no menu do canal ou o lápis na tela da call muda (até 500 caracteres) ou tira. Fora da call, o Discord pede também Gerenciar canais.

## Como funciona

| Camada | O que usa |
|---|---|
| Sinalização | Gateway de voz v8 por WebSocket, com heartbeat (`seq_ack`) e RESUME quando a conexão cai |
| Conexão | IP discovery (pacote de 74 bytes) e Select Protocol por UDP |
| Criptografia de transporte | RTP com `aead_xchacha20_poly1305_rtpsize` |
| Criptografia de ponta a ponta | DAVE sobre MLS, pela libdave e pelo MLSpp |
| Codec | Opus a 48 kHz estéreo, 20 ms por pacote. Pacotes perdidos viram o packet-loss concealment do Opus |
| Vídeo | O IDENTIFY diz `video` e pede uma camada da câmera (RID `100`), cujo SSRC e o do RTX vêm no READY; o op 12 anuncia o nosso áudio e, com a câmera ligada, essa camada (tamanho, quadros por segundo, taxa), retirada quando ela desliga. O FFmpeg carrega numa thread à parte quando a primeira câmera aparece na tela ou a nossa liga, e o op 14 (Session Update) oferece os codecs que ele decodifica e codifica (o Select Protocol oferece, se ele já estava carregado); os números de payload seguem a numeração de todo cliente (H.264 101/102, VP8 105/106, AV1 107/108 com o RTX; o 103/104 do H.265 fica reservado e nunca é oferecido); o codec que mandamos é o `video_codec` do op 4 ou do op 14. O op 15 nomeia cada SSRC de vídeo conhecido, 100 para os que estão na tela e 0 para a câmera que ninguém olha, com `any` 100 para o resto (nunca `"any":0`, que cortaria o som também), e um op 15 pedindo nada do nosso pausa o envio. Receber: os SSRCs de vídeo (e o RTX) de cada pessoa vêm do op 12 dela; um pacote com um número de payload que ninguém anunciou num desses SSRCs usa o codec da sessão do op 4/op 14; os pacotes viram quadros de novo (H.264 em NAL único, STAP-A, FU-A; VP8; a agregação e os OBUs do AV1) com uma espera curta para os fora de ordem; uma perda joga o quadro fora e manda um PLI (RTCP) pedindo um quadro-chave; o DAVE sai de cada quadro inteiro, e o libavcodec decodifica. Mandar: o SPS do H.264 é arrumado para o WebRTC não reescrever, o DAVE vai em cada quadro com o codec dele, o quadro vira pacotes (NAL único, STAP-A, FU-A; o descritor do VP8 com o PictureID de 15 bits) com as extensões 5 (sequência de transporte), 7 (tipo de conteúdo, tela) só no Go Live e 11/12 (RID), sem o atraso de exibição, num ritmo de 2,5 vezes a taxa; o NACK manda de novo do histórico pelo RTX, PLI e FIR pedem um quadro-chave, o REMB, os relatórios de recepção e o transport-cc mexem na taxa, e um relatório de quem manda sai a cada segundo; o op 12 sai de novo quando alguém entra (op 11), depois de uma troca de chave do DAVE e quando o tamanho muda |
| Go Live | Assistir (op 20 do gateway) com a chave da transmissão; o STREAM_CREATE e o STREAM_SERVER_UPDATE abrem uma segunda conexão de voz no servidor da transmissão (o `rtc_server_id` como `server_id`, a mesma sessão) com o grupo do DAVE dela. Ela só oferece decodificar, H.264 primeiro e VP8, e o op 15 dela sempre pede os SSRCs de vídeo de quem transmite pelo número, com 100; o op 14 ali muda o codec da sessão. O op 19 para |
| Go Live (a sua) | Criar transmissão (op 18 do gateway: `type` guild ou call, `guild_id`, `channel_id`, `preferred_region` null) quando a captura já tem a tela; o STREAM_CREATE e o STREAM_SERVER_UPDATE da nossa chave (`guild:{g}:{c}:{eu}` ou `call:{c}:{eu}`) abrem uma conexão de voz no servidor da transmissão que manda: o IDENTIFY oferece uma camada `screen` (o READY devolve como `video`), o Select Protocol oferece só H.264 (codifica e decodifica), o op 12 anuncia ela com o primeiro quadro (de novo quando alguém chega para assistir, depois de uma troca de chave, quando o tamanho muda e quando volta da pausa), os quadros-chave vêm a cada 3 s com o SPS e o PPS em cada um (os últimos entram quando um codificador deixa de fora), e os quadros seguem o caminho de envio da câmera (o DAVE com o grupo da transmissão, o empacotamento, o ritmo, o NACK/RTX, PLI/FIR). O som compartilhado é Opus a 128 kbps no SSRC de áudio da transmissão, anunciado com o op 5 `speaking` 2 (SOUNDSHARE) e com a extensão 9 do cabeçalho RTP com o bit do SOUNDSHARE. O op 22 com `paused` false vai logo depois do op 18 (quem assiste uma transmissão pausada fica sem imagem) e de novo quando o STREAM_CREATE ou o STREAM_UPDATE diz pausada sem você ter pausado; o op 22 pausa e volta, o op 19 encerra; o `self_stream` quem liga é o Discord, e o STREAM_UPDATE e o STREAM_DELETE trazem quem assiste, se está pausada e o motivo |
| Áudio | O SDL3 mistura. Cada pessoa é um `SDL_AudioStream` no mesmo dispositivo de saída, e o volume dela é o ganho do stream. O microfone é um stream lido a cada 20 ms |
| O seu microfone | A cada 20 ms: volume de entrada, o passa-altas de 90 Hz, o cancelamento de eco, a supressão de ruído, o nível que o medidor mostra e a porta de ruído, nessa ordem. O cancelamento de eco é o do SpeexDSP (`mdf.c`, um filtro de 200 ms em blocos de 10 ms, mais o supressor de eco residual dele com a supressão de ruído em 0 dB); a referência é a mistura do dispositivo de saída, copiada pelo callback pós-mistura do SDL para um anel sem trava e lida um quadro por quadro do microfone, com uma folga de 5 ms mantida estável (atraso demais por um segundo inteiro encurta; a saída parada espera dois quadros de novo) |
| Por pessoa, quando ligado | **Tirar ruído** passa o som dela pelo RNNoise de 20 em 20 ms; desligar volta ao som cru em alguns quadros, sem emenda. **Igualar volume** mede só a fala (silêncio e chiado não contam), desce rápido e sobe devagar, vai de rampa dentro de cada quadro e tem um limitador no pico |

Alguns detalhes que deram trabalho para acertar:

- O opcode de "falando" (op 5) sai uma vez quando a sessão abre, e de novo ao retomar. Ele não liga e desliga a cada frase, porque assim o servidor descartava o começo de cada uma.
- O relógio do RTP continua andando com o tempo real enquanto você está calado, para quem recebe não descartar os seus pacotes depois de uma pausa.
- A folga contra o jitter só entra no começo de cada fala e dentro das pausas de quem fala. Aplicá-la sempre que a fila esvaziava causava buracos audíveis.
- O relógio RTP separa a pausa de quem fala de um pacote atrasado: o número de sequência só anda com pacote, o relógio anda sempre. A porta de ruído fechando não é rede ruim.
- Quando uma fila vai secar, a ocultação do Opus preenche e vai a zero, então uma parada nunca corta no meio da onda. Áudio que não continua de onde parou começa do último valor tocado.
- `zig build voz-rede` passa Opus de verdade por redes ruins simuladas e compara a lógica de reprodução, contando buracos e estalos. `LARPER_VOZ_FALA` escolhe um arquivo de fala e `LARPER_VOZ_WAV` grava a saída para ouvir.
- Quem já está numa call pode chegar antes de o DAVE existir, então essas pessoas são guardadas e adicionadas quando ele começa.

## Limites hoje

- No Linux, o aperte para falar só funciona com a janela em foco, porque o SDL não tem atalho global portável. No Windows, funciona de qualquer janela.
- A supressão de ruído cuida de ruído constante. Teclado e pancadas podem passar, e outras vozes continuam.
- O cancelamento de eco foi testado com sinais sintéticos (um caminho de eco e uma voz), ainda não numa sala de verdade. Ele não dá conta de caixas Bluetooth com atraso maior que 200 ms, e quando você e os outros falam ao mesmo tempo ele pode abaixar a sua voz por um instante.
- Compartilhar a tela no Linux precisa do portal ScreenCast e do PipeWire (ainda sem o caminho do DMA-BUF, e sem captura num X11 puro sem o portal), e o som compartilhado inclui a call. No Linux, uma tela maior que a qualidade é reduzida na placa da NVIDIA (ou no processador, com Intel e AMD) depois que o PipeWire entrega ela em memória comum.
- O vídeo foi testado com transmissões sintéticas (padrões de teste, e os caminhos da sua câmera e da sua tela voltando na demonstração), ainda não com o Discord de verdade, uma câmera de verdade, um portal de verdade nem uma captura do Windows de verdade.
- Sem teste automático para uma call de verdade. O QA cobre a interface e as configurações, com um dispositivo de áudio falso.

## Depuração

No Linux, abra por um terminal (encerre antes se ele estiver na bandeja) com:

```bash
LARPER_VOICE_DEBUG=1 larpercord
```

No Windows, ou sem terminal, ligue Configurações → Avançado → **Salvar registro de depuração** antes de entrar na call, e depois use **Abrir a pasta do registro**. O arquivo é `%LOCALAPPDATA%\larpercord\debug.log` no Windows e `~/.cache/larpercord/debug.log` no Linux.

Dos dois jeitos você recebe opcodes, códigos de fechamento e eventos do DAVE, além do nível do microfone e dos quadros enviados. Compartilhando a tela com som, ele também diz qual captura abriu (ou qual passo recusou, com o código do erro) e, a cada 5 segundos, acompanha o som compartilhado do sistema até o pacote: quanto chegou, quanto se perdeu e quantos pacotes saíram ou por que não saíram. Nunca tem o token nem chaves.

Para testar só a conexão, o `--voice-test` entra num canal por 25 segundos, **sempre mudo**:

```bash
LARPER_TOKEN=... larpercord --voice-test GUILD_ID CHANNEL_ID
```

No Windows ele só pega o token do `LARPER_TOKEN`, e o texto dele precisa ir para um arquivo, porque não há console:

```powershell
$env:LARPER_TOKEN = [Net.NetworkCredential]::new('', (Read-Host 'Token' -AsSecureString)).Password
Start-Process "$env:LOCALAPPDATA\Programs\larperCord\larpercord.exe" -ArgumentList '--voice-test','GUILD_ID','CHANNEL_ID' -NoNewWindow -Wait -RedirectStandardError voz.txt; Get-Content voz.txt
Remove-Item Env:LARPER_TOKEN
```

O protocolo segue a documentação de voz do Discord e a [documentação do protocolo DAVE](https://daveprotocol.com).
