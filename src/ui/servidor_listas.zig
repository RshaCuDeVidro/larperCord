//! As listas das configurações do servidor: convites (quem convidou, usos,
//! validade, revogar), o registro de auditoria (frases legíveis, filtro por pessoa
//! e por ação, página a página), emojis e figurinhas (subir, renomear, editar,
//! excluir). Cada lista é pedida quando a aba abre e sai da memória quando a tela
//! fecha; só as linhas à vista são desenhadas.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const w = @import("widgets.zig");
const i18n = @import("i18n.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const dropdown = @import("dropdown.zig");
const horario = @import("horario.zig");
const emoji_img = @import("emoji_img.zig");
const media_url = @import("../net/media_url.zig");
const image_uri = @import("../core/image_uri.zig");
const types = @import("../core/types.zig");
const stickers = @import("../core/stickers.zig");
const sv = @import("../core/servidor.zig");
const State = @import("state.zig").State;
const ui = @import("servidor.zig");
const Id = types.Id;

const ca = std.heap.c_allocator;
const bit = sv.bit;

const Carga = enum { nada, carregando, ok, falhou };

pub fn limpar() void {
    if (convites_list.len > 0) ca.free(convites_list);
    convites_list = &.{};
    convites_estado = .nada;
    for (registros.items) |r| r.deinit(ca);
    registros.clearAndFree(ca);
    registro_estado = .nada;
    registro_mais = false;
}

// --- Respostas -----------------------------------------------------------------------------

pub fn deliver(e: sv.Event) void {
    switch (e) {
        .convites => |x| {
            if (x.req != convites_req or x.guild != ui.guild) return if (x.list.len > 0) ca.free(x.list);
            if (convites_list.len > 0) ca.free(convites_list);
            convites_list = x.list;
            convites_estado = if (x.ok) .ok else .falhou;
        },
        .auditoria => |x| {
            if (x.req != registro_req or x.guild != ui.guild) return sv.freeRegistros(ca, x.list);
            registro_req = 0;
            registro_estado = if (x.ok) .ok else .falhou;
            registro_mais = x.ok and x.more;
            defer if (x.list.len > 0) ca.free(x.list);
            registros.appendSlice(ca, x.list) catch {
                for (x.list) |r| r.deinit(ca);
            };
        },
        else => {},
    }
}

/// Resposta de um pedido de mudança daqui (true = era nosso).
pub fn feito(st: *State, f: sv.Feito, now_ms: i64) bool {
    if (f.req == 0) return false;
    const mine = f.req == revogar_req;
    if (!mine) return false;
    if (!f.ok) {
        const e = sv.erro(f.status, f.code);
        st.showToast(now_ms, true, "{s}", "{s}", .{i18n.tr(e.pt, e.en)});
    }
    if (f.req == revogar_req) {
        revogar_req = 0;
        if (f.ok) {
            for (convites_list, 0..) |cv, i| if (std.mem.eql(u8, cv.code.slice(), revogar_code.slice())) {
                std.mem.copyForwards(sv.Convite, convites_list[i .. convites_list.len - 1], convites_list[i + 1 ..]);
                // A alocação acompanha o tamanho (é ela que `limpar` solta).
                if (convites_list.len == 1) {
                    ca.free(convites_list);
                    convites_list = &.{};
                } else convites_list = ca.realloc(convites_list, convites_list.len - 1) catch convites_list;
                break;
            };
            st.showToast(now_ms, false, "convite revogado", "invite revoked", .{});
        }
    }
    return true;
}

// --- Convites --------------------------------------------------------------------------------

var convites_list: []sv.Convite = &.{};
var convites_estado: Carga = .nada;
var convites_req: u32 = 0;
var revogar_req: u32 = 0;
var revogar_code: @import("../core/links.zig").InviteCode = .{};

pub fn carregarConvites(ctx: *d.Ctx) void {
    convites_estado = .carregando;
    convites_req = ui.novoReq();
    ctx.act(.{ .servidor = .{ .convites = .{ .req = convites_req, .guild = ui.guild } } });
}

fn nomeDe(ctx: *d.Ctx, uid: Id, buf: []u8) []const u8 {
    if (uid == 0) return "?";
    if (ctx.store.nameIn(ui.guild, uid)) |n| return n;
    if (ctx.store.user(uid)) |u| return u.name;
    return std.fmt.bufPrint(buf, "{d}", .{uid}) catch "?";
}

fn estadoLinha(p: *ui.Pg, estado: Carga, vazio: bool, txt_vazio: []const u8) bool {
    switch (estado) {
        .nada, .carregando => {
            w.typingDots(p.dl, p.x + 20, p.y + 20, p.ctx.col(.muted), p.ctx.now_ms);
            p.y += 50;
            return false;
        },
        .falhou => {
            p.nota(i18n.tr("Não consegui carregar a lista.", "Couldn't load the list."));
            return false;
        },
        .ok => if (vazio) {
            const r: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = 20 };
            qa.mark(r, "sv-vazio", .{});
            p.nota(txt_vazio);
            return false;
        },
    }
    return true;
}

pub fn convites(p: *ui.Pg) void {
    const ctx = p.ctx;
    p.titulo(i18n.tr("Convites", "Invites"));
    p.nota(i18n.tr("Os links de convite ativos deste servidor. Revogar desliga o link na hora.", "This server's active invite links. Revoking one turns it off right away."));
    if (!estadoLinha(p, convites_estado, convites_list.len == 0, i18n.tr("Nenhum convite ativo.", "No active invites."))) return;
    const now_s = @divTrunc(ctx.now_ms, 1000);
    for (convites_list) |cv| {
        const h: f32 = 58;
        defer p.y += h + 6;
        const r: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = h };
        if (!p.visivel(h)) continue;
        qa.mark(r, "sv-convite:{s}", .{cv.code.slice()});
        if (ctx.hovering(r)) d.rect(p.dl, r, ctx.col(.hover).alpha(0.5), ctx.th.radius);
        w.avatar(ctx, p.dl, r.x + 22, r.y + h / 2, 32, cv.autor, .circle, null, 1);
        var nb: [24]u8 = undefined;
        var l1: [200]u8 = undefined;
        const canal_nome = if (ctx.store.channel(cv.canal)) |cs| cs.info.name else "?";
        const t1 = std.fmt.bufPrint(&l1, "{s}  ·  #{s}", .{ nomeDe(ctx, cv.autor, &nb), canal_nome }) catch "";
        const lbl = if (revogar_req != 0 and std.mem.eql(u8, revogar_code.slice(), cv.code.slice())) i18n.tr("Revogando…", "Revoking…") else i18n.tr("Revogar", "Revoke");
        const bw = inbox.buttonWidth(ctx, lbl);
        const btn: d.Rect = .{ .x = r.right() - bw - 8, .y = r.y + (h - 28) / 2, .w = bw, .h = 28 };
        const room = btn.x - (r.x + 46) - 10;
        _ = d.textClipped(p.dl, p.font(.semibold), 14, r.x + 46, r.y + 9, ctx.col(.text), t1, room);
        var usos: [64]u8 = undefined;
        var vence: [96]u8 = undefined;
        var rel: [64]u8 = undefined;
        const u_txt = if (cv.max_usos > 0) std.fmt.bufPrint(&usos, "{d}/{d}", .{ cv.usos, cv.max_usos }) catch "" else std.fmt.bufPrint(&usos, "{d}", .{cv.usos}) catch "";
        const v_txt = if (cv.vence_s == 0) i18n.tr("não expira", "never expires") else i18n.fmt(&vence, "expira {s}", "expires {s}", .{horario.relative(&rel, cv.vence_s - now_s)});
        var l2: [256]u8 = undefined;
        const t2 = i18n.fmt(&l2, "{s}  ·  usos: {s}  ·  {s}{s}", "{s}  ·  uses: {s}  ·  {s}{s}", .{ cv.code.slice(), u_txt, v_txt, if (cv.temporario) i18n.tr("  ·  temporário", "  ·  temporary") else "" });
        _ = d.textClipped(p.dl, p.font(.regular), 12.5, r.x + 46, r.y + 32, ctx.col(.faint), t2, room);
        qa.mark(btn, "sv-revogar:{s}", .{cv.code.slice()});
        if (inbox.button(ctx, p.dl, p.id(), btn, lbl, true) and revogar_req == 0) {
            revogar_code = cv.code;
            revogar_req = ui.novoReq();
            ctx.act(.{ .servidor = .{ .revogar_convite = .{ .req = revogar_req, .code = cv.code } } });
        }
    }
}

// --- Registro de auditoria ------------------------------------------------------------------------

var registros: std.ArrayList(sv.Registro) = .empty;
var registro_estado: Carga = .nada;
var registro_req: u32 = 0;
var registro_mais = false;
var filtro_user: Id = 0;
var filtro_tipo: u16 = 0;
var key_user: u8 = 0;
var key_tipo: u8 = 0;

/// `mais`: a próxima página (antes da mais velha que já veio); senão do começo.
pub fn carregarAuditoria(ctx: *d.Ctx, mais: bool) void {
    var before: Id = 0;
    if (mais) {
        if (registros.items.len == 0) return;
        before = registros.items[registros.items.len - 1].id;
    } else {
        for (registros.items) |r| r.deinit(ca);
        registros.clearRetainingCapacity();
    }
    registro_estado = if (mais) .ok else .carregando;
    registro_req = ui.novoReq();
    ctx.act(.{ .servidor = .{ .auditoria = .{ .req = registro_req, .guild = ui.guild, .before = before, .user = filtro_user, .tipo = filtro_tipo } } });
}

fn alvoTexto(ctx: *d.Ctx, e: sv.Registro, alvo: sv.Alvo, buf: []u8) []const u8 {
    switch (alvo) {
        .pessoa => return nomeDe(ctx, e.alvo, buf),
        .canal => {
            if (ctx.store.channel(e.alvo)) |cs| return std.fmt.bufPrint(buf, "#{s}", .{d.utf8Prefix(cs.info.name, 60)}) catch cs.info.name;
            if (e.alvo_nome.len > 0) return std.fmt.bufPrint(buf, "#{s}", .{d.utf8Prefix(e.alvo_nome, 60)}) catch e.alvo_nome;
        },
        .cargo => {
            if (ctx.store.roles.get(e.alvo)) |r| return std.fmt.bufPrint(buf, "@{s}", .{d.utf8Prefix(r.name, 60)}) catch r.name;
            if (e.alvo_nome.len > 0) return std.fmt.bufPrint(buf, "@{s}", .{d.utf8Prefix(e.alvo_nome, 60)}) catch e.alvo_nome;
        },
        .emoji => if (e.alvo_nome.len > 0) return std.fmt.bufPrint(buf, ":{s}:", .{d.utf8Prefix(e.alvo_nome, 60)}) catch e.alvo_nome,
        else => if (e.alvo_nome.len > 0) return e.alvo_nome,
    }
    if (e.alvo == 0) return "?";
    return std.fmt.bufPrint(buf, "{d}", .{e.alvo}) catch "?";
}

/// "ana baniu brunão", "kaique criou o canal #geral"… (core/servidor.zig `acoes`).
fn frase(ctx: *d.Ctx, buf: []u8, e: sv.Registro) []const u8 {
    var ab: [96]u8 = undefined;
    var tb: [96]u8 = undefined;
    const autor = nomeDe(ctx, e.autor, &ab);
    inline for (sv.acoes) |a| {
        if (a.tipo == e.tipo) {
            const alvo = alvoTexto(ctx, e, a.alvo, &tb);
            if (comptime a.alvo == .nada) return i18n.fmt(buf, a.pt, a.en, .{autor});
            if (comptime sv.semAutor(a.tipo)) return i18n.fmt(buf, a.pt, a.en, .{alvo});
            return i18n.fmt(buf, a.pt, a.en, .{ autor, alvo });
        }
    }
    return i18n.fmt(buf, "{s} fez a ação {d}", "{s} did action {d}", .{ autor, e.tipo });
}

fn nomeAcao(tipo: u16, buf: []u8) []const u8 {
    if (tipo == 0) return i18n.tr("Todas as ações", "All actions");
    var tmp: [160]u8 = undefined;
    // A frase sem os nomes: "{s} baniu {s}" vira "baniu".
    inline for (sv.acoes) |a| if (a.tipo == tipo) {
        const f = if (comptime a.alvo == .nada or sv.semAutor(a.tipo)) i18n.fmt(&tmp, a.pt, a.en, .{""}) else i18n.fmt(&tmp, a.pt, a.en, .{ "", "" });
        const s = std.mem.trim(u8, f, " ");
        const n = @min(s.len, buf.len);
        @memcpy(buf[0..n], s[0..n]);
        return d.utf8Prefix(buf[0..n], n);
    };
    return std.fmt.bufPrint(buf, "#{d}", .{tipo}) catch "?";
}

pub fn auditoria(p: *ui.Pg) void {
    const ctx = p.ctx;
    const fam = ctx.ui;
    p.titulo(i18n.tr("Registro de auditoria", "Audit Log"));
    // Filtros: quem fez e qual ação.
    const fw = @min(240, (p.w - 12) / 2);
    const ur: d.Rect = .{ .x = p.x, .y = p.y, .w = fw, .h = 34 };
    const tr: d.Rect = .{ .x = p.x + fw + 12, .y = p.y, .w = fw, .h = 34 };
    var ub: [96]u8 = undefined;
    var ubb: [140]u8 = undefined;
    const u_lbl = if (filtro_user == 0) i18n.tr("Todas as pessoas", "All users") else i18n.fmt(&ubb, "Pessoa: {s}", "User: {s}", .{nomeDe(ctx, filtro_user, &ub)});
    var tb: [96]u8 = undefined;
    const t_lbl = nomeAcao(filtro_tipo, &tb);
    if (caixa(ctx, p.dl, p.id(), ur, u_lbl)) dropdown.toggle(@intFromPtr(&key_user));
    if (caixa(ctx, p.dl, p.id(), tr, t_lbl)) dropdown.toggle(@intFromPtr(&key_tipo));
    p.y += 50;
    // As pessoas do filtro: quem aparece no que já veio, e a gente.
    var pessoas: [64]Id = undefined;
    var np: usize = 1;
    pessoas[0] = 0;
    for ([_]Id{ctx.store.me}) |me| {
        pessoas[np] = me;
        np += 1;
    }
    for (registros.items) |r| {
        if (r.autor == 0 or np == pessoas.len) continue;
        if (std.mem.indexOfScalar(Id, pessoas[0..np], r.autor) == null) {
            pessoas[np] = r.autor;
            np += 1;
        }
    }
    if (dropdown.begin(ctx, @intFromPtr(&key_user), ur, @max(ur.w, 220), @as(f32, @floatFromInt(np)) * 30)) |dd_c| {
        var dd = dd_c;
        defer dd.end();
        for (pessoas[0..np]) |uid| {
            const row = dd.row(30, uid == filtro_user);
            qa.mark(row.rect, "sv-filtro-user:{d}", .{uid});
            var nb: [96]u8 = undefined;
            _ = d.textClipped(dd.dl, fam.get(.medium), 14, row.rect.x + 10, d.centerY(row.rect, 14), ctx.col(.text), if (uid == 0) i18n.tr("Todas as pessoas", "All users") else nomeDe(ctx, uid, &nb), row.rect.w - 16);
            if (row.hit.clicked) {
                dropdown.close();
                if (filtro_user != uid) {
                    filtro_user = uid;
                    carregarAuditoria(ctx, false);
                }
            }
        }
    }
    if (dropdown.begin(ctx, @intFromPtr(&key_tipo), tr, @max(tr.w, 260), @as(f32, @floatFromInt(sv.filtro_acoes.len + 1)) * 30)) |dd_c| {
        var dd = dd_c;
        defer dd.end();
        for (0..sv.filtro_acoes.len + 1) |i| {
            const tipo: u16 = if (i == 0) 0 else sv.filtro_acoes[i - 1];
            const row = dd.row(30, tipo == filtro_tipo);
            qa.mark(row.rect, "sv-filtro-acao:{d}", .{tipo});
            var nb: [96]u8 = undefined;
            _ = d.textClipped(dd.dl, fam.get(.medium), 14, row.rect.x + 10, d.centerY(row.rect, 14), ctx.col(.text), nomeAcao(tipo, &nb), row.rect.w - 16);
            if (row.hit.clicked) {
                dropdown.close();
                if (filtro_tipo != tipo) {
                    filtro_tipo = tipo;
                    carregarAuditoria(ctx, false);
                }
            }
        }
    }
    if (!estadoLinha(p, registro_estado, registros.items.len == 0, i18n.tr("Nada no registro com esses filtros.", "Nothing in the log with these filters."))) return;
    const now_s = @divTrunc(ctx.now_ms, 1000);
    for (registros.items) |e| {
        const linhas: f32 = 1 + @as(f32, @floatFromInt(@intFromBool(e.motivo.len > 0))) + @as(f32, @floatFromInt(@intFromBool(e.resumo.len > 0)));
        const h: f32 = 30 + linhas * 18;
        defer p.y += h + 4;
        if (!p.visivel(h)) continue;
        const r: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = h };
        qa.mark(r, "sv-registro:{d}", .{e.id});
        w.avatar(ctx, p.dl, r.x + 18, r.y + 20, 28, if (sv.semAutor(e.tipo)) e.alvo else e.autor, .circle, null, 1);
        var fb: [320]u8 = undefined;
        _ = d.textClipped(p.dl, fam.get(.semibold), 14, r.x + 42, r.y + 4, ctx.col(.text), frase(ctx, &fb, e), r.w - 42);
        var sb: [64]u8 = undefined;
        var yy = r.y + 26;
        _ = d.textClipped(p.dl, fam.get(.regular), 12, r.x + 42, yy, ctx.col(.faint), w.stamp(&sb, @divTrunc(types.snowflakeTime(e.id), 1000), now_s), r.w - 42);
        yy += 18;
        if (e.quantos > 0) {
            var qb: [64]u8 = undefined;
            const q = i18n.plural(&qb, e.quantos, "{d} item", "{d} itens", "{d} item", "{d} items", .{e.quantos});
            _ = d.textClipped(p.dl, fam.get(.regular), 12, r.x + 42 + 160, yy - 18, ctx.col(.faint), q, r.w - 202);
        }
        if (e.motivo.len > 0) {
            var mb: [600]u8 = undefined;
            _ = d.textClipped(p.dl, fam.get(.regular), 13, r.x + 42, yy, ctx.col(.muted), i18n.fmt(&mb, "Motivo: {s}", "Reason: {s}", .{e.motivo}), r.w - 42);
            yy += 18;
        }
        if (e.resumo.len > 0) _ = d.textClipped(p.dl, ctx.mono.get(.regular), 12, r.x + 42, yy, ctx.col(.faint), e.resumo, r.w - 42);
    }
    if (registro_mais) {
        p.y += 8;
        if (p.botao(if (registro_req != 0) i18n.tr("Carregando…", "Loading…") else i18n.tr("Carregar mais", "Load More"), .suave, registro_req == 0)) carregarAuditoria(ctx, true);
    }
}

/// Uma caixa de escolha (abre um `dropdown`).
fn caixa(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, r: d.Rect, label: []const u8) bool {
    const hb = d.hit(ctx, id, r);
    qa.mark(r, "sv-caixa:{s}", .{label});
    d.rect(dl, r, ctx.col(.rail).mix(ctx.col(.elevated), if (hb.hovered) 0.4 else 0.2), ctx.th.radius);
    d.border(dl, r, if (hb.hovered) ctx.col(.accent).alpha(0.6) else ctx.col(.border), ctx.th.radius, 1);
    _ = d.textClipped(dl, ctx.ui.get(.medium), 14, r.x + 10, d.centerY(r, 14), ctx.col(.text), label, r.w - 34);
    @import("icons.zig").chevron(dl, r.right() - 16, r.y + r.h / 2, ctx.col(.muted).u(), 1);
    return hb.clicked;
}
