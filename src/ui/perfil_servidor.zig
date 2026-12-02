//! "Editar perfil do servidor" (menu do servidor): como você aparece num servidor. O
//! apelido (só com a permissão de mudar apelido: sem ela o campo nem aparece), os
//! pronomes e a bio de lá, e a foto e o banner de lá (trocar e tirar). Tudo vai em
//! PATCH /guilds/{id}/members/@me (core/conta.zig `memberBody` e `Imagem`); a foto, o
//! banner e a bio o Discord só aceita de quem tem Nitro, e a recusa aparece aqui com o
//! motivo dele. O apelido novo aparece onde os nomes já são os do servidor
//! (store.nameIn). Enter no apelido salva, Esc fecha.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const popup = @import("popup.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const types = @import("../core/types.zig");
const conta = @import("../core/conta.zig");
const conta_menu = @import("conta_menu.zig");
const Id = types.Id;

var nick_buf: [conta.max_nick * 4 + 1]u8 = @splat(0);
var pronouns_buf: [conta.max_pronouns * 4 + 1]u8 = @splat(0);
var bio_buf: [conta.max_bio * 4 + 1]u8 = @splat(0);
/// De qual servidor são os textos nas caixas e se o perfil de lá (pronomes, bio) já veio.
var seeded_guild: Id = 0;
var seeded_profile = false;
/// A pessoa mexeu: o perfil que chegar não apaga o que ela escreveu.
var dirty = false;
/// Salvou e espera a resposta: deu certo, a janela fecha; deu errado, o motivo fica.
var waiting = false;

/// Ids dos cliques (0x7B00..0x7B0F: ninguém mais usa).
const id_base: usize = 0x7B00;

fn fill(buf: []u8, s: []const u8) void {
    @memset(buf, 0);
    const n = d.utf8Prefix(s, buf.len - 1).len;
    @memcpy(buf[0..n], s[0..n]);
}

fn chars(s: []const u8) usize {
    return std.unicode.utf8CountCodepoints(s) catch s.len;
}

/// Abre para o servidor `gid`, com o apelido que já se sabe; os pronomes e a bio de lá
/// chegam com o perfil.
pub fn open(ctx: *d.Ctx, gid: Id) void {
    seed(ctx, gid);
    ctx.st.popup = .{ .perfil_servidor = .{ .guild = gid } };
}

fn seed(ctx: *d.Ctx, gid: Id) void {
    seeded_guild = gid;
    seeded_profile = false;
    dirty = false;
    waiting = false;
    const nick = if (ctx.store.face(gid, ctx.store.me)) |f| f.nick orelse "" else "";
    fill(&nick_buf, nick);
    fill(&pronouns_buf, "");
    fill(&bio_buf, "");
}

/// Para o QA: o que está na caixa do apelido.
pub fn qaNick() []const u8 {
    return std.mem.sliceTo(&nick_buf, 0);
}

/// Rótulo em maiúsculas com o contador à direita (vermelho quando passa).
fn label(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, wd: f32, t: []const u8, text: []const u8, max: usize) bool {
    const fam = ctx.ui;
    var up: [64]u8 = undefined;
    d.text(dl, fam.get(.bold), 12, x, y, ctx.col(.muted), d.upper(&up, t));
    const n = chars(text);
    var cb: [24]u8 = undefined;
    const count = std.fmt.bufPrint(&cb, "{d}/{d}", .{ n, max }) catch "";
    d.text(dl, fam.get(.regular), 11.5, x + wd - d.width(fam.get(.regular), 11.5, count), y + 1, if (n > max) ctx.col(.danger) else ctx.col(.faint), count);
    return n <= max;
}

/// Botão do tamanho do texto; desligado fica apagado e sem clique.
fn button(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, x: f32, y: f32, text: []const u8, on: bool, comptime mark: []const u8) struct { w: f32, clicked: bool } {
    const fam = ctx.ui;
    const r: d.Rect = .{ .x = x, .y = y, .w = d.width(fam.get(.semibold), 13.5, text) + 28, .h = 32 };
    const hb = d.hit(ctx, id, r);
    qa.mark(r, mark, .{});
    d.rect(dl, r, if (!on) ctx.col(.hover).alpha(0.5) else if (hb.hovered) ctx.col(.hover).mix(ctx.col(.text), 0.12) else ctx.col(.hover), ctx.th.radius);
    d.text(dl, fam.get(.semibold), 13.5, r.x + 14, d.centerY(r, 13.5), if (on) ctx.col(.text) else ctx.col(.faint), text);
    return .{ .w = r.w, .clicked = on and hb.clicked };
}

pub fn draw(ctx: *d.Ctx, gid: Id) void {
    const g = ctx.store.guild(gid) orelse return popup.close(ctx);
    const me = ctx.store.me;
    const cs = &ctx.st.conta;
    // Voltou do recorte de outro servidor (ou abriu sem `open`): começa de novo.
    if (seeded_guild != gid) seed(ctx, gid);
    // O perfil de lá (pronomes, bio, banner): pedido uma vez.
    ctx.act(.{ .want_profile = .{ .user = me, .guild = gid } });
    const pf = ctx.store.profile(me, gid);
    if (!seeded_profile and !dirty) if (pf) |p| {
        seeded_profile = true;
        fill(&pronouns_buf, p.guild_pronouns);
        fill(&bio_buf, p.guild_bio);
    };
    // Salvou: deu certo, fecha; deu errado, o motivo aparece embaixo.
    if (waiting and !cs.member_busy) {
        waiting = false;
        if (cs.refused.about(gid) == null) return popup.close(ctx);
    }

    const can_nick = ctx.store.can(gid, types.perm.change_nickname);
    const fam = ctx.ui;
    const r = forum.dialogRect(ctx, 480, 620);
    const dl = popup.beginWindow("##perfil-servidor", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    d.rect(dl, ctx.win, d.Rgba.black.alpha(0.55), 0);
    inbox.panelFrame(ctx, dl, r);
    qa.mark(r, "perfil-servidor", .{});
    _ = d.textClipped(dl, fam.get(.bold), 17, r.x + 18, r.y + 16, ctx.col(.text), i18n.tr("Editar perfil do servidor", "Edit Server Profile"), r.w - 36);
    _ = d.textClipped(dl, fam.get(.regular), 13, r.x + 18, r.y + 40, ctx.col(.muted), g.name, r.w - 36);

    // O corpo rola entre o título e os botões (janela baixa, interface grande).
    const body: d.Rect = .{ .x = r.x, .y = r.y + 66, .w = r.w, .h = r.h - 66 - 62 };
    const bdl = d.beginRegion(ctx, "##perfil-servidor-corpo", body, 0);
    const o = c.ImGui_GetCursorScreenPos();
    const x = r.x + 18;
    const fw = r.w - 36;
    var y = o.y + 4;
    var ok = true;

    // Apelido: só com a permissão (o Discord recusaria).
    var enter = false;
    if (can_nick) {
        ok = label(ctx, bdl, x, y, fw, i18n.tr("Apelido", "Nickname"), std.mem.sliceTo(&nick_buf, 0), conta.max_nick) and ok;
        const nr: d.Rect = .{ .x = x, .y = y + 20, .w = fw, .h = 36 };
        qa.mark(nr, "perfil-servidor-apelido", .{});
        const hint = if (ctx.store.user(me)) |u| u.name else "";
        var hb: [136]u8 = undefined;
        const hz = std.fmt.bufPrintSentinel(&hb, "{s}", .{d.utf8Prefix(hint, 128)}, 0) catch "";
        const before = std.hash.Wyhash.hash(0, std.mem.sliceTo(&nick_buf, 0));
        enter = forum.textInput(ctx, bdl, nr, "##ps-nick", hz.ptr, &nick_buf, c.ImGuiInputTextFlags_EnterReturnsTrue);
        if (std.hash.Wyhash.hash(0, std.mem.sliceTo(&nick_buf, 0)) != before) dirty = true;
        y += 68;
    }

    ok = label(ctx, bdl, x, y, fw, i18n.tr("Pronomes", "Pronouns"), std.mem.sliceTo(&pronouns_buf, 0), conta.max_pronouns) and ok;
    {
        const pr: d.Rect = .{ .x = x, .y = y + 20, .w = fw, .h = 36 };
        qa.mark(pr, "perfil-servidor-pronomes", .{});
        const before = std.hash.Wyhash.hash(0, std.mem.sliceTo(&pronouns_buf, 0));
        _ = forum.textInput(ctx, bdl, pr, "##ps-pronouns", i18n.trZ("ela/dela, ele/dele…", "she/her, he/him…").ptr, &pronouns_buf, 0);
        if (std.hash.Wyhash.hash(0, std.mem.sliceTo(&pronouns_buf, 0)) != before) dirty = true;
        y += 68;
    }

    ok = label(ctx, bdl, x, y, fw, i18n.tr("Sobre mim", "About me"), std.mem.sliceTo(&bio_buf, 0), conta.max_bio) and ok;
    {
        const br: d.Rect = .{ .x = x, .y = y + 20, .w = fw, .h = 84 };
        const radius = @max(ctx.th.radius, 4);
        d.rect(bdl, br, ctx.col(.rail).mix(ctx.col(.surface), 0.35), radius);
        c.ImGui_PushFontFloat(fam.get(.regular), 14);
        c.ImGui_SetCursorScreenPos(d.v(br.x + 6, br.y + 6));
        if (c.ImGui_InputTextMultilineEx("##ps-bio", &bio_buf, bio_buf.len, d.v(br.w - 12, br.h - 12), c.ImGuiInputTextFlags_WordWrap, null, null)) dirty = true;
        c.ImGui_PopFont();
        qa.mark(br, "perfil-servidor-bio", .{});
        y += 116;
    }
    if (pf == null and !ctx.store.demo) {
        d.text(bdl, fam.get(.regular), 12.5, x, y, ctx.col(.faint), i18n.tr("carregando o perfil…", "loading the profile…"));
        y += 22;
    }

    // A foto e o banner do servidor.
    var up: [64]u8 = undefined;
    d.text(bdl, fam.get(.bold), 12, x, y + 4, ctx.col(.muted), d.upper(&up, i18n.tr("Foto e banner do servidor", "Server avatar and banner")));
    y += 28;
    const going = cs.image_busy;
    const av: conta.Imagem = .{ .kind = .avatar, .guild = gid };
    const bn: conta.Imagem = .{ .kind = .banner, .guild = gid };
    {
        const sending = going and cs.image_going.eql(av);
        const b1 = button(ctx, bdl, id_base + 1, x, y, if (sending) i18n.tr("Enviando…", "Sending…") else i18n.tr("Trocar foto…", "Change Avatar…"), !going, "perfil-servidor-foto");
        if (b1.clicked) conta_menu.pickImage(ctx, av);
        const has = if (ctx.store.face(gid, me)) |f| f.avatar != null else false;
        if (has) {
            const b2 = button(ctx, bdl, id_base + 2, x + b1.w + 10, y, i18n.tr("Tirar foto", "Remove Avatar"), !going, "perfil-servidor-foto-tirar");
            if (b2.clicked) ctx.act(.{ .conta = .{ .remove_image = av } });
        }
        y += 42;
    }
    {
        const sending = going and cs.image_going.eql(bn);
        const b1 = button(ctx, bdl, id_base + 3, x, y, if (sending) i18n.tr("Enviando…", "Sending…") else i18n.tr("Trocar banner…", "Change Banner…"), !going, "perfil-servidor-banner");
        if (b1.clicked) conta_menu.pickImage(ctx, bn);
        const has = if (pf) |p| p.guild_banner.len > 0 else false;
        if (has) {
            const b2 = button(ctx, bdl, id_base + 4, x + b1.w + 10, y, i18n.tr("Tirar banner", "Remove Banner"), !going, "perfil-servidor-banner-tirar");
            if (b2.clicked) ctx.act(.{ .conta = .{ .remove_image = bn } });
        }
        y += 42;
    }
    y += inbox.wrapText(bdl, fam.get(.regular), 12.5, x, y, fw, i18n.tr("O Discord só aceita a foto, o banner e o \"sobre mim\" do servidor de quem tem Nitro. Se ele recusar, o motivo aparece aqui.", "Discord only accepts a server avatar, banner and about me from Nitro accounts. If it refuses, its reason shows here."), 4, ctx.col(.faint)) + 10;
    // As cores do perfil daqui (ui/perfil_editor.zig): salvas à parte, com o botão delas.
    @import("perfil_editor.zig").temaServidor(ctx, bdl, gid, id_base + 0x40, x, &y, fw);
    if (cs.refused.about(gid)) |why| {
        var wb: [256]u8 = undefined;
        const line = i18n.fmt(&wb, "O Discord recusou: {s}", "Discord refused: {s}", .{why});
        y += inbox.wrapText(bdl, fam.get(.medium), 13, x, y, fw, line, 4, ctx.col(.danger)) + 8;
    }
    d.endRegion(ctx, y + 8, body.x);

    // Embaixo: cancelar e salvar.
    const busy = cs.member_busy;
    const save = if (busy) i18n.tr("Salvando…", "Saving…") else i18n.tr("Salvar", "Save");
    const bw = d.width(fam.get(.semibold), 13.5, save) + 36;
    const sr: d.Rect = .{ .x = r.right() - 18 - bw, .y = r.bottom() - 50, .w = bw, .h = 34 };
    qa.mark(sr, "perfil-servidor:salvar", .{});
    const can_save = ok and !busy and (seeded_profile or ctx.store.demo);
    const clicked = forum.primary(ctx, dl, fam, id_base + 5, sr, save, can_save);
    const cancel = i18n.tr("Cancelar", "Cancel");
    const cw = inbox.buttonWidth(ctx, cancel);
    const cr: d.Rect = .{ .x = sr.x - cw - 10, .y = sr.y + 3, .w = cw, .h = 28 };
    qa.mark(cr, "perfil-servidor:cancelar", .{});
    if (inbox.button(ctx, dl, id_base + 6, cr, cancel, false)) return popup.close(ctx);
    if (c.ImGui_IsKeyPressed(c.ImGuiKey_Escape) and !c.ImGui_IsAnyItemActive()) return popup.close(ctx);
    if (clicked or (enter and can_save)) {
        const gpa = ctx.st.gpa;
        const nick: ?[]const u8 = if (can_nick) gpa.dupe(u8, std.mem.sliceTo(&nick_buf, 0)) catch return else null;
        const pronouns = gpa.dupe(u8, std.mem.sliceTo(&pronouns_buf, 0)) catch {
            if (nick) |n| gpa.free(n);
            return;
        };
        const bio = gpa.dupe(u8, std.mem.sliceTo(&bio_buf, 0)) catch {
            if (nick) |n| gpa.free(n);
            gpa.free(pronouns);
            return;
        };
        ctx.act(.{ .conta = .{ .save_member = .{ .guild = gid, .nick = nick, .pronouns = pronouns, .bio = bio } } });
        waiting = true;
        dirty = false;
    }
}
