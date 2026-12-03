//! Os eventos marcados do servidor (core/eventos.zig) na interface: "Eventos" no topo
//! da lista de canais, com quantos estão marcados, e a janela que ele abre: a lista
//! (capa, nome, quando no fuso de quem lê, onde, quantos têm interesse e o "Tenho
//! interesse"), um evento aberto (descrição, recorrência, quem criou, entrar, começar,
//! encerrar, cancelar, editar, excluir) e o formulário de criar e editar. Os botões só
//! aparecem para quem pode (CREATE_EVENTS ou MANAGE_EVENTS, mais o que o tipo pede).
//! Tudo se atualiza pelos GUILD_SCHEDULED_EVENT_* do gateway (core/voz_eventos.zig).
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const w = @import("widgets.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const icons = @import("icons.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const popup = @import("popup.zig");
const state = @import("state.zig");
const palco_ui = @import("palco.zig");
const tempo = @import("eventos_tempo.zig");
const image_uri = @import("../core/image_uri.zig");
const types = @import("../core/types.zig");
const eventos = @import("../core/eventos.zig");
const ve = @import("../core/voz_eventos.zig");
const Id = types.Id;

const ca = std.heap.c_allocator;

/// Ids de `d.hit` (grep 0x5A1E).
const id_base: usize = 0x5A1E00;
const id_lista: usize = 0x5A1E80;
/// O formulário: os tipos (+0…+2), repetir (+6), a capa (+7, +8), o pé (+0x40, +0x41) e
/// os canais (+0x100 em diante).
const id_form: usize = 0x5A1F00;

const Vista = enum { lista, evento, form };

var vista: Vista = .lista;
/// A hora do quadro (s), para o fuso das datas digitadas.
var agora_s: i64 = 0;
var sel: Id = 0;
var rolagem: f32 = 0;
var req: u32 = 0;
var falha: ?palco_ui.Falha = null;
/// "Excluir" pede um segundo clique (no mesmo evento).
var apagar_armado: Id = 0;

// --- O "Eventos" na lista de canais ---------------------------------------------------------

/// Dá para criar algum tipo de evento neste servidor? A lista de canais pergunta a cada
/// quadro: a resposta fica guardada até algo mudar no Store (canais, cargos).
pub fn podeCriarAlgum(ctx: *const d.Ctx, guild: Id) bool {
    const key = [3]u64{ guild, ctx.store.rev, ctx.store.me_rev };
    if (std.mem.eql(u64, &key, &pode_key)) return pode_val;
    pode_key = key;
    pode_val = calcPodeCriar(ctx, guild);
    return pode_val;
}

var pode_key: [3]u64 = .{ 0, 0, 0 };
var pode_val = false;

fn calcPodeCriar(ctx: *const d.Ctx, guild: Id) bool {
    if (eventos.podeCriar(.externo, ctx.store.permissions(guild))) return true;
    for (ctx.store.channelsOf(guild)) |id| {
        const cs = ctx.store.channel(id) orelse continue;
        if (cs.info.kind != .voice) continue;
        if (eventos.podeCriar(if (cs.info.stage) .palco else .voz, ctx.store.channelPermissions(&cs.info))) return true;
    }
    return false;
}

/// A linha aparece? Só com algum evento marcado: sem nenhum, ela seria uma linha vazia em
/// todo servidor em que se pode criar um, e criar fica no menu do servidor (`id_menu`).
pub fn temEntrada(ctx: *const d.Ctx, guild: Id) bool {
    return eventos.abertos(ctx.store.ve.eventos.items, guild) > 0;
}

/// "Criar evento…" no menu do servidor (ui/popup.zig), para quem pode criar algum.
pub const id_menu: u8 = 149;

/// A linha "Eventos" no topo da lista de canais, a partir de `y`. Devolve o y depois dela.
pub fn entrada(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, y: f32, tree: bool) f32 {
    const g = ctx.st.guild;
    const n = eventos.abertos(ctx.store.ve.eventos.items, g);
    const row_h: f32 = if (tree) 24 else 34;
    const inset: f32 = 8;
    const rr: d.Rect = .{ .x = r.x + inset, .y = y, .w = r.w - inset * 2, .h = row_h - 2 };
    const hb = d.hit(ctx, id_base + 0x70, rr);
    qa.mark(rr, "events-entry", .{});
    if (hb.clicked) abrir(ctx, g);
    const k = anim.to(anim.id("ve-eventos", g), if (hb.hovered) 1 else 0, 24);
    const fs = ctx.th.font_size;
    var vivo = false;
    for (ctx.store.ve.eventos.items) |*e| if (e.guild == g and e.status == .ativo) {
        vivo = true;
        break;
    };
    var nb: [48]u8 = undefined;
    const label = if (n == 0) i18n.tr("Eventos", "Events") else i18n.plural(&nb, n, "{d} evento", "{d} eventos", "{d} Event", "{d} Events", .{n});
    if (tree) {
        if (hb.hovered) d.rect(dl, rr, ctx.col(.hover), 0);
        var tb: [80]u8 = undefined;
        const t = std.fmt.bufPrint(&tb, "◷ {s}{s}", .{ label, if (vivo) i18n.tr(" · ao vivo", " · live") else "" }) catch label;
        _ = d.textClipped(dl, ctx.ui.get(.regular), fs - 1, rr.x + 4, d.centerY(rr, fs - 1), if (vivo) ctx.col(.danger) else ctx.col(.muted), t, rr.w - 8);
    } else {
        if (k > 0.01) d.rect(dl, rr, ctx.col(.hover).alpha(k), ctx.th.radius);
        const ic = ctx.col(.muted).mix(ctx.col(.text), k);
        palco_ui.calendario(dl, rr.x + 18, rr.y + rr.h / 2, ic.u());
        _ = d.textClipped(dl, ctx.ui.get(.medium), fs, rr.x + 34, d.centerY(rr, fs), ctx.col(.muted).mix(ctx.col(.text), k), label, rr.w - 60);
        if (vivo) {
            d.circle(dl, rr.right() - 14, rr.y + rr.h / 2, 4, ctx.col(.danger));
            qa.mark(rr, "events-live", .{});
        }
    }
    const sep_y = y + row_h + 3;
    if (!tree) d.line(dl, r.x + 16, sep_y, r.right() - 16, sep_y, ctx.col(.border).alpha(0.7), 1);
    return y + row_h + (if (tree) @as(f32, 2) else 8);
}

/// Altura da linha (para a lista de canais contar sem desenhar).
pub fn alturaEntrada(tree: bool) f32 {
    return if (tree) 26 else 42;
}

// --- Abrir e responder ----------------------------------------------------------------------

pub fn abrir(ctx: *d.Ctx, guild: Id) void {
    vista = .lista;
    sel = 0;
    rolagem = 0;
    req = 0;
    falha = null;
    apagar_armado = 0;
    ctx.st.popup = .{ .eventos = .{ .guild = guild } };
    carregar(ctx, guild);
}

/// "Criar evento…" do menu do servidor: a janela abre já no formulário (Voltar leva à lista).
pub fn abrirCriar(ctx: *d.Ctx, guild: Id) void {
    abrir(ctx, guild);
    abrirForm(ctx, guild, null);
}

/// A lista com a contagem e o nosso interesse (uma vez por sessão, ou de novo se falhou).
fn carregar(ctx: *d.Ctx, guild: Id) void {
    const carga = ctx.store.ve.eventos_carga.get(guild) orelse .nada;
    if (carga == .pedido or carga == .pronto) return;
    ctx.act(.{ .voz_eventos = .{ .eventos = .{ .guild = guild } } });
}

pub fn feito(st: *state.State, f: ve.Feito) bool {
    if (f.req == 0 or f.req != req) return false;
    req = 0;
    if (!f.ok) {
        falha = palco_ui.Falha.de(f);
        return true;
    }
    falha = null;
    switch (f.acao) {
        .salvar_evento => {
            vista = if (f.id != 0) .evento else .lista;
            if (f.id != 0) sel = f.id;
            limparForm();
        },
        .apagar_evento => {
            vista = .lista;
            sel = 0;
        },
        else => {},
    }
    _ = st;
    return true;
}

// --- A janela -------------------------------------------------------------------------------

pub fn draw(ctx: *d.Ctx, guild: Id) void {
    const g = ctx.store.guild(guild) orelse return popup.close(ctx);
    agora_s = @divFloor(ctx.now_ms, 1000);
    const r = forum.dialogRect(ctx, 580, 700);
    const dl = popup.beginWindow("##eventos", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "events-dialog", .{});
    // O X de fechar, em todas as vistas.
    const xr: d.Rect = .{ .x = r.right() - 40, .y = r.y + 14, .w = 28, .h = 28 };
    const xh = d.hit(ctx, id_base, xr);
    qa.mark(xr, "events-close", .{});
    if (xh.hovered) d.rect(dl, xr, ctx.col(.hover), 7);
    d.line(dl, xr.x + 9, xr.y + 9, xr.x + 19, xr.y + 19, ctx.col(.muted), 1.8);
    d.line(dl, xr.x + 19, xr.y + 9, xr.x + 9, xr.y + 19, ctx.col(.muted), 1.8);
    if (xh.clicked) return popup.close(ctx);
    switch (vista) {
        .lista => lista(ctx, dl, r, g),
        .evento => if (ctx.store.ve.evento(sel)) |e| detalhe(ctx, dl, r, g, e) else {
            vista = .lista;
            lista(ctx, dl, r, g);
        },
        .form => form(ctx, dl, r, g),
    }
}

fn offsetAgora(ctx: *const d.Ctx) i64 {
    return w.utcOffset(@divFloor(ctx.now_ms, 1000));
}

/// Onde é: o canal (com o ícone dele) ou o lugar escrito.
fn localTexto(ctx: *const d.Ctx, e: *const eventos.Evento) []const u8 {
    if (e.tipo == .externo) return e.local;
    if (ctx.store.channel(e.channel)) |cs| return cs.info.name;
    return i18n.tr("canal que você não vê", "a channel you can't see");
}

fn localIcone(ctx: *d.Ctx, dl: *c.ImDrawList, e: *const eventos.Evento, cx: f32, cy: f32, col: d.Rgba) void {
    _ = ctx;
    switch (e.tipo) {
        .palco => palco_ui.icone(dl, cx, cy, col.u()),
        .voz => icons.speaker(dl, cx, cy, col.u()),
        else => icons.pin(dl, cx, cy, col.u()),
    }
}

fn interesseBotao(ctx: *d.Ctx, dl: *c.ImDrawList, e: *const eventos.Evento, x: f32, y: f32, id: usize) f32 {
    const on = e.meu_interesse orelse false;
    const lbl = if (on) i18n.tr("Com interesse", "Interested") else i18n.tr("Tenho interesse", "I'm Interested");
    const bw = d.width(ctx.ui.get(.semibold), 12.5, lbl) + 34;
    const br: d.Rect = .{ .x = x, .y = y, .w = bw, .h = 28 };
    const hb = d.hit(ctx, id, br);
    qa.mark(br, "event-interest:{d}", .{e.id});
    const base = if (on) ctx.col(.accent).alpha(0.22) else if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.6);
    d.rect(dl, br, base, 14);
    d.border(dl, br, if (on) ctx.col(.accent) else ctx.col(.border), 14, 1);
    icons.star(dl, br.x + 14, br.y + 14, 5.5, (if (on) ctx.col(.accent) else ctx.col(.muted)).u(), on);
    d.text(dl, ctx.ui.get(.semibold), 12.5, br.x + 26, d.centerY(br, 12.5), if (on) ctx.col(.text) else ctx.col(.muted), lbl);
    if (hb.clicked) ctx.act(.{ .voz_eventos = .{ .interesse = .{ .req = ve.novoReq(), .guild = e.guild, .evento = e.id, .on = !on } } });
    return bw;
}

fn quantos(buf: []u8, e: *const eventos.Evento) []const u8 {
    if (!e.contagem) return "";
    return i18n.plural(buf, e.interessados, "{d} pessoa com interesse", "{d} pessoas com interesse", "{d} person interested", "{d} people interested", .{e.interessados});
}

fn lista(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, g: *const types.Guild) void {
    palco_ui.calendario(dl, r.x + 30, r.y + 29, ctx.col(.text).u());
    _ = d.textClipped(dl, ctx.ui.get(.bold), 18, r.x + 46, r.y + 18, ctx.col(.text), i18n.tr("Eventos", "Events"), r.w - 240);
    var gb: [120]u8 = undefined;
    _ = d.textClipped(dl, ctx.ui.get(.regular), 13, r.x + 20, r.y + 48, ctx.col(.muted), std.fmt.bufPrint(&gb, "{s}", .{d.utf8Prefix(g.name, 80)}) catch "", r.w - 80);
    if (podeCriarAlgum(ctx, g.id)) {
        const lbl = i18n.tr("Criar evento", "Create Event");
        const bw = d.width(ctx.ui.get(.semibold), 13.5, lbl) + 32;
        const br: d.Rect = .{ .x = r.right() - 52 - bw, .y = r.y + 14, .w = bw, .h = 30 };
        qa.mark(br, "event-create", .{});
        if (forum.primary(ctx, dl, ctx.ui, id_base + 1, br, lbl, true)) {
            abrirForm(ctx, g.id, null);
            return;
        }
    }
    const area: d.Rect = .{ .x = r.x, .y = r.y + 76, .w = r.w, .h = r.h - 88 };
    d.line(dl, r.x + 16, area.y - 6, r.right() - 16, area.y - 6, ctx.col(.border), 1);
    if (ctx.hovering(area) and ctx.io.*.MouseWheel != 0) rolagem -= ctx.io.*.MouseWheel * 48;
    c.ImDrawList_PushClipRect(dl, d.v(area.x, area.y), d.v(area.right(), area.bottom()), true);
    defer c.ImDrawList_PopClipRect(dl);
    const now_s = @divFloor(ctx.now_ms, 1000);
    const off = offsetAgora(ctx);
    var y = area.y + 4 - rolagem;
    var algum = false;
    for (ctx.store.ve.eventos.items, 0..) |*e, i| {
        if (e.guild != g.id) continue;
        algum = true;
        const capa = e.imagem.len > 0 and !w.no_pics;
        const card_h: f32 = (if (capa) @as(f32, 110) else 0) + 118;
        const cr: d.Rect = .{ .x = r.x + 16, .y = y, .w = r.w - 32, .h = card_h };
        y += card_h + 10;
        if (cr.bottom() < area.y or cr.y > area.bottom()) continue;
        const hb = d.hitUnder(ctx, id_lista + i * 4, cr);
        qa.mark(cr, "event-card:{d}", .{e.id});
        d.rect(dl, cr, ctx.col(.rail).alpha(0.55).mix(ctx.col(.hover), if (hb.hovered) 0.6 else 0), 12);
        d.border(dl, cr, if (e.status == .ativo) ctx.col(.danger).alpha(0.6) else ctx.col(.border), 12, 1);
        var cy = cr.y + 12;
        if (capa) {
            var ub: [200]u8 = undefined;
            const pr: d.Rect = .{ .x = cr.x + 10, .y = cr.y + 10, .w = cr.w - 20, .h = 100 };
            if (!w.picture(ctx, dl, eventos.capaUrl(&ub, e, 600), pr, 9, 1)) d.rect(dl, pr, ctx.col(.hover), 9);
            cy = pr.bottom() + 10;
        }
        var qb: [220]u8 = undefined;
        const quando = tempo.quando(&qb, e, now_s, off);
        const qcol = if (e.status == .ativo) ctx.col(.danger) else ctx.col(.accent);
        if (e.status == .ativo) d.circle(dl, cr.x + 20, cy + 8, 4, ctx.col(.danger));
        _ = d.textClipped(dl, ctx.ui.get(.semibold), 12.5, cr.x + (if (e.status == .ativo) @as(f32, 30) else 16), cy, qcol, quando, cr.w - 40);
        cy += 22;
        _ = d.textClipped(dl, ctx.ui.get(.bold), 16, cr.x + 16, cy, ctx.col(.text), e.nome, cr.w - 32);
        cy += 26;
        localIcone(ctx, dl, e, cr.x + 24, cy + 8, ctx.col(.muted));
        _ = d.textClipped(dl, ctx.ui.get(.regular), 13, cr.x + 40, cy, ctx.col(.muted), localTexto(ctx, e), cr.w - 56);
        cy += 26;
        var nb: [80]u8 = undefined;
        const q = quantos(&nb, e);
        const ib = interesseBotao(ctx, dl, e, cr.right() - 16 - (d.width(ctx.ui.get(.semibold), 12.5, if (e.meu_interesse orelse false) i18n.tr("Com interesse", "Interested") else i18n.tr("Tenho interesse", "I'm Interested")) + 34), cy - 6, id_lista + i * 4 + 1);
        _ = ib;
        if (q.len > 0) _ = d.textClipped(dl, ctx.ui.get(.regular), 12.5, cr.x + 16, cy, ctx.col(.faint), q, cr.w - 200);
        if (e.recorrencia) |*rc| {
            var rb: [96]u8 = undefined;
            const rt = tempo.recorrencia(&rb, rc);
            const rw = d.width(ctx.ui.get(.regular), 12, rt);
            if (q.len == 0) _ = d.textClipped(dl, ctx.ui.get(.regular), 12, cr.x + 16, cy, ctx.col(.faint), rt, @min(rw, cr.w - 200));
        }
        if (hb.clicked) {
            vista = .evento;
            sel = e.id;
            falha = null;
            apagar_armado = 0;
        }
    }
    if (!algum) {
        const carga = ctx.store.ve.eventos_carga.get(g.id) orelse .nada;
        const t = if (carga == .pedido) i18n.tr("Carregando…", "Loading…") else if (carga == .falhou) i18n.tr("Não deu para carregar os eventos", "Couldn't load the events") else i18n.tr("Nenhum evento marcado.", "No upcoming events.");
        _ = d.textClipped(dl, ctx.ui.get(.regular), 14, r.x + 24, area.y + 16, ctx.col(.faint), t, r.w - 48);
        if (carga == .falhou) {
            const lbl = i18n.tr("Tentar de novo", "Try again");
            const br: d.Rect = .{ .x = r.x + 24, .y = area.y + 44, .w = inbox.buttonWidth(ctx, lbl), .h = 28 };
            if (inbox.button(ctx, dl, id_base + 2, br, lbl, false)) ctx.act(.{ .voz_eventos = .{ .eventos = .{ .guild = g.id } } });
        }
    }
    const total = y + rolagem - area.y;
    rolagem = std.math.clamp(rolagem, 0, @max(total - area.h, 0));
}

fn detalhe(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, g: *const types.Guild, e: *eventos.Evento) void {
    // Voltar à lista.
    const back: d.Rect = .{ .x = r.x + 14, .y = r.y + 14, .w = 30, .h = 28 };
    const bh = d.hit(ctx, id_base + 3, back);
    qa.mark(back, "event-back", .{});
    if (bh.hovered) d.rect(dl, back, ctx.col(.hover), 7);
    icons.chevron(dl, back.x + 15, back.y + 14, ctx.col(.muted).u(), 2);
    if (bh.clicked) {
        vista = .lista;
        return;
    }
    const x = r.x + 20;
    const iw = r.w - 40;
    var y = r.y + 54;
    if (e.imagem.len > 0 and !w.no_pics) {
        var ub: [200]u8 = undefined;
        const pr: d.Rect = .{ .x = x, .y = y, .w = iw, .h = 150 };
        if (!w.picture(ctx, dl, eventos.capaUrl(&ub, e, 1024), pr, 10, 1)) d.rect(dl, pr, ctx.col(.hover), 10);
        y = pr.bottom() + 12;
    }
    const now_s = @divFloor(ctx.now_ms, 1000);
    var qb: [220]u8 = undefined;
    const quando = tempo.quando(&qb, e, now_s, offsetAgora(ctx));
    y += inbox.wrapText(dl, ctx.ui.get(.semibold), 13, x, y, iw, quando, 2, if (e.status == .ativo) ctx.col(.danger) else ctx.col(.accent)) + 4;
    y += inbox.wrapText(dl, ctx.ui.get(.bold), 20, x, y, iw, e.nome, 3, ctx.col(.text)) + 8;
    if (e.recorrencia) |*rc| {
        var rb: [96]u8 = undefined;
        _ = d.textClipped(dl, ctx.ui.get(.regular), 13, x, y, ctx.col(.muted), tempo.recorrencia(&rb, rc), iw);
        y += 22;
    }
    localIcone(ctx, dl, e, x + 8, y + 9, ctx.col(.muted));
    _ = d.textClipped(dl, ctx.ui.get(.regular), 13.5, x + 24, y, ctx.col(.text), localTexto(ctx, e), iw - 24);
    y += 24;
    if (e.criador != 0) {
        var cb: [160]u8 = undefined;
        const quem = ctx.store.nameIn(g.id, e.criador) orelse if (ctx.store.user(e.criador)) |u| u.name else null;
        if (quem) |n| {
            _ = d.textClipped(dl, ctx.ui.get(.regular), 12.5, x, y, ctx.col(.faint), i18n.fmt(&cb, "Criado por {s}", "Created by {s}", .{d.utf8Prefix(n, 60)}), iw);
            y += 20;
        }
    }
    var nb: [80]u8 = undefined;
    const q = quantos(&nb, e);
    if (q.len > 0) {
        _ = d.textClipped(dl, ctx.ui.get(.regular), 12.5, x, y, ctx.col(.faint), q, iw);
        y += 20;
    }
    y += 6;
    // Os botões: interesse, entrar, e os de quem organiza.
    var bx = x;
    bx += interesseBotao(ctx, dl, e, bx, y, id_base + 4) + 8;
    const vc_ok = e.tipo != .externo and e.status == .ativo and ctx.store.channel(e.channel) != null and (ctx.st.voice == null or ctx.st.voice.? != e.channel);
    if (vc_ok) {
        const lbl = i18n.tr("Entrar", "Join");
        const br: d.Rect = .{ .x = bx, .y = y, .w = inbox.buttonWidth(ctx, lbl), .h = 28 };
        qa.mark(br, "event-join", .{});
        if (inbox.button(ctx, dl, id_base + 5, br, lbl, false)) {
            ctx.act(.{ .toggle_voice = e.channel });
            ctx.act(.{ .show_call = e.channel });
            return popup.close(ctx);
        }
        bx += br.w + 8;
    }
    y += 38;
    const p = permsDo(ctx, e);
    if (eventos.podeEditar(e, ctx.store.me, p)) {
        const ac = eventos.acoes(e);
        var ox = x;
        const Op = struct { on: bool, pt: []const u8, en: []const u8, mark: []const u8, perigo: bool, kind: u8 };
        const ops = [_]Op{
            .{ .on = ac.comecar, .pt = "Começar evento", .en = "Start Event", .mark = "event-start", .perigo = false, .kind = 0 },
            .{ .on = ac.encerrar, .pt = "Encerrar evento", .en = "End Event", .mark = "event-end", .perigo = true, .kind = 1 },
            .{ .on = true, .pt = "Editar", .en = "Edit", .mark = "event-edit", .perigo = false, .kind = 2 },
            .{ .on = ac.cancelar, .pt = "Cancelar evento", .en = "Cancel Event", .mark = "event-cancel", .perigo = true, .kind = 3 },
            .{ .on = true, .pt = "Excluir", .en = "Delete", .mark = "event-delete", .perigo = true, .kind = 4 },
        };
        for (ops, 0..) |op, k| {
            if (!op.on) continue;
            const lbl = if (op.kind == 4 and apagar_armado == e.id) i18n.tr("Clique de novo para excluir", "Click again to delete") else i18n.tr(op.pt, op.en);
            const bw = inbox.buttonWidth(ctx, lbl);
            if (ox + bw > x + iw) {
                ox = x;
                y += 36;
            }
            const br: d.Rect = .{ .x = ox, .y = y, .w = bw, .h = 28 };
            qa.mark(br, "{s}", .{op.mark});
            if (inbox.button(ctx, dl, id_base + 8 + k, br, lbl, op.perigo) and req == 0) acaoOrganizador(ctx, e, op.kind);
            ox += bw + 8;
        }
        y += 40;
    }
    if (falha) |*f| y += palco_ui.falhaLinha(ctx, dl, x, y, iw, f) + 6;
    if (e.descricao.len > 0) {
        d.line(dl, x, y, x + iw, y, ctx.col(.border), 1);
        y += 10;
        _ = inbox.wrapText(dl, ctx.ui.get(.regular), 14, x, y, iw, e.descricao, @intFromFloat(@max((r.bottom() - 16 - y) / 20, 1)), ctx.col(.text));
    }
}

fn permsDo(ctx: *const d.Ctx, e: *const eventos.Evento) u64 {
    if (e.tipo != .externo) if (ctx.store.channel(e.channel)) |cs| return ctx.store.channelPermissions(&cs.info);
    return ctx.store.permissions(e.guild);
}

fn acaoOrganizador(ctx: *d.Ctx, e: *const eventos.Evento, kind: u8) void {
    falha = null;
    switch (kind) {
        0, 1, 3 => {
            const s = eventos.proximoStatus(switch (kind) {
                0 => .comecar,
                1 => .encerrar,
                else => .cancelar,
            }).?;
            req = ve.novoReq();
            ctx.act(.{ .voz_eventos = .{ .status_evento = .{ .req = req, .guild = e.guild, .evento = e.id, .status = s } } });
        },
        2 => abrirForm(ctx, e.guild, e),
        4 => {
            if (apagar_armado != e.id) {
                apagar_armado = e.id;
                return;
            }
            apagar_armado = 0;
            req = ve.novoReq();
            ctx.act(.{ .voz_eventos = .{ .apagar_evento = .{ .req = req, .guild = e.guild, .evento = e.id } } });
        },
        else => {},
    }
}

// --- O formulário ---------------------------------------------------------------------------

var f_editando: Id = 0;
var f_tipo: eventos.Tipo = .voz;
var f_canal: Id = 0;
var f_nome: [eventos.max_nome * 4 + 1]u8 = @splat(0);
var f_desc: [eventos.max_descricao * 4 + 1]u8 = @splat(0);
var f_local: [eventos.max_local * 4 + 1]u8 = @splat(0);
var f_data_ini: [16]u8 = @splat(0);
var f_hora_ini: [8]u8 = @splat(0);
var f_data_fim: [16]u8 = @splat(0);
var f_hora_fim: [8]u8 = @splat(0);
var f_repete: eventos.Repete = .nunca;
var f_capa_arquivo: ?[:0]u8 = null;
var f_tirar_capa = false;
var f_tinha_capa = false;
var f_picking = false;

fn limparForm() void {
    if (f_capa_arquivo) |p| ca.free(p);
    f_capa_arquivo = null;
    f_tirar_capa = false;
    f_picking = false;
}

fn copiar(dst: []u8, s: []const u8) void {
    @memset(dst, 0);
    const t = d.utf8Prefix(s, dst.len - 1);
    @memcpy(dst[0..t.len], t);
}

fn abrirForm(ctx: *d.Ctx, guild: Id, e: ?*const eventos.Evento) void {
    limparForm();
    vista = .form;
    falha = null;
    req = 0;
    const off = offsetAgora(ctx);
    if (e) |x| {
        f_editando = x.id;
        f_tipo = x.tipo;
        f_canal = x.channel;
        copiar(&f_nome, x.nome);
        copiar(&f_desc, x.descricao);
        copiar(&f_local, x.local);
        var db: [16]u8 = undefined;
        var hb: [8]u8 = undefined;
        const ini = eventos.escreverData(&db, &hb, x.inicio_s, w.utcOffset(x.inicio_s));
        copiar(&f_data_ini, ini.data);
        copiar(&f_hora_ini, ini.hora);
        if (x.fim_s != 0) {
            const fim = eventos.escreverData(&db, &hb, x.fim_s, w.utcOffset(x.fim_s));
            copiar(&f_data_fim, fim.data);
            copiar(&f_hora_fim, fim.hora);
        } else {
            copiar(&f_data_fim, "");
            copiar(&f_hora_fim, "");
        }
        f_repete = eventos.repeteDe(x.recorrencia);
        f_tinha_capa = x.imagem.len > 0;
    } else {
        f_editando = 0;
        // Começa pelo primeiro tipo que dá para criar.
        f_tipo = if (tiposPermitidos(ctx, guild)[1]) .voz else if (tiposPermitidos(ctx, guild)[0]) .palco else .externo;
        f_canal = 0;
        copiar(&f_nome, "");
        copiar(&f_desc, "");
        copiar(&f_local, "");
        // Daqui a uma hora, na hora cheia.
        const inicio = @divFloor(@divFloor(ctx.now_ms, 1000) + 3600 + off, 3600) * 3600 - off + 3600;
        var db: [16]u8 = undefined;
        var hb: [8]u8 = undefined;
        const ini = eventos.escreverData(&db, &hb, inicio, off);
        copiar(&f_data_ini, ini.data);
        copiar(&f_hora_ini, ini.hora);
        copiar(&f_data_fim, "");
        copiar(&f_hora_fim, "");
        f_repete = .nunca;
        f_tinha_capa = false;
    }
}

/// Palco, voz, externo: quais dá para criar aqui.
fn tiposPermitidos(ctx: *const d.Ctx, guild: Id) [3]bool {
    var out = [3]bool{ false, false, eventos.podeCriar(.externo, ctx.store.permissions(guild)) };
    for (ctx.store.channelsOf(guild)) |id| {
        const cs = ctx.store.channel(id) orelse continue;
        if (cs.info.kind != .voice) continue;
        const p = ctx.store.channelPermissions(&cs.info);
        if (cs.info.stage) {
            if (eventos.podeCriar(.palco, p)) out[0] = true;
        } else if (eventos.podeCriar(.voz, p)) out[1] = true;
    }
    return out;
}

/// O que vale do que foi digitado (o horário no fuso de quem usa, com o horário de verão
/// daquela data).
fn lerHorario(data: []const u8, hora: []const u8) ?i64 {
    const aprox = eventos.lerData(data, hora, w.utcOffset(agora_s)) orelse return null;
    return eventos.lerData(data, hora, w.utcOffset(aprox));
}

/// O Rascunho do que está na tela (sem a capa).
fn rascunho() ?eventos.Rascunho {
    const inicio = lerHorario(std.mem.sliceTo(&f_data_ini, 0), std.mem.sliceTo(&f_hora_ini, 0)) orelse return null;
    const tem_fim = std.mem.sliceTo(&f_data_fim, 0).len > 0;
    const fim: i64 = if (tem_fim) lerHorario(std.mem.sliceTo(&f_data_fim, 0), std.mem.sliceTo(&f_hora_fim, 0)) orelse return null else 0;
    return .{
        .nome = std.mem.sliceTo(&f_nome, 0),
        .descricao = std.mem.sliceTo(&f_desc, 0),
        .tipo = f_tipo,
        .channel = if (f_tipo == .externo) 0 else f_canal,
        .local = std.mem.sliceTo(&f_local, 0),
        .inicio_s = inicio,
        .fim_s = fim,
        .recorrencia = eventos.recorrenciaDe(f_repete, inicio, w.utcOffset(inicio)),
    };
}

fn problemaTexto(p: eventos.Problema) []const u8 {
    return switch (p) {
        .nenhum => "",
        .nome => i18n.tr("Dê um nome ao evento (até 100 caracteres).", "Give the event a name (up to 100 characters)."),
        .descricao => i18n.tr("A descrição passa de 1000 caracteres.", "The description is over 1000 characters."),
        .local => i18n.tr("Diga onde vai ser.", "Say where it will be."),
        .canal => i18n.tr("Escolha o canal.", "Pick the channel."),
        .fim => i18n.tr("Um evento em outro lugar precisa da hora de terminar.", "An event somewhere else needs an end time."),
        .fim_antes => i18n.tr("O fim tem que ser depois do começo.", "The end has to be after the start."),
        .passado => i18n.tr("O começo já passou.", "The start is in the past."),
        .recorrencia => i18n.tr("O Discord não aceita essa repetição.", "Discord doesn't accept that repetition."),
    };
}

fn form(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, g: *const types.Guild) void {
    const x = r.x + 20;
    const iw = r.w - 40;
    var y = palco_ui.titulo(ctx, dl, r, if (f_editando != 0) i18n.tr("Editar evento", "Edit Event") else i18n.tr("Criar evento", "Create Event"), g.name);
    // A área rola: o formulário é mais alto que uma janela pequena.
    const area: d.Rect = .{ .x = r.x, .y = y - 4, .w = r.w, .h = r.bottom() - 64 - (y - 4) };
    if (ctx.hovering(area) and ctx.io.*.MouseWheel != 0 and !ctx.io.*.WantTextInput) rolagem -= ctx.io.*.MouseWheel * 40;
    c.ImDrawList_PushClipRect(dl, d.v(area.x, area.y), d.v(area.right(), area.bottom()), true);
    y -= rolagem;
    const y0 = y;
    // Onde.
    y = palco_ui.rotulo(ctx, dl, x, y, i18n.tr("Onde vai ser?", "Where will it be?"));
    const perm = tiposPermitidos(ctx, g.id);
    const tipos = [_]struct { t: eventos.Tipo, pt: []const u8, en: []const u8 }{
        .{ .t = .palco, .pt = "Canal de palco", .en = "Stage Channel" },
        .{ .t = .voz, .pt = "Canal de voz", .en = "Voice Channel" },
        .{ .t = .externo, .pt = "Outro lugar", .en = "Somewhere Else" },
    };
    var tx = x;
    for (tipos, 0..) |tp, k| {
        // Editando, o tipo fica o que dá para mudar (e o atual sempre aparece).
        if (!perm[k] and f_tipo != tp.t) continue;
        const lbl = i18n.tr(tp.pt, tp.en);
        const bw = d.width(ctx.ui.get(.medium), 13, lbl) + 24;
        const br: d.Rect = .{ .x = tx, .y = y, .w = bw, .h = 30 };
        const hb = d.hit(ctx, id_form + k, br);
        qa.mark(br, "event-type:{s}", .{@tagName(tp.t)});
        const on = f_tipo == tp.t;
        d.rect(dl, br, if (on) ctx.col(.accent).alpha(0.22) else if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.6), 15);
        d.border(dl, br, if (on) ctx.col(.accent) else ctx.col(.border), 15, 1);
        d.text(dl, ctx.ui.get(.medium), 13, br.x + 12, d.centerY(br, 13), if (on) ctx.col(.text) else ctx.col(.muted), lbl);
        if (hb.clicked and !on) {
            f_tipo = tp.t;
            f_canal = 0;
        }
        tx += bw + 8;
    }
    y += 40;
    if (f_tipo == .externo) {
        const ir: d.Rect = .{ .x = x, .y = y, .w = iw, .h = 36 };
        qa.mark(ir, "event-location", .{});
        _ = forum.textInput(ctx, dl, ir, "##ev-local", i18n.trZ("Endereço, link ou lugar", "Address, link or place").ptr, &f_local, 0);
        y += 46;
    } else {
        // Os canais do tipo, numa grade de botões.
        var cx = x;
        var any = false;
        var k_canal: usize = 0;
        for (ctx.store.channelsOf(g.id)) |id| {
            const cs = ctx.store.channel(id) orelse continue;
            if (cs.info.kind != .voice or cs.info.stage != (f_tipo == .palco)) continue;
            if (!eventos.podeCriar(f_tipo, ctx.store.channelPermissions(&cs.info)) and f_canal != id) continue;
            any = true;
            const lbl = d.utf8Prefix(cs.info.name, 40);
            const bw = @min(d.width(ctx.ui.get(.medium), 13, lbl) + 38, iw);
            if (cx + bw > x + iw) {
                cx = x;
                y += 36;
            }
            const br: d.Rect = .{ .x = cx, .y = y, .w = bw, .h = 30 };
            const hb = d.hit(ctx, id_form + 0x100 + k_canal, br);
            k_canal += 1;
            qa.mark(br, "event-channel:{d}", .{id});
            const on = f_canal == id;
            d.rect(dl, br, if (on) ctx.col(.accent).alpha(0.22) else if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.6), 8);
            d.border(dl, br, if (on) ctx.col(.accent) else ctx.col(.border), 8, 1);
            if (cs.info.stage) palco_ui.icone(dl, br.x + 14, br.y + 15, ctx.col(.muted).u()) else icons.speaker(dl, br.x + 14, br.y + 15, ctx.col(.muted).u());
            _ = d.textClipped(dl, ctx.ui.get(.medium), 13, br.x + 28, d.centerY(br, 13), if (on) ctx.col(.text) else ctx.col(.muted), lbl, bw - 34);
            if (hb.clicked) f_canal = id;
            cx += bw + 8;
        }
        if (!any) _ = d.textClipped(dl, ctx.ui.get(.regular), 13, x, y + 6, ctx.col(.faint), i18n.tr("Nenhum canal desse tipo em que você possa marcar.", "No channel of this type where you can schedule."), iw);
        y += 42;
    }
    // Nome e descrição.
    y = palco_ui.rotulo(ctx, dl, x, y, i18n.tr("Nome do evento", "Event name"));
    const nr: d.Rect = .{ .x = x, .y = y, .w = iw, .h = 36 };
    qa.mark(nr, "event-name", .{});
    _ = forum.textInput(ctx, dl, nr, "##ev-nome", i18n.trZ("Sobre o que é?", "What's it about?").ptr, &f_nome, 0);
    y += 46;
    y = palco_ui.rotulo(ctx, dl, x, y, i18n.tr("Descrição", "Description"));
    const dr: d.Rect = .{ .x = x, .y = y, .w = iw, .h = 80 };
    qa.mark(dr, "event-description", .{});
    d.rect(dl, dr, ctx.col(.rail).mix(ctx.col(.surface), 0.35), @max(ctx.th.radius, 2));
    c.ImGui_PushFontFloat(ctx.ui.get(.regular), 14);
    c.ImGui_SetCursorScreenPos(d.v(dr.x + 6, dr.y + 6));
    _ = c.ImGui_InputTextMultilineEx("##ev-desc", &f_desc, f_desc.len, d.v(dr.w - 12, dr.h - 12), c.ImGuiInputTextFlags_WordWrap, null, null);
    c.ImGui_PopFont();
    y += 90;
    // Quando (no fuso de quem usa).
    y = palco_ui.rotulo(ctx, dl, x, y, i18n.tr("Começa (data e hora local)", "Starts (local date and time)"));
    y = dataHora(ctx, dl, x, y, &f_data_ini, &f_hora_ini, "##ev-di", "##ev-hi", "event-start-date");
    y = palco_ui.rotulo(ctx, dl, x, y, if (f_tipo == .externo) i18n.tr("Termina", "Ends") else i18n.tr("Termina (opcional)", "Ends (optional)"));
    y = dataHora(ctx, dl, x, y, &f_data_fim, &f_hora_fim, "##ev-df", "##ev-hf", "event-end-date");
    // Repetir: um botão que passa pelas opções (todas a partir do dia do começo).
    y = palco_ui.rotulo(ctx, dl, x, y, i18n.tr("Repetir", "Repeat"));
    {
        const inicio = lerHorario(std.mem.sliceTo(&f_data_ini, 0), std.mem.sliceTo(&f_hora_ini, 0));
        var rb: [96]u8 = undefined;
        const lbl = if (inicio) |s| tempo.repeteNome(&rb, f_repete, s, w.utcOffset(s)) else i18n.tr("Não repete", "Does not repeat");
        const br: d.Rect = .{ .x = x, .y = y, .w = iw, .h = 34 };
        const hb = d.hit(ctx, id_form + 6, br);
        qa.mark(br, "event-repeat", .{});
        d.rect(dl, br, ctx.col(.rail).mix(ctx.col(.elevated), if (hb.hovered) 0.4 else 0.2), ctx.th.radius);
        d.border(dl, br, if (hb.hovered) ctx.col(.accent).alpha(0.6) else ctx.col(.border), ctx.th.radius, 1);
        _ = d.textClipped(dl, ctx.ui.get(.medium), 14, br.x + 12, d.centerY(br, 14), ctx.col(.text), lbl, br.w - 40);
        icons.chevron(dl, br.right() - 18, br.y + 17, ctx.col(.muted).u(), 1);
        if (hb.clicked and inicio != null) f_repete = @enumFromInt((@intFromEnum(f_repete) + 1) % (@intFromEnum(eventos.Repete.anual) + 1));
        y += 44;
    }
    // Capa.
    y = palco_ui.rotulo(ctx, dl, x, y, i18n.tr("Imagem de capa", "Cover image"));
    {
        var bx = x;
        const lbl = if (f_capa_arquivo != null) i18n.tr("Trocar imagem…", "Change image…") else i18n.tr("Escolher imagem…", "Choose image…");
        const br: d.Rect = .{ .x = bx, .y = y, .w = inbox.buttonWidth(ctx, lbl), .h = 28 };
        qa.mark(br, "event-cover", .{});
        if (inbox.button(ctx, dl, id_form + 7, br, lbl, false)) {
            f_picking = true;
            ctx.act(.pick_image);
        }
        bx += br.w + 8;
        if (f_capa_arquivo != null or (f_tinha_capa and !f_tirar_capa)) {
            const tl = i18n.tr("Tirar a capa", "Remove cover");
            const tr: d.Rect = .{ .x = bx, .y = y, .w = inbox.buttonWidth(ctx, tl), .h = 28 };
            if (inbox.button(ctx, dl, id_form + 8, tr, tl, true)) {
                if (f_capa_arquivo) |p| ca.free(p);
                f_capa_arquivo = null;
                f_tirar_capa = f_tinha_capa;
            }
            bx += tr.w + 8;
        }
        if (f_capa_arquivo) |p| {
            const nome = p[(if (std.mem.lastIndexOfAny(u8, p, "/\\")) |i| i + 1 else 0)..];
            _ = d.textClipped(dl, ctx.ui.get(.regular), 12.5, bx, y + 7, ctx.col(.muted), nome, @max(x + iw - bx, 0));
        }
        y += 40;
    }
    c.ImDrawList_PopClipRect(dl);
    const total = y - y0;
    rolagem = std.math.clamp(rolagem, 0, @max(total - area.h + 10, 0));
    // O que falta e os botões, sempre à vista.
    const rs = rascunho();
    const prob: eventos.Problema = if (rs) |*x_| eventos.conferir(x_, @divFloor(ctx.now_ms, 1000), f_editando == 0) else .nenhum;
    const data_ruim = rs == null;
    const msg_y = r.bottom() - 84;
    if (falha) |*fl| {
        _ = palco_ui.falhaLinha(ctx, dl, x, msg_y, iw, fl);
    } else if (data_ruim) {
        _ = d.textClipped(dl, ctx.ui.get(.regular), 12.5, x, msg_y, ctx.col(.danger), i18n.tr("Use datas como 2026-12-24 e horas como 20:30.", "Use dates like 2026-12-24 and times like 20:30."), iw);
    } else if (prob != .nenhum) _ = d.textClipped(dl, ctx.ui.get(.regular), 12.5, x, msg_y, ctx.col(.faint), problemaTexto(prob), iw);
    const ok_lbl = if (req != 0) i18n.tr("Salvando…", "Saving…") else if (f_editando != 0) i18n.tr("Salvar", "Save") else i18n.tr("Criar evento", "Create Event");
    const valido = req == 0 and !data_ruim and prob == .nenhum;
    switch (palco_ui.rodape(ctx, dl, r, id_form + 0x40, ok_lbl, .primario, valido, i18n.tr("Voltar", "Back"))) {
        1 => if (rs) |x_| enviar(ctx, g.id, x_),
        2 => {
            limparForm();
            vista = if (f_editando != 0) .evento else .lista;
            rolagem = 0;
        },
        else => {},
    }
}

fn dataHora(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, data: []u8, hora: []u8, id_d: [*:0]const u8, id_h: [*:0]const u8, mark: []const u8) f32 {
    const dr: d.Rect = .{ .x = x, .y = y, .w = 150, .h = 34 };
    qa.mark(dr, "{s}", .{mark});
    _ = forum.textInput(ctx, dl, dr, id_d, "2026-12-24", data, c.ImGuiInputTextFlags_CharsNoBlank);
    const hr: d.Rect = .{ .x = x + 160, .y = y, .w = 90, .h = 34 };
    _ = forum.textInput(ctx, dl, hr, id_h, "20:30", hora, c.ImGuiInputTextFlags_CharsNoBlank);
    return y + 44;
}

fn enviar(ctx: *d.Ctx, guild: Id, r: eventos.Rascunho) void {
    const capa: ve.Capa = if (f_capa_arquivo) |p| .{ .arquivo = ca.dupeSentinel(u8, p, 0) catch return } else if (f_tirar_capa) .tirar else .manter;
    const nome = ca.dupe(u8, std.mem.trim(u8, r.nome, " ")) catch "";
    const desc = ca.dupe(u8, std.mem.trim(u8, r.descricao, " \n")) catch "";
    const local = ca.dupe(u8, std.mem.trim(u8, r.local, " ")) catch "";
    falha = null;
    req = ve.novoReq();
    ctx.act(.{ .voz_eventos = .{ .salvar_evento = .{ .req = req, .guild = guild, .evento = f_editando, .e = .{
        .nome = nome,
        .descricao = desc,
        .tipo = r.tipo,
        .channel = r.channel,
        .local = local,
        .inicio_s = r.inicio_s,
        .fim_s = r.fim_s,
        .recorrencia = r.recorrencia,
        .capa = capa,
    } } } });
}

/// A imagem escolhida para a capa (só com o formulário aberto).
pub fn takePicked(st: *state.State, now_ms: i64, path: [:0]const u8) bool {
    if (!f_picking) return false;
    f_picking = false;
    if (st.popup != .eventos or vista != .form) return false;
    if (image_uri.mimeOf(path) == null) {
        st.showToast(now_ms, true, "use PNG, JPG, GIF ou WEBP", "use PNG, JPG, GIF or WEBP", .{});
        return true;
    }
    var info: c.SDL_PathInfo = undefined;
    if (!c.SDL_GetPathInfo(path.ptr, &info) or info.size > image_uri.max_bytes) {
        st.showToast(now_ms, true, "a imagem passa de 10 MB", "the image is over 10 MB", .{});
        return true;
    }
    if (f_capa_arquivo) |p| ca.free(p);
    f_capa_arquivo = ca.dupeSentinel(u8, path, 0) catch null;
    f_tirar_capa = false;
    return true;
}
