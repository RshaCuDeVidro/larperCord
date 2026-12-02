//! A aba Membros das configurações do servidor (com "Gerenciar servidor"): a busca do
//! Discord pelos membros (core/membros_admin.zig), página por página, com o nome ou o
//! ID, o filtro por cargo e a ordem de entrada; em cada um, quando entrou e os cargos,
//! e as ações de sempre: dar e tirar cargos (com "Gerenciar cargos", só os abaixo do
//! nosso), castigar, expulsar e banir (o diálogo de ui/moderacao.zig, com a regra de
//! quem pode o quê de lá). Embaixo do título, "Remover inativos" (a poda): quantos
//! saem com os dias e os cargos escolhidos (GET), e o clique que remove (POST).
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const w = @import("widgets.zig");
const i18n = @import("i18n.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const dropdown = @import("dropdown.zig");
const types = @import("../core/types.zig");
const sv = @import("../core/servidor.zig");
const ma = sv.membros;
const geral = sv.geral;
const mod = @import("../core/moderacao.zig");
const moderacao = @import("moderacao.zig");
const State = @import("state.zig").State;
const ui = @import("servidor.zig");
const gui = @import("servidor_geral.zig");
const Id = types.Id;

const ca = std.heap.c_allocator;
const bit = sv.bit;

// --- Estado ------------------------------------------------------------------------------

var guild_de: Id = 0;
var lista: std.ArrayList(ma.Membro) = .empty;
/// A busca que a lista mostra e a que a caixa pede.
var mostrada: ma.Busca = .{};
var busca_req: u32 = 0;
var proximo: ?ma.Cursor = null;
/// A página pedida é a continuação (soma) ou uma busca nova (troca).
var somar = false;
var total: u32 = 0;
var carregado = false;
var indexando = false;
var falhou: ?ui.Falha = null;
var texto_buf: [ma.max_busca + 1]u8 = @splat(0);
var texto_ms: i64 = 0;
var cargo_filtro: Id = 0;
var ordem: ma.Ordem = .recentes;
var filtro_key: u8 = 0;
/// Dar ou tirar um cargo: um pedido por vez.
var cargo_req: u32 = 0;
var cargo_pedido: struct { user: Id = 0, role: Id = 0, dar: bool = false } = .{};
var falha: ?ui.Falha = null;
var cargos_de: Id = 0;
var cargos_key: u8 = 0;
/// O diálogo de moderação foi aberto daqui: ao fechar, a lista vem de novo.
var moderando = false;

// A poda.
var poda_aberta = false;
var poda_dias: u8 = 7;
var poda_cargos: std.ArrayList(Id) = .empty;
var poda_req: u32 = 0;
var poda_conta: ?u32 = null;
/// Os dias ou os cargos mudaram com uma conta saindo: conta de novo ao voltar.
var poda_suja = false;
var poda_exec = false;
var poda_falha: ?ui.Falha = null;
var poda_key: u8 = 0;

pub fn limpar() void {
    ma.freeMembros(ca, lista.toOwnedSlice(ca) catch &.{});
    lista = .empty;
    guild_de = 0;
    mostrada = .{};
    busca_req = 0;
    proximo = null;
    total = 0;
    carregado = false;
    indexando = false;
    falhou = null;
    @memset(&texto_buf, 0);
    texto_ms = 0;
    cargo_filtro = 0;
    ordem = .recentes;
    cargo_req = 0;
    falha = null;
    cargos_de = 0;
    moderando = false;
    poda_aberta = false;
    poda_dias = 7;
    poda_cargos.clearAndFree(ca);
    poda_req = 0;
    poda_conta = null;
    poda_suja = false;
    poda_exec = false;
    poda_falha = null;
}

/// Uma busca nova (a primeira página) com o que a caixa e os filtros pedem.
pub fn carregar(ctx: *d.Ctx) void {
    if (guild_de != ui.guild) {
        limpar();
        guild_de = ui.guild;
    }
    var b = ma.Busca.com(std.mem.sliceTo(&texto_buf, 0), cargo_filtro, ordem);
    b.depois = null;
    pedir(ctx, b);
}

fn pedir(ctx: *d.Ctx, b: ma.Busca) void {
    busca_req = ui.novoReq();
    falhou = null;
    indexando = false;
    somar = b.depois != null;
    if (!somar) mostrada = b;
    ctx.act(.{ .servidor = .{ .membros = .{ .req = busca_req, .guild = ui.guild, .busca = b } } });
}

pub fn deliver(e: sv.Event) bool {
    switch (e) {
        .membros => |x| {
            if (x.req != busca_req) return false;
            busca_req = 0;
            if (!x.ok) {
                ma.freeMembros(ca, x.list);
                indexando = x.indexando;
                if (!x.indexando) falhou = .{ .status = x.status, .code = x.code };
                return true;
            }
            // A primeira página troca a lista; as outras somam.
            if (!somar) {
                ma.freeMembros(ca, lista.toOwnedSlice(ca) catch &.{});
                lista = .empty;
            }
            lista.appendSlice(ca, x.list) catch {
                ma.freeMembros(ca, x.list);
                return true;
            };
            if (x.list.len > 0) ca.free(x.list);
            proximo = ma.proxima(lista.items, x.veio);
            total = x.total;
            carregado = true;
            return true;
        },
        else => return false,
    }
}

/// A poda e os cargos respondem por aqui (a conta chega como `poda`).
pub fn feito(st: *State, f: sv.Feito, now_ms: i64) bool {
    if (f.req == 0 or f.req != cargo_req) return false;
    cargo_req = 0;
    if (!f.ok) {
        falha = ui.Falha.de(f);
        const er = sv.erro(f.status, f.code);
        st.showToast(now_ms, true, "{s}", "{s}", .{i18n.tr(er.pt, er.en)});
        return true;
    }
    falha = null;
    // A lista muda na hora (o Discord manda o GUILD_MEMBER_UPDATE para o Store).
    for (lista.items) |*m| if (m.id == cargo_pedido.user) {
        var novo: std.ArrayList(Id) = .empty;
        for (m.cargos) |r| if (r != cargo_pedido.role) novo.append(ca, r) catch {};
        if (cargo_pedido.dar) novo.append(ca, cargo_pedido.role) catch {};
        if (m.cargos.len > 0) ca.free(m.cargos);
        m.cargos = novo.toOwnedSlice(ca) catch &.{};
    };
    st.showToast(now_ms, false, "cargos atualizados", "roles updated", .{});
    return true;
}

/// O resultado da poda (a conta ou quantos saíram).
pub fn podaChegou(st: *State, x: anytype, now_ms: i64) void {
    if (x.f.req == 0 or x.f.req != poda_req) return;
    poda_req = 0;
    if (!x.f.ok) {
        poda_falha = ui.Falha.de(x.f);
        poda_exec = false;
        return;
    }
    poda_falha = null;
    if (poda_exec) {
        poda_exec = false;
        poda_conta = null;
        poda_aberta = false;
        var b: [96]u8 = undefined;
        const n = x.quantos orelse 0;
        st.showToast(now_ms, false, "{s}", "{s}", .{i18n.plural(&b, n, "{d} membro removido", "{d} membros removidos", "{d} member pruned", "{d} members pruned", .{n})});
        recarregar = true;
        return;
    }
    poda_conta = x.quantos;
}

var recarregar = false;

// --- A página ------------------------------------------------------------------------------

pub fn pagina(p: *ui.Pg) void {
    const ctx = p.ctx;
    if (guild_de != ui.guild) carregar(ctx);
    if (moderando and ctx.st.popup == .none) {
        moderando = false;
        recarregar = true;
    }
    if (recarregar and busca_req == 0) {
        recarregar = false;
        carregar(ctx);
    }
    // A caixa: depois de um tempo sem digitar, a busca nova sai sozinha (uma por vez).
    const pedida = ma.Busca.com(std.mem.sliceTo(&texto_buf, 0), cargo_filtro, ordem);
    if (busca_req == 0 and carregado and !pedida.mesma(&mostrada) and ctx.now_ms - texto_ms >= ma.espera_ms) carregar(ctx);

    p.titulo(i18n.tr("Membros", "Members"));
    poda(p);
    p.divisoria();

    // Busca, filtro e ordem.
    const sr: d.Rect = .{ .x = p.x, .y = p.y, .w = @max(p.w - 230, 160), .h = 36 };
    qa.mark(sr, "sv-membros-busca", .{});
    if (p.visivel(sr.h)) {
        const antes = ma.Busca.com(std.mem.sliceTo(&texto_buf, 0), 0, .recentes);
        _ = forum.textInput(ctx, p.dl, sr, "##sv-membros-busca", i18n.trZ("Buscar pelo nome ou pelo ID", "Search by name or ID").ptr, &texto_buf, 0);
        if (!antes.mesma(&ma.Busca.com(std.mem.sliceTo(&texto_buf, 0), 0, .recentes))) texto_ms = ctx.now_ms;
    }
    const fr: d.Rect = .{ .x = sr.right() + 10, .y = p.y, .w = p.x + p.w - sr.right() - 10, .h = 36 };
    qa.mark(fr, "sv-membros-cargo", .{});
    const flbl = if (cargo_filtro != 0) (if (ctx.store.roles.get(cargo_filtro)) |r| r.name else "?") else i18n.tr("Todos os cargos", "All roles");
    if (p.visivel(fr.h) and ui.botaoEm(ctx, p.dl, 0x4200, fr, flbl, .suave, true)) dropdown.toggle(@intFromPtr(&filtro_key));
    filtroCargo(p, fr);
    p.y += 46;
    const ords = [_][]const u8{ i18n.tr("Entrou por último", "Newest first"), i18n.tr("Entrou primeiro", "Oldest first") };
    if (gui.fichas(p, 0x4204, "sv-membros-ordem", &ords, @intFromEnum(ordem) - 1, true)) |i| {
        ordem = if (i == 0) .recentes else .antigos;
        texto_ms = 0;
    }

    if (indexando) {
        p.nota(i18n.tr("O Discord ainda está montando a lista de membros deste servidor. Tente de novo em alguns segundos.", "Discord is still indexing this server's members. Try again in a few seconds."));
        if (p.botao(i18n.tr("Tentar de novo", "Try Again"), .suave, busca_req == 0)) carregar(ctx);
        return;
    }
    if (falhou) |f| {
        p.y += ui.falhaLinha(ctx, p.dl, p.x, p.y, p.w, f) + 8;
        if (p.botao(i18n.tr("Tentar de novo", "Try Again"), .suave, busca_req == 0)) carregar(ctx);
        return;
    }
    if (!carregado) {
        w.typingDots(p.dl, p.x + 20, p.y + 10, ctx.col(.muted), ctx.now_ms);
        p.y += 30;
        return;
    }
    var cb: [96]u8 = undefined;
    p.nota(i18n.plural(&cb, total, "{d} membro", "{d} membros", "{d} member", "{d} members", .{total}));
    if (falha) |f| p.y += ui.falhaLinha(ctx, p.dl, p.x, p.y, p.w, f) + 8;
    if (lista.items.len == 0) p.nota(i18n.tr("Ninguém com esse nome ou cargo.", "Nobody with that name or role."));
    for (lista.items, 0..) |*m, i| linha(p, m, i);
    if (proximo) |cur| {
        if (p.botao(if (busca_req != 0) i18n.tr("Carregando…", "Loading…") else i18n.tr("Carregar mais", "Load More"), .suave, busca_req == 0)) {
            var b = mostrada;
            b.depois = cur;
            pedir(ctx, b);
        }
    }
}

/// O filtro de cargo: "Todos os cargos" e os do servidor.
fn filtroCargo(p: *ui.Pg, fr: d.Rect) void {
    const ctx = p.ctx;
    var rids: [256]Id = undefined;
    const n = cargosDoServidor(ctx, &rids);
    if (dropdown.begin(ctx, @intFromPtr(&filtro_key), fr, @max(fr.w, 240), @as(f32, @floatFromInt(n + 1)) * 30)) |dd_c| {
        var dd = dd_c;
        defer dd.end();
        const todos = dd.row(30, cargo_filtro == 0);
        qa.mark(todos.rect, "sv-membros-cargo:0", .{});
        _ = d.textClipped(dd.dl, ctx.ui.get(.medium), 14, todos.rect.x + 10, d.centerY(todos.rect, 14), ctx.col(.muted), i18n.tr("Todos os cargos", "All roles"), todos.rect.w - 16);
        if (todos.hit.clicked) {
            cargo_filtro = 0;
            texto_ms = 0;
            dropdown.close();
        }
        for (rids[0..n]) |rid| {
            const r = ctx.store.roles.get(rid) orelse continue;
            const row = dd.row(30, rid == cargo_filtro);
            qa.mark(row.rect, "sv-membros-cargo:{d}", .{rid});
            d.circle(dd.dl, row.rect.x + 14, row.rect.y + 15, 4, if (r.color != 0) d.Rgba.hex(r.color) else ctx.col(.muted));
            _ = d.textClipped(dd.dl, ctx.ui.get(.medium), 14, row.rect.x + 26, d.centerY(row.rect, 14), ctx.col(.text), r.name, row.rect.w - 32);
            if (row.hit.clicked) {
                cargo_filtro = rid;
                texto_ms = 0;
                dropdown.close();
            }
        }
    }
}

/// Os cargos do servidor (sem o @everyone), de cima para baixo.
fn cargosDoServidor(ctx: *d.Ctx, out: []Id) usize {
    var lst: [256]types.Role = undefined;
    var n: usize = 0;
    var it = ctx.store.roles.valueIterator();
    while (it.next()) |r| {
        if (r.guild != ui.guild or r.id == ui.guild or n == lst.len) continue;
        lst[n] = r.*;
        n += 1;
    }
    std.mem.sort(types.Role, lst[0..n], {}, sv.ordemCargos);
    const k = @min(n, out.len);
    for (lst[0..k], 0..) |r, i| out[i] = r.id;
    return k;
}

fn linha(p: *ui.Pg, m: *const ma.Membro, i: usize) void {
    const ctx = p.ctx;
    const alto: f32 = 76;
    const row: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = alto };
    p.y += alto + 6;
    if (!p.visivel(alto)) return;
    qa.mark(row, "sv-membro:{d}", .{m.id});
    d.rect(p.dl, row, ctx.col(.rail).alpha(0.5), ctx.th.radius);
    w.avatarIn(ctx, p.dl, ui.guild, row.x + 32, row.y + 30, 40, m.id, .circle, null, 1);
    const u = ctx.store.user(m.id);
    const nome = if (m.apelido.len > 0) m.apelido else if (u) |x| x.name else "?";
    const acoes_w: f32 = 300;
    _ = d.textClipped(p.dl, p.font(.semibold), 15, row.x + 62, row.y + 8, ctx.col(.text), nome, row.w - acoes_w - 70);
    // Quando entrou, castigo e triagem pendente.
    var sb: [220]u8 = undefined;
    var tb: [64]u8 = undefined;
    const now_s = @divTrunc(ctx.now_ms, 1000);
    var sub: []const u8 = if (m.entrou_ms != 0) i18n.fmt(&sb, "Entrou {s}", "Joined {s}", .{w.stamp(&tb, @divTrunc(m.entrou_ms, 1000), now_s)}) else "";
    var sb2: [260]u8 = undefined;
    if (m.castigo_s > now_s) sub = std.fmt.bufPrint(&sb2, "{s}{s}{s}", .{ sub, if (sub.len > 0) " · " else "", i18n.tr("de castigo", "timed out") }) catch sub;
    var sb3: [300]u8 = undefined;
    if (m.pendente) sub = std.fmt.bufPrint(&sb3, "{s}{s}{s}", .{ sub, if (sub.len > 0) " · " else "", i18n.tr("não aceitou as regras", "hasn't accepted the rules") }) catch sub;
    _ = d.textClipped(p.dl, p.font(.regular), 12.5, row.x + 62, row.y + 30, ctx.col(.muted), sub, row.w - acoes_w - 70);
    // Os cargos: fichas com a cor, até onde couber.
    var x = row.x + 62;
    const lim = row.right() - acoes_w - 8;
    var mostrou: usize = 0;
    for (m.cargos) |rid| {
        const r = ctx.store.roles.get(rid) orelse continue;
        const tw = @min(d.width(ctx.ui.get(.medium), 12, r.name), 110) + 22;
        if (x + tw > lim) break;
        const cr: d.Rect = .{ .x = x, .y = row.y + 50, .w = tw, .h = 20 };
        d.rect(p.dl, cr, ctx.col(.elevated), cr.h / 2);
        d.circle(p.dl, cr.x + 9, cr.y + 10, 3.5, if (r.color != 0) d.Rgba.hex(r.color) else ctx.col(.muted));
        _ = d.textClipped(p.dl, ctx.ui.get(.medium), 12, cr.x + 16, d.centerY(cr, 12), ctx.col(.text), r.name, tw - 20);
        x += tw + 4;
        mostrou += 1;
    }
    if (mostrou < m.cargos.len) {
        var mb: [16]u8 = undefined;
        _ = d.textClipped(p.dl, ctx.ui.get(.medium), 12, x + 2, row.y + 53, ctx.col(.muted), std.fmt.bufPrint(&mb, "+{d}", .{m.cargos.len - mostrou}) catch "", 40);
    }

    // As ações: da direita para a esquerda, banir, expulsar, castigar e cargos.
    const pd = mod.podeNoStore(ctx.store, ui.guild, m.id);
    const e = ui.euEm(ctx.store, ui.guild);
    var bx = row.right() - 10;
    const by = row.y + (alto - 30) / 2;
    const base_id = 0x4300 + (i % 200) * 4;
    const botoes = [_]struct { pt: []const u8, en: []const u8, on: bool, q: moderacao.Qual }{
        .{ .pt = "Banir", .en = "Ban", .on = pd.ban, .q = .ban },
        .{ .pt = "Expulsar", .en = "Kick", .on = pd.kick, .q = .kick },
        .{ .pt = "Castigar", .en = "Timeout", .on = pd.timeout, .q = .timeout },
    };
    for (botoes, 0..) |b, k| {
        if (!b.on) continue;
        const t = i18n.tr(b.pt, b.en);
        const bw = d.width(p.font(.semibold), 14, t) + 20;
        bx -= bw;
        const br: d.Rect = .{ .x = bx, .y = by, .w = bw, .h = 30 };
        qa.mark(br, "sv-membro-{s}:{d}", .{ b.pt, m.id });
        if (ui.botaoEm(ctx, p.dl, base_id + k, br, t, if (b.q == .timeout) .suave else .perigo, true)) {
            moderando = true;
            moderacao.abrirPara(ctx, ui.guild, m.id, b.q);
        }
        bx -= 6;
    }
    if (e.tem(bit.manage_roles)) {
        const t = i18n.tr("Cargos", "Roles");
        const bw = d.width(p.font(.semibold), 14, t) + 20;
        bx -= bw;
        const br: d.Rect = .{ .x = bx, .y = by, .w = bw, .h = 30 };
        qa.mark(br, "sv-membro-cargos:{d}", .{m.id});
        if (ui.botaoEm(ctx, p.dl, base_id + 3, br, t, .suave, cargo_req == 0)) {
            cargos_de = m.id;
            dropdown.toggle(@intFromPtr(&cargos_key));
        }
        if (cargos_de == m.id) menuCargos(p, m, br, e);
    }
}

/// Os cargos que dá para dar ou tirar desta pessoa, com o visto nos que ela tem.
fn menuCargos(p: *ui.Pg, m: *const ma.Membro, anchor: d.Rect, e: sv.Eu) void {
    const ctx = p.ctx;
    var rids: [256]Id = undefined;
    const todos = cargosDoServidor(ctx, &rids);
    var n: usize = 0;
    for (rids[0..todos]) |rid| {
        const r = ctx.store.roles.get(rid) orelse continue;
        if (!ma.podeMexerCargo(e.dono, e.tem(bit.manage_roles), e.topo_pos, e.topo_id, r)) continue;
        rids[n] = rid;
        n += 1;
    }
    if (dropdown.begin(ctx, @intFromPtr(&cargos_key), anchor, 260, @as(f32, @floatFromInt(@max(n, 1))) * 30)) |dd_c| {
        var dd = dd_c;
        defer dd.end();
        if (n == 0) {
            const row = dd.row(30, false);
            _ = d.textClipped(dd.dl, ctx.ui.get(.medium), 13, row.rect.x + 10, d.centerY(row.rect, 13), ctx.col(.muted), i18n.tr("Nenhum cargo abaixo do seu", "No role below yours"), row.rect.w - 16);
        }
        for (rids[0..n]) |rid| {
            const r = ctx.store.roles.get(rid) orelse continue;
            const tem = m.temCargo(rid);
            const row = dd.row(30, false);
            qa.mark(row.rect, "sv-membro-cargo:{d}", .{rid});
            d.circle(dd.dl, row.rect.x + 14, row.rect.y + 15, 4, if (r.color != 0) d.Rgba.hex(r.color) else ctx.col(.muted));
            _ = d.textClipped(dd.dl, ctx.ui.get(.medium), 14, row.rect.x + 26, d.centerY(row.rect, 14), ctx.col(.text), r.name, row.rect.w - 60);
            if (tem) {
                const cx = row.rect.right() - 20;
                const cy = row.rect.y + 15;
                d.line(dd.dl, cx - 5, cy, cx - 1, cy + 4, ctx.col(.accent), 2);
                d.line(dd.dl, cx - 1, cy + 4, cx + 6, cy - 4, ctx.col(.accent), 2);
            }
            if (row.hit.clicked and cargo_req == 0) {
                cargo_req = ui.novoReq();
                cargo_pedido = .{ .user = m.id, .role = rid, .dar = !tem };
                falha = null;
                ctx.act(.{ .servidor = .{ .cargo_membro = .{ .req = cargo_req, .guild = ui.guild, .user = m.id, .role = rid, .dar = !tem } } });
                dropdown.close();
            }
        }
    }
}

// --- A poda ------------------------------------------------------------------------------

fn podePodar(ctx: *d.Ctx) bool {
    const e = ui.euEm(ctx.store, ui.guild);
    const so_admin = if (gui.config()) |cfg| cfg.tem(.poda_so_admin) else false;
    return geral.podePodar(e.dono or e.perms & bit.administrator != 0, e.tem(bit.manage_guild), e.tem(bit.kick_members), so_admin);
}

fn contar(ctx: *d.Ctx) void {
    if (poda_req != 0) {
        poda_suja = true;
        return;
    }
    poda_suja = false;
    poda_conta = null;
    poda_falha = null;
    poda_exec = false;
    poda_req = ui.novoReq();
    const cargos: []const Id = if (poda_cargos.items.len > 0) (ca.dupe(Id, poda_cargos.items) catch &.{}) else &.{};
    ctx.act(.{ .servidor = .{ .contar_poda = .{ .req = poda_req, .guild = ui.guild, .dias = poda_dias, .cargos = cargos } } });
}

fn poda(p: *ui.Pg) void {
    const ctx = p.ctx;
    if (!podePodar(ctx)) return;
    if (poda_suja and poda_req == 0) contar(ctx);
    if (!poda_aberta) {
        if (p.botao(i18n.tr("Remover inativos…", "Prune Members…"), .suave, true)) {
            poda_aberta = true;
            contar(ctx);
        }
        return;
    }
    const box_top = p.y;
    p.y += 12;
    const x0 = p.x;
    p.x += 14;
    p.w -= 28;
    defer {
        p.x = x0;
        p.w += 28;
    }
    _ = d.textClipped(p.dl, p.font(.bold), 15, p.x, p.y, ctx.col(.text), i18n.tr("Remover membros inativos", "Prune Members"), p.w);
    p.y += 28;
    p.nota(i18n.tr("Expulsa quem não aparece há esse tempo e não tem cargo nenhum (ou só os cargos incluídos abaixo). Quem sai pode voltar com um convite.", "Kicks members who haven't been seen for this long and have no role (or only the roles included below). They can come back with an invite."));
    p.cabecalho(i18n.tr("Sem aparecer há", "Last seen more than"));
    var lb: [geral.dias_poda.len][]const u8 = undefined;
    var bufs: [geral.dias_poda.len][32]u8 = undefined;
    var sel: ?usize = null;
    for (geral.dias_poda, 0..) |dd, k| {
        lb[k] = i18n.plural(&bufs[k], dd, "{d} dia", "{d} dias", "{d} day", "{d} days", .{dd});
        if (dd == poda_dias) sel = k;
    }
    const ocupado = poda_exec and poda_req != 0;
    if (gui.fichas(p, 0x4210, "sv-poda-dias", &lb, sel, !ocupado)) |k| {
        poda_dias = geral.dias_poda[k];
        contar(ctx);
    }
    // Os cargos incluídos.
    p.cabecalho(i18n.tr("Incluir quem tem estes cargos", "Include members with these roles"));
    var x = p.x;
    var tirar: ?usize = null;
    for (poda_cargos.items, 0..) |rid, k| {
        const t: []const u8 = if (ctx.store.roles.get(rid)) |r| r.name else "?";
        const cw = @min(d.width(ctx.ui.get(.medium), 13, t), 160) + 40;
        if (x + cw > p.x + p.w and x > p.x) {
            x = p.x;
            p.y += 34;
        }
        const r: d.Rect = .{ .x = x, .y = p.y, .w = cw, .h = 28 };
        x += cw + 6;
        const hb = d.hit(ctx, 0x4220 + k, r);
        qa.mark(r, "sv-poda-cargo:{d}", .{rid});
        d.rect(p.dl, r, if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.6), r.h / 2);
        _ = d.textClipped(p.dl, ctx.ui.get(.medium), 13, r.x + 12, d.centerY(r, 13), ctx.col(.text), t, cw - 36);
        const xc = r.right() - 12;
        const xy = r.y + r.h / 2;
        d.line(p.dl, xc - 3.5, xy - 3.5, xc + 3.5, xy + 3.5, ctx.col(.muted), 1.5);
        d.line(p.dl, xc + 3.5, xy - 3.5, xc - 3.5, xy + 3.5, ctx.col(.muted), 1.5);
        if (hb.clicked and !ocupado) tirar = k;
    }
    if (poda_cargos.items.len > 0) p.y += 40;
    if (tirar) |k| {
        _ = poda_cargos.orderedRemove(k);
        contar(ctx);
    }
    const ar: d.Rect = .{ .x = p.x, .y = p.y, .w = d.width(p.font(.semibold), 14, i18n.tr("Incluir cargo…", "Include Role…")) + 32, .h = 34 };
    p.y += 44;
    if (ui.botaoEm(ctx, p.dl, 0x4201, ar, i18n.tr("Incluir cargo…", "Include Role…"), .suave, !ocupado and poda_cargos.items.len < geral.max_cargos_poda)) dropdown.toggle(@intFromPtr(&poda_key));
    var rids: [256]Id = undefined;
    const nr = cargosDoServidor(ctx, &rids);
    var n: usize = 0;
    for (rids[0..nr]) |rid| if (std.mem.indexOfScalar(Id, poda_cargos.items, rid) == null) {
        rids[n] = rid;
        n += 1;
    };
    if (dropdown.begin(ctx, @intFromPtr(&poda_key), ar, 240, @as(f32, @floatFromInt(@max(n, 1))) * 30)) |dd_c| {
        var dd = dd_c;
        defer dd.end();
        for (rids[0..n]) |rid| {
            const r = ctx.store.roles.get(rid) orelse continue;
            const row = dd.row(30, false);
            qa.mark(row.rect, "sv-poda-add-cargo:{d}", .{rid});
            _ = d.textClipped(dd.dl, ctx.ui.get(.medium), 14, row.rect.x + 10, d.centerY(row.rect, 14), ctx.col(.text), r.name, row.rect.w - 16);
            if (row.hit.clicked) {
                poda_cargos.append(ca, rid) catch {};
                dropdown.close();
                contar(ctx);
            }
        }
    }
    // A conta e o botão.
    var cb: [200]u8 = undefined;
    if (poda_falha) |f| {
        p.y += ui.falhaLinha(ctx, p.dl, p.x, p.y, p.w, f) + 8;
    } else if (poda_req != 0 and !poda_exec) {
        w.typingDots(p.dl, p.x + 20, p.y + 10, ctx.col(.muted), ctx.now_ms);
        p.y += 30;
    } else if (poda_conta) |nc| {
        const t = if (nc == 0)
            i18n.tr("Ninguém se encaixa: nada a remover.", "Nobody matches: nothing to prune.")
        else
            i18n.plural(&cb, nc, "{d} membro vai ser removido.", "{d} membros vão ser removidos.", "{d} member will be removed.", "{d} members will be removed.", .{nc});
        const h = inbox.wrapText(p.dl, p.font(.semibold), 14, p.x, p.y, p.w, t, 2, if (nc == 0) ctx.col(.muted) else ctx.col(.danger));
        qa.mark(.{ .x = p.x, .y = p.y, .w = p.w, .h = h }, "sv-poda-conta", .{});
        p.y += h + 10;
    }
    var pb: [96]u8 = undefined;
    const nc = poda_conta orelse 0;
    const pl = if (poda_exec) i18n.tr("Removendo…", "Pruning…") else i18n.plural(&pb, nc, "Remover {d} membro", "Remover {d} membros", "Prune {d} Member", "Prune {d} Members", .{nc});
    if (p.botao(pl, .perigo, poda_req == 0 and nc > 0 and !poda_suja)) {
        poda_exec = true;
        poda_falha = null;
        poda_req = ui.novoReq();
        const cargos: []const Id = if (poda_cargos.items.len > 0) (ca.dupe(Id, poda_cargos.items) catch &.{}) else &.{};
        ctx.act(.{ .servidor = .{ .podar = .{ .req = poda_req, .guild = ui.guild, .dias = poda_dias, .cargos = cargos } } });
    }
    p.lado();
    if (p.botao(i18n.tr("Cancelar", "Cancel"), .suave, !poda_exec)) {
        poda_aberta = false;
        poda_conta = null;
    }
    const box: d.Rect = .{ .x = x0, .y = box_top, .w = p.w + 28, .h = p.y - box_top + 4 };
    d.border(p.dl, box, ctx.col(.danger).alpha(0.5), ctx.th.radius, 1);
    p.y += 14;
}
