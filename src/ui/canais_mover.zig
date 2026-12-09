//! Reordenar os canais e as categorias arrastando na lista de canais, como no Discord, e
//! "Mover para a categoria…" no menu de um canal. Só com "Gerenciar canais" no servidor.
//!
//! Segurar um canal (ou uma categoria) e arrastar mostra uma linha onde ele vai cair:
//! acima ou abaixo de outro canal, ou no começo de uma categoria (soltando no título
//! dela). Uma categoria cai acima ou abaixo de outra, com os canais dela juntos. Um
//! clique sem arrastar continua abrindo o canal; Esc ou soltar fora cancela.
//!
//! A lista muda na hora e o pedido sai (PATCH /guilds/{id}/channels, core/canais_ordem.zig);
//! se o Discord recusa, tudo volta para onde estava (app_servidor.zig). Indo para outra
//! categoria com permissões diferentes, uma janela pergunta se o canal fica com as da
//! categoria ("Sincronizar permissões com a categoria", o `lock_permissions`).
//!
//! A lista de canais (ui/comp_channels.zig) chama `beginList` antes das linhas, `press` e
//! `canalAlvo` em cada canal, `categoriaAlvo` em cada categoria, `fimDaLista` dentro da
//! região (a linha e a rolagem) e `endList` no fim.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const icons = @import("icons.zig");
const popup = @import("popup.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const types = @import("../core/types.zig");
const ordem = @import("../core/canais_ordem.zig");
const sv = @import("../core/servidor.zig");
const Store = @import("../core/store.zig").Store;
const ui = @import("servidor.zig");
const dialogos = @import("servidor_dialogos.zig");
const Id = types.Id;

const ca = std.heap.c_allocator;

/// Quanto o mouse anda, segurando, até virar arraste (menos que isso é um clique).
const limiar: f32 = 6;

const Arraste = struct {
    id: Id,
    guild: Id,
    categoria: bool,
    start: c.ImVec2,
    active: bool = false,
};

var arraste: ?Arraste = null;
/// Onde o arrastado cai neste quadro (as linhas da lista dizem).
var alvo: ?ordem.Alvo = null;
/// A linha que mostra onde ele cai.
var linha: ?struct { x: f32, y: f32, w: f32 } = null;
/// Arrastando uma categoria: o bloco da categoria da vez (o título e os canais dela).
var bloco_id: Id = 0;
var bloco_topo: f32 = 0;
var bloco_meio: f32 = 0;
var bloco_x: f32 = 0;
var bloco_w: f32 = 0;

/// Dá para arrastar neste servidor? ("Gerenciar canais" no servidor, como o Discord pede.)
pub fn pode(ctx: *d.Ctx, gid: Id) bool {
    return gid != 0 and ui.euEm(ctx.store, gid).tem(sv.bit.manage_channels);
}

pub fn ativo() bool {
    return if (arraste) |a| a.active else false;
}

/// O clique que abriria o canal (ou recolheria a categoria) não vale: ele estava sendo arrastado.
pub fn engoleClique() bool {
    return ativo();
}

/// Segurou um canal ou uma categoria com o mouse em cima.
pub fn press(ctx: *d.Ctx, ch: *const types.Channel, hovered: bool) void {
    if (!hovered or !c.ImGui_IsMouseClicked(0) or ch.thread != null) return;
    if (!pode(ctx, ch.guild)) return;
    arraste = .{ .id = ch.id, .guild = ch.guild, .categoria = ch.kind == .category, .start = ctx.mouse };
}

/// Antes das linhas: solto sem ter andado era um clique; andou o bastante, vira arraste.
pub fn beginList(ctx: *d.Ctx) void {
    alvo = null;
    linha = null;
    bloco_id = 0;
    const a = if (arraste) |*x| x else return;
    if (a.guild != ctx.st.guild or ctx.store.channel(a.id) == null) {
        arraste = null;
        return;
    }
    if (!a.active and !c.ImGui_IsMouseDown(0)) {
        arraste = null;
        return;
    }
    if (!a.active) {
        const dx = ctx.mouse.x - a.start.x;
        const dy = ctx.mouse.y - a.start.y;
        if (dx * dx + dy * dy >= limiar * limiar) a.active = true;
    }
    if (a.active and c.ImGui_IsKeyPressed(c.ImGuiKey_Escape)) arraste = null;
}

fn em(ctx: *const d.Ctx, top: f32, bottom: f32) bool {
    return ctx.mouse.y >= top and ctx.mouse.y < bottom;
}

/// Uma linha de canal (`block`: a linha com quem está na call, se é de voz).
pub fn canalAlvo(ctx: *d.Ctx, ch: *const types.Channel, block: d.Rect) void {
    const a = arraste orelse return;
    if (!a.active or a.categoria or ch.id == a.id) return;
    if (ctx.mouse.x < block.x - 8 or ctx.mouse.x > block.right() + 8 or !em(ctx, block.y - 1, block.bottom() + 1)) return;
    qa.mark(block, "channel-drop:{d}", .{ch.id});
    if (ctx.mouse.y < block.y + block.h / 2) {
        alvo = .{ .antes = ch.id };
        linha = .{ .x = block.x, .y = block.y - 1, .w = block.w };
    } else {
        alvo = .{ .depois = ch.id };
        linha = .{ .x = block.x, .y = block.bottom() + 1, .w = block.w };
    }
}

/// O título de uma categoria. Arrastando um canal: soltar aqui põe no começo dela.
/// Arrastando uma categoria: a de antes fecha o bloco dela aqui.
pub fn categoriaAlvo(ctx: *d.Ctx, ch: *const types.Channel, hr: d.Rect, topo: f32) void {
    const a = arraste orelse return;
    if (!a.active) return;
    if (!a.categoria) {
        if (ctx.mouse.x < hr.x - 8 or ctx.mouse.x > hr.right() + 8 or !em(ctx, topo, hr.bottom() + 2)) return;
        qa.mark(hr, "category-drop:{d}", .{ch.id});
        alvo = .{ .inicio = ch.id };
        linha = .{ .x = hr.x + 8, .y = hr.bottom() + 2, .w = hr.w - 8 };
        return;
    }
    fechaBloco(ctx, topo);
    bloco_id = ch.id;
    bloco_topo = topo;
    bloco_meio = hr.y + hr.h / 2;
    bloco_x = hr.x;
    bloco_w = hr.w;
    qa.mark(hr, "category-drop:{d}", .{ch.id});
}

/// O bloco da categoria da vez acaba em `fim` (o topo da próxima, ou o fim da lista).
fn fechaBloco(ctx: *d.Ctx, fim: f32) void {
    if (bloco_id == 0) return;
    const a = arraste orelse return;
    defer bloco_id = 0;
    if (bloco_id == a.id or !em(ctx, bloco_topo, fim)) return;
    if (ctx.mouse.y < bloco_meio) {
        alvo = .{ .antes = bloco_id };
        linha = .{ .x = bloco_x, .y = bloco_topo + 2, .w = bloco_w };
    } else {
        alvo = .{ .depois = bloco_id };
        linha = .{ .x = bloco_x, .y = fim - 2, .w = bloco_w };
    }
}

/// Dentro da região da lista, depois das linhas: fecha o último bloco, desenha a linha
/// e rola sozinho com o mouse perto da borda.
pub fn fimDaLista(ctx: *d.Ctx, dl: *c.ImDrawList, y: f32, region: d.Rect) void {
    const a = arraste orelse return;
    if (!a.active) return;
    fechaBloco(ctx, y);
    // Fora da lista (em cima do nome do servidor, do painel de baixo): não cai em nada.
    if (!region.contains(ctx.mouse.x, ctx.mouse.y)) {
        alvo = null;
        linha = null;
    }
    if (alvo) |al| {
        if (planoDe(ctx, a, al) == null) {
            alvo = null;
            linha = null;
        }
    }
    if (linha) |l| {
        const accent = ctx.col(.accent);
        d.rect(dl, .{ .x = l.x, .y = l.y - 1, .w = l.w, .h = 2 }, accent, 1);
        d.circle(dl, l.x + 2, l.y, 3.5, accent);
        qa.mark(.{ .x = l.x, .y = l.y - 3, .w = l.w, .h = 6 }, "channel-drop-line", .{});
    }
    // Perto da borda de cima ou de baixo, a lista anda (e o quadro seguinte vem logo).
    const borda: f32 = 28;
    const passo: f32 = 10;
    if (ctx.mouse.x >= region.x and ctx.mouse.x <= region.right()) {
        if (ctx.mouse.y < region.y + borda and ctx.mouse.y > region.y - borda) {
            c.ImGui_SetScrollY(@max(c.ImGui_GetScrollY() - passo, 0));
            anim.active = true;
        } else if (ctx.mouse.y > region.bottom() - borda and ctx.mouse.y < region.bottom() + borda) {
            c.ImGui_SetScrollY(@min(c.ImGui_GetScrollY() + passo, c.ImGui_GetScrollMaxY()));
            anim.active = true;
        }
    }
}

/// Depois das linhas: soltou com um lugar válido, o canal vai para lá. Enquanto arrasta, o
/// nome dele segue o mouse, com para onde vai.
pub fn endList(ctx: *d.Ctx) void {
    const a = arraste orelse return;
    if (!a.active) return;
    if (!c.ImGui_IsMouseDown(0)) {
        arraste = null;
        if (alvo) |al| soltar(ctx, a, al);
        return;
    }
    c.ImGui_SetMouseCursor(c.ImGuiMouseCursor_Hand);
    fantasma(ctx, a);
}

fn fantasma(ctx: *d.Ctx, a: Arraste) void {
    const cs = ctx.store.channel(a.id) orelse return;
    const fg = ctx.fg;
    const font = ctx.ui.get(.semibold);
    const small = ctx.ui.get(.regular);
    var nb: [120]u8 = undefined;
    const nome = nomeCanal(&nb, &cs.info);
    const hint = if (alvo == null)
        (if (a.categoria) i18n.tr("Solte acima ou abaixo de outra categoria", "Drop above or below another category") else i18n.tr("Solte entre os canais", "Drop between the channels"))
    else
        i18n.tr("Soltar aqui", "Drop here");
    const tw = @max(d.width(font, 14, nome), d.width(small, 12, hint));
    const r: d.Rect = .{ .x = ctx.mouse.x + 14, .y = ctx.mouse.y + 8, .w = tw + 24, .h = 44 };
    d.shadow(fg, r, 10, 10, ctx.col(.shadow).alpha(0.8));
    d.rect(fg, r, ctx.col(.elevated), 10);
    d.border(fg, r, if (alvo != null) ctx.col(.accent) else ctx.col(.border), 10, 1);
    d.text(fg, font, 14, r.x + 12, r.y + 5, ctx.col(.text), nome);
    d.text(fg, small, 12, r.x + 12, r.y + 24, if (alvo != null) ctx.col(.accent) else ctx.col(.muted), hint);
    qa.markTop(r, "channel-drag", .{});
}

fn nomeCanal(buf: []u8, ch: *const types.Channel) []const u8 {
    const pre: []const u8 = if (ch.kind == .text or ch.kind == .forum) "#" else "";
    return std.fmt.bufPrint(buf, "{s}{s}", .{ pre, d.utf8Prefix(ch.name, 80) }) catch ch.name;
}

// --- O plano e o pedido -------------------------------------------------------------------

/// Os canais do servidor na ordem da tela (a do Store é a do Discord).
fn listaDe(store: *const Store, gid: Id, buf: []ordem.Canal) []ordem.Canal {
    var n: usize = 0;
    for (store.channelsOf(gid)) |id| {
        if (n == buf.len) break;
        const cs = store.channel(id) orelse continue;
        // O escondido (core/canal_oculto.zig) não é nosso para mover.
        if (cs.info.hidden) continue;
        buf[n] = .{ .id = id, .parent = cs.info.parent orelse 0, .kind = cs.info.kind, .pos = cs.info.position };
        n += 1;
    }
    return buf[0..n];
}

var lista_buf: [512]ordem.Canal = undefined;
var plano_buf: [512]ordem.Mudanca = undefined;

fn planoDe(ctx: *d.Ctx, a: Arraste, al: ordem.Alvo) ?[]ordem.Mudanca {
    return ordem.mover(listaDe(ctx.store, a.guild, &lista_buf), a.id, al, &plano_buf);
}

/// As permissões do canal são as da categoria dele (ou não tem categoria e nem exceções)?
pub fn sincronizadoAgora(store: *const Store, ch: *const types.Channel) ?bool {
    const p = ch.parent orelse return null;
    const cat = store.channel(p) orelse return null;
    return ordem.sincronizado(ch.overwrites, cat.info.overwrites);
}

fn soltar(ctx: *d.Ctx, a: Arraste, al: ordem.Alvo) void {
    const plano = planoDe(ctx, a, al) orelse return;
    const m = plano[0];
    if (m.muda_pai and m.pai != 0) {
        const cs = ctx.store.channel(a.id) orelse return;
        const cat = ctx.store.channel(m.pai) orelse return;
        // Já tem as permissões da categoria nova: sincroniza sem perguntar.
        if (!ordem.sincronizado(cs.info.overwrites, cat.info.overwrites)) return abrir(ctx, a.id, m.pai, al);
        plano[0].sincronizar = true;
    }
    enviar(ctx, a.guild, plano);
}

fn enviar(ctx: *d.Ctx, gid: Id, plano: []const ordem.Mudanca) void {
    const lista = ca.dupe(ordem.Mudanca, plano) catch return;
    ctx.act(.{ .servidor = .{ .mover_canais = .{ .req = ui.novoReq(), .guild = gid, .lista = lista } } });
}

// --- "Mover para a categoria…" ---------------------------------------------------------

/// O destino escolhido na janela (0 = sem categoria) e, vindo de um arraste, onde ele caiu.
var destino: Id = 0;
var alvo_arraste: ?ordem.Alvo = null;
var sincronizar = true;

/// Abre a janela para mover `ch`. `pai`: o destino já escolhido (arraste), ou null para
/// escolher (menu). `al`: onde o arraste soltou.
fn abrir(ctx: *d.Ctx, ch: Id, pai: ?Id, al: ?ordem.Alvo) void {
    const cs = ctx.store.channel(ch) orelse return;
    destino = pai orelse (cs.info.parent orelse 0);
    alvo_arraste = al;
    // Como estava: sincronizado com a categoria de antes (ou sem exceção nenhuma) segue
    // sincronizado; com permissões próprias, fica com elas.
    sincronizar = cs.info.overwrites.len == 0 or (sincronizadoAgora(ctx.store, &cs.info) orelse false);
    dialogos.abrir(ctx, .mover_canal, ch);
}

/// Pelo menu do canal.
pub fn abrirMenu(ctx: *d.Ctx, ch: Id) void {
    abrir(ctx, ch, null, null);
}

/// O canal pode ir para outra categoria pelo menu: não é categoria nem thread, temos
/// "Gerenciar canais" e existe para onde ir.
pub fn podeMover(ctx: *d.Ctx, ch: *const types.Channel) bool {
    if (ch.kind == .category or ch.thread != null or ch.guild == 0 or !pode(ctx, ch.guild)) return false;
    if (ch.parent != null) return true;
    for (ctx.store.channelsOf(ch.guild)) |id| if (ctx.store.channel(id)) |cs| if (cs.info.kind == .category and !cs.info.hidden) return true;
    return false;
}

pub fn dialogo(ctx: *d.Ctx, id: Id) void {
    const cs = ctx.store.channel(id) orelse return popup.close(ctx);
    const ch = &cs.info;
    if (!pode(ctx, ch.guild)) return popup.close(ctx);
    var cats: [128]Id = undefined;
    var n: usize = 0;
    for (ctx.store.channelsOf(ch.guild)) |cid| if (ctx.store.channel(cid)) |ccs| if (ccs.info.kind == .category and !ccs.info.hidden and n < cats.len) {
        cats[n] = cid;
        n += 1;
    };
    const linhas: usize = n + 1;
    const lista_h: f32 = @as(f32, @floatFromInt(@min(linhas, 7))) * 36;
    const r = forum.dialogRect(ctx, 460, 236 + lista_h + 70);
    const dl = popup.beginWindow("##sv-dialogo", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "sv-dlg-mover", .{});
    var nb: [120]u8 = undefined;
    var tb: [200]u8 = undefined;
    const titulo = i18n.fmt(&tb, "Mover {s}", "Move {s}", .{nomeCanal(&nb, ch)});
    var y = dialogos.titulo(ctx, dl, r, titulo, i18n.tr("Escolha a categoria. O canal vai para o fim dela.", "Pick the category. The channel goes to the end of it."));
    const x = r.x + 20;
    const iw = r.w - 40;
    // A lista: "Sem categoria" e as categorias, na ordem da lista de canais.
    const lr: d.Rect = .{ .x = x - 4, .y = y, .w = iw + 8, .h = lista_h };
    const ldl = d.beginRegion(ctx, "##sv-mover-lista", lr, 0);
    ctx.dl = ldl;
    var ly = c.ImGui_GetCursorScreenPos().y;
    for (0..linhas) |i| {
        const cid: Id = if (i == 0) 0 else cats[i - 1];
        const rr: d.Rect = .{ .x = x, .y = ly, .w = iw, .h = 32 };
        ly += 36;
        const hb = d.hit(ctx, 0x5a40 + i, rr);
        const nome: []const u8 = if (cid == 0) i18n.tr("Sem categoria", "No category") else if (ctx.store.channel(cid)) |ccs| ccs.info.name else "?";
        qa.mark(rr, "sv-mover-para:{d}", .{cid});
        if (hb.clicked) destino = cid;
        const sel = destino == cid;
        d.rect(ldl, rr, if (sel) ctx.col(.selected) else if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).alpha(0.5), ctx.th.radius);
        const cx = rr.x + 18;
        const cy = rr.y + rr.h / 2;
        c.ImDrawList_AddCircleEx(ldl, d.v(cx, cy), 7, (if (sel) ctx.col(.accent) else ctx.col(.muted)).u(), 0, 2, 0);
        if (sel) d.circle(ldl, cx, cy, 4, ctx.col(.accent));
        if (cid != 0) icons.chevron(ldl, rr.x + 38, cy, ctx.col(.faint).u(), 1);
        const atual = (ch.parent orelse 0) == cid;
        var sb: [160]u8 = undefined;
        const t = if (atual) i18n.fmt(&sb, "{s} (agora)", "{s} (current)", .{d.utf8Prefix(nome, 80)}) else nome;
        _ = d.textClipped(ldl, ctx.ui.get(if (sel) .semibold else .medium), 14, rr.x + 50, d.centerY(rr, 14), ctx.col(.text), t, rr.w - 60);
    }
    d.endRegion(ctx, ly, lr.x);
    ctx.dl = dl;
    y = lr.bottom() + 14;
    // Sincronizar: só indo para uma categoria que não é a de agora.
    const troca = destino != (ch.parent orelse 0);
    const sync_on = troca and destino != 0;
    const sr: d.Rect = .{ .x = x, .y = y, .w = iw, .h = 50 };
    const sh = d.hit(ctx, 0x5a3f, sr);
    if (sync_on) qa.mark(sr, "toggle:Sincronizar permissões com a categoria", .{}) else qa.mark(sr, "toggle-off:Sincronizar permissões com a categoria", .{});
    if (sh.clicked and sync_on) sincronizar = !sincronizar;
    const fade: f32 = if (sync_on) 1 else 0.45;
    _ = d.textClipped(dl, ctx.ui.get(.medium), 15, sr.x, sr.y + 2, ctx.col(.text).alpha(fade), i18n.tr("Sincronizar permissões com a categoria", "Sync permissions with the category"), iw - 60);
    const desc = if (sincronizar) i18n.tr("O canal fica com as permissões da categoria nova.", "The channel takes the new category's permissions.") else i18n.tr("O canal fica com as permissões que já tem.", "The channel keeps the permissions it has.");
    _ = d.textClipped(dl, ctx.ui.get(.regular), 12.5, sr.x, sr.y + 26, ctx.col(.muted).alpha(fade), desc, iw - 60);
    ui.chave(ctx, dl, .{ .x = sr.right() - 44, .y = sr.y + 4, .w = 40, .h = 24 }, sincronizar and sync_on, fade, 0x5a3f);
    const ok_lbl = i18n.tr("Mover", "Move");
    switch (dialogos.rodape(ctx, dl, r, ok_lbl, .primario, troca, i18n.tr("Cancelar", "Cancel"))) {
        1 => {
            // Vindo de um arraste para o mesmo destino, cai onde foi solto; senão, no fim.
            const al: ordem.Alvo = if (alvo_arraste) |aa| (if (destinoDe(aa, ctx.store) == destino) aa else .{ .fim = destino }) else .{ .fim = destino };
            const plano = ordem.mover(listaDe(ctx.store, ch.guild, &lista_buf), id, al, &plano_buf) orelse return popup.close(ctx);
            if (plano[0].muda_pai and plano[0].pai != 0) plano[0].sincronizar = sincronizar;
            enviar(ctx, ch.guild, plano);
            popup.close(ctx);
        },
        2 => popup.close(ctx),
        else => {},
    }
}

/// A categoria onde um alvo de arraste cai.
fn destinoDe(al: ordem.Alvo, store: *const Store) Id {
    return switch (al) {
        .inicio, .fim => |p| p,
        .antes, .depois => |t| if (store.channel(t)) |cs| cs.info.parent orelse 0 else 0,
    };
}
