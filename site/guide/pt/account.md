# Conectar a sua conta

> [!WARNING]
> **Usar uma conta de usuário fora do cliente oficial viola os Termos de Uso do Discord, e a conta pode ser banida.** Use por sua conta e risco, de preferência com uma conta secundária. Nada neste projeto elimina esse risco.

## Como o app encontra o seu token

O token nunca fica no código, e nunca vai para logs nem mensagens de erro. Ele também é apagado da memória quando o app fecha.

O jeito mais simples, no Linux e no Windows, é a tela de login com **Lembrar neste computador** ligado (abaixo). O token vai para o lugar seguro do sistema: o chaveiro no Linux, o Gerenciador de Credenciais no Windows.

Ao abrir, o app procura nesta ordem:

1. A variável de ambiente `LARPER_TOKEN`. Ela nunca é guardada.
2. As contas que você guardou com **Lembrar**, começando pela última usada.
3. Só no Linux, de antes das várias contas: a entrada `service larpercord` do chaveiro e depois o arquivo `~/.config/larpercord/token`, que precisa ter `chmod 600` (se outros usuários conseguirem ler, o app ignora o arquivo e avisa no registro). Para pôr um token no chaveiro você mesmo:
   ```bash
   secret-tool store --label='larperCord' service larpercord   # cole o token quando pedir
   ```
   O `secret-tool` precisa de um chaveiro rodando, como o GNOME Keyring. Sem ele, o **Lembrar** salva num arquivo.

Para usar o `LARPER_TOKEN` numa vez só, sem guardar em lugar nenhum, no bash ou no zsh:

```bash
read -rs LARPER_TOKEN && LARPER_TOKEN="$LARPER_TOKEN" larpercord
```

No Windows, no PowerShell. A última linha tira a variável da janela; o app já ficou com a cópia dele:

```powershell
$env:LARPER_TOKEN = [Net.NetworkCredential]::new('', (Read-Host 'Token' -AsSecureString)).Password
& "$env:LOCALAPPDATA\Programs\larperCord\larpercord.exe"
Remove-Item Env:LARPER_TOKEN
```

Esse caminho é onde o `install.ps1` instala o app; se você descompactou o zip, use essa pasta. Se o larperCord já estiver aberto, mesmo só na bandeja, encerre antes (**Sair** no menu do ícone da bandeja): abrir de novo só traz de volta a janela aberta e ignora a variável.

## A tela de login

Sem token, o app abre a tela de login (`--login` força). Você pode colar um token ou escolher **Explorar o modo demonstração**, e a tela tem o próprio link de ajuda. Com **Lembrar neste computador** ligado, o token só é salvo depois que o Discord o aceita.

**Entrar com o QR code** mostra um código para escanear no app do Discord no celular (a sua foto → Escanear QR code). Depois de confirmar no celular, o token chega cifrado para uma chave feita só para aquela tentativa.

**Entrar com e-mail e senha** abre a página de entrada do próprio Discord numa janelinha só dela. O e-mail, a senha, o captcha e o código de dois fatores ficam todos na página do Discord: o app nunca vê nada disso. O token vem da resposta do próprio Discord à entrada (ou ao código de dois fatores), e a janela fecha ali mesmo, antes de o app web do Discord começar a carregar; o token é então usado e guardado como um colado. Se o Discord for para o app sem o token aparecer, a janela fecha na hora mesmo assim e a tela de login sugere o QR code ou um token colado. Essa janela:

- roda num processo à parte, então o motor de navegador nunca fica na memória do app, e fechar ela, cancelar ou sair do app encerra todos os processos que ela abriu;
- usa uma sessão privada: nada dela (cookies, cache, histórico) fica no disco;
- só vai ao `discord.com` e ao `hcaptcha.com` por HTTPS, não abre outras janelas, não baixa nada, não tem ferramentas de desenvolvedor e não pede permissão nenhuma;
- se apresenta como o mesmo navegador do resto do app e usa o proxy do app quando ele vale também para o Discord (no Windows, sem o usuário e a senha do proxy).

No Linux ela precisa do WebKitGTK, carregado só quando a janela abre: `webkitgtk-6.0` no Arch, `libwebkitgtk-6.0-4` no Debian e no Ubuntu, `webkitgtk6.0` no Fedora (o `webkit2gtk-4.1` também serve). No Windows ela usa o WebView2, que vem com o Windows 10 e 11. Sem eles, a tela de login diz o que instalar.

## Quando o Discord pede um captcha

Às vezes o Discord pede um captcha antes de deixar um pedido passar: entrar num servidor pelo convite, pedido de amizade, abrir uma conversa ou mandar mensagem com uma conta nova, ou a entrada pelo QR code. O app abre então o hCaptcha no mesmo tipo de janelinha. Resolvido, o mesmo pedido sai de novo, uma vez, com a resposta; feche a janela e o pedido fica como estava. A página da verificação é local, só carrega o hCaptcha e nunca vê o seu token. Sem o WebKitGTK ou o WebView2, o convite abre no navegador, como antes.

## A segurança da conta

Configurações → **Minha conta** muda o que o Discord guarda da sua conta, do jeito do app oficial:

- **Trocar nome de usuário…**, **Trocar e-mail…** e **Trocar senha…** pedem a senha atual. O nome de usuário segue as regras do Discord (de 2 a 32 caracteres: letras, números, `_` e `.`, em minúsculas), com um ✓ enquanto você digita. A senha nova precisa de 8 a 72 caracteres, digitada duas vezes e diferente da atual; o Discord também recusa senhas fracas ou comuns demais, e o motivo dele aparece na janela. Um e-mail verificado primeiro recebe um código do Discord, que você digita antes do endereço novo; depois o Discord manda um link para confirmar o novo. O cartão mostra o e-mail escondido (com **Mostrar**) e o telefone só com os quatro últimos dígitos.
- Trocar a senha (ou ligar e desligar a autenticação em duas etapas) tira os seus outros aparelhos da conta e dá um token novo a este app. O app passa a usar ele na hora e guarda onde estava o de antes (o chaveiro, o Gerenciador de Credenciais ou o arquivo), então continua conectado. Um token do `LARPER_TOKEN` nunca é guardado: o app avisa para trocar.
- **Autenticação em duas etapas**: **Ativar o app autenticador…** mostra um QR code (feito pelo próprio app) e a chave para digitar à mão; você digita o código de 6 dígitos e a senha, e os códigos de backup aparecem com **Copiar todos** e **Salvar em Downloads** (um arquivo que só você lê). **Ver códigos de backup…** pede a senha, o Discord manda uma chave por e-mail, e com ela você vê os códigos ou gera códigos novos (os de antes deixam de valer). **Remover a 2FA…** pede o código uma última vez. Com um telefone na conta, **Ativar o SMS…** e **Remover o SMS…** põem ou tiram o código por mensagem de texto; pôr um telefone não dá por aqui.
- Quando o Discord pede autenticação antes de um pedido sensível, abre a janela **Confirme que é você** com os jeitos que ele aceita: o app autenticador, um código de backup, um código por SMS (**Mandar o código por SMS**) ou a senha. Um código errado deixa a janela aberta com o motivo do Discord; aceito, o mesmo pedido sai de novo, uma vez. Chave de segurança (WebAuthn) não dá por aqui: a janela avisa. Moderar num servidor que exige a autenticação em duas etapas (expulsar, banir, castigar…) passa pela mesma janela.
- **Pedir todos os meus dados…** pede ao Discord o arquivo com os dados da conta, que ele manda por e-mail (pode levar até 30 dias); a página mostra quando foi o último pedido.
- **Desativar a conta…** e **Excluir a conta…** são vermelhos, explicam o que acontece e só saem depois que você digita o seu nome de usuário e a senha (e o código, se o Discord pedir). Depois, este computador sai da conta e o token guardado é apagado.

Senhas e códigos só existem na janela enquanto você digita, mascarados, e são apagados da memória quando ela fecha. Nunca vão para o registro de depuração, e o Inspetor esconde a senha, os códigos, os códigos de backup, a autorização da autenticação em duas etapas e o token novo.

A página **Dispositivos** lista onde a sua conta está aberta (sistema, app, cidade e quando foi usado por último), com este app marcado, **Sair** em cada um e **Sair de todos os outros aparelhos** (um segundo clique confirma). **Apps autorizados** lista os apps e sites em que você entrou com o Discord e o que cada um vê, com **Desautorizar**. **Conexões** lista as contas ligadas à sua (Steam, GitHub, Spotify…), com **Mostrar no perfil**, **Mostrar como atividade** e **Remover**; conectar uma nova abre a página do serviço no navegador, que termina lá com o Discord aberto nesse navegador, e **Atualizar** traz a conexão.

**Privacidade e segurança** tem a privacidade que mora na sua conta do Discord e vale em todos os aparelhos (as chaves do próprio app continuam na página **Privacidade**): o filtro de DMs que podem ser spam, a mídia sensível em DMs de amigos, de outras pessoas e em servidores (mostrar, borrar ou bloquear), **Permitir mensagens diretas de membros de servidores** para os servidores em que você entrar daqui em diante, os pedidos de mensagem, quem pode mandar pedido de amizade (todos, amigos de amigos, membros de servidores) e **Mostrar a atividade atual como status**. O menu de cada servidor tem a marca **Permitir mensagens diretas** daquele servidor. Tudo vai pelas configurações da conta, do jeito que o app oficial grava, mudando só o que você mudou.

## Várias contas

Clique no seu próprio nome para abrir o menu de contas. Ele lista as contas guardadas com nome e foto, e a troca vale na hora. **Adicionar conta** volta à tela de login sem esquecer as outras.

A tela de login também lista as contas guardadas, então dá para entrar em outra se uma sessão acabar. Quando o Discord recusa um token, o app esquece esse token em vez de tentar de novo a cada abertura.

| O quê | Linux | Windows |
|---|---|---|
| Cada token lembrado | Uma entrada própria do chaveiro (`service larpercord-account account <ID>`). Sem chaveiro: `~/.config/larpercord/tokens/<ID>`, `chmod 600` | Uma entrada própria no Gerenciador de Credenciais (Credenciais do Windows → Credenciais Genéricas, `larperCord/account/<ID>`). Se falhar: `%APPDATA%\larpercord\tokens\<ID>` |
| A lista de contas (só ID, nome e foto) | `~/.config/larpercord/accounts` | `%APPDATA%\larpercord\accounts` |

No Linux, a entrada do chaveiro da primeira seção continua valendo para a conta que já estava nela. **Sair** apaga o token da conta de onde ele estiver.

## Sair

Configurações → **Sair**. Para forçar o modo demonstração mesmo com um token salvo, abra o app com `--demo`: `larpercord --demo` no Linux. No Windows, ponha ` --demo` no fim do **Destino** de um atalho, ou rode `& "$env:LOCALAPPDATA\Programs\larperCord\larpercord.exe" --demo` no PowerShell. O `--demo` abre mesmo com outra cópia na bandeja.

## O que passa pela rede

Com um token, o app fala com o gateway e a API REST do Discord, e com os servidores de mídia do Discord para as imagens. Veja [Privacidade e segurança](page:privacy) para os detalhes, incluindo o proxy opcional.
