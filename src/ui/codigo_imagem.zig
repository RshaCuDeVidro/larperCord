//! "Imagem" num bloco de código (e no visor de arquivos): o código colorido numa moldura com
//! fundo, pronto para copiar, anexar ou salvar em PNG. A prévia e o arquivo são o mesmo desenho
//! (`desenhar`): o arquivo sai de uma textura do dobro do tamanho, lida de volta depois do
//! quadro. Nada vai para site nenhum.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const rich = @import("rich.zig");
const syntax = @import("syntax.zig");
const moldura = @import("moldura.zig");
const pecas = @import("mesa_pecas.zig");
const camada = @import("camada.zig");
const copiar = @import("legenda_copiar.zig");
const exportar_ui = @import("exportar.zig");
const png = @import("../core/png_escrita.zig");
const temporarios = @import("../platform/temporarios.zig");

const gpa = std.heap.c_allocator;
const colunas = 110;
pub const max_linhas = 150;
const max_bytes = 64 * 1024;

/// Uma fileira da imagem: a linha do código e o pedaço dela.
const Fileira = struct { linha: u32, de: u32, ate: u32 };

var texto: []u8 = &.{};
var linhas: std.ArrayList([]const u8) = .empty;
var fileiras: std.ArrayList(Fileira) = .empty;
var lang: syntax.Lang = .none;
var cortado = false;
var aberta = false;
var surgindo = false;
var fundo: usize = 0;
var numeros = false;
var rolagem: f32 = 0;

const Destino = enum { copiar, anexar, salvar };
/// Um pedido andando: desenha uma vez para as letras entrarem na textura delas, e na segunda
/// lê os pixels; o PNG é feito numa thread.
var pedido: ?Destino = null;
var passo: u8 = 0;
var retrato_dl: c.ImDrawList = std.mem.zeroes(c.ImDrawList);
var cores: std.ArrayList(c.SDL_FColor) = .empty;
var px_w: u32 = 0;
var px_h: u32 = 0;
var foto: ?*c.SDL_Surface = null;
var fase: std.atomic.Value(u8) = .init(0);
var saida: ?[]u8 = null;

/// Os fundos: duas cores na diagonal. O último é sem fundo (vazado).
const fundos = [_][2]u32{ .{ 0x5B6EF5, 0xB05CF0 }, .{ 0xFF7A59, 0xF0418C }, .{ 0x12B886, 0x1C7ED6 }, .{ 0x2B2F3A, 0x14161C }, .{ 0, 0 } };

pub fn isOpen() bool {
    return aberta;
}

pub fn open(ctx: *d.Ctx, codigo: []const u8, l: syntax.Lang) void {
    abrir(ctx.st, codigo, l);
}

pub fn abrir(st_: anytype, codigo: []const u8, l: syntax.Lang) void {
    if (pedido != null) return;
    limpar();
    const t = d.utf8Prefix(std.mem.trimEnd(u8, codigo, " \t\r\n"), max_bytes);
    if (t.len == 0) return;
    cortado = t.len < std.mem.trimEnd(u8, codigo, " \t\r\n").len;
    // Tabulação vira espaços, e o que não se desenha sai.
    var out: std.ArrayList(u8) = .empty;
    for (t) |ch| switch (ch) {
        '\t' => out.appendSlice(gpa, "    ") catch return,
        '\n', ' '...'~', 0x80...0xFF => out.append(gpa, ch) catch return,
        else => {},
    };
    texto = out.toOwnedSlice(gpa) catch return;
    var it = std.mem.splitScalar(u8, texto, '\n');
    while (it.next()) |ln| {
        const n: u32 = @intCast(linhas.items.len);
        linhas.append(gpa, ln) catch return;
        // Uma linha comprida continua na fileira de baixo.
        var de: usize = 0;
        while (true) {
            var ate = de;
            var k: usize = 0;
            while (ate < ln.len and k < colunas) : (k += 1) ate = @min(ate + (std.unicode.utf8ByteSequenceLength(ln[ate]) catch 1), ln.len);
            if (fileiras.items.len == max_linhas) break;
            fileiras.append(gpa, .{ .linha = n, .de = @intCast(de), .ate = @intCast(ate) }) catch return;
            de = ate;
            if (de >= ln.len) break;
        }
        if (fileiras.items.len == max_linhas) {
            cortado = cortado or it.next() != null or de < ln.len;
            break;
        }
    }
    lang = l;
    aberta = true;
    surgindo = true;
    rolagem = 0;
    st_.focus_input = false;
}

fn limpar() void {
    aberta = false;
    if (texto.len > 0) gpa.free(texto);
    texto = &.{};
    linhas.clearAndFree(gpa);
    fileiras.clearAndFree(gpa);
}

fn fechar() void {
    // Com um pedido andando, o texto ainda é usado.
    if (pedido == null) limpar();
}

pub fn shutdown() void {
    while (fase.load(.acquire) == 1) c.SDL_Delay(2);
    if (saida) |s| gpa.free(s);
    saida = null;
    if (foto) |s| c.SDL_DestroySurface(s);
    foto = null;
    limpar();
    if (retrato_dl._Data != null) c.ImDrawList__ClearFreeMemory(&retrato_dl);
    cores.clearAndFree(gpa);
}

const fs: f32 = 14;
const alt: f32 = 21;
const borda: f32 = 32;
const topo: f32 = 40;
const dentro: f32 = 20;

fn calha(ctx: *d.Ctx, k: f32) f32 {
    if (!numeros) return 0;
    var b: [12]u8 = undefined;
    const n = std.fmt.bufPrint(&b, "{d}", .{linhas.items.len}) catch "0";
    return d.width(ctx.mono.get(.regular), fs * k, n) + 18 * k;
}

/// O tamanho da imagem, sem ampliar. A letra anda em pixels inteiros: a largura é a do tamanho
/// em que ela vai ser desenhada (`k`), senão uma linha comprida passa da moldura.
fn medida(ctx: *d.Ctx, k: f32) [2]f32 {
    var w: f32 = 260;
    for (fileiras.items) |f| w = @max(w, d.width(ctx.mono.get(.regular), fs * k, linhas.items[f.linha][f.de..f.ate]) / k);
    return .{ @ceil(w + calha(ctx, k) / k + 2 * (dentro + borda)), @ceil(@as(f32, @floatFromInt(fileiras.items.len)) * alt + topo + dentro + 2 * borda) };
}

fn desenhar(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, k: f32) void {
    const m = medida(ctx, k);
    const f = fundos[fundo];
    const vazado = fundo == fundos.len - 1;
    if (!vazado) {
        const a = d.Rgba.hex(f[0]);
        const b = d.Rgba.hex(f[1]);
        const meio = a.mix(b, 0.5);
        c.ImDrawList_AddRectFilledMultiColor(dl, d.v(x, y), d.v(x + m[0] * k, y + m[1] * k), a.u(), meio.u(), b.u(), meio.u());
    }
    const r: d.Rect = .{ .x = x + borda * k, .y = y + borda * k, .w = (m[0] - 2 * borda) * k, .h = (m[1] - 2 * borda) * k };
    if (!vazado) for (0..5) |i| {
        const e: f32 = @as(f32, @floatFromInt(5 - i)) * 3 * k;
        d.rect(dl, .{ .x = r.x - e, .y = r.y - e + 6 * k, .w = r.w + 2 * e, .h = r.h + 2 * e }, d.Rgba.black.alpha(0.05), 10 * k + e);
    };
    d.rect(dl, r, moldura.corFundo(ctx).alpha(1), 10 * k);
    for ([_]u32{ 0xFF5F57, 0xFEBC2E, 0x28C840 }, 0..) |cor, i|
        d.circle(dl, r.x + (20 + @as(f32, @floatFromInt(i)) * 18) * k, r.y + 19 * k, 5.5 * k, d.Rgba.hex(cor));
    const mono = ctx.mono.get(.regular);
    const x0 = r.x + dentro * k + calha(ctx, k);
    var st: syntax.State = .normal;
    var i: usize = 0;
    while (i < fileiras.items.len) {
        // As fileiras de uma linha juntas: o realce lê a linha inteira uma vez só.
        const li = fileiras.items[i].linha;
        const ln = linhas.items[li];
        var fim = i;
        while (fim < fileiras.items.len and fileiras.items[fim].linha == li) fim += 1;
        if (numeros) {
            var nb: [12]u8 = undefined;
            const n = std.fmt.bufPrint(&nb, "{d}", .{li + 1}) catch "";
            d.text(dl, mono, fs * k, x0 - 18 * k - d.width(mono, fs * k, n), r.y + (topo + @as(f32, @floatFromInt(i)) * alt) * k, ctx.col(.faint), n);
        }
        var at = i;
        var tx = x0;
        var lx = syntax.Lexer.init(lang, ln, &st);
        while (at < fim) {
            const inteiro: syntax.Token = if (lang == .none) .{ .text = ln, .kind = .plain } else lx.next() orelse break;
            var de = @intFromPtr(inteiro.text.ptr) - @intFromPtr(ln.ptr);
            const ate = de + inteiro.text.len;
            while (de < ate and at < fim) {
                const parte = ln[de..@min(ate, fileiras.items[at].ate)];
                if (parte.len > 0) {
                    d.text(dl, mono, fs * k, tx, r.y + (topo + @as(f32, @floatFromInt(at)) * alt) * k, rich.tokenColor(ctx.th, inteiro.kind, ctx.col(.text), false), parte);
                    tx += d.width(mono, fs * k, parte);
                }
                de += parte.len;
                if (de >= fileiras.items[at].ate) {
                    at += 1;
                    tx = x0;
                }
            }
            if (lang == .none) break;
        }
        // Uma linha cortada no fim da imagem ainda conta para o realce, mas nada vem depois dela.
        i = fim;
    }
}

fn escala(ctx: *d.Ctx) f32 {
    const m1 = medida(ctx, 1);
    return @min(2, 8000 / @max(m1[0], m1[1]));
}

/// Monta a lista do arquivo e pede que ela vá para uma textura neste quadro.
fn retratar(ctx: *d.Ctx, dl: *c.ImDrawList) void {
    const l = &retrato_dl;
    const k = escala(ctx);
    const m = medida(ctx, k);
    px_w = @trunc(@ceil(m[0] * k));
    px_h = @trunc(@ceil(m[1] * k));
    l._Data = c.ImGui_GetDrawListSharedData();
    c.ImDrawList__ResetForNewFrame(l);
    l.Flags = dl.*.Flags;
    l._FringeScale = 1;
    l._InvFringeScale = 1;
    l._FringeScaleIsInteger = true;
    c.ImDrawList_PushClipRect(l, d.v(0, 0), d.v(@floatFromInt(px_w), @floatFromInt(px_h)), false);
    c.ImDrawList_PushTexture(l, dl.*._CmdHeader.TexRef);
    desenhar(ctx, l, 0, 0, k);
    passo += 1;
    if (passo < 3) return anim.every(16);
    c.ImDrawList_AddCallbackEx(dl, &fotografar, @ptrCast(ctx.images.renderer), 0);
    camada.marcarMudou();
}

fn fotografar(_: [*c]const c.ImDrawList, cmd: [*c]const c.ImDrawCmd) callconv(.c) void {
    const r: *c.SDL_Renderer = @ptrCast(@alignCast(cmd.*.UserCallbackData orelse return));
    if (foto != null) return;
    const w: c_int = @intCast(px_w);
    const h: c_int = @intCast(px_h);
    const t = c.SDL_CreateTexture(r, c.SDL_PIXELFORMAT_ARGB8888, c.SDL_TEXTUREACCESS_TARGET, w, h) orelse return;
    defer c.SDL_DestroyTexture(t);
    if (camada.pintar(r, t, &retrato_dl, &cores, @floatFromInt(w), @floatFromInt(h), &ler)) return;
}

fn ler(r: *c.SDL_Renderer) void {
    foto = c.SDL_RenderReadPixels(r, null);
}

fn codificar(_: ?*anyopaque) callconv(.c) c_int {
    saida = codificarFoto() catch null;
    fase.store(2, .release);
    exportar_ui.wakeUi();
    return 0;
}

fn codificarFoto() ![]u8 {
    const s = c.SDL_ConvertSurface(foto, c.SDL_PIXELFORMAT_RGBA32) orelse return error.Conversao;
    defer c.SDL_DestroySurface(s);
    const w: usize = @intCast(s.*.w);
    const h: usize = @intCast(s.*.h);
    const pitch: usize = @intCast(s.*.pitch);
    const px = @as([*]u8, @ptrCast(s.*.pixels orelse return error.Conversao))[0 .. pitch * h];
    // A textura guarda a cor já multiplicada pelo alfa; o PNG quer a cor de verdade.
    for (0..h) |y| for (0..w) |x| {
        const p = px[y * pitch + x * 4 ..][0..4];
        const a: u32 = p[3];
        if (a != 0 and a != 255) for (p[0..3]) |*v| {
            v.* = @intCast(@min((@as(u32, v.*) * 255 + a / 2) / a, 255));
        };
    };
    return png.codificar(gpa, px, @intCast(w), @intCast(h), pitch);
}

fn entregar(ctx: *d.Ctx) void {
    const para = pedido.?;
    fase.store(0, .release);
    pedido = null;
    if (foto) |s| c.SDL_DestroySurface(s);
    foto = null;
    const bytes = saida orelse return falhou(ctx);
    saida = null;
    defer gpa.free(bytes);
    const nome = i18n.tr("código.png", "code.png");
    if (para == .salvar) {
        exportar_ui.salvarBytes(ctx, nome, bytes);
        return fechar();
    }
    var pb: [1100]u8 = undefined;
    const path = temporarios.novo(&pb, nome) orelse return falhou(ctx);
    if (!c.SDL_SaveFile(path.ptr, bytes.ptr, bytes.len)) return falhou(ctx);
    if (para == .copiar) {
        if (!copiar.arquivo(path, "image/png")) return falhou(ctx);
        ctx.st.showToast(ctx.now_ms, false, "imagem copiada", "image copied", .{});
    } else ctx.act(.{ .anexar_temporario = ctx.st.gpa.dupeSentinel(u8, path, 0) catch return falhou(ctx) });
    fechar();
}

fn falhou(ctx: *d.Ctx) void {
    ctx.st.showToast(ctx.now_ms, true, "não consegui fazer a imagem", "couldn't make the image", .{});
}

pub fn draw(ctx: *d.Ctx) void {
    if (!aberta) return;
    const win = ctx.win;
    c.ImGui_SetNextWindowPos(d.v(win.x, win.y), 0);
    c.ImGui_SetNextWindowSize(d.v(win.w, win.h), 0);
    if (surgindo) c.ImGui_SetNextWindowFocus();
    _ = c.ImGui_Begin("##codigo-imagem", null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoBackground |
        c.ImGuiWindowFlags_NoSavedSettings | c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoScrollWithMouse);
    defer c.ImGui_End();
    const dl = c.ImGui_GetWindowDrawList();
    const antes = ctx.dl;
    ctx.dl = dl;
    defer ctx.dl = antes;
    d.rect(dl, win, d.Rgba.black.alpha(0.6), 0);
    const w = @min(860, win.w - 32);
    const h = @min(640, win.h - 48);
    const r: d.Rect = .{ .x = win.x + (win.w - w) / 2, .y = win.y + (win.h - h) / 2, .w = w, .h = h };
    qa.mark(r, "code-image", .{});
    const top = moldura.dialogo(ctx, dl, r, .{
        .titulo = i18n.tr("Código como imagem", "Code as an image"),
        .sub = if (cortado) i18n.tr("o código é comprido: só o começo entra", "the code is long: only the beginning fits") else i18n.tr("com as cores do seu tema", "with your theme's colors"),
        .fechar = .{ .id = 0x2F100, .marca = "code-image-close" },
    });
    const fora = !surgindo and c.ImGui_IsMouseClicked(0) and !r.contains(ctx.mouse.x, ctx.mouse.y);
    surgindo = false;
    if (pedido == null and (top.fechou or fora or c.ImGui_IsKeyPressed(c.ImGuiKey_Escape))) return fechar();

    // As opções.
    var x = r.x + 18;
    const y = top.faixa.bottom() + 12;
    for (fundos, 0..) |f, i| {
        const br: d.Rect = .{ .x = x, .y = y, .w = 34, .h = 26 };
        x += 42;
        qa.mark(br, "code-image-bg:{d}", .{i});
        const hb = d.hit(ctx, 0x2F110 + i, br);
        const rad = @min(ctx.th.radius, 7);
        if (i == fundos.len - 1) {
            d.rect(dl, br, ctx.col(.elevated), rad);
            d.line(dl, br.x + 8, br.bottom() - 6, br.right() - 8, br.y + 6, ctx.col(.danger), 1.6);
        } else d.rect(dl, br, d.Rgba.hex(f[0]).mix(d.Rgba.hex(f[1]), 0.5), rad);
        d.border(dl, br, if (i == fundo) ctx.col(.text) else ctx.col(.border), rad, if (i == fundo) 2 else 1);
        d.tip(ctx, br, if (i == fundos.len - 1) i18n.tr("Sem fundo", "No background") else i18n.tr("Fundo", "Background"), hb.hovered);
        if (hb.clicked and pedido == null) fundo = i;
    }
    const nl = i18n.tr("Números das linhas", "Line numbers");
    const nr: d.Rect = .{ .x = x + 8, .y = y, .w = pecas.larguraChip(ctx, nl), .h = 26 };
    qa.mark(nr, "code-image-numbers", .{});
    if (pecas.chip(ctx, dl, 0x2F118, nr, nl, numeros).clicked and pedido == null) numeros = !numeros;

    // A prévia inteira, se der para ler; um código comprido mostra o que couber, e a roda anda.
    const rod_h: f32 = 60;
    const area: d.Rect = .{ .x = r.x + 18, .y = y + 38, .w = r.w - 36, .h = r.bottom() - rod_h - y - 50 };
    const m1 = medida(ctx, 1);
    const k1 = @min(area.w / m1[0], @max(area.h / m1[1], 0.6), 1);
    const k = @min(k1, area.w / medida(ctx, k1)[0]);
    const m = medida(ctx, k);
    const sobra = @max(m[1] * k - area.h, 0);
    if (sobra > 0 and ctx.hovering(area)) rolagem -= ctx.io.*.MouseWheel * 60;
    rolagem = std.math.clamp(rolagem, 0, sobra);
    d.rect(dl, area, ctx.col(.rail).alpha(0.5), @min(ctx.th.radius, 8));
    c.ImDrawList_PushClipRect(dl, d.v(area.x, area.y), d.v(area.right(), area.bottom()), true);
    desenhar(ctx, dl, area.x + (area.w - m[0] * k) / 2, if (sobra > 0) area.y - rolagem else area.y + (area.h - m[1] * k) / 2, k);
    c.ImDrawList_PopClipRect(dl);

    const livre = pedido == null;
    var bx = r.right() - 18;
    const Botao = struct { l: []const u8, para: Destino, marca: []const u8 };
    for ([_]Botao{
        .{ .l = i18n.tr("Copiar imagem", "Copy image"), .para = .copiar, .marca = "code-image-copy" },
        .{ .l = i18n.tr("Anexar", "Attach"), .para = .anexar, .marca = "code-image-attach" },
        .{ .l = i18n.tr("Salvar", "Save"), .para = .salvar, .marca = "code-image-save" },
    }, 0..) |b, i| {
        const bw = moldura.larguraBotao(ctx, b.l);
        const br: d.Rect = .{ .x = bx - bw, .y = r.bottom() - 46, .w = bw, .h = 32 };
        bx -= bw + 8;
        qa.mark(br, "{s}", .{b.marca});
        if (moldura.botao(ctx, dl, 0x2F120 + i, br, b.l, if (i == 0) .primario else .secundario, livre)) {
            pedido = b.para;
            passo = 0;
        }
    }
    if (pedido == null) return;
    anim.every(30);
    if (fase.load(.acquire) == 2) return entregar(ctx);
    if (fase.load(.acquire) == 1) return;
    if (foto != null) {
        fase.store(1, .release);
        if (c.SDL_CreateThread(codificar, "codigo-png", null)) |t| c.SDL_DetachThread(t) else _ = codificar(null);
    } else if (passo > 30) {
        pedido = null;
        falhou(ctx);
    } else retratar(ctx, dl);
}
