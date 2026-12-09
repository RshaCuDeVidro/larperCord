//! Os pedidos pequenos de core/extras.zig nas telas: "Remover embeds" e "Remover anexo"
//! no menu da mensagem (com a confirmação de tirar o arquivo, que não tem volta).
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const popup = @import("popup.zig");
const forum = @import("forum.zig");
const inbox = @import("inbox.zig");
const types = @import("../core/types.zig");
const extras = @import("../core/extras.zig");
const Id = types.Id;

/// Ids do menu da mensagem (dos 194…199; 195 e 196 são do ui/locais_menu.zig, 199 do
/// "Transferir posse").
pub const id_sem_cartoes: u8 = 194;
pub const id_tirar_arquivo: u8 = 197;
/// No menu de um amigo: "Editar apelido do amigo".
pub const id_apelido: u8 = 198;
/// Na confirmação de tirar o arquivo (um menu só dela, que popup.choose manda para cá
/// antes de tudo): o botão de tirar.
const id_confirma_tirar: u8 = 100;

// --- O arquivo sob o botão direito ------------------------------------------------------

/// O anexo do último botão direito numa mídia (vale para o menu aberto daquele clique: a
/// mesma mensagem e o mesmo ponto).
var alvo: struct { msg: Id = 0, att: Id = 0, x: f32 = 0, y: f32 = 0, nome: [96]u8 = undefined, nome_len: u8 = 0 } = .{};

/// Botão direito num anexo (ui/attachments.zig): guarda qual era.
pub fn anotarArquivo(msg: Id, a: *const types.Attachment, x: f32, y: f32) void {
    alvo = .{ .msg = msg, .att = if (a.embed) 0 else a.id, .x = x, .y = y };
    const nome = d.utf8Prefix(a.filename, alvo.nome.len);
    @memcpy(alvo.nome[0..nome.len], nome);
    alvo.nome_len = @intCast(nome.len);
}

fn arquivoDoMenu(msg: Id, x: f32, y: f32) Id {
    return if (alvo.msg == msg and alvo.att != 0 and alvo.x == x and alvo.y == y) alvo.att else 0;
}

// --- Menu da mensagem ------------------------------------------------------------------

/// As entradas do menu da mensagem: "Remover embeds" (nossa, ou de outro com "Gerenciar
/// mensagens") e "Remover anexo" (botão direito num arquivo da nossa mensagem).
pub fn messageItems(m: *const types.Message, own: bool, manage: bool, x: f32, y: f32, items: []popup.Item) usize {
    var n: usize = 0;
    if (m.id == 0 or m.system != .none) return 0;
    if (n < items.len and extras.podeTirarCartoes(own, manage, extras.temCartoes(m), m.flags)) {
        items[n] = .{ .label = "Remover embeds", .en = "Remove Embeds", .id = id_sem_cartoes };
        n += 1;
    }
    if (n < items.len and arquivoDoMenu(m.id, x, y) != 0 and extras.podeTirarArquivo(own, extras.arquivos(m), m.content.len)) {
        items[n] = .{ .label = "Remover anexo", .en = "Remove Attachment", .id = id_tirar_arquivo, .danger = true };
        n += 1;
    }
    return n;
}

var confirma_buf: [160]u8 = undefined;

/// A confirmação de tirar o arquivo (o menu `.attach_remove`).
pub fn confirmItems(items: []popup.Item) usize {
    if (items.len < 2 or alvo.att == 0) return 0;
    const label = i18n.fmt(&confirma_buf, "Remover «{s}» da mensagem", "Remove “{s}” from the message", .{d.utf8Prefix(alvo.nome[0..alvo.nome_len], 40)});
    items[0] = .{ .label = label, .en = label, .id = id_confirma_tirar, .danger = true };
    items[1] = .{ .label = "Cancelar", .en = "Cancel", .id = 52 };
    return 2;
}

/// Uma escolha do menu da mensagem (ou da confirmação, `confirm`). true: era daqui.
pub fn choose(ctx: *d.Ctx, id: Id, item: u8, confirm: bool, r: d.Rect) bool {
    if (confirm) {
        if (item == id_confirma_tirar) tirar(ctx, id);
        return true;
    }
    switch (item) {
        id_sem_cartoes => {
            const f = ctx.store.findAny(id) orelse return true;
            ctx.act(.{ .extras = .{ .sem_cartoes = .{ .channel = f.cs.info.id, .id = id, .flags = f.m.msg.flags } } });
        },
        // Não tem volta: a confirmação abre no mesmo lugar.
        id_tirar_arquivo => ctx.st.popup = .{ .menu = .{ .kind = .attach_remove, .id = id, .x = r.x, .y = r.y } },
        else => return false,
    }
    return true;
}

fn tirar(ctx: *d.Ctx, id: Id) void {
    const f = ctx.store.findAny(id) orelse return;
    if (alvo.msg != id or alvo.att == 0) return;
    const ca = std.heap.c_allocator;
    const ficam = (extras.ficamSem(ca, &f.m.msg, alvo.att) catch return) orelse return;
    ctx.act(.{ .extras = .{ .tirar_arquivo = .{ .channel = f.cs.info.id, .id = id, .ficam = ficam } } });
    alvo.att = 0;
}

// --- Apelido de amigo ---------------------------------------------------------------------

var apelido_buf: [extras.max_apelido * 4 + 1]u8 = @splat(0);

/// "Editar apelido do amigo" no menu da pessoa: a janela abre com o apelido de agora.
pub fn abrirApelido(ctx: *d.Ctx, user: Id) void {
    @memset(&apelido_buf, 0);
    if (ctx.store.friendNick(user)) |n| {
        const t = d.utf8Prefix(n, apelido_buf.len - 1);
        @memcpy(apelido_buf[0..t.len], t);
    }
    ctx.popup(.{ .apelido_amigo = .{ .user = user } });
}

pub fn drawApelido(ctx: *d.Ctx, user: Id) void {
    if (ctx.store.relationship(user) != .friend) return popup.close(ctx);
    const r = forum.dialogRect(ctx, 440, 220);
    const dl = popup.beginWindow("##apelido-amigo", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "friend-nick", .{});
    const fam = ctx.ui;
    const titulo = if (ctx.store.friendNick(user) != null) i18n.tr("Editar apelido do amigo", "Edit Friend Nickname") else i18n.tr("Adicionar apelido do amigo", "Add Friend Nickname");
    _ = d.textClipped(dl, fam.get(.bold), 17, r.x + 18, r.y + 16, ctx.col(.text), titulo, r.w - 36);
    var sb: [240]u8 = undefined;
    const quem = if (ctx.store.user(user)) |u| u.name else "?";
    const sub = i18n.fmt(&sb, "Só você vê o apelido de {s}, nas DMs e na lista de amigos.", "Only you see {s}'s nickname, in your DMs and friends list.", .{d.utf8Prefix(quem, 40)});
    _ = inbox.wrapText(dl, fam.get(.regular), 13, r.x + 18, r.y + 44, r.w - 36, sub, 2, ctx.col(.muted));
    const ir: d.Rect = .{ .x = r.x + 18, .y = r.y + 92, .w = r.w - 36, .h = 36 };
    qa.mark(ir, "friend-nick-input", .{});
    if (popup.appearing) c.ImGui_SetKeyboardFocusHere();
    var hb: [72]u8 = undefined;
    const hint = std.fmt.bufPrintSentinel(&hb, "{s}", .{d.utf8Prefix(quem, 64)}, 0) catch "";
    const enter = forum.textInput(ctx, dl, ir, "##apelido-amigo", hint.ptr, &apelido_buf, c.ImGuiInputTextFlags_EnterReturnsTrue);
    const nome = std.mem.sliceTo(&apelido_buf, 0);
    const valido = extras.apelidoValido(nome);
    if (!valido) {
        var eb: [120]u8 = undefined;
        _ = d.textClipped(dl, fam.get(.medium), 12.5, ir.x, ir.bottom() + 6, ctx.col(.danger), i18n.fmt(&eb, "No máximo {d} caracteres.", "{d} characters at most.", .{extras.max_apelido}), ir.w);
    }
    const lbl = i18n.tr("Salvar", "Save");
    const bw = d.width(fam.get(.semibold), 13.5, lbl) + 36;
    const br: d.Rect = .{ .x = r.right() - 18 - bw, .y = r.bottom() - 50, .w = bw, .h = 34 };
    qa.mark(br, "friend-nick-save", .{});
    const salvar = forum.primary(ctx, dl, fam, 0x7310, br, lbl, valido);
    // Com apelido: "Tirar apelido" ao lado, como no Discord ("Reset").
    var cx = br.x - 10;
    if (ctx.store.friendNick(user) != null) {
        const reset = i18n.tr("Tirar apelido", "Reset Nickname");
        const tw = inbox.buttonWidth(ctx, reset);
        const tr: d.Rect = .{ .x = cx - tw, .y = br.y + 3, .w = tw, .h = 28 };
        qa.mark(tr, "friend-nick-reset", .{});
        cx = tr.x - 10;
        if (inbox.button(ctx, dl, 0x7312, tr, reset, false)) return mandarApelido(ctx, user, "");
    }
    const cancel = i18n.tr("Cancelar", "Cancel");
    const cw = inbox.buttonWidth(ctx, cancel);
    const cr: d.Rect = .{ .x = cx - cw, .y = br.y + 3, .w = cw, .h = 28 };
    qa.mark(cr, "friend-nick-cancel", .{});
    if (inbox.button(ctx, dl, 0x7311, cr, cancel, false)) return popup.close(ctx);
    if ((salvar or enter) and valido) mandarApelido(ctx, user, nome);
}

fn mandarApelido(ctx: *d.Ctx, user: Id, nome: []const u8) void {
    const t = extras.apelidoLimpo(nome);
    // Igual ao de agora: nada a mandar.
    const atual = ctx.store.friendNick(user) orelse "";
    if (std.mem.eql(u8, t, atual)) return popup.close(ctx);
    const owned = std.heap.c_allocator.dupe(u8, t) catch return;
    ctx.act(.{ .extras = .{ .apelido_amigo = .{ .user = user, .nome = owned } } });
    popup.close(ctx);
}
