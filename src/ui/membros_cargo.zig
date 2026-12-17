//! "Membros por cargo", pelo menu do servidor (ui/popup.zig, a entrada 238 de
//! ui/servidor.zig) e pelo clique numa menção de cargo na conversa (ui/rich.zig): os
//! cargos do servidor com quantos membros conhecidos têm cada um e, num cargo, quem tem,
//! com a foto, o nome na cor do cargo e o nome de usuário (quando o app sabe), com uma
//! caixa de busca. O clique numa pessoa abre o perfil, como na lista de membros.
//!
//! De onde vêm as pessoas (core/membros_cargo.zig): do que o app já conhece (a lista de
//! membros, as respostas do op 8, os membros do READY e dos autores), sem pedir nada; o
//! aviso embaixo da busca diz quando pode faltar gente. Com "Gerenciar servidor", a busca
//! de membros do Discord filtrada pelo cargo (a mesma da aba Membros das configurações),
//! uma página por vez, com uma pausa entre elas, até `max_sozinho`; daí, "Carregar mais".
//! Nunca o op 8 em laço. Configurações → Recursos → "Membros por cargo" (role_members)
//! desliga a entrada e o clique na menção.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const w = @import("widgets.zig");
const i18n = @import("i18n.zig");
const anim = @import("anim.zig");
const icons = @import("icons.zig");
const dropdown = @import("dropdown.zig");
const popup = @import("popup.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const types = @import("../core/types.zig");
const sv = @import("../core/servidor.zig");
const mc = @import("../core/membros_cargo.zig");
const ui = @import("servidor.zig");
const dialogos = @import("servidor_dialogos.zig");
const Id = types.Id;
const ma = sv.membros;

const ca = std.heap.c_allocator;

// --- Estado ------------------------------------------------------------------------------

var guild: Id = 0;
/// O cargo aberto (0 = a lista dos cargos).
var cargo: Id = 0;
var busca_buf: [mc.max_consulta + 1]u8 = @splat(0);
/// A caixa de busca ganha o foco no quadro seguinte (abriu, ou trocou de lista).
var focar = false;
/// A lista nova começa do topo.
var topo = false;

/// Quanto tempo o que veio do Store vale antes de contar de novo (cargos dados e
/// tirados, gente que chegou pela lista de membros).
const refaz_ms: i64 = 1500;

// A lista dos cargos: os do servidor (sem o @everyone), de cima para baixo, e quantos
// membros conhecidos têm cada um.
var cargos_ids: std.ArrayList(Id) = .empty;
var contagem: std.AutoHashMapUnmanaged(Id, u32) = .empty;
var conhecidos: u32 = 0;
var contagem_de: struct { guild: Id = 0, n: usize = 0, ms: i64 = 0 } = .{};

// Quem tem o cargo aberto, na ordem do nome, e as linhas que a busca deixa.
var linhas: std.ArrayList(mc.Linha) = .empty;
var linhas_de: struct { guild: Id = 0, cargo: Id = 0, remoto: bool = false, n: usize = 0, ms: i64 = 0 } = .{};
var cortado = false;
var ids_tmp: std.ArrayList(Id) = .empty;
var visiveis: std.ArrayList(u32) = .empty;
var visiveis_q: mc.Consulta = .{};
var visiveis_filtro: mc.FiltroMembros = .{};
var visiveis_rev: u32 = std.math.maxInt(u32);
var linhas_rev: u32 = 0;

var filtro_cargos: mc.FiltroCargos = .{};
var filtro_membros: mc.FiltroMembros = .{};
var ordem_aplicada: mc.OrdemCargos = .hierarquia;
var dd_ordem: u8 = 0;

/// A busca de membros do Discord (com "Gerenciar servidor") do cargo aberto.
const Remoto = struct {
    cargo: Id = 0,
    req: u32 = 0,
    ids: std.ArrayList(Id) = .empty,
    vistos: std.AutoHashMapUnmanaged(Id, void) = .empty,
    total: u32 = 0,
    proximo: ?ma.Cursor = null,
    /// Quando a próxima página pode sair sozinha (0 = acabou de chegar uma: a pausa conta
    /// do próximo quadro).
    proximo_ms: i64 = 0,
    chegou: bool = false,
    carregado: bool = false,
    indexando: bool = false,
    falhou: ?ui.Falha = null,

    fn limpar(r: *Remoto) void {
        r.ids.deinit(ca);
        r.vistos.deinit(ca);
        r.* = .{};
    }
};
var remoto: Remoto = .{};
/// Os nomes de usuário que a busca do Discord trouxe (o Store não guarda o de todo mundo).
var usuarios: std.AutoHashMapUnmanaged(Id, []u8) = .empty;
/// O total exato de cada cargo, quando a busca do Discord já contou.
var totais: std.AutoHashMapUnmanaged(Id, u32) = .empty;

fn limpar() void {
    remoto.limpar();
    var it = usuarios.valueIterator();
    while (it.next()) |v| ca.free(v.*);
    usuarios.clearAndFree(ca);
    totais.clearAndFree(ca);
    cargos_ids.clearAndFree(ca);
    contagem.clearAndFree(ca);
    linhas.clearAndFree(ca);
    visiveis.clearAndFree(ca);
    ids_tmp.clearAndFree(ca);
    contagem_de = .{};
    linhas_de = .{};
    conhecidos = 0;
    cortado = false;
    guild = 0;
    cargo = 0;
    filtro_cargos = .{};
    filtro_membros = .{};
    visiveis_filtro = .{};
    ordem_aplicada = .hierarquia;
}

// --- Abrir --------------------------------------------------------------------------------

pub fn ligado(ctx: *const d.Ctx) bool {
    return ctx.st.settings.role_members;
}

/// A entrada no menu do servidor: ligado, e o servidor tem algum cargo além do @everyone.
pub fn disponivel(ctx: *d.Ctx, gid: Id) bool {
    if (!ligado(ctx) or ctx.store.guild(gid) == null) return false;
    var it = ctx.store.roles.valueIterator();
    while (it.next()) |r| if (r.guild == gid and r.id != gid) return true;
    return false;
}

/// O servidor de uma menção de cargo que abre a lista (null: fica como era, sem clique).
pub fn servidorDaMencao(ctx: *d.Ctx, role: Id) ?Id {
    if (!ligado(ctx) or ctx.pip) return null;
    const r = ctx.store.roles.get(role) orelse return null;
    if (r.id == r.guild or ctx.store.guild(r.guild) == null) return null;
    return r.guild;
}

/// Abre a lista do servidor `gid`, já no cargo `role` (0 = a lista dos cargos).
pub fn abrir(ctx: *d.Ctx, gid: Id, role: Id) void {
    if (gid != guild) limpar();
    guild = gid;
    escolher(ctx, role);
    dialogos.abrir(ctx, .membros_cargo, gid);
}

/// Com "Gerenciar servidor", a busca de membros do Discord (a mesma da aba Membros).
fn podeBuscar(ctx: *d.Ctx) bool {
    return ui.euEm(ctx.store, guild).tem(sv.bit.manage_guild);
}

fn escolher(ctx: *d.Ctx, role: Id) void {
    cargo = role;
    @memset(&busca_buf, 0);
    filtro_membros = .{};
    focar = true;
    topo = true;
    linhas_de = .{};
    remoto.limpar();
    dropdown.close();
    if (role != 0 and podeBuscar(ctx)) {
        remoto.cargo = role;
        pedir(ctx, null);
    }
}

fn pedir(ctx: *d.Ctx, depois: ?ma.Cursor) void {
    remoto.req = ui.novoReq();
    remoto.falhou = null;
    remoto.indexando = false;
    ctx.act(.{ .servidor = .{ .membros = .{ .req = remoto.req, .guild = guild, .busca = mc.busca(remoto.cargo, depois) } } });
}

/// Uma página da busca do Discord (ui/servidor.zig `delivered`). As pessoas já foram para
/// o Store na rede (nome, foto, cargos); aqui ficam a ordem de chegada e o nome de usuário.
pub fn deliver(e: sv.Event) bool {
    switch (e) {
        .membros => |x| {
            if (x.req == 0 or x.req != remoto.req) return false;
            remoto.req = 0;
            defer ma.freeMembros(ca, x.list);
            if (!x.ok) {
                remoto.indexando = x.indexando;
                if (!x.indexando) remoto.falhou = .{ .status = x.status, .code = x.code };
                return true;
            }
            for (x.list) |*m| {
                const gop = remoto.vistos.getOrPut(ca, m.id) catch continue;
                if (!gop.found_existing) remoto.ids.append(ca, m.id) catch {};
                if (m.usuario.len == 0) continue;
                const ug = usuarios.getOrPut(ca, m.id) catch continue;
                if (ug.found_existing) ca.free(ug.value_ptr.*);
                // O texto passa para cá (a lista é solta logo abaixo).
                ug.value_ptr.* = @constCast(m.usuario);
                m.usuario = "";
            }
            remoto.total = x.total;
            totais.put(ca, remoto.cargo, x.total) catch {};
            remoto.proximo = ma.proximaDe(x.list, x.veio, mc.pagina_cargo);
            remoto.carregado = true;
            remoto.chegou = true;
            return true;
        },
        else => return false,
    }
}

// --- Os dados -----------------------------------------------------------------------------

/// Os nossos cargos inteiros (o Store guarda só os mais altos de cada pessoa).
fn eu(ctx: *d.Ctx) ?mc.Eu {
    const l = ctx.store.my_roles.get(guild) orelse return null;
    return .{ .id = ctx.store.me, .cargos = l };
}

/// Quantos membros o servidor tem (0 = não sabe): o que veio com ele e o da lista de membros.
fn totalServidor(ctx: *d.Ctx) u32 {
    const mc_g: u32 = if (ctx.store.guild(guild)) |g| g.member_count else 0;
    const ml = ctx.store.memberList(guild) orelse return mc_g;
    return mc.totalServidor(mc_g, if (ml.synced) ml.total else null, ml.list_id);
}

fn contar(ctx: *d.Ctx) void {
    const n = ctx.store.members.count();
    const mudou_ordem = ordem_aplicada != filtro_cargos.ordem;
    if (!mudou_ordem and contagem_de.guild == guild and contagem_de.n == n and ctx.now_ms - contagem_de.ms < refaz_ms) return;
    contagem_de = .{ .guild = guild, .n = n, .ms = ctx.now_ms };
    ordem_aplicada = filtro_cargos.ordem;
    conhecidos = mc.contar(ca, &ctx.store.members, guild, eu(ctx), &contagem) catch conhecidos;
    // Os cargos do servidor na ordem escolhida pelo filtro.
    var lst: std.ArrayList(mc.CargoLinha) = .empty;
    defer lst.deinit(ca);
    var it = ctx.store.roles.valueIterator();
    while (it.next()) |r| if (r.guild == guild and r.id != guild) {
        const cnt = totais.get(r.id) orelse contagem.get(r.id) orelse 0;
        lst.append(ca, mc.CargoLinha.de(r.*, cnt)) catch {};
    };
    mc.ordenarCargos(lst.items, filtro_cargos.ordem);
    cargos_ids.clearRetainingCapacity();
    for (lst.items) |r| cargos_ids.append(ca, r.id) catch {};
}

/// Como a pessoa aparece: o nome do servidor e, embaixo, o nome de usuário (quando o app
/// sabe) ou o nome global, se o apelido é outro.
const Nomes = struct { nome: []const u8, sub: []const u8, usuario: bool };

fn nomesDe(ctx: *d.Ctx, uid: Id, idb: []u8) Nomes {
    const u = ctx.store.user(uid);
    const nome = ctx.store.nameIn(guild, uid) orelse (std.fmt.bufPrint(idb, "{d}", .{uid}) catch "?");
    const un: []const u8 = usuarios.get(uid) orelse
        (if (ctx.store.profile(uid, guild)) |p| p.username else if (ctx.store.profile(uid, 0)) |p| p.username else "");
    if (un.len > 0) return .{ .nome = nome, .sub = un, .usuario = true };
    if (u) |x| if (!std.mem.eql(u8, x.name, nome)) return .{ .nome = nome, .sub = x.name, .usuario = false };
    return .{ .nome = nome, .sub = "", .usuario = false };
}

fn usaRemoto() bool {
    return remoto.cargo == cargo and cargo != 0 and remoto.falhou == null and !remoto.indexando;
}

/// Quem tem o cargo aberto, na ordem do nome (refeito quando muda o que o Store ou a busca
/// sabem, e a cada `refaz_ms`).
fn montar(ctx: *d.Ctx) void {
    const rem = usaRemoto();
    const n = if (rem) remoto.ids.items.len else ctx.store.members.count();
    const k = linhas_de;
    if (k.guild == guild and k.cargo == cargo and k.remoto == rem and k.n == n and ctx.now_ms - k.ms < refaz_ms) return;
    linhas_de = .{ .guild = guild, .cargo = cargo, .remoto = rem, .n = n, .ms = ctx.now_ms };
    const ids: []const Id = if (rem) remoto.ids.items else blk: {
        mc.doCargo(ca, &ctx.store.members, guild, cargo, eu(ctx), &ids_tmp) catch {};
        cortado = mc.talvezCortado(&ctx.store.members, &ctx.store.roles, guild, cargo);
        break :blk ids_tmp.items;
    };
    linhas.clearRetainingCapacity();
    linhas.ensureTotalCapacity(ca, ids.len) catch return;
    var idb: [24]u8 = undefined;
    for (ids) |uid| linhas.appendAssumeCapacity(.de(uid, nomesDe(ctx, uid, &idb).nome));
    mc.ordenar(linhas.items);
    linhas_rev +%= 1;
}

/// As linhas que a busca e os filtros deixam (refeito quando a busca, os filtros ou a lista mudam).
fn filtrar(ctx: *d.Ctx, q: *const mc.Consulta) void {
    if (visiveis_rev == linhas_rev and std.meta.eql(visiveis_filtro, filtro_membros) and std.mem.eql(u8, visiveis_q.texto(), q.texto())) return;
    visiveis_rev = linhas_rev;
    visiveis_q = q.*;
    visiveis_filtro = filtro_membros;
    visiveis.clearRetainingCapacity();
    var idb: [24]u8 = undefined;
    for (linhas.items, 0..) |l, i| {
        const u = ctx.store.user(l.id);
        if (filtro_membros.ativo()) {
            const st = if (u) |x| x.status else types.Status.offline;
            const bot = if (u) |x| x.bot else false;
            if (!filtro_membros.passa(st, bot)) continue;
        }
        if (!q.vazia()) {
            const nm = nomesDe(ctx, l.id, &idb);
            if (!mc.combina(q, &.{ nm.nome, nm.sub, if (u) |x| x.name else "" })) continue;
        }
        visiveis.append(ca, @intCast(i)) catch {};
    }
}

// --- A janela -----------------------------------------------------------------------------

pub fn dialogo(ctx: *d.Ctx, gid: Id) void {
    const g = ctx.store.guild(gid) orelse return popup.close(ctx);
    if (!ligado(ctx)) return popup.close(ctx);
    if (gid != guild) {
        limpar();
        guild = gid;
    }
    if (cargo != 0 and ctx.store.roles.get(cargo) == null) cargo = 0;
    const r = forum.dialogRect(ctx, 480, 620);
    const dl = popup.beginWindow("##sv-dialogo", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "membros-cargo", .{});
    contar(ctx);
    if (cargo != 0) montar(ctx);
    const x = r.x + 20;
    const iw = r.w - 40;
    var tb: [300]u8 = undefined;
    var y: f32 = undefined;
    if (cargo == 0) {
        y = dialogos.titulo(ctx, dl, r, i18n.tr("Membros por cargo", "Role Members"), d.utf8Prefix(g.name, 100));
    } else {
        const role = ctx.store.roles.get(cargo).?;
        w.roleDot(ctx, dl, x + 6, r.y + 30, 6, role, ctx.col(.muted));
        _ = d.textClipped(dl, ctx.ui.get(.bold), 18, x + 20, r.y + 18, ctx.col(.text), role.name, iw - 20);
        _ = d.textClipped(dl, ctx.ui.get(.regular), 13.5, x, r.y + 48, ctx.col(.muted), contaCargo(&tb), iw);
        y = r.y + 76;
    }
    // A busca.
    const sr: d.Rect = .{ .x = x, .y = y, .w = iw, .h = 34 };
    qa.mark(sr, "membros-cargo-busca", .{});
    if (focar) {
        focar = false;
        c.ImGui_SetKeyboardFocusHere();
    }
    const hint = if (cargo == 0) i18n.trZ("Buscar cargos", "Search roles") else i18n.trZ("Buscar membros", "Search members");
    _ = forum.textInput(ctx, dl, sr, "##membros-cargo-busca", hint.ptr, &busca_buf, 0);
    y = sr.bottom() + 10;
    const q = mc.Consulta.de(std.mem.sliceTo(&busca_buf, 0));

    const foot: f32 = 62;
    if (cargo == 0) listaCargos(ctx, dl, x, y, iw, r.bottom() - foot, &q) else listaMembros(ctx, dl, x, y, iw, r.bottom() - foot, &q);
    ctx.dl = dl;

    // O pé: voltar para os cargos e fechar.
    const fy = r.bottom() - 50;
    if (cargo != 0) {
        const lbl = i18n.tr("Voltar", "Back");
        const br: d.Rect = .{ .x = x, .y = fy, .w = d.width(ctx.ui.get(.semibold), 14, lbl) + 32, .h = 34 };
        qa.mark(br, "membros-cargo-voltar", .{});
        if (ui.botaoEm(ctx, dl, 0x6f02, br, lbl, .suave, true)) escolher(ctx, 0);
    }
    const fl = i18n.tr("Pronto", "Done");
    const fw = d.width(ctx.ui.get(.semibold), 14, fl) + 32;
    const fr: d.Rect = .{ .x = r.right() - 20 - fw, .y = fy, .w = fw, .h = 34 };
    qa.mark(fr, "sv-dlg-ok", .{});
    if (ui.botaoEm(ctx, dl, 0x6f03, fr, fl, .primario, true)) popup.close(ctx);
}

/// "12 membros", embaixo do nome do cargo aberto.
fn contaCargo(buf: []u8) []const u8 {
    if (usaRemoto() and !remoto.carregado) return i18n.tr("Carregando…", "Loading…");
    const n: u32 = if (usaRemoto()) remoto.total else @intCast(linhas.items.len);
    return i18n.plural(buf, n, "{d} membro", "{d} membros", "{d} member", "{d} members", .{n});
}

/// O aviso de que pode faltar gente, embaixo da busca. Devolve a altura usada.
fn aviso(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, iw: f32, comp: mc.Completude, n: usize) f32 {
    var b: [600]u8 = undefined;
    const t = switch (comp) {
        .completo => return 0,
        .parcial => i18n.plural(&b, n, "Mostrando o {d} membro que o app já viu; o Discord não manda a lista inteira para contas comuns em servidores grandes.", "Mostrando os {d} membros que o app já viu; o Discord não manda a lista inteira para contas comuns em servidores grandes.", "Showing the {d} member the app has seen; Discord doesn't send the full list to regular accounts in big servers.", "Showing the {d} members the app has seen; Discord doesn't send the full list to regular accounts in big servers.", .{n}),
        .cortado => i18n.fmt(&b, "Pode faltar quem tem muitos cargos: o app guarda só os {d} mais altos de cada pessoa.", "People with many roles may be missing: the app only keeps each person's {d} highest roles.", .{mc.guardados}),
    };
    const h = inbox.wrapText(dl, ctx.ui.get(.regular), 12.5, x, y, iw, t, 4, ctx.col(.muted));
    qa.mark(.{ .x = x, .y = y, .w = iw, .h = h }, "membros-cargo-aviso", .{});
    return h + 8;
}

/// Chip compacto de filtro (liga/desliga).
fn chip(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, x: f32, y: f32, max_w: f32, label: []const u8, on: bool, mark: []const u8) struct { clicked: bool, w: f32 } {
    const f = ctx.ui.get(.medium);
    const cw = @min(d.width(f, 12, label) + 20, max_w);
    if (cw < 24) return .{ .clicked = false, .w = 0 };
    const r: d.Rect = .{ .x = x, .y = y, .w = cw, .h = 26 };
    const hb = d.hit(ctx, id, r);
    qa.mark(r, "{s}", .{mark});
    d.rect(dl, r, if (on) ctx.col(.accent).alpha(0.2) else if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.55), 13);
    d.border(dl, r, if (on) ctx.col(.accent) else ctx.col(.border), 13, 1);
    _ = d.textClipped(dl, f, 12, r.x + 10, d.centerY(r, 12), if (on) ctx.col(.text) else ctx.col(.muted), label, r.w - 20);
    return .{ .clicked = hb.clicked, .w = cw };
}

fn ordemTexto(ord: mc.OrdemCargos) []const u8 {
    return switch (ord) {
        .hierarquia => i18n.tr("Hierarquia", "Hierarchy"),
        .membros => i18n.tr("Mais membros", "Most members"),
        .nome => i18n.tr("A–Z", "A–Z"),
    };
}

fn listaCargos(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y0: f32, iw: f32, bottom: f32, q: *const mc.Consulta) void {
    var y = y0;
    // Barra de filtros e ordenação.
    const ord_lbl = ordemTexto(filtro_cargos.ordem);
    const ord_w = @min(d.width(ctx.ui.get(.medium), 12, ord_lbl) + 32, iw * 0.42);
    const or_r: d.Rect = .{ .x = x + iw - ord_w, .y = y, .w = ord_w, .h = 26 };
    const key = @intFromPtr(&dd_ordem);
    const open = dropdown.isOpen(key);
    const oh = d.hit(ctx, 0x6f08, or_r);
    qa.mark(or_r, "membros-cargo-ordem", .{});
    d.rect(dl, or_r, if (open or filtro_cargos.ordem != .hierarquia) ctx.col(.accent).alpha(0.16) else if (oh.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.55), 13);
    d.border(dl, or_r, if (open or filtro_cargos.ordem != .hierarquia) ctx.col(.accent) else ctx.col(.border), 13, 1);
    _ = d.textClipped(dl, ctx.ui.get(.medium), 12, or_r.x + 10, d.centerY(or_r, 12), ctx.col(.text), ord_lbl, or_r.w - 26);
    icons.chevron(dl, or_r.right() - 12, or_r.y + or_r.h / 2, ctx.col(.muted).u(), if (open) 1 else 0);
    if (oh.clicked) dropdown.toggle(key);
    if (dropdown.begin(ctx, key, or_r, @max(or_r.w, 150), 3 * 28)) |dd_c| {
        var dd = dd_c;
        defer dd.end();
        const opcoes = [_]mc.OrdemCargos{ .hierarquia, .membros, .nome };
        for (opcoes) |op| {
            const row = dd.row(28, filtro_cargos.ordem == op);
            _ = d.textClipped(dd.dl, ctx.ui.get(.medium), 13, row.rect.x + 10, d.centerY(row.rect, 13), ctx.col(.text), ordemTexto(op), row.rect.w - 20);
            if (row.hit.clicked) {
                filtro_cargos.ordem = op;
                topo = true;
                dropdown.close();
            }
        }
    }

    var fx = x;
    const room = or_r.x - 8;
    const c1 = chip(ctx, dl, 0x6f06, fx, y, @max(room - fx, 0), i18n.tr("Com membros", "Non-empty"), filtro_cargos.esconder_vazios, "membros-cargo-filtro-vazios");
    if (c1.clicked) {
        filtro_cargos.esconder_vazios = !filtro_cargos.esconder_vazios;
        topo = true;
    }
    fx += c1.w + 6;
    const c2 = chip(ctx, dl, 0x6f07, fx, y, @max(room - fx, 0), i18n.tr("Sem bots", "Hide bots"), filtro_cargos.esconder_bots, "membros-cargo-filtro-bots");
    if (c2.clicked) {
        filtro_cargos.esconder_bots = !filtro_cargos.esconder_bots;
        topo = true;
    }
    y += 34;

    y += aviso(ctx, dl, x, y, iw, if (mc.completude(conhecidos, totalServidor(ctx), false) == .completo) .completo else .parcial, conhecidos);
    const lr: d.Rect = .{ .x = x - 4, .y = y, .w = iw + 8, .h = bottom - y };
    const ldl = d.beginRegion(ctx, "##membros-cargo-cargos", lr, 0);
    ctx.dl = ldl;
    if (topo) {
        topo = false;
        c.ImGui_SetScrollY(0);
    }
    var ly = c.ImGui_GetCursorScreenPos().y;
    var mostrados: usize = 0;
    var nb: [16]u8 = undefined;
    for (cargos_ids.items, 0..) |rid, i| {
        const role = ctx.store.roles.get(rid) orelse continue;
        const n = totais.get(rid) orelse contagem.get(rid) orelse 0;
        if (!filtro_cargos.passa(role, n)) continue;
        if (!mc.combina(q, &.{role.name})) continue;
        mostrados += 1;
        const rr: d.Rect = .{ .x = x, .y = ly, .w = iw, .h = 36 };
        ly += 38;
        if (rr.bottom() < lr.y or rr.y > lr.bottom()) continue;
        const hb = d.hit(ctx, 0x6f10 + i, rr);
        qa.mark(rr, "membros-cargo:{d}", .{rid});
        if (hb.hovered) d.rect(ldl, rr, ctx.col(.hover), ctx.th.radius);
        w.roleDot(ctx, ldl, rr.x + 16, rr.y + rr.h / 2, 5, role, ctx.col(.muted));
        const nt = std.fmt.bufPrint(&nb, "{d}", .{n}) catch "";
        const nw = d.width(ctx.ui.get(.medium), 13.5, nt);
        _ = d.textClipped(ldl, ctx.ui.get(.medium), 14.5, rr.x + 30, d.centerY(rr, 14.5), ctx.col(.text), role.name, rr.w - 30 - nw - 40);
        d.text(ldl, ctx.ui.get(.medium), 13.5, rr.right() - 30 - nw, d.centerY(rr, 13.5), ctx.col(.muted), nt);
        seta(ldl, rr.right() - 14, rr.y + rr.h / 2, ctx.col(.faint));
        if (hb.clicked) escolher(ctx, rid);
    }
    if (mostrados == 0) {
        const msg = if (cargos_ids.items.len == 0)
            i18n.tr("Este servidor não tem cargos.", "This server has no roles.")
        else if (filtro_cargos.ativo() and q.vazia())
            i18n.tr("Nenhum cargo com esses filtros.", "No roles match these filters.")
        else
            i18n.tr("Nenhum cargo com esse nome.", "No role with that name.");
        _ = d.textClipped(ldl, ctx.ui.get(.regular), 14, x + 4, ly + 6, ctx.col(.muted), msg, iw - 8);
        ly += 30;
    }
    d.endRegion(ctx, ly + 4, lr.x);
}

/// A setinha ">" no fim da linha de um cargo.
fn seta(dl: *c.ImDrawList, cx: f32, cy: f32, col: d.Rgba) void {
    d.line(dl, cx - 2.5, cy - 5, cx + 2.5, cy, col, 1.6);
    d.line(dl, cx + 2.5, cy, cx - 2.5, cy + 5, col, 1.6);
}

fn listaMembros(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y0: f32, iw: f32, bottom: f32, q: *const mc.Consulta) void {
    var y = y0;
    // A busca do Discord: a primeira página, as que seguem sozinhas (com a pausa) e o porquê
    // quando não deu (aí a lista é a do que o app conhece).
    if (remoto.cargo == cargo and cargo != 0) {
        if (remoto.chegou) {
            remoto.chegou = false;
            remoto.proximo_ms = ctx.now_ms + mc.pausa_ms;
        }
        if (remoto.req == 0) if (remoto.proximo) |cur| if (mc.continuaSozinho(remoto.ids.items.len, true)) {
            if (ctx.now_ms >= remoto.proximo_ms) pedir(ctx, cur) else anim.at(remoto.proximo_ms);
        };
        if (remoto.indexando) {
            y += inbox.wrapText(dl, ctx.ui.get(.regular), 12.5, x, y, iw, i18n.tr("O Discord ainda está montando a lista de membros deste servidor. Tente de novo em alguns segundos.", "Discord is still indexing this server's members. Try again in a few seconds."), 3, ctx.col(.muted)) + 6;
        } else if (remoto.falhou) |f| {
            y += ui.falhaLinha(ctx, dl, x, y, iw, f) + 6;
        }
        if (remoto.indexando or remoto.falhou != null) {
            const lbl = i18n.tr("Tentar de novo", "Try Again");
            const br: d.Rect = .{ .x = x, .y = y, .w = d.width(ctx.ui.get(.semibold), 14, lbl) + 32, .h = 30 };
            qa.mark(br, "membros-cargo-de-novo", .{});
            if (ui.botaoEm(ctx, dl, 0x6f04, br, lbl, .suave, remoto.req == 0)) {
                remoto.limpar();
                remoto.cargo = cargo;
                pedir(ctx, null);
            }
            y += 40;
        }
    }
    const rem = usaRemoto();
    if (rem and !remoto.carregado) {
        w.typingDots(dl, x + 20, y + 14, ctx.col(.muted), ctx.now_ms);
        return;
    }
    montar(ctx);
    // Filtros de membros: presença e bots.
    {
        var fx = x;
        const fim = x + iw;
        const c1 = chip(ctx, dl, 0x6f09, fx, y, @max(fim - fx, 0), i18n.tr("Online", "Online"), filtro_membros.presenca == .online, "membros-cargo-filtro-online");
        if (c1.clicked) {
            filtro_membros.presenca = if (filtro_membros.presenca == .online) .todos else .online;
            topo = true;
        }
        fx += c1.w + 6;
        const c2 = chip(ctx, dl, 0x6f0a, fx, y, @max(fim - fx, 0), i18n.tr("Offline", "Offline"), filtro_membros.presenca == .offline, "membros-cargo-filtro-offline");
        if (c2.clicked) {
            filtro_membros.presenca = if (filtro_membros.presenca == .offline) .todos else .offline;
            topo = true;
        }
        fx += c2.w + 6;
        const c3 = chip(ctx, dl, 0x6f0b, fx, y, @max(fim - fx, 0), i18n.tr("Sem bots", "Hide bots"), filtro_membros.tipo == .humanos, "membros-cargo-filtro-humanos");
        if (c3.clicked) {
            filtro_membros.tipo = if (filtro_membros.tipo == .humanos) .todos else .humanos;
            topo = true;
        }
        fx += c3.w + 6;
        const c4 = chip(ctx, dl, 0x6f0c, fx, y, @max(fim - fx, 0), i18n.tr("Só bots", "Bots only"), filtro_membros.tipo == .bots, "membros-cargo-filtro-so-bots");
        if (c4.clicked) {
            filtro_membros.tipo = if (filtro_membros.tipo == .bots) .todos else .bots;
            topo = true;
        }
        y += 34;
    }
    filtrar(ctx, q);
    if (!rem) {
        const comp = mc.completude(conhecidos, totalServidor(ctx), cortado);
        y += aviso(ctx, dl, x, y, iw, comp, linhas.items.len);
    } else if (remoto.proximo != null) {
        // Parou de seguir sozinha (ou ainda está vindo): quantos já vieram.
        var pb: [160]u8 = undefined;
        const t = i18n.fmt(&pb, "Mostrando {d} de {d}", "Showing {d} of {d}", .{ remoto.ids.items.len, remoto.total });
        _ = d.textClipped(dl, ctx.ui.get(.regular), 12.5, x, y, ctx.col(.muted), t, iw);
        y += 22;
    }

    const lr: d.Rect = .{ .x = x - 4, .y = y, .w = iw + 8, .h = bottom - y };
    const ldl = d.beginRegion(ctx, "##membros-cargo-membros", lr, 0);
    ctx.dl = ldl;
    if (topo) {
        topo = false;
        c.ImGui_SetScrollY(0);
    }
    var ly = c.ImGui_GetCursorScreenPos().y;
    var idb: [24]u8 = undefined;
    const meu_servidor = guild == ctx.st.guild;
    for (visiveis.items) |li| {
        const uid = linhas.items[li].id;
        const rr: d.Rect = .{ .x = x, .y = ly, .w = iw, .h = 44 };
        ly += 46;
        if (rr.bottom() < lr.y or rr.y > lr.bottom()) continue;
        const hb = d.hit(ctx, @truncate(uid), rr);
        qa.mark(rr, "membros-cargo-membro:{d}", .{uid});
        if (hb.hovered) d.rect(ldl, rr, ctx.col(.hover), ctx.th.radius);
        const u = ctx.store.user(uid);
        const nm = nomesDe(ctx, uid, &idb);
        w.avatarIn(ctx, ldl, guild, rr.x + 24, rr.y + rr.h / 2, 32, uid, .circle, null, 1);
        if (u) |usr| if (usr.status != .offline) {
            const dx = rr.x + 35;
            const dy = rr.y + rr.h / 2 + 11;
            d.circle(ldl, dx, dy, 6.2, ctx.col(.elevated));
            d.circle(ldl, dx, dy, 4.4, w.statusColor(ctx, usr.status));
        };
        const room = rr.w - 56 - w.botTagSpace(ctx, u, false);
        const ny = if (nm.sub.len > 0) rr.y + 4 else d.centerY(rr, 15);
        const nw = w.nameText(ctx, ldl, ctx.ui.get(.semibold), 15, rr.x + 48, ny, w.nameColor(ctx, guild, uid), guild, uid, nm.nome, room);
        _ = w.botTag(ctx, ldl, rr.x + 48 + nw, ny + 9, u, false, 1);
        if (nm.sub.len > 0) {
            var sb: [80]u8 = undefined;
            const sub = if (nm.usuario) std.fmt.bufPrint(&sb, "@{s}", .{d.utf8Prefix(nm.sub, 64)}) catch nm.sub else nm.sub;
            _ = d.textClipped(ldl, ctx.ui.get(.regular), 12.5, rr.x + 48, rr.y + 24, ctx.col(.muted), sub, rr.w - 56);
        }
        // Como na lista de membros: o clique abre o perfil, o botão direito o menu da pessoa
        // (só no servidor aberto: as ações do menu valem para ele).
        if (hb.clicked) ctx.popup(.{ .profile = .{ .user = uid, .x = rr.x + 40, .y = rr.y, .guild = guild } });
        if (hb.right and meu_servidor) ctx.popup(.{ .menu = .{ .kind = .user, .id = uid, .x = ctx.mouse.x, .y = ctx.mouse.y } });
    }
    if (visiveis.items.len == 0) {
        const t = if (linhas.items.len > 0)
            (if (filtro_membros.ativo() and q.vazia()) i18n.tr("Ninguém com esses filtros.", "Nobody matches these filters.") else i18n.tr("Ninguém com esse nome.", "Nobody with that name."))
        else if (rem)
            i18n.tr("Ninguém tem este cargo.", "Nobody has this role.")
        else
            i18n.tr("Ninguém que o app conheça tem este cargo.", "Nobody the app knows has this role.");
        _ = d.textClipped(ldl, ctx.ui.get(.regular), 14, x + 4, ly + 6, ctx.col(.muted), t, iw - 8);
        ly += 30;
    }
    // Passou do que segue sozinho: o resto só no clique.
    if (rem) if (remoto.proximo) |cur| if (!mc.continuaSozinho(remoto.ids.items.len, true)) {
        const lbl = if (remoto.req != 0) i18n.tr("Carregando…", "Loading…") else i18n.tr("Carregar mais", "Load More");
        const br: d.Rect = .{ .x = x, .y = ly + 6, .w = d.width(ctx.ui.get(.semibold), 14, lbl) + 32, .h = 32 };
        qa.mark(br, "membros-cargo-mais", .{});
        if (ui.botaoEm(ctx, ldl, 0x6f05, br, lbl, .suave, remoto.req == 0)) pedir(ctx, cur);
        ly += 46;
    };
    d.endRegion(ctx, ly + 4, lr.x);
}
