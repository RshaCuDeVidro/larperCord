//! Os diálogos das configurações do servidor: criar canal ou categoria, excluir
//! canal ou cargo (sempre perguntando antes) e criar um servidor (o "+" da barra
//! de servidores, que também leva a entrar por convite). Cada um é um popup
//! (state.Popup.servidor) e manda um pedido só por clique.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const icons = @import("icons.zig");
const popup = @import("popup.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const image_uri = @import("../core/image_uri.zig");
const types = @import("../core/types.zig");
const sv = @import("../core/servidor.zig");
const state = @import("state.zig");
const ui = @import("servidor.zig");
const Id = types.Id;

const ca = std.heap.c_allocator;

pub const Tipo = state.ServidorDialogo;

var nome_buf: [101]u8 = @splat(0);
var tipo_canal: sv.TipoCanal = .texto;
var req: u32 = 0;
var req_tipo: Tipo = .criar_canal;
var falha: ?ui.Falha = null;

pub fn abrir(ctx: *d.Ctx, kind: Tipo, id: Id) void {
    @memset(&nome_buf, 0);
    tipo_canal = .texto;
    req = 0;
    falha = null;
    ctx.st.popup = .{ .servidor = .{ .kind = kind, .id = id } };
}

/// A resposta do pedido do diálogo: fecha (deu certo) ou mostra o porquê. Devolve o
/// servidor novo, para abrir.
pub fn feito(st: *state.State, f: sv.Feito) ?Id {
    if (f.req == 0 or f.req != req) return null;
    req = 0;
    if (!f.ok) {
        falha = .{ .status = f.status, .code = f.code };
        return null;
    }
    if (st.popup == .servidor) st.popup = .none;
    return null;
}

fn titulo(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, t: []const u8, sub: []const u8) f32 {
    _ = d.textClipped(dl, ctx.ui.get(.bold), 18, r.x + 20, r.y + 18, ctx.col(.text), t, r.w - 40);
    if (sub.len == 0) return r.y + 54;
    const h = inbox.wrapText(dl, ctx.ui.get(.regular), 13.5, r.x + 20, r.y + 48, r.w - 40, sub, 3, ctx.col(.muted));
    return r.y + 58 + h;
}

/// Cancelar e o botão principal no pé do diálogo. Devolve 1 = principal, 2 = cancelar.
fn rodape(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, principal: []const u8, tipo: ui.Botao, on: bool, cancelar: []const u8) u8 {
    const bw = @max(d.width(ctx.ui.get(.semibold), 14, principal) + 32, 96);
    const br: d.Rect = .{ .x = r.right() - 20 - bw, .y = r.bottom() - 52, .w = bw, .h = 34 };
    qa.mark(br, "sv-dlg-ok", .{});
    if (ui.botaoEm(ctx, dl, 0x5a01, br, principal, tipo, on)) return 1;
    const cw = inbox.buttonWidth(ctx, cancelar);
    const cr: d.Rect = .{ .x = br.x - cw - 10, .y = br.y + 3, .w = cw, .h = 28 };
    qa.mark(cr, "sv-dlg-cancelar", .{});
    if (inbox.button(ctx, dl, 0x5a02, cr, cancelar, false)) return 2;
    return 0;
}

pub fn draw(ctx: *d.Ctx, kind: Tipo, id: Id) void {
    switch (kind) {
        .criar_canal, .criar_categoria => criarCanal(ctx, kind, id),
        .apagar_canal, .apagar_cargo => apagar(ctx, kind, id),
    }
}

// --- Criar canal ou categoria ---------------------------------------------------------------

const tipos = [_]struct { t: sv.TipoCanal, pt: []const u8, en: []const u8, desc_pt: []const u8, desc_en: []const u8 }{
    .{ .t = .texto, .pt = "Texto", .en = "Text", .desc_pt = "Mensagens, imagens, GIFs, emojis e opiniões", .desc_en = "Send messages, images, GIFs, emoji, opinions, and puns" },
    .{ .t = .voz, .pt = "Voz", .en = "Voice", .desc_pt = "Conversem juntos por voz e vídeo", .desc_en = "Hang out together with voice and video" },
    .{ .t = .forum, .pt = "Fórum", .en = "Forum", .desc_pt = "Um lugar para conversas organizadas em posts", .desc_en = "Create a space for organized discussions" },
    .{ .t = .anuncios, .pt = "Anúncios", .en = "Announcement", .desc_pt = "Avisos que outros servidores podem seguir (só servidores da comunidade)", .desc_en = "Important updates people can follow in their own servers (Community servers only)" },
};

fn criarCanal(ctx: *d.Ctx, kind: Tipo, id: Id) void {
    // `id`: o servidor, ou a categoria onde o canal vai entrar.
    const cat = ctx.store.channel(id);
    const gid: Id = if (cat) |cs| cs.info.guild else id;
    if (ctx.store.guild(gid) == null) return popup.close(ctx);
    const parent: Id = if (cat) |cs| (if (cs.info.kind == .category) cs.info.id else 0) else 0;
    const categoria = kind == .criar_categoria;
    const tipo: sv.TipoCanal = if (categoria) .categoria else tipo_canal;
    const h: f32 = if (categoria) 270 else 270 + @as(f32, tipos.len) * 58;
    const r = forum.dialogRect(ctx, 480, h);
    const dl = popup.beginWindow("##sv-dialogo", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "sv-dlg-criar", .{});
    var sb: [200]u8 = undefined;
    const sub = if (parent != 0) i18n.fmt(&sb, "em {s}", "in {s}", .{d.utf8Prefix(cat.?.info.name, 60)}) else "";
    var y = titulo(ctx, dl, r, if (categoria) i18n.tr("Criar categoria", "Create Category") else i18n.tr("Criar canal", "Create Channel"), sub);
    const x = r.x + 20;
    const iw = r.w - 40;
    if (!categoria) {
        d.text(dl, ctx.ui.get(.semibold), 11.5, x, y, ctx.col(.faint), i18n.tr("TIPO DE CANAL", "CHANNEL TYPE"));
        y += 20;
        for (tipos, 0..) |t, i| {
            const rr: d.Rect = .{ .x = x, .y = y, .w = iw, .h = 52 };
            const hb = d.hit(ctx, 0x5a10 + i, rr);
            qa.mark(rr, "sv-tipo:{s}", .{@tagName(t.t)});
            if (hb.clicked) tipo_canal = t.t;
            const sel = tipo_canal == t.t;
            d.rect(dl, rr, if (sel) ctx.col(.selected) else if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.5), ctx.th.radius);
            const cx = rr.x + 20;
            const cy = rr.y + rr.h / 2;
            c.ImDrawList_AddCircleEx(dl, d.v(cx, cy), 8, (if (sel) ctx.col(.accent) else ctx.col(.muted)).u(), 0, 2, 0);
            if (sel) d.circle(dl, cx, cy, 4.5, ctx.col(.accent));
            _ = d.textClipped(dl, ctx.ui.get(.semibold), 15, rr.x + 40, rr.y + 8, ctx.col(.text), i18n.tr(t.pt, t.en), rr.w - 50);
            _ = d.textClipped(dl, ctx.ui.get(.regular), 12.5, rr.x + 40, rr.y + 29, ctx.col(.muted), i18n.tr(t.desc_pt, t.desc_en), rr.w - 50);
            y += 58;
        }
        y += 4;
    }
    d.text(dl, ctx.ui.get(.semibold), 11.5, x, y, ctx.col(.faint), if (categoria) i18n.tr("NOME DA CATEGORIA", "CATEGORY NAME") else i18n.tr("NOME DO CANAL", "CHANNEL NAME"));
    y += 20;
    const ir: d.Rect = .{ .x = x, .y = y, .w = iw, .h = 38 };
    qa.mark(ir, "sv-dlg-nome", .{});
    if (popup.appearing) c.ImGui_SetKeyboardFocusHere();
    const hint = if (categoria) i18n.trZ("Nova categoria", "New Category") else if (tipo == .voz) i18n.trZ("Nova sala", "New Voice Channel") else i18n.trZ("novo-canal", "new-channel");
    const enter = forum.textInput(ctx, dl, ir, "##sv-dlg-nome", hint.ptr, &nome_buf, c.ImGuiInputTextFlags_EnterReturnsTrue);
    y = ir.bottom() + 8;
    var nb: [256]u8 = undefined;
    const nome = sv.nomeCanal(&nb, tipo, std.mem.sliceTo(&nome_buf, 0));
    if (falha) |f| _ = ui.falhaLinha(ctx, dl, x, y, iw, f) else if (nome.len > 0 and !std.mem.eql(u8, nome, std.mem.trim(u8, std.mem.sliceTo(&nome_buf, 0), " "))) {
        var pb: [300]u8 = undefined;
        _ = d.textClipped(dl, ctx.ui.get(.regular), 12.5, x, y, ctx.col(.faint), i18n.fmt(&pb, "Vai ficar: #{s}", "Will be saved as: #{s}", .{nome}), iw);
    }
    const ok_lbl = if (req != 0) i18n.tr("Criando…", "Creating…") else if (categoria) i18n.tr("Criar categoria", "Create Category") else i18n.tr("Criar canal", "Create Channel");
    const valido = nome.len > 0 and req == 0;
    switch (rodape(ctx, dl, r, ok_lbl, .primario, valido, i18n.tr("Cancelar", "Cancel"))) {
        1 => enviarCanal(ctx, gid, parent, tipo, nome),
        2 => return popup.close(ctx),
        else => if (enter and valido) enviarCanal(ctx, gid, parent, tipo, nome),
    }
}

fn enviarCanal(ctx: *d.Ctx, gid: Id, parent: Id, tipo: sv.TipoCanal, nome: []const u8) void {
    const owned = ca.dupe(u8, nome) catch return;
    falha = null;
    req = ui.novoReq();
    req_tipo = if (tipo == .categoria) .criar_categoria else .criar_canal;
    ctx.act(.{ .servidor = .{ .criar_canal = .{ .req = req, .guild = gid, .parent = parent, .tipo = tipo, .nome = owned } } });
}

// --- Excluir ----------------------------------------------------------------------------------

fn apagar(ctx: *d.Ctx, kind: Tipo, id: Id) void {
    var nb: [160]u8 = undefined;
    var tb: [400]u8 = undefined;
    var gid: Id = 0;
    const cargo = kind == .apagar_cargo;
    const cat = if (!cargo) (if (ctx.store.channel(id)) |cs| cs.info.kind == .category else false) else false;
    const texto: []const u8 = if (cargo) blk: {
        const r = ctx.store.roles.get(id) orelse return popup.close(ctx);
        gid = r.guild;
        break :blk i18n.fmt(&tb, "Excluir o cargo «{s}»? Quem tem o cargo perde o que ele dava, e não tem volta.", "Delete the role “{s}”? Everyone with it loses what it gave, and this can't be undone.", .{d.utf8Prefix(r.name, 60)});
    } else blk: {
        const cs = ctx.store.channel(id) orelse return popup.close(ctx);
        gid = cs.info.guild;
        const nome = std.fmt.bufPrint(&nb, "{s}{s}", .{ if (cs.info.kind == .text or cs.info.kind == .forum) "#" else "", d.utf8Prefix(cs.info.name, 60) }) catch cs.info.name;
        break :blk if (cat)
            i18n.fmt(&tb, "Excluir a categoria {s}? Os canais dela ficam, sem categoria. Não tem volta.", "Delete the category {s}? Its channels stay, without a category. This can't be undone.", .{nome})
        else
            i18n.fmt(&tb, "Excluir {s}? As mensagens dele vão junto, e não tem volta.", "Delete {s}? Its messages go with it, and this can't be undone.", .{nome});
    };
    const r = forum.dialogRect(ctx, 460, 230);
    const dl = popup.beginWindow("##sv-dialogo", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "sv-dlg-apagar", .{});
    const t = if (cargo) i18n.tr("Excluir cargo", "Delete Role") else if (cat) i18n.tr("Excluir categoria", "Delete Category") else i18n.tr("Excluir canal", "Delete Channel");
    const y = titulo(ctx, dl, r, t, texto);
    if (falha) |f| _ = ui.falhaLinha(ctx, dl, r.x + 20, y, r.w - 40, f);
    const ok_lbl = if (req != 0) i18n.tr("Excluindo…", "Deleting…") else t;
    switch (rodape(ctx, dl, r, ok_lbl, .perigo, req == 0, i18n.tr("Cancelar", "Cancel"))) {
        1 => {
            falha = null;
            req = ui.novoReq();
            req_tipo = kind;
            if (cargo)
                ctx.act(.{ .servidor = .{ .apagar_cargo = .{ .req = req, .guild = gid, .role = id } } })
            else
                ctx.act(.{ .servidor = .{ .apagar_canal = .{ .req = req, .channel = id } } });
        },
        2 => popup.close(ctx),
        else => {},
    }
}
