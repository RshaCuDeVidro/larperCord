# Escrevendo temas

[English](README.md) · **Português**

Um tema do larperCord é um arquivo [KDL](https://kdl.dev) que descreve **a interface inteira**:
cores, fontes, estilos e a árvore de layout. Dá pra mudar a posição de tudo sem escrever
uma linha de código.

Coloque o arquivo, por exemplo `meu-tema.kdl`, na sua pasta de temas:

| Sistema | Pasta |
|---|---|
| Linux | `~/.config/larpercord/themes/` (ou `$XDG_CONFIG_HOME/larpercord/themes/` quando essa variável existir) |
| Windows | `%APPDATA%\larpercord\themes\`, normalmente `C:\Users\<você>\AppData\Roaming\larpercord\themes\`. Para abrir, cole `%APPDATA%\larpercord` na barra de endereço do Explorador de Arquivos |

Também vale `themes/`, ao rodar de dentro do repositório. O app vigia as pastas de tema que existem quando
ele abre. Se você acabou de criar a pasta, reinicie o larperCord uma vez: Configurações → Atualizações →
**Reiniciar o larperCord**. Fechar a janela não conta, porque por padrão ela só esconde o app na bandeja.
**Daí em diante, ao salvar, o app recarrega na hora.** Se houver um erro, aparece um aviso com
`arquivo:linha:coluna` e o tema anterior continua valendo.

Salve o arquivo como UTF-8. No Windows, o "UTF-8" do Bloco de Notas está certo. Não use "UTF-16" ("Unicode"),
que é também o que o `>` grava no Windows PowerShell 5.1: o tema não carrega e aparece um erro de sintaxe.
"UTF-8 com BOM" (o que o `Set-Content -Encoding UTF8` grava no Windows PowerShell 5.1) põe três bytes
invisíveis no começo, e o app lê esses bytes como parte da primeira linha. Não faz mal quando o arquivo começa
com um comentário, como os temas embutidos, mas se ele começar com `theme`, `palette` ou `colors`, essa linha
é ignorada.

Troque de tema com `F2`, pela paleta (`Ctrl+K` → "tema: …") ou em Configurações → Aparência.

Prefere clicar a digitar? O [criador de temas](https://rshacudevidro.github.io/larperCord/pt/theme-builder.html) do site
parte de qualquer tema embutido, edita cores, fontes e layout com prévia ao vivo, confere o contraste e entrega o `.kdl`.
Ele também pega as cores de um tema do BetterDiscord ou do Vencord. Os temas que outras pessoas fizeram estão na
[galeria da comunidade](https://rshacudevidro.github.io/larperCord/pt/community-themes.html), e
[Compartilhar seu tema](#compartilhar-seu-tema) explica como mandar o seu.

## Exemplo mínimo

```kdl
theme "meu-tema" description="Servidores embaixo, chat em cima." preview=classic
palette "wal"                      // usa as cores do pywal (opcional)

colors {
    accent "wal:4"
    surface "mix(wal:0, black, 0.2)"
}

layout {
    column {
        row flex=1 {
            channel-list width=240 bg=sidebar
            column flex=1 {
                messages flex=1
                composer height=46 inset-x=16 inset-y=4
            }
        }
        guild-bar height=60 orientation=horizontal
    }
}
```

## Nós de topo

| Nó | O que faz |
|---|---|
| `theme "nome" description=… author=… preview=…` | metadados. `preview` escolhe a miniatura nas configurações: `classic`, `glass`, `terminal`, `bubbles`, `zen`, `mirror`, `office`, `desktop` |
| `palette "wal"` ou `palette "#hex" …` | as 16 cores base (`wal:0` … `wal:15`). Sem isso, usa uma paleta padrão |
| `colors { token "expressão" … }` | sobrescreve tokens de cor (lista abaixo) |
| `roles "cor" …` | até 8 cores de cargo (nomes de usuário, ícones de servidor) |
| `fonts ui="Inter" mono="JetBrains Mono" size=16` | famílias e tamanho base. No Linux quem resolve é o fontconfig; no Windows, veja [Fontes no Windows](#fontes-no-windows) |
| `metrics radius=6 motion-style=spring motion-speed=1` | arredondamento padrão de linhas e botões, e o movimento da interface ([Movimento](#movimento)) |
| `window transparent=#true` | fundo da janela transparente. No Linux, o seu compositor (Hyprland, KDE…) pode desfocar o que está atrás. No Windows o app não pede desfoque ao sistema, então não tem blur |
| `styles { style "nome" … }` | estilos nomeados para usar com `style=nome` |
| `parts { part "nome:estado" … }` | os pedaços de dentro dos componentes, por estado ([Partes e estados](#partes-e-estados)) |
| `layout { … }` | a árvore da interface (um único filho na raiz) |
| `extends "classico"` | parte de outro tema e muda só o que for diferente ([detalhes](#partindo-de-outro-tema)) |
| `vars { nome valor … }` | valores usados como `$nome` ([detalhes](#variáveis)) |

`palette "wal"` lê as 16 cores do pywal em `~/.cache/wal/colors` (sempre dentro de `$HOME`, mesmo com
`XDG_CACHE_HOME` definido). No Linux o app também vigia esse arquivo, então o tema acompanha o seu wallpaper. No
Windows ele só procura lá quando a variável `HOME` existe (`%HOME%\.cache\wal\colors`; o pywal no Windows grava em
`%USERPROFILE%\.cache\wal`). Lá ele não vigia o arquivo: as cores novas aparecem na próxima vez que um arquivo de
tema for salvo ou o app abrir. Sem o arquivo, vale a paleta padrão. Para criar o `HOME` no Windows, no PowerShell:
`[Environment]::SetEnvironmentVariable('HOME', $env:USERPROFILE, 'User')`. Depois feche o larperCord (**Sair** no
menu do ícone da bandeja) e abra de novo pelo menu Iniciar.

### Movimento

`metrics motion-style=` escolhe como as coisas se movem no app inteiro: `spring` (o padrão) deixa o que anda ou
cresce passar do ponto uns 3% e voltar, `ease` assenta sem passar, e `none` desliga as animações, igual a
Configurações → Acessibilidade → Reduzir movimento. `motion-speed=` multiplica a velocidade de todas as
animações, de `0.5` (metade da rapidez) a `2` (o dobro). As duas aceitam `when=`, então um tema pode oferecer um modo mais calmo como
opção:

```kdl
options { option "calmo" label="Calmo" default=#false }
metrics motion-style=none when=calmo
```

As animações só rodam enquanto algo está mudando: quando nada se move, o app volta a dormir.

## Cores

Expressões aceitas em qualquer lugar que pede cor:

```
"#df68ad"   "#df68ad80"   "#fff"   "#fff8"
"wal:4"                    cor da paleta
"@surface"                 outro token (já definido)
"mix(a, b, 0.3)"           mistura
"alpha(a, 0.5)"            transparência
"lighten(a, 0.1)"  "darken(a, 0.2)"
white  black  transparent
```

Tokens: `bg` `rail` `sidebar` `surface` `elevated` `overlay` `text` `muted` `faint` `accent`
`accent-text` `border` `hover` `selected` `online` `idle` `dnd` `danger` `mention` `link`
`code-bg` `bubble-self` `bubble-self-text` `bubble-other` `shadow`.

## Estilos

```kdl
styles {
    style "card" bg="@surface" radius=18 border="@border" border-width=1.5 glow="@accent" shadow=16
}
```

`glow` é a cor da borda quando o mouse está em cima. `shadow` é o tamanho da sombra.
Para um fundo simples, sem estilo nomeado, use direto no nó: `bg=sidebar radius=12`
(`bg` no nó também aceita expressão: `bg="alpha(@accent, 0.4)"`).

Além disso, estilos **e nós do layout** podem ter as primitivas da seção
[Além do retângulo chapado](#além-do-retângulo-chapado): gradiente, padrão, grão, vinheta, sombra
interna, borda por lado.

## Layout

Contêineres: `row` (horizontal), `column` (vertical), `stack` (um sobre o outro).

| Propriedade | Efeito |
|---|---|
| `width=` / `height=` | tamanho fixo no eixo do pai |
| `flex=` | peso no espaço que sobra (padrão 1) |
| `gap=` `padding=` `padding-x=` `padding-y=` | espaçamentos (contêineres) |
| `inset-x=` `inset-y=` | margem interna de um componente |
| `max-width=` | limita a largura e centraliza |
| `hide-below=` | esconde quando a janela é mais estreita que isso |
| `hide-below-height=` | esconde quando a janela é mais baixa que isso |
| `only-below-height=` | só aparece quando a janela é mais baixa que isso (a versão compacta de um cabeçalho alto) |
| `show=#false` | esconde |
| `style=` / `bg=` `radius=` | fundo do nó |
| `font=mono` / `font=ui` / `font="Liberation Serif"` | fonte do componente: a mono, a da interface ou **qualquer família instalada** (no Windows, veja [Fontes no Windows](#fontes-no-windows)) |
| `c-<token>=cor` | sobrescreve um token de cor **neste nó e nos filhos** (ex.: `c-text="#fff"` numa barra lateral escura) |

O filho de uma `row` que tem `width=` fixo e contém `channel-list` ou `member-list` é ajustável: o app desenha uma alça de arrastar do lado que dá para o vizinho `flex` da row, e a largura escolhida pela pessoa soma com a que você definiu. Sem vizinho `flex`, não tem alça.

## Fontes no Windows

O Windows não tem fontconfig, então o nome da família funciona de outro jeito. O app só procura em `C:\Windows\Fonts`:

1. Primeiro, um arquivo com o nome da família em minúsculas, sem espaços, terminando em `.ttf`: `Segoe UI` →
   `segoeui.ttf`, `Georgia` → `georgia.ttf`, `Cascadia Code` → `cascadiacode.ttf` (Windows 11). Esse arquivo vale
   para todos os pesos, então negrito e itálico saem iguais ao normal.
2. Senão, a fonte do sistema do mesmo tipo, com negrito e itálico de verdade. Nomes com `mono`, `code`, `consol`,
   `courier` ou `term` viram Consolas (ou Courier New). Nomes com `serif`, `georgia`, `times`, `garamond` ou
   `playfair`, e sem `sans`, viram Georgia (ou Times New Roman). `DejaVu Sans` e `DejaVu Sans Mono` viram Segoe UI
   Symbol. O resto vira Segoe UI (ou Arial, depois Tahoma). O emoji vem da Segoe UI Emoji.

Por isso as fontes padrão, `Inter` e `JetBrains Mono`, aparecem como Segoe UI e Consolas, e `font="Liberation Serif"`
aparece como Georgia. Instalar uma fonte normalmente não muda isso. Os arquivos de fonte têm nomes como
`JetBrainsMono-Regular.ttf`, e fontes instaladas só para o seu usuário (o padrão do Windows, em
`%LOCALAPPDATA%\Microsoft\Windows\Fonts`) não são procuradas. Para um tema que fique bem nos dois sistemas, use
nomes de fonte que digam o que elas são (com `Mono` ou `Serif` no nome) e confira o tema com Segoe UI, Consolas e
Georgia.

## Componentes

| Componente | Propriedades |
|---|---|
| `guild-bar` | `variant=bar\|dock\|list` `icon-style=fill\|soft\|outline` `orientation=vertical\|horizontal` `shape=circle\|squircle\|square\|text` `size=48` `labels=#true` `home=#false` `indicators=#false` |
| `channel-list` | `variant=discord\|tree\|pills` `header=#false` |
| `user-panel` | `variant=discord\|tty` |
| `header` | `variant=discord\|minimal\|tty` `divider=#false` |
| `tabs` | `variant=pills\|underline\|tty` |
| `messages` | `variant=cozy\|irc\|bubbles` `avatar=circle\|squircle\|square\|none` `avatar-size=40` `spacing=16` `font-size=` `call-style=` `call-tint=0.22` ([tela da call](#a-tela-da-call)) |
| `composer` | `variant=box\|pill\|prompt` `typing=#false` |
| `member-list` | `variant=discord\|tty` |
| `status-bar` | `variant=pills\|tty\|plain` `items="conn ping ram frame voice spacer theme keys clock"` (também `me mic deaf`: seu status e os botões de mudo e ensurdecer com o menu de dispositivos, para layouts sem `user-panel`) |
| `label` | `text=` `size=` `weight=regular\|medium\|semibold\|bold` `color=token` `align=left\|center\|right`, mais [tipografia de display](#tipografia-de-display-no-label) |
| `shape` | círculo, anel, arco, retângulo arredondado, linha, caminho do SVG ([detalhes](#shape-e-rule)) |
| `rule` | régua lisa, tracejada, dupla, de jornal, com ornamento ([detalhes](#shape-e-rule)) |
| `starfield` `orbit` `aurora` `dunes` `topography` `radar` `rain` `matrix` `waves` `particles` | [fundos procedurais](#fundos-procedurais) (primeiro filho de um `stack`) |
| `wallpaper` | a imagem que o usuário escolheu nas Configurações, ou nada ([detalhes](#papel-de-parede)) |
| `window-controls` | os três botões da janela, que funcionam de verdade: fechar, minimizar, maximizar. `size=12` `gap=8` `color=` `color2=` `color3=` `align=` |
| `logo` | `variant=ascii\|wordmark` `size=` |
| `topbar` | barra superior (abas, busca, ajuda) |
| `crt` | `spacing=3` `strength=0.08` |
| `spacer` | espaço vazio |

Um nome que não existe aparece com uma borda vermelha e a linha do arquivo, pra facilitar.

### A tela da call

Clicar num canal de voz troca a conversa por uma grade com um quadro por pessoa, desenhada pelo componente `messages`, então ela segue o tema:

| Propriedade | Efeito |
|---|---|
| `call-style="card"` | um estilo nomeado para cada quadro: fundo, gradiente, borda, sombra, brilho, reflexo, grão. Sem ele, o quadro usa `elevated` com uma borda fina de `border` |
| `call-tint=0.22` | quanto da cor da foto de cada pessoa entra no fundo do quadro, de `0` (só o tema) a `1` |
| `avatar=` | o formato das fotos nos quadros, o mesmo das mensagens (`none` vira círculo ali) |

O nome e a atividade usam `text`, e trocam por branco ou quase preto quando a cor da foto deixa o `text` difícil de ler. O anel de quem fala usa `online`, e a barra de botões da call usa `bg`, `elevated`, `border` e os cantos do tema. Com `variant=irc`, a call vira uma lista em texto. Exemplo do `vidro.kdl`:

```kdl
messages flex=1 avatar=squircle call-style=card call-tint=0.16
```

## Partes e estados

Os componentes desenham os pedaços de dentro com os tokens do tema. Um bloco `parts` estiliza esses pedaços um por
um, e pode mudá-los em cada estado:

```kdl
parts {
    part "message.author" color="@accent" weight=bold
    part "message:hover" bg="@hover" radius=6
    part "message:mention" bg="alpha(@mention, 0.12)" bar="@mention"
    part "channel.item:selected" bg="@selected" color="@text" radius=4
    part "channel.item:unread" color="@text" weight=bold
    part "member.row:speaking" border="@online"
    part "composer.box" bg="@elevated" radius=12 border="@border"
}
```

Cada `part` diz o nome de um pedaço e, depois de `:`, os estados (`"channel.item:selected:hover"` só vale quando os
dois são verdade). O que a parte não diz é desenhado como o componente sempre desenha, então você só escreve o que quer
mudar. As cores aceitam as mesmas expressões de todo lugar e são calculadas com os tokens do momento: seguem o modo
claro/escuro, a cor de destaque escolhida nas Configurações, a cor do servidor e o `c-…` daquele pedaço do layout.
Como o `colors`, um bloco `parts` aceita `mode=`, `when=` e `unless=`, e um tema pode ter vários.

Para descobrir o nome de um pedaço, abra o Inspetor (`F12`), escolha ele na tela e veja **Parte do tema** na seção
Tema: aparece o nome com os estados que ele tem agora, pronto para colar (`channel.item:hover:selected`).
O [`community/studio-ink.kdl`](community/studio-ink.kdl) usa quase toda a lista abaixo.

| Parte | Estados | Propriedades | O que é |
|---|---|---|---|
| `message` | `self` `hover` `mention` | `bg` `border` `border-width` `radius` `bar` `bar-width` `opacity` | a linha inteira de uma mensagem, atrás da foto, do nome e do texto |
| `message.author` | `self` `hover` `mention` | `color` `weight` | o nome de quem escreveu (a coluna do apelido no irc) |
| `message.time` | `self` `hover` `mention` | `color` | o horário da mensagem |
| `message.body` | `self` `hover` `mention` | `color` | o texto da mensagem |
| `message.reply` | `self` `hover` `mention` | `color` | a linha que cita a mensagem respondida |
| `channel.item` | `muted` `hover` `unread` `mention` `selected` | `bg` `color` `border` `border-width` `radius` `bar` `bar-width` `opacity` `weight` | a linha de um canal de servidor; `color` e `weight` são do nome |
| `channel.category` | `hover` | `bg` `color` `border` `border-width` `radius` `weight` | o título de uma categoria na lista de canais |
| `channel.unread` | | `color` | o sinal de não lida na linha do canal |
| `channel.badge` | | `bg` `color` | a contagem de menções não lidas na linha do canal |
| `channel.voice-member` | `self` `hover` `speaking` | `bg` `color` `border` `border-width` `radius` `weight` | quem está num canal de voz, na lista embaixo dele |
| `member.row` | `self` `offline` `hover` `speaking` | `bg` `border` `border-width` `radius` `bar` `bar-width` `opacity` | uma linha da lista de membros |
| `member.name` | `self` `offline` `hover` `speaking` | `color` `weight` | o nome numa linha de membro |
| `member.role-header` | | `color` `weight` | o título de um grupo da lista de membros (ONLINE — 3) |
| `composer.box` | | `bg` `border` `border-width` `radius` | a caixa de mensagem |
| `composer.placeholder` | | `color` `weight` | a dica na caixa de mensagem vazia |
| `composer.counter` | | `color` `weight` | a contagem de caracteres em cima da caixa perto do limite (passou dele, sempre a cor de perigo) |
| `composer.toolbar` | `hover` | `bg` `color` `border` `border-width` `radius` | a barra de formatação em cima do texto selecionado na caixa; color é a tinta dos botões, hover o botão sob o mouse |
| `member.platform` | | `color` `opacity` | os ícones de onde a pessoa está conectada (computador, celular, navegador, console) ao lado do nome; `opacity=0` esconde |
| `member.count` | | `color` `opacity` `weight` | quantos online e quantos membros ao todo, no topo da lista de membros de um servidor |
| `channel.typing` | | `color` `opacity` | os pontinhos na linha de um canal ou DM enquanto outra pessoa digita ali |
| `channel.draft` | | `color` `opacity` | o lápis na linha de um canal, thread ou DM com texto não enviado na caixa; `opacity=0` esconde |
| `guild-bar.counter` | `hover` | `color` `opacity` `weight` | os contadores de amigos online e de servidores embaixo do botão das mensagens diretas |
| `profile.theme` | | `border` `border-width` `radius` `opacity` | o tema de duas cores do Nitro no cartão e no perfil grande; `opacity` é o quanto das cores do perfil aparece (0 deixa o visual do app), `border` troca a moldura nas cores cruas do perfil |
| `member.nameplate` | `self` `offline` `hover` | `opacity` `radius` | a arte da plaquinha atrás do nome na lista de membros e na de DMs; `opacity=0` esconde |
| `name.style` | `hover` | `opacity` | o estilo do nome do Nitro (fonte, cores e efeito); `opacity` é a força das cores e do efeito, 0 desenha os nomes sem estilo |
| `name.tag` | `hover` | `bg` `color` `border` `border-width` `radius` `opacity` | a tag do servidor ao lado do nome no chat, na lista de membros e nos perfis; `opacity=0` esconde |
| `popup` | | `bg` `border` `border-width` `radius` | a caixa de todo popup, diálogo e menu (o mixer, a mesa de som, a caixa de entrada, o menu do botão direito); `radius=0` deixa os cantos retos |
| `popup.header` | | `bg` `color` `border` `border-width` `weight` | o topo de um popup: `color` e `weight` são os do título, `border` a linha embaixo dele, `bg` uma faixa atrás |
| `popup.icon` | | `bg` `color` `radius` `opacity` | o ícone pequeno ao lado do título: `bg` é o quadradinho atrás, `color` o desenho; `opacity=0` esconde |
| `popup.close` | `hover` | `bg` `color` `radius` | o botão de fechar no canto do popup; `bg` aparece com o mouse em cima |
| `popup.footer` | | `bg` `border` `border-width` | a faixa de baixo de um diálogo com os botões; `border` é a linha em cima dela |
| `popup.button` | `hover` | `bg` `color` `border` `border-width` `radius` `weight` | o botão principal de um diálogo (Salvar, Criar, Enviar); os outros continuam discretos |
| `guild-bar.dm` | `hover` | `border` `border-width` `opacity` | uma DM ou grupo não lido embaixo do botão das mensagens diretas (a foto e o número); `opacity=0` esconde, `border` põe um anel em volta de cada foto |

Toda parte funciona em todas as variantes do componente dela (`messages`: cozy, irc, bubbles; `channel-list`: discord,
tree, pills; `member-list`: discord, tty; `composer`: box, pill, prompt), com estes detalhes:

- `message`: com `variant=bubbles` a linha é a faixa inteira atrás do balão; o balão continua com os tokens
  `bubble-self` e `bubble-other`. `bar` fica do lado em que o texto começa: à direita numa mensagem que começa numa
  escrita da direita para a esquerda (árabe, hebraico). Sem um `bg` próprio, a mensagem que chama você continua com o
  destaque do app, e o `radius` arredonda ele também.
- `message.author`: nas bolhas, as suas mensagens não têm nome. No irc, a coluna do apelido mantém a largura.
- `message.time`: ao lado do nome e, com o mouse em cima de uma linha que continua o grupo, junto da foto (cozy);
  `[hh:mm]` (irc); do lado do balão, com o mouse em cima dele (bubbles).
- `message.body`: a cor base do texto. Links, menções, código e citações mantêm as cores deles, as linhas de sistema
  continuam `muted` e a mensagem ainda sendo enviada continua meio transparente.
- `message.reply`: o texto citado (o nome continua na cor do cargo); com o mouse em cima, vira `text`.
- `channel.item`: só as linhas dos canais de um servidor, não a lista de DMs nem as threads. Com `variant=tree` a linha
  inteira (`├ # nome`) fica com o `color`. `bar` é uma faixa reta: nas linhas redondas (`pills`), use um `radius`
  pequeno. Sem a parte, a linha escolhida tem um fundo só, que desliza da linha de antes até a nova (Configurações →
  Animações → Seleção); uma regra `:selected` com `bg`, `border` ou `bar` desenha a escolha do jeito dela, e cada
  linha esmaece o seu fundo.
- `channel.unread`: a pílula na beirada (discord), a bolinha (pills) ou o `●` (tree).
- `channel.badge`: com `variant=tree` a contagem é só texto, `(3)`, na cor do `bg`.
- `channel.voice-member`: `border` contorna a linha; o anel verde na foto de quem fala continua.
- `composer.box`: com `variant=prompt`, `bg` preenche a linha e `border` fica no lugar do fio de cima. O texto que você
  digita continua `text`.
- `composer.placeholder`: box e pill (o prompt mostra o prompt, não uma dica).
- `composer.counter`: aparece de 80% do limite da conta em diante (2000 caracteres, 4000 com o Nitro); de 95% fica
  `idle` e, passou do limite, `danger`, diga a parte o que disser.
- `composer.toolbar`: `bg`, `border` e `radius` são os da barra; `color` é a tinta dos botões. Com `:hover`, `bg` é o
  botão sob o mouse e `color` a tinta dele.
- `member.platform`: na lista de membros (discord e tty), na lista de DMs, no painel de perfil de uma DM e embaixo da
  foto nos perfis. Sem `color`, os ícones ficam na cor do status da pessoa.
- `member.count`: só a lista de membros de um servidor (o grupo mostra o título dele).
- `channel.typing`: os canais do servidor e a lista de DMs, em todas as variantes de `channel-list`.
- `channel.draft`: os canais do servidor, as threads e a lista de DMs, em todas as variantes de `channel-list`; a conversa aberta mostra o texto na caixa no lugar dele.
- `guild-bar.counter`: o `guild-bar` na barra vertical e com `variant=list`; a bolinha verde dos amigos continua com o
  token `online`. Configurações → Aparência → "Contadores na barra de servidores" desliga para todo mundo.
- `guild-bar.dm`: as fotos ficam empilhadas embaixo do botão na barra vertical (até 5), logo depois dele na barra
  horizontal (até 3) e uma linha cada com `variant=list`; com `shape=text` viram abas (`@nome(2)`). O número vermelho
  no próprio botão das mensagens diretas (o total) continua mesmo com `opacity=0`.
- `profile.theme`: o cartão de perfil, o perfil grande e a prévia em Configurações → Minha conta. O texto, os painéis e
  os botões de dentro seguem as cores do perfil (sempre legíveis nas duas pontas do degradê); `opacity=0.5` fica no
  meio do caminho com as cores do app. `border-width` é a moldura (4 quando não diz).
- `member.nameplate`: a arte fica à direita, na altura da linha, sobre a cor da paleta; com o mouse na linha toca a
  versão animada (nunca com "Reduzir movimento"). Quem está offline aparece mais apagado.
- `name.style`: os perfis mostram sempre as cores e o efeito; o chat, a lista de membros e a de DMs mostram a fonte e,
  com o mouse na linha, as cores e o efeito, como no Discord. Os efeitos que o ImGui não desenha igual (neon, toon,
  pop, brilho, prisma, gummy) são aproximações, e a fonte que não está instalada usa a mais parecida do app.
- `name.tag`: `bg` e `color` são os da pílula; num perfil com tema ela pega as cores do perfil.
- `popup` e as outras: sem elas a caixa é `overlay` com `border`, uma `shadow` suave e cantos um pouco mais redondos que os do `metrics radius=`. O popup aberto por um botão aponta para ele com uma setinha nas cores da caixa. Quando `fonts ui=` é a mesma família do `mono=` (os temas de terminal), os popups ficam como numa interface de texto: cantos retos, sombra dura, `[x]` para fechar e botões `[ OK ]`, sem o quadradinho do ícone.

### Estados

Do mais fraco para o mais forte:

`self` < `muted` < `offline` < `hover` < `unread` < `mention` < `selected` < `speaking`

| Estado | Quando |
|---|---|
| `self` | a sua mensagem, ou a sua linha numa lista |
| `muted` | um canal que você silenciou (ou que não pode abrir) |
| `offline` | um membro que está offline |
| `hover` | o mouse está em cima |
| `unread` | um canal com mensagens não lidas (não quando silenciado) |
| `mention` | uma mensagem que chama você, ou um canal com menções não lidas |
| `selected` | o canal aberto |
| `speaking` | alguém falando na call em que você está |

Quando um pedaço está em vários estados ao mesmo tempo, cada propriedade vem do estado mais forte que fala dela, e o
resto vem da parte sem estado. Uma regra com vários estados (`channel.item:selected:hover`) só vale com todos eles, e
vem depois das regras do seu estado mais forte sozinho. Duas regras com os mesmos estados: vale a de baixo.

### Propriedades

| Propriedade | Valor | O que faz |
|---|---|---|
| `bg` | cor | fundo (no lugar do próprio do app naquele estado) |
| `color` | cor | cor do texto |
| `border` | cor | borda em volta |
| `border-width` | número, de 0,5 a 8 | espessura da borda em pixels (1 quando não tem) |
| `radius` | número, de 0 a 64 | arredondamento do fundo e da borda (o do componente quando não tem) |
| `bar` | cor | uma faixa ao longo do lado em que o texto começa |
| `bar-width` | número, de 1 a 16 | espessura da faixa em pixels (3 quando não tem) |
| `opacity` | número, de 0 a 1 | opacidade de tudo o que é desenhado na parte |
| `weight` | `regular` `medium` `semibold` `bold` `italic` | peso da fonte (no Windows, uma fonte achada pelo nome do arquivo tem um peso só: [Fontes no Windows](#fontes-no-windows)) |

Números fora da faixa são trazidos para dentro dela. Não existe `padding`: as linhas mantêm o tamanho, então o clique
cai onde sempre caiu. Parte, estado ou propriedade que não existem, um estado que a parte não tem (`member.row:unread`)
e uma cor inválida são erros: o aviso mostra `arquivo:linha` e o tema anterior continua valendo.

Custo: o bloco é resolvido uma vez, ao carregar o tema, numa tabela com cada parte em cada combinação de estados;
desenhar um pedaço é uma consulta nela. Um tema sem `parts` não passa por nada disso.

## Além do retângulo chapado

Tudo aqui é opcional, vale num `style "…"` ou direto num nó do layout, e as cores são expressões
(`"alpha(@accent, 0.4)"`, ou só o nome do token). Elas são avaliadas com os tokens do momento, então
acompanham o modo claro/escuro, a cor de destaque escolhida e os `c-…` do pedaço do layout.

```kdl
styles {
    style "painel" radius=10 \
        gradient="alpha(@elevated, 0.9) alpha(@surface, 0.75)" gradient-angle=90 \
        pattern=dots pattern-color="alpha(@text, 0.05)" pattern-size=16 pattern-width=1 \
        grain="alpha(@text, 0.04)" vignette="alpha(black, 0.3)" vignette-size=0.55 \
        inner-shadow="alpha(black, 0.2)" inner-shadow-size=14 \
        border-gradient="@accent transparent @border" border-gradient-angle=70 border-width=1 \
        border-bottom="@border" border-bottom-width=2 \
        hover-bg="alpha(@accent, 0.05)"
}
layout { column gradient="@bg @rail" grain="alpha(@text, 0.05)" { … } }
```

| Propriedade | O que faz |
|---|---|
| `gradient="a b"` ou `"a b c"` | gradiente de 2 ou 3 cores (separadas por espaço) |
| `gradient-angle=90` | graus: `0` da esquerda para a direita, `90` de cima para baixo (padrão) |
| `pattern=dots\|lines\|grid\|diagonal` | padrão repetido; pede `pattern-color` |
| `pattern-size=16` `pattern-width=1` | distância entre repetições e espessura do traço (ou raio do ponto) |
| `grain=cor` | grão: ruído fino, tingido por essa cor |
| `vignette=cor` `vignette-size=0.55` | escurece (ou tinge) as bordas; `size` é onde começa, de 0 (centro) a 1 (cantos) |
| `inner-shadow=cor` `inner-shadow-size=14` | sombra para dentro |
| `border-gradient="a b c"` `border-gradient-angle=` `border-width=` | borda em gradiente |
| `border-top=cor` `border-right=` `border-bottom=` `border-left=` | borda só naquele lado |
| `border-top-width=2` (idem para os outros lados) | espessura daquele lado (padrão: `border-width`, ou 1) |
| `hover-bg=cor` | fundo por cima quando o mouse está em cima, com transição |
| `drop-shadow=cor` `drop-shadow-size=32` `drop-shadow-y=10` | sombra macia e **oca**: não escurece o que está embaixo de um painel translúcido (o `shadow=` antigo escurece) |
| `corners=left\|right\|top\|bottom` | quais cantos o preenchimento arredonda: uma janela de dois painéis lado a lado |
| `border=cor` | borda inteira, para usar direto num nó (nos estilos, ela já existe) |

Custo: gradiente de 2 cores são só vértices. Grão, padrão, vinheta e gradiente de 3 cores são texturas
minúsculas geradas **uma vez** e repetidas: um quad por quadro, nada de ruído recalculado. Tema que não
usa nada disso não passa por esse código.

Grão muito forte no escuro atrapalha mais do que no claro. Quando o valor precisa mudar com o modo,
use estilos separados: `styles mode=light { style "pagina" grain="alpha(@text, 0.07)" }` e
`styles mode=dark { style "pagina" grain="alpha(@text, 0.025)" }`. Um nó também pode aparecer só num
modo: `when=modo-claro`, `when=modo-escuro`.

## Tipografia de display no `label`

```kdl
// Tracking de verdade: nada de "O R B I T A L" com espaços.
label text="ORBITAL" tracking=8 size=15 weight=bold font=mono

// Runs: cor, peso, tamanho e fonte diferentes na mesma linha, na mesma linha de base.
label height=38 size=9 color=muted font=mono span-gap=9 {
    span "01" size=18 color=accent
    span "CANAIS" en="CHANNELS" tracking=3
}

// Efeitos.
label text="larperCord" size=40 shadow="alpha(black, 0.5)" shadow-x=2 shadow-y=2
label text="larperCord" size=40 shadow="alpha(@accent, 0.4)" shadow-blur=3   // brilho
label text="larperCord" size=40 color=bg outline=accent outline-width=2
label text="larperCord" size=40 text-gradient="@text @accent" text-gradient-angle=0
```

| Propriedade | O que faz |
|---|---|
| `tracking=` | espaço extra entre as letras, em pixels (pode ser negativo) |
| `color=` | também aceita expressão: `color="alpha(@text, 0.7)"` |
| `text-en=` (`en=` no `span`) | versão em inglês do texto |
| `span "texto"` | um pedaço da linha; `size` `weight` `color` `font` `tracking` herdam do `label` |
| `span-gap=` | espaço entre os spans |
| `shadow=cor` `shadow-x=` `shadow-y=` `shadow-blur=` | sombra; com `blur` vira um halo macio |
| `outline=cor` `outline-width=` | contorno |
| `text-gradient="a b"` `text-gradient-angle=` | gradiente no texto (padrão: horizontal) |

O `label` sem nada disso continua igual e no mesmo caminho de sempre. Efeitos desenham o texto mais
vezes: guarde para títulos e wordmarks.

## `shape` e `rule`

Formas e réguas desenhadas de verdade, em vez de caracteres Unicode. Empilhe num `stack` para compor.

```kdl
stack width=28 {
    shape kind=ring size=22 thickness=1 color="alpha(@accent, 0.35)"
    shape kind=arc size=22 thickness=1.6 start=-150 sweep=250 color=accent dot="@text" dot-size=2.4
    shape kind=circle size=6 color=accent
}
shape kind=rounded radius=6 color=accent fill="alpha(@accent, 0.1)" thickness=1
shape kind=line angle=30 thickness=2 color=border
shape kind=path width=28 viewbox="0 0 24 24" fill=accent d="M12 2 L22 20 H2 Z"

rule height=1 color=border
rule height=1 kind=dashed dash=3 gap=3 color="alpha(@accent, 0.45)"
rule height=7 kind=oxford color=text                                 // fio grosso sobre fio fino
rule height=11 kind=double color=text ornament=star ornament-color=accent ornament-size=11
rule height=20 ornament-text="§" ornament-size=16 font="Liberation Serif"
rule width=1 vertical=#true color=border
rule height=1 fade=#true color=accent                                // some nas pontas
```

| `shape` | |
|---|---|
| `kind=` | `circle` `ring` `arc` `rounded` `line` `path` |
| `color=` `thickness=` | cor e espessura do traço |
| `size=` | diâmetro (padrão: o menor lado do nó); em `line`, o comprimento; em `path`, o lado do quadrado onde a `viewbox` cabe (padrão: o nó inteiro) |
| `fill=` | preenchimento de `ring`, `rounded` e `path` |
| `start=` `sweep=` | início e abertura do `arc`, em graus |
| `dot=cor` `dot-size=` | um ponto na ponta do `arc` |
| `radius=` | cantos do `rounded` |
| `angle=` | inclinação da `line`, em graus |
| `align=left\|center\|right` `offset-x=` `offset-y=` | posição dentro do nó |
| `d=` | o `path`: os dados de caminho do SVG (abaixo) |
| `viewbox="x y l a"` | o pedaço das coordenadas do caminho que cabe no nó, sem deformar (padrão: a caixa do próprio caminho) |
| `fill-rule=nonzero\|evenodd` | que partes de um `path` que se cruza ou tem buracos são preenchidas (padrão `nonzero`) |

### `shape kind=path`

Ícones e ornamentos em vetor, com os dados de caminho de um arquivo SVG:

```kdl
// Um anel com buraco: dois círculos, o de dentro recortado pelo evenodd.
shape kind=path size=20 viewbox="0 0 24 24" fill=accent fill-rule=evenodd \
    d="M12 1 A11 11 0 1 1 12 23 A11 11 0 1 1 12 1 Z M12 6 A6 6 0 1 0 12 18 A6 6 0 1 0 12 6 Z"
// Só o contorno: sem `fill`, o caminho é traçado com `color` (o destaque, por padrão).
shape kind=path height=24 viewbox="0 0 24 24" thickness=1.5 color=muted d="M3 12 C 8 4, 16 20, 21 12"
```

Os comandos são os do SVG: `M` move, `L` reta, `H` reta horizontal e `V` vertical, `C` e `S` curvas cúbicas,
`Q` e `T` curvas quadráticas, `A` arco de elipse e `Z` fecha. Letra maiúscula usa coordenadas absolutas, e
minúscula, relativas ao ponto atual. Os números podem vir separados por espaço ou vírgula (`M10,10 l5-5`). Sem
`fill`, o caminho é traçado; com `fill`, é preenchido, e também traçado quando o nó tem `color`.

O caminho é lido uma vez, ao carregar o tema, e vira retas com precisão para continuar liso em 2048 pixels.
O preenchimento vira uma máscara feita uma vez para cada tamanho. Um caminho aceita até 1024 comandos e 4096
pontos depois de achatar as curvas. Um erro para o tema com a linha do `shape` e o caractere de `d` onde está o
problema.

| `rule` | |
|---|---|
| `kind=` | `solid` `dashed` `dotted` `double` `oxford` |
| `color=` `thickness=` | cor e espessura |
| `dash=` `gap=` | tamanho do traço e do vão em `dashed` |
| `vertical=#true` | de cima para baixo (dê um `width=` ao nó) |
| `fade=#true` | some nas duas pontas |
| `ornament=` | `diamond` `dot` `ring` `star`, no meio da régua |
| `ornament-text=` | um caractere no meio, em vez da forma (usa o `font=` do nó) |
| `ornament-color=` `ornament-size=` `ornament-gap=` | cor, tamanho e o vão da régua em volta |

## Fundos procedurais

Vão como primeiro filho de um `stack`, atrás de todo o resto. São **parados por padrão**: gerados uma
vez, ficam numa textura, e um tema parado não acorda o app.

```kdl
layout {
    stack {
        starfield color="alpha(@muted, 0.75)" color2="alpha(@accent, 0.8)" density=1.1
        orbit center-x=0.73 center-y=0.4 rings=7 color="alpha(@accent, 0.4)" color2=accent
        column { … painéis … }
    }
}
```

| Componente | Cores | Propriedades |
|---|---|---|
| `starfield` | `color` estrelas de longe, `color2` as de perto | `density=1` |
| `orbit` | `color` as órbitas, `color2` as luas | `center-x=0.7` `center-y=0.35` `rings=6` |
| `aurora` | `color` e `color2`, uma para cada cortina | |
| `dunes` | `color`, `color2`, `color3`: colinas de trás para a frente (o céu é o `gradient` do nó em volta) | |
| `topography` | `color` | `levels=14` (quantas curvas de nível) |
| `radar` | `color` anéis, `color2` a varredura | `center-x=0.5` `center-y=0.5` `rings=5` |
| `rain` | `color` as gotas de longe, `color2` as de perto | `density=1` `angle=10` (a inclinação do vento, de -45 a 45 graus) |
| `matrix` | `color` os rastros, `color2` a cabeça clara de cada coluna | `density=1` |
| `waves` | `color` as ondas, `color2` as cristas | `lines=9` (de 2 a 24) |
| `particles` | `color` a poeira fina, `color2` os discos grandes e desfocados | `density=1` |

Todos aceitam `seed=` (outro desenho), e todos menos `topography` aceitam movimento:
`motion=#true`, ou melhor `motion="$opcao"`, para o usuário escolher, e `motion-fps=10` (no máximo 15).
O movimento só desloca a textura ou redesenha uma peça pequena, e para sozinho com "Reduzir movimento" e
com a janela minimizada ou fora de foco.

A máscara é só forma: a cor vem na hora de desenhar. Trocar de modo ou de cor de destaque não gera nada
de novo. Só `orbit` e `radar` dependem do tamanho, e são refeitos uma vez quando a janela para de mudar.
Os caracteres do `matrix` são desenhados pelo app (algarismos e traços de katakana), então não dependem de
fonte nenhuma. Em movimento, as colunas dele caem em quatro velocidades.

**Contraste primeiro.** Texto nunca fica direto sobre um fundo forte: ponha um painel translúcido no
meio (`gradient="alpha(@surface, 0.9) alpha(@surface, 0.76)"`) e confira nos dois modos. Use cores
derivadas de tokens: `@muted` no escuro são estrelas claras, e no claro viram tinta sobre papel.

## Papel de parede

A imagem vem **só** do computador de quem usa: Configurações → Aparência → **Papel de parede** →
**Escolher imagem…** (PNG, JPEG, WebP ou BMP, até 8192 pixels de lado). O caminho fica no `settings.kdl` e a
imagem nunca sai do computador. Um tema não aponta para arquivo nem endereço: `src=` num `wallpaper` é erro.
**Remover** tira a imagem, **Escurecer** a escurece em direção ao `bg` do tema, e **Ajuste** escolhe como ela
ocupa o espaço: **Do tema** (o `fit=` do nó, ou `cover` num tema sem ele), **Preencher** (`cover`), **Inteira**
(`contain`), **Repetir** (`tile`) ou **Centro** (`center`). Os dois ficam no `settings.kdl` (`wallpaper_dim`,
`wallpaper_fit`).

O tema diz onde a imagem vai com um nó `wallpaper`, primeiro filho de um `stack`, como os fundos procedurais.
Sem imagem escolhida, ele não desenha nada e o tema fica como sempre foi:

```kdl
layout {
    stack gradient="@bg @rail" {
        wallpaper fit=cover dim=0.35 blur=6
        row { … painéis translúcidos … }
    }
}
```

| Propriedade | O que faz |
|---|---|
| `fit=cover\|contain\|tile\|center` | `cover` preenche o nó e corta o que sobra (padrão); `contain` mostra a imagem inteira; `tile` repete no tamanho dela; `center` põe no meio, no tamanho dela. O **Ajuste** do usuário vale mais, menos em **Do tema** |
| `dim=0` | quanto escurece em direção ao `bg`, de 0 a 1. É o mínimo do tema: o **Escurecer** do usuário só escurece mais |
| `blur=0` | raio do desfoque, em pixels. Feito uma vez, numa cópia pequena da imagem, nunca por quadro |
| `opacity=1` | opacidade da imagem (o que está atrás do nó aparece) |
| `radius=0` | cantos arredondados |

**Temas sem `wallpaper`**, como os que vêm junto, também funcionam com imagem: ela vai atrás do layout inteiro e
os fundos dos nós do layout ficam translúcidos, só até onde `text` continua com contraste de 7:1 e `muted` de
4,5:1 (ou o que eles tinham sem imagem) sobre a parte mais clara e a mais escura da imagem. Quando nem o painel
opaco basta, a imagem escurece mais. O fundo procedural do tema sai da frente enquanto houver imagem. Para um
tema nunca mostrar a imagem do usuário, ponha um `wallpaper show=#false`.

A imagem é lida em segundo plano, reduzida ao tamanho que cobre a janela (a original em tamanho cheio não fica
na memória) e desenhada como uma textura parada: não pede quadro nenhum. Quando a janela cresce além do tamanho
carregado, ela é lida de novo, uma vez.

## Claro e escuro

Todo tema tem as duas versões. Blocos com `mode=` só valem num dos modos:

```kdl
colors mode=dark  { bg "#0b0906"; text "#ffcf73" }
colors mode=light { bg "#f4efe2"; text "#2e2412" }
roles mode=light "#7a4a00" "#9c3f10"
```

Sem `mode=`, o bloco vale nos dois. Se o tema não definir o claro, ele é derivado da paleta
(papel quase branco, tinta escura e destaque escurecido). No layout, `cl-<token>` e `cd-<token>`
sobrescrevem uma cor só no claro ou só no escuro. O usuário escolhe em Configurações → Aparência
(Escuro / Claro / Seguir o sistema), ou pela linha de comando: `--mode claro`.

## Opções do tema

Um tema pode oferecer chaves de liga/desliga, que aparecem em Configurações → Aparência:

```kdl
options {
    option "crt" label="Efeito CRT" description="Linhas de varredura…" default=#true
    option "verde" label="Fósforo verde" default=#false
}
```

Formas de usar as opções:

| Onde | Como |
|---|---|
| esconder/mostrar um nó | `crt when=crt`, `tabs unless=compacto` |
| propriedade booleana | `banner="$banner"`, `typing="$!digitando"` (o `!` inverte) |
| bloco de cores, cargos, estilos | `colors mode=dark when=verde { … }` |
| estilo | `style "card" sheen="$brilho"` |

As escolhas ficam salvas por tema no `settings.kdl`: `~/.config/larpercord/settings.kdl` no Linux,
`%APPDATA%\larpercord\settings.kdl` no Windows.

## Cores personalizadas (sem editar o `.kdl`)

Em **Configurações → Aparência → Cores do tema** você pode trocar qualquer token de cor
(`bg`, `sidebar`, `text`, `accent`, `link`, `bubble-self`…) e as oito cores de cargo por um
hex livre. Vale só para o **tema atual e o modo atual** (escuro ou claro), e tem prioridade
sobre a “Cor de destaque” global.

- `#RRGGBB` para cor opaca; `#RRGGBBAA` para cor com transparência.
- Clique num item da grade, cole o hex e aperte Enter.
- “Limpar esta cor” volta aquele item ao tema; “Restaurar tema” apaga as escolhas do tema.
- As escolhas ficam em `settings.kdl` como `theme-colors "nome" mode=dark accent="#…"`,
  então não alteram o arquivo do tema.
- Trechos que usam `c-…` fixo no layout (alguns temas usam para manter contraste) continuam
  com a cor do arquivo; para mudar esses, edite o `.kdl`.

### Em inglês

A interface tem português e inglês. Para o seu tema aparecer bem nos dois, ponha a versão em
inglês ao lado: `label-en=` e `description-en=` nas opções, e `description-en=` no nó `theme`.
Sem elas, aparece o texto em português.

```kdl
theme "meu-tema" description="Servidores embaixo." description-en="Servers at the bottom."
options {
    option "crt" label="Efeito CRT" label-en="CRT effect" description="Linhas de varredura" description-en="Scanlines"
}
```

## Recursos exclusivos

| Componente / propriedade | O que faz | Usado em |
|---|---|---|
| `channel-list banner=#true` | banner colorido com o nome do servidor | classico |
| `style … sheen=#true` | reflexo de vidro no topo do cartão | vidro |
| `crt` | linhas de varredura + vinheta, por cima de tudo (use num `stack`) | terminal, subsolo |
| `logo variant=ascii\|wordmark` | logo do app em ASCII ou em texto | terminal, subsolo, escritorio |
| `messages ruled=#true margin-line=#true` | folha pautada e margem vermelha | papel |
| `messages ticks=#true typing-bubble=#true` | "Entregue ✓✓" e balão de digitando | bolhas |
| `autohide=#true` (qualquer nó) | o componente some até o mouse chegar perto | zen |
| `guild-bar variant=bar orientation=horizontal` | faixa horizontal de servidores no rodapé, sem zoom nos ícones | orbital |
| `topbar` | voltar/avançar entre abas, busca e ajuda | escritorio, editorial (opcional no orbital) |
| `starfield` `orbit`, wordmark com `tracking`, painéis translúcidos | console no meio das estrelas; no claro, carta celeste | orbital |
| `grain`, `rule kind=oxford`, `label` com `span` | papel com grão, masthead, fios de jornal | editorial |
| `aurora`, `border-gradient`, `grain` | luz por trás do vidro fosco | vidro |
| `pattern=grid`, `radar`, `topography` | retícula de osciloscópio; radar e mapa opcionais | terminal |
| `dunes`, `window-controls`, `corners`, `drop-shadow`, `guild-bar variant=dock` | mesa de trabalho com janela flutuante, barra lateral translúcida e Dock | cupertino |
| `topography`, `pattern=diagonal`, `shadow-x` | mapa de túneis, fita de perigo, letreiro com aberração cromática | subsolo |
| `shape kind=arc`, `topography`, `grain` | enso e areia rastelada | zen |
| `shape kind=ring`, `pattern=dots`, `rule kind=oxford`, `ornament-text` | furos de fichário, página pontilhada, índice | papel |
| `aurora`, `pattern=dots`, `drop-shadow` | cartões flutuando sobre um fundo colorido | bolhas |

## Os temas que vêm junto

- [`classico.kdl`](classico.kdl): o layout familiar
- [`vidro.kdl`](vidro.kdl): cartões translúcidos com blur do compositor
- [`terminal.kdl`](terminal.kdl): tmux + IRC em fósforo âmbar
- [`subsolo.kdl`](subsolo.kdl): terminal de hacking underground, verde ácido, ultravioleta e scanlines
- [`orbital.kdl`](orbital.kdl): console de bordo entre as estrelas, com sistemas numerados, prompt de comando e faixa de servidores no rodapé
- [`editorial.kdl`](editorial.kdl): revista impressa em papel com grão, masthead em serifa entre réguas e índice à direita
- [`bolhas.kdl`](bolhas.kdl): claro, com balões de conversa
- [`zen.kdl`](zen.kdl): uma coluna central e mais nada
- [`papel.kdl`](papel.kdl): serifado e espelhado
- [`escritorio.kdl`](escritorio.kdl): estilo Slack, mostra o `c-…` e o `variant=list`
- [`cupertino.kdl`](cupertino.kdl): mesa de trabalho estilo Mac, com papel de parede, janela flutuante, semáforo e Dock

Os testes (`zig build test`) carregam todos os temas embutidos e montam o layout de cada um.
Para compartilhar um tema seu, mande para a galeria da comunidade (próxima seção).

## Partindo de outro tema

`extends` parte de outro tema e muda só o que for diferente. A base pode ser um tema que vem junto ou outro arquivo
da sua pasta de temas, pelo nome:

```kdl
theme "classico-rosa" description="Classico com destaque rosa."
extends "classico"
colors { accent "#e0218a" }
```

Isso é um tema inteiro: o layout, os estilos, as fontes e as outras cores vêm do `classico`. Como os dois arquivos se
juntam:

| Nó | Regra |
|---|---|
| `theme` | nome, descrições, autor e licença são do tema; o `preview` da base fica se o tema não disser outro |
| `palette`, `roles`, `layout` | os do tema trocam os da base inteiros (se o tema tiver) |
| `colors` | token por token: os do tema vencem, os outros ficam |
| `fonts`, `metrics`, `window` | propriedade por propriedade |
| `styles` | estilo por estilo, e dentro de um estilo propriedade por propriedade: `style "card" radius=4` mantém o fundo e a borda da base |
| `options` | opção por opção: uma opção com o mesmo nome troca a da base, no mesmo lugar |
| `vars` | variável por variável (próxima seção) |

`mode=` e `when=` nos blocos da base continuam valendo. Os estilos da base são lidos depois de todos os blocos `colors`,
então um estilo da base que usa `@accent` segue o destaque que o tema escolher.

Uma base pode estender outra, até 4 níveis. Um tema pode estender um tema com o próprio nome: `classico.kdl` na sua
pasta com `extends "classico"` parte do que vem junto (um nome que já está na corrente leva ao próximo tema com esse
nome). Uma base que não existe, ou um laço (`a` estende `b`, que estende `a`), é erro com a linha.

Ao salvar a base, os temas que estendem ela recarregam também, se ela estiver numa pasta que o app vigia (a mesma
pasta do tema, normalmente).

## Variáveis

`vars` dá nome a valores. Use com `$nome` em qualquer propriedade ou argumento, também dentro de uma expressão de cor:

```kdl
vars {
    gap 8
    card "mix(@surface, @accent, 0.06)"
}
styles { style "card" bg="$card" radius=12 }
layout { row gap=$gap { … } }
colors { hover "alpha($card, 0.5)" }
```

Uma variável é um número, um texto ou uma expressão de cor, e pode usar outra. Elas são trocadas quando o tema carrega,
nunca ao desenhar. `vars mode=light { … }` só vale no modo claro.

O uso principal é um tema base com botões: a base usa `$card` e `$gap`, e um tema que estende ela muda só
`vars { gap 12 }`, o que muda também os lugares onde a base usa `$gap`.

As variáveis e as [opções do tema](#opções-do-tema) dividem o `$`: `$nome` é a variável quando ela existe, e a opção
quando não (`$!nome` é sempre uma opção). Uma variável com o nome de uma opção é erro.

## Conferindo o seu tema

Cada componente, propriedade e valor que o app entende está listado num lugar só, o esquema dos temas
([`src/theme/schema.zig`](../src/theme/schema.zig)). O app confere cada tema com ele ao carregar: um nome que ele
não conhece, uma propriedade que o componente não tem, um valor que não é uma das escolhas ou um número fora da
faixa que o app aceita. Um tema que carregava antes continua carregando: isso vira **aviso**, e o app mostra o
primeiro por alguns segundos quando você troca para o tema ou salva o arquivo (os outros vão para o registro). Um
erro de digitação ganha uma sugestão: `unknown property 'varient' on messages (did you mean 'variant'?)`.

Para ver todos os avisos, com a linha e a coluna, confira o arquivo pelo terminal. Não abre janela:

```sh
larpercord --theme-check ~/.config/larpercord/themes/meu-tema.kdl
```

```
meu-tema.kdl:14:18: warning: unknown property 'varient' on messages (did you mean 'variant'?)
meu-tema.kdl:22:9: warning: 'size'=200 is out of range (6 to 72): the app uses 72
```

Ele carrega o arquivo com o próprio carregador do app, nos dois modos e com as opções ligadas e desligadas, então
uma cor quebrada em `colors mode=light when=verde` também aparece. Sai com 1 quando há um erro; com `--strict`, um
aviso também falha (o CI confere assim os temas embutidos e os da comunidade). As mensagens são em inglês. No
Windows, rode pelo PowerShell na pasta do app:
`.\larpercord.exe --theme-check $env:APPDATA\larpercord\themes\meu-tema.kdl`.

### Modo estrito: `theme-api 2`

Um tema cujo arquivo diz `theme-api 2` pede a checagem estrita: o que seria aviso vira **erro**, e o app não carrega o
tema até ele ser corrigido (diz o porquê, com a linha, como num erro de sintaxe). Serve para um tema que você está
escrevendo, ou para o CI de um repositório de temas, para um erro de digitação nunca ir junto. Sem essa linha, ou com
`theme-api 1`, o tema funciona como sempre: avisos, e ele carrega.

```kdl
theme-api 2
theme "meu-tema" description="Meu tema."
```

```
meu-tema.kdl:14:18: error: unknown property 'varient' on messages (did you mean 'variant'?)
```

Vale para o arquivo que diz, onde quer que ele seja usado: um tema estrito pode estender um tema embutido (o que a
base tem continua aviso), e uma base estrita é estrita embaixo de qualquer tema que a estenda. Uma versão mais nova
do que o app lê (`theme-api 3` num app que lê até a 2) é um erro que pede um larperCord mais novo.

O esquema também sai em JSON, para editores e ferramentas:
[`docs/assets/site/theme-schema.json`](../docs/assets/site/theme-schema.json) (o criador de temas do site lê ele).
`larpercord --theme-schema` mostra o mesmo JSON. Para cada componente, ele lista as propriedades com o tipo
(`number` com `min`/`max` onde o app limita, `boolean`, `enum` com os `values`, `color`, `style`, `option`…), o
padrão e uma descrição; `sets` guarda as propriedades que todo nó do layout, contêiner ou componente tem.

### No seu editor

`larpercord --theme-lsp` é um servidor de linguagem para arquivos de tema: os mesmos erros e avisos enquanto você
digita, completar (os nós que cabem onde o cursor está, as propriedades do nó, os valores depois de `chave=`, os tokens
de cor depois de `@`, as opções e variáveis depois de `$`) e a descrição de um nó ou propriedade com o mouse em cima.
Ele fala pela entrada e saída padrão, como qualquer servidor de linguagem, e acha a base de `extends` na pasta do
arquivo, na sua pasta de temas e entre os temas que vêm junto.

Outros programas também usam KDL (as configurações do niri e do zellij, por exemplo), e o servidor confere tudo o que
recebe como tema: ligue ele só nos arquivos de tema onde o editor deixar.

**Neovim** (0.11 ou mais novo), no `init.lua`. Ele só começa nos `.kdl` de dentro de uma pasta `themes`:

```lua
vim.filetype.add({ extension = { kdl = "kdl" } })
vim.lsp.config("larpercord", {
  cmd = { "larpercord", "--theme-lsp" },
  filetypes = { "kdl" },
  root_dir = function(bufnr, on_dir)
    local path = vim.api.nvim_buf_get_name(bufnr)
    if path:find("[/\\]themes[/\\]") then on_dir(vim.fs.dirname(path)) end
  end,
})
vim.lsp.enable("larpercord")
```

O **Helix** já conhece `.kdl`. Ponha isto no `.helix/languages.toml` de dentro da sua pasta de temas (só lá), ou no
`~/.config/helix/languages.toml` (todo arquivo `.kdl`):

```toml
[language-server.larpercord]
command = "larpercord"
args = ["--theme-lsp"]

[[language]]
name = "kdl"
language-servers = ["larpercord"]
```

**VS Code** não abre um servidor de linguagem sozinho: use uma extensão que roda qualquer comando como servidor
(procure "generic LSP client" no marketplace), com o comando `larpercord --theme-lsp`, o transporte stdio e a
linguagem `kdl` (ou os arquivos `**/themes/*.kdl`).

No Windows o comando é o caminho inteiro do `larpercord.exe`, por exemplo
`%LOCALAPPDATA%\Programs\larperCord\larpercord.exe`, com o mesmo `--theme-lsp`.

## Compartilhar seu tema

Temas prontos podem entrar na [galeria da comunidade](https://rshacudevidro.github.io/larperCord/pt/community-themes.html),
onde qualquer pessoa vê a prévia ao vivo, abre no criador de temas ou baixa o `.kdl`. A galeria sai de
`themes/community/` neste repositório.

1. Faça o tema no [criador de temas](https://rshacudevidro.github.io/larperCord/pt/theme-builder.html), ou à mão. Na aba
   **Arquivo** do criador (ou clicando no nome do arquivo no topo), preencha o nome, o autor, uma descrição e a licença.
   "Pronto para a galeria da comunidade?", no fim dessa aba, mostra o que ainda falta.
2. Baixe o `.kdl` em **Exportar** → **Baixar .kdl**. O arquivo leva o nome do tema: "Neon Dusk" vira `neon-dusk.kdl`.
3. Faça um fork do repositório, coloque o arquivo em `themes/community/` e abra um pull request. Um tema por pull request.

O nó `theme` leva os metadados:

```kdl
theme "Neon Dusk" author="seu nome" description-en="Purple dusk over a dark city." description="Crepúsculo roxo sobre uma cidade escura." license="CC0-1.0" preview=classic
```

| Campo | Regra |
|---|---|
| nome (o primeiro argumento) | até 48 caracteres. O nome do arquivo é o nome em minúsculas com hífens (`neon-dusk.kdl`) |
| `author=` | seu nome ou apelido, até 80 caracteres |
| `description-en=` / `description=` | pelo menos uma (inglês ou português), até 240 caracteres cada. As duas é melhor |
| `license=` | uma licença aberta da lista abaixo, escrita como o [identificador SPDX](https://spdx.org/licenses/) dela. O app ignora |
| `preview=` | opcional, uma das miniaturas de [Nós de topo](#nós-de-topo) |

As licenças que a galeria aceita, sozinhas ou juntas com `AND` / `OR` (`GPL-3.0-or-later OR MIT`): `CC0-1.0`,
`CC-BY-4.0`, `CC-BY-SA-4.0`, `CC-BY-3.0`, `CC-BY-SA-3.0`, `MIT`, `MIT-0`, `ISC`, `0BSD`, `BSD-2-Clause`,
`BSD-3-Clause`, `Apache-2.0`, `MPL-2.0`, `Zlib`, `Unlicense`, `WTFPL`, `EUPL-1.2`, `GPL-2.0-only`, `GPL-2.0-or-later`,
`GPL-3.0-only`, `GPL-3.0-or-later`, `LGPL-2.1-only`, `LGPL-2.1-or-later`, `LGPL-3.0-only`, `LGPL-3.0-or-later`,
`AGPL-3.0-only` e `AGPL-3.0-or-later`. Todas deixam usar e mudar o tema.

O que é conferido:

- **Ele tem de carregar no app.** O `python3 tools/gen_site.py` lê cada arquivo de `themes/community/` com as regras do
  app (sintaxe, tokens de cor, expressões de cor, nomes de componentes, os metadados acima) e para com
  `arquivo:linha:coluna` no primeiro problema, então um arquivo quebrado derruba o build do site. Depois, o
  `node tools/theme_builder_test.js` carrega cada tema com a cópia que o site tem do leitor de temas do app
  (`docs/assets/site/theme-builder-core.js`), nos dois modos e com todas as opções. O CI roda os dois em todo pull
  request. Dá para rodar a mesma checagem antes de mandar: `python3 tools/gen_site.py --check-community` (no Windows,
  `py tools/gen_site.py --check-community`). Para ver no app, coloque o arquivo na sua pasta de temas (a tabela no
  começo desta página), feche o larperCord se ele estiver aberto e abra com `--theme neon-dusk`.
- **Um nome só dele.** Nem o nome de um tema embutido (um arquivo chamado `orbital.kdl` tomaria o lugar dele no app) nem
  um que já esteja na galeria. Um tema embutido só com o nome trocado volta: mude as cores ou o layout.
- **Sem logos nem fontes protegidos.** Só arquivos `.kdl` entram na pasta, então nada de imagens ou arquivos de fonte.
  Não redesenhe o logo ou a marca de outra pessoa com `label`, `shape` ou arte em ASCII, e só cite fontes que dá para
  conseguir de graça. As fontes são procuradas no sistema de quem usa e nunca vão junto com o tema. No Linux, pela
  família, via fontconfig. No Windows, por um arquivo em `C:\Windows\Fonts` com o nome da família, ou senão Segoe UI,
  Consolas ou Georgia ([Fontes no Windows](#fontes-no-windows)), então confira se o seu tema continua bonito com elas.
- **Uma licença aberta** da lista acima. Ela diz que as pessoas podem usar e mudar o tema. Se as cores vieram do tema
  de outra pessoa (pelo **Abrir** → "Cores de um tema do Discord" do criador, por exemplo), a licença daquele tema tem de
  deixar, e a descrição deve dar o crédito a quem fez.

## Dicas de design

O que separa um tema bonito de um tema estranho quase nunca é a cor de destaque. Normalmente é:

- **Um conceito só.** "Caderno", "terminal", "portátil de 1989"… e tudo segue ele: cores,
  fonte, cantos e bordas.
- **Superfícies que se separam.** Fundo, painéis e elementos elevados precisam de degraus de
  luminosidade claros. Roxo sobre roxo sobre roxo vira uma massa só.
- **Poucas cores acesas.** Uma de destaque e, no máximo, uma secundária. Use `roles` com cores da
  mesma família para os nomes não virarem um arco-íris.
- **Uma fonte de texto**, e no máximo uma de títulos (`header … font="Liberation Serif"`).
- **Contraste suficiente** para `text`, `muted` e `faint` sobre o fundo de cada painel. Use `c-…`
  quando um pedaço do layout tem fundo bem diferente (barra lateral escura num tema claro).
