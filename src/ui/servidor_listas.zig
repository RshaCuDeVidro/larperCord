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
    sv.freeExpressoes(ca, exprs);
    exprs = &.{};
    exprs_estado = .nada;
    renomeando = 0;
    confirmar = 0;
    picking = .nada;
    picked_clear();
    fig_form = false;
    fig_editando = 0;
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
        .expressoes => |x| {
            if (x.req != exprs_req or x.guild != ui.guild) return sv.freeExpressoes(ca, x.list);
            sv.freeExpressoes(ca, exprs);
            exprs = x.list;
            exprs_estado = if (x.ok) .ok else .falhou;
        },
        else => {},
    }
}

/// Resposta de um pedido de mudança daqui (true = era nosso).
pub fn feito(st: *State, f: sv.Feito, now_ms: i64) bool {
    if (f.req == 0) return false;
    const mine = f.req == revogar_req or f.req == up_req or f.req == ren_req or f.req == del_req or f.req == fig_req;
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
    if (f.req == up_req) {
        up_req = 0;
        if (f.ok) {
            st.showToast(now_ms, false, "enviado ✓", "uploaded ✓", .{});
            fig_form = false;
            picked_clear();
            // A lista com quem subiu cada um vem de novo (inclui o novo).
            refazer_exprs = true;
        }
    }
    if (f.req == ren_req) {
        ren_req = 0;
        if (f.ok) {
            renomeando = 0;
            fig_editando = 0;
        }
    }
    if (f.req == del_req) {
        del_req = 0;
    }
    if (f.req == fig_req) {
        fig_req = 0;
        if (f.ok) fig_editando = 0;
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

// --- Emojis e figurinhas ---------------------------------------------------------------------------

var exprs: []sv.Expressao = &.{};
var exprs_estado: Carga = .nada;
var exprs_req: u32 = 0;
var exprs_fig = false;
var refazer_exprs = false;
var up_req: u32 = 0;
var ren_req: u32 = 0;
var del_req: u32 = 0;
var fig_req: u32 = 0;
/// Renomeando um emoji (o campo aparece na linha dele).
var renomeando: Id = 0;
var ren_buf: [33]u8 = @splat(0);
/// O campo de renomear acabou de aparecer: recebe o teclado.
var ren_focar = false;
/// Excluir pede um segundo clique (até 4 s depois).
var confirmar: Id = 0;
var confirmar_ms: i64 = 0;

/// O que o seletor de arquivos vai trazer, e o arquivo trazido (c_allocator).
var picking: enum { nada, emoji, figurinha } = .nada;
var picked: ?[:0]u8 = null;
var picked_para: enum { nada, emoji, figurinha } = .nada;

fn picked_clear() void {
    if (picked) |p| ca.free(p);
    picked = null;
    picked_para = .nada;
}

pub fn carregarExpressoes(ctx: *d.Ctx, de_figurinhas: bool) void {
    exprs_estado = .carregando;
    exprs_fig = de_figurinhas;
    exprs_req = ui.novoReq();
    ctx.act(.{ .servidor = .{ .expressoes = .{ .req = exprs_req, .guild = ui.guild, .figurinhas = de_figurinhas } } });
}

pub fn takePicked(st: *State, now_ms: i64, path: [:0]const u8) bool {
    // A tela fechou (ou a aba mudou) desde o clique: o arquivo vai para quem mais quiser.
    const aba_ok = ui.aberto and ((picking == .emoji and ui.aba == .emojis) or (picking == .figurinha and ui.aba == .figurinhas));
    if (picking == .nada or !aba_ok) {
        picking = .nada;
        return false;
    }
    defer picking = .nada;
    const max: u64 = if (picking == .emoji) sv.max_emoji_bytes else sv.max_figurinha_bytes;
    const tipo_ok = if (picking == .emoji) image_uri.mimeOf(path) != null else sv.tipoFigurinha(path) != null;
    if (!tipo_ok) {
        if (picking == .emoji) st.showToast(now_ms, true, "use PNG, JPG, GIF ou WEBP", "use PNG, JPG, GIF or WEBP", .{}) else st.showToast(now_ms, true, "use PNG, APNG ou GIF", "use PNG, APNG or GIF", .{});
        return true;
    }
    const size = ui.fileSize(path) orelse {
        st.showToast(now_ms, true, "não consegui ler o arquivo", "couldn't read the file", .{});
        return true;
    };
    if (size > max) {
        st.showToast(now_ms, true, "o arquivo passa de {d} KB", "the file is over {d} KB", .{max / 1024});
        return true;
    }
    picked_clear();
    picked = ca.dupeSentinel(u8, path, 0) catch return true;
    picked_para = if (picking == .emoji) .emoji else .figurinha;
    return true;
}

fn autorDe(id: Id) Id {
    for (exprs) |e| if (e.id == id) return e.autor;
    return 0;
}

fn exprDe(id: Id) ?*const sv.Expressao {
    for (exprs) |*e| if (e.id == id) return e;
    return null;
}

/// O botão de excluir com o segundo clique de confirmação.
fn excluir(ctx: *d.Ctx, p: *ui.Pg, r: d.Rect, id: Id) bool {
    const pendente = confirmar == id and ctx.now_ms - confirmar_ms < 4000;
    if (pendente) @import("anim.zig").at(confirmar_ms + 4000);
    const lbl = if (pendente) i18n.tr("Confirmar?", "Confirm?") else i18n.tr("Excluir", "Delete");
    const bw = inbox.buttonWidth(ctx, lbl);
    const br: d.Rect = .{ .x = r.right() - bw, .y = r.y, .w = bw, .h = r.h };
    qa.mark(br, "sv-excluir:{d}", .{id});
    if (inbox.button(ctx, p.dl, p.id(), br, lbl, true) and del_req == 0) {
        if (pendente) {
            confirmar = 0;
            return true;
        }
        confirmar = id;
        confirmar_ms = ctx.now_ms;
    }
    return false;
}

pub fn emojis(p: *ui.Pg) void {
    const ctx = p.ctx;
    const eu = ui.euEm(ctx.store, ui.guild);
    if (refazer_exprs) {
        refazer_exprs = false;
        carregarExpressoes(ctx, false);
    }
    // O arquivo escolhido sobe na hora, com o nome tirado dele (como no Discord).
    if (picked_para == .emoji and up_req == 0) {
        var nb: [40]u8 = undefined;
        var nome = sv.nomeEmoji(&nb, picked.?);
        if (nome.len < 2) nome = "emoji";
        const arq = picked.?;
        picked = null;
        picked_para = .nada;
        if (ca.dupe(u8, nome)) |owned| {
            up_req = ui.novoReq();
            ctx.act(.{ .servidor = .{ .criar_emoji = .{ .req = up_req, .guild = ui.guild, .nome = owned, .arquivo = arq } } });
        } else |_| ca.free(arq);
    }
    p.titulo(i18n.tr("Emojis", "Emoji"));
    p.nota(i18n.tr("PNG, JPG, GIF ou WEBP de até 256 KB (128×128 fica melhor). O nome vem do arquivo e pode ter de 2 a 32 letras, números e _.", "PNG, JPG, GIF or WEBP up to 256 KB (128×128 looks best). The name comes from the file and can have 2 to 32 letters, numbers and _."));
    if (sv.podeCriarExpressao(eu)) {
        if (p.botao(if (up_req != 0) i18n.tr("Enviando…", "Uploading…") else i18n.tr("Enviar emoji", "Upload Emoji"), .primario, up_req == 0)) {
            picking = .emoji;
            ctx.act(.pick_image);
        }
    }
    const lista: []const types.Emoji = ctx.store.guild_emojis.get(ui.guild) orelse &.{};
    var cb: [64]u8 = undefined;
    p.cabecalho(i18n.plural(&cb, lista.len, "{d} emoji", "{d} emojis", "{d} emoji", "{d} emoji", .{lista.len}));
    if (lista.len == 0) p.nota(i18n.tr("Nenhum emoji ainda.", "No emoji yet."));
    for (lista) |e| {
        const h: f32 = 48;
        defer p.y += h + 4;
        if (!p.visivel(h)) {
            _ = p.id();
            _ = p.id();
            continue;
        }
        const r: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = h };
        qa.mark(r, "sv-emoji:{d}", .{e.id});
        if (ctx.hovering(r)) d.rect(p.dl, r, ctx.col(.hover).alpha(0.5), ctx.th.radius);
        emoji_img.draw(ctx, p.dl, e.id, e.animated, .{ .x = r.x + 8, .y = r.y + 8, .w = 32, .h = 32 }, 1, ctx.hovering(r), false);
        const autor = autorDe(e.id);
        const mexe = sv.podeMexerExpressao(eu, autor, ctx.store.me);
        const bh: f32 = 28;
        const acoes_w: f32 = if (mexe) 200 else 0;
        const room = r.w - 56 - acoes_w;
        if (renomeando == e.id) {
            const ir: d.Rect = .{ .x = r.x + 52, .y = r.y + 7, .w = @max(room - 8, 80), .h = 34 };
            if (ren_focar) {
                c.ImGui_SetKeyboardFocusHere();
                ren_focar = false;
            }
            const enter = forum.textInput(ctx, p.dl, ir, "##sv-emoji-nome", i18n.trZ("nome_do_emoji", "emoji_name").ptr, &ren_buf, c.ImGuiInputTextFlags_EnterReturnsTrue);
            const novo = std.mem.sliceTo(&ren_buf, 0);
            const ok_lbl = i18n.tr("Salvar", "Save");
            const sw = inbox.buttonWidth(ctx, ok_lbl);
            const sr: d.Rect = .{ .x = r.right() - sw - 90, .y = r.y + (h - bh) / 2, .w = sw, .h = bh };
            qa.mark(sr, "sv-ren-salvar", .{});
            const salvar = inbox.button(ctx, p.dl, p.id(), sr, ok_lbl, false) or enter;
            const cx_lbl = i18n.tr("Cancelar", "Cancel");
            const xr: d.Rect = .{ .x = sr.right() + 6, .y = sr.y, .w = inbox.buttonWidth(ctx, cx_lbl), .h = bh };
            if (inbox.button(ctx, p.dl, p.id(), xr, cx_lbl, false)) renomeando = 0;
            if (salvar and sv.nomeEmojiValido(novo) and ren_req == 0) {
                if (ca.dupe(u8, novo)) |owned| {
                    ren_req = ui.novoReq();
                    ctx.act(.{ .servidor = .{ .renomear_emoji = .{ .req = ren_req, .guild = ui.guild, .emoji = e.id, .nome = owned } } });
                } else |_| {}
            } else if (salvar and !sv.nomeEmojiValido(novo)) ctx.st.showToast(ctx.now_ms, true, "o nome precisa de 2 a 32 letras, números e _", "the name needs 2 to 32 letters, numbers and _", .{});
            continue;
        }
        var nb: [80]u8 = undefined;
        _ = d.textClipped(p.dl, p.font(.semibold), 14, r.x + 52, r.y + 7, ctx.col(.text), std.fmt.bufPrint(&nb, ":{s}:", .{d.utf8Prefix(e.name, 40)}) catch e.name, room);
        if (autor != 0) {
            var ab: [96]u8 = undefined;
            var tb: [160]u8 = undefined;
            _ = d.textClipped(p.dl, p.font(.regular), 12, r.x + 52, r.y + 27, ctx.col(.faint), i18n.fmt(&tb, "enviado por {s}", "uploaded by {s}", .{nomeDe(ctx, autor, &ab)}), room);
        }
        if (!mexe) continue;
        const ren_lbl = i18n.tr("Renomear", "Rename");
        const rw = inbox.buttonWidth(ctx, ren_lbl);
        const rr: d.Rect = .{ .x = r.right() - 196, .y = r.y + (h - bh) / 2, .w = rw, .h = bh };
        qa.mark(rr, "sv-renomear:{d}", .{e.id});
        if (inbox.button(ctx, p.dl, p.id(), rr, ren_lbl, false)) {
            renomeando = e.id;
            ren_focar = true;
            @memset(&ren_buf, 0);
            const head = d.utf8Prefix(e.name, 32);
            @memcpy(ren_buf[0..head.len], head);
        }
        if (excluir(ctx, p, .{ .x = r.right() - 96, .y = rr.y, .w = 92, .h = bh }, e.id)) {
            del_req = ui.novoReq();
            ctx.act(.{ .servidor = .{ .apagar_emoji = .{ .req = del_req, .guild = ui.guild, .emoji = e.id } } });
        }
    }
}

var fig_form = false;
var fig_editando: Id = 0;
var fig_nome: [31]u8 = @splat(0);
var fig_desc: [101]u8 = @splat(0);
var fig_tags: [201]u8 = @splat(0);

fn figCampos(p: *ui.Pg) void {
    _ = p.campo(i18n.tr("Nome", "Name"), "##sv-fig-nome", i18n.trZ("De 2 a 30 caracteres", "2 to 30 characters").ptr, &fig_nome, true);
    _ = p.campo(i18n.tr("Emoji ou palavra relacionada", "Related emoji or word"), "##sv-fig-tags", i18n.trZ("Ajuda a achar a figurinha", "Helps people find the sticker").ptr, &fig_tags, true);
    _ = p.campo(i18n.tr("Descrição (opcional)", "Description (optional)"), "##sv-fig-desc", i18n.trZ("De 2 a 100 caracteres", "2 to 100 characters").ptr, &fig_desc, true);
}

fn copia(buf: []u8, s: []const u8) void {
    @memset(buf, 0);
    const head = d.utf8Prefix(s, buf.len - 1);
    @memcpy(buf[0..head.len], head);
}

fn stickerImg(ctx: *d.Ctx, dl: *c.ImDrawList, st: *const stickers.Sticker, r: d.Rect, hovered: bool) void {
    var ub: [160]u8 = undefined;
    const animated = st.format == stickers.format_apng or st.format == stickers.format_gif;
    const url: ?[]const u8 = if (st.format == stickers.format_lottie) null else if (ctx.store.demo)
        std.fmt.bufPrint(&ub, "demo:sticker:{d}:{d}", .{ st.id, @intFromBool(animated) }) catch null
    else
        media_url.stickerUrl(&ub, st.id, st.format);
    const scale = ctx.io.*.DisplayFramebufferScale.x;
    if (url) |u| switch (ctx.images.getEx(u, r.w * scale, r.h * scale, hovered)) {
        .ready => |t| {
            const tw: f32 = @floatFromInt(@max(t.w, 1));
            const th: f32 = @floatFromInt(@max(t.h, 1));
            const k = @min(r.w / tw, r.h / th);
            const x0 = r.x + (r.w - tw * k) / 2;
            const y0 = r.y + (r.h - th * k) / 2;
            c.ImDrawList_AddImageEx(dl, t.ref, d.v(x0, y0), d.v(x0 + tw * k, y0 + th * k), d.v(0, 0), d.v(1, 1), d.Rgba.white.u());
            return;
        },
        else => {},
    };
    d.rect(dl, r, ctx.col(.rail).alpha(0.6), 8);
}

pub fn figurinhas(p: *ui.Pg) void {
    const ctx = p.ctx;
    const eu = ui.euEm(ctx.store, ui.guild);
    if (refazer_exprs) {
        refazer_exprs = false;
        carregarExpressoes(ctx, true);
    }
    if (picked_para == .figurinha and !fig_form) {
        fig_form = true;
        fig_editando = 0;
        var nb: [40]u8 = undefined;
        copia(&fig_nome, sv.nomeEmoji(&nb, picked.?));
        @memset(&fig_desc, 0);
        copia(&fig_tags, std.mem.sliceTo(&fig_nome, 0));
    }
    p.titulo(i18n.tr("Figurinhas", "Stickers"));
    p.nota(i18n.tr("PNG, APNG ou GIF de até 512 KB, em 320×320. Quantas cabem depende do nível de impulso do servidor.", "PNG, APNG or GIF up to 512 KB, at 320×320. How many fit depends on the server's boost level."));
    const pode_criar = sv.podeCriarExpressao(eu);
    if (fig_form and picked != null) {
        p.cabecalho(i18n.tr("Nova figurinha", "New sticker"));
        _ = d.textClipped(p.dl, p.font(.regular), 12.5, p.x, p.y, ctx.col(.faint), std.fs.path.basename(picked.?), p.w);
        p.y += 22;
        figCampos(p);
        const nome = std.mem.sliceTo(&fig_nome, 0);
        const desc = std.mem.sliceTo(&fig_desc, 0);
        const tags = std.mem.sliceTo(&fig_tags, 0);
        const ok = sv.figurinhaValida(nome, desc, tags);
        if (p.botao(if (up_req != 0) i18n.tr("Enviando…", "Uploading…") else i18n.tr("Enviar", "Upload"), .primario, ok and up_req == 0)) {
            const n_ = ca.dupe(u8, std.mem.trim(u8, nome, " ")) catch return;
            const d_ = ca.dupe(u8, std.mem.trim(u8, desc, " ")) catch return ca.free(n_);
            const t_ = ca.dupe(u8, std.mem.trim(u8, tags, " ")) catch {
                ca.free(n_);
                return ca.free(d_);
            };
            const arq = ca.dupeSentinel(u8, picked.?, 0) catch {
                ca.free(n_);
                ca.free(d_);
                return ca.free(t_);
            };
            up_req = ui.novoReq();
            ctx.act(.{ .servidor = .{ .criar_figurinha = .{ .req = up_req, .guild = ui.guild, .nome = n_, .descricao = d_, .tags = t_, .arquivo = arq } } });
        }
        p.lado();
        if (p.botao(i18n.tr("Cancelar", "Cancel"), .suave, up_req == 0)) {
            fig_form = false;
            picked_clear();
        }
        if (!ok) p.nota(i18n.tr("O nome precisa de 2 a 30 caracteres, a palavra de 1 a 200 e a descrição, se tiver, de 2 a 100.", "The name needs 2 to 30 characters, the word 1 to 200 and the description, if any, 2 to 100."));
        p.divisoria();
    } else if (pode_criar) {
        if (p.botao(i18n.tr("Enviar figurinha", "Upload Sticker"), .primario, up_req == 0)) {
            picking = .figurinha;
            ctx.act(.pick_image);
        }
    }
    const lista: []const stickers.Sticker = ctx.store.stickers.guilds.get(ui.guild) orelse &.{};
    var cb: [64]u8 = undefined;
    p.cabecalho(i18n.plural(&cb, lista.len, "{d} figurinha", "{d} figurinhas", "{d} sticker", "{d} stickers", .{lista.len}));
    if (lista.len == 0) p.nota(i18n.tr("Nenhuma figurinha ainda.", "No stickers yet."));
    for (lista) |*st| {
        const ex = exprDe(st.id);
        const autor: Id = if (ex) |x| x.autor else 0;
        const mexe = sv.podeMexerExpressao(eu, autor, ctx.store.me);
        if (fig_editando == st.id) {
            p.cabecalho(i18n.tr("Editar figurinha", "Edit sticker"));
            figCampos(p);
            const nome = std.mem.sliceTo(&fig_nome, 0);
            const desc = std.mem.sliceTo(&fig_desc, 0);
            const tags = std.mem.sliceTo(&fig_tags, 0);
            const ok = sv.figurinhaValida(nome, desc, tags);
            if (p.botao(i18n.tr("Salvar", "Save"), .primario, ok and fig_req == 0)) {
                const n_ = ca.dupe(u8, nome) catch return;
                const d_ = ca.dupe(u8, desc) catch return ca.free(n_);
                const t_ = ca.dupe(u8, tags) catch {
                    ca.free(n_);
                    return ca.free(d_);
                };
                fig_req = ui.novoReq();
                ctx.act(.{ .servidor = .{ .editar_figurinha = .{ .req = fig_req, .guild = ui.guild, .sticker = st.id, .nome = n_, .descricao = d_, .tags = t_ } } });
            }
            p.lado();
            if (p.botao(i18n.tr("Cancelar", "Cancel"), .suave, true)) fig_editando = 0;
            p.divisoria();
            continue;
        }
        const h: f32 = 72;
        defer p.y += h + 4;
        if (!p.visivel(h)) {
            _ = p.id();
            _ = p.id();
            continue;
        }
        const r: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = h };
        qa.mark(r, "sv-figurinha:{d}", .{st.id});
        const hov = ctx.hovering(r);
        if (hov) d.rect(p.dl, r, ctx.col(.hover).alpha(0.5), ctx.th.radius);
        stickerImg(ctx, p.dl, st, .{ .x = r.x + 6, .y = r.y + 6, .w = 60, .h = 60 }, hov);
        const room = r.w - 80 - (if (mexe) @as(f32, 200) else 0);
        _ = d.textClipped(p.dl, p.font(.semibold), 14, r.x + 78, r.y + 10, ctx.col(.text), st.name, room);
        if (ex) |x| {
            var lb: [340]u8 = undefined;
            const l2 = if (x.descricao.len > 0) std.fmt.bufPrint(&lb, "{s}  ·  {s}", .{ x.tags, x.descricao }) catch x.tags else x.tags;
            _ = d.textClipped(p.dl, p.font(.regular), 12.5, r.x + 78, r.y + 30, ctx.col(.muted), l2, room);
            if (x.autor != 0) {
                var ab: [96]u8 = undefined;
                var tb: [160]u8 = undefined;
                _ = d.textClipped(p.dl, p.font(.regular), 12, r.x + 78, r.y + 48, ctx.col(.faint), i18n.fmt(&tb, "enviada por {s}", "uploaded by {s}", .{nomeDe(ctx, x.autor, &ab)}), room);
            }
        }
        if (!mexe) continue;
        const bh: f32 = 28;
        const ed_lbl = i18n.tr("Editar", "Edit");
        const er: d.Rect = .{ .x = r.right() - 196, .y = r.y + (h - bh) / 2, .w = inbox.buttonWidth(ctx, ed_lbl), .h = bh };
        qa.mark(er, "sv-editar-fig:{d}", .{st.id});
        if (inbox.button(ctx, p.dl, p.id(), er, ed_lbl, false)) {
            fig_editando = st.id;
            fig_form = false;
            copia(&fig_nome, st.name);
            copia(&fig_desc, if (ex) |x| x.descricao else "");
            copia(&fig_tags, if (ex) |x| (if (x.tags.len > 0) x.tags else st.name) else st.name);
        }
        if (excluir(ctx, p, .{ .x = r.right() - 96, .y = er.y, .w = 92, .h = bh }, st.id)) {
            del_req = ui.novoReq();
            ctx.act(.{ .servidor = .{ .apagar_figurinha = .{ .req = del_req, .guild = ui.guild, .sticker = st.id } } });
        }
    }
}
