//! A mesa de som na interface: o painel que abre na faixa de voz (uma grade com os sons
//! da pessoa), a seção dela em Configurações → Voz (pôr, renomear, volume, atalho e
//! tirar), os atalhos dentro da janela e o que o `larpercord ctl` chama. A lista mora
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
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const dropdown = @import("dropdown.zig");
const teclas = @import("teclas.zig");
const atalhos = @import("atalhos.zig");
const popup = @import("popup.zig");
const moldura = @import("moldura.zig");
const state = @import("state.zig");
const S = @import("settings_state.zig");
const estado = @import("mesa_estado.zig");
const mesa = @import("../core/mesa_som.zig");
const comb = @import("../core/combinacao.zig");
const dobrar = @import("../core/busca_opcoes.zig").dobrar;
const mesa_audio = @import("../net/mesa_audio.zig");
const voz_audio = @import("../net/voz_audio.zig");
const fsutil = @import("../platform/fsutil.zig");
const busca = @import("sons_busca_ui.zig");

/// A lista de sons (do settings.kdl; vale para todas as contas).
pub var cfg: mesa.Config = .{};

/// Ids de `d.hit` (longe dos das outras telas: grep 0xE5).
const id_panel: usize = 0xE5000;
const id_page: usize = 0xE5400;

// --- Tocar ---------------------------------------------------------------------------------

pub const Play = enum { ok, off, no_sound, muted, busy, bad_name };

/// Mudo, surdo ou mutado pelo servidor numa call: nada sai, então nada toca.
pub fn blocked(ctx_st: *const state.State, server_muted: bool) bool {
    return ctx_st.voice != null and (ctx_st.muted or ctx_st.deafened or server_muted);
}

/// Velocidade/pitch da sessão (50..200%, 100 = normal), em tempo real: vale também para o
/// que já está tocando (net/mesa_audio.zig `velocidade`, lida a cada bloco).
var fx_pitch: u16 = 100;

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
    var req: mesa_audio.Req = .{
        .gain = snd.gain(),
        .loop = if (local_only) false else snd.loop,
        .local_only = local_only,
        .trim_start_ms = snd.trim_start_ms,
        .trim_end_ms = snd.trim_end_ms,
        .slot = snd.id,
        .gen = mesa_audio.vezDoLugar(snd.id),
        .overlap = if (local_only) true else s.soundboard_overlap,
    };
    var pb: [600]u8 = undefined;
    const path = mesa_audio.soundPath(&pb, snd.file()) orelse return .bad_name;
    if (!req.setPath(path)) return .bad_name;
    // Parado pelo botão dele antes: o pedido novo toca.
    mesa_audio.liberarLugar(snd.id);
    if (!mesa_audio.request(req)) return .busy;
    voz_audio.wakeBoard();
    return .ok;
}

pub fn stopAll() void {
    mesa_audio.stopAll();
    voz_audio.wakeBoard();
}

/// Para só o som de lugar fixo `id`.
fn pararSom(id: u8) void {
    mesa_audio.pararLugar(id);
    voz_audio.wakeBoard();
}

fn serverMuted(ctx: *d.Ctx) bool {
    const f = ctx.store.voiceFlags(ctx.store.me);
    return f.deaf or f.serverMuted();
}

/// O clique (ou o atalho) num som, com o aviso quando não toca.
fn playUi(ctx: *d.Ctx, i: usize) void {
    playUiEx(ctx, i, false);
}

fn playUiEx(ctx: *d.Ctx, i: usize, local_only: bool) void {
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
var painel: estado.Painel = .{};
/// Esperando a combinação nova de um som (Configurações → Voz ou o editor do painel).
var capturing: ?estado.Captura = null;

fn frameAgora() i64 {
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
    // A duração que quem decodifica descobriu ao tocar fica no som (o cartão mostra).
    for (cfg.slice()) |*snd| if (mesa_audio.tomarDuracao(snd.id)) |ms| if (snd.ms != ms) {
        snd.ms = ms;
        cfg.dirty = true;
    };
    colherImportacoes(ctx);
    // A lista mudou (pôs, tirou, renomeou, volume, atalho): vai para o settings.kdl.
    if (cfg.dirty and !c.ImGui_IsMouseDown(0)) {
        cfg.dirty = false;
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
    const looping = mesa_audio.loopingMask();
    for (cfg.constSlice(), 0..) |*snd, i| if (snd.key) |cb| if (teclas.hit(ctx.io, cb, false)) {
        if (digitando and !atalhos.somDigitando(cb)) continue;
        // Em loop: o atalho dele para (em vez de empilhar outro por cima).
        if (looping.has(snd.id)) pararSom(snd.id) else playUi(ctx, i);
    };
    return false;
}

/// A troca de atalho no editor do painel fica com o Esc (só cancela a troca, o painel
/// continua aberto: ui/popup.zig).
pub fn ownsEsc() bool {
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

// --- O painel (faixa de voz) -----------------------------------------------------------

pub fn open(ctx: *d.Ctx, x: f32, y: f32) void {
    ctx.popup(.{ .mesa_som = .{ .x = x, .y = y } });
}

/// Quanto a grade do painel rolou.
var grid_scroll: f32 = 0;
/// O volume aberto embaixo das abas (o botão do alto-falante).
var vol_aberto = false;
/// A velocidade/pitch aberta embaixo das abas.
var fx_aberto = false;
/// Mexeu num volume: grava quando soltar o mouse.
var vol_mudou = false;
/// Quando cada botão foi clicado (o pulinho), pelo lugar fixo.
var clicado_ms: [mesa.max_sounds]i64 = @splat(0);
/// Onde o painel foi desenhado por último: um arquivo solto em cima dele entra na mesa;
/// fora dele, vai para onde iria sem o painel (o anexo da conversa).
var painel_rect: d.Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 };

/// Busca local em "Seus sons".
var busca_local: [65]u8 = @splat(0);
/// Categoria selecionada: "" = Todos, "\x01" = Favoritos, outro texto = categoria.
var cat_filtro: [mesa.cat_max + 1]u8 = @splat(0);
var cat_filtro_len: usize = 0;

/// Onde o arraste para reordenar começou e se já passou de um clique (o som arrastado é
/// `painel.arraste`, pelo lugar fixo).
var drag_start: c.ImVec2 = .{ .x = 0, .y = 0 };
var drag_ativo = false;

/// O menu do botão direito num som da grade (o som é `painel.menu`).
var ctx_menu_anchor: d.Rect = .{ .x = 0, .y = 0, .w = 1, .h = 1 };
var ctx_menu_key: u8 = 0;

/// Os textos do editor rápido (o som é `painel.editando`).
var edit_nome: [mesa.name_max + 1]u8 = @splat(0);
var edit_emoji: [mesa.emoji_max + 1]u8 = @splat(0);
var edit_cat: [mesa.cat_max + 1]u8 = @splat(0);
var edit_trim_drag: u8 = 0; // 0 = nenhum, 1 = início, 2 = fim

const largura: f32 = 440;
const abas_h: f32 = 26;
const vol_h: f32 = 74;
const fx_h: f32 = 74;
const cols: usize = 3;
const tile_h: f32 = 64;
const gap: f32 = 8;
const rodape_h: f32 = 98;
/// O rodapé da aba Buscar sons (o "Parar tudo").
const rodape_busca_h: f32 = 46;
/// As categorias: a altura de uma linha de chips e o espaço entre eles.
const chip_h: f32 = 24;
const chip_gap: f32 = 5;
const max_cats = 32;

const cores_som = [_]u32{ 0, 0xE74C3C, 0xE67E22, 0xF1C40F, 0x2ECC71, 0x1ABC9C, 0x3498DB, 0x9B59B6, 0xFF5599 };
const emojis_rapidos = [_][]const u8{ "🔥", "💀", "💨", "🎺", "😂", "🔊" };

/// Onde o corpo começa, contado do alto do painel: o cabeçalho, as abas e o painel aberto.
fn topoCorpo() f32 {
    const extra: f32 = if (vol_aberto) vol_h + 10 else if (fx_aberto) fx_h + 10 else 0;
    return moldura.cab_h + 12 + abas_h + 12 + extra;
}

fn abrirEditor(id: u8) void {
    const i = cfg.indexOf(id) orelse return;
    painel.editando = id;
    vol_aberto = false;
    fx_aberto = false;
    edit_trim_drag = 0;
    const s = &cfg.sounds[i];
    @memset(&edit_nome, 0);
    @memcpy(edit_nome[0..s.name_len], s.name());
    @memset(&edit_emoji, 0);
    @memcpy(edit_emoji[0..s.emoji_len], s.emoji());
    @memset(&edit_cat, 0);
    @memcpy(edit_cat[0..s.cat_len], s.cat());
}

/// Grava os textos do editor no som dele, pelo lugar fixo (core/mesa_som.zig `editar`).
fn salvarEditorTextos(id: u8) void {
    _ = cfg.editar(id, std.mem.sliceTo(&edit_nome, 0), std.mem.sliceTo(&edit_emoji, 0), std.mem.sliceTo(&edit_cat, 0));
}

fn fecharEditor() void {
    painel.editando = null;
    if (capturing) |cap| if (cap.onde == .painel) {
        capturing = null;
    };
}

fn temFavoritos() bool {
    for (cfg.constSlice()) |*s| if (s.favorite) return true;
    return false;
}

/// Coleta categorias únicas existentes nos sons (em ordem de aparição), sem diferença de
/// maiúsculas nem de acentos.
fn coletarCategorias(out: *[max_cats][]const u8) usize {
    var n: usize = 0;
    for (cfg.constSlice()) |*s| {
        const ct = s.cat();
        if (ct.len == 0) continue;
        const ja = for (out[0..n]) |e| {
            if (mesa.mesmaCategoria(e, ct)) break true;
        } else false;
        if (ja) continue;
        if (n >= out.len) break;
        out[n] = ct;
        n += 1;
    }
    return n;
}

fn filtroFavoritos() bool {
    return cat_filtro_len == 1 and cat_filtro[0] == 1;
}

/// Monta a lista de índices visíveis em `out` (favoritos primeiro, filtrado por busca e categoria).
fn montarVisiveis(out: *[mesa.max_sounds]usize) usize {
    const q_raw = std.mem.trim(u8, std.mem.sliceTo(&busca_local, 0), " \t\r\n");
    var qb: [128]u8 = undefined;
    const q = dobrar(&qb, null, q_raw);
    const cf = cat_filtro[0..cat_filtro_len];
    const so_fav = filtroFavoritos();
    var n: usize = 0;
    // Passada 0 = favoritos, passada 1 = demais.
    for (0..2) |pass| {
        const want_fav = pass == 0;
        if (so_fav and !want_fav) continue;
        for (cfg.constSlice(), 0..) |*s, i| {
            if (s.favorite != want_fav) continue;
            if (!so_fav and cf.len > 0 and !mesa.mesmaCategoria(s.cat(), cf)) continue;
            if (q.len > 0) {
                var nb: [128]u8 = undefined;
                var cb: [64]u8 = undefined;
                const ok_n = std.mem.indexOf(u8, dobrar(&nb, null, s.name()), q) != null;
                const ok_c = s.cat_len > 0 and std.mem.indexOf(u8, dobrar(&cb, null, s.cat()), q) != null;
                const ok_e = s.emoji_len > 0 and std.mem.indexOf(u8, s.emoji(), q_raw) != null;
                if (!ok_n and !ok_c and !ok_e) continue;
            }
            out[n] = i;
            n += 1;
        }
    }
    return n;
}

/// Um arquivo solto na janela em (x, y) (os pontos da interface) vai para a mesa: só em
/// cima do painel aberto. Fora dele, vai para onde iria sem o painel.
pub fn recebeSoltar(st: *const state.State, x: f32, y: f32) bool {
    if (st.popup != .mesa_som) return false;
    // Os eventos chegam antes do desenho do quadro: vale o do quadro anterior.
    if (!painel.aberto(frameAgora())) return false;
    return painel_rect.contains(x, y);
}

/// O painel: as abas, o volume/velocidade, busca, categorias, a grade de sons e o rodapé.
pub fn draw(ctx: *d.Ctx, x: f32, y: f32) void {
    const s = &ctx.st.settings;
    // Fechou (Esc, clique fora) e abriu de novo: o editor, o menu e o arraste de antes saem.
    if (painel.quadro(frameAgora())) {
        drag_ativo = false;
        edit_trim_drag = 0;
        if (capturing) |cap| if (cap.onde == .painel) {
            capturing = null;
        };
    }
    painel.conferir(&cfg);
    const editando = painel.editando != null;
    const find = !editando and busca.aba == 1;

    var cats: [max_cats][]const u8 = undefined;
    const n_cats = coletarCategorias(&cats);
    const tem_fav = temFavoritos();
    const mostra_cats = cfg.n > 0 and (tem_fav or n_cats > 0);
    if (filtroFavoritos() and !tem_fav) {
        cat_filtro_len = 0;
    } else if (cat_filtro_len > 0 and !filtroFavoritos()) {
        const cf = cat_filtro[0..cat_filtro_len];
        const ok = for (cats[0..n_cats]) |ct| {
            if (mesa.mesmaCategoria(ct, cf)) break true;
        } else false;
        if (!ok) cat_filtro_len = 0;
    }

    var vis: [mesa.max_sounds]usize = undefined;
    const n_vis = montarVisiveis(&vis);
    const rows = @max((n_vis + cols - 1) / cols, 1);
    const max_h = @max(ctx.win.h - 24, 160);
    const vazio: moldura.Vazio = .{
        .icone = .mesa,
        .titulo = i18n.tr("Nenhum som ainda", "No sounds yet"),
        .texto = i18n.tr("Ponha um com Adicionar som… ou arraste um áudio para cá.", "Add one with Add sound… or drop an audio file here."),
    };
    const area_w = largura - 2 * moldura.pad;
    // As categorias quebram de linha (nunca passam da borda): a altura vem das linhas.
    const linhas_cats: usize = if (mostra_cats) categorias(ctx, null, 0, 0, area_w, tem_fav, cats[0..n_cats]) else 0;
    const cats_h: f32 = if (linhas_cats > 0) @as(f32, @floatFromInt(linhas_cats)) * (chip_h + chip_gap) + 3 else 0;
    const filtro_h: f32 = if (cfg.n > 0) 38 + cats_h else 0;
    const grid_h = if (cfg.n == 0) moldura.alturaVazio(ctx, largura, vazio) else if (n_vis == 0) @as(f32, 72) else @as(f32, @floatFromInt(rows)) * (tile_h + gap) - gap;
    const corpo = topoCorpo();
    const h = if (editando)
        @min(@as(f32, 580), max_h)
    else if (find)
        @min(@as(f32, 560) + rodape_busca_h + (if (vol_aberto) vol_h + 10 else if (fx_aberto) fx_h + 10 else 0), max_h)
    else
        @min(corpo + filtro_h + grid_h + 14 + rodape_h, max_h);
    const r = popup.lugar(ctx, x, y, largura, h, .{});
    painel_rect = r;
    const dl = popup.beginWindow("##soundboard", r);
    defer c.ImGui_End();
    qa.mark(r, "soundboard-card", .{});

    const in_call = ctx.st.voice != null;
    const muted = blocked(ctx.st, serverMuted(ctx));
    const sub = if (!s.voice_soundboard)
        i18n.tr("desligada em Configurações → Recursos", "turned off in Settings → Features")
    else if (muted)
        i18n.tr("você está mudo: nada sai", "you're muted: nothing goes out")
    else if (in_call)
        i18n.tr("toca para dentro do seu microfone", "plays into your microphone")
    else
        i18n.tr("fora de uma call: só você ouve", "not in a call: only you hear it");
    const top = moldura.dialogo(ctx, dl, r, .{
        .icone = .mesa,
        .titulo = i18n.tr("Mesa de som", "Soundboard"),
        .sub = sub,
        .sub_cor = if (muted or !s.voice_soundboard) ctx.col(.danger) else null,
        .fechar = .{ .id = id_panel, .marca = "soundboard-close" },
    });
    if (top.fechou) {
        fecharEditor();
        painel.arraste = null;
        painel.menu = null;
        return popup.close(ctx);
    }

    if (painel.editando) |eid| {
        return editorSom(ctx, dl, r, top.y, eid, cats[0..n_cats]);
    }

    // As abas embaixo do cabeçalho e, na ponta direita, a velocidade e o volume.
    busca.abas(ctx, dl, r.x + moldura.pad, top.y);
    const vol_r: d.Rect = .{ .x = r.right() - moldura.pad - 34, .y = top.y, .w = 34, .h = abas_h };
    botaoVolume(ctx, dl, vol_r);
    var vb: [16]u8 = undefined;
    const fx_lbl = estado.rotuloVelocidade(&vb, fx_pitch);
    const fx_w = @max(d.width(ctx.ui.get(.semibold), 11.5, fx_lbl) + 20, 44);
    botaoFx(ctx, dl, .{ .x = vol_r.x - 6 - fx_w, .y = top.y, .w = fx_w, .h = abas_h }, fx_lbl);
    if (vol_aberto) painelVolume(ctx, dl, .{ .x = r.x + moldura.pad, .y = top.y + abas_h + 10, .w = r.w - 2 * moldura.pad, .h = vol_h });
    if (fx_aberto) painelFx(ctx, dl, .{ .x = r.x + moldura.pad, .y = top.y + abas_h + 10, .w = r.w - 2 * moldura.pad, .h = fx_h });
    if (vol_mudou and !c.ImGui_IsMouseDown(0)) {
        vol_mudou = false;
        ctx.act(.save_settings);
    }
    var y_corpo = r.y + corpo;
    const playing = mesa_audio.playingMask();
    if (find) {
        busca.painel(ctx, dl, .{ .x = r.x + moldura.pad, .y = y_corpo, .w = r.w - 2 * moldura.pad, .h = r.bottom() - y_corpo - 14 - rodape_busca_h });
        // O "Parar tudo" também aqui: um som tocado direto na call (ou em loop) para daqui.
        const stop_l = i18n.tr("Parar tudo", "Stop all");
        const stop_r: d.Rect = .{ .x = r.x + moldura.pad, .y = r.bottom() - rodape_busca_h + 2, .w = moldura.larguraBotao(ctx, stop_l), .h = 32 };
        qa.mark(stop_r, "soundboard-find-stop", .{});
        if (moldura.botao(ctx, dl, id_panel + 0x103, stop_r, stop_l, if (playing.any()) .perigo else .secundario, true)) stopAll();
        if (playing.any()) anim.every(if (anim.on(.voz)) 50 else 500);
        return;
    }

    // Busca local e abas de categorias/favoritos em "Seus sons".
    if (cfg.n > 0) {
        const sr: d.Rect = .{ .x = r.x + moldura.pad, .y = y_corpo, .w = r.w - 2 * moldura.pad, .h = 30 };
        qa.mark(sr, "soundboard-search", .{});
        _ = forum.textInput(ctx, dl, sr, "##mesa-busca-local", i18n.trZ("Buscar nos seus sons…", "Search your sounds…").ptr, &busca_local, 0);
        y_corpo += 38;
        if (mostra_cats) {
            _ = categorias(ctx, dl, r.x + moldura.pad, y_corpo, area_w, tem_fav, cats[0..n_cats]);
            y_corpo += cats_h;
        }
    }

    const usable = s.voice_soundboard and !muted;
    const looping = mesa_audio.loopingMask();
    const andamento = anim.on(.voz);
    if (playing.any()) anim.every(if (andamento) 50 else 500);
    const tw = (r.w - 2 * moldura.pad - gap * @as(f32, @floatFromInt(cols - 1))) / @as(f32, @floatFromInt(cols));
    // A grade rola com a roda quando os sons não cabem na janela.
    const grid: d.Rect = .{ .x = r.x, .y = y_corpo, .w = r.w, .h = @max(r.bottom() - rodape_h - 14 - y_corpo, 0) };
    if (cfg.n == 0) {
        _ = moldura.vazio(ctx, dl, grid, vazio);
    } else if (n_vis == 0) {
        _ = d.textClipped(dl, ctx.ui.get(.regular), 13.5, r.x + moldura.pad + 4, grid.y + 12, ctx.col(.muted), i18n.tr("Nenhum som encontrado.", "No matching sounds."), r.w - 2 * moldura.pad);
    }

    // Atualiza estado do drag-and-drop na grade.
    const pode_arrastar = std.mem.trim(u8, std.mem.sliceTo(&busca_local, 0), " ").len == 0 and cat_filtro_len == 0 and !dropdown.anyOpen();
    if (!pode_arrastar) painel.arraste = null;
    if (painel.arraste == null) drag_ativo = false;
    if (painel.arraste != null) {
        if (!drag_ativo and !c.ImGui_IsMouseDown(0)) {
            painel.arraste = null;
        } else {
            if (!drag_ativo) {
                const dx = ctx.mouse.x - drag_start.x;
                const dy = ctx.mouse.y - drag_start.y;
                if (dx * dx + dy * dy >= 36) drag_ativo = true;
            }
            if (drag_ativo and c.ImGui_IsKeyPressed(c.ImGuiKey_Escape)) painel.arraste = null;
        }
    }
    const arrastando = painel.arraste != null and drag_ativo;

    const max_scroll = @max(grid_h - grid.h, 0);
    if (ctx.hovering(grid) and ctx.io.*.MouseWheel != 0 and !dropdown.anyOpen()) grid_scroll -= ctx.io.*.MouseWheel * 40;
    grid_scroll = std.math.clamp(grid_scroll, 0, max_scroll);

    var alvo_vis: ?usize = null;
    var stop_clicked: ?u8 = null;

    // O recorte deixa a sombra do botão apertado e a borda de 2 pontos aparecerem inteiras.
    c.ImDrawList_PushClipRect(dl, d.v(grid.x, grid.y - 3), d.v(grid.right(), grid.bottom() + 3), true);
    for (vis[0..n_vis], 0..) |i, vi| {
        const snd = &cfg.sounds[i];
        const sid = snd.id;
        const col = vi % cols;
        const row = vi / cols;
        const tr: d.Rect = .{ .x = r.x + moldura.pad + @as(f32, @floatFromInt(col)) * (tw + gap), .y = grid.y - grid_scroll + @as(f32, @floatFromInt(row)) * (tile_h + gap), .w = tw, .h = tile_h };
        // Fora da área à vista: nem desenha nem recebe clique.
        if (tr.bottom() <= grid.y or tr.y >= grid.bottom()) continue;
        if (tr.y + tr.h / 2 < grid.y or tr.y + tr.h / 2 > grid.bottom()) continue;

        const on = playing.has(sid);
        var stop_hit = false;
        const stop_r: d.Rect = .{ .x = tr.right() - 22, .y = tr.y + 4, .w = 18, .h = 18 };
        if (on and !arrastando) {
            const sh = d.hit(ctx, id_panel + 0x200 + @as(usize, sid), stop_r);
            qa.mark(stop_r, "soundboard-tile-stop:{d}", .{i});
            if (sh.clicked) {
                stop_hit = true;
                stop_clicked = sid;
            }
        }

        const hb = d.hit(ctx, id_panel + 1 + @as(usize, sid), tr);
        qa.mark(tr, "soundboard-tile:{d}", .{i});
        if (on) qa.mark(tr, "soundboard-playing:{d}", .{i});
        if (snd.loop) qa.mark(tr, "soundboard-loop:{d}", .{i});
        if (arrastando and tr.contains(ctx.mouse.x, ctx.mouse.y)) alvo_vis = vi;

        const sendo_arrastado = arrastando and painel.arraste.? == sid;
        const alvo_aqui = arrastando and alvo_vis != null and alvo_vis.? == vi and !sendo_arrastado;
        cartao(ctx, dl, snd, tr, hb, on, looping.has(sid), usable, andamento, sendo_arrastado, alvo_aqui, stop_r);
        if (!arrastando) d.tip(ctx, tr, snd.name(), hb.hovered and !(on and ctx.hovering(stop_r)));
        if (on and !arrastando) d.tip(ctx, stop_r, i18n.tr("Parar este som", "Stop this sound"), ctx.hovering(stop_r));

        if (pode_arrastar and hb.hovered and c.ImGui_IsMouseClicked(0) and !(on and ctx.hovering(stop_r))) {
            painel.arraste = sid;
            drag_ativo = false;
            drag_start = ctx.mouse;
        }
        if (hb.clicked and !stop_hit and !arrastando) {
            clicado_ms[sid] = ctx.now_ms;
            playUi(ctx, i);
        }
        if (hb.right and !arrastando) {
            painel.menu = sid;
            ctx_menu_anchor = .{ .x = ctx.mouse.x, .y = ctx.mouse.y, .w = 1, .h = 1 };
            dropdown.toggle(@intFromPtr(&ctx_menu_key));
        }
    }
    c.ImDrawList_PopClipRect(dl);

    if (stop_clicked) |sid| pararSom(sid);

    // Soltou: o som arrastado vai para o lugar do alvo. Nada para de tocar: o que toca
    // segue pelo lugar fixo, não pela posição.
    if (painel.arraste) |aid| if (drag_ativo) {
        if (!c.ImGui_IsMouseDown(0)) {
            if (alvo_vis) |av| if (av < n_vis) {
                const dest_idx = vis[av];
                if (cfg.indexOf(aid)) |from| if (dest_idx != from and dest_idx < cfg.n) {
                    cfg.sounds[from].favorite = cfg.sounds[dest_idx].favorite;
                    cfg.moveTo(from, dest_idx);
                };
            };
            painel.arraste = null;
            drag_ativo = false;
        } else {
            c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_Hand);
            if (cfg.indexOf(aid)) |from| fantasmaSom(ctx, &cfg.sounds[from], tw);
        }
    };

    if (painel.menu) |mid| menuContextoSom(ctx, mid, playing.has(mid));

    rodape(ctx, dl, r, playing.any());
}

fn fantasmaSom(ctx: *d.Ctx, snd: *const mesa.Sound, tw: f32) void {
    const fg = ctx.fg;
    const rect: d.Rect = .{ .x = ctx.mouse.x - tw * 0.4, .y = ctx.mouse.y - 24, .w = tw, .h = 46 };
    d.shadow(fg, rect, 10, 10, ctx.col(.shadow).alpha(0.75));
    d.rect(fg, rect, ctx.col(.elevated), 10);
    d.border(fg, rect, ctx.col(.accent), 10, 1.5);
    var nb: [96]u8 = undefined;
    const titulo = if (snd.emoji_len > 0) (std.fmt.bufPrint(&nb, "{s} {s}", .{ snd.emoji(), snd.name() }) catch snd.name()) else snd.name();
    _ = d.textClipped(fg, ctx.ui.get(.semibold), 13, rect.x + 12, d.centerY(rect, 13), ctx.col(.text), titulo, rect.w - 24);
}

/// Os chips de "Todos", "★ Favoritos" e cada categoria, em linhas que quebram em vez de
/// passar da borda. Sem `dl`, só mede: devolve quantas linhas.
fn categorias(ctx: *d.Ctx, dl: ?*c.ImDrawList, x0: f32, y0: f32, w: f32, tem_fav: bool, cats: []const []const u8) usize {
    const f = ctx.ui.get(.medium);
    var rotulos: [max_cats + 2][]const u8 = undefined;
    var n: usize = 0;
    rotulos[n] = i18n.tr("Todos", "All");
    n += 1;
    if (tem_fav) {
        rotulos[n] = i18n.tr("★ Favoritos", "★ Favorites");
        n += 1;
    }
    const primeiro_cat = n;
    for (cats) |ct| {
        rotulos[n] = ct;
        n += 1;
    }
    var larg: [max_cats + 2]f32 = undefined;
    for (rotulos[0..n], 0..) |l, k| larg[k] = @min(d.width(f, 11.5, l) + 18, w);
    var xs: [max_cats + 2]f32 = undefined;
    var linhas: [max_cats + 2]u8 = undefined;
    const n_linhas = estado.quebrar(larg[0..n], w, chip_gap, xs[0..n], linhas[0..n]);
    const lista = dl orelse return n_linhas;
    for (rotulos[0..n], 0..) |lbl, k| {
        const r: d.Rect = .{ .x = x0 + xs[k], .y = y0 + @as(f32, @floatFromInt(linhas[k])) * (chip_h + chip_gap), .w = larg[k], .h = chip_h };
        const hb = d.hit(ctx, id_panel + 0x160 + k, r);
        const on = if (k == 0)
            cat_filtro_len == 0
        else if (tem_fav and k == 1)
            filtroFavoritos()
        else
            cat_filtro_len > 0 and !filtroFavoritos() and mesa.mesmaCategoria(cat_filtro[0..cat_filtro_len], lbl);
        qa.mark(r, "soundboard-cat:{d}", .{k});
        d.rect(lista, r, if (on) ctx.col(.accent).alpha(0.2) else if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.5), 12);
        d.border(lista, r, if (on) ctx.col(.accent) else ctx.col(.border), 12, 1);
        const lw = d.textClipped(lista, f, 11.5, r.x + 9, d.centerY(r, 11.5), if (on) ctx.col(.text) else ctx.col(.muted), lbl, r.w - 18);
        if (lw >= r.w - 19) d.tip(ctx, r, lbl, hb.hovered);
        if (hb.clicked) {
            if (k == 0) {
                cat_filtro_len = 0;
            } else if (k < primeiro_cat) {
                cat_filtro[0] = 1;
                cat_filtro_len = 1;
            } else {
                const m = @min(lbl.len, mesa.cat_max);
                @memcpy(cat_filtro[0..m], lbl[0..m]);
                cat_filtro_len = m;
            }
            grid_scroll = 0;
        }
    }
    return n_linhas;
}

fn menuContextoSom(ctx: *d.Ctx, id: u8, playing: bool) void {
    const i = cfg.indexOf(id) orelse {
        painel.menu = null;
        return;
    };
    const key = @intFromPtr(&ctx_menu_key);
    const n_rows: f32 = if (playing) 6 else 5;
    if (dropdown.begin(ctx, key, ctx_menu_anchor, 195, n_rows * 29)) |dd_c| {
        var dd = dd_c;
        defer dd.end();
        const snd = &cfg.sounds[i];
        const f = ctx.ui.get(.medium);
        {
            const row = dd.row(29, false);
            _ = d.textClipped(dd.dl, f, 13, row.rect.x + 10, d.centerY(row.rect, 13), ctx.col(.text), i18n.tr("Ouvir só pra mim", "Preview (only you)"), row.rect.w - 20);
            if (row.hit.clicked) {
                playUiEx(ctx, i, true);
                dropdown.close();
            }
        }
        if (playing) {
            const row = dd.row(29, false);
            _ = d.textClipped(dd.dl, f, 13, row.rect.x + 10, d.centerY(row.rect, 13), ctx.col(.text), i18n.tr("Parar", "Stop"), row.rect.w - 20);
            if (row.hit.clicked) {
                pararSom(id);
                dropdown.close();
            }
        }
        {
            const row = dd.row(29, snd.loop);
            qa.mark(row.rect, "soundboard-ctx-loop", .{});
            icons.repetir(dd.dl, row.rect.x + 18, d.centerY(row.rect, 0), 5.5, (if (snd.loop) ctx.col(.accent) else ctx.col(.muted)).u());
            _ = d.textClipped(dd.dl, f, 13, row.rect.x + 32, d.centerY(row.rect, 13), ctx.col(.text), i18n.tr("Repetir (Loop)", "Loop"), row.rect.w - 42);
            if (row.hit.clicked) {
                snd.loop = !snd.loop;
                cfg.dirty = true;
                dropdown.close();
            }
        }
        {
            const row = dd.row(29, false);
            qa.mark(row.rect, "soundboard-ctx-fav", .{});
            const lbl = if (snd.favorite) i18n.tr("Tirar dos favoritos", "Unfavorite") else i18n.tr("Fixar nos favoritos", "Pin to favorites");
            _ = d.textClipped(dd.dl, f, 13, row.rect.x + 10, d.centerY(row.rect, 13), ctx.col(.text), lbl, row.rect.w - 20);
            if (row.hit.clicked) {
                snd.favorite = !snd.favorite;
                cfg.dirty = true;
                dropdown.close();
            }
        }
        {
            const row = dd.row(29, false);
            qa.mark(row.rect, "soundboard-ctx-edit", .{});
            _ = d.textClipped(dd.dl, f, 13, row.rect.x + 10, d.centerY(row.rect, 13), ctx.col(.text), i18n.tr("Editar som…", "Edit sound…"), row.rect.w - 20);
            if (row.hit.clicked) {
                abrirEditor(id);
                dropdown.close();
            }
        }
        {
            const row = dd.row(29, false);
            _ = d.textClipped(dd.dl, f, 13, row.rect.x + 10, d.centerY(row.rect, 13), ctx.col(.danger), i18n.tr("Remover som", "Remove sound"), row.rect.w - 20);
            if (row.hit.clicked) {
                remove(i);
                painel.menu = null;
                dropdown.close();
            }
        }
    }
}

/// "0:07", "1:02".
fn duracao(buf: []u8, ms: u32) []const u8 {
    const seg = (ms + 500) / 1000;
    return std.fmt.bufPrint(buf, "{d}:{d:0>2}", .{ seg / 60, seg % 60 }) catch "";
}

fn duracaoDec(buf: []u8, ms: u32) []const u8 {
    const d10 = (ms + 50) / 100;
    return std.fmt.bufPrint(buf, "{d}.{d}s", .{ d10 / 10, d10 % 10 }) catch "";
}

/// Um botão da grade: o nome (com emoji/cor opcional), a duração (de relógio, na velocidade
/// de agora), o atalho, o loop, o botão de parar quando tocando e a barra de andamento.
fn cartao(ctx: *d.Ctx, dl: *c.ImDrawList, snd: *const mesa.Sound, tr0: d.Rect, hb: d.Hit, on: bool, em_loop: bool, usable: bool, andamento: bool, arrastado: bool, alvo_drop: bool, stop_r: d.Rect) void {
    const sid = snd.id;
    const mov = anim.g(.hover);
    const k = mov.to(anim.id("mesa-tile", sid), if (hb.hovered and usable and !arrastado) 1 else 0, 22);
    var esc: f32 = 1;
    if (mov.live() and usable and !arrastado) {
        const press = mov.to(anim.id("mesa-aperto", sid), if (hb.held) 1 else 0, 30);
        esc = anim.pressScale(press) * anim.pop(mov.sinceLinear(clicado_ms[sid], 320), 0.05);
    }
    const tr: d.Rect = .{ .x = tr0.x + tr0.w * (1 - esc) / 2, .y = tr0.y + tr0.h * (1 - esc) / 2, .w = tr0.w * esc, .h = tr0.h * esc };
    const rad = @min(moldura.raio(ctx, .dialogo) - 4, 10);
    const fade: f32 = if (arrastado) 0.35 else if (usable) 1 else 0.45;
    const base_bg = if (on)
        ctx.col(.accent).alpha(0.22)
    else if (snd.color != 0)
        d.Rgba.hex(snd.color).alpha(0.07).mix(ctx.col(.hover), k * 0.6)
    else
        ctx.col(.text).alpha(0.04).mix(ctx.col(.hover), k);
    d.rect(dl, tr, base_bg, rad);
    const brd_col = if (alvo_drop)
        ctx.col(.accent)
    else if (on)
        ctx.col(.accent)
    else if (snd.color != 0)
        d.Rgba.hex(snd.color).alpha(0.45).mix(ctx.col(.accent), k * 0.35)
    else
        ctx.col(.border).mix(ctx.col(.accent), k * 0.35);
    d.border(dl, tr, brd_col, rad, if (on or alvo_drop) 2 else 1);

    if (snd.color != 0) {
        d.rect(dl, .{ .x = tr.x + 2, .y = tr.y + 8, .w = 3, .h = tr.h - 16 }, d.Rgba.hex(snd.color).alpha(fade), 1.5);
    }

    // Os ícones do canto, da direita para a esquerda: parar (tocando) ou ★, e o loop.
    var canto = tr.right() - 6;
    if (on) {
        const hov_stop = ctx.hovering(stop_r);
        d.rect(dl, stop_r, if (hov_stop) ctx.col(.danger) else ctx.col(.accent).alpha(0.28), 5);
        d.rect(dl, .{ .x = stop_r.x + 5.5, .y = stop_r.y + 5.5, .w = 7, .h = 7 }, if (hov_stop) d.Rgba.white else ctx.col(.text), 1.2);
        canto = stop_r.x - 3;
    } else if (snd.favorite) {
        d.text(dl, ctx.ui.get(.semibold), 10.5, tr.right() - 16, tr.y + 9, ctx.col(.accent).alpha(0.85 * fade), "★");
        canto = tr.right() - 18;
    }
    if (snd.loop) {
        // Aceso enquanto repete; apagado quando só está marcado para repetir.
        const lc = if (em_loop) ctx.col(.accent) else ctx.col(.muted).alpha(0.85 * fade);
        icons.repetir(dl, canto - 7, tr.y + 15, 5, lc.u());
        canto -= 17;
    }

    const ix = tr.x + (if (snd.color != 0) @as(f32, 12) else 10);
    const iw = @max(canto - 2 - ix, 12);
    var nb: [96]u8 = undefined;
    const titulo = if (snd.emoji_len > 0) (std.fmt.bufPrint(&nb, "{s} {s}", .{ snd.emoji(), snd.name() }) catch snd.name()) else snd.name();
    _ = d.textClipped(dl, ctx.ui.get(.semibold), 12.5, ix, tr.y + 10, ctx.col(.text).alpha(fade), titulo, iw);

    // A linha de baixo: o atalho na direita, a duração no que sobra.
    const ly = tr.y + 34;
    var fim = tr.right() - 10;
    if (snd.key) |cb| {
        var kb: [32]u8 = undefined;
        const kt = cb.format(&kb);
        const kw = @min(d.width(ctx.ui.get(.medium), 10.5, kt) + 10, (tr.w - 20) * 0.58);
        const kr: d.Rect = .{ .x = fim - kw, .y = ly - 1, .w = kw, .h = 18 };
        d.rect(dl, kr, ctx.col(.text).alpha(0.06), 5);
        d.border(dl, kr, ctx.col(.border), 5, 1);
        _ = d.textClipped(dl, ctx.ui.get(.medium), 10.5, kr.x + 5, d.centerY(kr, 10.5), ctx.col(.muted).alpha(fade), kt, kr.w - 10);
        fim = kr.x - 6;
    }
    const prog = if (on) mesa_audio.progressoDe(sid) else null;
    // O tempo de relógio: a 2x, um som de 8 s passa em 4 s.
    const eff_ms = estado.msRelogio(snd.effectiveMs(), fx_pitch);
    if (eff_ms > 0) {
        var b1: [16]u8 = undefined;
        var b2: [16]u8 = undefined;
        var tb: [40]u8 = undefined;
        const total = duracao(&b1, eff_ms);
        const txt = if (prog) |p| std.fmt.bufPrint(&tb, "{s} / {s}", .{ duracao(&b2, @intFromFloat(p * @as(f32, @floatFromInt(eff_ms)))), total }) catch total else total;
        _ = d.textClipped(dl, ctx.ui.get(.regular), 11.5, ix, d.centerY(.{ .x = 0, .y = ly - 1, .w = 0, .h = 18 }, 11.5), (if (on) ctx.col(.text) else ctx.col(.faint)).alpha(fade), txt, @max(fim - ix, 0));
    }
    // Tocando: a barra de quanto já foi (sem as animações de voz, só o destaque e o tempo).
    if (prog) |p| if (andamento) {
        const br: d.Rect = .{ .x = tr.x + 10, .y = tr.bottom() - 8, .w = tr.w - 20, .h = 3 };
        d.rect(dl, br, ctx.col(.accent).alpha(0.25), 1.5);
        d.rect(dl, .{ .x = br.x, .y = br.y, .w = br.w * std.math.clamp(p, 0, 1), .h = br.h }, ctx.col(.accent), 1.5);
    };
}

/// O botão da velocidade/pitch ao lado do alto-falante: mostra a de agora ("1x", "1.25x").
fn botaoFx(ctx: *d.Ctx, dl: *c.ImDrawList, br: d.Rect, lbl: []const u8) void {
    const hb = d.hit(ctx, id_panel + 0x121, br);
    qa.mark(br, "soundboard-fx", .{});
    const ativo = fx_pitch != 100;
    d.rect(dl, br, if (fx_aberto or ativo) ctx.col(.accent).alpha(0.2) else if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.5), 13);
    d.border(dl, br, if (fx_aberto or ativo) ctx.col(.accent) else ctx.col(.border), 13, 1);
    const f = ctx.ui.get(.semibold);
    d.text(dl, f, 11.5, br.x + (br.w - d.width(f, 11.5, lbl)) / 2, d.centerY(br, 11.5), if (fx_aberto or ativo) ctx.col(.text) else ctx.col(.muted), lbl);
    d.tip(ctx, br, i18n.tr("Pitch / Vel.", "Pitch / Speed"), hb.hovered);
    if (hb.clicked) {
        fx_aberto = !fx_aberto;
        if (fx_aberto) vol_aberto = false;
    }
}

/// Painel recolhível da velocidade/pitch. Vale na hora, também para o que já está tocando.
fn painelFx(ctx: *d.Ctx, dl: *c.ImDrawList, pr: d.Rect) void {
    d.rect(dl, pr, ctx.col(.text).alpha(0.035), 9);
    d.border(dl, pr, ctx.col(.border), 9, 1);
    const f = ctx.ui.get(.medium);
    const y1 = pr.y + 8;
    const lbl = i18n.tr("Pitch / Vel.", "Pitch / Speed");
    const lw = d.width(f, 12, lbl);
    d.text(dl, f, 12, pr.x + 12, y1 + 7, ctx.col(.muted), lbl);
    var vb: [12]u8 = undefined;
    const vt = std.fmt.bufPrint(&vb, "{d}%", .{fx_pitch}) catch "";
    const vw = d.width(ctx.ui.get(.semibold), 12, "200%");
    const tr: d.Rect = .{ .x = pr.x + 12 + lw + 12, .y = y1 + 12, .w = @max(pr.w - 24 - lw - 12 - vw - 12, 40), .h = 4 };
    const hr: d.Rect = .{ .x = tr.x - 8, .y = tr.y - 10, .w = tr.w + 16, .h = tr.h + 20 };
    const hb = d.hit(ctx, id_panel + 0x140, hr);
    qa.mark(hr, "soundboard-pitch", .{});
    if (hb.held) {
        const k = std.math.clamp((ctx.mouse.x - tr.x) / tr.w, 0, 1);
        fx_pitch = @intFromFloat(@round(50.0 + k * 150.0));
    }
    if (hb.hovered and ctx.io.*.MouseWheel != 0) {
        const nv: i32 = @as(i32, fx_pitch) + (if (ctx.io.*.MouseWheel > 0) @as(i32, 10) else -10);
        fx_pitch = @intCast(std.math.clamp(nv, 50, 200));
    }
    const pk = @as(f32, @floatFromInt(fx_pitch - 50)) / 150.0;
    d.rect(dl, tr, ctx.col(.elevated).mix(ctx.col(.text), 0.1), 2);
    d.rect(dl, .{ .x = tr.x, .y = tr.y, .w = tr.w * pk, .h = tr.h }, ctx.col(.accent), 2);
    const kx = tr.x + tr.w * pk;
    d.circle(dl, kx, tr.y + 2, if (hb.hovered or hb.held) 7 else 6, d.Rgba.white);
    c.ImDrawList_AddCircleEx(dl, d.v(kx, tr.y + 2), if (hb.hovered or hb.held) 7 else 6, ctx.col(.border).u(), 0, 1, 0);
    d.text(dl, ctx.ui.get(.semibold), 12, pr.right() - 12 - d.width(ctx.ui.get(.semibold), 12, vt), y1 + 7, ctx.col(.text), vt);

    const y2 = pr.y + 40;
    var cx = pr.x + 12;
    const pre = [_]struct { v: u16, l: []const u8 }{ .{ .v = 70, .l = "0.7x" }, .{ .v = 100, .l = "1x" }, .{ .v = 150, .l = "1.5x" }, .{ .v = 200, .l = "2x" } };
    for (pre, 0..) |p, pi| {
        const cw = d.width(f, 11.5, p.l) + 16;
        const cr: d.Rect = .{ .x = cx, .y = y2, .w = cw, .h = 24 };
        const ph = d.hit(ctx, id_panel + 0x142 + pi, cr);
        const on = fx_pitch == p.v;
        d.rect(dl, cr, if (on) ctx.col(.accent).alpha(0.2) else if (ph.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.5), 12);
        d.border(dl, cr, if (on) ctx.col(.accent) else ctx.col(.border), 12, 1);
        d.text(dl, f, 11.5, cr.x + 8, d.centerY(cr, 11.5), if (on) ctx.col(.text) else ctx.col(.muted), p.l);
        if (ph.clicked) fx_pitch = p.v;
        cx += cw + 5;
    }
}

/// Editor completo de um som dentro do próprio painel (nome, volume, atalho, loop, cor,
/// emoji, categoria e recorte). `id`: o lugar fixo do som.
fn editorSom(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, y0: f32, id: u8, cats: []const []const u8) void {
    const i = cfg.indexOf(id) orelse return fecharEditor();
    const snd = &cfg.sounds[i];
    const x = r.x + moldura.pad;
    const w = r.w - 2 * moldura.pad;
    var y = y0;
    const f = ctx.ui.get(.medium);
    const fb = ctx.ui.get(.semibold);

    const back_l = i18n.tr("← Voltar", "← Back");
    const back_r: d.Rect = .{ .x = x, .y = y, .w = d.width(fb, 12.5, back_l) + 18, .h = 26 };
    const bh = d.hit(ctx, id_panel + 0x300, back_r);
    d.rect(dl, back_r, if (bh.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.55), 13);
    d.border(dl, back_r, ctx.col(.border), 13, 1);
    d.text(dl, fb, 12.5, back_r.x + 9, d.centerY(back_r, 12.5), ctx.col(.text), back_l);
    d.text(dl, fb, 13.5, back_r.right() + 12, d.centerY(back_r, 13.5), ctx.col(.text), i18n.tr("Editar som", "Edit sound"));
    if (bh.clicked) {
        salvarEditorTextos(id);
        return fecharEditor();
    }
    y += 36;

    d.text(dl, f, 11.5, x, y, ctx.col(.muted), i18n.tr("Nome", "Name"));
    y += 17;
    _ = forum.textInput(ctx, dl, .{ .x = x, .y = y, .w = w, .h = 30 }, "##mesa-edit-nome", i18n.trZ("Nome do som", "Sound name").ptr, &edit_nome, 0);
    y += 38;

    var vb: [32]u8 = undefined;
    d.text(dl, f, 11.5, x, y, ctx.col(.muted), i18n.fmt(&vb, "Volume: {d}%", "Volume: {d}%", .{snd.volume}));
    const prev_l = i18n.tr("Testar", "Preview");
    const prev_w = d.width(fb, 11.5, prev_l) + 18;
    const prev_r: d.Rect = .{ .x = x + w - prev_w, .y = y - 3, .w = prev_w, .h = 24 };
    const ph = d.hit(ctx, id_panel + 0x302, prev_r);
    d.rect(dl, prev_r, if (ph.hovered) ctx.col(.accent).alpha(0.28) else ctx.col(.accent).alpha(0.16), 12);
    d.border(dl, prev_r, ctx.col(.accent), 12, 1);
    d.text(dl, fb, 11.5, prev_r.x + 9, d.centerY(prev_r, 11.5), ctx.col(.text), prev_l);
    if (ph.clicked) {
        salvarEditorTextos(id);
        playUiEx(ctx, i, true);
    }
    const vtr: d.Rect = .{ .x = x, .y = y + 24, .w = w, .h = 4 };
    const vhr: d.Rect = .{ .x = vtr.x - 6, .y = vtr.y - 10, .w = vtr.w + 12, .h = 24 };
    const vh = d.hit(ctx, id_panel + 0x303, vhr);
    if (vh.held) {
        const k = std.math.clamp((ctx.mouse.x - vtr.x) / vtr.w, 0, 1);
        const nv: u8 = @intFromFloat(@round(k * 200));
        if (nv != snd.volume) {
            snd.volume = nv;
            cfg.dirty = true;
        }
    }
    const vk = @as(f32, @floatFromInt(snd.volume)) / 200.0;
    d.rect(dl, vtr, ctx.col(.rail).mix(ctx.col(.text), 0.12), 2);
    d.rect(dl, .{ .x = vtr.x, .y = vtr.y, .w = vtr.w * vk, .h = vtr.h }, ctx.col(.accent), 2);
    d.circle(dl, vtr.x + vtr.w * vk, vtr.y + 2, 6, d.Rgba.white);
    y += 40;

    const hw = (w - 10) / 2;
    d.text(dl, f, 11.5, x, y, ctx.col(.muted), i18n.tr("Atalho", "Shortcut"));
    d.text(dl, f, 11.5, x + hw + 10, y, ctx.col(.muted), i18n.tr("Categoria", "Category"));
    y += 17;
    var kb: [32]u8 = undefined;
    const waiting = if (capturing) |cap| cap.id == id and cap.onde == .painel else false;
    const klbl = if (waiting) i18n.tr("aperte as teclas…", "press keys…") else if (snd.key) |cb| cb.format(&kb) else i18n.tr("sem atalho", "no shortcut");
    const kr: d.Rect = .{ .x = x, .y = y, .w = hw, .h = 30 };
    const kh = d.hit(ctx, id_panel + 0x304, kr);
    qa.mark(kr, "soundboard-edit-key", .{});
    if (waiting) qa.mark(kr, "soundboard-edit-key-waiting", .{});
    d.rect(dl, kr, ctx.col(.rail).mix(ctx.col(.elevated), if (kh.hovered) 0.4 else 0.2), 7);
    d.border(dl, kr, if (waiting) ctx.col(.accent) else ctx.col(.border), 7, if (waiting) 2 else 1);
    _ = d.textClipped(dl, f, 12.5, kr.x + 10, d.centerY(kr, 12.5), if (waiting) ctx.col(.accent) else if (snd.key != null) ctx.col(.text) else ctx.col(.faint), klbl, kr.w - 18);
    d.tip(ctx, kr, i18n.tr("Clique para escolher; botão direito tira", "Click to choose; right-click removes it"), kh.hovered and !waiting);
    if (kh.clicked) capturing = if (waiting) null else .{ .id = id, .onde = .painel };
    if (kh.right and snd.key != null) {
        snd.key = null;
        cfg.dirty = true;
    }
    _ = forum.textInput(ctx, dl, .{ .x = x + hw + 10, .y = y, .w = hw, .h = 30 }, "##mesa-edit-cat", i18n.trZ("Ex: Memes", "e.g. Memes").ptr, &edit_cat, 0);
    y += 36;
    if (cats.len > 0) {
        // As categorias que já existem, em linhas que quebram (nunca passam da borda).
        var larg: [max_cats]f32 = undefined;
        for (cats, 0..) |ct, ci| larg[ci] = @min(d.width(f, 11, ct) + 14, w);
        var xs: [max_cats]f32 = undefined;
        var linhas: [max_cats]u8 = undefined;
        const n_linhas = estado.quebrar(larg[0..cats.len], w, 4, xs[0..cats.len], linhas[0..cats.len]);
        for (cats, 0..) |ct, ci| {
            const cr: d.Rect = .{ .x = x + xs[ci], .y = y + @as(f32, @floatFromInt(linhas[ci])) * 24, .w = larg[ci], .h = 20 };
            const ch = d.hit(ctx, id_panel + 0x380 + ci, cr);
            d.rect(dl, cr, if (ch.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.55), 10);
            d.border(dl, cr, ctx.col(.border), 10, 1);
            _ = d.textClipped(dl, f, 11, cr.x + 7, d.centerY(cr, 11), ctx.col(.muted), ct, cr.w - 14);
            if (ch.clicked) {
                @memset(&edit_cat, 0);
                const n = @min(ct.len, mesa.cat_max);
                @memcpy(edit_cat[0..n], ct[0..n]);
                snd.setCat(ct);
                cfg.dirty = true;
            }
        }
        y += @as(f32, @floatFromInt(n_linhas)) * 24 + 2;
    }

    // Repetir: o loop deste som (o atalho dele para o loop; "Parar tudo" também).
    {
        const loop_l = i18n.tr("Repetir (Loop)", "Loop");
        const lw2 = d.width(f, 11.5, loop_l) + 34;
        const lr: d.Rect = .{ .x = x, .y = y, .w = @min(lw2, w), .h = 24 };
        const lh = d.hit(ctx, id_panel + 0x348, lr);
        qa.mark(lr, "soundboard-edit-loop", .{});
        d.rect(dl, lr, if (snd.loop) ctx.col(.accent).alpha(0.2) else if (lh.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.5), 12);
        d.border(dl, lr, if (snd.loop) ctx.col(.accent) else ctx.col(.border), 12, 1);
        icons.repetir(dl, lr.x + 14, lr.y + 12, 5, (if (snd.loop) ctx.col(.accent) else ctx.col(.faint)).u());
        _ = d.textClipped(dl, f, 11.5, lr.x + 26, d.centerY(lr, 11.5), if (snd.loop) ctx.col(.text) else ctx.col(.muted), loop_l, lr.w - 32);
        d.tip(ctx, lr, i18n.tr("Toca de novo até você parar: o atalho dele, o quadrado do cartão ou Parar tudo.", "Plays again until you stop it: its shortcut, the tile's square or Stop all."), lh.hovered);
        if (lh.clicked) {
            snd.loop = !snd.loop;
            cfg.dirty = true;
        }
        y += 32;
    }

    d.text(dl, f, 11.5, x, y, ctx.col(.muted), i18n.tr("Cor e emoji", "Color & emoji"));
    y += 18;
    var sx = x;
    for (cores_som, 0..) |col, ci| {
        const sr: d.Rect = .{ .x = sx, .y = y + 2, .w = 20, .h = 20 };
        const sh = d.hit(ctx, id_panel + 0x320 + ci, sr);
        if (col == 0) {
            d.rect(dl, sr, ctx.col(.rail), 5);
            d.line(dl, sr.x + 4, sr.bottom() - 4, sr.right() - 4, sr.y + 4, ctx.col(.danger), 1.5);
        } else {
            d.rect(dl, sr, d.Rgba.hex(col), 5);
        }
        d.border(dl, sr, if (snd.color == col) ctx.col(.accent) else ctx.col(.border), 5, if (snd.color == col) 2 else 1);
        if (sh.clicked) {
            snd.color = col;
            cfg.dirty = true;
        }
        sx += 24;
    }
    y += 28;
    _ = forum.textInput(ctx, dl, .{ .x = x, .y = y, .w = 72, .h = 26 }, "##mesa-edit-emoji", "🔥", &edit_emoji, 0);
    var ex = x + 80;
    for (emojis_rapidos, 0..) |em, ei| {
        const er: d.Rect = .{ .x = ex, .y = y, .w = 28, .h = 26 };
        const eh = d.hit(ctx, id_panel + 0x330 + ei, er);
        d.rect(dl, er, if (eh.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.55), 6);
        d.border(dl, er, ctx.col(.border), 6, 1);
        d.text(dl, f, 13, er.x + 6, d.centerY(er, 13), ctx.col(.text), em);
        if (eh.clicked) {
            @memset(&edit_emoji, 0);
            const n = @min(em.len, mesa.emoji_max);
            @memcpy(edit_emoji[0..n], em[0..n]);
            snd.setEmoji(em);
            cfg.dirty = true;
        }
        ex += 32;
    }
    y += 36;

    if (snd.ms >= 200) {
        const total_ms = snd.ms;
        const start_ms = @min(snd.trim_start_ms, total_ms - 100);
        const end_ms = if (snd.trim_end_ms > start_ms and snd.trim_end_ms <= total_ms) snd.trim_end_ms else total_ms;
        var b1: [16]u8 = undefined;
        var b2: [16]u8 = undefined;
        var b3: [16]u8 = undefined;
        var tb: [80]u8 = undefined;
        const trim_lbl = i18n.fmt(&tb, "Recorte: {s} – {s} ({s})", "Trim: {s} – {s} ({s})", .{
            duracaoDec(&b1, start_ms),
            duracaoDec(&b2, end_ms),
            duracaoDec(&b3, end_ms - start_ms),
        });
        d.text(dl, f, 11.5, x, y, ctx.col(.muted), trim_lbl);
        if (snd.trim_start_ms > 0 or snd.trim_end_ms > 0) {
            const rst_l = i18n.tr("Inteiro", "Full");
            const rw = d.width(f, 11, rst_l) + 14;
            const rr: d.Rect = .{ .x = x + w - rw, .y = y - 2, .w = rw, .h = 20 };
            const rh = d.hit(ctx, id_panel + 0x340, rr);
            d.rect(dl, rr, if (rh.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.55), 10);
            d.border(dl, rr, ctx.col(.border), 10, 1);
            d.text(dl, f, 11, rr.x + 7, d.centerY(rr, 11), ctx.col(.text), rst_l);
            if (rh.clicked) {
                snd.trim_start_ms = 0;
                snd.trim_end_ms = 0;
                cfg.dirty = true;
            }
        }
        y += 20;
        const bar: d.Rect = .{ .x = x, .y = y, .w = w, .h = 26 };
        d.rect(dl, bar, ctx.col(.rail), 6);
        d.border(dl, bar, ctx.col(.border), 6, 1);
        const f0 = @as(f32, @floatFromInt(start_ms)) / @as(f32, @floatFromInt(total_ms));
        const f1 = @as(f32, @floatFromInt(end_ms)) / @as(f32, @floatFromInt(total_ms));
        const x_ini = bar.x + bar.w * f0;
        const x_fim = bar.x + bar.w * f1;
        d.rect(dl, .{ .x = x_ini, .y = bar.y + 1, .w = @max(x_fim - x_ini, 2), .h = bar.h - 2 }, ctx.col(.accent).alpha(0.28), 4);
        d.rect(dl, .{ .x = x_ini - 3, .y = bar.y, .w = 6, .h = bar.h }, ctx.col(.accent), 3);
        d.rect(dl, .{ .x = x_fim - 3, .y = bar.y, .w = 6, .h = bar.h }, ctx.col(.accent), 3);
        const th = d.hit(ctx, id_panel + 0x341, .{ .x = bar.x - 8, .y = bar.y - 4, .w = bar.w + 16, .h = bar.h + 8 });
        if (th.hovered and c.ImGui_IsMouseClicked(0)) {
            edit_trim_drag = if (@abs(ctx.mouse.x - x_ini) <= @abs(ctx.mouse.x - x_fim)) 1 else 2;
        }
        if (!c.ImGui_IsMouseDown(0)) edit_trim_drag = 0;
        if (edit_trim_drag != 0) {
            const frac = std.math.clamp((ctx.mouse.x - bar.x) / bar.w, 0, 1);
            const ms_at: u32 = @intFromFloat(@round(frac * @as(f32, @floatFromInt(total_ms))));
            if (edit_trim_drag == 1) {
                snd.trim_start_ms = @min(ms_at, end_ms -| 100);
                cfg.dirty = true;
            } else {
                const clamped = @max(ms_at, start_ms + 100);
                snd.trim_end_ms = if (clamped >= total_ms - 50) 0 else clamped;
                cfg.dirty = true;
            }
        }
        y += 36;
    }

    const ok_l = i18n.tr("Pronto", "Done");
    const ok_w = moldura.larguraBotao(ctx, ok_l);
    const ok_r: d.Rect = .{ .x = r.right() - moldura.pad - ok_w, .y = r.bottom() - 46, .w = ok_w, .h = 32 };
    if (moldura.botao(ctx, dl, id_panel + 0x345, ok_r, ok_l, .primario, true)) {
        salvarEditorTextos(id);
        fecharEditor();
    }
}

/// O alto-falante na ponta das abas: abre e fecha o volume.
fn botaoVolume(ctx: *d.Ctx, dl: *c.ImDrawList, br: d.Rect) void {
    const hb = d.hit(ctx, id_panel + 0x120, br);
    qa.mark(br, "soundboard-volume", .{});
    d.rect(dl, br, if (vol_aberto) ctx.col(.accent).alpha(0.2) else if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.5), 13);
    d.border(dl, br, if (vol_aberto) ctx.col(.accent) else ctx.col(.border), 13, 1);
    const s = &ctx.st.settings;
    const mudo = s.soundboard_volume == 0 and s.soundboard_monitor_volume == 0;
    const ink = if (vol_aberto) ctx.col(.text) else ctx.col(.muted);
    icons.speaker(dl, br.x + br.w / 2 + 1, br.y + br.h / 2, ink.u());
    if (mudo) d.line(dl, br.x + 9, br.y + 5, br.right() - 9, br.bottom() - 5, ctx.col(.danger), 1.8);
    var tb: [96]u8 = undefined;
    d.tip(ctx, br, i18n.fmt(&tb, "Volume: na call {d}%, para você {d}%", "Volume: call {d}%, for you {d}%", .{ s.soundboard_volume, s.soundboard_monitor_volume }), hb.hovered);
    if (hb.clicked) {
        vol_aberto = !vol_aberto;
        if (vol_aberto) fx_aberto = false;
    }
}

/// Os dois volumes: o que vai para a call (para dentro do microfone) e o que você ouve.
fn painelVolume(ctx: *d.Ctx, dl: *c.ImDrawList, pr: d.Rect) void {
    const s = &ctx.st.settings;
    d.rect(dl, pr, ctx.col(.text).alpha(0.035), 9);
    d.border(dl, pr, ctx.col(.border), 9, 1);
    const linhas = [_]struct { pt: []const u8, en: []const u8, tip_pt: []const u8, tip_en: []const u8, v: *u8, mark: []const u8 }{
        .{ .pt = "Na call", .en = "Call", .tip_pt = "O volume dos sons que vão para o seu microfone: o que os outros ouvem.", .tip_en = "The volume of the sounds going into your microphone: what the others hear.", .v = &s.soundboard_volume, .mark = "soundboard-vol-call" },
        .{ .pt = "Para você", .en = "For you", .tip_pt = "O que você ouve: o \"Ouvir também\" numa call, os sons fora de uma call e as prévias de Buscar sons.", .tip_en = "What you hear: \"Hear it too\" in a call, sounds outside a call and the Find sounds previews.", .v = &s.soundboard_monitor_volume, .mark = "soundboard-vol-me" },
    };
    const font = ctx.ui.get(.medium);
    var lw: f32 = 0;
    for (linhas) |l| lw = @max(lw, d.width(font, 12, i18n.tr(l.pt, l.en)));
    lw = @min(lw, pr.w * 0.35);
    const pw = d.width(ctx.ui.get(.semibold), 12, "100%");
    for (linhas, 0..) |l, i| {
        const row: d.Rect = .{ .x = pr.x + 12, .y = pr.y + 8 + @as(f32, @floatFromInt(i)) * 29, .w = pr.w - 24, .h = 29 };
        const label = i18n.tr(l.pt, l.en);
        const lr: d.Rect = .{ .x = row.x, .y = row.y, .w = lw, .h = row.h };
        _ = d.textClipped(dl, font, 12, row.x, d.centerY(row, 12), ctx.col(.muted), label, lw);
        d.tip(ctx, lr, i18n.tr(l.tip_pt, l.tip_en), ctx.hovering(lr));
        const tr: d.Rect = .{ .x = row.x + lw + 14, .y = row.y + row.h / 2 - 2, .w = @max(row.w - lw - 14 - pw - 14, 30), .h = 4 };
        if (sliderPct(ctx, dl, id_panel + 0x130 + i, tr, l.v, l.mark)) vol_mudou = true;
        var vb: [8]u8 = undefined;
        const vt = std.fmt.bufPrint(&vb, "{d}%", .{l.v.*}) catch "";
        d.text(dl, ctx.ui.get(.semibold), 12, row.right() - d.width(ctx.ui.get(.semibold), 12, vt), d.centerY(row, 12), ctx.col(.text), vt);
    }
}

/// Uma barra de 0 a 100%: arrastar, clicar ou a roda (de 5 em 5). true: mudou.
fn sliderPct(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, tr: d.Rect, v: *u8, mark: []const u8) bool {
    const hr: d.Rect = .{ .x = tr.x - 8, .y = tr.y - 11, .w = tr.w + 16, .h = tr.h + 22 };
    const hb = d.hit(ctx, id, hr);
    qa.mark(hr, "{s}", .{mark});
    var nv: i32 = v.*;
    if (hb.held) nv = @intFromFloat(@round(std.math.clamp((ctx.mouse.x - tr.x) / tr.w, 0, 1) * 100));
    if (hb.hovered and ctx.io.*.MouseWheel != 0) nv += if (ctx.io.*.MouseWheel > 0) @as(i32, 5) else -5;
    nv = std.math.clamp(nv, 0, 100);
    const mudou = nv != v.*;
    v.* = @intCast(nv);
    const k = @as(f32, @floatFromInt(v.*)) / 100;
    d.rect(dl, tr, ctx.col(.elevated).mix(ctx.col(.text), 0.1), 2);
    d.rect(dl, .{ .x = tr.x, .y = tr.y, .w = tr.w * k, .h = tr.h }, ctx.col(.accent), 2);
    const kx = tr.x + tr.w * k;
    d.circle(dl, kx, tr.y + tr.h / 2, if (hb.hovered or hb.held) 7.5 else 6.5, d.Rgba.white);
    c.ImDrawList_AddCircleEx(dl, d.v(kx, tr.y + tr.h / 2), if (hb.hovered or hb.held) 7.5 else 6.5, ctx.col(.border).u(), 0, 1, 0);
    return mudou;
}

/// O rodapé: as duas opções em cima; embaixo, "Parar tudo" na esquerda e, na direita, as
/// configurações e "Adicionar som…" (a ação principal, na ponta, como em todo diálogo).
fn rodape(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, tocando: bool) void {
    const s = &ctx.st.settings;
    const pe = moldura.rodape(ctx, dl, r, rodape_h);
    const chips = [_]struct { pt: []const u8, en: []const u8, tip_pt: []const u8, tip_en: []const u8, value: *bool, mark: []const u8 }{
        .{ .pt = "Ouvir também", .en = "Hear it too", .tip_pt = "Numa call, o som também toca nos seus fones.", .tip_en = "In a call, the sound also plays in your headphones.", .value = &s.soundboard_monitor, .mark = "soundboard-monitor" },
        .{ .pt = "Um por cima do outro", .en = "Overlap", .tip_pt = "Um som novo toca junto com o que já está tocando, em vez de cortar.", .tip_en = "A new sound plays along with the one already playing, instead of cutting it.", .value = &s.soundboard_overlap, .mark = "soundboard-overlap" },
    };
    var cx = r.x + moldura.pad;
    const cy = pe.faixa.y + 12;
    for (chips, 0..) |ch, i| {
        const label = i18n.tr(ch.pt, ch.en);
        const cw = @min(d.width(ctx.ui.get(.medium), 12, label) + 34, r.right() - moldura.pad - cx);
        if (cw < 40) break;
        const cr: d.Rect = .{ .x = cx, .y = cy, .w = cw, .h = 28 };
        cx += cw + 8;
        const hb = d.hit(ctx, id_panel + 0x110 + i, cr);
        qa.mark(cr, "{s}", .{ch.mark});
        const on = ch.value.*;
        d.rect(dl, cr, if (on) ctx.col(.accent).alpha(0.2) else if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.5), 14);
        d.border(dl, cr, if (on) ctx.col(.accent) else ctx.col(.border), 14, 1);
        d.circle(dl, cr.x + 14, cr.y + 14, 5, if (on) ctx.col(.accent) else ctx.col(.faint));
        _ = d.textClipped(dl, ctx.ui.get(.medium), 12, cr.x + 24, d.centerY(cr, 12), if (on) ctx.col(.text) else ctx.col(.muted), label, cr.w - 30);
        d.tip(ctx, cr, i18n.tr(ch.tip_pt, ch.tip_en), hb.hovered);
        if (hb.clicked) {
            ch.value.* = !on;
            ctx.act(.save_settings);
        }
    }
    const by = cy + 28 + 10;
    const bh: f32 = 32;
    // Parar tudo vira vermelho enquanto algo toca.
    const stop_l = i18n.tr("Parar tudo", "Stop all");
    const stop_r: d.Rect = .{ .x = r.x + moldura.pad, .y = by, .w = moldura.larguraBotao(ctx, stop_l), .h = bh };
    qa.mark(stop_r, "soundboard-stop", .{});
    if (moldura.botao(ctx, dl, id_panel + 0x100, stop_r, stop_l, if (tocando) .perigo else .secundario, true)) stopAll();
    const add_l = i18n.tr("Adicionar som…", "Add sound…");
    const add_w = moldura.larguraBotao(ctx, add_l);
    const add_r: d.Rect = .{ .x = r.right() - moldura.pad - add_w, .y = by, .w = add_w, .h = bh };
    qa.mark(add_r, "soundboard-add", .{});
    if (moldura.botao(ctx, dl, id_panel + 0x101, add_r, add_l, .primario, cfg.n < mesa.max_sounds)) startPick(ctx);
    // As configurações: só o ícone (o nome vai na dica), para caber em qualquer idioma.
    const set_r: d.Rect = .{ .x = add_r.x - 8 - bh, .y = by, .w = bh, .h = bh };
    qa.mark(set_r, "soundboard-settings", .{});
    const set_hit = moldura.botao(ctx, dl, id_panel + 0x102, set_r, "", .secundario, true);
    icons.gear(dl, set_r.x + set_r.w / 2, set_r.y + set_r.h / 2, ctx.col(.muted).u());
    d.tip(ctx, set_r, i18n.tr("Configurações da mesa de som", "Soundboard settings"), ctx.hovering(set_r));
    if (set_hit) {
        popup.close(ctx);
        s.page = .voz;
        ctx.act(.open_settings);
    }
}

// --- Pôr um som ------------------------------------------------------------------------

/// Esperando o arquivo do seletor do sistema.
var picking = false;
var pick_cancelled = std.atomic.Value(bool).init(false);

pub fn startPick(ctx: *d.Ctx) void {
    if (cfg.n + importando() >= mesa.max_sounds) return ctx.st.showToast(ctx.now_ms, true, "a mesa já tem {d} sons", "the soundboard already has {d} sounds", .{mesa.max_sounds});
    picking = true;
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
    if (!picking) return false;
    picking = false;
    importar(st, now_ms, path);
    return true;
}

/// Um arquivo entrando na mesa: lido, conferido e copiado numa thread (um arquivo de 10 MB
/// num disco lento não trava a interface); a interface só põe na lista quando acaba
/// (`colherImportacoes`, a cada quadro).
const Importacao = struct {
    /// 0: livre; 1: a thread trabalhando; 2: pronta para a interface.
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

var importacoes: [4]Importacao = @splat(.{});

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
    im.estado.store(1, .release);
    const t = c.SDL_CreateThread(importarMain, "mesa-importa", im) orelse {
        // Sem thread: faz aqui mesmo (é raro, e o arquivo entra do mesmo jeito).
        _ = importarMain(im);
        return;
    };
    c.SDL_DetachThread(t);
    var db: [mesa.name_max]u8 = undefined;
    st.showToast(now_ms, false, "pondo na mesa: {s}…", "adding to the soundboard: {s}…", .{mesa.displayName(&db, path)});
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
fn colherImportacoes(ctx: *d.Ctx) void {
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
        ctx.st.showToast(ctx.now_ms, false, "som novo na mesa: {s}", "new sound on the soundboard: {s}", .{shown});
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
fn remove(i: usize) void {
    if (i >= cfg.n) return;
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
    // Os mesmos dois volumes do alto-falante do painel.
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
