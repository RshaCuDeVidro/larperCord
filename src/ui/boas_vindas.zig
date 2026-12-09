//! A tela de boas-vindas de um servidor, para quem acabou de entrar: a descrição e até cinco
//! canais recomendados, cada um com emoji e uma frase, como no app oficial. Abre sozinha uma
//! vez, logo depois de entrar por aqui (convite ou "Entrar no servidor"), quando o servidor
//! tem a tela ligada e não usa as boas-vindas com perguntas, que o Discord mostra no lugar
//! (ui/entrada.zig). O clique num canal abre o canal.
//!
//! A tela vem do GET /guilds/{id}/welcome-screen, pelo mesmo caminho da página das
//! Configurações do servidor que edita ela (net/servidor_admin_json.zig `tela`), e só é
//! pedida quando a janela abre. Canal que a conta não vê fica de fora
//! (core/comunidade.zig `canaisVisiveis`).
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const w = @import("widgets.zig");
const i18n = @import("i18n.zig");
const popup = @import("popup.zig");
const forum = @import("forum.zig");
const inbox = @import("inbox.zig");
const icons = @import("icons.zig");
const emoji_img = @import("emoji_img.zig");
const emoji_picker = @import("emoji_picker.zig");
const types = @import("../core/types.zig");
const sv = @import("../core/servidor.zig");
const com = sv.comunidade;
const State = @import("state.zig").State;
const Store = @import("../core/store.zig").Store;
const servidor_ui = @import("servidor.zig");
const Id = types.Id;

const ca = std.heap.c_allocator;

const Estado = enum { nada, carregando, pronta, falhou };

var guild_de: Id = 0;
var req: u32 = 0;
var estado: Estado = .nada;
var tela: com.Tela = .{};
/// Entrou e o servidor ainda não chegou pelo gateway: a tela abre quando ele chegar.
var esperando: Id = 0;

/// Entrou agora num servidor por um clique daqui: a tela de boas-vindas abre se ele tem uma
/// (já, ou quando o GUILD_CREATE chegar).
pub fn entrou(st: *State, store: *const Store, guild: Id) void {
    if (guild == 0) return;
    if (store.guild(guild) == null) return esperar(guild);
    esperando = 0;
    abrir(st, store, guild);
}

/// O pedido de entrar saiu e o servidor vem pelo gateway.
pub fn esperar(guild: Id) void {
    esperando = guild;
}

/// Um servidor chegou pelo gateway: se é o que acabou de entrar, a tela abre.
pub fn chegou(st: *State, store: *const Store, guild: Id) void {
    if (esperando == 0 or esperando != guild) return;
    esperando = 0;
    abrir(st, store, guild);
}

fn abrir(st: *State, store: *const Store, guild: Id) void {
    const g = store.guild(guild) orelse return;
    if (!com.mostraTela(g.boas_vindas, g.onboarding)) return;
    // Outra janela que a pessoa abriu (as regras do servidor, por exemplo) fica.
    if (st.popup != .none) return;
    st.popup = .{ .boas_vindas = .{ .guild = guild } };
}

fn carregar(ctx: *d.Ctx, guild: Id) void {
    guild_de = guild;
    tela = .{};
    estado = .carregando;
    req = servidor_ui.novoReq();
    ctx.act(.{ .servidor = .{ .tela = .{ .req = req, .guild = guild } } });
}

/// A resposta do pedido desta janela (as outras são da página das Configurações).
pub fn deliver(e: sv.Event) bool {
    switch (e) {
        .tela => |x| {
            if (req == 0 or x.req != req) return false;
            req = 0;
            if (x.tela) |t| {
                tela = t.*;
                ca.destroy(t);
                estado = if (x.ok) .pronta else .falhou;
            } else estado = .falhou;
            return true;
        },
        else => return false,
    }
}

/// O que a conta vê do servidor: os canais que chegaram pelo gateway.
const Conhece = struct {
    store: *const Store,
    guild: Id,

    pub fn ve(k: Conhece, id: Id) bool {
        const cs = k.store.channel(id) orelse return false;
        return cs.info.guild == k.guild;
    }
};

/// Texto centralizado, quebrado nas palavras (ou em qualquer letra, numa escrita sem espaços),
/// em até `max_lines` linhas. Sem `dl`, só mede. Devolve a altura.
fn centrado(dl: ?*c.ImDrawList, font: *c.ImFont, fs: f32, cx: f32, y0: f32, max_w: f32, col: d.Rgba, s: []const u8, max_lines: usize) f32 {
    const lh = d.fontPx(fs) * 1.4;
    var rest = std.mem.trim(u8, s, " \n\r\t");
    var y = y0;
    var lines: usize = 0;
    while (rest.len > 0 and lines < max_lines) : (lines += 1) {
        var n = d.fitBytes(font, fs, rest, max_w);
        if (n == 0) n = @min(rest.len, std.unicode.utf8ByteSequenceLength(rest[0]) catch 1);
        var skip: usize = 0;
        if (std.mem.indexOfScalar(u8, rest[0..n], '\n')) |nl| {
            n = nl;
            skip = 1;
        } else if (n < rest.len) if (std.mem.lastIndexOfScalar(u8, rest[0..n], ' ')) |sp| {
            if (sp > 0) n = sp + 1;
        };
        const last = lines + 1 == max_lines and n + skip < rest.len;
        const line = std.mem.trimEnd(u8, rest[0..n], " \r");
        if (dl) |l| {
            if (last) {
                // A última linha que cabe leva o resto, cortado com "…".
                const lw = @min(d.width(font, fs, rest), max_w);
                _ = d.textClipped(l, font, fs, cx - lw / 2, y, col, rest, max_w);
            } else d.text(l, font, fs, cx - d.width(font, fs, line) / 2, y, col, line);
        }
        rest = std.mem.trimStart(u8, rest[n + skip ..], " ");
        y += lh;
    }
    return y - y0;
}

/// O ícone do servidor (a imagem, ou a sigla na cor dele).
fn icone(ctx: *d.Ctx, dl: *c.ImDrawList, g: *const types.Guild, r: d.Rect) void {
    const radius = r.w * 0.32;
    if (g.icon) |h| {
        var ub: [160]u8 = undefined;
        if (w.pictureKept(ctx, dl, g.id, w.cdnUrl(&ub, .guild, g.id, h), r, radius, 1, r.w)) return;
    }
    d.rect(dl, r, ctx.th.role(g.color), radius);
    const fs = r.w * (if (g.acronym.len >= 3) @as(f32, 0.3) else 0.36);
    const font = ctx.ui.get(.semibold);
    d.text(dl, font, fs, r.x + (r.w - d.width(font, fs, g.acronym)) / 2, r.y + r.h / 2 - fs * 0.62, d.Rgba.white.alpha(0.95), g.acronym);
}

const pad: f32 = 24;
const icon_size: f32 = 72;
const row_h: f32 = 60;
const row_gap: f32 = 8;

pub fn draw(ctx: *d.Ctx, guild: Id) void {
    const g = ctx.store.guild(guild) orelse return popup.close(ctx);
    if (guild_de != guild or estado == .nada or (popup.appearing and estado == .falhou)) carregar(ctx, guild);
    // A janela só é dele: sem tela (desligada, sem acesso, falhou), fecha sem aviso.
    if (estado == .falhou) return popup.close(ctx);
    const fam = ctx.ui;
    const title_f = fam.get(.bold);
    const desc_f = fam.get(.regular);
    var idx_buf: [com.max_canais_tela]u8 = undefined;
    const idx = if (estado == .pronta) com.canaisVisiveis(&tela, Conhece{ .store = ctx.store, .guild = guild }, &idx_buf) else idx_buf[0..0];
    const desc = com.txt(&tela.descricao);
    if (estado == .pronta and idx.len == 0 and desc.len == 0) return popup.close(ctx);

    const dw: f32 = 460;
    const inner = @min(dw, ctx.win.w - 24) - pad * 2;
    var tb: [256]u8 = undefined;
    const titulo = i18n.fmt(&tb, "Boas-vindas a {s}!", "Welcome to {s}!", .{d.utf8Prefix(g.name, 100)});
    const title_h = centrado(null, title_f, 20, 0, 0, inner, ctx.col(.text), titulo, 2);
    const desc_h = if (desc.len > 0) centrado(null, desc_f, 14, 0, 0, inner, ctx.col(.muted), desc, 5) + 6 else 0;
    const list_h: f32 = if (estado == .pronta)
        (if (idx.len > 0) 30 + @as(f32, @floatFromInt(idx.len)) * (row_h + row_gap) else 0)
    else
        48;
    const h = pad + icon_size + 16 + title_h + 6 + desc_h + 14 + list_h + pad - row_gap;
    const r = forum.dialogRect(ctx, dw, h);
    const dl = popup.beginWindow("##boas-vindas", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    inbox.panelFrame(ctx, dl, r);

    // Fechar (Esc e o clique fora também fecham: ui/popup.zig).
    const xr: d.Rect = .{ .x = r.right() - 40, .y = r.y + 12, .w = 28, .h = 28 };
    const xh = d.hit(ctx, 0x7c00, xr);
    qa.mark(xr, "boas-vindas:fechar", .{});
    if (xh.hovered) d.circle(dl, xr.x + 14, xr.y + 14, 14, ctx.col(.hover));
    const xc = if (xh.hovered) ctx.col(.text) else ctx.col(.muted);
    d.line(dl, xr.x + 9, xr.y + 9, xr.x + 19, xr.y + 19, xc, 1.8);
    d.line(dl, xr.x + 19, xr.y + 9, xr.x + 9, xr.y + 19, xc, 1.8);
    d.tip(ctx, xr, i18n.tr("Fechar", "Close"), xh.hovered);
    if (xh.clicked) return popup.close(ctx);

    const cx = r.x + r.w / 2;
    var y = r.y + pad;
    icone(ctx, dl, g, .{ .x = cx - icon_size / 2, .y = y, .w = icon_size, .h = icon_size });
    y += icon_size + 16;
    y += centrado(dl, title_f, 20, cx, y, inner, ctx.col(.text), titulo, 2) + 6;
    if (desc.len > 0) y += centrado(dl, desc_f, 14, cx, y, inner, ctx.col(.muted), desc, 5) + 6;
    y += 14;
    const x0 = r.x + pad;
    if (estado != .pronta) {
        const msg = i18n.tr("carregando…", "loading…");
        d.text(dl, fam.get(.medium), 13.5, cx - d.width(fam.get(.medium), 13.5, msg) / 2, y + 14, ctx.col(.faint), msg);
        return;
    }
    if (idx.len == 0) return;
    d.text(dl, fam.get(.semibold), 12, x0, y, ctx.col(.faint), i18n.tr("Canais para começar", "Channels to get started"));
    y += 30;
    const radius = @max(ctx.th.radius + 4, 6);
    for (idx, 0..) |k, i| {
        const ct = &tela.canais[k];
        const row: d.Rect = .{ .x = x0, .y = y, .w = inner, .h = row_h };
        qa.mark(row, "boas-vindas:canal:{d}", .{ct.canal});
        const hb = d.hit(ctx, 0x7c10 + i, row);
        d.rect(dl, row, if (hb.hovered) ctx.col(.hover) else ctx.col(.rail).mix(ctx.col(.surface), 0.35), radius);
        // O emoji num quadrado à esquerda: o do servidor pela imagem, o comum pela fonte.
        const eb: d.Rect = .{ .x = row.x + 12, .y = row.y + (row_h - 36) / 2, .w = 36, .h = 36 };
        d.rect(dl, eb, ctx.col(.elevated), 10);
        const em = com.txt(&ct.emoji);
        const ein = eb.inset(7, 7);
        if (ct.emoji_id != 0 and emoji_img.enabled(ctx)) {
            emoji_img.draw(ctx, dl, ct.emoji_id, false, ein, 1, hb.hovered, false);
        } else if (em.len > 0) {
            _ = emoji_picker.drawCentered(dl, fam.get(.regular), em, 22, ein, d.Rgba.white);
        } else {
            const hf = fam.get(.semibold);
            d.text(dl, hf, 18, eb.x + (eb.w - d.width(hf, 18, "#")) / 2, d.centerY(eb, 18), ctx.col(.muted), "#");
        }
        const tx = eb.right() + 12;
        const tw = row.right() - tx - 30;
        _ = d.textClipped(dl, fam.get(.semibold), 14.5, tx, row.y + 11, ctx.col(.text), com.txt(&ct.descricao), tw);
        const cs = ctx.store.channel(ct.canal).?;
        var nb: [120]u8 = undefined;
        const nome = std.fmt.bufPrint(&nb, "# {s}", .{d.utf8Prefix(cs.info.name, 100)}) catch cs.info.name;
        _ = d.textClipped(dl, fam.get(.regular), 12.5, tx, row.y + 33, ctx.col(.muted), nome, tw);
        icons.chevron(dl, row.right() - 18, row.y + row_h / 2, (if (hb.hovered) ctx.col(.text) else ctx.col(.faint)).u(), 0);
        if (hb.clicked) {
            ctx.act(.{ .select_channel = ct.canal });
            return popup.close(ctx);
        }
        y += row_h + row_gap;
    }
}
