//! "Ver o servidor como este cargo" (Configurações do servidor → Cargos): os canais, a caixa e
//! os menus aparecem como para alguém só com aquele cargo. É só a tela: nada vai ao Discord,
//! e uma faixa em cima lembra disso e volta ao normal.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const inbox = @import("inbox.zig");
const Id = @import("../core/types.zig").Id;

pub fn entrar(ctx: *d.Ctx, guild: Id, cargo: Id) void {
    ctx.store.ver_como = .{ .guild = guild, .cargo = cargo };
    @import("servidor.zig").fechar();
}

pub fn draw(ctx: *d.Ctx) void {
    const v = ctx.store.ver_como orelse return;
    const g = ctx.store.guild(v.guild) orelse return sair(ctx);
    // O cargo foi apagado no meio.
    const r = ctx.store.roles.get(v.cargo) orelse return sair(ctx);
    if (ctx.st.guild != v.guild or ctx.pip) return;
    const fam = ctx.ui;
    var b: [300]u8 = undefined;
    const nome = d.utf8Prefix(r.name, 60);
    const t = if (v.cargo == v.guild)
        i18n.fmt(&b, "Vendo {s} como @everyone", "Viewing {s} as @everyone", .{d.utf8Prefix(g.name, 60)})
    else
        i18n.fmt(&b, "Vendo {s} como o cargo {s}", "Viewing {s} as the {s} role", .{ d.utf8Prefix(g.name, 60), nome });
    const volta = i18n.tr("Voltar ao normal", "Back to normal");
    const bw = inbox.buttonWidth(ctx, volta);
    const w = @min(d.width(fam.get(.semibold), 13.5, t) + bw + 44, ctx.win.w - 24);
    const p: d.Rect = .{ .x = ctx.win.x + (ctx.win.w - w) / 2, .y = ctx.win.y + 56, .w = w, .h = 38 };
    c.ImGui_SetNextWindowPos(d.v(p.x, p.y), 0);
    c.ImGui_SetNextWindowSize(d.v(p.w, p.h), 0);
    _ = c.ImGui_Begin("##ver-como", null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoBackground |
        c.ImGuiWindowFlags_NoSavedSettings | c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoFocusOnAppearing);
    defer c.ImGui_End();
    const dl = c.ImGui_GetWindowDrawList();
    const saved = ctx.dl;
    ctx.dl = dl;
    defer ctx.dl = saved;
    qa.mark(p, "ver-como", .{});
    d.rect(dl, p, ctx.col(.elevated).mix(ctx.col(.accent), 0.3).alpha(1), 10);
    d.border(dl, p, ctx.col(.accent), 10, 1);
    const br: d.Rect = .{ .x = p.right() - bw - 6, .y = p.y + 5, .w = bw, .h = 28 };
    _ = d.textClipped(dl, fam.get(.semibold), 13.5, p.x + 16, d.centerY(p, 13.5), ctx.col(.text), t, br.x - p.x - 26);
    qa.mark(br, "ver-como-sair", .{});
    if (inbox.button(ctx, dl, 0x2D100, br, volta, false)) sair(ctx);
}

fn sair(ctx: *d.Ctx) void {
    ctx.store.ver_como = null;
}
