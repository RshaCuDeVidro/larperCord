//! Arrastar uma imagem ou um arquivo da conversa para fora do app (platform/arrastar.zig). O
//! outro programa precisa de um arquivo pronto: quando o mouse sai do lugar com o botão
//! apertado, o original vai para a pasta temporária (na hora, se já está no computador; senão
//! é baixado com o botão ainda apertado), e o arraste começa. Soltar antes cancela.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const plat = @import("../platform/arrastar.zig");
const temporarios = @import("../platform/temporarios.zig");
const salvar = @import("../core/salvar.zig");
const net = @import("../net/exportar.zig");
const exportar_ui = @import("exportar.zig");

var job: ?*net.SaveJob = null;
var tamanho: u64 = 0;
/// Este aperto do botão já virou um arraste (ou já desistiu): espera soltar.
var usado = false;
/// QA: o arraste de verdade não começa; fica anotado o arquivo que iria.
pub var qa_path: [1100]u8 = undefined;
pub var qa_len: usize = 0;

/// Depois do `hit` de uma imagem ou de um arquivo.
pub fn item(ctx: *d.Ctx, hb: d.Hit, pick: salvar.Pick, size: u64) void {
    if (!ctx.st.settings.drag_out or ctx.pip or pick.url.len == 0 or pick.page) return;
    if (!hb.hovered and !hb.held) return;
    if (!qa.on() and !plat.preparar(c.SDL_GetMouseFocus())) return;
    if (!hb.held or usado or job != null or !c.ImGui_IsMouseDragging(0, 10)) return;
    usado = true;
    var sb: [256]u8 = undefined;
    const nome = salvar.sanitizeName(&sb, pick.name, i18n.tr("arquivo", "file"));
    var pb: [1100]u8 = undefined;
    const path = temporarios.novo(&pb, nome) orelse return;
    job = net.startSave(pick, path, exportar_ui.jaTem(pick.url), &exportar_ui.wakeUi);
    tamanho = size;
}

/// Uma vez por quadro, por cima de tudo.
pub fn frame(ctx: *d.Ctx) void {
    const apertado = c.ImGui_IsMouseDown(0);
    if (!apertado) usado = false;
    const j = job orelse return;
    if (!j.finished()) {
        if (!apertado) j.cancel();
        aviso(ctx, j);
        return anim.every(50);
    }
    const ok = j.phase.load(.acquire) == .done;
    var pb: [1100]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&pb, "{s}", .{j.pathSlice()}, 0) catch unreachable;
    j.destroy();
    job = null;
    if (!ok or !apertado) {
        temporarios.apagar(path);
        if (!ok and apertado) ctx.st.showToast(ctx.now_ms, true, "não consegui preparar o arquivo para arrastar", "couldn't prepare the file to drag", .{});
        return;
    }
    if (qa.on()) {
        @memcpy(qa_path[0..path.len], path);
        qa_len = path.len;
    } else if (!plat.comecar(c.SDL_GetMouseFocus(), path)) return temporarios.apagar(path);
    // Quem recebe o soltar agora é o sistema: o app esquece o botão, com o mouse fora de tudo
    // para o soltar não valer como um clique na imagem.
    c.ImGuiIO_AddMousePosEvent(ctx.io, -std.math.floatMax(f32), -std.math.floatMax(f32));
    c.ImGuiIO_AddMouseButtonEvent(ctx.io, 0, false);
}

fn aviso(ctx: *d.Ctx, j: *net.SaveJob) void {
    var b: [96]u8 = undefined;
    const total = @max(tamanho, j.total.load(.monotonic));
    const t = if (total > 0)
        i18n.fmt(&b, "Preparando… {d}%", "Preparing… {d}%", .{@min(j.feito.load(.monotonic) * 100 / total, 100)})
    else
        i18n.tr("Preparando…", "Preparing…");
    const f = ctx.ui.get(.semibold);
    const r: d.Rect = .{ .x = ctx.mouse.x + 14, .y = ctx.mouse.y + 14, .w = d.width(f, 12.5, t) + 20, .h = 28 };
    d.rect(ctx.fg, r, ctx.col(.overlay), 8);
    d.border(ctx.fg, r, ctx.col(.border), 8, 1);
    d.text(ctx.fg, f, 12.5, r.x + 10, d.centerY(r, 12.5), ctx.col(.text), t);
}

pub fn shutdown() void {
    const j = job orelse return;
    j.destroy();
    job = null;
}
