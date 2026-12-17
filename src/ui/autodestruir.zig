//! Mensagens que se apagam sozinhas (core/autodestruir.zig): "Apagar depois de…" e
//! "Cancelar autodestruição" no menu da nossa mensagem (com o submenu dos prazos), a
//! ampulheta com o tempo que falta na mensagem e o arquivo
//! (~/.config/larpercord/autodestruir-<conta>.json, com permissão 600, como o dos
//! lembretes). A opção da caixa para a próxima mensagem fica em ui/compose_opts.zig.
//! Configurações → Chat → Mensagens que se apagam.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const popup = @import("popup.zig");
const core = @import("../core/autodestruir.zig");
const Id = @import("../core/types.zig").Id;
const fsutil = @import("../platform/fsutil.zig");

/// Os ids do menu da mensagem (longe dos 200…231 das entradas dos plugins e dos
/// 170…199 de outras telas). No submenu dos prazos, cada prazo é 100 + o índice, e
/// "Outro tempo…" é o 120.
pub const id_apagar_depois: u8 = 232;
pub const id_cancelar: u8 = 233;
const id_outro: u8 = 120;

// --- Arquivo --------------------------------------------------------------------------

fn path(buf: []u8, owner: Id) ?[:0]const u8 {
    // O QA nunca mexe na configuração de verdade.
    if (qa.on()) return std.fmt.bufPrintSentinel(buf, "qa-out/autodestruir-{d}.json", .{owner}, 0) catch null;
    var nbuf: [48]u8 = undefined;
    return fsutil.configPath(buf, std.fmt.bufPrint(&nbuf, "autodestruir-{d}.json", .{owner}) catch return null);
}

/// Troca para a lista da conta que entrou. `read_file` false: começa vazia (QA e
/// prints, para serem reprodutíveis).
pub fn load(l: *core.Lista, gpa: std.mem.Allocator, owner: Id, read_file: bool) void {
    if (l.owner == owner) return;
    l.clear();
    l.owner = owner;
    if (!read_file) return;
    var buf: [512]u8 = undefined;
    const p = path(&buf, owner) orelse return;
    var size: usize = 0;
    const data = c.SDL_LoadFile(p.ptr, &size) orelse return;
    defer c.SDL_free(data);
    l.read(gpa, @as([*]const u8, @ptrCast(data))[0..size]) catch |err| {
        std.log.warn("autodestruir: não consegui ler {s} ({t})", .{ p, err });
        fsutil.keepBroken(p);
    };
}

/// Grava a lista (num arquivo temporário e depois troca). Vazia, grava vazia: a que
/// foi cancelada não volta na próxima abertura.
pub fn persist(l: *const core.Lista) void {
    if (l.owner == 0) return;
    const gpa = std.heap.c_allocator;
    var buf: [512]u8 = undefined;
    const p = path(&buf, l.owner) orelse return;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    l.write(gpa, &out) catch return;
    if (!fsutil.writePrivate(p, out.items)) std.log.warn("autodestruir: não consegui gravar {s}", .{p});
}

// --- Textos ---------------------------------------------------------------------------

/// Um prazo no idioma da interface, na maior unidade exata: "5 min", "1 h", "7 d".
pub fn duracaoText(buf: []u8, ms: i64) []const u8 {
    const r = core.partes(ms);
    return switch (r.unidade) {
        .min => i18n.fmt(buf, "{d} min", "{d} min", .{r.n}),
        .h => i18n.fmt(buf, "{d} h", "{d} h", .{r.n}),
        .d => i18n.fmt(buf, "{d} d", "{d} d", .{r.n}),
    };
}

/// Os prazos de Configurações → Recursos (vazio: os de sempre).
pub fn presets(ctx: *const d.Ctx, out: *[core.max_presets]i64) []const i64 {
    const n = core.lerPresets(ctx.st.settings.self_destruct_presets.slice(), out);
    return out[0..n];
}

/// "4 h", "12 min", "7 d".
pub fn restanteText(buf: []u8, left_ms: i64) []const u8 {
    const r = core.restante(left_ms);
    return switch (r.unidade) {
        .min => i18n.fmt(buf, "{d} min", "{d} min", .{r.n}),
        .h => i18n.fmt(buf, "{d} h", "{d} h", .{r.n}),
        .d => i18n.fmt(buf, "{d} d", "{d} d", .{r.n}),
    };
}

// --- Menu -----------------------------------------------------------------------------

/// As entradas do menu da mensagem `id` (só nossa, já enviada, com a opção ligada).
pub fn messageItems(ctx: *d.Ctx, id: Id, own: bool, items: []popup.Item) usize {
    if (!own or !ctx.st.settings.self_destruct or id == 0) return 0;
    var n: usize = 0;
    if (items.len == 0) return 0;
    const ja_marcada = ctx.st.autodestruir.find(id) != null;
    items[n] = if (ja_marcada)
        .{ .label = "Mudar o prazo para apagar…", .en = "Change Self-Destruct Time…", .id = id_apagar_depois, .sep = true, .grupo = .mais }
    else
        .{ .label = "Apagar depois de…", .en = "Delete After…", .id = id_apagar_depois, .sep = true, .grupo = .mais };
    n += 1;
    if (ja_marcada and n < items.len) {
        items[n] = .{ .label = "Cancelar autodestruição", .en = "Cancel Self-Destruct", .id = id_cancelar, .grupo = .mais };
        n += 1;
    }
    return n;
}

/// Os rótulos do submenu (o menu guarda só a fatia: o texto mora aqui).
var rotulos: [core.max_presets][24]u8 = undefined;

/// O submenu dos prazos (contados de agora, mesmo trocando um que já estava marcado) e
/// "Outro tempo…".
pub fn subItems(ctx: *const d.Ctx, items: []popup.Item) usize {
    var n: usize = 0;
    var pb: [core.max_presets]i64 = undefined;
    for (presets(ctx, &pb), 0..) |ms, i| {
        if (n == items.len) break;
        const t = duracaoText(&rotulos[i], ms);
        items[n] = .{ .label = t, .en = t, .id = @intCast(100 + i), .raw = true };
        n += 1;
    }
    if (n < items.len) {
        items[n] = .{ .label = "Outro tempo…", .en = "Custom Time…", .id = id_outro, .sep = true };
        n += 1;
    }
    return n;
}

/// Uma escolha do menu da mensagem ou do submenu (`sub`). true: era daqui.
pub fn choose(ctx: *d.Ctx, id: Id, item: u8, sub: bool, r: d.Rect) bool {
    if (sub) {
        var pb: [core.max_presets]i64 = undefined;
        const ps = presets(ctx, &pb);
        if (item == id_outro) abrirOutro(ctx, id, 0) else if (item >= 100 and item - 100 < ps.len) ctx.act(.{ .autodestruir = .{ .marcar = .{ .message = id, .ms = ps[item - 100] } } });
        return true;
    }
    switch (item) {
        // O submenu abre no mesmo lugar do menu.
        id_apagar_depois => ctx.st.popup = .{ .menu = .{ .kind = .autodestruir, .id = id, .x = r.x, .y = r.y } },
        id_cancelar => ctx.act(.{ .autodestruir = .{ .cancelar = id } }),
        else => return false,
    }
    return true;
}

// --- Na mensagem ----------------------------------------------------------------------

pub const Align = enum { left, right, center };

/// A ampulheta e o tempo que falta, em `x` (`.right`: o que desenha termina em `x`;
/// `.center`: centrado em `x`), centrada em `cy`. Devolve a largura (0 = a mensagem não
/// está marcada). `icon_only`: só a ampulheta (o tempo vai no balão do mouse). Marca o
/// redesenho para quando o texto mudar (no minuto, na hora ou no dia que ele mostra).
pub fn badge(ctx: *d.Ctx, dl: *c.ImDrawList, id: Id, x: f32, cy: f32, a: Align, icon_only: bool) f32 {
    const it = marked(ctx, id) orelse return 0;
    const left = it.due_ms - ctx.now_ms;
    var tb: [24]u8 = undefined;
    const t = restanteText(&tb, left);
    const font = ctx.ui.get(.medium);
    const fs: f32 = 11;
    const icon_w: f32 = 9;
    const wd = if (icon_only) icon_w else icon_w + 4 + d.width(font, fs, t);
    const x0 = switch (a) {
        .left => x,
        .right => x - wd,
        .center => x - wd / 2,
    };
    const col = ctx.col(.idle);
    hourglass(dl, x0 + icon_w / 2, cy, col);
    if (!icon_only) d.text(dl, font, fs, x0 + icon_w + 4, cy - d.fontPx(fs) / 2, col, t);
    const br: d.Rect = .{ .x = x0 - 2, .y = cy - 9, .w = wd + 4, .h = 18 };
    qa.mark(br, "autodestruir:{d}", .{id});
    if (ctx.hovering(br)) {
        var wb: [96]u8 = undefined;
        d.tip(ctx, br, i18n.fmt(&wb, "Esta mensagem se apaga sozinha em {s}", "This message deletes itself in {s}", .{t}), true);
    }
    anim.atClock(ctx.now_ms + core.proximaVirada(left));
    return wd;
}

/// A largura que `badge` ocuparia (0 = a mensagem não está marcada).
pub fn badgeWidth(ctx: *d.Ctx, id: Id) f32 {
    const it = marked(ctx, id) orelse return 0;
    var tb: [24]u8 = undefined;
    return 13 + d.width(ctx.ui.get(.medium), 11, restanteText(&tb, it.due_ms - ctx.now_ms));
}

fn marked(ctx: *const d.Ctx, id: Id) ?*const core.Item {
    if (id == 0 or ctx.st.autodestruir.items.items.len == 0) return null;
    return ctx.st.autodestruir.find(id);
}

/// Uma ampulheta de traços: dois triângulos encostados pela ponta, com as tampas.
pub fn hourglass(dl: *c.ImDrawList, cx: f32, cy: f32, col: d.Rgba) void {
    const hw: f32 = 3.5;
    const hh: f32 = 5;
    d.line(dl, cx - hw - 1, cy - hh, cx + hw + 1, cy - hh, col, 1.3);
    d.line(dl, cx - hw - 1, cy + hh, cx + hw + 1, cy + hh, col, 1.3);
    d.line(dl, cx - hw, cy - hh, cx + hw, cy + hh, col, 1.2);
    d.line(dl, cx + hw, cy - hh, cx - hw, cy + hh, col, 1.2);
    // A areia embaixo.
    d.line(dl, cx - hw + 1.5, cy + hh - 1.5, cx + hw - 1.5, cy + hh - 1.5, col, 1.6);
}

// --- Outro tempo ------------------------------------------------------------------------

/// A janela do tempo escolhido: para uma mensagem (`message`) ou, sem ela, para a caixa
/// (`channel`: a próxima mensagem de lá).
var outro_num: [8]u8 = @splat(0);
var outro_unidade: u8 = 1;

pub fn abrirOutro(ctx: *d.Ctx, message: Id, channel: Id) void {
    @memset(&outro_num, 0);
    outro_num[0] = '3';
    outro_num[1] = '0';
    outro_unidade = 0;
    ctx.popup(.{ .autodestruir_outro = .{ .message = message, .channel = channel } });
}

pub fn drawOutro(ctx: *d.Ctx, message: Id, channel: Id) void {
    const forum = @import("forum.zig");
    const inbox = @import("inbox.zig");
    if (!ctx.st.settings.self_destruct) return popup.close(ctx);
    const r = forum.dialogRect(ctx, 420, 236);
    const dl = popup.beginWindow("##autodestruir-outro", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "autodestruir-outro", .{});
    const fam = ctx.ui;
    hourglass(dl, r.x + 26, r.y + 27, ctx.col(.text));
    _ = d.textClipped(dl, fam.get(.bold), 17, r.x + 44, r.y + 16, ctx.col(.text), if (message != 0) i18n.tr("Apagar depois de…", "Delete After…") else i18n.tr("A próxima mensagem se apaga depois de…", "The next message deletes after…"), r.w - 62);
    _ = inbox.wrapText(dl, fam.get(.regular), 13, r.x + 18, r.y + 46, r.w - 36, i18n.tr("De 1 minuto a 365 dias. O app apaga na hora, aberto ou na bandeja.", "From 1 minute to 365 days. The app deletes it on time, open or in the tray."), 2, ctx.col(.muted));
    // O número e a unidade.
    const ir: d.Rect = .{ .x = r.x + 18, .y = r.y + 92, .w = 90, .h = 36 };
    qa.mark(ir, "autodestruir-outro-num", .{});
    if (popup.appearing) c.ImGui_SetKeyboardFocusHere();
    const enter = forum.textInput(ctx, dl, ir, "##autodestruir-num", "30", &outro_num, c.ImGuiInputTextFlags_CharsDecimal | c.ImGuiInputTextFlags_EnterReturnsTrue);
    const nomes = [3][]const u8{ i18n.tr("minutos", "minutes"), i18n.tr("horas", "hours"), i18n.tr("dias", "days") };
    var ux = ir.right() + 10;
    for (nomes, 0..) |nm, k| {
        const cw = d.width(fam.get(.medium), 13, nm) + 22;
        const cr: d.Rect = .{ .x = ux, .y = ir.y + 4, .w = cw, .h = 28 };
        const hb = d.hit(ctx, 0x0E70 + k, cr);
        qa.mark(cr, "autodestruir-outro-unidade:{d}", .{k});
        const on = outro_unidade == k;
        d.rect(dl, cr, if (on) ctx.col(.accent) else if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.6), cr.h / 2);
        d.text(dl, fam.get(.medium), 13, cr.x + 11, d.centerY(cr, 13), if (on) ctx.col(.accent_text) else ctx.col(.text), nm);
        if (hb.clicked) outro_unidade = @intCast(k);
        ux = cr.right() + 6;
    }
    const n = std.fmt.parseInt(u32, std.mem.sliceTo(&outro_num, 0), 10) catch 0;
    const unidades = [3]core.Unidade{ .min, .h, .d };
    const ms = core.duracao(n, unidades[outro_unidade]);
    if (ms == null and std.mem.sliceTo(&outro_num, 0).len > 0)
        _ = d.textClipped(dl, fam.get(.medium), 12.5, ir.x, ir.bottom() + 6, ctx.col(.danger), i18n.tr("Fora de 1 minuto a 365 dias.", "Outside 1 minute to 365 days."), r.w - 36);
    const lbl = i18n.tr("Marcar", "Set");
    const bw = d.width(fam.get(.semibold), 13.5, lbl) + 36;
    const br: d.Rect = .{ .x = r.right() - 18 - bw, .y = r.bottom() - 50, .w = bw, .h = 34 };
    qa.mark(br, "autodestruir-outro-ok", .{});
    const ok = forum.primary(ctx, dl, fam, 0x0E78, br, lbl, ms != null);
    const cancel = i18n.tr("Cancelar", "Cancel");
    const cw = inbox.buttonWidth(ctx, cancel);
    const cr: d.Rect = .{ .x = br.x - cw - 10, .y = br.y + 3, .w = cw, .h = 28 };
    qa.mark(cr, "autodestruir-outro-cancel", .{});
    if (inbox.button(ctx, dl, 0x0E79, cr, cancel, false)) return popup.close(ctx);
    if ((ok or enter) and ms != null) {
        if (message != 0)
            ctx.act(.{ .autodestruir = .{ .marcar = .{ .message = message, .ms = ms.? } } })
        else if (ctx.st.autodestruir.padrao(channel) != null)
            // Com o "sempre neste canal" ligado, o tempo escolhido vira o de sempre de lá.
            ctx.act(.{ .autodestruir = .{ .padrao = .{ .channel = channel, .ms = ms.? } } })
        else
            ctx.st.send_opts.autodestruir_ms = ms.?;
        popup.close(ctx);
    }
}

/// O apagar que vale para a próxima mensagem do canal: o escolhido na caixa, senão o
/// "sempre neste canal". null = nenhum (ou a opção desligada).
pub fn ativo(ctx: *const d.Ctx, channel: Id) ?i64 {
    if (!ctx.st.settings.self_destruct) return null;
    if (ctx.st.send_opts.autodestruir_ms > 0) return ctx.st.send_opts.autodestruir_ms;
    return ctx.st.autodestruir.padrao(channel);
}
