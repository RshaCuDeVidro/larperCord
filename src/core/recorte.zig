//! A conta do recorte da foto (ui/recorte_foto.zig), sem janela, para testar: o
//! quadrado em pixels da imagem a partir do zoom e do centro, preso dentro dela, e o
//! lado do quadrado na tela que cabe na janela.
const std = @import("std");
const ie = @import("imagem_edicao.zig");

/// O lado do quadrado em pixels da imagem: 1 de zoom = o lado menor inteiro.
pub fn lado(w: u32, h: u32, zoom: f32) f32 {
    return @as(f32, @floatFromInt(@min(w, h))) / zoom;
}

/// O centro dentro da imagem (o quadrado nunca sai dela).
pub fn prender(w: u32, h: u32, zoom: f32, cx: *f32, cy: *f32) void {
    const meio = lado(w, h, zoom) / 2;
    cx.* = std.math.clamp(cx.*, meio, @as(f32, @floatFromInt(w)) - meio);
    cy.* = std.math.clamp(cy.*, meio, @as(f32, @floatFromInt(h)) - meio);
}

/// O quadrado em pixels inteiros da imagem.
pub fn ret(w: u32, h: u32, zoom: f32, cx: f32, cy: f32) ie.Ret {
    const ld = lado(w, h, zoom);
    const l: u32 = @max(1, @min(@min(w, h), @as(u32, @intFromFloat(@round(ld)))));
    const x: u32 = @intFromFloat(std.math.clamp(@round(cx - ld / 2), 0, @as(f32, @floatFromInt(w - l))));
    const y: u32 = @intFromFloat(std.math.clamp(@round(cy - ld / 2), 0, @as(f32, @floatFromInt(h - l))));
    return .{ .x = x, .y = y, .w = l, .h = l };
}

/// O lado do quadrado na tela: até 320, menos numa janela pequena (ou com a interface
/// grande), para o painel caber inteiro com a moldura (60 de cada lado, 190 de título,
/// zoom e botões).
pub fn ladoTela(win_w: f32, win_h: f32) f32 {
    return std.math.clamp(@min(win_w - 24 - 120, win_h - 24 - 190), 120, 320);
}

test "recorte: o quadrado cabe na janela" {
    try std.testing.expectEqual(@as(f32, 320), ladoTela(1280, 800));
    // 1366×768 a 200%: 683×384 lógicos.
    try std.testing.expectEqual(@as(f32, 384 - 24 - 190), ladoTela(683, 384));
    try std.testing.expectEqual(@as(f32, 120), ladoTela(200, 200));
}

test "recorte: o quadrado fica dentro da imagem" {
    var cx: f32 = 0;
    var cy: f32 = 0;
    prender(400, 200, 1, &cx, &cy);
    try std.testing.expect(ie.Ret.eql(ret(400, 200, 1, cx, cy), .{ .x = 0, .y = 0, .w = 200, .h = 200 }));
    cx = 1000;
    prender(400, 200, 2, &cx, &cy);
    try std.testing.expect(ie.Ret.eql(ret(400, 200, 2, cx, cy), .{ .x = 300, .y = 50, .w = 100, .h = 100 }));
    // Retrato: o lado é a largura.
    cx = 0;
    cy = 0;
    prender(150, 300, 1, &cx, &cy);
    try std.testing.expect(ie.Ret.eql(ret(150, 300, 1, cx, cy), .{ .x = 0, .y = 0, .w = 150, .h = 150 }));
}
