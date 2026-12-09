//! Os avisos dentro do app: cartões no canto de cima à direita, por cima de tudo (até das
//! Configurações, para o "Testar" de um gatilho aparecer), para os gatilhos
//! (app_gatilhos.zig) e, com a opção ligada, para DMs e menções que chegam com outra
//! conversa aberta. Diferente da notificação do sistema, aparecem também com a janela em
//! foco. O clique abre a conversa (na mensagem, se tem uma), o X fecha, e com o mouse em
//! cima o tempo para. No máximo três: o quarto empurra o mais velho.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const w = @import("widgets.zig");
const icons = @import("icons.zig");
const inbox = @import("inbox.zig");
const Id = @import("../core/types.zig").Id;

pub const max = 3;
/// Quanto cada um fica na tela (parado com o mouse em cima).
pub const dura_ms: i64 = 7000;
const base_id: usize = 0x6E000;

const Aviso = struct {
    id: u32 = 0,
    titulo: [128]u8 = undefined,
    titulo_len: u8 = 0,
    corpo: [240]u8 = undefined,
    corpo_len: u8 = 0,
    canal: Id = 0,
    msg: Id = 0,
    /// A foto ao lado (0: o sino).
    pessoa: Id = 0,
    servidor: Id = 0,
    ate_ms: i64 = 0,

    fn tituloS(a: *const Aviso) []const u8 {
        return a.titulo[0..a.titulo_len];
    }
    fn corpoS(a: *const Aviso) []const u8 {
        return a.corpo[0..a.corpo_len];
    }
};

var lista: [max]Aviso = @splat(.{});
var n: usize = 0;
var proximo: u32 = 1;
/// Quantos já apareceram (o QA confere por aqui).
pub var mostrados: u32 = 0;

pub const Novo = struct {
    titulo: []const u8,
    corpo: []const u8 = "",
    canal: Id = 0,
    msg: Id = 0,
    pessoa: Id = 0,
    servidor: Id = 0,
};

pub fn mostrar(a: Novo, now_ms: i64) void {
    if (n == max) {
        std.mem.copyForwards(Aviso, lista[0 .. max - 1], lista[1..max]);
        n -= 1;
    }
    var x: Aviso = .{ .id = proximo, .canal = a.canal, .msg = a.msg, .pessoa = a.pessoa, .servidor = a.servidor, .ate_ms = now_ms + dura_ms };
    proximo +%= 1;
    x.titulo_len = @intCast(copiar(&x.titulo, a.titulo));
    x.corpo_len = @intCast(copiar(&x.corpo, a.corpo));
    lista[n] = x;
    n += 1;
    mostrados +%= 1;
    anim.active = true;
}

/// Corta sem deixar um caractere pela metade.
fn copiar(buf: []u8, s: []const u8) usize {
    var k = @min(s.len, buf.len);
    while (k > 0 and k < s.len and (s[k] & 0xC0) == 0x80) k -= 1;
    @memcpy(buf[0..k], s[0..k]);
    return k;
}

/// Outra conta (os canais eram dela).
pub fn limpar() void {
    n = 0;
}

pub fn quantos() usize {
    return n;
}

pub fn draw(ctx: *d.Ctx) void {
    if (n == 0 or ctx.pip) return;
    const now = ctx.now_ms;
    // Os vencidos saem (o de mouse em cima ganha tempo abaixo).
    var i: usize = 0;
    while (i < n) {
        if (now >= lista[i].ate_ms) {
            std.mem.copyForwards(Aviso, lista[i .. n - 1], lista[i + 1 .. n]);
            n -= 1;
        } else i += 1;
    }
    if (n == 0) return;
    const win = ctx.win;
    const fam = ctx.ui;
    const wd = @min(@as(f32, 340), win.w - 32);
    const pad: f32 = 12;
    const foto: f32 = 36;
    const texto_w = wd - pad * 3 - foto - 22;
    var alturas: [max]f32 = undefined;
    var total: f32 = 0;
    for (lista[0..n], 0..) |*a, k| {
        const corpo_h = if (a.corpo_len > 0) inbox.wrapText(null, fam.get(.regular), 13, 0, 0, texto_w, a.corpoS(), 3, ctx.col(.muted)) else 0;
        alturas[k] = @max(foto + pad * 2, pad * 2 + 20 + corpo_h);
        total += alturas[k] + 8;
    }
    const x0 = win.right() - wd - 16;
    const y0 = win.y + 56;
    c.ImGui_SetNextWindowPos(d.v(x0 - 20, y0 - 20), 0);
    c.ImGui_SetNextWindowSize(d.v(wd + 40, total + 40), 0);
    _ = c.ImGui_Begin("##avisos-app", null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoBackground |
        c.ImGuiWindowFlags_NoSavedSettings | c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoScrollWithMouse | c.ImGuiWindowFlags_NoNav |
        c.ImGuiWindowFlags_NoFocusOnAppearing);
    defer c.ImGui_End();
    d.windowToFront();
    const dl = c.ImGui_GetWindowDrawList();
    const saved = ctx.dl;
    ctx.dl = dl;
    defer ctx.dl = saved;
    const radius = @max(ctx.th.radius + 4, 6);
    var y = y0;
    var fechar: ?usize = null;
    var abrir: ?usize = null;
    var proximo_fim: i64 = std.math.maxInt(i64);
    for (lista[0..n], 0..) |*a, k| {
        const h = alturas[k];
        const entra = anim.g(.popups).to(anim.id("aviso-app", a.id), 1, 16);
        const box: d.Rect = .{ .x = x0 + (1 - entra) * 40, .y = y, .w = wd, .h = h };
        y += h + 8;
        const hb = d.hit(ctx, base_id + k * 4, box);
        // Com o mouse em cima, não vence.
        if (hb.hovered) a.ate_ms = @max(a.ate_ms, now + 1500);
        proximo_fim = @min(proximo_fim, a.ate_ms);
        qa.markTop(box, "aviso-app:{d}", .{k});
        d.shadow(dl, box, radius, 18, ctx.col(.shadow).alpha(entra));
        d.rect(dl, box, ctx.col(.overlay).mix(ctx.col(.elevated), if (hb.hovered) 0.5 else 0.3).alpha(entra), radius);
        d.border(dl, box, ctx.col(.accent).alpha(0.55 * entra), radius, 1);
        const cx = box.x + pad + foto / 2;
        const cy = box.y + pad + foto / 2;
        if (a.pessoa != 0) {
            w.avatarIn(ctx, dl, a.servidor, cx, cy, foto, a.pessoa, .circle, null, entra);
        } else {
            d.circle(dl, cx, cy, foto / 2, ctx.col(.accent).alpha(0.2 * entra));
            icons.alarm(dl, cx, cy, ctx.col(.accent).alpha(entra).u());
        }
        const tx = box.x + pad * 2 + foto;
        _ = d.textClipped(dl, fam.get(.semibold), 14.5, tx, box.y + pad, ctx.col(.text).alpha(entra), a.tituloS(), texto_w);
        if (a.corpo_len > 0) _ = inbox.wrapText(dl, fam.get(.regular), 13, tx, box.y + pad + 21, texto_w, a.corpoS(), 3, ctx.col(.muted).alpha(entra));
        // Fechar.
        const xr: d.Rect = .{ .x = box.right() - 30, .y = box.y + 6, .w = 24, .h = 24 };
        const xh = d.hit(ctx, base_id + k * 4 + 1, xr);
        qa.markTop(xr, "aviso-app-fechar:{d}", .{k});
        const xc = (if (xh.hovered) ctx.col(.text) else ctx.col(.muted)).alpha(entra);
        if (xh.hovered) d.circle(dl, xr.x + 12, xr.y + 12, 11, ctx.col(.hover));
        d.line(dl, xr.x + 8, xr.y + 8, xr.x + 16, xr.y + 16, xc, 1.6);
        d.line(dl, xr.x + 16, xr.y + 8, xr.x + 8, xr.y + 16, xc, 1.6);
        if (xh.clicked) {
            fechar = k;
        } else if (hb.clicked and a.canal != 0) abrir = k;
    }
    if (proximo_fim != std.math.maxInt(i64)) anim.atClock(proximo_fim);
    if (abrir) |k| {
        const a = lista[k];
        ctx.act(.{ .open_message = .{ .channel = a.canal, .id = a.msg } });
        fechar = k;
    }
    if (fechar) |k| {
        std.mem.copyForwards(Aviso, lista[k .. n - 1], lista[k + 1 .. n]);
        n -= 1;
    }
}
