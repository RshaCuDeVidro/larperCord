//! Configurações → Minha conta → Perfil: nome que aparece, pronomes e
//! "sobre mim", gravados na conta (PATCH /users/@me e /users/@me/profile), e
//! a foto, o banner e a cor do banner: trocar e tirar. A foto também troca pelo
//! menu do painel do usuário (ui/conta_menu.zig). O banner o Discord só aceita
//! de quem tem Nitro: a recusa aparece com o motivo dele. Mesmo visual das
//! outras páginas (ui/settings.zig).
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const conta = @import("../core/conta.zig");
const inbox = @import("inbox.zig");
const forum = @import("forum.zig");
const conta_menu = @import("conta_menu.zig");
const pastas = @import("../core/pastas.zig");
const Id = @import("../core/types.zig").Id;

var name_buf: [conta.max_global_name * 4 + 1]u8 = @splat(0);
var pronouns_buf: [conta.max_pronouns * 4 + 1]u8 = @splat(0);
var bio_buf: [conta.max_bio * 4 + 1]u8 = @splat(0);
/// De quem são os textos nas caixas e se o perfil (pronomes, bio) já veio.
var seeded_user: Id = 0;
var seeded_profile = false;
/// A pessoa mexeu: o que chegar do Discord não apaga o que ela escreveu.
var dirty = false;

/// Para o QA: o que está nos campos de pronomes e "sobre mim".
pub fn qaFields() [2][]const u8 {
    return .{ std.mem.sliceTo(&pronouns_buf, 0), std.mem.sliceTo(&bio_buf, 0) };
}

fn fill(buf: []u8, s: []const u8) void {
    @memset(buf, 0);
    const n = d.utf8Prefix(s, buf.len - 1).len;
    @memcpy(buf[0..n], s[0..n]);
}

fn chars(s: []const u8) usize {
    return std.unicode.utf8CountCodepoints(s) catch s.len;
}

/// Rótulo com o contador à direita (vermelho quando passa do limite).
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

fn box(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) void {
    const radius = @max(ctx.th.radius, 4);
    d.rect(dl, r, ctx.col(.elevated), radius);
    d.border(dl, r, ctx.col(.border), radius, 1);
}

pub fn profile(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: *f32, wd: f32) void {
    const me = ctx.store.me;
    const u = ctx.store.user(me) orelse return;
    // Onde a parte começa: a prévia do cartão vai ao lado (ui/perfil_editor.zig).
    const y0 = y.*;
    // O perfil (pronomes, bio) só é pedido quando a página abre.
    // O global (sem servidor): é ele que esta página mostra e grava.
    ctx.act(.{ .want_profile = .{ .user = me, .guild = 0 } });
    const pf = ctx.store.profile(me, 0);
    if (seeded_user != me) {
        seeded_user = me;
        seeded_profile = false;
        dirty = false;
        fill(&name_buf, u.name);
    }
    if (!seeded_profile and pf != null and !dirty) {
        seeded_profile = true;
        fill(&pronouns_buf, pf.?.pronouns);
        fill(&bio_buf, pf.?.bio);
    }
    const fam = ctx.ui;
    var yy = y.*;
    var up: [64]u8 = undefined;
    const head = d.upper(&up, i18n.tr("Perfil", "Profile"));
    d.text(dl, fam.get(.bold), 12, x, yy + 8, ctx.col(.muted), head);
    yy += 34;
    const fw = @min(wd, 460);

    var ok = label(ctx, dl, x, yy, fw, i18n.tr("Nome de exibição", "Display name"), std.mem.sliceTo(&name_buf, 0), conta.max_global_name);
    const nr: d.Rect = .{ .x = x, .y = yy + 20, .w = fw, .h = 34 };
    box(ctx, dl, nr);
    c.ImGui_PushFontFloat(fam.get(.regular), 14);
    c.ImGui_SetCursorScreenPos(d.v(nr.x + 10, nr.y + 6));
    c.ImGui_SetNextItemWidth(nr.w - 20);
    if (c.ImGui_InputTextWithHint("##acc-name", i18n.trZ("vazio = o nome de usuário", "empty = your username"), &name_buf, name_buf.len, 0)) dirty = true;
    c.ImGui_PopFont();
    qa.mark(nr, "account-name", .{});
    yy += 66;

    ok = label(ctx, dl, x, yy, fw, i18n.tr("Pronomes", "Pronouns"), std.mem.sliceTo(&pronouns_buf, 0), conta.max_pronouns) and ok;
    const pr: d.Rect = .{ .x = x, .y = yy + 20, .w = fw, .h = 34 };
    box(ctx, dl, pr);
    c.ImGui_PushFontFloat(fam.get(.regular), 14);
    c.ImGui_SetCursorScreenPos(d.v(pr.x + 10, pr.y + 6));
    c.ImGui_SetNextItemWidth(pr.w - 20);
    if (c.ImGui_InputTextWithHint("##acc-pronouns", i18n.trZ("ela/dela, ele/dele…", "she/her, he/him…"), &pronouns_buf, pronouns_buf.len, 0)) dirty = true;
    c.ImGui_PopFont();
    qa.mark(pr, "account-pronouns", .{});
    yy += 66;

    ok = label(ctx, dl, x, yy, fw, i18n.tr("Sobre mim", "About me"), std.mem.sliceTo(&bio_buf, 0), conta.max_bio) and ok;
    const br: d.Rect = .{ .x = x, .y = yy + 20, .w = fw, .h = 96 };
    box(ctx, dl, br);
    c.ImGui_PushFontFloat(fam.get(.regular), 14);
    c.ImGui_SetCursorScreenPos(d.v(br.x + 6, br.y + 6));
    if (c.ImGui_InputTextMultilineEx("##acc-bio", &bio_buf, bio_buf.len, d.v(br.w - 12, br.h - 12), c.ImGuiInputTextFlags_WordWrap, null, null)) dirty = true;
    c.ImGui_PopFont();
    qa.mark(br, "account-bio", .{});
    yy += 128;

    if (pf == null and !ctx.store.demo) {
        d.text(dl, fam.get(.regular), 12.5, x, yy, ctx.col(.faint), i18n.tr("carregando o perfil…", "loading the profile…"));
        yy += 22;
    }

    const busy = ctx.st.conta.profile_busy;
    const lbl = if (busy) i18n.tr("Salvando…", "Saving…") else i18n.tr("Salvar perfil", "Save profile");
    const sr: d.Rect = .{ .x = x, .y = yy, .w = d.width(fam.get(.semibold), 14, lbl) + 32, .h = 36 };
    const hb = d.hit(ctx, 0x5E100, sr);
    qa.mark(sr, "account-save", .{});
    const can = ok and !busy and (seeded_profile or ctx.store.demo);
    const radius = ctx.th.radius;
    d.rect(dl, sr, if (!can) ctx.col(.hover) else if (hb.hovered) ctx.col(.accent).mix(d.Rgba.black, 0.12) else ctx.col(.accent), radius);
    d.text(dl, fam.get(.semibold), 14, sr.x + 16, d.centerY(sr, 14), if (can) ctx.col(.accent_text) else ctx.col(.faint), lbl);
    if (hb.clicked and can) {
        const gpa = ctx.st.gpa;
        const n = gpa.dupe(u8, std.mem.sliceTo(&name_buf, 0)) catch return;
        const p = gpa.dupe(u8, std.mem.sliceTo(&pronouns_buf, 0)) catch {
            gpa.free(n);
            return;
        };
        const b = gpa.dupe(u8, std.mem.sliceTo(&bio_buf, 0)) catch {
            gpa.free(n);
            gpa.free(p);
            return;
        };
        ctx.act(.{ .conta = .{ .save_profile = .{ .name = n, .pronouns = p, .bio = b } } });
        dirty = false;
    }
    yy += 52;
    y.* = yy;
    images(ctx, dl, x, y, fw);
    // O tema, o estilo do nome e o que a conta tem da loja, com a prévia do cartão.
    @import("perfil_editor.zig").secao(ctx, dl, x, y, fw, wd, y0, .{
        .nome = std.mem.sliceTo(&name_buf, 0),
        .pronomes = std.mem.sliceTo(&pronouns_buf, 0),
        .bio = std.mem.sliceTo(&bio_buf, 0),
        .accent = accent_pick,
    });
}

// --- Foto, banner e cor -------------------------------------------------------------

/// A cor do banner nas caixas (0 = sem), a salva da última vez que olhamos e de quem.
var accent_pick: u32 = 0;
var accent_hex: [8]u8 = @splat(0);
var accent_seen: u32 = 0;
var accent_seeded_user: Id = 0;
var accent_seeded = false;

fn writeHex(col: u32) void {
    accent_hex = @splat(0);
    if (col == 0) return;
    _ = std.fmt.bufPrint(&accent_hex, "{X:0>6}", .{col}) catch {};
}

/// Botão do tamanho do texto, como o "Salvar perfil": `primary` com a cor de destaque.
/// Desligado: apagado e sem clique. Devolve a largura usada.
fn button(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, x: f32, y: f32, caption: []const u8, on: bool, primary: bool, comptime mark: []const u8) struct { w: f32, clicked: bool } {
    const fam = ctx.ui;
    const r: d.Rect = .{ .x = x, .y = y, .w = d.width(fam.get(.semibold), 13.5, caption) + 28, .h = 32 };
    const hb = d.hit(ctx, id, r);
    qa.mark(r, mark, .{});
    const radius = ctx.th.radius;
    const base = if (primary) ctx.col(.accent) else ctx.col(.hover);
    d.rect(dl, r, if (!on) ctx.col(.hover).alpha(0.5) else if (hb.hovered) base.mix(if (primary) d.Rgba.black else ctx.col(.text), 0.12) else base, radius);
    const tc = if (!on) ctx.col(.faint) else if (primary) ctx.col(.accent_text) else ctx.col(.text);
    d.text(dl, fam.get(.semibold), 13.5, r.x + 14, d.centerY(r, 13.5), tc, caption);
    return .{ .w = r.w, .clicked = on and hb.clicked };
}

/// A foto e o banner da conta (trocar e tirar) e a cor do banner. Cada clique, um
/// pedido; enquanto uma imagem vai, os botões de imagem ficam apagados.
fn images(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: *f32, fw: f32) void {
    const me = ctx.store.me;
    const u = ctx.store.user(me) orelse return;
    const pf = ctx.store.profile(me, 0);
    const fam = ctx.ui;
    const cs = &ctx.st.conta;
    var yy = y.*;
    var up: [64]u8 = undefined;
    d.text(dl, fam.get(.bold), 12, x, yy + 8, ctx.col(.muted), d.upper(&up, i18n.tr("Foto e banner", "Avatar and banner")));
    yy += 34;

    const going = cs.image_busy;
    const av: conta.Imagem = .{ .kind = .avatar };
    const bn: conta.Imagem = .{ .kind = .banner };
    // A foto.
    {
        const sending = going and cs.image_going.eql(av);
        const lbl = if (sending) i18n.tr("Enviando…", "Sending…") else i18n.tr("Trocar foto…", "Change Avatar…");
        var bx = x;
        const b1 = button(ctx, dl, 0x5E101, bx, yy, lbl, !going, false, "account-avatar-change");
        if (b1.clicked) conta_menu.pickImage(ctx, av);
        bx += b1.w + 10;
        if (u.avatar != null) {
            const b2 = button(ctx, dl, 0x5E102, bx, yy, i18n.tr("Tirar foto", "Remove Avatar"), !going, false, "account-avatar-remove");
            if (b2.clicked) ctx.act(.{ .conta = .{ .remove_image = av } });
        }
        yy += 44;
    }
    // O banner.
    {
        const sending = going and cs.image_going.eql(bn);
        const lbl = if (sending) i18n.tr("Enviando…", "Sending…") else i18n.tr("Trocar banner…", "Change Banner…");
        var bx = x;
        const b1 = button(ctx, dl, 0x5E103, bx, yy, lbl, !going, false, "account-banner-change");
        if (b1.clicked) conta_menu.pickImage(ctx, bn);
        bx += b1.w + 10;
        if (pf) |p| if (p.banner.len > 0) {
            const b2 = button(ctx, dl, 0x5E104, bx, yy, i18n.tr("Tirar banner", "Remove Banner"), !going, false, "account-banner-remove");
            if (b2.clicked) ctx.act(.{ .conta = .{ .remove_image = bn } });
        };
        yy += 40;
        yy += inbox.wrapText(dl, fam.get(.regular), 12.5, x, yy, fw, i18n.tr("O Discord só aceita banner de quem tem Nitro. Se ele recusar, o motivo aparece aqui.", "Discord only accepts a banner from Nitro accounts. If it refuses, its reason shows here."), 3, ctx.col(.faint)) + 14;
    }

    // A cor do banner (aparece quando não há imagem).
    if (accent_seeded_user != me) {
        accent_seeded_user = me;
        accent_seeded = false;
    }
    // A salva mudou (veio o perfil, ou salvou): a caixa segue, se a pessoa não mexeu.
    if (pf) |p| if (!accent_seeded or p.accent != accent_seen) {
        if (!accent_seeded or accent_pick == accent_seen) {
            accent_pick = p.accent;
            writeHex(p.accent);
        }
        accent_seen = p.accent;
        accent_seeded = true;
    };
    d.text(dl, fam.get(.bold), 12, x, yy, ctx.col(.muted), d.upper(&up, i18n.tr("Cor do banner", "Banner color")));
    yy += 22;
    const palette = &@import("../app.zig").App.accents;
    const sw: f32 = 26;
    var sx = x;
    for (palette, 0..) |val, i| {
        const sr: d.Rect = .{ .x = sx, .y = yy, .w = sw, .h = sw };
        const h = d.hit(ctx, 0x5E110 + i, sr);
        qa.mark(sr, "account-accent:{d}", .{i});
        d.circle(dl, sx + sw / 2, yy + sw / 2, 10, d.Rgba.hex(val));
        if (accent_pick == val or h.hovered) c.ImDrawList_AddCircleEx(dl, d.v(sx + sw / 2, yy + sw / 2), 13, (if (accent_pick == val) ctx.col(.text) else ctx.col(.muted)).u(), 0, 1.5, 0);
        if (h.clicked) {
            accent_pick = val;
            writeHex(val);
        }
        sx += sw + 8;
    }
    yy += sw + 10;
    // Qualquer cor: o código em hexadecimal, com a amostra ao lado.
    const hr: d.Rect = .{ .x = x, .y = yy, .w = 120, .h = 32 };
    qa.mark(hr, "account-accent-hex", .{});
    d.text(dl, fam.get(.medium), 14, hr.x + 1, d.centerY(hr, 14), ctx.col(.muted), "#");
    const hex_in: d.Rect = .{ .x = hr.x + 14, .y = hr.y, .w = hr.w - 14, .h = hr.h };
    if (forum.textInput(ctx, dl, hex_in, "##acc-accent-hex", "RRGGBB", accent_hex[0..7], c.ImGuiInputTextFlags_CharsHexadecimal | c.ImGuiInputTextFlags_CharsUppercase)) {
        const typed = std.mem.sliceTo(&accent_hex, 0);
        // 0 é "sem cor" aqui: o preto puro vira o quase preto.
        if (pastas.parseHex(typed)) |v| accent_pick = @max(v, 1) else if (typed.len == 0) accent_pick = 0;
    }
    const pr: d.Rect = .{ .x = hr.right() + 10, .y = hr.y + 4, .w = 24, .h = 24 };
    if (accent_pick != 0) d.rect(dl, pr, d.Rgba.hex(accent_pick), 6) else d.border(dl, pr, ctx.col(.faint), 6, 1.5);
    const saved_accent: u32 = if (pf) |p| p.accent else 0;
    {
        var bx = pr.right() + 14;
        const busy = cs.accent_busy;
        const changed = accent_pick != saved_accent and accent_pick != 0;
        const b1 = button(ctx, dl, 0x5E105, bx, yy, if (busy) i18n.tr("Salvando…", "Saving…") else i18n.tr("Salvar cor", "Save Color"), changed and !busy and pf != null, true, "account-accent-save");
        if (b1.clicked) ctx.act(.{ .conta = .{ .accent = accent_pick } });
        bx += b1.w + 10;
        if (saved_accent != 0) {
            const b2 = button(ctx, dl, 0x5E106, bx, yy, i18n.tr("Tirar cor", "Remove Color"), !busy, false, "account-accent-remove");
            if (b2.clicked) {
                accent_pick = 0;
                writeHex(0);
                ctx.act(.{ .conta = .{ .accent = null } });
            }
        }
    }
    yy += 44;

    // O último "não" do Discord, com o motivo dele.
    if (cs.refused.about(0)) |why| {
        var wb: [256]u8 = undefined;
        const line = i18n.fmt(&wb, "O Discord recusou: {s}", "Discord refused: {s}", .{why});
        yy += inbox.wrapText(dl, fam.get(.medium), 13, x, yy, fw, line, 4, ctx.col(.danger)) + 12;
    }
    y.* = yy + 8;
}
