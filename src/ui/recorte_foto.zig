//! Recortar a foto da conta antes de mandar: a imagem escolhida (pelo menu do painel ou
//! pela foto de Configurações → Minha conta) abre aqui num quadrado com o círculo de como
//! o Discord vai mostrar. Arrastar move, a roda do mouse e a barra de baixo dão zoom.
//! Pronto recorta o quadrado, reduz para até `lado_saida` pixels, grava um PNG na pasta
//! temporária nossa (platform/temporarios.zig) e manda (app_conta.zig `setAvatar`). O
//! arquivo da pessoa não muda.
//!
//! GIF não passa por aqui: recortar perderia a animação, então vai inteiro, como antes.
//! A imagem fica na memória só enquanto a janela está aberta. Enter = Pronto, Esc =
//! Cancelar.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const popup = @import("popup.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const images = @import("images.zig");
const state = @import("state.zig");
const ie = @import("../core/imagem_edicao.zig");
const metadados = @import("../core/metadados.zig");
const png_escrita = @import("../core/png_escrita.zig");
const temporarios = @import("../platform/temporarios.zig");
const editor = @import("editor_imagem.zig");

const alloc = std.heap.c_allocator;

/// O lado da foto que sai (o Discord mostra até 1024).
const lado_saida: u32 = 1024;
/// O lado maior da prévia na tela.
const lado_previa: u32 = 1024;
/// Zoom máximo: o quadrado chega a 1/8 do lado menor da imagem.
const zoom_max: f32 = 8;
/// O lado do quadrado de recorte na tela: até 320, menos numa janela pequena (ou com a
/// interface grande), para o painel caber inteiro. Medido a cada quadro (`medir`).
var lado_tela: f32 = 320;

/// O quadrado que cabe na janela com a moldura do painel (60 de cada lado, 190 de
/// título, zoom e botões).
fn medir(win: d.Rect) f32 {
    return std.math.clamp(@min(win.w - 24 - 120, win.h - 24 - 190), 120, 320);
}

const Recorte = struct {
    px: []u8,
    w: u32,
    h: u32,
    prev: []u8,
    pw: u32,
    ph: u32,
    tex: ?*c.SDL_Texture,
    /// 1 = o quadrado tem o lado menor da imagem inteiro.
    zoom: f32 = 1,
    /// O centro do quadrado, em pixels da imagem.
    cx: f32,
    cy: f32,
    /// Arrastando: onde o mouse e o centro estavam quando começou.
    arrasto: ?struct { mx: f32, my: f32, cx: f32, cy: f32 } = null,

    /// O lado do quadrado em pixels da imagem.
    fn lado(r: *const Recorte) f32 {
        return @as(f32, @floatFromInt(@min(r.w, r.h))) / r.zoom;
    }
    /// O centro dentro da imagem (o quadrado nunca sai dela).
    fn prender(r: *Recorte) void {
        const meio = r.lado() / 2;
        r.cx = std.math.clamp(r.cx, meio, @as(f32, @floatFromInt(r.w)) - meio);
        r.cy = std.math.clamp(r.cy, meio, @as(f32, @floatFromInt(r.h)) - meio);
    }
    /// O quadrado em pixels inteiros da imagem.
    fn ret(r: *const Recorte) ie.Ret {
        const l: u32 = @max(1, @min(@min(r.w, r.h), @as(u32, @intFromFloat(@round(r.lado())))));
        const x: u32 = @intFromFloat(std.math.clamp(@round(r.cx - r.lado() / 2), 0, @as(f32, @floatFromInt(r.w - l))));
        const y: u32 = @intFromFloat(std.math.clamp(@round(r.cy - r.lado() / 2), 0, @as(f32, @floatFromInt(r.h - l))));
        return .{ .x = x, .y = y, .w = l, .h = l };
    }
};

var rec: ?Recorte = null;
/// O arquivo escolhido, até a janela abrir (no próximo quadro, que tem o renderizador).
var pendente: ?[:0]u8 = null;

/// O seletor devolveu uma imagem para a foto: abre o recorte no próximo quadro. false =
/// não dá para recortar (GIF): quem chamou manda o arquivo inteiro.
pub fn pedir(st: *state.State, path: [:0]const u8) bool {
    if (std.ascii.endsWithIgnoreCase(path, ".gif")) return false;
    if (pendente) |p| alloc.free(p);
    pendente = alloc.dupeSentinel(u8, path, 0) catch return false;
    st.popup = .recorte_foto;
    return true;
}

/// Solta tudo (a textura também). Só fora do desenho da janela.
pub fn fechar() void {
    if (pendente) |p| alloc.free(p);
    pendente = null;
    const r: *Recorte = if (rec) |*x| x else return;
    if (r.tex) |t| c.SDL_DestroyTexture(t);
    alloc.free(r.px);
    alloc.free(r.prev);
    rec = null;
}

/// O renderizador vai embora (a janela na bandeja): a textura é refeita depois.
pub fn dropTexture() void {
    const r: *Recorte = if (rec) |*x| x else return;
    if (r.tex) |t| c.SDL_DestroyTexture(t);
    r.tex = null;
}

/// A janela fechou (Pronto, Cancelar, Esc, outro popup por cima): a memória volta no
/// quadro seguinte, antes de qualquer desenho.
pub fn varrer(st: *const state.State) void {
    if ((rec != null or pendente != null) and st.popup != .recorte_foto) fechar();
}

/// Para o QA: o quadrado de agora e o tamanho da imagem.
pub fn visto() ?struct { corte: ie.Ret, w: u32, h: u32, zoom: f32 } {
    const r: *const Recorte = if (rec) |*x| x else return null;
    return .{ .corte = r.ret(), .w = r.w, .h = r.h, .zoom = r.zoom };
}

fn falha(ctx: *d.Ctx) void {
    ctx.st.showToast(ctx.now_ms, true, "não consegui abrir a imagem", "couldn't open the image", .{});
}

/// Lê o arquivo pendente, de pé (Exif), com a prévia reduzida.
fn carregar(ctx: *d.Ctx, path: [:0]const u8) bool {
    var size: usize = 0;
    const data = c.SDL_LoadFile(path.ptr, &size) orelse return false;
    defer c.SDL_free(data);
    if (size > std.math.maxInt(c_int)) return false;
    const bytes = @as([*]const u8, @ptrCast(data))[0..size];
    var w: c_int = 0;
    var h: c_int = 0;
    var comp: c_int = 0;
    if (c.stbi_info_from_memory(bytes.ptr, @intCast(size), &w, &h, &comp) == 0 or w <= 0 or h <= 0) return false;
    if (@as(u64, @intCast(w)) * @as(u64, @intCast(h)) > editor.max_pixels) {
        ctx.st.showToast(ctx.now_ms, true, "imagem grande demais para editar aqui (até {d} megapixels)", "image too large to edit here (up to {d} megapixels)", .{editor.max_pixels / 1_000_000});
        return true;
    }
    const src = c.stbi_load_from_memory(bytes.ptr, @intCast(size), &w, &h, &comp, 4) orelse return false;
    defer c.stbi_image_free(src);
    const sw: u32 = @intCast(w);
    const sh: u32 = @intCast(h);
    const o = metadados.orientacao(bytes);
    const iw, const ih = ie.tamanhoOrientado(sw, sh, o);
    const px = alloc.alloc(u8, @as(usize, iw) * ih * 4) catch return false;
    ie.orientar(src[0 .. @as(usize, sw) * sh * 4], sw, sh, o, px);
    const k = @min(1, @as(f32, @floatFromInt(lado_previa)) / @as(f32, @floatFromInt(@max(iw, ih))));
    const pw: u32 = @max(1, @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(iw)) * k))));
    const ph: u32 = @max(1, @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(ih)) * k))));
    const prev = alloc.alloc(u8, @as(usize, pw) * ph * 4) catch {
        alloc.free(px);
        return false;
    };
    if (pw == iw and ph == ih) @memcpy(prev, px) else images.resize(px, iw, ih, prev, pw, ph);
    rec = .{ .px = px, .w = iw, .h = ih, .prev = prev, .pw = pw, .ph = ph, .tex = null, .cx = @as(f32, @floatFromInt(iw)) / 2, .cy = @as(f32, @floatFromInt(ih)) / 2 };
    return true;
}

fn textura(ctx: *d.Ctx, r: *Recorte) ?*c.SDL_Texture {
    if (r.tex) |t| return t;
    const t = c.SDL_CreateTexture(ctx.images.renderer, c.SDL_PIXELFORMAT_RGBA32, c.SDL_TEXTUREACCESS_STATIC, @intCast(r.pw), @intCast(r.ph)) orelse return null;
    _ = c.SDL_SetTextureScaleMode(t, c.SDL_SCALEMODE_LINEAR);
    _ = c.SDL_SetTextureBlendMode(t, c.SDL_BLENDMODE_BLEND);
    _ = c.SDL_UpdateTexture(t, null, r.prev.ptr, @intCast(r.pw * 4));
    r.tex = t;
    ctx.images.texture_changed = true;
    return t;
}

/// Pronto: o quadrado, reduzido, vira um PNG na pasta temporária e vai para a conta.
fn concluir(ctx: *d.Ctx, r: *Recorte) void {
    const q = r.ret();
    const corte = ie.recortar(alloc, r.px, r.w, q, &.{}) catch return semMemoria(ctx);
    defer alloc.free(corte);
    const lado = @min(q.w, lado_saida);
    const out = if (lado == q.w) corte else blk: {
        const o = alloc.alloc(u8, @as(usize, lado) * lado * 4) catch return semMemoria(ctx);
        images.resize(corte, q.w, q.h, o, lado, lado);
        break :blk o;
    };
    defer if (out.ptr != corte.ptr) alloc.free(out);
    const png = png_escrita.codificar(alloc, out, lado, lado, @as(usize, lado) * 4) catch return semMemoria(ctx);
    defer alloc.free(png);
    var pb: [1100]u8 = undefined;
    const path = temporarios.novo(&pb, "larpercord-foto.png") orelse return salvarFalhou(ctx);
    if (!c.SDL_SaveFile(path.ptr, png.ptr, png.len)) {
        temporarios.apagar(path);
        return salvarFalhou(ctx);
    }
    const owned = alloc.dupeSentinel(u8, path, 0) catch return semMemoria(ctx);
    ctx.act(.{ .conta = .{ .avatar = owned } });
    popup.close(ctx);
}

fn semMemoria(ctx: *d.Ctx) void {
    ctx.st.showToast(ctx.now_ms, true, "sem memória para editar essa imagem", "not enough memory to edit this image", .{});
}
fn salvarFalhou(ctx: *d.Ctx) void {
    ctx.st.showToast(ctx.now_ms, true, "não consegui salvar a imagem editada", "couldn't save the edited image", .{});
}

/// Zoom novo mantendo o ponto da imagem sob (`fx`, `fy`) da tela no lugar.
fn zoomEm(r: *Recorte, z: f32, area: d.Rect, fx: f32, fy: f32) void {
    const antes = lado_tela / r.lado();
    const ix = r.cx + (fx - (area.x + area.w / 2)) / antes;
    const iy = r.cy + (fy - (area.y + area.h / 2)) / antes;
    r.zoom = std.math.clamp(z, 1, zoom_max);
    const depois = lado_tela / r.lado();
    r.cx = ix - (fx - (area.x + area.w / 2)) / depois;
    r.cy = iy - (fy - (area.y + area.h / 2)) / depois;
    r.prender();
}

pub fn draw(ctx: *d.Ctx) void {
    if (rec == null) {
        const p = pendente orelse return popup.close(ctx);
        pendente = null;
        defer alloc.free(p);
        if (!carregar(ctx, p)) falha(ctx);
        if (rec == null) return popup.close(ctx);
    }
    const r: *Recorte = &rec.?;
    const fam = ctx.ui;
    lado_tela = medir(ctx.win);
    const pw: f32 = lado_tela + 120;
    const ph: f32 = lado_tela + 190;
    const painel = forum.dialogRect(ctx, pw, ph);
    const dl = popup.beginWindow("##recorte-foto", ctx.win);
    defer c.ImGui_End();
    ctx.dl = dl;
    d.rect(dl, ctx.win, d.Rgba.black.alpha(0.55), 0);
    inbox.panelFrame(ctx, dl, painel);
    qa.mark(painel, "foto-recorte", .{});
    d.text(dl, fam.get(.bold), 17, painel.x + 18, painel.y + 16, ctx.col(.text), i18n.tr("Recortar foto", "Crop avatar"));

    // A área com a imagem (o que sobra do quadrado aparece escuro em volta).
    const area: d.Rect = .{ .x = painel.x + 16, .y = painel.y + 50, .w = pw - 32, .h = lado_tela + 40 };
    const quad: d.Rect = .{ .x = area.x + (area.w - lado_tela) / 2, .y = area.y + 20, .w = lado_tela, .h = lado_tela };
    d.rect(dl, area, ctx.col(.rail), @max(ctx.th.radius, 2));
    qa.mark(quad, "foto-quadrado", .{});

    // O mouse: arrastar move, a roda dá zoom no ponto do mouse.
    const sobre = area.contains(ctx.mouse.x, ctx.mouse.y) and c.ImGui_IsWindowHovered(0);
    const s = lado_tela / r.lado();
    if (sobre) {
        c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_ResizeAll);
        const roda = ctx.io.*.MouseWheel;
        if (roda != 0) zoomEm(r, r.zoom * std.math.pow(f32, 1.15, roda), quad, ctx.mouse.x, ctx.mouse.y);
        if (c.ImGui_IsMouseClicked(0)) r.arrasto = .{ .mx = ctx.mouse.x, .my = ctx.mouse.y, .cx = r.cx, .cy = r.cy };
    }
    if (r.arrasto) |a| {
        c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_ResizeAll);
        r.cx = a.cx - (ctx.mouse.x - a.mx) / s;
        r.cy = a.cy - (ctx.mouse.y - a.my) / s;
        r.prender();
        if (!c.ImGui_IsMouseDown(0)) r.arrasto = null;
    }

    // A imagem inteira na escala de agora, cortada na área.
    const s2 = lado_tela / r.lado();
    const img: d.Rect = .{
        .x = quad.x + quad.w / 2 - r.cx * s2,
        .y = quad.y + quad.h / 2 - r.cy * s2,
        .w = @as(f32, @floatFromInt(r.w)) * s2,
        .h = @as(f32, @floatFromInt(r.h)) * s2,
    };
    c.ImDrawList_PushClipRect(dl, d.v(area.x, area.y), d.v(area.right(), area.bottom()), true);
    if (textura(ctx, r)) |t| {
        const ref: c.ImTextureRef = .{ ._TexData = null, ._TexID = @intFromPtr(t) };
        c.ImDrawList_AddImage(dl, ref, d.v(img.x, img.y), d.v(img.right(), img.bottom()));
    }
    // Fora do quadrado: véu forte; dentro, fora do círculo: véu leve (o Discord mostra redondo).
    const veu = d.Rgba.black.alpha(0.65);
    d.rect(dl, .{ .x = area.x, .y = area.y, .w = area.w, .h = quad.y - area.y }, veu, 0);
    d.rect(dl, .{ .x = area.x, .y = quad.bottom(), .w = area.w, .h = area.bottom() - quad.bottom() }, veu, 0);
    d.rect(dl, .{ .x = area.x, .y = quad.y, .w = quad.x - area.x, .h = quad.h }, veu, 0);
    d.rect(dl, .{ .x = quad.right(), .y = quad.y, .w = area.right() - quad.right(), .h = quad.h }, veu, 0);
    c.ImDrawList_PopClipRect(dl);
    {
        // Os quatro cantos fora do círculo, cada um o canto do quadrado e o arco.
        const raio = lado_tela / 2;
        const centro = d.v(quad.x + raio, quad.y + raio);
        const cantos = [_][2]f32{ .{ quad.right(), quad.bottom() }, .{ quad.x, quad.bottom() }, .{ quad.x, quad.y }, .{ quad.right(), quad.y } };
        for (cantos, 0..) |k, i| {
            const a0 = @as(f32, @floatFromInt(i)) * std.math.pi / 2.0;
            c.ImDrawList_PathClear(dl);
            c.ImDrawList_PathLineTo(dl, d.v(k[0], k[1]));
            c.ImDrawList_PathArcTo(dl, centro, raio, a0 + std.math.pi / 2.0, a0, 24);
            c.ImDrawList_PathFillConcave(dl, d.Rgba.black.alpha(0.45).u());
        }
        c.ImDrawList_AddCircleEx(dl, d.v(quad.x + raio, quad.y + raio), raio, d.Rgba.white.alpha(0.9).u(), 96, 2, 0);
        d.border(dl, quad, d.Rgba.white.alpha(0.35), 0, 1);
    }

    // O zoom: − [barra] +.
    const zy = area.bottom() + 16;
    const barra: d.Rect = .{ .x = painel.x + 56, .y = zy, .w = pw - 112, .h = 20 };
    {
        const menos: d.Rect = .{ .x = painel.x + 24, .y = zy - 2, .w = 24, .h = 24 };
        const mais: d.Rect = .{ .x = barra.right() + 8, .y = zy - 2, .w = 24, .h = 24 };
        const hm = d.hit(ctx, 0x7700, menos);
        const hp = d.hit(ctx, 0x7701, mais);
        qa.mark(menos, "foto-zoom:menos", .{});
        qa.mark(mais, "foto-zoom:mais", .{});
        const f = fam.get(.bold);
        d.text(dl, f, 18, menos.x + (menos.w - d.width(f, 18, "−")) / 2, d.centerY(menos, 18), if (hm.hovered) ctx.col(.text) else ctx.col(.muted), "−");
        d.text(dl, f, 18, mais.x + (mais.w - d.width(f, 18, "+")) / 2, d.centerY(mais, 18), if (hp.hovered) ctx.col(.text) else ctx.col(.muted), "+");
        if (hm.clicked) zoomEm(r, r.zoom / 1.25, quad, quad.x + quad.w / 2, quad.y + quad.h / 2);
        if (hp.clicked) zoomEm(r, r.zoom * 1.25, quad, quad.x + quad.w / 2, quad.y + quad.h / 2);
        // A barra, em escala de log (cada passo dobra igual).
        const trilho: d.Rect = .{ .x = barra.x, .y = barra.y + 8, .w = barra.w, .h = 4 };
        const fr = @log(r.zoom) / @log(zoom_max);
        d.rect(dl, trilho, ctx.col(.hover), 2);
        d.rect(dl, .{ .x = trilho.x, .y = trilho.y, .w = trilho.w * fr, .h = 4 }, ctx.col(.accent), 2);
        const hb = d.hit(ctx, 0x7702, barra);
        qa.mark(barra, "foto-zoom", .{});
        if (hb.held or hb.clicked) {
            const t = std.math.clamp((ctx.mouse.x - barra.x) / barra.w, 0, 1);
            zoomEm(r, std.math.pow(f32, zoom_max, t), quad, quad.x + quad.w / 2, quad.y + quad.h / 2);
        }
        d.circle(dl, trilho.x + trilho.w * fr, trilho.y + 2, 8, if (hb.hovered or hb.held) d.Rgba.white else d.Rgba.white.alpha(0.9));
    }

    // Embaixo: a dica e os botões.
    const by = painel.bottom() - 50;
    const pronto = i18n.tr("Aplicar", "Apply");
    const cancelar = i18n.tr("Cancelar", "Cancel");
    const bw = d.width(fam.get(.semibold), 13.5, pronto) + 36;
    const pr: d.Rect = .{ .x = painel.right() - 18 - bw, .y = by, .w = bw, .h = 34 };
    qa.mark(pr, "foto:Aplicar", .{});
    const cw = inbox.buttonWidth(ctx, cancelar);
    const cr: d.Rect = .{ .x = pr.x - 10 - cw, .y = by + 3, .w = cw, .h = 28 };
    qa.mark(cr, "foto:Cancelar", .{});
    _ = d.textClipped(dl, fam.get(.regular), 12.5, painel.x + 18, by + 10, ctx.col(.muted), i18n.tr("Arraste para mover; roda do mouse dá zoom.", "Drag to move; scroll to zoom."), cr.x - painel.x - 28);
    if (inbox.button(ctx, dl, 0x7703, cr, cancelar, false)) return popup.close(ctx);
    const ok = forum.primary(ctx, dl, fam, 0x7704, pr, pronto, true);
    if (c.ImGui_IsKeyPressed(c.ImGuiKey_Escape)) return popup.close(ctx);
    if (ok or (r.arrasto == null and (c.ImGui_IsKeyPressed(c.ImGuiKey_Enter) or c.ImGui_IsKeyPressed(c.ImGuiKey_KeypadEnter)))) concluir(ctx, r);
}

test "recorte: o quadrado cabe na janela" {
    try std.testing.expectEqual(@as(f32, 320), medir(.{ .x = 0, .y = 0, .w = 1280, .h = 800 }));
    // 1366×768 a 200%: 683×384 lógicos.
    try std.testing.expectEqual(@as(f32, 384 - 24 - 190), medir(.{ .x = 0, .y = 0, .w = 683, .h = 384 }));
    try std.testing.expectEqual(@as(f32, 120), medir(.{ .x = 0, .y = 0, .w = 200, .h = 200 }));
}

test "recorte: o quadrado fica dentro da imagem" {
    var r: Recorte = .{ .px = &.{}, .w = 400, .h = 200, .prev = &.{}, .pw = 0, .ph = 0, .tex = null, .cx = 0, .cy = 0 };
    r.prender();
    try std.testing.expect(ie.Ret.eql(r.ret(), .{ .x = 0, .y = 0, .w = 200, .h = 200 }));
    r.cx = 1000;
    r.zoom = 2;
    r.prender();
    try std.testing.expect(ie.Ret.eql(r.ret(), .{ .x = 300, .y = 50, .w = 100, .h = 100 }));
}
