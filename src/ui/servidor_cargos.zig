//! Cargos do servidor (lista na ordem, criar, editar nome, cor, separado,
//! mencionável e as permissões agrupadas como no Discord, reordenar e excluir) e
//! as permissões de um canal (exceções por cargo ou pessoa: permitir, negar ou
//! herdar). Quem pode mexer em quê sai de core/servidor.zig: ninguém mexe num cargo
//! do mesmo nível ou acima do seu (só o dono), nem dá o que não tem.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const w = @import("widgets.zig");
const i18n = @import("i18n.zig");
const icons = @import("icons.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const dropdown = @import("dropdown.zig");
const types = @import("../core/types.zig");
const sv = @import("../core/servidor.zig");
const Store = @import("../core/store.zig").Store;
const State = @import("state.zig").State;
const ui = @import("servidor.zig");
const dialogos = @import("servidor_dialogos.zig");
const Id = types.Id;

const ca = std.heap.c_allocator;
const bit = sv.bit;

// --- A lista dos cargos -------------------------------------------------------------------

/// IDs dos cargos do servidor, de cima para baixo (o @everyone por último). Refeita
/// quando o Store muda (`rev`), não a cada quadro.
var ids: std.ArrayList(Id) = .empty;
var ids_rev: u32 = 0;
var ids_guild: Id = 0;

pub fn limpar() void {
    ids.clearAndFree(ca);
    ids_guild = 0;
    ow_sel = 0;
    ow_de = .{ 0, 0 };
    ow_req = 0;
    ow_falha = null;
    ow_novo = 0;
}

fn ordem(store: *const Store, a: Id, b: Id) bool {
    const ra = store.roles.get(a) orelse return false;
    const rb = store.roles.get(b) orelse return true;
    return sv.ordemCargos({}, ra, rb);
}

fn lista(store: *const Store) []const Id {
    if (ids_guild == ui.guild and ids_rev == store.rev and ids.items.len > 0) return ids.items;
    ids.clearRetainingCapacity();
    var it = store.roles.valueIterator();
    while (it.next()) |r| if (r.guild == ui.guild) ids.append(ca, r.id) catch break;
    std.mem.sort(Id, ids.items, store, ordem);
    ids_guild = ui.guild;
    ids_rev = store.rev;
    return ids.items;
}

fn corDe(ctx: *d.Ctx, r: types.Role) d.Rgba {
    return if (r.color != 0) d.Rgba.hex(r.color) else ctx.col(.muted);
}

// --- O formulário de um cargo ---------------------------------------------------------------

/// Resposta de um pedido daqui (true = era nosso).
pub fn feito(st: *State, store: *Store, f: sv.Feito, now_ms: i64) bool {
    _ = .{ st, now_ms };
    _ = store;
    if (f.req == 0) return false;
    if (f.req == ow_req) {
        ow_req = 0;
        if (f.ok) {
            ow_falha = null;
            ow_base = ow_edit;
            if (ow_tirando) ow_sel = 0;
        } else ow_falha = .{ .status = f.status, .code = f.code };
        ow_tirando = false;
        return true;
    }
    return false;
}

// --- Permissões de um canal ---------------------------------------------------------------------

/// A exceção escolhida: o alvo, se é pessoa, e o que ela permite e nega.
var ow_sel: Id = 0;
var ow_membro = false;
var ow_base: [2]u64 = .{ 0, 0 };
var ow_edit: [2]u64 = .{ 0, 0 };
/// De qual canal e alvo é o formulário.
var ow_de: [2]Id = .{ 0, 0 };
var ow_req: u32 = 0;
var ow_falha: ?ui.Falha = null;
var ow_tirando = false;
var add_key: u8 = 0;
/// O cargo que acabou de entrar na lista: fica escolhido enquanto o Discord não
/// confirma (o CHANNEL_UPDATE pode chegar depois da resposta).
var ow_novo: Id = 0;
var ow_novo_ms: i64 = 0;

fn exc(ch: *const types.Channel, alvo: Id) ?types.Overwrite {
    for (ch.overwrites) |o| if (o.id == alvo) return o;
    return null;
}

fn nomeAlvo(ctx: *d.Ctx, o: types.Overwrite, buf: []u8) []const u8 {
    if (!o.member) {
        if (o.id == ui.guild) return "@everyone";
        if (ctx.store.roles.get(o.id)) |r| return r.name;
    } else if (ctx.store.user(o.id)) |u| return u.name;
    return std.fmt.bufPrint(buf, "{d}", .{o.id}) catch "?";
}

pub fn paginaCanal(ctx: *d.Ctx, dl: *c.ImDrawList, area: d.Rect) void {
    const store = ctx.store;
    const cs = store.channel(ui.canal) orelse return;
    const ch = &cs.info;
    const eu = ui.euNoCanal(store, ch);
    const fam = ctx.ui;
    _ = d.textClipped(dl, fam.get(.bold), 20, area.x, area.y, ctx.col(.text), i18n.tr("Permissões do canal", "Channel Permissions"), area.w);
    const nota = i18n.tr("Exceções por cargo ou pessoa: cada permissão herda o que vale no servidor (/), ou é permitida (✓) ou negada (✗) só aqui.", "Overwrites per role or member: each permission inherits the server's (/), or is allowed (✓) or denied (✗) just here.");
    const nh = inbox.wrapText(dl, fam.get(.regular), 13.5, area.x, area.y + 36, area.w, nota, 3, ctx.col(.faint));
    const top = area.y + 44 + nh;
    const list_w = @min(220, area.w * 0.38);

    // A lista das exceções: o @everyone sempre, os cargos na ordem e as pessoas depois.
    var alvos: [260]types.Overwrite = undefined;
    var n: usize = 0;
    alvos[0] = exc(ch, ui.guild) orelse .{ .id = ui.guild };
    n = 1;
    for (lista(store)) |rid| {
        if (rid == ui.guild or n == alvos.len) continue;
        if (exc(ch, rid)) |o| if (!o.member) {
            alvos[n] = o;
            n += 1;
        };
    }
    for (ch.overwrites) |o| if (o.member and n < alvos.len) {
        alvos[n] = o;
        n += 1;
    };
    const esperando = ow_sel == ow_novo and ctx.now_ms - ow_novo_ms < 5000;
    if (ow_sel == 0 or (exc(ch, ow_sel) == null and ow_sel != ui.guild and !esperando)) {
        ow_sel = ui.guild;
        ow_membro = false;
    }

    // Pôr um cargo na lista (o pedido sai na hora, sem nada permitido nem negado).
    const add = i18n.tr("Adicionar cargo", "Add Role");
    const ar: d.Rect = .{ .x = area.x, .y = top, .w = list_w, .h = 34 };
    const pode_mexer = eu.tem(bit.manage_roles);
    if (ui.botaoEm(ctx, dl, 0x5d02, ar, add, .suave, pode_mexer and ow_req == 0)) dropdown.toggle(@intFromPtr(&add_key));
    var faltam: [256]Id = undefined;
    var nf: usize = 0;
    for (lista(store)) |rid| {
        if (rid == ui.guild or exc(ch, rid) != null or nf == faltam.len) continue;
        faltam[nf] = rid;
        nf += 1;
    }
    if (dropdown.begin(ctx, @intFromPtr(&add_key), ar, @max(ar.w, 220), @as(f32, @floatFromInt(@max(nf, 1))) * 30)) |dd_c| {
        var dd = dd_c;
        defer dd.end();
        if (nf == 0) {
            const vazio = dd.row(30, false);
            _ = d.textClipped(dd.dl, fam.get(.regular), 13, vazio.rect.x + 10, d.centerY(vazio.rect, 13), ctx.col(.faint), i18n.tr("Todos os cargos já estão na lista.", "Every role is already listed."), vazio.rect.w - 16);
        }
        for (faltam[0..nf]) |rid| {
            const r = store.roles.get(rid) orelse continue;
            const row = dd.row(30, false);
            qa.mark(row.rect, "sv-add-cargo:{d}", .{rid});
            d.circle(dd.dl, row.rect.x + 14, row.rect.y + 15, 5, corDe(ctx, r));
            _ = d.textClipped(dd.dl, fam.get(.medium), 14, row.rect.x + 28, d.centerY(row.rect, 14), ctx.col(.text), r.name, row.rect.w - 34);
            if (row.hit.clicked) {
                dropdown.close();
                ow_sel = rid;
                ow_membro = false;
                ow_de = .{ 0, 0 };
                ow_novo = rid;
                ow_novo_ms = ctx.now_ms;
                ow_req = ui.novoReq();
                ow_falha = null;
                ctx.act(.{ .servidor = .{ .permissao = .{ .req = ow_req, .channel = ch.id, .alvo = rid, .membro = false, .allow = 0, .deny = 0 } } });
            }
        }
    }

    const lr: d.Rect = .{ .x = area.x - 6, .y = ar.bottom() + 10, .w = list_w + 12, .h = area.bottom() - ar.bottom() - 20 };
    const ldl = d.beginRegion(ctx, "##sv-exc-lista", lr, 0);
    ctx.dl = ldl;
    const o = c.ImGui_GetCursorScreenPos();
    var y = o.y;
    for (alvos[0..n], 0..) |a, i| {
        const row: d.Rect = .{ .x = lr.x + 6, .y = y, .w = list_w, .h = 32 };
        y += 34;
        if (row.bottom() < lr.y or row.y > lr.bottom()) continue;
        const hb = d.hit(ctx, 0x5f00 + i, row);
        qa.mark(row, "sv-exc:{d}", .{a.id});
        if (hb.clicked) {
            ow_sel = a.id;
            ow_membro = a.member;
        }
        if (a.id == ow_sel) d.rect(ldl, row, ctx.col(.selected), ctx.th.radius) else if (hb.hovered) d.rect(ldl, row, ctx.col(.hover), ctx.th.radius);
        if (a.member) w.avatar(ctx, ldl, row.x + 14, row.y + row.h / 2, 20, a.id, .circle, null, 1) else d.circle(ldl, row.x + 14, row.y + row.h / 2, 5, if (store.roles.get(a.id)) |r| corDe(ctx, r) else ctx.col(.muted));
        var nb: [24]u8 = undefined;
        _ = d.textClipped(ldl, fam.get(.medium), 14, row.x + 30, d.centerY(row, 14), if (a.id == ow_sel) ctx.col(.text) else ctx.col(.muted), nomeAlvo(ctx, a, &nb), row.w - 36);
    }
    d.endRegion(ctx, y + 4, lr.x);
    ctx.dl = dl;

    // O formulário da exceção escolhida.
    const atual = exc(ch, ow_sel) orelse types.Overwrite{ .id = ow_sel, .member = ow_membro };
    if (ow_de[0] != ch.id or ow_de[1] != ow_sel) {
        ow_base = .{ atual.allow, atual.deny };
        ow_edit = ow_base;
        ow_de = .{ ch.id, ow_sel };
        ow_falha = null;
    } else if (ow_req == 0 and ow_edit[0] == ow_base[0] and ow_edit[1] == ow_base[1] and (atual.allow != ow_base[0] or atual.deny != ow_base[1])) {
        ow_base = .{ atual.allow, atual.deny };
        ow_edit = ow_base;
    }
    const dirty = ow_edit[0] != ow_base[0] or ow_edit[1] != ow_base[1];
    const ex = area.x + list_w + 20;
    const ew = area.right() - ex;
    const barra_h: f32 = if (dirty or (ow_req != 0 and !ow_tirando)) 64 else 0;
    const er: d.Rect = .{ .x = ex - 6, .y = top, .w = ew + 12, .h = area.bottom() - top - barra_h };
    const edl = d.beginRegion(ctx, "##sv-exc", er, 0);
    ctx.dl = edl;
    const eo = c.ImGui_GetCursorScreenPos();
    var p: ui.Pg = .{ .ctx = ctx, .dl = edl, .x = ex, .y = eo.y, .w = ew - 6, .top = er.y, .bottom = er.bottom() };
    var nb: [24]u8 = undefined;
    _ = d.textClipped(p.dl, p.font(.bold), 16, p.x, p.y, ctx.col(.text), nomeAlvo(ctx, atual, &nb), p.w);
    p.y += 30;
    if (!pode_mexer) p.nota(i18n.tr("Falta a permissão de gerenciar cargos neste canal: só dá para ver.", "You need Manage Roles in this channel to change these: you can only look."));
    for (sv.grupos) |g| {
        var algum = false;
        for (g.itens) |it| {
            if (sv.valeNoCanal(it.onde, ch.kind)) algum = true;
        }
        if (!algum) continue;
        p.cabecalho(i18n.tr(g.pt, g.en));
        for (g.itens) |it| {
            if (!sv.valeNoCanal(it.onde, ch.kind)) continue;
            linhaTri(&p, it, pode_mexer and sv.podeMudarBit(eu, it.valor));
        }
        p.y += 8;
    }
    if (ow_sel != ui.guild and pode_mexer and exc(ch, ow_sel) != null) {
        p.divisoria();
        if (p.botao(if (ow_membro) i18n.tr("Tirar a pessoa da lista", "Remove Member") else i18n.tr("Tirar o cargo da lista", "Remove Role"), .perigo, ow_req == 0)) {
            ow_tirando = true;
            ow_req = ui.novoReq();
            ow_falha = null;
            ctx.act(.{ .servidor = .{ .tirar_permissao = .{ .req = ow_req, .channel = ch.id, .alvo = ow_sel } } });
        }
        if (ow_falha) |f| if (!dirty) {
            p.y += ui.falhaLinha(ctx, p.dl, p.x, p.y, p.w, f) + 8;
        };
    }
    d.endRegion(ctx, p.y + 40, er.x);
    ctx.dl = dl;

    if (barra_h == 0) return;
    const br: d.Rect = .{ .x = ex - 6, .y = area.bottom() - barra_h + 6, .w = ew + 6, .h = 52 };
    switch (ui.barraSalvar(ctx, dl, br, ow_req != 0, ow_falha, sv.mudancaPermitida(eu, 0, (ow_base[0] ^ ow_edit[0]) | (ow_base[1] ^ ow_edit[1])))) {
        .nada => {},
        .desfazer => {
            ow_edit = ow_base;
            ow_falha = null;
        },
        .salvar => {
            ow_falha = null;
            ow_req = ui.novoReq();
            ctx.act(.{ .servidor = .{ .permissao = .{ .req = ow_req, .channel = ch.id, .alvo = ow_sel, .membro = ow_membro, .allow = ow_edit[0], .deny = ow_edit[1] } } });
        },
    }
}

/// Uma permissão com os três botões: negar, herdar, permitir.
fn linhaTri(p: *ui.Pg, it: sv.Permissao, on: bool) void {
    const ctx = p.ctx;
    const h: f32 = 34;
    defer p.y += h + 4;
    if (!p.visivel(h)) {
        _ = p.id();
        _ = p.id();
        _ = p.id();
        return;
    }
    const fade: f32 = if (on) 1 else 0.45;
    const bw: f32 = 30;
    const label = i18n.tr(it.pt, it.en);
    _ = d.textClipped(p.dl, p.font(.medium), 14.5, p.x, d.centerY(.{ .x = p.x, .y = p.y, .w = 0, .h = h }, 14.5), ctx.col(.text).alpha(fade), label, p.w - bw * 3 - 16);
    const cur = sv.triDe(ow_edit[0], ow_edit[1], it.valor);
    const estados = [_]sv.Tri{ .nega, .herda, .permite };
    for (estados, 0..) |t, k| {
        const r: d.Rect = .{ .x = p.x + p.w - bw * @as(f32, @floatFromInt(3 - k)), .y = p.y + 3, .w = bw - 2, .h = h - 6 };
        const hb = d.hit(ctx, p.id(), r);
        qa.mark(r, "sv-tri:{s}:{s}", .{ it.pt, @tagName(t) });
        if (hb.clicked and on) sv.comTri(&ow_edit[0], &ow_edit[1], it.valor, t);
        const escolhido = cur == t;
        const base_col = switch (t) {
            .nega => ctx.col(.danger),
            .herda => ctx.col(.muted),
            .permite => ctx.col(.online),
        };
        d.rect(p.dl, r, if (escolhido) base_col.alpha(0.85 * fade) else if (hb.hovered and on) ctx.col(.hover) else ctx.col(.rail).alpha(0.5 * fade), 4);
        const ink = (if (escolhido) d.Rgba.white else base_col).alpha(fade);
        const cx = r.x + r.w / 2;
        const cy = r.y + r.h / 2;
        switch (t) {
            .nega => {
                d.line(p.dl, cx - 4, cy - 4, cx + 4, cy + 4, ink, 2);
                d.line(p.dl, cx + 4, cy - 4, cx - 4, cy + 4, ink, 2);
            },
            .herda => d.line(p.dl, cx + 3, cy - 5, cx - 3, cy + 5, ink, 2),
            .permite => {
                d.line(p.dl, cx - 5, cy, cx - 1.5, cy + 4, ink, 2);
                d.line(p.dl, cx - 1.5, cy + 4, cx + 5, cy - 4, ink, 2);
            },
        }
    }
}
