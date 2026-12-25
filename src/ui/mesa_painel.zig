//! O painel da mesa de som, que abre na faixa de voz: as pastas (com cor), os favoritos, os
//! recentes e os mais tocados de um lado; no meio, os sons em grade ou em lista, com a busca;
//! embaixo, o que está tocando (cada um com o seu parar), como um som novo entra (corta,
//! junta ou fila) e os dois volumes. Buscar na internet (ui/sons_busca_ui.zig) e os sons do
//! Discord (ui/sons_discord.zig) abrem no mesmo lugar dos sons.
//!
//! Numa janela estreita, a coluna das pastas vira uma lista que abre. O tamanho muda puxando
//! a beirada de cima e a da direita, e fica guardado. Quem toca é ui/mesa_som.zig; o que não
//! depende de janela (o que cada vista mostra, a seleção, o tamanho) é ui/mesa_estado.zig.
//! Ids de `d.hit`: 0xE5000 a 0xE53FF.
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
const state = @import("state.zig");
const estado = @import("mesa_estado.zig");
const pecas = @import("mesa_pecas.zig");
const editor = @import("mesa_editor.zig");
const busca = @import("sons_busca_ui.zig");
const discord = @import("sons_discord.zig");
const vozes = @import("gravar_voz.zig");
const estudio = @import("estudio.zig");
const ui = @import("mesa_som.zig");
const mesa = @import("../core/mesa_som.zig");
const mesa_audio = @import("../net/mesa_audio.zig");

const id_panel: usize = 0xE5000;
const id_pasta = id_panel + 0xB0;
const id_som = id_panel + 0x100;
const id_sel = id_panel + 0x300;

const pad = moldura.pad;
const gap: f32 = 8;
const lateral_w: f32 = 184;
const item_h: f32 = 30;
const cartao_h: f32 = 74;
const cartao_min: f32 = 148;
const linha_h: f32 = 42;

const Secao = enum { todos, favoritos, recentes, mais, pasta, vozes, internet, discord };

var secao: Secao = .todos;
/// A pasta aberta (`secao == .pasta`).
var pasta: usize = 0;
var rolagem: f32 = 0;
var rolagem_pastas: f32 = 0;
var texto_busca: [65]u8 = @splat(0);
/// Os sons marcados (pelo lugar fixo), se o modo de marcar está ligado e de onde vale o Shift.
var marcados: mesa.Mask = .{};
var marcando = false;
var marcou_pos: usize = 0;
var confirmar_ms: i64 = 0;
var ultimo_sorteado: ?u8 = null;

/// Escrevendo o nome de uma pasta: a nova (`max_pastas`) ou o novo nome de uma.
var nomeando: ?usize = null;
var nome_pasta: [mesa.cat_max + 1]u8 = @splat(0);
var nomeando_novo = false;

var arraste_de: c.ImVec2 = .{ .x = 0, .y = 0 };
var arrastando = false;
/// A pasta debaixo do que está sendo arrastado neste quadro.
const Alvo = union(enum) { nenhum, favoritos, pasta: usize };
var alvo: Alvo = .nenhum;

var clicado_ms: [mesa.max_sounds]i64 = @splat(0);
var menu_em: d.Rect = .{ .x = 0, .y = 0, .w = 1, .h = 1 };
/// O menu do som mostra as pastas para onde mover.
var menu_pastas = false;
var menu_pasta: usize = 0;
// O endereço de cada um é a chave da lista que abre (ui/dropdown.zig).
var dd_som: u8 = 0;
var dd_pasta: u8 = 0;
var dd_mover: u8 = 0;
var dd_vel: u8 = 0;
var dd_secao: u8 = 0;

var painel_rect: d.Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
var grande = false;
const Puxando = struct { x: bool, y: bool, mouse: c.ImVec2, w: f32, h: f32 };
var puxando: ?Puxando = null;
var volume_mudou = false;
var sobre_ms: i64 = 0;

// --- O que as outras partes perguntam -------------------------------------------------------

/// Um arquivo solto na janela em (x, y) (os pontos da interface) vai para a mesa: só em cima
/// do painel aberto. Fora dele, vai para onde iria sem o painel.
pub fn recebeSoltar(st: *const state.State, x: f32, y: f32) bool {
    sobre_ms = 0;
    if (st.popup != .mesa_som) return false;
    // Os eventos chegam antes do desenho do quadro: vale o do quadro anterior.
    if (!ui.painel.aberto(ui.frameAgora())) return false;
    return painel_rect.contains(x, y);
}

/// Um arquivo sendo arrastado por cima da janela: o painel mostra que dá para soltar.
pub fn arquivoSobre(x: f32, y: f32, now_ms: i64) void {
    if (!ui.painel.aberto(ui.frameAgora())) return;
    sobre_ms = if (painel_rect.contains(x, y)) now_ms else 0;
}

/// A pasta à vista no painel aberto (o arquivo que chega entra nela); vazio: nenhuma.
pub fn pastaAberta() []const u8 {
    if (!ui.painel.aberto(ui.frameAgora()) or secao != .pasta or pasta >= ui.cfg.n_pastas) return "";
    return ui.cfg.pastas[pasta].nome();
}

/// O Esc é do que está aberto dentro do painel (o nome de uma pasta, os marcados).
pub fn ownsEsc() bool {
    return ui.painel.aberto(ui.frameAgora()) and (estudio.aberto or nomeando != null or marcando or arrastando);
}

/// Direto nas vozes (o menu de uma pessoa da call).
pub fn irParaVozes() void {
    secao = .vozes;
}

fn abrirSecao(ctx: *d.Ctx, nova: Secao, i: usize) void {
    if (nova == .discord and secao != .discord) discord.abrirNoPainel(ctx);
    secao = nova;
    pasta = i;
    rolagem = 0;
    desmarcar();
}

fn desmarcar() void {
    marcando = false;
    marcados = .{};
    confirmar_ms = 0;
}

// --- O painel -----------------------------------------------------------------------------------

pub fn draw(ctx: *d.Ctx, x: f32, y: f32) void {
    const s = &ctx.st.settings;
    const cfg = &ui.cfg;
    // Fechou (Esc, clique fora) e abriu de novo: o que estava pela metade sai.
    if (ui.painel.quadro(ui.frameAgora())) {
        arrastando = false;
        puxando = null;
        nomeando = null;
        sobre_ms = 0;
        desmarcar();
        if (ui.capturing) |cap| if (cap.onde == .painel) {
            ui.capturing = null;
        };
        if (secao == .discord) discord.abrirNoPainel(ctx);
    }
    ui.painel.conferir(cfg);
    if (secao == .pasta and pasta >= cfg.n_pastas) secao = .todos;
    if ((secao == .recentes or secao == .mais) and !s.soundboard_history) secao = .todos;

    const t = estado.tamanho(ctx.win.w, ctx.win.h, @floatFromInt(s.soundboard_w), @floatFromInt(s.soundboard_h), grande or estudio.aberto);
    const r = popup.lugar(ctx, x, y, t.w, t.h, .{});
    painel_rect = r;
    const dl = popup.beginWindow("##soundboard", r);
    defer c.ImGui_End();
    qa.mark(r, "soundboard-card", .{});
    beiradas(ctx, r);

    const muted = ui.blocked(ctx.st, ui.serverMuted(ctx));
    const aviso_dc = if (secao == .discord) discord.aviso(ctx) else null;
    const sub = if (estudio.aberto)
        i18n.tr("estúdio: junte sons e vozes em faixas; só você ouve", "studio: combine sounds and voices on tracks; only you hear it")
    else if (secao == .vozes)
        i18n.tr("a voz de uma pessoa só, direto da call", "one person's voice, straight from the call")
    else if (secao == .discord)
        aviso_dc orelse i18n.tr("sons do Discord: todo mundo na call ouve", "Discord sounds: everyone in the call hears them")
    else if (!s.voice_soundboard)
        i18n.tr("desligada em Configurações → Recursos", "turned off in Settings → Features")
    else if (muted)
        i18n.tr("você está mudo: nada sai", "you're muted: nothing goes out")
    else if (ctx.st.voice != null)
        i18n.tr("toca para dentro do seu microfone", "plays into your microphone")
    else
        i18n.tr("fora de uma call: só você ouve", "not in a call: only you hear it");
    const ruim = !estudio.aberto and secao != .vozes and if (secao == .discord) aviso_dc != null else muted or !s.voice_soundboard;
    const top = moldura.dialogo(ctx, dl, r, .{
        .icone = .mesa,
        .titulo = i18n.tr("Mesa de som", "Soundboard"),
        .sub = sub,
        .sub_cor = if (ruim) ctx.col(.danger) else null,
        .fechar = .{ .id = id_panel, .marca = "soundboard-close" },
        .direita = 74 + larguraEstudio(ctx) + 8,
    });
    if (top.fechou) {
        if (estudio.aberto) estudio.fechar();
        ui.painel.editando = null;
        return popup.close(ctx);
    }
    {
        const by = r.y + (moldura.cab_h - 30) / 2;
        const x1 = r.right() - pad + 6 - 30 - 36;
        if (pecas.botaoIcone(ctx, dl, id_panel + 1, .{ .x = x1, .y = by, .w = 30, .h = 30 }, if (grande) .reduzir else .ampliar, false, if (grande) i18n.tr("Voltar ao tamanho de antes", "Back to the previous size") else i18n.tr("Painel grande", "Large panel"), "soundboard-expand")) grande = !grande;
        if (pecas.botaoIcone(ctx, dl, id_panel + 2, .{ .x = x1 - 36, .y = by, .w = 30, .h = 30 }, .config, false, i18n.tr("Configurações da mesa de som", "Soundboard settings"), "soundboard-settings")) {
            popup.close(ctx);
            s.page = .voz;
            return ctx.act(.open_settings);
        }
    }

    if (!estudio.aberto) {
        // O modo avançado (ui/estudio.zig).
        const el = i18n.tr("Estúdio", "Studio");
        const ew = larguraEstudio(ctx);
        const er: d.Rect = .{ .x = r.right() - pad + 6 - 30 - 36 - 36 - 8 - ew, .y = r.y + (moldura.cab_h - 28) / 2, .w = ew, .h = 28 };
        qa.mark(er, "soundboard-studio", .{});
        const eh = pecas.chip(ctx, dl, id_panel + 3, er, el, false);
        d.tip(ctx, er, i18n.tr("Modo avançado: junte sons e vozes em faixas", "Advanced mode: combine sounds and voices on tracks"), eh.hovered);
        if (eh.clicked) {
            ui.painel.editando = null;
            estudio.abrir();
        }
    }

    const topo = top.faixa.bottom();
    if (estudio.aberto) return estudio.draw(ctx, dl, .{ .x = r.x, .y = topo, .w = r.w, .h = r.bottom() - topo });
    if (ui.painel.editando) |id| return editor.draw(ctx, dl, .{ .x = r.x, .y = topo, .w = r.w, .h = r.bottom() - topo }, id);

    const largo = r.w >= estado.largo_w;
    const pe_h: f32 = if (largo) 92 else 128;
    const corpo: d.Rect = .{ .x = r.x, .y = topo, .w = r.w, .h = r.bottom() - topo - pe_h };
    if (!c.ImGui_IsMouseDown(0) and !arrastando) ui.painel.arraste = null;
    alvo = .nenhum;
    var meio = corpo;
    if (largo) {
        lateral(ctx, dl, .{ .x = corpo.x, .y = corpo.y, .w = lateral_w, .h = corpo.h });
        meio.x += lateral_w;
        meio.w -= lateral_w;
    } else {
        const sr: d.Rect = .{ .x = r.x + pad, .y = corpo.y + 10, .w = r.w - 2 * pad, .h = 32 };
        seletor(ctx, dl, sr);
        meio.y += 42;
        meio.h -= 42;
    }
    const area: d.Rect = .{ .x = meio.x, .y = meio.y + 10, .w = meio.w, .h = @max(meio.h - 14, 0) };
    switch (secao) {
        .internet => busca.painel(ctx, dl, .{ .x = area.x + pad, .y = area.y, .w = area.w - 2 * pad, .h = area.h }),
        .discord => discord.conteudo(ctx, dl, area, false),
        .vozes => vozes.conteudo(ctx, dl, area),
        else => biblioteca(ctx, dl, area, s.voice_soundboard and !muted),
    }
    menuSom(ctx);
    menuPasta(ctx);
    if (arrastando) soltarArraste(ctx);
    rodape(ctx, dl, .{ .x = r.x, .y = r.bottom() - pe_h, .w = r.w, .h = pe_h }, r, largo);
    soltarAqui(ctx, dl, r);
    if (mesa_audio.playingMask().any() or mesa_audio.filaMask().any()) anim.every(if (anim.on(.voz)) 50 else 500);

    // O Esc cancela o que está aberto dentro, de um em um; só depois fecha o painel.
    if (c.ImGui_IsKeyPressed(c.ImGuiKey_Escape) and !dropdown.ownsEsc()) {
        if (arrastando) {
            arrastando = false;
            ui.painel.arraste = null;
        } else if (nomeando != null) nomeando = null else desmarcar();
    }
}

/// Puxar a beirada de cima (ou a de baixo, se o painel abriu embaixo do botão) e a da direita
/// muda o tamanho, que fica guardado.
fn beiradas(ctx: *d.Ctx, r: d.Rect) void {
    const s = &ctx.st.settings;
    const acima = if (popup.encosto()) |e| e.lado != .abaixo else true;
    if (puxando) |p| {
        if (!c.ImGui_IsMouseDown(0)) {
            puxando = null;
            return ctx.act(.save_settings);
        }
        const teto = estado.tamanho(ctx.win.w, ctx.win.h, 0, 0, true);
        if (p.x) s.soundboard_w = @intFromFloat(@round(std.math.clamp(p.w + ctx.mouse.x - p.mouse.x, estado.min_w, @max(teto.w, estado.min_w))));
        const dy = if (acima) p.mouse.y - ctx.mouse.y else ctx.mouse.y - p.mouse.y;
        if (p.y) s.soundboard_h = @intFromFloat(@round(std.math.clamp(p.h + dy, estado.min_h, @max(teto.h, estado.min_h))));
        cursor(p.x, p.y, acima);
        anim.every(16);
        return;
    }
    const lado: d.Rect = .{ .x = r.right() - 5, .y = r.y, .w = 8, .h = r.h };
    const ponta: d.Rect = .{ .x = r.x, .y = if (acima) r.y - 3 else r.bottom() - 5, .w = r.w, .h = 8 };
    qa.mark(.{ .x = r.right() - 4, .y = r.y + r.h / 2 - 4, .w = 4, .h = 8 }, "soundboard-resize", .{});
    if (dropdown.anyOpen() or !c.ImGui_IsWindowHovered(c.ImGuiHoveredFlags_RootAndChildWindows)) return;
    const no_x = lado.contains(ctx.mouse.x, ctx.mouse.y);
    const no_y = ponta.contains(ctx.mouse.x, ctx.mouse.y);
    if (!no_x and !no_y) return;
    cursor(no_x, no_y, acima);
    if (c.ImGui_IsMouseClicked(0)) {
        puxando = .{ .x = no_x, .y = no_y, .mouse = ctx.mouse, .w = r.w, .h = r.h };
        // Do tamanho que está na tela, não do que estava guardado.
        s.soundboard_w = @intFromFloat(r.w);
        s.soundboard_h = @intFromFloat(r.h);
        grande = false;
    }
}

fn larguraEstudio(ctx: *const d.Ctx) f32 {
    return pecas.larguraChip(ctx, i18n.tr("Estúdio", "Studio"));
}

fn cursor(no_x: bool, no_y: bool, acima: bool) void {
    c.ImGui_SetMouseCursor(if (no_x and no_y) (if (acima) c.ImGuiMouseCursor_ResizeNESW else c.ImGuiMouseCursor_ResizeNWSE) else if (no_x) c.ImGuiMouseCursor_ResizeEW else c.ImGuiMouseCursor_ResizeNS);
}

// --- A coluna das pastas ------------------------------------------------------------------------

const Fixa = struct { sec: Secao, marca: []const u8 };
/// A ordem de sempre das primeiras: as marcas `soundboard-cat:N` (0 todos, 1 favoritos, 2 em
/// diante as pastas) são usadas pelos roteiros do tour.
const fixas = [_]Fixa{
    .{ .sec = .todos, .marca = "soundboard-cat:0" },
    .{ .sec = .favoritos, .marca = "soundboard-cat:1" },
    .{ .sec = .recentes, .marca = "soundboard-view:recent" },
    .{ .sec = .mais, .marca = "soundboard-view:most" },
};

fn nomeSecao(sec: Secao, i: usize) []const u8 {
    return switch (sec) {
        .todos => i18n.tr("Todos os sons", "All sounds"),
        .favoritos => i18n.tr("Favoritos", "Favorites"),
        .recentes => i18n.tr("Recentes", "Recent"),
        .mais => i18n.tr("Mais tocados", "Most played"),
        .pasta => if (i < ui.cfg.n_pastas) ui.cfg.pastas[i].nome() else "",
        .vozes => i18n.tr("Gravar vozes", "Record voices"),
        .internet => i18n.tr("Buscar na internet", "Search the internet"),
        .discord => i18n.tr("Sons do Discord", "Discord sounds"),
    };
}

fn quantos(sec: Secao, i: usize) usize {
    var n: usize = 0;
    for (ui.cfg.constSlice()) |*s| {
        if (switch (sec) {
            .todos => true,
            .favoritos => s.favorite,
            .recentes => s.ultima > 0,
            .mais => s.vezes > 0,
            .pasta => ui.cfg.naPasta(s, i),
            else => false,
        }) n += 1;
    }
    return if (sec == .recentes or sec == .mais) @min(n, estado.max_uso) else n;
}

fn iconeSecao(ctx: *d.Ctx, dl: *c.ImDrawList, sec: Secao, i: usize, cx: f32, cy: f32, cor: d.Rgba) void {
    switch (sec) {
        .todos => pecas.icone(dl, .grade, cx, cy, cor),
        .favoritos => icons.star(dl, cx, cy, 6.5, cor.u(), true),
        .recentes => icons.clock(dl, cx, cy, cor.u()),
        .mais => for ([_]f32{ 5, 9, 13 }, 0..) |h, k| d.rect(dl, .{ .x = cx - 6.5 + @as(f32, @floatFromInt(k)) * 5, .y = cy + 6 - h, .w = 3.4, .h = h }, cor, 1),
        .pasta => {
            const p = if (i < ui.cfg.n_pastas) ui.cfg.pastas[i].cor else 0;
            icons.folder(dl, cx, cy, (if (p != 0) d.Rgba.hex(p) else ctx.col(.muted)).u());
        },
        .vozes => {
            c.ImDrawList_AddCircleEx(dl, d.v(cx, cy), 6.5, cor.u(), 0, 1.5, 0);
            d.circle(dl, cx, cy, 3, cor);
        },
        .internet => icons.globe(dl, cx, cy, 6.5, 1.5, cor.u()),
        .discord => @import("palco.zig").onda(dl, cx, cy, cor.u()),
    }
}

/// Uma linha da coluna: o ícone, o nome e quantos sons há.
fn item(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, r: d.Rect, sec: Secao, i: usize, solta: bool) d.Hit {
    const hb = d.hit(ctx, id, r);
    const on = secao == sec and (sec != .pasta or pasta == i);
    const rad = @min(ctx.th.radius, 7);
    if (solta) {
        d.rect(dl, r, ctx.col(.accent).alpha(0.25), rad);
        d.border(dl, r, ctx.col(.accent), rad, 1.5);
    } else if (on) d.rect(dl, r, ctx.col(.accent).alpha(0.18), rad) else if (hb.hovered) d.rect(dl, r, ctx.col(.hover), rad);
    iconeSecao(ctx, dl, sec, i, r.x + 17, r.y + r.h / 2, if (on) ctx.col(.accent) else ctx.col(.muted));
    var fim = r.right() - 10;
    const n = quantos(sec, i);
    if (n > 0) {
        var nb: [8]u8 = undefined;
        const nt = std.fmt.bufPrint(&nb, "{d}", .{n}) catch "";
        const nw = d.width(ctx.ui.get(.regular), 11.5, nt);
        d.text(dl, ctx.ui.get(.regular), 11.5, fim - nw, d.centerY(r, 11.5), ctx.col(.faint), nt);
        fim -= nw + 8;
    }
    const nome = nomeSecao(sec, i);
    const w = @max(fim - r.x - 32, 10);
    const lw = d.textClipped(dl, ctx.ui.get(if (on) .semibold else .medium), 13, r.x + 32, d.centerY(r, 13), if (on or hb.hovered) ctx.col(.text) else ctx.col(.muted).mix(ctx.col(.text), 0.35), nome, w);
    if (lw >= w - 1) d.tip(ctx, r, nome, hb.hovered);
    return hb;
}

fn lateral(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) void {
    const cfg = &ui.cfg;
    d.rect(dl, .{ .x = r.x + 1, .y = r.y, .w = r.w - 1, .h = r.h }, ctx.col(.text).alpha(if (ctx.th.mode == .light) 0.02 else 0.025), 0);
    d.rect(dl, .{ .x = r.right() - 1, .y = r.y, .w = 1, .h = r.h }, ctx.col(.border), 0);
    const x = r.x + 8;
    const w = r.w - 17;
    var y = r.y + 8;
    for (fixas, 0..) |f, k| {
        if ((f.sec == .recentes or f.sec == .mais) and !ctx.st.settings.soundboard_history) continue;
        const ir: d.Rect = .{ .x = x, .y = y, .w = w, .h = item_h };
        y += item_h;
        const solta = f.sec == .favoritos and arrastando and ir.contains(ctx.mouse.x, ctx.mouse.y);
        if (solta) alvo = .favoritos;
        qa.mark(ir, "{s}", .{f.marca});
        if (k == 0) qa.mark(ir, "soundboard-tab:0", .{});
        if (item(ctx, dl, id_panel + 0xA0 + k, ir, f.sec, 0, solta).clicked) abrirSecao(ctx, f.sec, 0);
    }
    y += 8;
    const pe = r.bottom() - 8 - 3 * item_h;
    // Em baixo, os sons que não são da mesa.
    d.rect(dl, .{ .x = x + 4, .y = pe - 5, .w = w - 8, .h = 1 }, ctx.col(.border), 0);
    for ([_]Secao{ .internet, .discord, .vozes }, 0..) |sec, k| {
        // As vozes em cima; a marca de cada uma não muda (os roteiros do tour usam).
        const lugar: f32 = if (sec == .vozes) 0 else @floatFromInt(k + 1);
        const ir: d.Rect = .{ .x = x, .y = pe + lugar * item_h, .w = w, .h = item_h };
        qa.mark(ir, "soundboard-tab:{d}", .{k + 1});
        if (item(ctx, dl, id_panel + 0xA8 + if (sec == .vozes) @as(usize, 4) else k, ir, sec, 0, false).clicked) abrirSecao(ctx, sec, 0);
    }
    if (pe - 8 - y < 24) return;

    // As pastas: o título com o "+" e a lista, que rola.
    d.text(dl, ctx.ui.get(.bold), 11, x + 10, y + 6, ctx.col(.faint), i18n.tr("PASTAS", "FOLDERS"));
    const mr: d.Rect = .{ .x = x + w - 24, .y = y, .w = 24, .h = 24 };
    const mh = d.hit(ctx, id_panel + 0xAA, mr);
    qa.mark(mr, "soundboard-folder-new", .{});
    if (mh.hovered) d.rect(dl, mr, ctx.col(.hover), @min(ctx.th.radius, 6));
    icons.plus(dl, mr.x + 12, mr.y + 12, 5, ctx.col(if (mh.hovered) .text else .muted).u());
    d.tip(ctx, mr, i18n.tr("Nova pasta", "New folder"), mh.hovered);
    if (mh.clicked) {
        if (cfg.n_pastas == mesa.max_pastas) {
            ctx.st.showToast(ctx.now_ms, true, "a mesa já tem {d} pastas", "the soundboard already has {d} folders", .{mesa.max_pastas});
        } else nomear(mesa.max_pastas, "");
    }
    y += 26;
    const area: d.Rect = .{ .x = r.x, .y = y, .w = r.w, .h = pe - 8 - y };
    const nova = nomeando != null and nomeando.? == mesa.max_pastas;
    const total = @as(f32, @floatFromInt(cfg.n_pastas + @intFromBool(nova))) * item_h;
    if (ctx.hovering(area) and ctx.io.*.MouseWheel != 0 and !dropdown.anyOpen()) rolagem_pastas -= ctx.io.*.MouseWheel * 30;
    if (nova) rolagem_pastas = total;
    rolagem_pastas = std.math.clamp(rolagem_pastas, 0, @max(total - area.h, 0));
    c.ImDrawList_PushClipRect(dl, d.v(area.x, area.y), d.v(area.right(), area.bottom()), true);
    defer c.ImDrawList_PopClipRect(dl);
    for (0..cfg.n_pastas) |i| {
        const ir: d.Rect = .{ .x = x, .y = area.y - rolagem_pastas + @as(f32, @floatFromInt(i)) * item_h, .w = w, .h = item_h };
        // Fora da parte à vista: nem desenha nem recebe clique.
        if (ir.y + item_h / 2 < area.y or ir.y + item_h / 2 > area.bottom()) continue;
        if (nomeando != null and nomeando.? == i) {
            campoPasta(ctx, dl, ir);
            continue;
        }
        const solta = arrastando and ir.contains(ctx.mouse.x, ctx.mouse.y);
        if (solta) alvo = .{ .pasta = i };
        qa.mark(ir, "soundboard-cat:{d}", .{i + 2});
        const hb = item(ctx, dl, id_pasta + i, ir, .pasta, i, solta);
        if (hb.clicked) abrirSecao(ctx, .pasta, i);
        if (hb.right) {
            menu_pasta = i;
            menu_em = .{ .x = ctx.mouse.x, .y = ctx.mouse.y, .w = 1, .h = 1 };
            dropdown.toggle(@intFromPtr(&dd_pasta));
        }
    }
    if (nova) {
        campoPasta(ctx, dl, .{ .x = x, .y = area.y - rolagem_pastas + @as(f32, @floatFromInt(cfg.n_pastas)) * item_h, .w = w, .h = item_h });
    } else if (cfg.n_pastas == 0) {
        _ = @import("inbox.zig").wrapText(dl, ctx.ui.get(.regular), 12, x + 10, area.y + 2, w - 16, i18n.tr("Crie uma e arraste sons para ela.", "Create one and drag sounds into it."), 3, ctx.col(.faint));
    }
}

fn nomear(i: usize, atual: []const u8) void {
    nomeando = i;
    nomeando_novo = true;
    @memset(&nome_pasta, 0);
    @memcpy(nome_pasta[0..atual.len], atual);
}

/// O campo do nome de uma pasta: Enter (ou sair dele) grava, Esc cancela.
fn campoPasta(ctx: *d.Ctx, dl: *c.ImDrawList, ir: d.Rect) void {
    const cr: d.Rect = .{ .x = ir.x + 2, .y = ir.y + 1, .w = ir.w - 4, .h = ir.h - 2 };
    qa.mark(cr, "soundboard-folder-name", .{});
    const focar = nomeando_novo;
    nomeando_novo = false;
    if (focar) c.ImGui_SetKeyboardFocusHere();
    const enter = forum.textInput(ctx, dl, cr, "##mesa-pasta", i18n.trZ("Nome da pasta", "Folder name").ptr, &nome_pasta, c.ImGuiInputTextFlags_EnterReturnsTrue);
    d.border(dl, cr, ctx.col(.accent), @max(ctx.th.radius, 2), 1);
    if (!enter and !c.ImGui_IsItemDeactivated()) return;
    const i = nomeando orelse return;
    nomeando = null;
    if (c.ImGui_IsKeyPressed(c.ImGuiKey_Escape)) return;
    const nome = std.mem.sliceTo(&nome_pasta, 0);
    if (std.mem.trim(u8, nome, " ").len == 0) return;
    if (i == mesa.max_pastas) {
        if (ui.cfg.garantirPasta(nome)) |k| abrirSecao(ctx, .pasta, k);
    } else if (!ui.cfg.renomearPasta(i, nome))
        ctx.st.showToast(ctx.now_ms, true, "já existe uma pasta com esse nome", "there's already a folder with that name", .{});
}

/// Na janela estreita, a coluna inteira numa lista que abre.
fn seletor(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) void {
    const key = @intFromPtr(&dd_secao);
    const hb = d.hit(ctx, id_panel + 0xAB, r);
    qa.mark(r, "soundboard-section", .{});
    const rad = @min(ctx.th.radius, 8);
    d.rect(dl, r, ctx.col(.rail).mix(ctx.col(.elevated), if (hb.hovered) 0.4 else 0.2), rad);
    d.border(dl, r, if (dropdown.isOpen(key)) ctx.col(.accent) else ctx.col(.border), rad, 1);
    iconeSecao(ctx, dl, secao, pasta, r.x + 17, r.y + r.h / 2, ctx.col(.accent));
    _ = d.textClipped(dl, ctx.ui.get(.semibold), 13, r.x + 32, d.centerY(r, 13), ctx.col(.text), nomeSecao(secao, pasta), r.w - 60);
    icons.chevron(dl, r.right() - 15, r.y + r.h / 2, ctx.col(.muted).u(), if (dropdown.isOpen(key)) 1 else 0);
    if (hb.clicked) dropdown.toggle(key);
    const n = ui.cfg.n_pastas;
    if (dropdown.begin(ctx, key, r, r.w, @as(f32, @floatFromInt(fixas.len + n + 3)) * item_h)) |aberto| {
        var dd = aberto;
        defer dd.end();
        for (fixas, 0..) |f, k| {
            if ((f.sec == .recentes or f.sec == .mais) and !ctx.st.settings.soundboard_history) continue;
            linhaSecao(ctx, &dd, f.sec, 0, f.marca, id_panel + 0xA0 + k);
        }
        for (0..n) |i| {
            var mb: [32]u8 = undefined;
            linhaSecao(ctx, &dd, .pasta, i, std.fmt.bufPrint(&mb, "soundboard-cat:{d}", .{i + 2}) catch "", id_pasta + i);
        }
        linhaSecao(ctx, &dd, .vozes, 0, "soundboard-tab:3", id_panel + 0xAC);
        linhaSecao(ctx, &dd, .internet, 0, "soundboard-tab:1", id_panel + 0xA8);
        linhaSecao(ctx, &dd, .discord, 0, "soundboard-tab:2", id_panel + 0xA9);
    }
}

fn linhaSecao(ctx: *d.Ctx, dd: *dropdown.Panel, sec: Secao, i: usize, marca: []const u8, id: usize) void {
    const ir: d.Rect = .{ .x = dd.x, .y = dd.y, .w = dd.w, .h = item_h };
    dd.y += item_h;
    qa.mark(ir, "{s}", .{marca});
    if (item(ctx, dd.dl, id, ir, sec, i, false).clicked) {
        abrirSecao(ctx, sec, i);
        dropdown.close();
    }
}

// --- Os sons -------------------------------------------------------------------------------------

fn vista() estado.Vista {
    return switch (secao) {
        .favoritos => .favoritos,
        .recentes => .recentes,
        .mais => .mais,
        .pasta => .pasta,
        else => .todos,
    };
}

fn biblioteca(ctx: *d.Ctx, dl: *c.ImDrawList, area: d.Rect, sai: bool) void {
    const s = &ctx.st.settings;
    const cfg = &ui.cfg;
    var vis_buf: [mesa.max_sounds]usize = undefined;
    const texto = std.mem.sliceTo(&texto_busca, 0);
    const vis = vis_buf[0..estado.visiveis(cfg, vista(), pasta, texto, &vis_buf)];

    // A barra de cima: a busca, um ao acaso, marcar, grade ou lista, e pôr um som.
    const h: f32 = 32;
    var fim = area.right() - pad;
    const add_l = if (area.w >= 480) i18n.tr("Adicionar", "Add") else "";
    const add_w: f32 = if (add_l.len > 0) moldura.larguraBotao(ctx, add_l) + 14 else 36;
    const ar: d.Rect = .{ .x = fim - add_w, .y = area.y, .w = add_w, .h = h };
    qa.mark(ar, "soundboard-add", .{});
    if (moldura.botao(ctx, dl, id_panel + 0x20, ar, if (moldura.tty(ctx)) (if (add_l.len > 0) add_l else "+") else "", .primario, cfg.n < mesa.max_sounds)) ui.startPick(ctx);
    // No terminal o botão já é o texto entre colchetes, sem fundo para o ícone.
    if (!moldura.tty(ctx)) {
        icons.plus(dl, if (add_l.len > 0) ar.x + 18 else ar.x + ar.w / 2, ar.y + h / 2, 5, ctx.col(.accent_text).u());
        if (add_l.len > 0) d.text(dl, ctx.ui.get(.semibold), 13.5, ar.x + 30, d.centerY(ar, 13.5), ctx.col(.accent_text), add_l);
    }
    d.tip(ctx, ar, i18n.tr("Pôr arquivos de som do computador (ou arraste para cá)", "Add sound files from your computer (or drop them here)"), ctx.hovering(ar));
    fim = ar.x - 8;
    if (pecas.botaoIcone(ctx, dl, id_panel + 0x21, .{ .x = fim - h, .y = area.y, .w = h, .h = h }, if (s.soundboard_list) .grade else .lista, false, if (s.soundboard_list) i18n.tr("Ver em grade", "Show as a grid") else i18n.tr("Ver em lista", "Show as a list"), "soundboard-list")) {
        s.soundboard_list = !s.soundboard_list;
        rolagem = 0;
        ctx.act(.save_settings);
    }
    fim -= h + 6;
    if (pecas.botaoIcone(ctx, dl, id_panel + 0x22, .{ .x = fim - h, .y = area.y, .w = h, .h = h }, .marcar, marcando, i18n.tr("Marcar vários (ou Ctrl+clique)", "Select several (or Ctrl+click)"), "soundboard-select")) {
        if (marcando) desmarcar() else marcando = true;
    }
    fim -= h + 6;
    if (pecas.botaoIcone(ctx, dl, id_panel + 0x23, .{ .x = fim - h, .y = area.y, .w = h, .h = h }, .dado, false, i18n.tr("Tocar um destes ao acaso", "Play one of these at random"), "soundboard-random")) {
        sortear(ctx, vis);
    }
    fim -= h + 6;
    const sr: d.Rect = .{ .x = area.x + pad, .y = area.y, .w = @max(fim - area.x - pad - 2, 40), .h = h };
    qa.mark(sr, "soundboard-search", .{});
    if (forum.textInput(ctx, dl, sr, "##mesa-busca-local", i18n.trZ("Buscar nos seus sons…", "Search your sounds…").ptr, &texto_busca, c.ImGuiInputTextFlags_EnterReturnsTrue) and vis.len > 0) {
        // Enter na busca toca o primeiro que apareceu.
        tocarSom(ctx, vis[0]);
    }

    const lista: d.Rect = .{ .x = area.x, .y = area.y + h + 10, .w = area.w, .h = @max(area.h - h - 10, 0) };
    if (vis.len == 0) return vazio(ctx, dl, lista, texto.len > 0);
    if (marcando and !ctx.io.*.WantTextInput and ctx.io.*.KeyCtrl and c.ImGui_IsKeyPressed(c.ImGuiKey_A)) marcados = estado.faixa(cfg, vis, 0, vis.len);
    grade(ctx, dl, lista, vis, sai, texto.len == 0);
}

fn vazio(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, buscou: bool) void {
    const v: moldura.Vazio = if (buscou) .{
        .icone = .busca,
        .titulo = i18n.tr("Nenhum som encontrado", "No matching sounds"),
        .texto = i18n.tr("Procure por nome, pasta ou emoji, ou busque na internet.", "Search by name, folder or emoji, or search the internet."),
        .acao = .{ .id = id_panel + 0x24, .marca = "soundboard-empty-find", .label = i18n.tr("Buscar na internet", "Search the internet") },
    } else switch (secao) {
        .favoritos => .{ .icone = .salvo, .titulo = i18n.tr("Nenhum favorito", "No favorites"), .texto = i18n.tr("Arraste um som para cá, ou use o botão direito nele.", "Drag a sound here, or right-click one.") },
        .recentes, .mais => .{ .icone = .tempo, .titulo = i18n.tr("Nada tocado ainda", "Nothing played yet"), .texto = i18n.tr("Os sons que você tocar aparecem aqui.", "The sounds you play show up here.") },
        .pasta => .{ .icone = .pasta, .titulo = i18n.tr("Pasta vazia", "Empty folder"), .texto = i18n.tr("Arraste sons para o nome dela, ou solte arquivos aqui.", "Drag sounds onto its name, or drop files here.") },
        else => .{
            .icone = .mesa,
            .titulo = i18n.tr("Nenhum som ainda", "No sounds yet"),
            .texto = i18n.tr("Solte arquivos WAV, MP3 ou Ogg aqui, ou ache um pronto na internet.", "Drop WAV, MP3 or Ogg files here, or find one on the internet."),
            .acao = .{ .id = id_panel + 0x24, .marca = "soundboard-empty-find", .label = i18n.tr("Buscar na internet", "Search the internet") },
        },
    };
    if (moldura.vazio(ctx, dl, r, v)) abrirSecao(ctx, .internet, 0);
}

fn sortear(ctx: *d.Ctx, vis: []const usize) void {
    const i = estado.sortear(vis, &ui.cfg, ultimo_sorteado, @bitCast(c.SDL_rand(std.math.maxInt(i32)))) orelse
        return ctx.st.showToast(ctx.now_ms, true, "nenhum som aqui para sortear", "no sounds here to pick from", .{});
    ultimo_sorteado = ui.cfg.sounds[i].id;
    clicado_ms[ui.cfg.sounds[i].id] = ctx.now_ms;
    ui.playUi(ctx, i);
}

fn tocarSom(ctx: *d.Ctx, i: usize) void {
    clicado_ms[ui.cfg.sounds[i].id] = ctx.now_ms;
    _ = ui.acionar(ctx, i, false);
}

fn grade(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, vis: []const usize, sai: bool, sem_busca: bool) void {
    const cfg = &ui.cfg;
    const em_lista = ctx.st.settings.soundboard_list;
    const w = r.w - 2 * pad;
    const cols: usize = if (em_lista) 1 else @intFromFloat(@max(@floor((w + gap) / (cartao_min + gap)), 2));
    const vao: f32 = if (em_lista) 2 else gap;
    const h: f32 = if (em_lista) linha_h else cartao_h;
    const cw = (w - vao * @as(f32, @floatFromInt(cols - 1))) / @as(f32, @floatFromInt(cols));
    const linhas = (vis.len + cols - 1) / cols;
    const total = @as(f32, @floatFromInt(linhas)) * (h + vao) - vao + 6;

    const max_rol = @max(total - r.h, 0);
    if (ctx.hovering(r) and ctx.io.*.MouseWheel != 0 and !dropdown.anyOpen()) rolagem -= ctx.io.*.MouseWheel * 44;
    if (arrastando and ctx.mouse.x > r.x and ctx.mouse.x < r.right()) {
        // Arrastando perto da beirada: a grade rola.
        if (ctx.mouse.y < r.y + 24) rolagem -= 9 else if (ctx.mouse.y > r.bottom() - 24) rolagem += 9;
        anim.every(16);
    }
    rolagem = std.math.clamp(rolagem, 0, max_rol);

    const tocando = mesa_audio.playingMask();
    const na_fila = mesa_audio.filaMask();
    const reordena = sem_busca and (secao == .todos or secao == .pasta or secao == .favoritos);
    var sobre: ?usize = null;
    var toca: ?usize = null;
    var para: ?u8 = null;

    c.ImDrawList_PushClipRect(dl, d.v(r.x, r.y - 3), d.v(r.right(), r.bottom() + 2), true);
    for (vis, 0..) |i, pos| {
        const snd = &cfg.sounds[i];
        const sid: usize = snd.id;
        const tr: d.Rect = .{
            .x = r.x + pad + @as(f32, @floatFromInt(pos % cols)) * (cw + vao),
            .y = r.y + 1 - rolagem + @as(f32, @floatFromInt(pos / cols)) * (h + vao),
            .w = cw,
            .h = h,
        };
        // Fora da área à vista: nem desenha nem recebe clique.
        if (tr.y + tr.h / 2 < r.y or tr.y + tr.h / 2 > r.bottom()) continue;
        const on = tocando.has(sid);
        const espera = na_fila.has(sid) and !on;
        const canto: d.Rect = if (em_lista) .{ .x = tr.right() - 32, .y = tr.y + (tr.h - 24) / 2, .w = 24, .h = 24 } else .{ .x = tr.right() - 27, .y = tr.y + 5, .w = 22, .h = 22 };
        const perto = tr.contains(ctx.mouse.x, ctx.mouse.y) and ctx.hovering(r) and !arrastando;
        // O botão do canto, antes do cartão (quem vem primeiro ganha o clique): parar o que
        // toca (ou tirar da fila); com o mouse em cima, o menu.
        var no_canto = false;
        if (!marcando and !arrastando and (on or espera or perto)) {
            const ch = d.hit(ctx, id_som + sid * 4 + 1, canto);
            no_canto = ch.hovered;
            if (on or espera) {
                qa.mark(canto, "soundboard-tile-stop:{d}", .{i});
                if (ch.clicked) para = snd.id;
                d.tip(ctx, canto, if (on) i18n.tr("Parar este som", "Stop this sound") else i18n.tr("Tirar da fila", "Remove from the queue"), ch.hovered);
            } else {
                qa.mark(canto, "soundboard-tile-menu:{d}", .{i});
                if (ch.clicked) abrirMenu(ctx, snd.id, canto);
                d.tip(ctx, canto, i18n.tr("Mais opções", "More options"), ch.hovered);
            }
        }
        const hb = d.hit(ctx, id_som + sid * 4, tr);
        qa.mark(tr, "soundboard-tile:{d}", .{i});
        if (on) qa.mark(tr, "soundboard-playing:{d}", .{i});
        if (espera) qa.mark(tr, "soundboard-queued:{d}", .{i});
        if (snd.loop) qa.mark(tr, "soundboard-loop:{d}", .{i});
        if (marcados.has(sid)) qa.mark(tr, "soundboard-selected:{d}", .{i});
        if (arrastando and tr.contains(ctx.mouse.x, ctx.mouse.y) and r.contains(ctx.mouse.x, ctx.mouse.y)) sobre = pos;
        const levado = arrastando and (ui.painel.arraste.? == snd.id or (marcados.has(sid) and marcados.has(ui.painel.arraste.?)));
        cartao(ctx, dl, snd, tr, .{
            .lista = em_lista,
            .hover = hb.hovered or no_canto,
            .held = hb.held and !arrastando,
            .on = on,
            .espera = espera,
            .sai = sai,
            .levado = levado,
            .alvo = reordena and sobre != null and sobre.? == pos and !levado,
            .marcado = marcados.has(sid),
            .canto = canto,
            .no_canto = no_canto,
        });

        const apertou = hb.hovered and c.ImGui_IsMouseClicked(0) and !no_canto and !dropdown.anyOpen();
        const muda_marca = marcando or hb.ctrl;
        if (apertou and !muda_marca and snd.toque == .segurar) {
            // Segurar: toca já no apertar (e por isso não arrasta; marcado, arrasta).
            clicado_ms[sid] = ctx.now_ms;
            ui.segurarComMouse(ctx, i);
        } else if (apertou) {
            ui.painel.arraste = snd.id;
            arrastando = false;
            arraste_de = ctx.mouse;
        }
        if (hb.clicked and !no_canto and !arrastando) {
            if (ctx.io.*.KeyShift and marcando) {
                marcados = marcados.orWith(estado.faixa(cfg, vis, marcou_pos, pos));
            } else if (muda_marca) {
                marcando = true;
                marcou_pos = pos;
                if (marcados.has(sid)) marcados.clear(sid) else marcados.set(sid);
                confirmar_ms = 0;
            } else if (snd.toque != .segurar) toca = i;
        }
        if (hb.right and !arrastando) abrirMenu(ctx, snd.id, .{ .x = ctx.mouse.x, .y = ctx.mouse.y, .w = 1, .h = 1 });
    }
    c.ImDrawList_PopClipRect(dl);
    // A barrinha de quanto já rolou.
    if (max_rol > 0) {
        const bh = @max(r.h * r.h / total, 28);
        d.rect(dl, .{ .x = r.right() - 7, .y = r.y + (r.h - bh) * (rolagem / max_rol), .w = 3, .h = bh }, ctx.col(.text).alpha(0.2), 1.5);
    }
    if (toca) |i| tocarSom(ctx, i);
    if (para) |id| ui.pararSom(id);

    if (ui.painel.arraste) |id| {
        if (!arrastando) {
            const dx = ctx.mouse.x - arraste_de.x;
            const dy = ctx.mouse.y - arraste_de.y;
            if (c.ImGui_IsMouseDown(0) and dx * dx + dy * dy >= 36) arrastando = true;
        } else if (!c.ImGui_IsMouseDown(0) and alvo == .nenhum) {
            // Soltou na grade: vai para o lugar do que está embaixo. Nada para de tocar: o que
            // toca segue pelo lugar fixo, não pela posição.
            if (reordena) if (sobre) |pos| {
                const destino = &cfg.sounds[vis[pos]];
                const ids = levados(id);
                const fav = destino.favorite;
                const alvo_id = destino.id;
                if (!ids.has(alvo_id)) {
                    // Os favoritos vêm sempre antes: solto entre eles, vira um.
                    for (cfg.slice()) |*x| if (ids.has(x.id)) {
                        x.favorite = fav;
                    };
                    cfg.moverIds(ids, alvo_id);
                }
            };
        }
    }
}

/// O que vai junto com o som arrastado: os marcados, se ele é um deles.
fn levados(id: u8) mesa.Mask {
    if (marcados.has(id)) return marcados;
    var m: mesa.Mask = .{};
    m.set(id);
    return m;
}

/// O fim do arraste em cima de uma pasta ou dos favoritos, e o cartão que segue o mouse.
fn soltarArraste(ctx: *d.Ctx) void {
    const id = ui.painel.arraste orelse {
        arrastando = false;
        return;
    };
    const i = ui.cfg.indexOf(id) orelse return;
    const ids = levados(id);
    if (!c.ImGui_IsMouseDown(0)) {
        switch (alvo) {
            .nenhum => {},
            .favoritos => for (ui.cfg.slice()) |*s| if (ids.has(s.id)) {
                s.favorite = true;
                ui.cfg.dirty = true;
            },
            .pasta => |k| ui.cfg.porNaPasta(ids, k),
        }
        arrastando = false;
        ui.painel.arraste = null;
        return;
    }
    c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_Hand);
    const snd = &ui.cfg.sounds[i];
    const n = @popCount(ids.lo) + @popCount(ids.hi);
    var nb: [48]u8 = undefined;
    const nome = if (n > 1) i18n.fmt(&nb, "{d} sons", "{d} sounds", .{n}) else snd.name();
    const fw = @min(d.width(ctx.ui.get(.semibold), 13, nome) + 56, 230);
    const r: d.Rect = .{ .x = ctx.mouse.x + 10, .y = ctx.mouse.y + 8, .w = fw, .h = 40 };
    const rad = @min(ctx.th.radius + 2, 10);
    d.shadow(ctx.fg, r, rad, 12, ctx.col(.shadow).alpha(0.7));
    d.rect(ctx.fg, r, ctx.col(.elevated), rad);
    d.border(ctx.fg, r, ctx.col(.accent), rad, 1.5);
    pecas.selo(ctx, ctx.fg, .{ .x = r.x + 7, .y = r.y + 7, .w = 26, .h = 26 }, snd, corDo(ctx, snd), 1);
    _ = d.textClipped(ctx.fg, ctx.ui.get(.semibold), 13, r.x + 42, d.centerY(r, 13), ctx.col(.text), nome, r.w - 52);
}

/// A cor do som: a dele, a da pasta dele ou a de destaque do tema.
fn corDo(ctx: *const d.Ctx, snd: *const mesa.Sound) d.Rgba {
    if (snd.color != 0) return d.Rgba.hex(snd.color);
    if (ui.cfg.acharPasta(snd.cat())) |i| if (ui.cfg.pastas[i].cor != 0) return d.Rgba.hex(ui.cfg.pastas[i].cor);
    return ctx.col(.accent);
}

const Cartao = struct { lista: bool, hover: bool, held: bool, on: bool, espera: bool, sai: bool, levado: bool, alvo: bool, marcado: bool, canto: d.Rect, no_canto: bool };

/// Um som, em cartão ou em linha: o emoji na cor dele, o nome, quanto dura e o atalho; por
/// trás, enche com o que já tocou.
fn cartao(ctx: *d.Ctx, dl: *c.ImDrawList, snd: *const mesa.Sound, r0: d.Rect, o: Cartao) void {
    const sid = snd.id;
    const mov = anim.g(.hover);
    const k = mov.to(anim.id("mesa-tile", sid), if (o.hover and !o.levado) 1 else 0, 22);
    var r = r0;
    if (mov.live() and !o.levado and !o.lista) {
        const press = mov.to(anim.id("mesa-aperto", sid), if (o.held) 1 else 0, 30);
        const e = anim.pressScale(press) * anim.pop(mov.sinceLinear(clicado_ms[sid], 320), 0.04);
        r = .{ .x = r0.x + r0.w * (1 - e) / 2, .y = r0.y + r0.h * (1 - e) / 2, .w = r0.w * e, .h = r0.h * e };
    }
    const reto = ctx.th.radius < 1;
    const rad: f32 = if (reto) 0 else if (o.lista) 7 else @min(moldura.raio(ctx, .dialogo) - 3, 11);
    const fade: f32 = if (o.levado) 0.35 else if (o.sai) 1 else 0.5;
    const cor = corDo(ctx, snd);

    const fundo = if (o.lista) ctx.col(.text).alpha(0.0) else ctx.col(.text).alpha(0.045);
    d.rect(dl, r, if (o.marcado) ctx.col(.accent).alpha(0.16) else fundo.mix(ctx.col(.hover), k), rad);
    const prog = if (o.on) mesa_audio.progressoDe(sid) else null;
    if (prog) |p| if (anim.on(.voz)) {
        // O que já tocou, por trás do cartão, com os cantos dele (o recorte corta a frente).
        c.ImDrawList_PushClipRect(dl, d.v(r.x, r.y), d.v(r.x + r.w * p, r.bottom()), true);
        d.rect(dl, r, cor.alpha(0.24), rad);
        c.ImDrawList_PopClipRect(dl);
    };
    if (o.alvo or o.marcado or o.on) {
        d.border(dl, r, if (o.on and !o.alvo and !o.marcado) cor else ctx.col(.accent), rad, if (o.alvo) 2 else 1.5);
    } else if (!o.lista) d.border(dl, r, ctx.col(.border).mix(cor, k * 0.6), rad, 1);

    const lado: f32 = if (o.lista) 28 else 34;
    const sr: d.Rect = .{ .x = r.x + (if (o.lista) @as(f32, 7) else 9), .y = if (o.lista) r.y + (r.h - lado) / 2 else r.y + 9, .w = lado, .h = lado };
    pecas.selo(ctx, dl, sr, snd, cor, fade);

    // O canto: marcado, parar, o menu ou a estrela.
    const cx = o.canto.x + o.canto.w / 2;
    const cy = o.canto.y + o.canto.h / 2;
    if (marcando) {
        d.rect(dl, .{ .x = cx - 8, .y = cy - 8, .w = 16, .h = 16 }, if (o.marcado) ctx.col(.accent) else ctx.col(.rail), if (reto) 0 else 5);
        d.border(dl, .{ .x = cx - 8, .y = cy - 8, .w = 16, .h = 16 }, if (o.marcado) ctx.col(.accent) else ctx.col(.faint), if (reto) 0 else 5, 1.3);
        if (o.marcado) pecas.visto(dl, cx, cy, 0.7, ctx.col(.accent_text));
    } else if (o.on or o.espera) {
        d.rect(dl, o.canto, if (o.no_canto) ctx.col(.danger) else ctx.col(.text).alpha(0.12), if (reto) 0 else 6);
        pecas.icone(dl, if (o.on) .parar else .fechar, cx, cy, if (o.no_canto) d.Rgba.white else ctx.col(.text));
    } else if (o.hover and !o.levado and !arrastando) {
        if (o.no_canto) d.rect(dl, o.canto, ctx.col(.text).alpha(0.12), if (reto) 0 else 6);
        pecas.icone(dl, .pontos, cx, cy, ctx.col(if (o.no_canto) .text else .muted));
    } else if (snd.favorite) icons.star(dl, cx, cy, 5.5, ctx.col(.accent).alpha(0.9 * fade).u(), true);

    var kb: [32]u8 = undefined;
    const atalho = if (snd.key) |cb| cb.format(&kb) else "";
    var tb: [48]u8 = undefined;
    const tempo = textoTempo(&tb, snd, prog, o.espera);
    const cor_tempo = if (o.on or o.espera) ctx.col(.text) else ctx.col(.faint);
    const f = ctx.ui.get(.semibold);
    if (o.lista) {
        // Da direita para a esquerda: o atalho, quanto dura e a pasta; o nome no que sobra.
        var fim = o.canto.x - 10;
        if (atalho.len > 0) fim = tecla(ctx, dl, fim, r.y + r.h / 2, atalho, 120, fade) - 12;
        const tw = d.width(ctx.ui.get(.regular), 12, tempo);
        d.text(dl, ctx.ui.get(.regular), 12, fim - tw, d.centerY(r, 12), cor_tempo.alpha(fade), tempo);
        fim -= @max(tw, 34) + 14;
        const nx = sr.right() + 10;
        const nw = d.textClipped(dl, f, 13, nx, d.centerY(r, 13), ctx.col(.text).alpha(fade), snd.name(), @max(fim - nx, 20));
        var x = nx + nw + 10;
        if (snd.loop) {
            icons.repetir(dl, x + 6, r.y + r.h / 2, 5, ctx.col(.accent).alpha(fade).u());
            x += 20;
        }
        if (snd.cat_len > 0 and secao != .pasta and fim - x > 50)
            _ = d.textClipped(dl, ctx.ui.get(.regular), 12, x, d.centerY(r, 12), ctx.col(.faint), snd.cat(), fim - x);
        return;
    }
    const nx = sr.right() + 9;
    const nw = @max((if (marcando or o.on or o.espera or o.hover or snd.favorite) o.canto.x - 4 else r.right() - 9) - nx, 20);
    // O nome em até duas linhas, no meio da altura do selo (uma palavra só não quebra).
    const linhas = if (d.width(f, 13, snd.name()) > nw and std.mem.indexOfScalar(u8, snd.name(), ' ') != null) @as(f32, 2) else 1;
    _ = @import("inbox.zig").wrapText(dl, f, 13, nx, sr.y + (sr.h - linhas * d.fontPx(13) * 1.3) / 2, nw, snd.name(), 2, ctx.col(.text).alpha(fade));
    const by = r.bottom() - 15;
    var fim = r.right() - 9;
    if (atalho.len > 0) fim = tecla(ctx, dl, fim, by, atalho, r.w * 0.55, fade) - 6;
    if (snd.loop) {
        icons.repetir(dl, fim - 7, by, 5, ctx.col(if (o.on) .accent else .muted).alpha(fade).u());
        fim -= 18;
    }
    _ = d.textClipped(dl, ctx.ui.get(.regular), 11.5, r.x + 10, d.centerY(.{ .x = 0, .y = by - 9, .w = 0, .h = 18 }, 11.5), cor_tempo.alpha(fade), tempo, @max(fim - r.x - 10, 0));
}

/// "0:07", tocando "0:03 / 0:07", ou "na fila". O tempo é o de relógio: a 2x, 8 s são 4 s.
fn textoTempo(buf: []u8, snd: *const mesa.Sound, prog: ?f32, espera: bool) []const u8 {
    if (espera) return i18n.tr("na fila", "queued");
    const ms = estado.msRelogio(snd.tocaMs(), ui.fx_pitch);
    if (ms == 0) return "";
    var b1: [16]u8 = undefined;
    var b2: [16]u8 = undefined;
    const total = pecas.duracao(&b1, ms);
    if (prog) |p| return std.fmt.bufPrint(buf, "{s} / {s}", .{ pecas.duracao(&b2, @intFromFloat(p * @as(f32, @floatFromInt(ms)))), total }) catch "";
    return std.fmt.bufPrint(buf, "{s}", .{total}) catch "";
}

/// O atalho numa teclinha que termina em `fim`. Devolve onde ela começa.
fn tecla(ctx: *d.Ctx, dl: *c.ImDrawList, fim: f32, cy: f32, s: []const u8, max_w: f32, fade: f32) f32 {
    const f = ctx.ui.get(.medium);
    const w = @min(d.width(f, 10.5, s) + 10, max_w);
    const r: d.Rect = .{ .x = fim - w, .y = cy - 9, .w = w, .h = 18 };
    d.rect(dl, r, ctx.col(.text).alpha(0.06), @min(ctx.th.radius, 5));
    d.border(dl, r, ctx.col(.border), @min(ctx.th.radius, 5), 1);
    _ = d.textClipped(dl, f, 10.5, r.x + 5, d.centerY(r, 10.5), ctx.col(.muted).alpha(fade), s, r.w - 9);
    return r.x;
}

// --- Os menus ---------------------------------------------------------------------------------

fn abrirMenu(ctx: *d.Ctx, id: u8, em: d.Rect) void {
    _ = ctx;
    ui.painel.menu = id;
    menu_em = em;
    menu_pastas = false;
    dropdown.toggle(@intFromPtr(&dd_som));
}

const menu_h: f32 = 30;

fn linhaMenu(ctx: *d.Ctx, dd: *dropdown.Panel, marca: []const u8, label: []const u8, on: bool, perigo: bool) bool {
    const row = dd.row(menu_h, false);
    qa.mark(row.rect, "{s}", .{marca});
    _ = d.textClipped(dd.dl, ctx.ui.get(.medium), 13, row.rect.x + 10, d.centerY(row.rect, 13), ctx.col(if (perigo) .danger else .text), label, row.rect.w - 40);
    if (on) pecas.visto(dd.dl, row.rect.right() - 16, row.rect.y + menu_h / 2, 0.8, ctx.col(.accent));
    return row.hit.clicked;
}

fn menuSom(ctx: *d.Ctx) void {
    const id = ui.painel.menu orelse return;
    const cfg = &ui.cfg;
    const i = cfg.indexOf(id) orelse return;
    const snd = &cfg.sounds[i];
    const ativo = mesa_audio.playingMask().orWith(mesa_audio.filaMask()).has(id);
    const n: usize = if (menu_pastas) cfg.n_pastas + 2 else @as(usize, 7) + @intFromBool(ativo);
    if (dropdown.begin(ctx, @intFromPtr(&dd_som), menu_em, 216, @as(f32, @floatFromInt(n)) * menu_h)) |aberto| {
        var dd = aberto;
        defer dd.end();
        if (menu_pastas) {
            if (linhaMenu(ctx, &dd, "soundboard-ctx-back", i18n.tr("← Voltar", "← Back"), false, false)) menu_pastas = false;
            var um: mesa.Mask = .{};
            um.set(id);
            if (listaPastas(ctx, &dd, snd.cat())) |escolha| {
                cfg.porNaPasta(um, escolha.pasta);
                dropdown.close();
            }
            return;
        }
        if (linhaMenu(ctx, &dd, "soundboard-ctx-preview", i18n.tr("Ouvir só pra mim", "Preview (only you)"), false, false)) {
            ui.playUiEx(ctx, i, true);
            dropdown.close();
        }
        if (ativo and linhaMenu(ctx, &dd, "soundboard-ctx-stop", i18n.tr("Parar", "Stop"), false, false)) {
            ui.pararSom(id);
            dropdown.close();
        }
        if (linhaMenu(ctx, &dd, "soundboard-ctx-edit", i18n.tr("Editar som…", "Edit sound…"), false, false)) {
            editor.abrir(id);
            dropdown.close();
        }
        if (linhaMenu(ctx, &dd, "soundboard-ctx-fav", i18n.tr("Favorito", "Favorite"), snd.favorite, false)) {
            snd.favorite = !snd.favorite;
            cfg.dirty = true;
            dropdown.close();
        }
        if (linhaMenu(ctx, &dd, "soundboard-ctx-loop", i18n.tr("Repetir (Loop)", "Loop"), snd.loop, false)) {
            snd.loop = !snd.loop;
            cfg.dirty = true;
            dropdown.close();
        }
        if (linhaMenu(ctx, &dd, "soundboard-ctx-move", i18n.tr("Mover para a pasta…", "Move to folder…"), false, false)) menu_pastas = true;
        if (linhaMenu(ctx, &dd, "soundboard-ctx-select", i18n.tr("Marcar", "Select"), false, false)) {
            marcando = true;
            marcados.set(id);
            dropdown.close();
        }
        if (linhaMenu(ctx, &dd, "soundboard-ctx-remove", i18n.tr("Remover som", "Remove sound"), false, true)) {
            marcados.clear(id);
            ui.remove(i);
            ui.painel.menu = null;
            dropdown.close();
        }
    }
}

const Escolha = struct { pasta: ?usize };

/// "Sem pasta" e cada pasta. Devolve a que foi clicada.
fn listaPastas(ctx: *d.Ctx, dd: *dropdown.Panel, atual: []const u8) ?Escolha {
    var out: ?Escolha = null;
    if (linhaMenu(ctx, dd, "soundboard-move:none", i18n.tr("Sem pasta", "No folder"), atual.len == 0, false)) out = .{ .pasta = null };
    const agora = ui.cfg.acharPasta(atual);
    for (ui.cfg.listaPastas(), 0..) |*p, k| {
        var mb: [32]u8 = undefined;
        const row_y = dd.y;
        if (linhaMenu(ctx, dd, std.fmt.bufPrint(&mb, "soundboard-move:{d}", .{k}) catch "", p.nome(), agora != null and agora.? == k, false)) out = .{ .pasta = k };
        if (p.cor != 0) d.rect(dd.dl, .{ .x = dd.x + 2, .y = row_y + 8, .w = 3, .h = menu_h - 16 }, d.Rgba.hex(p.cor), 1.5);
    }
    return out;
}

fn menuPasta(ctx: *d.Ctx) void {
    const cfg = &ui.cfg;
    if (menu_pasta >= cfg.n_pastas) return;
    if (dropdown.begin(ctx, @intFromPtr(&dd_pasta), menu_em, 226, 36 + 5 * menu_h)) |aberto| {
        var dd = aberto;
        defer dd.end();
        const p = &cfg.pastas[menu_pasta];
        // As cores numa fileira.
        const passo = dd.w / @as(f32, pecas.cores.len);
        for (pecas.cores, 0..) |cor, k| {
            const sr: d.Rect = .{ .x = dd.x + passo * @as(f32, @floatFromInt(k)) + (passo - 18) / 2, .y = dd.y + 8, .w = 18, .h = 18 };
            qa.mark(sr, "soundboard-folder-color:{d}", .{k});
            if (amostra(ctx, dd.dl, id_panel + 0x90 + k, sr, cor, p.cor == cor)) {
                p.cor = cor;
                cfg.dirty = true;
            }
        }
        dd.y += 36;
        if (linhaMenu(ctx, &dd, "soundboard-folder-random", i18n.tr("Tocar um ao acaso", "Play one at random"), false, false)) {
            var buf: [mesa.max_sounds]usize = undefined;
            sortear(ctx, buf[0..estado.visiveis(cfg, .pasta, menu_pasta, "", &buf)]);
            dropdown.close();
        }
        if (linhaMenu(ctx, &dd, "soundboard-folder-rename", i18n.tr("Renomear…", "Rename…"), false, false)) {
            nomear(menu_pasta, p.nome());
            dropdown.close();
        }
        for ([_]bool{ true, false }) |sobe| {
            if (linhaMenu(ctx, &dd, if (sobe) "soundboard-folder-up" else "soundboard-folder-down", if (sobe) i18n.tr("Subir", "Move up") else i18n.tr("Descer", "Move down"), false, false)) {
                const j = if (sobe) menu_pasta -| 1 else @min(menu_pasta + 1, cfg.n_pastas - 1);
                std.mem.swap(mesa.Pasta, &cfg.pastas[menu_pasta], &cfg.pastas[j]);
                if (secao == .pasta) pasta = if (pasta == menu_pasta) j else if (pasta == j) menu_pasta else pasta;
                menu_pasta = j;
                cfg.dirty = true;
                dropdown.close();
            }
        }
        if (linhaMenu(ctx, &dd, "soundboard-folder-remove", i18n.tr("Desfazer a pasta (os sons ficam)", "Remove folder (keeps the sounds)"), false, true)) {
            if (secao == .pasta) {
                if (pasta == menu_pasta) secao = .todos else if (pasta > menu_pasta) pasta -= 1;
            }
            cfg.removerPasta(menu_pasta);
            dropdown.close();
        }
    }
}

/// Um quadradinho de cor para escolher (0 = nenhuma, com o risco).
pub fn amostra(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, r: d.Rect, cor: u32, on: bool) bool {
    const hb = d.hit(ctx, id, r);
    const rad = if (ctx.th.radius < 1) 0 else r.w * 0.3;
    if (cor == 0) {
        d.rect(dl, r, ctx.col(.rail), rad);
        d.line(dl, r.x + 4, r.bottom() - 4, r.right() - 4, r.y + 4, ctx.col(.muted), 1.5);
        d.border(dl, r, ctx.col(.border), rad, 1);
    } else d.rect(dl, r, d.Rgba.hex(cor), rad);
    if (on or hb.hovered) d.border(dl, .{ .x = r.x - 2.5, .y = r.y - 2.5, .w = r.w + 5, .h = r.h + 5 }, ctx.col(if (on) .text else .faint), rad + 2, 1.5);
    return hb.clicked;
}

// --- O rodapé --------------------------------------------------------------------------------

fn rodape(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, caixa: d.Rect, largo: bool) void {
    const s = &ctx.st.settings;
    _ = moldura.rodape(ctx, dl, caixa, r.h);
    const x = r.x + pad;
    const w = r.w - 2 * pad;
    const y1 = r.y + 9;
    if (marcando) marcadosBarra(ctx, dl, .{ .x = x, .y = y1, .w = w, .h = 32 }) else tocandoBarra(ctx, dl, .{ .x = x, .y = y1, .w = w, .h = 32 });

    const y2 = y1 + 40;
    const h: f32 = 32;
    const ops = [_]pecas.Opcao{
        .{ .label = i18n.tr("Corta", "Cut"), .dica = i18n.tr("Um som novo corta o que está tocando", "A new sound cuts the one playing"), .marca = "soundboard-cut" },
        .{ .label = i18n.tr("Junta", "Mix"), .dica = i18n.tr("Um som novo toca junto com os outros (até 8)", "A new sound plays along with the others (up to 8)"), .marca = "soundboard-overlap" },
        .{ .label = i18n.tr("Fila", "Queue"), .dica = i18n.tr("Um som novo espera o que toca acabar", "A new sound waits for the one playing to finish"), .marca = "soundboard-queue" },
    };
    const modo: usize = if (s.soundboard_queue) 2 else if (s.soundboard_overlap) 1 else 0;
    var bx = x;
    const seg_w = pecas.larguraSegmentos(ctx, &ops);
    if (pecas.segmentos(ctx, dl, id_panel + 0x40, .{ .x = bx, .y = y2, .w = seg_w, .h = h }, &ops, modo)) |m| {
        s.soundboard_queue = m == 2;
        s.soundboard_overlap = m == 1;
        ctx.act(.save_settings);
    }
    bx += seg_w + 8;
    // A velocidade de tudo, na hora.
    var vb: [16]u8 = undefined;
    const vel = estado.rotuloVelocidade(&vb, ui.fx_pitch);
    const vel_r: d.Rect = .{ .x = bx, .y = y2, .w = @max(d.width(ctx.ui.get(.medium), 12, vel) + 20, 42), .h = h };
    const vkey = @intFromPtr(&dd_vel);
    qa.mark(vel_r, "soundboard-fx", .{});
    const vh = pecas.chip(ctx, dl, id_panel + 0x44, vel_r, vel, ui.fx_pitch != 100 or dropdown.isOpen(vkey));
    d.tip(ctx, vel_r, i18n.tr("Velocidade de tudo o que toca", "Speed of everything that plays"), vh.hovered and !dropdown.anyOpen());
    if (vh.clicked) dropdown.toggle(vkey);
    velocidade(ctx, vkey, vel_r);
    bx = vel_r.right() + 8;

    // Os dois volumes: o microfone (o que os outros ouvem) e o fone (o que você ouve).
    const vx = if (largo) bx + 6 else x;
    const vy = if (largo) y2 else y2 + 38;
    const metade = (r.right() - pad - vx - 14) / 2;
    volumeBarra(ctx, dl, .{ .x = vx, .y = vy, .w = metade, .h = h }, .microfone, &s.soundboard_volume, null, "soundboard-vol-call", 0);
    volumeBarra(ctx, dl, .{ .x = vx + metade + 14, .y = vy, .w = metade, .h = h }, .fone, &s.soundboard_monitor_volume, &s.soundboard_monitor, "soundboard-vol-me", 1);
    if (volume_mudou and !c.ImGui_IsMouseDown(0)) {
        volume_mudou = false;
        ctx.act(.save_settings);
    }
}

fn velocidade(ctx: *d.Ctx, key: usize, em: d.Rect) void {
    if (dropdown.begin(ctx, key, em, 250, 78)) |aberto| {
        var dd = aberto;
        defer dd.end();
        var b: [48]u8 = undefined;
        d.text(dd.dl, ctx.ui.get(.medium), 12, dd.x + 8, dd.y + 6, ctx.col(.muted), i18n.fmt(&b, "Velocidade e tom: {d}%", "Speed and pitch: {d}%", .{ui.fx_pitch}));
        const tr: d.Rect = .{ .x = dd.x + 14, .y = dd.y + 32, .w = dd.w - 28, .h = 5 };
        const v0 = @as(f32, @floatFromInt(ui.fx_pitch -| 50)) / 150;
        if (pecas.barra(ctx, dd.dl, id_panel + 0x45, tr, v0, .{ .marca = "soundboard-pitch", .meio = 1.0 / 3.0, .passo = 0.0667 })) |v| ui.fx_pitch = @intFromFloat(@round(50 + v * 150));
        const pre = [_]struct { v: u16, l: []const u8 }{ .{ .v = 70, .l = "0.7x" }, .{ .v = 100, .l = "1x" }, .{ .v = 150, .l = "1.5x" }, .{ .v = 200, .l = "2x" } };
        const cw = (dd.w - 16 - 18) / 4;
        for (pre, 0..) |p, k| {
            const cr: d.Rect = .{ .x = dd.x + 8 + @as(f32, @floatFromInt(k)) * (cw + 6), .y = dd.y + 50, .w = cw, .h = 24 };
            if (pecas.chip(ctx, dd.dl, id_panel + 0x46 + k, cr, p.l, ui.fx_pitch == p.v).clicked) ui.fx_pitch = p.v;
        }
        dd.y += 78;
    }
}

/// O ícone (clique: mudo, ou, no fone, o "ouvir também"), a barra e o número.
fn volumeBarra(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, ic: pecas.Icone, v: *u8, liga: ?*bool, marca: []const u8, k: usize) void {
    const ouvir = liga != null;
    const apagado = if (liga) |l| !l.* and ctx.st.voice != null else v.* == 0;
    const br: d.Rect = .{ .x = r.x, .y = r.y + 2, .w = 28, .h = 28 };
    const dica = if (!ouvir)
        i18n.tr("Volume na call: o que os outros ouvem", "Volume in the call: what others hear")
    else if (liga.?.*)
        i18n.tr("Volume para você. Clique para não ouvir na call", "Volume for you. Click to not hear them in a call")
    else
        i18n.tr("Numa call, você não ouve os sons. Clique para ouvir", "In a call, you don't hear the sounds. Click to hear them");
    if (pecas.botaoIcone(ctx, dl, id_panel + 0x50 + k * 2, br, ic, false, dica, if (ouvir) "soundboard-monitor" else "soundboard-volume")) {
        if (liga) |l| l.* = !l.* else v.* = if (v.* == 0) 100 else 0;
        ctx.act(.save_settings);
    }
    if (apagado or (ouvir and !liga.?.*)) d.line(dl, br.x + 7, br.bottom() - 7, br.right() - 7, br.y + 7, ctx.col(.danger), 1.8);
    const f = ctx.ui.get(.semibold);
    const pw = d.width(f, 12, "100%");
    const tr: d.Rect = .{ .x = br.right() + 12, .y = r.y + r.h / 2 - 2.5, .w = @max(r.right() - pw - 12 - br.right() - 12, 24), .h = 5 };
    if (pecas.barra(ctx, dl, id_panel + 0x51 + k * 2, tr, @as(f32, @floatFromInt(v.*)) / 100, .{ .marca = marca, .apagada = apagado })) |n| {
        v.* = @intFromFloat(@round(n * 100));
        volume_mudou = true;
    }
    var b: [8]u8 = undefined;
    const t = std.fmt.bufPrint(&b, "{d}%", .{v.*}) catch "";
    d.text(dl, f, 12, r.right() - d.width(f, 12, t), d.centerY(r, 12), ctx.col(if (apagado) .faint else .text), t);
}

/// O que toca e o que espera, cada um com quanto já foi e o seu parar; na ponta, parar tudo.
fn tocandoBarra(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) void {
    const tocando = mesa_audio.playingMask();
    const fila = mesa_audio.filaMask();
    const algo = tocando.any() or fila.any();
    const stop_l = i18n.tr("Parar tudo", "Stop all");
    const sw = moldura.larguraBotao(ctx, stop_l);
    const stop_r: d.Rect = .{ .x = r.right() - sw, .y = r.y, .w = sw, .h = r.h };
    qa.mark(stop_r, "soundboard-stop", .{});
    if (secao == .internet) qa.mark(stop_r, "soundboard-find-stop", .{});
    // Vermelho enquanto algo toca.
    if (moldura.botao(ctx, dl, id_panel + 0x5F, stop_r, stop_l, if (algo) .perigo else .secundario, true)) ui.stopAll();

    var x = r.x;
    const fim = stop_r.x - 10;
    if (!algo) {
        _ = d.textClipped(dl, ctx.ui.get(.regular), 12.5, x, d.centerY(r, 12.5), ctx.col(.faint), i18n.tr("Nada tocando agora", "Nothing playing right now"), fim - x);
        return;
    }
    const n = @popCount(tocando.lo) + @popCount(tocando.hi) + @popCount(fila.lo) + @popCount(fila.hi);
    const cabem: f32 = @max(@floor((fim - x + 6) / 126), 1);
    const w = std.math.clamp((fim - x + 6) / @min(@as(f32, @floatFromInt(n)), cabem) - 6, 60, 200);
    var fora: usize = 0;
    for ([_]bool{ false, true }) |espera| {
        const m = if (espera) fila else tocando;
        for (0..mesa.max_slots) |slot| {
            if (!m.has(slot)) continue;
            if (x + w > fim + 1) {
                fora += 1;
                continue;
            }
            tocandoItem(ctx, dl, .{ .x = x, .y = r.y, .w = w, .h = r.h }, slot, espera);
            x += w + 6;
        }
    }
    if (fora > 0) {
        var b: [12]u8 = undefined;
        const t = std.fmt.bufPrint(&b, "+{d}", .{fora}) catch "";
        if (fim - x > 20) d.text(dl, ctx.ui.get(.semibold), 12, x, d.centerY(r, 12), ctx.col(.muted), t);
    }
}

fn tocandoItem(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, slot: usize, espera: bool) void {
    const snd: ?*const mesa.Sound = if (slot < mesa.max_sounds) (if (ui.cfg.indexOf(@intCast(slot))) |i| &ui.cfg.sounds[i] else null) else null;
    const cor = if (snd) |s| corDo(ctx, s) else ctx.col(.accent);
    const rad = @min(ctx.th.radius, 8);
    qa.mark(r, "soundboard-now:{d}", .{slot});
    d.rect(dl, r, ctx.col(.text).alpha(0.05), rad);
    if (!espera) if (mesa_audio.progressoDe(slot)) |p| {
        c.ImDrawList_PushClipRect(dl, d.v(r.x, r.y), d.v(r.x + r.w * p, r.bottom()), true);
        d.rect(dl, r, cor.alpha(0.28), rad);
        c.ImDrawList_PopClipRect(dl);
    };
    d.border(dl, r, if (espera) ctx.col(.border) else cor.alpha(0.7), rad, 1);
    const xr: d.Rect = .{ .x = r.right() - 26, .y = r.y + (r.h - 22) / 2, .w = 22, .h = 22 };
    const hb = d.hit(ctx, id_panel + 0x380 + slot, xr);
    qa.mark(xr, "soundboard-now-stop:{d}", .{slot});
    if (hb.hovered) d.rect(dl, xr, ctx.col(.danger), @min(ctx.th.radius, 6));
    pecas.icone(dl, if (espera) .fechar else .parar, xr.x + 11, xr.y + 11, if (hb.hovered) d.Rgba.white else ctx.col(.muted));
    d.tip(ctx, xr, if (espera) i18n.tr("Tirar da fila", "Remove from the queue") else i18n.tr("Parar este som", "Stop this sound"), hb.hovered);
    var x = r.x + 10;
    if (snd) |s| if (s.emoji_len > 0) {
        const g = @import("emoji_picker.zig").drawable(s.emoji());
        _ = @import("emoji_picker.zig").drawCentered(dl, ctx.ui.get(.regular), g.slice(), 15, .{ .x = r.x + 7, .y = r.y + 7, .w = 18, .h = 18 }, d.Rgba.white);
        x += 20;
    };
    const nome = if (snd) |s| s.name() else if (slot == mesa_audio.previa_slot) i18n.tr("Prévia (só você)", "Preview (only you)") else ui.nomeBusca();
    const pre = if (espera) i18n.tr("na fila", "queued") else "";
    var nw = xr.x - 4 - x;
    if (espera and nw > 90) {
        const pw = d.width(ctx.ui.get(.regular), 11, pre);
        d.text(dl, ctx.ui.get(.regular), 11, xr.x - 4 - pw, d.centerY(r, 11), ctx.col(.faint), pre);
        nw -= pw + 6;
    }
    _ = d.textClipped(dl, ctx.ui.get(.medium), 12.5, x, d.centerY(r, 12.5), ctx.col(if (espera) .muted else .text), nome, nw);
    if (hb.clicked) {
        if (slot == mesa_audio.previa_slot) mesa_audio.pararPrevia() else ui.pararSom(@intCast(slot));
    }
}

/// Com sons marcados: mover, favoritar, o volume de todos e apagar.
fn marcadosBarra(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) void {
    const cfg = &ui.cfg;
    // Um som que saiu da mesa sai dos marcados.
    var vivos: mesa.Mask = .{};
    var n: usize = 0;
    var soma: usize = 0;
    var todos_fav = true;
    for (cfg.constSlice()) |*s| if (marcados.has(s.id)) {
        vivos.set(s.id);
        n += 1;
        soma += s.volume;
        todos_fav = todos_fav and s.favorite;
    };
    marcados = vivos;
    var x = r.x;
    if (pecas.botaoIcone(ctx, dl, id_sel, .{ .x = x, .y = r.y, .w = 32, .h = r.h }, .fechar, false, i18n.tr("Desmarcar (Esc)", "Clear selection (Esc)"), "soundboard-select-close")) return desmarcar();
    x += 40;
    var nb: [48]u8 = undefined;
    const t = if (n == 0) i18n.tr("Clique nos sons", "Click the sounds") else i18n.plural(&nb, n, "{d} marcado", "{d} marcados", "{d} selected", "{d} selected", .{n});
    const tw = d.width(ctx.ui.get(.semibold), 12.5, t);
    d.text(dl, ctx.ui.get(.semibold), 12.5, x, d.centerY(r, 12.5), ctx.col(if (n == 0) .faint else .text), t);
    x += tw + 14;
    if (n == 0) return;

    // Apagar pede um segundo clique: vários de uma vez não têm volta.
    const pede = confirmar_ms != 0 and ctx.now_ms - confirmar_ms < 4000;
    if (pede) anim.at(confirmar_ms + 4000);
    const del_l = if (pede) i18n.tr("Apagar mesmo?", "Really delete?") else i18n.tr("Apagar", "Delete");
    const dw = moldura.larguraBotao(ctx, del_l);
    const del_r: d.Rect = .{ .x = r.right() - dw, .y = r.y, .w = dw, .h = r.h };
    qa.mark(del_r, "soundboard-select-delete", .{});
    if (moldura.botao(ctx, dl, id_sel + 1, del_r, del_l, if (pede) .perigo else .secundario, true)) {
        if (!pede) {
            confirmar_ms = ctx.now_ms;
        } else {
            var i = cfg.n;
            while (i > 0) {
                i -= 1;
                if (marcados.has(cfg.sounds[i].id)) ui.remove(i);
            }
            return desmarcar();
        }
    }
    const fim = del_r.x - 8;
    const mv_l = i18n.tr("Mover para…", "Move to…");
    const mv_r: d.Rect = .{ .x = x, .y = r.y + 2, .w = @min(pecas.larguraChip(ctx, mv_l), fim - x), .h = r.h - 4 };
    if (mv_r.w < 40) return;
    qa.mark(mv_r, "soundboard-select-move", .{});
    const mkey = @intFromPtr(&dd_mover);
    if (pecas.chip(ctx, dl, id_sel + 2, mv_r, mv_l, dropdown.isOpen(mkey)).clicked) dropdown.toggle(mkey);
    if (dropdown.begin(ctx, mkey, mv_r, 210, @as(f32, @floatFromInt(cfg.n_pastas + 1)) * menu_h)) |aberto| {
        var dd = aberto;
        defer dd.end();
        // Nenhuma ganha o sinal: os marcados podem ser de pastas diferentes.
        if (listaPastas(ctx, &dd, "\x01")) |e| {
            cfg.porNaPasta(marcados, e.pasta);
            dropdown.close();
        }
    }
    x = mv_r.right() + 6;
    const fr: d.Rect = .{ .x = x, .y = r.y + 1, .w = 30, .h = 30 };
    if (fr.right() > fim) return;
    const fh = d.hit(ctx, id_sel + 3, fr);
    qa.mark(fr, "soundboard-select-fav", .{});
    if (fh.hovered) d.rect(dl, fr, ctx.col(.hover), @min(ctx.th.radius, 8));
    icons.star(dl, fr.x + 15, fr.y + 15, 7, ctx.col(if (todos_fav) .accent else .muted).u(), todos_fav);
    d.tip(ctx, fr, if (todos_fav) i18n.tr("Tirar dos favoritos", "Unfavorite") else i18n.tr("Pôr nos favoritos", "Add to favorites"), fh.hovered);
    if (fh.clicked) {
        for (cfg.slice()) |*s| if (marcados.has(s.id)) {
            s.favorite = !todos_fav;
        };
        cfg.dirty = true;
    }
    x = fr.right() + 10;
    if (fim - x < 130) return;
    // O volume de todos os marcados: mostra a média e põe o mesmo em cada um.
    const media: f32 = @floatFromInt(soma / n);
    pecas.icone(dl, .falante, x + 8, r.y + r.h / 2, ctx.col(.muted));
    const pw = d.width(ctx.ui.get(.semibold), 12, "200%");
    const tr: d.Rect = .{ .x = x + 28, .y = r.y + r.h / 2 - 2.5, .w = @min(fim - x - 28 - pw - 14, 220), .h = 5 };
    if (pecas.barra(ctx, dl, id_sel + 4, tr, media / 200, .{ .marca = "soundboard-select-volume", .meio = 0.5, .passo = 0.025 })) |k| {
        for (cfg.slice()) |*s| if (marcados.has(s.id)) {
            s.volume = @intFromFloat(@round(k * 200));
        };
        cfg.dirty = true;
    }
    var vb: [8]u8 = undefined;
    d.text(dl, ctx.ui.get(.semibold), 12, tr.right() + 12, d.centerY(r, 12), ctx.col(.text), std.fmt.bufPrint(&vb, "{d:.0}%", .{media}) catch "");
}

/// Um arquivo por cima do painel: onde soltar, e em qual pasta ele entra.
fn soltarAqui(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) void {
    if (sobre_ms == 0 or ctx.now_ms - sobre_ms > 400) return;
    anim.at(sobre_ms + 401);
    const rad = moldura.raio(ctx, .dialogo);
    d.rect(dl, r, ctx.col(.overlay).alpha(0.88), rad);
    d.border(dl, .{ .x = r.x + 10, .y = r.y + 10, .w = r.w - 20, .h = r.h - 20 }, ctx.col(.accent), @max(rad - 4, 0), 2);
    var b: [96]u8 = undefined;
    const em = pastaAberta();
    _ = moldura.vazio(ctx, dl, r, .{
        .icone = .mesa,
        .titulo = if (em.len > 0) i18n.fmt(&b, "Solte para pôr em \"{s}\"", "Drop to add to \"{s}\"", .{em}) else i18n.tr("Solte para pôr na mesa", "Drop to add to the soundboard"),
        .texto = i18n.tr("WAV, MP3 ou Ogg Opus, até 10 MB e 60 s cada um.", "WAV, MP3 or Ogg Opus, up to 10 MB and 60 s each."),
    });
}

comptime {
    // Os ids dos cartões (4 por som) e os do que toca não encostam nos vizinhos.
    std.debug.assert(id_som + mesa.max_sounds * 4 <= id_sel);
    std.debug.assert(id_panel + 0x380 + mesa.max_slots <= id_panel + 0x400);
    std.debug.assert(id_pasta + mesa.max_pastas <= id_som);
}
