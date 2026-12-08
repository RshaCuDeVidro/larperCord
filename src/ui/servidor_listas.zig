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
const aud = @import("../core/auditoria.zig");
const icons = @import("icons.zig");
const anim = @import("anim.zig");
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
    abertos.clearAndFree(ca);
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

/// A frase da entrada com as marcas de core/auditoria.zig no lugar dos nomes (quem fez, o
/// alvo e um canal a mais): "\x01 baniu \x02" (core/servidor.zig `acoes`). Com uma contagem
/// (gente desconectada ou movida, mensagens apagadas, inativos removidos), a frase diz quantos.
fn fraseMarcada(buf: []u8, e: sv.Registro) []const u8 {
    const A = aud.marca_autor;
    const T = aud.marca_alvo;
    const C = aud.marca_canal;
    if (e.quantos > 0) switch (e.tipo) {
        27 => return i18n.plural(buf, e.quantos, "{s} desconectou {d} membro da call", "{s} desconectou {d} membros da call", "{s} disconnected {d} member from voice", "{s} disconnected {d} members from voice", .{ A, e.quantos }),
        26 => if (e.canal != 0) return i18n.plural(buf, e.quantos, "{s} moveu {d} membro para {s}", "{s} moveu {d} membros para {s}", "{s} moved {d} member to {s}", "{s} moved {d} members to {s}", .{ A, e.quantos, C }),
        72 => if (e.canal != 0) return i18n.plural(buf, e.quantos, "{s} apagou {d} mensagem de {s} em {s}", "{s} apagou {d} mensagens de {s} em {s}", "{s} deleted {d} message by {s} in {s}", "{s} deleted {d} messages by {s} in {s}", .{ A, e.quantos, T, C }),
        73 => return i18n.plural(buf, e.quantos, "{s} apagou {d} mensagem de uma vez em {s}", "{s} apagou {d} mensagens de uma vez em {s}", "{s} bulk deleted {d} message in {s}", "{s} bulk deleted {d} messages in {s}", .{ A, e.quantos, T }),
        21 => return i18n.plural(buf, e.quantos, "{s} removeu {d} membro inativo", "{s} removeu {d} membros inativos", "{s} pruned {d} inactive member", "{s} pruned {d} inactive members", .{ A, e.quantos }),
        else => {},
    };
    inline for (sv.acoes) |a| {
        if (a.tipo == e.tipo) {
            if (comptime a.alvo == .nada) return i18n.fmt(buf, a.pt, a.en, .{A});
            if (comptime sv.semAutor(a.tipo)) return i18n.fmt(buf, a.pt, a.en, .{T});
            return i18n.fmt(buf, a.pt, a.en, .{ A, T });
        }
    }
    return i18n.fmt(buf, "{s} fez a ação {d}", "{s} did action {d}", .{ A, e.tipo });
}

/// O tipo do alvo da ação (core/servidor.zig `acoes`).
fn alvoDe(tipo: u16) sv.Alvo {
    inline for (sv.acoes) |a| if (a.tipo == tipo) return a.alvo;
    return .outro;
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
    for (registros.items, 0..) |e, i| cartao(p, e, i);
    if (registro_mais) {
        p.y += 8;
        if (p.botao(if (registro_req != 0) i18n.tr("Carregando…", "Loading…") else i18n.tr("Carregar mais", "Load More"), .suave, registro_req == 0)) carregarAuditoria(ctx, true);
    }
}

// --- Os cartões do registro ----------------------------------------------------------------
// Como no Discord: cada entrada é um cartão com o ícone da ação na cor dela (verde cria,
// amarelo muda, vermelho apaga), a foto e o nome de quem fez, o alvo clicável (#canal abre o
// canal, a pessoa abre o perfil, o cargo abre a aba Cargos nele) e a hora à direita. A seta
// abre o que mudou: "Campo: antes → depois", os cargos dados e tirados (e as permissões)
// como etiquetas, e o motivo.

/// Os cartões abertos (os IDs das entradas).
var abertos: std.AutoHashMapUnmanaged(Id, void) = .empty;

const cab_h: f32 = 50;
const previa_h: f32 = 18;
const linha_h: f32 = 24;
const pill_h: f32 = 22;

/// A cor do tom da ação.
fn tomCor(ctx: *const d.Ctx, t: aud.Tom) d.Rgba {
    return switch (t) {
        .cria => ctx.col(.online),
        .muda => ctx.col(.idle),
        .apaga => ctx.col(.danger),
    };
}

/// A linha embaixo da frase, com o cartão fechado: o status que ficou no canal de voz, ou o motivo.
fn previa(e: sv.Registro, buf: []u8) ?[]const u8 {
    if (e.tipo == 192) for (e.mudancas) |m| if (m.tipo == .campo and std.mem.eql(u8, m.chave, "status") and m.tem_novo)
        return std.fmt.bufPrint(buf, "“{s}”", .{d.utf8Prefix(m.novo, buf.len - 8)}) catch m.novo;
    if (e.motivo.len > 0) return i18n.fmt(buf, "Motivo: {s}", "Reason: {s}", .{e.motivo});
    return null;
}

fn temDetalhes(e: sv.Registro) bool {
    return e.mudancas.len > 0 or e.motivo.len > 0;
}

fn cartao(p: *ui.Pg, e: sv.Registro, pos: usize) void {
    const ctx = p.ctx;
    var pb: [600]u8 = undefined;
    const prev = previa(e, &pb);
    const head_h = cab_h + (if (prev != null) previa_h else 0);
    const det = temDetalhes(e);
    const aberto = det and abertos.contains(e.id);
    const k = anim.g(.navegacao).to(anim.id("sv-reg", e.id), if (aberto) 1 else 0, 20);
    const inner_x = p.x + 80;
    const inner_w = p.w - 94;
    const det_h = if (k > 0.01) detalhes(ctx, null, e, inner_x, 0, inner_w) else 0;
    const h = head_h + det_h * k;
    defer p.y += h + 8;
    if (!p.visivel(h)) return;
    const dl = p.dl;
    const r: d.Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = h };
    qa.mark(r, "sv-registro:{d}", .{e.id});
    const head: d.Rect = .{ .x = r.x, .y = r.y, .w = r.w, .h = head_h };
    // O cabeçalho inteiro abre e fecha; os nomes dentro dele ganham o clique deles.
    const hb = d.hitUnder(ctx, @truncate(e.id *% 0x9E3779B1 +% 0x5A01), head);
    if (det) qa.mark(head, "sv-registro-abrir:{d}", .{e.id});
    // Pela posição na lista também (os prints não sabem os IDs).
    qa.mark(head, "sv-registro-n:{d}", .{pos});
    if (hb.clicked and det) {
        if (aberto) _ = abertos.remove(e.id) else abertos.put(ca, e.id, {}) catch {};
    }
    // Tema de cantos retos (o terminal): cartão reto também.
    const radius: f32 = if (ctx.th.radius > 0) ctx.th.radius + 2 else 0;
    d.rect(dl, r, ctx.col(.elevated).alpha(if (hb.hovered and det) 0.85 else 0.6), radius);
    d.border(dl, r, ctx.col(.border), radius, 1);

    // O ícone da ação, na cor dela.
    const t = aud.tom(e.tipo);
    const tc = tomCor(ctx, t);
    const cy = r.y + 25;
    d.circle(dl, r.x + 24, cy, 15, tc.alpha(0.16));
    switch (t) {
        .cria => icons.plus(dl, r.x + 24, cy, 5.5, tc.u()),
        .muda => icons.pencil(dl, r.x + 24, cy, 0.5, tc.u()),
        .apaga => {
            d.line(dl, r.x + 19.5, cy - 4.5, r.x + 28.5, cy + 4.5, tc, 2);
            d.line(dl, r.x + 28.5, cy - 4.5, r.x + 19.5, cy + 4.5, tc, 2);
        },
    }
    qa.mark(.{ .x = r.x + 9, .y = cy - 15, .w = 30, .h = 30 }, "sv-registro-tom:{d}:{s}", .{ e.id, @tagName(t) });
    // A foto de quem fez (do alvo, nas ações do AutoMod, que não têm quem fez).
    if (sv.semAutor(e.tipo)) {
        d.circle(dl, r.x + 60, cy, 14, ctx.col(.accent).alpha(0.18));
        icons.shield(dl, r.x + 60, cy, ctx.col(.accent).u());
    } else w.avatar(ctx, dl, r.x + 60, cy, 28, e.autor, .circle, null, 1);

    // A hora, à direita, e a seta.
    const now_s = @divTrunc(ctx.now_ms, 1000);
    var sb: [64]u8 = undefined;
    const quando = w.stamp(&sb, @divTrunc(types.snowflakeTime(e.id), 1000), now_s);
    const qf = ctx.ui.get(.regular);
    const qw = d.width(qf, 12, quando);
    const right = r.right() - (if (det) @as(f32, 36) else 14);
    d.text(dl, qf, 12, right - qw, cy - 8, ctx.col(.faint), quando);
    if (det) icons.chevron(dl, r.right() - 20, cy, (if (hb.hovered) ctx.col(.text) else ctx.col(.muted)).u(), k);

    // A frase, com quem fez e o alvo destacados.
    var fb: [400]u8 = undefined;
    frase(ctx, dl, e, fraseMarcada(&fb, e), inner_x, cy - 10, right - qw - 14 - inner_x);
    if (prev) |txt| _ = d.textClipped(dl, ctx.ui.get(.regular), 13, inner_x, cy + 12, ctx.col(.muted), txt, r.right() - 14 - inner_x);

    // O que mudou.
    if (k > 0.01) {
        const top = r.y + head_h;
        c.ImDrawList_PushClipRect(dl, d.v(r.x, top), d.v(r.right(), r.bottom()), true);
        defer c.ImDrawList_PopClipRect(dl);
        d.line(dl, inner_x, top, r.right() - 14, top, ctx.col(.border), 1);
        _ = detalhes(ctx, dl, e, inner_x, top, inner_w);
    }
}

/// Um pedaço da frase que dá para clicar.
const Clique = union(enum) { nada, pessoa: Id, canal: Id, cargo: Id };

/// A frase em pedaços (core/auditoria.zig): o texto comum, quem fez em negrito, o alvo e o
/// canal destacados e clicáveis. O que não cabe sai com "…".
fn frase(ctx: *d.Ctx, dl: *c.ImDrawList, e: sv.Registro, s: []const u8, x: f32, y: f32, max_w: f32) void {
    var pieces: [8]aud.Pedaco = undefined;
    var xx = x;
    const end = x + @max(max_w, 40);
    const fs: f32 = 14.5;
    for (aud.pedacos(s, &pieces), 0..) |pc, i| {
        var nb: [128]u8 = undefined;
        var font = ctx.ui.get(.regular);
        var col = ctx.col(.text).mix(ctx.col(.muted), 0.25);
        var click: Clique = .nada;
        const txt: []const u8 = switch (pc.kind) {
            .texto => pc.text,
            .autor => blk: {
                font = ctx.ui.get(.semibold);
                col = ctx.col(.text);
                if (e.autor != 0) click = .{ .pessoa = e.autor };
                break :blk nomeDe(ctx, e.autor, &nb);
            },
            .alvo => blk: {
                font = ctx.ui.get(.semibold);
                const kind = alvoDe(e.tipo);
                const t = alvoTexto(ctx, e, kind, &nb);
                switch (kind) {
                    .pessoa => {
                        col = ctx.col(.text);
                        if (e.alvo != 0) click = .{ .pessoa = e.alvo };
                    },
                    .canal => {
                        col = ctx.col(.link);
                        if (ctx.store.channel(e.alvo) != null) click = .{ .canal = e.alvo };
                    },
                    .cargo => {
                        col = if (ctx.store.roles.get(e.alvo)) |ro| (if (ro.color != 0) d.Rgba.hex(ro.color) else ctx.col(.link)) else ctx.col(.text);
                        if (ctx.store.roles.get(e.alvo) != null) click = .{ .cargo = e.alvo };
                    },
                    else => col = ctx.col(.text),
                }
                break :blk t;
            },
            .canal => blk: {
                font = ctx.ui.get(.semibold);
                col = ctx.col(.link);
                if (ctx.store.channel(e.canal)) |cs| {
                    click = .{ .canal = e.canal };
                    break :blk std.fmt.bufPrint(&nb, "#{s}", .{d.utf8Prefix(cs.info.name, 60)}) catch cs.info.name;
                }
                break :blk "#?";
            },
        };
        if (txt.len == 0) continue;
        const room = end - xx;
        if (room <= 8) break;
        const tw = d.textClipped(dl, font, fs, xx, y, col, txt, room);
        const tr: d.Rect = .{ .x = xx, .y = y - 2, .w = tw, .h = fs + 6 };
        if (click != .nada) {
            const hb = d.hit(ctx, @truncate(e.id *% 0x85EBCA6B +% @as(u64, i) +% 0x5A10), tr);
            qa.mark(tr, "sv-registro-nome:{d}:{d}", .{ e.id, i });
            if (hb.hovered) d.line(dl, tr.x, tr.bottom() - 2, tr.right(), tr.bottom() - 2, col.alpha(0.7), 1);
            if (hb.clicked) clicar(ctx, click);
        }
        xx += tw;
    }
}

fn clicar(ctx: *d.Ctx, cl: Clique) void {
    switch (cl) {
        .nada => {},
        .pessoa => |uid| ctx.popup(.{ .profile = .{ .user = uid, .x = ctx.mouse.x + 8, .y = ctx.mouse.y + 8 } }),
        .canal => |id| {
            const cs = ctx.store.channel(id) orelse return;
            if (!ctx.store.canAccess(&cs.info) or (!cs.info.hasChat() and cs.info.kind != .forum)) return;
            ctx.act(.{ .select_channel = id });
            ui.fechar();
        },
        .cargo => |id| ui.abrirCargo(ctx, id),
    }
}

// --- O que mudou ---------------------------------------------------------------------------------

/// O nome de um campo do Discord, como a tela mostra (o que não está aqui sai da chave).
fn nomeCampo(key: []const u8, buf: []u8) []const u8 {
    const Par = struct { k: []const u8, pt: []const u8, en: []const u8 };
    const tabela = [_]Par{
        .{ .k = "name", .pt = "Nome", .en = "Name" },
        .{ .k = "topic", .pt = "Tópico", .en = "Topic" },
        .{ .k = "nick", .pt = "Apelido", .en = "Nickname" },
        .{ .k = "color", .pt = "Cor", .en = "Color" },
        .{ .k = "hoist", .pt = "Mostrar separado", .en = "Display separately" },
        .{ .k = "mentionable", .pt = "Mencionável", .en = "Mentionable" },
        .{ .k = "permissions", .pt = "Permissões", .en = "Permissions" },
        .{ .k = "allow", .pt = "Permitido", .en = "Allowed" },
        .{ .k = "deny", .pt = "Negado", .en = "Denied" },
        .{ .k = "nsfw", .pt = "Conteúdo adulto", .en = "Age-restricted" },
        .{ .k = "rate_limit_per_user", .pt = "Modo lento", .en = "Slowmode" },
        .{ .k = "bitrate", .pt = "Taxa de bits", .en = "Bitrate" },
        .{ .k = "user_limit", .pt = "Limite de pessoas", .en = "User limit" },
        .{ .k = "position", .pt = "Posição", .en = "Position" },
        .{ .k = "type", .pt = "Tipo", .en = "Type" },
        .{ .k = "status", .pt = "Status", .en = "Status" },
        .{ .k = "communication_disabled_until", .pt = "Castigo até", .en = "Timed out until" },
        .{ .k = "deaf", .pt = "Ensurdecido no servidor", .en = "Server deafened" },
        .{ .k = "mute", .pt = "Silenciado no servidor", .en = "Server muted" },
        .{ .k = "code", .pt = "Código", .en = "Code" },
        .{ .k = "channel_id", .pt = "Canal", .en = "Channel" },
        .{ .k = "max_uses", .pt = "Usos máximos", .en = "Max uses" },
        .{ .k = "max_age", .pt = "Expira depois de", .en = "Expires after" },
        .{ .k = "temporary", .pt = "Temporário", .en = "Temporary" },
        .{ .k = "uses", .pt = "Usos", .en = "Uses" },
        .{ .k = "description", .pt = "Descrição", .en = "Description" },
        .{ .k = "archived", .pt = "Arquivada", .en = "Archived" },
        .{ .k = "locked", .pt = "Trancada", .en = "Locked" },
        .{ .k = "auto_archive_duration", .pt = "Arquivar depois de", .en = "Hide after inactivity" },
        .{ .k = "rtc_region", .pt = "Região", .en = "Region" },
        .{ .k = "afk_channel_id", .pt = "Canal de ausentes", .en = "Inactive channel" },
        .{ .k = "afk_timeout", .pt = "Tempo para ausente", .en = "Inactive timeout" },
        .{ .k = "system_channel_id", .pt = "Canal do sistema", .en = "System messages channel" },
        .{ .k = "verification_level", .pt = "Nível de verificação", .en = "Verification level" },
        .{ .k = "explicit_content_filter", .pt = "Filtro de conteúdo", .en = "Explicit content filter" },
        .{ .k = "default_message_notifications", .pt = "Notificações padrão", .en = "Default notifications" },
        .{ .k = "vanity_url_code", .pt = "Link personalizado", .en = "Vanity URL" },
        .{ .k = "owner_id", .pt = "Dono", .en = "Owner" },
        .{ .k = "enabled", .pt = "Ligada", .en = "Enabled" },
        .{ .k = "parent_id", .pt = "Categoria", .en = "Category" },
    };
    for (tabela) |t| if (std.mem.eql(u8, t.k, key)) return i18n.tr(t.pt, t.en);
    return aud.chaveLegivel(buf, key);
}

/// Um valor de uma mudança como a tela mostra: sim e não, o canal pelo nome, a pessoa (o
/// dono) pelo nome, durações, a taxa de bits; o resto como veio.
fn valorTexto(ctx: *d.Ctx, key: []const u8, v: []const u8, buf: []u8) []const u8 {
    if (aud.booleano(v)) |b| return if (b) i18n.tr("Sim", "Yes") else i18n.tr("Não", "No");
    if (aud.chaveDeCanal(key)) if (std.fmt.parseInt(Id, v, 10) catch null) |id| if (ctx.store.channel(id)) |cs|
        return std.fmt.bufPrint(buf, "#{s}", .{d.utf8Prefix(cs.info.name, 60)}) catch cs.info.name;
    if (std.mem.eql(u8, key, "owner_id")) if (std.fmt.parseInt(Id, v, 10) catch null) |id| return nomeDe(ctx, id, buf);
    if (aud.chaveDeSegundos(key)) if (std.fmt.parseInt(u64, v, 10) catch null) |secs| {
        if (secs == 0) return if (std.mem.eql(u8, key, "max_age")) i18n.tr("Nunca", "Never") else i18n.tr("Desligado", "Off");
        return aud.duracao(buf, secs);
    };
    if (aud.chaveDeMinutos(key)) if (std.fmt.parseInt(u64, v, 10) catch null) |mins| return aud.duracao(buf, mins * 60);
    if (std.mem.eql(u8, key, "bitrate")) if (std.fmt.parseInt(u64, v, 10) catch null) |bps| return std.fmt.bufPrint(buf, "{d} kbps", .{bps / 1000}) catch v;
    return v;
}

/// O rótulo da linha, numa coluna à esquerda. Devolve a largura da coluna.
fn rotulo(ctx: *d.Ctx, dl: ?*c.ImDrawList, x: f32, y: f32, wd: f32, txt: []const u8) f32 {
    const col_w = @min(150, wd * 0.32);
    if (dl) |l| _ = d.textClipped(l, ctx.ui.get(.semibold), 12.5, x, y + 4, ctx.col(.muted), txt, col_w - 10);
    return col_w;
}

/// O que mudou numa entrada aberta, a partir de `y`. Com `dl` null só mede. Devolve a altura.
fn detalhes(ctx: *d.Ctx, dl: ?*c.ImDrawList, e: sv.Registro, x: f32, y: f32, wd: f32) f32 {
    var yy = y + 10;
    // Os cargos dados e tirados, numa linha de etiquetas.
    var cargos_n: usize = 0;
    for (e.mudancas) |m| {
        if (m.tipo != .campo) cargos_n += 1;
    }
    if (cargos_n > 0) {
        const cw = rotulo(ctx, dl, x, yy, wd, i18n.tr("Cargos", "Roles"));
        var px = x + cw;
        var py = yy;
        for (e.mudancas, 0..) |m, i| {
            if (m.tipo == .campo) continue;
            const role_col: ?d.Rgba = if (ctx.store.roles.get(m.cargo)) |ro| (if (ro.color != 0) d.Rgba.hex(ro.color) else null) else null;
            const pw = etiqueta(ctx, dl, &px, &py, x + cw, x + wd, m.tipo == .cargo_mais, m.novo, role_col);
            if (dl != null) qa.mark(.{ .x = px - pw - 6, .y = py, .w = pw, .h = pill_h }, "sv-registro-cargo:{d}:{d}", .{ e.id, i });
        }
        yy = py + pill_h + 6;
    }
    for (e.mudancas) |m| {
        if (m.tipo != .campo) continue;
        var kb: [64]u8 = undefined;
        const label = nomeCampo(m.chave, &kb);
        // Permissões: o que entrou e o que saiu, pelo nome, como etiquetas.
        if (aud.chaveDePermissao(m.chave)) if (aud.bitsMudaram(m.velho, m.novo)) |bm| {
            const cw = rotulo(ctx, dl, x, yy, wd, label);
            var px = x + cw;
            var py = yy;
            var any = false;
            for (sv.grupos) |g| for (g.itens) |it| {
                const mais = bm.mais & it.valor != 0;
                if (!mais and bm.menos & it.valor == 0) continue;
                _ = etiqueta(ctx, dl, &px, &py, x + cw, x + wd, mais, i18n.tr(it.pt, it.en), null);
                any = true;
            };
            if (!any and dl != null) d.text(dl.?, ctx.ui.get(.regular), 13, px, py + 4, ctx.col(.faint), "—");
            yy = py + pill_h + 6;
            continue;
        };
        const cw = rotulo(ctx, dl, x, yy, wd, label);
        const vx = x + cw;
        const vw = wd - cw;
        // O status do canal de voz (e outros textos longos): o texto inteiro, em até 3 linhas.
        if (std.mem.eql(u8, m.chave, "status") or std.mem.eql(u8, m.chave, "topic") or std.mem.eql(u8, m.chave, "description")) {
            const txt = if (m.tem_novo) m.novo else m.velho;
            const strike = !m.tem_novo;
            const th = inbox.wrapText(dl, ctx.ui.get(.regular), 13.5, vx, yy + 3, vw, if (txt.len > 0) txt else "—", 3, if (strike) ctx.col(.faint) else ctx.col(.text));
            yy += @max(linha_h, @round(th) + 6);
            continue;
        }
        if (dl) |l| campoValores(ctx, l, m, vx, yy, vw);
        yy += linha_h;
    }
    if (e.motivo.len > 0) {
        const cw = rotulo(ctx, dl, x, yy, wd, i18n.tr("Motivo", "Reason"));
        const th = inbox.wrapText(dl, ctx.ui.get(.regular), 13.5, x + cw, yy + 3, wd - cw, e.motivo, 4, ctx.col(.text));
        yy += @max(linha_h, @round(th) + 6);
    }
    return yy - y + 6;
}

/// "antes → depois" (o antes apagado), "→ depois" quando não tinha, "antes → —" quando saiu.
/// A cor ganha o quadradinho dela.
fn campoValores(ctx: *d.Ctx, dl: *c.ImDrawList, m: aud.Mudanca, x: f32, y: f32, wd: f32) void {
    const font = ctx.ui.get(.regular);
    const fs: f32 = 13.5;
    const ty = y + 3;
    var xx = x;
    const end = x + wd;
    var ob: [96]u8 = undefined;
    var nb: [96]u8 = undefined;
    const old = if (m.tem_velho) valorTexto(ctx, m.chave, m.velho, &ob) else "";
    const new = if (m.tem_novo) valorTexto(ctx, m.chave, m.novo, &nb) else "—";
    if (m.tem_velho) {
        xx = valor(ctx, dl, xx, ty, (end - xx) * 0.45, old, ctx.col(.faint), fs, font);
        const arrow = " → ";
        d.text(dl, font, fs, xx, ty, ctx.col(.faint), arrow);
        xx += d.width(font, fs, arrow);
    }
    _ = valor(ctx, dl, xx, ty, end - xx, new, ctx.col(.text), fs, font);
}

/// Um valor (com o quadradinho, se for uma cor). Devolve o x depois dele.
fn valor(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, max_w: f32, txt: []const u8, col: d.Rgba, fs: f32, font: *c.ImFont) f32 {
    var xx = x;
    if (aud.hexCor(txt)) |rgb| {
        const sw: d.Rect = .{ .x = xx, .y = y + 2, .w = 14, .h = 14 };
        d.rect(dl, sw, d.Rgba.hex(rgb), 3);
        d.border(dl, sw, ctx.col(.border), 3, 1);
        xx += 20;
    }
    return xx + d.textClipped(dl, font, fs, xx, y, col, txt, @max(max_w - (xx - x), 12));
}

/// Uma etiqueta "+ nome" (verde) ou "− nome" (vermelha), com a bolinha da cor do cargo. Anda
/// `x` e, sem lugar, vai para a próxima linha (`y`). Devolve a largura dela.
fn etiqueta(ctx: *d.Ctx, dl: ?*c.ImDrawList, x: *f32, y: *f32, left: f32, right: f32, mais: bool, nome: []const u8, cor: ?d.Rgba) f32 {
    const font = ctx.ui.get(.semibold);
    const fs: f32 = 12.5;
    const sinal = if (mais) "+" else "−";
    const sw = d.width(font, fs, sinal);
    const dot: f32 = if (cor != null) 12 else 0;
    const max_name = @max(right - left - sw - dot - 26, 30);
    const nw = @min(d.width(font, fs, nome), max_name);
    const pw = sw + dot + nw + 22;
    if (x.* + pw > right and x.* > left) {
        x.* = left;
        y.* += pill_h + 6;
    }
    if (dl) |l| {
        const r: d.Rect = .{ .x = x.*, .y = y.*, .w = pw, .h = pill_h };
        const tc = if (mais) ctx.col(.online) else ctx.col(.danger);
        const pr: f32 = if (ctx.th.radius > 0) pill_h / 2 else 0;
        d.rect(l, r, tc.alpha(0.12), pr);
        d.border(l, r, tc.alpha(0.5), pr, 1);
        const cy = r.y + pill_h / 2;
        d.text(l, font, fs, r.x + 9, d.centerY(r, fs), tc, sinal);
        var tx = r.x + 9 + sw + 5;
        if (cor) |cc| {
            d.circle(l, tx + 4, cy, 4, cc);
            tx += dot;
        }
        _ = d.textClipped(l, font, fs, tx, d.centerY(r, fs), ctx.col(.text), nome, nw + 1);
    }
    x.* += pw + 6;
    return pw;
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
