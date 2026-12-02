//! "Ver o que tem dentro" de um .zip da conversa (Configurações → Recursos): uma janela
//! com a lista de pastas e arquivos, os tamanhos e "Baixar" em cada arquivo. Só o fim do
//! zip é baixado para a lista, e só o pedaço do arquivo escolhido para baixar
//! (net/zip_rede.zig). Fechada, nada fica na memória.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const icons = @import("icons.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const zip = @import("../core/zip.zig");
const zip_rede = @import("../net/zip_rede.zig");
const exportar_ui = @import("exportar.zig");
const att = @import("attachments.zig");

var job: ?*zip_rede.Lista = null;
var name_buf: [256]u8 = undefined;
var name_len: usize = 0;
var appearing = false;

/// O zip de `url` (de `size` bytes, chamado `name` na conversa). Fora da web, avisa.
pub fn open(ctx: *d.Ctx, url: []const u8, size: u64, name: []const u8) void {
    close();
    if (!std.mem.startsWith(u8, url, "https://") or !exportar_ui.available()) {
        return ctx.st.showToast(ctx.now_ms, false, "arquivo de demonstração", "demo file", .{});
    }
    job = zip_rede.listar(url, size, &exportar_ui.wakeUi) orelse
        return ctx.st.showToast(ctx.now_ms, true, "não deu para abrir o zip", "couldn't open the zip", .{});
    name_len = d.utf8Prefix(name, name_buf.len).len;
    @memcpy(name_buf[0..name_len], name[0..name_len]);
    appearing = true;
}

pub fn isOpen() bool {
    return job != null;
}

pub fn close() void {
    if (job) |j| j.destroy();
    job = null;
}

/// Um zip é o que dá para olhar dentro (pelo nome: o CDN não diz o tipo antes).
pub fn isZip(filename: []const u8) bool {
    return filename.len > 4 and std.ascii.eqlIgnoreCase(filename[filename.len - 4 ..], ".zip");
}

fn falhaText(f: zip_rede.Falha) []const u8 {
    return switch (f) {
        .none, .stopped => "",
        .network => i18n.tr("Não deu para ler o zip (sem conexão, ou o link venceu: tente de novo daqui a pouco).", "Couldn't read the zip (no connection, or the link expired: try again in a moment)."),
        .no_range => i18n.tr("O servidor não manda pedaços do arquivo: só baixando o zip inteiro.", "The server doesn't send parts of the file: only by downloading the whole zip."),
        .not_zip => i18n.tr("Isso não parece um zip (ou o fim dele está estragado).", "This doesn't look like a zip (or its end is damaged)."),
        .zip64 => i18n.tr("Zip64 (mais de 4 GB ou de 65535 arquivos): o app não lê esse formato.", "Zip64 (over 4 GB or 65535 files): the app doesn't read that format."),
        .too_big => i18n.tr("A lista deste zip é grande demais para mostrar aqui.", "This zip's list is too big to show here."),
        .unsupported, .corrupt, .disk => i18n.tr("Não deu para ler o zip.", "Couldn't read the zip."),
    };
}

pub fn draw(ctx: *d.Ctx) void {
    const j = job orelse return;
    const win = ctx.win;
    c.ImGui_SetNextWindowPos(d.v(win.x, win.y), 0);
    c.ImGui_SetNextWindowSize(d.v(win.w, win.h), 0);
    if (appearing) c.ImGui_SetNextWindowFocus();
    appearing = false;
    _ = c.ImGui_Begin("##zip-view", null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoBackground |
        c.ImGuiWindowFlags_NoSavedSettings | c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoScrollWithMouse);
    defer c.ImGui_End();
    const dl = c.ImGui_GetWindowDrawList();
    const saved_dl = ctx.dl;
    ctx.dl = dl;
    defer ctx.dl = saved_dl;
    d.rect(dl, win, d.Rgba.black.alpha(0.55), 0);
    const r = forum.dialogRect(ctx, 600, 560);
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "zip-view", .{});
    const fam = ctx.ui;
    const x = r.x + 20;
    const wd = r.w - 40;
    const name = name_buf[0..name_len];
    _ = d.textClipped(dl, fam.get(.bold), 17, x, r.y + 16, ctx.col(.text), name, wd - 40);

    // Fechar: o X, Esc ou um clique fora.
    const xr: d.Rect = .{ .x = r.right() - 44, .y = r.y + 12, .w = 30, .h = 30 };
    const xh = d.hit(ctx, 0x2F100, xr);
    qa.mark(xr, "zip-close", .{});
    const xc = if (xh.hovered) ctx.col(.text) else ctx.col(.muted);
    d.line(dl, xr.x + 9, xr.y + 9, xr.x + 21, xr.y + 21, xc, 1.8);
    d.line(dl, xr.x + 21, xr.y + 9, xr.x + 9, xr.y + 21, xc, 1.8);
    const outside = c.ImGui_IsMouseClicked(0) and !r.contains(ctx.mouse.x, ctx.mouse.y) and !exportar_ui.overCard(ctx.mouse.x, ctx.mouse.y);
    if (xh.clicked or outside or c.ImGui_IsKeyPressed(c.ImGuiKey_Escape)) return close();

    var y = r.y + 44;
    const phase = j.phase.load(.acquire);
    if (phase == .running) {
        const t = @as(f32, @floatFromInt(@mod(ctx.now_ms, 100_000))) / 1000.0;
        c.ImDrawList_PathArcTo(dl, d.v(x + 9, y + 9), 8, t * 5, t * 5 + 4.2, 24);
        c.ImDrawList_PathStroke(dl, ctx.col(.muted).u(), 2, 0);
        d.text(dl, fam.get(.regular), 13.5, x + 26, y, ctx.col(.muted), i18n.tr("Lendo a lista de arquivos (só o fim do zip)…", "Reading the list of files (only the end of the zip)…"));
        qa.mark(.{ .x = x, .y = y, .w = wd, .h = 20 }, "zip-loading", .{});
        anim.every(50);
        return;
    }
    if (phase == .failed) {
        const h = inbox.wrapText(dl, fam.get(.regular), 13.5, x, y, wd, falhaText(j.falha), 4, ctx.col(.danger));
        qa.mark(.{ .x = x, .y = y, .w = wd, .h = h }, "zip-failed", .{});
        return;
    }

    // Resumo: quantos arquivos e quanto dá descomprimido.
    var files: usize = 0;
    var total: u64 = 0;
    for (j.entries) |e| if (!e.isDir()) {
        files += 1;
        total += e.size;
    };
    var sb: [32]u8 = undefined;
    var zb: [32]u8 = undefined;
    var lb: [160]u8 = undefined;
    const summary = i18n.plural(&lb, files, "{d} arquivo · {s} descomprimido · o zip tem {s}", "{d} arquivos · {s} descomprimidos · o zip tem {s}", "{d} file · {s} unpacked · the zip is {s}", "{d} files · {s} unpacked · the zip is {s}", .{ files, att.formatSize(&sb, total), att.formatSize(&zb, j.size) });
    _ = d.textClipped(dl, fam.get(.regular), 13, x, y, ctx.col(.muted), summary, wd);
    y += 28;

    // A lista, rolando por dentro.
    const list_r: d.Rect = .{ .x = r.x + 8, .y = y, .w = r.w - 16, .h = r.bottom() - 16 - y };
    c.ImGui_SetCursorScreenPos(d.v(list_r.x, list_r.y));
    _ = c.ImGui_BeginChild("##zip-list", d.v(list_r.w, list_r.h), 0, c.ImGuiWindowFlags_NoBackground);
    defer c.ImGui_EndChild();
    const cdl = c.ImGui_GetWindowDrawList();
    const o = c.ImGui_GetCursorScreenPos();
    const row_h: f32 = 30;
    const scroll_y = c.ImGui_GetScrollY();
    const first: usize = @intFromFloat(@max(0, @floor(scroll_y / row_h)));
    const visible: usize = @as(usize, @intFromFloat(@ceil(list_r.h / row_h))) + 1;
    const end = @min(j.rows.len, first + visible);
    for (j.rows[first..end], first..) |row, i| {
        const rr: d.Rect = .{ .x = o.x + 4, .y = o.y + @as(f32, @floatFromInt(i)) * row_h, .w = list_r.w - 20, .h = row_h - 2 };
        drawRow(ctx, cdl, j, row, i, rr);
    }
    c.ImGui_SetCursorScreenPos(d.v(o.x, o.y + @as(f32, @floatFromInt(j.rows.len)) * row_h));
    c.ImGui_Dummy(d.v(1, 1));
}

fn drawRow(ctx: *d.Ctx, dl: *c.ImDrawList, j: *zip_rede.Lista, row: zip.Row, i: usize, rr: d.Rect) void {
    const fam = ctx.ui;
    const hovered = ctx.hovering(rr);
    if (hovered) d.rect(dl, rr, ctx.col(.hover), @max(ctx.th.radius, 4));
    const indent = @as(f32, @floatFromInt(@min(row.depth, 12))) * 18;
    const ix = rr.x + 8 + indent;
    const cy = rr.y + rr.h / 2;
    var nb: [256]u8 = undefined;
    const label = zip.displayName(&nb, row.label());
    if (row.dir) {
        // Pasta: a aba e o corpo.
        const col = ctx.col(.accent).alpha(0.8);
        d.rect(dl, .{ .x = ix, .y = cy - 6, .w = 8, .h = 4 }, col, 1.5);
        d.rect(dl, .{ .x = ix, .y = cy - 4, .w = 16, .h = 11 }, col, 2);
    } else icons.file(dl, ix + 8, cy, 0.8, ctx.col(.muted).u());
    const text_x = ix + 24;
    var right = rr.right() - 8;
    const e: ?zip.Entry = if (row.entry) |k| j.entries[k] else null;
    if (e != null and !row.dir) {
        const en = e.?;
        // Baixar (só o pedaço dele), ou por que não dá.
        switch (en.problem()) {
            .none => {
                const lbl = i18n.tr("Baixar", "Download");
                const bw = inbox.buttonWidth(ctx, lbl);
                const br: d.Rect = .{ .x = right - bw, .y = rr.y + 3, .w = bw, .h = rr.h - 6 };
                qa.mark(br, "zip-download:{d}", .{i});
                if (inbox.button(ctx, dl, 0x2F200 + i, br, lbl, false)) {
                    var fb: [256]u8 = undefined;
                    exportar_ui.saveZipEntry(ctx, j.url(), .{ .entry = withoutName(en), .file_size = j.size }, zip.displayName(&fb, row.label()));
                }
                right = br.x - 10;
            },
            else => |pr| {
                var wb: [64]u8 = undefined;
                const why = switch (pr) {
                    .encrypted => i18n.tr("criptografado", "encrypted"),
                    .zip64 => "zip64",
                    .method => i18n.fmt(&wb, "método {s}", "{s} method", .{zip.methodName(en.method)}),
                    .none => unreachable,
                };
                const ww = d.width(fam.get(.medium), 12, why);
                d.text(dl, fam.get(.medium), 12, right - ww, d.centerY(rr, 12), ctx.col(.idle), why);
                qa.mark(.{ .x = right - ww, .y = rr.y, .w = ww, .h = rr.h }, "zip-unsupported:{d}", .{i});
                right -= ww + 10;
            },
        }
        var sb: [32]u8 = undefined;
        const size_t = att.formatSize(&sb, en.size);
        const sw = d.width(fam.get(.regular), 12.5, size_t);
        d.text(dl, fam.get(.regular), 12.5, right - sw, d.centerY(rr, 12.5), ctx.col(.faint), size_t);
        right -= sw + 12;
    }
    _ = d.textClipped(dl, fam.get(if (row.dir) .semibold else .regular), 13.5, text_x, d.centerY(rr, 13.5), ctx.col(.text), label, @max(right - text_x, 20));
    qa.mark(rr, "zip-row:{d}", .{i});
}

/// A entrada sem o nome (ele aponta para a memória da lista, que some ao fechar).
fn withoutName(e: zip.Entry) zip.Entry {
    var x = e;
    x.name = "";
    return x;
}
