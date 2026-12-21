# Privacidade e segurança

> [!WARNING]
> **Clientes de terceiros violam os Termos de Uso do Discord, e a sua conta pode ser banida.** Nada nesta página muda isso. As seções abaixo descrevem como o app trata os seus dados, não se o Discord vai aceitar.

## Seu token

- Ele nunca fica no código, em logs nem em mensagens de erro.
- É apagado da memória quando o app fecha.
- É guardado no lugar seguro do sistema quando possível: o chaveiro no Linux (pelo `secret-tool`) e o Gerenciador de Credenciais no Windows. Sem ele, vai para um arquivo que só você lê: `chmod 600` no Linux, dentro do seu perfil de usuário (`%APPDATA%\larpercord\tokens`) no Windows. No Linux, um arquivo de token que outros usuários conseguem ler é ignorado.
- Com "Lembrar" ligado, ele só é salvo depois que o Discord o aceita.
- Quando o Discord manda um token novo para a conta (o `auth_token` do READY), a conexão passa para ele, o antigo é apagado da memória e o novo fica guardado onde o antigo estava.
- O `LARPER_TOKEN` é lido uma vez quando o app abre e tirado do ambiente na hora (com os bytes apagados também), então os programas que o app abre (comandos dos plugins, o chaveiro, o navegador, as notificações, a janela de entrada) não herdam o token. Só o próprio app, reaberto depois de uma atualização, recebe de volta.
- `LARPER_VOICE_DEBUG`, `LARPER_DEBUG_MEDIA` e o registro de depuração (Configurações → Avançado) nunca têm tokens nem chaves, e o registro ainda esconde qualquer coisa com cara de token.

Ele só é enviado ao Discord.

## Confirmações de leitura

Como o cliente oficial, o app avisa o Discord do que você leu, no máximo uma vez por canal a cada 3 segundos. Sozinho, nada é enviado com a janela sem foco. Marcar como lido ou não lido à mão sempre vai, e o seu status não muda nada disso.

## O que fica no seu computador

| O quê | Onde | Controle |
|---|---|---|
| Cache de mensagens | `messages/` na pasta de cache: `~/.cache/larpercord/` no Linux (pastas 700, arquivos 600), `%LOCALAPPDATA%\larpercord\` no Windows | 200 mensagens por canal, teto de 50 MB. Dá para desligar e apagar em Configurações → Privacidade |
| Índice da busca | `busca.lci` ao lado do cache de mensagens de cada conta | As mensagens que a busca acha neste computador, até 100.000. Segue a opção do cache de mensagens e vai embora com Apagar cache; Configurações → Privacidade mostra o tamanho |
| Texto lido nas imagens | Dentro do `busca.lci`, junto da mensagem de onde a imagem veio | Só com Configurações → Privacidade → "Achar texto dentro das imagens" ligado (desligado de começo) e o Tesseract instalado. Lido no seu computador, nunca mandado para lugar nenhum, e apagado com Apagar cache |
| Sons da mesa de som | `mesa/` na pasta de configurações, listados no `settings.kdl` | Cópias dos arquivos que você pôs; tirar um som apaga a cópia dele |
| Rascunhos | `drafts.kdl` na pasta de configurações: `~/.config/larpercord/` no Linux (`chmod 600`), `%APPDATA%\larpercord\` no Windows | Enviar uma mensagem apaga o rascunho dela |
| Mensagens salvas e anotações | `saved-<conta>.json` | Até 500. Nada vai para o Discord |
| Histórico de nomes | `historico/<conta>/perfis.lph` na pasta de configurações (arquivos 600) | Nomes, nomes de usuário, apelidos e os IDs das fotos que o app já recebeu, a primeira vez que viu cada pessoa e depois só as mudanças. O Apagar cache não leva; Configurações → Privacidade desliga e apaga |
| Histórico das calls | `historico/<conta>/calls-AAAA-MM.lch` na pasta de configurações (arquivos 600) | Quem entrou e saiu dos canais de voz com o app aberto. 90 dias e 8 MB no máximo; Configurações → Privacidade desliga e apaga |
| Visto por último | `historico/<conta>/visto.lpv` na pasta de configurações (arquivos 600) | Quando o app viu cada amigo e cada pessoa de DM online pela última vez, um registro pequeno por pessoa. Quem deixa de ser amigo e o de mais de 90 dias saem; Configurações → Privacidade desliga e apaga |
| Palavras de alerta, filtros, pessoas ignoradas | `settings.kdl` | Ninguém é avisado |
| Registro de mensagens | Local, na tela | Desligado por padrão |
| Volume, Silenciar para mim, Tirar ruído e Igualar volume de cada pessoa na call | `settings.kdl`, pelo ID da pessoa | Nada vai para o Discord |
| As reações do mascote ao que você escreve | Calculadas no seu computador enquanto você digita; só os dias da plantinha ficam salvos, no `settings.kdl` | Nada vai pela rede |

No Windows, essas pastas ficam dentro do seu perfil de usuário, que os outros usuários não abrem. A lista completa está em [Configurações e arquivos](page:settings).

## O que passa pela rede

A única requisição que não vai para o Discord nem para os CDNs dele é a verificação de atualização: ao abrir o app (com "Verificar ao abrir" ligado) ou quando você aperta o botão, ele pergunta ao `github.com` qual é a última versão (o endereço da última versão do projeto, não a API do GitHub), sem nenhum dado da conta. Os downloads vêm do GitHub e são conferidos com uma lista assinada. O cartão "O que há de novo" que aparece depois de uma atualização (e por Configurações → Novidades) também baixa os clipes curtos das páginas dele do site do projeto, `rshacudevidro.github.io`, só com ele aberto e sem nenhum dado da conta; eles ficam na pasta de cache, e **Apagar cache** leva.

A aba **Buscar sons** da mesa de som fala com `www.myinstants.com` ou `soundbuttonsworld.com`, só enquanto está aberta, pelo proxy das configurações, sem cookies e sem dado nenhum da conta.

No Windows há mais uma, só quando você clica: Configurações → Chat → **Baixar FFmpeg** baixa cerca de 80 MB de `github.com/BtbN/FFmpeg-Builds`, um projeto de terceiros, e confere com um SHA-256 gravado no app. No Linux, o FFmpeg vem dos pacotes do sistema e o app não baixa nada.

- **Discord**: gateway, REST e mídia. Os históricos de nomes e de calls só guardam o que já chega; **Mensagens em todos os servidores** é o único recurso que pede mais à busca do Discord, um servidor de cada vez e só com a janela aberta.
- **Mídia externa, só quando você pede**: os GIFs animados do Tenor e do Giphy ficam desligados por padrão porque esses sites veem o seu IP. Desligado, você recebe uma prévia parada pelo proxy do Discord.
- Os links abrem no seu navegador. Um link cujo texto mostra outro endereço (um link mascarado) e os links dos cartões de bots e de sites perguntam antes, mostrando o domínio de verdade, a não ser que o domínio seja do Discord ou um em que você escolheu confiar; a lista fica em Configurações → Privacidade → Links.
- **A página de entrada do Discord e o hCaptcha, só quando você pede**: **Entrar com e-mail e senha**, e o captcha que o Discord às vezes pede, abrem uma janelinha só deles, que fala só com `discord.com` e `hcaptcha.com` (veja [Sua conta](page:account)). A página do captcha nunca tem o seu token, e a janelinha da entrada com e-mail só passa o token para o app.

Os downloads de mídia só vão para hosts permitidos, os redirecionamentos são conferidos, as imagens são limitadas a 8192 pixels por lado, e os downloads param em 32 MB para imagens e 64 MB para vídeo.

O app não tem telemetria nem análise de uso.

## Proxy

Configurações → Rede tem tipo (HTTP, HTTPS, SOCKS5 ou SOCKS5h), endereço, porta, login e senha. Login e senha aceitam qualquer caractere, e colar uma URL inteira como `socks5://usuario:senha@host:1080` no endereço preenche todos os campos. Para o Tor, use SOCKS5h em `127.0.0.1`, porta `9050`.

Por padrão, o proxy vale para a mídia de fora do Discord. **Usar o proxy em tudo** também passa a API, as imagens, os vídeos e o gateway por ele (o gateway a partir da próxima conexão).

A tela de entrada tem o mesmo formulário em **Conectar por um proxy**. Salvar ali também liga **Usar o proxy em tudo**, para a própria entrada passar pelo proxy. Se a entrada não chega ao Discord (o endereço não é encontrado, a conexão é recusada, demora demais ou falha no TLS, ou o proxy não responde), o cartão da entrada mostra "Não consegui chegar ao Discord — tentar um proxy?" com o motivo e um botão que abre o formulário.

As calls de voz nunca passam pelo proxy, nem com **Usar o proxy em tudo** ligado. Elas conectam direto nos servidores de voz do Discord, que veem o seu IP. Se o seu IP precisa ficar escondido, não entre em calls.

## Plugins

Os plugins rodam com a sua conta, então só use arquivos que você leu e entende. O sandbox limita o que eles podem fazer:

- Um plugin nunca vê o seu token nem o seu e-mail.
- Sem acesso a arquivos, programas nem sockets. `io`, `os.execute`, `os.remove`, `os.getenv`, `require`, `package`, `debug`, `coroutine`, `load`, `loadfile`, `dofile`, `collectgarbage` e `string.dump` não existem.
- Cerca de 5 milhões de instruções por chamada e 8 MB de memória por plugin, numa thread só deles.
- O `larper.send` só funciona direto de um gesto naquele plugin (comando, atalho, botão ou entrada de menu dele), porque respostas automáticas transformariam a sua conta num self-bot.
- A única rede é o `larper.http`: só HTTPS, para hosts que o plugin declara e você aprova um a um em Configurações → Plugins, sem cookies, token nem cabeçalhos do Discord. Nada sai antes de você aprovar. Um plugin com a capacidade `links` também pode abrir um endereço no navegador, quando você clica em algo dele, e o cartão dele diz isso.
- Os dados de um plugin ficam em `plugin-data/`, na pasta de configurações (`~/.config/larpercord/` no Linux, `%APPDATA%\larpercord\` no Windows), separados por plugin e por conta, e só você lê. Os plugins que vêm com o app não guardam o texto de mensagens depois que elas são apagadas.

Os detalhes estão em [Plugins em Lua](page:plugins).

## Modo streamer

Esconde o seu e-mail e o seu nome de usuário nas configurações. Não esconde mais nada na tela.

## Relatando um problema

Abra uma issue no [GitHub](https://github.com/RshaCuDeVidro/larperCord/issues). Se o problema envolve vazamento de token ou qualquer coisa sensível, não inclua tokens reais no relato.

## Se o Discord bloquear a sua conta

O Discord desativa contas ou força a troca de senha quando acha que a conta é um bot de spam ou foi invadida. Isso pode acontecer em qualquer cliente, mas clientes de terceiros costumam disparar mais. Já aconteceu com quem desenvolve este projeto, depois de um dia de testes. **Use uma conta secundária.**

Estes são os gatilhos que as pessoas costumam relatar, então faça isso pelo cliente oficial:

- entrar ou sair de servidores, o mais comum
- desconectar e reconectar com frequência, o que inclui reiniciar o app várias vezes
- abrir DMs com pessoas novas
- mexer na lista de amigos
- editar o perfil enquanto estiver conectado aqui

Se acontecer, redefina a senha pelo discord.com. Se a conta continuar bloqueada, [faça uma apelação aqui](https://support.discord.com/hc/en-us/requests/new?ticket_form_id=360000029731). O Discord não publica essas regras, então a lista vem da experiência de quem faz clientes de terceiros.

## Se o seu antivírus reclamar

A versão para Windows não é assinada, então o SmartScreen avisa. Um antivírus também pode chamá-la de ladrão de token do Discord, provavelmente porque um cliente de Discord está cheio das mesmas palavras que um ladrão tem, como "token" e "Authorization". Um sandbox deu essa nota à versão 0.5.0 por causa de uma regra de padrões, e o relatório de comportamento dele não mostrou acesso a credenciais e, no modo de demonstração, nenhuma conexão.

O token só vai para o Discord e fica no chaveiro do sistema (o Gerenciador de Credenciais, no Windows) ou, sem chaveiro, num arquivo privado. O código é público, então dá para ler ou compilar você mesmo. Baixe o larperCord só deste repositório.
