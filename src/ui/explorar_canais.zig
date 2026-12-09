//! "Explorar canais", pelo menu do servidor: a lista de canais e categorias com uma caixa
//! em cada um, e "Mostrar todos os canais". Desligado, só o que foi escolhido aparece na
//! lista de canais (ui/comp_channels.zig). Cada clique é um pedido (PATCH
//! /users/@me/guilds/{id}/settings, montado em core/canais_lista.zig); o que vale é o
//! que o Discord devolve. "Canais e cargos" abre as boas-vindas do servidor de novo
//! (ui/entrada.zig), onde as respostas escolhem canais e cargos.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const icons = @import("icons.zig");
const popup = @import("popup.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const types = @import("../core/types.zig");
const cl = @import("../core/canais_lista.zig");
const ui = @import("servidor.zig");
const dialogos = @import("servidor_dialogos.zig");
const Id = types.Id;

var busca: [64]u8 = @splat(0);

/// Dá para escolher canais neste servidor: tem boas-vindas (o Discord só oferece aí) ou
/// já está no modo de escolha.
pub fn disponivel(ctx: *d.Ctx, gid: Id) bool {
    const g = ctx.store.guild(gid) orelse return false;
    return g.onboarding or cl.modoEscolha(ctx.st.conta.settings(gid));
}

pub fn abrir(ctx: *d.Ctx, gid: Id) void {
    @memset(&busca, 0);
    dialogos.abrir(ctx, .explorar_canais, gid);
}

fn contem(nome: []const u8, q: []const u8) bool {
    if (q.len == 0) return true;
    if (nome.len < q.len) return false;
    var i: usize = 0;
    while (i + q.len <= nome.len) : (i += 1) if (std.ascii.eqlIgnoreCase(nome[i .. i + q.len], q)) return true;
    return false;
}

/// Uma caixinha marcada ou não.
fn caixa(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, cy: f32, on: bool, fade: f32) void {
    const r: d.Rect = .{ .x = x, .y = cy - 9, .w = 18, .h = 18 };
    if (on) {
        d.rect(dl, r, ctx.col(.accent).alpha(fade), 4);
        d.line(dl, r.x + 4, cy, r.x + 7.5, cy + 3.5, ctx.col(.accent_text).alpha(fade), 2);
        d.line(dl, r.x + 7.5, cy + 3.5, r.x + 14, cy - 4, ctx.col(.accent_text).alpha(fade), 2);
    } else d.border(dl, r, ctx.col(.muted).alpha(fade), 4, 1.5);
}

pub fn dialogo(ctx: *d.Ctx, gid: Id) void {
    const g = ctx.store.guild(gid) orelse return popup.close(ctx);
    const gs = ctx.st.conta.settings(gid);
    const escolha = cl.modoEscolha(gs);
    const r = forum.dialogRect(ctx, 520, 560);
    const dl = popup.beginWindow("##sv-dialogo", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "sv-dlg-explorar", .{});
    var tb: [200]u8 = undefined;
    var y = dialogos.titulo(ctx, dl, r, i18n.tr("Explorar canais", "Browse Channels"), i18n.fmt(&tb, "Escolha o que aparece na sua lista de canais em {s}.", "Pick what shows in your channel list in {s}.", .{d.utf8Prefix(g.name, 60)}));
    const x = r.x + 20;
    const iw = r.w - 40;
    // "Mostrar todos os canais".
    const tr: d.Rect = .{ .x = x, .y = y, .w = iw, .h = 30 };
    const th = d.hit(ctx, 0x6e01, tr);
    if (!escolha) qa.mark(tr, "toggle:Mostrar todos os canais", .{}) else qa.mark(tr, "toggle-off:Mostrar todos os canais", .{});
    if (th.clicked) ctx.act(.{ .conta = .{ .canais_lista = .{ .guild = gid, .mudanca = .{ .mostrar_tudo = escolha } } } });
    _ = d.textClipped(dl, ctx.ui.get(.medium), 15, x, d.centerY(tr, 15), ctx.col(.text), i18n.tr("Mostrar todos os canais", "Show All Channels"), iw - 60);
    ui.chave(ctx, dl, .{ .x = tr.right() - 44, .y = tr.y + 3, .w = 40, .h = 24 }, !escolha, 1, 0x6e01);
    y = tr.bottom() + 10;
    // A busca.
    const sr: d.Rect = .{ .x = x, .y = y, .w = iw, .h = 34 };
    qa.mark(sr, "sv-explorar-busca", .{});
    _ = forum.textInput(ctx, dl, sr, "##sv-explorar-busca", i18n.trZ("Buscar canais", "Search channels").ptr, &busca, 0);
    y = sr.bottom() + 8;
    const q = std.mem.trim(u8, std.mem.sliceTo(&busca, 0), " ");
    // A lista: categoria e os canais dela, cada um com a sua caixa.
    const foot: f32 = 64;
    const lr: d.Rect = .{ .x = x - 4, .y = y, .w = iw + 8, .h = r.bottom() - foot - y };
    const ldl = d.beginRegion(ctx, "##sv-explorar-lista", lr, 0);
    ctx.dl = ldl;
    var ly = c.ImGui_GetCursorScreenPos().y;
    var cat: ?*const types.Channel = null;
    var cat_mostrada = true;
    for (ctx.store.channelsOf(gid), 0..) |id, i| {
        const cs = ctx.store.channel(id) orelse continue;
        const ch = &cs.info;
        if (ch.thread != null or ch.hidden) continue;
        if (ch.kind == .category) {
            cat = ch;
            cat_mostrada = false;
            continue;
        }
        if (!ctx.store.canAccess(ch)) continue;
        if (!contem(ch.name, q) and !(if (cat) |cc| contem(cc.name, q) else false)) continue;
        // O título da categoria antes do primeiro canal dela que aparece.
        if (!cat_mostrada and ch.parent != null) if (cat) |cc| if (cc.id == ch.parent.?) {
            cat_mostrada = true;
            const rr: d.Rect = .{ .x = x, .y = ly, .w = iw, .h = 32 };
            ly += 34;
            const hb = d.hit(ctx, 0x6e10 + i, rr);
            const on = cl.seguido(gs, cc.id, 0, true);
            qa.mark(rr, "sv-explorar:{d}", .{cc.id});
            if (hb.hovered) d.rect(ldl, rr, ctx.col(.hover), ctx.th.radius);
            var up: [80]u8 = undefined;
            _ = d.textClipped(ldl, ctx.ui.get(.bold), 12.5, rr.x + 8, d.centerY(rr, 12.5), ctx.col(.muted), d.upper(&up, d.utf8Prefix(cc.name, 60)), rr.w - 50);
            caixa(ctx, ldl, rr.right() - 26, rr.y + rr.h / 2, on, 1);
            if (hb.clicked) ctx.act(.{ .conta = .{ .canais_lista = .{ .guild = gid, .mudanca = .{ .canal = .{ .id = cc.id, .listar = !on } } } } });
        };
        const rr: d.Rect = .{ .x = x, .y = ly, .w = iw, .h = 32 };
        ly += 34;
        if (rr.bottom() < lr.y or rr.y > lr.bottom()) continue;
        const hb = d.hit(ctx, 0x6e10 + i, rr);
        const on = cl.seguido(gs, id, ch.parent orelse 0, false);
        qa.mark(rr, "sv-explorar:{d}", .{id});
        if (hb.hovered) d.rect(ldl, rr, ctx.col(.hover), ctx.th.radius);
        const ic = ctx.col(.faint);
        if (ch.kind == .voice) icons.speaker(ldl, rr.x + 22, rr.y + rr.h / 2, ic.u()) else d.text(ldl, ctx.ui.get(.medium), 18, rr.x + 15, d.centerY(rr, 18), ic, "#");
        _ = d.textClipped(ldl, ctx.ui.get(.medium), 14.5, rr.x + 38, d.centerY(rr, 14.5), ctx.col(.text), ch.name, rr.w - 80);
        caixa(ctx, ldl, rr.right() - 26, rr.y + rr.h / 2, on, 1);
        if (hb.clicked) ctx.act(.{ .conta = .{ .canais_lista = .{ .guild = gid, .mudanca = .{ .canal = .{ .id = id, .listar = !on } } } } });
    }
    d.endRegion(ctx, ly + 4, lr.x);
    ctx.dl = dl;
    // O pé: "Canais e cargos" (as boas-vindas de novo) e fechar.
    const fy = r.bottom() - 52;
    if (g.onboarding) {
        const lbl = i18n.tr("Canais e cargos…", "Channels & Roles…");
        const br: d.Rect = .{ .x = x, .y = fy, .w = d.width(ctx.ui.get(.semibold), 14, lbl) + 32, .h = 34 };
        qa.mark(br, "sv-canais-cargos", .{});
        if (ui.botaoEm(ctx, dl, 0x6e02, br, lbl, .suave, true)) ctx.st.popup = .{ .onboarding = .{ .guild = gid } };
    }
    const fl = i18n.tr("Pronto", "Done");
    const fw = d.width(ctx.ui.get(.semibold), 14, fl) + 32;
    const fr: d.Rect = .{ .x = r.right() - 20 - fw, .y = fy, .w = fw, .h = 34 };
    qa.mark(fr, "sv-dlg-ok", .{});
    if (ui.botaoEm(ctx, dl, 0x6e03, fr, fl, .primario, true)) popup.close(ctx);
}
