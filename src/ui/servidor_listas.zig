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
