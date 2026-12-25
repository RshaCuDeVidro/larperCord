//! Tempo de fala (core/tempo_fala.zig, app_tempo_fala.zig): o cartão com o resumo quando
//! saímos da call ("Call 47 min", e cada um com a barra e o tempo, de quem falou mais
//! para quem falou menos), e o mesmo, ao vivo, no botão da barra da call
//! (ui/call_grid.zig). Só na memória; o cartão some no X, numa call nova ou depois de
//! 2 minutos, e espera embaixo enquanto um menu ou uma janela está aberta.
//! Configurações → Voz → Tempo de fala.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const popup = @import("popup.zig");
const inbox = @import("inbox.zig");
const core = @import("../core/tempo_fala.zig");
const Id = @import("../core/types.zig").Id;

/// "47 min", "1 h 05 min", "12 s".
pub fn duracaoText(buf: []u8, ms: i64) []const u8 {
    const p = core.partes(ms);
    // Sem sinal: com largura, o inteiro com sinal sai com "+" ("1 h +05 min").
    if (p.h > 0) return i18n.fmt(buf, "{d} h {d:0>2} min", "{d} h {d:0>2} min", .{ @as(u64, @intCast(p.h)), @as(u64, @intCast(p.min)) });
    if (p.min > 0) return i18n.fmt(buf, "{d} min", "{d} min", .{p.min});
    return i18n.fmt(buf, "{d} s", "{d} s", .{p.s});
}

const max_linhas = 8;
const row_h: f32 = 30;

/// A lista (quem falou, a barra e o tempo), desenhada em `dl` a partir de `y` (ou só
/// medida, com `dl` null). Devolve a altura.
fn lista(ctx: *d.Ctx, dl: ?*c.ImDrawList, t: *const core.Contagem, now: i64, x: f32, y: f32, wd: f32) f32 {
    var buf: [core.max_pessoas]core.Linha = undefined;
    const ls = t.ordenados(now, &buf);
    const fam = ctx.ui;
    if (ls.len == 0) {
        if (dl) |l| _ = d.textClipped(l, fam.get(.regular), 13, x, y + 6, ctx.col(.muted), i18n.tr("Ninguém falou ainda.", "Nobody has talked yet."), wd);
        return 28;
    }
    const shown = @min(ls.len, max_linhas);
    const top = ls[0].ms;
    const guild: Id = if (ctx.store.channel(t.canal)) |cs| cs.info.guild else 0;
    const name_w = @min(wd * 0.36, 150);
    const time_w: f32 = 70;
    const bar_x = x + name_w + 8;
    const bar_w = @max(wd - name_w - time_w - 16, 20);
    for (ls[0..shown], 0..) |ln, i| {
        const ry = y + @as(f32, @floatFromInt(i)) * row_h;
        const l = dl orelse continue;
        const me = ln.user == ctx.store.me;
        const name = if (me) i18n.tr("você", "you") else ctx.store.nameIn(guild, ln.user) orelse "?";
        const font = fam.get(if (me) .semibold else .medium);
        _ = d.textClipped(l, font, 13.5, x, ry + (row_h - d.fontPx(13.5)) / 2, ctx.col(.text), name, name_w);
        const k: f32 = if (top > 0) @as(f32, @floatFromInt(ln.ms)) / @as(f32, @floatFromInt(top)) else 0;
        const br: d.Rect = .{ .x = bar_x, .y = ry + row_h / 2 - 5, .w = bar_w, .h = 10 };
        d.rect(l, br, ctx.col(.rail).alpha(0.7), 5);
        d.rect(l, .{ .x = br.x, .y = br.y, .w = @max(br.w * k, 6), .h = br.h }, if (me) ctx.col(.accent) else ctx.col(.online), 5);
        var tb: [32]u8 = undefined;
        const tt = duracaoText(&tb, ln.ms);
        const tw = d.width(fam.get(.medium), 12.5, tt);
        d.text(l, fam.get(.medium), 12.5, x + wd - tw, ry + (row_h - d.fontPx(12.5)) / 2, ctx.col(.muted), tt);
        qa.mark(.{ .x = x, .y = ry, .w = wd, .h = row_h }, "talk-row:{d}", .{ln.user});
    }
    var h = @as(f32, @floatFromInt(shown)) * row_h;
    if (ls.len > shown) {
        if (dl) |l| {
            var mb: [48]u8 = undefined;
            _ = d.textClipped(l, fam.get(.regular), 12, x, y + h + 4, ctx.col(.faint), i18n.fmt(&mb, "e mais {d}", "and {d} more", .{ls.len - shown}), wd);
        }
        h += 22;
    }
    return h;
}

// --- O resumo ao sair -------------------------------------------------------------------

/// Quanto o cartão fica na tela (contando de quando apareceu), se ninguém fechar antes.
pub const resumo_ms: i64 = 2 * 60_000;

/// Tem outra coisa aberta por cima da tela (um menu, um popup, as Configurações, o
/// visualizador, uma janela, a chamada chegando): o cartão espera ela fechar, em vez de
/// ficar por cima dela.
fn encoberto(ctx: *const d.Ctx) bool {
    const st = ctx.st;
    return st.popup != .none or st.settings.open or st.viewer != null or st.palette.open or
        @import("search.zig").open or @import("interact.zig").anyOpen() or
        @import("servidor.zig").aberto or @import("permissoes_ver.zig").aberto or @import("zip_ver.zig").isOpen() or @import("ver_arquivo.zig").isOpen() or @import("codigo_imagem.zig").isOpen() or
        @import("chamada.zig").ring_channel != 0;
}

/// O cartão com o resumo da call que acabou, no canto de baixo à esquerda: some no X,
/// ao entrar em outra call ou `resumo_ms` depois de aparecer.
pub fn card(ctx: *d.Ctx) void {
    const st = ctx.st;
    if (!st.tempo_fala_resumo or ctx.pip) return;
    if (st.tempo_fala_resumo_ms != 0 and ctx.now_ms - st.tempo_fala_resumo_ms >= resumo_ms) {
        st.tempo_fala_resumo = false;
        return;
    }
    if (encoberto(ctx)) return;
    // O prazo conta de quando ele aparece de fato (na bandeja, ninguém viu ainda).
    if (st.tempo_fala_resumo_ms == 0) st.tempo_fala_resumo_ms = ctx.now_ms;
    anim.atClock(st.tempo_fala_resumo_ms + resumo_ms);
    const t = &st.tempo_fala_ultimo;
    const win = ctx.win;
    const fam = ctx.ui;
    const wd = @min(360, win.w - 24);
    const pad: f32 = 14;
    const now = t.fim_ms;
    const body_h = lista(ctx, null, t, now, 0, 0, wd - pad * 2);
    const ch = pad + 22 + 18 + 10 + body_h + pad;
    const k = anim.to(anim.id("tempo-fala-resumo", @intCast(@max(t.inicio_ms, 0))), 1, 16);
    const spot: d.Rect = .{ .x = win.x + 18, .y = @max(win.y + 60, win.bottom() - ch - 96), .w = wd, .h = ch };
    c.ImGui_SetNextWindowPos(d.v(spot.x - 20, spot.y - 20), 0);
    c.ImGui_SetNextWindowSize(d.v(spot.w + 40, spot.h + 40), 0);
    _ = c.ImGui_Begin("##tempo-fala-resumo", null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoBackground |
        c.ImGuiWindowFlags_NoSavedSettings | c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoScrollWithMouse | c.ImGuiWindowFlags_NoNav |
        c.ImGuiWindowFlags_NoFocusOnAppearing);
    defer c.ImGui_End();
    d.windowToFront();
    const dl = c.ImGui_GetWindowDrawList();
    const saved = ctx.dl;
    ctx.dl = dl;
    defer ctx.dl = saved;
    const radius = @max(ctx.th.radius + 4, 6);
    const box: d.Rect = .{ .x = spot.x, .y = spot.y + (1 - k) * 14, .w = spot.w, .h = spot.h };
    d.shadow(dl, box, radius, 22, ctx.col(.shadow).alpha(k));
    d.rect(dl, box, ctx.col(.overlay).mix(ctx.col(.elevated), 0.35).alpha(k), radius);
    d.border(dl, box, ctx.col(.online).alpha(0.5 * k), radius, 1);
    qa.mark(box, "talk-summary", .{});
    var tb: [64]u8 = undefined;
    var db: [32]u8 = undefined;
    const title = i18n.fmt(&tb, "Call de {s}", "Call {s}", .{duracaoText(&db, t.duracao(now))});
    _ = d.textClipped(dl, fam.get(.bold), 15, box.x + pad, box.y + pad, ctx.col(.text), title, box.w - pad * 2 - 30);
    _ = d.textClipped(dl, fam.get(.regular), 11.5, box.x + pad, box.y + pad + 22, ctx.col(.faint), i18n.tr("Tempo de fala de cada um · só neste computador", "Talk time per person · on this computer only"), box.w - pad * 2);
    // Fechar.
    const xr: d.Rect = .{ .x = box.right() - 36, .y = box.y + 8, .w = 28, .h = 28 };
    const xh = d.hit(ctx, 0x7A1F0, xr);
    qa.mark(xr, "talk-summary-close", .{});
    const xc = if (xh.hovered) ctx.col(.text) else ctx.col(.muted);
    d.line(dl, xr.x + 9, xr.y + 9, xr.x + 19, xr.y + 19, xc, 1.8);
    d.line(dl, xr.x + 19, xr.y + 9, xr.x + 9, xr.y + 19, xc, 1.8);
    if (xh.clicked) st.tempo_fala_resumo = false;
    _ = lista(ctx, dl, t, now, box.x + pad, box.y + pad + 22 + 18 + 10, box.w - pad * 2);
}

// --- Durante a call ---------------------------------------------------------------------

/// O botão da barra da call (o ícone de barras): abre a lista ao vivo. `r`: onde ele
/// fica. Só com a opção ligada e a contagem andando.
pub fn available(ctx: *const d.Ctx) bool {
    return ctx.st.settings.talk_time and ctx.st.tempo_fala.ativa() and !ctx.pip;
}

pub fn open(ctx: *d.Ctx, r: d.Rect) void {
    popup.abrirEm(ctx, .{ .tempo_fala = .{ .x = r.x + r.w / 2 - 170, .y = r.y } }, r);
}

/// O ícone: três barras de alturas diferentes.
pub fn icon(dl: *c.ImDrawList, cx: f32, cy: f32, col: d.Rgba) void {
    const hs = [_]f32{ 6, 12, 9 };
    for (hs, 0..) |h, i| {
        const x = cx - 6 + @as(f32, @floatFromInt(i)) * 5;
        d.rect(dl, .{ .x = x, .y = cy + 6 - h, .w = 3, .h = h }, col, 1);
    }
}

/// A lista ao vivo, num popup acima do botão. Redesenha a cada segundo só enquanto
/// está aberta (os tempos andam).
pub fn drawPopup(ctx: *d.Ctx, x: f32, y: f32) void {
    const t = &ctx.st.tempo_fala;
    if (!t.ativa() or !ctx.st.settings.talk_time) return popup.close(ctx);
    const moldura = @import("moldura.zig");
    const wd = @min(340, ctx.win.w - 24);
    const pad = moldura.pad;
    const now = ctx.now_ms;
    const body_h = lista(ctx, null, t, now, 0, 0, wd - pad * 2);
    const h = moldura.cab_h + 12 + body_h + pad;
    const r = popup.lugar(ctx, x, y - h - 8, wd, h, .{});
    const dl = popup.beginWindow("##tempo-fala", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    qa.mark(r, "talk-popup", .{});
    var tb: [64]u8 = undefined;
    var db: [32]u8 = undefined;
    const title = i18n.fmt(&tb, "Call de {s} até agora", "Call {s} so far", .{duracaoText(&db, t.duracao(now))});
    const top = moldura.dialogo(ctx, dl, r, .{ .icone = .tempo, .titulo = title, .sub = i18n.tr("Tempo de fala de cada um · só neste computador", "Talk time per person · on this computer only") });
    _ = lista(ctx, dl, t, now, r.x + pad, top.y, r.w - pad * 2);
    anim.every(1000);
}
