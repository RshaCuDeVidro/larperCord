//! QA da mesa de som (QA_SUITE=mesa): o painel inteiro com o mouse e o teclado do robô, com
//! os sons de mentira da demonstração (app_cena.zig `mesaDeMentira`: sete sons em três
//! pastas, o "Vine boom" nos favoritos e o "Pegue o gato" repetindo). Pastas, busca, grade e
//! lista, tocar, fila, arrastar, marcar vários, o editor, a busca na internet (com as amostras
//! guardadas, sem rede), os sons do Discord, os arquivos entrando e a janela estreita.
//! Rode com SDL_AUDIO_DRIVER=dummy: o som "toca" no tempo certo sem sair em lugar nenhum.
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const R = @import("qa_runner.zig");
const Op = R.Op;
const qa = @import("ui/qa.zig");
const mesa = @import("core/mesa_som.zig");
const mesa_ui = @import("ui/mesa_som.zig");
const mesa_audio = @import("net/mesa_audio.zig");

fn s(name: []const u8) Op {
    return .{ .section = name };
}
fn click(k: []const u8) Op {
    return .{ .click = .{ .mark = k } };
}
fn at(k: []const u8, fx: f32, fy: f32) R.Target {
    return .{ .at = .{ .key = k, .fx = fx, .fy = fy } };
}
fn rclick(k: []const u8) Op {
    return .{ .rclick = .{ .mark = k } };
}
fn ctrl(k: []const u8) Op {
    return .{ .ctrl_click = .{ .mark = k } };
}
fn drag(a: R.Target, b: R.Target) Op {
    return .{ .drag = .{ .from = a, .to = b } };
}
fn expect(name: []const u8, f: *const fn (*App) bool) Op {
    return .{ .expect = .{ .name = name, .check = f } };
}
fn run(f: *const fn (*App) void) Op {
    return .{ .run = f };
}
fn shot(name: []const u8) Op {
    return .{ .shot = name };
}
fn wait(ms: u32) Op {
    return .{ .wait = ms };
}
const esc: Op = .{ .key = .{ .key = c.ImGuiKey_Escape } };
const enter: Op = .{ .key = .{ .key = c.ImGuiKey_Enter } };

fn tem(k: []const u8) bool {
    return qa.find(k) != null;
}
/// O som pelo nome (a posição muda no meio do roteiro).
fn som(nome: []const u8) *const mesa.Sound {
    for (mesa_ui.cfg.constSlice()) |*x| if (std.mem.eql(u8, x.name(), nome)) return x;
    const Nada = struct {
        var vazio: mesa.Sound = .{};
    };
    return &Nada.vazio;
}
fn existe(nome: []const u8) bool {
    return som(nome).name_len > 0;
}
fn eCat(nome: []const u8, cat: []const u8) bool {
    return std.mem.eql(u8, som(nome).cat(), cat);
}

fn preparar(app: *App) void {
    @import("app_cena.zig").mesaDeMentira(true);
    const st = &app.st.settings;
    st.soundboard_overlap = false;
    st.soundboard_queue = false;
    st.soundboard_list = false;
    st.soundboard_w = 780;
    st.soundboard_h = 600;
}

fn aberto(app: *App) bool {
    return app.st.popup == .mesa_som and tem("soundboard-card") and tem("soundboard-tile:0") and tem("soundboard-tile:6");
}
fn fechado(app: *App) bool {
    return app.st.popup == .none and !tem("soundboard-card");
}
fn soMemes(_: *App) bool {
    return tem("soundboard-tile:0") and tem("soundboard-tile:1") and tem("soundboard-tile:2") and !tem("soundboard-tile:3") and !tem("soundboard-tile:6");
}
fn soFavorito(_: *App) bool {
    return tem("soundboard-tile:1") and !tem("soundboard-tile:0") and !tem("soundboard-tile:3");
}
fn soKiko(_: *App) bool {
    return tem("soundboard-tile:3") and !tem("soundboard-tile:0") and !tem("soundboard-tile:4");
}
fn todos(_: *App) bool {
    return tem("soundboard-tile:0") and tem("soundboard-tile:3") and tem("soundboard-tile:6");
}
fn emLista(app: *App) bool {
    const a = qa.find("soundboard-tile:0") orelse return false;
    return app.st.settings.soundboard_list and a.w > 400 and a.h < 50;
}
fn emGrade(app: *App) bool {
    const a = qa.find("soundboard-tile:0") orelse return false;
    return !app.st.settings.soundboard_list and a.w < 260;
}
fn toca0(_: *App) bool {
    return tem("soundboard-playing:0") and tem("soundboard-now:0");
}
fn nadaToca(_: *App) bool {
    return !mesa_audio.playingMask().any() and !mesa_audio.filaMask().any() and !tem("soundboard-now:0");
}
fn modoFila(app: *App) bool {
    return app.st.settings.soundboard_queue and !app.st.settings.soundboard_overlap;
}
fn modoJunta(app: *App) bool {
    return !app.st.settings.soundboard_queue and app.st.settings.soundboard_overlap;
}
fn naFila2(_: *App) bool {
    return tem("soundboard-playing:0") and tem("soundboard-queued:2") and !tem("soundboard-playing:2");
}
fn tocaOs2(_: *App) bool {
    return tem("soundboard-playing:0") and tem("soundboard-playing:2");
}
fn algumToca(_: *App) bool {
    return mesa_audio.playingMask().any();
}
fn contou(_: *App) bool {
    return som("Mentalista").vezes > 0 and som("Mentalista").ultima > 1_600_000_000;
}
fn soTocados(_: *App) bool {
    // Na tela, exatamente os que já tocaram (o "ao acaso" pode ter posto mais um).
    for (mesa_ui.cfg.constSlice(), 0..) |*x, i| {
        var b: [32]u8 = undefined;
        const k = std.fmt.bufPrint(&b, "soundboard-tile:{d}", .{i}) catch return false;
        if (tem(k) != (x.vezes > 0)) return false;
    }
    return true;
}
fn volCall(app: *App) bool {
    const v = app.st.settings.soundboard_volume;
    return v > 30 and v < 70;
}
fn faaahNoHype(_: *App) bool {
    return eCat("Faaah", "Hype");
}
fn mudouOrdem(_: *App) bool {
    // "Mentalista" solto no lugar do "Hello moto": passa para depois da risada.
    const a = mesa_ui.cfg.find("Mentalista") orelse return false;
    const b = mesa_ui.cfg.find("A risada do Kiko") orelse return false;
    return a > b;
}
fn favoritou(_: *App) bool {
    return som("Ba dum tss").favorite;
}
fn dois(_: *App) bool {
    return tem("soundboard-select-move") and marcadosN() == 2;
}
fn marcadosN() usize {
    var n: usize = 0;
    var b: [40]u8 = undefined;
    for (0..mesa_ui.cfg.n) |i| {
        if (tem(std.fmt.bufPrint(&b, "soundboard-selected:{d}", .{i}) catch continue)) n += 1;
    }
    return n;
}
fn nenhumMarcado(app: *App) bool {
    return marcadosN() == 0 and !tem("soundboard-select-close") and app.st.popup == .mesa_som;
}
fn pastaNova(_: *App) bool {
    return mesa_ui.cfg.n_pastas == 4 and mesa_ui.cfg.acharPasta("Bordões") != null and tem("soundboard-cat:5");
}
fn pastaVazia(_: *App) bool {
    return !tem("soundboard-tile:0") and !tem("soundboard-tile:6");
}
fn doisNaPasta(_: *App) bool {
    var n: usize = 0;
    for (mesa_ui.cfg.constSlice()) |*x| {
        if (std.mem.eql(u8, x.cat(), "Bordões")) n += 1;
    }
    return n == 2;
}
fn volumeDosDois(_: *App) bool {
    for (mesa_ui.cfg.constSlice()) |*x| {
        if (std.mem.eql(u8, x.cat(), "Bordões") and (x.volume < 130 or x.volume > 170)) return false;
    }
    return true;
}
fn cinco(_: *App) bool {
    return mesa_ui.cfg.n == 5 and marcadosN() == 0;
}
fn aindaSete(_: *App) bool {
    return mesa_ui.cfg.n == 7 and marcadosN() == 2;
}
fn pastaComCor(_: *App) bool {
    const i = mesa_ui.cfg.acharPasta("Bordões") orelse return false;
    return mesa_ui.cfg.pastas[i].cor == 0x2ECC71;
}
fn semPasta(_: *App) bool {
    return mesa_ui.cfg.acharPasta("Bordões") == null and mesa_ui.cfg.n_pastas == 3;
}

fn abrirRisada(_: *App) void {
    @import("ui/mesa_editor.zig").abrir(som("A risada do Kiko").id);
}
fn editor(_: *App) bool {
    return tem("soundboard-edit-name") and tem("soundboard-edit-wave") and tem("soundboard-edit-trim:0");
}
/// Abriu do alto: a forma de onda inteira embaixo dos botões.
fn doAlto(_: *App) bool {
    const o = qa.find("soundboard-edit-wave") orelse return false;
    const b = qa.find("soundboard-edit-done") orelse return false;
    return o.y > b.bottom();
}
fn semEditor(_: *App) bool {
    return !tem("soundboard-edit-name") and tem("soundboard-search");
}
/// O som que o editor mostra (o nome dele muda no roteiro).
fn editado() *const mesa.Sound {
    return if (existe("Risada nova")) som("Risada nova") else som("A risada do Kiko");
}
fn recortou(_: *App) bool {
    return editado().trim_start_ms > 0 and editado().trim_end_ms == 0;
}
fn rapido(_: *App) bool {
    return editado().aj.vel > 125 and editado().aj.vel < 160;
}
fn comEco(_: *App) bool {
    return editado().aj.efeito == .eco;
}
fn igualado(_: *App) bool {
    return editado().aj.igualar;
}
fn agudo(_: *App) bool {
    return editado().aj.tom > 3;
}
fn suave(_: *App) bool {
    return editado().aj.fade_in_ms > 1000;
}
fn testando(_: *App) bool {
    return mesa_audio.playingMask().has(editado().id);
}
fn segurar(_: *App) bool {
    return editado().toque == .segurar;
}
fn normal(_: *App) bool {
    return editado().toque == .mesa;
}
fn esperandoTecla(_: *App) bool {
    return tem("soundboard-edit-key-waiting");
}
fn comTecla(_: *App) bool {
    const k = editado().key orelse return false;
    return k.key == .f9 and !tem("soundboard-edit-key-waiting");
}
fn renomeou(_: *App) bool {
    return existe("Risada nova") and !existe("A risada do Kiko");
}
fn original(_: *App) bool {
    return editado().aj.neutro() and editado().trim_start_ms == 0 and editado().volume == 100;
}
fn pastaDoEditor(_: *App) bool {
    // Só a pasta inteira, nenhuma pela metade.
    return eCat("Risada nova", "Risos") and mesa_ui.cfg.n_pastas == 4;
}
fn volDiscord(app: *App) bool {
    const v = app.st.settings.discord_sounds_volume;
    return app.st.settings.discord_sounds and v > 15 and v < 45;
}
fn discordMudo(app: *App) bool {
    return !app.st.settings.discord_sounds;
}
fn secDiscord(_: *App) bool {
    return tem("dc-soundboard-volume") and tem("dc-soundboard-search") and !tem("soundboard-search");
}
fn secInternet(_: *App) bool {
    return tem("sons-busca-campo") and !tem("soundboard-search");
}
var antes: usize = 0;
fn importar3(app: *App) void {
    antes = mesa_ui.cfg.n;
    for (0..3) |_| mesa_ui.importar(&app.st, app.images.now_ms, "qa-out/mesa/demonstracao.mp3");
}
fn entraram3(_: *App) bool {
    if (mesa_ui.cfg.n != antes + 3) return false;
    // Com a pasta aberta, eles entram nela.
    for (mesa_ui.cfg.constSlice()[antes..]) |*x| if (!std.mem.eql(u8, x.cat(), "Memes")) return false;
    return true;
}
fn grande(_: *App) bool {
    const r = qa.find("soundboard-card") orelse return false;
    return r.w > 1000 and r.h > 640;
}
fn pequeno(_: *App) bool {
    const r = qa.find("soundboard-card") orelse return false;
    return r.w > 770 and r.w < 790;
}
fn maisLargo(app: *App) bool {
    const r = qa.find("soundboard-card") orelse return false;
    return r.w > 850 and app.st.settings.soundboard_w > 850;
}
fn estreito(_: *App) bool {
    const r = qa.find("soundboard-card") orelse return false;
    return r.w < 560 and tem("soundboard-section") and !tem("soundboard-folder-new");
}
/// Nada passa das bordas do painel.
fn cabe(_: *App) bool {
    const r = qa.find("soundboard-card") orelse return false;
    for ([_][]const u8{ "soundboard-stop", "soundboard-queue", "soundboard-fx", "soundboard-vol-call", "soundboard-vol-me", "soundboard-add", "soundboard-close" }) |k| {
        const q = qa.find(k) orelse return false;
        if (q.x < r.x - 1 or q.right() > r.right() + 1 or q.y < r.y or q.bottom() > r.bottom() + 1) {
            std.debug.print("[qa] {s} passa do painel\n", .{k});
            return false;
        }
    }
    return true;
}
fn semSobra(_: *App) bool {
    if (qa.overlapping(&.{ "soundboard-stop", "soundboard-cut", "soundboard-overlap", "soundboard-queue", "soundboard-fx", "soundboard-vol-", "soundboard-monitor", "soundboard-volume" })) |p| {
        std.debug.print("[qa] sobrepostos: {any}\n", .{p});
        return false;
    }
    return true;
}

pub const ops = [_]Op{
    s("mesa de som: o painel"),
    .{ .resize = .{ 1280, 800 } },
    run(preparar),
    click("channel:500014"),
    wait(400),
    click("voice-soundboard"),
    expect("o painel abre com os sete sons", aberto),
    expect("os controles do rodapé cabem", cabe),
    expect("e não se sobrepõem", semSobra),
    shot("mesa-grade"),
    click("soundboard-cat:2"),
    expect("a pasta mostra só os sons dela", soMemes),
    click("soundboard-cat:1"),
    expect("os favoritos mostram o favorito", soFavorito),
    click("soundboard-cat:0"),
    expect("todos voltam", todos),
    click("soundboard-search"),
    .{ .text = "kiko" },
    expect("a busca filtra na hora", soKiko),
    .{ .key = .{ .key = c.ImGuiKey_A, .ctrl = true } },
    .{ .key = .{ .key = c.ImGuiKey_Backspace } },
    expect("apagar a busca traz todos", todos),
    click("soundboard-list"),
    expect("a lista mostra um por linha", emLista),
    shot("mesa-lista"),
    click("soundboard-list"),
    expect("e volta para a grade", emGrade),

    s("mesa de som: tocar"),
    click("soundboard-tile:0"),
    expect("o som toca e aparece embaixo", toca0),
    shot("mesa-tocando"),
    click("soundboard-now-stop:0"),
    expect("o parar dele para", nadaToca),
    click("soundboard-queue"),
    expect("o modo fila liga", modoFila),
    click("soundboard-tile:0"),
    expect("o primeiro toca", toca0),
    click("soundboard-tile:2"),
    expect("o segundo espera na fila", naFila2),
    shot("mesa-fila"),
    click("soundboard-stop"),
    expect("parar tudo esvazia a fila também", nadaToca),
    click("soundboard-overlap"),
    expect("o modo junta liga", modoJunta),
    click("soundboard-tile:0"),
    expect("um toca", toca0),
    click("soundboard-tile:2"),
    expect("os dois tocam juntos", tocaOs2),
    click("soundboard-stop"),
    expect("parar tudo", nadaToca),
    click("soundboard-random"),
    expect("ao acaso toca algum", algumToca),
    click("soundboard-stop"),
    expect("e para", nadaToca),
    expect("conta quantas vezes tocou", contou),
    click("soundboard-view:recent"),
    expect("os recentes são os que tocaram", soTocados),
    click("soundboard-view:most"),
    expect("os mais tocados também", soTocados),
    click("soundboard-cat:0"),
    .{ .click = at("soundboard-vol-call", 0.5, 0.5) },
    expect("a barra muda o volume da call", volCall),

    s("mesa de som: arrastar e marcar"),
    drag(.{ .mark = "soundboard-tile:2" }, .{ .mark = "soundboard-cat:3" }),
    expect("arrastar para a pasta muda a pasta", faaahNoHype),
    drag(.{ .mark = "soundboard-tile:0" }, .{ .mark = "soundboard-tile:4" }),
    expect("arrastar na grade muda a ordem", mudouOrdem),
    drag(.{ .mark = "soundboard-tile:5" }, .{ .mark = "soundboard-cat:1" }),
    expect("arrastar para os favoritos favorita", favoritou),
    click("soundboard-folder-new"),
    wait(150),
    .{ .text = "Bordões" },
    enter,
    expect("a pasta nova entra na lista", pastaNova),
    expect("e abre vazia", pastaVazia),
    shot("mesa-pasta-vazia"),
    click("soundboard-cat:0"),
    ctrl("soundboard-tile:3"),
    ctrl("soundboard-tile:4"),
    expect("Ctrl+clique marca dois", dois),
    shot("mesa-marcados"),
    click("soundboard-select-move"),
    wait(150),
    click("soundboard-move:3"),
    expect("os dois vão para a pasta", doisNaPasta),
    .{ .click = at("soundboard-select-volume", 0.75, 0.5) },
    expect("o volume muda nos dois", volumeDosDois),
    click("soundboard-select-delete"),
    expect("apagar pede confirmação", aindaSete),
    esc,
    expect("Esc desmarca sem fechar o painel", nenhumMarcado),
    rclick("soundboard-cat:5"),
    wait(150),
    shot("mesa-menu-pasta"),
    click("soundboard-folder-color:4"),
    expect("a pasta ganha a cor", pastaComCor),
    click("soundboard-folder-remove"),
    expect("desfazer a pasta deixa os sons", semPasta),

    s("mesa de som: o editor"),
    run(abrirRisada),
    expect("o editor abre com a forma de onda", editor),
    shot("mesa-editor"),
    drag(at("soundboard-edit-trim:0", 0.5, 0.5), at("soundboard-edit-wave", 0.3, 0.5)),
    expect("a alça recorta o começo", recortou),
    .{ .click = at("soundboard-edit-speed", 0.75, 0.5) },
    expect("a velocidade muda", rapido),
    .{ .click = at("soundboard-edit-tone", 0.75, 0.5) },
    expect("o tom muda", agudo),
    click("soundboard-edit-effect:1"),
    expect("o efeito fica", comEco),
    click("soundboard-edit-even"),
    expect("igualar o volume liga", igualado),
    .{ .click = at("soundboard-edit-fade-in", 0.5, 0.5) },
    expect("o começo suave muda", suave),
    click("soundboard-edit-test"),
    expect("o teste toca com tudo isso", testando),
    wait(300),
    shot("mesa-editor-mexido"),
    click("soundboard-edit-test"),
    expect("e para", nadaToca),
    click("soundboard-edit-press:4"),
    expect("o modo segurar fica", segurar),
    click("soundboard-edit-press:0"),
    expect("e volta ao da mesa", normal),
    click("soundboard-edit-key"),
    expect("o atalho espera a tecla", esperandoTecla),
    .{ .key = .{ .key = c.ImGuiKey_F9 } },
    expect("a tecla fica", comTecla),
    click("soundboard-edit-name"),
    .{ .key = .{ .key = c.ImGuiKey_A, .ctrl = true } },
    .{ .text = "Risada nova" },
    expect("o nome muda enquanto se escreve", renomeou),
    .{ .click = at("soundboard-edit-folder", 0.2, 0.5) },
    .{ .key = .{ .key = c.ImGuiKey_A, .ctrl = true } },
    .{ .text = "Risos" },
    click("soundboard-edit-done"),
    expect("pronto volta para os sons", semEditor),
    expect("e a pasta escrita existe, sem pedaços dela", pastaDoEditor),
    run(abrirNovo),
    expect("abre de novo", editor),
    click("soundboard-edit-reset"),
    expect("som original tira tudo", original),
    click("soundboard-edit-back"),
    expect("voltar", semEditor),

    s("mesa de som: internet, Discord e arquivos"),
    click("soundboard-tab:1"),
    expect("a busca na internet abre no lugar dos sons", secInternet),
    wait(900),
    shot("mesa-internet"),
    click("soundboard-tab:2"),
    expect("os sons do Discord têm o volume à vista", secDiscord),
    .{ .click = at("dc-soundboard-volume", 0.32, 0.5) },
    expect("a barra muda o volume deles", volDiscord),
    wait(200),
    shot("mesa-discord"),
    click("dc-soundboard-mute"),
    expect("o alto-falante desliga", discordMudo),
    click("dc-soundboard-mute"),
    click("soundboard-cat:2"),
    run(importar3),
    .{ .expect = .{ .name = "três arquivos de uma vez entram na pasta aberta", .check = entraram3, .timeout_ms = 8000 } },

    s("mesa de som: tamanhos"),
    click("soundboard-cat:0"),
    click("soundboard-expand"),
    expect("o painel grande usa a janela", grande),
    shot("mesa-grande"),
    click("soundboard-expand"),
    expect("e volta", pequeno),
    .{ .drag_by = .{ .from = .{ .mark = "soundboard-resize" }, .dx = 120 } },
    expect("puxar a beirada alarga", maisLargo),
    esc,
    expect("Esc fecha", fechado),
    .{ .resize = .{ 560, 760 } },
    wait(300),
    run(abrirNoCanto),
    expect("na janela estreita, a coluna vira uma lista", estreito),
    expect("o rodapé cabe", cabe),
    expect("e não se sobrepõe", semSobra),
    shot("mesa-estreita"),
    click("soundboard-section"),
    wait(150),
    click("soundboard-cat:3"),
    wait(200),
    run(abrirNovo),
    expect("o editor numa coluna só", editor),
    wait(200),
    expect("e começa do alto", doAlto),
    shot("mesa-estreita-editor"),
    esc,
    expect("Esc fecha tudo", fechado),
    .{ .resize = .{ 1280, 800 } },
    wait(200),

    s("mesa: gravar vozes"),
    run(abrirNoCanto),
    wait(200),
    click("soundboard-tab:3"),
    wait(200),
    expect("vem desligado, com o botão de ligar na própria aba", vozesDesligadas),
    shot("mesa-vozes-convite"),
    run(falar),
    expect("desligado, nada é guardado", nadaGuardado),
    click("voice-rec-on"),
    wait(200),
    expect("ligou ali mesmo", vozesLigadas),
    run(falar),
    wait(300),
    expect("a voz de cada pessoa fica guardada", vozGuardada),
    .{ .hover = .{ .mark = "voice-rec-last:0:15" } },
    wait(200),
    shot("mesa-vozes"),
    click("voice-rec-last:0:5"),
    expect("os últimos 5 s viram um som da mesa", vozSalva),
    expect("e abrem no editor", editor),
    wait(300),
    shot("mesa-vozes-editor"),
    esc,
    esc,
    run(abrirNoCanto),
    wait(200),
    click("soundboard-tab:3"),
    wait(200),
    click("voice-rec-btn:0"),
    run(falar),
    wait(300),
    shot("mesa-vozes-gravando"),
    esc,
    wait(200),
    expect("com a mesa fechada, a faixa mostra que está gravando", faixaGravando),
    shot("mesa-vozes-faixa"),
    click("voice-rec-stop"),
    expect("parar salva o que foi falado", segundaVoz),
    s("mesa: estúdio"),
    run(abrirNoCanto),
    wait(200),
    click("soundboard-studio"),
    wait(200),
    expect("abre no lugar da mesa", estudioAberto),
    // Uma rodada de antes pode ter deixado um projeto nesta pasta.
    run(estudioVazio),
    shot("estudio-vazio"),
    click("studio-sound:1"),
    click("studio-track:1"),
    click("studio-sound:3"),
    click("studio-track:2"),
    run(vozNoEstudio),
    wait(1500),
    expect("três sons em três faixas, cada um com a onda", tresFaixas),
    shot("estudio"),
    drag(at("studio-clip:0", 0.5, 0.6), at("studio-track:4", 0.5, 0.5)),
    expect("arrastar muda de faixa e de lugar", arrastou),
    .{ .key = .{ .key = c.ImGuiKey_Z, .ctrl = true } },
    expect("Ctrl+Z volta", desfez),
    drag(at("studio-clip:1", 0.98, 0.6), at("studio-track:1", 0.06, 0.6)),
    expect("puxar a ponta corta", cortou),
    click("studio-solo:2"),
    expect("solo", solo2),
    click("studio-fx:2"),
    wait(150),
    click("studio-fx-pick:1"),
    expect("a faixa ganha eco", eco2),
    drag(at("studio-sound:0", 0.5, 0.5), at("studio-track:5", 0.4, 0.5)),
    expect("um som arrastado da lista cai onde soltou", caiu),
    click("studio-split"),
    click("studio-fit"),
    wait(100),
    expect("ajustar põe tudo na tela", cabeTudo),
    click("studio-solo:2"),
    click("studio-play"),
    expect("toca", tocaEstudio),
    wait(700),
    shot("estudio-tocando"),
    expect("o cursor anda", cursorAnda),
    click("studio-play"),
    expect("e para", paraEstudio),
    run(contaSons),
    click("studio-save"),
    expect("salvar cria um som novo na mesa, com áudio de verdade", misturaSalva),
    esc,
    esc,
    expect("Esc volta à mesa", estudioFechado),
    run(releProjeto),
    expect("e o projeto continua lá ao abrir de novo", mesmoProjeto),
    run(tiraSomUsado),
    expect("apagar um som da mesa tira ele das faixas", semOSom),
    esc,
    wait(200),
    run(sairDaCall),
    wait(300),
    expect("sair da call apaga o que estava na memória", nadaGuardado),
};

const mem = @import("net/voz_memoria.zig");
var vozes_antes: usize = 0;
fn vozesDesligadas(app: *App) bool {
    return !app.st.settings.soundboard_record and tem("voice-rec-on");
}
fn vozesLigadas(app: *App) bool {
    return app.st.settings.soundboard_record and tem("voice-rec:0") and !tem("voice-rec-on");
}
fn nadaGuardado(_: *App) bool {
    var b: [mem.max_pessoas]u64 = undefined;
    return mem.quem(&b).len == 0;
}
/// 20 s de "fala" (um tom que sobe e desce), em Opus de verdade, de cada um que está na call.
fn falar(app: *App) void {
    const cs = app.store.channel(app.st.voice orelse return) orelse return;
    vozes_antes = mesa_ui.cfg.n;
    var err: c_int = 0;
    const enc = c.opus_encoder_create(48_000, 2, c.OPUS_APPLICATION_VOIP, &err) orelse return;
    defer c.opus_encoder_destroy(enc);
    const agora = @import("net/fake_gateway.zig").nowMs();
    var fase: f32 = 0;
    for (0..1000) |i| {
        const t = @as(f32, @floatFromInt(i)) / 50;
        const forca = @abs(@sin(t * 2.1) * @cos(t * 0.7));
        var pcm: [960 * 2]i16 = undefined;
        for (0..960) |k| {
            fase += (180 + 90 * @sin(t * 3)) * std.math.tau / 48_000;
            const v: i16 = @trunc(@sin(fase) * forca * 12_000);
            pcm[k * 2] = v;
            pcm[k * 2 + 1] = v;
        }
        var q: [1500]u8 = undefined;
        const n = c.opus_encode(enc, &pcm, 960, &q, q.len);
        if (n <= 0) return;
        for (cs.voice_members.items) |u| if (u != app.store.me)
            mem.nota(u, q[0..@intCast(n)], @intCast(i * 960), agora + 1, -55 + forca * 48);
    }
}
fn vozGuardada(app: *App) bool {
    const cs = app.store.channel(app.st.voice orelse return false) orelse return false;
    var o: [30]u8 = undefined;
    for (cs.voice_members.items) |u| if (u != app.store.me) {
        const ms = mem.ver(u, 30_000, &o);
        if (ms < 19_900 or ms > 20_100) return false;
    };
    return cs.voice_members.items.len > 1;
}
fn vozSalva(_: *App) bool {
    if (mesa_ui.cfg.n != vozes_antes + 1) return false;
    const x = &mesa_ui.cfg.sounds[mesa_ui.cfg.n - 1];
    return x.ms >= 4900 and x.ms <= 5000 and x.cat().len > 0 and wavCerto(x, 100);
}
fn segundaVoz(_: *App) bool {
    if (mesa_ui.cfg.n != vozes_antes + 1) return false;
    const x = &mesa_ui.cfg.sounds[mesa_ui.cfg.n - 1];
    return x.ms >= 19_800 and wavCerto(x, 100);
}
/// O arquivo abre pela mesma porta dos outros sons e tem som dentro, não silêncio.
fn wavCerto(x: *const mesa.Sound, folga: u32) bool {
    var pb: [600]u8 = undefined;
    const bytes = mesa_audio.readFile(mesa_audio.soundPath(&pb, x.file()) orelse return false) catch return false;
    defer c.SDL_free(@constCast(bytes.ptr));
    const ms = mesa.check(std.heap.c_allocator, bytes, mesa.max_ms) catch return false;
    if (ms + folga < x.ms or ms > x.ms + folga) return false;
    var pico: u16 = 0;
    var i: usize = 44;
    while (i + 1 < bytes.len) : (i += 2) pico = @max(pico, @abs(std.mem.readInt(i16, bytes[i..][0..2], .little)));
    return pico > 5000;
}
fn faixaGravando(_: *App) bool {
    return tem("voice-rec-stop");
}
fn sairDaCall(app: *App) void {
    app.st.voice = null;
}

fn abrirNovo(_: *App) void {
    @import("ui/mesa_editor.zig").abrir(som("Risada nova").id);
}
fn abrirNoCanto(app: *App) void {
    app.st.popup = .{ .mesa_som = .{ .x = 300, .y = 640 } };
}

const estudio = @import("ui/estudio.zig");
fn estudioAberto(_: *App) bool {
    return estudio.aberto and tem("studio-play") and tem("studio-track:0");
}
fn estudioVazio(_: *App) void {
    estudio.qaEsquecer();
    estudio.qaLido();
}
fn estudioFechado(_: *App) bool {
    return !estudio.aberto and tem("soundboard-studio");
}
/// A última voz gravada, na faixa escolhida.
fn vozNoEstudio(app: *App) void {
    _ = app;
    const x = &mesa_ui.cfg.sounds[mesa_ui.cfg.n - 1];
    _ = estudio.proj.por(x.id, x.ms, 2, 0);
}
fn tresFaixas(_: *App) bool {
    const l = estudio.proj.lista();
    if (l.len != 3) return false;
    for (l, 0..) |*k, i| if (k.faixa != i or k.dur() < 500 or !estudio.qaTemOnda(k.som)) return false;
    return true;
}
fn arrastou(_: *App) bool {
    const k = &estudio.proj.clipes[0];
    return k.faixa == 4 and k.pos > 0;
}
fn desfez(_: *App) bool {
    const k = &estudio.proj.clipes[0];
    return k.faixa == 0 and k.pos == 0;
}
fn cortou(_: *App) bool {
    const k = &estudio.proj.clipes[1];
    return k.pos == 0 and k.de == 0 and k.dur() > 600 and k.dur() < 1500;
}
fn solo2(_: *App) bool {
    return estudio.proj.faixas[2].solo;
}
fn eco2(_: *App) bool {
    return estudio.proj.faixas[2].efeito == .eco;
}
fn cabeTudo(_: *App) bool {
    const k = qa.find("studio-clip:2") orelse return false;
    const t = qa.find("studio-track:2") orelse return false;
    return k.right() <= t.right() and k.w > t.w * 0.8;
}
fn caiu(_: *App) bool {
    for (estudio.proj.lista()) |*k| if (k.faixa == 5 and k.pos > 1000 and k.som == mesa_ui.cfg.sounds[0].id) return true;
    return false;
}
var onde_estava: u32 = 0;
fn tocaEstudio(_: *App) bool {
    onde_estava = estudio.qaOnde();
    return mesa_audio.previa_estado.load(.acquire) == 2;
}
fn cursorAnda(_: *App) bool {
    return estudio.qaOnde() > onde_estava + 300;
}
fn paraEstudio(_: *App) bool {
    return mesa_audio.previa_estado.load(.acquire) == 0;
}
fn contaSons(_: *App) void {
    vozes_antes = mesa_ui.cfg.n;
}
fn misturaSalva(_: *App) bool {
    if (mesa_ui.cfg.n != vozes_antes + 1) return false;
    const x = &mesa_ui.cfg.sounds[mesa_ui.cfg.n - 1];
    var pb: [600]u8 = undefined;
    const bytes = mesa_audio.readFile(mesa_audio.soundPath(&pb, x.file()) orelse return false) catch return false;
    defer c.SDL_free(@constCast(bytes.ptr));
    const ca = std.heap.c_allocator;
    const tr = mesa.decodeTrecho(ca, bytes, mesa.max_ms, 0, 0, @import("net/voz_audio.zig").OpusDec) catch return false;
    defer ca.free(tr.pcm);
    var pico: u16 = 0;
    for (tr.pcm) |v| pico = @max(pico, @abs(v));
    // O eco da faixa 3 dá a cauda.
    const esperado = estudio.proj.dur() + 1400;
    return pico > 3000 and tr.total_ms + 60 > esperado and tr.total_ms < esperado + 60;
}
var guardado: @import("core/estudio.zig").Projeto = .{};
fn releProjeto(_: *App) void {
    guardado = estudio.proj;
    estudio.qaEsquecer();
    estudio.abrir();
}
fn mesmoProjeto(_: *App) bool {
    if (estudio.proj.n != guardado.n or guardado.n < 4) return false;
    for (estudio.proj.lista(), guardado.lista()) |a, b| if (!std.meta.eql(a, b)) return false;
    return std.meta.eql(estudio.proj.faixas, guardado.faixas);
}
fn tiraSomUsado(_: *App) void {
    mesa_ui.remove(mesa_ui.cfg.indexOf(estudio.proj.clipes[0].som).?);
}
fn semOSom(_: *App) bool {
    for (estudio.proj.lista()) |*k| if (k.som == guardado.clipes[0].som) return false;
    return estudio.proj.n > 0;
}
