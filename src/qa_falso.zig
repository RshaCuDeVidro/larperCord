//! QA do falso ensurdecido e do falso mudo (QA_SUITE=falso, no classico e no terminal), na
//! call da demonstração: o op 4 que ela "manda" (net/fake_gateway.zig `sent.op4`) com o falso
//! por cima e o servidor da call, a thread de voz só com o mudo/surdo de verdade, o fantasma
//! (o [fd] no terminal) e o botão direito dele, a faixa calada que não diz "transmitindo",
//! desligar a função por cada caminho (Configurações → Voz, o cartão de Recursos, a paleta e
//! direto na opção), os comandos da paleta, o atalho, e o mudo de verdade com a "rede" parada
//! (os comandos esperando na fila, como no gateway de verdade numa reconexão).
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const R = @import("qa_runner.zig");
const Op = R.Op;
const qa = @import("ui/qa.zig");
const gw = @import("net/fake_gateway.zig");
const voz = @import("core/voz.zig");
const voz_audio = @import("net/voz_audio.zig");
const Id = @import("core/types.zig").Id;

const sh = &voz_audio.sh;
const me: Id = 1000;
const call: Id = 500014;

fn s(name: []const u8) Op {
    return .{ .section = name };
}
fn click(k: []const u8) Op {
    return .{ .click = .{ .mark = k } };
}
fn rclick(k: []const u8) Op {
    return .{ .rclick = .{ .mark = k } };
}
fn key(k: c_int) Op {
    return .{ .key = .{ .key = k } };
}
fn expect(name: []const u8, f: *const fn (*App) bool) Op {
    return .{ .expect = .{ .name = name, .check = f } };
}
fn expectLong(name: []const u8, f: *const fn (*App) bool) Op {
    return .{ .expect = .{ .name = name, .check = f, .timeout_ms = 6000 } };
}
fn run(f: *const fn (*App) void) Op {
    return .{ .run = f };
}

// --- O que a demonstração mandou -----------------------------------------------------------

fn op4() []const u8 {
    const n = gw.sent.op4_len.load(.acquire);
    return gw.sent.op4[0..@min(n, gw.sent.op4.len)];
}

/// O último op 4 é da call (o servidor 500000, o canal 500014) com esse mudo e esse surdo.
fn op4Diz(comptime mute: bool, comptime deaf: bool) bool {
    const want = "\"guild_id\":\"500000\",\"channel_id\":\"500014\",\"self_mute\":" ++
        (if (mute) "true" else "false") ++ ",\"self_deaf\":" ++ (if (deaf) "true" else "false");
    return std.mem.indexOf(u8, op4(), want) != null;
}

/// A conexão de voz da call (a thread local da demonstração).
fn conexao(app: *App) ?*@import("net/voice.zig").Voice {
    if (app.net != .fake) return null;
    return app.net.fake.voice;
}

/// O mudo e o surdo de verdade desligados em todo lugar: no app, no que a thread de voz lê
/// na hora (voz_audio.sh), na conexão (o que o gateway pôs nela), e o microfone aberto.
fn reaisDesligados(app: *App) bool {
    if (app.st.muted or app.st.deafened) return false;
    if (sh.self_mute.load(.acquire) or sh.self_deaf.load(.acquire)) return false;
    const vc = conexao(app) orelse return false;
    return !vc.muted.load(.acquire) and !vc.deafened.load(.acquire) and !vc.micBlocked();
}

fn transmitting(app: *App) bool {
    return qa.find("voice-transmitting") != null and app.store.isSpeaking(me, gw.nowMs());
}
fn notTransmitting(app: *App) bool {
    return qa.find("voice-transmitting") == null and !app.store.isSpeaking(me, gw.nowMs());
}

fn semMenuDeDispositivos(app: *App) bool {
    return std.meta.activeTag(app.st.popup) != .devices;
}

// --- Preparar e mexer ------------------------------------------------------------------------

fn prepara(app: *App) void {
    const set = &app.st.settings;
    set.voice_ptt = false;
    set.voice_auto = false;
    set.voice_gate = false;
    set.voice_sens = voz.default_sens;
    set.voice_in_gain = 100;
    // O tom constante da injeção é o que o supressor tira (ver qa_voz.zig `resetAll`).
    set.voice_denoise = 0;
    set.fake_deafen = true;
    sh.qa_tone.store(0, .monotonic);
    if (app.st.deafened) app.handle(.toggle_deafen);
    if (app.st.muted) app.handle(.toggle_mute);
    app.st.fake_deafened = false;
    app.st.fake_muted = false;
    app.handle(.{ .toggle_voice = call });
}
fn inCall(app: *App) bool {
    return app.st.voice == call and app.st.voice_status == .connected and conexao(app) != null;
}
fn limpoNaCall(app: *App) bool {
    return inCall(app) and op4Diz(false, false) and reaisDesligados(app) and qa.find("voice-fake-deaf") != null;
}

fn toneOn(_: *App) void {
    sh.qa_tone.store(0.25, .monotonic);
}
fn toneOff(_: *App) void {
    sh.qa_tone.store(0, .monotonic);
}
fn falsoLiga(app: *App) void {
    if (!app.st.fake_deafened) app.handle(.toggle_fake_deafen);
}

fn falsoSurdo(app: *App) bool {
    return app.st.fake_deafened and !app.st.fake_muted and op4Diz(true, true) and reaisDesligados(app);
}
fn falsoMudo(app: *App) bool {
    return app.st.fake_muted and !app.st.fake_deafened and op4Diz(true, false) and reaisDesligados(app);
}
fn semFalso(app: *App) bool {
    return !app.st.fake_deafened and !app.st.fake_muted and op4Diz(false, false) and reaisDesligados(app);
}

/// Calado com o falso ligado: a faixa mostra o falso, e não "transmitindo".
fn falsoCalado(app: *App) bool {
    return falsoSurdo(app) and qa.find("voice-fake") != null and notTransmitting(app);
}
/// Falando com o falso ligado: transmite de verdade (é o que a função faz).
fn falsoFalando(app: *App) bool {
    return falsoSurdo(app) and transmitting(app) and qa.find("voice-fake") == null;
}

fn falsoMudoSemMenu(app: *App) bool {
    return falsoMudo(app) and semMenuDeDispositivos(app);
}
fn semFalsoSemMenu(app: *App) bool {
    return semFalso(app) and semMenuDeDispositivos(app);
}
fn menuDosDois(app: *App) bool {
    return switch (app.st.popup) {
        .devices => |dv| dv.which == .both,
        else => false,
    };
}
fn popupFechado(app: *App) bool {
    return app.st.popup == .none;
}

// --- Desligar a função ---------------------------------------------------------------------

/// Desligada por qualquer caminho: o falso apagado, o op 4 de novo só com o de verdade (sem
/// mudo nem surdo), e o fantasma fora da faixa.
fn desligadaLimpa(app: *App) bool {
    return !app.st.settings.fake_deafen and semFalso(app) and qa.find("voice-fake-deaf") == null and qa.find("voice-fake") == null;
}
fn ligada(app: *App) bool {
    return app.st.settings.fake_deafen and qa.find("voice-fake-deaf") != null;
}
fn abreVoz(app: *App) void {
    app.st.settings.page = .voz;
    app.handle(.open_settings);
}
fn abreRecursos(app: *App) void {
    app.st.settings.page = .recursos;
    app.handle(.open_settings);
}
fn fechaConfig(app: *App) void {
    app.handle(.close_settings);
}
fn configFechadas(app: *App) bool {
    return !app.st.settings.open;
}
/// Um plugin ou o ctl mexendo direto na opção.
fn desligaDireto(app: *App) void {
    app.st.settings.fake_deafen = false;
}
fn ligaDireto(app: *App) void {
    app.st.settings.fake_deafen = true;
}

fn paletaAberta(app: *App) bool {
    return app.st.palette.open;
}
fn paletaFechada(app: *App) bool {
    return !app.st.palette.open;
}
/// Os dois comandos da paleta (ação) estão na lista?
fn comandos(app: *App) u8 {
    var n: u8 = 0;
    for (app.st.palette.items.items) |it| {
        if (it.kind != .action) continue;
        if (std.mem.eql(u8, it.label, "Falso ensurdecido") or std.mem.eql(u8, it.label, "Falso mudo")) n += 1;
    }
    return n;
}
fn opcaoNaPaleta(app: *App) bool {
    for (app.st.palette.items.items) |it| if (it.kind == .setting) return true;
    return false;
}
fn paletaSemComandos(app: *App) bool {
    return paletaAberta(app) and opcaoNaPaleta(app) and comandos(app) == 0;
}
fn paletaComComandos(app: *App) bool {
    return paletaAberta(app) and comandos(app) == 2;
}

// --- A rede parada -------------------------------------------------------------------------

fn paraRede(_: *App) void {
    gw.qa_parada.store(true, .release);
}
fn voltaRede(_: *App) void {
    gw.qa_parada.store(false, .release);
}
fn muta(app: *App) void {
    if (!app.st.muted) app.handle(.toggle_mute);
}
fn desmuta(app: *App) void {
    if (app.st.muted) app.handle(.toggle_mute);
}
/// Mudo com a rede parada: o op 4 ainda espera (sem mudo), e o microfone já parou.
fn mudoNaHora(app: *App) bool {
    if (!gw.qa_parada.load(.acquire) or !app.st.muted or !op4Diz(false, false)) return false;
    const vc = conexao(app) orelse return false;
    return sh.self_mute.load(.acquire) and vc.micBlocked() and notTransmitting(app);
}
fn op4Mudo(app: *App) bool {
    return app.st.muted and op4Diz(true, false);
}
fn transmiteSemMudo(app: *App) bool {
    return transmitting(app) and op4Diz(false, false) and reaisDesligados(app);
}

fn sai(app: *App) void {
    gw.qa_parada.store(false, .release);
    sh.qa_tone.store(0, .monotonic);
    app.st.settings.fake_deafen = true;
    if (app.st.voice != null) app.handle(.leave_voice);
}
fn foraDaCall(app: *App) bool {
    return app.st.voice == null and !app.st.fake_deafened and !app.st.fake_muted;
}

pub const ops = [_]Op{
    s("falso: o op 4 e a thread de voz"),
    run(prepara),
    expectLong("na call, sem falso: o op 4 sem mudo nem surdo, e o fantasma na faixa", limpoNaCall),
    click("voice-fake-deaf"),
    expect("o fantasma liga o falso ensurdecido: o op 4 diz mudo e surdo, com o servidor da call; a thread de voz continua com o de verdade", falsoSurdo),
    expectLong("calado, a faixa mostra o falso (anel, marca própria), não \"transmitindo\"", falsoCalado),
    .{ .shot = "falso-calado" },
    run(toneOn),
    expectLong("falando com o falso ligado, transmite de verdade", falsoFalando),
    run(toneOff),
    expectLong("calado de novo, volta o falso", falsoCalado),
    click("voice-fake-deaf"),
    expect("de novo desliga: o op 4 volta sem mudo nem surdo", semFalso),

    s("falso: botão direito no fantasma"),
    rclick("voice-fake-deaf"),
    expect("o botão direito no fantasma liga o falso mudo e não abre o menu de dispositivos", falsoMudoSemMenu),
    .{ .wait = 200 },
    expect("(o menu continua fechado)", semMenuDeDispositivos),
    rclick("voice-fake-deaf"),
    expect("de novo desliga o falso mudo, sem menu", semFalsoSemMenu),
    rclick("voice-line"),
    expect("o botão direito no resto da faixa ainda abre o microfone e a saída", menuDosDois),
    key(c.ImGuiKey_Escape),
    expect("Esc fecha o menu", popupFechado),

    s("falso: o atalho"),
    .{ .key = .{ .key = c.ImGuiKey_F, .ctrl = true, .shift = true } },
    expect("Ctrl+Shift+F liga o falso ensurdecido", falsoSurdo),
    .{ .key = .{ .key = c.ImGuiKey_F, .ctrl = true, .shift = true } },
    expect("Ctrl+Shift+F de novo desliga", semFalso),

    s("falso: desligar a função apaga o falso"),
    run(falsoLiga),
    expect("o falso ligado", falsoSurdo),
    run(abreVoz),
    click("toggle:Falso ensurdecido"),
    expect("desligar em Configurações → Voz apaga o falso e manda o op 4 só com o de verdade", desligadaLimpa),
    click("toggle:Falso ensurdecido"),
    run(fechaConfig),
    expect("liga de novo e fecha as configurações", ligada),
    expect("(fechadas)", configFechadas),
    run(falsoLiga),
    expect("o falso ligado", falsoSurdo),
    run(abreRecursos),
    click("features-search"),
    .{ .text = "Falso ensurdecido" },
    click("toggle:feature:ensurdecer-falso"),
    expect("desligar no cartão de Recursos também", desligadaLimpa),
    click("toggle:feature:ensurdecer-falso"),
    run(fechaConfig),
    expect("liga de novo", ligada),
    run(falsoLiga),
    expect("o falso ligado", falsoSurdo),
    .{ .key = .{ .key = c.ImGuiKey_K, .ctrl = true } },
    expect("a paleta abre", paletaAberta),
    .{ .text = "Desligar: Falso ensurdecido" },
    key(c.ImGuiKey_Enter),
    expect("desligar pela paleta também", desligadaLimpa),
    .{ .key = .{ .key = c.ImGuiKey_K, .ctrl = true } },
    .{ .text = "Falso" },
    expect("desligada, a paleta só oferece ligar a opção, sem os comandos dela", paletaSemComandos),
    key(c.ImGuiKey_Escape),
    expect("Esc fecha a paleta", paletaFechada),
    .{ .key = .{ .key = c.ImGuiKey_F, .ctrl = true, .shift = true } },
    .{ .wait = 150 },
    expect("desligada, o atalho não liga nada", desligadaLimpa),
    run(ligaDireto),
    expect("ligada de novo", ligada),
    .{ .key = .{ .key = c.ImGuiKey_K, .ctrl = true } },
    .{ .text = "Falso" },
    expect("ligada, os dois comandos voltam à paleta", paletaComComandos),
    key(c.ImGuiKey_Escape),
    expect("Esc fecha a paleta", paletaFechada),
    run(falsoLiga),
    expect("o falso ligado", falsoSurdo),
    run(desligaDireto),
    expect("um plugin ou o ctl desligando direto na opção também", desligadaLimpa),
    run(ligaDireto),
    expect("ligada de novo", ligada),

    s("falso: o mudo de verdade com a rede parada"),
    run(toneOn),
    expectLong("falando, transmite", transmiteSemMudo),
    run(paraRede),
    run(muta),
    expect("o mudo vale na hora para a thread de voz: o microfone para, com o op 4 ainda na fila", mudoNaHora),
    run(voltaRede),
    expect("a rede volta e o op 4 leva o mudo", op4Mudo),
    run(desmuta),
    expectLong("desmutado, transmite de novo, e o op 4 sem mudo", transmiteSemMudo),
    run(toneOff),

    s("falso: sair"),
    run(sai),
    expect("fora da call", foraDaCall),
};
