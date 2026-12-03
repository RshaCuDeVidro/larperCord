//! A mesa de som na interface: o painel que abre na faixa de voz (uma grade com os sons
//! da pessoa), a seção dela em Configurações → Voz (pôr, renomear, volume, atalho e
//! tirar), os atalhos dentro da janela e o que o `larpercord ctl` chama. A lista mora
//! aqui (`cfg`) e vai para o settings.kdl (core/mesa_som.zig); quem toca é
//! net/mesa_audio.zig, pela thread dos sons e, numa call, pela thread de voz.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const icons = @import("icons.zig");
const i18n = @import("i18n.zig");
const inbox = @import("inbox.zig");
const teclas = @import("teclas.zig");
const popup = @import("popup.zig");
const state = @import("state.zig");
const S = @import("settings_state.zig");
const mesa = @import("../core/mesa_som.zig");
const comb = @import("../core/combinacao.zig");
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

/// Toca o som `i` da lista: numa call, para dentro do microfone; fora dela, só para você.
pub fn play(st: *const state.State, i: usize, server_muted: bool) Play {
    const s = &st.settings;
    if (!s.voice_soundboard) return .off;
    if (i >= cfg.n) return .no_sound;
    if (blocked(st, server_muted)) return .muted;
    const snd = &cfg.sounds[i];
    var req: mesa_audio.Req = .{ .gain = snd.gain(), .slot = @intCast(i), .overlap = s.soundboard_overlap };
    var pb: [600]u8 = undefined;
    const path = mesa_audio.soundPath(&pb, snd.file()) orelse return .bad_name;
    if (!req.setPath(path)) return .bad_name;
    if (!mesa_audio.request(req)) return .busy;
    voz_audio.wakeBoard();
    return .ok;
}

pub fn stopAll() void {
    mesa_audio.stopAll();
    voz_audio.wakeBoard();
}

fn serverMuted(ctx: *d.Ctx) bool {
    const f = ctx.store.voiceFlags(ctx.store.me);
    return f.deaf or f.serverMuted();
}

/// O clique (ou o atalho) num som, com o aviso quando não toca.
fn playUi(ctx: *d.Ctx, i: usize) void {
    switch (play(ctx.st, i, serverMuted(ctx))) {
        .ok, .no_sound => {},
        .off => ctx.st.showToast(ctx.now_ms, true, "a mesa de som está desligada (Configurações → Recursos)", "the soundboard is off (Settings → Features)", .{}),
        .muted => ctx.st.showToast(ctx.now_ms, true, "você está mudo: o som não sairia", "you're muted: the sound wouldn't go out", .{}),
        .busy => ctx.st.showToast(ctx.now_ms, true, "sons demais na fila", "too many sounds queued", .{}),
        .bad_name => ctx.st.showToast(ctx.now_ms, true, "o arquivo deste som não está na pasta da mesa", "this sound's file isn't in the soundboard folder", .{}),
    }
}

// --- A cada quadro ---------------------------------------------------------------------

/// Esperando a combinação nova de um som (Configurações → Voz).
var capturing: ?usize = null;

/// Os atalhos de cada som (com a janela em foco), a troca de atalho e os avisos de som
/// que não abriu. Na lista de atalhos do app (ui/root.zig). true: a tecla era da troca e
/// nenhum outro atalho dispara neste quadro.
pub fn keys(ctx: *d.Ctx) bool {
    const s = &ctx.st.settings;
    mesa_audio.monitor.store(s.soundboard_monitor, .monotonic);
    // A lista mudou (pôs, tirou, renomeou, volume, atalho): vai para o settings.kdl.
    if (cfg.dirty and !c.ImGui_IsMouseDown(0)) {
        cfg.dirty = false;
        ctx.act(.save_settings);
    }
    const failed = mesa_audio.failed.swap(0, .acq_rel);
    if (failed != 0) failNotice(ctx, failed);
    if (capturing) |i| {
        if (!s.open or s.page != .voz or i >= cfg.n) {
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
        var kb: [32]u8 = undefined;
        if (!cb.usable()) {
            ctx.st.showToast(ctx.now_ms, true, "use Ctrl, Alt ou uma tecla F: {s} dispararia ao digitar", "use Ctrl, Alt or an F key: {s} would fire while typing", .{cb.format(&kb)});
        } else if (ctx.st.teclas.dono(cb, null)) |a| {
            const at = @import("atalhos.zig").deAcao(a);
            ctx.st.showToast(ctx.now_ms, true, "{s} já é de \"{s}\"", "{s} is already \"{s}\"", .{ cb.format(&kb), i18n.tr(at.pt, at.en) });
        } else if (cfg.keyOwner(cb, i)) |o| {
            ctx.st.showToast(ctx.now_ms, true, "{s} já toca \"{s}\"", "{s} already plays \"{s}\"", .{ cb.format(&kb), cfg.sounds[o].name() });
        } else {
            cfg.sounds[i].key = cb;
            cfg.dirty = true;
        }
        return true;
    }
    if (!s.voice_soundboard or cfg.n == 0) return false;
    // Digitando num campo (a caixa de texto, a busca): Ctrl+letra é do campo.
    if (ctx.io.*.WantTextInput and !ctx.io.*.KeyCtrl and !ctx.io.*.KeyAlt) return false;
    for (cfg.constSlice(), 0..) |*snd, i| if (snd.key) |cb| if (teclas.hit(ctx.io, cb, false)) playUi(ctx, i);
    return false;
}

fn failNotice(ctx: *d.Ctx, failed: u32) void {
    const slot = (failed >> 8) -| 1;
    const name = if (slot < cfg.n) cfg.sounds[slot].name() else "?";
    switch (failed & 0xff) {
        1 => ctx.st.showToast(ctx.now_ms, true, "\"{s}\" passa de 10 MB", "\"{s}\" is over 10 MB", .{name}),
        2 => ctx.st.showToast(ctx.now_ms, true, "\"{s}\" passa de 60 s", "\"{s}\" is longer than 60 s", .{name}),
        3 => ctx.st.showToast(ctx.now_ms, true, "\"{s}\": use WAV, MP3 ou Ogg Opus", "\"{s}\": use WAV, MP3 or Ogg Opus", .{name}),
        4, 5 => ctx.st.showToast(ctx.now_ms, true, "\"{s}\" está estragado ou não tem som", "\"{s}\" is damaged or has no sound", .{name}),
        6 => ctx.st.showToast(ctx.now_ms, true, "o arquivo de \"{s}\" sumiu da pasta da mesa", "the file for \"{s}\" is gone from the soundboard folder", .{name}),
        else => ctx.st.showToast(ctx.now_ms, true, "sem memória para tocar \"{s}\"", "out of memory playing \"{s}\"", .{name}),
    }
}

// --- O painel (faixa de voz) -----------------------------------------------------------

pub fn open(ctx: *d.Ctx, x: f32, y: f32) void {
    ctx.popup(.{ .mesa_som = .{ .x = x, .y = y } });
}

/// Quanto a grade do painel rolou.
var grid_scroll: f32 = 0;

/// O painel: a grade de sons, parar tudo e as duas opções, como no mixer.
pub fn draw(ctx: *d.Ctx, x: f32, y: f32) void {
    const s = &ctx.st.settings;
    // A aba "Buscar sons" (ui/sons_busca_ui.zig) é mais larga e tem altura fixa.
    const find = busca.aba == 1;
    const wd: f32 = if (find) 420 else 360;
    const tabs_h: f32 = 34;
    const header: f32 = 56 + tabs_h;
    const cols: usize = 3;
    const tile_h: f32 = 50;
    const gap: f32 = 8;
    const rows = @max((cfg.n + cols - 1) / cols, 1);
    const max_h = @max(ctx.win.h - 24, 160);
    const grid_h = @as(f32, @floatFromInt(rows)) * (tile_h + gap);
    const footer: f32 = 92;
    const h = if (find) @min(@as(f32, 560), max_h) else @min(header + grid_h + footer, max_h);
    const r = popup.fit(ctx, x, y, wd, h);
    const dl = popup.beginWindow("##soundboard", r);
    defer c.ImGui_End();
    qa.mark(r, "soundboard-card", .{});
    d.shadow(dl, r, 14, 22, ctx.col(.shadow).alpha(0.55));
    d.rect(dl, r, ctx.col(.elevated), 14);
    d.border(dl, r, ctx.col(.border), 14, 1);
    d.rect(dl, .{ .x = r.x + 1, .y = r.y + 1, .w = r.w - 2, .h = 2.5 }, ctx.col(.accent).alpha(0.85), 4);

    const in_call = ctx.st.voice != null;
    const muted = blocked(ctx.st, serverMuted(ctx));
    d.text(dl, ctx.ui.get(.bold), 14, r.x + 16, r.y + 12, ctx.col(.text), i18n.tr("Mesa de som", "Soundboard"));
    const sub = if (!s.voice_soundboard)
        i18n.tr("desligada em Configurações → Recursos", "turned off in Settings → Features")
    else if (muted)
        i18n.tr("você está mudo: nada sai", "you're muted: nothing goes out")
    else if (in_call)
        i18n.tr("toca para dentro do seu microfone", "plays into your microphone")
    else
        i18n.tr("fora de uma call: só você ouve", "not in a call: only you hear it");
    _ = d.textClipped(dl, ctx.ui.get(.regular), 11.5, r.x + 16, r.y + 31, if (muted or !s.voice_soundboard) ctx.col(.danger) else ctx.col(.muted), sub, r.w - 64);
    const xr: d.Rect = .{ .x = r.right() - 37, .y = r.y + 9, .w = 28, .h = 28 };
    const xh = d.hit(ctx, id_panel, xr);
    qa.mark(xr, "soundboard-close", .{});
    if (xh.hovered) d.rect(dl, xr, ctx.col(.hover), 7);
    d.line(dl, xr.x + 9, xr.y + 9, xr.x + 19, xr.y + 19, ctx.col(.muted), 1.8);
    d.line(dl, xr.x + 19, xr.y + 9, xr.x + 9, xr.y + 19, ctx.col(.muted), 1.8);
    if (xh.clicked) return popup.close(ctx);
    busca.abas(ctx, dl, r.x + 16, r.y + 50);
    if (find) return busca.painel(ctx, dl, .{ .x = r.x + 16, .y = r.y + header, .w = r.w - 32, .h = r.bottom() - r.y - header - 14 });

    const usable = s.voice_soundboard and !muted;
    const playing = mesa_audio.playingMask();
    if (playing != 0) anim.every(100);
    var yy = r.y + header;
    const tw = (r.w - 32 - gap * @as(f32, @floatFromInt(cols - 1))) / @as(f32, @floatFromInt(cols));
    if (cfg.n == 0) {
        _ = d.textClipped(dl, ctx.ui.get(.regular), 12.5, r.x + 16, yy + 14, ctx.col(.faint), i18n.tr("Nenhum som ainda: ponha um com Adicionar som…", "No sounds yet: add one with Add sound…"), r.w - 32);
        yy += tile_h + gap;
    }
    // A grade rola com a roda quando os sons não cabem na janela.
    const grid: d.Rect = .{ .x = r.x, .y = yy, .w = r.w, .h = @max(r.bottom() - footer - yy, 0) };
    const max_scroll = @max(grid_h - grid.h, 0);
    if (ctx.hovering(grid) and ctx.io.*.MouseWheel != 0) grid_scroll -= ctx.io.*.MouseWheel * 40;
    grid_scroll = std.math.clamp(grid_scroll, 0, max_scroll);
    c.ImDrawList_PushClipRect(dl, d.v(grid.x, grid.y), d.v(grid.right(), grid.bottom()), true);
    for (cfg.constSlice(), 0..) |*snd, i| {
        const col = i % cols;
        const row = i / cols;
        const tr: d.Rect = .{ .x = r.x + 16 + @as(f32, @floatFromInt(col)) * (tw + gap), .y = yy - grid_scroll + @as(f32, @floatFromInt(row)) * (tile_h + gap), .w = tw, .h = tile_h };
        // Fora da área à vista: nem desenha nem recebe clique.
        if (tr.bottom() <= grid.y or tr.y >= grid.bottom()) continue;
        if (tr.y + tr.h / 2 < grid.y or tr.y + tr.h / 2 > grid.bottom()) continue;
        const hb = d.hit(ctx, id_panel + 1 + i, tr);
        qa.mark(tr, "soundboard-tile:{d}", .{i});
        const on = playing & (@as(u64, 1) << @intCast(@min(i, 63))) != 0;
        const k = anim.to(anim.id("mesa-tile", i), if (hb.hovered and usable) 1 else 0, 22);
        d.rect(dl, tr, if (on) ctx.col(.accent).alpha(0.28) else ctx.col(.rail).alpha(0.7).mix(ctx.col(.hover), k), 9);
        d.border(dl, tr, if (on) ctx.col(.accent) else ctx.col(.border), 9, if (on) 2 else 1);
        const fade: f32 = if (usable) 1 else 0.45;
        _ = d.textClipped(dl, ctx.ui.get(.semibold), 13, tr.x + 10, tr.y + 8, ctx.col(.text).alpha(fade), snd.name(), tr.w - 20);
        if (snd.key) |cb| {
            var kb: [32]u8 = undefined;
            _ = d.textClipped(dl, ctx.ui.get(.regular), 10.5, tr.x + 10, tr.y + 29, ctx.col(.faint).alpha(fade), cb.format(&kb), tr.w - 20);
        }
        if (on) qa.mark(tr, "soundboard-playing:{d}", .{i});
        d.tip(ctx, tr, snd.name(), hb.hovered);
        if (hb.clicked) playUi(ctx, i);
    }
    c.ImDrawList_PopClipRect(dl);

    // Rodapé: parar tudo, pôr um som, as opções e as configurações.
    var fy = r.bottom() - footer + 8;
    d.line(dl, r.x + 12, fy - 6, r.right() - 12, fy - 6, ctx.col(.border), 1);
    var bx = r.x + 16;
    const buttons = [_]struct { pt: []const u8, en: []const u8, mark: []const u8 }{
        .{ .pt = "Parar tudo", .en = "Stop all", .mark = "soundboard-stop" },
        .{ .pt = "Adicionar som…", .en = "Add sound…", .mark = "soundboard-add" },
        .{ .pt = "Configurações", .en = "Settings", .mark = "soundboard-settings" },
    };
    for (buttons, 0..) |b, i| {
        const label = i18n.tr(b.pt, b.en);
        const bw = d.width(ctx.ui.get(.medium), 12.5, label) + 20;
        const br: d.Rect = .{ .x = bx, .y = fy, .w = bw, .h = 30 };
        bx += bw + 8;
        const hb = d.hit(ctx, id_panel + 0x100 + i, br);
        qa.mark(br, "{s}", .{b.mark});
        d.rect(dl, br, if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.7), 7);
        d.border(dl, br, ctx.col(.border), 7, 1);
        d.text(dl, ctx.ui.get(.medium), 12.5, br.x + 10, d.centerY(br, 12.5), if (i == 0 and playing != 0) ctx.col(.danger) else ctx.col(.text), label);
        if (hb.clicked) switch (i) {
            0 => stopAll(),
            1 => startPick(ctx),
            else => {
                popup.close(ctx);
                s.page = .voz;
                ctx.act(.open_settings);
            },
        };
    }
    fy += 40;
    const chips = [_]struct { pt: []const u8, en: []const u8, tip_pt: []const u8, tip_en: []const u8, value: *bool, mark: []const u8 }{
        .{ .pt = "Ouvir também", .en = "Hear it too", .tip_pt = "Numa call, o som também toca nos seus fones.", .tip_en = "In a call, the sound also plays in your headphones.", .value = &s.soundboard_monitor, .mark = "soundboard-monitor" },
        .{ .pt = "Um por cima do outro", .en = "Overlap", .tip_pt = "Um som novo toca junto com o que já está tocando, em vez de cortar.", .tip_en = "A new sound plays along with the one already playing, instead of cutting it.", .value = &s.soundboard_overlap, .mark = "soundboard-overlap" },
    };
    var cx = r.x + 16;
    for (chips, 0..) |ch, i| {
        const label = i18n.tr(ch.pt, ch.en);
        const cw = d.width(ctx.ui.get(.medium), 12, label) + 34;
        const cr: d.Rect = .{ .x = cx, .y = fy, .w = cw, .h = 28 };
        cx += cw + 8;
        const hb = d.hit(ctx, id_panel + 0x110 + i, cr);
        qa.mark(cr, "{s}", .{ch.mark});
        const on = ch.value.*;
        d.rect(dl, cr, if (on) ctx.col(.accent).alpha(0.2) else if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.5), 14);
        d.border(dl, cr, if (on) ctx.col(.accent) else ctx.col(.border), 14, 1);
        d.circle(dl, cr.x + 14, cr.y + 14, 5, if (on) ctx.col(.accent) else ctx.col(.faint));
        d.text(dl, ctx.ui.get(.medium), 12, cr.x + 24, d.centerY(cr, 12), if (on) ctx.col(.text) else ctx.col(.muted), label);
        d.tip(ctx, cr, i18n.tr(ch.tip_pt, ch.tip_en), hb.hovered);
        if (hb.clicked) {
            ch.value.* = !on;
            ctx.act(.save_settings);
        }
    }
}

// --- Pôr um som ------------------------------------------------------------------------

/// Esperando o arquivo do seletor do sistema.
var picking = false;
var pick_cancelled = std.atomic.Value(bool).init(false);

pub fn startPick(ctx: *d.Ctx) void {
    if (cfg.n == mesa.max_sounds) return ctx.st.showToast(ctx.now_ms, true, "a mesa já tem {d} sons", "the soundboard already has {d} sounds", .{mesa.max_sounds});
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

/// O seletor devolveu um arquivo: confere, copia para a pasta da mesa e põe na lista.
/// true: o arquivo era daqui.
pub fn takePicked(st: *state.State, now_ms: i64, path: [:0]const u8) bool {
    if (!picking) return false;
    picking = false;
    const bytes = mesa_audio.readFile(path) catch |e| {
        importFailed(st, now_ms, e);
        return true;
    };
    defer c.SDL_free(@constCast(bytes.ptr));
    _ = mesa.check(std.heap.c_allocator, bytes, mesa.max_ms) catch |e| {
        importFailed(st, now_ms, e);
        return true;
    };
    var nb: [mesa.file_max]u8 = undefined;
    const name = mesa.copyName(&nb, path, &cfg);
    var pb: [600]u8 = undefined;
    const dst = mesa_audio.soundPath(&pb, name) orelse {
        st.showToast(now_ms, true, "não consegui copiar o arquivo para a pasta do larperCord", "couldn't copy the file into larperCord's folder", .{});
        return true;
    };
    if (std.mem.lastIndexOfScalar(u8, dst, '/')) |slash| _ = fsutil.ensureDir(dst[0..slash]);
    // Pelo SDL: nome com acento funciona também no Windows.
    if (!c.SDL_SaveFile(dst.ptr, bytes.ptr, bytes.len)) {
        _ = c.SDL_RemovePath(dst.ptr);
        st.showToast(now_ms, true, "não consegui copiar o arquivo para a pasta do larperCord", "couldn't copy the file into larperCord's folder", .{});
        return true;
    }
    var db: [mesa.name_max]u8 = undefined;
    const shown = mesa.displayName(&db, path);
    _ = cfg.add(shown, name);
    st.showToast(now_ms, false, "som novo na mesa: {s}", "new sound on the soundboard: {s}", .{shown});
    return true;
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

/// Tira o som `i` e, se ninguém mais usa, a cópia dele.
fn remove(i: usize) void {
    if (i >= cfg.n) return;
    stopAll();
    var fb: [mesa.file_max]u8 = undefined;
    const file = cfg.sounds[i].file();
    @memcpy(fb[0..file.len], file);
    cfg.remove(i);
    if (cfg.usesFile(fb[0..file.len])) return;
    var pb: [600]u8 = undefined;
    if (mesa_audio.soundPath(&pb, fb[0..file.len])) |p| _ = c.SDL_RemovePath(p.ptr);
}

// --- Configurações → Voz -----------------------------------------------------------------

var renaming: ?usize = null;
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
    p.note(i18n.tr("WAV, MP3 ou Ogg Opus, até 10 MB e 60 s. O arquivo é copiado para a pasta mesa do larperCord, nas configurações; vale para todas as contas.", "WAV, MP3 or Ogg Opus, up to 10 MB and 60 s. The file is copied into larperCord's mesa folder, in the settings; it's the same for every account."));
    p.note(i18n.tr("Atalhos funcionam com a janela em foco. Para um atalho do sistema, use larpercord ctl sound-play <nome>.", "Shortcuts work while the window is focused. For a system shortcut, use larpercord ctl sound-play <name>."));
    p.y += 4;
    var i: usize = 0;
    while (i < cfg.n) : (i += 1) {
        if (soundRow(p, i)) break;
    }
    if (p.button(i18n.tr("Adicionar som…", "Add sound…"), false)) startPick(ctx);
    if (mesa_audio.playingMask() != 0) {
        p.sameLine();
        if (p.buttonSoft(i18n.tr("Parar tudo", "Stop all"))) stopAll();
        anim.every(100);
    }
}

/// Uma linha: tocar, o nome (clique para renomear), o atalho, tirar e o volume embaixo.
/// true: a lista mudou (o som saiu) e o resto fica para o próximo quadro.
fn soundRow(p: anytype, i: usize) bool {
    const ctx = p.ctx;
    const snd = &cfg.sounds[i];
    const y0 = p.y;
    const base = id_page + i * 8;
    const playing = mesa_audio.playingMask() & (@as(u64, 1) << @intCast(@min(i, 63))) != 0;

    // Tocar.
    const play_r: d.Rect = .{ .x = p.x, .y = y0, .w = 36, .h = 36 };
    const ph = d.hit(ctx, base, play_r);
    qa.mark(play_r, "mesa-play:{d}", .{i});
    d.circle(p.dl, play_r.x + 18, play_r.y + 18, 16, if (playing) ctx.col(.online) else ctx.col(.accent).mix(d.Rgba.white, if (ph.hovered) 0.1 else 0));
    const cx = play_r.x + 18;
    const cy = play_r.y + 18;
    c.ImDrawList_AddTriangleFilled(p.dl, d.v(cx - 4, cy - 7), d.v(cx - 4, cy + 7), d.v(cx + 7, cy), ctx.col(.accent_text).u());
    d.tip(ctx, play_r, i18n.tr("Tocar", "Play"), ph.hovered);
    if (ph.clicked) playUi(ctx, i);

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
    const waiting = capturing != null and capturing.? == i;
    const key_label = if (waiting) i18n.tr("aperte a combinação…", "press the keys…") else if (snd.key) |cb| cb.format(&kb) else i18n.tr("sem atalho", "no shortcut");
    const kw = @max(d.width(p.font(.medium), 13, key_label) + 24, 96);
    const key_r: d.Rect = .{ .x = del_r.x - 8 - kw, .y = y0 + 3, .w = kw, .h = 30 };
    const kh = d.hit(ctx, base + 2, key_r);
    qa.mark(key_r, "mesa-atalho:{d}", .{i});
    d.rect(p.dl, key_r, ctx.col(.rail).mix(ctx.col(.elevated), if (kh.hovered) 0.4 else 0.2), ctx.th.radius);
    d.border(p.dl, key_r, if (waiting) ctx.col(.accent) else ctx.col(.border), ctx.th.radius, if (waiting) 2 else 1);
    _ = d.textClipped(p.dl, p.font(.medium), 13, key_r.x + 12, d.centerY(key_r, 13), if (waiting) ctx.col(.accent) else if (snd.key != null) ctx.col(.text) else ctx.col(.faint), key_label, key_r.w - 20);
    d.tip(ctx, key_r, i18n.tr("Clique para escolher; botão direito tira", "Click to choose; right-click removes it"), kh.hovered);
    if (kh.clicked) capturing = if (waiting) null else i;
    if (kh.right and snd.key != null) {
        snd.key = null;
        cfg.dirty = true;
    }

    // O nome: clique para renomear (Enter grava, Esc cancela).
    const name_x = play_r.right() + 12;
    const name_w = @max(key_r.x - 12 - name_x, 40);
    const name_r: d.Rect = .{ .x = name_x, .y = y0 + 3, .w = name_w, .h = 30 };
    if (renaming != null and renaming.? == i) {
        const fs: f32 = 15;
        c.ImGui_PushFontFloat(p.font(.medium), fs * d.text_scale);
        c.ImGui_SetCursorScreenPos(d.v(name_r.x, name_r.y + 2));
        c.ImGui_SetNextItemWidth(name_r.w);
        if (rename_focus) {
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
            renaming = i;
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
        if (renaming != null) renaming = null;
        capturing = null;
        remove(i);
        return true;
    }
    return false;
}
