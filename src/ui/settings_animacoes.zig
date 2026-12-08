//! Configurações → Animações: o interruptor geral (o mesmo "Reduzir movimento" da
//! Acessibilidade, ao contrário), seguir o sistema, a velocidade, o estilo e um interruptor
//! por grupo (anim.Group). Em cima, uma faixa com três amostras que repetem (uma mensagem
//! chegando, um interruptor e um painel abrindo) com o que está escolhido agora. Ela só pede
//! quadro com a página na tela e a janela em foco, e entre um movimento e outro dorme até o
//! próximo: nada roda com a página fechada.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const S = @import("settings_state.zig");
const sistema = @import("../platform/movimento_sistema.zig");

/// Uma volta da faixa de amostras (na velocidade 1): cada amostra anda uma vez em cada metade.
const cycle_ms: f32 = 2400;
/// Quanto dura cada movimento das amostras (os mesmos tempos do app).
const enter_ms: f32 = 200;
const switch_ms: f32 = 180;
const panel_ms: f32 = 220;

pub fn page(p: anytype) void {
    const ctx = p.ctx;
    const s = &ctx.st.settings;
    p.title(i18n.tr("Animações", "Animations"));
    preview(p);

    var on = !s.reduce_motion;
    p.toggle(i18n.tr("Animações", "Animations"), i18n.tr("Desligado, tudo aparece e some na hora. É a mesma opção do \"Reduzir movimento\" da Acessibilidade, ao contrário.", "When off, everything appears and disappears at once. It's the same option as \"Reduce motion\" in Accessibility, the other way around."), &on);
    s.reduce_motion = !on;
    p.toggleIf(i18n.tr("Seguir o sistema", "Follow the system"), i18n.tr("Para as animações quando o sistema pede menos movimento: \"Animações\" desligado no GNOME, a velocidade das animações no mínimo no KDE, ou \"Mostrar animações no Windows\" desligado. Confere de novo quando a janela volta ao foco.", "Stops animations when the system asks for less motion: \"Animations\" off in GNOME, animation speed at its minimum in KDE, or \"Show animations in Windows\" off. Checks again when the window gets focus back."), &s.anim_follow_system, on);
    if (on and s.anim_follow_system) p.note(if (sistema.systemReduced())
        i18n.tr("O sistema pede menos movimento agora: as animações estão paradas.", "The system is asking for less motion right now: animations are stopped.")
    else
        i18n.tr("O sistema deixa as animações ligadas.", "The system leaves animations on."));

    p.heading(i18n.tr("Movimento", "Motion"));
    p.slider(i18n.tr("Velocidade", "Speed"), &s.anim_speed, 0.5, 2, "{d:.2}×", 1);
    // Em passos de 0,05: o arquivo guarda 1.250, não 1.2471.
    s.anim_speed = std.math.clamp(@round(s.anim_speed * 20) / 20, 0.5, 2);
    var nb: [200]u8 = undefined;
    p.note(i18n.fmt(&nb, "Multiplica a do tema ({d:.2}×). Mais que 1 é mais rápido.", "Multiplies the theme's speed ({d:.2}×). Above 1 is faster.", .{ctx.th.motion_speed}));
    p.segmented(&.{ i18n.tr("Seguir o tema", "Follow theme"), i18n.tr("Suave", "Smooth"), i18n.tr("Mola", "Spring"), i18n.tr("Nenhum", "None") }, &s.anim_style);
    p.note(i18n.tr("Suave assenta sem passar do ponto; Mola passa um tico e volta no que muda de lugar ou de tamanho; Nenhum para tudo. Fora de \"Seguir o tema\", vale no lugar do que o tema pede.", "Smooth settles without overshooting; Spring overshoots a little and comes back on things that move or resize; None stops everything. Anything but \"Follow theme\" overrides what the theme asks for."));

    p.heading(i18n.tr("O que anima", "What animates"));
    for (std.enums.values(anim.Group)) |grp| {
        const txt = groupText(grp);
        p.toggleIf(txt[0], txt[1], S.animGroup(s, grp), on);
        // Junto da navegação: como a linha escolhida troca nas listas (ui/realce.zig).
        if (grp == .navegacao) {
            p.line(.bold, 12, ctx.col(.muted), i18n.tr("SELEÇÃO", "SELECTION"), 22);
            p.segmented(&.{ i18n.tr("Desliza", "Slide"), i18n.tr("Esmaece", "Fade") }, &s.anim_selecao);
            s.anim_selecao = @min(s.anim_selecao, 1);
            p.note(i18n.tr("A linha escolhida nos canais, nas conversas e no menu das Configurações: um fundo só que desliza até a nova, ou uma apaga e a outra acende. Sem as animações de navegação, ele pula direto.", "The selected row in channels, conversations and the Settings menu: one highlight that slides to the new one, or one fades out as the other fades in. With navigation animations off, it jumps straight there."));
        }
        // O mascote do canto tem as opções dele: um caminho até lá, sem repetir nada aqui.
        if (grp == .fundo) {
            p.note(i18n.tr("O que o mascote do canto faz sozinho tem as opções dele, na página Mascote.", "What the corner mascot does on its own has its own options, on the Mascot page."));
            if (p.buttonSoft(i18n.tr("Abrir a página Mascote", "Open the Mascot page"))) s.page = .mascote;
        }
    }
}

fn groupText(grp: anim.Group) [2][]const u8 {
    return switch (grp) {
        .conversa => .{ i18n.tr("Conversa", "Conversation"), i18n.tr("A mensagem que chega, a sua passando de enviando para enviada, as reações, as imagens esmaecendo, o esqueleto do carregamento, o \"digitando\" e a mensagem apagada que fecha.", "Messages arriving, yours going from sending to sent, reactions, images fading in, the loading placeholder, \"typing\" and a deleted message closing up.") },
        .navegacao => .{ i18n.tr("Navegação e painéis", "Navigation and panels"), i18n.tr("Trocar de canal, as abas, a lista de membros e os painéis que abrem e fecham, as Configurações e o realce do menu delas, a barra de novas mensagens e o \"Ir para o fim\".", "Switching channels, tabs, the member list and panels opening and closing, Settings and its menu highlight, the new messages bar and \"Jump to present\".") },
        .popups => .{ i18n.tr("Popups e menus", "Popups and menus"), i18n.tr("Abrir e fechar menus, perfis, janelas de diálogo e os seletores.", "Opening and closing menus, profiles, dialogs and the pickers.") },
        .voz => .{ i18n.tr("Voz e calls", "Voice and calls"), i18n.tr("O anel de quem fala, os quadros da call indo para o lugar novo, quem entra e sai do canal de voz, o painel da call e as reações na call.", "The speaking ring, call tiles moving to their new places, people joining and leaving a voice channel, the call panel and call reactions.") },
        .hover => .{ i18n.tr("Detalhes do mouse", "Hover details"), i18n.tr("Botões, interruptores, caixinhas, a linha da mensagem e a barra dela, as dicas, o ícone do servidor e o emoji sob o mouse.", "Buttons, switches, checkboxes, the message row and its bar, tooltips, the server icon and the emoji under the mouse.") },
        .enfeites => .{ i18n.tr("Enfeites", "Decorations"), i18n.tr("Efeitos de perfil, plaquinhas e decorações de avatar animadas e as faíscas da super reação.", "Profile effects, animated nameplates and avatar decorations, and super reaction sparks.") },
        .fundo => .{ i18n.tr("Fundo", "Background"), i18n.tr("Os fundos animados do tema (estrelas, chuva, ondas…).", "The theme's animated backgrounds (stars, rain, waves…).") },
    };
}

// --- A faixa de amostras ---------------------------------------------------------

/// O progresso (0..1, reto) de um movimento que começou `el` ms atrás e dura `ms`.
fn progress(el: i64, ms: f32) f32 {
    return anim.fraction(el, anim.duration(ms));
}

/// Pede o próximo quadro: já, se algo anda; senão, só na hora do próximo movimento.
fn schedule(moving: bool, next_ms: i64, focused: bool) void {
    if (!focused) return;
    if (moving) anim.active = true else anim.at(next_ms);
}

fn preview(p: anytype) void {
    const ctx = p.ctx;
    const dl = p.dl;
    const h: f32 = 132;
    const box: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = h };
    const radius = ctx.th.radius + 4;
    d.rect(dl, box, ctx.col(.rail).mix(ctx.col(.surface), 0.45), radius);
    d.border(dl, box, ctx.col(.border), radius, 1);
    qa.mark(box, "anim-preview", .{});
    p.y += h + 18;

    // Com tudo desligado a faixa fica parada, no fim de cada movimento.
    const stopped = anim.instant;
    const focused = ctx.st.window_focused;
    const period: i64 = @max(200, @as(i64, @intFromFloat(anim.duration(cycle_ms))));
    const now = ctx.now_ms;
    const phase = @mod(now, period);
    const half = @divTrunc(period, 2);
    const second = phase >= half;
    const el = if (second) phase - half else phase;
    const next_event = now - el + half;

    const gap: f32 = 12;
    const cw = (box.w - gap * 4) / 3;
    const cells = [3]d.Rect{
        .{ .x = box.x + gap, .y = box.y + gap, .w = cw, .h = h - gap * 2 - 18 },
        .{ .x = box.x + gap * 2 + cw, .y = box.y + gap, .w = cw, .h = h - gap * 2 - 18 },
        .{ .x = box.x + gap * 3 + cw * 2, .y = box.y + gap, .w = cw, .h = h - gap * 2 - 18 },
    };
    const labels = [3][]const u8{ i18n.tr("Mensagem", "Message"), i18n.tr("Interruptor", "Switch"), i18n.tr("Painel", "Panel") };
    const font = ctx.ui.get(.medium);
    for (cells, labels) |cell, lbl| {
        d.rect(dl, cell, ctx.col(.surface), @max(ctx.th.radius, 4));
        const tw = d.width(font, 12, lbl);
        _ = d.textClipped(dl, font, 12, cell.x + @max(0, (cell.w - tw) / 2), cell.bottom() + 5, ctx.col(.faint), lbl, cell.w);
    }

    // 1. Uma mensagem chega (esmaece e sobe) na primeira metade e sai na segunda.
    {
        const live = !stopped and anim.on(.conversa);
        const t = if (live) progress(el, enter_ms) else 1;
        schedule(live and t < 1, next_event, focused);
        const k = if (second) 1 - t else t;
        const cell = cells[0];
        const row_h: f32 = 22;
        var y = cell.y + 10;
        for (0..2) |i| {
            sampleRow(ctx, dl, cell, y, @as(f32, @floatFromInt(i)) * 0.15, 1);
            y += row_h + 6;
        }
        const rise = 10 * (1 - (if (second) k else anim.curve(t)));
        sampleRow(ctx, dl, cell, y + rise, 0.3, if (second) k else anim.easeOut(t));
    }

    // 2. Um interruptor liga na primeira metade e desliga na segunda.
    {
        const live = !stopped and anim.on(.hover);
        const t = if (live) progress(el, switch_ms) else 1;
        schedule(live and t < 1, next_event, focused);
        const knob = if (second) 1 - anim.curve(t) else anim.curve(t);
        const tint = if (second) 1 - anim.easeOut(t) else anim.easeOut(t);
        const cell = cells[1];
        const sw: d.Rect = .{ .x = cell.x + cell.w / 2 - 24, .y = cell.y + cell.h / 2 - 14, .w = 48, .h = 28 };
        d.rect(dl, sw, ctx.col(.faint).mix(ctx.col(.accent), tint), 14);
        d.circle(dl, sw.x + 14 + knob * 20, sw.y + 14, 11, d.Rgba.white);
    }

    // 3. Um painel abre do lado na primeira metade (a conversa encolhe junto) e fecha na segunda.
    {
        const live = !stopped and anim.on(.navegacao);
        const t = if (live) progress(el, panel_ms) else 1;
        schedule(live and t < 1, next_event, focused);
        const k = std.math.clamp(if (second) 1 - anim.curve(t) else anim.curve(t), 0, 1.05);
        const cell = cells[2];
        const inner = cell.inset(6, 6);
        const full_w = inner.w * 0.38;
        const pw = @round(full_w * k);
        const chat_w = inner.w - pw - (if (pw > 0) @as(f32, 4) else 0);
        // A conversa: três linhas que acompanham a largura.
        var y = inner.y + 6;
        for ([_]f32{ 0.9, 0.7, 0.8 }) |frac| {
            d.rect(dl, .{ .x = inner.x + 4, .y = y, .w = @max(0, (chat_w - 8) * frac), .h = 7 }, ctx.col(.muted).alpha(0.45), 3.5);
            y += 15;
        }
        if (pw >= 1) {
            // O painel tem a largura dele e entra deslizando, cortado na borda.
            const pr: d.Rect = .{ .x = inner.right() - pw, .y = inner.y, .w = pw, .h = inner.h };
            c.ImDrawList_PushClipRect(dl, d.v(pr.x, pr.y), d.v(pr.right(), pr.bottom()), true);
            const full: d.Rect = .{ .x = pr.x, .y = pr.y, .w = full_w, .h = inner.h };
            d.rect(dl, full, ctx.col(.sidebar), 4);
            var py = full.y + 6;
            for (0..3) |_| {
                d.circle(dl, full.x + 9, py + 4, 4, ctx.col(.online));
                d.rect(dl, .{ .x = full.x + 17, .y = py + 1, .w = full.w - 24, .h = 6 }, ctx.col(.muted).alpha(0.5), 3);
                py += 14;
            }
            c.ImDrawList_PopClipRect(dl);
        }
    }

    if (stopped) {
        const msg = i18n.tr("Animações desligadas", "Animations are off");
        const f = ctx.ui.get(.semibold);
        const tw = d.width(f, 13, msg);
        const pill: d.Rect = .{ .x = box.x + (box.w - tw - 24) / 2, .y = box.y + h / 2 - 14, .w = tw + 24, .h = 28 };
        d.rect(dl, pill, ctx.col(.overlay), 14);
        d.border(dl, pill, ctx.col(.border), 14, 1);
        d.text(dl, f, 13, pill.x + 12, d.centerY(pill, 13), ctx.col(.text), msg);
    }
}

/// Uma linha de mensagem de mentira: a bolinha da foto e duas barras de texto.
fn sampleRow(ctx: *d.Ctx, dl: *c.ImDrawList, cell: d.Rect, y: f32, shade: f32, alpha: f32) void {
    if (alpha <= 0.01) return;
    d.circle(dl, cell.x + 16, y + 9, 8, ctx.col(.accent).mix(ctx.col(.muted), shade).alpha(alpha));
    d.rect(dl, .{ .x = cell.x + 30, .y = y + 2, .w = @min(60, cell.w - 40), .h = 6 }, ctx.col(.text).alpha(0.55 * alpha), 3);
    d.rect(dl, .{ .x = cell.x + 30, .y = y + 12, .w = @max(0, cell.w - 44), .h = 6 }, ctx.col(.muted).alpha(0.45 * alpha), 3);
}
