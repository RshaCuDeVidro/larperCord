//! Cenas de prints e de clipes (LARPER_SCENE=popup:… ou roteiro:…): um roteiro curto de
//! passos, com cliques de verdade nas marcas do QA, para o popup abrir onde abre para quem
//! clica (encostado no botão). Só nos builds com o robô (debug ou -Dqa=true) e só com
//! --shot ou --stats; o print espera o roteiro acabar. Com LARPER_RECORD=<pasta>, os
//! passos `grava` e `para` ligam e desligam o gravador de tela (core/gravar_tela.zig): cada
//! quadro no meio vira um BMP na pasta, com o tempo dele em tempos.txt, e o app sai quando
//! o roteiro acaba (tools/gravar_novidades.sh faz os clipes do cartão de novidades assim).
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
//!   mesa             põe uns sons de mentira na mesa de som (nome, duração e atalho; o
//!                    arquivo é o MP3 da demonstração, em qa-out/mesa) para o painel dela
//!   texto:<texto>    digita, uma letra a cada 55 ms (no campo com foco)
//!   tecla:<tecla>    aperta e solta: enter, esc, tab, up, down, left, right, backspace,
//!                    delete, space, home, end, pgup, pgdn, f12, uma letra ou um número;
//!                    com `ctrl-`, `shift-` e `alt-` na frente (`tecla:ctrl-a`)
//!   mouse:<x>,<y>    leva o mouse até o ponto (pontos da interface)
//!   aperta, solta    aperta e solta o botão esquerdo onde o mouse está (com `mouse:`
//!                    no meio, um arrasto)
//!   visor:<endereço> abre a imagem no visualizador ("demo:texto": o bilhete com texto)
//!   roda:<n>         n voltas da roda onde o mouse está (negativo: para baixo)
//!   config:<página>  abre as Configurações na página (o nome de ui/settings_state.zig Page)
//!   fecha            fecha as Configurações
//!   tema:<nome>      troca de tema
//!   novidades:<tour|versão>[:<página>]  abre o cartão de novidades
//!   fala:<pessoa>:<0|1>  alguém da call começa ou para de falar
//!   chega:<pessoa>:<texto>  alguém manda uma mensagem na conversa aberta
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
//!   grava[:x,y,w,h | :@<marca>]  começa a gravar (a janela inteira, o recorte, ou a marca
//!                    com uma margem)
//!   para             para de gravar
//! Numa marca, `@N` vira o ID da N-ésima mensagem a partir do fim da conversa aberta
//! (`direito:msg:@3`, `poll-answer:@3:2`).
//! Uma marca que não aparece em uns segundos é pulada (o print sai assim mesmo).
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const qa = @import("ui/qa.zig");
const gw = @import("net/fake_gateway.zig");
const types = @import("core/types.zig");
const gravar_tela = @import("core/gravar_tela.zig");
const settings_state = @import("ui/settings_state.zig");

/// O roteiro ainda não acabou: o print espera.
pub var ocupada = false;
var passo: usize = 0;
var fase: u32 = 0;
var quadros: u32 = 0;
/// O movimento do mouse em andamento (gravando, ele desliza até o alvo).
var de: [2]f32 = .{ 0, 0 };
var ate: [2]f32 = .{ 0, 0 };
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

fn nowMs() i64 {
    return @intCast(c.SDL_GetTicks());
}

fn gravando() bool {
    return gravador.estado == .gravando;
}

/// Quanto o mouse leva deslizando até o alvo num clipe.
const deslize_ms: f32 = 420;

/// Leva o mouse até (x, y): na hora, ou deslizando quando está gravando (o clipe mostra o
/// caminho, no relógio: o mesmo tempo numa máquina lenta). `sub`: 0 no primeiro quadro do
/// movimento. true: chegou.
fn moverAte(app: *App, x: f32, y: f32, sub: u32) bool {
    if (!gravando()) {
        c.ImGuiIO_AddMousePosEvent(app.io, x, y);
        return true;
    }
    if (sub == 0) {
        const p = app.io.*.MousePos;
        // O mouse fora da janela (o começo): sai do meio, embaixo.
        de = if (p.x < -1000 or p.y < -1000) .{ app.io.*.DisplaySize.x / 2, app.io.*.DisplaySize.y - 30 } else .{ p.x, p.y };
        ate = .{ x, y };
        t0_ms = nowMs();
    }
    const t = @min(@as(f32, @floatFromInt(nowMs() - t0_ms)) / deslize_ms, 1);
    const k = t * t * (3 - 2 * t);
    c.ImGuiIO_AddMousePosEvent(app.io, de[0] + (ate[0] - de[0]) * k, de[1] + (ate[1] - de[1]) * k);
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
        if (fase == 0) c.ImGuiIO_AddMouseButtonEvent(app.io, 0, eql(u8, nome, "aperta"));
        fase = 1;
        return quadros > 2;
    }
    // `visor:<endereço>`: abre a imagem no visualizador (a da demonstração com texto é
    // "demo:texto", para ler um pedaço dela).
    if (eql(u8, nome, "visor")) {
        var v: @import("ui/state.zig").Viewer = .{ .w = 960, .h = 540 };
        const n = @min(arg.len, v.url.len);
        @memcpy(v.url[0..n], arg[0..n]);
        v.url_len = @intCast(n);
        const nm = "bilhete.png";
        @memcpy(v.name[0..nm.len], nm);
        v.name_len = nm.len;
        app.st.viewer = v;
        return true;
    }
    if (eql(u8, nome, "mesa")) {
        if (fase == 0) mesaDeMentira();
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
    if (eql(u8, nome, "chega")) {
        const k = std.mem.indexOfScalar(u8, arg, ':') orelse return true;
        const ch = app.st.activeChannel() orelse return true;
        const cs = app.store.channel(ch) orelse return true;
        const items = cs.messages.items;
        const ts = if (items.len > 0) items[items.len - 1].msg.timestamp + 5 else @divTrunc(gw.nowMs(), 1000);
        const content = std.heap.c_allocator.dupe(u8, arg[k + 1 ..]) catch return true;
        empurra(app, .{ .message_create = .{ .id = types.makeSnowflake(gw.nowMs(), 0x7e000 + @as(u64, passo)), .channel = ch, .author = id(arg[0..k]), .timestamp = ts, .content = content } });
        app.st.scrollOf(ch).stick_bottom = true;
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
            fase = if (moverAte(app, ate[0], ate[1], 0)) 1 else 100;
            if (fase == 1) chegou_ms = nowMs();
        },
        // Deslizando até o alvo (só gravando; o tempo do deslize é o do relógio).
        100 => if (moverAte(app, ate[0], ate[1], 1)) {
            fase = 1;
            chegou_ms = nowMs();
        },
        1 => {
            const b = botao orelse return if (gravando()) nowMs() - chegou_ms >= 200 else quadros > 12;
            c.ImGuiIO_AddMouseButtonEvent(app.io, b, true);
            fase = 2;
        },
        2 => {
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
        else => return if (gravando()) nowMs() - chegou_ms >= 150 else quadros > 12,
    }
    return false;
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
        .{ .n = "f12", .k = c.ImGuiKey_F12 },
    };
    for (tabela) |t| if (std.mem.eql(u8, t.n, s)) return t.k;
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
    if (c.SDL_getenv("LARPER_RECORD_FPS")) |f| gravador.fps = std.fmt.parseInt(u32, std.mem.span(f), 10) catch 20;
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

/// O cursor no clipe (fora da tela não há cursor do sistema): uma seta onde o mouse está,
/// por cima de tudo, só gravando.
pub fn cursor(app: *App) void {
    if (!gravando()) return;
    const p = app.io.*.MousePos;
    if (p.x < 0 or p.y < 0 or p.x > app.io.*.DisplaySize.x or p.y > app.io.*.DisplaySize.y) return;
    const dl = c.ImGui_GetForegroundDrawList();
    const s: f32 = 1.15;
    const pts = [_][2]f32{ .{ 0, 0 }, .{ 0, 17 }, .{ 4.5, 13 }, .{ 7.5, 19.5 }, .{ 10, 18.5 }, .{ 7, 12 }, .{ 12.5, 12 } };
    var v: [pts.len]c.ImVec2 = undefined;
    for (pts, &v) |q, *o| o.* = .{ .x = p.x + q[0] * s, .y = p.y + q[1] * s };
    // Apertando: o cursor escurece um pouco.
    const down = app.io.*.MouseDown[0] or app.io.*.MouseDown[1];
    c.ImDrawList_AddConcavePolyFilled(dl, &v, v.len, if (down) 0xffc8c8c8 else 0xffffffff);
    c.ImDrawList_AddPolyline(dl, &v, v.len, 0xff000000, 1.4, c.ImDrawFlags_Closed);
}

/// Os sons do print da mesa de som. Nos prints as configurações nem são lidas, então nada
/// disso vai para o settings.kdl de ninguém; o arquivo fica em qa-out/mesa.
fn mesaDeMentira() void {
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
    mesa_ui.cfg.dirty = false;
    var pb: [600]u8 = undefined;
    const mesa_audio = @import("net/mesa_audio.zig");
    const path = mesa_audio.soundPath(&pb, "demonstracao.mp3") orelse return;
    _ = @import("platform/fsutil.zig").ensureDir("qa-out/mesa");
    const mp3 = @import("core/audio_pcm.zig").demo_mp3;
    _ = c.SDL_SaveFile(path.ptr, mp3.ptr, mp3.len);
}

/// A marca com o `@N` trocado pelo ID da mensagem; o que vem depois dos números fica
/// (`poll-answer:@3:2`).
fn marca(app: *App, buf: []u8, arg: []const u8) []const u8 {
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
