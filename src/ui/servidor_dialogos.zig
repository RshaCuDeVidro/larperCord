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
/// Criar servidor: 0 = escolher (criar ou entrar), 1 = nome e ícone.
var passo: u8 = 0;
var icone: ?[:0]u8 = null;
var picking = false;

/// Passar o servidor: o código do e-mail (sem 2FA na conta), o pedido dele e o "eu
/// entendo" marcado.
var codigo_buf: [16]u8 = @splat(0);
var codigo_req: u32 = 0;
var codigo_enviado = false;
var entendo = false;
var transferir_guild: Id = 0;

/// "Transferir posse" no menu de alguém: o servidor aberto vai para essa pessoa.
pub fn abrirTransferir(ctx: *d.Ctx, gid: Id, user: Id) void {
    abrir(ctx, .transferir, user);
    transferir_guild = gid;
}

pub fn abrir(ctx: *d.Ctx, kind: Tipo, id: Id) void {
    @memset(&nome_buf, 0);
    @memset(&codigo_buf, 0);
    codigo_req = 0;
    codigo_enviado = false;
    entendo = false;
    tipo_canal = .texto;
    req = 0;
    falha = null;
    passo = 0;
    picking = false;
    if (icone) |p| ca.free(p);
    icone = null;
    if (kind == .criar_servidor) {
        const me = ctx.store.user(ctx.store.me);
        var b: [120]u8 = undefined;
        const nome = i18n.fmt(&b, "Servidor de {s}", "{s}'s server", .{if (me) |u| d.utf8Prefix(u.name, 60) else "?"});
        const head = d.utf8Prefix(nome, nome_buf.len - 1);
        @memcpy(nome_buf[0..head.len], head);
    }
    ctx.st.popup = .{ .servidor = .{ .kind = kind, .id = id } };
}

/// O ícone do servidor novo.
pub fn takePicked(st: *state.State, now_ms: i64, path: [:0]const u8) bool {
    if (!picking) return false;
    picking = false;
    // O diálogo fechou desde o clique: o arquivo vai para quem mais quiser.
    if (st.popup != .servidor or st.popup.servidor.kind != .criar_servidor) return false;
    if (image_uri.mimeOf(path) == null) {
        st.showToast(now_ms, true, "use PNG, JPG, GIF ou WEBP", "use PNG, JPG, GIF or WEBP", .{});
        return true;
    }
    if ((ui.fileSize(path) orelse std.math.maxInt(u64)) > image_uri.max_bytes) {
        st.showToast(now_ms, true, "a imagem passa de 10 MB", "the image is over 10 MB", .{});
        return true;
    }
    if (icone) |p| ca.free(p);
    icone = ca.dupeSentinel(u8, path, 0) catch null;
    return true;
}

/// A resposta do pedido do diálogo: fecha (deu certo) ou mostra o porquê. Devolve o
/// servidor novo, para abrir.
pub fn feito(st: *state.State, f: sv.Feito) ?Id {
    // O código para passar o servidor foi (ou não) para o e-mail: o diálogo continua aberto.
    if (f.req != 0 and f.req == codigo_req) {
        codigo_req = 0;
        codigo_enviado = f.ok;
        falha = if (f.ok) null else ui.Falha.de(f);
        return null;
    }
    if (f.req == 0 or f.req != req) return null;
    req = 0;
    if (!f.ok) {
        falha = ui.Falha.de(f);
        return null;
    }
    if (st.popup == .servidor) st.popup = .none;
    // O servidor que não existe mais: as configurações dele fecham junto.
    if (req_tipo == .apagar_servidor) ui.fechar();
    return if (req_tipo == .criar_servidor and f.id != 0) f.id else null;
}

pub fn titulo(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, t: []const u8, sub: []const u8) f32 {
    _ = d.textClipped(dl, ctx.ui.get(.bold), 18, r.x + 20, r.y + 18, ctx.col(.text), t, r.w - 40);
    if (sub.len == 0) return r.y + 54;
    const h = inbox.wrapText(dl, ctx.ui.get(.regular), 13.5, r.x + 20, r.y + 48, r.w - 40, sub, 3, ctx.col(.muted));
    return r.y + 58 + h;
}

/// Cancelar e o botão principal no pé do diálogo. Devolve 1 = principal, 2 = cancelar.
pub fn rodape(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, principal: []const u8, tipo: ui.Botao, on: bool, cancelar: []const u8) u8 {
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
        .criar_servidor => criarServidor(ctx),
        .mover_canal => @import("canais_mover.zig").dialogo(ctx, id),
        .explorar_canais => @import("explorar_canais.zig").dialogo(ctx, id),
        .apagar_servidor => apagarServidor(ctx, id),
        .transferir => transferir(ctx, id),
        .membros_cargo => @import("membros_cargo.zig").dialogo(ctx, id),
    }
}

// --- Excluir o servidor e passar para outra pessoa (só o dono) ----------------------------------

fn apagarServidor(ctx: *d.Ctx, gid: Id) void {
    const g = ctx.store.guild(gid) orelse return popup.close(ctx);
    if (!ui.euEm(ctx.store, gid).dono) return popup.close(ctx);
    const r = forum.dialogRect(ctx, 480, 300);
    const dl = popup.beginWindow("##sv-dialogo", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "sv-dlg-apagar-servidor", .{});
    var tb: [400]u8 = undefined;
    const nome = d.utf8Prefix(g.name, 100);
    const texto = i18n.fmt(&tb, "Excluir «{s}»? Os canais, as mensagens e os cargos vão junto, para todo mundo, e não tem volta.", "Delete “{s}”? Its channels, messages and roles go with it, for everyone, and this can't be undone.", .{nome});
    var y = titulo(ctx, dl, r, i18n.tr("Excluir servidor", "Delete Server"), texto);
    const x = r.x + 20;
    const iw = r.w - 40;
    d.text(dl, ctx.ui.get(.semibold), 11.5, x, y, ctx.col(.faint), i18n.tr("DIGITE O NOME DO SERVIDOR", "ENTER SERVER NAME"));
    y += 20;
    const ir: d.Rect = .{ .x = x, .y = y, .w = iw, .h = 38 };
    qa.mark(ir, "sv-dlg-nome", .{});
    if (popup.appearing) c.ImGui_SetKeyboardFocusHere();
    var hb: [104]u8 = undefined;
    const hint = std.fmt.bufPrintSentinel(&hb, "{s}", .{nome}, 0) catch "";
    _ = forum.textInput(ctx, dl, ir, "##sv-dlg-apagar-servidor", hint.ptr, &nome_buf, 0);
    y = ir.bottom() + 8;
    if (falha) |f| _ = ui.falhaLinha(ctx, dl, x, y, iw, f);
    const confere = sv.nomeConfere(std.mem.sliceTo(&nome_buf, 0), g.name);
    const ok_lbl = if (req != 0) i18n.tr("Excluindo…", "Deleting…") else i18n.tr("Excluir servidor", "Delete Server");
    switch (rodape(ctx, dl, r, ok_lbl, .perigo, confere and req == 0, i18n.tr("Cancelar", "Cancel"))) {
        1 => if (confere and req == 0) {
            falha = null;
            req = ui.novoReq();
            req_tipo = .apagar_servidor;
            ctx.act(.{ .servidor = .{ .apagar_servidor = .{ .req = req, .guild = gid } } });
        },
        2 => popup.close(ctx),
        else => {},
    }
}

fn transferir(ctx: *d.Ctx, user: Id) void {
    const gid = transferir_guild;
    const g = ctx.store.guild(gid) orelse return popup.close(ctx);
    if (!ui.euEm(ctx.store, gid).dono or user == ctx.store.me) return popup.close(ctx);
    // Sem a autenticação em dois fatores, o Discord pede o código que manda por e-mail.
    const seg = &ctx.st.seguranca;
    const pede_codigo = seg.lida and !seg.mfa and ctx.store.me_email != null;
    const r = forum.dialogRect(ctx, 500, if (pede_codigo) 370 else 280);
    const dl = popup.beginWindow("##sv-dialogo", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "sv-dlg-transferir", .{});
    var tb: [400]u8 = undefined;
    const quem = ctx.store.nameIn(gid, user) orelse "?";
    const texto = i18n.fmt(&tb, "«{s}» passa a ser de {s}. Você continua no servidor, mas sem ser o dono, e só a nova pessoa pode devolver.", "“{s}” will belong to {s}. You stay in the server, but no longer as the owner, and only they can give it back.", .{ d.utf8Prefix(g.name, 60), d.utf8Prefix(quem, 40) });
    var y = titulo(ctx, dl, r, i18n.tr("Transferir posse do servidor", "Transfer Server Ownership"), texto);
    const x = r.x + 20;
    const iw = r.w - 40;
    // "Eu entendo": uma caixa de marcar, como no Discord.
    const er: d.Rect = .{ .x = x, .y = y, .w = iw, .h = 24 };
    const eh = d.hit(ctx, 0x5a30, er);
    qa.mark(er, "sv-transferir-entendo", .{});
    if (eh.clicked and req == 0) entendo = !entendo;
    const box: d.Rect = .{ .x = x, .y = y + 3, .w = 18, .h = 18 };
    d.rect(dl, box, if (entendo) ctx.col(.accent) else ctx.col(.rail), 4);
    d.border(dl, box, if (entendo) ctx.col(.accent) else ctx.col(.border), 4, 1.5);
    if (entendo) {
        d.line(dl, box.x + 4, box.y + 9, box.x + 8, box.y + 13, ctx.col(.accent_text), 2);
        d.line(dl, box.x + 8, box.y + 13, box.x + 14, box.y + 5, ctx.col(.accent_text), 2);
    }
    var lb: [200]u8 = undefined;
    _ = d.textClipped(dl, ctx.ui.get(.medium), 13.5, box.right() + 10, y + 4, ctx.col(.text), i18n.fmt(&lb, "Eu entendo que o servidor passa a ser de {s}.", "I understand the server will officially belong to {s}.", .{d.utf8Prefix(quem, 40)}), iw - 30);
    y += 36;
    if (pede_codigo) {
        d.text(dl, ctx.ui.get(.semibold), 11.5, x, y, ctx.col(.faint), i18n.tr("CÓDIGO DO E-MAIL", "EMAIL CODE"));
        y += 20;
        const cw = inbox.buttonWidth(ctx, i18n.tr("Mandar o código", "Send Code"));
        const ir: d.Rect = .{ .x = x, .y = y, .w = iw - cw - 10, .h = 38 };
        qa.mark(ir, "sv-transferir-codigo", .{});
        _ = forum.textInput(ctx, dl, ir, "##sv-transferir-codigo", i18n.trZ("6 números", "6 digits").ptr, &codigo_buf, c.ImGuiInputTextFlags_CharsDecimal);
        const br: d.Rect = .{ .x = ir.right() + 10, .y = y + 5, .w = cw, .h = 28 };
        qa.mark(br, "sv-transferir-mandar", .{});
        const lbl = if (codigo_req != 0) i18n.tr("Mandando…", "Sending…") else if (codigo_enviado) i18n.tr("Mandar de novo", "Send Again") else i18n.tr("Mandar o código", "Send Code");
        if (inbox.button(ctx, dl, 0x5a31, br, lbl, false) and codigo_req == 0) {
            falha = null;
            codigo_req = ui.novoReq();
            ctx.act(.{ .servidor = .{ .codigo_dono = .{ .req = codigo_req, .guild = gid } } });
        }
        y = ir.bottom() + 8;
        if (codigo_enviado) {
            _ = d.textClipped(dl, ctx.ui.get(.regular), 12.5, x, y, ctx.col(.muted), i18n.tr("O código foi para o e-mail da conta.", "The code went to your account's email."), iw);
            y += 20;
        }
    }
    if (falha) |f| _ = ui.falhaLinha(ctx, dl, x, y, iw, f);
    const code = std.mem.trim(u8, std.mem.sliceTo(&codigo_buf, 0), " ");
    const pronto = entendo and req == 0 and (!pede_codigo or sv.codigoDonoValido(code));
    const ok_lbl = if (req != 0) i18n.tr("Transferindo…", "Transferring…") else i18n.tr("Transferir posse", "Transfer Ownership");
    switch (rodape(ctx, dl, r, ok_lbl, .perigo, pronto, i18n.tr("Cancelar", "Cancel"))) {
        1 => if (pronto) {
            falha = null;
            req = ui.novoReq();
            req_tipo = .transferir;
            const links = @import("../core/links.zig");
            ctx.act(.{ .servidor = .{ .transferir = .{ .req = req, .guild = gid, .user = user, .code = if (pede_codigo) links.InviteCode.init(code) else .{} } } });
        },
        2 => popup.close(ctx),
        else => {},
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

// --- Criar servidor -------------------------------------------------------------------------------

fn criarServidor(ctx: *d.Ctx) void {
    const r = forum.dialogRect(ctx, 460, if (passo == 0) 330 else 380);
    const dl = popup.beginWindow("##sv-dialogo", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "sv-dlg-servidor", .{});
    const x = r.x + 20;
    const iw = r.w - 40;
    if (passo == 0) {
        var y = titulo(ctx, dl, r, i18n.tr("Adicionar um servidor", "Add a Server"), i18n.tr("Crie o seu, com você de dono, ou entre num que já existe com um convite.", "Create your own, with you as the owner, or join one that already exists with an invite."));
        const cr: d.Rect = .{ .x = x, .y = y + 6, .w = iw, .h = 52 };
        const hb = d.hit(ctx, 0x5a20, cr);
        qa.mark(cr, "sv-criar-meu", .{});
        d.rect(dl, cr, if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.5), ctx.th.radius);
        d.border(dl, cr, ctx.col(.border), ctx.th.radius, 1);
        icons.plus(dl, cr.x + 24, cr.y + cr.h / 2, 7, ctx.col(.accent).u());
        _ = d.textClipped(dl, ctx.ui.get(.semibold), 15, cr.x + 46, d.centerY(cr, 15), ctx.col(.text), i18n.tr("Criar o meu", "Create My Own"), cr.w - 56);
        if (hb.clicked) passo = 1;
        y = cr.bottom() + 24;
        d.line(dl, x, y, x + iw, y, ctx.col(.border), 1);
        y += 18;
        _ = d.textClipped(dl, ctx.ui.get(.semibold), 15, x, y, ctx.col(.text), i18n.tr("Já tem um convite?", "Have an invite already?"), iw);
        y += 30;
        const jr: d.Rect = .{ .x = x, .y = y, .w = iw, .h = 38 };
        qa.mark(jr, "sv-entrar", .{});
        if (ui.botaoEm(ctx, dl, 0x5a21, jr, i18n.tr("Entrar num servidor", "Join a Server"), .suave, true)) return @import("invites.zig").openJoin(ctx, "");
        return;
    }
    var y = titulo(ctx, dl, r, i18n.tr("Personalize o seu servidor", "Customize Your Server"), i18n.tr("Dê um nome e um ícone. Dá para trocar depois.", "Give it a name and an icon. You can always change them later."));
    // O ícone: um círculo que abre o seletor.
    const cx = r.x + r.w / 2;
    const ir: d.Rect = .{ .x = cx - 40, .y = y, .w = 80, .h = 80 };
    const hb = d.hit(ctx, 0x5a22, ir);
    qa.mark(ir, "sv-icone", .{});
    var shown = false;
    if (icone) |p| {
        var fb: [1100]u8 = undefined;
        const url = std.fmt.bufPrint(&fb, "file://{s}", .{p}) catch "";
        const scale = ctx.io.*.DisplayFramebufferScale.x;
        switch (ctx.images.getStill(url, 80 * scale, 80 * scale)) {
            .ready => |t| {
                @import("embeds.zig").imageCover(dl, t, ir, 1, 40, 0);
                shown = true;
            },
            else => {},
        }
    }
    if (!shown) {
        c.ImDrawList_AddCircleEx(dl, d.v(cx, ir.y + 40), 39, (if (hb.hovered) ctx.col(.accent) else ctx.col(.muted)).u(), 0, 2, 0);
        icons.plus(dl, cx, ir.y + 32, 7, ctx.col(.muted).u());
        const t = i18n.tr("Ícone", "Icon");
        const tw = d.width(ctx.ui.get(.semibold), 11.5, t);
        d.text(dl, ctx.ui.get(.semibold), 11.5, cx - tw / 2, ir.y + 48, ctx.col(.muted), t);
    }
    if (hb.clicked) {
        picking = true;
        ctx.act(.pick_image);
    }
    y = ir.bottom() + 16;
    d.text(dl, ctx.ui.get(.semibold), 11.5, x, y, ctx.col(.faint), i18n.tr("NOME DO SERVIDOR", "SERVER NAME"));
    y += 20;
    const nr: d.Rect = .{ .x = x, .y = y, .w = iw, .h = 38 };
    qa.mark(nr, "sv-dlg-nome", .{});
    if (popup.appearing) c.ImGui_SetKeyboardFocusHere();
    const enter = forum.textInput(ctx, dl, nr, "##sv-dlg-servidor", i18n.trZ("Nome do servidor", "Server name").ptr, &nome_buf, c.ImGuiInputTextFlags_EnterReturnsTrue);
    y = nr.bottom() + 8;
    if (falha) |f| _ = ui.falhaLinha(ctx, dl, x, y, iw, f);
    const nome = std.mem.sliceTo(&nome_buf, 0);
    const valido = sv.nomeServidorValido(nome) and req == 0;
    const ok_lbl = if (req != 0) i18n.tr("Criando…", "Creating…") else i18n.tr("Criar", "Create");
    const acao = rodape(ctx, dl, r, ok_lbl, .primario, valido, i18n.tr("Voltar", "Back"));
    if (acao == 2) {
        passo = 0;
        return;
    }
    if (acao == 1 or (enter and valido)) {
        if (!valido) return;
        const owned = ca.dupe(u8, std.mem.trim(u8, nome, " \t\r\n")) catch return;
        const ic: ?[:0]const u8 = if (icone) |p| ca.dupeSentinel(u8, p, 0) catch null else null;
        falha = null;
        req = ui.novoReq();
        req_tipo = .criar_servidor;
        ctx.act(.{ .servidor = .{ .criar_servidor = .{ .req = req, .nome = owned, .icone = ic } } });
    }
}
