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
        items[n] = .{ .label = "Remover embeds", .en = "Remove Embeds", .id = id_sem_cartoes, .grupo = .mais };
        n += 1;
    }
    if (n < items.len and arquivoDoMenu(m.id, x, y) != 0 and extras.podeTirarArquivo(own, extras.arquivos(m), m.content.len)) {
        items[n] = .{ .label = "Remover anexo", .en = "Remove Attachment", .id = id_tirar_arquivo, .danger = true, .grupo = .fim };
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

// --- De onde é um emoji ---------------------------------------------------------------------

/// O emoji clicado (nome e se é animado) e o que o Discord disse dele (um de cada vez).
var origem: struct {
    emoji: Id = 0,
    animado: bool = false,
    nome: [40]u8 = undefined,
    nome_len: u8 = 0,
    estado: enum { local, carregando, ok, privado, falhou } = .carregando,
    info: extras.OrigemEmoji = .{},
    /// O servidor de onde ele é, se a conta já está nele.
    guild: Id = 0,
} = .{};

/// O servidor nosso que tem o emoji (0 = nenhum).
fn servidorDoEmoji(ctx: *d.Ctx, emoji: Id) Id {
    var it = ctx.store.guild_emojis.iterator();
    while (it.next()) |e| for (e.value_ptr.*) |em| if (em.id == emoji) return e.key_ptr.*;
    return 0;
}

/// Clique num emoji personalizado (ui/rich.zig): o cartão de onde ele é. De um servidor
/// nosso, sem pedido; senão, pergunta ao Discord uma vez.
pub fn abrirOrigem(ctx: *d.Ctx, emoji: Id, animado: bool, nome: []const u8, x: f32, y: f32) void {
    if (origem.emoji != emoji) {
        origem.info.deinit(std.heap.c_allocator);
        origem = .{ .emoji = emoji, .animado = animado };
        const t = d.utf8Prefix(nome, origem.nome.len);
        @memcpy(origem.nome[0..t.len], t);
        origem.nome_len = @intCast(t.len);
        origem.guild = servidorDoEmoji(ctx, emoji);
        if (origem.guild != 0) origem.estado = .local else ctx.act(.{ .extras = .{ .origem_emoji = emoji } });
    }
    ctx.popup(.{ .emoji_origem = .{ .emoji = emoji, .x = x, .y = y } });
}

/// A resposta do GET /emojis/{id}/source.
pub fn deliverOrigem(e: anytype) void {
    if (e.emoji != origem.emoji) return e.info.deinit(std.heap.c_allocator);
    origem.info.deinit(std.heap.c_allocator);
    origem.info = e.info;
    origem.estado = switch (e.estado) {
        .ok => .ok,
        .privado => .privado,
        .falhou => .falhou,
    };
}

pub fn drawOrigem(ctx: *d.Ctx, emoji: Id, x: f32, y: f32) void {
    if (origem.emoji != emoji) return popup.close(ctx);
    const fam = ctx.ui;
    const wd: f32 = 300;
    const h: f32 = 150;
    const r = popup.lugar(ctx, x, y, wd, h, .{ .lado = .direita });
    const dl = popup.beginWindow("##emoji-origem", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "emoji-source", .{});
    const er: d.Rect = .{ .x = r.x + 14, .y = r.y + 14, .w = 44, .h = 44 };
    @import("emoji_img.zig").draw(ctx, dl, emoji, origem.animado, er, 1, false, true);
    var nb: [48]u8 = undefined;
    const nome = std.fmt.bufPrint(&nb, ":{s}:", .{origem.nome[0..origem.nome_len]}) catch "";
    _ = d.textClipped(dl, fam.get(.bold), 15, er.right() + 12, er.y + 4, ctx.col(.text), nome, r.right() - er.right() - 26);
    // Quem é o dono, e o que dá para fazer.
    var tb: [200]u8 = undefined;
    var linha: []const u8 = "";
    var acao: ?struct { lbl: []const u8, entrar: bool, guild: Id } = null;
    switch (origem.estado) {
        .local => {
            const g = ctx.store.guild(origem.guild);
            linha = i18n.fmt(&tb, "Este emoji é de {s}.", "This emoji is from {s}.", .{if (g) |x_| d.utf8Prefix(x_.name, 60) else "?"});
            acao = .{ .lbl = i18n.tr("Ir para o servidor", "Go to Server"), .entrar = false, .guild = origem.guild };
        },
        .carregando => linha = i18n.tr("Procurando de onde é…", "Looking up where it's from…"),
        .privado => linha = i18n.tr("Este emoji é de um servidor privado.", "This emoji is from a private server."),
        .falhou => linha = i18n.tr("Não deu para saber de onde é.", "Couldn't find out where it's from."),
        .ok => if (origem.info.app) {
            linha = i18n.fmt(&tb, "Este emoji é do app {s}.", "This emoji is from the app {s}.", .{d.utf8Prefix(origem.info.nome, 60)});
        } else {
            const nosso = ctx.store.guild(origem.info.guild) != null;
            linha = i18n.fmt(&tb, "Este emoji é de {s}.", "This emoji is from {s}.", .{d.utf8Prefix(origem.info.nome, 60)});
            if (nosso)
                acao = .{ .lbl = i18n.tr("Ir para o servidor", "Go to Server"), .entrar = false, .guild = origem.info.guild }
            else if (origem.info.publico)
                acao = .{ .lbl = i18n.tr("Entrar no servidor", "Join Server"), .entrar = true, .guild = origem.info.guild };
        },
    }
    _ = inbox.wrapText(dl, fam.get(.regular), 13, er.right() + 12, er.y + 26, r.right() - er.right() - 26, linha, 2, ctx.col(.muted));
    if (origem.estado == .ok and !origem.info.app and origem.info.membros > 0) {
        var mb: [64]u8 = undefined;
        const t = i18n.plural(&mb, origem.info.membros, "{d} membro", "{d} membros", "{d} member", "{d} members", .{origem.info.membros});
        _ = d.textClipped(dl, fam.get(.regular), 12, r.x + 14, r.bottom() - 40, ctx.col(.faint), t, r.w / 2);
    }
    if (acao) |b| {
        const bw = d.width(fam.get(.semibold), 13, b.lbl) + 28;
        const br: d.Rect = .{ .x = r.right() - 14 - bw, .y = r.bottom() - 46, .w = bw, .h = 32 };
        qa.mark(br, "emoji-source-go", .{});
        if (forum.primary(ctx, dl, fam, 0x7320, br, b.lbl, true)) {
            popup.close(ctx);
            if (b.entrar) {
                ctx.act(.{ .extras = .{ .entrar_servidor = b.guild } });
                // O servidor chega pelo gateway: a tela de boas-vindas abre com ele, se tem.
                @import("boas_vindas.zig").esperar(b.guild);
            } else ctx.act(.{ .select_guild = b.guild });
        }
    }
}

// --- Acenar ("Diga oi") ---------------------------------------------------------------------

pub const aceno_h: f32 = 34;

/// As mensagens de entrada (e DMs) em que já acenamos nesta sessão: o botão some.
var acenados: [32]Id = @splat(0);
var n_acenados: usize = 0;
/// O aceno esperando os pacotes de figurinhas chegarem (0 = nenhum).
var pendente: struct { channel: Id = 0, guild: Id = 0, reply_to: Id = 0, chave: Id = 0 } = .{};

fn acenou(chave: Id) bool {
    return std.mem.indexOfScalar(Id, &acenados, chave) != null;
}

fn marcarAceno(chave: Id) void {
    acenados[n_acenados % acenados.len] = chave;
    n_acenados += 1;
}

/// A mensagem de entrada de outra pessoa, num canal onde dá para mandar: ganha o botão.
pub fn temAceno(ctx: *d.Ctx, m: *const types.Message) bool {
    if (m.system != .join or m.id == 0 or m.author == 0 or m.author == ctx.store.me) return false;
    if (acenou(m.id)) return false;
    const cs = ctx.store.channel(m.channel) orelse return false;
    return ctx.store.canSend(&cs.info);
}

/// Manda o aceno com a figurinha dos pacotes padrão; sem os pacotes ainda, pede e manda
/// quando chegarem (`acenoPendente`, a cada quadro).
fn acenar(ctx: *d.Ctx, channel: Id, guild: Id, reply_to: Id, chave: Id) void {
    const book = &ctx.store.stickers;
    if (book.packs_state != .ready) {
        pendente = .{ .channel = channel, .guild = guild, .reply_to = reply_to, .chave = chave };
        if (book.packs_state != .loading) ctx.act(.fetch_sticker_packs);
        return;
    }
    const st = extras.figurinhaAceno(book.packs) orelse {
        ctx.st.showToast(ctx.now_ms, true, "o Discord não mandou uma figurinha de aceno", "Discord didn't send a wave sticker", .{});
        return;
    };
    marcarAceno(chave);
    // O botão some: a mensagem de entrada é medida de novo.
    if (reply_to != 0) if (ctx.store.findAny(reply_to)) |f| {
        f.m.layout_w = -1;
        f.cs.version +%= 1;
    };
    ctx.act(.{ .extras = .{ .acenar = .{ .channel = channel, .guild = guild, .sticker = st, .reply_to = reply_to } } });
}

/// O aceno que esperava as figurinhas: sai quando elas chegam (ou desiste se falharam).
pub fn acenoPendente(ctx: *d.Ctx) void {
    if (pendente.channel == 0) return;
    switch (ctx.store.stickers.packs_state) {
        .ready => {
            const p = pendente;
            pendente = .{};
            acenar(ctx, p.channel, p.guild, p.reply_to, p.chave);
        },
        .failed => {
            pendente = .{};
            ctx.st.showToast(ctx.now_ms, true, "não deu para carregar as figurinhas", "couldn't load the stickers", .{});
        },
        else => {},
    }
}

/// O botão "Acenar para dar oi" de uma mensagem de entrada (`temAceno`), em `x, y`.
pub fn botaoAceno(ctx: *d.Ctx, dl: *c.ImDrawList, m: *const types.Message, x: f32, y: f32, alpha: f32) void {
    acenoPendente(ctx);
    const guild = ctx.store.guildOfChannel(m.channel);
    _ = botao(ctx, dl, x, y + 4, m.id, alpha, i18n.tr("👋 Acenar para dar oi!", "👋 Wave to say hi!"), m.channel, guild, m.id);
}

/// A DM nova, sem nenhuma mensagem: "Acenar para {nome}" ao lado do começo da conversa.
pub fn botaoAcenoDm(ctx: *d.Ctx, dl: *c.ImDrawList, cs: anytype, x: f32, cy: f32) void {
    if (cs.info.guild != 0 or cs.info.group or cs.info.request != .none or cs.messages.items.len > 0) return;
    if (acenou(cs.info.id) or !ctx.store.canSend(&cs.info)) return;
    acenoPendente(ctx);
    var nb: [96]u8 = undefined;
    const quem = ctx.store.nameIn(0, cs.info.recipient) orelse cs.info.name;
    const lbl = i18n.fmt(&nb, "👋 Acenar para {s}", "👋 Wave to {s}", .{d.utf8Prefix(quem, 32)});
    _ = botao(ctx, dl, x, cy - aceno_h / 2 + 3, cs.info.id, 1, lbl, cs.info.id, 0, 0);
}

fn botao(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, chave: Id, alpha: f32, lbl: []const u8, channel: Id, guild: Id, reply_to: Id) bool {
    const fam = ctx.ui;
    const esperando = pendente.channel != 0 and pendente.chave == chave;
    const bw = d.width(fam.get(.semibold), 13, lbl) + 26;
    const br: d.Rect = .{ .x = x, .y = y, .w = bw, .h = aceno_h - 6 };
    const hb = d.hit(ctx, @truncate(chave *% 0x9E37 +% 0xACE), br);
    qa.mark(br, "wave:{d}", .{chave});
    d.rect(dl, br, (if (hb.hovered and !esperando) ctx.col(.accent).alpha(0.25) else ctx.col(.elevated)).alpha(alpha), br.h / 2);
    d.border(dl, br, ctx.col(.accent).alpha(0.6 * alpha), br.h / 2, 1);
    d.text(dl, fam.get(.semibold), 13, br.x + 13, d.centerY(br, 13), (if (esperando) ctx.col(.faint) else ctx.col(.text)).alpha(alpha), lbl);
    if (hb.clicked and !esperando) {
        acenar(ctx, channel, guild, reply_to, chave);
        return true;
    }
    return false;
}
