//! A janela "Verificação de segurança": o Discord pediu um captcha num pedido (entrar num
//! servidor, pedido de amizade, abrir uma conversa…) e a janelinha do hCaptcha está
//! aberta (app_verificacao.zig). Cancelar fecha a janelinha e o pedido fica com o erro de
//! antes; sem o WebKitGTK/WebView2, diz o que instalar.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const popup = @import("popup.zig");
const forum = @import("forum.zig");
const inbox = @import("inbox.zig");
const anim = @import("anim.zig");
const verif = @import("../app_verificacao.zig");

/// Os botões da janela.
const id_cancelar: usize = 8975;
const id_fechar: usize = 8976;

pub fn draw(ctx: *d.Ctx) void {
    const e = verif.snapshot();
    const r = forum.dialogRect(ctx, 440, 230);
    const dl = popup.beginWindow("##verificacao", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    const fam = ctx.ui;
    const x = r.x + 18;
    const w = r.w - 36;
    d.text(dl, fam.get(.bold), 17, x, r.y + 16, ctx.col(.text), i18n.tr("Verificação de segurança", "Security check"));
    var y = r.y + 50;
    const motivo = switch (e.para) {
        .convite => i18n.tr("O Discord quer uma verificação antes de você entrar neste servidor.", "Discord wants a security check before you join this server."),
        .amizade => i18n.tr("O Discord quer uma verificação antes de mandar este pedido de amizade.", "Discord wants a security check before sending this friend request."),
        .repetir => switch (e.o_que) {
            .mensagem => i18n.tr("O Discord quer uma verificação antes de mandar esta mensagem.", "Discord wants a security check before sending this message."),
            .conversa => i18n.tr("O Discord quer uma verificação antes de abrir esta conversa.", "Discord wants a security check before opening this conversation."),
            .outro => i18n.tr("O Discord quer uma verificação antes de terminar o que você pediu.", "Discord wants a security check before finishing what you asked for."),
        },
        .qr, .login => i18n.tr("O Discord quer uma verificação antes de você entrar.", "Discord wants a security check before you sign in."),
    };
    y += inbox.wrapText(dl, fam.get(.regular), 13.5, x, y, w, motivo, 3, ctx.col(.text)) + 10;
    const nota: []const u8 = switch (e.fase) {
        .aberta => i18n.tr("Resolva o captcha na janela que abriu. Ela fecha sozinha quando terminar.", "Solve the captcha in the window that opened. It closes by itself when you're done."),
        .sem_webview => verif.faltaTexto(),
        .falhou => i18n.tr("Não consegui abrir a verificação. O pedido ficou como estava.", "Couldn't open the check. The request was left as it was."),
        .cancelada, .nada, .nao_capturou => "",
    };
    const erro = e.fase == .sem_webview or e.fase == .falhou;
    if (e.fase == .aberta) {
        // Pontinhos andando: a janelinha é outro processo, aqui só se espera.
        const t: f32 = @floatFromInt(@mod(ctx.now_ms, 1200));
        const k: usize = @intFromFloat(t / 400);
        for (0..3) |i| d.circle(dl, x + 4 + @as(f32, @floatFromInt(i)) * 10, y + 8, 3, ctx.col(.muted).alpha(if (i == k) 1 else 0.35));
        anim.at(ctx.now_ms + 400);
        y += inbox.wrapText(dl, fam.get(.regular), 12.5, x + 36, y, w - 36, nota, 3, ctx.col(.muted));
    } else if (nota.len > 0) {
        y += inbox.wrapText(dl, fam.get(.regular), 12.5, x, y, w, nota, 4, if (erro) ctx.col(.danger) else ctx.col(.muted));
    }
    qa.mark(r, "verificacao", .{});

    const label = if (e.fase == .aberta) i18n.tr("Cancelar", "Cancel") else i18n.tr("Fechar", "Close");
    const bw = inbox.buttonWidth(ctx, label);
    const br: d.Rect = .{ .x = r.right() - 18 - bw, .y = r.bottom() - 46, .w = bw, .h = 28 };
    qa.mark(br, "verificacao-botao", .{});
    if (inbox.button(ctx, dl, if (e.fase == .aberta) id_cancelar else id_fechar, br, label, false)) {
        if (e.fase == .aberta) return verif.cancelar();
        verif.fecharAviso();
        // Do convite: volta para ele, que diz o que aconteceu (abriu no navegador, ou não entrou).
        if (e.para == .convite) {
            ctx.st.popup = .join_invite;
        } else popup.close(ctx);
    }
}
