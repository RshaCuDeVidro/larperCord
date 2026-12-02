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
/// 170…199 de outras telas). No submenu dos prazos, cada prazo é 100 + o índice.
pub const id_apagar_depois: u8 = 232;
pub const id_cancelar: u8 = 233;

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

/// O nome do prazo `i` (1…) no idioma da interface.
pub fn presetLabel(i: u8) []const u8 {
    if (i == 0 or i > core.presets.len) return "";
    const p = core.presets[i - 1];
    return i18n.tr(p.pt, p.en);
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
        .{ .label = "Mudar o prazo para apagar…", .en = "Change Self-Destruct Time…", .id = id_apagar_depois, .sep = true }
    else
        .{ .label = "Apagar depois de…", .en = "Delete After…", .id = id_apagar_depois, .sep = true };
    n += 1;
    if (ja_marcada and n < items.len) {
        items[n] = .{ .label = "Cancelar autodestruição", .en = "Cancel Self-Destruct", .id = id_cancelar };
        n += 1;
    }
    return n;
}

/// O submenu dos prazos (contados de agora, mesmo trocando um que já estava marcado).
pub fn subItems(items: []popup.Item) usize {
    var n: usize = 0;
    for (core.presets, 0..) |p, i| {
        if (n == items.len) break;
        items[n] = .{ .label = p.pt, .en = p.en, .id = @intCast(100 + i) };
        n += 1;
    }
    return n;
}

/// Uma escolha do menu da mensagem ou do submenu (`sub`). true: era daqui.
pub fn choose(ctx: *d.Ctx, id: Id, item: u8, sub: bool, r: d.Rect) bool {
    if (sub) {
        if (item >= 100 and item - 100 < core.presets.len) ctx.act(.{ .autodestruir = .{ .marcar = .{ .message = id, .preset = item - 100 + 1 } } });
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
