//! O aviso do que o Discord exige da conta (core/acao_conta.zig): uma faixa no topo que diz
//! o que falta (um e-mail verificado, um telefone, aceitar os termos…) e um botão que leva
//! ao lugar certo: Configurações → Minha conta para o e-mail, a página do Discord no
//! navegador para o resto. Some quando o Discord diz que resolveu; fechar esconde aquele
//! pedido até chegar outro. O app não tenta contornar nada.
//!
//! Como a faixa de versão nova (ui/aviso_atualizacao.zig): uma janela própria do ImGui, do
//! tamanho da faixa, que recebe o clique sem tirar o foco da caixa de texto.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const anim = @import("anim.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const att = @import("attachments.zig");
const acao = @import("../core/acao_conta.zig");

/// O pedido cuja faixa a pessoa fechou (outro pedido mostra de novo).
var fechada: acao.Acao = .nenhuma;

pub fn texto(a: acao.Acao) []const u8 {
    return switch (a) {
        .nenhuma => "",
        .termos => i18n.tr("O Discord atualizou os Termos de Serviço e a Política de Privacidade.", "Discord updated its Terms of Service and Privacy Policy."),
        .captcha => i18n.tr("O Discord pede um captcha para a sua conta continuar.", "Discord wants a captcha before your account can continue."),
        .email => i18n.tr("O Discord pede um e-mail verificado na sua conta.", "Discord requires a verified email on your account."),
        .email_de_novo => i18n.tr("O Discord pede que você verifique o e-mail da conta de novo.", "Discord wants you to verify your account's email again."),
        .telefone => i18n.tr("O Discord pede um telefone na sua conta.", "Discord requires a phone number on your account."),
        .telefone_de_novo => i18n.tr("O Discord pede que você confirme o telefone da conta de novo.", "Discord wants you to verify your account's phone number again."),
        .email_ou_telefone => i18n.tr("O Discord pede um e-mail verificado ou um telefone na sua conta.", "Discord requires a verified email or a phone number on your account."),
        .verificar => i18n.tr("O Discord pede que você verifique a sua conta antes de continuar.", "Discord wants you to verify your account before continuing."),
        .outra => i18n.tr("O Discord pede uma ação na sua conta antes de continuar.", "Discord needs you to do something on your account before continuing."),
    };
}

fn botao(a: acao.Acao) []const u8 {
    return switch (acao.destino(a)) {
        .minha_conta => i18n.tr("Minha conta", "My Account"),
        .termos => i18n.tr("Ler os termos", "Read the terms"),
        .discord => i18n.tr("Abrir o Discord no navegador", "Open Discord in the browser"),
    };
}

/// A faixa está na tela (a de quem vem embaixo dela desce).
pub fn visivel(ctx: *const d.Ctx) bool {
    return ctx.store.ready and acao.mostra(ctx.store.acao_conta, fechada);
}

pub fn draw(ctx: *d.Ctx, y_top: f32) void {
    const a = ctx.store.acao_conta;
    // Resolveu: o próximo pedido, mesmo igual ao fechado, aparece.
    if (a == .nenhuma) fechada = .nenhuma;
    if (!visivel(ctx)) return;
    const text = texto(a);
    const label = botao(a);
    const font = ctx.ui.get(.semibold);
    const fs: f32 = 13.5;
    const bf = ctx.ui.get(.medium);
    const bfs: f32 = 13;
    const tw = d.width(font, fs, text);
    const bw = d.width(bf, bfs, label) + 24;
    const h: f32 = 40;
    const w = @min(ctx.win.w - 32, 40 + tw + 12 + bw + 38);
    const box: d.Rect = .{ .x = ctx.win.x + (ctx.win.w - w) / 2, .y = y_top, .w = w, .h = h };

    c.ImGui_SetNextWindowPos(d.v(box.x, box.y), 0);
    c.ImGui_SetNextWindowSize(d.v(box.w, box.h), 0);
    _ = c.ImGui_Begin("##acao-conta", null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoBackground |
        c.ImGuiWindowFlags_NoSavedSettings | c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoScrollWithMouse | c.ImGuiWindowFlags_NoNav |
        c.ImGuiWindowFlags_NoFocusOnAppearing);
    defer c.ImGui_End();
    d.windowToFront();
    const dl = ctx.fg;
    const k = anim.to(anim.id("acao-conta", 0), 1, 16);
    const r: d.Rect = .{ .x = box.x, .y = box.y - (1 - k) * 10, .w = box.w, .h = box.h };
    qa.markTop(r, "acao-conta:{t}", .{a});
    // Os termos não travam a conta: a cor de destaque; o resto, a de perigo.
    const tom = if (acao.trava(a)) ctx.col(.danger) else ctx.col(.accent);
    d.shadow(dl, r, h / 2, 12, ctx.col(.shadow).alpha(k));
    d.rect(dl, r, ctx.col(.overlay).alpha(k), h / 2);
    d.border(dl, r, tom.alpha(0.7 * k), h / 2, 1);
    // Um "!" num círculo, desenhado (não depende do glifo da fonte).
    const cx = r.x + 21;
    const cy = r.y + h / 2;
    c.ImDrawList_AddCircleEx(dl, d.v(cx, cy), 8, tom.alpha(k).u(), 0, 1.6, 0);
    d.line(dl, cx, cy - 4.5, cx, cy + 1, tom.alpha(k), 1.8);
    d.circle(dl, cx, cy + 4, 1.1, tom.alpha(k));
    _ = d.textClipped(dl, font, fs, r.x + 38, d.centerY(r, fs), ctx.col(.text).alpha(k), text, r.w - 38 - 12 - bw - 38);

    const br: d.Rect = .{ .x = r.right() - 38 - bw, .y = r.y + 7, .w = bw, .h = h - 14 };
    const hb = d.hit(ctx, 1, br);
    qa.markTop(br, "acao-conta-botao", .{});
    const hk = anim.to(anim.id("acao-conta-btn", 0), if (hb.hovered) 1 else 0, 24);
    d.rect(dl, br, ctx.col(.accent).mix(d.Rgba.white, 0.12 * hk).alpha(k), br.h / 2);
    d.text(dl, bf, bfs, br.x + 12, d.centerY(br, bfs), d.Rgba.white.alpha(k), label);
    if (hb.clicked) switch (acao.destino(a)) {
        .minha_conta => {
            ctx.st.settings.page = .conta;
            ctx.act(.open_settings);
        },
        .termos => att.openUrl(acao.url_termos),
        .discord => att.openUrl(acao.url_discord),
    };

    const xr: d.Rect = .{ .x = r.right() - 32, .y = r.y + (h - 24) / 2, .w = 24, .h = 24 };
    const xh = d.hit(ctx, 2, xr);
    qa.markTop(xr, "acao-conta-fechar", .{});
    d.tip(ctx, xr, i18n.tr("Fechar (volta se o Discord pedir outra coisa)", "Close (comes back if Discord asks for something else)"), xh.hovered);
    if (xh.hovered) d.circle(dl, xr.x + 12, xr.y + 12, 12, ctx.col(.hover).alpha(k));
    const xc = ctx.col(.muted).alpha(k);
    d.line(dl, xr.x + 8, xr.y + 8, xr.x + 16, xr.y + 16, xc, 1.6);
    d.line(dl, xr.x + 16, xr.y + 8, xr.x + 8, xr.y + 16, xc, 1.6);
    if (xh.clicked) fechada = a;
}

/// Troca de conta: o pedido fechado era da outra.
pub fn reset() void {
    fechada = .nenhuma;
}
