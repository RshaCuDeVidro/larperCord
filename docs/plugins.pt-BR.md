# Plugins em Lua

[English](plugins.md) · **Português**

Plugins são scripts pequenos que somam funções ao app, sem recompilar: painéis, entradas no botão
direito, comandos, lembretes, notas embaixo das mensagens. Todo arquivo `.lua` na sua pasta de
plugins é um plugin:

| Sistema | Pasta |
|---|---|
| Linux | `~/.config/larpercord/plugins/` (`$XDG_CONFIG_HOME/larpercord/plugins`, se existir) |
| Windows | `%APPDATA%\larpercord\plugins\` (cole na barra de endereço do Explorador de Arquivos para abrir) |

O topo de **Configurações → Plugins** (`Ctrl+,`) mostra a pasta exata, e **Instalar os incluídos**
cria a pasta se ela ainda não existir. Nessa página você vê o que cada um é, o que pede e o erro que
deu, liga ou desliga (a escolha fica em `plugins.kdl`, ao lado da pasta `plugins`), aprova os hosts
com que ele quer falar, deixa ele [apagar sem perguntar](#ações), vê os últimos pedidos de rede dele,
abre o painel dele e clica em **Recarregar** depois de editar um arquivo.

**Desligar todos** desliga de uma vez todos os plugins ligados, o que ajuda a descobrir se um deles
causa um problema, e **Religar os N plugins** liga de novo exatamente esses, mesmo depois de fechar o
app. Um plugin que você ligar à mão no meio-tempo sai desse conjunto.

## Os plugins que vêm com o app

**Configurações → Plugins → Instalar os incluídos** copia os que faltam para a sua pasta. Nunca
sobrescreve um arquivo que você editou e nunca apaga nada.

| Plugin | O que faz |
|---|---|
| [`translate.lua`](plugins/translate.lua) | Botão direito numa mensagem, ou o 🌐 na barra dela, para ver a tradução embaixo. "Traduzir para…" escolhe outro idioma só para aquela mensagem, o cartão define o idioma de destino e o de origem, e `/tr es olá` põe uma tradução na caixa de mensagem. Desligado até você aprovar o host: veja [HTTP](#larperhttp) |
| [`reminders.lua`](plugins/reminders.lua) | `/remind 10m ligar de volta`, `/remind amanhã 9h pagar a conta`, `/remind todo dia 8:30 reunião`, ou "Lembrar" numa mensagem. Avisa na hora certa, mesmo depois de reabrir o app. O que já avisou pode voltar em 10 minutos |
| [`highlights.lua`](plugins/highlights.lua) | Palavras para acompanhar em todos os canais: um aviso, um número no painel para o que você não viu, e um histórico que leva à mensagem. Dá para silenciar um canal |
| [`scamguard.lua`](plugins/scamguard.lua) | Marca em vermelho os golpes clássicos de Discord nas mensagens dos outros: endereços que imitam o Discord ou a Steam (letras trocadas, outro alfabeto, subdomínio disfarçado), Nitro grátis e presentes falsos com link, links encurtados com isca, links que mostram um endereço e abrem outro. Endereços oficiais e conversa sem link nunca são marcados. "Não é golpe" numa mensagem guarda aquele endereço numa lista da sua conta. `/scam` abre o painel com os últimos. Sem rede |
| [`cve.lua`](plugins/cve.lua) | Acha `CVE-2021-44228` e afins nas mensagens e mostra embaixo a severidade, a nota CVSS e um resumo curto, do registro oficial de CVEs. `/cve CVE-2021-44228` consulta um na mão, e o painel lista o que foi visto, o mais grave primeiro. Só o número sai daqui, depois de aprovar o host; cada resposta fica guardada por dias |
| [`github.lua`](plugins/github.lua) | `dono/repo#123` e links para issues, pull requests e repositórios do GitHub ganham uma nota com o título, o estado e as estrelas. Só repositórios públicos, sem login: o GitHub deixa poucos pedidos por hora sem ele, então as respostas ficam guardadas por um tempo e, no limite, as notas só esperam. Desligado até você aprovar o host |
| [`catchup.lua`](plugins/catchup.lua) | `/perdi` ou o painel resume as mensagens não lidas do canal aberto, ou as últimas: quantas de cada pessoa, menções a você, perguntas sem resposta, links e arquivos, cada um com um clique até a mensagem. Só olha quando você pede |
| [`cleanlinks.lua`](plugins/cleanlinks.lua) | Tira o rastreio dos links que você envia (`utm_*`, `fbclid`, o `si` do YouTube e do Spotify…). O app aplica as regras ao enviar: o plugin não vê o que você escreve |
| [`links.lua`](plugins/links.lua) | Todos os links e arquivos das mensagens carregadas no canal aberto: busque, abra, copie, vá até a mensagem. Só olha com o painel aberto, e não guarda nada no disco |
| [`currency.lua`](plugins/currency.lua) | `/dolar`, `/euro`, `/btc` e `/cotacao GBP`: a cotação em reais, enviada na hora quando está fresca, senão posta na caixa de mensagem. O painel lista as cotações e alertas como `USD < 5`, que avisam uma vez quando cruzam. De economia.awesomeapi.com.br, depois de você aprovar o host |
| [`moneyconvert.lua`](plugins/moneyconvert.lua) | `US$ 20`, `€ 15`, `10 libras` e afins numa mensagem ganham uma nota com o valor na sua moeda (BRL, USD ou EUR no cartão). Só as cotações saem, de economia.awesomeapi.com.br |
| [`weather.lua`](plugins/weather.lua) | `/clima Recife` põe o tempo na caixa de mensagem: agora, a máxima e a mínima do dia e quando chove. O painel guarda uma cidade e mostra a semana. Do Open-Meteo, sem chave |
| [`brasil.lua`](plugins/brasil.lua) | `/cep`, `/feriados`, `/ddd` e `/cnpj` põem o endereço, os feriados do ano, o estado de um DDD ou os dados de uma empresa na caixa de mensagem, conferindo o número antes. Da BrasilAPI |
| [`wiki.lua`](plugins/wiki.lua) | `/wiki termo` põe o resumo da Wikipédia e o link na caixa de mensagem, no idioma da interface, com uma busca quando a página não existe e as opções de uma página de desambiguação |
| [`dictionary.lua`](plugins/dictionary.lua) | `/significado palavra` (Dicionário Aberto) e `/define word` (dictionaryapi.dev) põem até três significados na caixa de mensagem, com palavras parecidas quando não acham nada |
| [`pokemon.lua`](plugins/pokemon.lua) | `/pokemon pikachu` ou `/pokemon 25` põe um cartão curto na caixa de mensagem: número, tipos, tamanho e atributos base. Da PokeAPI |
| [`steamprice.lua`](plugins/steamprice.lua) | Links da loja da Steam ganham uma nota com o preço (em reais, por padrão), o desconto e as análises. Cada jogo é buscado uma vez por hora, no máximo três por mensagem |
| [`steamfriends.lua`](plugins/steamfriends.lua) | Um painel com quem está online na Steam e em qual jogo, para os perfis que você adicionar (os públicos). Precisa da sua chave da Steam Web API, que fica no chaveiro do sistema; o aviso quando um amigo começa um jogo é opcional |
| [`freegames.lua`](plugins/freegames.lua) | Jogos de graça na Epic, na Steam e no GOG: um aviso quando aparecem novos, e um painel com Abrir e Avisar no canal. Da GamerPower, conferido a cada 6 horas |
| [`anime.lua`](plugins/anime.lua) | `/anime nome` segue um anime no AniList, e o painel faz a contagem para o próximo episódio de cada um, com um aviso quando sai |
| [`lastfm.lua`](plugins/lastfm.lua) | `/np` manda o que você está ouvindo no Last.fm, e o painel mostra a música com a letra (do lrclib.net), atualizando só enquanto está aberto. Precisa do seu usuário e da chave de API do Last.fm, guardada no chaveiro do sistema |
| [`feeds.lua`](plugins/feeds.lua) | Feeds RSS e Atom num painel (canais do YouTube, Hacker News, versões no GitHub, notícias), com aviso de itens novos e Abrir e Compartilhar no canal. Os sites são os do `@hosts` dele: edite para pôr os seus |
| [`dice.lua`](plugins/dice.lua) | `/rolar 2d20+3` (também `4d6k3`, `d%`, `dF`), `/sortear a b c` e `/moeda` mandam o resultado no canal, com cada dado. `/roll`, `/pick` e `/coin` também. Sem rede |
| [`quote.lua`](plugins/quote.lua) | Q + clique numa mensagem, ou "Citar" no menu dela, põe a mensagem como citação na caixa de mensagem, pronta para a sua resposta embaixo |
| [`sed.lua`](plugins/sed.lua) | `/s errado/certo` corrige a sua última mensagem no canal aberto, no estilo do IRC (`/s a/b/g` para todas as ocorrências, `/s a b` para duas palavras) |
| [`hide.lua`](plugins/hide.lua) | "Esconder ou mostrar mensagens" no menu de alguém recolhe tudo o que a pessoa escreve, só na sua tela. `/escondidos` lista quem está escondido, com Mostrar |
| [`channelstats.lua`](plugins/channelstats.lua) | `/raiox` ou o painel: quem mais fala, em que horários e dia da semana, quantas mensagens têm link ou arquivo e o tamanho médio, nas mensagens carregadas no canal (até 500) |
| [`status.lua`](plugins/status.lua) | GitHub, Cloudflare, npm, Reddit, Twitch, DigitalOcean, Vercel e Epic Games num painel, conferidos a cada 5 minutos, com aviso quando um piora e quando volta. Um interruptor por serviço no cartão |
| [`uptime.lua`](plugins/uptime.lua) | Confere os seus sites a cada minuto e avisa quando um cai e quando volta. Vem com `example.com`: ponha os seus sites na linha `@hosts` dele e depois adicione os endereços no painel |

Nenhum deles guarda o texto de uma mensagem depois que ela é apagada ou editada: o plugin fica sabendo
e joga fora o texto velho. Destaques nunca grava no disco o texto de outra pessoa.

**Versão nova de um incluído:** quando o app traz um `@version` maior de um arquivo que você tem, o
cartão mostra **Atualizar para vX**. Só troca com esse clique, e o seu arquivo fica ao lado como
`nome.lua.bak` (depois `.bak2`, e assim por diante): nada é sobrescrito.

**Não vêm mais com o app:** favoritos e o filtro de palavras viraram as Mensagens salvas e os Alertas e
filtros do próprio app; trechos, horários, estatísticas e algumas demonstrações (calc, shrug, dado…)
saíram. Quem tem continua usando, e **Arquivar em antigos/** move para `plugins/antigos/`, que não é
carregada. Nada é apagado. O app continua mostrando horários `<t:…>` como data, com ou sem plugin.

## Como os plugins rodam

O código dos plugins roda numa thread só deles, nunca na da interface: um plugin lento ou travado
não engasga o app. A interface e essa thread só conversam por duas filas.

- Cada plugin tem o próprio Lua 5.4: um não enxerga o outro.
- **Sem plugin ligado, a thread não existe** e nenhum estado de Lua é criado. Com plugins ligados e
  nada acontecendo, a thread dorme: sem varredura, sem temporizador, sem quadros. Um plugin com
  temporizador pendente acorda ela na hora certa (e uma vez por minuto se o prazo estiver longe, porque
  o computador pode dormir no meio).
- Os plugins ligam quando você entra na conta, e ligam de novo ao trocar de conta: cada conta tem os
  seus dados.
- Tudo o que um plugin manda para a tela é dado (uma árvore, uma regra, uma nota, uma lista de
  sugestões). O app desenha e aplica sozinho, sem chamar o Lua por mensagem, por quadro nem por tecla.
- Não existe evento de presença, de digitação nem de voz: disparam tanto que escutá-los seria um custo
  constante, mesmo com o plugin sem fazer nada.
- Se a fila atrasar, um plugin que demora em cada mensagem perde mensagens em vez de segurar os
  outros. O cartão dele diz quantas.

## Um exemplo

Para começar de um modelo, o [gerador de plugin](https://rshacudevidro.github.io/larperCord/pt/guide/plugin-starter.html)
do site monta um arquivo com as partes que você escolher, e o [diretório de plugins](https://rshacudevidro.github.io/larperCord/pt/guide/plugin-directory.html)
lista o que cada plugin incluído pede.

```lua
-- @name Shrug
-- @name:pt Dar de ombros
-- @description /shrug sends a shrug.
-- @description:pt /shrug manda um dar de ombros.
-- @version 1.0.0
-- @capabilities send

larper.command("/shrug", function(args)
  local text = "¯\\_(ツ)_/¯"
  if args ~= "" then text = args .. " " .. text end
  larper.send(larper.channel(), text)
end)
```

Escreva `/shrug sei lá` na caixa de mensagem e o canal recebe `sei lá ¯\_(ツ)_/¯`. O `/shrug` em si
nunca vai para o Discord.

## O cabeçalho

Os comentários no começo do arquivo dizem o que o plugin é. O app lê sem rodar nada, então a página
de configurações mostra tudo isso mesmo com o plugin desligado.

| Linha | Para que serve |
|---|---|
| `-- @name Bookmarks` | O nome |
| `-- @name:pt Favoritos` | O nome em outro idioma: qualquer código, como `pt`, `ja`, `ru` ou `pt-BR` (até 12) |
| `-- @description …` | Uma ou duas frases (e `-- @description:<código> …` por idioma) |
| `-- @version 1.0.0` | Aparece ao lado do nome |
| `-- @capabilities menu, panel, storage` | O que ele pede. Aparece no cartão, e é só isso que ele pode usar |
| `-- @hosts api.exemplo.com, *.cdn.exemplo.com` | Os hosts de [`larper.http`](#larperhttp): um nome, ou `*.` e um domínio para os subdomínios dele. Até 8 |
| `-- @credentials api.exemplo.com` | Os hosts de `@hosts` que podem receber `Authorization` ou `X-API-Key`. O cartão avisa sobre eles |

O cartão mostra o nome e a descrição no idioma da interface: o código exato, depois o idioma base
(`pt-BR` para `pt`), depois o inglês, depois a linha sem código. Uma interface em japonês ou russo
sem a linha `:ja` ou `:ru` mostra o inglês, nunca o português.

| Capacidade | Dá acesso a |
|---|---|
| `messages` | `larper.on("message")`, `larper.on("edit")`, `larper.on("delete")`, `larper.on("click")`, `larper.messages` |
| `send` | `larper.send` |
| `notify` | `larper.notify` |
| `storage` | `larper.storage` |
| `timers` | `larper.after`, `larper.every` |
| `panel` | `larper.panel` |
| `menu` | `larper.menu` |
| `decorate` | `larper.decorate`, `larper.undecorate`, `larper.rules`, `larper.on("dismiss")` |
| `composer` | `larper.insert` |
| `http` | `larper.http` (pede `@hosts`), `larper.on("hosts")` |
| `lsp` | `larper.lsp` |
| `settings` | `larper.settings` |
| `completions` | `larper.completions` |
| `rewrite` | `larper.rewrite` (o cartão diz "Altera o que você envia") |
| `links` | `larper.open` (o cartão diz "Abre links") |
| `secrets` | `larper.secrets` (o cartão diz "Guarda segredos") |
| `actions` | `larper.react`, `larper.edit`, `larper.delete`, `larper.pin`, `larper.unpin`, `larper.thread` (o cartão diz "Age nas mensagens") |
| `localnet` | Com `http`: um host aprovado pode responder de um endereço deste computador ou da rede local (o cartão diz "Rede local") |

`send` também cobre `larper.reply`, `composer` também cobre `larper.attach`, e `http` cobre todos os
métodos (`get`, `post`, `put`, `patch`, `delete`, `head`, `request`). Comandos, atalhos,
`larper.channel`, `larper.guild`, `larper.jump`, `larper.copy`, `larper.lang`, `larper.tr` e
`larper.json` não pedem capacidade nenhuma. Chamar o que o cabeçalho não pede dá um erro que diz o que acrescentar.

**Arquivos sem cabeçalho** continuam funcionando: são plugins de "API antiga", com `messages`, `send`,
`notify` e `lsp`. Para usar o que veio depois, acrescente um cabeçalho. Um cabeçalho com erro (uma
capacidade desconhecida, um host inválido) impede o plugin de ligar, e o cartão diz por quê. Um plugin
que lê mensagens e também consegue mandar algo para fora (`messages` com `http` ou `links`) ganha uma
linha de aviso no cartão, além das etiquetas.

## Limites

É isso que deixa rodar scripts de outras pessoas ao lado da sua conta.

- **Um plugin nunca vê o seu token nem o seu e-mail.**
- **Enviar uma mensagem só funciona direto de um gesto naquele plugin**: um comando, atalho, botão do
  painel (ou Enter num campo dele), entrada de menu ou um [clique numa mensagem](#cliques-nas-mensagens)
  que ele ouve (com uma tecla apertada, ou o botão do meio). Não ao carregar, em outro evento, num
  temporizador nem na resposta de um pedido HTTP. Responder sozinho transformaria a conta num *self-bot*, o que o
  Discord proíbe e costuma punir com banimento. Não existe resposta automática, reação automática nem
  nada que escreva na conta em segundo plano.
- `larper.insert`, `larper.jump`, `larper.copy`, `larper.open` e `larper.panel.open` também pedem um
  gesto: um plugin em segundo plano não escreve na sua caixa de mensagem nem leva você para outro
  lugar. A única exceção: a resposta de um pedido HTTP feito num gesto pode chamar `larper.insert`.
  Enviar, ela continua sem poder.
- As [ações](#ações) (`larper.reply`, `larper.react`, `larper.edit`, `larper.delete`, `larper.pin`,
  `larper.unpin`, `larper.thread`, `larper.attach`) também pedem o gesto em si, nunca outro evento,
  um temporizador ou uma resposta HTTP, e têm um teto por gesto e por minuto. Anexar um arquivo sempre
  pergunta antes, na tela, e apagar também, a não ser que você ligue
  [Apagar sem perguntar](#ações) no cartão daquele plugin.
- **Sem arquivos, programas nem sockets.** Só `string`, `table`, `math`, `utf8` e as funções básicas,
  mais `os.time`, `os.date`, `os.clock` e `os.difftime`. Não existe `io`,
  `os.execute`/`os.remove`/`os.getenv`, `require`, `package`, `debug`, `coroutine`, `load`, `loadfile`,
  `dofile`, `collectgarbage` nem `string.dump`.
- **Instruções**: cada chamada (carregar o arquivo, um evento, um comando…) pode rodar até ~5 milhões
  de instruções. Passou disso, o plugin é **parado**, com o erro no cartão. `pcall` não segura esse erro.
- **Memória**: até 8 MB por plugin; passar disso é um erro comum de `not enough memory`.
- **Erros** não derrubam o app: viram um aviso vermelho e ficam escritos no cartão do plugin, com
  `arquivo:linha`. Um erro ao carregar o arquivo, ou 10 erros depois, param o plugin. Corrija o arquivo
  e clique em **Recarregar** (ou desligue e ligue).
- Arquivos acima de 256 KB não carregam; no máximo 64 plugins. Se os eventos chegarem mais rápido do
  que um plugin dá conta, as mensagens em excesso se perdem; o que você faz nele, nunca.

Plugins rodam com a sua conta: só use arquivos que você leu e entendeu.

## API

Tudo fica na tabela global `larper`. IDs do Discord são textos (`"1234567890"`).

### `larper.on(evento, função)`

| evento | quando | argumento |
|---|---|---|
| `"message"` | chega uma mensagem nova em qualquer canal (inclusive sua) | `msg` |
| `"edit"` | alguém editou uma mensagem | `msg`, com o texto novo |
| `"delete"` | uma mensagem foi apagada | `{ id, channel }` (IDs) |
| `"dismiss"` | você fechou a nota deste plugin com o × dela | `{ id }` |
| `"ready"` | o app conectou (ou o plugin ligou com o app já conectado) | nenhum |
| `"channel"` | você abriu outro canal | `{ id, name }`, ou `nil` |
| `"lang"` | o idioma do app mudou: desenhe o seu painel de novo | nenhum |
| `"panel"` | o seu painel abriu ou fechou na tela | `true` ou `false` |
| `"hosts"` | você aprovou ou tirou um host no cartão do plugin | nenhum |
| `"click"` | você clicou numa mensagem com uma tecla apertada, ou com o botão do meio: veja [Cliques nas mensagens](#cliques-nas-mensagens) | `msg`, `info` |

`msg` tem:

| campo | exemplo |
|---|---|
| `msg.content` | `"bom dia"` |
| `msg.author` | `{ id = "1001", name = "ana" }` |
| `msg.channel` | `{ id = "5000", name = "geral" }` |
| `msg.guild` | `{ id = "500", name = "Servidor" }`, ou `nil` em mensagens diretas |
| `msg.mine` | `true` se foi você que mandou |
| `msg.ignored` | `true` se você ignora quem escreveu |
| `msg.id` | `"1350000000000000000"` |
| `msg.time` | segundos desde 1970 |
| `msg.attachments` | quantos |
| `msg.files` | só em `larper.messages({ files = true })`: uma lista de `{ name, url, size }` |
| `msg.reply_to` | o ID da mensagem a que ela responde, se responde |
| `msg.mentions_me` | só em `larper.messages`: `true` se ela chama você (menção, um cargo seu, `@everyone`) |

`"message"` e `"edit"` aceitam um terceiro argumento, `{ contains = { "cve-", "://" } }` (até 16 pedaços
de texto de até 64 bytes cada, sem ligar para maiúsculas): a sua função só roda para as mensagens com um deles, e as outras
nem chegam ao Lua. Use sempre que der: um plugin que só liga para poucas mensagens não custa nada nas
outras.

O histórico carregado ao abrir um canal não dispara `"message"`, só o que chega ao vivo. Mensagens de
sistema (fulano entrou, fixou…) também não. Um plugin nunca recebe o que foi apagado nem o texto de uma
mensagem de antes de ela ser editada, nem com o registro de mensagens ligado.

```lua
larper.on("message", function(msg)
  if not msg.mine and msg.content:lower():find("pizza", 1, true) then
    larper.notify(msg.author.name .. " falou de pizza em #" .. msg.channel.name)
  end
end)
```

### Cliques nas mensagens

`larper.on("click", function(msg, info) … end)` roda quando você clica numa mensagem da conversa
com uma tecla apertada (`Ctrl`, `Shift`, `Alt`, `Super` ou qualquer outra, como `Backspace`) ou com o
botão do meio. Pede `messages`, como os outros eventos que trazem uma `msg`. `info` tem:

| campo | exemplo |
|---|---|
| `info.button` | `"left"`, `"right"` ou `"middle"` |
| `info.ctrl`, `info.shift`, `info.alt`, `info.super` | `true` ou `false` |
| `info.keys` | as outras teclas apertadas, com os nomes que `larper.keybind` usa, como `true`: `info.keys.backspace`, `info.keys.e`, `info.keys.f2`. Sempre uma tabela, vazia quando não tem nenhuma |

```lua
-- @name Apagar com Backspace
-- @capabilities messages, actions
larper.on("click", function(msg, info)
  if info.button == "left" and info.keys.backspace then
    larper.delete(msg) -- pergunta na tela antes, a não ser com "Apagar sem perguntar" ligado
  end
end)
```

- **O clique é um gesto naquele plugin**, como o atalho dele: `larper.delete`, `larper.react`,
  `larper.send` e as outras [ações](#ações) funcionam dentro da função, com os mesmos tetos por gesto
  e por minuto (uma apagada por clique, 5 por minuto). Cada plugin que ouve recebe o clique como um
  gesto só dele.
- **Sem a pergunta**: `larper.delete` pergunta na tela a cada vez. Para o Backspace + clique apagar na
  hora, como o plugin do Vencord, ligue [Apagar sem perguntar](#ações) no cartão daquele plugin.
- **Um clique esquerdo ou direito sem nada apertado não dispara.** Esses são do app (escolher texto,
  abrir o menu da mensagem) e acontecem o tempo todo, então não contam como pedir algo a um plugin,
  do mesmo jeito que `ctrl+c` não pode ser um atalho.
- **Só onde nada mais pega o clique.** Um link, uma menção, uma imagem ou vídeo, uma reação, um botão,
  a barra da mensagem sob o mouse ou o × de uma nota ficam com o clique deles, e não dispara. Nem em
  mensagens apagadas, ainda enviando ou de sistema, nem na janela flutuante.
- **O app continua fazendo a parte dele**: um clique esquerdo ainda leva a seleção de texto para ali,
  e um direito ainda abre o menu da mensagem. O que a função retorna é ignorado: os plugins rodam na
  thread deles e o app nunca espera um, então o clique já foi tratado quando a função roda. O botão do
  meio, ou o esquerdo com uma tecla apertada, é o que menos atrapalha.
- Com a caixa de mensagem em foco, segurar `Backspace` também apaga nela: clique uma vez na conversa
  antes.

### `larper.command("/nome", função(args))`

Um comando local: quando você envia uma mensagem que começa com `/nome`, a função roda com o resto do
texto (`args`, sem espaços nas pontas, `""` se não tem nada) e **nada vai para o Discord**. O nome é `/`
seguido de letras, números, `_` ou `-` (até 32). Se dois plugins registram o mesmo nome, vale o primeiro
na ordem dos arquivos. Um `/qualquer` que nenhum plugin ligado conhece vai como texto normal.

### `larper.keybind("ctrl+shift+x", função)`

Um atalho de teclado. Modificadores: `ctrl`, `shift`, `alt`, `super` (a tecla Windows no Windows;
`win`, `meta` e `cmd` valem o mesmo). O Windows e muitos desktops Linux usam várias combinações com
Super, então prefira `ctrl` ou `alt` quando der. Teclas: `a`–`z`, `0`–`9`,
`f1`–`f24`, `enter`, `space`, `tab`, `backspace`, `delete`, `insert`, `home`, `end`, `pageup`,
`pagedown`, `up`, `down`, `left`, `right`, `,` `.` `/` `;` `-` `=`. Toda tecla menos F1–F24 pede
`ctrl`, `alt` ou `super` (senão dispararia enquanto você digita), e `ctrl` sozinho com `a`, `c`, `v`, `x`,
`y` ou `z` fica para a digitação. O atalho funciona
fora das configurações e da paleta de comandos, inclusive com a caixa de texto em foco. Os atalhos do
app (`Ctrl+K`, `Ctrl+W`…) continuam funcionando junto: escolha outra combinação.

### `larper.notify(texto, [opções])`

Mostra um aviso no topo da janela. Com a janela fora de foco (e "Notificações na área de trabalho"
ligado), sai também uma notificação do sistema, menos no modo foco. Com `{ desktop = true }` a
notificação do sistema sai mesmo com a janela em foco ou no modo foco, para o que a pessoa pediu
explicitamente, como um lembrete. No máximo 20 a cada 10 segundos e 6 notificações do sistema por minuto
por plugin (20 por minuto somando todos); o resto se perde em silêncio.

### `larper.send(canal, texto, [opções])`

Envia uma mensagem de verdade, como se você tivesse digitado. `canal` pode ser `nil` (o canal aberto),
uma tabela com `id` (como `larper.channel()` ou `msg.channel`) ou o ID em texto. `texto` tem de 1 a 2000
bytes. Com `{ reply_to = msg }` (a mensagem ou o ID dela) vai como resposta a essa mensagem, que precisa
estar no mesmo canal. No máximo 5 por gesto, somando `larper.reply`. Veja [Limites](#limites).

### `larper.channel()` e `larper.guild()`

O canal aberto (`{ id, name }`) e o servidor dele (`{ id, name }`). `nil` sem canal aberto (tela de
amigos) ou, em `guild()`, numa mensagem direta.

### `larper.messages([opções], função(lista))`

As mensagens carregadas no canal aberto, da mais antiga para a mais nova, numa cópia. Opções: `channel`
(um ID), `limit` (200 por padrão, até 500) e `files` (`true` também traz `msg.files`: só quem pede paga
por isso). `contains` funciona como em `larper.on`. A lista também tem `list.last_read`: o ID da última
mensagem já lida antes de abrir este canal, quando tem não lidas. A resposta chega em `função`, depois.
Devolve `false`, sem nunca chamar a função, se pedir de novo em menos de meio segundo.

### `larper.jump(canal, mensagem)`

Abre o canal e vai até a mensagem, buscando se preciso. Pede um gesto.

### `larper.insert(texto)`

Põe texto na caixa de mensagem. Nunca envia. Pede um gesto, ou a resposta de um pedido HTTP feito num.

### `larper.copy(texto)` e `larper.open(url)`

`larper.copy` põe texto na área de transferência. `larper.open` abre um endereço `http://` ou `https://`
no navegador, e pede a capacidade `links`: um endereço pode levar dados, então o cartão avisa quando o
plugin também lê mensagens. Os dois pedem um gesto.

### `larper.completions(gatilho, lista)`

Sugestões na caixa de mensagem enquanto alguém digita o gatilho no começo de uma palavra:

```lua
larper.completions(";", { { name = "oi", text = "Olá, tudo bem?", hint = "saudação" } })
```

Digitar `;o` mostra a lista, e escolher põe `text` na caixa, no lugar de `;o`. Nunca envia. A lista fica
com o app, então a busca roda a cada tecla sem chamar o seu plugin; chame de novo quando ela mudar. O
gatilho é um destes: `;` `!` `$` `%` `&` `+` `=` `?` `^`. Até 256 sugestões e 256 KB por plugin.

### `larper.rewrite(lista)`

Regras fixas para o texto que a pessoa envia:

```lua
larper.rewrite({
  { strip_params = { "utm_*", "fbclid" } },                 -- em links, em qualquer lugar
  { strip_params = { "si" }, host = "youtu.be" },           -- só ali e nos subdomínios
  { replace_host = "antigo.exemplo.com", with = "novo.exemplo.com" },
  { word = "vc", with = "você" },                           -- palavra inteira, sem ligar para maiúsculas; sem menção nem link
})
```

O app aplica ao enviar, depois de resolver as menções. O seu plugin não vê o que foi escrito e nada roda
enquanto se digita. Bloco de código, menção e emoji ficam como estão. Se o resultado não couber numa
mensagem, o texto vai como foi escrito. Cada chamada troca as regras do plugin; até 256, contando cada
parâmetro. Não mexe no que `larper.send` envia, nem em edições.

### `larper.lang()` e `larper.tr(…)`

`larper.lang()` é o código de verdade do idioma da interface: `"pt"`, `"en"`, `"ja"`, `"ru"` (e
qualquer idioma que o app ganhar depois).

`larper.tr{ pt = "olá", en = "hello", ja = "こんにちは" }` é o texto no idioma da interface, com
qualquer código de idioma como chave (`pt-BR`, `zh_Hant`…). Escolhe o código exato, depois o idioma
base (`pt-BR` serve para `pt`, e o contrário também), depois o inglês, depois o primeiro por código. A
forma antiga `larper.tr("olá", "hello")` continua valendo: português para a interface em português,
inglês para qualquer outro idioma. Os plugins devem usar isso em todo texto, e desenhar de novo em
`larper.on("lang", …)`.

A mesma tabela vale em todo rótulo que um plugin mostra: `larper.menu` e as `choices` dele, o painel e
`larper.settings.set` (`title`, `text`, `label`, `hint`, `placeholder`, `subtitle`, `meta`, `empty`), o
`hint` de `larper.completions` e o `badge`, a `note` e o `label` de `larper.decorate` e de
`larper.rules`. Os menus aparecem no idioma do momento sozinhos; o resto, publique de novo em `"lang"`.

### `larper.after(segundos, função)`, `larper.every(segundos, função)`, `larper.cancel(id)`

Temporizadores que rodam com o plugin ligado e morrem com ele. Os dois retornam um ID para
`larper.cancel`. `every` tem mínimo de 1 segundo. Um plugin pode ter até 64. Para sobreviver a reabrir
o app, guarde a hora em `larper.storage` e crie o temporizador de novo ao carregar, como `reminders.lua` faz.

### `larper.storage`

Dados que ficam de uma vez para outra, separados por plugin e por conta, neste computador
(`~/.config/larpercord/plugin-data/` no Linux, `%APPDATA%\larpercord\plugin-data\` no Windows). Até
1 MB por plugin.

| Função | O que faz |
|---|---|
| `larper.storage.get(chave)` | O valor, ou `nil`. É uma cópia: mudar não grava |
| `larper.storage.set(chave, valor)` | Guarda texto, número, booleano ou tabela (lista, ou com chaves de texto). `nil` apaga. Dá erro se não couber, e o valor antigo fica lá |
| `larper.storage.delete(chave)` | Apaga |
| `larper.storage.keys()` | A lista de chaves |
| `larper.storage.clear()` | Apaga tudo |

Vai para o disco logo depois da mudança, fora da thread da interface, e quando o plugin para. Um arquivo
que não dá para ler fica guardado ao lado como `.bad`, e o plugin começa vazio, com o erro no cartão.

### `larper.panel`

Um painel que o app desenha numa lateral que a pessoa encaixa de qualquer lado e ajusta a largura. Chega-se
nele pelo botão no cabeçalho do canal, pela paleta de comandos (`Painel: nome`) ou por **Abrir painel** no
cartão do plugin. Você descreve com dados, e publica de novo sempre que algo muda.

```lua
local function desenha()
  larper.panel.set({
    title = larper.tr("Meu painel", "My panel"),
    { type = "heading", text = "Título" },
    { type = "text", text = "Texto que quebra a linha", style = "muted" },
    { type = "input", key = "busca", placeholder = "Buscar", value = busca,
      on_change = function(v) busca = v; desenha() end,
      on_submit = function(v) end },
    { type = "row",
      { type = "button", label = "Guardar", style = "accent", on_click = function() end },
      { type = "button", label = "Apagar", style = "danger", on_click = function() end },
    },
    { type = "bar", label = "ana", value = 12, max = 30, text = "12" },
    { type = "select", key = "tipo", label = "Mostrar", value = tipo,
      options = { { value = "tudo", label = "Tudo" }, { value = "novo", label = "Novos" } },
      on_change = function(v) tipo = v; draw() end },
    { type = "toggle", key = "som", label = "Som", hint = "Texto opcional embaixo", value = som,
      on_change = function(on) som = on end },
    { type = "separator" },
    { type = "list", empty = "Nada por aqui.", items = {
      { title = "Título", subtitle = "Até 4 linhas", meta = "12:30",
        on_click = function() end,
        actions = { { label = "Tirar", style = "danger", on_click = function() end } } },
    } },
  })
end
```

| Tipo | Campos |
|---|---|
| `text` | `text`, `style` (`muted`, `accent`, `danger`) |
| `heading` | `text` |
| `separator` | nenhum |
| `row` | botões na parte de lista, quebrando a linha quando não cabem |
| `button` | `label`, `style`, `on_click` |
| `input` | `key` (obrigatório), `placeholder`, `value`, `on_change(texto)`, `on_submit(texto)` (Enter), `clear` (esvazia no Enter) |
| `bar` | `label`, `value`, `max`, `text`, `style` |
| `select` | `key` (obrigatório), `label`, `value`, `options` (`{ value, label }`), `on_change(valor)` |
| `toggle` | `key` (obrigatório), `label`, `hint`, `value`, `on_change(true ou false)` |
| `list` | `items`, `empty` (o texto quando não tem nenhum) |
| item da lista | `title`, `subtitle`, `meta`, `on_click`, `actions` (botões) |

Qualquer um aceita `key`. Enquanto alguém digita num campo, publicar não sobrescreve o que está lá; com
o foco em outro lugar, vale `value`. `larper.panel.open()` (pede um gesto) e `larper.panel.close()`
mostram e escondem. Até 4000 itens e 1 MB de texto. Um clique numa opção
ou num interruptor conta como gesto. Um `badge` ao lado de `title` (um texto curto, como `"3"`) aparece
na etiqueta do painel e como um ponto no botão do cabeçalho do canal, que então abre esse painel primeiro.
Publique sem ele para limpar.

### `larper.settings.set(lista)`

Opções no cartão do plugin em **Configurações → Plugins**, com os mesmos tipos de um painel, em geral
`select` e `toggle`. Aparecem enquanto o plugin está ligado. Quem guarda o valor é o seu plugin, com
`larper.storage`, e ele publica de novo em `"lang"`:

```lua
-- @capabilities settings, storage
local alvo = larper.storage.get("alvo") or "auto"
local function opcoes()
  larper.settings.set({
    { type = "select", key = "alvo", label = larper.tr("Traduzir para", "Translate to"), value = alvo,
      options = { { value = "auto", label = "Idioma do app" }, { value = "es", label = "Espanhol" } },
      on_change = function(v) alvo = v; larper.storage.set("alvo", v) end },
  })
end
larper.on("lang", opcoes)
opcoes()
```

### `larper.menu(onde, rótulo, função, [opções])`

Uma entrada no menu do botão direito. `onde` é `"message"` (a função recebe `msg`, como em `larper.on`,
da mensagem clicada) ou `"user"` (recebe `{ id, name }`). `rótulo` é um texto ou uma tabela de
idiomas, como `{ pt = "…", en = "…", ja = "…" }`. Até 4 por plugin. Com "Menus com submenus" ligado
(Configurações → Recursos, ligado de começo), as entradas dos plugins ficam juntas no submenu Plugins ▸
quando o menu tem mais de uma. Opções:

| Opção | O que faz |
|---|---|
| `choices` | Uma segunda lista, até 16 `{ value, pt, en, ja, … }` (ou `{ value, label = … }`). Clicar na entrada abre, e o `value` escolhido é o segundo argumento da função |
| `toolbar` | Um emoji: a entrada também vira um botão na barra da mensagem sob o mouse, com o rótulo como dica. Só em `"message"`, e no máximo 3 somando todos os plugins |

```lua
larper.menu("message", { pt = "Traduzir para…", en = "Translate to…" }, function(msg, idioma)
  traduzir(msg, idioma)
end, { choices = { { value = "es", pt = "Espanhol", en = "Spanish" } } })
```

### `larper.decorate(mensagem, opções)` e `larper.undecorate(mensagem)`

Marca uma mensagem, só na sua tela. `mensagem` é um ID ou uma `msg`.

| Opção | O que faz |
|---|---|
| `badge` | Um selo pequeno embaixo da mensagem |
| `note` | Uma linha de texto embaixo da mensagem, até 2000 bytes, com um × para dispensar |
| `collapse` | `true` recolhe numa linha, com "mostrar" |
| `label` | O texto dessa linha |
| `style` | `"danger"` mostra em vermelho, para um aviso |

Até 4096 por plugin. Quando a mensagem é apagada, o que estava nela vai junto. Quando a pessoa fecha
uma nota com o ×, `larper.on("dismiss")` avisa.

### `larper.rules(lista)`

A mesma coisa como regras que o app aplica sozinho, inclusive nas mensagens que chegarem depois, sem
chamar o seu plugin:

```lua
larper.rules({
  { word = "spoiler", collapse = true, label = "Recolhida pelo meu filtro" },
  { user = "1234567890", badge = "!" },
})
```

`word` pega palavras inteiras, sem diferenciar maiúsculas. Cada chamada troca as regras do plugin. Até
256. As suas próprias mensagens nunca são afetadas.

### `larper.http`

Pedidos para fora, fora da thread da interface. É a única rede que um plugin tem.

```lua
-- @capabilities http
-- @hosts api.exemplo.com
larper.http.get("https://api.exemplo.com/x?q=" .. larper.urlencode(texto), function(res)
  if res.ok then local dados = larper.json.decode(res.body) end
end)
```

`larper.http.get(url, [opções], função)`, `larper.http.post`, `larper.http.put`, `larper.http.patch` e
`larper.http.delete(url, [opções], função)`, `larper.http.head(url, [opções], função)` (só o status e
os cabeçalhos) e `larper.http.request(url, { method = "PUT", … }, função)`. Opções: `body` (até 64 KB;
nem em `GET` nem em `HEAD`) e `headers`. A função recebe `{ ok, status, body, headers, error }`. `ok` é
um status 2xx. `error` é `"not_approved"`, `"rate_limited"`, `"too_big"`, `"redirect"`, `"local_network"`
ou `"network"`.

- **Só HTTPS**, e só para um host que está em `@hosts` e que **você aprovou no cartão do plugin**,
  separado por plugin e por host. Até lá nada sai, e o plugin recebe `not_approved`.
  `larper.http.allowed(host)` diz se está aprovado (aceita também um item `*.exemplo.com`).
- `*.exemplo.com` em `@hosts` vale para os subdomínios de `exemplo.com` (não para o próprio
  `exemplo.com`: declare os dois se precisar dos dois), e se aprova uma vez para todos eles. Um curinga
  num domínio de primeiro nível inteiro (`*.com`), num sufixo público (`*.co.uk`) ou num domínio de
  hospedagem compartilhada, em que cada subdomínio é de um dono (`*.github.io`, `*.vercel.app`,
  `*.netlify.app`, `*.pages.dev`, `*.herokuapp.com`, `*.web.app`, `*.azurewebsites.net`,
  `*.cloudfront.net`, `*.s3.amazonaws.com`…), impede o plugin de ligar. `*.fulano.github.io` vale.
- Uma URL com usuário, porta ou caracteres sem codificar dá erro. Um host fora de `@hosts` também. Os
  domínios do próprio Discord nem podem ser declarados, nem por curinga nem por redirecionamento.
- **Fora da rede local.** Se um nome aprovado aponta para um endereço deste computador ou da sua rede
  (127.0.0.1, 10.x, 172.16–31.x, 192.168.x, 169.254.x, 100.64–127.x, `::1`, `fe80::`,
  `fc00::`/`fd00::`, ou um IPv6 que leva um desses), a conexão não é feita e o plugin recebe
  `local_network`. Um plugin de um servidor de casa com nome público declara `localnet` junto com
  `http`, e o cartão avisa antes de você ligar. Com proxy (Configurações → Rede) quem resolve o nome é
  ele, então essa conferência fica com ele.
- **Redirecionamento** só é seguido para um host que este plugin tem aprovado, por HTTPS, até 5
  seguidos. Qualquer outro para ali, com `error = "redirect"`. Um 303 (e um 301 ou 302 depois de um
  `POST`) vira `GET` sem o corpo, como nos navegadores.
- **Cabeçalhos que o plugin manda**: `Accept`, `Accept-Language`, `Content-Type`, `If-None-Match` e
  `If-Modified-Since`; o resto é jogado fora. `Authorization` e `X-API-Key` só vão para um host de
  `@credentials` que você aprovou: para qualquer outro, são erro. Um redirecionamento para um host fora
  de `@credentials` deixa os dois para trás. O app não manda cookies, token nem cabeçalhos do Discord,
  e o Inspetor nunca mostra esses dois valores.
- **Cabeçalhos que o plugin lê**, em `res.headers` com o nome em minúsculas: `content-type`,
  `content-length`, `content-language`, `etag`, `last-modified`, `cache-control`, `expires`, `age`,
  `date`, `retry-after`, `location`, `link`, `x-total-count`, `x-request-id` e os que começam com
  `x-ratelimit-`, `x-rate-limit-` ou `ratelimit-`. Nunca `set-cookie`.
- Limites: respostas de até 1 MB, 20 segundos por pedido contando os redirecionamentos, 3 ao mesmo
  tempo e 30 por minuto, por plugin.
- Respeita o seu proxy, se você usa um.

**Registro de rede**: o cartão do plugin em Configurações → Plugins lista os últimos 32 pedidos dele: a
hora, o método, o host, o caminho sem a busca (`?…`), o status (ou o erro), o tamanho e quanto levou.
Nunca o valor de um cabeçalho nem o corpo.

### `larper.secrets`

Chaves de API e senhas, no chaveiro do sistema em vez de `larper.storage`: o Gerenciador de
Credenciais no Windows, o Secret Service (`secret-tool`) no Linux. Cada plugin só vê os dele, e o app
nunca escreve esses valores no registro. Sem chaveiro no Linux, vão para um arquivo que só você lê,
como o token da conta.

```lua
-- @capabilities secrets, http, settings
-- @hosts api.exemplo.com
-- @credentials api.exemplo.com
local chave = larper.secrets.get("api_key")
larper.http.get("https://api.exemplo.com/eu", { headers = { Authorization = "Bearer " .. (chave or "") } }, mostra)
```

| Função | O que faz |
|---|---|
| `larper.secrets.get(chave)` | O texto, ou `nil`. Pergunta ao chaveiro a cada vez: guarde numa variável |
| `larper.secrets.set(chave, valor)` | Guarda de 1 a 2048 bytes. `nil` apaga. Dá erro se o chaveiro recusar |
| `larper.secrets.delete(chave)` | Apaga |

A chave tem de 1 a 64 letras, números, `.`, `_` ou `-`, e o nome do arquivo do plugin também só pode
ter esses caracteres.

### Ações

Mudanças em mensagens da sua conta, pelo mesmo caminho dos botões do app: com as mesmas permissões, os
mesmos limites de envio e, na demonstração, as mesmas respostas. Todas só funcionam direto de um
[gesto](#limites) naquele plugin, e o app confere de novo antes de agir: uma mensagem que não existe
mais, a mensagem de outra pessoa para editar ou uma permissão que falta são recusadas, e o motivo
aparece no cartão do plugin. `mensagem` é uma `msg` ou o ID dela.

| Função | Capacidade | Por gesto | Por minuto | O que faz |
|---|---|---|---|---|
| `larper.reply(mensagem, texto)` | `send` | 5, com `larper.send` | | Responde à mensagem, no canal dela |
| `larper.react(mensagem, emoji)` | `actions` | 5 | 30 | Põe uma reação: um emoji (`"👍"`) ou um personalizado (`"nome:123"`). Se já está lá, nada muda |
| `larper.edit(mensagem, texto)` | `actions` | 3 | 20 | Troca o texto de uma mensagem sua (de 1 a 2000 bytes) |
| `larper.delete(mensagem)` | `actions` | 1 | 5 | Pergunta na tela, mostrando a mensagem, e apaga se você confirmar (na hora com **Apagar sem perguntar**, abaixo). A de outra pessoa só se você pode gerenciar mensagens ali |
| `larper.pin(mensagem)`, `larper.unpin(mensagem)` | `actions` | 3 | 10 | Fixa ou desafixa. Pede "Gerenciar mensagens" naquele canal |
| `larper.thread(mensagem, nome)` | `actions` | 1 | 5 | Cria uma thread a partir da mensagem (nome de 1 a 100 bytes) |
| `larper.attach(canal)` | `composer` | 1 | 5 | Pergunta na tela e abre o seletor de arquivos do app. O arquivo vai para a caixa de mensagem daquele canal e espera você enviar: o plugin nunca fica sabendo qual foi |

Passar de um teto, ou chamar uma destas fora de um gesto, dá erro no plugin.

**Apagar sem perguntar**: o cartão de um plugin com `actions` em **Configurações → Plugins** tem este
interruptor, desligado até você ligar, só para aquele plugin, e guardado em `plugins.kdl`. Ligado, o
`larper.delete` daquele plugin apaga na hora em vez de perguntar. O resto não muda: continua só
funcionando direto de um gesto no plugin (um clique, atalho, comando, botão ou menu seu), continua uma
por gesto e 5 por minuto, e continua só nas mensagens que você mesmo poderia apagar. Enquanto está
ligado, o cartão avisa em vermelho. `larper.attach` sempre pergunta.

### `larper.json.encode(valor)`, `larper.json.decode(texto)` e `larper.urlencode(texto)`

`decode` retorna o valor, ou `nil` e uma mensagem de erro. `encode` aceita o que `larper.storage.set` aceita.

### `larper.lsp(linguagem, argv)`

Propõe um servidor de linguagem para os blocos de código na caixa de mensagem
([erros no código](lsp.pt-BR.md)): `linguagem` é a etiqueta do bloco ou uma chave de linguagem daquela
página (`"zig"`, `"python"`, `"haskell"`), e `argv` é o programa e os argumentos, sem shell no meio.

```lua
larper.lsp("haskell", {"haskell-language-server-wrapper", "--lsp"})
```

Isso não roda nada. A proposta aparece em Configurações → Erros no código, desligada, com o comando
inteiro. Só roda depois que você ligar, para aquele plugin, linguagem e comando exatos; mudar o comando
desliga de novo. O plugin nunca vê o que você digita nem o que o servidor responde. Um plugin pode propor
até 8 servidores; chamar de novo para a mesma linguagem troca a proposta.

### `print(...)`

Vai para o log do app, não para a interface, como `[nome.lua] …`. Se você abriu o app por um
terminal, aparece nele. No Windows o app não tem terminal: ligue **Configurações → Avançado → Salvar
registro de depuração** e clique em **Recarregar** em Configurações → Plugins. As linhas vão para
`%LOCALAPPDATA%\larpercord\debug.log` (`~/.cache/larpercord/debug.log` no Linux), e **Abrir a pasta do
registro** leva até lá. O registro fica ligado até você desligar ou fechar o app.
