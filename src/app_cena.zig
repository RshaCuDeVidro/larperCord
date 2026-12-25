//! Cenas de prints e de clipes (LARPER_SCENE=popup:… ou roteiro:…): um roteiro curto de
//! passos, com cliques de verdade nas marcas do QA, para o popup abrir onde abre para quem
//! clica (encostado no botão). Só nos builds com o robô (debug ou -Dqa=true) e só com
//! --shot ou --stats; o print espera o roteiro acabar. Com LARPER_RECORD=<pasta>, os
//! passos `grava` e `para` ligam e desligam o gravador de tela (core/gravar_tela.zig): cada
//! quadro no meio vira um BMP na pasta, com o tempo dele em tempos.txt, e o app sai quando
//! o roteiro acaba (tools/gravar_novidades.sh faz os clipes do cartão de novidades assim).
//! Gravando, o relógio do app é o de mentira (core/relogio_gravacao.zig): cada volta do
//! laço anda 1/30 s, e cada quadro desenhado é um quadro do clipe. O mouse anda como uma
//! mão (core/cursor_cena.zig) e a seta desenhada por cima mostra o aperto e a onda de
//! cada clique.
//!
//!     LARPER_SCENE="popup:voz+clique:voice-soundboard" larpercord --demo --shot mesa.png
//!
//! Os passos vão separados por `+`:
//!   srv:<id>         abre o servidor
//!   canal:<id>       abre o canal
//!   voz[:<n>]        entra na call de demonstração (o canal n do primeiro servidor; sem
//!                    o n, a "Call da madrugada") e espera ela conectar
//!   clique:<marca>   clica no meio da marca e tira o mouse de cima
//!   direito:<marca>  o mesmo, com o botão direito
//!   paira:<marca>    deixa o mouse em cima da marca
//!   espera:<n>       espera n quadros
//!   pausa:<ms>       espera ms milissegundos (os clipes: o quadro demora mais gravando)
//!   mesa[:nova]      põe uns sons de mentira na mesa de som (nome, duração e atalho; o
//!                    arquivo é o MP3 da demonstração, em qa-out/mesa) para o painel dela;
//!                    `mesa:nova` também com as categorias, os emojis, as cores, um favorito
//!                    e um som que repete (a mesa da 0.8.4)
//!   texto:<texto>    digita, uma letra a cada 55 ms (no campo com foco)
//!   tecla:<tecla>    aperta e solta: enter, esc, tab, up, down, left, right, backspace,
//!                    delete, space, home, end, pgup, pgdn, f1 a f12, uma letra ou um
//!                    número; com `ctrl-`, `shift-` e `alt-` na frente (`tecla:ctrl-a`).
//!                    Gravando, a tecla aparece desenhada embaixo do clipe (menos Enter,
//!                    Backspace, Tab e espaço, que só acompanham o que é digitado)
//!   mouse:<x>,<y>    leva o mouse até o ponto (pontos da interface)
//!   aperta, solta    aperta e solta o botão esquerdo onde o mouse está (com `mouse:`
//!                    ou `em:` no meio, um arrasto)
//!   em:<marca>:<fx>,<fy>  leva o mouse até um ponto da marca (0,0: o canto de cima à
//!                    esquerda; 1,1: o de baixo à direita), para arrastar ou clicar num
//!                    lugar exato dela com `aperta` e `solta` (o editor de imagem)
//!   visor:<endereço> abre a imagem no visualizador ("demo:texto": o bilhete com texto;
//!                    "file://<caminho>": um print de verdade, que dá para ler um pedaço)
//!   roda:<n>         n voltas da roda onde o mouse está (negativo: para baixo)
//!   config:<página>  abre as Configurações na página (o nome de ui/settings_state.zig Page)
//!   fecha            fecha as Configurações
//!   tema:<nome>      troca de tema
//!   novidades:<tour|versão>[:<página>]  abre o cartão de novidades
//!   fala:<pessoa>:<0|1>  alguém da call começa ou para de falar
//!   status:<pessoa>:<online|idle|dnd|offline>  a pessoa muda de status (fica offline…)
//!   chega:<pessoa>:<texto>  alguém manda uma mensagem na conversa aberta
//!   chegaem:<canal>:<pessoa>:<texto>  o mesmo, em outro canal (o que está aberto fica);
//!                    no texto, `<msg:@N>` vira o link da N-ésima mensagem a partir do fim
//!                    da conversa aberta (discord.com/channels/…, a prévia do link)
//!   apaga:@N         alguém apaga a mensagem @N (o registro de mensagens guarda)
//!   vence            o que vai se apagar sozinho vence em 3 s
//!   anexa:<arquivo>  põe o arquivo na bandeja da conversa aberta, como soltá-lo na janela
//!                    (com LARPER_DEMO_UPLOAD_KBS, ele sobe devagar, com o andamento)
//!   liga:<opção>, desliga:<opção>, valor:<opção>:<n>  muda uma opção das configurações
//!                    (o nome do campo em ui/settings_state.zig)
//!   plugins          os plugins que vêm com o app numa pasta qa-out/plugins, carregados
//!   escala:<n>       o tamanho da interface (1 = 100%, 1.25 = 125%…)
//!   janela:<w>,<h>   muda o tamanho da janela (pontos da interface), para o print de uma
//!                    janela estreita
//!   marcas:<prefixo> escreve no registro as marcas que começam com o prefixo
//!   inspetor         abre o Inspetor, largo o bastante para todas as abas
//!   qr               a entrada pelo celular com um código de demonstração (o print
//!                    nunca fala com o Discord: clicar no QR também cai aqui)
//!   mascote          o mascote do canto parado em casa, sem seguir o mouse
//!   vozes            injeta 20 s de voz Opus de mentira em net/voz_memoria para quem está na call
//!   arquivo:<caminho> abre um arquivo local no visualizador de arquivos (ui/ver_arquivo.zig)
//!   grava[:x,y,w,h | :@<marca>]  começa a gravar (a janela inteira, o recorte, ou a marca
//!                    com uma margem)
//!   para             para de gravar
//!   semcursor        o mouse fora da janela, sem a seta no clipe (um clipe só de teclado)
//!   teclas:<cima|baixo>  onde a tecla apertada aparece desenhada no clipe (padrão: embaixo)
//! Numa marca, `@N` vira o ID da N-ésima mensagem a partir do fim da conversa aberta
//! (`direito:msg:@3`, `poll-answer:@3:2`), e `prefixo:#N` a N-ésima marca que começa com
//! `prefixo:` (`clique:person-message:#2`: os IDs dos resultados mudam a cada gravação).
//! Uma marca que não aparece em uns segundos é pulada (o print sai assim mesmo).
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const qa = @import("ui/qa.zig");
const gw = @import("net/fake_gateway.zig");
const types = @import("core/types.zig");
const gravar_tela = @import("core/gravar_tela.zig");
const settings_state = @import("ui/settings_state.zig");
const relogio = @import("core/relogio_gravacao.zig");
const d = @import("ui/draw.zig");
const cur = @import("core/cursor_cena.zig");

/// O roteiro ainda não acabou: o print espera.
pub var ocupada = false;
var passo: usize = 0;
var fase: u32 = 0;
var quadros: u32 = 0;
/// O movimento do mouse em andamento (gravando, ele desliza até o alvo numa curva).
var de: [2]f32 = .{ 0, 0 };
var ate: [2]f32 = .{ 0, 0 };
var ctl: [2]f32 = .{ 0, 0 };
var dur_ms: f32 = 400;
/// De que lado o próximo movimento curva (alterna, como um braço).
var lado: f32 = 1;
/// O último clique gravado (o aperto e a onda da seta), e onde foi.
var clique_ms: i64 = std.math.minInt(i64);
var clique_em: [2]f32 = .{ 0, 0 };
/// A última tecla apertada gravando (a tecla desenhada embaixo do clipe, "Ctrl+A").
var tecla_ms: i64 = std.math.minInt(i64);
var tecla_buf: [32]u8 = undefined;
var tecla_len: usize = 0;
/// `semcursor`: o clipe é só de teclado, a seta não aparece.
var sem_cursor = false;
/// `teclas:cima`: a tecla desenhada vai em cima do recorte (o de baixo tem o que importa).
var tecla_cima = false;
/// Quando o passo de agora começou a contar o tempo (`pausa`, `texto`, o mouse deslizando).
var t0_ms: i64 = 0;
/// Quando o passo de agora começou, e quando o mouse chegou no alvo ou o clique soltou.
var passo_ms: i64 = 0;
var chegou_ms: i64 = 0;

/// O fim de um passo: `n` quadros, ou `ms` milissegundos gravando (gravar deixa cada quadro
/// mais lento, e o clipe anda no relógio).
fn curto(n: u32, ms: i64) bool {
    return if (gravando()) nowMs() - passo_ms >= ms else quadros > n;
}

/// Uma marca que não aparece: desiste em 400 quadros (ou 5 s gravando: o laço dos prints
/// não dorme, e 400 quadros passam num instante).
fn desiste() bool {
    return if (gravando()) nowMs() - passo_ms >= 5000 else quadros >= 400;
}

/// O gravador (só com LARPER_RECORD).
pub var gravador: gravar_tela.Gravador = .{};
var pasta_buf: [400]u8 = undefined;
var pasta_len: usize = 0;
var tempos: std.ArrayList(u8) = .empty;

/// O link do QR de demonstração (não leva a lugar nenhum).
pub const qr_demo = "https://discord.com/ra/larperCord-demonstracao-nada-aqui";

/// Um quadro do roteiro (antes do quadro do ImGui: os eventos de mouse valem para ele).
pub fn rodar(app: *App, roteiro: []const u8, settled: bool) void {
    if (!qa.compiled) return;
    qa.enable();
    var it = std.mem.splitScalar(u8, roteiro, '+');
    var i: usize = 0;
    const atual = while (it.next()) |p| : (i += 1) {
        if (i == passo) break p;
    } else {
        ocupada = false;
        // O roteiro acabou gravando: a gravação acaba junto.
        gravador.parar();
        return;
    };
    ocupada = true;
    quadros += 1;
    if (quadros == 1) passo_ms = nowMs();
    // Gravando, o registro diz quando cada passo começa (para acertar os tempos do roteiro).
    if (quadros == 1 and pasta_len > 0) std.log.info("cena: {d} ms: {s}", .{ nowMs() - gravador.inicio_ms, atual });
    if (executa(app, atual, settled)) {
        passo += 1;
        fase = 0;
        quadros = 0;
    }
}

/// A gravação deste roteiro acabou (o app pode sair).
pub fn gravacaoAcabou() bool {
    return gravador.estado == .acabou;
}

fn id(s: []const u8) types.Id {
    return std.fmt.parseInt(types.Id, s, 10) catch 0;
}

/// O relógio monotônico do app: o de mentira gravando, o SDL_GetTicks fora disso.
fn nowMs() i64 {
    return relogio.mono() orelse @intCast(c.SDL_GetTicks());
}

fn gravando() bool {
    return gravador.estado == .gravando;
}

/// Gravando: quanto o mouse para em cima do alvo antes de clicar, quanto o botão fica
/// apertado e quanto espera depois de soltar.
const antes_ms = 260;
const apertado_ms = 90;
const depois_ms = 220;

/// Leva o mouse até (x, y): na hora, ou como uma mão quando está gravando (o clipe mostra
/// o caminho, numa curva leve, no relógio do clipe). `sub`: 0 no primeiro quadro do
/// movimento. true: chegou.
fn moverAte(app: *App, x: f32, y: f32, sub: u32) bool {
    if (!gravando()) {
        c.ImGuiIO_AddMousePosEvent(app.io, x, y);
        return true;
    }
    if (sub == 0) {
        const p = app.io.*.MousePos;
        // O mouse fora da janela (o começo): sai de baixo, à direita do meio.
        de = if (p.x < -1000 or p.y < -1000) .{ app.io.*.DisplaySize.x * 0.6, app.io.*.DisplaySize.y - 30 } else .{ p.x, p.y };
        ate = .{ x, y };
        ctl = cur.controle(de, ate, lado);
        lado = -lado;
        dur_ms = cur.duracaoMs(de, ate);
        t0_ms = nowMs();
    }
    const t = @min(@as(f32, @floatFromInt(nowMs() - t0_ms)) / dur_ms, 1);
    const pt = cur.ponto(de, ctl, ate, t);
    c.ImGuiIO_AddMousePosEvent(app.io, pt[0], pt[1]);
    return t >= 1;
}

/// true: o passo acabou.
fn executa(app: *App, p: []const u8, settled: bool) bool {
    const sep = std.mem.indexOfScalar(u8, p, ':');
    const nome = p[0 .. sep orelse p.len];
    const arg = if (sep) |k| p[k + 1 ..] else "";
    const eql = std.mem.eql;
    if (eql(u8, nome, "srv") or eql(u8, nome, "canal")) {
        if (fase == 0) {
            if (eql(u8, nome, "srv")) app.handle(.{ .select_guild = id(arg) }) else app.openChannel(id(arg), false);
            fase = 1;
        }
        return (settled and curto(10, 200)) or quadros > 400;
    }
    if (eql(u8, nome, "voz")) {
        const n = std.fmt.parseInt(usize, arg, 10) catch 13;
        const ch = gw.channelId(0, n);
        if (fase == 0) {
            if (app.st.voice != ch) app.handle(.{ .toggle_voice = ch });
            fase = 1;
        }
        // A "Call da madrugada" tem gente; as outras podem estar vazias (só nós).
        const pronta = app.st.voice == ch and app.st.voice_status == .connected and
            (if (app.store.channel(ch)) |cs| cs.voice_members.items.len > @intFromBool(n == 13) else false);
        return (pronta and quadros > 20) or quadros > 900;
    }
    if (eql(u8, nome, "espera")) return quadros >= (std.fmt.parseInt(u32, arg, 10) catch 10);
    if (eql(u8, nome, "pausa")) {
        if (fase == 0) t0_ms = nowMs();
        fase = 1;
        return nowMs() - t0_ms >= (std.fmt.parseInt(i64, arg, 10) catch 500);
    }
    // `aperta` e `solta`: o botão esquerdo onde o mouse está (com `mouse:` no meio, um arrasto).
    if (eql(u8, nome, "aperta") or eql(u8, nome, "solta")) {
        if (fase == 0) {
            c.ImGuiIO_AddMouseButtonEvent(app.io, 0, eql(u8, nome, "aperta"));
            // Gravando, o aperto aparece na seta, como num clique.
            if (gravando() and eql(u8, nome, "aperta")) {
                clique_ms = nowMs();
                clique_em = .{ app.io.*.MousePos.x, app.io.*.MousePos.y };
            }
        }
        fase = 1;
        return if (gravando()) nowMs() - passo_ms >= apertado_ms else quadros > 2;
    }
    // `em:<marca>:<fx>,<fy>`: o mouse até aquele ponto da marca (deslizando, gravando).
    if (eql(u8, nome, "em")) {
        const k = std.mem.lastIndexOfScalar(u8, arg, ':') orelse return true;
        switch (fase) {
            0 => {
                var mb: [64]u8 = undefined;
                const m = marca(app, &mb, arg[0..k]);
                const r = qa.find(m) orelse {
                    if (desiste()) std.log.warn("cena: a marca {s} não apareceu; o passo foi pulado", .{m});
                    return desiste();
                };
                var it = std.mem.splitScalar(u8, arg[k + 1 ..], ',');
                const fx = std.fmt.parseFloat(f32, it.next() orelse "0.5") catch 0.5;
                const fy = std.fmt.parseFloat(f32, it.next() orelse "0.5") catch 0.5;
                ate = .{ r.x + r.w * fx, r.y + r.h * fy };
                fase = if (moverAte(app, ate[0], ate[1], 0)) 2 else 1;
            },
            1 => if (moverAte(app, ate[0], ate[1], 1)) {
                fase = 2;
                chegou_ms = nowMs();
            },
            else => return if (gravando()) nowMs() - chegou_ms >= 60 else quadros > 2,
        }
        return false;
    }
    // `visor:<endereço>`: abre a imagem no visualizador (a da demonstração com texto é
    // "demo:texto", para ler um pedaço dela; "file://<caminho>", o print de uma tela de
    // verdade, no tamanho dele).
    if (eql(u8, nome, "visor")) {
        var v: @import("ui/state.zig").Viewer = .{ .w = 960, .h = 540 };
        const n = @min(arg.len, v.url.len);
        @memcpy(v.url[0..n], arg[0..n]);
        v.url_len = @intCast(n);
        const arquivo = std.mem.startsWith(u8, arg, "file://");
        v.original = arquivo;
        const nm = if (arquivo) std.fs.path.basename(arg) else "bilhete.png";
        const nn = @min(nm.len, v.name.len);
        @memcpy(v.name[0..nn], nm[0..nn]);
        v.name_len = @intCast(nn);
        app.st.viewer = v;
        return true;
    }
    if (eql(u8, nome, "mesa")) {
        if (fase == 0) mesaDeMentira(eql(u8, arg, "nova"));
        fase = 1;
        return quadros > 2;
    }
    if (eql(u8, nome, "grava")) {
        comecarGravacao(app, arg);
        return true;
    }
    if (eql(u8, nome, "para")) {
        gravador.parar();
        return true;
    }
    if (eql(u8, nome, "teclas")) {
        tecla_cima = eql(u8, arg, "cima");
        return true;
    }
    if (eql(u8, nome, "semcursor")) {
        sem_cursor = true;
        c.ImGuiIO_AddMousePosEvent(app.io, -std.math.floatMax(f32), -std.math.floatMax(f32));
        return true;
    }
    if (eql(u8, nome, "texto")) {
        // Um caractere (UTF-8 inteiro) a cada 55 ms, como alguém digitando; no máximo um
        // por quadro.
        if (quadros == 1) t0_ms = nowMs();
        if (fase >= arg.len) return quadros > 2;
        const ja: usize = @intCast(@divTrunc(nowMs() - t0_ms, 55));
        if (std.unicode.utf8CountCodepoints(arg[0..fase]) catch fase > ja) return false;
        const n = std.unicode.utf8ByteSequenceLength(arg[fase]) catch 1;
        var b: [8]u8 = @splat(0);
        const end = @min(fase + n, arg.len);
        @memcpy(b[0 .. end - fase], arg[fase..end]);
        c.ImGuiIO_AddInputCharactersUTF8(app.io, @ptrCast(&b));
        fase = @intCast(end);
        return false;
    }
    if (eql(u8, nome, "tecla")) return tecla(app, arg);
    if (eql(u8, nome, "mouse")) {
        var it = std.mem.splitScalar(u8, arg, ',');
        const x = std.fmt.parseFloat(f32, it.next() orelse "0") catch 0;
        const y = std.fmt.parseFloat(f32, it.next() orelse "0") catch 0;
        const pronto = moverAte(app, x, y, fase);
        fase += 1;
        return pronto and quadros > 2;
    }
    if (eql(u8, nome, "roda")) {
        const n = std.fmt.parseInt(i32, arg, 10) catch 0;
        const total: u32 = @abs(n);
        // Gravando: uma volta a cada 70 ms.
        if (gravando()) {
            const devidas: u32 = @intCast(@min(@divTrunc(nowMs() - passo_ms, 70), total));
            while (fase < devidas) : (fase += 1) c.ImGuiIO_AddMouseWheelEvent(app.io, 0, if (n < 0) -1 else 1);
            return fase >= total and nowMs() - passo_ms >= @as(i64, total) * 70 + 200;
        }
        // Uma volta a cada 3 quadros (rolando de verdade, não pulando).
        if (fase < total * 3) {
            if (fase % 3 == 0) c.ImGuiIO_AddMouseWheelEvent(app.io, 0, if (n < 0) -1 else 1);
            fase += 1;
            return false;
        }
        return quadros > total * 3 + 6;
    }
    if (eql(u8, nome, "config")) {
        if (fase == 0) {
            if (std.meta.stringToEnum(settings_state.Page, arg)) |pg| app.st.settings.page = pg;
            app.handle(.open_settings);
            fase = 1;
        }
        return curto(20, 300);
    }
    if (eql(u8, nome, "fecha")) {
        if (fase == 0) app.handle(.close_settings);
        fase = 1;
        return curto(10, 250);
    }
    if (eql(u8, nome, "tema")) {
        if (fase == 0) if (app.themes.indexOf(arg)) |i| app.handle(.{ .set_theme = i });
        fase = 1;
        return curto(20, 300);
    }
    if (eql(u8, nome, "novidades")) {
        if (fase == 0) {
            var it = std.mem.splitScalar(u8, arg, ':');
            const qual = it.next() orelse "tour";
            const pg = std.fmt.parseInt(usize, it.next() orelse "0", 10) catch 0;
            const card = @import("ui/novidades.zig");
            const versao = @import("net/updater.zig").current;
            _ = if (eql(u8, qual, "tour")) card.abrirEm(.tour, versao, pg) else card.abrirEm(.versao, qual, pg);
            fase = 1;
        }
        return curto(20, 300);
    }
    if (eql(u8, nome, "fala")) {
        var it = std.mem.splitScalar(u8, arg, ':');
        const uid = id(it.next() orelse "");
        const on = !eql(u8, it.next() orelse "1", "0");
        empurra(app, .{ .voice_speaking = .{ .user = uid, .speaking = on } });
        return true;
    }
    if (eql(u8, nome, "status")) {
        var it = std.mem.splitScalar(u8, arg, ':');
        const uid = id(it.next() orelse "");
        const st = std.meta.stringToEnum(types.Status, it.next() orelse "") orelse .offline;
        empurra(app, .{ .presence_update = .{ .user = uid, .status = st } });
        return true;
    }
    if (eql(u8, nome, "chega") or eql(u8, nome, "chegaem")) {
        var resto = arg;
        // `chegaem`: o canal vem primeiro.
        const ch_em: ?types.Id = if (eql(u8, nome, "chegaem")) blk: {
            const kc = std.mem.indexOfScalar(u8, resto, ':') orelse return true;
            const v = id(resto[0..kc]);
            resto = resto[kc + 1 ..];
            break :blk v;
        } else null;
        const k = std.mem.indexOfScalar(u8, resto, ':') orelse return true;
        const ch = ch_em orelse app.st.activeChannel() orelse return true;
        const cs = app.store.channel(ch) orelse return true;
        const items = cs.messages.items;
        const ts = if (items.len > 0) items[items.len - 1].msg.timestamp + 5 else @divTrunc(gw.nowMs(), 1000);
        const content = linksDeMensagem(app, resto[k + 1 ..]) catch return true;
        empurra(app, .{ .message_create = .{ .id = types.makeSnowflake(gw.nowMs(), 0x7e000 + @as(u64, passo)), .channel = ch, .author = id(resto[0..k]), .timestamp = ts, .content = content } });
        if (ch_em == null) app.st.scrollOf(ch).stick_bottom = true;
        return true;
    }
    if (eql(u8, nome, "apaga")) {
        var mb: [64]u8 = undefined;
        const alvo = id(marca(app, &mb, arg));
        const ch = app.st.activeChannel() orelse return true;
        if (alvo != 0) empurra(app, .{ .message_delete = .{ .channel = ch, .id = alvo } });
        return true;
    }
    if (eql(u8, nome, "vence")) {
        for (app.st.autodestruir.items.items) |*it| it.due_ms = @min(it.due_ms, gw.nowMs() + 3000);
        return true;
    }
    if (eql(u8, nome, "anexa")) {
        // Como soltar o arquivo na janela: vai para a bandeja da conversa aberta.
        if (app.st.activeChannel() != null and arg.len > 0) app.attachFile(arg);
        return true;
    }
    if (eql(u8, nome, "liga") or eql(u8, nome, "desliga") or eql(u8, nome, "valor")) {
        var it = std.mem.splitScalar(u8, arg, ':');
        const campo = it.next() orelse "";
        const v: u8 = if (eql(u8, nome, "valor")) std.fmt.parseInt(u8, it.next() orelse "0", 10) catch 0 else @intFromBool(eql(u8, nome, "liga"));
        for (settings_state.fields(), 0..) |f, i| if (eql(u8, f.name, campo)) {
            _ = settings_state.setByte(&app.st.settings, i, v);
        };
        return true;
    }
    if (eql(u8, nome, "plugins")) {
        if (fase == 0) {
            _ = c.SDL_CreateDirectory("qa-out");
            _ = c.SDL_CreateDirectory("qa-out/plugins");
            for (@import("plugin_examples").list) |ex| {
                var b: [96]u8 = undefined;
                const to = std.fmt.bufPrintSentinel(&b, "qa-out/plugins/{s}", .{ex.name}, 0) catch continue;
                _ = c.SDL_SaveFile(to.ptr, ex.source.ptr, ex.source.len);
            }
            app.plugins.setDir("qa-out/plugins");
            // (Nos prints, a pasta dos plugins é qa-out/plugins: plugins/host.zig.)
            app.plugins.reload();
            fase = 1;
        }
        return quadros > 30;
    }
    if (eql(u8, nome, "marcas")) {
        // Para escrever um roteiro: as marcas que começam com o texto, no registro.
        qa.dump(arg);
        return true;
    }
    if (eql(u8, nome, "escala")) {
        app.st.settings.ui_scale = std.fmt.parseFloat(f32, arg) catch 1;
        return quadros > 10;
    }
    if (eql(u8, nome, "janela")) {
        if (fase == 0) {
            var it = std.mem.splitScalar(u8, arg, ',');
            const w = std.fmt.parseFloat(f32, it.next() orelse "") catch 0;
            const h = std.fmt.parseFloat(f32, it.next() orelse "") catch 0;
            // Em pontos: o SDL quer pixels (no Windows com escala, são mais).
            const k = app.uiScale();
            if (w >= 200 and h >= 200) _ = c.SDL_SetWindowSize(app.win.window, @intFromFloat(w * k), @intFromFloat(h * k));
            fase = 1;
        }
        return (settled and quadros > 10) or quadros > 400;
    }
    if (eql(u8, nome, "inspetor")) {
        @import("inspect/doca.zig").largura = 820;
        @import("inspect/ui.zig").open();
        return true;
    }
    if (eql(u8, nome, "qr")) {
        if (comptime !@import("platform/sys.zig").web) @import("net/remote_auth.zig").demonstracao(qr_demo);
        app.login.qr_open = true;
        app.login.qr_link_len = 0;
        return true;
    }
    if (eql(u8, nome, "mascote")) {
        app.st.settings.mascot_life = 0;
        app.st.settings.mascot_cursor = false;
        @import("ui/mascote_pet.zig").qaHome();
        return true;
    }
    if (eql(u8, nome, "vozes")) {
        if (fase == 0) {
            vozesDeMentira(app);
            fase = 1;
        }
        return quadros > 2;
    }
    if (eql(u8, nome, "arquivo")) {
        if (fase == 0 and arg.len > 0) {
            var pb: [600]u8 = undefined;
            if (std.fmt.bufPrintSentinel(&pb, "{s}", .{arg}, 0)) |z| {
                var size: usize = 0;
                if (c.SDL_LoadFile(z.ptr, &size)) |raw| {
                    defer c.SDL_free(raw);
                    const bytes = @as([*]const u8, @ptrCast(raw))[0..size];
                    _ = @import("ui/ver_arquivo.zig").openBytes(std.fs.path.basename(arg), bytes);
                }
            } else |_| {}
            fase = 1;
        }
        return curto(12, 250);
    }
    const botao: ?c_int = if (eql(u8, nome, "clique")) 0 else if (eql(u8, nome, "direito")) 1 else if (eql(u8, nome, "paira")) null else return true;
    switch (fase) {
        0 => {
            var mb: [64]u8 = undefined;
            const m = marca(app, &mb, arg);
            const r = qa.find(m) orelse {
                if (desiste()) std.log.warn("cena: a marca {s} não apareceu; o passo foi pulado", .{m});
                return desiste();
            };
            ate = .{ r.x + r.w / 2, r.y + r.h / 2 };
            // Gravando, com o mouse já em cima (o segundo clique seguido no mesmo lugar):
            // sem caminho, e quase sem parar antes de clicar.
            const mp = app.io.*.MousePos;
            if (gravando() and @abs(mp.x - ate[0]) < 4 and @abs(mp.y - ate[1]) < 4) {
                fase = 1;
                chegou_ms = nowMs() - (antes_ms - 70);
                return false;
            }
            fase = if (moverAte(app, ate[0], ate[1], 0)) 1 else 100;
            if (fase == 1) chegou_ms = nowMs();
        },
        // Deslizando até o alvo (só gravando; o tempo do deslize é o do relógio).
        100 => if (moverAte(app, ate[0], ate[1], 1)) {
            fase = 1;
            chegou_ms = nowMs();
        },
        1 => {
            const b = botao orelse return if (gravando()) nowMs() - chegou_ms >= antes_ms + 120 else quadros > 12;
            // Gravando: um instante parado em cima antes de clicar (como quem mira).
            if (gravando() and nowMs() - chegou_ms < antes_ms) return false;
            c.ImGuiIO_AddMouseButtonEvent(app.io, b, true);
            if (gravando()) {
                clique_ms = nowMs();
                clique_em = .{ app.io.*.MousePos.x, app.io.*.MousePos.y };
            }
            chegou_ms = nowMs();
            fase = 2;
        },
        2 => {
            // Gravando, o botão fica apertado um pouco (o botão da tela mostra o aperto).
            if (gravando() and nowMs() - chegou_ms < apertado_ms) return false;
            c.ImGuiIO_AddMouseButtonEvent(app.io, botao.?, false);
            chegou_ms = nowMs();
            fase = 3;
        },
        3 => {
            // Fora da janela: nem dica nem destaque de hover no print. Gravando, o mouse
            // fica onde clicou (o clipe mostra o cursor).
            if (!gravando()) c.ImGuiIO_AddMousePosEvent(app.io, -std.math.floatMax(f32), -std.math.floatMax(f32));
            fase = 4;
        },
        else => return if (gravando()) nowMs() - chegou_ms >= depois_ms else quadros > 12,
    }
    return false;
}

/// O texto de `chega` com cada `<msg:@N>` trocado pelo link da mensagem (da conversa
/// aberta), como quem copia o link de uma mensagem e cola.
fn linksDeMensagem(app: *App, texto: []const u8) ![]u8 {
    const gpa = std.heap.c_allocator;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var resto = texto;
    while (std.mem.indexOf(u8, resto, "<msg:@")) |i| {
        const fim = std.mem.indexOfScalarPos(u8, resto, i, '>') orelse break;
        try out.appendSlice(gpa, resto[0..i]);
        var mb: [64]u8 = undefined;
        const alvo = marca(app, &mb, resto[i + 5 .. fim]);
        const ch = app.st.activeChannel() orelse 0;
        const g = if (app.store.channel(ch)) |cs| cs.info.guild else 0;
        var lb: [160]u8 = undefined;
        const link = if (g != 0)
            try std.fmt.bufPrint(&lb, "https://discord.com/channels/{d}/{d}/{s}", .{ g, ch, alvo })
        else
            try std.fmt.bufPrint(&lb, "https://discord.com/channels/@me/{d}/{s}", .{ ch, alvo });
        try out.appendSlice(gpa, link);
        resto = resto[fim + 1 ..];
    }
    try out.appendSlice(gpa, resto);
    return out.toOwnedSlice(gpa);
}

fn empurra(app: *App, e: @import("core/event.zig").Event) void {
    app.events.push(e);
    @import("platform/window.zig").Window.wake(app.win.wake_type, .gateway);
}

/// `tecla:<nome>`: aperta num quadro e solta no seguinte, com os modificadores em volta.
fn tecla(app: *App, arg: []const u8) bool {
    var resto = arg;
    var ctrl = false;
    var shift = false;
    var alt = false;
    while (true) {
        if (std.mem.startsWith(u8, resto, "ctrl-")) {
            ctrl = true;
            resto = resto[5..];
        } else if (std.mem.startsWith(u8, resto, "shift-")) {
            shift = true;
            resto = resto[6..];
        } else if (std.mem.startsWith(u8, resto, "alt-")) {
            alt = true;
            resto = resto[4..];
        } else break;
    }
    const k = teclaDe(resto) orelse return true;
    const io = app.io;
    switch (fase) {
        0 => {
            if (gravando() and !mudo(resto)) mostrarTecla(resto, ctrl, shift, alt);
            if (ctrl) c.ImGuiIO_AddKeyEvent(io, c.ImGuiMod_Ctrl, true);
            if (shift) c.ImGuiIO_AddKeyEvent(io, c.ImGuiMod_Shift, true);
            if (alt) c.ImGuiIO_AddKeyEvent(io, c.ImGuiMod_Alt, true);
        },
        // Como no laço do app: com a lista do autocompletar aberta, a tecla é dela.
        1 => if (!@import("ui/autocomplete.zig").takeImGuiKey(k, shift, ctrl)) c.ImGuiIO_AddKeyEvent(io, k, true),
        2 => c.ImGuiIO_AddKeyEvent(io, k, false),
        3 => {
            if (ctrl) c.ImGuiIO_AddKeyEvent(io, c.ImGuiMod_Ctrl, false);
            if (shift) c.ImGuiIO_AddKeyEvent(io, c.ImGuiMod_Shift, false);
            if (alt) c.ImGuiIO_AddKeyEvent(io, c.ImGuiMod_Alt, false);
        },
        else => return curto(6, 120),
    }
    fase += 1;
    return false;
}

/// As teclas que não aparecem desenhadas no clipe: as de quem está digitando.
fn mudo(nome: []const u8) bool {
    for ([_][]const u8{ "enter", "backspace", "tab", "space" }) |m| if (std.mem.eql(u8, m, nome)) return true;
    return false;
}

/// Guarda o rótulo da tecla ("Ctrl+Shift+T", "F2", "↑") para o `cursor` desenhar.
fn mostrarTecla(nome: []const u8, ctrl: bool, shift: bool, alt: bool) void {
    const setas = [_][2][]const u8{ .{ "up", "↑" }, .{ "down", "↓" }, .{ "left", "←" }, .{ "right", "→" }, .{ "esc", "Esc" }, .{ "delete", "Del" }, .{ "pgup", "PgUp" }, .{ "pgdn", "PgDn" }, .{ "home", "Home" }, .{ "end", "End" } };
    var rotulo: []const u8 = nome;
    var mb: [8]u8 = undefined;
    for (setas) |sx| if (std.mem.eql(u8, sx[0], nome)) {
        rotulo = sx[1];
    };
    if (rotulo.ptr == nome.ptr) rotulo = std.ascii.upperString(mb[0..@min(nome.len, mb.len)], nome[0..@min(nome.len, mb.len)]);
    tecla_len = (std.fmt.bufPrint(&tecla_buf, "{s}{s}{s}{s}", .{ if (ctrl) "Ctrl+" else "", if (shift) "Shift+" else "", if (alt) "Alt+" else "", rotulo }) catch return).len;
    tecla_ms = nowMs();
}

fn teclaDe(s: []const u8) ?c.ImGuiKey {
    const T = struct { n: []const u8, k: c.ImGuiKey };
    const tabela = [_]T{
        .{ .n = "enter", .k = c.ImGuiKey_Enter },          .{ .n = "esc", .k = c.ImGuiKey_Escape },
        .{ .n = "tab", .k = c.ImGuiKey_Tab },              .{ .n = "up", .k = c.ImGuiKey_UpArrow },
        .{ .n = "down", .k = c.ImGuiKey_DownArrow },       .{ .n = "left", .k = c.ImGuiKey_LeftArrow },
        .{ .n = "right", .k = c.ImGuiKey_RightArrow },     .{ .n = "backspace", .k = c.ImGuiKey_Backspace },
        .{ .n = "delete", .k = c.ImGuiKey_Delete },        .{ .n = "space", .k = c.ImGuiKey_Space },
        .{ .n = "home", .k = c.ImGuiKey_Home },            .{ .n = "end", .k = c.ImGuiKey_End },
        .{ .n = "pgup", .k = c.ImGuiKey_PageUp },          .{ .n = "pgdn", .k = c.ImGuiKey_PageDown },
    };
    for (tabela) |t| if (std.mem.eql(u8, t.n, s)) return t.k;
    // f1 a f12.
    if (s.len >= 2 and s.len <= 3 and s[0] == 'f') {
        const n = std.fmt.parseInt(u8, s[1..], 10) catch return null;
        if (n >= 1 and n <= 12) return @intCast(@as(c_int, c.ImGuiKey_F1) + (n - 1));
    }
    if (s.len == 1) switch (s[0]) {
        'a'...'z' => return @intCast(@as(c_int, c.ImGuiKey_A) + (s[0] - 'a')),
        '0'...'9' => return @intCast(@as(c_int, c.ImGuiKey_0) + (s[0] - '0')),
        else => {},
    };
    return null;
}

// --- O gravador ---------------------------------------------------------------------------

fn comecarGravacao(app: *App, arg: []const u8) void {
    const dir = c.SDL_getenv("LARPER_RECORD") orelse return;
    const dz = std.mem.span(dir);
    pasta_len = @min(dz.len, pasta_buf.len);
    @memcpy(pasta_buf[0..pasta_len], dz[0..pasta_len]);
    // Com o relógio de mentira, todo quadro desenhado é um quadro do clipe.
    gravador.fps = if (relogio.estaLigado()) relogio.fps() else if (c.SDL_getenv("LARPER_RECORD_FPS")) |f| std.fmt.parseInt(u32, std.mem.span(f), 10) catch 20 else 20;
    if (c.SDL_getenv("LARPER_RECORD_FRAMES")) |f| gravador.max = std.fmt.parseInt(u32, std.mem.span(f), 10) catch 400;
    var recorte = gravar_tela.recorteDe(arg);
    // `@marca`: o retângulo dela agora, com 16 pontos de margem.
    if (arg.len > 1 and arg[0] == '@') if (qa.find(arg[1..])) |r| {
        const m: f32 = 16;
        const x = @max(r.x - m, 0);
        const y = @max(r.y - m, 0);
        recorte = .{ .x = x, .y = y, .w = @min(r.right() + m, app.io.*.DisplaySize.x) - x, .h = @min(r.bottom() + m, app.io.*.DisplaySize.y) - y };
    };
    gravador.comecar(nowMs(), recorte);
    // O mouse ainda fora da janela: aparece parado dentro do recorte, embaixo e à direita
    // do meio (de onde a mão sai para o primeiro clique).
    const p = app.io.*.MousePos;
    if (!sem_cursor and (p.x < -1000 or p.y < -1000)) {
        const r = recorte orelse gravar_tela.Recorte{ .x = 0, .y = 0, .w = app.io.*.DisplaySize.x, .h = app.io.*.DisplaySize.y };
        c.ImGuiIO_AddMousePosEvent(app.io, r.x + r.w * 0.62, r.y + r.h * 0.74);
    }
}

/// Depois de o quadro ser desenhado (antes do present): salva o quadro se o gravador
/// quer. `escala`: pixels por ponto da interface.
pub fn gravarQuadro(app: *App, escala: f32) void {
    if (pasta_len == 0) return;
    const agora = nowMs();
    if (!gravador.quer(agora)) return;
    var pb: [460]u8 = undefined;
    var nb: [16]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&pb, "{s}/{s}", .{ pasta_buf[0..pasta_len], gravar_tela.nomeQuadro(&nb, gravador.n) }, 0) catch return;
    if (!salvar(app, path, gravador.recorte, escala)) {
        std.log.err("gravador: não consegui salvar {s}", .{path});
        gravador.parar();
        return;
    }
    const n = gravador.n;
    const ms = gravador.salvou(agora);
    var lb: [48]u8 = undefined;
    tempos.appendSlice(std.heap.c_allocator, gravar_tela.linhaTempo(&lb, n, ms)) catch return;
    var tb: [460]u8 = undefined;
    const tp = std.fmt.bufPrintSentinel(&tb, "{s}/tempos.txt", .{pasta_buf[0..pasta_len]}, 0) catch return;
    _ = c.SDL_SaveFile(tp.ptr, tempos.items.ptr, tempos.items.len);
}

fn salvar(app: *App, path: [:0]const u8, rec: ?gravar_tela.Recorte, escala: f32) bool {
    const surface = c.SDL_RenderReadPixels(app.win.renderer orelse return false, null) orelse return false;
    defer c.SDL_DestroySurface(surface);
    const r = rec orelse return c.SDL_SaveBMP(surface, path.ptr);
    const px = gravar_tela.emPixels(r, escala, surface.*.w, surface.*.h);
    if (px[2] < 8 or px[3] < 8) return c.SDL_SaveBMP(surface, path.ptr);
    const det = c.SDL_GetPixelFormatDetails(surface.*.format) orelse return false;
    const bpp: usize = det.*.bytes_per_pixel;
    const pitch: usize = @intCast(surface.*.pitch);
    const base: [*]u8 = @ptrCast(surface.*.pixels orelse return false);
    const off = @as(usize, @intCast(px[1])) * pitch + @as(usize, @intCast(px[0])) * bpp;
    const sub = c.SDL_CreateSurfaceFrom(px[2], px[3], surface.*.format, base + off, surface.*.pitch) orelse return false;
    defer c.SDL_DestroySurface(sub);
    return c.SDL_SaveBMP(sub, path.ptr);
}

/// O cursor no clipe (fora da tela não há cursor do sistema): uma seta vetorial onde o
/// mouse está, por cima de tudo, só gravando: branca, com contorno escuro e uma sombra
/// macia; no clique ela encolhe e volta, e uma onda sai do ponto clicado.
pub fn cursor(app: *App) void {
    if (!gravando()) return;
    const dl = c.ImGui_GetForegroundDrawList();
    const desde: f32 = @floatFromInt(nowMs() -| clique_ms);
    if (cur.onda(desde)) |o| {
        const cx = clique_em[0];
        const cy = clique_em[1];
        c.ImDrawList_AddCircleFilled(dl, .{ .x = cx, .y = cy }, o.raio, cor(255, 255, 255, o.alfa * 0.35), 40);
        c.ImDrawList_AddCircleEx(dl, .{ .x = cx, .y = cy }, o.raio, cor(255, 255, 255, o.alfa), 40, 2, 0);
        c.ImDrawList_AddCircleEx(dl, .{ .x = cx, .y = cy }, o.raio + 1.5, cor(0, 0, 0, o.alfa * 0.35), 40, 1, 0);
    }
    teclaDesenhada(app, dl);
    const p = app.io.*.MousePos;
    if (p.x < 0 or p.y < 0 or p.x > app.io.*.DisplaySize.x or p.y > app.io.*.DisplaySize.y) return;
    const s = 1.1 * cur.aperto(desde);
    var v: [cur.seta.len]c.ImVec2 = undefined;
    // A sombra: três cópias deslocadas, cada vez mais fracas (parece desfocada).
    const sombras = [_][3]f32{ .{ 0.6, 1.3, 0.26 }, .{ 1.3, 2.6, 0.14 }, .{ 2.0, 3.8, 0.07 } };
    for (sombras) |sh| {
        for (cur.seta, &v) |q, *o| o.* = .{ .x = p.x + q[0] * s * 1.03 + sh[0], .y = p.y + q[1] * s * 1.03 + sh[1] };
        c.ImDrawList_AddConcavePolyFilled(dl, &v, v.len, cor(0, 0, 0, sh[2]));
    }
    for (cur.seta, &v) |q, *o| o.* = .{ .x = p.x + q[0] * s, .y = p.y + q[1] * s };
    c.ImDrawList_AddConcavePolyFilled(dl, &v, v.len, cor(255, 255, 255, 1));
    c.ImDrawList_AddPolyline(dl, &v, v.len, cor(20, 21, 24, 1), 1.35, c.ImDrawFlags_Closed);
}

/// A última tecla apertada, numa tecla desenhada embaixo e no meio do recorte: aparece
/// em 90 ms, fica 1 s e some em 250 ms.
fn teclaDesenhada(app: *App, dl: *c.ImDrawList) void {
    if (tecla_len == 0) return;
    const desde: f32 = @floatFromInt(nowMs() -| tecla_ms);
    if (desde < 0 or desde > 1340) return;
    const k = if (desde < 90) desde / 90 else if (desde > 1090) 1 - (desde - 1090) / 250 else 1;
    const r = gravador.recorte orelse gravar_tela.Recorte{ .x = 0, .y = 0, .w = app.io.*.DisplaySize.x, .h = app.io.*.DisplaySize.y };
    const font = c.ImGui_GetFont();
    const fs: f32 = 17;
    const txt = tecla_buf[0..tecla_len];
    const tw = d.width(font, fs, txt);
    const w = tw + 28;
    const h: f32 = 38;
    const x = r.x + (r.w - w) / 2;
    const y = if (tecla_cima) r.y + 22 - (1 - k) * 6 else r.y + r.h - h - 22 + (1 - k) * 6;
    // A tecla: uma sombra, a base mais escura embaixo e o topo.
    c.ImDrawList_AddRectFilledEx(dl, .{ .x = x + 1, .y = y + 3 }, .{ .x = x + w + 1, .y = y + h + 4 }, cor(0, 0, 0, 0.35 * k), 9, 0);
    c.ImDrawList_AddRectFilledEx(dl, .{ .x = x, .y = y }, .{ .x = x + w, .y = y + h }, cor(18, 19, 22, 0.92 * k), 9, 0);
    c.ImDrawList_AddRectFilledEx(dl, .{ .x = x + 1.5, .y = y + 1.5 }, .{ .x = x + w - 1.5, .y = y + h - 5 }, cor(46, 48, 54, 0.95 * k), 8, 0);
    d.text(dl, font, fs, x + 14, y + (h - 5 - d.fontPx(fs)) / 2, d.Rgba.white.alpha(k), txt);
}

fn cor(r: u8, g: u8, b: u8, a: f32) u32 {
    const al: u32 = @intFromFloat(std.math.clamp(a, 0, 1) * 255);
    return (al << 24) | (@as(u32, b) << 16) | (@as(u32, g) << 8) | r;
}

/// Os sons do print da mesa de som. Nos prints as configurações nem são lidas, então nada
/// disso vai para o settings.kdl de ninguém; o arquivo fica em qa-out/mesa.
pub fn mesaDeMentira(nova: bool) void {
    const mesa_ui = @import("ui/mesa_som.zig");
    const comb = @import("core/combinacao.zig");
    const sons = [_]struct { nome: []const u8, ms: u32, key: ?[]const u8 }{
        .{ .nome = "Mentalista", .ms = 3100, .key = "Ctrl+1" },
        .{ .nome = "Vine boom", .ms = 1200, .key = "Ctrl+2" },
        .{ .nome = "Faaah", .ms = 1800, .key = null },
        .{ .nome = "A risada do Kiko", .ms = 6400, .key = "Alt+K" },
        .{ .nome = "Hello moto", .ms = 2300, .key = null },
        .{ .nome = "Ba dum tss", .ms = 1500, .key = "F8" },
        .{ .nome = "Pegue o gato", .ms = 4000, .key = null },
    };
    mesa_ui.cfg = .{};
    for (sons) |x| {
        const i = mesa_ui.cfg.add(x.nome, "demonstracao.mp3") orelse break;
        mesa_ui.cfg.sounds[i].ms = x.ms;
        if (x.key) |k| mesa_ui.cfg.sounds[i].key = comb.Combinacao.parse(k);
    }
    // A mesa da 0.8.4: categorias (as abas), emojis, cores, um favorito (sobe para o
    // começo) e um som que repete (o ícone no cartão).
    if (nova) {
        const extras = [_]struct { cat: []const u8, emoji: []const u8, color: u32 = 0, fav: bool = false, loop: bool = false }{
            .{ .cat = "Memes", .emoji = "🧠", .color = 0x9B59B6 },
            .{ .cat = "Memes", .emoji = "💥", .fav = true },
            .{ .cat = "Memes", .emoji = "😩" },
            .{ .cat = "Hype", .emoji = "😂", .color = 0xF1C40F },
            .{ .cat = "Hype", .emoji = "📱" },
            .{ .cat = "Hype", .emoji = "🥁", .color = 0x3498DB },
            .{ .cat = "Lo-fi", .emoji = "🐈", .color = 0x2ECC71, .loop = true },
        };
        for (mesa_ui.cfg.slice(), extras[0..mesa_ui.cfg.slice().len]) |*snd, x| {
            snd.setCat(x.cat);
            snd.setEmoji(x.emoji);
            snd.color = x.color;
            snd.favorite = x.fav;
            snd.loop = x.loop;
        }
        // As pastas com cor, e o que já tocou (Recentes e Mais tocados).
        for ([_][]const u8{ "Memes", "Hype", "Lo-fi" }, [_]u32{ 0x9B59B6, 0xE67E22, 0x1ABC9C }) |nome, tinta| {
            if (mesa_ui.cfg.garantirPasta(nome)) |i| mesa_ui.cfg.pastas[i].cor = tinta;
        }
    }
    mesa_ui.cfg.dirty = false;
    var pb: [600]u8 = undefined;
    const mesa_audio = @import("net/mesa_audio.zig");
    const path = mesa_audio.soundPath(&pb, "demonstracao.mp3") orelse return;
    _ = @import("platform/fsutil.zig").ensureDir("qa-out/mesa");
    const mp3 = @import("core/audio_pcm.zig").demo_mp3;
    _ = c.SDL_SaveFile(path.ptr, mp3.ptr, mp3.len);
}

/// 20 s de "fala" em Opus de verdade para cada pessoa da call (para o clipe de Vozes).
fn vozesDeMentira(app: *App) void {
    const cs = app.store.channel(app.st.voice orelse return) orelse return;
    const mem = @import("net/voz_memoria.zig");
    mem.ligado.store(true, .monotonic);
    var err: c_int = 0;
    const enc = c.opus_encoder_create(48_000, 2, c.OPUS_APPLICATION_VOIP, &err) orelse return;
    defer c.opus_encoder_destroy(enc);
    const agora = gw.nowMs();
    var fase_som: f32 = 0;
    for (0..1000) |i| {
        const t = @as(f32, @floatFromInt(i)) / 50;
        const forca = @abs(@sin(t * 2.1) * @cos(t * 0.7));
        var pcm: [960 * 2]i16 = undefined;
        for (0..960) |k| {
            fase_som += (180 + 90 * @sin(t * 3)) * std.math.tau / 48_000;
            const v: i16 = @trunc(@sin(fase_som) * forca * 12_000);
            pcm[k * 2] = v;
            pcm[k * 2 + 1] = v;
        }
        var q: [1500]u8 = undefined;
        const n = c.opus_encode(enc, &pcm, 960, &q, q.len);
        if (n <= 0) return;
        for (cs.voice_members.items, 0..) |u, idx| if (u != app.store.me) {
            const mod = 0.55 + 0.45 * @abs(@sin(t * (1.4 + @as(f32, @floatFromInt(idx)) * 0.6)));
            mem.nota(u, q[0..@intCast(n)], @intCast(i * 960), agora + 1, -55 + forca * mod * 48);
        };
    }
}

/// A marca com o `@N` trocado pelo ID da mensagem; o que vem depois dos números fica
/// (`poll-answer:@3:2`).
fn marca(app: *App, buf: []u8, arg: []const u8) []const u8 {
    // `prefixo:#N`: a N-ésima marca do quadro anterior que começa com `prefixo:`.
    if (std.mem.lastIndexOf(u8, arg, ":#")) |h| {
        const n = std.fmt.parseInt(usize, arg[h + 2 ..], 10) catch 0;
        var nomes: [64][56]u8 = undefined;
        var lens: [64]u8 = undefined;
        const total = qa.keysWith(&.{arg[0 .. h + 1]}, &nomes, &lens);
        if (n == 0 or n > total or lens[n - 1] > buf.len) return arg;
        @memcpy(buf[0..lens[n - 1]], nomes[n - 1][0..lens[n - 1]]);
        return buf[0..lens[n - 1]];
    }
    const at = std.mem.indexOfScalar(u8, arg, '@') orelse return arg;
    var fim = at + 1;
    while (fim < arg.len and std.ascii.isDigit(arg[fim])) fim += 1;
    const n = std.fmt.parseInt(usize, arg[at + 1 .. fim], 10) catch return arg;
    const ch = app.st.activeChannel() orelse return arg;
    const cs = app.store.channel(ch) orelse return arg;
    const items = cs.messages.items;
    if (n == 0 or n > items.len) return arg;
    return std.fmt.bufPrint(buf, "{s}{d}{s}", .{ arg[0..at], items[items.len - n].msg.id, arg[fim..] }) catch arg;
}
