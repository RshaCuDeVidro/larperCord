//! O editor de um som, dentro do painel da mesa (ui/mesa_painel.zig): a forma de onda com o
//! recorte e o começo e o fim suaves; o nome, o emoji, a cor, a pasta, o atalho e o que
//! acontece ao apertar; o volume, a velocidade, o tom e o efeito.
//!
//! Tudo vale na hora e fica guardado sozinho (não há "salvar"). Com o teste tocando, uma
//! mudança recomeça o teste, para ouvir o que se mexeu. As contas são de
//! core/mesa_efeitos.zig, na thread que decodifica. Ids de `d.hit`: 0xE5800 a 0xE58FF.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const icons = @import("icons.zig");
const i18n = @import("i18n.zig");
const forum = @import("forum.zig");
const dropdown = @import("dropdown.zig");
const popup = @import("popup.zig");
const moldura = @import("moldura.zig");
const estado = @import("mesa_estado.zig");
const pecas = @import("mesa_pecas.zig");
const pick = @import("emoji_picker.zig");
const ui = @import("mesa_som.zig");
const mesa = @import("../core/mesa_som.zig");
const efeitos = @import("../core/mesa_efeitos.zig");
const mesa_audio = @import("../net/mesa_audio.zig");
const voz_audio = @import("../net/voz_audio.zig");

const id_ed: usize = 0xE5800;
const pad = moldura.pad;
const onda_h: f32 = 84;
const passo_y: f32 = 46;

const emojis_rapidos = [_][]const u8{ "🔥", "💀", "💨", "🎺", "😂", "🔊" };

var nome: [mesa.name_max + 1]u8 = @splat(0);
var emoji: [mesa.emoji_max + 1]u8 = @splat(0);
var pasta: [mesa.cat_max + 1]u8 = @splat(0);
/// A forma de onda do som aberto (null: ainda vindo).
var onda: ?mesa_audio.Onda = null;
/// Qual alça do recorte está na mão.
var alca: enum { nenhuma, ini, fim } = .nenhuma;
/// O teste está tocando (e quando começou: o som leva um instante para sair), e se algo que
/// se ouve mudou desde então.
var testando = false;
var testou_ms: i64 = 0;
var mudou = false;
var apagar_ms: i64 = 0;
/// Acabou de abrir: começa do alto (a rolagem é da janela, que é a mesma para todo som).
var do_alto = false;
var dd_pasta: u8 = 0;

pub fn abrir(id: u8) void {
    const i = ui.cfg.indexOf(id) orelse return;
    const s = &ui.cfg.sounds[i];
    ui.painel.editando = id;
    por(&nome, s.name());
    por(&emoji, s.emoji());
    por(&pasta, s.cat());
    onda = null;
    alca = .nenhuma;
    testando = false;
    mudou = false;
    apagar_ms = 0;
    do_alto = true;
    mesa_audio.pedirOnda(s.file());
    voz_audio.wakeDecoder();
}

fn por(buf: []u8, v: []const u8) void {
    @memset(buf, 0);
    const n = @min(v.len, buf.len - 1);
    @memcpy(buf[0..n], v[0..n]);
}

fn texto(buf: []const u8) []const u8 {
    return std.mem.sliceTo(buf, 0);
}

fn fechar(id: u8) void {
    // A pasta só entra ao sair do campo: escrever "Memes" não pode criar "M", "Me", "Mem"…
    _ = ui.cfg.editar(id, texto(&nome), texto(&emoji), texto(&pasta));
    ui.painel.editando = null;
    if (ui.capturing) |cap| if (cap.onde == .painel) {
        ui.capturing = null;
    };
}

fn testar(ctx: *d.Ctx, i: usize) void {
    ui.playUiEx(ctx, i, true);
    testando = true;
    testou_ms = ctx.now_ms;
    mudou = false;
}

/// O som mudou de um jeito que se ouve.
fn ouve() void {
    ui.cfg.dirty = true;
    mudou = true;
}

pub fn draw(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, id: u8) void {
    const cfg = &ui.cfg;
    const i = cfg.indexOf(id) orelse return;
    const snd = &cfg.sounds[i];
    const tocando = mesa_audio.playingMask().has(id);
    if (testando and !tocando and ctx.now_ms - testou_ms > 1500) testando = false;
    if (mudou and !c.ImGui_IsMouseDown(0)) {
        mudou = false;
        if (testando) testar(ctx, i);
    }
    colher(snd);

    // O alto: voltar, qual som é, testar e pronto.
    const h: f32 = 32;
    const y = r.y + 10;
    if (pecas.botaoIcone(ctx, dl, id_ed, .{ .x = r.x + pad, .y = y, .w = h, .h = h }, .voltar, false, i18n.tr("Voltar para os sons", "Back to the sounds"), "soundboard-edit-back")) return fechar(id);
    const ok_l = i18n.tr("Pronto", "Done");
    const ok_w = moldura.larguraBotao(ctx, ok_l);
    const ok_r: d.Rect = .{ .x = r.right() - pad - ok_w, .y = y, .w = ok_w, .h = h };
    qa.mark(ok_r, "soundboard-edit-done", .{});
    if (moldura.botao(ctx, dl, id_ed + 1, ok_r, ok_l, .primario, true)) return fechar(id);
    const tl = if (tocando) i18n.tr("Parar", "Stop") else i18n.tr("Testar", "Preview");
    // A mesma largura nos dois: o botão não anda debaixo do mouse.
    const tw = @max(moldura.larguraBotao(ctx, i18n.tr("Parar", "Stop")), moldura.larguraBotao(ctx, i18n.tr("Testar", "Preview")));
    const tr: d.Rect = .{ .x = ok_r.x - 8 - tw, .y = y, .w = tw, .h = h };
    qa.mark(tr, "soundboard-edit-test", .{});
    if (moldura.botao(ctx, dl, id_ed + 2, tr, tl, .secundario, true)) {
        if (tocando) {
            ui.pararSom(id);
            testando = false;
        } else testar(ctx, i);
    }
    d.tip(ctx, tr, i18n.tr("Só você ouve", "Only you hear it"), ctx.hovering(tr));
    const sx = r.x + pad + h + 10;
    pecas.selo(ctx, dl, .{ .x = sx, .y = y, .w = h, .h = h }, snd, if (snd.color != 0) d.Rgba.hex(snd.color) else ctx.col(.accent), 1);
    _ = d.textClipped(dl, ctx.ui.get(.semibold), 14.5, sx + h + 10, d.centerY(.{ .x = 0, .y = y, .w = 0, .h = h }, 14.5), ctx.col(.text), snd.name(), tr.x - 10 - sx - h - 10);

    // O resto rola quando não cabe.
    const area: d.Rect = .{ .x = r.x, .y = y + h + 10, .w = r.w - 4, .h = @max(r.bottom() - y - h - 18, 20) };
    const rl = d.beginRegion(ctx, "##mesa-editor", area, 0);
    popup.track(rl);
    if (do_alto) c.ImGui_SetScrollY(0);
    do_alto = false;
    const topo = area.y - c.ImGui_GetScrollY();
    const x = area.x + pad;
    const w = area.w - 2 * pad - 4;
    var fim = topo;
    fim = formaDeOnda(ctx, rl, snd, .{ .x = x, .y = fim + 2, .w = w, .h = onda_h }, tocando);
    if (w >= 560) {
        const cw = (w - 28) / 2;
        const a = identidade(ctx, rl, i, x, fim, cw);
        const b = som(ctx, rl, snd, x + cw + 28, fim, cw);
        fim = @max(a, b);
    } else {
        fim = identidade(ctx, rl, i, x, fim, w);
        fim = som(ctx, rl, snd, x, fim + 6, w);
    }
    const apagou = apagar(ctx, rl, i, x, fim + 4, w);
    d.endRegion(ctx, fim + 48, x);
    if (apagou) return;
    // O nome e o emoji entram enquanto se escreve; a pasta fica como está.
    _ = cfg.editar(id, texto(&nome), texto(&emoji), snd.cat());
}

/// A forma de onda pronta. A que veio de outro som (trocou de editor no meio) não serve.
fn colher(snd: *const mesa.Sound) void {
    if (onda != null) return;
    if (mesa_audio.colherOnda()) |o| {
        if (std.mem.eql(u8, o.nome(), snd.file())) onda = o;
    }
    if (onda == null) anim.every(50);
}

fn rotulo(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, s: []const u8) void {
    d.text(dl, ctx.ui.get(.medium), 12, x, y, ctx.col(.muted), s);
}

// --- A forma de onda ----------------------------------------------------------------------------

/// As barras do som inteiro: apagado o que ficou fora do recorte, e a altura segue o começo e
/// o fim suaves. Devolve onde o próximo pedaço começa.
fn formaDeOnda(ctx: *d.Ctx, dl: *c.ImDrawList, snd: *mesa.Sound, r: d.Rect, tocando: bool) f32 {
    const rad = @min(ctx.th.radius, 9);
    d.rect(dl, r, ctx.col(.rail).alpha(0.6), rad);
    d.border(dl, r, ctx.col(.border), rad, 1);
    qa.mark(r, "soundboard-edit-wave", .{});
    const total: u32 = if (snd.ms > 0) snd.ms else if (onda) |*o| o.ms else 0;
    const o = if (onda) |*v| (if (v.falhou or total < 200) null else v) else null;
    if (o == null) {
        const s = if (onda == null) i18n.tr("Lendo o som…", "Reading the sound…") else if (total > 0 and total < 200) i18n.tr("Curto demais para recortar", "Too short to trim") else i18n.tr("Não deu para ler este arquivo", "Couldn't read this file");
        d.text(dl, ctx.ui.get(.regular), 12.5, r.x + (r.w - d.width(ctx.ui.get(.regular), 12.5, s)) / 2, d.centerY(r, 12.5), ctx.col(.faint), s);
        return r.bottom() + 12;
    }
    const t: f32 = @floatFromInt(total);
    const ini = @min(snd.trim_start_ms, total - 100);
    const fim = if (snd.trim_end_ms > ini and snd.trim_end_ms <= total) snd.trim_end_ms else total;
    const dentro: d.Rect = .{ .x = r.x + 10, .y = r.y + 8, .w = r.w - 20, .h = r.h - 16 };
    const xi = dentro.x + dentro.w * @as(f32, @floatFromInt(ini)) / t;
    const xf = dentro.x + dentro.w * @as(f32, @floatFromInt(fim)) / t;
    d.rect(dl, .{ .x = xi, .y = r.y + 1, .w = xf - xi, .h = r.h - 2 }, ctx.col(.accent).alpha(0.1), 0);

    // As suavizações contam no tempo que se ouve: a 2x, 1 s delas cobre 2 s do arquivo.
    const vel = @as(f32, @floatFromInt(snd.aj.vel)) / 100;
    const px_ms = dentro.w / t;
    var fa = @as(f32, @floatFromInt(snd.aj.fade_in_ms)) * vel * px_ms;
    var fb = @as(f32, @floatFromInt(snd.aj.fade_out_ms)) * vel * px_ms;
    if (snd.aj.efeito == .reverso) std.mem.swap(f32, &fa, &fb);
    const pos: ?f32 = if (tocando) (if (mesa_audio.progressoDe(snd.id)) |k| xi + (xf - xi) * efeitos.posicaoNoTrecho(k, fim - ini, snd.aj) else null) else null;
    const n: usize = @intFromFloat(@max(@floor(dentro.w / 3), 1));
    const meio = dentro.y + dentro.h / 2;
    const cor = if (snd.color != 0) d.Rgba.hex(snd.color) else ctx.col(.accent);
    for (0..n) |k| {
        const de = k * mesa_audio.onda_n / n;
        const ate = @max((k + 1) * mesa_audio.onda_n / n, de + 1);
        var pico: u8 = 0;
        for (o.?.picos[de..@min(ate, mesa_audio.onda_n)]) |p| pico = @max(pico, p);
        const bx = dentro.x + @as(f32, @floatFromInt(k)) * 3;
        const no = bx + 1 >= xi and bx + 1 <= xf;
        var alt = @as(f32, @floatFromInt(pico)) / 255;
        if (no) {
            if (fa > 0) alt *= std.math.clamp((bx - xi) / fa, 0, 1);
            if (fb > 0) alt *= std.math.clamp((xf - bx) / fb, 0, 1);
        }
        const bh = @max(alt * dentro.h, 1.5);
        d.rect(dl, .{ .x = bx, .y = meio - bh / 2, .w = 2, .h = bh }, if (no) cor else ctx.col(.faint).alpha(0.45), 1);
    }
    if (pos) |p| d.rect(dl, .{ .x = p - 0.75, .y = r.y + 3, .w = 1.5, .h = r.h - 6 }, ctx.col(.text), 0);

    // As duas alças: clicar em qualquer lugar leva a mais perto.
    const hb = d.hit(ctx, id_ed + 3, r);
    if (hb.hovered or alca != .nenhuma) c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_ResizeEW);
    if (hb.hovered and c.ImGui_IsMouseClicked(0)) alca = if (@abs(ctx.mouse.x - xi) <= @abs(ctx.mouse.x - xf)) .ini else .fim;
    if (!c.ImGui_IsMouseDown(0)) alca = .nenhuma;
    if (alca != .nenhuma) {
        const ms: u32 = @intFromFloat(@round(std.math.clamp((ctx.mouse.x - dentro.x) / dentro.w, 0, 1) * t));
        const a0 = snd.trim_start_ms;
        const b0 = snd.trim_end_ms;
        if (alca == .ini) snd.trim_start_ms = @min(ms, fim -| 100) else {
            const m = @max(ms, ini + 100);
            // Encostou no fim: 0, "até o final".
            snd.trim_end_ms = if (m + 50 >= total) 0 else m;
        }
        if (snd.trim_start_ms != a0 or snd.trim_end_ms != b0) ouve();
    }
    for ([_]f32{ xi, xf }, 0..) |ax, k| {
        const viva = alca == @as(@TypeOf(alca), if (k == 0) .ini else .fim);
        qa.mark(.{ .x = ax - 5, .y = r.y, .w = 10, .h = r.h }, "soundboard-edit-trim:{d}", .{k});
        d.rect(dl, .{ .x = ax - 1, .y = r.y + 1, .w = 2, .h = r.h - 2 }, ctx.col(.accent), 0);
        d.rect(dl, .{ .x = ax - 4, .y = meio - 13, .w = 8, .h = 26 }, if (viva) ctx.col(.text) else ctx.col(.accent), if (ctx.th.radius < 1) 0 else 4);
        d.rect(dl, .{ .x = ax - 0.75, .y = meio - 5, .w = 1.5, .h = 10 }, ctx.col(.accent_text), 0);
    }

    var b1: [16]u8 = undefined;
    var b2: [16]u8 = undefined;
    var b3: [16]u8 = undefined;
    var tb: [96]u8 = undefined;
    const ly = r.bottom() + 8;
    rotulo(ctx, dl, r.x, ly, i18n.fmt(&tb, "De {s} a {s}, toca {s}", "From {s} to {s}, plays {s}", .{ pecas.duracaoDec(&b1, ini), pecas.duracaoDec(&b2, fim), pecas.duracaoDec(&b3, efeitos.duracaoMs(fim - ini, snd.aj)) }));
    if (snd.trim_start_ms > 0 or snd.trim_end_ms > 0) {
        const l = i18n.tr("Usar inteiro", "Use it all");
        const lw = pecas.larguraChip(ctx, l);
        const cr: d.Rect = .{ .x = r.right() - lw, .y = ly - 4, .w = lw, .h = 24 };
        qa.mark(cr, "soundboard-edit-full", .{});
        if (pecas.chip(ctx, dl, id_ed + 4, cr, l, false).clicked) {
            snd.trim_start_ms = 0;
            snd.trim_end_ms = 0;
            ouve();
        }
    }
    return ly + 32;
}

// --- O que ele é ------------------------------------------------------------------------------

fn identidade(ctx: *d.Ctx, dl: *c.ImDrawList, i: usize, x: f32, y0: f32, w: f32) f32 {
    const cfg = &ui.cfg;
    const snd = &cfg.sounds[i];
    var y = y0;
    rotulo(ctx, dl, x, y, i18n.tr("Nome", "Name"));
    y += 19;
    const nr: d.Rect = .{ .x = x, .y = y, .w = w, .h = 32 };
    qa.mark(nr, "soundboard-edit-name", .{});
    _ = forum.textInput(ctx, dl, nr, "##mesa-edit-nome", i18n.trZ("Nome do som", "Sound name").ptr, &nome, 0);
    y += 42;

    rotulo(ctx, dl, x, y, i18n.tr("Emoji e cor", "Emoji and color"));
    y += 19;
    const er: d.Rect = .{ .x = x, .y = y, .w = 60, .h = 30 };
    qa.mark(er, "soundboard-edit-emoji", .{});
    _ = forum.textInput(ctx, dl, er, "##mesa-edit-emoji", "🔥", &emoji, 0);
    var ex = er.right() + 6;
    for (emojis_rapidos, 0..) |em, k| {
        const br: d.Rect = .{ .x = ex, .y = y, .w = 30, .h = 30 };
        if (br.right() > x + w) break;
        const hb = d.hit(ctx, id_ed + 0x20 + k, br);
        const on = std.mem.eql(u8, snd.emoji(), em);
        const rad = @min(ctx.th.radius, 7);
        if (on or hb.hovered) d.rect(dl, br, if (on) ctx.col(.accent).alpha(0.2) else ctx.col(.hover), rad);
        const g = pick.drawable(em);
        _ = pick.drawCentered(dl, ctx.ui.get(.regular), g.slice(), 17, .{ .x = br.x + 5, .y = br.y + 5, .w = 20, .h = 20 }, d.Rgba.white);
        if (hb.clicked) por(&emoji, if (on) "" else em);
        ex += 32;
    }
    y += 40;
    for (pecas.cores, 0..) |cor, k| {
        const sr: d.Rect = .{ .x = x + 3 + @as(f32, @floatFromInt(k)) * 29, .y = y, .w = 20, .h = 20 };
        qa.mark(sr, "soundboard-edit-color:{d}", .{k});
        if (@import("mesa_painel.zig").amostra(ctx, dl, id_ed + 0x28 + k, sr, cor, snd.color == cor)) {
            snd.color = cor;
            cfg.dirty = true;
        }
    }
    y += 34;

    // A pasta e o atalho, lado a lado.
    const hw = (w - 10) / 2;
    rotulo(ctx, dl, x, y, i18n.tr("Pasta", "Folder"));
    rotulo(ctx, dl, x + hw + 10, y, i18n.tr("Atalho", "Shortcut"));
    y += 19;
    const pr: d.Rect = .{ .x = x, .y = y, .w = hw, .h = 32 };
    const sr: d.Rect = .{ .x = pr.right() - 30, .y = y, .w = 30, .h = 32 };
    qa.mark(pr, "soundboard-edit-folder", .{});
    _ = forum.textInput(ctx, dl, .{ .x = pr.x, .y = pr.y, .w = pr.w - 30, .h = pr.h }, "##mesa-edit-pasta", i18n.trZ("Sem pasta", "No folder").ptr, &pasta, 0);
    if (c.ImGui_IsItemDeactivatedAfterEdit()) _ = cfg.editar(snd.id, texto(&nome), texto(&emoji), texto(&pasta));
    const key = @intFromPtr(&dd_pasta);
    const sh = d.hit(ctx, id_ed + 5, sr);
    qa.mark(sr, "soundboard-edit-folders", .{});
    d.rect(dl, sr, if (sh.hovered) ctx.col(.hover) else ctx.col(.rail).mix(ctx.col(.surface), 0.35), @max(ctx.th.radius, 2));
    icons.chevron(dl, sr.x + 15, sr.y + 16, ctx.col(.muted).u(), if (dropdown.isOpen(key)) 1 else 0);
    if (sh.clicked) dropdown.toggle(key);
    if (dropdown.begin(ctx, key, pr, @max(hw, 170), @as(f32, @floatFromInt(cfg.n_pastas + 1)) * 30)) |aberto| {
        var dd = aberto;
        defer dd.end();
        for (0..cfg.n_pastas + 1) |k| {
            const p = if (k == 0) "" else cfg.pastas[k - 1].nome();
            const row = dd.row(30, mesa.mesmaCategoria(snd.cat(), p));
            _ = d.textClipped(dd.dl, ctx.ui.get(.medium), 13, row.rect.x + 10, d.centerY(row.rect, 13), ctx.col(if (k == 0) .muted else .text), if (k == 0) i18n.tr("Sem pasta", "No folder") else p, row.rect.w - 20);
            if (row.hit.clicked) {
                por(&pasta, p);
                _ = cfg.editar(snd.id, texto(&nome), texto(&emoji), p);
                dropdown.close();
            }
        }
    }

    var kb: [32]u8 = undefined;
    const esperando = if (ui.capturing) |cap| cap.id == snd.id and cap.onde == .painel else false;
    const kl = if (esperando) i18n.tr("aperte as teclas…", "press keys…") else if (snd.key) |cb| cb.format(&kb) else i18n.tr("sem atalho", "no shortcut");
    const kr: d.Rect = .{ .x = x + hw + 10, .y = y, .w = hw, .h = 32 };
    const kh = d.hit(ctx, id_ed + 6, kr);
    qa.mark(kr, "soundboard-edit-key", .{});
    if (esperando) qa.mark(kr, "soundboard-edit-key-waiting", .{});
    d.rect(dl, kr, ctx.col(.rail).mix(ctx.col(.surface), if (kh.hovered) 0.6 else 0.35), @max(ctx.th.radius, 2));
    if (esperando) d.border(dl, kr, ctx.col(.accent), @max(ctx.th.radius, 2), 1.5);
    _ = d.textClipped(dl, ctx.ui.get(.medium), 13, kr.x + 10, d.centerY(kr, 13), ctx.col(if (esperando) .accent else if (snd.key != null) .text else .faint), kl, kr.w - 18);
    d.tip(ctx, kr, i18n.tr("Clique para escolher; botão direito tira", "Click to choose; right-click removes it"), kh.hovered and !esperando);
    if (kh.clicked) ui.capturing = if (esperando) null else .{ .id = snd.id, .onde = .painel };
    if (kh.right and snd.key != null) {
        snd.key = null;
        cfg.dirty = true;
    }
    y += 44;

    // O que acontece ao apertar.
    rotulo(ctx, dl, x, y, i18n.tr("Ao apertar", "When pressed"));
    y += 19;
    const Modo = struct { q: mesa.Toque, l: []const u8, dica: []const u8 };
    const modos = [_]Modo{
        .{ .q = .mesa, .l = i18n.tr("Como a mesa", "Same as board"), .dica = i18n.tr("Corta, junta ou entra na fila, como estiver embaixo do painel", "Cuts, mixes or queues, as set at the bottom of the panel") },
        .{ .q = .recomecar, .l = i18n.tr("Recomeça", "Restart"), .dica = i18n.tr("Apertar de novo volta do começo", "Pressing again starts it over") },
        .{ .q = .parar, .l = i18n.tr("Liga e desliga", "Toggle"), .dica = i18n.tr("Apertar de novo para o som", "Pressing again stops it") },
        .{ .q = .cima, .l = i18n.tr("Por cima", "Overlap"), .dica = i18n.tr("Toca junto com tudo, até com ele mesmo", "Plays along with everything, even itself") },
        .{ .q = .segurar, .l = i18n.tr("Segurar", "Hold"), .dica = i18n.tr("Toca só enquanto o botão ou a tecla estiver apertada", "Plays only while the button or key is held") },
    };
    var larg: [modos.len]f32 = undefined;
    for (modos, 0..) |m, k| larg[k] = pecas.larguraChip(ctx, m.l);
    var cr: [modos.len]d.Rect = undefined;
    y = emLinhas(&larg, x, y, w, &cr);
    for (modos, cr, 0..) |m, q, k| {
        qa.mark(q, "soundboard-edit-press:{d}", .{k});
        const hb = pecas.chip(ctx, dl, id_ed + 0x38 + k, q, m.l, snd.toque == m.q);
        d.tip(ctx, q, m.dica, hb.hovered);
        if (hb.clicked) {
            snd.toque = m.q;
            cfg.dirty = true;
        }
    }
    y += 6;
    const ll = i18n.tr("Repetir (Loop)", "Loop");
    const lr: d.Rect = .{ .x = x, .y = y, .w = pecas.larguraChip(ctx, ll), .h = pecas.chip_h };
    qa.mark(lr, "soundboard-edit-loop", .{});
    const lh = pecas.chip(ctx, dl, id_ed + 7, lr, ll, snd.loop);
    d.tip(ctx, lr, i18n.tr("Toca de novo até você parar: o atalho dele, o quadrado do cartão ou Parar tudo.", "Plays again until you stop it: its shortcut, the tile's square or Stop all."), lh.hovered);
    if (lh.clicked) {
        snd.loop = !snd.loop;
        cfg.dirty = true;
    }
    return y + pecas.chip_h + 12;
}

/// As etiquetas em linhas que quebram. Devolve o y depois da última.
fn emLinhas(larg: []f32, x: f32, y: f32, w: f32, out: []d.Rect) f32 {
    var xs: [12]f32 = undefined;
    var linhas: [12]u8 = undefined;
    for (larg) |*l| l.* = @min(l.*, w);
    const n = estado.quebrar(larg, w, 6, xs[0..larg.len], linhas[0..larg.len]);
    for (out, 0..) |*r, k| r.* = .{ .x = x + xs[k], .y = y + @as(f32, @floatFromInt(linhas[k])) * 32, .w = larg[k], .h = pecas.chip_h };
    return y + @as(f32, @floatFromInt(n)) * 32;
}

// --- Como ele soa -----------------------------------------------------------------------------

/// O nome, o valor e a barra. O botão direito volta ao valor de sempre.
fn linha(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, x: f32, y: f32, w: f32, nome_l: []const u8, valor: []const u8, k: f32, padrao: f32, meio: ?f32, marca: []const u8) ?f32 {
    rotulo(ctx, dl, x, y, nome_l);
    const f = ctx.ui.get(.semibold);
    d.text(dl, f, 12, x + w - d.width(f, 12, valor), y, ctx.col(if (@abs(k - padrao) < 0.002) .muted else .text), valor);
    const tr: d.Rect = .{ .x = x + 6, .y = y + 24, .w = w - 12, .h = 5 };
    const novo = pecas.barra(ctx, dl, id, tr, k, .{ .marca = marca, .meio = meio, .passo = 0 });
    if (ctx.hovering(.{ .x = tr.x - 8, .y = tr.y - 10, .w = tr.w + 16, .h = 25 }) and c.ImGui_IsMouseClicked(1) and k != padrao) return padrao;
    return novo;
}

fn som(ctx: *d.Ctx, dl: *c.ImDrawList, snd: *mesa.Sound, x: f32, y0: f32, w: f32) f32 {
    const aj = &snd.aj;
    const antes = aj.*;
    const vol_antes = snd.volume;
    var y = y0;
    var b: [24]u8 = undefined;
    if (linha(ctx, dl, id_ed + 0x40, x, y, w, i18n.tr("Volume", "Volume"), std.fmt.bufPrint(&b, "{d}%", .{snd.volume}) catch "", @as(f32, @floatFromInt(snd.volume)) / 200, 0.5, 0.5, "soundboard-edit-volume")) |k| snd.volume = @intFromFloat(@round(k * 200));
    y += passo_y - 4;
    const il = i18n.tr("Igualar volume", "Even out volume");
    const ir: d.Rect = .{ .x = x, .y = y, .w = pecas.larguraChip(ctx, il), .h = pecas.chip_h };
    qa.mark(ir, "soundboard-edit-even", .{});
    const ih = pecas.chip(ctx, dl, id_ed + 0x41, ir, il, aj.igualar);
    d.tip(ctx, ir, i18n.tr("Leva este som ao mesmo volume dos outros igualados", "Brings this sound to the same loudness as the other evened-out ones"), ih.hovered);
    if (ih.clicked) aj.igualar = !aj.igualar;
    y += 40;

    // A velocidade vai de 0,5x a 2x com o 1x no meio da barra: por isso o logaritmo.
    const vk = (@log2(@as(f32, @floatFromInt(aj.vel)) / 100) + 1) / 2;
    if (linha(ctx, dl, id_ed + 0x42, x, y, w, i18n.tr("Velocidade (o tom fica)", "Speed (keeps the pitch)"), estado.rotuloVelocidade(&b, aj.vel), vk, 0.5, 0.5, "soundboard-edit-speed")) |k| {
        aj.vel = std.math.clamp(@as(u16, @intFromFloat(@round(std.math.exp2(k * 2 - 1) * 20))) * 5, efeitos.vel_min, efeitos.vel_max);
    }
    y += passo_y;
    const tm: f32 = @floatFromInt(efeitos.tom_max);
    const tl = if (aj.tom == 0) i18n.tr("normal", "normal") else std.fmt.bufPrint(&b, "{s}{d}", .{ if (aj.tom > 0) "+" else "−", @abs(aj.tom) }) catch "";
    if (linha(ctx, dl, id_ed + 0x43, x, y, w, i18n.tr("Tom (grave ou agudo)", "Pitch (low or high)"), tl, (@as(f32, @floatFromInt(aj.tom)) + tm) / (2 * tm), 0.5, 0.5, "soundboard-edit-tone")) |k| aj.tom = @intFromFloat(@round(k * 2 * tm - tm));
    y += passo_y;

    rotulo(ctx, dl, x, y, i18n.tr("Efeito", "Effect"));
    y += 19;
    const todos = std.enums.values(efeitos.Efeito);
    var larg: [todos.len]f32 = undefined;
    for (todos, 0..) |e, k| larg[k] = pecas.larguraChip(ctx, nomeEfeito(e));
    var cr: [todos.len]d.Rect = undefined;
    y = emLinhas(&larg, x, y, w, &cr);
    for (todos, cr, 0..) |e, q, k| {
        qa.mark(q, "soundboard-edit-effect:{d}", .{k});
        if (pecas.chip(ctx, dl, id_ed + 0x50 + k, q, nomeEfeito(e), aj.efeito == e).clicked) aj.efeito = e;
    }
    y += 8;

    const hw = (w - 16) / 2;
    const ff: f32 = @floatFromInt(efeitos.fade_max);
    if (linha(ctx, dl, id_ed + 0x44, x, y, hw, i18n.tr("Começo suave", "Fade in"), pecas.duracaoDec(&b, aj.fade_in_ms), @as(f32, @floatFromInt(aj.fade_in_ms)) / ff, 0, null, "soundboard-edit-fade-in")) |k| aj.fade_in_ms = @as(u16, @intFromFloat(@round(k * ff / 100))) * 100;
    if (linha(ctx, dl, id_ed + 0x45, x + hw + 16, y, hw, i18n.tr("Fim suave", "Fade out"), pecas.duracaoDec(&b, aj.fade_out_ms), @as(f32, @floatFromInt(aj.fade_out_ms)) / ff, 0, null, "soundboard-edit-fade-out")) |k| aj.fade_out_ms = @as(u16, @intFromFloat(@round(k * ff / 100))) * 100;
    y += passo_y;

    if (!std.meta.eql(antes, aj.*) or vol_antes != snd.volume) ouve();
    return y;
}

pub fn nomeEfeito(e: efeitos.Efeito) []const u8 {
    return switch (e) {
        .nenhum => i18n.tr("Nenhum", "None"),
        .eco => i18n.tr("Eco", "Echo"),
        .caverna => i18n.tr("Caverna", "Cave"),
        .grave => i18n.tr("Grave", "Bass"),
        .radio => i18n.tr("Rádio", "Radio"),
        .robo => i18n.tr("Robô", "Robot"),
        .reverso => i18n.tr("Ao contrário", "Reverse"),
    };
}

/// Voltar ao som do arquivo e apagar (com um segundo clique). true: apagou.
fn apagar(ctx: *d.Ctx, dl: *c.ImDrawList, i: usize, x: f32, y: f32, w: f32) bool {
    const snd = &ui.cfg.sounds[i];
    const pede = apagar_ms != 0 and ctx.now_ms - apagar_ms < 4000;
    if (pede) anim.at(apagar_ms + 4000);
    const l = if (pede) i18n.tr("Apagar mesmo?", "Really delete?") else i18n.tr("Apagar som", "Delete sound");
    const lw = moldura.larguraBotao(ctx, l);
    const r: d.Rect = .{ .x = x + w - lw, .y = y, .w = lw, .h = 32 };
    qa.mark(r, "soundboard-edit-delete", .{});
    const mexido = !snd.aj.neutro() or snd.volume != 100 or snd.trim_start_ms != 0 or snd.trim_end_ms != 0;
    const vl = i18n.tr("Som original", "Original sound");
    const vr: d.Rect = .{ .x = x, .y = y, .w = moldura.larguraBotao(ctx, vl), .h = 32 };
    qa.mark(vr, "soundboard-edit-reset", .{});
    if (moldura.botao(ctx, dl, id_ed + 8, vr, vl, .secundario, mexido)) {
        snd.aj = .{};
        snd.volume = 100;
        snd.trim_start_ms = 0;
        snd.trim_end_ms = 0;
        ouve();
    }
    d.tip(ctx, vr, i18n.tr("Tira o recorte, o volume e os efeitos", "Removes the trim, volume and effects"), ctx.hovering(vr));
    if (moldura.botao(ctx, dl, id_ed + 9, r, l, if (pede) .perigo else .secundario, true)) {
        if (pede) {
            ui.painel.editando = null;
            ui.capturing = null;
            ui.remove(i);
            return true;
        }
        apagar_ms = ctx.now_ms;
    }
    return false;
}
