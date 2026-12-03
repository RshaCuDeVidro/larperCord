//! O popup que fecha some desfazendo a abertura, em vez de sumir de uma vez. O desenho do
//! último quadro em que ele estava aberto fica copiado (os vértices das listas que
//! ui/popup.zig anota em `track`) e, por pouco mais de 100 ms, essa cópia é redesenhada por
//! cima de tudo, encolhendo e apagando. Nada dela é clicável e o código do popup não roda de
//! novo: um clique, uma tecla ou um pedido de rede não acontecem duas vezes, e o QA não vê
//! marca nenhuma dele.
//!
//! Só com textura que ainda existe: a das fontes, se o atlas ainda é o mesmo da cópia (se
//! ele trocou, o fantasma sai), e as das imagens do cache (ui/images.zig `hasTexture`).
//! Outras (o editor de imagem e o recorte da foto soltam as delas ao fechar) ficam de fora.
//! A cópia é solta assim que o fantasma acaba.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const anim = @import("anim.zig");
const images = @import("images.zig");

const alloc = std.heap.c_allocator;

/// Um comando de desenho copiado: o recorte, a textura e os seus vértices e índices
/// (os índices contam a partir do primeiro vértice dele).
const Cmd = struct { clip: c.ImVec4, tex: c.ImTextureRef, vtx: u32, nv: u32, idx: u32, ni: u32 };

var verts: std.ArrayList(c.ImDrawVert) = .empty;
var idxs: std.ArrayList(c.ImDrawIdx) = .empty;
var cmds: std.ArrayList(Cmd) = .empty;
/// O atlas das fontes no quadro da cópia.
var atlas: [*c]c.ImTextureData = null;
/// A cópia é de um popup aberto (e de qual janela: a principal ou a flutuante).
var have = false;
var have_pip = false;
var rect: d.Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 };

/// Como ele sai (o contrário da abertura do mesmo popup).
pub const Look = struct {
    dur: f32,
    scale: f32,
    dy: f32,
    /// Encolhe para o canto de cima (o menu, que abre do mouse) em vez do meio.
    corner: bool,
    /// O perfil grande escurece a tela: o escuro sai junto.
    dim: bool = false,
    /// O popup encostado num botão volta para ele: encolhe para este ponto (o meio da seta)
    /// andando `dx`/`dy` na direção do botão.
    origem: ?c.ImVec2 = null,
    dx: f32 = 0,
};

var running = false;
var t0: i64 = 0;
var look: Look = .{ .dur = 0, .scale = 1, .dy = 0, .corner = false };

/// Começa uma cópia nova (o popup foi desenhado de novo neste quadro).
pub fn begin() void {
    verts.clearRetainingCapacity();
    idxs.clearRetainingCapacity();
    cmds.clearRetainingCapacity();
    have = false;
}

/// Copia o que foi desenhado em `dl` a partir do índice `idx_start` (o comando
/// `cmd_start` é o que estava aberto quando a lista foi anotada).
pub fn copy(dl: *c.ImDrawList, cmd_start: c_int, idx_start: c_int) void {
    const cb = &dl.*.CmdBuffer;
    const ib = &dl.*.IdxBuffer;
    const vb = &dl.*.VtxBuffer;
    var ci: c_int = @max(cmd_start, 0);
    while (ci < cb.Size) : (ci += 1) {
        const cmd = &cb.Data[@intCast(ci)];
        if (cmd.UserCallback != null) continue;
        const first: c_int = @max(@as(c_int, @intCast(cmd.IdxOffset)), idx_start);
        const end: c_int = @as(c_int, @intCast(cmd.IdxOffset + cmd.ElemCount));
        if (first >= end or end > ib.Size) continue;
        const src_idx = ib.Data[@intCast(first)..@intCast(end)];
        var lo: u32 = std.math.maxInt(u32);
        var hi: u32 = 0;
        for (src_idx) |ix| {
            lo = @min(lo, ix);
            hi = @max(hi, ix);
        }
        const v0 = cmd.VtxOffset + lo;
        const v1 = cmd.VtxOffset + hi + 1;
        if (v1 > @as(u32, @intCast(vb.Size)) or v1 - v0 > std.math.maxInt(c.ImDrawIdx)) continue;
        const at_v: u32 = @intCast(verts.items.len);
        const at_i: u32 = @intCast(idxs.items.len);
        verts.appendSlice(alloc, vb.Data[v0..v1]) catch return begin();
        idxs.ensureUnusedCapacity(alloc, src_idx.len) catch return begin();
        for (src_idx) |ix| idxs.appendAssumeCapacity(@intCast(ix - lo));
        cmds.append(alloc, .{ .clip = cmd.ClipRect, .tex = cmd.TexRef, .vtx = at_v, .nv = v1 - v0, .idx = at_i, .ni = @intCast(src_idx.len) }) catch return begin();
    }
}

/// A cópia do quadro está completa: é do popup em `r`, na janela `is_pip`.
pub fn done(r: d.Rect, is_pip: bool) void {
    have = cmds.items.len > 0;
    have_pip = is_pip;
    rect = r;
    atlas = c.ImGui_GetIO().*.Fonts.*.TexData;
}

/// O popup fechou neste quadro: a cópia sai desfazendo a abertura. Sem cópia, com
/// "reduzir movimento" ou na janela flutuante (que desenha só o popup dela), nada.
pub fn start(now_ms: i64, l: Look) void {
    if (!have or anim.instant or have_pip) return release();
    running = true;
    t0 = now_ms;
    look = l;
    have = false;
}

/// Abriu outro popup por cima do que saía: o novo entra e este some na hora.
pub fn cancel() void {
    if (running) release();
}

pub fn active() bool {
    return running;
}

fn release() void {
    running = false;
    have = false;
    verts.clearAndFree(alloc);
    idxs.clearAndFree(alloc);
    cmds.clearAndFree(alloc);
}

/// Desenha o que sai em `fg` (a lista de cima de tudo), na janela `is_pip`.
pub fn draw(fg: *c.ImDrawList, win: d.Rect, is_pip: bool, now_ms: i64, cache: *const images.Cache) void {
    if (!running or is_pip) return;
    const left = anim.closing(t0, now_ms, anim.duration(look.dur)) orelse return release();
    // O atlas das fontes trocou (cresceu): a cópia aponta para o que vai embora.
    if (c.ImGui_GetIO().*.Fonts.*.TexData != atlas) return release();
    anim.active = true;
    // Sai acelerando: o fim (perto de sumir) é o mais rápido.
    const k = 1 - anim.easeIn(1 - left);
    if (look.dim) d.rect(fg, win, d.Rgba.black.alpha(0.5 * k), 0);
    const origin = look.origem orelse if (look.corner) d.v(rect.x, rect.y) else d.v(rect.x + rect.w / 2, rect.y + rect.h / 2);
    const scale = look.scale + (1 - look.scale) * k;
    const dy = look.dy * (1 - k) * 0.5;
    const dx = look.dx * (1 - k) * 0.5;
    const a_mul = std.math.clamp(k, 0, 1);
    for (cmds.items) |cmd| {
        if (cmd.tex._TexData != null) {
            if (cmd.tex._TexData != atlas) continue;
        } else if (cmd.tex._TexID == 0 or !cache.hasTexture(@ptrFromInt(cmd.tex._TexID))) continue;
        const cl = cmd.clip;
        const p0 = place(d.v(cl.x, cl.y), origin, scale, dx, dy);
        const p1 = place(d.v(cl.z, cl.w), origin, scale, dx, dy);
        c.ImDrawList_PushClipRect(fg, p0, p1, false);
        c.ImDrawList_PushTexture(fg, cmd.tex);
        c.ImDrawList_PrimReserve(fg, @intCast(cmd.ni), @intCast(cmd.nv));
        const base: u32 = fg.*._VtxCurrentIdx;
        const vw = fg.*._VtxWritePtr;
        for (verts.items[cmd.vtx..][0..cmd.nv], 0..) |vx, i| {
            const a: f32 = @floatFromInt((vx.col >> 24) & 0xff);
            vw[i] = .{
                .pos = place(vx.pos, origin, scale, dx, dy),
                .uv = vx.uv,
                .col = (vx.col & 0x00ff_ffff) | (@as(u32, @intFromFloat(a * a_mul)) << 24),
            };
        }
        const iw = fg.*._IdxWritePtr;
        for (idxs.items[cmd.idx..][0..cmd.ni], 0..) |ix, i| iw[i] = @intCast(base + ix);
        fg.*._VtxWritePtr += cmd.nv;
        fg.*._IdxWritePtr += cmd.ni;
        fg.*._VtxCurrentIdx += cmd.nv;
        c.ImDrawList_PopTexture(fg);
        c.ImDrawList_PopClipRect(fg);
    }
}

fn place(p: c.ImVec2, origin: c.ImVec2, scale: f32, dx: f32, dy: f32) c.ImVec2 {
    return .{ .x = origin.x + (p.x - origin.x) * scale + dx, .y = origin.y + (p.y - origin.y) * scale + dy };
}
