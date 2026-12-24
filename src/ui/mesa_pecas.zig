//! As peças que o painel da mesa de som (ui/mesa_painel.zig), o editor de um som
//! (ui/mesa_editor.zig) e os sons do Discord usam: etiquetas que ligam e desligam, botões só
//! de ícone, a escolha entre poucas opções, a barra de valor e o selo do emoji.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const icons = @import("icons.zig");
const pick = @import("emoji_picker.zig");
const mesa = @import("../core/mesa_som.zig");

pub const cores = [_]u32{ 0, 0xE74C3C, 0xE67E22, 0xF1C40F, 0x2ECC71, 0x1ABC9C, 0x3498DB, 0x9B59B6, 0xFF5599 };

pub const Icone = enum { grade, lista, dado, marcar, mais, ampliar, reduzir, config, falante, microfone, fone, fechar, tocar, parar, pontos, voltar };

pub fn icone(dl: *c.ImDrawList, ic: Icone, cx: f32, cy: f32, cor: d.Rgba) void {
    const u = cor.u();
    switch (ic) {
        .grade => for ([_][2]f32{ .{ -6, -6 }, .{ 1, -6 }, .{ -6, 1 }, .{ 1, 1 } }) |p| d.rect(dl, .{ .x = cx + p[0], .y = cy + p[1], .w = 5, .h = 5 }, cor, 1.5),
        .lista => for ([_]f32{ -5, 0, 5 }) |y| {
            d.circle(dl, cx - 6, cy + y, 1.2, cor);
            d.line(dl, cx - 3, cy + y, cx + 7, cy + y, cor, 1.6);
        },
        .dado => {
            d.border(dl, .{ .x = cx - 7, .y = cy - 7, .w = 14, .h = 14 }, cor, 3.5, 1.5);
            for ([_][2]f32{ .{ -3, -3 }, .{ 0, 0 }, .{ 3, 3 } }) |p| d.circle(dl, cx + p[0], cy + p[1], 1.4, cor);
        },
        .marcar => {
            d.border(dl, .{ .x = cx - 7, .y = cy - 7, .w = 14, .h = 14 }, cor, 3.5, 1.5);
            visto(dl, cx, cy, 0.62, cor);
        },
        .mais => icons.plus(dl, cx, cy, 5.5, u),
        .ampliar => icons.expand(dl, cx, cy, u),
        .reduzir => icons.collapse(dl, cx, cy, u),
        .config => icons.gear(dl, cx, cy, u),
        .falante => icons.speaker(dl, cx + 1, cy, u),
        .microfone => icons.mic(dl, cx, cy, u),
        .fone => icons.headset(dl, cx, cy, u),
        .fechar => {
            d.line(dl, cx - 4, cy - 4, cx + 4, cy + 4, cor, 1.6);
            d.line(dl, cx + 4, cy - 4, cx - 4, cy + 4, cor, 1.6);
        },
        .tocar => c.ImDrawList_AddTriangleFilled(dl, d.v(cx - 4, cy - 6), d.v(cx - 4, cy + 6), d.v(cx + 6, cy), u),
        .parar => d.rect(dl, .{ .x = cx - 4.5, .y = cy - 4.5, .w = 9, .h = 9 }, cor, 1.5),
        .pontos => for ([_]f32{ -5, 0, 5 }) |x| d.circle(dl, cx + x, cy, 1.5, cor),
        .voltar => {
            d.line(dl, cx + 2.5, cy - 5, cx - 2.5, cy, cor, 1.8);
            d.line(dl, cx - 2.5, cy, cx + 2.5, cy + 5, cor, 1.8);
        },
    }
}

/// O sinal de feito; `k` é o tamanho (1 = 12 pontos).
pub fn visto(dl: *c.ImDrawList, cx: f32, cy: f32, k: f32, cor: d.Rgba) void {
    d.line(dl, cx - 5 * k, cy, cx - 1.5 * k, cy + 4 * k, cor, 1.8);
    d.line(dl, cx - 1.5 * k, cy + 4 * k, cx + 6 * k, cy - 4.5 * k, cor, 1.8);
}

pub const chip_h: f32 = 26;

pub fn larguraChip(ctx: *const d.Ctx, label: []const u8) f32 {
    return d.width(ctx.ui.get(.medium), 12, label) + 22;
}

/// Uma etiqueta que liga e desliga (ou escolhe uma entre várias).
pub fn chip(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, r: d.Rect, label: []const u8, on: bool) d.Hit {
    const hb = d.hit(ctx, id, r);
    fundo(ctx, dl, r, on, hb.hovered, r.h / 2);
    const f = ctx.ui.get(.medium);
    const w = @min(d.width(f, 12, label), r.w - 14);
    _ = d.textClipped(dl, f, 12, r.x + (r.w - w) / 2, d.centerY(r, 12), if (on) ctx.col(.text) else ctx.col(.muted), label, r.w - 12);
    return hb;
}

fn fundo(ctx: *const d.Ctx, dl: *c.ImDrawList, r: d.Rect, on: bool, hover: bool, raio: f32) void {
    const rad = if (ctx.th.radius < 1) 0 else raio;
    d.rect(dl, r, if (on) ctx.col(.accent).alpha(0.2) else if (hover) ctx.col(.hover) else ctx.col(.rail).alpha(0.5), rad);
    d.border(dl, r, if (on) ctx.col(.accent) else ctx.col(.border), rad, 1);
}

/// Um botão só com o ícone; o nome vai na dica.
pub fn botaoIcone(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, r: d.Rect, ic: Icone, on: bool, dica: []const u8, marca: []const u8) bool {
    const hb = d.hit(ctx, id, r);
    qa.mark(r, "{s}", .{marca});
    fundo(ctx, dl, r, on, hb.hovered, 8);
    icone(dl, ic, r.x + r.w / 2, r.y + r.h / 2, if (on or hb.hovered) ctx.col(.text) else ctx.col(.muted));
    d.tip(ctx, r, dica, hb.hovered);
    return hb.clicked;
}

pub const Opcao = struct { label: []const u8, dica: []const u8, marca: []const u8 };

pub fn larguraSegmentos(ctx: *const d.Ctx, ops: []const Opcao) f32 {
    var w: f32 = 4;
    for (ops) |o| w += d.width(ctx.ui.get(.medium), 12, o.label) + 20;
    return w;
}

/// Uma entre poucas opções, lado a lado numa caixa só. Devolve a que foi clicada.
pub fn segmentos(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, r: d.Rect, ops: []const Opcao, atual: usize) ?usize {
    const reto = ctx.th.radius < 1;
    d.rect(dl, r, ctx.col(.rail).alpha(0.5), if (reto) 0 else 8);
    d.border(dl, r, ctx.col(.border), if (reto) 0 else 8, 1);
    const f = ctx.ui.get(.medium);
    var x = r.x + 2;
    var out: ?usize = null;
    // Falta lugar: todas encolhem por igual.
    const k = @min((r.w - 4) / (larguraSegmentos(ctx, ops) - 4), 1);
    for (ops, 0..) |o, i| {
        const w = (d.width(f, 12, o.label) + 20) * k;
        const sr: d.Rect = .{ .x = x, .y = r.y + 2, .w = w, .h = r.h - 4 };
        x += w;
        const hb = d.hit(ctx, id + i, sr);
        qa.mark(sr, "{s}", .{o.marca});
        const on = i == atual;
        if (on) d.rect(dl, sr, ctx.col(.accent).alpha(0.24), if (reto) 0 else 6) else if (hb.hovered) d.rect(dl, sr, ctx.col(.hover), if (reto) 0 else 6);
        const tw = @min(d.width(f, 12, o.label), w - 6);
        _ = d.textClipped(dl, f, 12, sr.x + (sr.w - tw) / 2, d.centerY(sr, 12), if (on) ctx.col(.text) else ctx.col(.muted), o.label, w - 4);
        d.tip(ctx, sr, o.dica, hb.hovered);
        if (hb.clicked and !on) out = i;
    }
    return out;
}

pub const Barra = struct {
    marca: []const u8,
    /// Quanto a roda anda (0: a roda é da página, que rola).
    passo: f32 = 0.05,
    /// Um traço no valor de sempre (o 100% de um volume que vai a 200%), e a barra enche a
    /// partir dele.
    meio: ?f32 = null,
    apagada: bool = false,
};

/// Uma barra de 0 a 1: arrastar, clicar ou a roda. Devolve o valor novo, se mudou.
pub fn barra(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, tr: d.Rect, k0: f32, o: Barra) ?f32 {
    const hr: d.Rect = .{ .x = tr.x - 8, .y = tr.y + tr.h / 2 - 12, .w = tr.w + 16, .h = 24 };
    const hb = d.hit(ctx, id, hr);
    qa.mark(hr, "{s}", .{o.marca});
    var k = std.math.clamp(k0, 0, 1);
    if (hb.held) {
        k = std.math.clamp((ctx.mouse.x - tr.x) / @max(tr.w, 1), 0, 1);
        // Perto do traço, para nele.
        if (o.meio) |m| if (@abs(k - m) * tr.w < 5) {
            k = m;
        };
    }
    if (o.passo > 0 and hb.hovered and ctx.io.*.MouseWheel != 0) k = std.math.clamp(k + (if (ctx.io.*.MouseWheel > 0) o.passo else -o.passo), 0, 1);
    const cor = if (o.apagada) ctx.col(.faint) else ctx.col(.accent);
    d.rect(dl, tr, ctx.col(.rail).mix(ctx.col(.text), 0.16), tr.h / 2);
    const de = o.meio orelse 0;
    d.rect(dl, .{ .x = tr.x + tr.w * @min(de, k), .y = tr.y, .w = tr.w * @abs(k - de), .h = tr.h }, cor, tr.h / 2);
    if (o.meio) |m| d.rect(dl, .{ .x = tr.x + tr.w * m - 0.75, .y = tr.y - 3, .w = 1.5, .h = tr.h + 6 }, ctx.col(.faint), 0);
    const kx = tr.x + tr.w * k;
    const raio: f32 = if (hb.hovered or hb.held) 7 else 6;
    d.circle(dl, kx, tr.y + tr.h / 2, raio, d.Rgba.white);
    c.ImDrawList_AddCircleEx(dl, d.v(kx, tr.y + tr.h / 2), raio, ctx.col(.border).mix(ctx.col(.text), 0.2).u(), 0, 1, 0);
    return if (k != k0) k else null;
}

/// O quadradinho do som: o emoji dele (ou uma onda) em cima da cor dele.
pub fn selo(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, snd: *const mesa.Sound, cor: d.Rgba, fade: f32) void {
    d.rect(dl, r, cor.alpha(0.2 * fade), if (ctx.th.radius < 1) 0 else r.w * 0.27);
    if (snd.emoji_len > 0) {
        const g = pick.drawable(snd.emoji());
        const m = r.w * 0.16;
        _ = pick.drawCentered(dl, ctx.ui.get(.regular), g.slice(), r.h * 0.62, .{ .x = r.x + m, .y = r.y + m, .w = r.w - 2 * m, .h = r.h - 2 * m }, d.Rgba.white.alpha(fade));
    } else @import("palco.zig").onda(dl, r.x + r.w / 2, r.y + r.h / 2, cor.alpha(fade).u());
}

/// "0:07", "1:02".
pub fn duracao(buf: []u8, ms: u32) []const u8 {
    const seg = (ms + 500) / 1000;
    return std.fmt.bufPrint(buf, "{d}:{d:0>2}", .{ seg / 60, seg % 60 }) catch "";
}

pub fn duracaoDec(buf: []u8, ms: u32) []const u8 {
    const d10 = (ms + 50) / 100;
    return std.fmt.bufPrint(buf, "{d}.{d}s", .{ d10 / 10, d10 % 10 }) catch "";
}
