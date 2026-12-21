//! O que mudou numa mensagem editada (core/diff_palavras.zig, Store.Edicoes): com o
//! mouse em cima do "(editado)", a última mudança palavra por palavra (o que saiu riscado
//! em vermelho, o que entrou sublinhado em verde); com um clique, a janelinha com as
//! versões que o app guardou (as 3 últimas), da mais nova para a mais velha. Mensagem que
//! o app nunca viu antes da edição continua como sempre, só com o "(editado)".
//! Configurações → Chat → Ver o que mudou na edição.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const popup = @import("popup.zig");
const inbox = @import("inbox.zig");
const diff = @import("../core/diff_palavras.zig");
const store_mod = @import("../core/store.zig");
const StoredMessage = store_mod.StoredMessage;
const Edicoes = store_mod.Edicoes;
const Id = @import("../core/types.zig").Id;

const ca = std.heap.c_allocator;

/// As versões guardadas da mensagem, se a opção está ligada e o app viu alguma edição.
pub fn of(ctx: *const d.Ctx, m: *const StoredMessage) ?*const Edicoes {
    if (!ctx.st.settings.edit_diff or m.deleted) return null;
    const e = m.edicoes orelse return null;
    return if (e.n > 0) e else null;
}

// --- As contas, guardadas -------------------------------------------------------------

/// O resultado da última mensagem olhada: um diff por edição guardada (versão k → k+1,
/// a última contra o texto de agora). Refeito só quando a mensagem ou as versões mudam.
var cache_key: u64 = 0;
var cache_ops: [Edicoes.max]std.ArrayList(diff.Op) = @splat(.empty);
var cache_n: usize = 0;

fn keyOf(m: *const StoredMessage, e: *const Edicoes) u64 {
    const last = e.slice()[e.n - 1];
    const parts = [_]u64{ e.n, @intFromPtr(m.msg.content.ptr), m.msg.content.len, @intFromPtr(last.ptr), last.len };
    return std.hash.Wyhash.hash(m.msg.id, std.mem.sliceAsBytes(&parts)) | 1;
}

/// Os diffs da mensagem, do mais velho (versão 1 → 2) ao mais novo (a última → agora).
fn diffs(m: *const StoredMessage, e: *const Edicoes) []const std.ArrayList(diff.Op) {
    const k = keyOf(m, e);
    if (k == cache_key) return cache_ops[0..cache_n];
    cache_key = k;
    cache_n = 0;
    const vs = e.slice();
    for (vs, 0..) |antes, i| {
        const depois = if (i + 1 < vs.len) vs[i + 1] else m.msg.content;
        diff.diff(ca, antes, depois, &cache_ops[i]) catch {
            cache_ops[i].clearRetainingCapacity();
        };
        cache_n = i + 1;
    }
    return cache_ops[0..cache_n];
}

// --- Desenho do diff --------------------------------------------------------------------

const fs: f32 = 13.5;

/// Desenha (ou só mede, com `dl` null) os trechos quebrando em `max_w`, até `max_lines`
/// linhas. Devolve a altura.
fn layout(ctx: *d.Ctx, dl: ?*c.ImDrawList, ops: []const diff.Op, x: f32, y: f32, max_w: f32, max_lines: usize) f32 {
    const font = ctx.ui.get(.regular);
    const lh = d.fontPx(fs) * 1.4;
    var cx: f32 = 0;
    var line: usize = 0;
    const red = ctx.col(.danger);
    const green = ctx.col(.online);
    const normal = ctx.col(.text).mix(ctx.col(.muted), 0.2);
    outer: for (ops) |o| {
        var i: usize = 0;
        while (i < o.texto.len) {
            // Um pedaço: uma quebra de linha, um espaço (ou vários) ou uma palavra.
            const ch = o.texto[i];
            var e = i + 1;
            if (ch == '\n') {
                line += 1;
                cx = 0;
                if (line >= max_lines) break :outer;
                i = e;
                continue;
            }
            const space = ch == ' ' or ch == '\t';
            while (e < o.texto.len and o.texto[e] != '\n' and ((o.texto[e] == ' ' or o.texto[e] == '\t') == space)) e += 1;
            const piece = o.texto[i..e];
            i = e;
            const pw = d.width(font, fs, piece);
            if (!space and cx > 0 and cx + pw > max_w) {
                line += 1;
                cx = 0;
                if (line >= max_lines) break :outer;
            }
            // Espaço no começo da linha só aparece se mudou (senão some).
            if (space and cx == 0 and o.tipo == .igual) continue;
            if (dl) |l| {
                const px = x + cx;
                const py = y + @as(f32, @floatFromInt(line)) * lh;
                const col = switch (o.tipo) {
                    .igual => normal,
                    .saiu => red,
                    .entrou => green,
                };
                const vis = @max(@min(pw, max_w - cx), 0);
                if (o.tipo != .igual) d.rect(l, .{ .x = px, .y = py + 1, .w = @max(vis, 3), .h = lh - 2 }, col.alpha(0.13), 3);
                _ = d.textClipped(l, font, fs, px, py + (lh - d.fontPx(fs)) / 2, col, piece, max_w - cx);
                const mid = py + lh / 2;
                switch (o.tipo) {
                    .igual => {},
                    .saiu => d.line(l, px, mid, px + vis, mid, col, 1.3),
                    .entrou => d.line(l, px, py + lh - 3, px + vis, py + lh - 3, col, 1.3),
                }
            }
            cx += pw;
        }
    }
    return @as(f32, @floatFromInt(@min(line + 1, max_lines))) * lh;
}

// --- No "(editado)" ---------------------------------------------------------------------

/// O "(editado)" de uma mensagem com versões guardadas: sublinhado com o mouse em cima,
/// a última mudança num balão (com `quando`, "editado em 21/12 às 14:32", no canto de
/// cima, se o app sabe a hora), e o clique abre o histórico.
pub fn mark(ctx: *d.Ctx, dl: *c.ImDrawList, m: *const StoredMessage, e: *const Edicoes, lr: d.Rect, quando: []const u8) void {
    const hb = d.hit(ctx, @truncate(m.msg.id ^ 0xED17_D1FF), lr);
    qa.mark(lr, "edited-diff:{d}", .{m.msg.id});
    if (hb.clicked and !ctx.pip) ctx.popup(.{ .edicoes = .{ .message = m.msg.id, .x = lr.x, .y = lr.bottom() } });
    if (!hb.hovered or ctx.st.popup != .none) return;
    d.line(dl, lr.x, lr.y + lr.h / 2 + 7, lr.right(), lr.y + lr.h / 2 + 7, ctx.col(.muted), 1);
    const ds = diffs(m, e);
    if (ds.len == 0) return;
    const ops = ds[ds.len - 1].items;
    const wd = @min(440, ctx.win.w - 32);
    const pad: f32 = 12;
    const head_h: f32 = 24;
    const body_h = layout(ctx, null, ops, 0, 0, wd - pad * 2, 10);
    const h = head_h + body_h + pad * 2 + 18;
    var r: d.Rect = .{ .x = std.math.clamp(lr.x - 20, ctx.win.x + 8, ctx.win.right() - wd - 8), .y = lr.y - h - 6, .w = wd, .h = h };
    if (r.y < ctx.win.y + 8) r.y = lr.bottom() + 6;
    const fg = ctx.fg;
    d.shadow(fg, r, 8, 10, ctx.col(.shadow));
    d.rect(fg, r, ctx.col(.overlay), 8);
    d.border(fg, r, ctx.col(.border), 8, 1);
    var hb2: [96]u8 = undefined;
    const n = diff.contagem(ops);
    const head = i18n.fmt(&hb2, "Última edição: −{d} +{d}", "Last edit: −{d} +{d}", .{ n.saiu, n.entrou });
    d.text(fg, ctx.ui.get(.semibold), 12.5, r.x + pad, r.y + pad, ctx.col(.muted), head);
    // A hora da edição à direita do título, se couber do lado dele.
    if (quando.len > 0) {
        const qf = ctx.ui.get(.regular);
        const qw = d.width(qf, 11.5, quando);
        const hw = d.width(ctx.ui.get(.semibold), 12.5, head);
        if (r.x + pad + hw + 12 + qw <= r.right() - pad) d.text(fg, qf, 11.5, r.right() - pad - qw, r.y + pad + 1, ctx.col(.faint), quando);
    }
    _ = layout(ctx, fg, ops, r.x + pad, r.y + pad + head_h, r.w - pad * 2, 10);
    const more = if (e.n > 1) i18n.tr("Clique para ver as outras versões", "Click to see the other versions") else i18n.tr("Clique para abrir", "Click to open");
    d.text(fg, ctx.ui.get(.regular), 11.5, r.x + pad, r.bottom() - pad - 12, ctx.col(.faint), more);
}

// --- O histórico ------------------------------------------------------------------------

/// A janelinha com as versões: cada edição guardada, da mais nova para a mais velha.
pub fn drawPopup(ctx: *d.Ctx, message: Id, x: f32, y: f32) void {
    const f = ctx.store.findAny(message) orelse return popup.close(ctx);
    const e = of(ctx, f.m) orelse return popup.close(ctx);
    const ds = diffs(f.m, e);
    const wd = @min(480, ctx.win.w - 24);
    const pad: f32 = 14;
    const inner_w = wd - pad * 2;
    // A altura de cada bloco: o título e o diff (até 14 linhas cada).
    var content_h: f32 = 0;
    for (ds) |dd| content_h += 26 + layout(ctx, null, dd.items, 0, 0, inner_w, 14) + 12;
    const head_h: f32 = 44;
    const h = @min(head_h + content_h + pad, ctx.win.h - 24);
    const r = popup.fit(ctx, x, y + 4, wd, h);
    const dl = popup.beginWindow("##edicoes", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "edit-history", .{});
    const fam = ctx.ui;
    _ = d.textClipped(dl, fam.get(.bold), 15, r.x + pad, r.y + 12, ctx.col(.text), i18n.tr("O que mudou", "What changed"), inner_w);
    var nb: [64]u8 = undefined;
    const sub = i18n.plural(&nb, @as(usize, e.n), "{d} edição guardada, só neste computador", "{d} edições guardadas, só neste computador", "{d} edit kept, on this computer only", "{d} edits kept, on this computer only", .{e.n});
    _ = d.textClipped(dl, fam.get(.regular), 11.5, r.x + pad, r.y + 30, ctx.col(.faint), sub, inner_w);
    const region: d.Rect = .{ .x = r.x + 2, .y = r.y + head_h + 4, .w = r.w - 4, .h = r.bottom() - r.y - head_h - 8 };
    const rdl = d.beginRegion(ctx, "##edicoes-lista", region, 0);
    popup.track(rdl);
    ctx.dl = rdl;
    var yy = c.ImGui_GetCursorScreenPos().y;
    var i = ds.len;
    while (i > 0) {
        i -= 1;
        const ops = ds[i].items;
        var tb: [96]u8 = undefined;
        const n = diff.contagem(ops);
        const title = if (i + 1 == ds.len)
            i18n.fmt(&tb, "Versão {d} → agora  ·  −{d} +{d}", "Version {d} → now  ·  −{d} +{d}", .{ i + 1, n.saiu, n.entrou })
        else
            i18n.fmt(&tb, "Versão {d} → {d}  ·  −{d} +{d}", "Version {d} → {d}  ·  −{d} +{d}", .{ i + 1, i + 2, n.saiu, n.entrou });
        d.text(rdl, fam.get(.semibold), 12.5, r.x + pad, yy + 4, ctx.col(.muted), title);
        qa.mark(.{ .x = r.x + pad, .y = yy, .w = inner_w, .h = 22 }, "edit-version:{d}", .{i + 1});
        yy += 26;
        yy += layout(ctx, rdl, ops, r.x + pad, yy, inner_w, 14) + 12;
    }
    d.endRegion(ctx, yy, r.x);
    ctx.dl = dl;
}
