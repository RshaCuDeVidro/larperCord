//! Configurações → Apps autorizados: os apps e bots que você autorizou a ver a sua conta
//! (GET /oauth2/tokens), com o ícone, o nome e o que cada um pode ver. "Desautorizar" tira
//! o acesso (um segundo clique confirma).
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const i18n = @import("i18n.zig");
const seg = @import("../core/seguranca.zig");
const servidor_ui = @import("servidor.zig");
const Id = @import("../core/types.zig").Id;

/// O app esperando o segundo clique de "Desautorizar".
var confirmar: Id = 0;

/// O ícone do app (do CDN, pelo cache de imagens); sem ele, a inicial.
fn icone(ctx: *d.Ctx, dl: *c.ImDrawList, cx: f32, cy: f32, a: *const seg.App) void {
    const r: f32 = 20;
    d.circle(dl, cx, cy, r, ctx.col(.elevated));
    if (a.icone.len > 0 and a.app_id != 0) {
        var ub: [160]u8 = undefined;
        const url = std.fmt.bufPrint(&ub, "https://cdn.discordapp.com/app-icons/{d}/{s}.png?size=64", .{ a.app_id, a.icone.slice() }) catch "";
        const fbs = ctx.io.*.DisplayFramebufferScale.x;
        switch (ctx.images.getEx(url, r * 2 * fbs, r * 2 * fbs, ctx.st.window_focused)) {
            .ready => |t| {
                c.ImDrawList_AddImageRounded(dl, t.ref, d.v(cx - r, cy - r), d.v(cx + r, cy + r), d.v(0, 0), d.v(1, 1), d.Rgba.white.col(1), r, 0);
                return;
            },
            else => {},
        }
    }
    const nome = a.nome.slice();
    const k: usize = if (nome.len > 0) @min(nome.len, std.unicode.utf8ByteSequenceLength(nome[0]) catch 1) else 0;
    d.text(dl, ctx.ui.get(.bold), 16, cx - d.width(ctx.ui.get(.bold), 16, nome[0..k]) / 2, cy - 9, ctx.col(.text), nome[0..k]);
}

pub fn page(p: anytype) void {
    const ctx = p.ctx;
    const s = &ctx.st.seguranca;
    p.title(i18n.tr("Apps autorizados", "Authorized Apps"));
    p.note(i18n.tr("Apps e sites em que você entrou com o Discord. Cada um vê só o que está escrito embaixo do nome.", "Apps and sites you signed in to with Discord. Each one only sees what's listed under its name."));
    if (ctx.store.demo) return p.note(i18n.tr("Na demonstração não há conta no Discord: os apps autorizados aparecem com uma conta de verdade.", "The demo has no Discord account: authorized apps show up with a real account."));
    if (s.apps_carga == .nada) ctx.act(.{ .seguranca = .apps });
    const carregando = s.indo.contains(.apps);
    if (p.buttonSoft(if (carregando) i18n.tr("Atualizando…", "Refreshing…") else i18n.tr("Atualizar", "Refresh")) and !carregando) ctx.act(.{ .seguranca = .apps });
    switch (s.apps_carga) {
        .nada, .carregando => return p.note(i18n.tr("Carregando os apps…", "Loading apps…")),
        .falhou => {
            var b: [300]u8 = undefined;
            return p.note(if (s.erroDe(.apps)) |why| i18n.fmt(&b, "Não deu para ver os apps: {s}", "Couldn't load the apps: {s}", .{why}) else i18n.tr("Não deu para ver os apps.", "Couldn't load the apps."));
        },
        .ok => {},
    }
    if (s.apps.len == 0) return p.note(i18n.tr("Nenhum app autorizado.", "No authorized apps."));
    const indo = s.indo.contains(.desautorizar);
    for (s.apps) |*a| {
        const conf = confirmar == a.id;
        const lbl = if (conf) i18n.tr("Confirmar", "Confirm") else i18n.tr("Desautorizar", "Deauthorize");
        const bw = d.width(p.font(.semibold), 14, lbl) + 28;
        const r: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = 66 };
        d.rect(p.dl, r, ctx.col(.rail).alpha(0.6), ctx.th.radius + 2);
        icone(ctx, p.dl, r.x + 32, r.y + 33, a);
        const tw = r.w - 72 - bw - 16;
        _ = d.textClipped(p.dl, p.font(.semibold), 15, r.x + 62, r.y + 12, ctx.col(.text), a.nome.slice(), tw);
        p.markText(.{ .x = r.x + 62, .y = r.y + 12, .w = @min(d.width(p.font(.semibold), 15, a.nome.slice()), tw), .h = 16 });
        var eb: [300]u8 = undefined;
        const esc = if (a.escopos.len > 0) i18n.fmt(&eb, "Pode: {s}", "Can: {s}", .{a.escopos.slice()}) else "";
        _ = d.textClipped(p.dl, p.font(.regular), 13, r.x + 62, r.y + 38, ctx.col(.muted), esc, tw);
        if (esc.len > 0) p.markText(.{ .x = r.x + 62, .y = r.y + 38, .w = @min(d.width(p.font(.regular), 13, esc), tw), .h = 14 });
        const br: d.Rect = .{ .x = r.right() - 16 - bw, .y = r.y + 16, .w = bw, .h = 34 };
        if (servidor_ui.botaoEm(ctx, p.dl, p.id(), br, lbl, if (conf) .perigo else .suave, !indo)) {
            if (!conf) confirmar = a.id else {
                confirmar = 0;
                ctx.act(.{ .seguranca = .{ .desautorizar = a.id } });
            }
        }
        p.y += r.h + 8;
    }
    p.y += 8;
}
