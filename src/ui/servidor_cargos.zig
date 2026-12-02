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

const Form = struct {
    nome: [101]u8 = @splat(0),
    cor: u32 = 0,
    separado: bool = false,
    mencionavel: bool = false,
    perms: u64 = 0,
};
var sel: Id = 0;
var base: Form = .{};
var edit: Form = .{};
var form_de: Id = 0;
var cor_buf: [10]u8 = @splat(0);
var save_req: u32 = 0;
var criar_req: u32 = 0;
var mover_req: u32 = 0;
var falha: ?ui.Falha = null;
/// O cargo que acabou de nascer: fica selecionado quando chegar.
var novo: Id = 0;

fn formDe(r: types.Role) Form {
    var f: Form = .{ .cor = r.color, .separado = r.hoist, .mencionavel = r.mentionable, .perms = r.permissions };
    const head = d.utf8Prefix(r.name, f.nome.len - 1);
    @memcpy(f.nome[0..head.len], head);
    return f;
}

fn nomeTxt(f: *const Form) []const u8 {
    return std.mem.trim(u8, std.mem.sliceTo(&f.nome, 0), " \t\r\n");
}

fn sujo() bool {
    return !std.mem.eql(u8, nomeTxt(&edit), nomeTxt(&base)) or edit.cor != base.cor or edit.separado != base.separado or edit.mencionavel != base.mencionavel or edit.perms != base.perms;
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
        } else falha = .{ .status = f.status, .code = f.code };
        return true;
    }
    if (f.req == criar_req) {
        criar_req = 0;
        if (f.ok) novo = f.id else falha = .{ .status = f.status, .code = f.code };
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
    const ldl = d.beginRegion(ctx, "##sv-cargos-lista", lr, 0);
    ctx.dl = ldl;
    const o = c.ImGui_GetCursorScreenPos();
    var y = o.y;
    for (ids_, 0..) |rid, i| {
        const row: d.Rect = .{ .x = lr.x + 6, .y = y, .w = list_w, .h = 32 };
        y += 34;
        if (row.bottom() < lr.y or row.y > lr.bottom()) continue;
        const r = store.roles.get(rid) orelse continue;
        const hb = d.hit(ctx, 0x5d10 + i, row);
        qa.mark(row, "sv-cargo:{d}", .{rid});
        if (hb.clicked and rid != sel) {
            sel = rid;
            dropdown.close();
        }
        if (rid == sel) d.rect(ldl, row, ctx.col(.selected), ctx.th.radius) else if (hb.hovered) d.rect(ldl, row, ctx.col(.hover), ctx.th.radius);
        d.circle(ldl, row.x + 14, row.y + row.h / 2, 5, corDe(ctx, r));
        const editavel = sv.podeEditarCargo(eu, r.position, r.id);
        const nw = row.w - 36 - (if (editavel) @as(f32, 0) else 18);
        _ = d.textClipped(ldl, fam.get(.medium), 14, row.x + 28, d.centerY(row, 14), if (rid == sel) ctx.col(.text) else ctx.col(.muted), r.name, nw);
        if (!editavel) icons.lock(ldl, row.right() - 14, row.y + row.h / 2 - 2, ctx.col(.faint).u());
    }
    d.endRegion(ctx, y + 4, lr.x);
    ctx.dl = dl;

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
    if (edit.cor != base.cor) e.cor = edit.cor;
    if (edit.separado != base.separado) e.separado = edit.separado;
    if (edit.mencionavel != base.mencionavel) e.mencionavel = edit.mencionavel;
    if (edit.perms != base.perms) e.permissoes = edit.perms;
    if (e.vazia()) return;
    falha = null;
    save_req = ui.novoReq();
    ctx.act(.{ .servidor = .{ .editar_cargo = .{ .req = save_req, .guild = ui.guild, .role = r.id, .e = e } } });
}

/// Move o cargo um degrau (para cima: -1).
fn mover(ctx: *d.Ctx, eu: sv.Eu, rid: Id, passo: i32) void {
    var pos: [sv.max_cargos + 8]sv.Pos = undefined;
    var n: usize = 0;
    var de: usize = 0;
    var livre: usize = 0;
    for (lista(ctx.store)) |id| {
        if (id == ui.guild or n == pos.len) continue;
        const r = ctx.store.roles.get(id) orelse continue;
        if (id == rid) de = n;
        if (!eu.dono and !sv.podeEditarCargo(eu, r.position, r.id)) livre = n + 1;
        pos[n] = .{ .id = id, .pos = r.position };
        n += 1;
    }
    const para_i = @as(i64, @intCast(de)) + passo;
    if (para_i < 0 or para_i >= n) return;
    var out: [sv.max_cargos + 8]sv.Pos = undefined;
    const mudou = sv.reordenar(pos[0..n], de, @intCast(para_i), livre, &out) orelse return;
    if (mudou.len == 0) return;
    const owned = ca.dupe(sv.Pos, mudou) catch return;
    mover_req = ui.novoReq();
    ctx.act(.{ .servidor = .{ .posicoes = .{ .req = mover_req, .guild = ui.guild, .lista = owned } } });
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
        cores(p, editavel);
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
    if (!everyone and sv.podeApagarCargo(eu, r)) {
        p.divisoria();
        if (p.botao(i18n.tr("Excluir cargo", "Delete Role"), .perigo, true)) dialogos.abrir(ctx, .apagar_cargo, r.id);
    }
}

/// As cores prontas, "sem cor" e o código (#RRGGBB).
fn cores(p: *ui.Pg, on: bool) void {
    const ctx = p.ctx;
    const s: f32 = 28;
    const por_linha: usize = @max(1, @as(usize, @intFromFloat(@floor((p.w + 6) / (s + 6)))));
    for (0..sv.cores.len + 1) |i| {
        const col = i % por_linha;
        if (i > 0 and col == 0) p.y += s + 6;
        const r: d.Rect = .{ .x = p.x + @as(f32, @floatFromInt(col)) * (s + 6), .y = p.y, .w = s, .h = s };
        const v: u32 = if (i == 0) 0 else sv.cores[i - 1];
        const hb = d.hit(ctx, 0x5e00 + i, r);
        qa.mark(r, "sv-cor:{d}", .{i});
        if (hb.clicked and on) {
            edit.cor = v;
            corTexto();
        }
        const fade: f32 = if (on) 1 else 0.45;
        if (i == 0) {
            d.rect(p.dl, r, ctx.col(.rail).alpha(fade), 6);
            d.line(p.dl, r.x + 7, r.bottom() - 7, r.right() - 7, r.y + 7, ctx.col(.danger).alpha(fade), 2);
            d.tip(ctx, r, i18n.tr("Sem cor", "No color"), hb.hovered);
        } else d.rect(p.dl, r, d.Rgba.hex(v).alpha(fade), 6);
        if (edit.cor == v) d.border(p.dl, r.inset(-3, -3), ctx.col(.text), 8, 2);
    }
    p.y += s + 12;
    const ir: d.Rect = .{ .x = p.x, .y = p.y, .w = 140, .h = 34 };
    qa.mark(ir, "sv-cor-hex", .{});
    if (!on) c.ImGui_BeginDisabled(true);
    _ = forum.textInput(ctx, p.dl, ir, "##sv-cor-hex", "#RRGGBB", &cor_buf, 0);
    if (!on) c.ImGui_EndDisabled();
    if (sv.corDeTexto(std.mem.sliceTo(&cor_buf, 0))) |v| edit.cor = v;
    d.rect(p.dl, .{ .x = ir.right() + 12, .y = ir.y + 3, .w = 28, .h = 28 }, if (edit.cor != 0) d.Rgba.hex(edit.cor) else ctx.col(.muted), 6);
    p.y += 50;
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
    // "Explicar permissões…" (ui/permissoes_ver.zig): de quem está escolhido na lista, se é
    // uma pessoa; senão, as nossas. Só lê: vale para quem pode ver a página.
    const ex_lbl = i18n.tr("Explicar permissões…", "Explain Permissions…");
    const ex_w = d.width(fam.get(.semibold), 14, ex_lbl) + 28;
    const ex_r: d.Rect = .{ .x = area.right() - ex_w, .y = area.y - 2, .w = ex_w, .h = 32 };
    if (ui.botaoEm(ctx, dl, 0x5d03, ex_r, ex_lbl, .suave, true)) @import("permissoes_ver.zig").abrirCanal(ctx, ui.guild, ch.id, if (ow_membro) ow_sel else 0);
    _ = d.textClipped(dl, fam.get(.bold), 20, area.x, area.y, ctx.col(.text), i18n.tr("Permissões do canal", "Channel Permissions"), area.w - ex_w - 12);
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
