//! O estúdio: o modo avançado da mesa de som. Os sons da mesa (e as vozes gravadas) em oito
//! faixas numa linha do tempo: arrastar, puxar as pontas, dividir, duplicar, desfazer; cada faixa
//! com volume, lado, mudo, solo e um efeito. O resultado vira um som novo da mesa; os originais
//! não mudam. Abre pelo botão no alto do painel (ui/mesa_painel.zig) e ocupa ele inteiro.
//!
//! As contas são de core/estudio.zig, e o áudio é de net/estudio_audio.zig. O projeto fica em
//! `mesa/estudio.txt`. Ids de `d.hit`: 0x2D300 a 0x2D5FF.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const dropdown = @import("dropdown.zig");
const moldura = @import("moldura.zig");
const pecas = @import("mesa_pecas.zig");
const inbox = @import("inbox.zig");
const editor = @import("mesa_editor.zig");
const ui = @import("mesa_som.zig");
const core = @import("../core/estudio.zig");
const mesa = @import("../core/mesa_som.zig");
const efeitos = @import("../core/mesa_efeitos.zig");
const audio = @import("../net/estudio_audio.zig");
const mesa_audio = @import("../net/mesa_audio.zig");
const voz_audio = @import("../net/voz_audio.zig");

const id_base: usize = 0x2D300;
const id_faixa = id_base + 0x40;
const id_lib = id_base + 0x100;
const id_clipe = id_base + 0x200;

const barra_h: f32 = 48;
const regua_h: f32 = 24;
const lib_w: f32 = 180;
const cab_w: f32 = 168;

pub var aberto = false;
pub var proj: core.Projeto = .{};
var hist: core.Historia = .{};
var lido = false;
var sujo_ms: i64 = 0;
var sel: ?usize = null;
var faixa_sel: usize = 0;
var cursor: u32 = 0;
/// Quantos ms cabem num ponto, e onde a tela começa.
var ms_px: f32 = 20;
var de_ms: f32 = 0;
var rolagem_faixas: f32 = 0;
/// Pediram para caber tudo (a largura só se sabe ao desenhar). Ao abrir, também.
var ajustar = false;
var rolagem_lib: f32 = 0;
var lib_estreita = false;
var dd_efeito: [core.max_faixas]u8 = @splat(0);

const Arraste = union(enum) {
    nada,
    cursor,
    mover: struct { dx: i64 },
    inicio,
    fim,
    /// Um som vindo da lista, ainda fora das faixas.
    som: u8,
};
var arraste: Arraste = .nada;
/// O arraste já mudou algo (e já guardou o de antes para desfazer).
var mudou_no_arraste = false;

/// Tocando: de onde a prévia começou, e quanto ela dura.
var tocando = false;
var toca_de: u32 = 0;
var toca_ms: u32 = 0;
/// Um pedido esperando o trabalho de agora acabar.
var quer_tocar: ?u32 = null;
var quer_gravar = false;
var gravando = false;
/// Mudou algo tocando: refaz o som quando o mouse soltar.
var remixar = false;

var ondas: [mesa.max_sounds]audio.Onda = @splat(.{});

pub fn abrir() void {
    aberto = true;
    ler();
    ajustar = proj.n > 0;
}

pub fn fechar() void {
    parar();
    arraste = .nada;
    if (sujo_ms != 0) guardar();
    aberto = false;
}

fn ler() void {
    if (lido) return;
    lido = true;
    var pb: [600]u8 = undefined;
    const path = mesa_audio.soundPath(&pb, "estudio.txt") orelse return;
    var n: usize = 0;
    const b: [*]const u8 = @ptrCast(c.SDL_LoadFile(path.ptr, &n) orelse return);
    defer c.SDL_free(@constCast(b));
    if (n > 64 * 1024) return;
    proj = core.Projeto.read(b[0..n]);
    var i = proj.n;
    while (i > 0) {
        i -= 1;
        if (ui.cfg.indexOf(proj.clipes[i].som) == null) proj.tirar(i);
    }
}

fn guardar() void {
    sujo_ms = 0;
    var pb: [600]u8 = undefined;
    const path = mesa_audio.soundPath(&pb, "estudio.txt") orelse return;
    const gpa = std.heap.c_allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    proj.write(&out, gpa) catch return;
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |s| _ = @import("../platform/fsutil.zig").ensureDir(path[0..s]);
    _ = c.SDL_SaveFile(path.ptr, out.items.ptr, out.items.len);
}

/// Um som saiu da mesa: o lugar dele pode virar de outro.
pub fn tirarSom(id: u8) void {
    ler();
    const n = proj.n;
    proj.tirarSom(id);
    if (proj.n == n) return;
    // O que o desfazer guarda apontaria para um som que não existe.
    hist = .{};
    sel = null;
    sujo_ms = 1;
    if (!aberto) guardar();
}

/// Antes de mudar o projeto.
fn mexer(ctx: *d.Ctx) void {
    hist.marcar(&proj);
    mexeu(ctx);
}
fn mexeu(ctx: *d.Ctx) void {
    sujo_ms = ctx.now_ms;
    if (tocando) remixar = true;
}

fn somDe(id: u8) ?*const mesa.Sound {
    return &ui.cfg.sounds[ui.cfg.indexOf(id) orelse return null];
}

/// Quanto o som dura como a mesa toca.
fn durDe(s: *const mesa.Sound) u32 {
    if (s.id < ondas.len and ondas[s.id].ms > 0 and ondas[s.id].chave == audio.Fonte.de(s).chave()) return ondas[s.id].ms;
    return s.tocaMs();
}

// --- Tocar e gravar ---------------------------------------------------------------------------

fn pedir(ctx: *d.Ctx, de: u32, arquivo: ?[]const u8) void {
    _ = ctx;
    var fontes: [mesa.max_sounds]audio.Fonte = undefined;
    var n: usize = 0;
    var ja: mesa.Mask = .zero;
    for (proj.lista()) |*k| {
        if (ja.has(k.som)) continue;
        ja.set(k.som);
        fontes[n] = .de(somDe(k.som) orelse continue);
        n += 1;
    }
    audio.pedirMix(&proj, fontes[0..n], de, arquivo);
}

fn parar() void {
    quer_tocar = null;
    remixar = false;
    if (tocando) mesa_audio.pararPrevia();
    tocando = false;
}

fn onde() u32 {
    if (!tocando) return cursor;
    const k = mesa_audio.progressoDe(mesa_audio.previa_slot) orelse 0;
    return toca_de + @as(u32, @trunc(k * @as(f32, @floatFromInt(toca_ms))));
}

fn alternar(ctx: *d.Ctx) void {
    if (tocando or quer_tocar != null) {
        cursor = @min(onde(), core.max_ms);
        return parar();
    }
    if (proj.n == 0) return ctx.st.showToast(ctx.now_ms, true, "ponha um som numa faixa primeiro", "put a sound on a track first", .{});
    // No fim, volta ao começo.
    if (cursor + 20 >= proj.dur()) cursor = 0;
    quer_tocar = cursor;
}

fn cuidar(ctx: *d.Ctx) void {
    if (audio.colher()) |r| switch (r) {
        .onda => |o| ondas[o.id] = o,
        .tocar => |t| {
            // Pediram outro (ou pararam) enquanto este era feito.
            if (quer_tocar != null or !pedido_vivo) std.heap.c_allocator.free(t.pcm) else {
                toca_ms = @intCast(t.pcm.len / (mesa.rate / 1000 * mesa.channels));
                toca_de = t.de_ms;
                mesa_audio.previaPcm(t.pcm);
                voz_audio.wakeBoard();
                tocando = true;
            }
            pedido_vivo = false;
        },
        .gravado => |g| {
            gravando = false;
            var nb: [mesa.name_max]u8 = undefined;
            const nome = i18n.fmt(&nb, "Mistura {d}", "Mix {d}", .{misturas() + 1});
            if (ui.porPronto(ctx, nome, g.arquivo, g.ms, i18n.tr("Estúdio", "Studio")) != null)
                ctx.st.showToast(ctx.now_ms, false, "salvo na mesa de som: {s}", "saved to the soundboard: {s}", .{nome});
        },
        .falhou => |t| {
            pedido_vivo = false;
            if (t == .gravar) {
                gravando = false;
                ctx.st.showToast(ctx.now_ms, true, "não consegui salvar a mistura", "couldn't save the mix", .{});
            }
        },
    };
    if (tocando and mesa_audio.previa_estado.load(.acquire) == 0) {
        tocando = false;
        remixar = false;
        if (mesa_audio.previa_falhou.load(.acquire) != 0) ctx.st.showToast(ctx.now_ms, true, "nenhuma saída de som para tocar", "no sound output to play on", .{});
    }
    if (remixar and !c.ImGui_IsMouseDown(0)) {
        remixar = false;
        const p = onde();
        mesa_audio.pararPrevia();
        tocando = false;
        if (p < proj.dur()) quer_tocar = p;
    }
    if (audio.livre()) {
        if (quer_tocar) |p| {
            quer_tocar = null;
            pedido_vivo = true;
            pedir(ctx, p, null);
        } else if (quer_gravar) {
            quer_gravar = false;
            gravando = true;
            var fb: [mesa.file_max]u8 = undefined;
            pedir(ctx, 0, ui.arquivoLivre(&fb, "estudio.ogg"));
        } else for (ui.cfg.constSlice()) |*s| {
            // As ondas dos sons usados, uma por vez.
            if (!usa(s.id)) continue;
            const f: audio.Fonte = .de(s);
            if (ondas[s.id].chave == f.chave()) continue;
            audio.pedirOnda(f);
            break;
        }
    }
    if (!audio.livre()) anim.every(40);
    if (tocando) anim.every(if (anim.on(.voz)) 16 else 100);
    if (sujo_ms != 0 and arraste == .nada and ctx.now_ms - sujo_ms > 1000) guardar() else if (sujo_ms != 0) anim.every(500);
}
/// O som pedido ainda interessa.
var pedido_vivo = false;

fn usa(id: u8) bool {
    if (arraste == .som and arraste.som == id) return true;
    for (proj.lista()) |*k| if (k.som == id) return true;
    return false;
}

fn misturas() usize {
    var n: usize = 0;
    for (ui.cfg.constSlice()) |*s| if (std.mem.startsWith(u8, s.file(), "estudio")) {
        n += 1;
    };
    return n;
}

// --- As edições ---------------------------------------------------------------------------------

fn por(ctx: *d.Ctx, id: u8, faixa: usize, pos: u32) void {
    const s = somDe(id) orelse return;
    const antes = proj;
    if (proj.por(id, durDe(s), @intCast(faixa), pos)) |i| {
        hist.marcar(&antes);
        mexeu(ctx);
        sel = i;
        faixa_sel = faixa;
    } else ctx.st.showToast(ctx.now_ms, true, "não cabe mais: até {d} pedaços e 60 s", "no room left: up to {d} clips and 60 s", .{core.max_clipes});
}

/// Um clique num som da lista: entra na faixa escolhida, depois do que já está nela.
fn porNoFim(ctx: *d.Ctx, id: u8) void {
    var p: u32 = 0;
    for (proj.lista()) |*k| {
        if (k.faixa == faixa_sel) p = @max(p, k.fim());
    }
    por(ctx, id, faixa_sel, p);
}

fn dividir(ctx: *d.Ctx) void {
    const em = onde();
    const antes = proj;
    var n: usize = 0;
    if (sel) |i| {
        if (proj.dividir(i, em) != null) n += 1;
    } else for (0..proj.n) |i| {
        if (proj.dividir(i, em) != null) n += 1;
    }
    if (n == 0) return ctx.st.showToast(ctx.now_ms, true, "ponha o cursor em cima do pedaço para dividir", "move the cursor over the clip to split it", .{});
    hist.marcar(&antes);
    mexeu(ctx);
}

fn duplicar(ctx: *d.Ctx) void {
    const antes = proj;
    sel = proj.duplicar(sel orelse return) orelse return;
    hist.marcar(&antes);
    mexeu(ctx);
}

fn apagar(ctx: *d.Ctx) void {
    const i = sel orelse return;
    mexer(ctx);
    proj.tirar(i);
    sel = null;
}

fn voltar(ctx: *d.Ctx, frente: bool) void {
    if (if (frente) hist.refazer(&proj) else hist.desfazer(&proj)) {
        sel = null;
        mexeu(ctx);
    }
}

/// O Esc larga o arraste, depois a escolha, e só então volta à mesa.
fn esc() void {
    if (arraste != .nada) arraste = .nada else if (sel != null) sel = null else fechar();
}

fn teclas(ctx: *d.Ctx) void {
    if (c.ImGui_IsKeyPressedEx(c.ImGuiKey_Escape, false) and !dropdown.ownsEsc()) return esc();
    if (c.ImGui_IsAnyItemActive() and ctx.io.*.WantTextInput) return;
    const ctrl = ctx.io.*.KeyCtrl;
    if (c.ImGui_IsKeyPressedEx(c.ImGuiKey_Space, false)) alternar(ctx);
    if (c.ImGui_IsKeyPressedEx(c.ImGuiKey_Delete, false) or c.ImGui_IsKeyPressedEx(c.ImGuiKey_Backspace, false)) apagar(ctx);
    if (ctrl and c.ImGui_IsKeyPressed(c.ImGuiKey_Z)) voltar(ctx, ctx.io.*.KeyShift);
    if (ctrl and c.ImGui_IsKeyPressed(c.ImGuiKey_Y)) voltar(ctx, true);
    if (ctrl and c.ImGui_IsKeyPressedEx(c.ImGuiKey_D, false)) duplicar(ctx);
    if (!ctrl and c.ImGui_IsKeyPressedEx(c.ImGuiKey_S, false)) dividir(ctx);
    if (!ctrl and c.ImGui_IsKeyPressedEx(c.ImGuiKey_F, false)) ajustar = true;
    if (c.ImGui_IsKeyPressedEx(c.ImGuiKey_Home, false)) irPara(0);
}

fn irPara(ms: u32) void {
    const vai = tocando;
    if (vai) parar();
    cursor = @min(ms, core.max_ms);
    if (vai) quer_tocar = cursor;
}

// --- A tela ---------------------------------------------------------------------------------------

/// A cor de cada som, sempre a mesma: a que a pessoa deu, ou uma pelo lugar dele.
fn corDe(s: *const mesa.Sound) d.Rgba {
    return d.Rgba.hex(if (s.color != 0) s.color else pecas.cores[1 + s.id % (pecas.cores.len - 1)]);
}

pub fn draw(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) void {
    cuidar(ctx);
    teclas(ctx);
    if (!aberto) return;
    barraDeCima(ctx, dl, .{ .x = r.x, .y = r.y, .w = r.w, .h = barra_h });
    var corpo: d.Rect = .{ .x = r.x, .y = r.y + barra_h, .w = r.w, .h = r.h - barra_h };
    const largo = r.w >= 760;
    if (largo) {
        lista(ctx, dl, .{ .x = corpo.x, .y = corpo.y, .w = lib_w, .h = corpo.h });
        corpo.x += lib_w;
        corpo.w -= lib_w;
    } else if (lib_estreita) return lista(ctx, dl, corpo);
    linhaDoTempo(ctx, dl, corpo);
}

fn barraDeCima(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) void {
    d.rect(dl, .{ .x = r.x, .y = r.bottom() - 1, .w = r.w, .h = 1 }, ctx.col(.border), 0);
    const y = r.y + 8;
    var x = r.x + 12;
    if (pecas.botaoIcone(ctx, dl, id_base, .{ .x = x, .y = y, .w = 32, .h = 32 }, .voltar, false, i18n.tr("Voltar à mesa", "Back to the soundboard"), "studio-back")) return fechar();
    x += 40;
    // Tocar: o botão que mais se usa, cheio.
    const vivo = tocando or quer_tocar != null or pedido_vivo;
    const pr: d.Rect = .{ .x = x, .y = y, .w = 44, .h = 32 };
    const ph = d.hit(ctx, id_base + 1, pr);
    qa.mark(pr, "studio-play", .{});
    d.rect(dl, pr, ctx.col(.accent).mix(ctx.col(.text), if (ph.hovered) 0.15 else 0), if (ctx.th.radius < 1) 0 else 16);
    pecas.icone(dl, if (vivo) .parar else .tocar, pr.x + 22, pr.y + 16, ctx.col(.accent_text));
    d.tip(ctx, pr, if (vivo) i18n.tr("Parar (espaço)", "Stop (space)") else i18n.tr("Tocar só para você (espaço)", "Play just for you (space)"), ph.hovered);
    if (ph.clicked) alternar(ctx);
    x += 54;
    var tb: [40]u8 = undefined;
    var a: [16]u8 = undefined;
    var b: [16]u8 = undefined;
    const t = std.fmt.bufPrint(&tb, "{s} / {s}", .{ relogio(&a, onde()), relogio(&b, proj.dur()) }) catch "";
    const mono = ctx.mono.get(.semibold);
    d.text(dl, mono, 13, x, d.centerY(r, 13), ctx.col(.text), t);
    x += d.width(mono, 13, "00:00.0 / 00:00.0") + 14;

    // Salvar, na ponta.
    const sl = if (gravando or quer_gravar) i18n.tr("Salvando…", "Saving…") else i18n.tr("Salvar na mesa", "Save to soundboard");
    const sw = moldura.larguraBotao(ctx, sl);
    const sr: d.Rect = .{ .x = r.right() - sw - 14, .y = y, .w = sw, .h = 32 };
    qa.mark(sr, "studio-save", .{});
    if (moldura.botao(ctx, dl, id_base + 2, sr, sl, .primario, proj.n > 0 and !gravando and !quer_gravar)) {
        if (ui.cheia()) ctx.st.showToast(ctx.now_ms, true, "a mesa já tem {d} sons", "the soundboard already has {d} sounds", .{mesa.max_sounds}) else quer_gravar = true;
    }

    const Acao = struct { pt: []const u8, en: []const u8, dica_pt: []const u8, dica_en: []const u8, marca: []const u8 };
    const acoes = [_]Acao{
        .{ .pt = "Dividir", .en = "Split", .dica_pt = "Cortar no cursor (S)", .dica_en = "Cut at the cursor (S)", .marca = "studio-split" },
        .{ .pt = "Duplicar", .en = "Duplicate", .dica_pt = "Repetir logo depois (Ctrl+D)", .dica_en = "Repeat right after (Ctrl+D)", .marca = "studio-dup" },
        .{ .pt = "Apagar", .en = "Delete", .dica_pt = "Tirar o pedaço escolhido (Del)", .dica_en = "Remove the selected clip (Del)", .marca = "studio-del" },
        .{ .pt = "Desfazer", .en = "Undo", .dica_pt = "Ctrl+Z", .dica_en = "Ctrl+Z", .marca = "studio-undo" },
        .{ .pt = "Refazer", .en = "Redo", .dica_pt = "Ctrl+Shift+Z", .dica_en = "Ctrl+Shift+Z", .marca = "studio-redo" },
        .{ .pt = "−", .en = "−", .dica_pt = "Afastar (Ctrl+roda)", .dica_en = "Zoom out (Ctrl+wheel)", .marca = "studio-zoom-out" },
        .{ .pt = "+", .en = "+", .dica_pt = "Aproximar (Ctrl+roda)", .dica_en = "Zoom in (Ctrl+wheel)", .marca = "studio-zoom-in" },
        .{ .pt = "Ajustar", .en = "Fit", .dica_pt = "Caber tudo na tela (F)", .dica_en = "Fit everything on screen (F)", .marca = "studio-fit" },
    };
    if (r.w < 760) {
        const l = if (lib_estreita) i18n.tr("Faixas", "Tracks") else i18n.tr("Sons", "Sounds");
        const w = pecas.larguraChip(ctx, l);
        const cr: d.Rect = .{ .x = x, .y = y + 3, .w = w, .h = 26 };
        qa.mark(cr, "studio-sounds", .{});
        if (pecas.chip(ctx, dl, id_base + 3, cr, l, lib_estreita).clicked) lib_estreita = !lib_estreita;
        x += w + 6;
    }
    for (acoes, 0..) |ac, i| {
        const l = i18n.tr(ac.pt, ac.en);
        const w = pecas.larguraChip(ctx, l);
        // Sem lugar (janela estreita): os atalhos continuam valendo.
        if (x + w > sr.x - 10) break;
        const cr: d.Rect = .{ .x = x, .y = y + 3, .w = w, .h = 26 };
        qa.mark(cr, "{s}", .{ac.marca});
        const hb = pecas.chip(ctx, dl, id_base + 8 + i, cr, l, false);
        d.tip(ctx, cr, i18n.tr(ac.dica_pt, ac.dica_en), hb.hovered);
        x += w + if (i == 2 or i == 4) @as(f32, 14) else 5;
        if (hb.clicked) switch (i) {
            0 => dividir(ctx),
            1 => duplicar(ctx),
            2 => apagar(ctx),
            3 => voltar(ctx, false),
            4 => voltar(ctx, true),
            5 => zoom(1.4, null),
            6 => zoom(1.0 / 1.4, null),
            else => ajustar = true,
        };
    }
}

fn relogio(b: []u8, ms: u32) []const u8 {
    return std.fmt.bufPrint(b, "{d}:{d:0>2}.{d}", .{ ms / 60_000, ms / 1000 % 60, ms / 100 % 10 }) catch "";
}

/// Aproxima ou afasta em volta de um ponto da tela (sem ponto: em volta do cursor).
fn zoom(k: f32, x_rel: ?f32) void {
    const px = x_rel orelse (@as(f32, @floatFromInt(cursor)) - de_ms) / ms_px;
    const t = de_ms + px * ms_px;
    ms_px = std.math.clamp(ms_px * k, 1, 200);
    de_ms = @max(t - px * ms_px, 0);
}

/// Os sons da mesa: clicar põe na faixa escolhida, arrastar põe onde soltar.
fn lista(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) void {
    d.rect(dl, r, ctx.col(.text).alpha(0.02), 0);
    d.rect(dl, .{ .x = r.right() - 1, .y = r.y, .w = 1, .h = r.h }, ctx.col(.border), 0);
    d.text(dl, ctx.ui.get(.bold), 11, r.x + 14, r.y + 10, ctx.col(.faint), i18n.tr("SONS E VOZES", "SOUNDS AND VOICES"));
    const area: d.Rect = .{ .x = r.x, .y = r.y + 30, .w = r.w, .h = r.h - 34 };
    const cfg = &ui.cfg;
    if (cfg.n == 0) {
        _ = inbox.wrapText(dl, ctx.ui.get(.regular), 12, area.x + 14, area.y, area.w - 28, i18n.tr("Ponha sons na mesa ou grave uma voz para usar aqui.", "Add sounds to the soundboard or record a voice to use here."), 4, ctx.col(.muted));
        return;
    }
    const h: f32 = 34;
    if (ctx.hovering(area) and ctx.io.*.MouseWheel != 0 and !dropdown.anyOpen()) rolagem_lib -= ctx.io.*.MouseWheel * 40;
    rolagem_lib = std.math.clamp(rolagem_lib, 0, @max(@as(f32, @floatFromInt(cfg.n)) * h - area.h, 0));
    c.ImDrawList_PushClipRect(dl, d.v(area.x, area.y), d.v(area.right(), area.bottom()), true);
    defer c.ImDrawList_PopClipRect(dl);
    for (cfg.constSlice(), 0..) |*s, i| {
        const ir: d.Rect = .{ .x = r.x + 8, .y = area.y - rolagem_lib + @as(f32, @floatFromInt(i)) * h, .w = r.w - 17, .h = h - 3 };
        if (ir.y + h / 2 < area.y or ir.y + h / 2 > area.bottom()) continue;
        const hb = d.hit(ctx, id_lib + i, ir);
        qa.mark(ir, "studio-sound:{d}", .{i});
        if (hb.hovered) d.rect(dl, ir, ctx.col(.hover), @min(ctx.th.radius, 7));
        d.rect(dl, .{ .x = ir.x + 5, .y = ir.y + 7, .w = 3, .h = ir.h - 14 }, corDe(s), 1.5);
        var db: [16]u8 = undefined;
        const dt = pecas.duracao(&db, s.tocaMs());
        const dw = d.width(ctx.ui.get(.regular), 11, dt);
        d.text(dl, ctx.ui.get(.regular), 11, ir.right() - dw - 6, d.centerY(ir, 11), ctx.col(.faint), dt);
        _ = d.textClipped(dl, ctx.ui.get(.medium), 12.5, ir.x + 15, d.centerY(ir, 12.5), ctx.col(.text), s.name(), ir.w - dw - 28);
        // Saiu do lugar com o botão apertado: é um arraste.
        if (hb.held and arraste == .nada and (@abs(ctx.io.*.MouseDelta.x) + @abs(ctx.io.*.MouseDelta.y) > 0) and !ir.contains(ctx.mouse.x, ctx.mouse.y)) arraste = .{ .som = s.id };
        if (hb.clicked and arraste == .nada) {
            porNoFim(ctx, s.id);
            lib_estreita = false;
        }
        if (hb.hovered) d.tip(ctx, ir, i18n.tr("Clique ou arraste para uma faixa", "Click or drag onto a track"), true);
    }
}

fn linhaDoTempo(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) void {
    const faixa_h = std.math.clamp((r.h - regua_h) / core.max_faixas, 46, 72);
    const area: d.Rect = .{ .x = r.x + cab_w, .y = r.y + regua_h, .w = r.w - cab_w, .h = r.h - regua_h };
    const total_h = faixa_h * core.max_faixas;
    // A roda: com Ctrl aproxima, com Shift (ou sem o que rolar para baixo) anda no tempo.
    const dentro = ctx.hovering(r) and !dropdown.anyOpen();
    const roda = ctx.io.*.MouseWheel;
    if (dentro and roda != 0 and ctx.mouse.x >= area.x) {
        if (ctx.io.*.KeyCtrl) zoom(if (roda > 0) 1.0 / 1.2 else 1.2, ctx.mouse.x - area.x) else if (ctx.io.*.KeyShift or total_h <= area.h) de_ms -= roda * 60 * ms_px else rolagem_faixas -= roda * 40;
    }
    if (dentro and ctx.io.*.MouseWheelH != 0) de_ms -= ctx.io.*.MouseWheelH * 60 * ms_px;
    if (ajustar) {
        ajustar = false;
        de_ms = 0;
        ms_px = std.math.clamp(@as(f32, @floatFromInt(@max(proj.dur(), 2000))) * 1.05 / @max(area.w, 1), 1, 200);
    }
    const visivel = area.w * ms_px;
    // Tocando, a tela acompanha o cursor.
    const agora: f32 = @floatFromInt(onde());
    if (tocando and arraste == .nada and (agora > de_ms + visivel * 0.95 or agora < de_ms)) de_ms = agora - visivel * 0.1;
    de_ms = std.math.clamp(de_ms, 0, @max(core.max_ms - visivel * 0.8, 0));
    rolagem_faixas = std.math.clamp(rolagem_faixas, 0, @max(total_h - area.h, 0));
    const mouse_ms: i64 = @trunc(de_ms + (ctx.mouse.x - area.x) * ms_px);
    const mouse_faixa: usize = @trunc(std.math.clamp((ctx.mouse.y - area.y + rolagem_faixas) / faixa_h, 0, core.max_faixas - 1));
    const sobre = ctx.hovering(area) and !dropdown.anyOpen();
    const raio: i64 = if (ctx.io.*.KeyAlt) -1 else @trunc(8 * ms_px);

    // As faixas.
    c.ImDrawList_PushClipRect(dl, d.v(r.x, area.y), d.v(r.right(), area.bottom()), true);
    for (0..core.max_faixas) |f| {
        const fr: d.Rect = .{ .x = r.x, .y = area.y - rolagem_faixas + @as(f32, @floatFromInt(f)) * faixa_h, .w = r.w, .h = faixa_h };
        if (fr.bottom() < area.y or fr.y > area.bottom()) continue;
        if (f % 2 == 1) d.rect(dl, fr, ctx.col(.text).alpha(0.018), 0);
        if (f == faixa_sel) d.rect(dl, .{ .x = fr.x, .y = fr.y, .w = 3, .h = fr.h - 1 }, ctx.col(.accent), 0);
        d.rect(dl, .{ .x = fr.x, .y = fr.bottom() - 1, .w = fr.w, .h = 1 }, ctx.col(.border).alpha(0.6), 0);
        qa.mark(.{ .x = area.x, .y = fr.y, .w = area.w, .h = fr.h }, "studio-track:{d}", .{f});
        cabeca(ctx, dl, .{ .x = r.x, .y = fr.y, .w = cab_w, .h = fr.h }, area, f);
    }
    c.ImDrawList_PopClipRect(dl);

    // A régua e as linhas do tempo.
    d.rect(dl, .{ .x = area.x - 1, .y = r.y, .w = 1, .h = r.h }, ctx.col(.border), 0);
    const regua: d.Rect = .{ .x = area.x, .y = r.y, .w = area.w, .h = regua_h };
    qa.mark(regua, "studio-ruler", .{});
    c.ImDrawList_PushClipRect(dl, d.v(area.x, r.y), d.v(r.right(), r.bottom()), true);
    const passo: f32 = for ([_]f32{ 100, 250, 500, 1000, 2000, 5000, 10_000, 30_000 }) |p| {
        if (p / ms_px >= 64) break p;
    } else 60_000;
    var m = @floor(de_ms / passo) * passo;
    while (m < de_ms + visivel and m <= core.max_ms) : (m += passo) {
        const x = area.x + (m - de_ms) / ms_px;
        d.rect(dl, .{ .x = x, .y = area.y - 6, .w = 1, .h = area.h + 6 }, ctx.col(.border).alpha(0.7), 0);
        var b: [16]u8 = undefined;
        d.text(dl, ctx.ui.get(.regular), 11, x + 4, r.y + 5, ctx.col(.faint), relogio(&b, @trunc(m)));
    }
    // Depois dos 60 s não toca.
    const xf = area.x + (core.max_ms - de_ms) / ms_px;
    if (xf < area.right()) d.rect(dl, .{ .x = xf, .y = r.y, .w = area.right() - xf, .h = r.h }, ctx.col(.rail).alpha(0.6), 0);

    // Os pedaços; o de cima é o último.
    var pego: Arraste = .nada;
    var pego_i: ?usize = null;
    for (0..proj.n) |i| {
        const k = &proj.clipes[i];
        const kr = retangulo(k, area, faixa_h);
        if (kr.right() < area.x or kr.x > area.right() or kr.bottom() < area.y or kr.y > area.bottom()) continue;
        pedaco(ctx, dl, kr, area, k, sel == i);
        qa.mark(kr, "studio-clip:{d}", .{i});
        if (sobre and kr.contains(ctx.mouse.x, ctx.mouse.y)) {
            const borda = @min(8, kr.w / 4);
            pego = if (ctx.mouse.x < kr.x + borda) .inicio else if (ctx.mouse.x > kr.right() - borda) .fim else .{ .mover = .{ .dx = mouse_ms - k.pos } };
            pego_i = i;
        }
    }
    if (arraste == .inicio or arraste == .fim or pego == .inicio or pego == .fim) c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_ResizeEW);

    if (proj.n == 0 and arraste != .som) _ = moldura.vazio(ctx, dl, area, .{
        .icone = .mesa,
        .titulo = i18n.tr("Monte a sua mistura", "Build your mix"),
        .texto = i18n.tr("Clique num som ou arraste ele para uma faixa. Junte vozes, corte, repita e salve como um som novo.", "Click a sound or drag it onto a track. Combine voices, cut, repeat and save it as a new sound."),
    });

    // O mouse.
    if (c.ImGui_IsMouseClicked(0) and !dropdown.anyOpen()) {
        if (ctx.hovering(regua)) arraste = .cursor else if (sobre) {
            sel = pego_i;
            faixa_sel = mouse_faixa;
            mudou_no_arraste = false;
            if (pego_i != null) arraste = pego else irPara(@intCast(std.math.clamp(mouse_ms, 0, core.max_ms)));
        }
    }
    const solto = !c.ImGui_IsMouseDown(0);
    switch (arraste) {
        .nada => {},
        .cursor => cursor = @intCast(std.math.clamp(proj.ima(mouse_ms, core.max_clipes, cursor, raio), 0, core.max_ms)),
        .mover, .inicio, .fim => if (sel) |i| if (i < proj.n) {
            const antes = proj;
            const k = &proj.clipes[i];
            const ms = if (somDe(k.som)) |s| durDe(s) else k.ate;
            switch (arraste) {
                .mover => |mv| {
                    // O ímã vale para as duas pontas: gruda a que estiver mais perto.
                    const p = mouse_ms - mv.dx;
                    const a = proj.ima(p, i, cursor, raio);
                    const z = proj.ima(p + k.dur(), i, cursor, raio) - k.dur();
                    proj.mover(i, mouse_faixa, if (a != p and (z == p + 0 or @abs(a - p) <= @abs(z - p))) a else z);
                    faixa_sel = mouse_faixa;
                },
                .inicio => proj.puxarInicio(i, proj.ima(mouse_ms, i, cursor, raio)),
                else => proj.puxarFim(i, proj.ima(mouse_ms, i, cursor, raio), ms),
            }
            if (!std.meta.eql(antes.clipes[i], proj.clipes[i])) {
                if (!mudou_no_arraste) hist.marcar(&antes);
                mudou_no_arraste = true;
                mexeu(ctx);
            }
        },
        .som => |id| if (somDe(id)) |s| {
            // Uma sombra de onde vai cair, ou o nome junto do mouse.
            const cai = area.contains(ctx.mouse.x, ctx.mouse.y);
            const p: u32 = @intCast(std.math.clamp(proj.ima(mouse_ms, core.max_clipes, cursor, raio), 0, core.max_ms));
            const k: core.Clipe = .{ .som = id, .faixa = @intCast(mouse_faixa), .pos = p, .de = 0, .ate = @max(durDe(s), core.min_ms) };
            if (cai) pedaco(ctx, dl, retangulo(&k, area, faixa_h), area, &k, true) else {
                const fg = c.ImGui_GetForegroundDrawList();
                d.text(fg, ctx.ui.get(.semibold), 13, ctx.mouse.x + 14, ctx.mouse.y + 8, ctx.col(.text), s.name());
            }
            if (solto and cai) por(ctx, id, mouse_faixa, p);
        },
    }
    if (solto) {
        if (arraste == .cursor and tocando) irPara(cursor);
        arraste = .nada;
    } else if (arraste != .nada) {
        // Perto da beirada, a tela anda junto.
        if (arraste != .som or area.contains(ctx.mouse.x, ctx.mouse.y)) {
            if (ctx.mouse.x > area.right() - 20) de_ms += 12 * ms_px else if (ctx.mouse.x < area.x + 20 and de_ms > 0) de_ms -= 12 * ms_px;
        }
        anim.every(16);
    }

    // O cursor.
    const pos: f32 = @floatFromInt(if (arraste == .cursor) cursor else onde());
    const x = area.x + (pos - de_ms) / ms_px;
    if (x >= area.x - 1 and x <= area.right()) {
        const cor = ctx.col(.danger);
        d.rect(dl, .{ .x = x - 0.75, .y = r.y + 10, .w = 1.5, .h = r.h - 10 }, cor, 0);
        c.ImDrawList_AddTriangleFilled(dl, d.v(x - 5, r.y + 8), d.v(x + 5, r.y + 8), d.v(x, r.y + 16), cor.u());
    }
    c.ImDrawList_PopClipRect(dl);
}

fn retangulo(k: *const core.Clipe, area: d.Rect, faixa_h: f32) d.Rect {
    return .{
        .x = area.x + (@as(f32, @floatFromInt(k.pos)) - de_ms) / ms_px,
        .y = area.y - rolagem_faixas + @as(f32, @floatFromInt(k.faixa)) * faixa_h + 3,
        .w = @max(@as(f32, @floatFromInt(k.dur())) / ms_px, 3),
        .h = faixa_h - 7,
    };
}

fn pedaco(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, area: d.Rect, k: *const core.Clipe, on: bool) void {
    const s = somDe(k.som) orelse return;
    const calado = !proj.ouve(k.faixa);
    const cor = if (calado) ctx.col(.faint) else corDe(s);
    const rad = @min(ctx.th.radius, 6);
    d.rect(dl, r, ctx.col(.elevated).mix(cor, if (on) 0.42 else 0.26).alpha(1), rad);
    // A onda do pedaço que toca, só na parte à vista.
    const o = &ondas[k.som];
    const x0 = @max(r.x + 1, area.x);
    const x1 = @min(r.right() - 1, area.right());
    const topo = r.y + 16;
    const h = r.bottom() - topo - 3;
    if (o.ms > 0 and h > 6) {
        var x = @floor(x0);
        while (x < x1) : (x += 2) {
            const t = @as(f32, @floatFromInt(k.de)) + (x - r.x) * ms_px;
            const a: usize = @trunc(std.math.clamp(t / @as(f32, @floatFromInt(o.ms)), 0, 0.9999) * audio.onda_n);
            // Afastado, uma barra cobre vários picos: o maior.
            const n: usize = @trunc(@max(2 * ms_px / @as(f32, @floatFromInt(o.ms)) * audio.onda_n, 1));
            var p: u8 = 0;
            for (o.picos[a..@min(a + n, audio.onda_n)]) |v| p = @max(p, v);
            const bh = @max(@as(f32, @floatFromInt(p)) / 255 * h, 1);
            d.rect(dl, .{ .x = x, .y = topo + (h - bh) / 2, .w = 1.4, .h = bh }, cor.mix(ctx.col(.text), 0.25).alpha(0.9), 0);
        }
    }
    if (r.w > 24) _ = d.textClipped(dl, ctx.ui.get(.semibold), 11, @max(r.x, area.x) + 6, r.y + 2, ctx.col(.text), s.name(), r.right() - @max(r.x, area.x) - 10);
    d.border(dl, r, if (on) ctx.col(.text) else cor.alpha(0.8), rad, if (on) 1.6 else 1);
}

/// O começo da faixa: mudo, solo, volume, lado e efeito.
fn cabeca(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, area: d.Rect, i: usize) void {
    const f = &proj.faixas[i];
    const ids = id_faixa + i * 8;
    // Meio escondida pela rolagem: desenha, sem clique.
    const pega = r.y >= area.y - 1 and r.bottom() <= area.bottom() + 1;
    const h: f32 = if (pega) 20 else 0;
    const y = r.y + 5;
    var nb: [4]u8 = undefined;
    d.text(dl, ctx.ui.get(.bold), 12, r.x + 12, y + 3, ctx.col(if (i == faixa_sel) .text else .faint), std.fmt.bufPrint(&nb, "{d}", .{i + 1}) catch "");
    const letras = [_]struct { l: []const u8, pt: []const u8, en: []const u8, v: *bool }{
        .{ .l = "M", .pt = "Mudo", .en = "Mute", .v = &f.mudo },
        .{ .l = "S", .pt = "Solo: só as faixas em solo tocam", .en = "Solo: only soloed tracks play", .v = &f.solo },
    };
    for (letras, 0..) |l, k| {
        const br: d.Rect = .{ .x = r.x + 28 + @as(f32, @floatFromInt(k)) * 25, .y = y, .w = 22, .h = h };
        qa.mark(br, "studio-{s}:{d}", .{ if (k == 0) "mute" else "solo", i });
        const hb = pecas.chip(ctx, dl, ids + k, br, l.l, l.v.*);
        d.tip(ctx, br, i18n.tr(l.pt, l.en), hb.hovered);
        if (hb.clicked) {
            mexer(ctx);
            l.v.* = !l.v.*;
        }
    }
    // O efeito.
    const er: d.Rect = .{ .x = r.x + 80, .y = y, .w = r.w - 90, .h = h };
    const key = @intFromPtr(&dd_efeito[i]);
    qa.mark(er, "studio-fx:{d}", .{i});
    const nome = if (f.efeito == .nenhum) i18n.tr("Efeito", "Effect") else editor.nomeEfeito(f.efeito);
    if (pecas.chip(ctx, dl, ids + 2, er, nome, f.efeito != .nenhum).clicked) dropdown.toggle(key);
    const todos = std.enums.values(efeitos.Efeito);
    if (dropdown.begin(ctx, key, er, 130, @as(f32, @floatFromInt(todos.len)) * 30)) |ab| {
        var dd = ab;
        defer dd.end();
        for (todos, 0..) |e, k| {
            const ir: d.Rect = .{ .x = dd.x, .y = dd.y, .w = dd.w, .h = 30 };
            dd.y += 30;
            qa.mark(ir, "studio-fx-pick:{d}", .{k});
            const hb = d.hit(ctx, id_base + 0x20 + k, ir);
            if (hb.hovered) d.rect(dd.dl, ir, ctx.col(.hover), 6);
            d.text(dd.dl, ctx.ui.get(.medium), 13, ir.x + 10, d.centerY(ir, 13), ctx.col(if (e == f.efeito) .accent else .text), editor.nomeEfeito(e));
            if (hb.clicked) {
                mexer(ctx);
                f.efeito = e;
                dropdown.close();
            }
        }
    }
    if (!pega) return;
    // O volume (0 a 200%) e o lado, numa linha.
    const vy = r.y + r.h - 15;
    const antes = proj;
    var mudou = false;
    pecas.icone(dl, .falante, r.x + 17, vy + 2, ctx.col(.faint));
    var mb: [24]u8 = undefined;
    const vr: d.Rect = .{ .x = r.x + 32, .y = vy, .w = 66, .h = 4 };
    if (pecas.barra(ctx, dl, ids + 3, vr, @as(f32, @floatFromInt(f.vol)) / 200, .{ .marca = std.fmt.bufPrint(&mb, "studio-vol:{d}", .{i}) catch "", .passo = 0, .meio = 0.5 })) |v| {
        f.vol = @round(v * 200);
        mudou = true;
    }
    const lr: d.Rect = .{ .x = r.x + 116, .y = vy, .w = 38, .h = 4 };
    if (pecas.barra(ctx, dl, ids + 4, lr, (@as(f32, @floatFromInt(f.pan)) + 100) / 200, .{ .marca = std.fmt.bufPrint(&mb, "studio-pan:{d}", .{i}) catch "", .passo = 0, .meio = 0.5 })) |v| {
        f.pan = @round(v * 200 - 100);
        mudou = true;
    }
    var tb: [48]u8 = undefined;
    d.tip(ctx, vr, i18n.fmt(&tb, "Volume: {d}%", "Volume: {d}%", .{f.vol}), ctx.hovering(.{ .x = vr.x, .y = vy - 6, .w = vr.w, .h = 16 }));
    d.tip(ctx, lr, if (f.pan == 0) i18n.tr("Lado: no meio", "Pan: center") else i18n.fmt(&tb, "Lado: {d}% {s}", "Pan: {d}% {s}", .{ @abs(f.pan), if (f.pan < 0) i18n.tr("esquerda", "left") else i18n.tr("direita", "right") }), ctx.hovering(.{ .x = lr.x, .y = vy - 6, .w = lr.w, .h = 16 }));
    if (mudou) {
        // Um arraste da barra é uma edição só para o desfazer.
        if (c.ImGui_IsMouseClicked(0)) hist.marcar(&antes);
        mexeu(ctx);
    }
}

pub fn qaTemOnda(id: u8) bool {
    return ondas[id].ms > 0;
}
pub fn qaOnde() u32 {
    return onde();
}
pub fn qaEsquecer() void {
    proj = .{};
    hist = .{};
    sel = null;
    lido = false;
}
pub fn qaLido() void {
    lido = true;
    cursor = 0;
    ms_px = 20;
    de_ms = 0;
}
