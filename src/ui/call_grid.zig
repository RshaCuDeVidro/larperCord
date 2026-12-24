//! A tela da call (#19, o "voice menu" do helpik1). Numa call de servidor, a área da
//! conversa vira uma grade com um quadro por pessoa: a foto e o apelido do servidor
//! no meio, sobre o fundo do tema com um toque da cor da foto, o anel verde de quem
//! fala, o microfone e o fone desligados, a atividade embaixo do nome e o selo AO
//! VIVO de quem transmite. O tema escolhe o estilo dos quadros (`call-style`), o
//! quanto da foto entra no fundo (`call-tint`) e o formato das fotos (`avatar`), no
//! componente `messages`. Clicar num quadro abre o menu da pessoa (volume, silenciar
//! para mim); com o mouse no seu, aparece o nível do seu microfone. Sozinho na call,
//! o quadro encolhe e embaixo vem o convite. O cabeçalho mostra a call e o botão de
//! voltar para a conversa (Esc também volta), e os botões da faixa de voz, numa barra
//! com o tempo da call, ficam no lugar da caixa de mensagem. Numa call de DM ou grupo,
//! a mesma grade fica numa faixa em cima da conversa. Nos temas de terminal, uma
//! lista em texto. Quem liga a câmera aparece em vídeo no quadro dele (clicar põe em
//! foco, com tela cheia), e quem está AO VIVO ganha o "Assistir transmissão": a
//! transmissão toma o lugar da grade (ui/video_chamada.zig). Fora o vídeo, nada aqui
//! anima sozinho: a tela muda quando alguém fala, entra ou sai, como a lista de canais.
const std = @import("std");
const c = @import("c");
const kdl = @import("../theme/kdl.zig");
const d = @import("draw.zig");
const w = @import("widgets.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const icons = @import("icons.zig");
const devices = @import("device_menu.zig");
const channels = @import("comp_channels.zig");
const forum = @import("forum.zig");
const invites = @import("invites.zig");
const mascote = @import("mascote.zig");
const voice_timer = @import("voice_timer.zig");
const tempo_fala = @import("tempo_fala.zig");
const theme_mod = @import("../theme/theme.zig");
const voz = @import("../core/voz.zig");
const vt = @import("../core/voice_timer.zig");
const movimento = @import("movimento.zig");
const voz_audio = @import("../net/voz_audio.zig");
const types = @import("../core/types.zig");
const palco = @import("../core/palco.zig");
const palco_ui = @import("palco.zig");
const sons_ui = @import("sons_discord.zig");
const efeitos_ui = @import("efeitos_voz.zig");
const status_ui = @import("status_voz.zig");
const video_chamada = @import("video_chamada.zig");
const camera_ui = @import("camera_ui.zig");
const tela_ui = @import("tela_ui.zig");
const ChannelState = @import("../core/store.zig").ChannelState;
const Id = types.Id;

/// A call de servidor aberta no lugar da conversa (null = a conversa de sempre).
pub fn guildCall(ctx: *const d.Ctx) ?*ChannelState {
    if (!ctx.st.call_view or ctx.st.friends) return null;
    const cs = ctx.store.channel(ctx.st.voice orelse return null) orelse return null;
    // Outro servidor na tela (por qualquer caminho): a conversa dele, não a call.
    return if (cs.info.guild != 0 and cs.info.guild == ctx.st.guild) cs else null;
}

/// Os botões no estilo texto ([mic] [fone]…): o da caixa de mensagem do tema
/// (composer variant=prompt), guardado a cada quadro, vale também para a faixa da DM.
pub var text_buttons = false;

/// O tamanho em que as fotos dos quadros são pedidas, o mesmo para qualquer quadro: o
/// quadro muda de tamanho (gente entrando, a janela) sem pedir e decodificar a foto de
/// novo, e a cor dela é achada pela mesma chave.
const photo_px: f32 = 128;

/// A call da DM ou do grupo `ch_id`, com a gente nela: a faixa em cima da conversa.
pub fn dmCall(ctx: *const d.Ctx, ch_id: Id) ?*ChannelState {
    if (ctx.st.voice != ch_id) return null;
    const cs = ctx.store.channel(ch_id) orelse return null;
    return if (cs.info.guild == 0) cs else null;
}

// --- A grade -------------------------------------------------------------------------

const layout = @import("call_layout.zig").layout;

const tile_min: f32 = 176;
/// Na janela flutuante, quadros menores: duas colunas cabem na largura dela.
const tile_min_pip: f32 = 120;
const tile_max: f32 = 560;
const tile_gap: f32 = 10;
const pad: f32 = 16;
/// Sozinho na call: um quadro menor, e embaixo a linha do convite.
const tile_alone_max: f32 = 380;
const alone_row_h: f32 = 64;

/// Como o tema pinta os quadros, das propriedades do componente `messages`:
/// `call-style` (um estilo nomeado: fundo, borda, sombra, brilho…), `call-tint`
/// (quanto da cor da foto entra no fundo, de 0 a 1) e `avatar` (o formato da foto;
/// `none` vira círculo, porque aqui a foto é a pessoa).
const Look = struct {
    style: ?theme_mod.Style = null,
    tint: f32 = 0.22,
    shape: w.Shape = .circle,
};

fn lookOf(ctx: *const d.Ctx, n: *const kdl.Node) Look {
    return .{
        .style = ctx.th.style(n.str("call-style")),
        .tint = std.math.clamp(d.pnum(n, "call-tint", 0.22), 0, 1),
        .shape = w.shapeOf(d.pstr(n, "avatar", "circle")),
    };
}

/// O texto do tema sobre o fundo do quadro; se ele some ali (uma foto escura num
/// tema claro, ou o contrário), branco ou quase preto, o que se ler melhor.
fn inkOn(ctx: *const d.Ctx, fill: d.Rgba) d.Rgba {
    const opaque_fill: d.Rgba = .{ .r = fill.r, .g = fill.g, .b = fill.b, .a = 1 };
    const t = ctx.col(.text);
    if (t.contrast(opaque_fill) >= 4) return t;
    const dark = d.Rgba.hex(0x101014);
    return if (d.Rgba.white.contrast(opaque_fill) >= dark.contrast(opaque_fill)) d.Rgba.white else dark;
}

/// O anel de quem fala em volta da foto, no formato dela.
/// O anel de quem fala, crescendo com a voz (`pulse`, ui/movimento.zig).
fn ring(dl: *c.ImDrawList, shape: w.Shape, cx: f32, cy: f32, av: f32, col: d.Rgba, pulse: f32) void {
    if (shape == .circle) return movimento.speakingRing(dl, cx, cy, av / 2 + 4, 3, col, pulse);
    const half = av / 2 + 4 + pulse * 2;
    if (pulse > 0.02) {
        const h2 = half + 4 + pulse * 2;
        d.border(dl, .{ .x = cx - h2, .y = cy - h2, .w = h2 * 2, .h = h2 * 2 }, col.alpha(0.35 * pulse), w.shapeRadius(shape, av) + 8, 3);
    }
    d.border(dl, .{ .x = cx - half, .y = cy - half, .w = half * 2, .h = half * 2 }, col, w.shapeRadius(shape, av) + 4, 3 + pulse);
}

/// O microfone ou o fone com o risco de desligado.
fn offIcon(dl: *c.ImDrawList, mic: bool, cx: f32, cy: f32, col: d.Rgba) void {
    if (mic) icons.mic(dl, cx, cy, col.u()) else icons.headset(dl, cx, cy, col.u());
    d.line(dl, cx - 8, cy - 8, cx + 8, cy + 8, col, 1.8);
}

fn openMenu(ctx: *d.Ctx, uid: Id) void {
    ctx.popup(.{ .menu = .{ .kind = .user, .id = uid, .x = ctx.mouse.x, .y = ctx.mouse.y } });
}

/// O quadro de uma pessoa.
fn tile(ctx: *d.Ctx, dl: *c.ImDrawList, look: Look, guild: Id, uid: Id, r: d.Rect, idx: usize) void {
    const u = ctx.store.user(uid);
    const speaking = ctx.store.isSpeaking(uid, ctx.now_ms);
    const vf = ctx.store.voiceFlags(uid);
    const mine = uid == ctx.store.me;
    const radius = if (look.style) |st| st.radius else @max(ctx.th.radius + 2, 8);
    const av = std.math.clamp(@min(r.h * 0.42, r.w * 0.34), 28, 120);
    const scale = ctx.io.*.DisplayFramebufferScale.x;
    // A câmera ligada: o vídeo no lugar da foto (ui/video_chamada.zig).
    const cam = video_chamada.cameraDe(ctx, uid);
    var ub: [192]u8 = undefined;
    const url = w.avatarUrl(ctx, &ub, guild, uid);
    // O fundo é o do tema (o estilo `call-style` ou o `elevated`), com um toque da
    // cor da foto (quando ela já carregou) ou, sem foto, da do cargo.
    const photo: ?d.Rgba = if (url.len == 0) null else if (ctx.images.tint(url, photo_px * scale, photo_px * scale)) |t| d.Rgba.hex(t) else null;
    const tint = photo orelse ctx.th.role(if (u) |x| x.role else 0);
    const base = if (look.style) |st| st.bg orelse ctx.col(.surface) else ctx.col(.elevated);
    const fill = base.mix(tint, look.tint);
    if (cam) {
        video_chamada.camera(ctx, dl, uid, r, radius);
    } else if (look.style) |st| {
        d.drawStyle(ctx, dl, st, r, 8900 + idx);
        d.rect(dl, r, tint.alpha(look.tint), radius);
    } else {
        d.rect(dl, r, fill, radius);
        d.border(dl, r, ctx.col(.border).alpha(0.6), radius, 1);
    }
    // Transmitindo sem a gente assistir: a miniatura no fundo, como no Discord; o nome vai
    // numa pílula, como com a câmera.
    const previa = !cam and vf.self_stream and video_chamada.previaQuadro(ctx, dl, uid, r, radius);
    const sobre_imagem = cam or previa;
    const ink = if (sobre_imagem) d.Rgba.white else inkOn(ctx, fill);
    if (qa.compiled and mine) qa_tile = .{ .set = true, .fill = fill, .base = base, .tint = look.tint };
    // O "Assistir transmissão" antes do clique do quadro, para ganhar dele.
    const assistir = if (vf.self_stream) video_chamada.botaoQuadro(ctx, uid, r, idx, sobre_imagem) else null;
    const hb = d.hit(ctx, 8900 + idx, r);
    if (hb.hovered) d.rect(dl, r, ink.alpha(0.06), radius);
    qa.mark(r, "grid-tile:{d}", .{uid});
    // Com a câmera, o clique põe o vídeo em foco; o botão direito abre o menu.
    if (cam) {
        if (hb.clicked) video_chamada.focar(uid);
        if (hb.right) openMenu(ctx, uid);
        d.tip(ctx, r, i18n.tr("Clique para pôr em foco", "Click to focus"), hb.hovered);
    } else if (hb.clicked or hb.right) openMenu(ctx, uid);

    const cx = r.x + r.w / 2;
    const cy = r.y + r.h * 0.42;
    if (speaking) {
        d.border(dl, r.inset(1, 1), ctx.col(.online), radius, 3);
        if (!sobre_imagem) ring(dl, look.shape, cx, cy, av, ctx.col(.online), movimento.speakingPulse(ctx, uid, 66));
        qa.mark(r, "grid-speaking:{d}", .{uid});
    }
    const name = ctx.store.nameIn(guild, uid) orelse "?";
    if (sobre_imagem) {
        // Com a câmera (ou a miniatura): o nome numa pílula embaixo, por cima da imagem.
        video_chamada.nome(ctx, dl, r, name);
        w.markName(.{ .x = r.x + 8, .y = r.bottom() - 30, .w = r.w - 16, .h = 22 }, "tile", uid, name);
    } else tileNome(ctx, dl, u, guild, uid, r, cx, cy, av, ink, mine, look, name, assistir == null);
    tileCantos(ctx, dl, uid, vf, r, assistir);
    if (mine) meter(ctx, dl, r, ink, hb.hovered);
    // As reações com emoji que a pessoa mandou na call sobem em cima do quadro.
    efeitos_ui.sobreQuadro(ctx, dl, uid, r);
}

/// A foto, o nome e, embaixo, a atividade, centrados (no seu quadro, acima do medidor).
/// `atividade`: sem o botão de assistir no lugar dela.
fn tileNome(ctx: *d.Ctx, dl: *c.ImDrawList, u: anytype, guild: Id, uid: Id, r: d.Rect, cx: f32, cy: f32, av: f32, ink: d.Rgba, mine: bool, look: Look, name: []const u8, atividade: bool) void {
    w.avatarAt(ctx, dl, guild, cx, cy, av, uid, look.shape, null, 1, .{ .animate = false, .request = photo_px });
    const fs = std.math.clamp(r.h * 0.13, 13, 18);
    const nf = ctx.ui.get(.semibold);
    const room = r.w - 24;
    const nw = @min(d.width(nf, fs, name), room);
    const ny = cy + av / 2 + @max(6, r.h * 0.05);
    _ = d.textClipped(dl, nf, fs, cx - nw / 2, ny, ink.alpha(0.95), name, room);
    w.markName(.{ .x = cx - nw / 2, .y = ny, .w = nw, .h = fs + 4 }, "tile", uid, name);
    if (atividade) if (u) |x| if (x.activity) |act| if (act.len > 0) {
        const afs = fs - 2.5;
        const ay = ny + fs + 4;
        if (ay + afs + (if (mine) @as(f32, 14) else 4) <= r.bottom()) {
            const af = ctx.ui.get(.regular);
            const aw = @min(d.width(af, afs, act), room);
            _ = d.textClipped(dl, af, afs, cx - aw / 2, ay, ink.alpha(0.7), act, room);
            qa.mark(.{ .x = cx - aw / 2, .y = ay, .w = aw, .h = afs + 4 }, "grid-activity:{d}", .{uid});
        }
    };
}

/// Os cantos do quadro: microfone e fone desligados, o selo AO VIVO e o botão de assistir.
fn tileCantos(ctx: *d.Ctx, dl: *c.ImDrawList, uid: Id, vf: @import("../core/event.zig").VoiceFlags, r: d.Rect, assistir: ?video_chamada.Botao) void {
    // Microfone e fone desligados, no canto de cima (longe do nome e da atividade;
    // vermelho: foi o servidor), numa pílula com o fundo do tema.
    const mic_off = vf.self_mute or vf.serverMuted();
    const deaf = vf.deafened();
    if (mic_off or deaf) {
        const iw: f32 = (if (deaf) @as(f32, 22) else 0) + (if (mic_off) @as(f32, 22) else 0);
        const pr: d.Rect = .{ .x = r.right() - 10 - iw - 8, .y = r.y + 10, .w = iw + 8, .h = 26 };
        d.rect(dl, pr, ctx.col(.bg).alpha(0.72), 13);
        const icon = ctx.col(.text).alpha(0.85);
        var x = pr.right() - 4;
        const my = pr.y + pr.h / 2;
        if (deaf) {
            x -= 11;
            offIcon(dl, false, x, my, if (vf.deaf) ctx.col(.danger) else icon);
            qa.mark(.{ .x = x - 10, .y = pr.y, .w = 20, .h = pr.h }, "grid-deaf:{d}", .{uid});
            x -= 11;
        }
        if (mic_off) {
            x -= 11;
            offIcon(dl, true, x, my, if (vf.serverMuted()) ctx.col(.danger) else icon);
            qa.mark(.{ .x = x - 10, .y = pr.y, .w = 20, .h = pr.h }, "grid-muted:{d}", .{uid});
        }
    }

    // Transmitindo: o selo e, se dá para assistir (ou já assistindo), o botão embaixo.
    if (vf.self_stream) {
        const lt = i18n.tr("AO VIVO", "LIVE");
        const lf = ctx.ui.get(.bold);
        const lr: d.Rect = .{ .x = r.x + 10, .y = r.y + 10, .w = d.width(lf, 11, lt) + 12, .h = 20 };
        d.rect(dl, lr, ctx.col(.danger), 5);
        d.text(dl, lf, 11, lr.x + 6, d.centerY(lr, 11), d.Rgba.white, lt);
        qa.mark(lr, "grid-live:{d}", .{uid});
    }
    if (assistir) |b| video_chamada.desenhaBotao(ctx, dl, b);
}

/// O fundo do seu quadro no último quadro desenhado (o QA confere que é o do tema).
pub var qa_tile: struct { set: bool = false, fill: d.Rgba = d.Rgba.black, base: d.Rgba = d.Rgba.black, tint: f32 = 0 } = .{};

/// O nível do seu microfone na call, com a marca do limiar da detecção de voz (no
/// aperte para falar, só o nível): dá para ver se o microfone pega e se a
/// sensibilidade está boa sem abrir as Configurações. Só aparece com o mouse no seu
/// quadro, e só então pede quadros (30 por segundo, com a janela em foco): parada, a
/// tela da call não gasta nada com ele.
fn meter(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, ink: d.Rgba, hovered: bool) void {
    const tr: d.Rect = .{ .x = r.x + 16, .y = r.bottom() - 11, .w = r.w - 32, .h = 5 };
    const s = &ctx.st.settings;
    // (Sem um `hit` próprio: por cima do quadro ele tiraria o mouse dele.)
    const on_bar = hovered and ctx.hovering(.{ .x = tr.x, .y = tr.y - 8, .w = tr.w, .h = tr.h + 16 });
    // (A dica é chamada em todo quadro: ela mesma desenha o sumiço.)
    d.tip(ctx, tr, if (s.voice_ptt)
        i18n.tr("Seu microfone (aperte para falar). Ajuste em Configurações → Voz.", "Your mic (push to talk). Adjust it in Settings → Voice.")
    else
        i18n.tr("Seu microfone: a barra é o nível, a marca é o limiar da detecção de voz. Ajuste em Configurações → Voz.", "Your mic: the bar is the level, the mark is the voice detection threshold. Adjust it in Settings → Voice."), on_bar);
    if (!hovered or tr.w < 40) return;
    const sh = &voz_audio.sh;
    d.rect(dl, tr, ink.alpha(0.18), tr.h / 2);
    const level = if (ctx.st.muted or ctx.st.deafened) 0 else voz.dbToPos(sh.call_level_db.load(.monotonic));
    const th = voz.dbToPos(if (s.voice_auto) sh.call_threshold_db.load(.monotonic) else voz.sensToDb(s.voice_sens));
    if (level > 0) {
        if (s.voice_ptt) {
            d.rect(dl, .{ .x = tr.x, .y = tr.y, .w = tr.w * level, .h = tr.h }, ctx.col(.online), tr.h / 2);
        } else {
            // Abaixo do limiar, apagado (não abre o microfone); acima, verde.
            d.rect(dl, .{ .x = tr.x, .y = tr.y, .w = tr.w * @min(level, th), .h = tr.h }, ink.alpha(0.45), tr.h / 2);
            if (level > th) d.rect(dl, .{ .x = tr.x + tr.w * th, .y = tr.y, .w = tr.w * (level - th), .h = tr.h }, ctx.col(.online), tr.h / 2);
        }
    }
    if (!s.voice_ptt) {
        const mx = @round(tr.x + tr.w * th);
        d.line(dl, mx, tr.y - 4, mx, tr.bottom() + 4, ink.alpha(0.9), 2);
    }
    qa.mark(tr, "grid-meter", .{});
    if (ctx.st.window_focused) anim.at(ctx.now_ms + 33);
}

/// Sozinho na call de um servidor: o mascote cochilando, "Só você por aqui" e, se dá
/// para convidar neste servidor, o botão que abre o convite (o mesmo do menu do
/// servidor: o link só é pedido ao clicar).
fn aloneRow(ctx: *d.Ctx, dl: *c.ImDrawList, cs: *ChannelState, cx: f32, y: f32) void {
    const f = ctx.ui.get(.regular);
    const fs: f32 = 14;
    const t = i18n.tr("Só você por aqui", "Just you here");
    const ch: ?Id = if (invites.canInvite(ctx, &cs.info)) cs.info.id else invites.channelFor(ctx, cs.info.guild);
    const bl = i18n.tr("Convidar pessoas", "Invite people");
    const bw = if (ch != null) d.width(ctx.ui.get(.semibold), 13.5, bl) + 28 else 0;
    const mw: f32 = 58;
    const tw = d.width(f, fs, t);
    const row: d.Rect = .{ .x = cx, .y = y, .w = 0, .h = alone_row_h };
    var x = cx - (mw + 10 + tw + (if (ch != null) 18 + bw else 0)) / 2;
    mascote.inApp(ctx, dl, x + mw / 2, y + alone_row_h / 2, mw, .sleep, .call, 8);
    x += mw + 10;
    d.text(dl, f, fs, x, d.centerY(row, fs), ctx.col(.muted), t);
    qa.mark(.{ .x = x, .y = y, .w = tw, .h = alone_row_h }, "grid-alone", .{});
    x += tw + 18;
    if (ch) |id| {
        const br: d.Rect = .{ .x = x, .y = y + (alone_row_h - 34) / 2, .w = bw, .h = 34 };
        qa.mark(br, "grid-invite", .{});
        if (forum.primary(ctx, dl, ctx.ui, 8970, br, bl, true)) invites.openCreate(ctx, id);
    }
}

/// A linha de uma pessoa na versão em texto.
fn line(ctx: *d.Ctx, dl: *c.ImDrawList, font: *c.ImFont, fs: f32, guild: Id, uid: Id, r: d.Rect, idx: usize) void {
    const u = ctx.store.user(uid);
    const speaking = ctx.store.isSpeaking(uid, ctx.now_ms);
    const vf = ctx.store.voiceFlags(uid);
    const name = ctx.store.nameIn(guild, uid) orelse "?";
    const act = if (u) |x| x.activity orelse "" else "";
    var buf: [256]u8 = undefined;
    const t = std.fmt.bufPrint(&buf, "{s} {s}{s}{s}{s}{s}", .{
        if (speaking) "◉" else "○",
        name,
        channels.voiceFlagsTty(vf),
        if (act.len > 0) "  · " else "",
        act,
        if (vf.self_stream) i18n.tr("  [AO VIVO]", "  [LIVE]") else if (video_chamada.cameraDe(ctx, uid)) i18n.tr("  [câmera]", "  [camera]") else "",
    }) catch name;
    const hb = d.hit(ctx, 8900 + idx, r);
    if (hb.hovered) d.rect(dl, r, ctx.col(.hover), 0);
    if (hb.clicked or hb.right) openMenu(ctx, uid);
    _ = d.textClipped(dl, font, fs, r.x + 4, d.centerY(r, fs), if (speaking) ctx.col(.online) else ctx.col(.text), t, r.w - 8);
    qa.mark(r, "grid-tile:{d}", .{uid});
    w.markName(r, "tile", uid, name);
    if (speaking) qa.mark(r, "grid-speaking:{d}", .{uid});
    if (vf.self_mute or vf.serverMuted()) qa.mark(r, "grid-muted:{d}", .{uid});
    if (vf.deafened()) qa.mark(r, "grid-deaf:{d}", .{uid});
    if (act.len > 0) qa.mark(r, "grid-activity:{d}", .{uid});
    if (vf.self_stream) qa.mark(r, "grid-live:{d}", .{uid});
}

/// Quem está na call, em quadros ou (nos temas de terminal) em linhas, numa região
/// que rola quando não cabe.
fn people(ctx: *d.Ctx, n: *const kdl.Node, r: d.Rect, cs: *ChannelState, tty: bool, region: [*:0]const u8) void {
    // Num palco: quem fala em cima, a plateia embaixo.
    if (cs.info.stage and cs.voice_members.items.len > 0) return peoplePalco(ctx, n, r, cs, tty, region);
    // A transmissão que estamos vendo, ou uma câmera em foco, no lugar da grade (não na
    // janela flutuante: lá a grade continua).
    if (!ctx.pip) {
        if (tela_ui.telaNossa(ctx, ctx.dl, r)) return;
        if (video_chamada.telaTransmissao(ctx, ctx.dl, r)) return;
        if (!tty and video_chamada.emFoco(ctx, ctx.dl, r)) return;
    }
    const list = cs.voice_members.items;
    const guild = cs.info.guild;
    const dl = d.beginRegion(ctx, region, r, 0);
    const top = c.ImGui_GetCursorScreenPos().y;
    if (list.len == 0) {
        const t = i18n.tr("Conectando à call…", "Connecting to the call…");
        const f = ctx.ui.get(.regular);
        d.text(dl, f, 14, r.x + (r.w - d.width(f, 14, t)) / 2, top + r.h / 2 - 8, ctx.col(.muted), t);
        return d.endRegion(ctx, top + r.h, r.x);
    }
    if (tty) {
        const fam = ctx.familyFor(n);
        const fs = ctx.th.font_size;
        var y = top + 8;
        for (list, 0..) |uid, i| {
            line(ctx, dl, fam.get(.regular), fs, guild, uid, .{ .x = r.x + 8, .y = y, .w = r.w - 16, .h = fs + 8 }, i);
            y += fs + 10;
        }
        if (alone(ctx, cs)) {
            y += 4;
            aloneLine(ctx, dl, fam, fs, cs, r.x + 8, y, fs + 8);
            y += fs + 10;
        }
        return d.endRegion(ctx, y + 8, r.x);
    }
    const look = lookOf(ctx, n);
    const by_self = alone(ctx, cs);
    const row_h: f32 = if (by_self) alone_row_h + 12 else 0;
    const g = layout(list.len, r.w - pad * 2, r.h - pad * 2 - row_h, tile_gap, if (ctx.pip) tile_min_pip else tile_min, if (by_self) tile_alone_max else tile_max);
    // Área estreita demais para um quadro (a janela sendo arrastada bem pequena).
    if (g.cols == 0 or g.rows == 0) return d.endRegion(ctx, top + r.h, r.x);
    const rows_f: f32 = @floatFromInt(g.rows);
    const block_h = rows_f * g.tile_h + (rows_f - 1) * tile_gap + row_h;
    const y0 = top + @max(pad, (r.h - block_h) / 2);
    for (list, 0..) |uid, i| {
        const row = i / g.cols;
        const col = i % g.cols;
        // A última linha, se incompleta, fica centrada.
        const in_row: f32 = @floatFromInt(if (row == g.rows - 1) list.len - row * g.cols else g.cols);
        const row_w = in_row * g.tile_w + (in_row - 1) * tile_gap;
        const x = r.x + (r.w - row_w) / 2 + @as(f32, @floatFromInt(col)) * (g.tile_w + tile_gap);
        const y = y0 + @as(f32, @floatFromInt(row)) * (g.tile_h + tile_gap);
        tile(ctx, dl, look, guild, uid, .{ .x = @round(x), .y = @round(y), .w = @round(g.tile_w), .h = @round(g.tile_h) }, i);
    }
    if (by_self) aloneRow(ctx, dl, cs, r.x + r.w / 2, @round(y0 + g.tile_h + 12));
    d.endRegion(ctx, y0 + block_h + pad, r.x);
}

/// O título de uma seção do palco ("FALANDO — 3"). Devolve a altura.
fn secao(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, pt: []const u8, en: []const u8, count: usize) f32 {
    var ub: [64]u8 = undefined;
    var tb: [96]u8 = undefined;
    const t = std.fmt.bufPrint(&tb, "{s} — {d}", .{ d.upper(&ub, i18n.tr(pt, en)), count }) catch "";
    d.text(dl, ctx.ui.get(.bold), 12, x, y, ctx.col(.muted), t);
    return 26;
}

/// A tela do palco: "Falando" em quadros, como uma call, e a "Plateia" embaixo, em fotos
/// menores com o nome, a mão levantada e quem foi convidado. Clicar em alguém abre o menu
/// dele (onde o moderador convida para falar ou manda para a plateia).
fn peoplePalco(ctx: *d.Ctx, n: *const kdl.Node, r: d.Rect, cs: *ChannelState, tty: bool, region: [*:0]const u8) void {
    var falam_buf: [64]Id = undefined;
    var ouvem_buf: [256]Id = undefined;
    var nf: usize = 0;
    var no: usize = 0;
    for (cs.voice_members.items) |uid| {
        if (palco.fala(ctx.store.voiceFlags(uid))) {
            if (nf < falam_buf.len) {
                falam_buf[nf] = uid;
                nf += 1;
            }
        } else if (no < ouvem_buf.len) {
            ouvem_buf[no] = uid;
            no += 1;
        }
    }
    const falam = falam_buf[0..nf];
    const ouvem = ouvem_buf[0..no];
    const guild = cs.info.guild;
    const dl = d.beginRegion(ctx, region, r, 0);
    const top = c.ImGui_GetCursorScreenPos().y;
    var y = top + 12;
    qa.mark(r, "stage-view", .{});
    if (tty) {
        const fam = ctx.familyFor(n);
        const fs = ctx.th.font_size;
        y += secao(ctx, dl, r.x + 12, y, "Falando", "Speakers", falam.len);
        for (falam, 0..) |uid, i| {
            line(ctx, dl, fam.get(.regular), fs, guild, uid, .{ .x = r.x + 8, .y = y, .w = r.w - 16, .h = fs + 8 }, i);
            y += fs + 10;
        }
        y += 8;
        y += secao(ctx, dl, r.x + 12, y, "Plateia", "Audience", ouvem.len);
        for (ouvem, 0..) |uid, i| {
            const lr: d.Rect = .{ .x = r.x + 8, .y = y, .w = r.w - 16, .h = fs + 8 };
            line(ctx, dl, fam.get(.regular), fs, guild, uid, lr, falam.len + i);
            const vf = ctx.store.voiceFlags(uid);
            if (vf.hand) {
                const tag = if (vf.suppress) i18n.tr("[mão levantada]", "[hand raised]") else i18n.tr("[convidado]", "[invited]");
                const tw = d.width(fam.get(.bold), fs - 1, tag);
                d.text(dl, fam.get(.bold), fs - 1, lr.right() - tw - 4, d.centerY(lr, fs - 1), ctx.col(.accent), tag);
                qa.mark(lr, "stage-hand:{d}", .{uid});
            }
            y += fs + 10;
        }
        return d.endRegion(ctx, y + 8, r.x);
    }
    y += secao(ctx, dl, r.x + pad, y, "Falando", "Speakers", falam.len);
    const look = lookOf(ctx, n);
    if (falam.len == 0) {
        const t = i18n.tr("Ninguém falando ainda", "Nobody is speaking yet");
        const f = ctx.ui.get(.regular);
        d.text(dl, f, 14, r.x + pad, y + 8, ctx.col(.faint), t);
        y += 48;
    } else {
        const room = (r.h - 80) * (if (ouvem.len > 0) @as(f32, 0.58) else 1);
        const g = layout(falam.len, r.w - pad * 2, @max(room, 140), tile_gap, if (ctx.pip) tile_min_pip else tile_min * 0.85, tile_max);
        if (g.cols > 0 and g.rows > 0) {
            for (falam, 0..) |uid, i| {
                const row = i / g.cols;
                const col = i % g.cols;
                const in_row: f32 = @floatFromInt(if (row == g.rows - 1) falam.len - row * g.cols else g.cols);
                const row_w = in_row * g.tile_w + (in_row - 1) * tile_gap;
                const x = r.x + (r.w - row_w) / 2 + @as(f32, @floatFromInt(col)) * (g.tile_w + tile_gap);
                const ty = y + @as(f32, @floatFromInt(row)) * (g.tile_h + tile_gap);
                tile(ctx, dl, look, guild, uid, .{ .x = @round(x), .y = @round(ty), .w = @round(g.tile_w), .h = @round(g.tile_h) }, i);
            }
            const rows_f: f32 = @floatFromInt(g.rows);
            y += rows_f * g.tile_h + (rows_f - 1) * tile_gap + 16;
        }
    }
    y += secao(ctx, dl, r.x + pad, y, "Plateia", "Audience", ouvem.len);
    const cell_w: f32 = 92;
    const cell_h: f32 = 96;
    const cols: usize = @max(@as(usize, @intFromFloat(@max((r.w - pad * 2) / cell_w, 1))), 1);
    for (ouvem, 0..) |uid, i| {
        const col = i % cols;
        const row = i / cols;
        const cr: d.Rect = .{ .x = r.x + pad + @as(f32, @floatFromInt(col)) * cell_w, .y = y + @as(f32, @floatFromInt(row)) * cell_h, .w = cell_w - 6, .h = cell_h - 6 };
        const hb = d.hit(ctx, id_plateia + i, cr);
        qa.mark(cr, "stage-audience:{d}", .{uid});
        if (hb.hovered) d.rect(dl, cr, ctx.col(.hover), 10);
        if (hb.clicked or hb.right) openMenu(ctx, uid);
        const cx = cr.x + cr.w / 2;
        const speaking = ctx.store.isSpeaking(uid, ctx.now_ms);
        if (speaking) movimento.speakingRing(dl, cx, cr.y + 30, 26, 2, ctx.col(.online), movimento.speakingPulse(ctx, uid, 66));
        w.avatarAt(ctx, dl, guild, cx, cr.y + 30, 48, uid, look.shape, null, 1, .{ .animate = false, .request = photo_px });
        const vf = ctx.store.voiceFlags(uid);
        if (vf.hand) {
            const hr: d.Rect = .{ .x = cx + 10, .y = cr.y + 2, .w = 22, .h = 22 };
            d.circle(dl, hr.x + 11, hr.y + 11, 11, ctx.col(.elevated));
            const glyph = @import("emoji_picker.zig").drawable(if (vf.suppress) "✋" else "🎙️");
            _ = @import("emoji_picker.zig").drawCentered(dl, ctx.ui.get(.regular), glyph.slice(), 14, hr, d.Rgba.white);
            qa.mark(cr, "stage-hand:{d}", .{uid});
            if (!vf.suppress) d.tip(ctx, cr, i18n.tr("Convidado para falar", "Invited to speak"), hb.hovered);
        }
        const name = ctx.store.nameIn(guild, uid) orelse "?";
        const nf_ = ctx.ui.get(.medium);
        const nw = @min(d.width(nf_, 12.5, name), cr.w - 8);
        _ = d.textClipped(dl, nf_, 12.5, cx - nw / 2, cr.y + 62, if (speaking) ctx.col(.text) else ctx.col(.muted), name, cr.w - 8);
        w.markName(.{ .x = cx - nw / 2, .y = cr.y + 62, .w = nw, .h = 16 }, "tile", uid, name);
        efeitos_ui.sobreQuadro(ctx, dl, uid, cr);
    }
    const rows_a = (ouvem.len + cols - 1) / cols;
    y += @as(f32, @floatFromInt(rows_a)) * cell_h + pad;
    d.endRegion(ctx, y, r.x);
}

/// Os ids da plateia (longe dos 8900+ dos quadros).
const id_plateia: usize = 0x5A2000;

/// Só a gente na call de um servidor (na DM ou no grupo, sozinho é esperando atender).
fn alone(ctx: *const d.Ctx, cs: *const ChannelState) bool {
    const list = cs.voice_members.items;
    return cs.info.guild != 0 and list.len == 1 and list[0] == ctx.store.me;
}

/// A versão em texto da linha do convite: "só você por aqui  [convidar]".
fn aloneLine(ctx: *d.Ctx, dl: *c.ImDrawList, fam: *d.Family, fs: f32, cs: *ChannelState, x0: f32, y: f32, h: f32) void {
    const font = fam.get(.regular);
    const t = i18n.tr("só você por aqui", "just you here");
    const tw = d.width(font, fs, t) + fs;
    d.text(dl, font, fs, x0 + 4 + fs, y + (h - fs) / 2, ctx.col(.faint), t);
    qa.mark(.{ .x = x0, .y = y, .w = tw + 8, .h = h }, "grid-alone", .{});
    const ch: ?Id = if (invites.canInvite(ctx, &cs.info)) cs.info.id else invites.channelFor(ctx, cs.info.guild);
    if (ch) |id| {
        const b = textButton(ctx, dl, fam.get(.bold), fs, x0 + tw + 16, y, h, i18n.tr("[convidar]", "[invite]"), "grid-invite", ctx.col(.accent), 8970);
        if (b.clicked) invites.openCreate(ctx, id);
    }
}

/// A tela da call no lugar da conversa.
pub fn page(ctx: *d.Ctx, n: *const kdl.Node, r: d.Rect, cs: *ChannelState) void {
    // Esc volta para a conversa, se não for para fechar outra coisa (menu, paleta,
    // Configurações, a imagem aberta, a busca) nem estiver digitando.
    // (Com uma câmera em foco ou em tela cheia, o Esc sai dela primeiro.)
    if (c.ImGui_IsKeyPressed(c.ImGuiKey_Escape) and escFree(ctx) and !video_chamada.esc()) ctx.act(.{ .show_call = 0 });
    qa.mark(r, "grid-view", .{});
    people(ctx, n, r, cs, d.is(n, "variant", "irc", ""), "##call-grid");
}

/// O Esc é da tela da call? (Nada aberto por cima que ele deva fechar antes.)
pub fn escFree(ctx: *const d.Ctx) bool {
    const st = ctx.st;
    return st.popup == .none and !st.palette.open and st.viewer == null and !st.settings.open and
        !@import("search.zig").open and !@import("interact.zig").anyOpen() and !@import("dropdown.zig").ownsEsc() and
        !ctx.io.*.WantTextInput and !@import("novidades.zig").isOpen();
}

/// A call da DM ou do grupo aberto: uma faixa em cima da conversa, com a grade e os
/// botões. Devolve a altura que ocupou (0: a conversa é baixa demais para dividir).
pub fn dmBand(ctx: *d.Ctx, n: *const kdl.Node, r: d.Rect, cs: *ChannelState) f32 {
    const tty = d.is(n, "variant", "irc", "");
    const ctl_h: f32 = if (tty) 28 else 60;
    // Sobra pelo menos isto para a conversa embaixo.
    const room = r.h - 80;
    const min_h: f32 = if (tty) 70 else 160;
    if (room < min_h) return 0;
    const rows: f32 = @floatFromInt(@max(cs.voice_members.items.len, 1));
    const want = if (tty) rows * (ctx.th.font_size + 10) + 16 + ctl_h else r.h * 0.42;
    const h = std.math.clamp(want, min_h, room);
    const band: d.Rect = .{ .x = r.x, .y = r.y, .w = r.w, .h = h };
    d.rect(ctx.dl, band, ctx.col(.rail).alpha(0.55), 0);
    d.line(ctx.dl, band.x, band.bottom() - 0.5, band.right(), band.bottom() - 0.5, ctx.col(.border), 1);
    qa.mark(band, "grid-band", .{});
    people(ctx, n, .{ .x = band.x, .y = band.y, .w = band.w, .h = band.h - ctl_h }, cs, tty, "##call-band");
    buttons(ctx, ctx.dl, ctx.familyFor(n), .{ .x = band.x, .y = band.bottom() - ctl_h, .w = band.w, .h = ctl_h }, text_buttons, cs);
    return h;
}

/// A call na janela flutuante (ui/flutuante.zig): os quadros de quem está em `corpo` e
/// os botões em `base`, no estilo do tema (o componente `messages`).
pub fn compact(ctx: *d.Ctx, n: *const kdl.Node, corpo: d.Rect, base: d.Rect, cs: *ChannelState) void {
    const tty = d.is(n, "variant", "irc", "");
    qa.mark(corpo, "grid-view", .{});
    people(ctx, n, corpo, cs, tty, "##pip-call");
    d.line(ctx.dl, base.x, base.y + 0.5, base.right(), base.y + 0.5, ctx.col(.border), 1);
    buttons(ctx, ctx.dl, ctx.familyFor(n), base, text_buttons, cs);
}

// --- Botões --------------------------------------------------------------------------

/// Os botões da faixa de voz (microfone, fone, mixer, sair) e o tempo da call, no
/// lugar da caixa de mensagem.
pub fn controls(ctx: *d.Ctx, n: *const kdl.Node, r: d.Rect) void {
    // O mascote do canto sentava na caixa que estava aqui: sai já, não em cima dos botões.
    @import("mascote_pet.zig").slotTaken(r);
    buttons(ctx, ctx.dl, ctx.familyFor(n), r, text_buttons, guildCall(ctx));
}

/// O tempo da call (a mesma opção e o mesmo formato da lista de canais), já medido,
/// ou null: opção desligada, call de DM ou ainda sem começo.
fn callTime(ctx: *d.Ctx, cs: ?*ChannelState, buf: []u8, size: f32) ?voice_timer.Timer {
    return voice_timer.measure(ctx, cs orelse return null, buf, size);
}

/// Desenha o tempo e marca o próximo redesenho na virada que o formato mostra (o app
/// dorme direto até lá, como na lista de canais).
fn drawTime(ctx: *d.Ctx, dl: *c.ImDrawList, t: voice_timer.Timer, x: f32, row: d.Rect, col: d.Rgba) void {
    d.text(dl, t.font, t.size, x, d.centerY(row, t.size), col, t.text);
    qa.mark(.{ .x = x, .y = row.y, .w = t.w, .h = row.h }, "grid-timer", .{});
    if (ctx.st.settings.open) return;
    if (vt.nextChange(voice_timer.format(&ctx.st.settings), ctx.now_ms, t.start_s)) |next| anim.atClock(next);
}

fn openMixer(ctx: *d.Ctx, r: d.Rect) void {
    @import("popup.zig").abrirEm(ctx, .{ .mixer = .{ .x = r.x + r.w / 2 - 160, .y = r.y - 330 } }, r);
}

/// Um botão de texto (`[mixer]`, `[sair]`) dos temas de terminal; devolve a largura.
fn textButton(ctx: *d.Ctx, dl: *c.ImDrawList, font: *c.ImFont, fs: f32, x: f32, y: f32, h: f32, label: []const u8, mark: []const u8, ink: d.Rgba, id: usize) struct { w: f32, clicked: bool } {
    const bw = d.width(font, fs, label) + 8;
    const br: d.Rect = .{ .x = x, .y = y, .w = bw, .h = h };
    const hb = d.hit(ctx, id, br);
    qa.mark(br, "{s}", .{mark});
    if (hb.hovered) d.rect(dl, br, ctx.col(.hover), 0);
    d.text(dl, font, fs, x + 4, d.centerY(br, fs), if (hb.hovered) ctx.col(.text) else ink, label);
    return .{ .w = bw, .clicked = hb.clicked };
}

/// O botão da câmera aparece na barra: numa call, fora do navegador e fora da janela
/// flutuante (lá não há espaço; a câmera continua como estava).
fn camera_ui_on(ctx: *const d.Ctx) bool {
    return ctx.st.voice != null and !@import("../platform/sys.zig").web and !ctx.pip;
}

fn buttons(ctx: *d.Ctx, dl: *c.ImDrawList, fam: *d.Family, r: d.Rect, tty: bool, cs: ?*ChannelState) void {
    var tb: [48]u8 = undefined;
    if (tty) {
        const fs = ctx.th.font_size - 1;
        const font = fam.get(.bold);
        const h = @min(r.h, 26);
        const y = r.y + (r.h - h) / 2;
        var x = r.x + 10;
        if (callTime(ctx, cs, &tb, fs)) |t| {
            drawTime(ctx, dl, t, x + 4, .{ .x = x, .y = y, .w = t.w, .h = h }, voice_timer.color(ctx));
            x += t.w + 16;
        }
        for ([_]devices.Kind{ .mic, .deaf }, [_][]const u8{ "grid-mic", "grid-deaf" }, 0..) |k, tag, i| {
            const br: d.Rect = .{ .x = x, .y = y, .w = devices.ttyWidth(font, fs, k, .tty), .h = h };
            qa.mark(br, "{s}", .{tag});
            _ = devices.toggle(ctx, dl, font, fs, k, br, .tty, 8950 + i * 2, tag);
            x += br.w + 8;
        }
        // A nossa câmera (ui/camera_ui.zig).
        if (camera_ui_on(ctx)) {
            const cl = camera_ui.rotuloTty(ctx);
            const tb_cam = textButton(ctx, dl, font, fs, x, y, h, cl, "grid-camera-button", if (ctx.st.camera) ctx.col(.accent) else ctx.col(.muted), camera_ui.id_barra);
            camera_ui.cliqueTty(ctx, tb_cam.clicked, .{ .x = x, .y = y, .w = tb_cam.w, .h = h }, ctx.mouse.x >= x and ctx.mouse.x < x + tb_cam.w and ctx.mouse.y >= y and ctx.mouse.y < y + h);
            x += tb_cam.w + 8;
            // A nossa tela (ui/tela_ui.zig).
            const tl = tela_ui.rotuloTty(ctx);
            const tb_tela = textButton(ctx, dl, font, fs, x, y, h, tl, "grid-screen-button", if (ctx.store.tr.nossa.ativa()) ctx.col(.danger) else ctx.col(.muted), tela_ui.id_barra);
            tela_ui.cliqueTty(ctx, tb_tela.clicked, .{ .x = x, .y = y, .w = tb_tela.w, .h = h }, ctx.mouse.x >= x and ctx.mouse.x < x + tb_tela.w and ctx.mouse.y >= y and ctx.mouse.y < y + h);
            x += tb_tela.w + 8;
        }
        const mix = textButton(ctx, dl, font, fs, x, y, h, i18n.tr("[mixer]", "[mixer]"), "grid-mixer", ctx.col(.muted), 8960);
        if (mix.clicked) openMixer(ctx, .{ .x = x, .y = y, .w = mix.w, .h = h });
        x += mix.w + 8;
        // Quanto cada um falou (ui/tempo_fala.zig).
        if (tempo_fala.available(ctx)) {
            const tf = textButton(ctx, dl, font, fs, x, y, h, i18n.tr("[falas]", "[talk]"), "grid-talk", ctx.col(.muted), 8964);
            if (tf.clicked) tempo_fala.open(ctx, .{ .x = x, .y = y, .w = tf.w, .h = h });
            x += tf.w + 8;
        }
        // A mesa de sons do Discord e as reações (ui/sons_discord.zig, ui/efeitos_voz.zig).
        if (ctx.st.voice != null) {
            const sb = textButton(ctx, dl, font, fs, x, y, h, i18n.tr("[sons]", "[sounds]"), "grid-dc-soundboard", ctx.col(.muted), palco_ui.id_barra);
            if (sb.clicked) sons_ui.abrir(ctx, x, y - 490);
            x += sb.w + 8;
            const rb = textButton(ctx, dl, font, fs, x, y, h, i18n.tr("[reagir]", "[react]"), "grid-react", ctx.col(.muted), palco_ui.id_barra + 1);
            if (rb.clicked) efeitos_ui.abrir(ctx, x, y - 70);
            x += rb.w + 8;
        }
        // O palco: pedir para falar, baixar a mão, aceitar, voltar à plateia, gerenciar.
        if (cs) |pcs| if (pcs.info.stage) {
            var ab: [4]palco_ui.Acao = undefined;
            for (palco_ui.acoes(ctx, pcs, &ab), 0..) |a, k| {
                var lb: [96]u8 = undefined;
                const lbl = std.fmt.bufPrint(&lb, "[{s}]", .{i18n.tr(a.pt, a.en)}) catch "[?]";
                const pb = textButton(ctx, dl, font, fs, x, y, h, lbl, a.mark, if (a.destaque) ctx.col(.accent) else ctx.col(.muted), palco_ui.id_barra + 2 + k);
                if (pb.clicked) palco_ui.clicou(ctx, pcs, a);
                x += pb.w + 8;
            }
        };
        // A call numa janela flutuante (na própria janela flutuante, não).
        if (!ctx.pip) if (ctx.st.voice) |vch| {
            const fl = textButton(ctx, dl, font, fs, x, y, h, i18n.tr("[flutuar]", "[pop out]"), "pip-call", ctx.col(.muted), 8962);
            if (fl.clicked) ctx.act(.{ .flutuante = .{ .abrir = .{ .call = vch } } });
            x += fl.w + 8;
        };
        const leave = textButton(ctx, dl, font, fs, x, y, h, i18n.tr("[sair]", "[leave]"), "grid-leave", ctx.col(.danger), 8961);
        if (leave.clicked) ctx.act(.leave_voice);
        return;
    }
    // Tudo numa barra com o fundo e os cantos do tema, centrada: o tempo da call (com
    // o ponto verde de "no ar"), microfone, fone, mixer e sair.
    const b = std.math.clamp(r.h - 24, 28, 40);
    const gap: f32 = 10;
    const inset: f32 = 8;
    const dev_w = b + devices.chev_w;
    const leave_w = b * 1.5;
    const fs = ctx.th.font_size;
    const timer = callTime(ctx, cs, &tb, fs - 1);
    const timer_w = if (timer) |t| t.w + 14 + gap + 4 else 0;
    // "Call em janela flutuante": na janela principal, com a gente numa call.
    const pip_ch: ?Id = if (ctx.pip) null else ctx.st.voice;
    const pip_w: f32 = if (pip_ch != null) b + gap else 0;
    // Tempo de fala (ui/tempo_fala.zig): o botão das barrinhas, ao lado do mixer.
    const talk = tempo_fala.available(ctx);
    const talk_w: f32 = if (talk) b + gap else 0;
    // A mesa de sons do Discord e as reações, numa call qualquer.
    const extras_on = ctx.st.voice != null;
    const extras_w: f32 = if (extras_on) (b + gap) * 2 else 0;
    // A nossa câmera e a nossa tela, ao lado do fone.
    const cam_on = camera_ui_on(ctx);
    const cam_w: f32 = if (cam_on) (b + gap) * 2 else 0;
    // Os botões do palco, com o texto (ui/palco.zig).
    var acoes_buf: [4]palco_ui.Acao = undefined;
    const acoes: []palco_ui.Acao = if (cs) |pcs| (if (pcs.info.stage) palco_ui.acoes(ctx, pcs, &acoes_buf) else acoes_buf[0..0]) else acoes_buf[0..0];
    const pill_font = fam.get(.semibold);
    var acoes_w: f32 = 0;
    for (acoes) |a| acoes_w += d.width(pill_font, 13, i18n.tr(a.pt, a.en)) + 24 + gap;
    const total = timer_w + dev_w * 2 + b + leave_w + gap * 3 + pip_w + talk_w + extras_w + acoes_w + cam_w;
    const bar: d.Rect = .{ .x = @round(r.x + (r.w - total) / 2 - inset), .y = @round(r.y + (r.h - b) / 2 - inset), .w = total + inset * 2, .h = b + inset * 2 };
    const bar_r = std.math.clamp(ctx.th.radius * 2, 4, bar.h / 2);
    d.rect(dl, bar, ctx.col(.bg).mix(ctx.col(.elevated), 0.45), bar_r);
    d.border(dl, bar, ctx.col(.border), bar_r, 1);
    qa.mark(bar, "grid-bar", .{});
    var x = bar.x + inset;
    const y = bar.y + inset;
    const btn_r = std.math.clamp(bar_r - inset, 3, b / 2);
    if (timer) |t| {
        x += 4;
        d.circle(dl, x + 3, y + b / 2, 3, ctx.col(.online));
        drawTime(ctx, dl, t, x + 14, .{ .x = x, .y = y, .w = t.w, .h = b }, ctx.col(.muted));
        x += t.w + 14 + gap;
    }
    // O palco primeiro: é o que a pessoa da plateia procura.
    if (cs) |pcs| for (acoes, 0..) |a, k| {
        const lbl = i18n.tr(a.pt, a.en);
        const pw = d.width(pill_font, 13, lbl) + 24;
        const pr: d.Rect = .{ .x = x, .y = y, .w = pw, .h = b };
        const ph = d.hit(ctx, palco_ui.id_barra + 2 + k, pr);
        qa.mark(pr, "{s}", .{a.mark});
        const pk = anim.to(anim.id("grid-stage", k), if (ph.hovered) 1 else 0, 24);
        const base = if (a.destaque) ctx.col(.accent) else ctx.col(.elevated);
        d.rect(dl, pr, base.mix(if (a.destaque) d.Rgba.white else ctx.col(.hover), pk * 0.25), btn_r);
        d.text(dl, pill_font, 13, pr.x + 12, d.centerY(pr, 13), if (a.destaque) ctx.col(.accent_text) else ctx.col(.text), lbl);
        if (ph.clicked) palco_ui.clicou(ctx, pcs, a);
        x += pw + gap;
    };
    const font = fam.get(.medium);
    for ([_]devices.Kind{ .mic, .deaf }, [_][]const u8{ "grid-mic", "grid-deaf" }, 0..) |k, tag, i| {
        const br: d.Rect = .{ .x = x, .y = y, .w = dev_w, .h = b };
        d.rect(dl, br, ctx.col(.elevated), btn_r);
        qa.mark(br, "{s}", .{tag});
        _ = devices.toggle(ctx, dl, font, fs, k, br, .icon, 8950 + i * 2, tag);
        x += dev_w + gap;
    }
    if (cam_on) {
        camera_ui.botao(ctx, dl, .{ .x = x, .y = y, .w = b, .h = b }, btn_r);
        x += b + gap;
        tela_ui.botao(ctx, dl, .{ .x = x, .y = y, .w = b, .h = b }, btn_r);
        x += b + gap;
    }
    // Mixer: os três faders da faixa de voz.
    {
        const mr: d.Rect = .{ .x = x, .y = y, .w = b, .h = b };
        const mh = d.hit(ctx, 8960, mr);
        qa.mark(mr, "grid-mixer", .{});
        const k = anim.to(anim.id("grid-mixer", 0), if (mh.hovered) 1 else 0, 24);
        d.rect(dl, mr, ctx.col(.elevated).mix(ctx.col(.hover), k), btn_r);
        const mx = mr.x + b / 2;
        const my = mr.y + b / 2;
        const ink = ctx.col(.muted).mix(ctx.col(.text), k);
        for (0..3) |i| {
            const yy = my - 7 + @as(f32, @floatFromInt(i)) * 7;
            d.line(dl, mx - 7, yy, mx + 7, yy, ink.alpha(0.6), 1.3);
            const kx = mx - 7 + @as(f32, @floatFromInt((i * 5) % 14));
            c.ImDrawList_AddCircleEx(dl, d.v(kx, yy), 2.2, ink.u(), 0, 1.2, 0);
        }
        d.tip(ctx, mr, i18n.tr("Mixer da call", "Call mixer"), mh.hovered);
        if (mh.clicked) openMixer(ctx, mr);
        x += b + gap;
    }
    if (talk) {
        const tr: d.Rect = .{ .x = x, .y = y, .w = b, .h = b };
        const th = d.hit(ctx, 8963, tr);
        qa.mark(tr, "grid-talk", .{});
        const k = anim.to(anim.id("grid-talk", 0), if (th.hovered) 1 else 0, 24);
        d.rect(dl, tr, ctx.col(.elevated).mix(ctx.col(.hover), k), btn_r);
        tempo_fala.icon(dl, tr.x + b / 2, tr.y + b / 2, ctx.col(.muted).mix(ctx.col(.text), k));
        d.tip(ctx, tr, i18n.tr("Tempo de fala", "Talk time"), th.hovered);
        if (th.clicked) tempo_fala.open(ctx, tr);
        x += b + gap;
    }
    if (extras_on) {
        // A mesa de sons do Discord: todo mundo na call ouve o som.
        const sr: d.Rect = .{ .x = x, .y = y, .w = b, .h = b };
        const sh = d.hit(ctx, palco_ui.id_barra, sr);
        qa.mark(sr, "grid-dc-soundboard", .{});
        const sk = anim.to(anim.id("grid-dc-sons", 0), if (sh.hovered) 1 else 0, 24);
        d.rect(dl, sr, ctx.col(.elevated).mix(ctx.col(.hover), sk), btn_r);
        palco_ui.onda(dl, sr.x + b / 2, sr.y + b / 2, ctx.col(.muted).mix(ctx.col(.text), sk).u());
        d.tip(ctx, sr, i18n.tr("Sons do Discord", "Discord Soundboard"), sh.hovered);
        if (sh.clicked) sons_ui.abrirEm(ctx, sr);
        x += b + gap;
        // As reações com emoji.
        const er: d.Rect = .{ .x = x, .y = y, .w = b, .h = b };
        const eh = d.hit(ctx, palco_ui.id_barra + 1, er);
        qa.mark(er, "grid-react", .{});
        const ek = anim.to(anim.id("grid-react", 0), if (eh.hovered) 1 else 0, 24);
        d.rect(dl, er, ctx.col(.elevated).mix(ctx.col(.hover), ek), btn_r);
        palco_ui.rosto(dl, er.x + b / 2, er.y + b / 2, ctx.col(.muted).mix(ctx.col(.text), ek).u());
        d.tip(ctx, er, efeitos_ui.dica(), eh.hovered);
        if (eh.clicked) efeitos_ui.abrirEm(ctx, er);
        x += b + gap;
    }
    if (pip_ch) |vch| {
        const pr: d.Rect = .{ .x = x, .y = y, .w = b, .h = b };
        const ph = d.hit(ctx, 8962, pr);
        qa.mark(pr, "pip-call", .{});
        const k = anim.to(anim.id("grid-pip", 0), if (ph.hovered) 1 else 0, 24);
        d.rect(dl, pr, ctx.col(.elevated).mix(ctx.col(.hover), k), btn_r);
        icons.pip(dl, pr.x + b / 2, pr.y + b / 2, ctx.col(.muted).mix(ctx.col(.text), k).u());
        d.tip(ctx, pr, i18n.tr("Call em janela flutuante", "Call in floating window"), ph.hovered);
        if (ph.clicked) ctx.act(.{ .flutuante = .{ .abrir = .{ .call = vch } } });
        x += b + gap;
    }
    // Sair: o botão vermelho.
    {
        const lr: d.Rect = .{ .x = x, .y = y, .w = leave_w, .h = b };
        const lh = d.hit(ctx, 8961, lr);
        qa.mark(lr, "grid-leave", .{});
        const k = anim.to(anim.id("grid-leave", 0), if (lh.hovered) 1 else 0, 24);
        d.rect(dl, lr, ctx.col(.danger).mix(d.Rgba.black, 0.15 * k), btn_r);
        const lx = lr.x + lr.w / 2;
        const ly = lr.y + b / 2;
        d.line(dl, lx - 5, ly - 5, lx + 5, ly + 5, d.Rgba.white, 2.2);
        d.line(dl, lx + 5, ly - 5, lx - 5, ly + 5, d.Rgba.white, 2.2);
        d.tip(ctx, lr, i18n.tr("Sair da call", "Leave call"), lh.hovered);
        if (lh.clicked) ctx.act(.leave_voice);
    }
}

// --- Cabeçalho -----------------------------------------------------------------------

/// O cabeçalho na tela da call: o canal e o servidor, e o botão de voltar para a
/// conversa.
pub fn header(ctx: *d.Ctx, n: *const kdl.Node, r: d.Rect, cs: *ChannelState) void {
    const fam = ctx.familyFor(n);
    const dl = ctx.dl;
    const g = ctx.store.guild(cs.info.guild);
    if (d.is(n, "variant", "tty", "discord")) {
        const fs = ctx.th.font_size - 1;
        const font = fam.get(.bold);
        const back_t = i18n.tr("[conversa]", "[chat]");
        const bw = d.width(font, fs, back_t);
        const br: d.Rect = .{ .x = r.right() - bw - 12, .y = r.y, .w = bw + 4, .h = r.h };
        var buf: [192]u8 = undefined;
        const t = std.fmt.bufPrint(&buf, "─ ♪ {s} ─ {s} ", .{ cs.info.name, if (g) |x| x.name else "" }) catch cs.info.name;
        const tw = d.textClipped(dl, font, fs, r.x + 6, d.centerY(r, fs), ctx.col(.accent), t, br.x - r.x - 14);
        const ly = r.y + r.h / 2;
        d.line(dl, r.x + 6 + tw + 4, ly, br.x - 4, ly, ctx.col(.border), 1);
        const hb = d.hit(ctx, 8990, br);
        qa.mark(br, "grid-back", .{});
        d.text(dl, font, fs, br.x + 2, d.centerY(r, fs), if (hb.hovered) ctx.col(.text) else ctx.col(.muted), back_t);
        d.tip(ctx, br, i18n.tr("Voltar à conversa (Esc)", "Back to chat (Esc)"), hb.hovered);
        if (hb.clicked) ctx.act(.{ .show_call = 0 });
        return;
    }
    if (cs.info.stage) palco_ui.icone(dl, r.x + 22, r.y + r.h / 2, ctx.col(.faint).u()) else icons.speaker(dl, r.x + 22, r.y + r.h / 2, ctx.col(.faint).u());
    const back_t = i18n.tr("Voltar à conversa", "Back to chat");
    const bf = fam.get(.medium);
    const bw = d.width(bf, 13, back_t) + 40;
    const br: d.Rect = .{ .x = r.right() - bw - 12, .y = r.y + (r.h - 30) / 2, .w = bw, .h = 30 };
    // O status do canal de voz: o lápis ao lado do voltar, para quem pode mudar.
    const lapis = status_ui.pode(ctx, cs.info.id);
    const lapis_r: d.Rect = .{ .x = br.x - 38, .y = br.y, .w = 30, .h = 30 };
    const name_room = (if (lapis) lapis_r.x else br.x) - (r.x + 42) - 12;
    const nw = d.textClipped(dl, fam.get(.semibold), 16, r.x + 42, d.centerY(r, 16), ctx.col(.text), cs.info.name, name_room);
    if (g) |x| {
        // Depois do servidor: o tema do palco ao vivo, ou o status do canal.
        const extra = if (ctx.store.ve.palcoDe(cs.info.id)) |p| p.tema else ctx.store.ve.statusDe(cs.info.id);
        var gb: [700]u8 = undefined;
        const sub = (if (extra.len > 0) std.fmt.bufPrint(&gb, "·  {s}  ·  {s}", .{ d.utf8Prefix(x.name, 100), d.utf8Prefix(extra, 500) }) else std.fmt.bufPrint(&gb, "·  {s}", .{x.name})) catch "";
        _ = d.textClipped(dl, fam.get(.regular), 14, r.x + 42 + nw + 10, d.centerY(r, 14), ctx.col(.faint), sub, @max(name_room - nw - 10, 0));
    }
    if (lapis) {
        const lh = d.hit(ctx, 8991, lapis_r);
        qa.mark(lapis_r, "grid-voice-status", .{});
        const lk = anim.to(anim.id("grid-status", 0), if (lh.hovered) 1 else 0, 24);
        d.rect(dl, lapis_r, ctx.col(.elevated).mix(ctx.col(.hover), lk), @max(ctx.th.radius, 6));
        icons.pencil(dl, lapis_r.x + 15, lapis_r.y + 15, 0.6, ctx.col(.muted).mix(ctx.col(.text), lk).u());
        d.tip(ctx, lapis_r, i18n.tr("Definir status do canal", "Set channel status"), lh.hovered);
        if (lh.clicked) status_ui.abrir(ctx, cs.info.id);
    }
    const hb = d.hit(ctx, 8990, br);
    qa.mark(br, "grid-back", .{});
    const k = anim.to(anim.id("grid-back", 0), if (hb.hovered) 1 else 0, 24);
    d.rect(dl, br, ctx.col(.elevated).mix(ctx.col(.hover), k), @max(ctx.th.radius, 6));
    const ink = ctx.col(.muted).mix(ctx.col(.text), k);
    icons.message(dl, br.x + 16, br.y + 15, ink.u());
    d.text(dl, bf, 13, br.x + 30, d.centerY(br, 13), ink, back_t);
    d.tip(ctx, br, "Esc", hb.hovered);
    if (hb.clicked) ctx.act(.{ .show_call = 0 });
}
