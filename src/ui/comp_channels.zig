//! `channel-list` e `user-panel`.
//!
//! channel-list:
//!   variant = discord | tree | pills
//!   header  = mostra o nome do servidor no topo (#true)
//! user-panel:
//!   variant = discord | tty
const std = @import("std");
const canal_oculto = @import("../core/canal_oculto.zig");
const video_chamada = @import("video_chamada.zig");
const c = @import("c");
const kdl = @import("../theme/kdl.zig");
const enfeites = @import("enfeites.zig");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const movimento = @import("movimento.zig");
const anim = @import("anim.zig");
const w = @import("widgets.zig");
const arrastar = @import("arrastar_voz.zig");
const mover = @import("canais_mover.zig");
const popup = @import("popup.zig");
const icons = @import("icons.zig");
const i18n = @import("i18n.zig");
const types = @import("../core/types.zig");
const threads = @import("comp_threads.zig");
const ev = @import("../core/event.zig");
const voz = @import("../core/voz.zig");
const dm_requests = @import("dm_requests.zig");
const devices = @import("device_menu.zig");
const voice_timer = @import("voice_timer.zig");
const parts = @import("parts.zig");
const locais = @import("../core/locais.zig");
const conta = @import("../core/conta.zig");
const dm_order = @import("../core/dm_order.zig");
const canais_lista = @import("../core/canais_lista.zig");
const plataformas = @import("plataformas.zig");
const palco_ui = @import("palco.zig");
const eventos_ui = @import("eventos.zig");
const efeitos_ui = @import("efeitos_voz.zig");
const realce_mod = @import("realce.zig");
const Id = types.Id;

const Variant = enum { discord, tree, pills };

/// Rolagem da lista no quadro anterior: o banner sobe junto com ela.
var banner_scroll: f32 = 0;

// --- O fundo da escolhida que desliza (ui/realce.zig) -----------------------------------
// Um por lista: a de canais (e threads) de um servidor e a de DMs. Com ele valendo, a linha
// escolhida não desenha o fundo dela: o fundo é um só, embaixo das linhas (o canal 0 da
// lista de desenho), e anda até a escolhida nova.

var realce_canais: realce_mod.Realce = .{};
var realce_dms: realce_mod.Realce = .{};
var realce_atual: *realce_mod.Realce = &realce_canais;
/// A lista deste quadro usa o fundo que desliza (ui/comp_threads.zig pergunta também).
pub var desliza: bool = false;
/// O topo do conteúdo da lista deste quadro: o y do realce conta daqui (rolar não o move).
var realce_topo: f32 = 0;

/// O fundo que desliza vale aqui? Não com "Seleção: Esmaece" (Configurações → Animações),
/// nem num tema que desenha a linha escolhida do jeito dele (a parte `channel.item:selected`
/// com fundo, borda ou faixa): aí cada linha continua com o fundo dela.
fn usaRealce(ctx: *const d.Ctx, part: ?parts.Part) bool {
    if (ctx.st.settings.anim_selecao != 0) return false;
    if (part) |pt| {
        const l = parts.look(ctx, pt, .{ .selected = true });
        if (l.bg != null or l.border != null or l.bar != null) return false;
    }
    return true;
}

fn realceComeca(dl: *c.ImDrawList, r: *realce_mod.Realce, escopo: u64, sel: Id, topo: f32) void {
    c.ImDrawList_ChannelsSplit(dl, 2);
    c.ImDrawList_ChannelsSetCurrent(dl, 1);
    r.quadro(escopo, sel, @intCast(@max(c.ImGui_GetFrameCount(), 0)));
    realce_atual = r;
    realce_topo = topo;
    desliza = true;
}

/// Desenha o fundo embaixo das linhas, no lugar dele agora, e junta os dois canais.
fn realceTermina(ctx: *d.Ctx, dl: *c.ImDrawList, variant: Variant) void {
    if (!desliza) return;
    desliza = false;
    c.ImDrawList_ChannelsSetCurrent(dl, 0);
    if (realce_atual.passo(anim.on(.navegacao))) |sr| {
        const rr: d.Rect = .{ .x = sr.x, .y = sr.y + realce_topo, .w = sr.w, .h = sr.h };
        switch (variant) {
            .discord => d.rect(dl, rr, ctx.col(.selected), ctx.th.radius),
            .pills => d.rect(dl, rr, ctx.col(.accent), rr.h / 2),
            .tree => d.rect(dl, rr, ctx.col(.accent), 0),
        }
        qa.mark(rr, "selection-slide", .{});
    }
    c.ImDrawList_ChannelsMerge(dl);
}

/// A linha escolhida foi desenhada em `rr`: o fundo vai até ela.
pub fn marcaRealce(rr: d.Rect) void {
    if (desliza) realce_atual.marca(.{ .x = rr.x, .y = rr.y - realce_topo, .w = rr.w, .h = rr.h });
}

/// Quanto do fundo da escolhida está em cima de `rr` (0 a 1): a tinta da linha acompanha.
/// Sem o fundo que desliza, é a linha escolhida ou não.
pub fn cobreRealce(rr: d.Rect, selected: bool) f32 {
    if (!desliza) return if (selected) 1 else 0;
    return realce_atual.cobre(.{ .x = rr.x, .y = rr.y - realce_topo, .w = rr.w, .h = rr.h });
}

/// A cor do nome de uma linha de canal ou de conversa (sem o fundo da escolhida). Não lida:
/// a cor do texto, cheia; lida: apagada, e um pouco mais clara com o mouse em cima (ou na
/// call); silenciada (ou trancada): a mais apagada de todas.
pub fn nameInk(ctx: *const d.Ctx, selected: bool, unread: bool, muted: bool, near: bool) d.Rgba {
    if (selected) return ctx.col(.text);
    if (muted) return ctx.col(.faint);
    if (unread) return ctx.col(.text);
    const read = ctx.col(.muted).mix(ctx.col(.faint), 0.2);
    return if (near) read.mix(ctx.col(.text), 0.55) else read;
}

/// A linha marcada na lista de canais: na tela da call, o canal de voz dela.
fn escolhidaNaLista(ctx: *const d.Ctx) Id {
    if (ctx.st.call_view) if (ctx.st.voice) |v| return v;
    return ctx.st.activeChannel() orelse 0;
}

pub fn channelList(ctx: *d.Ctx, n: *const kdl.Node, r_in: d.Rect) void {
    const variant = std.meta.stringToEnum(Variant, d.pstr(n, "variant", "discord")) orelse .discord;
    const fam = ctx.familyFor(n);
    var r = r_in;
    if (ctx.st.guild == 0) return dmList(ctx, n, fam, variant, r);
    const g = ctx.store.guild(ctx.st.guild) orelse return;
    // Arrastar alguém da call para outro canal de voz (ui/arrastar_voz.zig).
    arrastar.beginList(ctx);
    defer arrastar.endList(ctx);
    // Reordenar canais e categorias arrastando (ui/canais_mover.zig).
    mover.beginList(ctx);
    defer mover.endList(ctx);

    // Banner de verdade: a imagem fica atrás do nome e rola com a lista, como
    // no Discord. O nome continua no lugar, com a lista passando por baixo.
    const header_on = d.pflag(n, "header", true);
    const banner_img = header_on and variant != .tree and g.banner != null and !@import("widgets.zig").no_pics;
    const banner_h: f32 = if (banner_img) @min(@round(r.w * 9 / 16), 170) else 0;
    const banner = !banner_img and variant == .discord and d.pflag(n, "banner", false);
    // Quanto do banner ainda aparece (1 = todo, 0 = a lista já o cobriu).
    var banner_k: f32 = 0;
    if (banner_img) {
        const room = banner_h - 48;
        banner_k = std.math.clamp(1 - banner_scroll / room, 0, 1);
        const by = r.y - banner_scroll;
        if (by + banner_h > r.y) {
            const br: d.Rect = .{ .x = r.x, .y = by, .w = r.w, .h = banner_h };
            c.ImDrawList_PushClipRect(ctx.dl, d.v(r.x, r.y), d.v(r.right(), r.bottom()), true);
            var ub: [160]u8 = undefined;
            const scale = ctx.io.*.DisplayFramebufferScale.x;
            const col = ctx.th.role(g.color).mix(ctx.col(.sidebar), 0.35);
            switch (ctx.images.getStill(@import("widgets.zig").bannerUrl(&ub, g.id, g.banner.?, false), br.w * scale, br.h * scale)) {
                .ready => |t| {
                    @import("embeds.zig").imageCover(ctx.dl, t, br, 1, 0, 0);
                    qa.mark(br, "guild-banner", .{});
                },
                else => d.rect(ctx.dl, br, col, 0),
            }
            // Escurece em cima para o nome se ler em qualquer imagem.
            const ink = d.Rgba.black.col(0.55);
            c.ImDrawList_AddRectFilledMultiColor(ctx.dl, d.v(br.x, br.y), d.v(br.right(), br.y + 64), ink, ink, 0, 0);
            c.ImDrawList_PopClipRect(ctx.dl);
        }
    }
    if (header_on) {
        const hh: f32 = if (variant == .tree) 30 else if (banner) 128 else 48;
        const hr: d.Rect = .{ .x = r.x, .y = r.y, .w = r.w, .h = hh };
        const hb = d.hit(ctx, 1, hr);
        qa.mark(hr, "guild-header", .{});
        // Como no Discord: clicar no nome do servidor abre o menu dele.
        if (hb.right) ctx.popup(.{ .menu = .{ .kind = .guild, .id = g.id, .x = ctx.mouse.x, .y = ctx.mouse.y } });
        if (hb.clicked) ctx.popup(.{ .menu = .{ .kind = .guild, .id = g.id, .x = hr.x + 8, .y = hr.bottom() + 4 } });
        const k = anim.to(anim.id("ghead", @intFromPtr(n)), if (hb.hovered) 1 else 0, 20);
        if (banner) {
            // Banner do servidor: degradê com a cor dele, nome embaixo.
            const col = ctx.th.role(g.color);
            const top = col.mix(ctx.col(.sidebar), 0.25);
            const mid = col.mix(ctx.col(.sidebar), 0.7);
            c.ImDrawList_AddRectFilledMultiColor(ctx.dl, d.v(hr.x, hr.y), d.v(hr.right(), hr.bottom()), top.u(), col.mix(ctx.col(.accent), 0.4).mix(ctx.col(.sidebar), 0.3).u(), ctx.col(.sidebar).u(), mid.mix(ctx.col(.sidebar), 0.6).u());
            // Pontinhos decorativos que dão textura ao banner.
            var py = hr.y + 10;
            while (py < hr.bottom() - 30) : (py += 14) {
                var px = hr.x + 10 + @mod(py, 28) / 2;
                while (px < hr.right()) : (px += 14) d.circle(ctx.dl, px, py, 1.1, d.Rgba.white.alpha(0.08));
            }
            d.rect(ctx.dl, hr, ctx.col(.hover).alpha(k), 0);
            d.text(ctx.dl, fam.get(.bold), 17, r.x + 17, hr.bottom() - 33, d.Rgba.black.alpha(0.35), g.name);
            _ = d.textClipped(ctx.dl, fam.get(.bold), 17, r.x + 16, hr.bottom() - 34, d.Rgba.white, g.name, r.w - 56);
            icons.chevron(ctx.dl, r.right() - 24, hr.bottom() - 24, d.Rgba.white.col(0.9), 1);
        } else switch (variant) {
            .tree => {
                var buf: [96]u8 = undefined;
                const t = std.fmt.bufPrint(&buf, "┌ {s}", .{g.name}) catch g.name;
                _ = d.textClipped(ctx.dl, fam.get(.bold), ctx.th.font_size, r.x + 10, d.centerY(hr, ctx.th.font_size), ctx.col(.accent), t, r.w - 20);
            },
            else => {
                d.rect(ctx.dl, hr, ctx.col(.hover).alpha(k), if (variant == .pills) 10 else 0);
                // Sobre a imagem o nome é branco; sem ela, a cor do tema.
                const ink = ctx.col(.text).mix(d.Rgba.white, banner_k);
                _ = d.textClipped(ctx.dl, fam.get(.semibold), 16, r.x + 16, d.centerY(hr, 16), ink, g.name, r.w - 56);
                icons.chevron(ctx.dl, r.right() - 24, hr.y + hh / 2, ink.col(0.9), 1);
                if (variant == .discord) d.line(ctx.dl, r.x, hr.bottom() - 0.5, r.right(), hr.bottom() - 0.5, ctx.col(.border).alpha(1 - banner_k), 1);
            },
        }
        r.y += hh;
        r.h -= hh;
    }

    if (ctx.st.voice != null) r.h -= voiceBarHeight(variant == .tree);
    const dl = d.beginRegion(ctx, "##channels", r, c.ImGuiWindowFlags_NoScrollbar);
    banner_scroll = if (banner_img) c.ImGui_GetScrollY() else 0;
    const o = c.ImGui_GetCursorScreenPos();
    // O banner embaixo do nome abre a imagem; o nome (fora daqui) continua com o
    // menu do servidor. A região da lista fica por cima dele, e o clique é dela.
    if (banner_img) bannerOpen(ctx, dl, g, .{ .x = r.x, .y = o.y, .w = r.w, .h = banner_h - 48 });
    // A lista começa embaixo do banner (o cabeçalho já tirou 48 dele).
    var y = o.y + (if (variant == .tree) @as(f32, 2) else 8) + (if (banner_img) banner_h - 48 else 0);
    const ids = ctx.store.channelsOf(g.id);
    // Fora da tela só conta a altura (servidor com centenas de canais).
    const vis_top = r.y - 64;
    const vis_bottom = r.bottom() + 64;
    var collapsed_cat = false;
    var cat_id: Id = 0;
    const open_parent = threads.openParent(ctx);
    // "Eventos" no topo, com quantos estão marcados (ui/eventos.zig).
    if (eventos_ui.temEntrada(ctx, g.id)) y = eventos_ui.entrada(ctx, dl, r, y, variant == .tree);
    const y_top = y;
    const active = ctx.st.activeChannel();
    // O fundo da escolhida que desliza: de um servidor para outro, ele pula.
    if (usaRealce(ctx, .channel_item)) realceComeca(dl, &realce_canais, g.id, escolhidaNaLista(ctx), o.y);
    // Passou do que aparece e nada mudou desde o último quadro inteiro: a altura
    // total já é conhecida. Sem isso, cada quadro consulta os canais que nem
    // estão na tela (são centenas num servidor grande).
    // "Esconder canais silenciados" (core/locais.zig): o canal silenciado sem menção não
    // lida sai da lista, e a categoria silenciada sai junto quando nenhum canal dela ficou.
    const hide_on = ctx.st.locais.hidesMuted(g.id);
    // "Explorar canais": no modo de escolha, só o que a pessoa escolheu aparece.
    const gs_escolha = ctx.st.conta.settings(g.id);
    const escolha = canais_lista.modoEscolha(gs_escolha);
    const height_key: ListKey = .{ .node = n, .guild = g.id, .rev = ctx.store.rev, .threads = ctx.store.threads_rev, .collapsed = ctx.st.collapsed.count(), .active = active orelse 0, .voice = ctx.st.voice orelse 0, .theme = ctx.st.theme_gen, .hide = hide_on, .muted = if (hide_on) ctx.st.muted_channels.count() +% ctx.st.filtros.mentions.count() else 0, .escolha = escolhaKey(gs_escolha), .ve = ctx.store.ve.rev };
    const known_h: ?f32 = if (std.meta.eql(list_key, height_key)) list_h else null;
    for (ids, 0..) |id, idx| {
        if (known_h) |h| if (y > vis_bottom) {
            y = y_top + h;
            break;
        };
        const cs = ctx.store.channel(id) orelse continue;
        const ch = &cs.info;
        if (ch.kind == .category) {
            cat_id = id;
            collapsed_cat = ctx.st.collapsed.contains(id);
            // A categoria escondida pelo Discord só com um canal oculto à vista dentro.
            if (ch.hidden and !categoriaOcultaAparece(ctx, ids, idx, ch)) continue;
            if (hide_on and hiddenCategory(ctx, ids, idx, ch, active, open_parent)) continue;
            if (escolha and categoriaFora(ctx, gs_escolha, ids, idx, ch, active, open_parent)) continue;
            const cat_h: f32 = if (variant == .tree) 30 else 40;
            if (y + cat_h < vis_top or y > vis_bottom) {
                y += cat_h;
                continue;
            }
            y = category(ctx, dl, fam, variant, ch, idx, r, y, collapsed_cat);
            continue;
        }
        const selected = active == id;
        const in_voice = ctx.st.voice == id;
        // Thread aberta dentro de uma categoria recolhida: o pai fica à vista.
        if (collapsed_cat and !selected and !in_voice and open_parent != id) continue;
        // Canal de voz escondido pelo Discord: só com a opção ligada e gente dentro, ou o da
        // nossa call (alguém nos moveu para ele).
        if (!canal_oculto.aparece(ch.hidden, ctx.st.settings.show_hidden_channels, cs.voice_members.items.len, in_voice)) continue;
        if (hide_on and hiddenChannel(ctx, ch, active, open_parent)) continue;
        if (escolha and canalFora(ctx, gs_escolha, ch, active, open_parent)) continue;
        const row_h = rowHeight(ctx, variant, cs);
        if (y + row_h < vis_top or y > vis_bottom) {
            y += row_h;
        } else {
            const last = idx + 1 >= ids.len or (ctx.store.channel(ids[idx + 1]) orelse cs).info.kind == .category;
            y = row(ctx, dl, fam, variant, cs, idx, r, y, last);
        }
        // As threads ativas logo abaixo do pai. Cada canal custa uma busca no
        // índice; só as que aparecem são desenhadas.
        y = threads.rows(ctx, dl, fam, switch (variant) {
            .discord => .discord,
            .tree => .tree,
            .pills => .pills,
        }, ch, r, y, vis_top, vis_bottom, collapsed_cat, open_parent);
    }
    if (known_h == null) {
        list_key = height_key;
        list_h = y - y_top;
    }
    mover.fimDaLista(ctx, dl, y, r);
    realceTermina(ctx, dl, variant);
    d.endRegion(ctx, y + 12, r.x);
}

fn bannerOpen(ctx: *d.Ctx, dl: *c.ImDrawList, g: *const types.Guild, br: d.Rect) void {
    const hb = d.hit(ctx, 7, br);
    qa.mark(br, "guild-banner-open", .{});
    if (hb.right) ctx.popup(.{ .menu = .{ .kind = .guild, .id = g.id, .x = ctx.mouse.x, .y = ctx.mouse.y } });
    if (hb.clicked) viewBanner(ctx, g);
    const k = anim.to(anim.id("gbanner", 0), if (hb.hovered) 1 else 0, 22);
    if (k < 0.01) return;
    d.rect(dl, br, d.Rgba.black.alpha(0.14 * k), 0);
    // O canto mostra que dá para abrir.
    const bx = br.right() - 22;
    const by = br.bottom() - 22;
    d.circle(dl, bx, by, 14, d.Rgba.black.alpha(0.55 * k));
    icons.expand(dl, bx, by, d.Rgba.white.alpha(k).u());
    d.tip(ctx, .{ .x = bx - 14, .y = by - 14, .w = 28, .h = 28 }, i18n.tr("Ver banner", "View banner"), hb.hovered);
}

/// O banner do servidor no visualizador, em tamanho cheio.
pub fn viewBanner(ctx: *d.Ctx, g: *const types.Guild) void {
    const hash = g.banner orelse return;
    var ub: [192]u8 = undefined;
    @import("attachments.zig").openOriginal(ctx, w.bannerFull(&ub, g.id, hash), g.name, 960, 540);
}

/// O que muda a altura da lista de canais.
const ListKey = struct { node: ?*const kdl.Node = null, guild: Id = 0, rev: u32 = 0, threads: u32 = 0, collapsed: u32 = 0, active: Id = 0, voice: Id = 0, theme: u32 = 0, hide: bool = false, muted: u32 = 0, escolha: u64 = 0, ve: u32 = 0 };

/// "Explorar canais" (core/canais_lista.zig): no modo de escolha, o que a pessoa
/// escolheu (para a altura guardada da lista mudar junto).
fn escolhaKey(gs: ?*const conta.GuildSettings) u64 {
    if (!canais_lista.modoEscolha(gs)) return 0;
    var h = std.hash.Wyhash.init(gs.?.flags);
    for (gs.?.overrides) |o| if (o.flags & canais_lista.opt_in_enabled != 0) h.update(std.mem.asBytes(&o.channel));
    return h.final() | 1;
}

/// No modo de escolha, a categoria some quando não foi escolhida e nenhum canal dela ficou.
fn categoriaFora(ctx: *const d.Ctx, gs: ?*const conta.GuildSettings, ids: []const Id, idx: usize, cat: *const types.Channel, active: ?Id, open_parent: Id) bool {
    if (canais_lista.seguido(gs, cat.id, 0, true)) return false;
    for (ids[idx + 1 ..]) |cid| {
        const cs = ctx.store.channel(cid) orelse continue;
        if (cs.info.kind == .category) break;
        if (cs.info.parent != cat.id) continue;
        if (!canalFora(ctx, gs, &cs.info, active, open_parent)) return false;
    }
    return true;
}

/// No modo de escolha, o canal não escolhido some (o aberto, o da call e o pai da thread
/// aberta ficam).
fn canalFora(ctx: *const d.Ctx, gs: ?*const conta.GuildSettings, ch: *const types.Channel, active: ?Id, open_parent: Id) bool {
    const keep = active == ch.id or ctx.st.voice == ch.id or open_parent == ch.id;
    return !canais_lista.listado(gs, ch.id, ch.parent orelse 0, false, keep);
}

/// O canal conta como silenciado para "Esconder canais silenciados": com o servidor
/// inteiro silenciado, só o que foi silenciado no canal ou na categoria.
fn mutedForHiding(ctx: *const d.Ctx, ch: *const types.Channel) bool {
    const listed = ctx.st.muted_channels.contains(ch.id);
    if (!listed) return false;
    const gs = ctx.st.conta.settings(ch.guild) orelse return true;
    const now = ctx.now_ms;
    const own = if (gs.override(ch.id)) |o| conta.mutedAt(o.muted, o.mute_end_ms, now) else false;
    const cat = if (ch.parent) |p| (if (gs.override(p)) |o| conta.mutedAt(o.muted, o.mute_end_ms, now) else false) else false;
    return locais.mutedForHiding(listed, conta.mutedAt(gs.muted, gs.mute_end_ms, now), own, cat);
}

/// O canal some: silenciado e sem menção não lida. O aberto, o da call e o pai da
/// thread aberta ficam.
fn hiddenChannel(ctx: *const d.Ctx, ch: *const types.Channel, active: ?Id, open_parent: Id) bool {
    const keep = active == ch.id or ctx.st.voice == ch.id or open_parent == ch.id;
    if (keep) return false;
    return locais.hidesChannel(true, mutedForHiding(ctx, ch), ctx.st.filtros.count(ch.id), keep);
}

/// Uma categoria escondida pelo Discord aparece só com um canal oculto dela à vista.
fn categoriaOcultaAparece(ctx: *const d.Ctx, ids: []const Id, idx: usize, cat: *const types.Channel) bool {
    for (ids[idx + 1 ..]) |cid| {
        const cs = ctx.store.channel(cid) orelse continue;
        if (cs.info.kind == .category) break;
        if (cs.info.parent != cat.id) continue;
        if (canal_oculto.aparece(cs.info.hidden, ctx.st.settings.show_hidden_channels, cs.voice_members.items.len, ctx.st.voice == cid)) return true;
    }
    return false;
}

/// A categoria some quando está silenciada e nenhum canal dela ficou à vista.
fn hiddenCategory(ctx: *const d.Ctx, ids: []const Id, idx: usize, cat: *const types.Channel, active: ?Id, open_parent: Id) bool {
    if (!mutedForHiding(ctx, cat)) return false;
    var any = false;
    for (ids[idx + 1 ..]) |cid| {
        const cs = ctx.store.channel(cid) orelse continue;
        if (cs.info.kind == .category) break;
        if (cs.info.parent != cat.id) continue;
        if (!hiddenChannel(ctx, &cs.info, active, open_parent)) {
            any = true;
            break;
        }
    }
    return locais.hidesCategory(true, true, any);
}
var list_key: ListKey = .{};
var list_h: f32 = 0;

fn category(ctx: *d.Ctx, dl: *c.ImDrawList, fam: *d.Family, variant: Variant, ch: *const types.Channel, idx: usize, r: d.Rect, y_in: f32, collapsed: bool) f32 {
    var y = y_in + (if (variant == .tree) @as(f32, 6) else 14);
    const hr: d.Rect = .{ .x = r.x + 4, .y = y, .w = r.w - 8, .h = if (variant == .tree) 22 else 24 };
    const hb = d.hit(ctx, 100 + idx, hr);
    qa.mark(hr, "category:{d}", .{ch.id});
    mover.press(ctx, ch, hb.hovered);
    mover.categoriaAlvo(ctx, ch, hr, y_in);
    if (hb.clicked and !mover.engoleClique()) ctx.act(.{ .toggle_category = ch.id });
    // Criar canal nela, editar, excluir (ui/servidor.zig); sem nada para fazer, nem abre.
    if (hb.right) ctx.popup(.{ .menu = .{ .kind = .category, .id = ch.id, .x = ctx.mouse.x, .y = ctx.mouse.y } });
    const open = anim.to(anim.id("cat", ch.id), if (collapsed) 0 else 1, 22);
    // A parte `channel.category` do tema (theme/parts.zig), se ele tiver.
    const pst: parts.States = .{ .hover = hb.hovered };
    const cl = parts.look(ctx, .channel_category, pst);
    parts.mark(hr, .channel_category, pst);
    const radius: f32 = if (variant == .tree) 0 else ctx.th.radius;
    _ = parts.fill(ctx, dl, cl, hr, radius);
    parts.border(ctx, dl, cl, hr, radius);
    const col = parts.colorOr(ctx, cl.color, if (hb.hovered) ctx.col(.text).mix(ctx.col(.muted), 0.2) else ctx.col(.faint).mix(ctx.col(.muted), 0.4));
    switch (variant) {
        .tree => {
            var buf: [96]u8 = undefined;
            const t = std.fmt.bufPrint(&buf, "{s} {s}", .{ if (collapsed) "▸" else "▾", ch.name }) catch ch.name;
            d.text(dl, fam.get(parts.weightOr(cl, .bold)), ctx.th.font_size - 1, r.x + 10, d.centerY(hr, ctx.th.font_size - 1), col, t);
        },
        .pills => d.text(dl, fam.get(parts.weightOr(cl, .semibold)), 13, r.x + 18, d.centerY(hr, 13), col, ch.name),
        .discord => {
            icons.chevron(dl, r.x + 12, hr.y + 12, col.u(), open);
            var up: [64]u8 = undefined;
            d.text(dl, fam.get(parts.weightOr(cl, .semibold)), 12, r.x + 20, hr.y + 4, col, d.upper(&up, ch.name));
        },
    }
    y += hr.h + 2;
    return y;
}

/// Altura de uma linha de `row`, sem desenhar.
fn rowHeight(ctx: *d.Ctx, variant: Variant, cs: anytype) f32 {
    var h: f32 = switch (variant) {
        .tree => 24,
        .pills => 40,
        .discord => 34,
    };
    // O tema do palco ao vivo e o status do canal de voz, embaixo do nome (ui/palco.zig).
    const ex = palco_ui.extras(ctx, &cs.info);
    h += @as(f32, @floatFromInt(ex.linhas())) * palco_ui.alturaLinha(variant == .tree);
    if (cs.info.kind == .voice and cs.voice_members.items.len > 0) {
        const member_h: f32 = if (variant == .tree) 20 else 28;
        for (cs.voice_members.items) |uid| {
            if (ctx.store.user(uid) != null) h += member_h;
        }
        h += 4;
    }
    return h;
}

fn row(ctx: *d.Ctx, dl: *c.ImDrawList, fam: *d.Family, variant: Variant, cs: anytype, idx: usize, r: d.Rect, y: f32, last: bool) f32 {
    const ch = &cs.info;
    // Na tela da call, o canal de voz dela fica marcado (e não o de texto da aba).
    // Fora dela, o chat aberto de um canal de voz marca o canal, como o de texto.
    const selected = if (ctx.st.call_view and ctx.st.voice != null) ch.kind == .voice and ctx.st.voice == ch.id else (ch.hasChat() or ch.kind == .forum) and ctx.st.activeChannel() == ch.id;
    const in_voice = ch.kind == .voice and ctx.st.voice == ch.id;
    const row_h: f32 = switch (variant) {
        .tree => 24,
        .pills => 40,
        .discord => 34,
    };
    const inset: f32 = if (variant == .pills) 10 else 8;
    const rr: d.Rect = .{ .x = r.x + inset, .y = y, .w = r.w - inset * 2, .h = row_h - 2 };
    // Canal de voz com o mouse em cima: o balão do chat dele à direita, que abre a
    // conversa sem entrar na call. O botão vem antes da linha, para ganhar o clique.
    const chat_r = chatButtonRect(rr, variant);
    const chat_on = ch.kind == .voice and ctx.store.canAccess(ch) and rr.contains(ctx.mouse.x, ctx.mouse.y);
    const chat_h: d.Hit = if (chat_on) d.hit(ctx, chat_hit_base + idx, chat_r) else no_hit;
    if (chat_on) qa.mark(chat_r, "voice-chat:{d}", .{ch.id});
    if (chat_h.clicked) ctx.act(.{ .select_channel = ch.id });
    var hb = d.hit(ctx, 200 + idx, rr);
    mover.press(ctx, ch, hb.hovered and !chat_h.hovered);
    // Em cima do balão a linha continua acesa (o botão ganhou o mouse).
    if (chat_h.hovered) hb.hovered = true;
    // O balão aparece: o tempo da call vai para a esquerda dele (o balão cobre o selo e
    // os pontinhos, mas não o tempo, que ficava cortado embaixo dele).
    const chat_shown = chat_on and hb.hovered;
    const timer_end: ?f32 = if (chat_shown) chat_r.x - 6 else null;
    qa.mark(rr, "channel:{d}", .{ch.id});
    if (hb.right or chat_h.right) ctx.popup(.{ .menu = .{ .kind = .channel, .id = ch.id, .x = ctx.mouse.x, .y = ctx.mouse.y } });
    if ((hb.clicked or hb.middle) and !chat_h.clicked and !mover.engoleClique()) switch (ch.kind) {
        .text, .forum => ctx.act(.{ .select_channel = ch.id }),
        // Entra (se ainda não está) e abre a tela da call, como no Discord.
        .voice => {
            if (ctx.st.voice != ch.id) ctx.act(.{ .toggle_voice = ch.id });
            ctx.act(.{ .show_call = ch.id });
        },
        .category => {},
    };

    // Com o fundo que desliza, a linha só acende com o mouse (a escolhida não: o fundo dela
    // já está embaixo); a tinta acompanha o quanto o fundo cobre a linha.
    if (selected) marcaRealce(rr);
    const slide = desliza;
    const k = anim.to(anim.id("chan", ch.id), if (selected and !slide) 1 else if (hb.hovered and !(selected and slide)) 0.5 else 0, 24);
    const cov = cobreRealce(rr, selected);
    // Sem permissão para ver (ou entrar, se é de voz): cadeado e apagado;
    // clicar só avisa (app.zig), não vai ao Discord.
    const locked = ch.kind != .category and !ctx.store.canAccess(ch);
    if (locked) {
        qa.mark(rr, "locked:{d}", .{ch.id});
        d.tip(ctx, rr, if (ch.kind == .voice) i18n.tr("Você não pode entrar neste canal", "You can't join this channel") else i18n.tr("Você não tem acesso a este canal", "You don't have access to this channel"), hb.hovered);
    }
    const muted_ch = ctx.st.muted_channels.contains(ch.id) or locked;
    // Canal silenciado não fica aceso (como no Discord); menção continua contando.
    const lit = ch.unread and !muted_ch;
    // Como no Discord: não lido é o nome claro e forte; lido fica apagado (o mouse em cima
    // clareia um pouco) e o silenciado, mais apagado ainda (ui/realce.zig não muda isso).
    const name_col = nameInk(ctx, selected, lit, muted_ch, hb.hovered or in_voice);
    const bright = (selected or lit or hb.hovered or in_voice) and !muted_ch;
    const fs = ctx.th.font_size;
    // Menções e palavras de alerta não lidas (core/filtros.zig).
    const pings = if (selected) 0 else ctx.st.filtros.count(ch.id);
    // O tempo da call, à direita (ui/voice_timer.zig): o nome corta antes dele e,
    // sem lugar nem para o começo do nome, ele não aparece.
    var tb: [96]u8 = undefined;
    const timer = voice_timer.measure(ctx, cs, &tb, if (variant == .tree) fs - 2 else @max(fs - 3, 10));
    // Alguém digitando ali: os pontinhos no fim da linha (o nome encolhe para caber).
    const typing_w = marcasWidth(ctx, cs);
    // As partes do tema (theme/parts.zig): a linha, o sinal de não lida e o selo das menções.
    const pst: parts.States = .{ .hover = hb.hovered, .selected = selected, .unread = lit, .mention = pings > 0, .muted = muted_ch };
    const il = parts.look(ctx, .channel_item, pst);
    const ul = parts.look(ctx, .channel_unread, .{});
    const bl = parts.look(ctx, .channel_badge, .{});
    parts.mark(rr, .channel_item, pst);
    const fade = parts.Fade.begin(dl, il);
    const row_radius: f32 = switch (variant) {
        .discord => ctx.th.radius,
        .pills => rr.h / 2,
        .tree => 0,
    };
    const custom_bg = parts.fill(ctx, dl, il, rr, row_radius);
    const rad = il.radius orelse row_radius;
    const name_ink = parts.colorOr(ctx, il.color, if (variant != .discord) name_col.mix(ctx.col(.accent_text), cov) else name_col);

    switch (variant) {
        .discord => {
            if (!custom_bg and k > 0.01) d.rect(dl, rr, ctx.col(.selected).alpha(k), rad);
            parts.border(ctx, dl, il, rr, row_radius);
            parts.bar(ctx, dl, il, rr, false, row_radius);
            // O # do canal não lido também clareia.
            const ic = if (muted_ch) ctx.col(.faint).alpha(0.8) else if (lit or selected) ctx.col(.muted).mix(ctx.col(.text), 0.45) else ctx.col(.faint).mix(ctx.col(.muted), if (bright) 0.5 else 0.15);
            if (locked) icons.lock(dl, rr.x + 18, rr.y + rr.h / 2 - 2, ic.u()) else switch (ch.kind) {
                .voice => if (ch.stage) palco_ui.icone(dl, rr.x + 18, rr.y + rr.h / 2, ic.u()) else icons.speaker(dl, rr.x + 18, rr.y + rr.h / 2, ic.u()),
                .forum => (if (ch.media) &icons.media else &icons.forum)(dl, rr.x + 18, rr.y + rr.h / 2, ic.u()),
                else => d.text(dl, fam.get(.medium), 20, rr.x + 10, rr.y + 3.5, ic, "#"),
            }
            const nf = fam.get(parts.weightOr(il, if (lit and !selected) .bold else .medium));
            const name_x = rr.x + 34;
            const badge_w: f32 = if (pings > 0) badgeWidth(fam, pings) + 6 else 0;
            const name_w = timerBeside(ctx, dl, timer, rr, r, ch.id, name_x, rr.w - 42 - typing_w, beforeChat(rr.right() - 8 - badge_w - typing_w, timer_end), 30);
            const nw = d.textClipped(dl, nf, fs, name_x, d.centerY(rr, fs), name_ink, ch.name, name_w);
            if (timer != null) qa.mark(.{ .x = name_x, .y = rr.y + 2, .w = nw, .h = rr.h - 4 }, "vt-name:{d}", .{ch.id});
            if (lit and !selected) {
                const ur: d.Rect = .{ .x = r.x, .y = rr.y + 12, .w = 4, .h = 8 };
                d.rectFlags(dl, ur, parts.colorOr(ctx, ul.color, ctx.col(.text)), 4, c.ImDrawFlags_RoundRight);
                parts.mark(ur, .channel_unread, .{});
            }
            if (pings > 0) badge(ctx, dl, fam, rr.right() - 6, rr.y + rr.h / 2, pings, bl);
            _ = marcas(ctx, dl, cs, rr.right() - 6 - badge_w, rr.y + rr.h / 2, hb.hovered);
        },
        .pills => {
            const pr = rr;
            if (!custom_bg and k > 0.01) d.rect(dl, pr, if (selected and !slide) ctx.col(.accent) else ctx.col(.hover), rad);
            parts.border(ctx, dl, il, pr, row_radius);
            parts.bar(ctx, dl, il, pr, false, row_radius);
            const on = selected;
            const ic_bg = ctx.col(.elevated).mix(ctx.col(.accent_text).alpha(0.22), cov);
            d.circle(dl, pr.x + 20, pr.y + pr.h / 2, 13, ic_bg);
            const ink = (if (lit) ctx.col(.muted).mix(ctx.col(.text), 0.45) else ctx.col(.muted)).mix(ctx.col(.accent_text), cov);
            if (locked) icons.lock(dl, pr.x + 20, pr.y + pr.h / 2 - 2, ink.u()) else switch (ch.kind) {
                .voice => if (ch.stage) palco_ui.icone(dl, pr.x + 20, pr.y + pr.h / 2, ink.u()) else icons.speaker(dl, pr.x + 21, pr.y + pr.h / 2, ink.u()),
                .forum => (if (ch.media) &icons.media else &icons.forum)(dl, pr.x + 20, pr.y + pr.h / 2, ink.u()),
                else => {
                    const hw = d.width(fam.get(.bold), 14, "#");
                    d.text(dl, fam.get(.bold), 14, pr.x + 20 - hw / 2, d.centerY(pr, 14), ink, "#");
                },
            }
            const ind: f32 = if (pings > 0) badgeWidth(fam, pings) + 4 else if (lit and !on) 14 else 0;
            const name_w = timerBeside(ctx, dl, timer, pr, r, ch.id, pr.x + 42, pr.w - 60 - typing_w, beforeChat(pr.right() - 14 - ind - typing_w, timer_end), 30);
            const nw = d.textClipped(dl, fam.get(parts.weightOr(il, if (lit and !on) .bold else if (on) .semibold else .medium)), fs - 1, pr.x + 42, d.centerY(pr, fs - 1), name_ink, ch.name, name_w);
            if (timer != null) qa.mark(.{ .x = pr.x + 42, .y = pr.y + 2, .w = nw, .h = pr.h - 4 }, "vt-name:{d}", .{ch.id});
            if (pings > 0) {
                badge(ctx, dl, fam, pr.right() - 8, pr.y + pr.h / 2, pings, bl);
            } else if (lit and !on) {
                d.circle(dl, pr.right() - 14, pr.y + pr.h / 2, 4, parts.colorOr(ctx, ul.color, ctx.col(.accent)));
                parts.mark(.{ .x = pr.right() - 18, .y = pr.y + pr.h / 2 - 4, .w = 8, .h = 8 }, .channel_unread, .{});
            }
            _ = marcas(ctx, dl, cs, pr.right() - 10 - ind, pr.y + pr.h / 2, hb.hovered);
        },
        .tree => {
            if (!custom_bg) {
                if (selected and !slide) d.rect(dl, rr, ctx.col(.accent), rad) else if (hb.hovered and !(selected and slide)) d.rect(dl, rr, ctx.col(.hover), rad);
            }
            parts.border(ctx, dl, il, rr, row_radius);
            parts.bar(ctx, dl, il, rr, false, row_radius);
            var buf: [96]u8 = undefined;
            const branch = if (last) "└" else "├";
            const sigil = if (locked) "×" else if (ch.stage) "◉" else if (ch.kind == .voice) "♪" else if (ch.kind == .forum) "≡" else "#";
            const t = std.fmt.bufPrint(&buf, "{s} {s} {s}", .{ branch, sigil, ch.name }) catch ch.name;
            var pb: [12]u8 = undefined;
            const pt = std.fmt.bufPrint(&pb, "({d})", .{pings}) catch "";
            const ind: f32 = if (pings > 0) d.width(fam.get(.bold), fs - 1, pt) + 6 else if (lit and !selected) 16 else 0;
            const name_w = timerBeside(ctx, dl, timer, rr, r, ch.id, rr.x + 4, rr.w - 24 - typing_w, beforeChat(rr.right() - 6 - ind - typing_w, timer_end), 56);
            const nw = d.textClipped(dl, fam.get(parts.weightOr(il, if (lit or selected) .bold else .regular)), fs - 1, rr.x + 4, d.centerY(rr, fs - 1), name_ink, t, name_w);
            if (timer != null) qa.mark(.{ .x = rr.x + 4, .y = rr.y + 2, .w = nw, .h = rr.h - 4 }, "vt-name:{d}", .{ch.id});
            if (pings > 0) {
                // Sem fundo no estilo texto: a contagem vai na cor do selo.
                const pw = d.width(fam.get(.bold), fs - 1, pt);
                d.text(dl, fam.get(.bold), fs - 1, rr.right() - 6 - pw, d.centerY(rr, fs - 1), parts.colorOr(ctx, bl.bg, ctx.col(.danger)), pt);
                parts.mark(.{ .x = rr.right() - 6 - pw, .y = rr.y, .w = pw, .h = rr.h }, .channel_badge, .{});
            } else if (lit and !selected) {
                d.text(dl, fam.get(.bold), fs - 1, rr.right() - 14, d.centerY(rr, fs - 1), parts.colorOr(ctx, ul.color, ctx.col(.accent)), "●");
                parts.mark(.{ .x = rr.right() - 14, .y = rr.y, .w = 10, .h = rr.h }, .channel_unread, .{});
            }
            _ = marcas(ctx, dl, cs, rr.right() - 4 - ind, rr.y + rr.h / 2, hb.hovered);
        },
    }
    fade.end();
    if (chat_shown) chatButton(ctx, dl, chat_r, chat_h, variant);

    var y2 = y + row_h;
    // Embaixo do nome: "AO VIVO" com o tema do palco (ou o evento acontecendo) e o status.
    const ex = palco_ui.extras(ctx, ch);
    if (ex.linhas() > 0) {
        const ex_x: f32 = switch (variant) {
            .discord => rr.x + 34,
            .pills => rr.x + 42,
            .tree => rr.x + 18,
        };
        y2 = palco_ui.desenharExtras(ctx, dl, ex, ex_x, y2 - 2, rr.right() - 8 - ex_x, variant == .tree, ch.id) + 2;
    }
    if (ch.kind == .voice) {
        for (cs.voice_members.items) |uid| {
            const u = ctx.store.user(uid) orelse continue;
            // O apelido e a foto do perfil do servidor, como no Discord (#19).
            const name = ctx.store.nameIn(ch.guild, uid) orelse u.name;
            const speaking = ctx.store.isSpeaking(uid, ctx.now_ms);
            const vf = ctx.store.voiceFlags(uid);
            // Clicar em quem está na call abre o perfil (botão direito: menu).
            const vr: d.Rect = .{ .x = rr.x + 26, .y = y2, .w = rr.w - 26, .h = if (variant == .tree) 20 else 26 };
            // O selo AO VIVO, à esquerda do mudo e do surdo: de dentro da call, clicar
            // assiste (ui/video_chamada.zig). O clique dele vem antes do da linha.
            const fw = voiceFlagIconsWidth(vf);
            const selo_r: ?d.Rect = if (variant == .tree) null else video_chamada.seloLinha(ctx, uid, vr.right() - 6 - fw - (if (fw > 0) @as(f32, 4) else 0), y2 + 13);
            const selo_h = if (selo_r) |sr| video_chamada.cliqueSelo(ctx, uid, ch.id, sr) else no_hit;
            const vh = d.hit(ctx, @truncate(uid *% 31 +% ch.id), vr);
            // A prévia da transmissão com o mouse no selo (ui/video_chamada.zig).
            if (selo_r) |sr| video_chamada.previaSelo(ctx, uid, ch.id, sr, selo_h.hovered or (vh.hovered and ctx.hovering(sr)));
            qa.mark(vr, "voice-member:{d}:{d}", .{ ch.id, uid });
            if (speaking) qa.mark(vr, "voice-speaking:{d}", .{uid});
            if (vf.muted()) qa.mark(vr, "voice-flagged:{d}", .{uid});
            if (voiceFlagsTip(vf)) |vt| d.tip(ctx, vr, vt, vh.hovered);
            // A parte `channel.voice-member` do tema (theme/parts.zig), se ele tiver.
            const vst: parts.States = .{ .hover = vh.hovered, .speaking = speaking, .self = uid == ctx.store.me };
            const vl = parts.look(ctx, .channel_voice_member, vst);
            parts.mark(vr, .channel_voice_member, vst);
            const v_radius: f32 = if (variant == .tree) 0 else ctx.th.radius;
            if (!parts.fill(ctx, dl, vl, vr, v_radius) and vh.hovered and variant != .tree) d.rect(dl, vr, ctx.col(.hover), vl.radius orelse v_radius);
            // Segurar e arrastar move a pessoa de call (com "Mover membros"); só clicar abre o perfil.
            if (vh.hovered and c.ImGui_IsMouseClicked(0) and popup.movable(ctx, uid) != null) arrastar.press(ctx, uid, ch.guild, ch.id);
            if (vh.clicked and !arrastar.engoleClique()) ctx.popup(.{ .profile = .{ .user = uid, .x = vr.right() + 8, .y = vr.y } });
            if (vh.right) ctx.popup(.{ .menu = .{ .kind = .user, .id = uid, .x = ctx.mouse.x, .y = ctx.mouse.y } });
            switch (variant) {
                .tree => {
                    var buf: [80]u8 = undefined;
                    const t = std.fmt.bufPrint(&buf, "{s}   {s} {s}{s}{s}{s}", .{ if (last) " " else "│", if (speaking) "◉" else "○", name, w.botSuffix(u), voiceFlagsTty(vf), if (vf.self_stream) i18n.tr(" [AO VIVO]", " [LIVE]") else "" }) catch name;
                    d.text(dl, fam.get(parts.weightOr(vl, .regular)), fs - 2, rr.x + 4, y2 + 2, parts.colorOr(ctx, vl.color, if (speaking) ctx.col(.online) else ctx.col(.muted)), t);
                    w.markName(vr, "voice", uid, name);
                    y2 += 20;
                },
                else => {
                    const ax = rr.x + 40;
                    const acy = y2 + 13;
                    if (speaking) movimento.speakingRing(dl, ax, acy, 12.5, 2, ctx.col(.online), movimento.speakingPulse(ctx, uid, 100));
                    w.avatarIn(ctx, dl, ch.guild, ax, acy, 21, uid, .circle, null, 1);
                    var icons_w = voiceFlagIcons(ctx, dl, vf, vr.right() - 6, acy);
                    if (selo_r) |sr| {
                        video_chamada.desenhaSelo(ctx, dl, sr, selo_h.hovered);
                        qa.mark(sr, "voice-live:{d}", .{uid});
                        icons_w = vr.right() - 6 - sr.x + 4;
                    }
                    // Num palco: a mão levantada (ou o convite) ao lado do nome.
                    const mao = ch.stage and vf.hand;
                    const mao_w: f32 = if (mao) 20 else 0;
                    const vn = d.textClipped(dl, fam.get(parts.weightOr(vl, .medium)), 14, ax + 18, acy - 9, parts.colorOr(ctx, vl.color, if (speaking) ctx.col(.text) else ctx.col(.muted)), name, vr.right() - (ax + 18) - icons_w - 6 - mao_w - w.botTagSpace(ctx, u, false));
                    w.markName(vr, "voice", uid, name);
                    const tag_w = w.botTag(ctx, dl, ax + 18 + vn, acy, u, false, 1);
                    if (mao) {
                        const g = @import("emoji_picker.zig").drawable("✋");
                        _ = @import("emoji_picker.zig").drawCentered(dl, ctx.ui.get(.regular), g.slice(), 13, .{ .x = ax + 22 + vn + tag_w, .y = acy - 8, .w = 16, .h = 16 }, d.Rgba.white);
                        qa.mark(vr, "voice-hand:{d}", .{uid});
                    }
                    // Uma reação com emoji que ele mandou na call sobe ao lado do nome.
                    efeitos_ui.aoLado(ctx, dl, uid, ax + 18 + vn + tag_w + mao_w, acy);
                    y2 += 28;
                },
            }
            // A borda por cima: o anel de quem fala e o ◉ do tree encostam na beirada esquerda.
            parts.border(ctx, dl, vl, vr, v_radius);
        }
        if (cs.voice_members.items.len > 0) y2 += 4;
        // Soltar alguém aqui (o canal e quem já está nele).
        arrastar.channelTarget(ctx, dl, ch, .{ .x = rr.x, .y = rr.y, .w = rr.w, .h = @max(rr.h, y2 - rr.y - 2) });
    }
    mover.canalAlvo(ctx, ch, .{ .x = rr.x, .y = rr.y, .w = rr.w, .h = @max(rr.h, y2 - rr.y - 2) });
    return y2;
}

/// Os ids do botão do chat dos canais de voz (um por linha, longe dos 100+ das
/// categorias e dos 200+ das linhas).
const chat_hit_base: usize = 0x5C4A_0000;
const no_hit: d.Hit = .{ .hovered = false, .clicked = false, .held = false, .middle = false, .right = false, .ctrl = false };

/// O balão do chat de um canal de voz, no fim da linha.
fn chatButtonRect(rr: d.Rect, variant: Variant) d.Rect {
    const s: f32 = if (variant == .tree) 18 else 24;
    return .{ .x = rr.right() - s - 4, .y = rr.y + (rr.h - s) / 2, .w = s, .h = s };
}

/// Cobre o que estiver embaixo (o selo das menções, os pontinhos de digitando) com um
/// fundo do tamanho do botão, como o Discord faz com os botões da linha; o tempo da call
/// vai para a esquerda dele (`beforeChat`).
fn chatButton(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, h: d.Hit, variant: Variant) void {
    const ink = if (h.hovered) ctx.col(.text) else ctx.col(.muted);
    if (variant == .tree) {
        d.rect(dl, r, ctx.col(.sidebar), 0);
        const fs = ctx.th.font_size - 1;
        const t = "[#]";
        const fam = ctx.ui;
        d.text(dl, fam.get(.bold), fs, r.right() - d.width(fam.get(.bold), fs, t), d.centerY(r, fs), ink, t);
    } else {
        d.rect(dl, r, if (h.hovered) ctx.col(.hover).mix(ctx.col(.text), 0.08) else ctx.col(.hover), @max(ctx.th.radius - 2, 3));
        icons.message(dl, r.x + r.w / 2, r.y + r.h / 2 - 1, ink.u());
    }
    d.tip(ctx, r, i18n.tr("Abrir chat", "Open Chat"), h.hovered);
}

// --- Digitando na lista -----------------------------------------------------------

/// O fim da linha de uma conversa: os pontinhos de quem digita encostados em `right` e,
/// antes deles, o lápis do rascunho. Devolve a largura dos dois.
fn marcas(ctx: *d.Ctx, dl: *c.ImDrawList, cs: anytype, right: f32, cy: f32, hovered: bool) f32 {
    const tw = typingDots(ctx, dl, cs, right, cy, hovered);
    return tw + draftPencil(ctx, dl, cs.info.id, right - tw, cy, hovered);
}

fn marcasWidth(ctx: *const d.Ctx, cs: anytype) f32 {
    return typingWidth(ctx, cs) + draftWidth(ctx, cs.info.id);
}

// --- Rascunho na lista ------------------------------------------------------------------

/// Largura do lápis do rascunho (com o espaço antes): 0 quando não há.
const draft_space: f32 = 18;

/// A conversa tem texto não enviado guardado (ui/rascunhos.zig) e não é a da caixa agora
/// (essa mostra o próprio texto). É do rascunho por canal, sem opção à parte; a parte
/// `channel.draft` do tema esconde com `opacity=0`.
pub fn draftWidth(ctx: *const d.Ctx, id: Id) f32 {
    if (id == 0 or id == ctx.st.drafts.current or ctx.st.drafts.get(id) == null) return 0;
    if (parts.look(ctx, .channel_draft, .{}).opacity <= 0.01) return 0;
    return draft_space;
}

/// O lápis encostado em `right`, na altura `cy`; com o mouse em cima, a dica. Devolve a
/// largura.
pub fn draftPencil(ctx: *d.Ctx, dl: *c.ImDrawList, id: Id, right: f32, cy: f32, hovered: bool) f32 {
    const dw = draftWidth(ctx, id);
    if (dw == 0) return 0;
    const look = parts.look(ctx, .channel_draft, .{});
    const col = parts.colorOr(ctx, look.color, ctx.col(.muted)).alpha(look.opacity);
    const cx = right - dw / 2 - 1;
    icons.pencil(dl, cx, cy, 0.55, col.u());
    const r: d.Rect = .{ .x = cx - 7, .y = cy - 8, .w = 14, .h = 16 };
    parts.mark(r, .channel_draft, .{});
    qa.mark(r, "row-draft:{d}", .{id});
    if (hovered and ctx.hovering(r)) d.tip(ctx, r, i18n.tr("Rascunho não enviado", "Unsent draft"), true);
    return dw;
}

/// Largura dos pontinhos de "digitando" (com o espaço antes): 0 quando não há.
const typing_space: f32 = 22;

/// Alguém além de nós digita na conversa e os pontinhos aparecem (Configurações → Chat
/// → "Digitando na lista de canais" e a parte `channel.typing` do tema, que esconde com
/// `opacity=0`).
fn typingWidth(ctx: *const d.Ctx, cs: anytype) f32 {
    if (!ctx.st.settings.channel_typing or cs.typing.items.len == 0) return 0;
    if (parts.look(ctx, .channel_typing, .{}).opacity <= 0.01) return 0;
    return typing_space;
}

/// Os três pontinhos encostados em `right`, na altura `cy`. Só quem está na tela anda,
/// a uns 8 quadros por segundo; com "Reduzir movimento" ficam parados e o app só acorda
/// na hora de tirá-los. Com o mouse em cima, quem está digitando. Devolve a largura.
fn typingDots(ctx: *d.Ctx, dl: *c.ImDrawList, cs: anytype, right: f32, cy: f32, hovered: bool) f32 {
    const tw = typingWidth(ctx, cs);
    if (tw == 0) return 0;
    const look = parts.look(ctx, .channel_typing, .{});
    const col = parts.colorOr(ctx, look.color, ctx.col(.muted)).alpha(look.opacity);
    const x = right - tw + 4;
    const r: d.Rect = .{ .x = x - 2, .y = cy - 8, .w = tw - 2, .h = 16 };
    if (!anim.on(.conversa)) {
        // Parados: o app acorda quando o primeiro "digitando" vence (o laço tira e redesenha).
        var until: i64 = std.math.maxInt(i64);
        for (cs.typing.items) |t| until = @min(until, t.until_ms);
        anim.at(until);
        for (0..3) |i| d.circle(dl, x + 2 + @as(f32, @floatFromInt(i)) * 6, cy, 2, col.alpha(0.85));
    } else {
        anim.every(125);
        for (0..3) |i| {
            const phase = @as(f32, @floatFromInt(@mod(ctx.now_ms, 1200))) / 1200.0 * std.math.tau - @as(f32, @floatFromInt(i)) * 0.9;
            const k = (std.math.sin(phase) + 1) / 2;
            d.circle(dl, x + 2 + @as(f32, @floatFromInt(i)) * 6, cy - k * 1.8, 2, col.alpha(0.4 + 0.6 * k));
        }
    }
    parts.mark(r, .channel_typing, .{});
    qa.mark(r, "row-typing:{d}", .{cs.info.id});
    if (hovered and ctx.hovering(r)) {
        var tb: [160]u8 = undefined;
        const n = cs.typing.items.len;
        const first = cs.typing.items[0].user;
        const who = ctx.store.nameIn(cs.info.guild, first) orelse if (ctx.store.user(first)) |u| u.name else i18n.tr("alguém", "someone");
        d.tip(ctx, r, if (n == 1) i18n.fmt(&tb, "{s} está digitando", "{s} is typing", .{d.utf8Prefix(who, 64)}) else i18n.plural(&tb, n, "{d} pessoa digitando", "{d} pessoas digitando", "{d} person typing", "{d} people typing", .{n}), true);
    }
    return tw;
}

/// Onde o tempo da call termina: em `right`, ou antes do balão do chat quando ele aparece
/// (`chat_x`, a borda esquerda dele menos a folga).
fn beforeChat(right: f32, chat_x: ?f32) f32 {
    return if (chat_x) |x| @min(right, x) else right;
}

/// O tempo da call encostado em `right`, se sobrar para o nome pelo menos
/// `min_name` (o começo dele, cortado com "…"). Devolve até onde o nome pode ir.
fn timerBeside(ctx: *d.Ctx, dl: *c.ImDrawList, timer: ?voice_timer.Timer, line: d.Rect, list: d.Rect, id: Id, name_x: f32, name_w: f32, right: f32, min_name: f32) f32 {
    const t = timer orelse return name_w;
    const room = right - t.w - 8 - name_x;
    if (room < min_name) return name_w;
    voice_timer.draw(ctx, dl, t, right, line, list, id);
    return @min(name_w, room);
}

/// Largura do selo de menções de `badgeAt`.
fn badgeWidth(fam: *d.Family, count: u16) f32 {
    var buf: [8]u8 = undefined;
    const t = std.fmt.bufPrint(&buf, "{d}", .{count}) catch "";
    return d.width(fam.get(.bold), 11, t) + 10;
}

/// A largura que `voiceFlagIcons` vai ocupar (sem desenhar).
fn voiceFlagIconsWidth(f: ev.VoiceFlags) f32 {
    var x: f32 = 0;
    if (f.deafened()) x += 22;
    if (f.self_mute or f.serverMuted()) x += 18;
    return x;
}

/// Mudo e surdo de alguém na lista da call; devolve a largura ocupada.
/// Vermelho quando foi o servidor que impôs.
pub fn voiceFlagIcons(ctx: *d.Ctx, dl: *c.ImDrawList, f: ev.VoiceFlags, right: f32, cy: f32) f32 {
    var x = right;
    if (f.deafened()) {
        x -= 11;
        const col = if (f.deaf) ctx.col(.danger) else ctx.col(.faint);
        smallIcon(dl, .headset, x, cy, col);
        x -= 11;
    }
    if (f.self_mute or f.serverMuted()) {
        x -= 9;
        const col = if (f.serverMuted()) ctx.col(.danger) else ctx.col(.faint);
        smallIcon(dl, .mic, x, cy, col);
        x -= 9;
    }
    return right - x;
}

/// Ícone do painel com o risco de "desligado" por cima.
fn smallIcon(dl: *c.ImDrawList, kind: enum { mic, headset }, cx: f32, cy: f32, col: d.Rgba) void {
    switch (kind) {
        .mic => icons.mic(dl, cx, cy, col.u()),
        .headset => icons.headset(dl, cx, cy, col.u()),
    }
    d.line(dl, cx - 8, cy - 8, cx + 8, cy + 8, col, 1.8);
}

pub fn voiceFlagsTty(f: ev.VoiceFlags) []const u8 {
    if (f.deaf) return i18n.tr(" [surdo:srv]", " [deaf:srv]");
    if (f.serverMuted()) return i18n.tr(" [mudo:srv]", " [mute:srv]");
    if (f.self_deaf) return i18n.tr(" [surdo]", " [deaf]");
    if (f.self_mute) return i18n.tr(" [mudo]", " [mute]");
    return "";
}

fn voiceFlagsTip(f: ev.VoiceFlags) ?[]const u8 {
    if (f.deaf) return i18n.tr("Surdo pelo servidor", "Server deafened");
    if (f.serverMuted()) return i18n.tr("Mudo pelo servidor", "Server muted");
    if (f.self_deaf) return i18n.tr("Ensurdeceu", "Deafened");
    if (f.self_mute) return i18n.tr("Mutou o microfone", "Muted");
    return null;
}

// --- Painel do usuário ---------------------------------------------------

/// "🎧 no ar": o status personalizado, se vale agora.
fn customLine(ctx: *d.Ctx, buf: []u8) ?[]const u8 {
    const cs = ctx.st.conta.custom;
    if (!cs.active(ctx.now_ms)) return null;
    if (cs.expires_ms > 0) @import("anim.zig").at(cs.expires_ms);
    if (cs.emoji_name.len > 0 and cs.text.len > 0) return std.fmt.bufPrint(buf, "{s} {s}", .{ d.utf8Prefix(cs.emoji_name, 32), d.utf8Prefix(cs.text, 512) }) catch cs.text;
    return if (cs.text.len > 0) cs.text else cs.emoji_name;
}

/// O mínimo para o nome (e o status) no painel do usuário dos temas de terminal.
const name_min_w: f32 = 116;

/// Largura dos botões da direita no estilo texto: mudo, ensurdecer e o ⚙.
fn ttyButtons(fam: *d.Family, fs: f32, bs: f32, look: devices.Look) f32 {
    return bs + devices.ttyWidth(fam.get(.bold), fs, .mic, look) + devices.ttyWidth(fam.get(.bold), fs, .deaf, look);
}

pub fn userPanel(ctx: *d.Ctx, n: *const kdl.Node, r: d.Rect) void {
    const fam = ctx.familyFor(n);
    const tty = d.is(n, "variant", "tty", "discord");
    const pr = r;
    // Em call: a faixa de voz fica logo acima do painel (a lista de canais
    // deixa esse espaço livre), sem empurrar o nome para fora da tela.
    if (ctx.st.voice) |vc| {
        const vh = voiceBarHeight(tty);
        const vr: d.Rect = .{ .x = r.x, .y = r.y - vh, .w = r.w, .h = vh };
        d.rect(ctx.dl, vr, ctx.col(.sidebar).mix(ctx.col(.rail), 0.35), 0);
        voicePanel(ctx, fam, vr, vc, tty);
    }
    const me = ctx.store.user(ctx.store.me) orelse return;
    var mb: [80]u8 = undefined;
    const modes = modeLine(ctx, &mb);
    if (modes != null) qa.mark(pr, "mode-line", .{});
    // Status personalizado (vale até vencer), no lugar do texto do status; sem
    // ele, a atividade do Rich Presence ocupa o mesmo lugar.
    var cb: [600]u8 = undefined;
    const custom = customLine(ctx, &cb);
    // Os botões da direita: no estilo texto, a largura vem dos rótulos. Com eles
    // inteiros ([mic] [fone]) sobrando pouco para o nome, ficam os curtos ([m] [f]).
    const bs: f32 = if (tty) 22 else 32;
    const btn_fs = ctx.th.font_size - 1;
    const look: devices.Look = if (!tty) .icon else if (pr.w - ttyButtons(fam, btn_fs, bs, .tty) - 16 < name_min_w) .tty_short else .tty;
    if (tty) {
        const btns_w = ttyButtons(fam, btn_fs, bs, look);
        var buf: [256]u8 = undefined;
        const t = if (modes) |ml|
            std.fmt.bufPrint(&buf, "{s} {s} [{s}]", .{ w.statusGlyph(me.status), me.name, ml }) catch ""
        else if (custom) |cl|
            std.fmt.bufPrint(&buf, "{s} {s} · {s}", .{ w.statusGlyph(me.status), me.name, d.utf8Prefix(cl, 100) }) catch ""
        else if (me.activity) |act|
            // A nossa atividade (Rich Presence), como a dos outros na lista.
            std.fmt.bufPrint(&buf, "{s} {s} · {s}", .{ w.statusGlyph(me.status), me.name, d.utf8Prefix(act, 100) }) catch ""
        else
            std.fmt.bufPrint(&buf, "{s} {s}", .{ w.statusGlyph(me.status), me.name }) catch "";
        const tr: d.Rect = .{ .x = pr.x + 4, .y = pr.y + 2, .w = @max(pr.w - btns_w - 16, 20), .h = pr.h - 4 };
        const hb = d.hit(ctx, 1, tr);
        qa.mark(tr, "me", .{});
        if (hb.hovered) d.rect(ctx.dl, tr, ctx.col(.hover), 0);
        if (hb.clicked) ctx.popup(.{ .menu = .{ .kind = .status, .id = me.id, .x = tr.x, .y = tr.y - 190 } });
        if (modes == null and custom == null and me.activity != null) qa.mark(tr, "me-activity", .{});
        _ = d.textClipped(ctx.dl, fam.get(.bold), ctx.th.font_size - 1, pr.x + 10, d.centerY(pr, ctx.th.font_size - 1), w.statusColor(ctx, me.status), t, tr.w - 8);
    } else {
        const card: d.Rect = .{ .x = pr.x + 6, .y = pr.y + pr.h / 2 - 18, .w = pr.w - 108, .h = 36 };
        const hb = d.hit(ctx, 1, card);
        qa.mark(card, "me", .{});
        // Clicar no próprio nome: escolher o status (ou ver o perfil).
        if (hb.clicked) ctx.popup(.{ .menu = .{ .kind = .status, .id = me.id, .x = card.x, .y = card.y - 190 } });
        d.rect(ctx.dl, card, ctx.col(.hover).alpha(anim.to(anim.id("me", 0), if (hb.hovered) 1 else 0, 24)), ctx.th.radius);
        w.avatar(ctx, ctx.dl, card.x + 20, card.y + 18, 32, me.id, .circle, ctx.col(.rail), 1);
        _ = d.textClipped(ctx.dl, fam.get(.semibold), 14, card.x + 44, card.y + 2, ctx.col(.text), me.name, card.w - 48);
        // Foco/economia ligados aparecem no lugar do status (o menu tem como sair).
        if (modes) |ml| {
            _ = d.textClipped(ctx.dl, fam.get(.semibold), 12, card.x + 44, card.y + 19, ctx.col(.accent), ml, card.w - 48);
        } else if (custom) |cl| {
            const cr: d.Rect = .{ .x = card.x + 44, .y = card.y + 19, .w = card.w - 48, .h = 15 };
            _ = d.textClipped(ctx.dl, fam.get(.regular), 12, cr.x, cr.y, ctx.col(.muted), cl, cr.w);
            qa.mark(cr, "me-custom-status", .{});
        } else if (me.activity) |act| {
            // A nossa atividade (Rich Presence) no lugar do status, como a dos outros na lista.
            qa.mark(card, "me-activity", .{});
            _ = d.textClipped(ctx.dl, fam.get(.regular), 12, card.x + 44, card.y + 19, ctx.col(.muted), act, card.w - 48);
        } else {
            const name = switch (me.status) {
                .online => i18n.tr("Online", "Online"),
                .idle => i18n.tr("Ausente", "Idle"),
                .dnd => i18n.tr("Não perturbe", "Do Not Disturb"),
                .offline => i18n.tr("Invisível", "Invisible"),
            };
            // Escolhido por um tempo: até quando (ui/status_menu.zig).
            const until = ctx.st.conta.status_expires_ms;
            var sb: [96]u8 = undefined;
            var ub: [48]u8 = undefined;
            const timed = me.status != .online and until > ctx.now_ms;
            const line = if (timed)
                std.fmt.bufPrint(&sb, "{s} · {s}", .{ name, @import("status_menu.zig").untilText(&ub, until, ctx.now_ms) }) catch name
            else
                name;
            if (timed) qa.mark(card, "me-status-until", .{});
            _ = d.textClipped(ctx.dl, fam.get(.regular), 12, card.x + 44, card.y + 19, ctx.col(.muted), line, card.w - 48);
        }
        if (modes != null) d.tip(ctx, card, i18n.tr("Clique para mudar ou sair", "Click to change or turn off"), hb.hovered);
    }

    // Mudo e ensurdecer (com a setinha do menu de dispositivos) e configurações.
    const gr: d.Rect = .{ .x = pr.right() - 8 - bs, .y = pr.y + pr.h / 2 - bs / 2, .w = bs, .h = bs };
    var bx = gr.x;
    for ([_]devices.Kind{ .deaf, .mic }) |kind| {
        const i: usize = if (kind == .mic) 0 else 1;
        const bw = if (tty) devices.ttyWidth(fam.get(.bold), btn_fs, kind, look) else bs;
        bx -= bw;
        const br: d.Rect = .{ .x = bx, .y = gr.y, .w = bw, .h = bs };
        qa.mark(br, "user-btn:{d}", .{i});
        if (devices.toggle(ctx, ctx.dl, fam.get(.bold), btn_fs, kind, br, look, 10 + i, if (i == 0) "user-btn:0" else "user-btn:1"))
            qa.mark(br, "user-forced:{d}", .{i});
    }
    const hb = d.hit(ctx, 12, gr);
    qa.mark(gr, "user-btn:{d}", .{2});
    var kb: [48]u8 = undefined;
    var tb: [160]u8 = undefined;
    d.tip(ctx, gr, i18n.fmt(&tb, "Configurações  ({s})", "User Settings  ({s})", .{@import("teclas.zig").label(&ctx.st.teclas, .configuracoes, &kb)}), hb.hovered);
    if (hb.clicked) ctx.act(.open_settings);
    const k = anim.to(anim.id("ubtn", 2), if (hb.hovered) 1 else 0, 24);
    const ink = ctx.col(.muted).mix(ctx.col(.text), k);
    if (tty) {
        if (hb.hovered) d.rect(ctx.dl, gr, ctx.col(.hover), 0);
        const gw = d.width(fam.get(.bold), btn_fs, "⚙");
        d.text(ctx.dl, fam.get(.bold), btn_fs, gr.x + bs / 2 - gw / 2, d.centerY(gr, btn_fs), ink, "⚙");
    } else {
        d.rect(ctx.dl, gr, ctx.col(.hover).alpha(k * 1.5), ctx.th.radius);
        icons.gear(ctx.dl, gr.x + bs / 2, gr.y + bs / 2, ink.u());
    }
    // Versão nova esperando: o pontinho fica até atualizar.
    @import("aviso_atualizacao.zig").ponto(ctx, ctx.dl, gr);
}

/// "Foco · 23 min · economia" quando o modo foco ou o de economia estão
/// ligados (null quando nenhum está).
fn modeLine(ctx: *d.Ctx, buf: []u8) ?[]const u8 {
    const f = &ctx.st.filtros;
    const focus = f.focusOn(ctx.now_ms);
    const saver = ctx.st.settings.data_saver;
    if (!focus and !saver) return null;
    var tb: [32]u8 = undefined;
    const left: []const u8 = if (!focus) "" else if (f.focusLeftMin(ctx.now_ms)) |mins| blk: {
        // Acorda na hora de acabar (o relógio só acorda a cada minuto).
        anim.at(f.focus_until);
        break :blk i18n.fmt(&tb, "Foco · {d} min", "Focus · {d} min", .{mins});
    } else i18n.tr("Foco", "Focus");
    const out = if (focus and saver)
        i18n.fmt(buf, "{s} · economia", "{s} · saver", .{left})
    else if (focus) i18n.fmt(buf, "{s}", "{s}", .{left}) else i18n.tr("Modo economia", "Data saver");
    return out;
}

/// Altura da faixa "Voz conectada" (a lista de canais reserva esse espaço).
pub fn voiceBarHeight(tty: bool) f32 {
    return if (tty) 40 else 74;
}

/// O que dizer na última linha da faixa de voz: um problema (em vermelho), se estamos
/// transmitindo agora, ou o falso ensurdecido/mudo calado (`fake`: os outros veem você surdo
/// ou mudo, e nada sai do microfone agora; não é "transmitindo").
const VoiceLine = struct { text: []const u8, tone: enum { danger, on, quiet, fake } };

fn voiceLine(ctx: *d.Ctx, buf: []u8) VoiceLine {
    const f = ctx.store.voiceFlags(ctx.store.me);
    if (f.deaf) return .{ .text = i18n.tr("Surdo pelo servidor: sem som e sem microfone", "Server deafened: no sound and no mic"), .tone = .danger };
    if (f.serverMuted()) return .{ .text = i18n.tr("Mudo pelo servidor: ninguém te ouve", "Server muted: nobody can hear you"), .tone = .danger };
    if (ctx.st.voice_mic_failed) return .{ .text = i18n.tr("Microfone não abriu: clique para ver", "Microphone didn't open: click to check"), .tone = .danger };
    if (ctx.st.voice_out_failed) return .{ .text = i18n.tr("Saída de áudio não abriu: clique para ver", "Audio output didn't open: click to check"), .tone = .danger };
    if (ctx.st.deafened) return .{ .text = i18n.tr("Surdo", "Deafened"), .tone = .quiet };
    if (ctx.st.muted) return .{ .text = i18n.tr("Mudo", "Muted"), .tone = .quiet };
    const speaking = ctx.store.isSpeaking(ctx.store.me, ctx.now_ms);
    if (ctx.st.settings.fake_deafen and ctx.st.fake_deafened) {
        if (speaking) return .{ .text = i18n.tr("Falso surdo · Transmitindo", "Fake deafened · Transmitting"), .tone = .on };
        return .{ .text = i18n.tr("Falso ensurdecido", "Fake Deafen"), .tone = .fake };
    }
    if (ctx.st.settings.fake_deafen and ctx.st.fake_muted) {
        if (speaking) return .{ .text = i18n.tr("Falso mudo · Transmitindo", "Fake muted · Transmitting"), .tone = .on };
        return .{ .text = i18n.tr("Falso mudo", "Fake Mute"), .tone = .fake };
    }
    if (speaking) return .{ .text = i18n.tr("Transmitindo", "Transmitting"), .tone = .on };
    if (ctx.st.settings.voice_ptt) {
        const b = voz.Binding.parse(ctx.st.settings.voice_key.slice());
        if (b == .none) return .{ .text = i18n.tr("Aperte para falar: escolha um atalho", "Push to talk: choose a shortcut"), .tone = .danger };
        var kb: [48]u8 = undefined;
        return .{ .text = i18n.fmt(buf, "Aperte {s} para falar", "Hold {s} to talk", .{bindingName(&kb, b)}), .tone = .quiet };
    }
    return .{ .text = i18n.tr("Detecção de voz", "Voice activity"), .tone = .quiet };
}

/// Nome do atalho para mostrar (a tecla no teclado de quem usa).
pub fn bindingName(buf: []u8, b: voz.Binding) []const u8 {
    return switch (b) {
        .none => "",
        .key => |k| blk: {
            const n = std.mem.span(c.SDL_GetScancodeName(@intCast(k)));
            break :blk if (n.len > 0) n else std.fmt.bufPrint(buf, "#{d}", .{k}) catch "";
        },
        .mouse => |m| switch (m) {
            2 => i18n.tr("botão do meio", "middle button"),
            3 => i18n.tr("botão direito", "right button"),
            else => i18n.fmt(buf, "botão {d} do mouse", "mouse button {d}", .{m}),
        },
    };
}

/// Três barrinhas com a cor da qualidade da call (o ping do heartbeat de voz).
fn signalBars(ctx: *d.Ctx, x: f32, bottom: f32, q: voz.Quality, col: d.Rgba) void {
    const lit: usize = switch (q) {
        .unknown, .bad => 1,
        .fair => 2,
        .good => 3,
    };
    for (0..3) |i| {
        const fi: f32 = @floatFromInt(i);
        const h = 5 + fi * 4;
        d.rect(ctx.dl, .{ .x = x + fi * 5, .y = bottom - h, .w = 3.5, .h = h }, if (i < lit) col else ctx.col(.faint).alpha(0.4), 1);
    }
}

fn voicePanel(ctx: *d.Ctx, fam: *d.Family, r: d.Rect, vc: Id, tty: bool) void {
    const cs = ctx.store.channel(vc) orelse return;
    const g = ctx.store.guild(cs.info.guild);
    const connected = ctx.st.voice_status == .connected;
    const ping = ctx.st.voice_ping_ms;
    const q = voz.qualityOf(ping);
    const qcol = switch (q) {
        .unknown, .good => ctx.col(.online),
        .fair => ctx.col(.idle),
        .bad => ctx.col(.danger),
    };
    var buf: [160]u8 = undefined;
    var lb: [96]u8 = undefined;
    const vl = voiceLine(ctx, &lb);
    const vl_col = switch (vl.tone) {
        .danger => ctx.col(.danger),
        .on => ctx.col(.online),
        .quiet => ctx.col(.muted),
        // A cor do fantasma ligado (ui/device_menu.zig `fakeVoiceButton`).
        .fake => if (ctx.st.fake_muted) ctx.col(.idle) else ctx.col(.accent),
    };
    if (vl.tone == .danger) qa.mark(r, "voice-warning", .{});
    if (vl.tone == .on) qa.mark(r, "voice-transmitting", .{});
    if (vl.tone == .fake) qa.mark(r, "voice-fake", .{});
    if (connected and ping > 0) qa.mark(r, "voice-ping", .{});
    // A última linha leva à página de voz.
    const line_h: f32 = if (tty) 18 else 22;
    // A mesa de som (se ligada em Configurações → Recursos) fica no fim dessa linha, como os
    // botões da segunda fileira do painel do Discord: no alto, ao lado do mixer, ela cortava
    // o "Voz conectada" na coluna de 240. No terminal ela é o [sons] da linha de cima.
    const sons_w: f32 = if (!tty and ctx.st.settings.voice_soundboard) line_h + 2 else 0;
    const fake_w: f32 = if (!tty and ctx.st.settings.fake_deafen) line_h + 2 else 0;
    const right_icons_w = sons_w + fake_w;
    const lr: d.Rect = .{ .x = r.x + 6, .y = r.bottom() - line_h - 1, .w = r.w - 12 - right_icons_w, .h = line_h };
    const lh = d.hitRaw(ctx, lr);
    qa.mark(lr, "voice-line", .{});
    if (lh.clicked) {
        ctx.st.settings.page = .voz;
        ctx.act(.open_settings);
    }
    // Botão direito em qualquer lugar da faixa: microfone e saída de uma vez. No fantasma do
    // falso ensurdecido (o [fd] no terminal) ele é o falso mudo, e na mesa de som tocando ele
    // para os sons, e só: o menu abre no fim, fora deles.
    const rclick_faixa = ctx.hovering(r) and c.ImGui_IsMouseClicked(1) and c.ImGui_IsWindowHovered(c.ImGuiHoveredFlags_RootAndChildWindows);
    var fake_hover = false;
    var sons_hover = false;
    d.tip(ctx, lr, i18n.tr("Configurações de voz · botão direito: dispositivos", "Voice settings · right-click: devices"), lh.hovered);
    if (tty) {
        const fs = ctx.th.font_size - 2;
        const bold = fam.get(.bold);
        const col = if (!connected) ctx.col(.idle) else qcol;
        var pb: [16]u8 = undefined;
        const ps = if (connected and ping > 0) (std.fmt.bufPrint(&pb, " {d}ms", .{ping}) catch "") else "";
        const t = std.fmt.bufPrint(&buf, "♪ {s}{s}", .{ cs.info.name, ps }) catch "♪";
        // [mixer] e [sair] logo depois do nome, cada um medido com a fonte e o tamanho
        // em que é desenhado: a área de clique fica em cima do rótulo em qualquer
        // escala e com qualquer nome. Nome comprido corta, os dois continuam à vista.
        const view_t = i18n.tr("[ver]", "[view]");
        const mix_t = i18n.tr("[mixer]", "[mixer]");
        const leave_t = i18n.tr("[sair]", "[leave]");
        // A mesa de som (ui/mesa_som.zig), se ligada em Configurações → Recursos.
        const board_t: []const u8 = if (ctx.st.settings.voice_soundboard) i18n.tr("[sons]", "[sounds]") else "";
        const fake_t: []const u8 = if (ctx.st.settings.fake_deafen) (if (ctx.st.fake_muted) "[fm]" else "[fd]") else "";
        const sp = d.width(bold, fs, " ");
        const view_w = d.width(bold, fs, view_t);
        const mix_w = d.width(bold, fs, mix_t);
        const leave_w = d.width(bold, fs, leave_t);
        const board_w = if (board_t.len > 0) d.width(bold, fs, board_t) + sp else 0;
        const fake_tw = if (fake_t.len > 0) d.width(bold, fs, fake_t) + sp else 0;
        const x0 = r.x + 10;
        const btns_w = sp * 2 + view_w + sp + mix_w + sp + leave_w + board_w + fake_tw;
        const name_w = d.textClipped(ctx.dl, bold, fs, x0, r.y + 3, col, t, @max(r.right() - 8 - x0 - btns_w, 24));
        const view_x = x0 + name_w + sp * 2;
        const board_x = view_x + view_w + sp;
        const fake_x = board_x + board_w;
        const mix_x = fake_x + fake_tw;
        const leave_x = mix_x + mix_w + sp;
        d.text(ctx.dl, bold, fs, view_x, r.y + 3, if (ctx.st.call_view) ctx.col(.accent) else col, view_t);
        if (board_t.len > 0) {
            // Um som em loop acende o [sons] (o botão direito para tudo).
            const mesa_audio = @import("../net/mesa_audio.zig");
            const tocando = mesa_audio.playingMask().any();
            const em_loop = mesa_audio.loopingMask().any();
            d.text(ctx.dl, bold, fs, board_x, r.y + 3, if (em_loop) ctx.col(.accent) else if (tocando) ctx.col(.online) else col, board_t);
            const board_r: d.Rect = .{ .x = board_x - sp / 2, .y = r.y, .w = board_w, .h = 22 };
            qa.mark(board_r, "voice-soundboard", .{});
            if (em_loop) qa.mark(board_r, "voice-soundboard-loop", .{});
            const bh = d.hitRaw(ctx, board_r);
            sons_hover = tocando and ctx.hovering(board_r);
            if (tocando) {
                anim.every(200);
                d.tip(ctx, board_r, if (em_loop) i18n.tr("Um som repetindo: botão direito para parar", "A sound is looping: right-click to stop") else i18n.tr("Botão direito para parar os sons", "Right-click to stop the sounds"), bh.hovered);
            }
            if (bh.right and tocando) @import("mesa_som.zig").stopAll();
            if (bh.clicked) popup.abrirEm(ctx, .{ .mesa_som = .{ .x = r.x + 4, .y = r.y - 320 } }, board_r);
        }
        if (fake_t.len > 0) {
            const fon = ctx.st.fake_deafened or ctx.st.fake_muted;
            d.text(ctx.dl, bold, fs, fake_x, r.y + 3, if (fon) ctx.col(.accent) else col, fake_t);
            const fake_r: d.Rect = .{ .x = fake_x - sp / 2, .y = r.y, .w = fake_tw, .h = 22 };
            qa.mark(fake_r, "voice-fake-deaf", .{});
            fake_hover = ctx.hovering(fake_r);
            const fh = d.hitRaw(ctx, fake_r);
            if (fh.clicked) ctx.act(.toggle_fake_deafen);
            if (fh.right) ctx.act(.toggle_fake_mute);
        }
        d.text(ctx.dl, bold, fs, mix_x, r.y + 3, col, mix_t);
        d.text(ctx.dl, bold, fs, leave_x, r.y + 3, col, leave_t);
        const view_r: d.Rect = .{ .x = view_x - sp / 2, .y = r.y, .w = view_w + sp, .h = 22 };
        const leave_r: d.Rect = .{ .x = leave_x - sp / 2, .y = r.y, .w = leave_w + sp, .h = 22 };
        const mix_r: d.Rect = .{ .x = mix_x - sp / 2, .y = r.y, .w = mix_w + sp, .h = 22 };
        qa.mark(view_r, "voice-view", .{});
        if (d.hitRaw(ctx, view_r).clicked) ctx.act(.{ .show_call = vc });
        qa.mark(leave_r, "hangup", .{});
        if (d.hitRaw(ctx, leave_r).clicked) ctx.act(.leave_voice);
        qa.mark(mix_r, "voice-mixer", .{});
        if (d.hitRaw(ctx, mix_r).clicked) popup.abrirEm(ctx, .{ .mixer = .{ .x = r.x + 4, .y = r.y - 300 } }, mix_r);
        _ = d.textClipped(ctx.dl, fam.get(.regular), fs, r.x + 10, lr.y + 1, vl_col, vl.text, r.w - 20);
        if (rclick_faixa and !fake_hover and !sons_hover) devices.open(ctx, .both, lr);
        return;
    }
    d.line(ctx.dl, r.x + 8, r.bottom() - 0.5, r.right() - 8, r.bottom() - 0.5, ctx.col(.border), 1);
    // "Voz conectada" e o canal: o botão de ver a call (a grade com cada um no lugar
    // da conversa, ui/call_grid.zig), sem tirar espaço do texto.
    {
        const vr: d.Rect = .{ .x = r.x + 6, .y = r.y + 4, .w = r.w - 94, .h = 40 };
        const vh = d.hitRaw(ctx, vr);
        qa.mark(vr, "voice-view", .{});
        const vk = anim.to(anim.id("voice-view", 0), if (vh.hovered) 1 else 0, 24);
        d.rect(ctx.dl, vr, ctx.col(.hover).alpha(@max(vk * 1.5, if (ctx.st.call_view) @as(f32, 0.6) else 0)), ctx.th.radius);
        d.tip(ctx, vr, i18n.tr("Ver a call", "View call"), vh.hovered);
        if (vh.clicked) ctx.act(.{ .show_call = vc });
    }
    signalBars(ctx, r.x + 14, r.y + 22, q, if (connected) qcol else ctx.col(.idle));
    const status_txt = if (connected) i18n.tr("Voz conectada", "Voice Connected") else i18n.tr("Conectando à call…", "Connecting to the call…");
    _ = d.textClipped(ctx.dl, fam.get(.semibold), 14, r.x + 33, r.y + 7, if (connected) qcol else ctx.col(.idle), status_txt, r.w - 33 - 88);
    if (d.width(fam.get(.semibold), 14, status_txt) > r.w - 33 - 88) qa.mark(.{ .x = r.x + 33, .y = r.y + 7, .w = r.w - 121, .h = 18 }, "voice-status-cut", .{});
    var sb: [160]u8 = undefined;
    const sub = if (g) |x|
        std.fmt.bufPrint(&sb, "{s} / {s}", .{ cs.info.name, x.name }) catch cs.info.name
    else
        cs.info.name;
    _ = d.textClipped(ctx.dl, fam.get(.regular), 12, r.x + 14, r.y + 28, ctx.col(.muted), sub, r.w - 98);

    // A última linha: transmitindo, aperte para falar ou o problema.
    if (lh.hovered) d.rect(ctx.dl, lr, ctx.col(.hover), ctx.th.radius);
    const dot_y = lr.y + line_h / 2;
    if (vl.tone == .quiet or vl.tone == .fake) {
        // Um anel: nada sai do microfone agora (o falso calado também, na cor do fantasma).
        c.ImDrawList_AddCircleEx(ctx.dl, d.v(r.x + 18, dot_y), 3.5, vl_col.alpha(if (vl.tone == .fake) 1 else 0.7).u(), 0, 1.4, 0);
    } else d.circle(ctx.dl, r.x + 18, dot_y, 4, vl_col);
    // O ping fica à direita da mesma linha, na cor da qualidade.
    var ping_w: f32 = 0;
    if (connected and ping > 0) {
        const pt = std.fmt.bufPrint(&buf, "{d} ms", .{ping}) catch "";
        ping_w = d.width(fam.get(.semibold), 12, pt) + 8;
        d.text(ctx.dl, fam.get(.semibold), 12, lr.right() - ping_w, d.centerY(lr, 12), qcol, pt);
        const pr: d.Rect = .{ .x = lr.right() - ping_w, .y = lr.y, .w = ping_w, .h = lr.h };
        d.tip(ctx, pr, switch (q) {
            .good, .unknown => i18n.tr("Conexão boa com o servidor de voz", "Good connection to the voice server"),
            .fair => i18n.tr("Conexão razoável com o servidor de voz", "Fair connection to the voice server"),
            .bad => i18n.tr("Conexão ruim: a voz pode falhar ou atrasar", "Bad connection: voice may drop or lag"),
        }, ctx.hovering(pr));
    }
    _ = d.textClipped(ctx.dl, fam.get(if (vl.tone == .quiet) .regular else .semibold), 12, r.x + 28, d.centerY(lr, 12), vl_col, vl.text, r.w - 40 - ping_w - right_icons_w);

    // Falso ensurdecido (fantasminha) e Mesa de som, no fim da última linha da faixa de voz.
    var rx_btn = lr.right() + 2;
    if (fake_w > 0) {
        const fr: d.Rect = .{ .x = rx_btn, .y = lr.y, .w = line_h, .h = line_h };
        qa.mark(fr, "voice-fake-deaf", .{});
        fake_hover = ctx.hovering(fr);
        devices.fakeVoiceButton(ctx, ctx.dl, fr);
        rx_btn += fake_w;
    }
    if (sons_w > 0) {
        const sr: d.Rect = .{ .x = rx_btn, .y = lr.y, .w = line_h, .h = line_h };
        const sh = d.hitRaw(ctx, sr);
        qa.mark(sr, "voice-soundboard", .{});
        const sk = anim.to(anim.id("voice-soundboard", 0), if (sh.hovered) 1 else 0, 24);
        d.rect(ctx.dl, sr, ctx.col(.hover).alpha(sk * 1.5), ctx.th.radius);
        const mesa_audio = @import("../net/mesa_audio.zig");
        const playing = mesa_audio.playingMask().any();
        // Um som em loop: a última tecla vira o símbolo de repetir, aceso.
        const em_loop = mesa_audio.loopingMask().any();
        const sink = if (playing) ctx.col(.online) else ctx.col(.muted).mix(ctx.col(.text), sk);
        for (0..4) |pi| {
            const qx = sr.x + 4 + @as(f32, @floatFromInt(pi % 2)) * 8;
            const qy = sr.y + 4 + @as(f32, @floatFromInt(pi / 2)) * 8;
            const pad: d.Rect = .{ .x = qx, .y = qy, .w = 6, .h = 6 };
            if (em_loop and pi == 3) {
                icons.repetir(ctx.dl, qx + 3, qy + 3, 3.4, ctx.col(.accent).u());
            } else if (playing and pi == 0) d.rect(ctx.dl, pad, sink, 1.5) else d.border(ctx.dl, pad, sink, 1.5, 1.3);
        }
        if (em_loop) qa.mark(sr, "voice-soundboard-loop", .{});
        if (playing) anim.every(200);
        const dica = if (em_loop)
            i18n.tr("Mesa de som: um som repetindo (botão direito para parar)", "Soundboard: a sound is looping (right-click to stop)")
        else if (playing)
            i18n.tr("Mesa de som (botão direito para parar os sons)", "Soundboard (right-click to stop the sounds)")
        else
            i18n.tr("Mesa de som", "Soundboard");
        d.tip(ctx, sr, dica, sh.hovered);
        sons_hover = playing and ctx.hovering(sr);
        if (sh.right and playing) @import("mesa_som.zig").stopAll();
        if (sh.clicked) popup.abrirEm(ctx, .{ .mesa_som = .{ .x = r.x + 4, .y = r.y - 320 } }, sr);
    }
    if (rclick_faixa and !fake_hover and !sons_hover) devices.open(ctx, .both, lr);
    // Mixer: três faders.
    const mr: d.Rect = .{ .x = r.right() - 80, .y = r.y + 9, .w = 32, .h = 32 };
    const mh = d.hitRaw(ctx, mr);
    qa.mark(mr, "voice-mixer", .{});
    const mk = anim.to(anim.id("voice-mixer", 0), if (mh.hovered) 1 else 0, 24);
    d.rect(ctx.dl, mr, ctx.col(.hover).alpha(mk * 1.5), ctx.th.radius);
    const mx = mr.x + 16;
    const my = mr.y + 16;
    const mink = ctx.col(.muted).mix(ctx.col(.text), mk);
    for (0..3) |i| {
        const yy = my - 7 + @as(f32, @floatFromInt(i)) * 7;
        d.line(ctx.dl, mx - 7, yy, mx + 7, yy, mink.alpha(0.6), 1.3);
        const kx = mx - 7 + @as(f32, @floatFromInt((i * 5) % 14));
        c.ImDrawList_AddCircleEx(ctx.dl, d.v(kx, yy), 2.2, mink.u(), 0, 1.2, 0);
    }
    d.tip(ctx, mr, i18n.tr("Mixer da call", "Call mixer"), mh.hovered);
    if (mh.clicked) popup.abrirEm(ctx, .{ .mixer = .{ .x = r.x + 4, .y = r.y - 300 } }, mr);

    const br: d.Rect = .{ .x = r.right() - 44, .y = r.y + 9, .w = 32, .h = 32 };
    const hb = d.hitRaw(ctx, br);
    qa.mark(br, "hangup", .{});
    const k = anim.to(anim.id("hangup", 0), if (hb.hovered) 1 else 0, 24);
    d.rect(ctx.dl, br, ctx.col(.hover).alpha(k * 1.5), ctx.th.radius);
    const cx = br.x + 16;
    const cy = br.y + 16;
    const ink = ctx.col(.muted).mix(ctx.col(.danger), k);
    d.line(ctx.dl, cx - 5, cy - 5, cx + 5, cy + 5, ink, 2.2);
    d.line(ctx.dl, cx + 5, cy - 5, cx - 5, cy + 5, ink, 2.2);
    d.tip(ctx, br, i18n.tr("Sair da call", "Leave call"), hb.hovered);
    if (hb.clicked) ctx.act(.leave_voice);
}

// --- Mensagens diretas ------------------------------------------------------

/// ID de clique de uma linha que muda de lugar (a DM sobe com mensagem nova):
/// vem da conversa, não da posição, para apertar, passar por cima e o menu
/// ficarem com a conversa certa. Sempre com o bit 30 ligado, longe dos fixos
/// pequenos da mesma janela (Amigos 299, pedidos 296 a 298). `salt` separa as
/// áreas da mesma conversa (a linha, aceitar, recusar).
pub fn rowHit(id: Id, salt: u64) usize {
    // splitmix64: todo bit do ID (e o `salt`) mexe nos 32 de baixo, que são os que o ImGui usa.
    var h = id +% salt *% 0x9E3779B97F4A7C15;
    h = (h ^ (h >> 30)) *% 0xBF58476D1CE4E5B9;
    h = (h ^ (h >> 27)) *% 0x94D049BB133111EB;
    h ^= h >> 31;
    return @as(u32, @truncate(h)) | 0x4000_0000;
}

/// A DM apertada e a ordem da lista que estava na tela ao apertar. Se a lista
/// andou antes de soltar (chegou mensagem), o clique vale para a conversa
/// apertada, não para a que passou para baixo do mouse. Sem a lista andar,
/// arrastar para fora da linha cancela, como em qualquer botão.
var dm_press: struct { id: Id = 0, order: u64 = 0 } = .{};
/// A ordem das linhas do quadro anterior (impressão digital, sem alocar).
var dm_order_shown: u64 = 0;

fn dmList(ctx: *d.Ctx, n: *const kdl.Node, fam: *d.Family, variant: Variant, r_in: d.Rect) void {
    var r = r_in;
    const tree = variant == .tree;
    const fs = ctx.th.font_size;
    if (d.pflag(n, "header", true)) {
        const hh: f32 = if (tree) 30 else 48;
        const hr: d.Rect = .{ .x = r.x, .y = r.y, .w = r.w, .h = hh };
        if (tree) {
            d.text(ctx.dl, fam.get(.bold), fs, r.x + 10, d.centerY(hr, fs), ctx.col(.accent), i18n.tr("┌ mensagens diretas", "┌ direct messages"));
        } else {
            // Caixa "Encontre ou comece uma conversa" (abre a paleta).
            const sr = hr.inset(10, 10);
            const hb = d.hit(ctx, 1, sr);
            qa.mark(sr, "dm-search", .{});
            if (hb.clicked) ctx.act(.open_palette);
            d.rect(ctx.dl, sr, ctx.col(.rail).mix(ctx.col(.sidebar), if (hb.hovered) 0.1 else 0.4), @max(ctx.th.radius - 2, 2));
            d.text(ctx.dl, fam.get(.medium), 13, sr.x + 8, d.centerY(sr, 13), ctx.col(.faint), i18n.tr("Encontre ou comece uma conversa", "Find or start a conversation"));
            if (variant == .discord) d.line(ctx.dl, r.x, hr.bottom() - 0.5, r.right(), hr.bottom() - 0.5, ctx.col(.border), 1);
        }
        r.y += hh;
        r.h -= hh;
    }
    if (ctx.st.voice != null) r.h -= voiceBarHeight(tree);
    const dl = d.beginRegion(ctx, "##dms", r, c.ImGuiWindowFlags_NoScrollbar);
    const o = c.ImGui_GetCursorScreenPos();
    var y = o.y + 10;
    // O fundo da escolhida que desliza também entre as conversas (e o "Amigos").
    const dm_variant: Variant = if (tree) .tree else variant;
    if (usaRealce(ctx, null)) realceComeca(dl, &realce_dms, 0, if (ctx.st.friends) 1 else ctx.st.activeChannel() orelse 0, o.y);
    const slide = desliza;
    // "Amigos": abre a lista de amigos no lugar da conversa.
    {
        const row_h: f32 = if (tree) 24 else 42;
        const rr: d.Rect = .{ .x = r.x + 8, .y = y, .w = r.w - 16, .h = row_h - 2 };
        const hb = d.hit(ctx, 299, rr);
        qa.mark(rr, "friends", .{});
        if (hb.clicked) {
            dm_requests.view = .none;
            ctx.act(.open_friends);
        }
        const sel = ctx.st.friends;
        if (sel) marcaRealce(rr);
        const cov = cobreRealce(rr, sel);
        const k = anim.to(anim.id("dm-friends", 0), if (sel and !slide) 1 else if (hb.hovered and !(sel and slide)) 0.5 else 0, 24);
        var pending: u16 = 0;
        var rit = ctx.store.relationships.valueIterator();
        while (rit.next()) |rk| if (rk.* == .incoming) {
            pending += 1;
        };
        if (tree) {
            if (sel and !slide) d.rect(dl, rr, ctx.col(.accent), 0) else if (hb.hovered and !(sel and slide)) d.rect(dl, rr, ctx.col(.hover), 0);
            d.text(dl, fam.get(.bold), fs - 1, rr.x + 4, d.centerY(rr, fs - 1), ctx.col(.text).mix(ctx.col(.accent_text), cov), i18n.tr("├ ☺ amigos", "├ ☺ friends"));
        } else {
            const on = variant == .pills and sel;
            if (k > 0.01) d.rect(dl, rr, if (on and !slide) ctx.col(.accent) else ctx.col(.selected).alpha(k), if (variant == .pills) rr.h / 2 else ctx.th.radius);
            const base_ink = if (sel) ctx.col(.text) else ctx.col(.muted).mix(ctx.col(.text), k);
            const ink = if (variant == .pills) base_ink.mix(ctx.col(.accent_text), cov) else base_ink;
            icons.members(dl, rr.x + 21, rr.y + rr.h / 2 - 1, ink.u());
            d.text(dl, fam.get(.semibold), fs, rr.x + 46, d.centerY(rr, fs), ink, i18n.tr("Amigos", "Friends"));
        }
        if (pending > 0) badgeAt(ctx, dl, fam, rr.right() - 10, rr.y + rr.h / 2, pending);
        y += row_h + (if (tree) @as(f32, 2) else 6);
    }
    // Pedidos de mensagem e spam: a linha deles e, aberta, as abas no lugar das conversas.
    const dms = ctx.store.channelsOf(0);
    const reqs = dm_requests.counts(ctx.store, dms);
    y = dm_requests.entry(ctx, dl, fam, tree, variant == .pills, r, y, reqs);
    if (dm_requests.view != .none) {
        y = dm_requests.list(ctx, dl, fam, tree, variant == .pills, r, y, dms, reqs);
        realceTermina(ctx, dl, dm_variant);
        return d.endRegion(ctx, y + 12, r.x);
    }
    // As fixadas no topo (core/dm_order.zig `Pins`, só neste computador), na ordem em que
    // foram fixadas; as outras na ordem do Discord embaixo delas.
    const pins = ctx.st.locais.pinsOf(ctx.store.me);
    var shown: dm_order.Shown = .{ .pins = pins, .list = dms };
    // A última que não está fixada leva o └ do estilo texto.
    var last_free: Id = 0;
    {
        var i = dms.len;
        while (i > 0) {
            i -= 1;
            const lcs = ctx.store.channel(dms[i]) orelse continue;
            if (lcs.info.request != .none or std.mem.indexOfScalar(Id, pins, dms[i]) != null) continue;
            last_free = dms[i];
            break;
        }
    }
    var section: enum { none, pinned, rest } = .none;
    var order: u64 = 0xcbf29ce484222325;
    defer dm_order_shown = order;
    while (shown.next(ctx, dmShown)) |item| {
        const id = item.id;
        const cs = ctx.store.channel(id) orelse continue;
        if (cs.info.request != .none) continue;
        const group = cs.info.group;
        const u = ctx.store.user(cs.info.recipient);
        if (!group and u == null) continue;
        // O título de cada parte: "FIXADAS" só quando há alguma.
        const want: @TypeOf(section) = if (item.pinned) .pinned else .rest;
        if (section != want) {
            section = want;
            y = dmHeading(ctx, dl, fam, tree, r, y, want == .pinned, pins.len > 0);
        }
        order = (order ^ id) *% 0x100000001b3;
        const selected = ctx.st.activeChannel() == id and !ctx.st.friends;
        const row_h: f32 = if (tree) 24 else 44;
        // Fora da tela: só a altura. O avatar nem é pedido (nada de baixar a
        // foto de mil conversas, nem de segurar no cache o que não aparece).
        if (y + row_h < r.y - 64 or y > r.bottom() + 64) {
            y += row_h;
            continue;
        }
        const rr: d.Rect = .{ .x = r.x + 8, .y = y, .w = r.w - 16, .h = row_h - 2 };
        const hb = d.hit(ctx, rowHit(id, 1), rr);
        qa.mark(rr, "channel:{d}", .{id});
        if (item.pinned) qa.mark(rr, "dm-pinned:{d}", .{id});
        if (c.ImGui_IsItemActivated()) dm_press = .{ .id = id, .order = dm_order_shown };
        // Soltou fora da linha porque ela andou: abre a que foi apertada.
        const moved = dm_press.id == id and c.ImGui_IsItemDeactivated() and c.ImGui_IsMouseReleased(0) and
            !hb.clicked and dm_order_shown != dm_press.order and r.contains(ctx.mouse.x, ctx.mouse.y);
        if (dm_press.id == id and c.ImGui_IsItemDeactivated()) dm_press = .{};
        if (hb.clicked or hb.middle or moved) ctx.act(.{ .select_channel = id });
        if (hb.right) ctx.popup(.{ .menu = if (group)
            .{ .kind = .channel, .id = id, .x = ctx.mouse.x, .y = ctx.mouse.y }
        else
            .{ .kind = .user, .id = u.?.id, .x = ctx.mouse.x, .y = ctx.mouse.y } });
        if (selected) marcaRealce(rr);
        const cov = cobreRealce(rr, selected);
        const k = anim.to(anim.id("dm", id), if (selected and !slide) 1 else if (hb.hovered and !(selected and slide)) 0.5 else 0, 24);
        // Não lida: clara e forte; lida, apagada; silenciada, mais ainda (como nos canais).
        const dm_muted = ctx.st.muted_channels.contains(id);
        const dm_lit = cs.info.unread and !dm_muted;
        const name_col = nameInk(ctx, selected, dm_lit, dm_muted, hb.hovered);
        const name = if (group) cs.info.name else ctx.store.friendNick(u.?.id) orelse u.?.name;
        // Alguém digitando na conversa: os pontinhos no fim da linha.
        const typing_w = marcasWidth(ctx, cs);
        if (tree) {
            if (selected and !slide) d.rect(dl, rr, ctx.col(.accent), 0) else if (hb.hovered and !(selected and slide)) d.rect(dl, rr, ctx.col(.hover), 0);
            var buf: [96]u8 = undefined;
            const branch = if (!item.pinned and id == last_free) "└" else "├";
            const t = if (group)
                std.fmt.bufPrint(&buf, "{s} ⁂ {s}", .{ branch, name }) catch name
            else
                std.fmt.bufPrint(&buf, "{s} {s} @{s}{s}", .{ branch, w.statusGlyph(u.?.status), name, w.botSuffix(u) }) catch name;
            if (u != null and u.?.bot) qa.mark(rr, "bot-tag:{d}", .{u.?.id});
            _ = d.textClipped(dl, fam.get(if (dm_lit or selected) .bold else .regular), fs - 1, rr.x + 4, d.centerY(rr, fs - 1), name_col.mix(ctx.col(.accent_text), cov), t, rr.w - 8 - typing_w);
            _ = marcas(ctx, dl, cs, rr.right() - 4, rr.y + rr.h / 2, hb.hovered);
        } else {
            const radius = if (variant == .pills) rr.h / 2 else ctx.th.radius;
            if (k > 0.01) d.rect(dl, rr, if (variant == .pills and selected and !slide) ctx.col(.accent) else ctx.col(.selected).alpha(k), radius);
            // No estilo pílula a escolhida fica na cor de destaque: com o fundo que desliza,
            // ela é "a escolhida" quando o fundo já cobre a maior parte da linha.
            const on = variant == .pills and (if (slide) cov > 0.5 else selected);
            // A plaquinha da pessoa atrás da linha (ui/enfeites.zig).
            if (!group and !on) enfeites.plaquinha(ctx, dl, rr, u.?, .{ .hover = hb.hovered, .selected = selected });
            if (group) groupIcon(ctx, dl, &cs.info, rr.x + 22, rr.y + rr.h / 2, 32) else w.avatar(ctx, dl, rr.x + 22, rr.y + rr.h / 2, 32, u.?.id, .circle, if (on) ctx.col(.accent) else ctx.col(.sidebar), 1);
            const tc = if (variant == .pills) name_col.mix(ctx.col(.accent_text), cov) else name_col;
            var sb: [48]u8 = undefined;
            const sub: ?[]const u8 = if (group)
                (if (cs.info.recipients.len == 0) i18n.tr("só você", "just you") else i18n.fmt(&sb, "{d} membros", "{d} members", .{cs.info.recipients.len + 1}))
            else
                u.?.activity;
            const tagged = if (group) null else u;
            const dm_pings = if (selected) 0 else ctx.st.filtros.count(id);
            const dot = cs.info.unread and !selected and !ctx.st.muted_channels.contains(id);
            const right_w: f32 = if (dm_pings > 0) badgeWidth(fam, dm_pings) + 4 else if (dot) 14 else 0;
            // De onde a pessoa está conectada (ui/plataformas.zig), depois do nome.
            const plat_w: f32 = if (tagged) |pu| plataformas.width(ctx, pu) else 0;
            const name_room = rr.w - 60 - w.botTagSpace(ctx, tagged, false) - plat_w - typing_w - right_w;
            const name_cy = if (sub != null) rr.y + 12 else rr.y + rr.h / 2;
            // O estilo do nome do Nitro: a fonte sempre, as cores com o mouse em cima.
            const nw = enfeites.nome(ctx, dl, rr.x + 46, if (sub != null) rr.y + 3 else d.centerY(rr, fs - 1), fs - 1, name, tagged, fam.get(if (dm_lit and !selected) .bold else .medium), tc, .{ .vivo = hb.hovered and !on, .fundo = ctx.col(.sidebar), .max_w = name_room, .pst = .{ .hover = hb.hovered } });
            const tag_w = w.botTag(ctx, dl, rr.x + 46 + nw, name_cy, tagged, false, 1);
            if (tagged) |pu| _ = plataformas.draw(ctx, dl, rr.x + 46 + nw + tag_w + 2, name_cy, pu, hb.hovered);
            if (sub) |a| _ = d.textClipped(dl, fam.get(.regular), 12, rr.x + 46, rr.y + 22, if (on) tc.alpha(0.8) else ctx.col(.faint), a, rr.w - 60 - typing_w - right_w);
            if (dm_pings > 0) {
                badgeAt(ctx, dl, fam, rr.right() - 6, rr.y + rr.h / 2, dm_pings);
            } else if (dot) d.circle(dl, rr.right() - 12, rr.y + rr.h / 2, 4, ctx.col(.danger));
            _ = marcas(ctx, dl, cs, rr.right() - 6 - right_w, rr.y + rr.h / 2, hb.hovered);
        }
        y += row_h;
    }
    // Nenhuma conversa: o título fica, como antes.
    if (section == .none) y = dmHeading(ctx, dl, fam, tree, r, y, false, false);
    realceTermina(ctx, dl, dm_variant);
    d.endRegion(ctx, y + 12, r.x);
}

/// A fixada ainda vale na lista: a conversa existe, é DM ou grupo e não é pedido.
fn dmShown(ctx: *d.Ctx, id: Id) bool {
    const cs = ctx.store.channel(id) orelse return false;
    return dm_order.isDm(&cs.info) and cs.info.request == .none;
}

/// "FIXADAS" e "MENSAGENS DIRETAS" (no estilo texto, uma linha com o nome da parte).
/// Sem nenhuma fixada, só o título de sempre (e nada no estilo texto).
fn dmHeading(ctx: *d.Ctx, dl: *c.ImDrawList, fam: *d.Family, tree: bool, r: d.Rect, y: f32, pinned: bool, any_pins: bool) f32 {
    const ink = ctx.col(.faint).mix(ctx.col(.muted), 0.4);
    if (tree) {
        if (!any_pins) return y;
        const fs = ctx.th.font_size - 2;
        d.text(dl, fam.get(.regular), fs, r.x + 12, y + 2, ink, if (pinned) i18n.tr("│ fixadas", "│ pinned") else i18n.tr("│ conversas", "│ conversations"));
        return y + 20;
    }
    const t = if (pinned) i18n.tr("FIXADAS", "PINNED") else i18n.tr("MENSAGENS DIRETAS", "DIRECT MESSAGES");
    d.text(dl, fam.get(.semibold), 12, r.x + 18, y + 4, ink, t);
    if (pinned) qa.mark(.{ .x = r.x + 18, .y = y + 2, .w = d.width(fam.get(.semibold), 12, t), .h = 18 }, "dm-pins-heading", .{});
    return y + 28;
}

/// Ícone de um grupo: a imagem dele ou, sem ela, duas pessoas num círculo, na
/// cor do grupo e do mesmo jeito do avatar de quem não tem foto.
pub fn groupIcon(ctx: *d.Ctx, dl: *c.ImDrawList, ch: *const types.Channel, cx: f32, cy: f32, size: f32) void {
    const r: d.Rect = .{ .x = cx - size / 2, .y = cy - size / 2, .w = size, .h = size };
    if (ch.icon) |h| {
        var ub: [160]u8 = undefined;
        if (w.picture(ctx, dl, w.cdnUrl(&ub, .group, ch.id, h), r, size / 2, 1)) return;
    }
    d.rect(dl, r, ctx.th.role(@intCast(ch.id % 8)).mix(ctx.col(.surface), 0.28), size / 2);
    icons.people(dl, cx, cy, size / 36, @max(1.7, size / 18), d.Rgba.white.alpha(0.92).u());
}

pub fn badgeAt(ctx: *d.Ctx, dl: *c.ImDrawList, fam: *d.Family, right: f32, cy: f32, count: u16) void {
    badgeIn(dl, fam, right, cy, count, ctx.col(.danger), d.Rgba.white);
}

/// O selo de uma linha da lista de canais, nas cores da parte `channel.badge` do tema.
fn badge(ctx: *d.Ctx, dl: *c.ImDrawList, fam: *d.Family, right: f32, cy: f32, count: u16, bl: *const parts.Look) void {
    badgeIn(dl, fam, right, cy, count, parts.colorOr(ctx, bl.bg, ctx.col(.danger)), parts.colorOr(ctx, bl.color, d.Rgba.white));
    parts.mark(.{ .x = right - badgeWidth(fam, count), .y = cy - 9, .w = badgeWidth(fam, count), .h = 18 }, .channel_badge, .{});
}

fn badgeIn(dl: *c.ImDrawList, fam: *d.Family, right: f32, cy: f32, count: u16, bg: d.Rgba, ink: d.Rgba) void {
    var buf: [8]u8 = undefined;
    const t = std.fmt.bufPrint(&buf, "{d}", .{count}) catch "";
    const tw = d.width(fam.get(.bold), 11, t);
    const br: d.Rect = .{ .x = right - tw - 10, .y = cy - 9, .w = tw + 10, .h = 18 };
    d.rect(dl, br, bg, 9);
    d.text(dl, fam.get(.bold), 11, br.x + 5, d.centerY(br, 11), ink, t);
}
