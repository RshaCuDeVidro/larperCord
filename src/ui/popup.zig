//! Popups: menus de contexto (botão direito), cartão de perfil e seletor de
//! emoji. Um "fundo" invisível cobre a janela: clicar fora fecha o popup sem
//! clicar no que está embaixo.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const w = @import("widgets.zig");
const icons = @import("icons.zig");
const state = @import("state.zig");
const types = @import("../core/types.zig");
const i18n = @import("i18n.zig");
const emb = @import("embeds.zig");
const Id = types.Id;
const rich = @import("rich.zig");
const att = @import("attachments.zig");
const profile = @import("profile.zig");
const saved_ui = @import("saved.zig");
const mosaic = @import("mosaic.zig");
const guild_color = @import("guild_color.zig");
const accounts_menu = @import("accounts_menu.zig");
const status_menu = @import("status_menu.zig");
const forum = @import("forum.zig");
const thread_settings = @import("thread_settings.zig");
const engine = @import("../plugins/engine.zig");
const exportar_ui = @import("exportar.zig");
const pastas_ui = @import("pastas.zig");
const locais_menu = @import("locais_menu.zig");
const fantasma = @import("fantasma.zig");
const moldura = @import("moldura.zig");
const lugar_mod = @import("popup_lugar.zig");
const interact = @import("interact.zig");
const ix = @import("../core/interaction.zig");

const quick = [_][]const u8{ "👍", "😂", "😭", "🔥" };


pub fn close(ctx: *d.Ctx) void {
    if (@import("qa.zig").on() and c.SDL_getenv("QA_DEBUG") != null) std.debug.print("[popup] fechou\n", .{});
    ctx.st.popup = .none;
    ctx.st.focus_input = true;
    ctx.st.note_editing = false;
    ancora = null;
}

// --- Encostado em quem abriu ------------------------------------------------------------
// O botão que abre um popup passa o retângulo dele (`abrirEm`): o popup abre encostado
// nele, com a seta apontando para ele (ui/moldura.zig), e a animação cresce dali. Aberto
// por um item de menu, um atalho ou o QA, fica no ponto (x, y) de sempre.

var ancora: ?struct { key: u64, alvo: d.Rect } = null;
/// Onde o popup deste quadro ficou em relação ao botão (null = não encostou).
var ancorado: ?lugar_mod.Lugar = null;

/// Abre `p` encostado em `alvo` (o retângulo do botão que foi clicado).
pub fn abrirEm(ctx: *d.Ctx, p: state.Popup, alvo: d.Rect) void {
    ctx.st.popup = p;
    ancora = .{ .key = popupKey(p), .alvo = alvo };
}

/// O lado e o alinhamento preferidos de um popup encostado.
pub const Encosto = struct { lado: lugar_mod.Lado = .acima, alinha: lugar_mod.Alinha = .centro };

/// O retângulo do popup de agora: encostado no botão que o abriu (`abrirEm`) ou, sem botão,
/// no ponto (x, y) e dentro da janela, como sempre.
pub fn lugar(ctx: *const d.Ctx, x: f32, y: f32, wd: f32, h: f32, e: Encosto) d.Rect {
    if (ancora) |a| if (a.key == popupKey(ctx.st.popup)) {
        const l = lugar_mod.ancorar(.{ .win = ctx.win, .alvo = a.alvo, .w = wd, .h = h, .lado = e.lado, .alinha = e.alinha, .canto = moldura.raio(ctx, .dialogo) + 10 });
        ancorado = l;
        return l.r;
    };
    ancorado = null;
    return fit(ctx, x, y, wd, h);
}

/// O lugar do popup deste quadro, se ele está encostado num botão.
pub fn encosto() ?lugar_mod.Lugar {
    return ancorado;
}

/// O ponto de onde o popup encostado cresce (o meio da seta) e para que lado ele anda ao
/// entrar (`dy` com o sinal: de baixo para cima quando está em cima do botão).
fn origemEncosto(l: lugar_mod.Lugar) struct { o: c.ImVec2, dx: f32, dy: f32 } {
    const r = l.r;
    return switch (l.lado) {
        .acima => .{ .o = d.v(l.seta, r.bottom()), .dx = 0, .dy = 1 },
        .abaixo => .{ .o = d.v(l.seta, r.y), .dx = 0, .dy = -1 },
        .esquerda => .{ .o = d.v(r.right(), l.seta), .dx = 1, .dy = 0 },
        .direita => .{ .o = d.v(r.x, l.seta), .dx = -1, .dy = 0 },
    };
}

/// Popup que estava aberto no quadro anterior. Só damos foco quando ele
/// aparece: focar outra janela a cada quadro cancelaria o clique em andamento
/// (o botão ficava "apertado" mas o clique nunca completava).
var shown_key: u64 = 0;
pub var appearing = false;

/// O popup de agora é da janela flutuante (app_flutuante.zig): o cartão de alguém da
/// call, o menu do microfone, o mixer. Cada janela desenha (e fecha com um clique fora)
/// só o seu, nas coordenadas dela.
pub var in_pip = false;
var claimed_key: u64 = 0;

/// Há um popup aberto na janela deste quadro.
pub fn openHere(ctx: *const d.Ctx) bool {
    return ctx.st.popup != .none and in_pip == ctx.pip;
}

/// O popup que abriu (ou trocou) desde a última conferência é de `pip`. A flutuante
/// confere antes do quadro dela (o que mudou até ali foi a principal, ou uma ação dela) e
/// depois do conteúdo; a principal, antes de desenhar os popups e no fim do quadro.
pub fn claim(st: *const state.State, pip: bool) void {
    const k = popupKey(st.popup);
    if (k != claimed_key) {
        claimed_key = k;
        in_pip = pip and k != 0;
    }
}

/// A janela flutuante fechou: o popup dela vai junto.
pub fn dropPip(st: *state.State) void {
    if (!in_pip) return;
    in_pip = false;
    st.popup = .none;
}

// --- Animação de abertura -------------------------------------------------
// Cada popup entra com um fade e um leve zoom/deslize. As listas de desenho
// do popup (a janela e as regiões com rolagem de dentro dele) são anotadas
// aqui e transformadas depois de desenhadas, enquanto a animação dura.

var open_t0: i64 = 0;
var tracked: [6]struct { dl: *c.ImDrawList, start: c_int, cmd: c_int, idx: c_int } = undefined;
var n_tracked: usize = 0;
var anim_rect: d.Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 };

/// Anota uma lista de desenho para entrar na animação de abertura (e na de fechamento).
pub fn track(dl: *c.ImDrawList) void {
    if (n_tracked == tracked.len) return;
    tracked[n_tracked] = .{ .dl = dl, .start = dl.*.VtxBuffer.Size, .cmd = dl.*.CmdBuffer.Size - 1, .idx = dl.*.IdxBuffer.Size };
    n_tracked += 1;
}

/// Progresso da abertura (0..1, já com a curva do tema) para quem quiser usar.
pub fn openK(ctx: *const d.Ctx, dur_ms: f32) f32 {
    _ = ctx;
    return anim.g(.popups).since(open_t0, dur_ms);
}

/// Como cada popup entra (e, ao contrário e mais rápido, sai: ui/fantasma.zig).
fn lookOf(p: state.Popup) fantasma.Look {
    return switch (p) {
        .menu => .{ .dur = 120, .scale = 0.97, .dy = -6, .corner = true },
        .profile => .{ .dur = 170, .scale = 0.94, .dy = 10, .corner = false },
        .profile_full => .{ .dur = 220, .scale = 0.96, .dy = 18, .corner = false, .dim = true },
        else => .{ .dur = 150, .scale = 0.96, .dy = 8, .corner = false },
    };
}

/// O que sai dura menos que o que entra: quem fechou já quer ver o que está embaixo.
fn closeLook(p: state.Popup) fantasma.Look {
    var l = lookOf(p);
    l.dur = @min(110, l.dur * 0.7);
    return l;
}

/// Os popups que soltam as próprias texturas ao fechar: saem de uma vez (a cópia
/// apontaria para elas).
fn ownsTextures(p: state.Popup) bool {
    return p == .editar_imagem or p == .recorte_foto or p == .legenda_gif or p == .comprimir;
}

var shown_look: fantasma.Look = .{ .dur = 0, .scale = 1, .dy = 0, .corner = false };
var shown_owns = false;

fn animateOpen(ctx: *d.Ctx) void {
    const look = lookOf(ctx.st.popup);
    const k = openK(ctx, look.dur);
    if (k >= 1) return;
    const r = anim_rect;
    const scale = look.scale + (1 - look.scale) * k;
    // Encostado num botão: cresce da seta, vindo do lado do botão.
    if (ancorado) |l| {
        const e = origemEncosto(l);
        const m = @abs(look.dy) * (1 - k);
        for (tracked[0..n_tracked]) |t| d.transformVertsXY(t.dl, t.start, e.o, scale, e.dx * m, e.dy * m, @min(k, 1));
        return;
    }
    const origin = if (look.corner) d.v(r.x, r.y) else d.v(r.x + r.w / 2, r.y + r.h / 2);
    // (A mola passa um tico do fim: a escala sim, a opacidade não.)
    for (tracked[0..n_tracked]) |t| d.transformVerts(t.dl, t.start, origin, scale, look.dy * (1 - k), @min(k, 1));
}

/// Guarda o desenho deste quadro do popup, para ele sair desfazendo a abertura quando fechar.
fn keepCopy(ctx: *d.Ctx, p: state.Popup) void {
    shown_look = closeLook(p);
    // O que saiu de um botão volta para ele.
    if (ancorado) |l| {
        const e = origemEncosto(l);
        shown_look.origem = e.o;
        shown_look.dx = e.dx * @abs(shown_look.dy);
        shown_look.dy = e.dy * @abs(shown_look.dy);
    }
    shown_owns = ownsTextures(p);
    if (shown_owns or !anim.on(.popups)) return;
    fantasma.begin();
    for (tracked[0..n_tracked]) |t| fantasma.copy(t.dl, t.cmd, t.idx);
    fantasma.done(anim_rect, ctx.pip);
}

fn popupKey(p: state.Popup) u64 {
    return switch (p) {
        .none => 0,
        .menu => |m| 1 +% m.id *% 31 +% @backingInt(m.kind),
        .profile => |pr| 2 +% pr.user *% 31,
        .profile_full => |pr| 32 +% pr.user *% 31,
        .emoji => |e| 3 +% e.target *% 31,
        .inbox => 4,
        .saved => 5,
        .mixer => 6,
        .mesa_som => 83,
        .pins => |x| 7 +% x.channel *% 31,
        .threads => |t| 8 +% t.parent *% 31,
        .new_thread => |t| 9 +% t.message *% 31,
        .new_post => |t| 10 +% t.forum *% 31,
        .edit_thread => |t| 21 +% t.thread *% 31,
        .edit_place => |t| 11 +% t.id *% 31,
        .gif => 14,
        .join_invite => 12,
        .create_invite => |t| 13 +% t.channel *% 31,
        .reactions => |t| 15 +% t.message *% 31,
        .poll_voters => |t| 16 +% (t.message *% 31) +% t.answer,
        .compose_options => 17,
        .upload_alt => |t| 18 +% @as(u64, t.index) *% 31,
        .custom_status => 19,
        .group_members => |t| 20 +% t.channel *% 31,
        .moderacao => |t| 22 +% t.guild *% 31 +% t.user *% 17,
        .server_rules => |t| 23 +% t.guild *% 31,
        .onboarding => |t| 24 +% t.guild *% 31,
        .boas_vindas => |t| 199 +% t.guild *% 31,
        .devices => |dv| 25 +% @as(u64, @intFromEnum(dv.which)),
        .tab_set_name => |t| 26 +% (if (t.rename) |i| @as(u64, i) + 1 else 0) *% 31,
        .lembrete => |t| 27 +% t.message *% 31 +% @as(u64, t.edit) *% 17,
        .agendar => |t| 211 +% @as(u64, t.edit) *% 31,
        .exportar => |t| 31 +% t.channel *% 31,
        .editar_imagem => |t| 28 +% @as(u64, t.index) *% 31,
        .recorte_foto => 33,
        .legenda_gif => 229,
        .comprimir => 233,
        .perfil_servidor => |t| 47 +% t.guild *% 31,
        .folder_settings => |t| 29 +% t.folder *% 31,
        .plugin_confirm => 30 +% @as(u64, @import("plugin_confirm.zig").key()) *% 31,
        .poll_create => |t| 41 +% t.channel *% 31,
        .follow_channel => |t| 42 +% t.channel *% 31,
        .servidor => |t| 61 +% t.id *% 31 +% @as(u64, @intFromEnum(t.kind)) *% 7,
        .edicoes => |t| 73 +% t.message *% 31,
        .tempo_fala => 79,
        .historicos => |t| 163 +% t.id *% 31 +% @as(u64, @intFromEnum(t.kind)) *% 7,
        .verificacao => 89,
        .seguranca => |t| 97 +% @as(u64, @intFromEnum(t.kind)) *% 7,
        .corretor => 113,
        .denuncia => |t| 127 +% t.message *% 31,
        // Voz e eventos (core/voz_eventos.zig): 101, 103, 107, 109, 131.
        .palco => |t| 101 +% t.channel *% 31,
        .sons_discord => 103,
        .efeitos_voz => 107,
        .tela => 137,
        .sensivel => 149 +% @as(u64, @import("caixa_ajudas.zig").chave()) *% 31,
        .link_confirm => 139 +% @as(u64, @import("link_confirm.zig").key()) *% 31,
        .apelido_amigo => |t| 191 +% t.user *% 31,
        .apelido_servidor => |t| 151 +% t.guild *% 31 +% t.user *% 17,
        .emoji_origem => |t| 193 +% t.emoji *% 31,
        .autodestruir_outro => |t| 197 +% t.message *% 31 +% t.channel *% 17,
        .status_voz => |t| 109 +% t.channel *% 31,
        .eventos => |t| 131 +% t.guild *% 31,
    };
}

/// Janela do ImGui para o popup (recebe o mouse antes do resto).
pub fn beginWindow(id: [*:0]const u8, r: d.Rect) *c.ImDrawList {
    c.ImGui_SetNextWindowPos(d.v(r.x, r.y), 0);
    c.ImGui_SetNextWindowSize(d.v(r.w, r.h), 0);
    if (appearing) c.ImGui_SetNextWindowFocus();
    _ = c.ImGui_Begin(id, null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoBackground |
        c.ImGuiWindowFlags_NoSavedSettings | c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoScrollWithMouse);
    const dl = c.ImGui_GetWindowDrawList();
    if (n_tracked == 0) anim_rect = r;
    track(dl);
    return dl;
}

/// Mantém o retângulo dentro da janela. Maior que ela, fica preso no canto de cima
/// (ou da esquerda) e o resto passa da borda.
pub fn fit(ctx: *const d.Ctx, x: f32, y: f32, wd: f32, h: f32) d.Rect {
    return .{
        .x = @max(ctx.win.x + 8, @min(x, ctx.win.right() - wd - 8)),
        .y = @max(ctx.win.y + 8, @min(y, ctx.win.bottom() - h - 8)),
        .w = wd,
        .h = h,
    };
}

pub fn draw(ctx: *d.Ctx) void {
    // A autenticação que ficou sem janela é cancelada; senhas e códigos digitados saem da
    // memória quando a janela deles fecha (ui/seguranca_dialogos.zig).
    @import("seguranca_dialogos.zig").vigiar(ctx);
    const k = popupKey(ctx.st.popup);
    appearing = k != shown_key;
    // Fechou: o último desenho dele sai devagar. Trocou por outro: o novo entra e o velho some.
    if (appearing and shown_key != 0) {
        if (k == 0 and !shown_owns) fantasma.start(ctx.now_ms, shown_look) else fantasma.cancel();
    } else if (appearing) fantasma.cancel();
    shown_key = k;
    n_tracked = 0;
    // O encosto vale só para o popup que o botão abriu.
    if (ancora) |a| if (a.key != k) {
        ancora = null;
    };
    ancorado = null;
    if (appearing) open_t0 = ctx.now_ms;
    fantasma.draw(c.ImGui_GetForegroundDrawList(), ctx.win, ctx.pip, ctx.now_ms, ctx.images);
    // Fechou no meio do próprio desenho (Esc, clique fora, um item do menu): sai já neste
    // quadro, sem um quadro vazio antes da saída.
    defer if (shown_key != 0 and ctx.st.popup == .none) {
        if (!shown_owns) fantasma.start(ctx.now_ms, shown_look) else fantasma.cancel();
        shown_key = 0;
        fantasma.draw(c.ImGui_GetForegroundDrawList(), ctx.win, ctx.pip, ctx.now_ms, ctx.images);
    };
    if (ctx.st.popup == .none) return;
    // Fundo que captura cliques fora.
    c.ImGui_SetNextWindowPos(d.v(ctx.win.x, ctx.win.y), 0);
    c.ImGui_SetNextWindowSize(d.v(ctx.win.w, ctx.win.h), 0);
    if (appearing) c.ImGui_SetNextWindowFocus();
    _ = c.ImGui_Begin("##popup-backdrop", null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoBackground |
        c.ImGuiWindowFlags_NoSavedSettings | c.ImGuiWindowFlags_NoMove);
    c.ImGui_SetCursorScreenPos(d.v(ctx.win.x, ctx.win.y));
    _ = c.ImGui_InvisibleButton("##bd", d.v(ctx.win.w, ctx.win.h), c.ImGuiButtonFlags_MouseButtonLeft | c.ImGuiButtonFlags_MouseButtonRight);
    const outside = c.ImGui_IsItemClickedEx(0) or c.ImGui_IsItemClickedEx(1);
    // O perfil grande e a tela de boas-vindas escurecem o resto da tela (entrando junto).
    if (ctx.st.popup == .profile_full or ctx.st.popup == .boas_vindas) d.rect(c.ImGui_GetWindowDrawList(), ctx.win, d.Rgba.black.alpha(0.5 * openK(ctx, 220)), 0);
    // A vista grande do seletor de GIFs também.
    if (ctx.st.popup == .gif and @import("gif_picker.zig").isExpanded()) d.rect(c.ImGui_GetWindowDrawList(), ctx.win, d.Rgba.black.alpha(0.45), 0);
    c.ImGui_End();
    if (@import("qa.zig").on() and c.SDL_getenv("QA_DEBUG") != null and (outside or appearing)) std.debug.print("[popup] appearing={} outside={} mouse={d:.0},{d:.0}\n", .{ appearing, outside, ctx.mouse.x, ctx.mouse.y });
    // Esc com uma anotação aberta só cancela a edição (ui/saved.zig).
    const editing_note = ctx.st.popup == .saved and saved_ui.isEditing();
    // Esc na vista grande do seletor de GIFs volta à pequena (ui/gif_picker.zig).
    // O editor de imagem com um texto aberto ou uma anotação escolhida fecha só isso (ui/editor_imagem.zig).
    // A troca de atalho no editor da mesa de som: o Esc só cancela a troca (ui/mesa_som.zig).
    const esc = c.ImGui_IsKeyPressed(c.ImGuiKey_Escape) and !editing_note and !@import("dropdown.zig").ownsEsc() and !@import("gif_picker.zig").ownsEsc(ctx) and
        !(ctx.st.popup == .editar_imagem and @import("editor_imagem.zig").ownsEsc()) and
        !(ctx.st.popup == .mesa_som and @import("mesa_som.zig").ownsEsc());
    // Com um submenu aberto, o Esc fecha só ele (o menu fica).
    if (esc and !outside and submenuAberto(ctx)) {
        fecharSubmenu();
    } else if ((outside or esc) and ctx.st.popup == .legenda_gif) {
        // Na legenda dos GIFs, Esc e o clique fora voltam ao seletor (o texto e o estilo ficam
        // para a próxima vez); fazendo o GIF, o clique fora não faz nada e o Esc só para de fazer.
        if (@import("legenda_gif.zig").foraOuEsc(ctx, esc)) return;
    } else if (outside or esc) return close(ctx);

    const saved = ctx.dl;
    defer ctx.dl = saved;
    switch (ctx.st.popup) {
        .menu => |m| menu(ctx, m.kind, m.id, m.x, m.y),
        .profile => |p| profile.card(ctx, p.user, p.x, p.y, p.guild orelse ctx.st.guild),
        .profile_full => |p| profile.full(ctx, p.user, p.guild orelse ctx.st.guild),
        .emoji => |e| @import("emoji_picker.zig").draw(ctx, e.target, e.x, e.y, e.burst),
        .gif => |g| @import("gif_picker.zig").draw(ctx, g.x, g.y),
        .mixer => |m| mixer(ctx, m.x, m.y),
        .mesa_som => |m| @import("mesa_som.zig").draw(ctx, m.x, m.y),
        .palco => |t| @import("palco.zig").draw(ctx, t.channel),
        .sons_discord => |m| @import("sons_discord.zig").draw(ctx, m.x, m.y),
        .efeitos_voz => |m| @import("efeitos_voz.zig").draw(ctx, m.x, m.y),
        .tela => |m| @import("tela_ui.zig").draw(ctx, m.x, m.y),
        .status_voz => |t| @import("status_voz.zig").draw(ctx, t.channel),
        .eventos => |t| @import("eventos.zig").draw(ctx, t.guild),
        .inbox => |ib| @import("inbox.zig").draw(ctx, ib.tab),
        .saved => saved_ui.draw(ctx),
        .lembrete => |t| @import("lembretes.zig").drawEditor(ctx, t.message, t.edit),
        .agendar => |t| @import("agendadas.zig").drawDialog(ctx, t.edit),
        .pins => |x| @import("pins.zig").draw(ctx, x.channel),
        .threads => |t| forum.panel(ctx, t.parent, t.archived, t.private),
        .new_thread => |t| forum.newThread(ctx, t.message),
        .new_post => |t| forum.newPost(ctx, t.forum),
        .edit_thread => |t| thread_settings.dialog(ctx, t.thread),
        .edit_place => |t| @import("edit_place.zig").draw(ctx, t.id, t.group),
        .join_invite => @import("invites.zig").drawJoin(ctx),
        .create_invite => |t| @import("invites.zig").drawCreate(ctx, t.channel),
        .reactions => |t| @import("reactors.zig").drawReactions(ctx, t.message, t.x, t.y),
        .poll_voters => |t| @import("reactors.zig").drawVoters(ctx, t.message, t.answer, t.x, t.y),
        .compose_options => |t| @import("compose_opts.zig").drawMenu(ctx, t.x, t.y),
        .upload_alt => |t| @import("upload_opts.zig").drawAlt(ctx, t.index, t.x, t.y),
        .custom_status => |t| @import("custom_status.zig").draw(ctx, t.x, t.y),
        .group_members => |t| @import("group_dm.zig").draw(ctx, t.channel),
        .moderacao => |t| @import("moderacao.zig").draw(ctx, t.guild, t.user),
        .server_rules => |t| @import("entrada.zig").drawRules(ctx, t.guild),
        .onboarding => |t| @import("entrada.zig").drawOnboarding(ctx, t.guild),
        .boas_vindas => |t| @import("boas_vindas.zig").draw(ctx, t.guild),
        .devices => |dv| @import("device_menu.zig").draw(ctx, dv.which, dv.x, dv.y),
        .tab_set_name => |t| @import("conjuntos.zig").drawName(ctx, t.rename),
        .exportar => |t| exportar_ui.drawDialog(ctx, t.channel),
        .editar_imagem => |t| @import("editor_imagem.zig").draw(ctx, t.index),
        .recorte_foto => @import("recorte_foto.zig").draw(ctx),
        .legenda_gif => @import("legenda_gif.zig").draw(ctx),
        .comprimir => @import("comprimir.zig").draw(ctx),
        .perfil_servidor => |t| @import("perfil_servidor.zig").draw(ctx, t.guild),
        .folder_settings => |t| pastas_ui.drawSettings(ctx, t.folder),
        .plugin_confirm => @import("plugin_confirm.zig").draw(ctx),
        .poll_create => |t| @import("poll_form.zig").draw(ctx, t.channel),
        .follow_channel => |t| @import("seguir_canal.zig").draw(ctx, t.channel),
        .servidor => |t| @import("servidor_dialogos.zig").draw(ctx, t.kind, t.id),
        .edicoes => |t| @import("edicoes.zig").drawPopup(ctx, t.message, t.x, t.y),
        .tempo_fala => |t| @import("tempo_fala.zig").drawPopup(ctx, t.x, t.y),
        .historicos => |t| @import("historicos.zig").draw(ctx, t.kind, t.id),
        .verificacao => @import("verificacao.zig").draw(ctx),
        .seguranca => |t| @import("seguranca_dialogos.zig").draw(ctx, t.kind),
        .corretor => |t| @import("corretor.zig").drawPopup(ctx, t.x, t.y),
        .denuncia => |t| @import("denuncia.zig").draw(ctx, t.message),
        .link_confirm => @import("link_confirm.zig").draw(ctx),
        .sensivel => @import("caixa_ajudas.zig").drawPergunta(ctx),
        .apelido_amigo => |t| @import("extras.zig").drawApelido(ctx, t.user),
        .apelido_servidor => |t| @import("apelido_servidor.zig").draw(ctx, t.guild, t.user),
        .emoji_origem => |t| @import("extras.zig").drawOrigem(ctx, t.emoji, t.x, t.y),
        .autodestruir_outro => |t| @import("autodestruir.zig").drawOutro(ctx, t.message, t.channel),
        .none => {},
    }
    defer n_tracked = 0;
    animateOpen(ctx);
    // Continua aberto (não fechou no meio do próprio desenho, quando a cópia sairia pela
    // metade): este quadro é o que sai se ele fechar.
    if (popupKey(ctx.st.popup) == k) keepCopy(ctx, ctx.st.popup);
}

// --- Menu de contexto -------------------------------------------------------

/// `label` (português) também é a marca do QA; `en` é o texto em inglês.
/// `on`: marcado (a opção que vale agora). `raw`: um nome escrito pela pessoa,
/// mostrado como está (não passa pela tradução). `grupo`: o submenu onde o item fica com
/// "Menus com submenus" ligado (ui/submenu.zig); desligado, ele não muda nada.
pub const Item = struct { label: []const u8, en: []const u8, id: u8, danger: bool = false, sep: bool = false, on: bool = false, raw: bool = false, grupo: Grupo = .nenhum };
const submenu = @import("submenu.zig");
pub const Grupo = submenu.Grupo;
const conta_menu = @import("conta_menu.zig");

/// Texto do botão de confirmar a exclusão (leva o nome da thread).
var delete_buf: [128]u8 = undefined;
var delete_label: []const u8 = "";

/// Canal de voz em que a pessoa está, se dá para movê-la de lá (é do
/// servidor aberto e temos "Mover membros").
pub fn movable(ctx: *d.Ctx, uid: Id) ?*const @import("../core/store.zig").ChannelState {
    const ch = ctx.store.voiceChannelOf(uid, ctx.st.guild);
    if (ch == 0) return null;
    const cs = ctx.store.channel(ch) orelse return null;
    if (!ctx.store.can(cs.info.guild, types.perm.move_members)) return null;
    return cs;
}

/// Volume e "silenciar para mim" no menu de quem está na call com a gente (os
/// outros ids do menu e do ui/conta_menu.zig não usam estes).
/// "Abrir em janela flutuante" (app_flutuante.zig), no menu do canal.
const id_pip: u8 = 95;

/// A conversa pode ir para a janela flutuante (core/flutuante.zig `conversaFlutua`).
pub fn floats(ctx: *const d.Ctx, ch: Id) bool {
    if (ctx.pip) return false;
    const cs = ctx.store.channel(ch) orelse return false;
    return @import("../core/flutuante.zig").conversaFlutua(cs.info.kind, ctx.store.canAccess(&cs.info));
}

const id_volume: u8 = 38;
/// Voz e eventos: o palco no menu do canal (145) e, no menu de alguém num palco,
/// convidar para falar (147) e mandar para a plateia (148). O status do canal é o 144
/// (ui/status_voz.zig). Todos abaixo dos 160 da moderação e longe dos outros.
const id_palco: u8 = 145;
const id_palco_convidar: u8 = 147;
const id_palco_plateia: u8 = 148;

/// Alguém num palco do servidor aberto que podemos convidar para falar (ou mandar para
/// a plateia).
fn palcoOutro(ctx: *d.Ctx, uid: Id) ?struct { convidar: bool, guild: Id, channel: Id } {
    const palco = @import("../core/palco.zig");
    if (uid == ctx.store.me) return null;
    const ch = ctx.store.voiceChannelOf(uid, ctx.st.guild);
    if (ch == 0) return null;
    const cs = ctx.store.channel(ch) orelse return null;
    if (!cs.info.stage) return null;
    return switch (palco.outro(ctx.store.voiceFlags(uid), ctx.store.channelPermissions(&cs.info))) {
        .nada => null,
        .convidar => .{ .convidar = true, .guild = cs.info.guild, .channel = ch },
        .descer => .{ .convidar = false, .guild = cs.info.guild, .channel = ch },
    };
}
/// "Marcar tudo como lido", no menu do botão das mensagens diretas.
const id_read_all: u8 = 180;
/// "Abrir chat" de um canal de voz.
const id_open_chat: u8 = 181;
/// Enquetes: "Encerrar enquete agora" (só quem criou) e o "+" da caixa de texto.
const id_end_poll: u8 = 182;
const id_upload: u8 = 183;
const id_new_poll: u8 = 184;
/// Canal de anúncios: "Seguir canal…" (no menu do canal) e "Publicar" (no da mensagem).
const id_follow: u8 = 185;
const id_publish: u8 = 186;
/// No menu da mensagem: "Adicionar super reação", "Ler em voz alta" e "Denunciar
/// mensagem" (141 a 143, longe dos outros e dos 200+ dos plugins).
const id_super_react: u8 = 141;
const id_read_aloud: u8 = 142;
const id_report: u8 = 143;
/// Salvar a mídia clicada e exportar a conversa (ui/exportar.zig).
const id_save_as: u8 = 18;
const id_save_downloads: u8 = 19;
/// Legendar a imagem clicada (ui/legenda_gif.zig).
/// (De 200 em diante são os itens dos plugins.)
const id_caption: u8 = 189;
const id_export: u8 = 55;

/// A DM com essa pessoa, se já existe.
fn dmWith(ctx: *d.Ctx, uid: Id) ?Id {
    if (uid == ctx.store.me) return null;
    for (ctx.store.channelsOf(0)) |ch| if (ctx.store.channel(ch)) |cs| if (!cs.info.group and cs.info.recipient == uid) return ch;
    return null;
}
const id_mute_local: u8 = 39;
/// "Gravar a voz…": abre a mesa de som nas vozes (ui/gravar_voz.zig).
const id_gravar_voz: u8 = 98;
/// "Marcar como não lida" no menu de um canal (167) e, no menu de alguém com DM, "Marcar
/// como lido" e "Marcar como não lida" da conversa (168 e 169): longe dos 160 a 166 da
/// moderação e dos 170+ do servidor.
const id_channel_unread: u8 = 167;
const id_dm_read: u8 = 168;
const id_dm_unread: u8 = 169;
/// "Editar perfil do servidor…" (ui/perfil_servidor.zig): longe dos 96 e 97 das pastas,
/// dos 100+ das listas e dos 160+ da moderação.
const id_server_profile: u8 = 178;
/// As notificações de uma pessoa e o gatilho com ela ou com um canal (ui/settings_gatilhos.zig).
/// Fora dos 177 (a foto da conta) e 178; os três números servem para qualquer menu.
const id_sempre_notificar: u8 = 175;
const id_sem_toque: u8 = 176;
const id_criar_gatilho: u8 = 179;
/// "Apps…" no menu de uma mensagem e no de uma pessoa: a segunda lista com os comandos de
/// menu dos bots (ui/interact.zig). Longe dos 180 a 186 e dos 195+ dos locais.
const id_apps: u8 = 193;
/// A segunda lista "Apps": de que tipo são os comandos (2 pessoa, 3 mensagem) e a conversa
/// de onde eles saem. O `id` do menu é o alvo (a pessoa ou a mensagem).
var apps_kind: u8 = 3;
var apps_channel: Id = 0;
/// Os nomes da lista, quando há mais de um app ("Citar · radinho").
var apps_labels: [max_apps][96]u8 = undefined;
const max_apps = 24;

/// Os comandos de menu que valem aqui (vazio enquanto o índice não chegou).
fn appsOf(ctx: *d.Ctx, ch: Id, kind: u8, out: *[max_apps]*const ix.Command) []*const ix.Command {
    if (ch == 0 or ctx.pip) return out[0..0];
    return out[0..interact.menuCommands(ctx, ch, kind, out)];
}

/// "Transferir posse…" no menu de alguém do servidor aberto (só o dono): dos 194…199
/// (194 e 197 são do menu da mensagem, 195 e 196 do ui/locais_menu.zig, 198 do apelido).
const id_transferir: u8 = 199;

/// Dá para passar o servidor aberto para essa pessoa: somos o dono, ela é outra pessoa
/// de verdade (nem bot nem webhook) e é membro de lá.
fn podeTransferir(ctx: *d.Ctx, uid: Id) bool {
    const gid = ctx.st.guild;
    if (gid == 0 or uid == ctx.store.me) return false;
    const g = ctx.store.guild(gid) orelse return false;
    if (g.owner == 0 or g.owner != ctx.store.me) return false;
    const u = ctx.store.user(uid) orelse return false;
    if (u.bot or u.webhook) return false;
    return ctx.store.memberInfo(gid, uid) != null;
}
const volume_row_h: f32 = 54;

/// A pessoa está na call em que estamos (e não somos nós): como no Discord, o menu
/// dela ganha o volume, onde quer que ela apareça.
fn inMyCall(ctx: *d.Ctx, uid: Id) bool {
    if (uid == ctx.store.me) return false;
    const vc = ctx.st.voice orelse return false;
    const cs = ctx.store.channel(vc) orelse return false;
    return std.mem.indexOfScalar(Id, cs.voice_members.items, uid) != null;
}

/// Volume no ponto `x` de um controle de 0 a 200%, em passos de 1%.
fn volumeAt(x: f32, tr: d.Rect) f32 {
    const t = std.math.clamp((x - tr.x) / tr.w, 0, 1);
    return @round(t * 200) / 100;
}

/// O volume como o menu e o mixer mostram (100 = normal).
pub fn volumePct(vol: f32) u32 {
    return @intFromFloat(@round(std.math.clamp(vol, 0, 2) * 100));
}

/// Para onde dá para mover: os outros canais de voz do mesmo servidor.
fn voiceTargets(ctx: *d.Ctx, uid: Id, buf: []Id) []Id {
    const cs = movable(ctx, uid) orelse return buf[0..0];
    var n: usize = 0;
    for (ctx.store.channelsOf(cs.info.guild)) |ch| {
        const other = ctx.store.channel(ch) orelse continue;
        if (other.info.kind != .voice or other.info.hidden or ch == cs.info.id or n == buf.len) continue;
        buf[n] = ch;
        n += 1;
    }
    return buf[0..n];
}

/// De qual entrada é a segunda lista aberta.
var choice_kind: engine.MenuKind = .message;
var choice_index: usize = 0;
var choice_gen: u32 = 0;

/// Clicou numa entrada de plugin (no menu ou na barra da mensagem): com escolhas,
/// abre a segunda lista; sem, roda direto.
pub fn pluginEntry(ctx: *d.Ctx, kind: engine.MenuKind, index: usize, id: Id, x: f32, y: f32) void {
    const host = @import("../plugins/host.zig");
    const app = host.appOf();
    const hit = host.menuEntry(app, kind, index) orelse return;
    if (hit.entry.choices.len == 0) return host.menuClick(app, kind, index, id, null);
    choice_kind = kind;
    choice_index = index;
    choice_gen = app.plugins.menu_gen;
    ctx.st.popup = .{ .menu = .{ .kind = .plugin_choices, .id = id, .x = x, .y = y } };
}

/// Entradas dos plugins neste menu, depois das do app. O `id` a partir de 200 é a
/// posição delas (a mesma ordem de `plugin_host.menuClick`).
fn pluginItems(items: *[32]Item, n: *usize, kind: state.MenuKind) void {
    const want: engine.MenuKind = switch (kind) {
        .message => .message,
        .user => .user,
        else => return,
    };
    const e = engine.current orelse return;
    var i: usize = 0;
    var first = true;
    for (e.list.items) |p| {
        if (!p.isRunning()) continue;
        for (p.menus.items) |*m| {
            if (m.kind != want) continue;
            if (n.* < items.len and i < 32) {
                // O rótulo no idioma da interface, do jeito que o plugin escreveu.
                const lbl = m.label.get(engine.uiLang());
                items[n.*] = .{ .label = lbl, .en = lbl, .id = @intCast(200 + i), .sep = first, .raw = true, .grupo = .plugins };
                n.* += 1;
                first = false;
            }
            i += 1;
        }
    }
}

fn menu(ctx: *d.Ctx, kind: state.MenuKind, id: Id, x: f32, y: f32) void {
    var items: [32]Item = undefined;
    var n: usize = 0;
    const add = struct {
        fn f(list: *[32]Item, count: *usize, it: Item) void {
            if (count.* < list.len) {
                list[count.*] = it;
                count.* += 1;
            }
        }
    }.f;
    const dev = ctx.st.settings.developer_mode;
    var own = false;
    switch (kind) {
        .message => {
            const found = ctx.store.findAny(id) orelse return close(ctx);
            own = found.m.msg.author == ctx.store.me and found.m.msg.id != 0;
            // Botão direito numa imagem, vídeo ou arquivo: salvar o original (ui/exportar.zig).
            const media = exportar_ui.menuTarget(id, x, y);
            if (media) {
                add(&items, &n, .{ .label = "Salvar…", .en = "Save…", .id = id_save_as });
                add(&items, &n, .{ .label = "Salvar em Downloads", .en = "Save to Downloads", .id = id_save_downloads });
                if (ctx.st.settings.gif_caption and exportar_ui.targetCaptionable()) add(&items, &n, .{ .label = "Legendar…", .en = "Caption…", .id = id_caption });
            }
            add(&items, &n, .{ .label = "Responder", .en = "Reply", .id = 1, .sep = media });
            if (own) add(&items, &n, .{ .label = "Editar mensagem", .en = "Edit Message", .id = 2 });
            add(&items, &n, .{ .label = "Adicionar reação", .en = "Add Reaction", .id = 3, .grupo = .reagir });
            // A super reação: o seletor abre com ela ligada (o Discord confere se pode).
            if (found.m.msg.id != 0) add(&items, &n, .{ .label = "Adicionar super reação", .en = "Add Super Reaction", .id = id_super_react, .grupo = .reagir });
            // Quem reagiu: buscado só ao abrir (ui/reactors.zig).
            if (found.m.n_reactions > 0 and found.m.msg.id != 0) add(&items, &n, .{ .label = "Ver reações", .en = "View Reactions", .id = 15, .grupo = .reagir });
            if (found.m.msg.id != 0 and found.m.msg.system == .none) add(&items, &n, .{ .label = "Encaminhar", .en = "Forward", .id = 14 });
            // "Copiar texto" é só o texto da mensagem (o dos cartões dos links não vai junto):
            // sem texto (só anexos ou cartões), não aparece. A seleção copia o que pegou.
            if (!ctx.st.selection.empty())
                add(&items, &n, .{ .label = "Copiar seleção", .en = "Copy Selection", .id = 4 })
            else if (found.m.msg.content.len > 0)
                add(&items, &n, .{ .label = "Copiar texto", .en = "Copy Text", .id = 4 });
            add(&items, &n, .{ .label = "Copiar link da mensagem", .en = "Copy Message Link", .id = 5, .grupo = .copiar });
            // Salvas: neste computador e na conta do Discord (ui/saved.zig, app_salvas.zig).
            if (found.m.msg.id != 0) {
                if (ctx.st.saved.find(id) != null)
                    add(&items, &n, .{ .label = "Remover dos salvos", .en = "Remove from Saved", .id = 10, .grupo = .guardar })
                else
                    add(&items, &n, .{ .label = "Salvar mensagem", .en = "Save Message", .id = 10, .grupo = .guardar });
                // Lembrete: também na conta, como a salva com hora (ui/lembretes.zig).
                add(&items, &n, if (ctx.st.lembretes.pendingFor(id) != null)
                    .{ .label = "Editar lembrete…", .en = "Edit Reminder…", .id = 16, .grupo = .guardar }
                else
                    .{ .label = "Me lembrar…", .en = "Remind Me…", .id = 16, .grupo = .guardar });
            }
            // Thread: abre a que já existe ou cria uma, se o pai deixa.
            if (found.m.msg.id != 0) {
                if (found.m.msg.thread != 0 and ctx.store.channel(found.m.msg.thread) != null)
                    add(&items, &n, .{ .label = "Abrir thread", .en = "Open Thread", .id = 12 })
                else if (ctx.store.canCreateThread(&found.cs.info))
                    add(&items, &n, .{ .label = "Criar thread", .en = "Create Thread", .id = 11 });
            }
            add(&items, &n, .{ .label = "Marcar como não lida", .en = "Mark Unread", .id = 7, .grupo = .mais });
            // Fixar pede "Fixar mensagens" (ou "Gerenciar mensagens") no canal (numa DM, qualquer um).
            if (found.m.msg.id != 0 and found.m.msg.system == .none and types.perm.canPin(ctx.store.channelPermissions(&found.cs.info)))
                add(&items, &n, if (found.m.msg.pinned) .{ .label = "Desafixar mensagem", .en = "Unpin Message", .id = 13, .grupo = .guardar } else .{ .label = "Fixar mensagem", .en = "Pin Message", .id = 13, .grupo = .guardar });
            // Canal de anúncios: publicar nos servidores que seguem (uma vez por mensagem).
            if (ctx.store.canCrosspost(&found.cs.info, &found.m.msg)) add(&items, &n, .{ .label = "Publicar", .en = "Publish", .id = id_publish, .grupo = .mais });
            // A enquete que criamos, ainda aberta: acabar agora (o Discord só deixa quem criou).
            if (own) if (ctx.store.polls.get(id)) |p| if (!p.ended(@divTrunc(ctx.now_ms, 1000)))
                add(&items, &n, .{ .label = "Encerrar enquete agora", .en = "End Poll Now", .id = id_end_poll, .grupo = .mais });
            // Os comandos de mensagem dos bots (o primeiro menu aberto num lugar pede a lista).
            if (found.m.msg.id != 0 and found.m.msg.system == .none) {
                var ab: [max_apps]*const ix.Command = undefined;
                if (appsOf(ctx, found.cs.info.id, 3, &ab).len > 0) add(&items, &n, .{ .label = "Apps…", .en = "Apps…", .id = id_apps, .grupo = .mais });
            }
            // Texto em voz alta (Configurações → Acessibilidade): parar, se já está lendo.
            if (ctx.st.settings.tts and found.m.msg.content.len > 0) add(&items, &n, if (@import("../platform/fala.zig").ocupado())
                .{ .label = "Parar de ler", .en = "Stop Reading", .id = id_read_aloud, .grupo = .mais }
            else
                .{ .label = "Ler em voz alta", .en = "Read Aloud", .id = id_read_aloud, .grupo = .mais });
            if (dev) add(&items, &n, .{ .label = "Copiar ID da mensagem", .en = "Copy Message ID", .id = 8, .grupo = .copiar });
            // Dos outros também, para quem pode gerenciar mensagens no servidor.
            const mod = found.m.msg.id != 0 and ctx.store.can(found.cs.info.guild, types.perm.manage_messages);
            // Tirar os cartões dos links, e o arquivo sob o botão direito (ui/extras.zig).
            n += @import("extras.zig").messageItems(&found.m.msg, own, mod, x, y, items[n..]);
            // Apagar sozinha depois de um tempo (ui/autodestruir.zig).
            n += @import("autodestruir.zig").messageItems(ctx, id, own, items[n..]);
            // Denunciar ao Discord: só a dos outros (o Discord não aceita a nossa).
            if (!own and found.m.msg.id != 0 and found.m.msg.author != 0 and found.m.msg.author != ctx.store.me and found.m.msg.system == .none)
                add(&items, &n, .{ .label = "Denunciar mensagem…", .en = "Report Message…", .id = id_report, .danger = true, .sep = true, .grupo = .fim });
            if (own or mod) add(&items, &n, .{ .label = "Excluir mensagem", .en = "Delete Message", .id = 9, .danger = true, .sep = true, .grupo = .fim });
        },
        .user => {
            // A DM com a pessoa: lida ou não lida, como no menu da conversa no Discord. "Marcar
            // como lido" aparece onde for (a DM está acesa); o contrário, só nas mensagens diretas.
            if (dmWith(ctx, id)) |dm| if (ctx.store.channel(dm)) |dcs| {
                if (dcs.info.unread or ctx.st.filtros.count(dm) > 0)
                    add(&items, &n, .{ .label = "Marcar como lido", .en = "Mark As Read", .id = id_dm_read })
                else if (ctx.st.guild == 0 and dcs.info.last_message != 0)
                    add(&items, &n, .{ .label = "Marcar como não lida", .en = "Mark Unread", .id = id_dm_unread });
            };
            add(&items, &n, .{ .label = "Perfil", .en = "Profile", .id = 20, .sep = n > 0 });
            if (ctx.store.user(id)) |pu| if (pu.avatar != null or (if (ctx.store.face(ctx.st.guild, id)) |f| f.avatar != null else false)) add(&items, &n, .{ .label = "Ver foto de perfil", .en = "View Picture", .id = 27 });
            add(&items, &n, .{ .label = "Mencionar", .en = "Mention", .id = 21 });
            const hook = if (ctx.store.user(id)) |u| u.webhook else false;
            if (id != ctx.store.me and !hook) add(&items, &n, .{ .label = "Mensagem", .en = "Message", .id = 22 });
            // Nós mesmos num servidor: o nosso apelido de lá, solto no menu (ui/apelido_servidor.zig).
            if (id == ctx.store.me) if (@import("apelido_servidor.zig").itemPessoa(ctx, id)) |it| add(&items, &n, it);
            // O apelido que só a gente vê, num amigo (ui/extras.zig).
            if (ctx.store.relationship(id) == .friend) add(&items, &n, if (ctx.store.friendNick(id) != null)
                .{ .label = "Editar apelido do amigo", .en = "Edit Friend Nickname", .id = @import("extras.zig").id_apelido, .grupo = .amizade }
            else
                .{ .label = "Adicionar apelido do amigo", .en = "Add Friend Nickname", .id = @import("extras.zig").id_apelido, .grupo = .amizade });
            // Na lista de DMs: fixar a conversa com a pessoa no topo (só neste computador).
            if (locais_menu.userItem(ctx, dmWith(ctx, id))) |it| add(&items, &n, it);
            // Na call com a gente: o volume dela e o silenciar só para nós. São os do
            // mixer (os mesmos valores, gravados nas configurações).
            const voice_items = inMyCall(ctx, id);
            if (voice_items) {
                add(&items, &n, .{ .label = "Volume do usuário", .en = "User Volume", .id = id_volume, .sep = true, .grupo = .voz });
                add(&items, &n, .{ .label = "Silenciar para mim", .en = "Mute for Me", .id = id_mute_local, .on = ctx.st.volumes.isMuted(id), .grupo = .voz });
                if (ctx.st.settings.voice_soundboard) add(&items, &n, .{ .label = "Gravar a voz…", .en = "Record Voice…", .id = id_gravar_voz, .grupo = .voz });
            }
            // AO VIVO na call com a gente: assistir à transmissão, ou parar (ui/video_chamada.zig).
            if (@import("video_chamada.zig").itemMenu(ctx, id)) |it| add(&items, &n, it);
            // O dono do servidor aberto passa a posse para alguém dele (ui/servidor_dialogos.zig).
            if (podeTransferir(ctx, id)) add(&items, &n, .{ .label = "Transferir posse…", .en = "Transfer Ownership…", .id = id_transferir, .danger = true, .sep = true, .grupo = .moderacao });
            // Amizade, ignorar e bloquear vão para a conta (ui/conta_menu.zig).
            const conta_at = n;
            n += conta_menu.userItems(ctx, id, items[n..]);
            if (voice_items and n > conta_at) items[conta_at].sep = true;
            // As notificações dela: sempre notificar (passa do Não perturbe), não tocar as
            // chamadas (só com uma DM), e um gatilho já com ela (ui/settings_gatilhos.zig).
            if (id != ctx.store.me and !hook) {
                add(&items, &n, .{ .label = "Sempre notificar", .en = "Always Notify", .id = id_sempre_notificar, .on = ctx.st.gatilhos.sempreNotifica(id), .sep = true, .grupo = .notificacoes });
                if (dmWith(ctx, id) != null) add(&items, &n, .{ .label = "Não tocar chamadas", .en = "Don't Ring for Calls", .id = id_sem_toque, .on = ctx.st.gatilhos.semToque(id), .grupo = .notificacoes });
                add(&items, &n, .{ .label = "Criar gatilho…", .en = "Create Trigger…", .id = id_criar_gatilho, .grupo = .notificacoes });
            }
            // Na lista de DMs o botão direito abre este menu: exportar a conversa com a pessoa.
            if (dmWith(ctx, id) != null and exportar_ui.available()) add(&items, &n, .{ .label = "Exportar conversa…", .en = "Export Conversation…", .id = id_export, .sep = true, .grupo = .mais });
            // Tudo o que a pessoa mandou nos servidores em comum (ui/historicos.zig).
            if (@import("historicos.zig").temMensagens(ctx, id)) add(&items, &n, .{ .label = "Mensagens em todos os servidores", .en = "Messages in All Servers", .id = @import("historicos.zig").id_menu_mensagens, .sep = true, .grupo = .mais });
            // Os comandos de pessoa dos bots, na conversa aberta.
            {
                var ab: [max_apps]*const ix.Command = undefined;
                if (appsOf(ctx, ctx.st.activeChannel() orelse 0, 2, &ab).len > 0) add(&items, &n, .{ .label = "Apps…", .en = "Apps…", .id = id_apps, .sep = true, .grupo = .mais });
            }
            add(&items, &n, .{ .label = "Copiar nome de usuário", .en = "Copy Username", .id = 24, .sep = true, .grupo = .copiar });
            if (dev and !hook) add(&items, &n, .{ .label = "Copiar ID do usuário", .en = "Copy User ID", .id = 25, .grupo = .copiar });
            if (movable(ctx, id) != null) {
                var tb: [24]Id = undefined;
                if (voiceTargets(ctx, id, &tb).len > 0) add(&items, &n, .{ .label = "Mover para…", .en = "Move To…", .id = 28, .sep = true, .grupo = .voz });
                add(&items, &n, .{ .label = "Desconectar da call", .en = "Disconnect", .id = 29, .danger = true, .sep = voiceTargets(ctx, id, &tb).len == 0, .grupo = .voz });
            }
            // Num palco do servidor: convidar para falar ou mandar para a plateia (ui/palco.zig).
            if (palcoOutro(ctx, id)) |po| add(&items, &n, if (po.convidar)
                .{ .label = "Convidar para falar", .en = "Invite to Speak", .id = id_palco_convidar, .sep = true, .grupo = .moderacao }
            else
                .{ .label = "Mandar para a plateia", .en = "Move to Audience", .id = id_palco_plateia, .sep = true, .grupo = .moderacao });
            // Num servidor: por que ela vê (ou não) um canal (ui/permissoes_ver.zig).
            if (@import("permissoes_ver.zig").disponivel(ctx, ctx.st.guild, id)) add(&items, &n, .{ .label = "Explicar permissões…", .en = "Explain Permissions…", .id = @import("permissoes_ver.zig").id_menu, .sep = true, .grupo = .mais });
            // Moderação: só o que dá para fazer com essa pessoa (ui/moderacao.zig), com o
            // apelido dela na frente (ui/apelido_servidor.zig); sozinho, o grupo vira o item.
            const apelido_outro = if (id != ctx.store.me) @import("apelido_servidor.zig").itemPessoa(ctx, id) else null;
            if (apelido_outro) |it| add(&items, &n, it);
            var mb: [5]@import("moderacao.zig").Entrada = undefined;
            for (@import("moderacao.zig").entradas(ctx, id, &mb), 0..) |e, i| add(&items, &n, .{ .label = e.label, .en = e.en, .id = e.id, .danger = e.danger, .sep = i == 0 and apelido_outro == null, .grupo = .moderacao });
        },
        .channel => {
            add(&items, &n, .{ .label = "Marcar como lido", .en = "Mark As Read", .id = 40 });
            // A última mensagem volta a ser não lida (com a linha "NOVAS"), como no menu dela.
            if (ctx.store.channel(id)) |ucs| if (ucs.info.hasChat() and ucs.info.last_message != 0 and !ucs.info.unread)
                add(&items, &n, .{ .label = "Marcar como não lida", .en = "Mark Unread", .id = id_channel_unread });
            // Canal de voz (ou de palco): o chat dele, sem entrar na call.
            if (ctx.store.channel(id)) |vcs| if (vcs.info.kind == .voice and ctx.store.canAccess(&vcs.info)) add(&items, &n, .{ .label = "Abrir chat", .en = "Open Chat", .id = id_open_chat });
            // Quem entrou e saiu deste canal de voz (ui/historicos.zig).
            if (@import("historicos.zig").temCalls(ctx, id)) add(&items, &n, .{ .label = "Histórico da call", .en = "Call History", .id = @import("historicos.zig").id_menu_calls, .grupo = .mais });
            add(&items, &n, .{ .label = "Abrir em nova aba", .en = "Open in New Tab", .id = 41 });
            // Tela dividida: o canal ao lado do que está aberto (até 3).
            if (mosaic.canOpenBeside(ctx, id)) add(&items, &n, .{ .label = "Abrir ao lado", .en = "Open to the Side", .id = 45 });
            if (floats(ctx, id)) add(&items, &n, .{ .label = "Abrir em janela flutuante", .en = "Open in Floating Window", .id = id_pip });
            n += conta_menu.channelItems(ctx, id, items[n..]);
            // Um gatilho com este canal: muita gente nele (voz) ou uma mensagem nele.
            if (ctx.store.channel(id)) |gcs| if (gcs.info.thread == null and (gcs.info.kind == .voice or gcs.info.hasChat())) add(&items, &n, .{ .label = "Criar gatilho…", .en = "Create Trigger…", .id = id_criar_gatilho, .grupo = .notificacoes });
            // Thread: entrar, sair e as arquivadas do mesmo canal pai. Num canal
            // de texto: as threads dele (a lista de canais só mostra algumas).
            if (ctx.store.channel(id)) |tcs| if (tcs.info.thread) |t| {
                add(&items, &n, if (t.joined)
                    .{ .label = "Sair da thread", .en = "Leave Thread", .id = 47, .sep = true }
                else
                    .{ .label = "Entrar na thread", .en = "Join Thread", .id = 47, .sep = true });
                if (tcs.info.parent != null) add(&items, &n, .{ .label = "Threads arquivadas", .en = "Archived Threads", .id = 48, .grupo = .threads });
                // Editar, arquivar e trancar: só o que dá (ui/thread_settings.zig).
                const te = thread_settings.menuEntries(ctx, &tcs.info);
                for (te.slice()) |e| add(&items, &n, .{ .label = e.label, .en = e.en, .id = e.id, .grupo = .gerenciar });
                // Apagar pede a permissão de gerenciar threads, mesmo para quem criou.
                if (ctx.store.channelPermissions(&tcs.info) & types.perm.manage_threads != 0)
                    add(&items, &n, .{ .label = "Excluir thread…", .en = "Delete Thread…", .id = 50, .danger = true, .grupo = .gerenciar });
            } else if (tcs.info.kind == .text and tcs.info.guild != 0) {
                add(&items, &n, .{ .label = "Ver threads", .en = "View Threads", .id = 49, .sep = true, .grupo = .threads });
                add(&items, &n, .{ .label = "Threads arquivadas", .en = "Archived Threads", .id = 48, .grupo = .threads });
            };
            // Canal de anúncios: seguir num canal nosso, se algum servidor deixa.
            if (ctx.store.channel(id)) |ncs| if (ncs.info.news and ncs.info.thread == null and ctx.store.hasFollowTarget(id)) add(&items, &n, .{ .label = "Seguir canal…", .en = "Follow Channel…", .id = id_follow, .sep = true, .grupo = .mais });
            if (ctx.store.channel(id)) |ics| if (@import("invites.zig").canInvite(ctx, &ics.info)) add(&items, &n, .{ .label = "Convidar pessoas…", .en = "Invite People…", .id = 56, .sep = true });
            // Exportar: só conversa de texto (o que já está no computador; nada é pedido ao Discord).
            if (ctx.store.channel(id)) |ecs| if (ecs.info.hasChat() and exportar_ui.available()) add(&items, &n, .{ .label = "Exportar conversa…", .en = "Export Conversation…", .id = id_export, .sep = true, .grupo = .mais });
            if (locais_menu.channelItem(ctx, id)) |it| add(&items, &n, it);
            if (ctx.store.channel(id)) |gcs| if (gcs.info.group) {
                add(&items, &n, .{ .label = "Editar grupo…", .en = "Edit Group…", .id = 53, .sep = true });
                add(&items, &n, .{ .label = "Pessoas do grupo…", .en = "Group Members…", .id = 57 });
                if (gcs.info.icon != null) add(&items, &n, .{ .label = "Ver ícone", .en = "View Icon", .id = 54, .grupo = .mais });
            };
            // Palco (começar, o tema, encerrar) e o status do canal de voz (ui/palco.zig,
            // ui/status_voz.zig): só para quem pode.
            if (ctx.store.channel(id)) |scs| if (scs.info.stage and @import("../core/palco.zig").moderador(ctx.store.channelPermissions(&scs.info))) add(&items, &n, if (ctx.store.ve.palcoDe(id) != null)
                .{ .label = "Palco ao vivo…", .en = "Live Stage…", .id = id_palco, .sep = true, .grupo = .gerenciar }
            else
                .{ .label = "Começar palco…", .en = "Start Stage…", .id = id_palco, .sep = true, .grupo = .gerenciar });
            if (@import("status_voz.zig").pode(ctx, id)) add(&items, &n, .{ .label = "Definir status do canal…", .en = "Set Channel Status…", .id = @import("status_voz.zig").id_menu, .sep = true, .grupo = .gerenciar });
            // Editar e excluir o canal (ui/servidor.zig).
            n += @import("servidor.zig").channelItems(ctx, id, items[n..]);
            add(&items, &n, .{ .label = "Copiar link", .en = "Copy Link", .id = 43, .sep = true, .grupo = .copiar });
            // Canal de voz em que estamos (mesmo que o app tenha perdido a
            // conexão e o Discord ainda nos mostre lá).
            if (ctx.store.channel(id)) |vcs| if (vcs.info.kind == .voice and ((ctx.st.voice != null and ctx.st.voice.? == id) or ctx.store.voiceChannelOf(ctx.store.me, vcs.info.guild) == id))
                add(&items, &n, .{ .label = "Sair da call", .en = "Leave Call", .id = 46, .danger = true, .sep = true, .grupo = .fim });
            if (dev) add(&items, &n, .{ .label = "Copiar ID do canal", .en = "Copy Channel ID", .id = 44, .grupo = .copiar });
            if (ctx.store.channel(id)) |gcs| if (gcs.info.group) add(&items, &n, .{ .label = "Sair do grupo", .en = "Leave Group", .id = 58, .danger = true, .sep = true, .grupo = .fim });
        },
        .category => {
            // Criar canal dentro dela, editar e excluir (ui/servidor.zig).
            n += @import("servidor.zig").channelItems(ctx, id, items[n..]);
            if (dev) add(&items, &n, .{ .label = "Copiar ID do canal", .en = "Copy Channel ID", .id = 44, .sep = n > 0 });
            if (n == 0) return close(ctx);
        },
        .thread_delete => {
            const name = if (ctx.store.channel(id)) |tcs| tcs.info.name else "?";
            delete_label = i18n.fmt(&delete_buf, "Excluir «{s}» para sempre", "Delete “{s}” for good", .{name[0..@min(name.len, 40)]});
            add(&items, &n, .{ .label = delete_label, .en = delete_label, .id = 51, .danger = true });
            add(&items, &n, .{ .label = "Cancelar", .en = "Cancel", .id = 52 });
        },
        .guild_leave => {
            const name = if (ctx.store.guild(id)) |g| g.name else "?";
            delete_label = i18n.fmt(&delete_buf, "Sair de «{s}»", "Leave “{s}”", .{d.utf8Prefix(name, 40)});
            add(&items, &n, .{ .label = delete_label, .en = delete_label, .id = 68, .danger = true });
            add(&items, &n, .{ .label = "Cancelar", .en = "Cancel", .id = 52 });
        },
        .group_leave => {
            const name = if (ctx.store.channel(id)) |gcs| gcs.info.name else "?";
            delete_label = i18n.fmt(&delete_buf, "Sair de «{s}»", "Leave “{s}”", .{d.utf8Prefix(name, 40)});
            add(&items, &n, .{ .label = delete_label, .en = delete_label, .id = 59, .danger = true });
            add(&items, &n, .{ .label = "Cancelar", .en = "Cancel", .id = 52 });
        },
        .status => {
            add(&items, &n, .{ .label = "●  Online", .en = "●  Online", .id = 80 });
            add(&items, &n, .{ .label = "◐  Ausente", .en = "◐  Idle", .id = 81 });
            add(&items, &n, .{ .label = "⊘  Não perturbe", .en = "⊘  Do Not Disturb", .id = 82 });
            add(&items, &n, .{ .label = "○  Invisível", .en = "○  Invisible", .id = 83 });
            if (ctx.st.filtros.focusOn(ctx.now_ms)) {
                add(&items, &n, .{ .label = "Sair do modo foco", .en = "End Focus Mode", .id = 85, .sep = true });
            } else {
                add(&items, &n, .{ .label = "Modo foco: 15 min", .en = "Focus mode: 15 min", .id = 86, .sep = true });
                add(&items, &n, .{ .label = "Modo foco: 30 min", .en = "Focus mode: 30 min", .id = 87 });
                add(&items, &n, .{ .label = "Modo foco: 1 h", .en = "Focus mode: 1 h", .id = 88 });
                add(&items, &n, .{ .label = "Modo foco: até desligar", .en = "Focus mode: until I turn it off", .id = 89 });
            }
            add(&items, &n, if (ctx.st.settings.data_saver)
                .{ .label = "Desligar modo economia", .en = "Turn Off Data Saver", .id = 90 }
            else
                .{ .label = "Ligar modo economia", .en = "Turn On Data Saver", .id = 90 });
            n += conta_menu.statusItems(ctx, items[n..]);
            add(&items, &n, .{ .label = "Ver perfil", .en = "View Profile", .id = 84, .sep = true });
        },
        .pet => for (@import("mascote_pet.zig").menu_items, 1..) |it, i| add(&items, &n, .{ .label = it.pt, .en = it.en, .id = @intCast(i) }),
        // "Apagar depois de…": os prazos.
        .autodestruir => {
            n += @import("autodestruir.zig").subItems(ctx, items[n..]);
            if (n == 0) return close(ctx);
        },
        .attach_remove => {
            n += @import("extras.zig").confirmItems(items[n..]);
            if (n == 0) return close(ctx);
        },
        .folder => {
            n += pastas_ui.folderItems(ctx, id, items[n..]);
            if (n == 0) return close(ctx);
        },
        .folder_pick => n += pastas_ui.pickItems(ctx, id, items[n..]),
        .tabs => n += @import("conjuntos.zig").menuItems(ctx, items[n..], id),
        .notif => n += conta_menu.notifItems(ctx, id, items[n..]),
        .block_confirm => n += conta_menu.blockItems(ctx, id, items[n..]),
        .voice_move => {
            var tb: [20]Id = undefined;
            for (voiceTargets(ctx, id, &tb), 0..) |ch, i| {
                const name = ctx.store.channel(ch).?.info.name;
                add(&items, &n, .{ .label = name, .en = name, .id = @intCast(100 + i) });
            }
            if (n == 0) return close(ctx);
        },
        .plugin_choices => {
            const host = @import("../plugins/host.zig");
            // O plugin recarregou com a lista aberta: as posições já não valem.
            if (host.appOf().plugins.menu_gen != choice_gen) return close(ctx);
            const hit = host.menuEntry(host.appOf(), choice_kind, choice_index) orelse return close(ctx);
            for (hit.entry.choices, 0..) |*ch, i| {
                const lbl = ch.label.get(engine.uiLang());
                add(&items, &n, .{ .label = lbl, .en = lbl, .id = @intCast(100 + i), .raw = true });
            }
            if (n == 0) return close(ctx);
        },
        // "Apps…": os comandos de menu dos bots, com o nome do app quando há mais de um.
        .apps => {
            var ab: [max_apps]*const ix.Command = undefined;
            const list = appsOf(ctx, apps_channel, apps_kind, &ab);
            const many = for (list) |cmd| {
                if (cmd.app != list[0].app) break true;
            } else false;
            for (list, 0..) |cmd, i| {
                const lbl = if (many) std.fmt.bufPrint(&apps_labels[i], "{s} · {s}", .{ cmd.label, d.utf8Prefix(interact.appNameOf(cmd), 40) }) catch cmd.label else cmd.label;
                add(&items, &n, .{ .label = lbl, .en = lbl, .id = @intCast(100 + i), .raw = true });
            }
            if (n == 0) return close(ctx);
        },
        .home => add(&items, &n, .{ .label = "Marcar tudo como lido", .en = "Mark All as Read", .id = id_read_all }),
        .attach => {
            add(&items, &n, .{ .label = "Enviar arquivo", .en = "Upload a File", .id = id_upload });
            if (ctx.store.channel(id)) |pcs| if (ctx.store.canSendPoll(&pcs.info)) add(&items, &n, .{ .label = "Criar enquete", .en = "Create Poll", .id = id_new_poll });
        },
        .guild => {
            add(&items, &n, .{ .label = "Marcar como lido", .en = "Mark As Read", .id = 60 });
            if (@import("invites.zig").channelFor(ctx, id) != null) add(&items, &n, .{ .label = "Convidar pessoas…", .en = "Invite People…", .id = 69 });
            // O nosso apelido aqui, solto no menu (ui/apelido_servidor.zig).
            if (@import("apelido_servidor.zig").itemServidor(ctx, id)) |it| add(&items, &n, it);
            if (ctx.store.can(id, types.perm.manage_guild)) add(&items, &n, .{ .label = "Editar servidor…", .en = "Edit Server…", .id = 64, .grupo = .gerenciar });
            add(&items, &n, .{ .label = "Editar perfil do servidor…", .en = "Edit Server Profile…", .id = id_server_profile, .grupo = .mais });
            // Configurações do servidor, criar canal e categoria (ui/servidor.zig).
            n += @import("servidor.zig").guildItems(ctx, id, items[n..]);
            // Um evento marcado, para quem pode criar algum tipo (ui/eventos.zig).
            if (@import("eventos.zig").podeCriarAlgum(ctx, id)) add(&items, &n, .{ .label = "Criar evento…", .en = "Create Event…", .id = @import("eventos.zig").id_menu, .grupo = .gerenciar });
            if (ctx.store.isPending(id)) add(&items, &n, .{ .label = "Regras do servidor…", .en = "Server Rules…", .id = 94, .grupo = .mais });
            if (ctx.store.guild(id)) |vg| if (vg.onboarding) add(&items, &n, .{ .label = "Boas-vindas do servidor…", .en = "Server Onboarding…", .id = 93, .grupo = .mais });
            if (ctx.store.guild(id)) |vg| {
                if (vg.icon != null) add(&items, &n, .{ .label = "Ver ícone", .en = "View Icon", .id = 65, .grupo = .mais });
                if (vg.banner != null) add(&items, &n, .{ .label = "Ver banner", .en = "View Banner", .id = 66, .grupo = .mais });
            }
            n += conta_menu.guildItems(ctx, id, items[n..]);
            // "Permitir mensagens diretas" dos membros deste servidor (a privacidade da conta).
            n += @import("settings_privacidade_discord.zig").guildItems(ctx, id, items[n..]);
            // Só neste computador, como no app oficial (core/locais.zig).
            add(&items, &n, locais_menu.guildItem(ctx, id));
            n += pastas_ui.guildItems(ctx, id, items[n..]);
            if (@import("membros_cargo.zig").disponivel(ctx, id)) add(&items, &n, .{ .label = "Membros por cargo", .en = "Role Members", .id = @import("servidor.zig").id_membros_cargo, .grupo = .mais });
            if (@import("moderacao.zig").podeVerBans(ctx, id)) add(&items, &n, .{ .label = "Banimentos", .en = "Bans", .id = @import("moderacao.zig").id_bans, .grupo = .gerenciar });
            if (dev) add(&items, &n, .{ .label = "Copiar ID do servidor", .en = "Copy Server ID", .id = 63, .grupo = .copiar });
            // Quem é dono não pode sair: precisa passar o servidor antes.
            if (ctx.store.guild(id)) |vg| if (vg.owner != ctx.store.me) add(&items, &n, .{ .label = "Sair do servidor", .en = "Leave Server", .id = 67, .danger = true, .sep = true, .grupo = .fim });
        },
    }

    pluginItems(&items, &n, kind);

    // Com os submenus (Configurações → Recursos), o menu de cima sai dos grupos dos itens
    // (ui/submenu.zig); sem, é a lista de sempre, na mesma ordem e com os mesmos separadores.
    const grouped = agrupa(ctx, kind);
    subComeco(ctx);
    var rows: [32]submenu.Linha = undefined;
    const nrows = if (grouped) submenu.montar(items[0..n], &rows) else submenu.plano(items[0..n], &rows);

    const quick_h: f32 = if (kind == .message) 46 else 0;
    // "Cor do servidor": uma fileira de cores no fim do menu do servidor.
    const colors_h: f32 = if (kind == .guild and ctx.store.guild(id) != null) 62 else 0;
    const mw: f32 = 220;
    // Menu do usuário: as contas embaixo (o menu cresce para cima).
    const acc_h: f32 = if (kind == .status) accounts_menu.height(ctx) else 0;
    const mh = quick_h + rowsHeight(kind, items[0..n], rows[0..nrows]) + colors_h + 12 + acc_h;
    // Janela baixa (ou a interface grande): o menu para na altura da janela e os
    // itens rolam por dentro (as reações rápidas ficam paradas em cima).
    const max_h = @max(ctx.win.h - 16, quick_h + 3 * row_h + 12);
    const scrolls = mh > max_h;
    const r = fit(ctx, x + 2, y + 2 - acc_h, mw, @min(mh, max_h));
    const dl = beginWindow("##menu", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    qa.mark(r, "popup-menu", .{});
    moldura.caixa(ctx, dl, r, .menu);

    var yy = r.y + 6;
    const fam = ctx.ui;
    if (kind == .message) {
        // Reações rápidas, como no Discord.
        for (quick, 0..) |e, i| {
            const er: d.Rect = .{ .x = r.x + 8 + @as(f32, @floatFromInt(i)) * 42, .y = yy, .w = 38, .h = 36 };
            const hb = d.hit(ctx, 200 + i, er);
            qa.mark(er, "menu-react:{d}", .{i});
            if (hb.hovered) d.circle(dl, er.x + 19, er.y + 18, 18, ctx.col(.hover).mix(ctx.col(.text), 0.06));
            const es: f32 = if (hb.hovered) 23 else 20;
            d.text(dl, fam.get(.regular), es, er.x + 19 - es / 2, er.y + 18 - es * 0.6, d.Rgba.white, e);
            if (hb.clicked) {
                ctx.act(.{ .react = .{ .id = id, .emoji = types.Reaction.init(e) } });
                return close(ctx);
            }
        }
        yy += quick_h;
    }
    // Os itens, as cores e as contas: numa região que rola quando o menu não cabe.
    var idl = dl;
    if (scrolls) {
        idl = d.beginRegion(ctx, "##menu-items", .{ .x = r.x, .y = yy, .w = r.w, .h = r.bottom() - 6 - yy }, 0);
        track(idl);
        ctx.dl = idl;
        yy = c.ImGui_GetCursorScreenPos().y;
    }
    var picked: ?u8 = null;
    // O que o mouse fez nas linhas de cima, para o submenu (ui/submenu.zig `passo`), e onde
    // ficou a linha de cada grupo.
    var sobre: submenu.Sobre = .nada;
    var clicou: Grupo = .nenhum;
    var linhas_grupo: [@typeInfo(Grupo).@"enum".field_names.len]?d.Rect = @splat(null);
    // A caminho do submenu, as linhas por onde o mouse passa não acendem.
    const quieta = grouped and sub.mirando(ctx.now_ms);
    for (rows[0..nrows], 0..) |ln, i| {
        if (ln.sep) {
            d.line(idl, r.x + 10, yy + 4, r.right() - 10, yy + 4, ctx.col(.border), 1);
            yy += 9;
        }
        const ir: d.Rect = .{ .x = r.x + 6, .y = yy, .w = r.w - 12, .h = row_h - 2 };
        if (ln.ehGrupo()) {
            const hb = grupoRow(ctx, idl, ln.grupo, items[0..n], ir, i, sub.aberto == ln.grupo, quieta);
            if (hb.hovered) sobre = .{ .grupo = ln.grupo };
            if (hb.clicked) clicou = ln.grupo;
            linhas_grupo[@intFromEnum(ln.grupo)] = ir;
            yy += row_h;
            continue;
        }
        const it = items[ln.item];
        if (isVolume(kind, it)) {
            volumeRow(ctx, idl, .{ .x = r.x + 6, .y = yy, .w = r.w - 12, .h = volume_row_h - 2 }, id, it);
            yy += volume_row_h;
            continue;
        }
        const hb = itemRow(ctx, idl, kind, it, ir, i, quieta);
        if (hb.hovered) sobre = .item;
        // A escolha roda depois de fechar a região (ela pode abrir outro popup).
        if (hb.clicked) {
            picked = it.id;
            break;
        }
        yy += row_h;
    }
    var chosen_account = false;
    if (picked == null) {
        if (colors_h > 0) guildColors(ctx, idl, id, r, yy);
        if (kind == .status and accounts_menu.draw(ctx, idl, r, yy)) chosen_account = true;
    }
    if (scrolls) {
        d.endRegion(ctx, yy + colors_h + acc_h, r.x);
        ctx.dl = dl;
    }
    if (picked) |item| return choose(ctx, kind, id, item, r);
    if (chosen_account) return close(ctx);
    // O submenu do prazo, fora da região que rola (ele é uma janela à parte).
    if (kind == .status and status_menu.drawSub(ctx, r)) close(ctx);
    if (!grouped) return;
    // O submenu aberto: as teclas, o mouse deste quadro e a janela dele, também fora da
    // região que rola.
    // A seta de volta para o menu fecha o submenu (← com ele à direita, → com ele à
    // esquerda); →, Enter e o clique na linha de um grupo abrem.
    const seta_esq = c.ImGui_IsKeyPressed(c.ImGuiKey_LeftArrow);
    const seta_dir = c.ImGui_IsKeyPressed(c.ImGuiKey_RightArrow);
    const volta = switch (submenu.setaQueFecha(sub_lado)) {
        .esquerda => seta_esq,
        .direita => seta_dir,
    };
    if (sub.aberto != .nenhum and volta) {
        sub.fecharTecla();
    } else if (sobre == .grupo and (seta_dir or c.ImGui_IsKeyPressed(c.ImGuiKey_Enter) or c.ImGui_IsKeyPressed(c.ImGuiKey_KeypadEnter))) clicou = sobre.grupo;
    sub.passo(.{
        .agora = ctx.now_ms,
        .mouse = .{ ctx.mouse.x, ctx.mouse.y },
        .sobre = sobre,
        .clicou = clicou,
        .segurando = c.ImGui_IsMouseDown(0),
        .sub = sub_rect,
        .lado = sub_lado,
    });
    if (sub.acordar(ctx.now_ms)) |t| anim.at(t);
    if (sub.aberto == .nenhum) {
        sub_rect = null;
        sub_visto = .nenhum;
        return;
    }
    // O grupo que sumiu do menu (o menu mudou com ele aberto) fecha.
    const linha = linhas_grupo[@intFromEnum(sub.aberto)] orelse {
        sub.fechar();
        sub_rect = null;
        sub_visto = .nenhum;
        return;
    };
    if (drawSub(ctx, kind, id, items[0..n], r, linha)) |escolha| return choose(ctx, kind, id, escolha.item, escolha.r);
}

const row_h: f32 = 32;

/// A linha do volume (o nome em cima, o controle embaixo) é mais alta.
fn isVolume(kind: state.MenuKind, it: Item) bool {
    return kind == .user and it.id == id_volume;
}

/// A altura das linhas, com os separadores.
fn rowsHeight(kind: state.MenuKind, items: []const Item, rows: []const submenu.Linha) f32 {
    var h: f32 = 0;
    for (rows) |ln| {
        if (ln.sep) h += 9;
        h += if (!ln.ehGrupo() and isVolume(kind, items[ln.item])) volume_row_h else row_h;
    }
    return h;
}

fn itemLabel(it: Item) []const u8 {
    return if (it.raw) it.label else i18n.tr(it.label, it.en);
}

/// Uma linha de item, no menu de cima ou no submenu. `quieta`: o mouse está a caminho do
/// submenu e a linha não acende.
fn itemRow(ctx: *d.Ctx, dl: *c.ImDrawList, kind: state.MenuKind, it: Item, ir: d.Rect, hit_id: usize, quieta: bool) d.Hit {
    const hb = d.hit(ctx, hit_id, ir);
    qa.mark(ir, "menu:{s}", .{it.label});
    qa.mark(ir, "menu-has:{s}", .{it.label});
    const lit = hb.hovered and !quieta;
    const base = if (it.danger) ctx.col(.danger) else ctx.col(.accent);
    if (lit) d.rect(dl, ir, base, @max(moldura.raio(ctx, .menu) - 3, 0));
    const tc = if (lit) (if (it.danger) d.Rgba.white else ctx.col(.accent_text)) else if (it.danger) ctx.col(.danger) else ctx.col(.text).mix(ctx.col(.muted), 0.15);
    _ = d.textClipped(dl, ctx.ui.get(.medium), 14, ir.x + 10, d.centerY(ir, 14), tc, itemLabel(it), ir.w - (if (it.on) @as(f32, 40) else 18));
    // Status: o visto no de agora e o submenu do prazo (ui/status_menu.zig).
    if (kind == .status) status_menu.row(ctx, dl, ir, it, hb.hovered, tc);
    if (it.on) {
        // A opção que vale agora: um visto à direita.
        const cx = ir.right() - 18;
        const cy = ir.y + ir.h / 2;
        d.line(dl, cx - 5, cy, cx - 1.5, cy + 4, tc, 2);
        d.line(dl, cx - 1.5, cy + 4, cx + 5.5, cy - 4.5, tc, 2);
        qa.mark(ir, "menu-on:{s}", .{it.label});
    }
    return hb;
}

/// A linha de um grupo: o nome e o ▸. Acesa com o mouse em cima; com o submenu aberto,
/// de leve.
fn grupoRow(ctx: *d.Ctx, dl: *c.ImDrawList, g: Grupo, items: []const Item, ir: d.Rect, hit_id: usize, aberto: bool, quieta: bool) d.Hit {
    const nm = submenu.nome(g);
    const hb = d.hit(ctx, hit_id, ir);
    qa.mark(ir, "menu:{s}", .{nm.pt});
    qa.mark(ir, "menu-grupo:{s}", .{nm.pt});
    if (aberto) qa.mark(ir, "menu-grupo-aberto:{s}", .{nm.pt});
    // O que tem dentro, para o QA conferir sem abrir.
    if (qa.on()) for (items) |it| if (it.grupo == g) qa.mark(ir, "menu-has:{s}", .{it.label});
    const lit = hb.hovered and !quieta;
    const rad = @max(moldura.raio(ctx, .menu) - 3, 0);
    if (lit) d.rect(dl, ir, ctx.col(.accent), rad) else if (aberto) d.rect(dl, ir, ctx.col(.hover), rad);
    const tc = if (lit) ctx.col(.accent_text) else ctx.col(.text).mix(ctx.col(.muted), 0.15);
    _ = d.textClipped(dl, ctx.ui.get(.medium), 14, ir.x + 10, d.centerY(ir, 14), tc, i18n.tr(nm.pt, nm.en), ir.w - 34);
    const cx = ir.right() - 14;
    const cy = ir.y + ir.h / 2;
    c.ImDrawList_AddTriangleFilled(dl, d.v(cx - 3, cy - 4.5), d.v(cx + 3.5, cy), d.v(cx - 3, cy + 4.5), tc.u());
    return hb;
}

// --- Submenu ----------------------------------------------------------------------------
// O submenu aberto (ui/submenu.zig decide quando abre e fecha): uma janela ao lado do menu,
// com as linhas desenhadas como as dele. O clique num item dele roda o mesmo `choose`.

var sub: submenu.Estado = .{};
/// Onde o submenu ficou no quadro anterior (null: fechado) e de que lado da linha do grupo.
var sub_rect: ?d.Rect = null;
var sub_lado: submenu.Lado = .direita;
/// O grupo desenhado no quadro anterior e quando ele apareceu (a entrada curta).
var sub_visto: Grupo = .nenhum;
var sub_t0: i64 = 0;
/// O menu do quadro anterior: um menu novo (ou o mesmo reaberto) começa sem submenu.
var sub_frame: c_int = -10;
var sub_key: u64 = 0;

/// Com os submenus ligados, só os menus longos ganham grupos.
fn agrupa(ctx: *const d.Ctx, kind: state.MenuKind) bool {
    if (!ctx.st.settings.menu_submenus) return false;
    return switch (kind) {
        .message, .user, .channel, .guild => true,
        else => false,
    };
}

fn subComeco(ctx: *d.Ctx) void {
    const f = c.ImGui_GetFrameCount();
    const k = popupKey(ctx.st.popup);
    if (f > sub_frame + 1 or k != sub_key) {
        sub = .{};
        sub_rect = null;
        sub_visto = .nenhum;
    }
    sub_frame = f;
    sub_key = k;
}

/// Há um submenu aberto no menu de agora (o Esc fecha só ele).
pub fn submenuAberto(ctx: *const d.Ctx) bool {
    return ctx.st.popup == .menu and sub.aberto != .nenhum and c.ImGui_GetFrameCount() <= sub_frame + 1 and popupKey(ctx.st.popup) == sub_key;
}

/// Fecha o submenu (pelo teclado) e deixa o menu aberto.
pub fn fecharSubmenu() void {
    sub.fecharTecla();
}

/// O submenu de `sub.aberto` ao lado da `linha` dele no menu `menu_r`. Devolve o item
/// clicado e o retângulo do submenu (de onde abre o que o item abrir).
fn drawSub(ctx: *d.Ctx, kind: state.MenuKind, id: Id, items: []const Item, menu_r: d.Rect, linha: d.Rect) ?struct { item: u8, r: d.Rect } {
    const g = sub.aberto;
    var rows: [32]submenu.Linha = undefined;
    const nr = submenu.doGrupo(items, g, &rows);
    if (nr == 0) {
        sub.fechar();
        sub_rect = null;
        sub_visto = .nenhum;
        return null;
    }
    // Largo o bastante para o rótulo maior (em qualquer idioma), entre 180 e 320.
    const font = ctx.ui.get(.medium);
    var maxw: f32 = 0;
    var tem_on = false;
    for (rows[0..nr]) |ln| {
        const it = items[ln.item];
        maxw = @max(maxw, d.width(font, 14, itemLabel(it)));
        tem_on = tem_on or it.on;
    }
    const sw = std.math.clamp(maxw + 34 + (if (tem_on) @as(f32, 22) else 0), 180, 320);
    const sh = rowsHeight(kind, items, rows[0..nr]) + 12;
    const lg = submenu.lugar(menu_r, linha, sw, sh, ctx.win);
    const r = lg.r;
    sub_rect = r;
    sub_lado = lg.lado;
    if (sub_visto != g) {
        sub_visto = g;
        sub_t0 = ctx.now_ms;
    }
    const dl = beginWindow("##submenu", r);
    defer c.ImGui_End();
    // Por cima do menu, mesmo depois de um clique nele.
    d.windowToFront();
    const saved = ctx.dl;
    defer ctx.dl = saved;
    ctx.dl = dl;
    const v0 = dl.*.VtxBuffer.Size;
    moldura.caixa(ctx, dl, r, .menu);
    const nm = submenu.nome(g);
    qa.mark(r, "popup-submenu", .{});
    qa.mark(r, "submenu:{s}", .{nm.pt});
    var yy = r.y + 6;
    var idl = dl;
    var v1: c_int = 0;
    const scrolls = sh > r.h;
    if (scrolls) {
        idl = d.beginRegion(ctx, "##submenu-items", .{ .x = r.x, .y = yy, .w = r.w, .h = r.bottom() - 6 - yy }, 0);
        track(idl);
        v1 = idl.*.VtxBuffer.Size;
        ctx.dl = idl;
        yy = c.ImGui_GetCursorScreenPos().y;
    }
    var escolha: ?u8 = null;
    for (rows[0..nr], 0..) |ln, i| {
        if (ln.sep) {
            d.line(idl, r.x + 10, yy + 4, r.right() - 10, yy + 4, ctx.col(.border), 1);
            yy += 9;
        }
        const it = items[ln.item];
        if (isVolume(kind, it)) {
            volumeRow(ctx, idl, .{ .x = r.x + 6, .y = yy, .w = r.w - 12, .h = volume_row_h - 2 }, id, it);
            yy += volume_row_h;
            continue;
        }
        const ir: d.Rect = .{ .x = r.x + 6, .y = yy, .w = r.w - 12, .h = row_h - 2 };
        if (itemRow(ctx, idl, kind, it, ir, i, false).clicked) {
            escolha = it.id;
            break;
        }
        yy += row_h;
    }
    if (scrolls) {
        d.endRegion(ctx, yy, r.x);
        ctx.dl = dl;
    }
    // A entrada: aparece deslizando um tico, saindo da linha do grupo.
    const k = anim.g(.popups).since(sub_t0, 90);
    if (k < 1) {
        const dx: f32 = switch (lg.lado) {
            .direita => -6,
            .esquerda => 6,
            .embaixo, .emcima => 0,
        };
        const dy: f32 = switch (lg.lado) {
            .embaixo => -6,
            .emcima => 6,
            .direita, .esquerda => 0,
        };
        const meio_y = linha.y + linha.h / 2;
        const meio_x = std.math.clamp(linha.x + linha.w / 2, r.x, r.right());
        const o = switch (lg.lado) {
            .direita => d.v(r.x, meio_y),
            .esquerda => d.v(r.right(), meio_y),
            .embaixo => d.v(meio_x, r.y),
            .emcima => d.v(meio_x, r.bottom()),
        };
        d.transformVertsXY(dl, v0, o, 0.98 + 0.02 * k, dx * (1 - k), dy * (1 - k), k);
        if (scrolls) d.transformVertsXY(idl, v1, o, 0.98 + 0.02 * k, dx * (1 - k), dy * (1 - k), k);
    }
    if (escolha) |item| return .{ .item = item, .r = r };
    return null;
}

/// Fileira "Cor do servidor": a primeira bolinha volta para a cor de sempre,
/// as outras são a paleta de destaque das configurações.
fn guildColors(ctx: *d.Ctx, dl: *c.ImDrawList, guild: Id, r: d.Rect, y: f32) void {
    const palette = &@import("../app.zig").App.accents;
    const fam = ctx.ui;
    d.line(dl, r.x + 10, y + 4, r.right() - 10, y + 4, ctx.col(.border), 1);
    d.text(dl, fam.get(.semibold), 12, r.x + 16, y + 12, ctx.col(.muted), i18n.tr("Cor do servidor", "Server Color"));
    const cur = guild_color.get(guild);
    const step = (r.w - 24) / @as(f32, @floatFromInt(palette.len + 1));
    for (0..palette.len + 1) |i| {
        const cx = r.x + 12 + step * (@as(f32, @floatFromInt(i)) + 0.5);
        const cy = y + 44;
        const sr: d.Rect = .{ .x = cx - step / 2, .y = cy - 11, .w = step, .h = 22 };
        const hb = d.hit(ctx, 300 + i, sr);
        qa.mark(sr, "guild-color:{d}", .{i});
        const sel = if (i == 0) cur == null else cur == palette[i - 1];
        if (sel or hb.hovered) c.ImDrawList_AddCircleEx(dl, d.v(cx, cy), 10.5, (if (sel) ctx.col(.text) else ctx.col(.muted)).u(), 0, 1.5, 0);
        if (i == 0) {
            // Sem cor própria: anel com um risco.
            c.ImDrawList_AddCircleEx(dl, d.v(cx, cy), 7, ctx.col(.faint).u(), 0, 1.5, 0);
            d.line(dl, cx - 4.5, cy + 4.5, cx + 4.5, cy - 4.5, ctx.col(.faint), 1.5);
            d.tip(ctx, sr, i18n.tr("Cor de sempre", "Default color"), hb.hovered);
        } else d.circle(dl, cx, cy, 7.5, d.Rgba.hex(palette[i - 1]));
        if (hb.clicked) {
            ctx.act(.{ .set_guild_color = .{ .guild = guild, .rgb = if (i == 0) null else palette[i - 1] } });
            return close(ctx);
        }
    }
}

/// "Volume do usuário" no menu: 0 a 200%, com o 100% (o normal) marcado no meio.
/// O mesmo valor e a mesma ação do mixer, então os dois andam juntos. Arrastando, o
/// controle segue o mouse mesmo fora do menu, e soltar não fecha nada: o fundo do
/// popup só fecha com um clique nele. Silenciada, o controle fica apagado e
/// continua mostrando o volume para onde ela volta.
fn volumeRow(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, uid: Id, it: Item) void {
    const fam = ctx.ui;
    qa.mark(r, "menu:{s}", .{it.label});
    const tr: d.Rect = .{ .x = r.x + 12, .y = r.y + 34, .w = r.w - 24, .h = 6 };
    const hr: d.Rect = .{ .x = tr.x - 8, .y = tr.y - 11, .w = tr.w + 16, .h = 28 };
    const hb = d.hit(ctx, 400, hr);
    qa.mark(hr, "menu-volume:{d}", .{uid});
    var vol = ctx.st.volumes.volume(uid);
    if (hb.held) {
        const v = volumeAt(ctx.mouse.x, tr);
        if (v != vol) ctx.act(.{ .set_voice_volume = .{ .user = uid, .volume = v } });
        vol = v;
    }
    const off = vol <= 0.001 or ctx.st.volumes.isMuted(uid);
    _ = d.textClipped(dl, fam.get(.medium), 14, r.x + 10, r.y + 7, ctx.col(.text).mix(ctx.col(.muted), 0.15), i18n.tr(it.label, it.en), r.w - 66);
    var buf: [16]u8 = undefined;
    const pct = volumePct(vol);
    const pt = std.fmt.bufPrint(&buf, "{d}%", .{pct}) catch "";
    const pw = d.width(fam.get(.semibold), 13, pt);
    const pr: d.Rect = .{ .x = r.right() - 10 - pw, .y = r.y + 8, .w = pw, .h = 16 };
    d.text(dl, fam.get(.semibold), 13, pr.x, pr.y, if (off) ctx.col(.faint) else ctx.col(.muted), pt);
    qa.mark(pr, "menu-volume-pct:{d}:{d}", .{ uid, pct });
    const k = std.math.clamp(vol / 2.0, 0, 1);
    d.rect(dl, tr, ctx.col(.overlay).mix(ctx.col(.text), if (hb.hovered or hb.held) 0.16 else 0.11), 3);
    // 100% = sem mudança.
    d.line(dl, tr.x + tr.w / 2, tr.y - 3, tr.x + tr.w / 2, tr.bottom() + 3, ctx.col(.faint), 1);
    d.rect(dl, .{ .x = tr.x, .y = tr.y, .w = tr.w * k, .h = tr.h }, if (off) ctx.col(.faint) else ctx.col(.accent), 3);
    const kr: d.Rect = .{ .x = tr.x + tr.w * k - 5, .y = tr.y - 4, .w = 10, .h = 14 };
    d.shadow(dl, kr, 3, 4, ctx.col(.shadow));
    d.rect(dl, kr, d.Rgba.white, 3);
}

fn copyFmt(ctx: *d.Ctx, comptime fmt: []const u8, args: anytype) void {
    const s = std.fmt.allocPrint(ctx.st.gpa, fmt, args) catch return;
    ctx.act(.{ .copy = s });
}

/// Links de DM usam "@me" no lugar do servidor.
fn guildPart(buf: []u8, guild: Id) []const u8 {
    return if (guild == 0) "@me" else std.fmt.bufPrint(buf, "{d}", .{guild}) catch "@me";
}

fn choose(ctx: *d.Ctx, kind: state.MenuKind, id: Id, item: u8, r: d.Rect) void {
    const st = ctx.st;
    close(ctx);
    // 235…247 no menu de canal e de servidor: configurações do servidor (mover canal,
    // explorar canais), antes dos plugins (200 + i).
    // 237 no menu do servidor: as DMs dos membros (ui/settings_privacidade_discord.zig).
    if (kind == .guild and item == @import("settings_privacidade_discord.zig").id_dms) return @import("settings_privacidade_discord.zig").escolheu(ctx, id);
    if ((kind == .channel or kind == .guild) and item >= 235 and item <= 247) return @import("servidor.zig").escolheuMais(ctx, id, item);
    if (kind == .pet) return @import("mascote_pet.zig").menuChoose(ctx, item);
    if (kind == .tabs) return @import("conjuntos.zig").menuChoose(ctx, item, id);
    if (kind == .autodestruir) {
        _ = @import("autodestruir.zig").choose(ctx, id, item, true, r);
        return;
    }
    // 232 e 233, depois dos 200…231 dos plugins: a mensagem que se apaga sozinha.
    if (kind == .message and @import("autodestruir.zig").choose(ctx, id, item, false, r)) return;
    // 194 e 197: tirar os cartões ou um arquivo da mensagem (ui/extras.zig).
    if (kind == .attach_remove) {
        _ = @import("extras.zig").choose(ctx, id, item, true, r);
        return;
    }
    if (kind == .message and @import("extras.zig").choose(ctx, id, item, false, r)) return;
    // 234: por que alguém vê (ou não) um canal.
    if (kind == .user and item == @import("permissoes_ver.zig").id_menu) return @import("permissoes_ver.zig").abrirMembro(ctx, ctx.st.guild, id);
    if (kind == .plugin_choices) {
        const host = @import("../plugins/host.zig");
        const hit = host.menuEntry(host.appOf(), choice_kind, choice_index) orelse return;
        const i = item -| 100;
        if (i < hit.entry.choices.len) host.menuClick(host.appOf(), choice_kind, choice_index, id, hit.entry.choices[i].value);
        return;
    }
    if (item >= 200) return pluginEntry(ctx, if (kind == .user) .user else .message, item - 200, id, r.x + r.w - 8, r.y + r.h - 70);
    if ((kind == .folder or kind == .folder_pick or kind == .guild) and pastas_ui.choose(ctx, kind, id, item, r)) return;
    if ((kind == .user or kind == .channel or kind == .guild) and locais_menu.choose(ctx, kind, id, if (kind == .user) dmWith(ctx, id) else null, item)) return;
    if (kind != .message and conta_menu.choose(ctx, kind, id, item, r)) return;
    if (kind == .apps) {
        var ab: [max_apps]*const ix.Command = undefined;
        const list = appsOf(ctx, apps_channel, apps_kind, &ab);
        if (item >= 100 and item - 100 < list.len) interact.runMenuCommand(ctx, apps_channel, list[item - 100], id);
        return;
    }
    // 165 no menu do servidor e no de uma pessoa: "Mudar apelido…" (ui/apelido_servidor.zig).
    if ((kind == .guild or kind == .user) and item == @import("apelido_servidor.zig").id_menu) return @import("apelido_servidor.zig").escolheu(ctx, kind, id);
    if (kind == .voice_move and item >= 100) {
        var tb: [20]Id = undefined;
        const list = voiceTargets(ctx, id, &tb);
        const cs = movable(ctx, id) orelse return;
        if (item - 100 < list.len) ctx.act(.{ .move_member = .{ .guild = cs.info.guild, .user = id, .channel = list[item - 100] } });
        return;
    }
    switch (item) {
        1 => ctx.act(.{ .reply = id }),
        2 => ctx.act(.{ .edit_message = id }),
        3 => st.popup = .{ .emoji = .{ .target = id, .x = r.x, .y = r.y } },
        id_super_react => st.popup = .{ .emoji = .{ .target = id, .x = r.x, .y = r.y, .burst = true } },
        id_report => @import("denuncia.zig").open(ctx, id),
        id_read_aloud => ctx.act(.{ .speak_message = if (@import("../platform/fala.zig").ocupado()) 0 else id }),
        15 => @import("reactors.zig").openReactions(ctx, id, 0, r.x, r.y),
        4 => if (!st.selection.empty()) {
            if (selectionText(ctx)) |s| ctx.act(.{ .copy = s });
        } else if (ctx.store.findAny(id)) |f| {
            // Só o texto da própria mensagem, como no Discord: o cartão de um link
            // (título, descrição) não entra.
            if (f.m.msg.content.len > 0) if (ctx.st.gpa.dupe(u8, f.m.msg.content)) |s| ctx.act(.{ .copy = s }) else |_| {};
        },
        5 => if (ctx.store.findAny(id)) |f| {
            var gb: [24]u8 = undefined;
            copyFmt(ctx, "https://discord.com/channels/{s}/{d}/{d}", .{ guildPart(&gb, f.cs.info.guild), f.cs.info.id, id });
        },
        7 => ctx.act(.{ .mark_unread = id }),
        14 => ctx.act(.{ .forward_pick = id }),
        13 => if (ctx.store.findAny(id)) |f| ctx.act(.{ .pin_message = .{ .channel = f.cs.info.id, .id = id, .add = !f.m.msg.pinned } }),
        8, 25, 44, 63 => copyFmt(ctx, "{d}", .{id}),
        10 => ctx.act(if (st.saved.find(id) != null) .{ .unsave_message = id } else .{ .save_message = id }),
        16 => @import("lembretes.zig").open(ctx, id),
        11 => forum.openNewThread(ctx, id),
        12 => if (ctx.store.findAny(id)) |f| ctx.act(.{ .select_channel = f.m.msg.thread }),
        47 => if (ctx.store.channel(id)) |cs| if (cs.info.thread) |t| {
            ctx.act(.{ .join_thread = .{ .thread = id, .join = !t.joined } });
        },
        35, 36, 37 => thread_settings.choose(ctx, id, item),
        // Apagar não tem volta: abre a confirmação no mesmo lugar.
        50 => st.popup = .{ .menu = .{ .kind = .thread_delete, .id = id, .x = r.x, .y = r.y } },
        51 => ctx.act(.{ .delete_thread = id }),
        // Sair também pede confirmação: voltar pode precisar de convite.
        67 => st.popup = .{ .menu = .{ .kind = .guild_leave, .id = id, .x = r.x, .y = r.y } },
        68 => ctx.act(.{ .leave_guild = id }),
        52 => {},
        53 => @import("edit_place.zig").open(ctx, id, true),
        57 => @import("group_dm.zig").open(ctx, id),
        // Sair do grupo pede confirmação: voltar precisa de alguém que adicione.
        58 => st.popup = .{ .menu = .{ .kind = .group_leave, .id = id, .x = r.x, .y = r.y } },
        59 => ctx.act(.{ .social = .{ .leave_group = id } }),
        64 => @import("edit_place.zig").open(ctx, id, false),
        id_server_profile => @import("perfil_servidor.zig").open(ctx, id),
        id_transferir => if (kind == .user and podeTransferir(ctx, id)) @import("servidor_dialogos.zig").abrirTransferir(ctx, ctx.st.guild, id),
        @import("extras.zig").id_apelido => if (kind == .user) @import("extras.zig").abrirApelido(ctx, id),
        56 => @import("invites.zig").openCreate(ctx, id),
        69 => if (@import("invites.zig").channelFor(ctx, id)) |ch| @import("invites.zig").openCreate(ctx, ch),
        // 77 e 78 são do ui/conta_menu.zig (notificações).
        93 => st.popup = .{ .onboarding = .{ .guild = id } },
        94 => st.popup = .{ .server_rules = .{ .guild = id } },
        27 => @import("profile.zig").viewAvatarIn(ctx, ctx.st.guild, id),
        160...166 => @import("moderacao.zig").escolheu(ctx, id, item),
        @import("status_voz.zig").id_menu => @import("status_voz.zig").abrir(ctx, id),
        id_palco => @import("palco.zig").abrir(ctx, id),
        @import("video_chamada.zig").id_assistir, @import("video_chamada.zig").id_parar => @import("video_chamada.zig").escolheu(ctx, id, item),
        @import("eventos.zig").id_menu => if (kind == .guild) @import("eventos.zig").abrirCriar(ctx, id),
        id_palco_convidar, id_palco_plateia => if (palcoOutro(ctx, id)) |po| ctx.act(.{ .voz_eventos = .{ .palco_outro = .{ .req = @import("../core/voz_eventos.zig").novoReq(), .guild = po.guild, .channel = po.channel, .user = id, .suppress = item == id_palco_plateia } } }),
        @import("historicos.zig").id_menu_calls => @import("historicos.zig").abrirCalls(ctx, id),
        id_sempre_notificar => {
            const on = !st.gatilhos.sempreNotifica(id);
            st.gatilhos.marcarSempre(st.gpa, id, on);
            if (on) st.showToast(ctx.now_ms, false, "as DMs e menções de {s} notificam sempre", "DMs and mentions from {s} always notify", .{nomeUsuario(ctx, id)}) else st.showToast(ctx.now_ms, false, "{s} notifica como os outros", "{s} notifies like everyone else", .{nomeUsuario(ctx, id)});
        },
        id_sem_toque => {
            const on = !st.gatilhos.semToque(id);
            st.gatilhos.marcarSemToque(st.gpa, id, on);
            if (on) st.showToast(ctx.now_ms, false, "chamadas de {s} não tocam", "calls from {s} won't ring", .{nomeUsuario(ctx, id)}) else st.showToast(ctx.now_ms, false, "chamadas de {s} tocam de novo", "calls from {s} ring again", .{nomeUsuario(ctx, id)});
        },
        id_criar_gatilho => if (kind == .user) @import("settings_gatilhos.zig").criarDe(ctx, id, 0) else @import("settings_gatilhos.zig").criarDe(ctx, 0, id),
        @import("historicos.zig").id_menu_mensagens => @import("historicos.zig").abrirMensagens(ctx, id),
        170...174 => @import("servidor.zig").escolheu(ctx, id, item),
        54 => if (ctx.store.channel(id)) |cs| if (cs.info.icon) |h| {
            var ub: [192]u8 = undefined;
            att.openOriginal(ctx, w.cdnFull(&ub, .group, id, h), cs.info.name, 1024, 1024);
        },
        65 => if (ctx.store.guild(id)) |g| if (g.icon) |h| {
            var ub: [192]u8 = undefined;
            att.openOriginal(ctx, w.cdnFull(&ub, .guild, id, h), g.name, 1024, 1024);
        },
        66 => if (ctx.store.guild(id)) |g| @import("comp_channels.zig").viewBanner(ctx, g),
        48, 49 => if (ctx.store.channel(id)) |cs| {
            const parent = if (cs.info.thread != null) cs.info.parent orelse id else id;
            st.popup = .{ .threads = .{ .parent = parent, .archived = item == 48 } };
            if (item == 48 and cs.info.thread != null and cs.info.thread.?.private) st.popup.threads.private = true;
        },
        80, 81, 82, 83 => ctx.act(.{ .set_status = @fromBackingInt(@intCast(item - 80)) }),
        84 => st.popup = .{ .profile = .{ .user = id, .x = r.x, .y = r.y - 200 } },
        85 => {
            st.filtros.endFocus(ctx.store);
            st.showToast(ctx.now_ms, false, "modo foco desligado", "focus mode off", .{});
        },
        86, 87, 88, 89 => {
            st.filtros.startFocus(ctx.now_ms, ([_]u32{ 15, 30, 60, 0 })[item - 86]);
            st.showToast(ctx.now_ms, false, "modo foco: só DMs e menções notificam", "focus mode: only DMs and mentions notify", .{});
        },
        90 => {
            st.settings.data_saver = !st.settings.data_saver;
            st.filtros.save = true;
            if (st.settings.data_saver)
                st.showToast(ctx.now_ms, false, "modo economia: imagens só ao clicar", "data saver: images load on click", .{})
            else
                st.showToast(ctx.now_ms, false, "modo economia desligado", "data saver off", .{});
        },
        9 => ctx.act(.{ .delete_message = id }),
        20 => st.popup = .{ .profile = .{ .user = id, .x = r.x, .y = r.y } },
        21 => if (ctx.store.nameIn(st.guild, id)) |name| {
            insertText(st, name, true);
            // Com o ID guardado, dois "Ana" no servidor não se confundem.
            var sb: [136]u8 = undefined;
            var rb: [32]u8 = undefined;
            const auto = @import("autocomplete.zig");
            auto.addToken(std.fmt.bufPrint(&sb, "@{s}", .{name}) catch "", std.fmt.bufPrint(&rb, "<@{d}>", .{id}) catch "");
        },
        22 => ctx.act(.{ .open_dm = id }),
        // Como o botão do mixer: o volume guardado fica, tirar o silêncio volta a ele.
        id_mute_local => ctx.act(.{ .set_voice_mute = .{ .user = id, .mute = !st.volumes.isMuted(id) } }),
        id_gravar_voz => {
            @import("mesa_painel.zig").irParaVozes();
            st.popup = .{ .mesa_som = .{ .x = r.x, .y = r.y } };
        },
        24 => if (ctx.store.user(id)) |u| copyFmt(ctx, "{s}", .{u.name}),
        28 => st.popup = .{ .menu = .{ .kind = .voice_move, .id = id, .x = r.x + r.w - 8, .y = r.y + r.h - 70 } },
        id_apps => if (kind == .message or kind == .user) {
            apps_kind = if (kind == .message) 3 else 2;
            apps_channel = if (kind == .message) (if (ctx.store.findAny(id)) |f| f.cs.info.id else 0) else st.activeChannel() orelse 0;
            st.popup = .{ .menu = .{ .kind = .apps, .id = id, .x = r.x + r.w - 8, .y = r.y + r.h - 70 } };
        },
        29 => if (movable(ctx, id)) |cs| ctx.act(.{ .move_member = .{ .guild = cs.info.guild, .user = id, .channel = null } }),
        40, 60 => ctx.act(.{ .mark_read = id }),
        id_channel_unread => ctx.act(.{ .mark_channel_unread = id }),
        id_dm_read => if (dmWith(ctx, id)) |dm| ctx.act(.{ .mark_read = dm }),
        id_dm_unread => if (dmWith(ctx, id)) |dm| ctx.act(.{ .mark_channel_unread = dm }),
        id_read_all => ctx.act(.mark_all_read),
        id_open_chat => ctx.act(.{ .select_channel = id }),
        id_end_poll => ctx.act(.{ .end_poll = id }),
        id_upload => ctx.act(.pick_files),
        id_new_poll => @import("poll_form.zig").open(ctx, id),
        id_follow => @import("seguir_canal.zig").open(ctx, id),
        id_publish => ctx.act(.{ .crosspost = id }),
        41 => {
            st.tabs.append(st.gpa, id) catch {};
            ctx.act(.{ .focus_tab = st.tabs.items.len - 1 });
        },
        45 => mosaic.openBeside(ctx, id),
        id_pip => ctx.act(.{ .flutuante = .{ .abrir = .{ .conversa = id } } }),
        46 => if (ctx.store.channel(id)) |cs| {
            st.voice_guild = cs.info.guild;
            ctx.act(.leave_voice);
        },
        id_save_as => exportar_ui.saveAsTarget(ctx),
        id_save_downloads => exportar_ui.saveTargetToDownloads(ctx),
        id_caption => exportar_ui.captionTarget(ctx),
        id_export => if (kind == .user) {
            if (dmWith(ctx, id)) |ch| exportar_ui.open(ctx, ch);
        } else exportar_ui.open(ctx, id),
        43 => if (ctx.store.channel(id)) |cs| {
            var gb: [24]u8 = undefined;
            copyFmt(ctx, "https://discord.com/channels/{s}/{d}", .{ guildPart(&gb, cs.info.guild), id });
        },
        else => {},
    }
}

fn nomeUsuario(ctx: *d.Ctx, id: Id) []const u8 {
    return if (ctx.store.user(id)) |u| u.name else "?";
}

/// Coloca texto na caixa de mensagem (no fim), como uma menção ou um emoji.
pub fn insertText(st: *state.State, text: []const u8, mention: bool) void {
    const len = std.mem.indexOfScalar(u8, &st.input, 0) orelse st.input.len;
    var out = st.input[len..];
    var n: usize = 0;
    if (len > 0 and st.input[len - 1] != ' ' and mention) {
        if (out.len > 1) {
            out[0] = ' ';
            n = 1;
        }
    }
    const piece = if (mention) "@" else "";
    for ([_][]const u8{ piece, text, if (mention) " " else "" }) |part| {
        const k = d.utf8Prefix(part, out.len - n - 1).len;
        @memcpy(out[n .. n + k], part[0..k]);
        n += k;
    }
    out[n] = 0;
    st.input_sync = true;
    st.focus_input = true;
}

/// Texto da seleção atual (alocado; quem recebe libera).
pub fn selectionText(ctx: *d.Ctx) ?[]u8 {
    const sel = &ctx.st.selection;
    const cs = ctx.store.channel(sel.channel) orelse return null;
    var ia: ?usize = null;
    var ib: ?usize = null;
    for (cs.messages.items, 0..) |m, i| {
        if (m.msg.id == sel.a_id) ia = i;
        if (m.msg.id == sel.b_id) ib = i;
    }
    var first = ia orelse return null;
    var last = ib orelse return null;
    var o0 = sel.a_off;
    var o1 = sel.b_off;
    if (first > last or (first == last and o0 > o1)) {
        std.mem.swap(usize, &first, &last);
        std.mem.swap(u32, &o0, &o1);
    }
    var out: std.ArrayList(u8) = .empty;
    for (cs.messages.items[first .. last + 1], first..) |*m, i| {
        if (i != first) out.append(ctx.st.gpa, '\n') catch {};
        emb.appendText(ctx, &out, m, if (i == first) o0 else 0, if (i == last) o1 else emb.textLen(m));
    }
    return out.toOwnedSlice(ctx.st.gpa) catch null;
}

// --- Mixer da call ----------------------------------------------------------

/// Uma chave em forma de pílula, ao lado da anterior (`x` anda). true: clicou.
fn dspChip(ctx: *d.Ctx, dl: *c.ImDrawList, x: *f32, y: f32, id: usize, label: []const u8, on: bool, tip: []const u8, comptime mark: []const u8, uid: Id) bool {
    const font = ctx.ui.get(.medium);
    const fs: f32 = 11;
    const tw = d.width(font, fs, label);
    const r: d.Rect = .{ .x = x.*, .y = y, .w = tw + 26, .h = 20 };
    x.* += r.w + 6;
    const hb = d.hit(ctx, id, r);
    qa.mark(r, mark ++ ":{d}", .{uid});
    if (on) qa.mark(r, mark ++ "-on:{d}", .{uid});
    const fill = if (on) ctx.col(.accent) else if (hb.hovered) ctx.col(.hover) else ctx.col(.sidebar).mix(ctx.col(.text), 0.06);
    d.rect(dl, r, fill, 10);
    if (!on) d.border(dl, r, ctx.col(.border), 10, 1);
    // O "ligado" leva um visto; o desligado, uma bolinha vazia.
    const ink = if (on) ctx.col(.accent_text) else ctx.col(.muted);
    const mx = r.x + 10;
    const my = r.y + r.h / 2;
    if (on) {
        d.line(dl, mx - 3.5, my, mx - 1, my + 2.5, ink, 1.6);
        d.line(dl, mx - 1, my + 2.5, mx + 3.5, my - 3, ink, 1.6);
    } else c.ImDrawList_AddCircleEx(dl, d.v(mx, my), 3.5, ink.u(), 0, 1.3, 0);
    d.text(dl, font, fs, r.x + 18, d.centerY(r, fs), ink, label);
    d.tip(ctx, r, tip, hb.hovered);
    return hb.clicked;
}

/// Volume individual de cada pessoa na call. Um "card" flutuante com sliders e o
/// botão de silenciar só aquela pessoa (o volume guardado fica), sem mexer no
/// volume do sistema. Embaixo de cada um, "Tirar ruído" e "Igualar volume" só para
/// aquela pessoa, desligados de começo (net/voice.zig faz o trabalho, e desligados
/// não gastam nada).
fn mixer(ctx: *d.Ctx, x: f32, y: f32) void {
    const vc = ctx.st.voice orelse return;
    const cs = ctx.store.channel(vc) orelse return;
    var count: usize = 0;
    for (cs.voice_members.items) |uid| if (uid != ctx.store.me) {
        count += 1;
    };
    const wd: f32 = 340;
    const header = moldura.cab_h + 6;
    const row: f32 = 68;
    // Sozinho na call: o vazio, com o convite se dá para convidar para este canal.
    const convida = count == 0 and @import("invites.zig").canInvite(ctx, &cs.info);
    const vazio: moldura.Vazio = .{
        .icone = .pessoas,
        .titulo = i18n.tr("Só você por aqui", "It's just you here"),
        .texto = i18n.tr("Quando alguém entrar na call, o volume de cada pessoa aparece aqui.", "When someone joins the call, each person's volume shows up here."),
        .acao = if (convida) .{ .id = 7101, .marca = "voice-mixer-invite", .label = i18n.tr("Convidar pessoas", "Invite people") } else null,
    };
    const max_h = @max(ctx.win.h - 24, 120);
    const fit_rows: usize = @intFromFloat(@max((max_h - header - 12) / row, 1));
    const shown = @min(@min(count, 9), fit_rows);
    const corpo: f32 = if (count == 0) moldura.alturaVazio(ctx, wd, vazio) + 20 else @as(f32, @floatFromInt(shown)) * row + (if (count > shown) @as(f32, 22) else 0) + 8;
    const h: f32 = @min(header + corpo, max_h);
    const r = lugar(ctx, x, y, wd, h, .{});
    const dl = beginWindow("##voice-mixer", r);
    defer c.ImGui_End();
    qa.mark(r, "voice-mixer-card", .{});
    const top = moldura.dialogo(ctx, dl, r, .{
        .icone = .mixer,
        .titulo = i18n.tr("Mixer da call", "Call mixer"),
        .sub = i18n.tr("volume de cada pessoa · 100% = normal", "each person's volume · 100% = normal"),
        .fechar = .{ .id = 7100, .marca = "voice-mixer-close" },
    });
    if (top.fechou) return close(ctx);

    if (count == 0) {
        qa.mark(r, "voice-mixer-alone", .{});
        if (moldura.vazio(ctx, dl, .{ .x = r.x, .y = top.y - 6, .w = r.w, .h = r.bottom() - top.y }, vazio)) {
            close(ctx);
            @import("invites.zig").openCreate(ctx, vc);
        }
        return;
    }

    // Linhas: avatar + nome + slider + porcentagem + botão de mudo.
    var yy = top.y - 8;
    var drawn: usize = 0;
    for (cs.voice_members.items) |uid| {
        if (uid == ctx.store.me) continue;
        if (drawn >= shown) break;
        drawn += 1;
        const u = ctx.store.user(uid) orelse continue;
        const name = ctx.store.nameIn(cs.info.guild, uid) orelse u.name;
        const speaking = ctx.store.isSpeaking(uid, ctx.now_ms);
        const rowr: d.Rect = .{ .x = r.x + 8, .y = yy, .w = r.w - 16, .h = row - 2 };
        if (yy + row > r.bottom()) break;
        const hover = rowr.contains(ctx.mouse.x, ctx.mouse.y);
        if (hover) d.rect(dl, rowr, ctx.col(.hover).alpha(0.8), @min(moldura.raio(ctx, .dialogo) - 4, 10));
        const ax = rowr.x + 22;
        const ay = rowr.y + rowr.h / 2;
        if (speaking) c.ImDrawList_AddCircleEx(dl, d.v(ax, ay), 15.5, ctx.col(.online).u(), 0, 2, 0);
        w.avatarIn(ctx, dl, cs.info.guild, ax, ay, 28, uid, .circle, null, 1);
        _ = d.textClipped(dl, ctx.ui.get(.semibold), 13, rowr.x + 46, rowr.y + 6, ctx.col(.text), name, 104);
        w.markName(rowr, "mixer", uid, name);
        const vf = ctx.store.voiceFlags(uid);
        const vf_text = if (vf.deaf) i18n.tr("surdo pelo servidor", "server deafened") else if (vf.serverMuted()) i18n.tr("mudo pelo servidor", "server muted") else if (vf.self_deaf) i18n.tr("surdo", "deafened") else if (vf.self_mute) i18n.tr("mudo", "muted") else "";
        d.text(dl, ctx.ui.get(.regular), 10, rowr.x + 46, rowr.y + 23, if (speaking) ctx.col(.online) else if (vf.deaf or vf.serverMuted()) ctx.col(.danger) else ctx.col(.faint), if (speaking) i18n.tr("falando", "speaking") else vf_text);

        const vol = ctx.st.volumes.volume(uid);
        const local_mute = ctx.st.volumes.isMuted(uid);
        const off = vol <= 0.001 or local_mute;
        const tr: d.Rect = .{ .x = rowr.x + 158, .y = rowr.y + rowr.h / 2 - 2, .w = 92, .h = 6 };
        // A área do slider acaba antes dos botões de baixo (tirar ruído, igualar volume).
        const hr: d.Rect = .{ .x = tr.x - 6, .y = tr.y - 9, .w = tr.w + 12, .h = 20 };
        const hb = d.hit(ctx, 7200 +% @as(usize, @truncate(uid)), hr);
        qa.mark(hr, "voice-volume:{d}", .{uid});
        if (hb.held) ctx.act(.{ .set_voice_volume = .{ .user = uid, .volume = volumeAt(ctx.mouse.x, tr) } });
        const k = std.math.clamp(vol / 2.0, 0, 1);
        d.rect(dl, tr, ctx.col(.sidebar).mix(ctx.col(.text), 0.1), 3);
        d.line(dl, tr.x + tr.w / 2, tr.y - 2, tr.x + tr.w / 2, tr.y + tr.h + 2, ctx.col(.faint).alpha(0.7), 1);
        d.rect(dl, .{ .x = tr.x, .y = tr.y, .w = tr.w * k, .h = tr.h }, if (off) ctx.col(.faint) else ctx.col(.accent), 3);
        const kx = tr.x + tr.w * k;
        d.rect(dl, .{ .x = kx - 5, .y = tr.y - 4, .w = 10, .h = 14 }, d.Rgba.white, 3);

        var buf: [16]u8 = undefined;
        // O mesmo número do menu da pessoa (volumePct).
        const p = volumePct(vol);
        const pct = std.fmt.bufPrint(&buf, "{d}%", .{p}) catch "";
        d.text(dl, ctx.ui.get(.semibold), 11, tr.right() + 8, tr.y - 4, if (off) ctx.col(.faint) else ctx.col(.muted), pct);
        qa.mark(.{ .x = tr.right() + 8, .y = tr.y - 4, .w = 30, .h = 14 }, "voice-volume-pct:{d}:{d}", .{ uid, p });

        const mr: d.Rect = .{ .x = rowr.right() - 30, .y = rowr.y + 7, .w = 26, .h = 26 };
        const mh = d.hit(ctx, 7300 +% @as(usize, @truncate(uid)), mr);
        qa.mark(mr, "voice-mute:{d}", .{uid});
        if (mh.hovered) d.rect(dl, mr, ctx.col(.hover), 6);
        const ink = if (off) ctx.col(.faint) else ctx.col(.muted).mix(ctx.col(.text), if (mh.hovered) 0.5 else 0.15);
        icons.speaker(dl, mr.x + 13, mr.y + 13, ink.u());
        if (local_mute) {
            d.line(dl, mr.x + 6, mr.y + 20, mr.x + 20, mr.y + 6, ctx.col(.danger), 1.8);
            qa.mark(mr, "voice-muted:{d}", .{uid});
        }
        // O mesmo "Silenciar para mim" do menu da pessoa.
        if (mh.clicked) ctx.act(.{ .set_voice_mute = .{ .user = uid, .mute = !local_mute } });

        // Tirar ruído e igualar volume, só para esta pessoa.
        const dn = ctx.st.volumes.denoiseOn(uid);
        const lv = ctx.st.volumes.levelOn(uid);
        var cx = rowr.x + 46;
        const cy = rowr.y + 44;
        if (dspChip(ctx, dl, &cx, cy, 7400 +% @as(usize, @truncate(uid)), i18n.tr("Tirar ruído", "Remove noise"), dn, i18n.tr("Tira o chiado e o barulho de fundo do som desta pessoa, só aqui. Usa um pouco de CPU enquanto ela fala.", "Removes hiss and background noise from this person's sound, only here. Uses a little CPU while they talk."), "voice-denoise", uid))
            ctx.act(.{ .set_voice_dsp = .{ .user = uid, .denoise = !dn, .level = lv } });
        if (dspChip(ctx, dl, &cx, cy, 7500 +% @as(usize, @truncate(uid)), i18n.tr("Igualar volume", "Even out volume"), lv, i18n.tr("Sobe quem fala baixo e desce quem fala alto, para perto do mesmo volume dos outros.", "Raises a quiet voice and lowers a loud one, close to everyone else's level."), "voice-level", uid))
            ctx.act(.{ .set_voice_dsp = .{ .user = uid, .denoise = dn, .level = !lv } });
        yy += row;
    }
    if (count > shown) {
        var more: [48]u8 = undefined;
        const t = std.fmt.bufPrint(&more, "+{d} {s}", .{ count - shown, i18n.tr("mais", "more") }) catch "";
        d.text(dl, ctx.ui.get(.medium), 11, r.x + moldura.pad, yy + 4, ctx.col(.faint), t);
    }
}
