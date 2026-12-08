//! O desenho das sequências de emoji que o ImGui não junta (ui/emoji_seq.zig): a tecla 2️⃣
//! e a bandeira 🇧🇷 viram um emoji só em todo texto desenhado por ui/draw.zig (nomes,
//! apelidos, a lista de membros, o autocompletar, o seletor, as dicas, as mensagens).
//!
//! O desenho vem da própria fonte de emoji: a tabela GSUB diz qual letra ela desenha para a
//! sequência, o FreeType desenha essa letra (font_metrics.cpp) e ela vai para um quadradinho
//! de 64 px numa textura de 512 (até 64 por textura, criadas quando precisa: quem nunca vê
//! uma bandeira não gasta nada). Cada sequência é desenhada uma vez só e fica; no máximo
//! algumas por quadro (o seletor abrindo nas bandeiras não trava), e as que esperam a vez
//! aparecem no desenho de reserva até lá. A fonte sem a ligadura (a do Windows não tem
//! bandeiras) fica com o de reserva: a tecla como um quadradinho com o dígito, a bandeira
//! com as duas letras numa etiqueta. Sempre do tamanho de um emoji, como no Discord.
const std = @import("std");
const c = @import("c");
const seq = @import("emoji_seq.zig");
const anim = @import("anim.zig");

extern fn larper_emoji_face_open(data: *const anyopaque, size: c_long, index: c_int) ?*anyopaque;
extern fn larper_emoji_face_close(face: ?*anyopaque) void;
extern fn larper_emoji_glyph_index(face: *anyopaque, cp: c_uint) c_uint;
extern fn larper_emoji_gsub(face: *anyopaque, buf: ?[*]u8, cap: c_long) c_long;
extern fn larper_emoji_render(face: *anyopaque, gid: c_uint, px: c_int, out: [*]u8, out_w: c_int, out_h: c_int, drawn_w: *c_int, drawn_h: *c_int, colored: *bool) bool;
extern fn larper_text_ink(font: *c.ImFont, size: f32, s: [*]const u8, e: [*]const u8, out: *[4]f32) bool;

/// O emoji de referência: o lugar e a largura de um emoji comum na linha.
const ref_emoji = "\u{1F600}";

// --- A fonte e as texturas ------------------------------------------------------------------

var renderer: ?*c.SDL_Renderer = null;
var font_data: ?[]const u8 = null;
var face: ?*anyopaque = null;
var gsub: []u8 = &.{};
/// Já tentou abrir a face desta fonte (não tenta de novo a cada quadro).
var opened = false;

const cell: c_int = 64;
/// A letra fica 1 px para dentro do quadradinho: o filtro linear não pega o vizinho.
const inner: c_int = cell - 2;
const inner_bytes: usize = @intCast(inner * inner * 4);
const atlas_side: c_int = 512;
const per_row: usize = @intCast(@divExact(atlas_side, cell));
const per_atlas: usize = per_row * per_row;
/// 5 × 64 = 320: as 12 teclas e as 258 bandeiras cabem todas.
const max_atlas = 5;
var atlases: [max_atlas]?*c.SDL_Texture = @splat(null);

const Entry = struct {
    key: u32,
    /// null = a fonte não tem (o desenho de reserva).
    cell: ?u16,
    w: u8 = 0,
    h: u8 = 0,
    colored: bool = true,
};
var entries: [max_atlas * per_atlas]Entry = undefined;
var n_entries: usize = 0;

/// Quantas sequências novas podem ser desenhadas neste quadro.
const per_frame = 6;
var budget_frame: c_int = -1;
var budget: u8 = 0;

/// A fonte de emoji do atlas e o renderizador (o app passa a cada quadro; só muda o estado
/// quando um dos dois muda).
pub fn setSource(r: ?*c.SDL_Renderer, data: ?[]const u8) void {
    const same_data = if (data) |dd| (if (font_data) |fd| dd.ptr == fd.ptr and dd.len == fd.len else false) else font_data == null;
    if (r == renderer and same_data) return;
    reset();
    renderer = r;
    font_data = data;
}

/// Solta a face, a tabela e as texturas.
pub fn reset() void {
    if (face) |f| larper_emoji_face_close(f);
    face = null;
    opened = false;
    if (gsub.len > 0) std.heap.c_allocator.free(gsub);
    gsub = &.{};
    for (&atlases) |*a| if (a.*) |t| {
        c.SDL_DestroyTexture(t);
        a.* = null;
    };
    n_entries = 0;
}

fn openFace() ?*anyopaque {
    if (opened) return face;
    opened = true;
    const data = font_data orelse return null;
    face = larper_emoji_face_open(data.ptr, @intCast(data.len), 0);
    const f = face orelse return null;
    const len = larper_emoji_gsub(f, null, 0);
    if (len > 0 and len < 16 << 20) {
        const buf = std.heap.c_allocator.alloc(u8, @intCast(len)) catch return f;
        if (larper_emoji_gsub(f, buf.ptr, len) == len) gsub = buf else std.heap.c_allocator.free(buf);
    }
    return f;
}

fn find(key: u32) ?*Entry {
    for (entries[0..n_entries]) |*e| if (e.key == key) return e;
    return null;
}

/// A letra da fonte para a sequência (com e sem o FE0F na tecla, que cada fonte escreve de um jeito).
fn glyphOf(f: *anyopaque, q: seq.Seq) ?u16 {
    var cps: [3]u21 = undefined;
    const list = q.codepoints(&cps);
    var gids: [3]u16 = undefined;
    for (list, 0..) |cp, i| gids[i] = @truncate(larper_emoji_glyph_index(f, cp));
    if (q.kind == .flag) return seq.ligadura(gsub, gids[0..2]);
    if (gids[1] != 0) if (seq.ligadura(gsub, gids[0..3])) |g| return g;
    const two = [2]u16{ gids[0], gids[2] };
    return seq.ligadura(gsub, &two);
}

fn atlasFor(index: usize) ?*c.SDL_Texture {
    const k = index / per_atlas;
    if (k >= max_atlas) return null;
    if (atlases[k]) |t| return t;
    const r = renderer orelse return null;
    const t = c.SDL_CreateTexture(r, c.SDL_PIXELFORMAT_RGBA32, c.SDL_TEXTUREACCESS_STATIC, atlas_side, atlas_side) orelse return null;
    _ = c.SDL_SetTextureBlendMode(t, c.SDL_BLENDMODE_BLEND);
    // Tudo transparente: as bordas dos quadradinhos não mostram lixo no filtro linear.
    const zero = std.heap.c_allocator.alloc(u8, @intCast(atlas_side * atlas_side * 4)) catch {
        c.SDL_DestroyTexture(t);
        return null;
    };
    defer std.heap.c_allocator.free(zero);
    @memset(zero, 0);
    _ = c.SDL_UpdateTexture(t, null, zero.ptr, atlas_side * 4);
    atlases[k] = t;
    return t;
}

/// O desenho da sequência, desenhando agora se ainda dá neste quadro. null = ainda não
/// (fica para o próximo quadro) ou a fonte não tem.
fn entryFor(q: seq.Seq) ?*const Entry {
    const key = q.key();
    if (find(key)) |e| return e;
    // Sem a fonte ou o renderizador ainda (a tela de entrada, antes do primeiro quadro do
    // app): o desenho de reserva, sem guardar nada.
    if (n_entries == entries.len or renderer == null or font_data == null) return null;
    const frame = c.ImGui_GetFrameCount();
    if (frame != budget_frame) {
        budget_frame = frame;
        budget = per_frame;
    }
    if (budget == 0) {
        // Fica para o próximo quadro, que vem já.
        anim.active = true;
        return null;
    }
    budget -= 1;
    const e = &entries[n_entries];
    e.* = .{ .key = key, .cell = null };
    n_entries += 1;
    const f = openFace() orelse return e;
    const gid = glyphOf(f, q) orelse return e;
    var px: [inner_bytes]u8 = undefined;
    var dw: c_int = 0;
    var dh: c_int = 0;
    var colored = true;
    if (!larper_emoji_render(f, gid, inner, &px, inner, inner, &dw, &dh, &colored)) return e;
    // O quadradinho: o próximo livre (as que a fonte não tem não gastam um).
    var used: usize = 0;
    for (entries[0 .. n_entries - 1]) |o| {
        if (o.cell != null) used += 1;
    }
    const tex = atlasFor(used) orelse return e;
    const slot = used % per_atlas;
    const rect: c.SDL_Rect = .{
        .x = @as(c_int, @intCast(slot % per_row)) * cell + 1,
        .y = @as(c_int, @intCast(slot / per_row)) * cell + 1,
        .w = inner,
        .h = inner,
    };
    if (!c.SDL_UpdateTexture(tex, &rect, &px, inner * 4)) return e;
    e.cell = @intCast(used);
    e.w = @intCast(dw);
    e.h = @intCast(dh);
    e.colored = colored;
    return e;
}

// --- Medida e desenho -----------------------------------------------------------------------

/// O lugar de um emoji comum numa linha em (0, 0) no tamanho `px` (x, y, largura, altura) e
/// o avanço dele. Guardado para a última fonte e tamanho (o texto da tela usa poucos).
const Ref = struct { font: ?*c.ImFont = null, px: f32 = 0, box: [4]f32 = .{ 0, 0, 0, 0 }, adv: f32 = 0 };
var ref_cache: [8]Ref = @splat(.{});
var ref_next: usize = 0;

fn ref(font: *c.ImFont, px: f32) *const Ref {
    for (&ref_cache) |*r| if (r.font == font and r.px == px) return r;
    const r = &ref_cache[ref_next];
    ref_next = (ref_next + 1) % ref_cache.len;
    const b: [*]const u8 = ref_emoji.ptr;
    const adv = c.ImFont_CalcTextSizeAEx(font, px, std.math.floatMax(f32), 0, b, b + ref_emoji.len, null).x;
    var ink: [4]f32 = undefined;
    const caixa: [4]f32 = if (larper_text_ink(font, px, b, b + ref_emoji.len, &ink))
        .{ ink[0], ink[1], ink[2] - ink[0], ink[3] - ink[1] }
    else
        .{ 0, px * 0.1, px, px };
    r.* = .{ .font = font, .px = px, .box = caixa, .adv = if (adv > 0.5) adv else px };
    return r;
}

/// Quanto uma sequência ocupa na linha: o mesmo que um emoji comum.
pub fn advance(font: *c.ImFont, px: f32) f32 {
    return ref(font, px).adv;
}

/// A caixa do desenho de uma sequência sozinha (para quem centraliza um emoji, como o seletor).
pub fn box(font: *c.ImFont, px: f32) [4]f32 {
    return ref(font, px).box;
}

/// Desenha a sequência `q` com a caneta em (x, y) (o canto de cima da linha, como o texto)
/// no tamanho `px`. `color`: a cor do texto (o alfa vale para o emoji colorido também).
pub fn draw(dl: *c.ImDrawList, font: *c.ImFont, px: f32, x: f32, y: f32, color: u32, q: seq.Seq) void {
    const rf = ref(font, px);
    const bx = x + rf.box[0];
    const by = y + rf.box[1];
    const bw = rf.box[2];
    const bh = rf.box[3];
    const alpha: u32 = (color >> 24) & 0xff;
    if (entryFor(q)) |e| if (e.cell) |cl| if (atlases[cl / per_atlas]) |tex| {
        // Cabe na caixa do emoji comum sem deformar, centrado.
        const ew: f32 = @floatFromInt(e.w);
        const eh: f32 = @floatFromInt(e.h);
        const k = @min(bw / ew, bh / eh);
        const w = ew * k;
        const h = eh * k;
        const x0 = bx + (bw - w) / 2;
        const y0 = by + (bh - h) / 2;
        const slot = cl % per_atlas;
        const side: f32 = @floatFromInt(atlas_side);
        const cx: f32 = @floatFromInt(@as(c_int, @intCast(slot % per_row)) * cell + 1);
        const cy: f32 = @floatFromInt(@as(c_int, @intCast(slot / per_row)) * cell + 1);
        // O desenho está centrado no quadradinho de `inner`.
        const ox = cx + @as(f32, @floatFromInt(@divTrunc(inner - @as(c_int, e.w), 2)));
        const oy = cy + @as(f32, @floatFromInt(@divTrunc(inner - @as(c_int, e.h), 2)));
        const tint: u32 = if (e.colored) (alpha << 24) | 0x00ff_ffff else color;
        const tref: c.ImTextureRef = .{ ._TexData = null, ._TexID = @intFromPtr(tex) };
        c.ImDrawList_AddImageEx(dl, tref, .{ .x = x0, .y = y0 }, .{ .x = x0 + w, .y = y0 + h }, .{ .x = ox / side, .y = oy / side }, .{ .x = (ox + ew) / side, .y = (oy + eh) / side }, tint);
        return;
    };
    reserva(dl, font, px, bx, by, bw, bh, alpha, q);
}

/// Sem o desenho da fonte: a tecla é um quadradinho azul-acinzentado com o caractere em
/// branco; a bandeira, as duas letras numa etiqueta cinza.
fn reserva(dl: *c.ImDrawList, font: *c.ImFont, px: f32, bx: f32, by: f32, bw: f32, bh: f32, alpha: u32, q: seq.Seq) void {
    const a: f32 = @as(f32, @floatFromInt(alpha)) / 255;
    var lb: [2]u8 = undefined;
    const label = q.label(&lb);
    const side = @min(bw, bh);
    const w = if (q.kind == .keycap) side else bw;
    const h = if (q.kind == .keycap) side else side * 0.78;
    const x0 = bx + (bw - w) / 2;
    const y0 = by + (bh - h) / 2;
    const fill: [3]f32 = if (q.kind == .keycap) .{ 0.27, 0.45, 0.62 } else .{ 0.42, 0.46, 0.52 };
    const col = c.ImGui_ColorConvertFloat4ToU32(.{ .x = fill[0], .y = fill[1], .z = fill[2], .w = a });
    c.ImDrawList_AddRectFilledEx(dl, .{ .x = x0, .y = y0 }, .{ .x = x0 + w, .y = y0 + h }, col, side * 0.2, 0);
    const fs = @max(6, @round(if (q.kind == .keycap) px * 0.62 else px * 0.42));
    const b: [*]const u8 = label.ptr;
    const tw = c.ImFont_CalcTextSizeAEx(font, fs, std.math.floatMax(f32), 0, b, b + label.len, null).x;
    const white = c.ImGui_ColorConvertFloat4ToU32(.{ .x = 1, .y = 1, .z = 1, .w = a });
    c.ImDrawList_AddTextImFontPtrEx(dl, font, fs, .{ .x = @round(x0 + (w - tw) / 2), .y = @round(y0 + (h - fs * 1.2) / 2) }, white, b, b + label.len, 0, null);
}
