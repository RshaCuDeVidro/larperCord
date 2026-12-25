//! "Ver" num arquivo da conversa (Configurações → Recursos): texto e código com busca e cor,
//! Markdown formatado, planilhas (.csv, .xlsx) que se copiam para o Excel e páginas de PDF.
//! Baixar e interpretar é numa thread (net/arquivo_ver.zig); o PDF, num processo isolado
//! (platform/pdf.zig). Só o que aparece é desenhado, e fechada nada fica na memória.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const icons = @import("icons.zig");
const inbox = @import("inbox.zig");
const rich = @import("rich.zig");
const syntax = @import("syntax.zig");
const md = @import("../core/markdown.zig");
const planilha = @import("../core/planilha.zig");
const arquivo_ver = @import("../net/arquivo_ver.zig");
const exportar_ui = @import("exportar.zig");
const att = @import("attachments.zig");
const codigo_imagem = @import("codigo_imagem.zig");
const tipos = @import("ver_arquivo_tipos.zig");

pub const tipoDe = tipos.tipoDe;
const gpa = std.heap.c_allocator;

var job: ?*arquivo_ver.Trabalho = null;
var name_buf: [256]u8 = undefined;
var name_len: usize = 0;
var appearing = false;

// Texto: o que ficou aberto (comentário…) no começo de cada linha, e a linha mais larga.
var estados: []syntax.State = &.{};
var largura: f32 = 0;
// Linhas marcadas com o mouse, para copiar.
var sel_a: ?usize = null;
var sel_b: usize = 0;

// Markdown: cada bloco interpretado e medido quando aparece.
const Bloco = struct { spans: []md.Span = &.{}, lido: bool = false, h: f32 = 0 };
var blocos: []Bloco = &.{};
var blocos_w: f32 = 0;

// Planilha e PDF.
var tabela: planilha.Tabela = .{};
var cols: [planilha.max_colunas]f32 = undefined;
var n_atual: u32 = 0;
var n_pedido: u32 = 1;
var falha_n: arquivo_ver.Falha = .nenhuma;
var tex: ?*c.SDL_Texture = null;
var tex_w: f32 = 0;
var tex_h: f32 = 0;
var ir_ao_topo = false;

// Busca.
var query: [128]u8 = @splat(0);
var buscado: [128]u8 = @splat(0);
var achados: std.ArrayList(u32) = .empty;
var achado: usize = 0;
var ir_ao_achado = false;

pub fn open(ctx: *d.Ctx, tipo: tipos.Tipo, url: []const u8, size: u64, name: []const u8) void {
    if (!std.mem.startsWith(u8, url, "https://") or !exportar_ui.available()) {
        return ctx.st.showToast(ctx.now_ms, false, "arquivo de demonstração", "demo file", .{});
    }
    if (!comecar(tipo, url, size, null, name)) ctx.st.showToast(ctx.now_ms, true, "não deu para abrir o arquivo", "couldn't open the file", .{});
}

/// Com o arquivo já na mão (QA).
pub fn openBytes(name: []const u8, bytes: []const u8) bool {
    return comecar(tipoDe(name) orelse return false, "", bytes.len, bytes, name);
}

fn comecar(tipo: tipos.Tipo, url: []const u8, size: u64, bytes: ?[]const u8, name: []const u8) bool {
    close();
    job = arquivo_ver.abrir(tipo, url, size, bytes, &exportar_ui.wakeUi) orelse return false;
    name_len = d.utf8Prefix(name, name_buf.len).len;
    @memcpy(name_buf[0..name_len], name[0..name_len]);
    appearing = true;
    return true;
}

pub fn isOpen() bool {
    return job != null;
}

pub fn close() void {
    const j = job orelse return;
    job = null;
    for (blocos) |b| if (b.spans.len > 0) gpa.free(b.spans);
    if (blocos.len > 0) gpa.free(blocos);
    blocos = &.{};
    if (estados.len > 0) gpa.free(estados);
    estados = &.{};
    achados.clearAndFree(gpa);
    if (tex) |t| c.SDL_DestroyTexture(t);
    tex = null;
    tabela = .{};
    query = @splat(0);
    buscado = @splat(0);
    sel_a = null;
    n_atual = 0;
    n_pedido = 1;
    falha_n = .nenhuma;
    j.destroy();
}

fn falhaText(tipo: tipos.Tipo, f: arquivo_ver.Falha) []const u8 {
    return switch (f) {
        .nenhuma => "",
        .rede => i18n.tr("Não deu para baixar o arquivo (sem conexão, ou o link venceu: tente de novo daqui a pouco).", "Couldn't download the file (no connection, or the link expired: try again in a moment)."),
        .grande => i18n.tr("Este arquivo é grande demais para ver aqui. Baixe para abrir.", "This file is too big to view here. Download it to open it."),
        .estragado => if (tipo == .pdf)
            i18n.tr("Não deu para ler este PDF: ele pode estar estragado, ter senha ou ser pesado demais.", "Couldn't read this PDF: it may be damaged, password-protected or too heavy.")
        else
            i18n.tr("Isso não parece uma planilha, ou ela está estragada.", "This doesn't look like a spreadsheet, or it's damaged."),
        .binario => i18n.tr("Isto não é um arquivo de texto.", "This isn't a text file."),
        .sem_jaula => i18n.tr("O sistema não deu o isolamento que o app exige para abrir um PDF de outra pessoa. Abra no navegador.", "The system didn't provide the isolation the app requires to open someone else's PDF. Open it in the browser."),
        .sem_programa => i18n.tr("Para ver PDF aqui, instale o poppler (pacote poppler ou poppler-utils).", "To view PDFs here, install poppler (package poppler or poppler-utils)."),
    };
}

/// O que a thread terminou desde o último quadro.
fn recolher(ctx: *d.Ctx, j: *arquivo_ver.Trabalho) void {
    const f = j.pegar() orelse return;
    n_atual = f.n;
    falha_n = f.falha;
    ir_ao_topo = true;
    if (j.tipo != .pdf) {
        tabela = f.tabela;
        medirColunas(ctx);
        buscado = @splat(0);
        return;
    }
    if (tex) |t| c.SDL_DestroyTexture(t);
    tex = null;
    const p = f.pagina orelse return;
    defer gpa.free(p.rgba);
    const t = c.SDL_CreateTexture(ctx.images.renderer, c.SDL_PIXELFORMAT_RGBA32, c.SDL_TEXTUREACCESS_STATIC, @intCast(p.w), @intCast(p.h)) orelse return;
    _ = c.SDL_UpdateTexture(t, null, p.rgba.ptr, @intCast(p.w * 4));
    _ = c.SDL_SetTextureScaleMode(t, c.SDL_SCALEMODE_LINEAR);
    tex = t;
    tex_w = @floatFromInt(p.w);
    tex_h = @floatFromInt(p.h);
}

pub fn draw(ctx: *d.Ctx) void {
    const j = job orelse return;
    const win = ctx.win;
    c.ImGui_SetNextWindowPos(d.v(win.x, win.y), 0);
    c.ImGui_SetNextWindowSize(d.v(win.w, win.h), 0);
    if (appearing) c.ImGui_SetNextWindowFocus();
    appearing = false;
    _ = c.ImGui_Begin("##file-view", null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoBackground |
        c.ImGuiWindowFlags_NoSavedSettings | c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoScrollWithMouse);
    defer c.ImGui_End();
    const dl = c.ImGui_GetWindowDrawList();
    const saved_dl = ctx.dl;
    ctx.dl = dl;
    defer ctx.dl = saved_dl;
    d.rect(dl, win, d.Rgba.black.alpha(0.6), 0);
    const w = @min(1060, win.w - 32);
    const h = win.h - 48;
    const r: d.Rect = .{ .x = win.x + (win.w - w) / 2, .y = win.y + 24, .w = w, .h = h };
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "file-view", .{});
    const fam = ctx.ui;

    // Fechar: o X, Esc ou um clique fora.
    const xr: d.Rect = .{ .x = r.right() - 42, .y = r.y + 10, .w = 30, .h = 30 };
    const xh = d.hit(ctx, 0x2E100, xr);
    qa.mark(xr, "file-close", .{});
    const xc = if (xh.hovered) ctx.col(.text) else ctx.col(.muted);
    d.line(dl, xr.x + 9, xr.y + 9, xr.x + 21, xr.y + 21, xc, 1.8);
    d.line(dl, xr.x + 21, xr.y + 9, xr.x + 9, xr.y + 21, xc, 1.8);
    const mx = ctx.mouse.x;
    const my = ctx.mouse.y;
    const outside = c.ImGui_IsMouseClicked(0) and !r.contains(mx, my) and !exportar_ui.overCard(mx, my) and ctx.st.popup == .none and !codigo_imagem.isOpen();
    if (ctx.st.popup == .none and !codigo_imagem.isOpen() and (xh.clicked or outside or c.ImGui_IsKeyPressed(c.ImGuiKey_Escape))) return close();

    const fase = j.fase.load(.acquire);
    if (fase == .pronto) {
        recolher(ctx, j);
        if (j.tipo == .xlsx or j.tipo == .pdf) j.pedir(n_pedido);
    }

    // Os botões, da direita para a esquerda; o nome fica com o resto.
    var right = xr.x - 8;
    if (j.url().len > 0) {
        if (botao(ctx, dl, &right, r.y + 11, 0x2E101, "file-download", i18n.tr("Baixar", "Download"))) {
            exportar_ui.saveToDownloads(ctx, &.{ .url = j.url(), .name = name_buf[0..name_len] });
        }
    }
    if (fase == .pronto and j.tipo != .pdf) {
        const planilha_ = j.tipo == .csv or j.tipo == .xlsx;
        const rot = if (planilha_) i18n.tr("Copiar tabela", "Copy table") else if (sel_a != null) i18n.tr("Copiar linhas", "Copy lines") else i18n.tr("Copiar tudo", "Copy all");
        if (botao(ctx, dl, &right, r.y + 11, 0x2E102, "file-copy", rot) or (sel_a != null and c.ImGui_GetIO().*.KeyCtrl and c.ImGui_IsKeyPressed(c.ImGuiKey_C) and !c.ImGui_IsAnyItemActive())) copiar(ctx, j);
        // As linhas escolhidas, ou o arquivo do começo (a janela da imagem corta o que passar).
        if (!planilha_ and ctx.st.settings.code_image and
            botao(ctx, dl, &right, r.y + 11, 0x2E103, "file-image", i18n.tr("Imagem", "Image"))) imagem(ctx, j);
    }
    _ = d.textClipped(dl, fam.get(.bold), 16, r.x + 18, r.y + 15, ctx.col(.text), name_buf[0..name_len], @max(right - r.x - 26, 20));

    var y = r.y + 50;
    const x = r.x + 18;
    const wd = r.w - 36;
    if (fase != .pronto) {
        if (fase == .falhou) {
            const th = inbox.wrapText(dl, fam.get(.regular), 13.5, x, y, wd, falhaText(j.tipo, j.falha), 4, ctx.col(.danger));
            return qa.mark(.{ .x = x, .y = y, .w = wd, .h = th }, "file-failed", .{});
        }
        girando(ctx, dl, x, y);
        return;
    }
    if (j.tipo == .pdf) navPdf(ctx, dl, j, x, y, wd) else barraBusca(ctx, dl, j, x, y, wd);
    y += 38;
    if (j.tipo == .xlsx and j.abas.len > 1) {
        abas(ctx, dl, j, x, y, wd);
        y += 32;
    }
    const cortado = j.cortado or tabela.cortada;
    const corpo: d.Rect = .{ .x = r.x + 8, .y = y, .w = r.w - 16, .h = r.bottom() - 10 - y - @as(f32, if (cortado) 22 else 0) };
    if (cortado) {
        const t = i18n.tr("O arquivo é maior: aqui aparece só o começo.", "The file is bigger: only the beginning is shown here.");
        d.text(dl, fam.get(.regular), 12.5, x, corpo.bottom() + 5, ctx.col(.muted), t);
        qa.mark(.{ .x = x, .y = corpo.bottom() + 5, .w = wd, .h = 16 }, "file-cut", .{});
    }
    c.ImGui_SetCursorScreenPos(d.v(corpo.x, corpo.y));
    _ = c.ImGui_BeginChild("##file-body", d.v(corpo.w, corpo.h), 0, c.ImGuiWindowFlags_NoBackground | c.ImGuiWindowFlags_HorizontalScrollbar);
    defer c.ImGui_EndChild();
    if (ir_ao_topo) {
        c.ImGui_SetScrollY(0);
        c.ImGui_SetScrollX(0);
        ir_ao_topo = false;
    }
    const cdl = c.ImGui_GetWindowDrawList();
    switch (j.tipo) {
        .texto => corpoTexto(ctx, cdl, j, corpo),
        .markdown => corpoMd(ctx, cdl, j, corpo),
        .csv, .xlsx => corpoTabela(ctx, cdl, corpo),
        .pdf => corpoPdf(ctx, cdl, j, corpo),
    }
}

fn girando(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32) void {
    const t = @as(f32, @floatFromInt(@mod(ctx.now_ms, 100_000))) / 1000.0;
    c.ImDrawList_PathArcTo(dl, d.v(x + 9, y + 9), 8, t * 5, t * 5 + 4.2, 24);
    c.ImDrawList_PathStroke(dl, ctx.col(.muted).u(), 2, 0);
    d.text(dl, ctx.ui.get(.regular), 13.5, x + 26, y, ctx.col(.muted), i18n.tr("Abrindo…", "Opening…"));
    anim.every(50);
}

fn botao(ctx: *d.Ctx, dl: *c.ImDrawList, right: *f32, y: f32, id: usize, comptime marca: []const u8, rot: []const u8) bool {
    const w = inbox.buttonWidth(ctx, rot);
    const r: d.Rect = .{ .x = right.* - w, .y = y, .w = w, .h = 28 };
    qa.mark(r, marca, .{});
    right.* = r.x - 8;
    return inbox.button(ctx, dl, id, r, rot, false);
}

fn imagem(ctx: *d.Ctx, j: *arquivo_ver.Trabalho) void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    const de = if (sel_a) |a| @min(a, sel_b) else 0;
    const ate = if (sel_a) |a| @max(a, sel_b) + 1 else j.linhas.len;
    if (de >= j.linhas.len) return;
    // Uma linha a mais que o limite, para a janela saber que cortou.
    for (j.linhas[de..@min(ate, de + codigo_imagem.max_linhas + 1, j.linhas.len)]) |l| {
        out.appendSlice(gpa, l) catch return;
        out.append(gpa, '\n') catch return;
    }
    codigo_imagem.open(ctx, out.items, tipos.lingua(name_buf[0..name_len]));
}

fn copiar(ctx: *d.Ctx, j: *arquivo_ver.Trabalho) void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    switch (j.tipo) {
        .csv, .xlsx => {
            const t = planilha.tsv(gpa, tabela) catch return;
            defer gpa.free(t);
            out.appendSlice(gpa, t) catch return;
        },
        else => if (sel_a) |a| {
            for (j.linhas[@min(a, sel_b) .. @min(@max(a, sel_b) + 1, j.linhas.len)]) |l| {
                out.appendSlice(gpa, l) catch return;
                out.append(gpa, '\n') catch return;
            }
        } else out.appendSlice(gpa, j.dados) catch return,
    }
    out.append(gpa, 0) catch return;
    _ = c.SDL_SetClipboardText(@ptrCast(out.items.ptr));
    ctx.st.showToast(ctx.now_ms, false, "copiado", "copied", .{});
}

// --- Busca ---------------------------------------------------------------------------------------

fn barraBusca(ctx: *d.Ctx, dl: *c.ImDrawList, j: *arquivo_ver.Trabalho, x: f32, y: f32, wd: f32) void {
    const fam = ctx.ui;
    const sb: d.Rect = .{ .x = x, .y = y, .w = @min(320, wd), .h = 30 };
    qa.mark(sb, "file-search", .{});
    d.rect(dl, sb, ctx.col(.elevated), @max(ctx.th.radius, 4));
    icons.search(dl, sb.x + 16, sb.y + 15, ctx.col(.faint).u());
    c.ImGui_PushFontFloat(fam.get(.regular), 14 * d.text_scale);
    c.ImGui_PushStyleColorImVec4(c.ImGuiCol_FrameBg, .{ .x = 0, .y = 0, .z = 0, .w = 0 });
    c.ImGui_SetCursorScreenPos(d.v(sb.x + 28, sb.y + 4));
    c.ImGui_SetNextItemWidth(sb.w - 34);
    if (c.ImGui_GetIO().*.KeyCtrl and c.ImGui_IsKeyPressed(c.ImGuiKey_F)) c.ImGui_SetKeyboardFocusHere();
    const enter = c.ImGui_InputTextWithHint("##file-q", i18n.trZ("Buscar no arquivo", "Search in file").ptr, &query, query.len, c.ImGuiInputTextFlags_EnterReturnsTrue);
    if (enter) c.ImGui_SetKeyboardFocusHereEx(-1);
    c.ImGui_PopStyleColor();
    c.ImGui_PopFont();
    if (!std.mem.eql(u8, std.mem.sliceTo(&query, 0), std.mem.sliceTo(&buscado, 0))) {
        buscado = query;
        buscar(j);
    } else if (enter and achados.items.len > 0) {
        const n = achados.items.len;
        achado = if (c.ImGui_GetIO().*.KeyShift) (achado + n - 1) % n else (achado + 1) % n;
        ir_ao_achado = true;
    }
    if (query[0] == 0) return;
    var b: [64]u8 = undefined;
    const n = achados.items.len;
    const t = if (n == 0) i18n.tr("nada achado", "no results") else i18n.fmt(&b, "{d} de {d} · Enter vai para o próximo", "{d} of {d} · Enter goes to the next", .{ achado + 1, n });
    _ = d.textClipped(dl, fam.get(.regular), 13, sb.right() + 12, d.centerY(sb, 13), ctx.col(.muted), t, @max(x + wd - sb.right() - 12, 10));
}

/// As linhas (ou blocos, ou linhas da tabela) com o que foi escrito na busca.
fn buscar(j: *arquivo_ver.Trabalho) void {
    achados.clearRetainingCapacity();
    achado = 0;
    const q = std.mem.sliceTo(&buscado, 0);
    if (q.len == 0) return;
    switch (j.tipo) {
        .texto => for (j.linhas, 0..) |l, i| if (tipos.acha(l, q) != null) achados.append(gpa, @intCast(i)) catch return,
        .markdown => for (j.blocos, 0..) |l, i| if (tipos.acha(l, q) != null) achados.append(gpa, @intCast(i)) catch return,
        .csv, .xlsx => for (tabela.linhas, 0..) |l, i| {
            for (l) |cel| if (tipos.acha(cel, q) != null) {
                achados.append(gpa, @intCast(i)) catch return;
                break;
            };
        },
        .pdf => {},
    }
    ir_ao_achado = achados.items.len > 0;
}

fn atual() ?u32 {
    return if (achado < achados.items.len) achados.items[achado] else null;
}

/// Rola até a linha do achado atual, com as linhas de altura fixa.
fn rolar(row_h: f32, view_h: f32) void {
    if (!ir_ao_achado) return;
    ir_ao_achado = false;
    const a = atual() orelse return;
    c.ImGui_SetScrollY(@max(0, @as(f32, @floatFromInt(a)) * row_h - view_h / 3));
}

// --- Texto ---------------------------------------------------------------------------------------

/// O pedaço de uma linha que é desenhado: uma de 1 MB (JSON sem quebras) não trava a tela.
const max_linha = 3000;

fn corpoTexto(ctx: *d.Ctx, dl: *c.ImDrawList, j: *arquivo_ver.Trabalho, vr: d.Rect) void {
    const f = ctx.mono.get(.regular);
    const fs: f32 = 13.5;
    const row_h = @round(20 * d.text_scale);
    const lang = tipos.lingua(name_buf[0..name_len]);
    const linhas = j.linhas;
    if (estados.len != linhas.len) {
        if (estados.len > 0) gpa.free(estados);
        estados = gpa.alloc(syntax.State, linhas.len) catch &.{};
        var st: syntax.State = .normal;
        var maior: usize = 0;
        for (linhas, 0..) |l, i| {
            if (i < estados.len) estados[i] = st;
            if (lang != .none) {
                var lx = syntax.Lexer.init(lang, l, &st);
                while (lx.next()) |_| {}
            }
            maior = @max(maior, @min(l.len, max_linha));
        }
        largura = @as(f32, @floatFromInt(maior)) * d.width(f, fs, "0");
    }
    rolar(row_h, vr.h);
    var nb: [16]u8 = undefined;
    const gut = d.width(f, 12, std.fmt.bufPrint(&nb, "{d}", .{linhas.len}) catch "0") + 22;
    const o = c.ImGui_GetCursorScreenPos();
    const first: usize = @intFromFloat(@max(0, @floor(c.ImGui_GetScrollY() / row_h)));
    const end = @min(linhas.len, first + @as(usize, @intFromFloat(@ceil(vr.h / row_h))) + 1);
    const q = std.mem.sliceTo(&buscado, 0);
    const dentro = ctx.hovering(vr) and ctx.mouse.x < vr.right() - 16 and ctx.mouse.y < vr.bottom() - 14;
    if (dentro and c.ImGui_IsMouseClicked(0)) sel_a = null;
    for (linhas[@min(first, end)..end], @min(first, end)..) |l, i| {
        const y = o.y + @as(f32, @floatFromInt(i)) * row_h;
        const rr: d.Rect = .{ .x = vr.x, .y = y, .w = vr.w, .h = row_h };
        if (dentro and ctx.mouse.y >= y and ctx.mouse.y < y + row_h) {
            // Arrastar de uma linha para outra marca as duas e as do meio.
            if (c.ImGui_IsMouseClicked(0)) sel_b = i;
            if (c.ImGui_IsMouseDragging(0, 4)) {
                if (sel_a == null) sel_a = sel_b;
                sel_b = i;
            }
        }
        if (sel_a) |a| if (i >= @min(a, sel_b) and i <= @max(a, sel_b)) d.rect(dl, rr, ctx.col(.accent).alpha(0.22), 0);
        if (atual() == @as(u32, @intCast(i))) d.rect(dl, rr, ctx.col(.idle).alpha(0.16), 0);
        const tx = o.x + gut;
        const ty = d.centerY(rr, fs);
        const vis = d.utf8Prefix(l, max_linha);
        if (q.len > 0) {
            var k: usize = 0;
            while (tipos.acha(vis[k..], q)) |p| {
                const a = tx + d.width(f, fs, vis[0 .. k + p]);
                const w = d.width(f, fs, vis[k + p ..][0..q.len]);
                d.rect(dl, .{ .x = a, .y = y + 1, .w = w, .h = row_h - 2 }, ctx.col(.idle).alpha(0.4), 2);
                k += p + q.len;
            }
        }
        if (lang == .none or i >= estados.len) {
            d.text(dl, f, fs, tx, ty, ctx.col(.text), vis);
        } else {
            var st = estados[i];
            var lx = syntax.Lexer.init(lang, vis, &st);
            var px = tx;
            while (lx.next()) |t| {
                d.text(dl, f, fs, px, ty, rich.tokenColor(ctx.th, t.kind, ctx.col(.text), false), t.text);
                px += d.width(f, fs, t.text);
            }
        }
        // O número fica parado quando o texto anda para o lado.
        const num = std.fmt.bufPrint(&nb, "{d}", .{i + 1}) catch "";
        d.rect(dl, .{ .x = vr.x, .y = y, .w = gut - 8, .h = row_h }, ctx.col(.surface), 0);
        d.text(dl, f, 12, vr.x + gut - 14 - d.width(f, 12, num), d.centerY(rr, 12), ctx.col(.faint), num);
        qa.mark(rr, "file-line:{d}", .{i + 1});
    }
    c.ImGui_SetCursorScreenPos(d.v(o.x, o.y + @as(f32, @floatFromInt(linhas.len)) * row_h));
    c.ImGui_Dummy(d.v(gut + largura + 24, 1));
}

// --- Markdown ------------------------------------------------------------------------------------

fn corpoMd(ctx: *d.Ctx, dl: *c.ImDrawList, j: *arquivo_ver.Trabalho, vr: d.Rect) void {
    const w = @min(vr.w - 48, 820);
    const x = vr.x + (vr.w - w) / 2;
    const fs = ctx.th.font_size;
    const o: rich.Opts = .{
        .family = ctx.ui,
        .size = fs,
        .line_h = @round(fs * 1.45 * d.text_scale),
        .color = ctx.col(.text),
        .reveal_spoilers = true,
        .ctx = ctx,
        // Todo link de um arquivo pergunta antes de abrir o navegador.
        .from_card = true,
    };
    if (blocos.len != j.blocos.len) {
        blocos = gpa.alloc(Bloco, j.blocos.len) catch return;
        for (blocos, j.blocos) |*b, s| b.* = .{ .h = palpite(s, w, o) };
    }
    if (blocos_w != w) {
        blocos_w = w;
        for (blocos, j.blocos) |*b, s| b.* = .{ .spans = b.spans, .lido = b.lido, .h = palpite(s, w, o) };
    }
    const orig = c.ImGui_GetCursorScreenPos();
    const topo = c.ImGui_GetScrollY();
    if (ir_ao_achado) {
        ir_ao_achado = false;
        if (atual()) |a| {
            var h: f32 = 0;
            for (blocos[0..a]) |b| h += b.h;
            c.ImGui_SetScrollY(@max(0, h - vr.h / 3));
        }
    }
    var y: f32 = 8;
    for (blocos, j.blocos, 0..) |*b, s, i| {
        defer y += b.h;
        if (y + b.h < topo or y > topo + vr.h) continue;
        const sy = orig.y + y;
        if (s.len == 0) {
            d.line(dl, x, sy + b.h / 2, x + w, sy + b.h / 2, ctx.col(.border), 1);
            continue;
        }
        if (!b.lido) {
            b.lido = true;
            b.spans = md.parse(gpa, s) catch &.{};
        }
        const alto = rich.layout(null, ctx.store, ctx.th, b.spans, 0, 0, w, o, ctx.mouse).h;
        b.h = alto + 12;
        const br: d.Rect = .{ .x = x, .y = sy, .w = w, .h = alto };
        if (atual() == @as(u32, @intCast(i))) d.rect(dl, .{ .x = x - 10, .y = sy - 4, .w = w + 20, .h = alto + 8 }, ctx.col(.idle).alpha(0.14), 4);
        _ = rich.layout(dl, ctx.store, ctx.th, b.spans, x, sy, w, o, ctx.mouse);
        qa.mark(br, "file-block:{d}", .{i});
    }
    c.ImGui_SetCursorScreenPos(d.v(orig.x, orig.y + y));
    c.ImGui_Dummy(d.v(1, 12));
}

/// A altura de um bloco antes de ele aparecer (depois, a medida).
fn palpite(s: []const u8, w: f32, o: rich.Opts) f32 {
    var n: f32 = 0;
    var it = std.mem.splitScalar(u8, s, '\n');
    while (it.next()) |l| n += @max(1, @ceil(@as(f32, @floatFromInt(l.len)) * o.size * 0.5 / w));
    return n * o.line_h + 12;
}

// --- Planilha ------------------------------------------------------------------------------------

/// O texto de uma célula numa linha só, e curto o bastante para a tela.
fn celula(buf: *[200]u8, s: []const u8) []const u8 {
    const p = d.utf8Prefix(s, buf.len);
    for (p, 0..) |ch, i| buf[i] = if (ch < ' ') ' ' else ch;
    return buf[0..p.len];
}

fn medirColunas(ctx: *d.Ctx) void {
    const f = ctx.ui.get(.semibold);
    var b: [200]u8 = undefined;
    for (cols[0..tabela.colunas], 0..) |*w, k| {
        w.* = 48;
        for (tabela.linhas[0..@min(tabela.linhas.len, 300)]) |l| if (k < l.len) {
            w.* = @max(w.*, @min(d.width(f, 13, celula(&b, l[k])) + 20, 320));
        };
    }
}

/// "1.234,56", "-12%", "R$ 10": alinhado à direita.
fn numero(s: []const u8) bool {
    const t = std.mem.trim(u8, s, " R$€%+-()");
    return t.len > 0 and std.mem.indexOfNone(u8, t, "0123456789.,") == null;
}

fn corpoTabela(ctx: *d.Ctx, dl: *c.ImDrawList, vr: d.Rect) void {
    if (falha_n != .nenhuma) return d.text(dl, ctx.ui.get(.regular), 13.5, vr.x + 10, vr.y + 6, ctx.col(.danger), falhaText(.xlsx, falha_n));
    if (n_atual == 0) return girando(ctx, dl, vr.x + 10, vr.y + 6);
    if (tabela.linhas.len == 0) return d.text(dl, ctx.ui.get(.regular), 13.5, vr.x + 10, vr.y + 6, ctx.col(.muted), i18n.tr("Esta aba está vazia.", "This sheet is empty."));
    const row_h = @round(26 * d.text_scale);
    const f = ctx.ui.get(.regular);
    rolar(row_h, vr.h);
    var nb: [16]u8 = undefined;
    const gut = d.width(f, 12, std.fmt.bufPrint(&nb, "{d}", .{tabela.linhas.len}) catch "0") + 18;
    const o = c.ImGui_GetCursorScreenPos();
    var total: f32 = gut;
    for (cols[0..tabela.colunas]) |w| total += w;
    const first: usize = @intFromFloat(@max(0, @floor(c.ImGui_GetScrollY() / row_h)));
    const end = @min(tabela.linhas.len, first + @as(usize, @intFromFloat(@ceil(vr.h / row_h))) + 1);
    const q = std.mem.sliceTo(&buscado, 0);
    var cb: [200]u8 = undefined;
    // A primeira linha é o cabeçalho e fica presa em cima: vai por último, por cima das outras.
    var i: usize = @max(1, first);
    var cab = end <= 1;
    while (true) : (i += 1) {
        if (i >= end) {
            if (cab and i > end) break;
            cab = true;
        }
        const li: usize = if (cab) 0 else i;
        const l = tabela.linhas[li];
        const y = if (cab) vr.y else o.y + @as(f32, @floatFromInt(li)) * row_h;
        const rr: d.Rect = .{ .x = vr.x, .y = y, .w = vr.w, .h = row_h };
        if (cab) d.rect(dl, rr, ctx.col(.elevated).alpha(1), 0) else if (li % 2 == 0) d.rect(dl, rr, ctx.col(.text).alpha(0.03), 0);
        if (atual() == @as(u32, @intCast(li))) d.rect(dl, rr, ctx.col(.idle).alpha(0.16), 0);
        var x = o.x + gut;
        for (l, 0..) |cel, k| {
            const w = cols[k];
            defer x += w;
            if (x > vr.right() or x + w < vr.x) continue;
            const fc = if (cab) ctx.ui.get(.semibold) else f;
            const t = celula(&cb, cel);
            if (tipos.acha(cel, q) != null) d.rect(dl, .{ .x = x + 1, .y = y + 2, .w = w - 2, .h = row_h - 4 }, ctx.col(.idle).alpha(0.35), 3);
            const tw = d.width(fc, 13, t);
            const tx = if (!cab and numero(cel) and tw < w - 20) x + w - 10 - tw else x + 10;
            _ = d.textClipped(dl, fc, 13, tx, d.centerY(rr, 13), ctx.col(.text), t, w - 18);
            const cr: d.Rect = .{ .x = x, .y = y, .w = w, .h = row_h };
            if (tw > w - 18 or t.len < cel.len) d.tip(ctx, cr, d.utf8Prefix(cel, 600), ctx.hovering(cr));
            if (li < 200) qa.mark(cr, "file-cell:{d}:{d}", .{ li, k });
        }
        x = o.x + gut;
        for (cols[0..tabela.colunas]) |w| {
            if (x >= vr.x and x <= vr.right()) d.line(dl, x, y, x, y + row_h, ctx.col(.border).alpha(0.6), 1);
            x += w;
        }
        d.line(dl, vr.x, y + row_h, vr.right(), y + row_h, ctx.col(.border).alpha(if (cab) 1 else 0.4), 1);
        const num = std.fmt.bufPrint(&nb, "{d}", .{li + 1}) catch "";
        d.rect(dl, .{ .x = vr.x, .y = y, .w = gut - 1, .h = row_h }, ctx.col(.elevated).alpha(1), 0);
        d.text(dl, f, 12, vr.x + gut - 9 - d.width(f, 12, num), d.centerY(rr, 12), ctx.col(.faint), num);
        if (cab) break;
    }
    c.ImGui_SetCursorScreenPos(d.v(o.x, o.y + @as(f32, @floatFromInt(tabela.linhas.len)) * row_h));
    c.ImGui_Dummy(d.v(total + 12, 1));
}

fn abas(ctx: *d.Ctx, dl: *c.ImDrawList, j: *arquivo_ver.Trabalho, x0: f32, y: f32, wd: f32) void {
    var x = x0;
    const f = ctx.ui.get(.semibold);
    for (j.abas, 1..) |a, n| {
        const nome = d.utf8Prefix(a.nome, 40);
        const w = d.width(f, 12.5, nome) + 22;
        if (x + w > x0 + wd) break;
        const r: d.Rect = .{ .x = x, .y = y, .w = w, .h = 25 };
        const h = d.hit(ctx, 0x2E200 + n, r);
        qa.mark(r, "file-tab:{d}", .{n});
        const on = n == n_pedido;
        d.rect(dl, r, if (on) ctx.col(.accent).alpha(0.28) else ctx.col(.text).alpha(if (h.hovered) 0.1 else 0.05), 6);
        d.text(dl, f, 12.5, x + 11, d.centerY(r, 12.5), ctx.col(if (on) .text else .muted), nome);
        if (h.clicked) irPara(@intCast(n));
        x += w + 6;
    }
}

fn irPara(n: u32) void {
    n_pedido = n;
}

// --- PDF -----------------------------------------------------------------------------------------

fn navPdf(ctx: *d.Ctx, dl: *c.ImDrawList, j: *arquivo_ver.Trabalho, x: f32, y: f32, wd: f32) void {
    const fam = ctx.ui;
    var b: [64]u8 = undefined;
    const t = i18n.fmt(&b, "Página {d} de {d}", "Page {d} of {d}", .{ n_pedido, j.paginas });
    const tw = @max(d.width(fam.get(.semibold), 13.5, t), 110);
    const total = 30 + 12 + tw + 12 + 30;
    const x0 = x + (wd - total) / 2;
    const er: d.Rect = .{ .x = x0, .y = y, .w = 30, .h = 28 };
    const dr: d.Rect = .{ .x = x0 + total - 30, .y = y, .w = 30, .h = 28 };
    qa.mark(er, "file-prev", .{});
    qa.mark(dr, "file-next", .{});
    const antes = inbox.button(ctx, dl, 0x2E110, er, "‹", false) or c.ImGui_IsKeyPressed(c.ImGuiKey_LeftArrow) or c.ImGui_IsKeyPressed(c.ImGuiKey_PageUp);
    const depois = inbox.button(ctx, dl, 0x2E111, dr, "›", false) or c.ImGui_IsKeyPressed(c.ImGuiKey_RightArrow) or c.ImGui_IsKeyPressed(c.ImGuiKey_PageDown);
    if (antes and n_pedido > 1) irPara(n_pedido - 1);
    if (depois and n_pedido < j.paginas) irPara(n_pedido + 1);
    if (c.ImGui_IsKeyPressed(c.ImGuiKey_Home)) irPara(1);
    if (c.ImGui_IsKeyPressed(c.ImGuiKey_End)) irPara(j.paginas);
    d.text(dl, fam.get(.semibold), 13.5, er.right() + 12 + (tw - d.width(fam.get(.semibold), 13.5, t)) / 2, d.centerY(er, 13.5), ctx.col(.text), t);
}

fn corpoPdf(ctx: *d.Ctx, dl: *c.ImDrawList, j: *arquivo_ver.Trabalho, vr: d.Rect) void {
    _ = j;
    if (n_atual == n_pedido and falha_n != .nenhuma) {
        const h = inbox.wrapText(dl, ctx.ui.get(.regular), 13.5, vr.x + 10, vr.y + 6, vr.w - 20, falhaText(.pdf, falha_n), 4, ctx.col(.danger));
        return qa.mark(.{ .x = vr.x + 10, .y = vr.y + 6, .w = vr.w - 20, .h = h }, "file-failed", .{});
    }
    const t = tex orelse return girando(ctx, dl, vr.x + 10, vr.y + 6);
    const w = @min(vr.w - 40, tex_w);
    const h = tex_h * w / tex_w;
    const o = c.ImGui_GetCursorScreenPos();
    const r: d.Rect = .{ .x = vr.x + (vr.w - w) / 2, .y = o.y + 4, .w = w, .h = h };
    const ref: c.ImTextureRef = .{ ._TexData = null, ._TexID = @intFromPtr(t) };
    c.ImDrawList_AddImageEx(dl, ref, d.v(r.x, r.y), d.v(r.right(), r.bottom()), d.v(0, 0), d.v(1, 1), d.Rgba.white.col(if (n_atual == n_pedido) 1 else 0.5));
    if (n_atual == n_pedido) qa.mark(r, "file-page:{d}", .{n_atual}) else anim.every(50);
    c.ImGui_SetCursorScreenPos(d.v(o.x, r.bottom()));
    c.ImGui_Dummy(d.v(1, 8));
}

// --- QA ------------------------------------------------------------------------------------------

pub fn qaPagina() ?struct { n: u32, w: f32, h: f32 } {
    return if (tex != null) .{ .n = n_atual, .w = tex_w, .h = tex_h } else null;
}
pub fn qaAchados() usize {
    return achados.items.len;
}
pub fn qaTabela() planilha.Tabela {
    return tabela;
}
pub fn qaTrabalhando() bool {
    const j = job orelse return false;
    return j.fase.load(.acquire) == .baixando or (j.fase.load(.acquire) == .pronto and (j.tipo == .xlsx or j.tipo == .pdf) and n_atual != n_pedido);
}
