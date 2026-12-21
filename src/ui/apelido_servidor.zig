//! "Mudar apelido…": o apelido num servidor, numa janela pequena. O nosso fica solto no
//! menu do servidor e no nosso menu dentro dele; o de outra pessoa, no menu dela (em
//! Moderação ▸, ou solto quando é o único item de lá).
//!
//! O nosso pede "Mudar apelido" (ou Administrador, ou ser o dono) e vai como o "Editar
//! perfil do servidor" (ui/perfil_servidor.zig): PATCH /guilds/{id}/members/@me, com a
//! recusa do Discord embaixo. O de outra pessoa pede "Gerenciar apelidos" e um cargo
//! acima do dela, nunca o dono (core/moderacao.zig `pode`), e vai como a moderação:
//! PATCH /guilds/{id}/members/{pessoa}, com o motivo opcional no registro de auditoria e
//! a recusa (50013…) como nos outros diálogos de moderação. Nos dois, vazio tira o
//! apelido, Enter salva e Esc fecha; o apelido novo aparece com o membro que a resposta
//! traz (o GUILD_MEMBER_UPDATE confirma).
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const popup = @import("popup.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const State = @import("state.zig").State;
const MenuKind = @import("state.zig").MenuKind;
const moderacao_ui = @import("moderacao.zig");
const Store = @import("../core/store.zig").Store;
const types = @import("../core/types.zig");
const ev = @import("../core/event.zig");
const conta = @import("../core/conta.zig");
const mod = @import("../core/moderacao.zig");
const Id = types.Id;

const ca = std.heap.c_allocator;

/// No menu do servidor e no de uma pessoa (longe dos 160 a 164 e 166 da moderação, que
/// estão em volta).
pub const id_menu: u8 = 165;

// --- Quem pode -----------------------------------------------------------------------

/// O nosso apelido em `gid`. De castigo, o Discord tira tudo menos ver e ler.
pub fn podeProprio(ctx: *const d.Ctx, gid: Id) bool {
    if (gid == 0 or moderacao_ui.euDeCastigo(ctx, gid)) return false;
    return mod.podeApelidoProprio(ctx.store, gid);
}

/// O apelido de `uid` em `gid` (nunca o nosso: esse é `podeProprio`).
pub fn podeOutro(ctx: *const d.Ctx, gid: Id, uid: Id) bool {
    if (gid == 0 or uid == ctx.store.me or moderacao_ui.euDeCastigo(ctx, gid)) return false;
    return mod.podeNoStore(ctx.store, gid, uid).nick;
}

fn item(grupo: popup.Grupo) popup.Item {
    return .{ .label = "Mudar apelido…", .en = "Change Nickname…", .id = id_menu, .grupo = grupo };
}

/// No menu do servidor: o nosso, solto.
pub fn itemServidor(ctx: *const d.Ctx, gid: Id) ?popup.Item {
    return if (podeProprio(ctx, gid)) item(.nenhum) else null;
}

/// No menu de alguém, no servidor aberto: o nosso solto; o dos outros na moderação.
pub fn itemPessoa(ctx: *const d.Ctx, uid: Id) ?popup.Item {
    const gid = ctx.st.guild;
    if (uid == ctx.store.me) return if (podeProprio(ctx, gid)) item(.nenhum) else null;
    return if (podeOutro(ctx, gid, uid)) item(.moderacao) else null;
}

/// Clicou no item: `id` é o servidor (menu do servidor) ou a pessoa (no servidor aberto).
pub fn escolheu(ctx: *d.Ctx, kind: MenuKind, id: Id) void {
    switch (kind) {
        .guild => if (podeProprio(ctx, id)) abrir(ctx, id, ctx.store.me),
        .user => {
            const gid = ctx.st.guild;
            if (if (id == ctx.store.me) podeProprio(ctx, gid) else podeOutro(ctx, gid, id)) abrir(ctx, gid, id);
        },
        else => {},
    }
}

// --- A janela ------------------------------------------------------------------------

var apelido_buf: [conta.max_nick * 4 + 1]u8 = @splat(0);
var motivo_buf: [mod.max_motivo + 1]u8 = @splat(0);
/// O nosso: salvou e espera o "Editar perfil do servidor" responder.
var esperando = false;
/// O de outra pessoa: o pedido esperando resposta (0 = nenhum), se ele tira o apelido
/// e a recusa.
var pedido: u32 = 0;
var tirando = false;
var falha: ?moderacao_ui.Falha = null;

/// Ids dos cliques (0x7B40..0x7B4F: ninguém mais usa).
const id_base: usize = 0x7B40;

fn apelidoDe(store: *const Store, gid: Id, uid: Id) []const u8 {
    return if (store.face(gid, uid)) |f| f.nick orelse "" else "";
}

/// Abre com o apelido de agora (vazio: sem apelido).
pub fn abrir(ctx: *d.Ctx, gid: Id, uid: Id) void {
    @memset(&apelido_buf, 0);
    @memset(&motivo_buf, 0);
    const atual = d.utf8Prefix(apelidoDe(ctx.store, gid, uid), apelido_buf.len - 1);
    @memcpy(apelido_buf[0..atual.len], atual);
    esperando = false;
    pedido = 0;
    falha = null;
    // Uma recusa velha do perfil deste servidor não é desta janela.
    if (uid == ctx.store.me and ctx.st.conta.refused.about(gid) != null) ctx.st.conta.refused.clear();
    ctx.popup(.{ .apelido_servidor = .{ .guild = gid, .user = uid } });
}

/// Para o QA: o que está na caixa.
pub fn qaApelido() []const u8 {
    return std.mem.sliceTo(&apelido_buf, 0);
}

pub fn draw(ctx: *d.Ctx, gid: Id, uid: Id) void {
    const g = ctx.store.guild(gid) orelse return popup.close(ctx);
    const proprio = uid == ctx.store.me;
    const cs = &ctx.st.conta;
    // O nosso foi: deu certo, fecha; deu errado, o motivo fica embaixo.
    if (proprio and esperando and !cs.member_busy) {
        esperando = false;
        if (cs.refused.about(gid) == null) return popup.close(ctx);
    }
    const ocupado = if (proprio) esperando or cs.member_busy else pedido != 0;
    // Perdeu a permissão (cargo tirado, castigo) com a janela aberta: fecha.
    if (!ocupado and !(if (proprio) podeProprio(ctx, gid) else podeOutro(ctx, gid, uid))) return popup.close(ctx);

    const fam = ctx.ui;
    const recusa_propria: ?[]const u8 = if (proprio) cs.refused.about(gid) else null;
    const com_erro = recusa_propria != null or (!proprio and falha != null);
    const h: f32 = (if (proprio) @as(f32, 232) else 306) + (if (com_erro) @as(f32, 40) else 0);
    const r = forum.dialogRect(ctx, 460, h);
    const dl = popup.beginWindow("##apelido-servidor", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "apelido-servidor", .{});
    const x = r.x + 18;
    const iw = r.w - 36;
    const nome = if (ctx.store.user(uid)) |u| u.name else "?";

    var tb: [160]u8 = undefined;
    const titulo = if (proprio)
        i18n.tr("Mudar apelido", "Change Nickname")
    else
        i18n.fmt(&tb, "Mudar o apelido de {s}", "Change {s}'s Nickname", .{d.utf8Prefix(nome, 40)});
    _ = d.textClipped(dl, fam.get(.bold), 17, x, r.y + 16, ctx.col(.text), titulo, iw);
    var sb: [240]u8 = undefined;
    const sub = i18n.fmt(&sb, "Todos em {s} veem este apelido. Vazio volta ao nome de sempre.", "Everyone in {s} sees this nickname. Leave it empty to use the regular name.", .{d.utf8Prefix(g.name, 48)});
    _ = inbox.wrapText(dl, fam.get(.regular), 13, x, r.y + 44, iw, sub, 2, ctx.col(.muted));
    var y = r.y + 92;

    // O apelido, com o contador (vermelho quando passa de 32).
    const texto = std.mem.sliceTo(&apelido_buf, 0);
    const valido = mod.apelidoValido(texto);
    {
        var up: [64]u8 = undefined;
        d.text(dl, fam.get(.bold), 12, x, y, ctx.col(.muted), d.upper(&up, i18n.tr("Apelido", "Nickname")));
        const n = std.unicode.utf8CountCodepoints(mod.apelidoLimpo(texto)) catch texto.len;
        var cb: [24]u8 = undefined;
        const count = std.fmt.bufPrint(&cb, "{d}/{d}", .{ n, conta.max_nick }) catch "";
        d.text(dl, fam.get(.regular), 11.5, x + iw - d.width(fam.get(.regular), 11.5, count), y + 1, if (valido) ctx.col(.faint) else ctx.col(.danger), count);
    }
    const ir: d.Rect = .{ .x = x, .y = y + 20, .w = iw, .h = 36 };
    qa.mark(ir, "apelido-servidor-input", .{});
    if (popup.appearing) c.ImGui_SetKeyboardFocusHere();
    var hb: [136]u8 = undefined;
    const hint = std.fmt.bufPrintSentinel(&hb, "{s}", .{d.utf8Prefix(nome, 128)}, 0) catch "";
    var enter = forum.textInput(ctx, dl, ir, "##apelido-servidor", hint.ptr, &apelido_buf, c.ImGuiInputTextFlags_EnterReturnsTrue);
    y = ir.bottom() + 12;

    // O de outra pessoa: o motivo, para o registro de auditoria.
    if (!proprio) {
        d.text(dl, fam.get(.semibold), 11.5, x, y, ctx.col(.faint), i18n.tr("MOTIVO (OPCIONAL)", "REASON (OPTIONAL)"));
        const mr: d.Rect = .{ .x = x, .y = y + 20, .w = iw, .h = 36 };
        qa.mark(mr, "apelido-servidor-motivo", .{});
        if (forum.textInput(ctx, dl, mr, "##apelido-servidor-motivo", i18n.trZ("Aparece no registro de auditoria", "Shows up in the audit log").ptr, motivo_buf[0..], c.ImGuiInputTextFlags_EnterReturnsTrue)) enter = true;
        y = mr.bottom() + 12;
    }

    if (recusa_propria) |why| {
        var wb: [256]u8 = undefined;
        const line = i18n.fmt(&wb, "O Discord recusou: {s}", "Discord refused: {s}", .{why});
        const eh = inbox.wrapText(null, fam.get(.medium), 13, x, y, iw, line, 2, ctx.col(.danger));
        qa.mark(.{ .x = x, .y = y, .w = iw, .h = eh }, "apelido-servidor-erro", .{});
        _ = inbox.wrapText(dl, fam.get(.medium), 13, x, y, iw, line, 2, ctx.col(.danger));
    } else if (!proprio) if (falha) |f| moderacao_ui.erroLinha(ctx, dl, x, y, iw, f, "apelido-servidor-erro");

    // Embaixo: cancelar, tirar (com apelido) e salvar.
    const salvar_lbl = if (ocupado) i18n.tr("Salvando…", "Saving…") else i18n.tr("Salvar", "Save");
    const bw = d.width(fam.get(.semibold), 13.5, salvar_lbl) + 36;
    const br: d.Rect = .{ .x = r.right() - 18 - bw, .y = r.bottom() - 50, .w = bw, .h = 34 };
    qa.mark(br, "apelido-servidor:salvar", .{});
    const salvar = forum.primary(ctx, dl, fam, id_base, br, salvar_lbl, valido and !ocupado);
    var cx = br.x - 10;
    var tirar = false;
    if (apelidoDe(ctx.store, gid, uid).len > 0) {
        const t = i18n.tr("Tirar apelido", "Reset Nickname");
        const tw = inbox.buttonWidth(ctx, t);
        const tr: d.Rect = .{ .x = cx - tw, .y = br.y + 3, .w = tw, .h = 28 };
        qa.mark(tr, "apelido-servidor:tirar", .{});
        cx = tr.x - 10;
        tirar = inbox.button(ctx, dl, id_base + 1, tr, t, false) and !ocupado;
    }
    const cancel = i18n.tr("Cancelar", "Cancel");
    const cw = inbox.buttonWidth(ctx, cancel);
    const cr: d.Rect = .{ .x = cx - cw, .y = br.y + 3, .w = cw, .h = 28 };
    qa.mark(cr, "apelido-servidor:cancelar", .{});
    if (inbox.button(ctx, dl, id_base + 2, cr, cancel, false)) return popup.close(ctx);

    if (tirar) return mandar(ctx, gid, uid, "");
    if ((salvar or enter) and valido and !ocupado) mandar(ctx, gid, uid, texto);
}

/// Manda o apelido (vazio tira). Igual ao de agora: só fecha.
fn mandar(ctx: *d.Ctx, gid: Id, uid: Id, texto: []const u8) void {
    const t = mod.apelidoLimpo(texto);
    if (std.mem.eql(u8, t, apelidoDe(ctx.store, gid, uid))) return popup.close(ctx);
    if (uid == ctx.store.me) {
        // O mesmo caminho do "Editar perfil do servidor", só com o apelido.
        const nick = ctx.st.gpa.dupe(u8, t) catch return;
        ctx.act(.{ .conta = .{ .save_member = .{ .guild = gid, .nick = nick } } });
        esperando = true;
        return;
    }
    const apelido: []const u8 = if (t.len > 0) ca.dupe(u8, t) catch return else "";
    const m = std.mem.trim(u8, std.mem.sliceTo(&motivo_buf, 0), " \t\r\n");
    const motivo: []const u8 = if (m.len > 0) ca.dupe(u8, m) catch "" else "";
    falha = null;
    tirando = t.len == 0;
    pedido = moderacao_ui.novoReq();
    ctx.act(.{ .moderate = .{ .req = pedido, .guild = gid, .user = uid, .acao = .nick, .apelido = apelido, .motivo = motivo } });
}

/// Resposta do apelido de outra pessoa (ui/moderacao.zig `delivered` passa para cá): fecha
/// com um aviso, ou mostra por que o Discord recusou (na janela, se ainda está aberta).
pub fn delivered(st: *State, store: *const Store, r: ev.Moderated, now_ms: i64) void {
    const aberta = st.popup == .apelido_servidor and st.popup.apelido_servidor.user == r.user and st.popup.apelido_servidor.guild == r.guild;
    var tirou = apelidoDe(store, r.guild, r.user).len == 0;
    if (r.req == pedido and r.req != 0) {
        pedido = 0;
        tirou = tirando;
        if (!r.ok and aberta) {
            falha = .{ .status = r.status, .code = r.code };
            return;
        }
        if (r.ok and aberta) st.popup = .none;
    }
    if (!r.ok) {
        const e = mod.erro(r.status, r.code);
        st.showToast(now_ms, true, "{s}", "{s}", .{i18n.tr(e.pt, e.en)});
        return;
    }
    const n = if (store.user(r.user)) |u| d.utf8Prefix(u.name, 40) else "?";
    if (tirou)
        st.showToast(now_ms, false, "apelido de {s} tirado", "{s}'s nickname reset", .{n})
    else
        st.showToast(now_ms, false, "apelido de {s} mudado", "{s}'s nickname changed", .{n});
}
