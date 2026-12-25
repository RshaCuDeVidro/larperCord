//! A mesa de som na interface: tocar, os atalhos dentro da janela, os arquivos entrando na
//! mesa, a seção dela em Configurações → Voz (pôr, renomear, volume, atalho e tirar) e o que
//! o `larpercord ctl` chama. O painel que abre na faixa de voz é ui/mesa_painel.zig e o
//! editor de um som, ui/mesa_editor.zig. A lista mora
//! aqui (`cfg`) e vai para o settings.kdl (core/mesa_som.zig); quem toca é
//! net/mesa_audio.zig, pela thread que decodifica e, numa call, pela thread de voz.
//!
//! Tudo o que fica de um quadro para o outro aponta para um som pelo lugar fixo dele
//! (`Sound.id`), nunca pela posição na lista (ui/mesa_estado.zig): o editor, o menu do
//! botão direito, o arraste, a troca de atalho, o que toca e a duração descoberta.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const icons = @import("icons.zig");
const i18n = @import("i18n.zig");
const teclas = @import("teclas.zig");
const atalhos = @import("atalhos.zig");
const state = @import("state.zig");
const S = @import("settings_state.zig");
const estado = @import("mesa_estado.zig");
const mesa = @import("../core/mesa_som.zig");
const comb = @import("../core/combinacao.zig");
const mesa_audio = @import("../net/mesa_audio.zig");
const voz_audio = @import("../net/voz_audio.zig");
const fsutil = @import("../platform/fsutil.zig");
const tela = @import("mesa_painel.zig");

/// A lista de sons (do settings.kdl; vale para todas as contas).
pub var cfg: mesa.Config = .{};

/// Ids de `d.hit` (longe dos das outras telas: grep 0xE5).
const id_page: usize = 0xE5400;

// --- Tocar ---------------------------------------------------------------------------------

pub const Play = enum { ok, off, no_sound, muted, busy, bad_name };

/// Mudo, surdo ou mutado pelo servidor numa call: nada sai, então nada toca.
pub fn blocked(ctx_st: *const state.State, server_muted: bool) bool {
    return ctx_st.voice != null and (ctx_st.muted or ctx_st.deafened or server_muted);
}

/// Velocidade/pitch da sessão (50..200%, 100 = normal), em tempo real: vale também para o
/// que já está tocando (net/mesa_audio.zig `velocidade`, lida a cada bloco).
pub var fx_pitch: u16 = 100;

pub fn fxRate() f32 {
    return @as(f32, @floatFromInt(std.math.clamp(fx_pitch, 50, 200))) / 100.0;
}

/// Algum som da mesa veio deste endereço de Buscar sons (o ✓ entre sessões).
pub fn hasSoundFrom(url: []const u8) bool {
    return cfg.findSrc(url) != null;
}

/// Toca o som `i` da lista: numa call, para dentro do microfone; fora dela, só para você.
pub fn play(st: *const state.State, i: usize, server_muted: bool) Play {
    return playEx(st, i, server_muted, false);
}

/// Toca o som `i` (`local_only`: mesmo numa call, toca só nos seus fones para testar).
pub fn playEx(st: *const state.State, i: usize, server_muted: bool, local_only: bool) Play {
    const s = &st.settings;
    if (!s.voice_soundboard) return .off;
    if (i >= cfg.n) return .no_sound;
    if (!local_only and blocked(st, server_muted)) return .muted;
    const snd = &cfg.sounds[i];
    const junto = s.soundboard_overlap or s.soundboard_queue;
    var req: mesa_audio.Req = .{
        .aj = snd.aj,
        .gain = snd.gain(),
        .loop = if (local_only) false else snd.loop,
        .local_only = local_only,
        .trim_start_ms = snd.trim_start_ms,
        .trim_end_ms = snd.trim_end_ms,
        .slot = snd.id,
        .gen = mesa_audio.vezDoLugar(snd.id),
        // Um som com o seu próprio modo (por cima, segurar…) não entra na fila nem espera.
        .overlap = local_only or snd.toque == .cima or (junto and !(s.soundboard_queue and snd.toque == .mesa)),
        .fila = !local_only and s.soundboard_queue and snd.toque == .mesa,
        .recomeca = local_only or snd.toque == .recomecar or snd.toque == .segurar,
    };
    var pb: [600]u8 = undefined;
    const path = mesa_audio.soundPath(&pb, snd.file()) orelse return .bad_name;
    if (!req.setPath(path)) return .bad_name;
    // Parado pelo botão dele antes: o pedido novo toca.
    mesa_audio.liberarLugar(snd.id);
    if (!mesa_audio.request(req)) return .busy;
    voz_audio.wakeBoard();
    if (!local_only and s.soundboard_history) {
        snd.vezes +|= 1;
        snd.ultima = agoraSeg();
        uso_mudou = true;
    }
    return .ok;
}

/// Os sons tocaram desde a última gravação: vai para o settings.kdl junto com a próxima
/// mudança, ou sozinho depois de uns segundos (não um arquivo gravado por clique).
var uso_mudou = false;
var uso_grava_ms: i64 = 0;

fn agoraSeg() i64 {
    var v: c.SDL_Time = 0;
    _ = c.SDL_GetCurrentTime(&v);
    return @divTrunc(v, 1_000_000_000);
}

/// O clique (ou o atalho) num som, com o modo dele: "parar" (e, no atalho, o que repete)
/// para o que já toca. true: tocou agora.
pub fn acionar(ctx: *d.Ctx, i: usize, atalho: bool) bool {
    if (i >= cfg.n) return false;
    const snd = &cfg.sounds[i];
    const na_fila = mesa_audio.filaMask().has(snd.id);
    const tocando = mesa_audio.playingMask().has(snd.id);
    const para = (snd.toque == .parar and (tocando or na_fila)) or (atalho and mesa_audio.loopingMask().has(snd.id));
    if (para) {
        pararSom(snd.id);
        return false;
    }
    playUi(ctx, i);
    return true;
}

/// Os sons de "segurar" que estão tocando pela tecla deles, e o do botão do mouse.
var seguro_tecla: mesa.Mask = .{};
var seguro_mouse: ?u8 = null;

pub fn segurarComMouse(ctx: *d.Ctx, i: usize) void {
    if (i >= cfg.n) return;
    seguro_mouse = cfg.sounds[i].id;
    playUi(ctx, i);
}

/// Soltou o botão ou a tecla (ou a janela perdeu o foco): o som de "segurar" para.
fn cuidarSeguros() void {
    if (seguro_mouse) |id| if (!c.ImGui_IsMouseDown(0)) {
        seguro_mouse = null;
        pararSom(id);
    };
    if (!seguro_tecla.any()) return;
    for (0..mesa.max_sounds) |id| if (seguro_tecla.has(id)) {
        const apertada = if (cfg.indexOf(@intCast(id))) |i| (if (cfg.sounds[i].key) |k| c.ImGui_IsKeyDown(teclas.imguiKey(k.key)) else false) else false;
        if (apertada) continue;
        seguro_tecla.clear(id);
        pararSom(@intCast(id));
    };
}

pub fn stopAll() void {
    mesa_audio.stopAll();
    voz_audio.wakeBoard();
}

/// Para só o som de lugar fixo `id`.
pub fn pararSom(id: u8) void {
    mesa_audio.pararLugar(id);
    voz_audio.wakeBoard();
}

pub fn serverMuted(ctx: *d.Ctx) bool {
    const f = ctx.store.voiceFlags(ctx.store.me);
    return f.deaf or f.serverMuted();
}

/// O clique (ou o atalho) num som, com o aviso quando não toca.
pub fn playUi(ctx: *d.Ctx, i: usize) void {
    playUiEx(ctx, i, false);
}

pub fn playUiEx(ctx: *d.Ctx, i: usize, local_only: bool) void {
    switch (playEx(ctx.st, i, serverMuted(ctx), local_only)) {
        .ok, .no_sound => {},
        .off => ctx.st.showToast(ctx.now_ms, true, "a mesa de som está desligada (Configurações → Recursos)", "the soundboard is off (Settings → Features)", .{}),
        .muted => ctx.st.showToast(ctx.now_ms, true, "você está mudo: o som não sairia", "you're muted: the sound wouldn't go out", .{}),
        .busy => ctx.st.showToast(ctx.now_ms, true, "sons demais na fila", "too many sounds queued", .{}),
        .bad_name => ctx.st.showToast(ctx.now_ms, true, "o arquivo deste som não está na pasta da mesa", "this sound's file isn't in the soundboard folder", .{}),
    }
}

// --- A cada quadro ---------------------------------------------------------------------

/// O painel entre os quadros: o editor, o menu, o arraste (ui/mesa_estado.zig).
pub var painel: estado.Painel = .{};
/// Esperando a combinação nova de um som (Configurações → Voz ou o editor do painel).
pub var capturing: ?estado.Captura = null;

pub fn frameAgora() i64 {
    return c.ImGui_GetFrameCount();
}

/// A cada quadro, antes dos atalhos (ui/root.zig): os volumes e a velocidade para quem
/// mistura, a duração que quem decodifica descobriu, os avisos de som que não abriu, os
/// arquivos que terminaram de entrar na mesa e a gravação da lista.
pub fn cuidar(ctx: *d.Ctx) void {
    const s = &ctx.st.settings;
    mesa_audio.monitor.store(s.soundboard_monitor, .monotonic);
    const g = mesa.Ganhos.dePct(s.soundboard_volume, s.soundboard_monitor_volume);
    mesa_audio.ganho_mic.store(g.mic, .monotonic);
    mesa_audio.ganho_ouvir.store(g.ouvir, .monotonic);
    mesa_audio.velocidade.store(fxRate(), .monotonic);
    mesa_audio.mic_com_som.store(if (s.soundboard_duck) mesa.pct(s.soundboard_duck_level) else 1, .monotonic);
    cuidarSeguros();
    // A duração que quem decodifica descobriu ao tocar fica no som (o cartão mostra).
    for (cfg.slice()) |*snd| if (mesa_audio.tomarDuracao(snd.id)) |ms| if (snd.ms != ms) {
        snd.ms = ms;
        cfg.dirty = true;
    };
    colherImportacoes(ctx);
    @import("gravar_voz.zig").cuidar(ctx);
    // Fecharam a mesa com o estúdio aberto: ele para e guarda.
    const estudio = @import("estudio.zig");
    if (estudio.aberto and !painel.aberto(frameAgora())) estudio.fechar();
    // A lista mudou (pôs, tirou, renomeou, volume, atalho): vai para o settings.kdl.
    if (uso_mudou) {
        uso_mudou = false;
        uso_grava_ms = ctx.now_ms + 8000;
    }
    if (uso_grava_ms != 0) {
        if (ctx.now_ms >= uso_grava_ms) cfg.dirty = true else anim.at(uso_grava_ms);
    }
    if (cfg.dirty and !c.ImGui_IsMouseDown(0)) {
        cfg.dirty = false;
        uso_grava_ms = 0;
        ctx.act(.save_settings);
    }
    const failed = mesa_audio.failed.swap(0, .acq_rel);
    if (failed != 0) failNotice(ctx, failed);
}

/// Os atalhos de cada som (com a janela em foco) e a troca de atalho. Na lista de atalhos
/// do app (ui/root.zig). true: a tecla era da troca e nenhum outro atalho dispara neste
/// quadro.
pub fn keys(ctx: *d.Ctx) bool {
    const s = &ctx.st.settings;
    if (capturing) |cap| {
        if (!estado.capturaViva(cap, &cfg, s.open and s.page == .voz, &painel, frameAgora())) {
            capturing = null;
            return false;
        }
        if (c.ImGui_IsKeyPressed(c.ImGuiKey_Escape)) {
            capturing = null;
            teclas.endCapture(c.ImGuiKey_Escape);
            return true;
        }
        const cb = teclas.captured(ctx.io) orelse return true;
        capturing = null;
        teclas.endCapture(teclas.imguiKey(cb.key));
        const i = cfg.indexOf(cap.id) orelse return true;
        var kb: [32]u8 = undefined;
        // As mesmas regras dos atalhos do app: nada que dispararia ao digitar, que já é de
        // outra coisa (copiar, colar, desfazer, apagar por palavra, ir para a aba N) nem o AltGr.
        switch (atalhos.Personalizados.sozinha(cb)) {
            .sem_modificador => ctx.st.showToast(ctx.now_ms, true, "use Ctrl, Alt ou uma tecla F: {s} dispararia ao digitar", "use Ctrl, Alt or an F key: {s} would fire while typing", .{cb.format(&kb)}),
            .reservado => ctx.st.showToast(ctx.now_ms, true, "{s} já é de outra coisa do app (copiar, colar, desfazer…)", "{s} already belongs to something else in the app (copy, paste, undo…)", .{cb.format(&kb)}),
            .altgr => ctx.st.showToast(ctx.now_ms, true, "{s} é o AltGr em muitos teclados: dispararia ao digitar", "{s} is AltGr on many keyboards: it would fire while typing", .{cb.format(&kb)}),
            .em_uso, .ok => if (ctx.st.teclas.dono(cb, null)) |a| {
                const at = atalhos.deAcao(a);
                ctx.st.showToast(ctx.now_ms, true, "{s} já é de \"{s}\"", "{s} is already \"{s}\"", .{ cb.format(&kb), i18n.tr(at.pt, at.en) });
            } else if (cfg.keyOwner(cb, i)) |o| {
                ctx.st.showToast(ctx.now_ms, true, "{s} já toca \"{s}\"", "{s} already plays \"{s}\"", .{ cb.format(&kb), cfg.sounds[o].name() });
            } else {
                cfg.sounds[i].key = cb;
                cfg.dirty = true;
            },
        }
        return true;
    }
    if (!s.voice_soundboard or cfg.n == 0) return false;
    // Digitando num campo (a caixa de texto, a busca): só Ctrl ou Alt disparam, e nunca o
    // que edita texto (colar não toca um som na call).
    const digitando = ctx.io.*.WantTextInput;
    for (cfg.constSlice(), 0..) |*snd, i| if (snd.key) |cb| if (teclas.hit(ctx.io, cb, false)) {
        if (digitando and !atalhos.somDigitando(cb)) continue;
        // Em loop: o atalho dele para (em vez de empilhar outro por cima).
        if (acionar(ctx, i, true) and snd.toque == .segurar) seguro_tecla.set(snd.id);
    };
    return false;
}

/// A troca de atalho no editor do painel fica com o Esc (só cancela a troca, o painel
/// continua aberto: ui/popup.zig).
pub fn ownsEsc() bool {
    if (tela.ownsEsc()) return true;
    const cap = capturing orelse return false;
    return cap.onde == .painel;
}

/// Os atalhos dos sons, depois de ler o settings.kdl (e as trocas das ações): os que as
/// regras de agora recusam (copiar, colar, AltGr…) ou que uma ação do app usa saem.
pub fn conferirAtalhos(kb: *const atalhos.Personalizados) void {
    for (cfg.slice()) |*snd| if (snd.key) |cb| {
        if (atalhos.Personalizados.sozinha(cb) != .ok or kb.dono(cb, null) != null) snd.key = null;
    };
}

/// O som que já toca com esta combinação (Configurações → Atalhos de teclado avisa).
pub fn somDoAtalho(cb: comb.Combinacao) ?[]const u8 {
    const i = cfg.keyOwner(cb, null) orelse return null;
    return cfg.sounds[i].name();
}

/// O nome do último som tocado direto na call por Buscar sons (para o aviso, se não tocar).
var busca_nome: [mesa.name_max]u8 = undefined;
var busca_nome_len: usize = 0;

pub fn lembrarNomeBusca(nome: []const u8) void {
    const n = @min(nome.len, busca_nome.len);
    @memcpy(busca_nome[0..n], nome[0..n]);
    busca_nome_len = n;
}

pub fn nomeBusca() []const u8 {
    return busca_nome[0..busca_nome_len];
}

fn failNotice(ctx: *d.Ctx, failed: u32) void {
    const slot: usize = (failed >> 8) -| 1;
    // O som pelo lugar fixo; o tocado direto de Buscar sons pelo nome guardado. Um som que
    // já saiu da lista não ganha aviso.
    const name = if (slot == mesa_audio.busca_call_slot)
        (if (busca_nome_len > 0) busca_nome[0..busca_nome_len] else return)
    else if (slot < mesa.max_sounds)
        (if (cfg.indexOf(@intCast(slot))) |i| cfg.sounds[i].name() else return)
    else
        return;
    switch (failed & 0xff) {
        1 => ctx.st.showToast(ctx.now_ms, true, "\"{s}\" passa de 10 MB", "\"{s}\" is over 10 MB", .{name}),
        2 => ctx.st.showToast(ctx.now_ms, true, "\"{s}\" passa de 60 s", "\"{s}\" is longer than 60 s", .{name}),
        3 => ctx.st.showToast(ctx.now_ms, true, "\"{s}\": use WAV, MP3 ou Ogg Opus", "\"{s}\": use WAV, MP3 or Ogg Opus", .{name}),
        4, 5 => ctx.st.showToast(ctx.now_ms, true, "\"{s}\" está estragado ou não tem som", "\"{s}\" is damaged or has no sound", .{name}),
        6 => ctx.st.showToast(ctx.now_ms, true, "o arquivo de \"{s}\" sumiu da pasta da mesa", "the file for \"{s}\" is gone from the soundboard folder", .{name}),
        mesa_audio.falha_saida => ctx.st.showToast(ctx.now_ms, true, "não há saída de som para tocar \"{s}\"", "there's no sound output to play \"{s}\"", .{name}),
        mesa_audio.falha_fora_call => ctx.st.showToast(ctx.now_ms, true, "\"{s}\" não tocou: você saiu da call", "\"{s}\" didn't play: you left the call", .{name}),
        else => ctx.st.showToast(ctx.now_ms, true, "sem memória para tocar \"{s}\"", "out of memory playing \"{s}\"", .{name}),
    }
}

// --- O painel (ui/mesa_painel.zig) ------------------------------------------------------

pub fn open(ctx: *d.Ctx, x: f32, y: f32) void {
    ctx.popup(.{ .mesa_som = .{ .x = x, .y = y } });
}

pub const draw = tela.draw;
pub const recebeSoltar = tela.recebeSoltar;
pub const arquivoSobre = tela.arquivoSobre;

// --- Pôr um som ------------------------------------------------------------------------

/// Esperando o arquivo do seletor do sistema.
var picking = false;
/// Quando chegou o primeiro arquivo do seletor: os outros dele vêm logo atrás.
var escolhendo_ms: i64 = 0;
var pick_cancelled = std.atomic.Value(bool).init(false);

pub fn startPick(ctx: *d.Ctx) void {
    if (cfg.n + importando() >= mesa.max_sounds) return ctx.st.showToast(ctx.now_ms, true, "a mesa já tem {d} sons", "the soundboard already has {d} sounds", .{mesa.max_sounds});
    picking = true;
    escolhendo_ms = 0;
    pick_cancelled.store(false, .release);
    ctx.act(.pick_board_sound);
}

/// O seletor fechou sem arquivo (da thread do diálogo).
pub fn cancelPick() void {
    pick_cancelled.store(true, .release);
}

pub fn pollCancel() void {
    if (pick_cancelled.swap(false, .acq_rel)) picking = false;
}

/// O seletor devolveu um arquivo: ele entra na mesa (por trás, `importar`). true: o arquivo
/// era daqui.
pub fn takePicked(st: *state.State, now_ms: i64, path: [:0]const u8) bool {
    if (!picking and (escolhendo_ms == 0 or now_ms - escolhendo_ms > 250)) return false;
    picking = false;
    importar(st, now_ms, path);
    // O seletor deixa escolher vários: os outros chegam neste mesmo quadro.
    escolhendo_ms = now_ms;
    return true;
}

/// Um arquivo entrando na mesa: lido, conferido e copiado numa thread (um arquivo de 10 MB
/// num disco lento não trava a interface); a interface só põe na lista quando acaba
/// (`colherImportacoes`, a cada quadro).
const Importacao = struct {
    /// 0: livre; 1: a thread trabalhando; 2: pronta para a interface; 3: esperando a vez.
    estado: std.atomic.Value(u8) = .init(0),
    path_buf: [4096]u8 = undefined,
    path_len: usize = 0,
    /// O nome da cópia na pasta da mesa, já reservado (nenhuma outra importação o pega).
    nome_buf: [mesa.file_max]u8 = undefined,
    nome_len: usize = 0,
    ms: u32 = 0,
    erro: ?mesa_audio.LoadError = null,
    /// A cópia não foi gravada (o disco recusou).
    nao_gravou: bool = false,

    fn path(im: *const Importacao) [:0]const u8 {
        return im.path_buf[0..im.path_len :0];
    }

    fn nome(im: *const Importacao) []const u8 {
        return im.nome_buf[0..im.nome_len];
    }
};

/// Quantas cabem de uma vez (soltar uma pasta inteira de sons), e quantas trabalham juntas.
const max_importacoes = 32;
const max_trabalhando = 3;
var importacoes: [max_importacoes]Importacao = @splat(.{});
/// O lote de agora: quantos entraram e o nome do último, para um aviso só no fim.
var lote_ok: usize = 0;
var lote_nome: [mesa.name_max]u8 = undefined;
var lote_nome_len: usize = 0;

/// Quantas estão a caminho (contam para o teto da mesa).
fn importando() usize {
    var n: usize = 0;
    for (&importacoes) |*im| {
        if (im.estado.load(.acquire) != 0) n += 1;
    }
    return n;
}

/// Os nomes já usados: os da lista e os das cópias ainda sendo gravadas.
const Tomados = struct {
    pub fn usesFile(_: Tomados, name: []const u8) bool {
        if (cfg.usesFile(name)) return true;
        for (&importacoes) |*im| {
            if (im.estado.load(.acquire) != 0 and std.mem.eql(u8, im.nome(), name)) return true;
        }
        return false;
    }
};

/// Um arquivo de áudio local (pelo seletor ou solto em cima do painel) entra na mesa, por trás.
pub fn importar(st: *state.State, now_ms: i64, path: [:0]const u8) void {
    if (cfg.n + importando() >= mesa.max_sounds) return st.showToast(now_ms, true, "a mesa já tem {d} sons", "the soundboard already has {d} sounds", .{mesa.max_sounds});
    const im = for (&importacoes) |*x| {
        if (x.estado.load(.acquire) == 0) break x;
    } else return st.showToast(now_ms, true, "espere os sons que estão entrando na mesa", "wait for the sounds being added to the soundboard", .{});
    if (path.len >= im.path_buf.len) return st.showToast(now_ms, true, "não consegui ler o arquivo", "couldn't read the file", .{});
    var nb: [mesa.file_max]u8 = undefined;
    const name = mesa.copyName(&nb, path, Tomados{});
    if (name.len == 0) return st.showToast(now_ms, true, "não consegui copiar o arquivo para a pasta do larperCord", "couldn't copy the file into larperCord's folder", .{});
    im.* = .{};
    @memcpy(im.path_buf[0..path.len], path);
    im.path_buf[path.len] = 0;
    im.path_len = path.len;
    @memcpy(im.nome_buf[0..name.len], name);
    im.nome_len = name.len;
    im.estado.store(3, .release);
    comecarImportacoes();
    var db: [mesa.name_max]u8 = undefined;
    const n = importando();
    if (n > 1)
        st.showToast(now_ms, false, "pondo {d} sons na mesa…", "adding {d} sounds to the soundboard…", .{n})
    else
        st.showToast(now_ms, false, "pondo na mesa: {s}…", "adding to the soundboard: {s}…", .{mesa.displayName(&db, path)});
}

/// As que esperam começam, poucas de cada vez.
fn comecarImportacoes() void {
    var trabalhando: usize = 0;
    for (&importacoes) |*im| {
        if (im.estado.load(.acquire) == 1) trabalhando += 1;
    }
    for (&importacoes) |*im| {
        if (trabalhando >= max_trabalhando) return;
        if (im.estado.load(.acquire) != 3) continue;
        im.estado.store(1, .release);
        trabalhando += 1;
        const t = c.SDL_CreateThread(importarMain, "mesa-importa", im) orelse {
            // Sem thread: faz aqui mesmo (é raro, e o arquivo entra do mesmo jeito).
            _ = importarMain(im);
            continue;
        };
        c.SDL_DetachThread(t);
    }
}

/// Na thread: lê, confere (só o cabeçalho: o formato e a duração) e grava a cópia.
fn importarMain(arg: ?*anyopaque) callconv(.c) c_int {
    const im: *Importacao = @ptrCast(@alignCast(arg.?));
    defer im.estado.store(2, .release);
    const bytes = mesa_audio.readFile(im.path()) catch |e| {
        im.erro = e;
        return 0;
    };
    defer c.SDL_free(@constCast(bytes.ptr));
    im.ms = mesa.check(std.heap.c_allocator, bytes, mesa.max_ms) catch |e| {
        im.erro = e;
        return 0;
    };
    var pb: [600]u8 = undefined;
    const dst = mesa_audio.soundPath(&pb, im.nome()) orelse {
        im.nao_gravou = true;
        return 0;
    };
    if (std.mem.lastIndexOfScalar(u8, dst, '/')) |slash| _ = fsutil.ensureDir(dst[0..slash]);
    // Pelo SDL: nome com acento funciona também no Windows.
    if (!c.SDL_SaveFile(dst.ptr, bytes.ptr, bytes.len)) {
        _ = c.SDL_RemovePath(dst.ptr);
        im.nao_gravou = true;
    }
    return 0;
}

/// A cada quadro: as importações que acabaram entram na lista (ou dizem por que não).
/// Um nome de arquivo que ninguém usa na pasta da mesa.
pub fn arquivoLivre(buf: []u8, nome: []const u8) []const u8 {
    return mesa.copyName(buf, nome, Tomados{});
}

pub fn cheia() bool {
    return cfg.n + importando() >= mesa.max_sounds;
}

/// Um som já gravado na pasta entra na lista, na pasta `cat`. Devolve o lugar fixo dele.
pub fn porPronto(ctx: *d.Ctx, nome: []const u8, arquivo: []const u8, ms: u32, cat: []const u8) ?u8 {
    const i = cfg.add(nome, arquivo) orelse {
        var pb: [600]u8 = undefined;
        if (mesa_audio.soundPath(&pb, arquivo)) |p| _ = c.SDL_RemovePath(p.ptr);
        ctx.st.showToast(ctx.now_ms, true, "a mesa já tem {d} sons", "the soundboard already has {d} sounds", .{mesa.max_sounds});
        return null;
    };
    cfg.sounds[i].ms = ms;
    if (cfg.garantirPasta(cat) != null) cfg.sounds[i].setCat(cat);
    return cfg.sounds[i].id;
}

fn colherImportacoes(ctx: *d.Ctx) void {
    comecarImportacoes();
    if (importando() > 0) anim.every(100);
    defer if (lote_ok > 0 and importando() == 0) {
        if (lote_ok == 1)
            ctx.st.showToast(ctx.now_ms, false, "som novo na mesa: {s}", "new sound on the soundboard: {s}", .{lote_nome[0..lote_nome_len]})
        else
            ctx.st.showToast(ctx.now_ms, false, "{d} sons novos na mesa", "{d} new sounds on the soundboard", .{lote_ok});
        lote_ok = 0;
    };
    for (&importacoes) |*im| {
        if (im.estado.load(.acquire) != 2) continue;
        defer im.estado.store(0, .release);
        if (im.erro) |e| {
            importFailed(ctx.st, ctx.now_ms, e);
            continue;
        }
        if (im.nao_gravou) {
            ctx.st.showToast(ctx.now_ms, true, "não consegui copiar o arquivo para a pasta do larperCord", "couldn't copy the file into larperCord's folder", .{});
            continue;
        }
        var db: [mesa.name_max]u8 = undefined;
        const shown = mesa.displayName(&db, im.path());
        const i = cfg.add(shown, im.nome()) orelse {
            // Lotou enquanto isso (Buscar sons pôs outro): a cópia não fica órfã.
            var pb: [600]u8 = undefined;
            if (mesa_audio.soundPath(&pb, im.nome())) |p| _ = c.SDL_RemovePath(p.ptr);
            ctx.st.showToast(ctx.now_ms, true, "a mesa já tem {d} sons", "the soundboard already has {d} sounds", .{mesa.max_sounds});
            continue;
        };
        cfg.sounds[i].ms = im.ms;
        // Com uma pasta aberta no painel, o som entra nela.
        cfg.sounds[i].setCat(tela.pastaAberta());
        lote_ok += 1;
        lote_nome_len = shown.len;
        @memcpy(lote_nome[0..shown.len], shown);
    }
}

fn importFailed(st: *state.State, now_ms: i64, e: mesa_audio.LoadError) void {
    switch (e) {
        error.TooBig => st.showToast(now_ms, true, "o arquivo passa de 10 MB", "the file is over 10 MB", .{}),
        error.TooLong => st.showToast(now_ms, true, "o som passa de 60 s", "the sound is longer than 60 s", .{}),
        error.Unsupported => st.showToast(now_ms, true, "use WAV, MP3 ou Ogg Opus", "use WAV, MP3 or Ogg Opus", .{}),
        error.Corrupt => st.showToast(now_ms, true, "o arquivo está estragado ou incompleto", "the file is damaged or incomplete", .{}),
        error.Empty => st.showToast(now_ms, true, "o arquivo não tem som", "the file has no sound", .{}),
        error.Read => st.showToast(now_ms, true, "não consegui ler o arquivo", "couldn't read the file", .{}),
        error.OutOfMemory => st.showToast(now_ms, true, "sem memória para abrir o som", "out of memory opening the sound", .{}),
    }
}

/// Tira o som `i` e, se ninguém mais usa, a cópia dele. Só ele para de tocar: os outros
/// seguem pelo lugar fixo deles.
pub fn remove(i: usize) void {
    if (i >= cfg.n) return;
    @import("estudio.zig").tirarSom(cfg.sounds[i].id);
    mesa_audio.esquecerLugar(cfg.sounds[i].id);
    voz_audio.wakeBoard();
    var fb: [mesa.file_max]u8 = undefined;
    const file = cfg.sounds[i].file();
    @memcpy(fb[0..file.len], file);
    cfg.remove(i);
    if (cfg.usesFile(fb[0..file.len])) return;
    var pb: [600]u8 = undefined;
    if (mesa_audio.soundPath(&pb, fb[0..file.len])) |p| _ = c.SDL_RemovePath(p.ptr);
}

// --- Configurações → Voz -----------------------------------------------------------------

/// O som sendo renomeado (o lugar fixo dele).
var renaming: ?u8 = null;
var rename_buf: [mesa.name_max + 1:0]u8 = @splat(0);
var rename_focus = false;

/// A seção da mesa de som na página Voz. `p` é a página das configurações.
pub fn section(p: anytype) void {
    const ctx = p.ctx;
    const s = &ctx.st.settings;
    p.divider();
    p.heading(i18n.tr("Mesa de som", "Soundboard"));
    p.toggle(i18n.tr("Mesa de som", "Soundboard"), i18n.tr("Os seus sons tocados para dentro do microfone numa call, pelo botão na faixa de voz, por atalhos ou pelo larpercord ctl. Tocar um som transmite, mesmo com a detecção de voz parada ou a tecla do aperte para falar solta; mudo, nada sai.", "Your own sounds played into your microphone in a call, from the button on the voice bar, shortcuts or larpercord ctl. Playing a sound transmits, even with voice activity idle or the push-to-talk key up; muted, nothing goes out."), &s.voice_soundboard);
    if (!s.voice_soundboard) return;
    p.toggle(i18n.tr("Ouvir também", "Hear it too"), i18n.tr("Numa call, o som também toca nos seus fones. Fora de uma call ele sempre toca só para você.", "In a call, the sound also plays in your headphones. Outside a call it always plays only for you."), &s.soundboard_monitor);
    p.toggle(i18n.tr("Um por cima do outro", "Overlap sounds"), i18n.tr("Um som novo toca junto com o que já está tocando (até 8). Desligado, ele corta o anterior.", "A new sound plays along with the one already playing (up to 8). Off, it cuts the previous one."), &s.soundboard_overlap);
    p.toggle(i18n.tr("Gravar vozes", "Record voices"), i18n.tr("Uma aba na mesa para salvar os últimos segundos de uma pessoa da call como um som. Só na memória até você salvar.", "A soundboard tab to save the last seconds of one person in the call as a sound. Only in memory until you save."), &s.soundboard_record);
    p.toggle(i18n.tr("Fila", "Queue"), i18n.tr("Um som novo espera o que toca acabar. Os que têm modo próprio (segurar, por cima…) não esperam.", "A new sound waits for the one playing to finish. Sounds with their own mode (hold, overlap…) don't wait."), &s.soundboard_queue);
    p.toggle(i18n.tr("Baixar o microfone enquanto um som toca", "Lower your mic while a sound plays"), i18n.tr("Numa call, a sua voz fica mais baixa que o som e volta sozinha quando ele acaba.", "In a call, your voice gets quieter than the sound and comes back when it ends."), &s.soundboard_duck);
    if (s.soundboard_duck) {
        var v_duck: f32 = @floatFromInt(s.soundboard_duck_level);
        p.slider(i18n.tr("Quanto do microfone fica", "How much of your mic stays"), &v_duck, 0, 90, "{d:.0}%", 5);
        s.soundboard_duck_level = @intFromFloat(std.math.clamp(@round(v_duck), 0, 90));
    }
    p.toggle(i18n.tr("Recentes e mais tocados", "Recent and most played"), i18n.tr("Conta o que você toca para montar essas duas listas na mesa. Só neste computador.", "Counts what you play to build these two lists on the soundboard. Only on this computer."), &s.soundboard_history);
    if (p.buttonSoft(i18n.tr("Esquecer o que toquei", "Forget what I played"))) esquecerUso();
    // Os mesmos dois volumes do painel.
    var v_call: f32 = @floatFromInt(s.soundboard_volume);
    p.slider(i18n.tr("Volume da mesa na call", "Soundboard volume in the call"), &v_call, 0, 100, "{d:.0}%", 1);
    s.soundboard_volume = @intFromFloat(std.math.clamp(@round(v_call), 0, 100));
    var v_me: f32 = @floatFromInt(s.soundboard_monitor_volume);
    p.slider(i18n.tr("Volume que você ouve", "Volume you hear"), &v_me, 0, 100, "{d:.0}%", 1);
    s.soundboard_monitor_volume = @intFromFloat(std.math.clamp(@round(v_me), 0, 100));
    p.note(i18n.tr("Na call: o que os outros ouvem. Você: o \"Ouvir também\", os sons fora de uma call e as prévias de Buscar sons.", "In the call: what the others hear. You: \"Hear it too\", sounds outside a call and the Find sounds previews."));
    p.note(i18n.tr("WAV, MP3 ou Ogg Opus, até 10 MB e 60 s. O arquivo é copiado para a pasta mesa do larperCord, nas configurações; vale para todas as contas.", "WAV, MP3 or Ogg Opus, up to 10 MB and 60 s. The file is copied into larperCord's mesa folder, in the settings; it's the same for every account."));
    p.note(i18n.tr("Atalhos funcionam com a janela em foco. Para um atalho do sistema, use larpercord ctl sound-play <nome>.", "Shortcuts work while the window is focused. For a system shortcut, use larpercord ctl sound-play <name>."));
    p.y += 4;
    var i: usize = 0;
    while (i < cfg.n) : (i += 1) {
        if (soundRow(p, i)) break;
    }
    if (p.button(i18n.tr("Adicionar som…", "Add sound…"), false)) startPick(ctx);
    if (mesa_audio.playingMask().any()) {
        p.sameLine();
        if (p.buttonSoft(i18n.tr("Parar tudo", "Stop all"))) stopAll();
        anim.every(if (anim.on(.voz)) 50 else 250);
    }
}

fn esquecerUso() void {
    for (cfg.slice()) |*snd| {
        snd.vezes = 0;
        snd.ultima = 0;
    }
    cfg.dirty = true;
}

/// Uma linha: tocar, o nome (clique para renomear), o atalho, tirar e o volume embaixo.
/// true: a lista mudou (o som saiu) e o resto fica para o próximo quadro.
fn soundRow(p: anytype, i: usize) bool {
    const ctx = p.ctx;
    const snd = &cfg.sounds[i];
    const sid = snd.id;
    const y0 = p.y;
    const base = id_page + @as(usize, sid) * 8;
    const playing = mesa_audio.playingMask().has(sid);

    // Tocar; tocando, vira parar, com o anel de quanto já foi.
    const play_r: d.Rect = .{ .x = p.x, .y = y0, .w = 36, .h = 36 };
    const ph = d.hit(ctx, base, play_r);
    qa.mark(play_r, "mesa-play:{d}", .{i});
    const cx = play_r.x + 18;
    const cy = play_r.y + 18;
    d.circle(p.dl, cx, cy, 16, (if (playing) ctx.col(.online) else ctx.col(.accent)).mix(d.Rgba.white, if (ph.hovered) 0.1 else 0));
    if (playing) {
        d.rect(p.dl, .{ .x = cx - 5, .y = cy - 5, .w = 10, .h = 10 }, ctx.col(.accent_text), 2);
        if (anim.on(.voz)) if (mesa_audio.progressoDe(sid)) |k| {
            const a0 = -std.math.pi / 2.0;
            c.ImDrawList_PathArcTo(p.dl, d.v(cx, cy), 19, a0, a0 + std.math.clamp(k, 0, 1) * std.math.tau, 40);
            c.ImDrawList_PathStroke(p.dl, ctx.col(.online).u(), 2.5, 0);
        };
        qa.mark(play_r, "mesa-tocando:{d}", .{i});
    } else c.ImDrawList_AddTriangleFilled(p.dl, d.v(cx - 4, cy - 7), d.v(cx - 4, cy + 7), d.v(cx + 7, cy), ctx.col(.accent_text).u());
    d.tip(ctx, play_r, if (playing) i18n.tr("Parar", "Stop") else i18n.tr("Tocar", "Play"), ph.hovered);
    if (ph.clicked) {
        if (playing) pararSom(sid) else playUi(ctx, i);
    }

    // Tirar.
    const del_r: d.Rect = .{ .x = p.x + p.w - 32, .y = y0 + 2, .w = 32, .h = 32 };
    const dh = d.hit(ctx, base + 1, del_r);
    qa.mark(del_r, "mesa-tirar:{d}", .{i});
    if (dh.hovered) d.rect(p.dl, del_r, ctx.col(.hover), 7);
    const ink = if (dh.hovered) ctx.col(.danger) else ctx.col(.muted);
    d.line(p.dl, del_r.x + 11, del_r.y + 11, del_r.x + 21, del_r.y + 21, ink, 1.8);
    d.line(p.dl, del_r.x + 21, del_r.y + 11, del_r.x + 11, del_r.y + 21, ink, 1.8);
    d.tip(ctx, del_r, i18n.tr("Tirar da mesa", "Remove from the soundboard"), dh.hovered);

    // O atalho: clique para trocar, botão direito tira.
    var kb: [32]u8 = undefined;
    const waiting = if (capturing) |cap| cap.id == sid and cap.onde == .pagina else false;
    const key_label = if (waiting) i18n.tr("aperte a combinação…", "press the keys…") else if (snd.key) |cb| cb.format(&kb) else i18n.tr("sem atalho", "no shortcut");
    const kw = @max(d.width(p.font(.medium), 13, key_label) + 24, 96);
    const key_r: d.Rect = .{ .x = del_r.x - 8 - kw, .y = y0 + 3, .w = kw, .h = 30 };
    const kh = d.hit(ctx, base + 2, key_r);
    qa.mark(key_r, "mesa-atalho:{d}", .{i});
    d.rect(p.dl, key_r, ctx.col(.rail).mix(ctx.col(.elevated), if (kh.hovered) 0.4 else 0.2), ctx.th.radius);
    d.border(p.dl, key_r, if (waiting) ctx.col(.accent) else ctx.col(.border), ctx.th.radius, if (waiting) 2 else 1);
    _ = d.textClipped(p.dl, p.font(.medium), 13, key_r.x + 12, d.centerY(key_r, 13), if (waiting) ctx.col(.accent) else if (snd.key != null) ctx.col(.text) else ctx.col(.faint), key_label, key_r.w - 20);
    d.tip(ctx, key_r, i18n.tr("Clique para escolher; botão direito tira", "Click to choose; right-click removes it"), kh.hovered);
    if (kh.clicked) capturing = if (waiting) null else .{ .id = sid, .onde = .pagina };
    if (kh.right and snd.key != null) {
        snd.key = null;
        cfg.dirty = true;
    }

    // O nome: clique para renomear (Enter grava, Esc cancela).
    const name_x = play_r.right() + 12;
    const name_w = @max(key_r.x - 12 - name_x, 40);
    const name_r: d.Rect = .{ .x = name_x, .y = y0 + 3, .w = name_w, .h = 30 };
    if (renaming != null and renaming.? == sid) {
        const fs: f32 = 15;
        c.ImGui_PushFontFloat(p.font(.medium), fs * d.text_scale);
        c.ImGui_SetCursorScreenPos(d.v(name_r.x, name_r.y + 2));
        c.ImGui_SetNextItemWidth(name_r.w);
        if (rename_focus and !@import("coleta.zig").ativa) {
            c.ImGui_SetKeyboardFocusHere();
            rename_focus = false;
        }
        const done = c.ImGui_InputText("##mesa-nome", &rename_buf, rename_buf.len, c.ImGuiInputTextFlags_EnterReturnsTrue);
        const left = c.ImGui_IsItemDeactivated();
        c.ImGui_PopFont();
        if (c.ImGui_IsKeyPressed(c.ImGuiKey_Escape)) {
            renaming = null;
        } else if (done or left) {
            const v = std.mem.trim(u8, std.mem.sliceTo(&rename_buf, 0), " ");
            if (v.len > 0) {
                snd.setName(v);
                cfg.dirty = true;
            }
            renaming = null;
        }
    } else {
        const nh = d.hit(ctx, base + 3, name_r);
        qa.mark(name_r, "mesa-nome:{d}", .{i});
        if (nh.hovered) d.rect(p.dl, name_r, ctx.col(.hover).alpha(0.6), 6);
        const lw = d.textClipped(p.dl, p.font(.medium), 15, name_r.x + 6, d.centerY(name_r, 15), ctx.col(.text), snd.name(), name_r.w - 12);
        p.markText(.{ .x = name_r.x + 6, .y = name_r.y + 6, .w = lw, .h = 18 });
        d.tip(ctx, name_r, i18n.tr("Clique para renomear", "Click to rename"), nh.hovered);
        if (nh.clicked) {
            renaming = sid;
            rename_focus = true;
            @memset(&rename_buf, 0);
            @memcpy(rename_buf[0..snd.name().len], snd.name());
        }
    }

    // Volume (0..200%, 100 no meio).
    const tr: d.Rect = .{ .x = p.x + 50, .y = y0 + 50, .w = @max(p.w - 110, 40), .h = 6 };
    const hr: d.Rect = .{ .x = tr.x - 6, .y = tr.y - 10, .w = tr.w + 12, .h = 26 };
    const hb = d.hit(ctx, base + 4, hr);
    qa.mark(hr, "mesa-vol:{d}", .{i});
    if (hb.held) {
        const v: u8 = @intFromFloat(std.math.round(std.math.clamp((ctx.mouse.x - tr.x) / tr.w, 0, 1) * 200));
        if (v != snd.volume) {
            snd.volume = v;
            cfg.dirty = true;
        }
    }
    const k = @as(f32, @floatFromInt(@min(snd.volume, 200))) / 200;
    d.rect(p.dl, tr, ctx.col(.elevated).mix(ctx.col(.text), 0.08), 3);
    d.rect(p.dl, .{ .x = tr.x, .y = tr.y, .w = tr.w * k, .h = tr.h }, ctx.col(.accent), 3);
    d.line(p.dl, tr.x + tr.w / 2, tr.y - 3, tr.x + tr.w / 2, tr.bottom() + 3, ctx.col(.faint), 1);
    const knob: d.Rect = .{ .x = tr.x + tr.w * k - 5, .y = tr.y - 7, .w = 10, .h = 20 };
    d.rect(p.dl, knob, d.Rgba.white, 3);
    d.border(p.dl, knob, ctx.col(.border), 3, 1);
    var vb: [16]u8 = undefined;
    const vt = std.fmt.bufPrint(&vb, "{d}%", .{snd.volume}) catch "";
    d.text(p.dl, p.font(.semibold), 13, p.x + p.w - d.width(p.font(.semibold), 13, vt), tr.y - 5, ctx.col(.muted), vt);

    p.y = y0 + 74;
    d.line(p.dl, p.x, p.y - 6, p.x + p.w, p.y - 6, ctx.col(.border), 1);
    p.y += 8;
    if (dh.clicked) {
        if (renaming != null and renaming.? == sid) renaming = null;
        if (capturing) |cap| if (cap.id == sid) {
            capturing = null;
        };
        remove(i);
        return true;
    }
    return false;
}
