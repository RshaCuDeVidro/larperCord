//! Configurações → Minha conta → os enfeites do perfil, como no editor de perfil do
//! Discord: as cores do tema do perfil e o estilo do nome (Nitro), e a decoração, o efeito
//! e a plaquinha que a conta tem da loja. Cada um tem o seu Salvar (um PATCH só dele,
//! core/conta.zig) e a recusa do Discord (quase sempre "precisa do Nitro") aparece logo
//! embaixo, com o motivo dele. Ao lado (ou em cima, numa janela estreita), a prévia do
//! cartão como os outros vão ver, com o que está escolhido e ainda não foi salvo.
//!
//! Da loja só dá para escolher o que a conta tem (GET /users/@me/collectibles-purchases);
//! comprar é no app oficial. Sem a lista, aparece o que está em uso.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const profile = @import("profile.zig");
const enfeites = @import("enfeites.zig");
const w = @import("widgets.zig");
const types = @import("../core/types.zig");
const conta = @import("../core/conta.zig");
const pt = @import("../core/perfil_tema.zig");
const pastas = @import("../core/pastas.zig");
const Id = types.Id;

/// Ids dos cliques na página (0x5EA00..0x5EDFF: ninguém mais usa; a prévia usa 0x5EB01 e
/// 0x5EB02, os quadradinhos da loja 0x5EC00 em diante).
const id_base: usize = 0x5EA00;

/// As cores prontas do tema do perfil: escuras e claras, para os dois lados.
pub const paleta_tema = [_]u32{ 0x1e1f22, 0x1f3a4d, 0x3b2a5e, 0x5865f2, 0x3ba55c, 0x1abc9c, 0xf0b232, 0xe67e22, 0xed4245, 0xeb459e, 0x9b59b6, 0xffd27a, 0xffffff };

// --- Duas cores (o tema da conta e o do servidor) ----------------------------------------

/// Duas cores com o código de cada uma e qual delas a paleta muda.
pub const Duas = struct {
    cores: [2]u32 = .{ 0x5865f2, 0x9b59b6 },
    hex: [2][8]u8 = .{ @splat(0), @splat(0) },
    qual: u1 = 0,

    pub fn set(s: *Duas, cores: [2]u32) void {
        s.cores = cores;
        for (0..2) |i| {
            s.hex[i] = @splat(0);
            _ = std.fmt.bufPrint(&s.hex[i], "{X:0>6}", .{cores[i] & 0xFFFFFF}) catch {};
        }
    }
};

/// "Principal" e "Destaque": cada uma com a amostra (clicar escolhe qual a paleta muda) e
/// o código, e embaixo a paleta. `ids`: a base dos cliques; `tag`: para os ids das caixas
/// de texto e do QA. Devolve se mudou alguma cor.
pub fn duasCores(ctx: *d.Ctx, dl: *c.ImDrawList, ids: usize, x: f32, y: *f32, fw: f32, st: *Duas, comptime tag: []const u8) bool {
    const fam = ctx.ui;
    var mudou = false;
    const labels = [2][]const u8{ i18n.tr("Principal", "Primary"), i18n.tr("Destaque", "Accent") };
    const half = @min((fw - 12) / 2, 220);
    for (0..2) |i| {
        const bx = x + @as(f32, @floatFromInt(i)) * (half + 12);
        const box: d.Rect = .{ .x = bx, .y = y.*, .w = half, .h = 40 };
        const on = st.qual == i;
        d.rect(dl, box, ctx.col(.rail).alpha(if (on) 1 else 0.6), @max(ctx.th.radius, 4));
        if (on) d.border(dl, box, ctx.col(.accent), @max(ctx.th.radius, 4), 1.5);
        const sw: d.Rect = .{ .x = box.x + 8, .y = box.y + 8, .w = 24, .h = 24 };
        d.rect(dl, sw, d.Rgba.hex(st.cores[i]), 6);
        d.border(dl, sw, ctx.col(.border), 6, 1);
        const lr: d.Rect = .{ .x = box.x, .y = box.y, .w = 40 + d.width(fam.get(.semibold), 12.5, labels[i]), .h = box.h };
        const hb = d.hit(ctx, ids + i, lr);
        qa.mark(lr, tag ++ "-slot:{d}", .{i});
        if (hb.clicked) st.qual = @intCast(i);
        d.text(dl, fam.get(.semibold), 12.5, box.x + 40, box.y + 4, ctx.col(.muted), labels[i]);
        const hr: d.Rect = .{ .x = box.x + 52, .y = box.y + 18, .w = @max(box.w - 60, 70), .h = 20 };
        d.text(dl, fam.get(.medium), 13, box.x + 40, hr.y + 2, ctx.col(.faint), "#");
        const id_txt = if (i == 0) "##" ++ tag ++ "-hex0" else "##" ++ tag ++ "-hex1";
        c.ImGui_PushFontFloat(fam.get(.regular), 13);
        c.ImGui_SetCursorScreenPos(d.v(hr.x, hr.y));
        c.ImGui_SetNextItemWidth(hr.w);
        c.ImGui_PushStyleColor(c.ImGuiCol_FrameBg, 0);
        if (c.ImGui_InputTextWithHint(id_txt, "RRGGBB", &st.hex[i], 7, c.ImGuiInputTextFlags_CharsHexadecimal | c.ImGuiInputTextFlags_CharsUppercase)) {
            if (pastas.parseHex(std.mem.sliceTo(&st.hex[i], 0))) |v| {
                st.cores[i] = v;
                mudou = true;
            }
        }
        c.ImGui_PopStyleColor();
        c.ImGui_PopFont();
        qa.mark(hr, tag ++ "-hex:{d}", .{i});
    }
    y.* += 48;
    // A paleta muda a cor escolhida acima.
    const sw: f32 = 24;
    var sx = x;
    for (paleta_tema, 0..) |val, i| {
        if (sx + sw > x + fw) {
            sx = x;
            y.* += sw + 6;
        }
        const r: d.Rect = .{ .x = sx, .y = y.*, .w = sw, .h = sw };
        const h = d.hit(ctx, ids + 8 + i, r);
        qa.mark(r, tag ++ "-pal:{d}", .{i});
        d.circle(dl, sx + sw / 2, y.* + sw / 2, 9, d.Rgba.hex(val));
        if (val == 0xffffff or val == 0x1e1f22) c.ImDrawList_AddCircleEx(dl, d.v(sx + sw / 2, y.* + sw / 2), 9, ctx.col(.border).u(), 0, 1, 0);
        const sel = st.cores[st.qual] == val;
        if (sel or h.hovered) c.ImDrawList_AddCircleEx(dl, d.v(sx + sw / 2, y.* + sw / 2), 12, (if (sel) ctx.col(.text) else ctx.col(.muted)).u(), 0, 1.5, 0);
        if (h.clicked) {
            var cs = st.cores;
            cs[st.qual] = val;
            st.set(cs);
            mudou = true;
        }
        sx += sw + 6;
    }
    y.* += sw + 12;
    return mudou;
}

/// Botão do tamanho do texto (`primary` na cor de destaque); desligado, apagado e sem
/// clique. Devolve a largura e o clique.
fn botao(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, x: f32, y: f32, caption: []const u8, on: bool, primary: bool, comptime mark: []const u8) struct { w: f32, clicked: bool } {
    const fam = ctx.ui;
    const r: d.Rect = .{ .x = x, .y = y, .w = d.width(fam.get(.semibold), 13.5, caption) + 28, .h = 32 };
    const hb = d.hit(ctx, id, r);
    qa.mark(r, mark, .{});
    const base = if (primary) ctx.col(.accent) else ctx.col(.hover);
    d.rect(dl, r, if (!on) ctx.col(.hover).alpha(0.5) else if (hb.hovered) base.mix(if (primary) d.Rgba.black else ctx.col(.text), 0.12) else base, ctx.th.radius);
    const tc = if (!on) ctx.col(.faint) else if (primary) ctx.col(.accent_text) else ctx.col(.text);
    d.text(dl, fam.get(.semibold), 13.5, r.x + 14, d.centerY(r, 13.5), tc, caption);
    return .{ .w = r.w, .clicked = on and hb.clicked };
}

/// O título de uma parte, com a etiqueta "Nitro" quando o Discord pede.
fn titulo(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, t: []const u8, nitro: bool) void {
    var up: [80]u8 = undefined;
    const s = d.upper(&up, t);
    d.text(dl, ctx.ui.get(.bold), 12, x, y, ctx.col(.muted), s);
    if (!nitro) return;
    const tx = x + d.width(ctx.ui.get(.bold), 12, s) + 8;
    const r: d.Rect = .{ .x = tx, .y = y - 1, .w = d.width(ctx.ui.get(.bold), 10.5, "NITRO") + 10, .h = 16 };
    d.rect(dl, r, d.Rgba.hex(0xeb459e).mix(d.Rgba.hex(0x5865f2), 0.4), 8);
    d.text(dl, ctx.ui.get(.bold), 10.5, r.x + 5, d.centerY(r, 10.5), d.Rgba.white, "NITRO");
}

/// O último "não" do Discord a este enfeite, com o motivo dele.
pub fn recusa(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: *f32, fw: f32, what: conta.Enfeite, guild: Id) void {
    const why = ctx.st.conta.refused.aboutEnfeite(what, guild) orelse return;
    var wb: [256]u8 = undefined;
    const line = i18n.fmt(&wb, "O Discord recusou: {s}", "Discord refused: {s}", .{why});
    y.* += inbox.wrapText(dl, ctx.ui.get(.medium), 13, x, y.*, fw, line, 4, ctx.col(.danger)) + 10;
}

// --- Estado das caixas ---------------------------------------------------------------

/// O que está escolhido para a decoração, o efeito e a plaquinha: o que está em uso
/// (`atual`), nenhum, ou um item da loja.
const Escolha = union(enum) { atual, nenhum, item: Id };

var semeado: Id = 0;
var tema: Duas = .{};
/// A caixa tem um tema (false = "sem tema", na prévia também) e se a pessoa mexeu.
var tema_ligado = false;
var tema_mexeu = false;
var tema_visto: ?[2]u32 = null;
var tema_semeado = false;

var est: conta.Estilo = .{ .fonte = 11, .efeito = 2, .cores = .{ 0x5865f2, 0xeb459e }, .n_cores = 2 };
var est_hex: [2][8]u8 = .{ @splat(0), @splat(0) };
var est_ligado = false;
var est_mexeu = false;
var est_visto: u64 = 0;

var deco: Escolha = .atual;
var efeito_esc: Escolha = .atual;
var plaq: Escolha = .atual;
/// Esperando a resposta deste enfeite: deu certo, a escolha volta a "o que está em uso".
var esperando: ?conta.Enfeite = null;

fn estiloHash(e: ?*const types.Enfeites) u64 {
    const x = e orelse return 1;
    var h = std.hash.Wyhash.init(0);
    h.update(std.mem.asBytes(&x.fonte));
    h.update(std.mem.asBytes(&x.efeito));
    h.update(std.mem.sliceAsBytes(x.estilo()));
    return h.final() | 2;
}

fn estHex() void {
    for (0..2) |i| {
        est_hex[i] = @splat(0);
        _ = std.fmt.bufPrint(&est_hex[i], "{X:0>6}", .{est.cores[i] & 0xFFFFFF}) catch {};
    }
}

/// O que está nas caixas segue o que está salvo, enquanto a pessoa não mexe.
fn semear(ctx: *d.Ctx) void {
    const me = ctx.store.me;
    if (semeado != me) {
        semeado = me;
        tema_mexeu = false;
        tema_semeado = false;
        est_mexeu = false;
        est_visto = 0;
        deco = .atual;
        efeito_esc = .atual;
        plaq = .atual;
        esperando = null;
    }
    const pf = ctx.store.profile(me, 0);
    if (pf) |p| if (!tema_semeado or !std.meta.eql(p.tema, tema_visto)) {
        if (!tema_mexeu) {
            tema_ligado = p.tema != null;
            tema.set(p.tema orelse .{ 0x5865f2, 0x9b59b6 });
        }
        tema_visto = p.tema;
        tema_semeado = true;
    };
    const e = enfeites.estilo(ctx.store.user(me));
    const h = estiloHash(e);
    if (h != est_visto) {
        if (!est_mexeu) {
            est_ligado = e != null;
            if (e) |x| {
                est = .{ .fonte = x.fonte, .efeito = std.math.clamp(x.efeito, 1, 8), .n_cores = @min(x.n_cores, 2) };
                for (x.estilo()[0..est.n_cores], 0..) |cv, i| est.cores[i] = cv;
                if (est.n_cores == 1) est.cores[1] = est.cores[0];
            }
            estHex();
        }
        est_visto = h;
    }
    // Deu certo: a escolha vira o que está em uso.
    const cs = &ctx.st.conta;
    if (esperando) |what| if (!cs.enfeite_busy) {
        esperando = null;
        if (cs.refused.aboutEnfeite(what, 0) == null) switch (what) {
            .tema => tema_mexeu = false,
            .estilo => est_mexeu = false,
            .decoracao => deco = .atual,
            .efeito => efeito_esc = .atual,
            .plaquinha => plaq = .atual,
        };
    };
}

/// O item da loja `sku` do tipo `tipo` que a conta tem.
fn item(ctx: *const d.Ctx, tipo: types.Colecionavel.Tipo, sku: Id) ?types.Colecionavel {
    const list = ctx.store.colecionaveis orelse return null;
    for (list) |x| if (x.tipo == tipo and x.sku == sku) return x;
    return null;
}

/// O item em uso, achado pelo `asset` (a decoração e a plaquinha não dizem o SKU).
fn itemPorAsset(ctx: *const d.Ctx, tipo: types.Colecionavel.Tipo, asset: []const u8) ?types.Colecionavel {
    if (asset.len == 0) return null;
    const list = ctx.store.colecionaveis orelse return null;
    for (list) |x| if (x.tipo == tipo and std.mem.eql(u8, x.asset, asset)) return x;
    return null;
}

// --- A página ------------------------------------------------------------------------

/// O que está nas caixas de Minha conta (o nome, os pronomes, o "sobre mim" e a cor do
/// banner), para a prévia.
pub const Rascunho = struct { nome: []const u8, pronomes: []const u8, bio: []const u8, accent: u32 };

/// A prévia e as partes dos enfeites. `y0`: onde a parte do perfil começou (a prévia vai
/// ao lado dela, se couber); `wd`: a largura da página.
pub fn secao(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: *f32, fw: f32, wd: f32, y0: f32, rs: Rascunho) void {
    const me = ctx.store.me;
    const u = ctx.store.user(me) orelse return;
    semear(ctx);
    // A lista do que a conta tem: pedida uma vez quando a página abre.
    ctx.act(.{ .want_colecionaveis = false });
    const pf = ctx.store.profile(me, 0);

    // A prévia: o nome com o estilo escolhido e a plaquinha escolhida, com a tag de verdade.
    var tmp: types.Enfeites = if (u.enfeites) |e| e.* else .{};
    if (!est_ligado) tmp.n_cores = 0 else {
        tmp.fonte = est.fonte;
        tmp.efeito = est.efeito;
        tmp.n_cores = est.n_cores;
        tmp.cores = .{ est.cores[0], est.cores[1], 0, 0 };
    }
    switch (plaq) {
        .atual => {},
        .nenhum => tmp.plaquinha = "",
        .item => |sku| if (item(ctx, .plaquinha, sku)) |it| {
            tmp.plaquinha = it.asset;
            tmp.paleta = it.paleta;
        },
    }
    const deco_prev: ?[]const u8 = switch (deco) {
        .atual => null,
        .nenhum => "",
        .item => |sku| if (item(ctx, .decoracao, sku)) |it| it.asset else null,
    };
    const fx_prev: Id = switch (efeito_esc) {
        .atual => if (pf) |p| p.efeito else 0,
        .nenhum => 0,
        .item => |sku| sku,
    };
    const prev: profile.Previa = .{
        .nome = rs.nome,
        .pronomes = rs.pronomes,
        .bio = rs.bio,
        .accent = rs.accent,
        .tema = if (tema_ligado) tema.cores else null,
        .enfeites = &tmp,
        .deco = deco_prev,
        .efeito = fx_prev,
    };
    const lado = wd >= fw + 32 + 240;
    // Ao lado: desenhada no fim, quando já se sabe até onde a parte do perfil vai.
    defer if (lado) {
        const px = x + fw + 32;
        const pw = @min(wd - fw - 32, 340);
        const ch = profile.previaAltura(ctx, pw, prev);
        const bloco = 22 + ch + (if (tmp.plaquinha.len > 0) @as(f32, 14 + 42) else 0);
        // Fica à vista enquanto a página rola pelas partes do perfil, como no Discord.
        const topo = c.ImDrawList_GetClipRectMin(dl).y + 16;
        var py = @max(y0 + 8, @min(topo, y.* - bloco - 8));
        titulo(ctx, dl, px, py, i18n.tr("Prévia", "Preview"), false);
        py += 22;
        py += profile.previa(ctx, dl, px, py, pw, prev) + 14;
        if (tmp.plaquinha.len > 0) _ = profile.previaLinha(ctx, dl, px, py, pw, &tmp, deco_prev, rs.nome);
    };

    var yy = y.*;
    if (!lado) {
        titulo(ctx, dl, x, yy + 8, i18n.tr("Prévia", "Preview"), false);
        yy += 30;
        yy += profile.previa(ctx, dl, x, yy, @min(fw, 340), prev) + 18;
    }
    const cs = &ctx.st.conta;
    const busy = cs.enfeite_busy;

    // As cores do tema do perfil.
    titulo(ctx, dl, x, yy + 8, i18n.tr("Cores do perfil", "Profile Theme"), true);
    yy += 30;
    yy += inbox.wrapText(dl, ctx.ui.get(.regular), 12.5, x, yy, fw, i18n.tr("Duas cores que pintam o seu cartão de perfil, de cima para baixo.", "Two colors that paint your profile card, top to bottom."), 2, ctx.col(.faint)) + 8;
    if (duasCores(ctx, dl, id_base, x, &yy, fw, &tema, "pe-tema")) {
        tema_ligado = true;
        tema_mexeu = true;
    }
    {
        const salvo = if (pf) |p| p.tema else null;
        const mudou = tema_ligado and !std.meta.eql(salvo, @as(?[2]u32, tema.cores));
        const going = busy and cs.enfeite_going == .tema;
        var bx = x;
        const b1 = botao(ctx, dl, id_base + 32, bx, yy, if (going) i18n.tr("Salvando…", "Saving…") else i18n.tr("Salvar cores", "Save Colors"), mudou and !busy and pf != null, true, "pe-tema-salvar");
        if (b1.clicked) {
            ctx.act(.{ .conta = .{ .tema = .{ .cores = tema.cores } } });
            esperando = .tema;
        }
        bx += b1.w + 10;
        if (salvo != null) {
            const b2 = botao(ctx, dl, id_base + 33, bx, yy, i18n.tr("Tirar cores", "Remove Colors"), !busy, false, "pe-tema-tirar");
            if (b2.clicked) {
                tema_ligado = false;
                tema_mexeu = true;
                ctx.act(.{ .conta = .{ .tema = .{ .cores = null } } });
                esperando = .tema;
            }
        } else if (tema_ligado and tema_mexeu) {
            // Ainda não salvo: dá para voltar ao "sem tema" sem ir ao Discord.
            const b2 = botao(ctx, dl, id_base + 34, bx, yy, i18n.tr("Desfazer", "Undo"), true, false, "pe-tema-desfazer");
            if (b2.clicked) {
                tema_ligado = false;
                tema_mexeu = false;
            }
        }
        yy += 42;
    }
    recusa(ctx, dl, x, &yy, fw, .tema, 0);

    // O estilo do nome.
    titulo(ctx, dl, x, yy + 8, i18n.tr("Estilo do nome", "Display Name Style"), true);
    yy += 30;
    estiloEditor(ctx, dl, x, &yy, fw, u);
    {
        const salvo = enfeites.estilo(u);
        const igual = if (salvo) |s| s.fonte == est.fonte and s.efeito == est.efeito and std.mem.eql(u32, s.estilo()[0..@min(s.n_cores, 2)], est.slice()) else false;
        const going = busy and cs.enfeite_going == .estilo;
        var bx = x;
        const b1 = botao(ctx, dl, id_base + 0x70, bx, yy, if (going) i18n.tr("Salvando…", "Saving…") else i18n.tr("Salvar estilo", "Save Style"), est_ligado and !igual and !busy, true, "pe-estilo-salvar");
        if (b1.clicked) {
            ctx.act(.{ .conta = .{ .estilo = est } });
            esperando = .estilo;
        }
        bx += b1.w + 10;
        if (salvo != null) {
            const b2 = botao(ctx, dl, id_base + 0x71, bx, yy, i18n.tr("Tirar estilo", "Remove Style"), !busy, false, "pe-estilo-tirar");
            if (b2.clicked) {
                est_ligado = false;
                est_mexeu = true;
                ctx.act(.{ .conta = .{ .estilo = null } });
                esperando = .estilo;
            }
        }
        yy += 42;
    }
    recusa(ctx, dl, x, &yy, fw, .estilo, 0);

    // O que a conta tem da loja.
    titulo(ctx, dl, x, yy + 8, i18n.tr("Da loja", "From the Shop"), false);
    yy += 30;
    if (ctx.store.colecionaveis == null) {
        if (ctx.store.colecionaveis_falhou) {
            yy += inbox.wrapText(dl, ctx.ui.get(.regular), 12.5, x, yy, fw, i18n.tr("Não deu para ver o que a conta tem da loja.", "Couldn't load what your account owns from the Shop."), 2, ctx.col(.danger)) + 6;
            const b = botao(ctx, dl, id_base + 0x72, x, yy, i18n.tr("Tentar de novo", "Try Again"), true, false, "pe-loja-tentar");
            if (b.clicked) ctx.act(.{ .want_colecionaveis = true });
            yy += 42;
        } else {
            d.text(dl, ctx.ui.get(.regular), 12.5, x, yy, ctx.col(.faint), i18n.tr("carregando o que a conta tem…", "loading what your account owns…"));
            yy += 24;
        }
        // Sem a lista: o que está em uso.
        emUso(ctx, dl, x, &yy, fw, u, pf);
    } else {
        loja(ctx, dl, x, &yy, fw, u, pf, .decoracao);
        loja(ctx, dl, x, &yy, fw, u, pf, .efeito);
        loja(ctx, dl, x, &yy, fw, u, pf, .plaquinha);
        yy += inbox.wrapText(dl, ctx.ui.get(.regular), 12.5, x, yy, fw, i18n.tr("Para ter mais, a loja fica no app oficial. A decoração e o efeito pedem Nitro, a não ser os que vieram de graça.", "To get more, the Shop is in the official app. Decorations and effects need Nitro, except the free ones."), 3, ctx.col(.faint)) + 10;
    }
    y.* = yy + 8;
}

/// Sem a lista da loja: o que está em uso, sem escolher.
fn emUso(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: *f32, fw: f32, u: *const types.User, pf: ?types.Profile) void {
    const fam = ctx.ui;
    var nb: [3][96]u8 = undefined;
    const linhas = [_]struct { t: []const u8, v: []const u8 }{
        .{ .t = i18n.tr("Decoração", "Avatar Decoration"), .v = if (u.decoration != null) i18n.tr("em uso", "equipped") else i18n.tr("nenhuma", "none") },
        .{ .t = i18n.tr("Efeito do perfil", "Profile Effect"), .v = if (pf) |p| (if (p.efeito != 0) (if (ctx.store.efeito(p.efeito)) |ef| (if (ef.nome.len > 0) d.utf8Prefix(ef.nome, 64) else i18n.tr("em uso", "equipped")) else i18n.tr("em uso", "equipped")) else i18n.tr("nenhum", "none")) else "—" },
        .{ .t = i18n.tr("Plaquinha", "Nameplate"), .v = if (u.enfeites) |e| (if (e.plaquinha.len > 0) i18n.tr("em uso", "equipped") else i18n.tr("nenhuma", "none")) else i18n.tr("nenhuma", "none") },
    };
    for (linhas, 0..) |l, i| {
        const t = std.fmt.bufPrint(&nb[i], "{s}: {s}", .{ l.t, l.v }) catch l.t;
        _ = d.textClipped(dl, fam.get(.regular), 13.5, x, y.*, ctx.col(.text), t, fw);
        y.* += 22;
    }
    y.* += 6;
}

/// Os itens de um tipo que a conta tem, em quadradinhos (o primeiro é "Nenhum"); o
/// escolhido aparece na prévia, e Aplicar manda.
fn loja(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: *f32, fw: f32, u: *const types.User, pf: ?types.Profile, tipo: types.Colecionavel.Tipo) void {
    const fam = ctx.ui;
    const what: conta.Enfeite = switch (tipo) {
        .decoracao => .decoracao,
        .efeito => .efeito,
        .plaquinha => .plaquinha,
    };
    const esc: *Escolha = switch (tipo) {
        .decoracao => &deco,
        .efeito => &efeito_esc,
        .plaquinha => &plaq,
    };
    const nome = switch (tipo) {
        .decoracao => i18n.tr("Decoração", "Avatar Decoration"),
        .efeito => i18n.tr("Efeito do perfil", "Profile Effect"),
        .plaquinha => i18n.tr("Plaquinha", "Nameplate"),
    };
    d.text(dl, fam.get(.semibold), 13.5, x, y.*, ctx.col(.text), nome);
    y.* += 22;
    // O que está em uso agora (o SKU; null = nenhum, ou não está na lista).
    const em_uso: ?Id = switch (tipo) {
        .decoracao => if (itemPorAsset(ctx, .decoracao, u.decoration orelse "")) |it| it.sku else null,
        .efeito => if (pf) |p| (if (p.efeito != 0) p.efeito else null) else null,
        .plaquinha => if (u.enfeites) |e| (if (itemPorAsset(ctx, .plaquinha, e.plaquinha)) |it| it.sku else null) else null,
    };
    const tem_algum = switch (tipo) {
        .decoracao => u.decoration != null,
        .efeito => em_uso != null,
        .plaquinha => if (u.enfeites) |e| e.plaquinha.len > 0 else false,
    };
    const list = ctx.store.colecionaveis orelse &.{};
    const tile: f32 = if (tipo == .plaquinha) 112 else 64;
    const th: f32 = if (tipo == .plaquinha) 40 else 64;
    var tx = x;
    var n: usize = 0;
    // "Nenhum" e cada item do tipo.
    var i: usize = 0;
    while (i <= list.len) : (i += 1) {
        const it: ?types.Colecionavel = if (i == 0) null else list[i - 1];
        if (it) |x2| if (x2.tipo != tipo) continue;
        if (tx + tile > x + fw) {
            tx = x;
            y.* += th + 26;
        }
        const r: d.Rect = .{ .x = tx, .y = y.*, .w = tile, .h = th };
        const ord: usize = @as(usize, @intFromEnum(tipo)) * 0x80 + n;
        const hb = d.hit(ctx, id_base + 0x200 + ord, r);
        qa.mark(r, "pe-loja:{d}:{d}", .{ @intFromEnum(tipo), if (it) |x2| x2.sku else 0 });
        const escolhido = switch (esc.*) {
            .atual => if (it) |x2| (em_uso != null and em_uso.? == x2.sku) else !tem_algum,
            .nenhum => it == null,
            .item => |sku| if (it) |x2| x2.sku == sku else false,
        };
        d.rect(dl, r, ctx.col(.rail).mix(ctx.col(.text), if (hb.hovered) 0.04 else 0), 8);
        if (escolhido) d.border(dl, r, ctx.col(.accent), 8, 2) else d.border(dl, r, ctx.col(.border), 8, 1);
        if (it) |x2| miniatura(ctx, dl, r, u, x2) else {
            // "Nenhum": um círculo cortado.
            const cx = r.x + r.w / 2;
            const cy = r.y + r.h / 2;
            const rad = @min(r.w, r.h) * 0.22;
            c.ImDrawList_AddCircleEx(dl, d.v(cx, cy), rad, ctx.col(.faint).u(), 0, 2, 0);
            d.line(dl, cx - rad * 0.7, cy + rad * 0.7, cx + rad * 0.7, cy - rad * 0.7, ctx.col(.faint), 2);
        }
        const lbl = if (it) |x2| (if (x2.nome.len > 0) x2.nome else "?") else i18n.tr("Nenhum", "None");
        _ = d.textClipped(dl, fam.get(.regular), 11.5, r.x + 2, r.bottom() + 4, if (escolhido) ctx.col(.text) else ctx.col(.muted), lbl, r.w - 4);
        if (hb.hovered and it != null) d.tip(ctx, r, lbl, true);
        if (hb.clicked) esc.* = if (it) |x2| .{ .item = x2.sku } else .nenhum;
        tx += tile + 10;
        n += 1;
    }
    y.* += th + 26;
    if (n == 1) {
        y.* += inbox.wrapText(dl, fam.get(.regular), 12.5, x, y.*, fw, i18n.tr("A conta não tem nenhum desta categoria.", "Your account doesn't own any of these."), 2, ctx.col(.faint)) + 6;
    }
    // Aplicar: só quando a escolha é outra coisa que o que está em uso.
    const muda = switch (esc.*) {
        .atual => false,
        .nenhum => tem_algum,
        .item => |sku| em_uso == null or em_uso.? != sku,
    };
    const cs = &ctx.st.conta;
    const going = cs.enfeite_busy and cs.enfeite_going == what;
    const ids = id_base + 0x78 + @as(usize, @intFromEnum(tipo)) * 2;
    var bx = x;
    const b1 = botao(ctx, dl, ids, bx, y.*, if (going) i18n.tr("Salvando…", "Saving…") else i18n.tr("Aplicar", "Apply"), muda and !cs.enfeite_busy, true, "pe-loja-aplicar");
    if (b1.clicked) {
        const sku: ?Id = switch (esc.*) {
            .item => |s| s,
            else => null,
        };
        ctx.act(.{ .conta = .{ .colecionavel = .{ .what = what, .sku = sku } } });
        esperando = what;
    }
    bx += b1.w + 10;
    if (esc.* != .atual) {
        const b2 = botao(ctx, dl, ids + 1, bx, y.*, i18n.tr("Desfazer", "Undo"), true, false, "pe-loja-desfazer");
        if (b2.clicked) esc.* = .atual;
    }
    y.* += 42;
    recusa(ctx, dl, x, y, fw, what, 0);
}

/// A imagem de um item da loja no quadradinho: a decoração em volta da nossa foto, a
/// miniatura do efeito ou a arte da plaquinha.
fn miniatura(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, u: *const types.User, it: types.Colecionavel) void {
    const scale = ctx.io.*.DisplayFramebufferScale.x;
    switch (it.tipo) {
        .decoracao => w.avatarAt(ctx, dl, 0, r.x + r.w / 2, r.y + r.h / 2, r.h * 0.62, u.id, .circle, null, 1, .{ .deco = it.asset, .animate = false }),
        .efeito => if (it.asset.len > 0) switch (ctx.images.getStill(it.asset, r.w * scale, r.h * 2 * scale)) {
            .ready => |t| {
                // A parte de cima da tela do efeito, onde ele mais aparece.
                const iw: f32 = @floatFromInt(t.w);
                const ih: f32 = @floatFromInt(t.h);
                const vh = @min(1.0, r.h / r.w * iw / ih);
                d.rect(dl, r.inset(2, 2), ctx.col(.overlay), 6);
                c.ImDrawList_AddImageRounded(dl, t.ref, d.v(r.x + 2, r.y + 2), d.v(r.right() - 2, r.bottom() - 2), d.v(0, 0), d.v(1, vh), d.Rgba.white.col(1), 6, 0);
            },
            else => {},
        },
        .plaquinha => {
            var ub: [256]u8 = undefined;
            const url = enfeites.plaquinhaUrl(&ub, it.asset, false);
            if (pt.corDaPaleta(@enumFromInt(it.paleta), ctx.col(.sidebar).luminance() < 0.3)) |rgb| d.rect(dl, r.inset(2, 2), d.Rgba.hex(rgb).alpha(0.35), 6);
            switch (ctx.images.getStill(url, r.w * scale, r.h * scale)) {
                .ready => |t| c.ImDrawList_AddImageRounded(dl, t.ref, d.v(r.x + 2, r.y + 2), d.v(r.right() - 2, r.bottom() - 2), d.v(0, 0), d.v(1, 1), d.Rgba.white.col(1), 6, 0),
                else => {},
            }
        },
    }
}

/// A fonte, o efeito e as cores do nome.
fn estiloEditor(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: *f32, fw: f32, u: *const types.User) void {
    const fam = ctx.ui;
    // Um usuário só para desenhar o nome de cada fonte com a fonte dela.
    var amostra = u.*;
    var e: types.Enfeites = .{ .n_cores = 1, .cores = .{ 0, 0, 0, 0 } };
    amostra.enfeites = &e;
    d.text(dl, fam.get(.semibold), 12.5, x, y.*, ctx.col(.muted), i18n.tr("Fonte", "Font"));
    y.* += 20;
    var tx = x;
    for (pt.fontes_na_ordem, 0..) |f, i| {
        e.fonte = @intFromEnum(f);
        const label = nomeDaFonte(f);
        const font = enfeites.fonte(ctx, &amostra, fam.get(.semibold));
        const cw = d.width(font, 14, label) + 22;
        if (tx + cw > x + fw) {
            tx = x;
            y.* += 34;
        }
        const r: d.Rect = .{ .x = tx, .y = y.*, .w = cw, .h = 28 };
        const hb = d.hit(ctx, id_base + 0x40 + i, r);
        qa.mark(r, "pe-fonte:{d}", .{@intFromEnum(f)});
        const on = est_ligado and est.fonte == @intFromEnum(f);
        d.rect(dl, r, if (on) ctx.col(.accent).alpha(0.22) else ctx.col(.rail).mix(ctx.col(.text), if (hb.hovered) 0.05 else 0), 14);
        if (on) d.border(dl, r, ctx.col(.accent), 14, 1.5);
        d.text(dl, font, 14, r.x + 11, d.centerY(r, 14), ctx.col(.text), label);
        if (hb.clicked) {
            est.fonte = @intFromEnum(f);
            est_ligado = true;
            est_mexeu = true;
        }
        tx += cw + 6;
    }
    y.* += 38;
    d.text(dl, fam.get(.semibold), 12.5, x, y.*, ctx.col(.muted), i18n.tr("Efeito", "Effect"));
    y.* += 20;
    tx = x;
    // Cada efeito escrito com ele mesmo, nas cores escolhidas.
    e.fonte = est.fonte;
    e.cores = .{ est.cores[0], est.cores[1], 0, 0 };
    for (std.enums.values(pt.EfeitoNome), 0..) |fx, i| {
        e.efeito = @intFromEnum(fx);
        e.n_cores = pt.coresDoEfeito(fx);
        const label = nomeDoEfeito(fx);
        const font = enfeites.fonte(ctx, &amostra, fam.get(.semibold));
        const cw = d.width(font, 14, label) + 24;
        if (tx + cw > x + fw) {
            tx = x;
            y.* += 34;
        }
        const r: d.Rect = .{ .x = tx, .y = y.*, .w = cw, .h = 28 };
        const hb = d.hit(ctx, id_base + 0x50 + i, r);
        qa.mark(r, "pe-efeito:{d}", .{@intFromEnum(fx)});
        const on = est_ligado and est.efeito == @intFromEnum(fx);
        d.rect(dl, r, if (on) ctx.col(.accent).alpha(0.22) else ctx.col(.rail).mix(ctx.col(.text), if (hb.hovered) 0.05 else 0), 14);
        if (on) d.border(dl, r, ctx.col(.accent), 14, 1.5);
        _ = enfeites.nome(ctx, dl, r.x + 12, d.centerY(r, 14), 14, label, &amostra, fam.get(.semibold), ctx.col(.text), .{ .fundo = ctx.col(.rail) });
        if (hb.clicked) {
            est.efeito = @intFromEnum(fx);
            est.n_cores = pt.coresDoEfeito(fx);
            est_ligado = true;
            est_mexeu = true;
        }
        tx += cw + 6;
    }
    y.* += 38;
    // As cores: uma ou duas, conforme o efeito.
    est.n_cores = pt.coresDoEfeito(pt.efeitoNome(est.efeito));
    d.text(dl, fam.get(.semibold), 12.5, x, y.*, ctx.col(.muted), if (est.n_cores == 2) i18n.tr("Cores", "Colors") else i18n.tr("Cor", "Color"));
    y.* += 20;
    for (0..est.n_cores) |i| {
        const bx = x + @as(f32, @floatFromInt(i)) * 150;
        const sw: d.Rect = .{ .x = bx, .y = y.*, .w = 26, .h = 26 };
        d.rect(dl, sw, d.Rgba.hex(est.cores[i]), 6);
        d.border(dl, sw, ctx.col(.border), 6, 1);
        const hr: d.Rect = .{ .x = bx + 34, .y = y.*, .w = 100, .h = 26 };
        d.text(dl, fam.get(.medium), 13, hr.x, d.centerY(hr, 13), ctx.col(.faint), "#");
        const id_txt = if (i == 0) "##pe-nome-hex0" else "##pe-nome-hex1";
        if (forum.textInput(ctx, dl, .{ .x = hr.x + 12, .y = hr.y, .w = hr.w - 12, .h = hr.h }, id_txt, "RRGGBB", est_hex[i][0..7], c.ImGuiInputTextFlags_CharsHexadecimal | c.ImGuiInputTextFlags_CharsUppercase)) {
            if (pastas.parseHex(std.mem.sliceTo(&est_hex[i], 0))) |v| {
                est.cores[i] = v;
                est_ligado = true;
                est_mexeu = true;
            }
        }
        qa.mark(hr, "pe-nome-hex:{d}", .{i});
    }
    y.* += 32;
    // A paleta muda a primeira cor (e, com duas, a segunda com o botão direito).
    var sx = x;
    for (paleta_tema, 0..) |val, i| {
        const r: d.Rect = .{ .x = sx, .y = y.*, .w = 24, .h = 24 };
        if (sx + 24 > x + fw) break;
        const h = d.hit(ctx, id_base + 0x60 + i, r);
        qa.mark(r, "pe-nome-pal:{d}", .{i});
        d.circle(dl, sx + 12, y.* + 12, 9, d.Rgba.hex(val));
        if (val == 0xffffff or val == 0x1e1f22) c.ImDrawList_AddCircleEx(dl, d.v(sx + 12, y.* + 12), 9, ctx.col(.border).u(), 0, 1, 0);
        if (h.hovered) c.ImDrawList_AddCircleEx(dl, d.v(sx + 12, y.* + 12), 12, ctx.col(.muted).u(), 0, 1.5, 0);
        if (h.clicked or h.right) {
            const k: usize = if (h.right and est.n_cores == 2) 1 else 0;
            est.cores[k] = val;
            estHex();
            est_ligado = true;
            est_mexeu = true;
        }
        if (h.hovered and est.n_cores == 2) d.tip(ctx, r, i18n.tr("Clique: a primeira cor. Botão direito: a segunda.", "Click: the first color. Right-click: the second."), true);
        sx += 30;
    }
    y.* += 34;
}

fn nomeDaFonte(f: pt.FonteNome) []const u8 {
    return switch (f) {
        .padrao => i18n.tr("Padrão", "Default"),
        .sakura => "Sakura",
        .jellybean => "Jellybean",
        .modern => "Modern",
        .medieval => "Medieval",
        .bit8 => "8Bit",
        .vampyre => "Vampyre",
        .tempo => "Tempo",
        .monkey_bars => "Monkey Bars",
        .mainframe => "Mainframe",
        .headbang => "Headbang",
        .journal => "Journal",
    };
}

fn nomeDoEfeito(fx: pt.EfeitoNome) []const u8 {
    return switch (fx) {
        .solido => i18n.tr("Sólido", "Solid"),
        .degrade => i18n.tr("Degradê", "Gradient"),
        .neon => "Neon",
        .toon => "Toon",
        .pop => "Pop",
        .brilho => i18n.tr("Brilho", "Glow"),
        .prisma => i18n.tr("Prisma", "Prism"),
        .gummy => "Gummy",
    };
}

// --- O tema do perfil de um servidor ----------------------------------------------------

var srv_guild: Id = 0;
var srv_tema: Duas = .{};
var srv_ligado = false;
var srv_mexeu = false;
var srv_visto: ?[2]u32 = null;
var srv_semeado = false;

/// "Editar perfil do servidor": as cores do perfil de lá (o Discord guarda à parte das da
/// conta, em PATCH /guilds/{id}/profile/@me), com Salvar e Tirar próprios e uma prévia
/// pequena das duas cores. `ids`: a base dos cliques da janela.
pub fn temaServidor(ctx: *d.Ctx, dl: *c.ImDrawList, gid: Id, ids: usize, x: f32, y: *f32, fw: f32) void {
    const me = ctx.store.me;
    const pf = ctx.store.profile(me, gid);
    const salvo: ?[2]u32 = if (pf) |p| (if (p.guild == gid) p.guild_tema else null) else null;
    if (srv_guild != gid) {
        srv_guild = gid;
        srv_mexeu = false;
        srv_semeado = false;
    }
    if (pf != null and (!srv_semeado or !std.meta.eql(salvo, srv_visto))) {
        if (!srv_mexeu) {
            srv_ligado = salvo != null;
            srv_tema.set(salvo orelse .{ 0x5865f2, 0x9b59b6 });
        }
        srv_visto = salvo;
        srv_semeado = true;
    }
    titulo(ctx, dl, x, y.* + 4, i18n.tr("Cores do perfil do servidor", "Server Profile Theme"), true);
    y.* += 26;
    if (duasCores(ctx, dl, ids, x, y, fw, &srv_tema, "ps-tema")) {
        srv_ligado = true;
        srv_mexeu = true;
    }
    // Uma faixa com o degradê como vai ficar (com o véu do Discord).
    if (srv_ligado) {
        const t = pt.de(srv_tema.cores);
        const r: d.Rect = .{ .x = x, .y = y.*, .w = @min(fw, 300), .h = 34 };
        c.ImDrawList_AddRectFilledMultiColor(dl, d.v(r.x, r.y), d.v(r.right(), r.bottom()), t.cima.u(), t.baixo.u(), t.baixo.u(), t.cima.u());
        d.border(dl, r, ctx.col(.border), 0, 1);
        d.text(dl, ctx.ui.get(.semibold), 13, r.x + 10, d.centerY(r, 13), t.texto, i18n.tr("Assim fica o seu cartão aqui", "This is how your card looks here"));
        qa.mark(r, "ps-tema-amostra", .{});
        y.* += 42;
    }
    const cs = &ctx.st.conta;
    const busy = cs.enfeite_busy;
    const going = busy and cs.enfeite_going == .tema;
    var bx = x;
    const mudou = srv_ligado and !std.meta.eql(salvo, @as(?[2]u32, srv_tema.cores));
    const b1 = botao(ctx, dl, ids + 40, bx, y.*, if (going) i18n.tr("Salvando…", "Saving…") else i18n.tr("Salvar cores", "Save Colors"), mudou and !busy and (pf != null or ctx.store.demo), true, "ps-tema-salvar");
    if (b1.clicked) {
        ctx.act(.{ .conta = .{ .tema = .{ .guild = gid, .cores = srv_tema.cores } } });
        srv_mexeu = false;
    }
    bx += b1.w + 10;
    if (salvo != null) {
        const b2 = botao(ctx, dl, ids + 41, bx, y.*, i18n.tr("Tirar cores", "Remove Colors"), !busy, false, "ps-tema-tirar");
        if (b2.clicked) {
            srv_ligado = false;
            srv_mexeu = false;
            ctx.act(.{ .conta = .{ .tema = .{ .guild = gid, .cores = null } } });
        }
    }
    y.* += 42;
    recusa(ctx, dl, x, y, fw, .tema, gid);
}
