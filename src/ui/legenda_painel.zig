//! As abas à direita na janela da legenda (ui/legenda_gif.zig): Estilo (os prontos, com
//! miniatura feita pelo mesmo desenho do arquivo), Texto, Tempo, Imagem e Saída. Só mexem no
//! `Projeto` da janela; quem refaz a prévia e o arquivo é ela.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const qa = @import("qa.zig");
const i18n = @import("i18n.zig");
const forum = @import("forum.zig");
const fonts = @import("fonts.zig");
const anim = @import("anim.zig");
const inbox = @import("inbox.zig");
const dropdown = @import("dropdown.zig");
const lr = @import("legenda_render.zig");
const janela = @import("legenda_gif.zig");
const lc = @import("../core/legenda_gif.zig");
const pj = @import("../core/legenda_projeto.zig");

const alloc = std.heap.c_allocator;
const Dialogo = janela.Dialogo;

const id_aba: usize = 0x7D00;
const id_pronto: usize = 0x7D10;
const id_chip: usize = 0x7D40;
const id_cor: usize = 0x7DB0;
const id_ajuste: usize = 0x7DD0;

// --- Peças ---------------------------------------------------------------------------------

const vao: f32 = 6;

fn segmento(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, r: d.Rect, label: []const u8, on: bool) bool {
    const hb = d.hit(ctx, id, r);
    const radius = @max(ctx.th.radius, 5);
    if (on) d.rect(dl, r, ctx.col(.accent), radius) else if (hb.hovered) d.rect(dl, r, ctx.col(.hover), radius);
    const f = ctx.ui.get(.semibold);
    _ = d.textClipped(dl, f, 12.5, r.x + @max(4, (r.w - d.width(f, 12.5, label)) / 2), d.centerY(r, 12.5), if (on) ctx.col(.accent_text) else ctx.col(.muted), label, r.w - 8);
    return hb.clicked;
}

fn chip(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, r: d.Rect, label: []const u8, on: bool, enabled: bool) bool {
    const hb = d.hit(ctx, id, r);
    const rad: f32 = 7;
    if (on) {
        d.rect(dl, r, ctx.col(.accent).alpha(0.20), rad);
        d.border(dl, r, ctx.col(.accent), rad, 1.2);
    } else {
        d.rect(dl, r, if (hb.hovered and enabled) ctx.col(.hover) else ctx.col(.rail).alpha(0.55), rad);
        d.border(dl, r, ctx.col(.border), rad, 1);
    }
    const f = ctx.ui.get(.medium);
    const tc = if (!enabled) ctx.col(.faint) else if (on) ctx.col(.text) else ctx.col(.muted);
    _ = d.textClipped(dl, f, 12, r.x + @max(5, (r.w - d.width(f, 12, label)) / 2), d.centerY(r, 12), tc, label, r.w - 10);
    return enabled and hb.clicked;
}

/// Uma grade de chips; volta o que foi clicado.
const Grade = struct {
    x: f32,
    y: f32,
    w: f32,
    cols: usize,
    h: f32 = 28,

    fn casa(g: Grade, i: usize) d.Rect {
        const n: f32 = @floatFromInt(g.cols);
        const w = (g.w - vao * (n - 1)) / n;
        return .{ .x = g.x + @as(f32, @floatFromInt(i % g.cols)) * (w + vao), .y = g.y + @as(f32, @floatFromInt(i / g.cols)) * (g.h + vao), .w = w, .h = g.h };
    }

    fn altura(g: Grade, n: usize) f32 {
        const linhas: f32 = @floatFromInt((n + g.cols - 1) / g.cols);
        return linhas * (g.h + vao) + 8;
    }
};

/// Título à esquerda, valor à direita e o trilho embaixo. Volta a altura.
fn ajuste(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, x: f32, y: f32, w: f32, label: []const u8, val_txt: []const u8, val: *f32, min_v: f32, max_v: f32, enabled: bool) f32 {
    const f = ctx.ui.get(.medium);
    const vw = d.width(f, 12, val_txt);
    _ = d.textClipped(dl, f, 12.5, x, y, ctx.col(.text), label, w - vw - 8);
    d.text(dl, f, 12, x + w - vw, y, ctx.col(.muted), val_txt);
    const tr: d.Rect = .{ .x = x + 7, .y = y + 23, .w = w - 14, .h = 4.5 };
    const hb = d.hit(ctx, id, .{ .x = tr.x - 7, .y = tr.y - 8, .w = tr.w + 14, .h = tr.h + 16 });
    if (enabled and hb.held) val.* = min_v + std.math.clamp((ctx.mouse.x - tr.x) / @max(tr.w, 1), 0, 1) * (max_v - min_v);
    const k = std.math.clamp((val.* - min_v) / @max(max_v - min_v, 0.001), 0, 1);
    d.rect(dl, tr, ctx.col(.rail).mix(ctx.col(.text), 0.14), 2.5);
    if (tr.w * k > 0.5) d.rect(dl, .{ .x = tr.x, .y = tr.y, .w = tr.w * k, .h = tr.h }, ctx.col(.accent), 2.5);
    const kx = tr.x + tr.w * k;
    const kr: f32 = if (enabled and (hb.hovered or hb.held)) 7 else 6;
    d.circle(dl, kx, tr.y + tr.h / 2, kr, d.Rgba.white);
    c.ImDrawList_AddCircleEx(dl, d.v(kx, tr.y + tr.h / 2), kr, ctx.col(.accent).u(), 0, 1.5, 0);
    return 41;
}

/// Um ajuste em porcento, guardado como fração.
fn ajustePct(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, x: f32, y: f32, w: f32, label: []const u8, val: *f32, min_v: f32, max_v: f32, enabled: bool) f32 {
    var vb: [24]u8 = undefined;
    const t = std.fmt.bufPrint(&vb, "{d}%", .{@as(u32, @intFromFloat(@round(val.* * 100)))}) catch "";
    const antes = val.*;
    const h = ajuste(ctx, dl, id, x, y, w, label, t, val, min_v, max_v, enabled);
    // Em passos de 1%: o que se lê é o que vale.
    if (val.* != antes) val.* = @round(val.* * 100) / 100;
    return h;
}

fn ajusteInt(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, x: f32, y: f32, w: f32, label: []const u8, sufixo: []const u8, val: *u8, max_v: u8, enabled: bool) f32 {
    var vb: [24]u8 = undefined;
    var v: f32 = @floatFromInt(val.*);
    const h = ajuste(ctx, dl, id, x, y, w, label, std.fmt.bufPrint(&vb, "{d}{s}", .{ val.*, sufixo }) catch "", &v, 0, @floatFromInt(max_v), enabled);
    val.* = @intFromFloat(@round(std.math.clamp(v, 0, @as(f32, @floatFromInt(max_v)))));
    return h;
}

fn titulo(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, label: []const u8) f32 {
    d.text(dl, ctx.ui.get(.semibold), 12, x, y, ctx.col(.muted), label);
    return 21;
}

fn nota(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, w: f32, texto: []const u8) f32 {
    return inbox.wrapText(dl, ctx.ui.get(.regular), 12, x, y, w, texto, 4, ctx.col(.muted)) + 8;
}

// --- O painel --------------------------------------------------------------------------------

pub fn draw(ctx: *d.Ctx, dl: *c.ImDrawList, g: *Dialogo, area: d.Rect) void {
    const x = area.x;
    const w = area.w;
    const Aba = struct { i: u8, pt: []const u8, en: []const u8 };
    const abas = [_]Aba{
        .{ .i = 0, .pt = "Estilo", .en = "Style" },
        .{ .i = 1, .pt = "Texto", .en = "Text" },
        .{ .i = 2, .pt = "Tempo", .en = "Time" },
        .{ .i = 3, .pt = "Imagem", .en = "Image" },
        .{ .i = 4, .pt = "Saída", .en = "Output" },
    };
    d.rect(dl, .{ .x = x, .y = area.y, .w = w, .h = 32 }, ctx.col(.rail), 8);
    // Uma imagem parada não tem tempo.
    const n: f32 = if (g.parada()) 4 else 5;
    const tw = (w - 4) / n;
    var ax = x + 2;
    for (abas) |ab| {
        if (ab.i == 2 and g.parada()) continue;
        const sr: d.Rect = .{ .x = ax, .y = area.y + 2, .w = tw, .h = 28 };
        ax += tw;
        qa.mark(sr, "gif-caption-tab:{d}", .{ab.i});
        if (segmento(ctx, dl, id_aba + ab.i, sr, i18n.tr(ab.pt, ab.en), g.aba == ab.i)) {
            g.aba = ab.i;
            g.rolagem = 0;
        }
    }

    // A aba que não cabe fica recortada na área dela e rola com a roda.
    const r: d.Rect = .{ .x = x - 4, .y = area.y + 40, .w = w + 8, .h = @max(area.h - 40, 1) };
    const sobra = @max(0, g.altura_aba - r.h);
    if (r.contains(ctx.mouse.x, ctx.mouse.y) and ctx.io.*.MouseWheel != 0 and !dropdown.anyOpen()) g.rolagem -= ctx.io.*.MouseWheel * 48;
    g.rolagem = std.math.clamp(g.rolagem, 0, sobra);
    const lw = if (sobra > 0) w - 8 else w;
    c.ImGui_PushClipRect(d.v(r.x, r.y), d.v(r.right(), r.bottom()), true);
    defer c.ImGui_PopClipRect();
    const y0 = r.y + 6 - g.rolagem;
    const on = g.editavel();
    const fim = switch (g.aba) {
        0 => abaEstilo(ctx, dl, g, x, y0, lw, on),
        1 => abaTexto(ctx, dl, g, x, y0, lw, on),
        2 => abaTempo(ctx, dl, g, x, y0, lw, on),
        3 => abaImagem(ctx, dl, g, x, y0, lw, on),
        else => abaSaida(ctx, dl, g, x, y0, lw, on),
    };
    g.altura_aba = fim - y0 + 10;
    if (sobra > 0) {
        const bh = @max(24, r.h * r.h / g.altura_aba);
        d.rect(dl, .{ .x = x + w - 3, .y = r.y + (r.h - bh) * g.rolagem / sobra, .w = 3, .h = bh }, ctx.col(.text).alpha(0.22), 1.5);
    }
}

// --- Estilo ------------------------------------------------------------------------------------

const mini_w: u32 = 216;
const mini_h: u32 = 128;
/// As miniaturas dos prontos: o texto delas em cada língua, sobre a imagem da pessoa.
var minis: [pj.prontos.len]struct { tex: ?*c.SDL_Texture = null, lingua: u64 = 0 } = @splat(.{});

/// A janela fechou: as texturas saem (fora do desenho).
pub fn fechar() void {
    dropTexture();
}

pub fn dropTexture() void {
    for (&minis) |*m| {
        if (m.tex) |t| c.SDL_DestroyTexture(t);
        m.* = .{};
    }
}

/// A camada do pronto `i` numa imagem pequena, pelo desenho de verdade.
fn fazerMini(ctx: *d.Ctx, i: usize, amostra: []const u8, amostra2: []const u8) ?[]u8 {
    const k = &pj.prontos[i];
    var p: pj.Projeto = .{ .modo = k.modo, .estilo = k.est };
    const out = alloc.alloc(u8, mini_w * mini_h * 4) catch return null;
    @memset(out, 0);
    var est = k.est;
    if (k.solto) |s0| {
        var s = s0;
        est = s.est;
        // Num quadradinho a letra tem de ser maior para dar para ler.
        s.tam = @max(s.tam * 1.5, 0.1);
        s.y = if (s.y > 0.7) 0.78 else if (s.y < 0.3) 0.24 else s.y;
        pj.porTexto(&s.texto, amostra);
        const fs = janela.fontesDe(ctx, &est);
        const l = lr.Letras.abrir(&fs) orelse return out;
        defer l.fechar();
        const sp = lr.solto(l, &s, mini_w, mini_h) orelse return out;
        defer sp.deinit();
        const c0 = sp.canto(s.x, s.y, mini_w, mini_h);
        pj.juntar(out, mini_w, mini_h, sp.px, sp.w, sp.h, @intFromFloat(@round(c0[0])), @intFromFloat(@round(c0[1])));
        return out;
    }
    p.ponta = .{ 0.3, 0.92 };
    pj.porTexto(&p.texto, amostra);
    if (k.modo == .impact) pj.porTexto(&p.texto_baixo, amostra2);
    if (k.modo == .recorte) p.texto = @splat(0);
    const fs = janela.fontesDe(ctx, &est);
    const l = lr.Letras.abrir(&fs) orelse return out;
    defer l.fechar();
    const cm = lr.principal(l, &p, fs.pesoUnico(), mini_w, mini_h) orelse return out;
    defer cm.deinit();
    pj.juntar(out, mini_w, mini_h, cm.px, cm.w, cm.h, 0, 0);
    return out;
}

fn abaEstilo(ctx: *d.Ctx, dl: *c.ImDrawList, g: *Dialogo, x: f32, y0: f32, w: f32, on: bool) f32 {
    var y = y0;
    const am1 = i18n.tr("Bom dia", "Good day");
    const am2 = i18n.tr("Boa noite", "Good night");
    const lingua = std.hash.Wyhash.hash(3, am1);
    const atual = pj.prontoAtual(&g.p, g.alvo);
    const cols: usize = if (w > 520) 5 else 3;
    const mw = (w - vao * @as(f32, @floatFromInt(cols - 1))) / @as(f32, @floatFromInt(cols));
    const mh = mw * mini_h / mini_w;
    const passo = mh + 24;
    // Uma miniatura nova por quadro: abrir a aba não trava.
    var fez = false;
    for (&pj.prontos, 0..) |*k, i| {
        const r: d.Rect = .{ .x = x + @as(f32, @floatFromInt(i % cols)) * (mw + vao), .y = y + @as(f32, @floatFromInt(i / cols)) * passo, .w = mw, .h = mh };
        qa.mark(r, "gif-caption-style:{s}", .{k.id});
        if (minis[i].lingua != lingua) {
            if (fez) anim.at(ctx.now_ms + 16) else {
                fez = true;
                minis[i].lingua = lingua;
                if (fazerMini(ctx, i, am1, am2)) |px| {
                    defer alloc.free(px);
                    janela.enviarPixels(ctx, &minis[i].tex, mini_w, mini_h, px);
                }
            }
        }
        const hb = d.hit(ctx, id_pronto + i, .{ .x = r.x, .y = r.y, .w = r.w, .h = passo - 4 });
        fundoMini(ctx, dl, g, r);
        if (minis[i].tex) |t| c.ImDrawList_AddImageRounded(dl, janela.ref(t), d.v(r.x, r.y), d.v(r.right(), r.bottom()), d.v(0, 0), d.v(1, 1), 0xFFFFFFFF, 6, 0);
        const sel = atual == i;
        d.border(dl, r, if (sel) ctx.col(.accent) else if (hb.hovered and on) ctx.col(.text).alpha(0.5) else ctx.col(.border), 6, if (sel) 2 else 1);
        const f = ctx.ui.get(.medium);
        const nome = i18n.tr(k.pt, k.en);
        _ = d.textClipped(dl, f, 11.5, r.x + @max(0, (r.w - d.width(f, 11.5, nome)) / 2), r.bottom() + 3, if (sel) ctx.col(.text) else ctx.col(.muted), nome, r.w);
        if (on and hb.clicked) {
            g.alvo = pj.aplicarPronto(&g.p, k, g.alvo);
            g.trocou();
        }
    }
    y += @as(f32, @floatFromInt((pj.prontos.len + cols - 1) / cols)) * passo + 6;

    // O que é só do formato de agora.
    const e = &g.p.estilo;
    if (g.alvo != .principal) return y;
    if (g.p.modo == .balao) {
        y += titulo(ctx, dl, x, y, i18n.tr("Balão", "Bubble"));
        const formas = [_]struct { t: lc.TipoBalao, pt: []const u8, en: []const u8 }{
            .{ .t = .quadrinho, .pt = "Quadrinho", .en = "Comic" },
            .{ .t = .pensamento, .pt = "Nuvem", .en = "Thought" },
            .{ .t = .grito, .pt = "Grito", .en = "Shout" },
            .{ .t = .moderno, .pt = "Pílula", .en = "Pill" },
        };
        const gr: Grade = .{ .x = x, .y = y, .w = w, .cols = 4 };
        for (formas, 0..) |fm, i| {
            qa.mark(gr.casa(i), "gif-caption-bubble:{s}", .{@tagName(fm.t)});
            if (chip(ctx, dl, id_chip + i, gr.casa(i), i18n.tr(fm.pt, fm.en), e.tipo_balao == fm.t, on)) e.tipo_balao = fm.t;
        }
        y += gr.altura(4) - 8;
        const g2: Grade = .{ .x = x, .y = y, .w = w, .cols = 2 };
        if (chip(ctx, dl, id_chip + 5, g2.casa(0), i18n.tr("Sombra do balão", "Bubble shadow"), e.sombra, on)) e.sombra = !e.sombra;
        // Volta o balão para o lugar automático (no alto, acima da ponta).
        if (chip(ctx, dl, id_chip + 6, g2.casa(1), i18n.tr("Posição automática", "Auto position"), g.p.balao_pos == null, on)) g.p.balao_pos = null;
        y += g2.altura(2);
    } else if (g.p.modo == .meme or g.p.modo == .recorte) {
        y += titulo(ctx, dl, x, y, i18n.tr("Posição", "Position"));
        const g2: Grade = .{ .x = x, .y = y, .w = w, .cols = 2 };
        qa.mark(g2.casa(1), "gif-caption-pos:bottom", .{});
        if (chip(ctx, dl, id_chip + 5, g2.casa(0), i18n.tr("Em cima", "Top"), !e.barra_embaixo, on)) e.barra_embaixo = false;
        if (chip(ctx, dl, id_chip + 6, g2.casa(1), i18n.tr("Embaixo", "Bottom"), e.barra_embaixo, on)) e.barra_embaixo = true;
        y += g2.altura(2);
    }
    return y;
}

/// A imagem da pessoa enchendo a miniatura (ou um cinza, antes de ela chegar).
fn fundoMini(ctx: *d.Ctx, dl: *c.ImDrawList, g: *const Dialogo, r: d.Rect) void {
    const t = g.quadro_tex orelse return d.rect(dl, r, ctx.col(.rail).mix(ctx.col(.text), 0.25), 6);
    const s = janela.dimsSaida(g);
    const prop = @as(f32, @floatFromInt(s[0])) / @as(f32, @floatFromInt(s[1]));
    const alvo = r.w / r.h;
    // Quanto da imagem aparece em cada lado.
    const fw = if (prop > alvo) alvo / prop else 1;
    const fh = if (prop > alvo) 1 else prop / alvo;
    var uv: [4][2]f32 = undefined;
    for ([4][2]f32{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }, 0..) |q, i| uv[i] = pj.origemDaSaida(&g.p, 0.5 + (q[0] - 0.5) * fw, 0.5 + (q[1] - 0.5) * fh);
    c.ImDrawList_AddImageQuadEx(dl, janela.ref(t), d.v(r.x, r.y), d.v(r.right(), r.y), d.v(r.right(), r.bottom()), d.v(r.x, r.bottom()), d.v(uv[0][0], uv[0][1]), d.v(uv[1][0], uv[1][1]), d.v(uv[2][0], uv[2][1]), d.v(uv[3][0], uv[3][1]), 0xFFFFFFFF);
}

// --- Texto ---------------------------------------------------------------------------------------

const paleta = [_]u32{ 0xFFFFFF, 0x111116, 0xFFE600, 0xFF4D6D, 0x5865F2, 0x2ECC71, 0x00E5FF, 0xFF8C00, 0xB565FF, 0x313338 };
const chave_fonte: usize = 0x1E6E_DA01;

fn abaTexto(ctx: *d.Ctx, dl: *c.ImDrawList, g: *Dialogo, x: f32, y0: f32, w: f32, on: bool) f32 {
    var y = y0;
    const e = g.estilo();
    const s = g.solto();
    var ctl = lc.controles(g.p.modo, g.pesoUnico());
    if (s) |k| {
        ctl.fundo = k.fundo;
        ctl.opacidade = k.fundo;
    }

    y += titulo(ctx, dl, x, y, i18n.tr("Fonte", "Font"));
    const nomes = [_]struct { pt: []const u8, en: []const u8 }{
        .{ .pt = "Meme", .en = "Impact" },
        .{ .pt = "Sem serifa", .en = "Sans" },
        .{ .pt = "Serifada", .en = "Serif" },
        .{ .pt = "Mono", .en = "Mono" },
        .{ .pt = "Quadrinho", .en = "Comic" },
    };
    const gf: Grade = .{ .x = x, .y = y, .w = w, .cols = 3 };
    for (nomes, 0..) |nm, i| {
        qa.mark(gf.casa(i), "gif-caption-font:{d}", .{i});
        if (chip(ctx, dl, id_chip + 10 + i, gf.casa(i), i18n.tr(nm.pt, nm.en), e.fonte == i, on)) {
            e.fonte = @intCast(i);
            e.familia = @splat(0);
        }
    }
    // As do sistema, numa lista com o nome de cada uma.
    const fr = gf.casa(5);
    qa.mark(fr, "gif-caption-font-system", .{});
    const da_lista = e.fonte == lc.fonte_sistema;
    if (chip(ctx, dl, id_chip + 16, fr, if (da_lista) e.nomeFamilia() else i18n.tr("Outra…", "Other…"), da_lista, on)) dropdown.toggle(chave_fonte);
    listaFontes(ctx, g, e, .{ .x = x, .y = fr.y, .w = w, .h = fr.h });
    y += gf.altura(6);

    // Cores: de quem, a paleta e o hex.
    y += titulo(ctx, dl, x, y, i18n.tr("Cores", "Colors"));
    y += presets(ctx, dl, g, e, ctl.fundo, x, y, w, on);
    if (!ctl.fundo and g.cor_alvo == 1) g.cor_alvo = 0;
    const alvos = [_]struct { pt: []const u8, en: []const u8, i: u8 }{
        .{ .pt = "Texto", .en = "Text", .i = 0 },
        .{ .pt = "Fundo", .en = "Fill", .i = 1 },
        .{ .pt = "Contorno", .en = "Outline", .i = 2 },
    };
    const ga: Grade = .{ .x = x, .y = y, .w = w, .cols = if (ctl.fundo) 3 else 2 };
    var na: usize = 0;
    for (alvos) |al| {
        if (al.i == 1 and !ctl.fundo) continue;
        const r = ga.casa(na);
        na += 1;
        qa.mark(r, "gif-caption-color:{d}", .{al.i});
        if (chip(ctx, dl, id_cor + al.i, r, i18n.tr(al.pt, al.en), g.cor_alvo == al.i, on)) g.cor_alvo = al.i;
    }
    y += ga.h + vao + 2;
    const cor = switch (g.cor_alvo) {
        0 => &e.cor_texto,
        1 => &e.cor_fundo,
        else => &e.cor_borda,
    };
    const np: f32 = @floatFromInt(paleta.len);
    const sw = (w - 4 * (np - 1)) / np;
    for (paleta, 0..) |hex, i| {
        const sr: d.Rect = .{ .x = x + @as(f32, @floatFromInt(i)) * (sw + 4), .y = y, .w = sw, .h = 24 };
        const hb = d.hit(ctx, id_cor + 4 + i, sr);
        const sel = cor.* == hex;
        d.rect(dl, sr, d.Rgba.hex(hex), 6);
        d.border(dl, sr, if (sel) ctx.col(.accent) else ctx.col(.text).alpha(if (hb.hovered and on) 0.6 else 0.2), 6, if (sel) 2.2 else 1);
        if (on and hb.clicked) usarCor(g, e, cor, hex);
    }
    y += 31;
    if (cor.* != g.hex_cor_sync or g.cor_alvo != g.hex_alvo_sync) {
        @memset(&g.hex_buf, 0);
        _ = std.fmt.bufPrint(&g.hex_buf, "#{X:0>6}", .{cor.* & 0xFFFFFF}) catch {};
        g.hex_cor_sync = cor.*;
        g.hex_alvo_sync = g.cor_alvo;
    }
    const sq: d.Rect = .{ .x = x, .y = y, .w = 30, .h = 30 };
    d.rect(dl, sq, d.Rgba.hex(cor.*), 7);
    d.border(dl, sq, ctx.col(.text).alpha(0.2), 7, 1);
    const hr: d.Rect = .{ .x = x + 36, .y = y, .w = w - 36, .h = 30 };
    qa.mark(hr, "gif-caption-hex", .{});
    _ = forum.textInput(ctx, dl, hr, "##legenda-hex", "#RRGGBB", &g.hex_buf, if (on) 0 else c.ImGuiInputTextFlags_ReadOnly);
    if (on) if (lc.parseHex(std.mem.sliceTo(&g.hex_buf, 0))) |v| if (v != cor.*) {
        usarCor(g, e, cor, v);
        g.hex_cor_sync = v;
    };
    y += 42;

    // O tamanho, o contorno e o resto.
    if (s) |k| {
        var tam = k.tam / 0.085;
        const antes = tam;
        y += ajustePct(ctx, dl, id_ajuste, x, y, w, i18n.tr("Tamanho", "Size"), &tam, pj.tam_min / 0.085, pj.tam_max / 0.085, on);
        if (tam != antes) k.tam = std.math.clamp(tam * 0.085, pj.tam_min, pj.tam_max);
        y += ajustePct(ctx, dl, id_ajuste + 1, x, y, w, i18n.tr("Largura antes de quebrar", "Width before wrapping"), &k.largura, 0.15, 1, on);
    } else {
        var auto: [48]u8 = undefined;
        const lbl = if (e.escala_fonte == 1) i18n.fmt(&auto, "Tamanho (automático)", "Size (automatic)", .{}) else i18n.tr("Tamanho", "Size");
        y += ajustePct(ctx, dl, id_ajuste, x, y, w, lbl, &e.escala_fonte, 0.5, 2, on);
    }
    y += ajusteInt(ctx, dl, id_ajuste + 2, x, y, w, i18n.tr("Contorno", "Outline"), " px", &e.contorno, 8, on);
    if (ctl.opacidade) y += ajusteInt(ctx, dl, id_ajuste + 3, x, y, w, i18n.tr("Opacidade do fundo", "Fill opacity"), "%", &e.opacidade_fundo, 100, on);
    y += ajustePct(ctx, dl, id_ajuste + 4, x, y, w, i18n.tr("Entrelinha", "Line height"), &e.entrelinha, 0.9, 1.6, on);
    if (s == null or ctl.fundo) y += ajustePct(ctx, dl, id_ajuste + 5, x, y, w, i18n.tr("Margem", "Padding"), &e.respiro, 0.5, 1.8, on);

    y += titulo(ctx, dl, x, y, i18n.tr("Alinhamento", "Alignment"));
    const als = [_]struct { a: lc.Alinhamento, pt: []const u8, en: []const u8 }{
        .{ .a = .esquerda, .pt = "Esquerda", .en = "Left" },
        .{ .a = .centro, .pt = "Centro", .en = "Center" },
        .{ .a = .direita, .pt = "Direita", .en = "Right" },
    };
    const gal: Grade = .{ .x = x, .y = y, .w = w, .cols = 3 };
    for (als, 0..) |al, i| {
        qa.mark(gal.casa(i), "gif-caption-align:{s}", .{@tagName(al.a)});
        if (chip(ctx, dl, id_chip + 20 + i, gal.casa(i), i18n.tr(al.pt, al.en), e.alinhamento == al.a, on)) e.alinhamento = al.a;
    }
    y += gal.altura(3) - 8;
    // Numa fonte de um peso só (Impact, Anton…) o negrito não muda nada: some.
    const gd: Grade = .{ .x = x, .y = y, .w = w, .cols = 2 };
    var i: usize = 0;
    qa.mark(gd.casa(i), "gif-caption-caps", .{});
    if (chip(ctx, dl, id_chip + 24, gd.casa(i), i18n.tr("Maiúsculas", "Uppercase"), e.maiusculas, on)) e.maiusculas = !e.maiusculas;
    i += 1;
    if (ctl.negrito) {
        if (chip(ctx, dl, id_chip + 25, gd.casa(i), i18n.tr("Negrito", "Bold"), e.negrito, on)) e.negrito = !e.negrito;
        i += 1;
    }
    qa.mark(gd.casa(i), "gif-caption-shadow", .{});
    if (chip(ctx, dl, id_chip + 26, gd.casa(i), i18n.tr("Sombra", "Shadow"), e.sombra_texto, on)) e.sombra_texto = !e.sombra_texto;
    i += 1;
    if (s) |k| {
        qa.mark(gd.casa(i), "gif-caption-box", .{});
        if (chip(ctx, dl, id_chip + 27, gd.casa(i), i18n.tr("Caixa atrás", "Box behind"), k.fundo, on)) k.fundo = !k.fundo;
        i += 1;
    }
    return y + gd.altura(i);
}

/// Escolher a cor do contorno sem contorno nenhum não mostraria nada: ele aparece.
fn usarCor(g: *const Dialogo, e: *lc.Estilo, cor: *u32, v: u32) void {
    cor.* = v;
    if (g.cor_alvo == 2 and e.contorno == 0 and (g.alvo != .principal or (g.p.modo != .balao and g.p.modo != .recorte))) e.contorno = 2;
}

fn listaFontes(ctx: *d.Ctx, g: *Dialogo, e: *lc.Estilo, ancora: d.Rect) void {
    if (!dropdown.isOpen(chave_fonte)) return;
    const nomes = fonts.installedNames();
    const lh: f32 = 28;
    var at: f32 = 0;
    for (nomes, 0..) |n, i| if (std.mem.eql(u8, n, e.nomeFamilia())) {
        at = @as(f32, @floatFromInt(i)) * lh;
    };
    var dd = dropdown.beginAt(ctx, chave_fonte, ancora, ancora.w, @as(f32, @floatFromInt(@max(nomes.len, 1))) * lh, at) orelse return;
    defer dd.end();
    if (nomes.len == 0) {
        const row = dd.row(lh, false);
        d.text(dd.dl, ctx.ui.get(.regular), 13, row.rect.x + 8, d.centerY(row.rect, 13), ctx.col(.muted), i18n.tr("Nenhuma fonte encontrada no sistema.", "No fonts found on the system."));
        return;
    }
    for (nomes) |n| {
        // São centenas: só as linhas à vista viram área de clique e texto.
        if (dd.y + lh < dd.rect.y or dd.y > dd.rect.bottom()) {
            dd.y += lh;
            dd.next_id += 1;
            continue;
        }
        const sel = e.fonte == lc.fonte_sistema and std.mem.eql(u8, n, e.nomeFamilia());
        const row = dd.row(lh, sel);
        _ = d.textClipped(dd.dl, ctx.ui.get(.regular), 13, row.rect.x + 8, d.centerY(row.rect, 13), ctx.col(.text), n, row.rect.w - 16);
        if (row.hit.clicked and g.editavel()) {
            e.porFamilia(n);
            dropdown.close();
        }
    }
}

const Pres = struct { pt: []const u8, en: []const u8, txt: u32, bg: u32, brd: u32, cont: u8 };
const presets_fundo = [_]Pres{
    .{ .pt = "Clássico", .en = "Classic", .txt = 0x111116, .bg = 0xFFFFFF, .brd = 0x18181F, .cont = 0 },
    .{ .pt = "Escuro", .en = "Dark", .txt = 0xFFFFFF, .bg = 0x1A1B20, .brd = 0x3A3C46, .cont = 0 },
    .{ .pt = "Roxo", .en = "Blurple", .txt = 0xFFFFFF, .bg = 0x2B2D31, .brd = 0x5865F2, .cont = 0 },
    .{ .pt = "Amarelo", .en = "Yellow", .txt = 0xFFE600, .bg = 0x111116, .brd = 0x000000, .cont = 3 },
    .{ .pt = "Néon", .en = "Neon", .txt = 0x00F5FF, .bg = 0x0D0E1B, .brd = 0xFF2A85, .cont = 2 },
    .{ .pt = "Verde", .en = "Matrix", .txt = 0x39FF14, .bg = 0x09110A, .brd = 0x1E6B24, .cont = 1 },
};
/// Sem fundo: a bolinha mostra o contorno em volta da letra.
const presets_texto = [_]Pres{
    .{ .pt = "Clássico", .en = "Classic", .txt = 0xFFFFFF, .bg = 0x000000, .brd = 0x000000, .cont = 3 },
    .{ .pt = "Escuro", .en = "Dark", .txt = 0x111116, .bg = 0xFFFFFF, .brd = 0xFFFFFF, .cont = 3 },
    .{ .pt = "Roxo", .en = "Blurple", .txt = 0xFFFFFF, .bg = 0x5865F2, .brd = 0x5865F2, .cont = 3 },
    .{ .pt = "Amarelo", .en = "Yellow", .txt = 0xFFE600, .bg = 0x000000, .brd = 0x000000, .cont = 3 },
    .{ .pt = "Néon", .en = "Neon", .txt = 0x00F5FF, .bg = 0xFF2A85, .brd = 0xFF2A85, .cont = 2 },
    .{ .pt = "Verde", .en = "Matrix", .txt = 0x39FF14, .bg = 0x09110A, .brd = 0x09110A, .cont = 2 },
};

fn presets(ctx: *d.Ctx, dl: *c.ImDrawList, g: *Dialogo, e: *lc.Estilo, fundo: bool, x: f32, y: f32, w: f32, on: bool) f32 {
    const lista: []const Pres = if (fundo) &presets_fundo else &presets_texto;
    const gr: Grade = .{ .x = x, .y = y, .w = w, .cols = 3 };
    for (lista, 0..) |pr, i| {
        const r = gr.casa(i);
        qa.mark(r, "gif-caption-preset:{d}", .{i});
        const sel = e.cor_texto == pr.txt and e.cor_borda == pr.brd and e.contorno == pr.cont and (!fundo or e.cor_fundo == pr.bg);
        const hb = d.hit(ctx, id_chip + 30 + i, r);
        d.rect(dl, r, if (sel) ctx.col(.accent).alpha(0.20) else if (hb.hovered and on) ctx.col(.hover) else ctx.col(.rail).alpha(0.55), 7);
        d.border(dl, r, if (sel) ctx.col(.accent) else ctx.col(.border), 7, if (sel) 1.2 else 1);
        const px = r.x + 14;
        const py = r.y + r.h / 2;
        d.circle(dl, px, py, 6.5, d.Rgba.hex(pr.bg));
        c.ImDrawList_AddCircleEx(dl, d.v(px, py), 6.5, d.Rgba.hex(pr.brd).u(), 0, 1.3, 0);
        d.circle(dl, px, py, 2.8, d.Rgba.hex(pr.txt));
        _ = d.textClipped(dl, ctx.ui.get(.medium), 12, r.x + 26, d.centerY(r, 12), if (sel) ctx.col(.text) else ctx.col(.muted), i18n.tr(pr.pt, pr.en), r.w - 30);
        if (on and hb.clicked) {
            e.cor_texto = pr.txt;
            if (fundo) e.cor_fundo = pr.bg;
            e.cor_borda = pr.brd;
            e.contorno = pr.cont;
            g.hex_cor_sync = 0xFFFF_FFFF;
        }
    }
    return gr.altura(lista.len);
}

// --- Tempo ----------------------------------------------------------------------------------------

fn abaTempo(ctx: *d.Ctx, dl: *c.ImDrawList, g: *Dialogo, x: f32, y0: f32, w: f32, on: bool) f32 {
    var y = y0;
    const e = &g.p.estilo;
    y += titulo(ctx, dl, x, y, i18n.tr("Velocidade", "Speed"));
    const vels = [_]f32{ 0.25, 0.5, 0.75, 1, 1.5, 2, 3, 4 };
    const gv: Grade = .{ .x = x, .y = y, .w = w, .cols = 4 };
    for (vels, 0..) |v, i| {
        var b: [16]u8 = undefined;
        qa.mark(gv.casa(i), "gif-caption-speed:{d}", .{i});
        if (chip(ctx, dl, id_chip + 40 + i, gv.casa(i), std.fmt.bufPrint(&b, "{d}×", .{v}) catch "", @abs(e.velocidade - v) < 0.05, on)) e.velocidade = v;
    }
    y += gv.altura(vels.len);

    y += titulo(ctx, dl, x, y, i18n.tr("Reprodução", "Playback"));
    const reps = [_]struct { r: lc.Reproducao, pt: []const u8, en: []const u8 }{
        .{ .r = .normal, .pt = "Normal", .en = "Normal" },
        .{ .r = .reverso, .pt = "Ao contrário", .en = "Reverse" },
        .{ .r = .vai_volta, .pt = "Vai e volta", .en = "Boomerang" },
    };
    const gr: Grade = .{ .x = x, .y = y, .w = w, .cols = 3 };
    for (reps, 0..) |rp, i| {
        qa.mark(gr.casa(i), "gif-caption-rep:{s}", .{@tagName(rp.r)});
        if (chip(ctx, dl, id_chip + 50 + i, gr.casa(i), i18n.tr(rp.pt, rp.en), e.reproducao == rp.r, on)) e.reproducao = rp.r;
    }
    y += gr.altura(3);
    if (!g.aberto.ok) return y;

    const total = g.aberto.total_ms;
    const agora = janela.agoraMs(g);
    y += titulo(ctx, dl, x, y, i18n.tr("Trecho do GIF", "Part of the GIF"));
    const tr = g.p.trecho(total);
    y += intervalo(ctx, dl, x, y, w, tr, total);
    const g2: Grade = .{ .x = x, .y = y, .w = w, .cols = 2 };
    qa.mark(g2.casa(0), "gif-caption-trim:start", .{});
    qa.mark(g2.casa(1), "gif-caption-trim:end", .{});
    qa.mark(g2.casa(2), "gif-caption-trim:all", .{});
    if (chip(ctx, dl, id_chip + 54, g2.casa(0), i18n.tr("Começar aqui", "Start here"), false, on)) por(&g.p.ini_ms, &g.p.fim_ms, pj.moverPonta(tr, 0, agora, total, 100));
    if (chip(ctx, dl, id_chip + 55, g2.casa(1), i18n.tr("Acabar aqui", "End here"), false, on)) por(&g.p.ini_ms, &g.p.fim_ms, pj.moverPonta(tr, 1, agora, total, 100));
    if (chip(ctx, dl, id_chip + 56, g2.casa(2), i18n.tr("O GIF inteiro", "The whole GIF"), g.p.ini_ms == 0 and g.p.fim_ms == 0, on)) por(&g.p.ini_ms, &g.p.fim_ms, .{ 0, 0 });
    y += g2.altura(3);

    y += titulo(ctx, dl, x, y, i18n.tr("Quando este texto aparece", "When this text shows"));
    const ini, const fim = janela.janelaDoAlvo(g);
    const jt = pj.janela(ini.*, fim.*, total);
    y += intervalo(ctx, dl, x, y, w, jt, total);
    const g3: Grade = .{ .x = x, .y = y, .w = w, .cols = 2 };
    qa.mark(g3.casa(0), "gif-caption-show:start", .{});
    qa.mark(g3.casa(1), "gif-caption-show:end", .{});
    qa.mark(g3.casa(2), "gif-caption-show:all", .{});
    if (chip(ctx, dl, id_chip + 57, g3.casa(0), i18n.tr("Aparecer aqui", "Show from here"), false, on)) por(ini, fim, pj.moverPonta(jt, 0, agora, total, 100));
    if (chip(ctx, dl, id_chip + 58, g3.casa(1), i18n.tr("Sumir aqui", "Hide from here"), false, on)) por(ini, fim, pj.moverPonta(jt, 1, agora, total, 100));
    if (chip(ctx, dl, id_chip + 59, g3.casa(2), i18n.tr("O tempo todo", "All the time"), ini.* == 0 and fim.* == 0, on)) por(ini, fim, .{ 0, 0 });
    y += g3.altura(3);
    y += nota(ctx, dl, x, y, w, i18n.tr("“Aqui” é onde a prévia está: pause (Espaço) e arraste a linha do tempo.", "“Here” is where the preview is: pause (Space) and drag the timeline."));
    return y;
}

fn por(ini: *u32, fim: *u32, v: [2]u32) void {
    ini.* = v[0];
    fim.* = v[1];
}

fn intervalo(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, w: f32, tr: [2]u32, total: u32) f32 {
    var b1: [24]u8 = undefined;
    var b2: [24]u8 = undefined;
    var b3: [24]u8 = undefined;
    var b: [96]u8 = undefined;
    const t = i18n.fmt(&b, "de {s} a {s} (de {s})", "{s} to {s} (of {s})", .{ janela.tempo(&b1, tr[0]), janela.tempo(&b2, tr[1]), janela.tempo(&b3, total) });
    _ = d.textClipped(dl, ctx.ui.get(.regular), 12.5, x, y, ctx.col(.text), t, w);
    return 23;
}

// --- Imagem -----------------------------------------------------------------------------------------

fn abaImagem(ctx: *d.Ctx, dl: *c.ImDrawList, g: *Dialogo, x: f32, y0: f32, w: f32, on: bool) f32 {
    var y = y0;
    const e = &g.p.estilo;
    const g2: Grade = .{ .x = x, .y = y + 21, .w = w, .cols = 2, .h = 30 };
    y += titulo(ctx, dl, x, y, i18n.tr("Cortar", "Crop"));
    qa.mark(g2.casa(0), "gif-caption-crop", .{});
    qa.mark(g2.casa(1), "gif-caption-crop-reset", .{});
    if (chip(ctx, dl, id_chip + 60, g2.casa(0), if (g.cortando) i18n.tr("Pronto", "Done") else i18n.tr("Cortar na prévia", "Crop on the preview"), g.cortando, on and g.aberto.ok)) g.cortando = !g.cortando;
    const inteiro = std.meta.eql(g.p.corte, pj.corte_inteiro);
    if (chip(ctx, dl, id_chip + 61, g2.casa(1), i18n.tr("Imagem inteira", "Whole image"), inteiro, on)) {
        g.p.corte = pj.corte_inteiro;
        g.proporcao = 0;
    }
    y += g2.altura(2) - 8;
    if (g.cortando) {
        const props = [_]struct { v: f32, nome: []const u8 }{
            .{ .v = 0, .nome = "" },
            .{ .v = 1, .nome = "1:1" },
            .{ .v = 4.0 / 3.0, .nome = "4:3" },
            .{ .v = 16.0 / 9.0, .nome = "16:9" },
            .{ .v = 9.0 / 16.0, .nome = "9:16" },
        };
        const gp: Grade = .{ .x = x, .y = y, .w = w, .cols = 5 };
        for (props, 0..) |pr, i| {
            qa.mark(gp.casa(i), "gif-caption-ratio:{d}", .{i});
            if (chip(ctx, dl, id_chip + 62 + i, gp.casa(i), if (i == 0) i18n.tr("Livre", "Free") else pr.nome, @abs(g.proporcao - pr.v) < 0.001, on)) {
                g.proporcao = pr.v;
                if (janela.proporcaoDoCorte(g)) |k| g.p.corte = pj.corteNaProporcao(g.p.corte, k);
            }
        }
        y += gp.altura(5);
    } else y += 8;

    y += titulo(ctx, dl, x, y, i18n.tr("Girar e espelhar", "Rotate and flip"));
    const gg: Grade = .{ .x = x, .y = y, .w = w, .cols = 2 };
    qa.mark(gg.casa(0), "gif-caption-rotate:left", .{});
    qa.mark(gg.casa(1), "gif-caption-rotate:right", .{});
    qa.mark(gg.casa(2), "gif-caption-flip:h", .{});
    qa.mark(gg.casa(3), "gif-caption-flip:v", .{});
    if (chip(ctx, dl, id_chip + 70, gg.casa(0), i18n.tr("Para a esquerda", "Left 90°"), false, on)) pj.girarEsquerda(&g.p);
    if (chip(ctx, dl, id_chip + 71, gg.casa(1), i18n.tr("Para a direita", "Right 90°"), false, on)) pj.girarDireita(&g.p);
    if (chip(ctx, dl, id_chip + 72, gg.casa(2), i18n.tr("Na horizontal", "Horizontal"), e.espelhar, on)) pj.espelharH(&g.p);
    if (chip(ctx, dl, id_chip + 73, gg.casa(3), i18n.tr("Na vertical", "Vertical"), e.espelhar_v, on)) pj.espelharV(&g.p);
    y += gg.altura(4);

    y += titulo(ctx, dl, x, y, i18n.tr("Filtro de cor", "Color filter"));
    const filtros = [_]struct { f: lc.FiltroCor, pt: []const u8, en: []const u8 }{
        .{ .f = .nenhum, .pt = "Nenhum", .en = "None" },
        .{ .f = .deepfry, .pt = "Frito", .en = "Deep Fry" },
        .{ .f = .pb, .pt = "Preto e branco", .en = "B&W" },
        .{ .f = .inverter, .pt = "Negativo", .en = "Invert" },
        .{ .f = .sepia, .pt = "Sépia", .en = "Sepia" },
        .{ .f = .triggered, .pt = "Pistola", .en = "Triggered" },
    };
    const gc: Grade = .{ .x = x, .y = y, .w = w, .cols = 3 };
    for (filtros, 0..) |fl, i| {
        qa.mark(gc.casa(i), "gif-caption-filter:{s}", .{@tagName(fl.f)});
        if (chip(ctx, dl, id_chip + 76 + i, gc.casa(i), i18n.tr(fl.pt, fl.en), e.filtro == fl.f, on)) e.filtro = fl.f;
    }
    y += gc.altura(filtros.len);
    if (!g.parada()) y += ajusteInt(ctx, dl, id_ajuste + 8, x, y, w, i18n.tr("Tremor", "Shake"), "%", &e.tremor, 100, on);
    return y;
}

// --- Saída -------------------------------------------------------------------------------------------

fn abaSaida(ctx: *d.Ctx, dl: *c.ImDrawList, g: *Dialogo, x: f32, y0: f32, w: f32, on: bool) f32 {
    var y = y0;
    y += titulo(ctx, dl, x, y, i18n.tr("Lado maior da imagem", "Longest side"));
    const lados_gif = [_]u16{ 240, 320, 480, 640 };
    const lados_img = [_]u16{ 480, 720, 1080, 1600 };
    const lados: []const u16 = if (g.parada()) &lados_img else &lados_gif;
    const lado = if (g.parada()) &g.p.lado_img else &g.p.lado_gif;
    const gl: Grade = .{ .x = x, .y = y, .w = w, .cols = 4 };
    for (lados, 0..) |l, i| {
        var b: [16]u8 = undefined;
        qa.mark(gl.casa(i), "gif-caption-side:{d}", .{l});
        if (chip(ctx, dl, id_chip + 84 + i, gl.casa(i), std.fmt.bufPrint(&b, "{d} px", .{l}) catch "", lado.* == l, on)) lado.* = l;
    }
    y += gl.altura(4) - 4;
    if (g.aberto.ok) {
        const maior = @as(f32, @floatFromInt(@max(g.aberto.w, g.aberto.h))) * @max(g.p.corte[2], g.p.corte[3]);
        if (maior < @as(f32, @floatFromInt(lado.*)) - 1) y += nota(ctx, dl, x, y, w, i18n.tr("O original é menor que isso: sai no tamanho dele, sem esticar.", "The original is smaller than that: it comes out at its own size, not stretched."));
    }

    if (!g.parada()) {
        y += 4;
        y += titulo(ctx, dl, x, y, i18n.tr("Qualidade", "Quality"));
        const qs = [_]struct { q: pj.Qualidade, pt: []const u8, en: []const u8 }{
            .{ .q = .alta, .pt = "Alta", .en = "High" },
            .{ .q = .media, .pt = "Média", .en = "Medium" },
            .{ .q = .leve, .pt = "Leve", .en = "Light" },
        };
        const gq: Grade = .{ .x = x, .y = y, .w = w, .cols = 3 };
        for (qs, 0..) |q, i| {
            qa.mark(gq.casa(i), "gif-caption-quality:{s}", .{@tagName(q.q)});
            if (chip(ctx, dl, id_chip + 90 + i, gq.casa(i), i18n.tr(q.pt, q.en), g.p.qualidade == q.q, on)) g.p.qualidade = q.q;
        }
        y += gq.altura(3) - 4;
        y += nota(ctx, dl, x, y, w, switch (g.p.qualidade) {
            .alta => i18n.tr("Até 256 cores por quadro.", "Up to 256 colors per frame."),
            .media => i18n.tr("Até 128 cores por quadro, num arquivo menor.", "Up to 128 colors per frame, in a smaller file."),
            .leve => i18n.tr("Até 64 cores por quadro: o menor arquivo, com faixas de cor.", "Up to 64 colors per frame: the smallest file, with color banding."),
        });
    }

    // O arquivo como vai sair.
    y += 4;
    y += titulo(ctx, dl, x, y, i18n.tr("Arquivo", "File"));
    const cx: d.Rect = .{ .x = x, .y = y, .w = w, .h = 62 };
    d.rect(dl, cx, ctx.col(.rail).alpha(0.55), 8);
    d.border(dl, cx, ctx.col(.border), 8, 1);
    var rb: [96]u8 = undefined;
    const r = janela.resumo(&rb, g);
    _ = d.textClipped(dl, ctx.ui.get(.semibold), 15, x + 14, y + 11, ctx.col(.text), if (r.len > 0) r else "…", w - 28);
    var lb: [96]u8 = undefined;
    const linha = if (g.resultado()) |f|
        (if (g.parada()) i18n.tr("PNG, com todas as cores", "PNG, with every color") else i18n.fmt(&lb, "GIF com {d} quadros", "GIF with {d} frames", .{f.quadros}))
    else if (g.grande) i18n.tr("Não coube no limite", "Didn't fit the limit") else i18n.tr("O tamanho aparece quando você para de mexer", "The size shows up when you stop editing");
    _ = d.textClipped(dl, ctx.ui.get(.regular), 12, x + 14, y + 35, ctx.col(.muted), linha, w - 28);
    y += cx.h + 12;
    var nb: [160]u8 = undefined;
    y += nota(ctx, dl, x, y, w, i18n.fmt(&nb, "Passando de {d} MB, ele diminui sozinho até caber.", "Over {d} MB, it shrinks on its own until it fits.", .{janela.limite / (1024 * 1024)}));
    return y;
}
