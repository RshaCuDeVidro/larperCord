//! Configurações → Acessibilidade → Texto em voz alta: as opções do Discord (permitir o
//! /tts e quando ler as mensagens que vêm com TTS), ler também as nossas, e a voz, a
//! velocidade e o volume do motor do sistema (platform/fala.zig).
const std = @import("std");
const builtin = @import("builtin");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const icons = @import("icons.zig");
const i18n = @import("i18n.zig");
const dropdown = @import("dropdown.zig");
const fala = @import("../platform/fala.zig");

const dd_key: usize = 0x7a1a_5100;
const box_id: usize = 0x7a1a_5200;

/// A cópia do que o motor tem (as vozes), refeita a cada quadro da página aberta.
var inf: fala.Info = .{};

pub fn section(p: anytype) void {
    const ctx = p.ctx;
    const s = &ctx.st.settings;
    p.heading(i18n.tr("Texto em voz alta", "Text-to-speech"));
    p.toggle(i18n.tr("Permitir o /tts e a leitura", "Allow /tts and playback"), i18n.tr("Como no Discord: \"/tts texto\" na caixa manda a mensagem para ser lida em voz alta, e as que chegam assim são lidas pela voz do sistema. \"Ler em voz alta\" no menu da mensagem lê qualquer uma.", "Like Discord: \"/tts text\" in the box sends the message to be read aloud, and the ones that arrive that way are read in the system voice. \"Read Aloud\" in a message's menu reads any message."), &s.tts);
    if (!s.tts) return;
    p.line(.bold, 12, ctx.col(.muted), i18n.tr("LER AS MENSAGENS COM TTS", "READ TTS MESSAGES"), 22);
    p.segmented(&.{ i18n.tr("Nunca", "Never"), i18n.tr("No canal aberto", "Current channel"), i18n.tr("Em todos os canais", "All channels") }, &s.tts_receive);
    p.toggle(i18n.tr("Ler as minhas também", "Read my own messages"), i18n.tr("As que você manda com /tts também são lidas aqui. Ensurdecido, nada é lido.", "The ones you send with /tts are read here too. While deafened, nothing is read."), &s.tts_own);

    fala.procurar();
    fala.info(&inf);
    var nb: [300]u8 = undefined;
    switch (inf.estado) {
        .parado, .procurando => p.note(i18n.tr("Procurando a voz do sistema…", "Looking for the system voice…")),
        .sem_motor => p.note(if (builtin.os.tag == .windows)
            i18n.tr("O Windows não tem a voz do SAPI neste computador.", "Windows has no SAPI voice on this computer.")
        else
            i18n.tr("Nenhum motor de voz: instale o espeak-ng (Arch: espeak-ng · Debian e Ubuntu: espeak-ng · Fedora: espeak-ng) ou o speech-dispatcher.", "No speech engine: install espeak-ng (Arch: espeak-ng · Debian and Ubuntu: espeak-ng · Fedora: espeak-ng) or speech-dispatcher.")),
        .pronto => p.note(switch (inf.motor) {
            .espeak => i18n.fmt(&nb, "Voz do espeak-ng ({d} vozes), pela saída de áudio do app.", "espeak-ng voice ({d} voices), through the app's audio output.", .{inf.n_vozes}),
            .speechd => i18n.tr("Voz do speech-dispatcher, pela saída dele.", "speech-dispatcher voice, through its own output."),
            .sapi => i18n.fmt(&nb, "Voz do Windows (SAPI, {d} vozes), pela saída padrão do Windows.", "Windows voice (SAPI, {d} voices), through Windows' default output.", .{inf.n_vozes}),
            .nenhum => "",
        }),
    }
    if (inf.estado != .pronto) return;
    if (inf.n_vozes > 0) voicePicker(p, s);
    var rate: f32 = @floatFromInt(s.tts_rate);
    p.slider(i18n.tr("Velocidade", "Speed"), &rate, 0, 100, "{d:.0}", 1);
    s.tts_rate = @intFromFloat(@round(std.math.clamp(rate, 0, 100)));
    var vol: f32 = @floatFromInt(s.tts_volume);
    p.slider(i18n.tr("Volume da voz", "Voice volume"), &vol, 0, 100, "{d:.0}%", 1);
    s.tts_volume = @intFromFloat(@round(std.math.clamp(vol, 0, 100)));
    if (p.buttonSoft(i18n.tr("Ouvir um exemplo", "Play a sample"))) {
        const code: []const u8 = i18n.current();
        const lang = code[0 .. std.mem.indexOfAny(u8, code, "-_") orelse code.len];
        fala.falar(i18n.tr("Assim fica a voz das mensagens lidas em voz alta.", "This is how messages read aloud will sound."), fala.Voz.init(s.tts_voice.slice(), lang, s.tts_rate, s.tts_volume));
    }
}

fn voicePicker(p: anytype, s: anytype) void {
    const ctx = p.ctx;
    p.line(.bold, 12, ctx.col(.muted), i18n.tr("VOZ", "VOICE"), 22);
    const cur = s.tts_voice.slice();
    const box: d.Rect = .{ .x = p.x, .y = p.y, .w = @min(p.w, 440), .h = 40 };
    const open = dropdown.isOpen(dd_key);
    const hb = d.hit(ctx, box_id, box);
    qa.mark(box, "tts-voice", .{});
    d.rect(p.dl, box, ctx.col(.rail).mix(ctx.col(.elevated), if (hb.hovered) 0.4 else 0.2), ctx.th.radius);
    d.border(p.dl, box, if (open) ctx.col(.accent) else if (hb.hovered) ctx.col(.accent).alpha(0.6) else ctx.col(.border), ctx.th.radius, 1);
    const shown = if (cur.len > 0) cur else i18n.tr("Automática (idioma da interface)", "Automatic (interface language)");
    _ = d.textClipped(p.dl, p.font(.medium), 15, box.x + 12, d.centerY(box, 15), ctx.col(.text), shown, box.w - 48);
    icons.chevron(p.dl, box.right() - 18, box.y + box.h / 2, ctx.col(.muted).u(), if (open) 1 else 0);
    if (hb.clicked) dropdown.toggle(dd_key);
    p.y += box.h + 12;
    const rows = inf.n_vozes + 1;
    var sel: usize = 0;
    for (0..inf.n_vozes) |k| {
        if (std.mem.eql(u8, inf.nome(k), cur)) sel = k + 1;
    }
    if (dropdown.beginAt(ctx, dd_key, box, box.w, @as(f32, @floatFromInt(rows)) * 30, @as(f32, @floatFromInt(sel)) * 30)) |dd_c| {
        var dd = dd_c;
        defer dd.end();
        for (0..rows) |i| {
            const row = dd.row(30, i == sel);
            qa.mark(row.rect, "tts-voice:{d}", .{i});
            const name = if (i == 0) i18n.tr("Automática (idioma da interface)", "Automatic (interface language)") else inf.nome(i - 1);
            const lang = if (i == 0) "" else inf.lang(i - 1);
            const lw = d.width(ctx.mono.get(.regular), 12, lang);
            _ = d.textClipped(dd.dl, p.font(.medium), 14, row.rect.x + 10, d.centerY(row.rect, 14), ctx.col(.text), name, row.rect.w - lw - 30);
            if (lang.len > 0) d.text(dd.dl, ctx.mono.get(.regular), 12, row.rect.right() - 10 - lw, d.centerY(row.rect, 12), ctx.col(.faint), lang);
            if (row.hit.clicked) {
                s.tts_voice.set(if (i == 0) "" else inf.nome(i - 1));
                dropdown.close();
            }
        }
    }
}
