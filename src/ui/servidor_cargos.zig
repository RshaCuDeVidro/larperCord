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
const anim = @import("anim.zig");
const canais_ordem = @import("../core/canais_ordem.zig");
const member_search = @import("../net/member_search.zig");
const Id = types.Id;

const ca = std.heap.c_allocator;
const bit = sv.bit;

// --- A lista dos cargos -------------------------------------------------------------------

/// IDs dos cargos do servidor, de cima para baixo (o @everyone por último). Refeita
/// quando o Store muda (`rev`), não a cada quadro.
var ids: std.ArrayList(Id) = .empty;
var ids_rev: u32 = 0;
var ids_guild: Id = 0;

/// Arraste de um cargo na lista para reordenar (como o arraste de call em ui/arrastar_voz.zig).
const DragCargo = struct {
    id: Id,
    start: c.ImVec2,
    active: bool = false,
};
var drag: ?DragCargo = null;
const drag_limiar: f32 = 6;

pub fn limpar() void {
    ids.clearAndFree(ca);
    ids_guild = 0;
    drag = null;
    sel = 0;
    form_de = 0;
    save_req = 0;
    criar_req = 0;
    mover_req = 0;
    falha = null;
    novo = 0;
    ow_sel = 0;
    ow_de = .{ 0, 0 };
    ow_req = 0;
    ow_falha = null;
    ow_novo = 0;
    busca_on = false;
    sync_req = 0;
}

/// Escolhe o cargo `id` na lista (o registro de auditoria leva até ele).
pub fn selecionar(id: Id) void {
    sel = id;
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

// --- O formulário de um cargo ---------------------------------------------------------------

/// O estilo da cor (com o recurso ENHANCED_ROLE_COLORS): uma cor, degradê de duas ou o
/// holográfico (o trio fixo do Discord).
const Estilo = enum { solida, degrade, holografica };

const Form = struct {
    nome: [101]u8 = @splat(0),
    cor: u32 = 0,
    estilo: Estilo = .solida,
    /// A segunda cor do degradê (vale com `estilo` = degradê).
    cor2: u32 = 0xe91e63,
    separado: bool = false,
    mencionavel: bool = false,
    perms: u64 = 0,
};
var sel: Id = 0;
var base: Form = .{};
var edit: Form = .{};
var form_de: Id = 0;
var cor_buf: [10]u8 = @splat(0);
var cor2_buf: [10]u8 = @splat(0);
var save_req: u32 = 0;
var criar_req: u32 = 0;
var mover_req: u32 = 0;
var falha: ?ui.Falha = null;
/// O cargo que acabou de nascer: fica selecionado quando chegar.
var novo: Id = 0;

fn formDe(r: types.Role) Form {
    var f: Form = .{ .cor = r.color, .separado = r.hoist, .mencionavel = r.mentionable, .perms = r.permissions };
    if (r.color3 != null) f.estilo = .holografica else if (r.color2) |c2| {
        f.estilo = .degrade;
        f.cor2 = c2;
    }
    const head = d.utf8Prefix(r.name, f.nome.len - 1);
    @memcpy(f.nome[0..head.len], head);
    return f;
}

fn nomeTxt(f: *const Form) []const u8 {
    return std.mem.trim(u8, std.mem.sliceTo(&f.nome, 0), " \t\r\n");
}

fn sujo() bool {
    return !std.mem.eql(u8, nomeTxt(&edit), nomeTxt(&base)) or coresMudaram() or edit.separado != base.separado or edit.mencionavel != base.mencionavel or edit.perms != base.perms;
}

fn coresMudaram() bool {
    return edit.cor != base.cor or edit.estilo != base.estilo or (edit.estilo == .degrade and edit.cor2 != base.cor2);
}

/// As cores que o formulário manda no `colors`.
fn coresDe(f: *const Form) sv.cores_cargo.Cores {
    return switch (f.estilo) {
        .solida => .{ .primaria = f.cor },
        .degrade => .{ .primaria = f.cor, .secundaria = f.cor2 },
        .holografica => sv.cores_cargo.holografico,
    };
}

/// O servidor pode pôr degradê nos cargos (ENHANCED_ROLE_COLORS).
fn temDegrade(store: *const Store) bool {
    return if (store.guild(ui.guild)) |g| g.cores_cargo else false;
}

fn carregar(r: types.Role) void {
    base = formDe(r);
    edit = base;
    form_de = r.id;
    falha = null;
    corTexto();
}

fn corTexto() void {
    @memset(&cor_buf, 0);
    if (edit.cor != 0) _ = std.fmt.bufPrint(&cor_buf, "#{x:0>6}", .{edit.cor}) catch {};
    @memset(&cor2_buf, 0);
    _ = std.fmt.bufPrint(&cor2_buf, "#{x:0>6}", .{edit.cor2}) catch {};
}

/// Resposta de um pedido daqui (true = era nosso).
pub fn feito(st: *State, store: *Store, f: sv.Feito, now_ms: i64) bool {
    _ = store;
    if (f.req == 0) return false;
    if (f.req == save_req) {
        save_req = 0;
        if (f.ok) {
            base = edit;
            st.showToast(now_ms, false, "cargo salvo", "role saved", .{});
        } else falha = ui.Falha.de(f);
        return true;
    }
    if (f.req == criar_req) {
        criar_req = 0;
        if (f.ok) novo = f.id else falha = ui.Falha.de(f);
        if (!f.ok) {
            const e = sv.erro(f.status, f.code);
            st.showToast(now_ms, true, "{s}", "{s}", .{i18n.tr(e.pt, e.en)});
        }
        return true;
    }
    if (f.req == mover_req) {
        mover_req = 0;
        if (!f.ok) {
            const e = sv.erro(f.status, f.code);
            st.showToast(now_ms, true, "{s}", "{s}", .{i18n.tr(e.pt, e.en)});
        }
        return true;
    }
    if (f.req == icone_req) {
        icone_req = 0;
        if (f.ok) st.showToast(now_ms, false, "ícone do cargo salvo", "role icon saved", .{}) else {
            const e = sv.erro(f.status, f.code);
            st.showToast(now_ms, true, "{s}", "{s}", .{i18n.tr(e.pt, e.en)});
        }
        return true;
    }
    if (f.req == sync_req) {
        sync_req = 0;
        if (f.ok) st.showToast(now_ms, false, "permissões sincronizadas com a categoria", "permissions synced with the category", .{}) else {
            const e = sv.erro(f.status, f.code);
            st.showToast(now_ms, true, "{s}", "{s}", .{i18n.tr(e.pt, e.en)});
        }
        return true;
    }
    if (f.req == ow_req) {
        ow_req = 0;
        if (f.ok) {
            ow_falha = null;
            ow_base = ow_edit;
            if (ow_tirando) ow_sel = 0;
        } else ow_falha = ui.Falha.de(f);
        ow_tirando = false;
        return true;
    }
    return false;
}

// --- Página dos cargos --------------------------------------------------------------------------

pub fn pagina(ctx: *d.Ctx, dl: *c.ImDrawList, area: d.Rect) void {
    const store = ctx.store;
    const eu = ui.euEm(store, ui.guild);
    const fam = ctx.ui;
    _ = d.textClipped(dl, fam.get(.bold), 20, area.x, area.y, ctx.col(.text), i18n.tr("Cargos", "Roles"), area.w);
    const nota = i18n.tr("Cargos agrupam as pessoas do servidor e dão permissões a elas. Só dá para mexer nos cargos abaixo do seu mais alto.", "Use roles to group your server members and assign permissions. You can only change roles below your highest one.");
    const nh = inbox.wrapText(dl, fam.get(.regular), 13.5, area.x, area.y + 36, area.w, nota, 3, ctx.col(.faint));
    const top = area.y + 44 + nh;
    const list_w = @min(220, area.w * 0.38);
    const ids_ = lista(store);
    if (novo != 0) if (store.roles.get(novo) != null) {
        sel = novo;
        novo = 0;
    };
    if (sel == 0 or store.roles.get(sel) == null) sel = if (ids_.len > 0) ids_[0] else 0;

    // Criar e a lista.
    const criar = i18n.tr("Criar cargo", "Create Role");
    const cr: d.Rect = .{ .x = area.x, .y = top, .w = list_w, .h = 34 };
    if (ui.botaoEm(ctx, dl, 0x5d01, cr, if (criar_req != 0) i18n.tr("Criando…", "Creating…") else criar, .primario, criar_req == 0 and ids_.len < sv.max_cargos)) {
        criar_req = ui.novoReq();
        falha = null;
        ctx.act(.{ .servidor = .{ .criar_cargo = .{ .req = criar_req, .guild = ui.guild, .e = .{ .nome = ca.dupe(u8, i18n.tr("novo cargo", "new role")) catch null } } } });
    }
    const lr: d.Rect = .{ .x = area.x - 6, .y = cr.bottom() + 10, .w = list_w + 12, .h = area.bottom() - cr.bottom() - 20 };

    // Atualiza o estado do arraste de cargo (limiar de 6 px, Esc cancela).
    if (mover_req != 0) drag = null;
    if (drag) |*dg| {
        if (!dg.active and !c.ImGui_IsMouseDown(0)) {
            drag = null;
        } else {
            if (!dg.active) {
                const dx = ctx.mouse.x - dg.start.x;
                const dy = ctx.mouse.y - dg.start.y;
                if (dx * dx + dy * dy >= drag_limiar * drag_limiar) {
                    dg.active = true;
                    dropdown.close();
                }
            }
            if (dg.active and c.ImGui_IsKeyPressed(c.ImGuiKey_Escape)) drag = null;
        }
    }
    const arrastando = if (drag) |dg| dg.active else false;

    // Descobre a faixa editável (fora o @everyone e abaixo do cargo mais alto da pessoa).
    var n_mov: usize = 0;
    var livre: usize = 0;
    var drag_de: ?usize = null;
    for (ids_) |rid| {
        if (rid == ui.guild) continue;
        const rr = store.roles.get(rid) orelse continue;
        if (drag) |dg| if (dg.id == rid) {
            drag_de = n_mov;
        };
        if (!eu.dono and !sv.podeEditarCargo(eu, rr.position, rr.id)) livre = n_mov + 1;
        n_mov += 1;
    }
    if (arrastando and drag_de == null) drag = null;

    const ldl = d.beginRegion(ctx, "##sv-cargos-lista", lr, 0);
    ctx.dl = ldl;
    const o = c.ImGui_GetCursorScreenPos();
    var y = o.y;
    var alvo_pos: ?usize = null;
    var drop_y: f32 = 0;
    var mov_idx: usize = 0;
    for (ids_, 0..) |rid, i| {
        const row: d.Rect = .{ .x = lr.x + 6, .y = y, .w = list_w, .h = 32 };
        y += 34;
        const r = store.roles.get(rid) orelse continue;
        const e_everyone = rid == ui.guild;
        const idx_aqui = mov_idx;
        if (!e_everyone) mov_idx += 1;

        // Calcula onde o cargo arrastado cairia se soltasse agora (só dentro da faixa livre).
        if (arrastando and !e_everyone and idx_aqui >= livre and ctx.hovering(lr)) {
            const meio = row.y + row.h * 0.5;
            if (ctx.mouse.y < meio and alvo_pos == null) {
                alvo_pos = idx_aqui;
                drop_y = row.y - 1;
            } else if (idx_aqui + 1 == n_mov and alvo_pos == null) {
                alvo_pos = n_mov;
                drop_y = row.bottom() + 1;
            }
        }

        if (row.bottom() < lr.y or row.y > lr.bottom()) continue;
        const editavel = sv.podeEditarCargo(eu, r.position, r.id);
        const pode_arrastar = !e_everyone and editavel and mover_req == 0 and n_mov > livre + 1;
        const hb = d.hit(ctx, 0x5d10 + i, row);
        qa.mark(row, "sv-cargo:{d}", .{rid});
        if (pode_arrastar and hb.hovered and c.ImGui_IsMouseClicked(0)) {
            drag = .{ .id = rid, .start = ctx.mouse };
        }
        if (hb.clicked and !arrastando and rid != sel) {
            sel = rid;
            dropdown.close();
        }
        const sendo_arrastado = arrastando and drag != null and drag.?.id == rid;
        if (sendo_arrastado) {
            d.rect(ldl, row, ctx.col(.selected).alpha(0.35), ctx.th.radius);
            d.border(ldl, row, ctx.col(.accent).alpha(0.55), ctx.th.radius, 1);
        } else if (rid == sel) {
            d.rect(ldl, row, ctx.col(.selected), ctx.th.radius);
        } else if (hb.hovered and !arrastando) {
            d.rect(ldl, row, ctx.col(.hover), ctx.th.radius);
        }
        const fade: f32 = if (sendo_arrastado) 0.45 else 1.0;
        w.roleDot(ctx, ldl, row.x + 14, row.y + row.h / 2, 5, r, ctx.col(.muted).alpha(fade));
        const nw = row.w - 36 - (if (!editavel or (pode_arrastar and hb.hovered)) @as(f32, 18) else 0);
        _ = d.textClipped(ldl, fam.get(.medium), 14, row.x + 28, d.centerY(row, 14), (if (rid == sel) ctx.col(.text) else ctx.col(.muted)).alpha(fade), r.name, nw);
        if (!editavel) {
            icons.lock(ldl, row.right() - 14, row.y + row.h / 2 - 2, ctx.col(.faint).u());
        } else if (pode_arrastar and (hb.hovered or sendo_arrastado)) {
            // Seis pontinhos discretos indicando que dá para pegar e arrastar.
            gripDots(ldl, row.right() - 14, row.y + row.h / 2, ctx.col(.faint));
        }
    }

    // Linha de encaixe entre os cargos + rolagem suave nas bordas durante o arraste.
    if (arrastando) {
        if (alvo_pos) |ap| {
            const de = drag_de orelse 0;
            const destino = if (ap > de) ap - 1 else ap;
            if (destino != de) {
                const lx0 = lr.x + 8;
                const lx1 = lr.x + 6 + list_w - 2;
                d.line(ldl, lx0, drop_y, lx1, drop_y, ctx.col(.accent), 2.2);
                d.circle(ldl, lx0, drop_y, 3.2, ctx.col(.accent));
                d.circle(ldl, lx1, drop_y, 3.2, ctx.col(.accent));
            }
        }
        if (ctx.mouse.x >= lr.x and ctx.mouse.x <= lr.right()) {
            const sy = c.ImGui_GetScrollY();
            if (ctx.mouse.y < lr.y + 24 and sy > 0) {
                c.ImGui_SetScrollY(@max(0, sy - 6));
                anim.every(16);
            } else if (ctx.mouse.y > lr.bottom() - 24) {
                c.ImGui_SetScrollY(sy + 6);
                anim.every(16);
            }
        }
    }
    d.endRegion(ctx, y + 4, lr.x);
    ctx.dl = dl;

    // Fim do arraste ou desenho do fantasma seguindo o mouse.
    if (drag) |dg| if (dg.active) {
        if (!c.ImGui_IsMouseDown(0)) {
            if (alvo_pos) |ap| {
                const de = drag_de orelse 0;
                const destino = if (ap > de) ap - 1 else ap;
                if (destino != de and destino >= livre and destino < n_mov) {
                    moverPara(ctx, eu, dg.id, destino);
                    sel = dg.id;
                }
            }
            drag = null;
        } else {
            c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_Hand);
            if (store.roles.get(dg.id)) |dr| fantasmaCargo(ctx, dr);
        }
    };

    // O editor do cargo escolhido.
    const r = store.roles.get(sel) orelse return;
    if (form_de != sel) carregar(r) else if (!sujo() and save_req == 0) {
        // Mudou por fora (o gateway confirmou, ou outra pessoa mexeu): mostra o novo.
        const agora = formDe(r);
        if (!std.meta.eql(agora, base)) carregar(r);
    }
    const editavel = sv.podeEditarCargo(eu, r.position, r.id);
    const ex = area.x + list_w + 20;
    const ew = area.right() - ex;
    const dirty = sujo();
    const barra_h: f32 = if (dirty or save_req != 0) 64 else 0;
    const er: d.Rect = .{ .x = ex - 6, .y = top, .w = ew + 12, .h = area.bottom() - top - barra_h };
    const edl = d.beginRegion(ctx, "##sv-cargo", er, 0);
    ctx.dl = edl;
    const eo = c.ImGui_GetCursorScreenPos();
    var p: ui.Pg = .{ .ctx = ctx, .dl = edl, .x = ex, .y = eo.y, .w = ew - 6, .top = er.y, .bottom = er.bottom() };
    editor(&p, eu, r, editavel);
    d.endRegion(ctx, p.y + 40, er.x);
    ctx.dl = dl;

    if (barra_h == 0) return;
    const br: d.Rect = .{ .x = ex - 6, .y = area.bottom() - barra_h + 6, .w = ew + 6, .h = 52 };
    const nome_ok = r.id == r.guild or (nomeTxt(&edit).len > 0 and sv.caracteres(nomeTxt(&edit)) <= sv.max_nome_cargo);
    switch (ui.barraSalvar(ctx, dl, br, save_req != 0, falha, nome_ok and sv.mudancaPermitida(eu, base.perms, edit.perms))) {
        .nada => {},
        .desfazer => {
            edit = base;
            falha = null;
            corTexto();
        },
        .salvar => salvar(ctx, r),
    }
}

fn salvar(ctx: *d.Ctx, r: types.Role) void {
    var e: sv.CargoEdicao = .{};
    if (!std.mem.eql(u8, nomeTxt(&edit), nomeTxt(&base)) and r.id != r.guild) e.nome = ca.dupe(u8, nomeTxt(&edit)) catch null;
    // Com o degradê no servidor, a cor vai no `colors` (voltar para uma cor só também tira o
    // degradê); sem ele, no `color` de sempre.
    if (temDegrade(ctx.store) and coresMudaram()) e.cores = coresDe(&edit) else if (edit.cor != base.cor) e.cor = edit.cor;
    if (edit.separado != base.separado) e.separado = edit.separado;
    if (edit.mencionavel != base.mencionavel) e.mencionavel = edit.mencionavel;
    if (edit.perms != base.perms) e.permissoes = edit.perms;
    if (e.vazia()) return;
    falha = null;
    save_req = ui.novoReq();
    ctx.act(.{ .servidor = .{ .editar_cargo = .{ .req = save_req, .guild = ui.guild, .role = r.id, .e = e } } });
}

fn gripDots(dl: *c.ImDrawList, cx: f32, cy: f32, col: d.Rgba) void {
    const dx = [_]f32{ -2.2, 2.2 };
    const dy = [_]f32{ -4.0, 0.0, 4.0 };
    for (dx) |ox| for (dy) |oy| d.circle(dl, cx + ox, cy + oy, 1.2, col);
}

fn fantasmaCargo(ctx: *d.Ctx, r: types.Role) void {
    const fg = ctx.fg;
    const font = ctx.ui.get(.semibold);
    const tw = @min(d.width(font, 14, r.name), 180);
    const rect: d.Rect = .{ .x = ctx.mouse.x + 12, .y = ctx.mouse.y - 16, .w = tw + 40, .h = 34 };
    d.shadow(fg, rect, 8, 8, ctx.col(.shadow).alpha(0.75));
    d.rect(fg, rect, ctx.col(.elevated), 8);
    d.border(fg, rect, ctx.col(.accent), 8, 1.2);
    w.roleDot(ctx, fg, rect.x + 16, rect.y + rect.h / 2, 5, r, ctx.col(.muted));
    _ = d.textClipped(fg, font, 14, rect.x + 28, d.centerY(rect, 14), ctx.col(.text), r.name, tw + 4);
    qa.markTop(rect, "sv-cargo-drag", .{});
}

/// Move o cargo `rid` para a posição `para` na lista (sem o @everyone).
fn moverPara(ctx: *d.Ctx, eu: sv.Eu, rid: Id, para: usize) void {
    var pos: [sv.max_cargos + 8]sv.Pos = undefined;
    var n: usize = 0;
    var de: usize = 0;
    var livre: usize = 0;
    var achou = false;
    for (lista(ctx.store)) |id| {
        if (id == ui.guild or n == pos.len) continue;
        const r = ctx.store.roles.get(id) orelse continue;
        if (id == rid) {
            de = n;
            achou = true;
        }
        if (!eu.dono and !sv.podeEditarCargo(eu, r.position, r.id)) livre = n + 1;
        pos[n] = .{ .id = id, .pos = r.position };
        n += 1;
    }
    if (!achou or para >= n) return;
    var out: [sv.max_cargos + 8]sv.Pos = undefined;
    const mudou = sv.reordenar(pos[0..n], de, para, livre, &out) orelse return;
    if (mudou.len == 0) return;
    const owned = ca.dupe(sv.Pos, mudou) catch return;
    mover_req = ui.novoReq();
    ctx.act(.{ .servidor = .{ .posicoes = .{ .req = mover_req, .guild = ui.guild, .lista = owned } } });
}

/// Move o cargo um degrau (para cima: -1).
fn mover(ctx: *d.Ctx, eu: sv.Eu, rid: Id, passo: i32) void {
    var n: usize = 0;
    var de: usize = 0;
    for (lista(ctx.store)) |id| {
        if (id == ui.guild) continue;
        if (ctx.store.roles.get(id) == null) continue;
        if (id == rid) de = n;
        n += 1;
    }
    const para_i = @as(i64, @intCast(de)) + passo;
    if (para_i < 0 or para_i >= n) return;
    moverPara(ctx, eu, rid, @intCast(para_i));
}

fn editor(p: *ui.Pg, eu: sv.Eu, r: types.Role, editavel: bool) void {
    const ctx = p.ctx;
    const everyone = r.id == r.guild;
    var tb: [160]u8 = undefined;
    _ = d.textClipped(p.dl, p.font(.bold), 16, p.x, p.y, ctx.col(.text), i18n.fmt(&tb, "Editar cargo — {s}", "Edit Role — {s}", .{d.utf8Prefix(r.name, 60)}), p.w);
    p.y += 30;
    if (!editavel) p.nota(i18n.tr("Este cargo está no mesmo nível ou acima do seu mais alto: só dá para ver.", "This role is at or above your highest role: you can only look."));
    if (r.managed) p.nota(i18n.tr("Cargo de um bot ou integração: ninguém dá nem tira à mão, e não dá para excluir.", "A bot or integration role: it can't be assigned by hand or deleted."));

    // Ordem: subir e descer um degrau.
    if (!everyone and editavel and mover_req == 0) {
        if (p.botao(i18n.tr("Subir", "Move Up"), .suave, true)) mover(ctx, eu, r.id, -1);
        p.lado();
        if (p.botao(i18n.tr("Descer", "Move Down"), .suave, true)) mover(ctx, eu, r.id, 1);
    }

    if (!everyone) {
        _ = p.campo(i18n.tr("Nome do cargo", "Role name"), "##sv-cargo-nome", i18n.trZ("Nome", "Name").ptr, &edit.nome, editavel);
        p.cabecalho(i18n.tr("Cor do cargo", "Role color"));
        const dg = temDegrade(ctx.store);
        if (dg) estiloCor(p, r, editavel);
        if (!dg or edit.estilo != .holografica) cores(p, editavel);
        if (dg and edit.estilo == .degrade) {
            p.cabecalho(i18n.tr("Segunda cor do degradê", "Gradient second color"));
            paleta(p, editavel, &edit.cor2, &cor2_buf, 0x5f40, true);
        }
        iconeCargo(p, r, editavel);
        _ = p.interruptor(i18n.tr("Mostrar separado na lista de membros", "Display role members separately from online members"), "", &edit.separado, editavel);
        _ = p.interruptor(i18n.tr("Qualquer um pode @mencionar este cargo", "Allow anyone to @mention this role"), i18n.tr("Quem não pode \"Mencionar @everyone, @here e todos os cargos\" também vai poder chamar este cargo.", "Members without \"Mention @everyone, @here, and All Roles\" will still be able to ping this role."), &edit.mencionavel, editavel);
        p.divisoria();
    } else p.nota(i18n.tr("O @everyone é todo mundo do servidor: o que ele pode vale para todos.", "@everyone is everyone in the server: what it can do, everyone can."));

    p.titulo(i18n.tr("Permissões", "Permissions"));
    if (edit.perms & bit.administrator != 0) p.nota(i18n.tr("Administrador tem todas as permissões e passa por cima das exceções dos canais.", "Administrator grants every permission and bypasses channel overwrites."));
    for (sv.grupos) |g| {
        p.cabecalho(i18n.tr(g.pt, g.en));
        for (g.itens) |it| {
            var on = edit.perms & it.valor != 0;
            const pode = editavel and sv.podeMudarBit(eu, it.valor);
            if (p.interruptor(i18n.tr(it.pt, it.en), "", &on, pode)) {
                if (on) edit.perms |= it.valor else edit.perms &= ~it.valor;
            }
        }
        p.y += 8;
    }
    p.divisoria();
    if (p.botao(i18n.tr("Ver o servidor como este cargo", "View Server As Role"), .suave, true)) @import("ver_como.zig").entrar(p.ctx, ui.guild, r.id);
    if (!everyone and sv.podeApagarCargo(eu, r)) {
        p.divisoria();
        if (p.botao(i18n.tr("Excluir cargo", "Delete Role"), .perigo, true)) dialogos.abrir(ctx, .apagar_cargo, r.id);
    }
}

// --- O ícone do cargo ---------------------------------------------------------------------

/// Um pedido de ícone por vez; sai na hora (não espera "Salvar alterações").
var icone_req: u32 = 0;
var icone_de: Id = 0;
var picking_icone = false;
/// A imagem escolhida, à espera do próximo quadro da página (que manda o pedido).
var icone_arquivo: ?[:0]u8 = null;
var icone_para: Id = 0;
var emoji_buf: [33]u8 = @splat(0);
/// Os emojis à mão, como os sugeridos do Discord.
const emojis_prontos = [_][]const u8{ "⭐", "🔥", "👑", "🛡️", "💎", "🎨", "🎮", "🎵", "📣", "🤖", "❤️", "🌱" };

fn pedirIcone(ctx: *d.Ctx, rid: Id, ic: sv.Icone) void {
    icone_req = ui.novoReq();
    icone_de = rid;
    ctx.act(.{ .servidor = .{ .editar_cargo = .{ .req = icone_req, .guild = ui.guild, .role = rid, .e = .{ .icone = ic } } } });
}

/// O ícone (recurso ROLE_ICONS): a imagem de um arquivo, um emoji ou nenhum. Sem o
/// recurso, o porquê.
fn iconeCargo(p: *ui.Pg, r: types.Role, editavel: bool) void {
    const ctx = p.ctx;
    p.cabecalho(i18n.tr("Ícone do cargo", "Role icon"));
    const g = ctx.store.guild(r.guild) orelse return;
    if (!g.role_icons) {
        var nb: [200]u8 = undefined;
        p.nota(i18n.fmt(&nb, "Ícones de cargo vêm com o nível 2 de impulso (o recurso ROLE_ICONS). Este servidor está no nível {d}.", "Role icons come with Boost Level 2 (the ROLE_ICONS feature). This server is at level {d}.", .{g.boost_tier}));
        p.y += 4;
        return;
    }
    const on = editavel and icone_req == 0;
    if (icone_arquivo) |a| {
        icone_arquivo = null;
        if (icone_para == r.id and on) pedirIcone(ctx, r.id, .{ .imagem = a }) else ca.free(a);
    }
    // O de agora, ao lado da explicação.
    const pr: d.Rect = .{ .x = p.x, .y = p.y, .w = 40, .h = 40 };
    d.rect(p.dl, pr, ctx.col(.rail).alpha(0.6), ctx.th.radius);
    if (r.icon != null or r.emoji != null) {
        _ = @import("cargo_icone.zig").desenhar(ctx, p.dl, r, pr.x + 2, pr.y + 20, 28, 1);
    } else {
        icons.plus(p.dl, pr.x + 20, pr.y + 20, 6, ctx.col(.faint).u());
    }
    _ = inbox.wrapText(p.dl, p.font(.regular), 13, pr.right() + 12, pr.y + 2, p.w - 60, i18n.tr("Aparece ao lado do nome no chat e na lista de membros. Imagem PNG, JPG ou GIF até 256 KB, ou um emoji.", "Shows next to names in chat and the member list. A PNG, JPG or GIF image up to 256 KB, or an emoji."), 3, ctx.col(.muted));
    p.y += 52;
    if (p.botao(if (icone_req != 0 and icone_de == r.id) i18n.tr("Enviando…", "Uploading…") else i18n.tr("Enviar imagem…", "Upload Image…"), .suave, on)) {
        picking_icone = true;
        ctx.act(.pick_image);
    }
    if (r.icon != null or r.emoji != null) {
        p.lado();
        if (p.botao(i18n.tr("Tirar ícone", "Remove Icon"), .suave, on)) pedirIcone(ctx, r.id, .tirar);
    }
    // Os emojis prontos e o campo para qualquer outro.
    var x = p.x;
    for (emojis_prontos, 0..) |e, i| {
        const er: d.Rect = .{ .x = x, .y = p.y, .w = 34, .h = 34 };
        x += 38;
        if (er.right() > p.x + p.w) break;
        const hb = d.hit(ctx, 0x6b10 + i, er);
        qa.mark(er, "sv-icone-emoji:{s}", .{e});
        const atual = if (r.emoji) |re| std.mem.eql(u8, re, e) else false;
        d.rect(p.dl, er, if (atual) ctx.col(.selected) else if (hb.hovered and on) ctx.col(.hover) else ctx.col(.rail).alpha(0.4), ctx.th.radius);
        const pick = @import("emoji_picker.zig");
        const gl = pick.drawable(e);
        _ = pick.drawCentered(p.dl, ctx.ui.get(.regular), gl.slice(), 20, er, d.Rgba.white.alpha(if (on) 1 else 0.45));
        if (hb.clicked and on and !atual) {
            const owned = ca.dupe(u8, e) catch continue;
            pedirIcone(ctx, r.id, .{ .emoji = owned });
        }
    }
    p.y += 44;
    const fr: d.Rect = .{ .x = p.x, .y = p.y, .w = @min(200, p.w - 140), .h = 36 };
    qa.mark(fr, "field:Emoji do cargo", .{});
    if (!on) c.ImGui_BeginDisabled(true);
    const enter = forum.textInput(ctx, p.dl, fr, "##sv-cargo-emoji", i18n.trZ("Ou cole um emoji", "Or paste an emoji").ptr, &emoji_buf, c.ImGuiInputTextFlags_EnterReturnsTrue);
    if (!on) c.ImGui_EndDisabled();
    const txt = std.mem.trim(u8, std.mem.sliceTo(&emoji_buf, 0), " \t");
    const valido = sv.emojiValido(txt);
    const br: d.Rect = .{ .x = fr.right() + 8, .y = fr.y + 1, .w = d.width(p.font(.semibold), 14, i18n.tr("Usar emoji", "Use Emoji")) + 32, .h = 34 };
    if (ui.botaoEm(ctx, p.dl, 0x6b0f, br, i18n.tr("Usar emoji", "Use Emoji"), .suave, on and valido) or (enter and on and valido)) {
        if (ca.dupe(u8, txt)) |owned| {
            pedirIcone(ctx, r.id, .{ .emoji = owned });
            @memset(&emoji_buf, 0);
        } else |_| {}
    }
    p.y += 46;
    if (txt.len > 0 and !valido) {
        p.y -= 6;
        p.nota(i18n.tr("Isso não parece um emoji só.", "That doesn't look like a single emoji."));
    }
}

/// O seletor de arquivos devolveu a imagem do ícone.
pub fn takePicked(st: *State, now_ms: i64, path: [:0]const u8) bool {
    if (!picking_icone) return false;
    picking_icone = false;
    // A tela fechou ou o cargo mudou desde o clique: o arquivo vai para quem mais quiser.
    if (!ui.aberto or ui.aba != .cargos or sel == 0) return false;
    if (@import("../core/image_uri.zig").mimeOf(path) == null) {
        st.showToast(now_ms, true, "use PNG, JPG, GIF ou WEBP", "use PNG, JPG, GIF or WEBP", .{});
        return true;
    }
    if ((ui.fileSize(path) orelse std.math.maxInt(u64)) > sv.max_icone_bytes) {
        st.showToast(now_ms, true, "o ícone passa de 256 KB", "the icon is over 256 KB", .{});
        return true;
    }
    if (icone_arquivo) |a| ca.free(a);
    icone_arquivo = ca.dupeSentinel(u8, path, 0) catch null;
    icone_para = sel;
    return true;
}

/// As cores prontas, "sem cor" e o código (#RRGGBB).
fn cores(p: *ui.Pg, on: bool) void {
    paleta(p, on, &edit.cor, &cor_buf, 0x5e00, false);
}

/// Uma paleta: as cores prontas (e "sem cor", menos na segunda do degradê) e o código.
fn paleta(p: *ui.Pg, on: bool, alvo: *u32, buf: *[10]u8, id_base: usize, segunda: bool) void {
    const ctx = p.ctx;
    const s: f32 = 28;
    const por_linha: usize = @max(1, @as(usize, @intFromFloat(@floor((p.w + 6) / (s + 6)))));
    const primeira: usize = @intFromBool(segunda);
    const pre = if (segunda) "sv-cor2" else "sv-cor";
    for (primeira..sv.cores.len + 1) |i| {
        const k = i - primeira;
        const col = k % por_linha;
        if (k > 0 and col == 0) p.y += s + 6;
        const r: d.Rect = .{ .x = p.x + @as(f32, @floatFromInt(col)) * (s + 6), .y = p.y, .w = s, .h = s };
        const v: u32 = if (i == 0) 0 else sv.cores[i - 1];
        const hb = d.hit(ctx, id_base + i, r);
        qa.mark(r, "{s}:{d}", .{ pre, i });
        if (hb.clicked and on) {
            alvo.* = v;
            corTexto();
        }
        const fade: f32 = if (on) 1 else 0.45;
        if (i == 0) {
            d.rect(p.dl, r, ctx.col(.rail).alpha(fade), 6);
            d.line(p.dl, r.x + 7, r.bottom() - 7, r.right() - 7, r.y + 7, ctx.col(.danger).alpha(fade), 2);
            d.tip(ctx, r, i18n.tr("Sem cor", "No color"), hb.hovered);
        } else d.rect(p.dl, r, d.Rgba.hex(v).alpha(fade), 6);
        if (alvo.* == v) d.border(p.dl, r.inset(-3, -3), ctx.col(.text), 8, 2);
    }
    p.y += s + 12;
    const ir: d.Rect = .{ .x = p.x, .y = p.y, .w = 140, .h = 34 };
    qa.mark(ir, "{s}-hex", .{pre});
    if (!on) c.ImGui_BeginDisabled(true);
    _ = forum.textInput(ctx, p.dl, ir, if (segunda) "##sv-cor2-hex" else "##sv-cor-hex", "#RRGGBB", buf, 0);
    if (!on) c.ImGui_EndDisabled();
    if (sv.corDeTexto(std.mem.sliceTo(buf, 0))) |v| alvo.* = v;
    d.rect(p.dl, .{ .x = ir.right() + 12, .y = ir.y + 3, .w = 28, .h = 28 }, if (alvo.* != 0) d.Rgba.hex(alvo.*) else ctx.col(.muted), 6);
    p.y += 50;
}

/// O estilo da cor (uma cor, degradê ou holográfico) e a prévia do nome nele.
fn estiloCor(p: *ui.Pg, r: types.Role, on: bool) void {
    const ctx = p.ctx;
    const opcoes = [_]struct { e: Estilo, pt: []const u8, en: []const u8 }{
        .{ .e = .solida, .pt = "Uma cor", .en = "Solid" },
        .{ .e = .degrade, .pt = "Degradê", .en = "Gradient" },
        .{ .e = .holografica, .pt = "Holográfica", .en = "Holographic" },
    };
    for (opcoes, 0..) |o, i| {
        if (i > 0) p.lado();
        if (p.botao(i18n.tr(o.pt, o.en), if (edit.estilo == o.e) .primario else .suave, on) and on) {
            edit.estilo = o.e;
            // O degradê pede uma cor de começo.
            if (o.e == .degrade and edit.cor == 0) {
                edit.cor = sv.cores[2];
                corTexto();
            }
        }
    }
    // A prévia: o nome do cargo como vai aparecer nas mensagens e na lista de membros.
    const cs = coresDe(&edit);
    const font = p.font(.semibold);
    const nome = if (nomeTxt(&edit).len > 0) nomeTxt(&edit) else r.name;
    const tinta = if (cs.primaria != 0) d.Rgba.hex(cs.primaria).mix(ctx.col(.text), 0.12) else ctx.col(.text);
    const start = p.dl.*.VtxBuffer.Size;
    const nw = d.textClipped(p.dl, font, 16, p.x, p.y + 2, tinta, nome, p.w);
    if (cs.degrade()) {
        const over = ctx.mouse.x >= p.x and ctx.mouse.x < p.x + nw and ctx.mouse.y >= p.y and ctx.mouse.y < p.y + 24;
        w.shadeName(ctx, p.dl, start, p.x, nw, tinta, cs, over);
    }
    qa.mark(.{ .x = p.x, .y = p.y, .w = nw, .h = 22 }, "sv-cor-previa", .{});
    p.y += 32;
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

// --- Sincronia com a categoria -------------------------------------------------------------

var sync_req: u32 = 0;

/// "Sincronizado com a categoria X" ou "Não sincronizado" com o botão "Sincronizar agora",
/// como o Discord mostra no alto das permissões de um canal dentro de categoria. Devolve
/// onde o resto da página começa.
fn linhaSincronia(ctx: *d.Ctx, dl: *c.ImDrawList, ch: *const types.Channel, r: d.Rect, pode_mexer: bool) f32 {
    if (ch.kind == .category) return r.y;
    const pid = ch.parent orelse return r.y;
    const cat = ctx.store.channel(pid) orelse return r.y;
    const sincronizado = canais_ordem.sincronizado(ch.overwrites, cat.info.overwrites);
    const box: d.Rect = .{ .x = r.x, .y = r.y, .w = r.w, .h = 44 };
    d.rect(dl, box, ctx.col(.rail).alpha(0.5), ctx.th.radius);
    var tb: [200]u8 = undefined;
    const nome = d.utf8Prefix(cat.info.name, 60);
    const t = if (sincronizado)
        i18n.fmt(&tb, "Permissões sincronizadas com a categoria: {s}", "Permissions synced with category: {s}", .{nome})
    else
        i18n.fmt(&tb, "Permissões não sincronizadas com a categoria: {s}", "Permissions not synced with category: {s}", .{nome});
    const bl = i18n.tr("Sincronizar agora", "Sync Now");
    const bw: f32 = if (sincronizado) 0 else d.width(ctx.ui.get(.semibold), 14, bl) + 32;
    const ink = if (sincronizado) ctx.col(.online) else ctx.col(.muted);
    if (sincronizado) {
        const cx = box.x + 18;
        const cy = box.y + box.h / 2;
        d.line(dl, cx - 5, cy, cx - 1.5, cy + 4, ink, 2);
        d.line(dl, cx - 1.5, cy + 4, cx + 5, cy - 4, ink, 2);
    } else icons.lock(dl, box.x + 18, box.y + box.h / 2 - 2, ink.u());
    _ = d.textClipped(dl, ctx.ui.get(.medium), 14, box.x + 34, d.centerY(box, 14), ctx.col(.text), t, box.w - 46 - bw);
    if (sincronizado) qa.mark(box, "sv-sincronizado", .{}) else qa.mark(box, "sv-nao-sincronizado", .{});
    if (!sincronizado) {
        const br: d.Rect = .{ .x = box.right() - bw - 6, .y = box.y + 5, .w = bw, .h = 34 };
        if (ui.botaoEm(ctx, dl, 0x6b04, br, if (sync_req != 0) i18n.tr("Sincronizando…", "Syncing…") else bl, .primario, pode_mexer and sync_req == 0 and ow_req == 0)) {
            const copia = if (cat.info.overwrites.len > 0) ca.dupe(types.Overwrite, cat.info.overwrites) catch return box.bottom() + 12 else &.{};
            sync_req = ui.novoReq();
            // A exceção aberta pode sumir junto: o formulário recomeça.
            ow_de = .{ 0, 0 };
            ctx.act(.{ .servidor = .{ .sincronizar = .{ .req = sync_req, .channel = ch.id, .excecoes = copia } } });
        }
    }
    return box.bottom() + 12;
}

// --- Pôr uma pessoa na lista --------------------------------------------------------------

var busca_on = false;
var busca_buf: [member_search.max_len + 1]u8 = @splat(0);
/// O que já foi procurado (o texto e quantos membros o app conhecia), para não refazer.
var busca_de: u64 = std.math.maxInt(u64);
var achados: [40]Id = undefined;
var n_achados: usize = 0;
/// A busca no servidor inteiro (op 8 com `query`), 300 ms depois da última tecla.
var digitou_ms: i64 = 0;
var pedida: ?member_search.Query = null;

fn contem(nome: []const u8, q: []const u8) bool {
    if (q.len == 0) return true;
    if (nome.len < q.len) return false;
    var i: usize = 0;
    while (i + q.len <= nome.len) : (i += 1) if (std.ascii.eqlIgnoreCase(nome[i .. i + q.len], q)) return true;
    return false;
}

/// Quem do servidor combina com `q` (o apelido ou o nome) e ainda não
/// tem exceção no canal: os da lista de membros e todo mundo que o app já viu lá.
fn refazBusca(ctx: *d.Ctx, ch: *const types.Channel, q: []const u8) void {
    n_achados = 0;
    const store = ctx.store;
    var it = store.members.keyIterator();
    while (it.next()) |k| {
        if (k.*[0] != ch.guild or n_achados == achados.len) continue;
        const uid = k.*[1];
        if (exc(ch, uid) != null) continue;
        const u = store.user(uid) orelse continue;
        const nick = store.nameIn(ch.guild, uid) orelse u.name;
        if (!contem(nick, q) and !contem(u.name, q)) continue;
        achados[n_achados] = uid;
        n_achados += 1;
    }
}

fn buscaPessoa(ctx: *d.Ctx, dl: *c.ImDrawList, ch: *const types.Channel, r: d.Rect) void {
    const ir: d.Rect = .{ .x = r.x, .y = r.y, .w = r.w, .h = 36 };
    qa.mark(ir, "sv-busca-pessoa", .{});
    const antes_txt = std.mem.sliceTo(&busca_buf, 0);
    var antes: [member_search.max_len]u8 = undefined;
    @memcpy(antes[0..antes_txt.len], antes_txt);
    const antes_len = antes_txt.len;
    if (c.ImGui_IsWindowAppearing() or busca_de == std.math.maxInt(u64)) c.ImGui_SetKeyboardFocusHere();
    _ = forum.textInput(ctx, dl, ir, "##sv-busca-pessoa", i18n.trZ("Buscar pessoas", "Search members").ptr, &busca_buf, 0);
    if (c.ImGui_IsItemFocused() and c.ImGui_IsKeyPressed(c.ImGuiKey_Escape)) busca_on = false;
    const q = std.mem.trim(u8, std.mem.sliceTo(&busca_buf, 0), " ");
    if (!std.mem.eql(u8, antes[0..antes_len], std.mem.sliceTo(&busca_buf, 0))) digitou_ms = ctx.now_ms;
    const chave = std.hash.Wyhash.hash(ctx.store.members.count(), q) +% ch.overwrites.len;
    if (chave != busca_de) {
        busca_de = chave;
        refazBusca(ctx, ch, q);
    }
    // Pouca gente conhecida com esse começo: pergunta ao Discord (com os limites de lá).
    if (member_search.make(ch.guild, q)) |mq| if (n_achados < 8) {
        const ja = if (pedida) |p| p.eql(mq) else false;
        if (!ja) {
            const falta = digitou_ms + member_search.debounce_ms - ctx.now_ms;
            if (falta <= 0) {
                ctx.act(.{ .search_members = mq });
                pedida = mq;
            } else anim.at(ctx.now_ms + falta);
        }
    };
    const lr: d.Rect = .{ .x = r.x - 6, .y = ir.bottom() + 8, .w = r.w + 12, .h = r.h - ir.h - 8 };
    const ldl = d.beginRegion(ctx, "##sv-busca-lista", lr, 0);
    ctx.dl = ldl;
    var y = c.ImGui_GetCursorScreenPos().y;
    if (n_achados == 0) {
        _ = inbox.wrapText(ldl, ctx.ui.get(.regular), 13, lr.x + 8, y + 4, r.w - 4, if (q.len < member_search.min_chars) i18n.tr("Digite parte do nome.", "Type part of a name.") else i18n.tr("Ninguém encontrado (ainda).", "Nobody found (yet)."), 3, ctx.col(.faint));
        y += 40;
    }
    for (achados[0..n_achados], 0..) |uid, i| {
        const row: d.Rect = .{ .x = lr.x + 6, .y = y, .w = r.w, .h = 32 };
        y += 34;
        if (row.bottom() < lr.y or row.y > lr.bottom()) continue;
        const hb = d.hit(ctx, 0x6b40 + i, row);
        qa.mark(row, "sv-add-pessoa:{d}", .{uid});
        if (hb.hovered) d.rect(ldl, row, ctx.col(.hover), ctx.th.radius);
        w.avatarIn(ctx, ldl, ch.guild, row.x + 14, row.y + row.h / 2, 20, uid, .circle, null, 1);
        const nome = ctx.store.nameIn(ch.guild, uid) orelse if (ctx.store.user(uid)) |u| u.name else "?";
        _ = d.textClipped(ldl, ctx.ui.get(.medium), 14, row.x + 30, d.centerY(row, 14), ctx.col(.text), nome, row.w - 36);
        if (hb.clicked and ow_req == 0) {
            busca_on = false;
            ow_sel = uid;
            ow_membro = true;
            ow_de = .{ 0, 0 };
            ow_novo = uid;
            ow_novo_ms = ctx.now_ms;
            ow_req = ui.novoReq();
            ow_falha = null;
            ctx.act(.{ .servidor = .{ .permissao = .{ .req = ow_req, .channel = ch.id, .alvo = uid, .membro = true, .allow = 0, .deny = 0 } } });
        }
    }
    d.endRegion(ctx, y + 4, lr.x);
    ctx.dl = dl;
}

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
    // "Explicar permissões…" (ui/permissoes_ver.zig): de quem está escolhido na lista, se é
    // uma pessoa; senão, as nossas. Só lê: vale para quem pode ver a página.
    const ex_lbl = i18n.tr("Explicar permissões…", "Explain Permissions…");
    const ex_w = d.width(fam.get(.semibold), 14, ex_lbl) + 28;
    const ex_r: d.Rect = .{ .x = area.right() - ex_w, .y = area.y - 2, .w = ex_w, .h = 32 };
    if (ui.botaoEm(ctx, dl, 0x5d03, ex_r, ex_lbl, .suave, true)) @import("permissoes_ver.zig").abrirCanal(ctx, ui.guild, ch.id, if (ow_membro) ow_sel else 0);
    _ = d.textClipped(dl, fam.get(.bold), 20, area.x, area.y, ctx.col(.text), i18n.tr("Permissões do canal", "Channel Permissions"), area.w - ex_w - 12);
    const nota = i18n.tr("Exceções por cargo ou pessoa: cada permissão herda o que vale no servidor (/), ou é permitida (✓) ou negada (✗) só aqui.", "Overwrites per role or member: each permission inherits the server's (/), or is allowed (✓) or denied (✗) just here.");
    const nh = inbox.wrapText(dl, fam.get(.regular), 13.5, area.x, area.y + 36, area.w, nota, 3, ctx.col(.faint));
    var top = area.y + 44 + nh;
    const list_w = @min(220, area.w * 0.38);
    const pode_mexer = eu.tem(bit.manage_roles);
    // Dentro de uma categoria: se as permissões são as dela, como o Discord mostra.
    top = linhaSincronia(ctx, dl, ch, .{ .x = area.x, .y = top, .w = area.w, .h = 0 }, pode_mexer);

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
    if (ui.botaoEm(ctx, dl, 0x5d02, ar, add, .suave, pode_mexer and ow_req == 0)) dropdown.toggle(@intFromPtr(&add_key));
    // E uma pessoa: a busca abre no lugar da lista.
    const am: d.Rect = .{ .x = area.x, .y = ar.bottom() + 6, .w = list_w, .h = 34 };
    const add_m = if (busca_on) i18n.tr("Fechar a busca", "Close Search") else i18n.tr("Adicionar pessoa", "Add Member");
    if (ui.botaoEm(ctx, dl, 0x6b03, am, add_m, .suave, pode_mexer and ow_req == 0)) {
        busca_on = !busca_on;
        if (busca_on) {
            @memset(&busca_buf, 0);
            busca_de = std.math.maxInt(u64);
        }
    }
    if (!pode_mexer) busca_on = false;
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
            w.roleDot(ctx, dd.dl, row.rect.x + 14, row.rect.y + 15, 5, r, ctx.col(.muted));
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

    if (busca_on) buscaPessoa(ctx, dl, ch, .{ .x = area.x, .y = am.bottom() + 10, .w = list_w, .h = area.bottom() - am.bottom() - 20 });
    const lr: d.Rect = .{ .x = area.x - 6, .y = am.bottom() + 10, .w = list_w + 12, .h = area.bottom() - am.bottom() - 20 };
    if (!busca_on) {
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
            if (a.member) w.avatar(ctx, ldl, row.x + 14, row.y + row.h / 2, 20, a.id, .circle, null, 1) else if (store.roles.get(a.id)) |r| w.roleDot(ctx, ldl, row.x + 14, row.y + row.h / 2, 5, r, ctx.col(.muted)) else d.circle(ldl, row.x + 14, row.y + row.h / 2, 5, ctx.col(.muted));
            var nb: [24]u8 = undefined;
            _ = d.textClipped(ldl, fam.get(.medium), 14, row.x + 30, d.centerY(row, 14), if (a.id == ow_sel) ctx.col(.text) else ctx.col(.muted), nomeAlvo(ctx, a, &nb), row.w - 36);
        }
        d.endRegion(ctx, y + 4, lr.x);
        ctx.dl = dl;
    }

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
