//! O vídeo nas calls, do lado da tela: a câmera de cada um no quadro dele
//! (ui/call_grid.zig), o vídeo em foco e em tela cheia, a tela da transmissão que estamos
//! vendo (Go Live), o "Assistir transmissão" (no quadro de quem está AO VIVO, na linha dele
//! embaixo do canal de voz e no menu dele), a imagem da nossa transmissão (a moldura e os
//! botões são de ui/tela_ui.zig) e Configurações → Voz → Vídeo.
//!
//! E a miniatura das transmissões dos outros (core/miniatura.zig), onde o Discord mostra:
//! no cartão que abre com o mouse no selo AO VIVO de alguém na lista dos canais de voz, e no
//! fundo do quadro de quem transmite na grade da call enquanto não assistimos. O endereço só
//! é pedido de lá, enquanto aparece.
//!
//! As imagens vêm de net/video_quadros.zig, decodificadas noutra thread e já no tamanho em
//! que são desenhadas; aqui só sobem para uma textura. Só pede imagem o que é desenhado:
//! um quadro de vídeo fora da tela (outra conversa, a janela minimizada ou na bandeja)
//! deixa de ser marcado e a rede para de montar e decodificar o vídeo dele.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const i18n = @import("i18n.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const icons = @import("icons.zig");
const popup = @import("popup.zig");
const S = @import("settings_state.zig");
const ffmpeg = @import("../platform/ffmpeg.zig");
const sys = @import("../platform/sys.zig");
const quadros = @import("../net/video_quadros.zig");
const voice = @import("../net/voice.zig");
const tr = @import("../core/transmissao.zig");
const types = @import("../core/types.zig");
const Id = types.Id;

/// No menu de alguém da call que está transmitindo: assistir (151) ou parar (152). Abaixo
/// dos 160 da moderação, longe dos 141 a 148 e dos outros (o switch do menu não separa por
/// tipo).
pub const id_assistir: u8 = 151;
pub const id_parar: u8 = 152;
/// Os botões daqui (0x5A3000 em diante; as linhas da lista de canais, 0x5A3100 + um hash).
const id_base: usize = 0x5A3000;
const id_linhas: usize = 0x5A3100;

// --- Texturas ------------------------------------------------------------------

const Tex = struct {
    chave: quadros.Chave = .{ .origem = .camera, .user = 0 },
    /// A textura é de um renderizador (a janela flutuante pode desenhar o mesmo vídeo).
    renderer: ?*c.SDL_Renderer = null,
    tex: ?*c.SDL_Texture = null,
    w: u32 = 0,
    h: u32 = 0,
    gen: u32 = 0,
    usado_ms: i64 = 0,
};

var texs: [16]Tex = @splat(.{});
var changed = false;
var arrumado_ms: i64 = 0;

/// Uma imagem nova subiu neste quadro (o app desenha de novo mesmo com a mesma lista).
pub fn takeChanged() bool {
    defer changed = false;
    return changed;
}

/// A janela foi para a bandeja (o app solta o que é da placa de vídeo).
pub fn dropTextures() void {
    for (&texs) |*t| {
        if (t.tex) |x| c.SDL_DestroyTexture(x);
        t.* = .{};
    }
}

/// Sem ser desenhado por isso, um vídeo solta a textura.
const parada_ms: i64 = 15_000;

/// Os vídeos que ninguém desenha há um tempo (a call acabou, a conversa mudou) soltam a
/// textura: a da placa de vídeo e a cópia que o SDL guarda de uma textura de streaming.
/// Antes ficavam até a janela ir para a bandeja. Na thread da interface, a cada volta do
/// laço (sem renderizador, `dropTextures` já soltou tudo); true se soltou alguma.
pub fn soltarParadas(now_ms: i64) bool {
    var solto = false;
    for (&texs) |*t| {
        const x = t.tex orelse continue;
        if (now_ms - t.usado_ms <= parada_ms) continue;
        c.SDL_DestroyTexture(x);
        t.* = .{};
        solto = true;
    }
    return solto;
}

fn texDe(k: quadros.Chave, renderer: ?*c.SDL_Renderer, now: i64) *Tex {
    var velha: *Tex = &texs[0];
    for (&texs) |*t| {
        if (t.usado_ms != 0 and t.renderer == renderer and t.chave.origem == k.origem and t.chave.user == k.user) return t;
        if (t.usado_ms < velha.usado_ms) velha = t;
    }
    if (velha.tex) |x| c.SDL_DestroyTexture(x);
    velha.* = .{ .chave = k, .renderer = renderer, .usado_ms = now };
    return velha;
}

const Upload = struct {
    t: *Tex,
    renderer: ?*c.SDL_Renderer,

    fn subir(u: Upload, px: []const u8, w: u32, h: u32) void {
        const t = u.t;
        if (t.tex == null or t.w != w or t.h != h) {
            if (t.tex) |x| c.SDL_DestroyTexture(x);
            t.tex = c.SDL_CreateTexture(u.renderer, c.SDL_PIXELFORMAT_RGBA32, c.SDL_TEXTUREACCESS_STREAMING, @intCast(w), @intCast(h));
            if (t.tex) |x| _ = c.SDL_SetTextureScaleMode(x, c.SDL_SCALEMODE_LINEAR);
            t.w = if (t.tex != null) w else 0;
            t.h = if (t.tex != null) h else 0;
        }
        if (t.tex) |x| _ = c.SDL_UpdateTexture(x, null, px.ptr, @intCast(w * 4));
        changed = true;
    }
};

pub const Desenho = enum { imagem, esperando, sem_ffmpeg, falhou };

/// O vídeo de `k` dentro de `r`, do tamanho que cabe sem distorcer (faixas escuras onde
/// sobrar). Marca o vídeo como visto (a rede segue mandando) e sobe a imagem nova.
fn imagem(ctx: *d.Ctx, dl: *c.ImDrawList, k: quadros.Chave, r: d.Rect, radius: f32) Desenho {
    const scale = ctx.io.*.DisplayFramebufferScale.x;
    const pw: u32 = @intFromFloat(std.math.clamp(r.w * scale, 2, 3840));
    const ph: u32 = @intFromFloat(std.math.clamp(r.h * scale, 2, 2160));
    quadros.ver(k, pw, ph, ctx.images.wake_type);
    const t = texDe(k, ctx.images.renderer, ctx.now_ms);
    t.usado_ms = ctx.now_ms;
    t.gen = quadros.comImagem(k, t.gen, Upload{ .t = t, .renderer = ctx.images.renderer }, Upload.subir);
    // Sem imagem nova por um tempo, a tela confere de novo (e segue marcando o vídeo como
    // visto, senão a rede pararia de mandar).
    anim.at(ctx.now_ms + quadros.visto_ms / 2);
    if (ctx.now_ms - arrumado_ms > 5000) {
        arrumado_ms = ctx.now_ms;
        quadros.arrumar();
    }
    const inf = quadros.info(k);
    if (t.tex) |x| if (t.w > 0) {
        const vw: f32 = @floatFromInt(t.w);
        const vh: f32 = @floatFromInt(t.h);
        const s = @min(r.w / vw, r.h / vh);
        const out: d.Rect = .{ .x = r.x + (r.w - vw * s) / 2, .y = r.y + (r.h - vh * s) / 2, .w = vw * s, .h = vh * s };
        const ref: c.ImTextureRef = .{ ._TexData = null, ._TexID = @intFromPtr(x) };
        // A nossa câmera sai espelhada, como num espelho (e como no Discord); os outros
        // veem do jeito certo.
        const espelho = k.origem == .camera and k.user == ctx.store.me;
        c.ImDrawList_AddImageRounded(dl, ref, d.v(out.x, out.y), d.v(out.right(), out.bottom()), d.v(if (espelho) 1 else 0, 0), d.v(if (espelho) 0 else 1, 1), d.Rgba.white.col(1), radius, 0);
        if (inf.status != .sem_ffmpeg and inf.status != .falhou) return .imagem;
    };
    if (ffmpeg.known() == false) return .sem_ffmpeg;
    return switch (inf.status) {
        .sem_ffmpeg => .sem_ffmpeg,
        .falhou => .falhou,
        else => .esperando,
    };
}

fn rodinha(ctx: *d.Ctx, dl: *c.ImDrawList, cx: f32, cy: f32, raio: f32) void {
    const t = @as(f32, @floatFromInt(@mod(ctx.now_ms, 100_000))) / 1000.0;
    c.ImDrawList_PathArcTo(dl, d.v(cx, cy), raio, t * 5, t * 5 + 4.2, 32);
    c.ImDrawList_PathStroke(dl, d.Rgba.white.col(0.8), 2.5, 0);
    anim.every(50);
}

fn textoNoMeio(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, y: f32, fs: f32, t: []const u8, col: d.Rgba) void {
    const f = ctx.ui.get(.medium);
    const tw = @min(d.width(f, fs, t), r.w - 16);
    _ = d.textClipped(dl, f, fs, r.x + (r.w - tw) / 2, y, col, t, r.w - 16);
}

/// O que dizer no lugar da imagem (nada: ainda esperando).
fn aviso(o: Desenho) ?[]const u8 {
    return switch (o) {
        .sem_ffmpeg => i18n.tr("O vídeo precisa do FFmpeg (Configurações → Chat → Vídeos)", "Video needs FFmpeg (Settings → Chat → Videos)"),
        .falhou => i18n.tr("Não deu para tocar o vídeo", "Couldn't play the video"),
        else => null,
    };
}

// --- Câmera --------------------------------------------------------------------

/// A câmera de `uid` aparece no quadro dele? (Ligada e a opção ligada; a nossa, ligada
/// aqui: a prévia, que não depende da opção.)
pub fn cameraDe(ctx: *const d.Ctx, uid: Id) bool {
    // No navegador não há voz nem FFmpeg: a foto de sempre.
    if (sys.web) return false;
    if (uid == ctx.store.me) return ctx.st.camera or ctx.st.camera_previa;
    if (!ctx.st.settings.video_cameras) return false;
    return ctx.store.voiceFlags(uid).self_video;
}

/// O fundo e o vídeo do quadro de quem está com a câmera ligada (o nome e os ícones
/// ficam com quem chama).
pub fn camera(ctx: *d.Ctx, dl: *c.ImDrawList, uid: Id, r: d.Rect, radius: f32) void {
    d.rect(dl, r, d.Rgba.hex(0x0E0F12), radius);
    const k: quadros.Chave = .{ .origem = .camera, .user = uid };
    const o = imagem(ctx, dl, k, r, radius);
    qa.mark(r, "grid-camera:{d}", .{uid});
    // A nossa câmera que não abriu (ou o codificador): o porquê no lugar da rodinha.
    const erro_nosso = if (uid == ctx.store.me) @import("camera_ui.zig").erro() else null;
    switch (o) {
        .imagem => qa.mark(r, "grid-camera-on:{d}", .{uid}),
        .esperando => if (erro_nosso) |e| textoNoMeio(ctx, dl, r, r.y + r.h / 2 - 8, 12.5, e, d.Rgba.white.alpha(0.8)) else rodinha(ctx, dl, r.x + r.w / 2, r.y + r.h / 2, @min(18, r.h / 6)),
        else => if (aviso(o)) |a| textoNoMeio(ctx, dl, r, r.y + r.h / 2 - 8, 12.5, a, d.Rgba.white.alpha(0.8)),
    }
}

/// A câmera em foco (no lugar da grade): quem e se ainda vale.
var foco: Id = 0;
/// Em tela cheia (por cima do app inteiro): a câmera de alguém ou a transmissão.
var cheia: ?quadros.Chave = null;
var janela_estava_cheia = false;

pub fn focar(uid: Id) void {
    foco = uid;
}

/// Esc na tela da call: sai do foco antes de voltar à conversa (em tela cheia, a tela da
/// call nem é desenhada: o Esc é de `desenharCheia`).
pub fn esc() bool {
    if (foco != 0) {
        foco = 0;
        return true;
    }
    return false;
}

/// A call acabou ou trocou: nada em foco nem em tela cheia (e a janela volta como estava).
pub fn saiu(window: ?*c.SDL_Window) void {
    foco = 0;
    if (cheia != null) sairCheia();
    janela(window, false);
}

/// A câmera em foco ocupa `r` (a área da grade). false: nenhuma em foco.
pub fn emFoco(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) bool {
    if (foco == 0) return false;
    if (!cameraDe(ctx, foco)) {
        foco = 0;
        return false;
    }
    const area = r.inset(12, 12);
    camera(ctx, dl, foco, area, @max(ctx.th.radius, 6));
    qa.mark(area, "camera-focus:{d}", .{foco});
    // O nome embaixo, e os botões de voltar à grade e de tela cheia em cima.
    const name = ctx.store.nameIn(ctx.st.voice_guild, foco) orelse "?";
    nome(ctx, dl, area, name);
    const voltar = i18n.tr("Voltar à grade", "Back to grid");
    if (pilula(ctx, dl, id_base + 1, area.x + 10, area.y + 10, voltar, "camera-unfocus")) foco = 0;
    if (botaoCheia(ctx, dl, id_base + 2, area.right() - 42, area.y + 10)) entrarCheia(ctx, .{ .origem = .camera, .user = foco });
    return true;
}

/// O nome de quem está no vídeo, numa pílula escura embaixo à esquerda.
pub fn nome(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, name: []const u8) void {
    const f = ctx.ui.get(.semibold);
    const fs: f32 = 13;
    const room = r.w - 28;
    const nw = @min(d.width(f, fs, name), room);
    const pr: d.Rect = .{ .x = r.x + 8, .y = r.bottom() - 30, .w = nw + 14, .h = 22 };
    d.rect(dl, pr, d.Rgba.black.alpha(0.55), 6);
    _ = d.textClipped(dl, f, fs, pr.x + 7, d.centerY(pr, fs), d.Rgba.white, name, room);
}

/// Um botão de texto escuro por cima do vídeo.
fn pilula(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, x: f32, y: f32, label: []const u8, mark: []const u8) bool {
    const f = ctx.ui.get(.semibold);
    const br: d.Rect = .{ .x = x, .y = y, .w = d.width(f, 13, label) + 20, .h = 28 };
    const hb = d.hit(ctx, id, br);
    qa.mark(br, "{s}", .{mark});
    d.rect(dl, br, d.Rgba.black.alpha(if (hb.hovered) 0.75 else 0.55), br.h / 2);
    d.text(dl, f, 13, br.x + 10, d.centerY(br, 13), d.Rgba.white, label);
    return hb.clicked;
}

/// O ícone de tela cheia (quatro cantos) num botão redondo escuro.
fn botaoCheia(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, x: f32, y: f32) bool {
    const br: d.Rect = .{ .x = x, .y = y, .w = 32, .h = 32 };
    const hb = d.hit(ctx, id, br);
    qa.mark(br, "video-fullscreen", .{});
    d.circle(dl, br.x + 16, br.y + 16, 15, d.Rgba.black.alpha(if (hb.hovered) 0.75 else 0.55));
    cantos(dl, br.x + 16, br.y + 16, 6, d.Rgba.white, cheia != null);
    d.tip(ctx, br, if (cheia != null) i18n.tr("Sair da tela cheia (Esc)", "Exit fullscreen (Esc)") else i18n.tr("Tela cheia", "Fullscreen"), hb.hovered);
    return hb.clicked;
}

fn cantos(dl: *c.ImDrawList, cx: f32, cy: f32, s: f32, col: d.Rgba, dentro: bool) void {
    const k: f32 = s * 0.55;
    for ([_][2]f32{ .{ -1, -1 }, .{ 1, -1 }, .{ -1, 1 }, .{ 1, 1 } }) |q| {
        const ox = cx + q[0] * s;
        const oy = cy + q[1] * s;
        // Para dentro (sair) ou para fora (entrar).
        const dx = if (dentro) q[0] * k else -q[0] * k;
        const dy = if (dentro) q[1] * k else -q[1] * k;
        d.line(dl, ox, oy, ox + dx, oy, col, 1.6);
        d.line(dl, ox, oy, ox, oy + dy, col, 1.6);
    }
}

// --- Tela cheia ----------------------------------------------------------------

fn entrarCheia(ctx: *d.Ctx, k: quadros.Chave) void {
    if (ctx.pip) return;
    cheia = k;
    ctx.act(.{ .video_call_tela_cheia = true });
}

fn sairCheia() void {
    cheia = null;
}

/// O app inteiro dá lugar ao vídeo (ui/root.zig desenha só ele).
pub fn telaCheia() bool {
    return cheia != null;
}

/// A janela do sistema foi para a tela cheia por nossa causa (só então volta).
var janela_ativa = false;

/// A janela do sistema em tela cheia junto (o app chama ao tratar a ação, no fim do
/// quadro). Saindo, volta como estava: se já estava em tela cheia (F11), continua.
pub fn janela(window: ?*c.SDL_Window, on: bool) void {
    const w = window orelse return;
    if (on) {
        if (cheia == null or janela_ativa) return;
        janela_ativa = true;
        janela_estava_cheia = c.SDL_GetWindowFlags(w) & c.SDL_WINDOW_FULLSCREEN != 0;
        if (!janela_estava_cheia) _ = c.SDL_SetWindowFullscreen(w, true);
        return;
    }
    if (!janela_ativa) return;
    janela_ativa = false;
    if (!janela_estava_cheia) _ = c.SDL_SetWindowFullscreen(w, false);
}

/// Antes de ir para a bandeja: sai da tela cheia.
pub fn antesDaBandeja(window: ?*c.SDL_Window) void {
    if (cheia == null) return;
    sairCheia();
    janela(window, false);
}

/// O vídeo por cima do app inteiro. Esc ou o botão saem.
pub fn desenharCheia(ctx: *d.Ctx) void {
    const k = cheia orelse return;
    const win = ctx.win;
    c.ImGui_SetNextWindowPos(d.v(win.x, win.y), 0);
    c.ImGui_SetNextWindowSize(d.v(win.w, win.h), 0);
    _ = c.ImGui_Begin("##video-chamada-cheia", null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoBackground |
        c.ImGuiWindowFlags_NoSavedSettings | c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoScrollWithMouse | c.ImGuiWindowFlags_NoNav);
    defer c.ImGui_End();
    d.windowToFront();
    const dl = c.ImGui_GetWindowDrawList();
    d.rect(dl, win, d.Rgba.black, 0);
    // A câmera que desligou, ou a transmissão que acabou: volta.
    const vale = switch (k.origem) {
        .camera => cameraDe(ctx, k.user),
        .tela => ctx.store.tr.de(k.user),
        .nossa_tela => ctx.store.tr.nossa.ativa(),
    };
    var sair = !vale or c.ImGui_IsKeyPressed(c.ImGuiKey_Escape);
    const o = imagem(ctx, dl, k, win, 0);
    qa.mark(win, "video-call-full", .{});
    switch (o) {
        .imagem => {},
        .esperando => rodinha(ctx, dl, win.x + win.w / 2, win.y + win.h / 2, 22),
        else => if (aviso(o)) |a| textoNoMeio(ctx, dl, win, win.y + win.h / 2 - 8, 14, a, d.Rgba.white.alpha(0.85)),
    }
    if (k.origem == .camera) nome(ctx, dl, win, ctx.store.nameIn(ctx.st.voice_guild, k.user) orelse "?");
    if (botaoCheia(ctx, dl, id_base + 3, win.right() - 48, win.y + 16)) sair = true;
    if (sair) {
        sairCheia();
        ctx.act(.{ .video_call_tela_cheia = false });
    }
}

// --- Transmissão ---------------------------------------------------------------

/// O canal de voz de `uid` é a nossa call? (Só dá para assistir de dentro dela.)
fn naNossaCall(ctx: *const d.Ctx, uid: Id) ?*@import("../core/store.zig").ChannelState {
    const vc = ctx.st.voice orelse return null;
    const cs = ctx.store.channel(vc) orelse return null;
    if (std.mem.indexOfScalar(Id, cs.voice_members.items, uid) == null) return null;
    return cs;
}

/// Dá para assistir à transmissão de `uid` agora (está AO VIVO na nossa call e não é a
/// que já estamos vendo)?
pub fn podeAssistir(ctx: *const d.Ctx, uid: Id) bool {
    if (sys.web or uid == ctx.store.me or !ctx.store.voiceFlags(uid).self_stream) return false;
    if (ctx.store.tr.de(uid)) return false;
    return naNossaCall(ctx, uid) != null;
}

pub fn assistir(ctx: *d.Ctx, uid: Id) void {
    const cs = naNossaCall(ctx, uid) orelse return;
    foco = 0;
    ctx.act(.{ .transmissao = .{ .assistir = .{ .guild = cs.info.guild, .channel = cs.info.id, .user = uid } } });
}

pub fn parar(ctx: *d.Ctx) void {
    if (cheia) |k| if (k.origem == .tela) {
        sairCheia();
        ctx.act(.{ .video_call_tela_cheia = false });
    };
    ctx.act(.{ .transmissao = .parar });
}

/// "Assistir transmissão" ou "Parar de assistir" no menu de alguém da call.
pub fn itemMenu(ctx: *const d.Ctx, uid: Id) ?popup.Item {
    if (ctx.store.tr.de(uid)) return .{ .label = "Parar de assistir", .en = "Stop Watching", .id = id_parar, .sep = true, .grupo = .voz };
    if (podeAssistir(ctx, uid)) return .{ .label = "Assistir transmissão", .en = "Watch Stream", .id = id_assistir, .sep = true, .grupo = .voz };
    return null;
}

pub fn escolheu(ctx: *d.Ctx, uid: Id, item: u8) void {
    if (item == id_assistir) assistir(ctx, uid) else if (item == id_parar) parar(ctx);
}

/// O botão "Assistir transmissão" de um quadro (ou o "Assistindo", sem clique).
pub const Botao = struct { r: d.Rect, label: []const u8, vendo: bool, hovered: bool, uid: Id };

/// O clique do botão de assistir de um quadro, antes do clique do quadro (para ganhar
/// dele); quem chama desenha depois (`desenhaBotao`), por cima do resto. `cam`: o quadro
/// mostra a câmera (o nome fica embaixo, o botão sobe). No nosso quadro, com a nossa
/// transmissão no ar e fora de foco: "Sua transmissão" põe ela em foco.
pub fn botaoQuadro(ctx: *d.Ctx, uid: Id, r: d.Rect, idx: usize, cam: bool) ?Botao {
    if (uid == ctx.store.me) {
        if (!ctx.store.tr.nossa.ativa() or ctx.st.tela_foco) return null;
        const f = ctx.ui.get(.semibold);
        const label = i18n.tr("Sua transmissão", "Your Stream");
        const bw = d.width(f, 13, label) + 24;
        const br: d.Rect = .{ .x = @round(r.x + (r.w - bw) / 2), .y = r.bottom() - 40 - (if (cam) @as(f32, 30) else 0), .w = bw, .h = 28 };
        if (br.y < r.y + 36) return null;
        const hb = d.hit(ctx, id_base + 0x40 + idx, br);
        if (hb.clicked) ctx.st.tela_foco = true;
        return .{ .r = br, .label = label, .vendo = false, .hovered = hb.hovered, .uid = uid };
    }
    const vendo = ctx.store.tr.de(uid);
    if (!vendo and !podeAssistir(ctx, uid)) return null;
    const f = ctx.ui.get(.semibold);
    const label = if (vendo) i18n.tr("Assistindo", "Watching") else if (r.w > 230) i18n.tr("Assistir transmissão", "Watch Stream") else i18n.tr("Assistir", "Watch");
    const bw = d.width(f, 13, label) + 24;
    const br: d.Rect = .{ .x = @round(r.x + (r.w - bw) / 2), .y = r.bottom() - 40 - (if (cam) @as(f32, 30) else 0), .w = bw, .h = 28 };
    if (br.y < r.y + 36) return null;
    if (vendo) return .{ .r = br, .label = label, .vendo = true, .hovered = false, .uid = uid };
    const hb = d.hit(ctx, id_base + 0x40 + idx, br);
    if (hb.clicked) assistir(ctx, uid);
    return .{ .r = br, .label = label, .vendo = false, .hovered = hb.hovered, .uid = uid };
}

pub fn desenhaBotao(ctx: *d.Ctx, dl: *c.ImDrawList, b: Botao) void {
    const f = ctx.ui.get(.semibold);
    if (b.vendo) {
        d.rect(dl, b.r, ctx.col(.danger).alpha(0.85), b.r.h / 2);
        d.text(dl, f, 13, b.r.x + 12, d.centerY(b.r, 13), d.Rgba.white, b.label);
        qa.mark(b.r, "grid-watching:{d}", .{b.uid});
        return;
    }
    qa.mark(b.r, "grid-watch:{d}", .{b.uid});
    d.rect(dl, b.r, if (b.hovered) ctx.col(.accent).mix(d.Rgba.white, 0.12) else ctx.col(.accent), b.r.h / 2);
    d.text(dl, f, 13, b.r.x + 12, d.centerY(b.r, 13), ctx.col(.accent_text), b.label);
}

/// Onde o selo AO VIVO de alguém fica na linha dele embaixo do canal de voz (`direita`: até
/// onde vai, já sem os ícones de mudo e surdo). null: não está transmitindo.
pub fn seloLinha(ctx: *const d.Ctx, uid: Id, direita: f32, cy: f32) ?d.Rect {
    if (!ctx.store.voiceFlags(uid).self_stream) return null;
    const lw = d.width(ctx.ui.get(.bold), 10, i18n.tr("AO VIVO", "LIVE")) + 10;
    return .{ .x = direita - lw, .y = cy - 8, .w = lw, .h = 16 };
}

/// O clique no selo (antes do da linha, para ganhar dele): assiste, se dá. O cartão da
/// prévia (`previaSelo`) diz o que o clique faz.
pub fn cliqueSelo(ctx: *d.Ctx, uid: Id, ch: Id, r: d.Rect) d.Hit {
    if (!podeAssistir(ctx, uid)) return .{ .hovered = false, .clicked = false, .held = false, .middle = false, .right = false, .ctrl = false };
    const hb = d.hit(ctx, id_linhas + @as(usize, @truncate((uid *% 37 +% ch) & 0xFFFF)), r);
    qa.mark(r, "voice-watch:{d}", .{uid});
    if (hb.clicked) assistir(ctx, uid);
    return hb;
}

/// O cartão da prévia junto do selo AO VIVO `selo` de `uid` no canal `ch`, com o mouse em
/// cima (`hovered`), como no Discord: a miniatura que quem transmite manda (a nossa: a
/// imagem daqui mesmo, sem rede) e o que o clique faz.
pub fn previaSelo(ctx: *d.Ctx, uid: Id, ch: Id, selo: d.Rect, hovered: bool) void {
    const key: usize = @truncate(uid *% 31 +% ch);
    const k = anim.to(anim.id("live-preview", key), if (hovered) 1 else 0, 18);
    if (k < 0.05) return;
    const iw: f32 = 240;
    const ih: f32 = 135;
    const pad: f32 = 8;
    const fs: f32 = 13;
    const font = ctx.ui.get(.semibold);
    const legenda = if (uid == ctx.store.me)
        i18n.tr("Sua transmissão", "Your Stream")
    else if (ctx.store.tr.de(uid))
        i18n.tr("Assistindo", "Watching")
    else if (podeAssistir(ctx, uid))
        i18n.tr("Clique para assistir", "Click to watch")
    else
        i18n.tr("Entre na call para assistir", "Join the call to watch");
    const cw = iw + pad * 2;
    const chh = pad + ih + 6 + fs + 4 + pad;
    var cr: d.Rect = .{ .x = selo.right() + 10, .y = selo.y + selo.h / 2 - chh / 2 + (1 - k) * 4, .w = cw, .h = chh };
    if (cr.right() > ctx.win.right() - 4) cr.x = selo.x - 10 - cw;
    cr.x = std.math.clamp(cr.x, ctx.win.x + 4, @max(ctx.win.x + 4, ctx.win.right() - cw - 4));
    cr.y = std.math.clamp(cr.y, ctx.win.y + 4, @max(ctx.win.y + 4, ctx.win.bottom() - chh - 4));
    const fg = ctx.fg;
    d.shadow(fg, cr, 8, 8, ctx.col(.shadow).alpha(k));
    d.rect(fg, cr, ctx.col(.overlay).alpha(k), 8);
    d.border(fg, cr, ctx.col(.border).alpha(k), 8, 1);
    const ir: d.Rect = .{ .x = cr.x + pad, .y = cr.y + pad, .w = iw, .h = ih };
    d.rect(fg, ir, d.Rgba.black.alpha(0.85 * k), 6);
    if (uid == ctx.store.me) {
        _ = imagem(ctx, fg, .{ .origem = .nossa_tela, .user = uid }, ir, 6);
    } else switch (miniatura(ctx, fg, uid, ch, ir, 6, k, hovered)) {
        .imagem => {},
        .esperando => rodinha(ctx, fg, ir.x + ir.w / 2, ir.y + ir.h / 2, 14),
        .sem => textoNoMeio(ctx, fg, ir, ir.y + ir.h / 2 - 8, 13, i18n.tr("Sem prévia por enquanto", "No preview yet"), d.Rgba.white.alpha(0.75 * k)),
    }
    _ = d.textClipped(fg, font, fs, ir.x, ir.bottom() + 6, ctx.col(.text).alpha(k), legenda, iw);
    qa.mark(cr, "live-preview:{d}", .{uid});
}

pub const Miniatura = enum { imagem, esperando, sem };

/// A miniatura da transmissão de `uid` (no canal `ch`) em `r`, como capa. Com `pedir`, pede
/// o endereço quando é hora (só quem mostra chama, e só enquanto mostra: core/miniatura.zig
/// não deixa pedir mais de uma vez por minuto).
pub fn miniatura(ctx: *d.Ctx, dl: *c.ImDrawList, uid: Id, ch: Id, r: d.Rect, radius: f32, alpha: f32, pedir: bool) Miniatura {
    const cs = ctx.store.channel(ch) orelse return .sem;
    const alvo: tr.Alvo = .{ .guild = cs.info.guild, .channel = ch, .user = uid };
    const v = ctx.store.tr.miniaturas.ver(alvo, ctx.now_ms);
    if (pedir and v.pedir) ctx.act(.{ .transmissao = .{ .miniatura = alvo } });
    const url = v.url orelse return switch (v.estado) {
        .falhou => .sem,
        else => if (pedir) .esperando else .sem,
    };
    const scale = ctx.io.*.DisplayFramebufferScale.x;
    return switch (ctx.images.getStill(url, r.w * scale, r.h * scale)) {
        .ready => |t| blk: {
            @import("embeds.zig").imageCover(dl, t, r, alpha, radius, 0);
            break :blk .imagem;
        },
        .loading => .esperando,
        .failed => .sem,
    };
}

/// A miniatura no fundo do quadro de quem transmite na grade da call, enquanto não estamos
/// assistindo (o nome e o botão de assistir vêm por cima). true: desenhou.
pub fn previaQuadro(ctx: *d.Ctx, dl: *c.ImDrawList, uid: Id, r: d.Rect, radius: f32) bool {
    if (uid == ctx.store.me or ctx.store.tr.de(uid) or !ctx.store.voiceFlags(uid).self_stream) return false;
    const cs = naNossaCall(ctx, uid) orelse return false;
    if (miniatura(ctx, dl, uid, cs.info.id, r, radius, 1, true) != .imagem) return false;
    // Escurece um pouco para o nome e o botão se lerem em qualquer imagem.
    d.rect(dl, r, d.Rgba.black.alpha(0.25), radius);
    qa.mark(r, "grid-preview:{d}", .{uid});
    return true;
}

pub fn desenhaSelo(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, hovered: bool) void {
    const base = ctx.col(.danger);
    d.rect(dl, r, if (hovered) base.mix(d.Rgba.white, 0.15) else base, 4);
    d.text(dl, ctx.ui.get(.bold), 10, r.x + 5, d.centerY(r, 10), d.Rgba.white, i18n.tr("AO VIVO", "LIVE"));
}

/// A imagem da nossa transmissão (a prévia daqui, ou na demonstração o que voltou pelo
/// caminho inteiro), com o aviso de pausada por cima.
pub fn nossaTela(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, radius: f32, pausada: bool) void {
    const k: quadros.Chave = .{ .origem = .nossa_tela, .user = ctx.store.me };
    const o = imagem(ctx, dl, k, r, radius);
    const meio = r.y + r.h / 2;
    switch (o) {
        .imagem => qa.mark(r, "own-stream-video", .{}),
        .esperando => {
            rodinha(ctx, dl, r.x + r.w / 2, meio - 10, 20);
            textoNoMeio(ctx, dl, r, meio + 22, 13.5, i18n.tr("Esperando a imagem…", "Waiting for the picture…"), d.Rgba.white.alpha(0.75));
        },
        else => if (aviso(o)) |a| textoNoMeio(ctx, dl, r, meio - 8, 14, a, d.Rgba.white.alpha(0.85)),
    }
    if (pausada) {
        const t = i18n.tr("Transmissão pausada", "Stream paused");
        const f = ctx.ui.get(.semibold);
        const tw = d.width(f, 14, t) + 24;
        const pr: d.Rect = .{ .x = r.x + (r.w - tw) / 2, .y = r.y + 14, .w = tw, .h = 28 };
        d.rect(dl, pr, d.Rgba.black.alpha(0.65), 14);
        d.text(dl, f, 14, pr.x + 12, d.centerY(pr, 14), d.Rgba.white, t);
    }
}

/// A tela da transmissão que estamos vendo, no lugar da grade da call. false: nenhuma.
pub fn telaTransmissao(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) bool {
    const e = &ctx.store.tr;
    if (!e.ativa() or ctx.st.voice != e.alvo.channel) return false;
    const uid = e.alvo.user;
    const area = r.inset(10, 10);
    const radius = @max(ctx.th.radius, 6);
    d.rect(dl, area, d.Rgba.hex(0x0E0F12), radius);
    qa.mark(area, "stream-view", .{});
    const k: quadros.Chave = .{ .origem = .tela, .user = uid };
    const bar_h: f32 = 44;
    const video_r: d.Rect = .{ .x = area.x, .y = area.y + bar_h, .w = area.w, .h = @max(area.h - bar_h, 40) };
    const meio = video_r.y + video_r.h / 2;
    switch (e.situacao) {
        .acabou => {
            const m = motivoTexto(e.motivo);
            textoNoMeio(ctx, dl, video_r, meio - 30, 15, m, d.Rgba.white.alpha(0.85));
            const lbl = i18n.tr("Fechar", "Close");
            const f = ctx.ui.get(.semibold);
            const bw = d.width(f, 13, lbl) + 28;
            const br: d.Rect = .{ .x = video_r.x + (video_r.w - bw) / 2, .y = meio, .w = bw, .h = 30 };
            const hb = d.hit(ctx, id_base + 10, br);
            qa.mark(br, "stream-close", .{});
            d.rect(dl, br, d.Rgba.white.alpha(if (hb.hovered) 0.22 else 0.12), 6);
            d.text(dl, f, 13, br.x + 14, d.centerY(br, 13), d.Rgba.white, lbl);
            qa.mark(video_r, "stream-ended", .{});
            if (hb.clicked) ctx.act(.{ .transmissao = .parar });
        },
        .pedindo, .conectando => {
            rodinha(ctx, dl, video_r.x + video_r.w / 2, meio - 10, 20);
            textoNoMeio(ctx, dl, video_r, meio + 22, 13.5, i18n.tr("Conectando à transmissão…", "Connecting to the stream…"), d.Rgba.white.alpha(0.75));
        },
        .assistindo => {
            const o = imagem(ctx, dl, k, video_r, radius);
            switch (o) {
                .imagem => qa.mark(video_r, "stream-video", .{}),
                .esperando => {
                    rodinha(ctx, dl, video_r.x + video_r.w / 2, meio - 10, 20);
                    textoNoMeio(ctx, dl, video_r, meio + 22, 13.5, i18n.tr("Esperando a imagem…", "Waiting for the picture…"), d.Rgba.white.alpha(0.75));
                },
                else => if (aviso(o)) |a| textoNoMeio(ctx, dl, video_r, meio - 8, 14, a, d.Rgba.white.alpha(0.85)),
            }
            if (e.pausada) {
                const t = i18n.tr("Transmissão pausada", "Stream paused");
                const f = ctx.ui.get(.semibold);
                const tw = d.width(f, 14, t) + 24;
                const pr: d.Rect = .{ .x = video_r.x + (video_r.w - tw) / 2, .y = video_r.y + 14, .w = tw, .h = 28 };
                d.rect(dl, pr, d.Rgba.black.alpha(0.65), 14);
                d.text(dl, f, 14, pr.x + 12, d.centerY(pr, 14), d.Rgba.white, t);
            }
        },
        .nenhuma => {},
    }
    barra(ctx, dl, .{ .x = area.x, .y = area.y, .w = area.w, .h = bar_h }, uid, e);
    return true;
}

/// A faixa de cima da transmissão: quem, AO VIVO, quantos assistem, o volume, tela cheia
/// e parar de assistir.
fn barra(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, uid: Id, e: *const tr.Estado) void {
    const f = ctx.ui.get(.semibold);
    var x = r.x + 12;
    const cy = r.y + r.h / 2;
    const live = i18n.tr("AO VIVO", "LIVE");
    const lw = d.width(ctx.ui.get(.bold), 11, live) + 12;
    const lr: d.Rect = .{ .x = x, .y = cy - 10, .w = lw, .h = 20 };
    d.rect(dl, lr, ctx.col(.danger), 5);
    d.text(dl, ctx.ui.get(.bold), 11, lr.x + 6, d.centerY(lr, 11), d.Rgba.white, live);
    x += lw + 10;
    // À direita, de fora para dentro: parar, tela cheia, volume.
    const stop_t = i18n.tr("Parar de assistir", "Stop Watching");
    const sw = d.width(f, 13, stop_t) + 24;
    const sr: d.Rect = .{ .x = r.right() - 10 - sw, .y = cy - 15, .w = sw, .h = 30 };
    const sh = d.hit(ctx, id_base + 11, sr);
    qa.mark(sr, "stream-stop", .{});
    d.rect(dl, sr, if (sh.hovered) ctx.col(.danger).mix(d.Rgba.black, 0.15) else ctx.col(.danger), 6);
    d.text(dl, f, 13, sr.x + 12, d.centerY(sr, 13), d.Rgba.white, stop_t);
    if (sh.clicked) return parar(ctx);
    var dir = sr.x - 8;
    if (e.situacao == .assistindo and !ctx.pip) {
        if (botaoCheia(ctx, dl, id_base + 12, dir - 32, cy - 16)) entrarCheia(ctx, .{ .origem = .tela, .user = uid });
        dir -= 40;
    }
    if (r.w > 560) dir = volume(ctx, dl, dir, cy) - 10;
    // O nome e quantos assistem, no que sobrou.
    const name = ctx.store.nameIn(ctx.st.voice_guild, uid) orelse "?";
    var buf: [96]u8 = undefined;
    const quem = if (e.espectadores > 0) i18n.plural(&buf, e.espectadores, "{s} · {d} assistindo", "{s} · {d} assistindo", "{s} · {d} watching", "{s} · {d} watching", .{ name, e.espectadores }) else name;
    _ = d.textClipped(dl, f, 14, x, d.centerY(r, 14), d.Rgba.white.alpha(0.92), quem, @max(dir - x - 8, 0));
}

var arrastando_volume = false;

/// O volume do som da transmissão (Configurações → Voz → Vídeo, o mesmo valor). Devolve
/// onde começou (desenha da direita para a esquerda).
fn volume(ctx: *d.Ctx, dl: *c.ImDrawList, direita: f32, cy: f32) f32 {
    const s = &ctx.st.settings;
    const tw: f32 = 96;
    const track: d.Rect = .{ .x = direita - tw, .y = cy - 3, .w = tw, .h = 6 };
    const area: d.Rect = .{ .x = track.x - 4, .y = cy - 12, .w = tw + 8, .h = 24 };
    const hb = d.hit(ctx, id_base + 13, area);
    qa.mark(area, "stream-volume", .{});
    if (hb.held) {
        arrastando_volume = true;
        const k = std.math.clamp((ctx.mouse.x - track.x) / track.w, 0, 1);
        s.video_stream_volume = @intFromFloat(@round(k * 200));
    } else if (arrastando_volume) {
        arrastando_volume = false;
        ctx.act(.{ .set_setting = .{ .index = S.fieldIndex("video_stream_volume"), .value = s.video_stream_volume } });
    }
    const k: f32 = @as(f32, @floatFromInt(@min(s.video_stream_volume, 200))) / 200;
    d.rect(dl, track, d.Rgba.white.alpha(0.25), 3);
    d.rect(dl, .{ .x = track.x, .y = track.y, .w = track.w * k, .h = track.h }, d.Rgba.white.alpha(0.9), 3);
    d.circle(dl, track.x + track.w * k, cy, if (hb.hovered or hb.held) 7 else 6, d.Rgba.white);
    var vb: [48]u8 = undefined;
    d.tip(ctx, area, i18n.fmt(&vb, "Volume da transmissão: {d}%", "Stream volume: {d}%", .{s.video_stream_volume}), hb.hovered or hb.held);
    icons.speaker(dl, track.x - 16, cy, d.Rgba.white.alpha(0.85).u());
    return track.x - 28;
}

fn motivoTexto(m: tr.Motivo) []const u8 {
    return switch (m) {
        .pedido, .acabou => i18n.tr("A transmissão acabou.", "The stream ended."),
        .cheia => i18n.tr("A transmissão está cheia.", "The stream is full."),
        .sem_permissao => i18n.tr("Sem permissão para assistir a esta transmissão.", "You aren't allowed to watch this stream."),
        .limite => i18n.tr("O Discord limitou as transmissões deste servidor agora.", "Discord is rate limiting streams in this server right now."),
        .caiu => i18n.tr("A conexão com a transmissão caiu.", "The connection to the stream dropped."),
        .outro => i18n.tr("Não deu para assistir à transmissão.", "Couldn't watch the stream."),
    };
}

// --- Configurações -------------------------------------------------------------

/// As escolhas valendo para a rede e para a decodificação (a cada quadro: só números).
pub fn apply(set: *const S.Settings) void {
    quadros.cfg.cameras.store(set.video_cameras, .monotonic);
    quadros.cfg.hw.store(set.video_hw, .monotonic);
    voice.ganho_tela.store(@as(u32, @min(set.video_stream_volume, 200)) * 10, .monotonic);
}

/// Configurações → Voz → Vídeo.
pub fn section(p: anytype) void {
    const s = &p.ctx.st.settings;
    p.heading(i18n.tr("Vídeo", "Video"));
    p.toggle(i18n.tr("Mostrar a câmera dos outros", "Show other people's cameras"), i18n.tr("Na call, quem liga a câmera aparece em vídeo no quadro dele, no lugar da foto. Desligado, o vídeo nem chega: o Discord para de mandar.", "In a call, whoever turns on their camera shows up on video in their tile instead of the picture. Off, the video doesn't even arrive: Discord stops sending it."), &s.video_cameras);
    p.toggle(i18n.tr("Decodificar pela placa de vídeo", "Hardware decoding"), i18n.tr("Nos vídeos acima de 720p, usa a placa de vídeo (VA-API no Linux, D3D11VA no Windows) quando o FFmpeg oferece. Abrir a placa custa memória, então os menores ficam no processador, que dá conta deles com pouco. No driver VA-API da NVIDIA, no Linux, só o vídeo mostrado grande (como a transmissão no lugar da grade, ou em tela cheia) vai para a placa: esse driver carrega o CUDA, que fica na memória até o app fechar.", "For videos above 720p, uses the graphics card (VA-API on Linux, D3D11VA on Windows) when FFmpeg offers it. Opening the card costs memory, so smaller ones stay on the CPU, which handles them cheaply. With NVIDIA's VA-API driver on Linux, only a video shown large (like the stream in place of the grid, or fullscreen) goes to the card: that driver loads CUDA, which stays in memory until the app closes."), &s.video_hw);
    var v: f32 = @floatFromInt(s.video_stream_volume);
    p.slider(i18n.tr("Volume das transmissões", "Stream volume"), &v, 0, 200, "{d:.0}%", 1);
    s.video_stream_volume = @intFromFloat(std.math.clamp(@round(v), 0, 200));
    if (ffmpeg.known() == false) p.note(i18n.tr("Sem FFmpeg, a câmera dos outros e as transmissões não aparecem (Configurações → Chat → Vídeos).", "Without FFmpeg, other people's cameras and streams don't show (Settings → Chat → Videos)."));
}
