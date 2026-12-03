//! Configurações → Avançado → Sistema: abrir o larperCord quando o computador ligar (e já
//! na bandeja), e abrir os links discord:// com ele. Os interruptores mostram o que está no
//! arquivo do início automático ou no registro, não uma opção do settings.kdl: o que
//! platform/iniciar.zig lê é o que vale. Os links só passam para cá com o clique no botão.
const std = @import("std");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const sys = @import("../platform/sys.zig");
const iniciar = @import("../platform/iniciar.zig");

/// `p` é a página das configurações (settings.zig). `has_tray`: um painel mostra ícones.
pub fn section(p: anytype, has_tray: bool) void {
    if (sys.web) return;
    const ctx = p.ctx;
    p.heading(i18n.tr("Sistema", "System"));
    const st = iniciar.estado(ctx.now_ms);
    var ligado = st.ligado;
    p.toggle(i18n.tr("Abrir o larperCord quando o computador ligar", "Open larperCord when the computer starts"), if (sys.windows)
        i18n.tr("Entra nos programas que abrem com o Windows (o Gerenciador de Tarefas também mostra e desliga).", "Adds it to the programs that open with Windows (Task Manager also shows and turns it off).")
    else
        i18n.tr("Grava dev.larpercord.desktop em ~/.config/autostart, que o ambiente gráfico abre no login; desligar apaga o arquivo.", "Writes dev.larpercord.desktop to ~/.config/autostart, which your desktop opens at login; turning it off deletes the file."), &ligado);
    if (ligado != st.ligado) aplicar(ctx, .{ .ligado = ligado, .escondido = st.escondido });

    // Na bandeja só com caminho de volta: o ícone (a opção ligada e um painel que mostra).
    const pode = st.ligado and has_tray and ctx.st.settings.close_to_tray;
    var escondido = st.escondido and st.ligado;
    p.toggleIf(i18n.tr("Começar minimizado na bandeja", "Start minimized to the tray"), i18n.tr("Ao abrir com o computador, fica só o ícone na bandeja, já conectado. Sem bandeja na hora, a janela aparece.", "When it opens with the computer, only the tray icon shows, already connected. With no tray at that moment, the window shows."), &escondido, pode);
    if (pode and escondido != st.escondido) aplicar(ctx, .{ .ligado = true, .escondido = escondido });
    if (st.ligado and !pode) {
        const y0 = p.y;
        p.note(if (!ctx.st.settings.close_to_tray)
            i18n.tr("Precisa de Fechar para a bandeja ligado: sem o ícone, a janela é o único caminho de volta.", "Needs Close to tray on: without the icon, the window is the only way back.")
        else
            i18n.tr("Indisponível: nenhum painel do sistema mostra ícones agora.", "Unavailable: no system panel shows icons right now."));
        qa.mark(.{ .x = p.x, .y = y0, .w = p.w, .h = p.y - y0 }, "autostart-hidden-off", .{});
    }
    linksRow(p);
}

/// "Abrir links discord:// com o larperCord": o botão e quem abre os links hoje.
fn linksRow(p: anytype) void {
    const ctx = p.ctx;
    if (iniciar.registroTerminou()) |r| resultado(ctx, r);
    p.y += 6;
    if (p.buttonSoft(i18n.tr("Abrir links discord:// com o larperCord", "Open discord:// links with larperCord")) and !iniciar.registrando()) {
        resultado(ctx, iniciar.registrarLinks());
    }
    const est = iniciar.linksEstado(ctx.now_ms);
    var nb: [256]u8 = undefined;
    const y0 = p.y;
    p.note(switch (est.dono) {
        .nosso => i18n.tr("O larperCord já abre os links discord:// deste computador: o \"Abrir no app\" do navegador e os links de outros programas vêm para cá, para a janela que estiver aberta.", "larperCord already opens this computer's discord:// links: the browser's \"Open in app\" and links from other programs come here, to the window that's open."),
        .outro => i18n.fmt(&nb, "Hoje eles abrem em {s}. O botão troca para o larperCord.", "Right now they open in {s}. The button switches them to larperCord.", .{est.outro}),
        .nenhum => i18n.tr("Nenhum app foi escolhido para os links discord:// ainda. O botão escolhe o larperCord.", "No app has been chosen for discord:// links yet. The button picks larperCord."),
    });
    qa.mark(.{ .x = p.x, .y = y0, .w = p.w, .h = p.y - y0 }, "discord-links:{t}", .{est.dono});
}

fn resultado(ctx: *d.Ctx, r: iniciar.Registro) void {
    switch (r) {
        .rodando => {},
        .pronto => ctx.st.showToast(ctx.now_ms, false, "Pronto: os links discord:// abrem no larperCord.", "Done: discord:// links open in larperCord.", .{}),
        .falhou => ctx.st.showToast(ctx.now_ms, true, "Não deu para fazer o larperCord abrir os links discord://.", "Couldn't make larperCord open discord:// links.", .{}),
    }
}

pub fn aplicar(ctx: *d.Ctx, want: iniciar.Estado) void {
    if (iniciar.aplicar(want)) return;
    if (sys.windows) {
        ctx.st.showToast(ctx.now_ms, true, "O Windows não deixou mudar os programas que abrem com ele.", "Windows didn't allow changing the programs that open with it.", .{});
    } else ctx.st.showToast(ctx.now_ms, true, "Não deu para gravar em ~/.config/autostart.", "Couldn't write to ~/.config/autostart.", .{});
}
