//! Os pedidos pequenos de core/extras.zig nas telas: "Remover embeds" e "Remover anexo"
//! no menu da mensagem (com a confirmação de tirar o arquivo, que não tem volta).
const std = @import("std");
const d = @import("draw.zig");
const i18n = @import("i18n.zig");
const popup = @import("popup.zig");
const types = @import("../core/types.zig");
const extras = @import("../core/extras.zig");
const Id = types.Id;

/// Ids do menu da mensagem (dos 194…199; 195 e 196 são do ui/locais_menu.zig, 198 e 199
/// do menu da pessoa).
pub const id_sem_cartoes: u8 = 194;
pub const id_tirar_arquivo: u8 = 197;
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
