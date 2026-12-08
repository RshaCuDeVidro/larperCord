//! "Saindo do larperCord": a pergunta antes de abrir no navegador um link mascarado (o
//! texto mostra uma coisa e leva a outra) ou um link de um cartão de bot ou de link, com o
//! domínio de verdade em destaque e o endereço inteiro embaixo, como o app oficial. As
//! regras (quando perguntar, quem é do Discord, a lista de confiança) ficam em
//! core/link_seguro.zig; "Confiar neste domínio" vai para as configurações.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const popup = @import("popup.zig");
const entrada = @import("entrada.zig");
const att = @import("attachments.zig");
const seguro = @import("../core/link_seguro.zig");
const settings_state = @import("settings_state.zig");

var url_buf: [2048]u8 = undefined;
var url_len: usize = 0;
var texto_buf: [256]u8 = undefined;
var texto_len: usize = 0;
var confiar = false;
/// Muda a cada pergunta (a animação de abrir recomeça).
var serial: u32 = 0;

/// Abre `url` (o que o link mostrava era `texto`; `de_cartao`: veio de um cartão): direto,
/// ou pela pergunta quando o link engana ou vem de um cartão (core/link_seguro.zig).
pub fn abrir(ctx: *d.Ctx, url: []const u8, texto: []const u8, de_cartao: bool) void {
    if (!seguro.perguntar(texto, url, de_cartao, ctx.st.settings.trusted_domains.slice())) return att.openUrl(url);
    // Endereço que nem cabe aqui não abre (nem perguntando).
    if (url.len > url_buf.len) return;
    @memcpy(url_buf[0..url.len], url);
    url_len = url.len;
    // O texto do link, se ele mostrava outra coisa (para a pessoa comparar).
    const tx = if (seguro.mascarado(texto, url)) d.utf8Prefix(texto, texto_buf.len) else "";
    @memcpy(texto_buf[0..tx.len], tx);
    texto_len = tx.len;
    confiar = false;
    serial +%= 1;
    ctx.st.popup = .link_confirm;
}

/// O endereço esperando a resposta (o QA confere).
pub fn pendente() []const u8 {
    return url_buf[0..url_len];
}

pub fn key() u64 {
    return serial;
}

fn close(ctx: *d.Ctx) void {
    url_len = 0;
    popup.close(ctx);
}

pub fn draw(ctx: *d.Ctx) void {
    if (url_len == 0) return popup.close(ctx);
    const url = url_buf[0..url_len];
    const texto = texto_buf[0..texto_len];
    const host = seguro.host(url);
    const fam = ctx.ui;
    const r = forum.dialogRect(ctx, 480, if (texto.len > 0) 330 else 296);
    const dl = popup.beginWindow("##link-confirm", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "link-confirm", .{});
    const x = r.x + 18;
    const w = r.w - 36;
    var y = r.y + 16;
    d.text(dl, fam.get(.bold), 17, x, y, ctx.col(.text), i18n.tr("Saindo do larperCord", "Leaving larperCord"));
    y += 32;
    d.text(dl, fam.get(.regular), 13, x, y, ctx.col(.muted), i18n.tr("Este link leva para:", "This link is taking you to:"));
    y += 22;
    // O domínio de verdade, grande: é ele que decide para onde o navegador vai.
    const hr: d.Rect = .{ .x = x, .y = y, .w = w, .h = 26 };
    qa.mark(hr, "link-confirm-host:{s}", .{d.utf8Prefix(host, 64)});
    _ = d.textClipped(dl, fam.get(.bold), 18, x, y, ctx.col(.text), host, w);
    y += 30;
    // O endereço inteiro, menor, em até três linhas.
    const box: d.Rect = .{ .x = x, .y = y, .w = w, .h = 64 };
    d.rect(dl, box, ctx.col(.rail).mix(ctx.col(.surface), 0.35), @max(ctx.th.radius, 4));
    _ = inbox.wrapText(dl, fam.get(.regular), 12.5, box.x + 10, box.y + 8, box.w - 20, url, 3, ctx.col(.link));
    y = box.bottom() + 10;
    if (texto.len > 0) {
        var tb: [400]u8 = undefined;
        const aviso = i18n.fmt(&tb, "O texto do link mostrava: {s}", "The link text said: {s}", .{texto});
        y += inbox.wrapText(dl, fam.get(.regular), 12.5, x, y, w, aviso, 2, ctx.col(.idle)) + 6;
    }
    // Confiar: os próximos links desse domínio abrem sem perguntar.
    const cb: d.Rect = .{ .x = x, .y = y, .w = w, .h = 26 };
    qa.mark(cb, "link-confirm-trust", .{});
    if (d.hit(ctx, 0x7390, cb).clicked) confiar = !confiar;
    entrada.checkbox(ctx, dl, cb.x, cb.y + 4, confiar);
    var lb: [200]u8 = undefined;
    _ = d.textClipped(dl, fam.get(.regular), 13, cb.x + 26, d.centerY(cb, 13), ctx.col(.muted), i18n.fmt(&lb, "Confiar em links de {s} daqui em diante", "Trust {s} links from now on", .{d.utf8Prefix(host, 80)}), cb.w - 28);

    const go_lbl = i18n.tr("Abrir o site", "Visit Site");
    const gw = d.width(fam.get(.semibold), 13.5, go_lbl) + 36;
    const gr: d.Rect = .{ .x = r.right() - 18 - gw, .y = r.bottom() - 50, .w = gw, .h = 34 };
    qa.mark(gr, "link-confirm-open", .{});
    const go = forum.primary(ctx, dl, fam, 0x7391, gr, go_lbl, true);
    const cancel = i18n.tr("Cancelar", "Cancel");
    const cw = inbox.buttonWidth(ctx, cancel);
    const cr: d.Rect = .{ .x = gr.x - cw - 10, .y = gr.y + 3, .w = cw, .h = 28 };
    qa.mark(cr, "link-confirm-cancel", .{});
    if (inbox.button(ctx, dl, 0x7392, cr, cancel, false)) return close(ctx);
    if (!go) return;
    if (confiar) {
        var buf: [255]u8 = undefined;
        const s = &ctx.st.settings;
        s.trusted_domains.set(seguro.comConfiavel(&buf, s.trusted_domains.slice(), host));
        ctx.act(.save_settings);
    }
    att.openUrl(url);
    close(ctx);
}

comptime {
    // A lista de confiança cabe inteira no texto das configurações.
    std.debug.assert(@typeInfo(@FieldType(settings_state.Text, "buf")).array.len == 255);
}
