//! Configurações → Avançado → Sistema: abrir o larperCord quando o computador ligar (e já
//! na bandeja). Os interruptores mostram o que está no arquivo do início automático ou no
//! registro, não uma opção do settings.kdl: o que platform/iniciar.zig lê é o que vale.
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
}

pub fn aplicar(ctx: *d.Ctx, want: iniciar.Estado) void {
    if (iniciar.aplicar(want)) return;
    if (sys.windows) {
        ctx.st.showToast(ctx.now_ms, true, "O Windows não deixou mudar os programas que abrem com ele.", "Windows didn't allow changing the programs that open with it.", .{});
    } else ctx.st.showToast(ctx.now_ms, true, "Não deu para gravar em ~/.config/autostart.", "Couldn't write to ~/.config/autostart.", .{});
}
