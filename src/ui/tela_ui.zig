//! A nossa tela (Go Live), do lado da tela: o botão "Compartilhar a tela" da barra da call
//! (apagado com o porquê quando não dá), o painel que ele abre (a fonte: no Linux a escolha é
//! do sistema, no Windows a lista de monitores e janelas daqui; a qualidade, com as de
//! Nitro trancadas para quem não tem; compartilhar o som; Transmitir), e, no ar: "Você está
//! ao vivo", quantos assistem, pausar e voltar, parar; e a nossa transmissão em foco no
//! lugar da grade (com Voltar à grade), desenhada por ui/video_chamada.zig.
//!
//! Quem liga, pausa e para é o app (app_tela.zig); a captura é de net/tela_envia.zig.
const std = @import("std");
const c = @import("c");
const d = @import("draw.zig");
const i18n = @import("i18n.zig");
const qa = @import("qa.zig");
const anim = @import("anim.zig");
const popup = @import("popup.zig");
const sys = @import("../platform/sys.zig");
const ffmpeg = @import("../platform/ffmpeg.zig");
const tela = @import("../platform/tela.zig");
const tf = @import("../core/tela_formato.zig");
const tr = @import("../core/transmissao.zig");
const tela_envia = @import("../net/tela_envia.zig");
const video_chamada = @import("video_chamada.zig");

/// Ids de `d.hit` daqui (longe dos de ui/video_chamada.zig e ui/camera_ui.zig).
const id_base: usize = 0x5A3300;
/// O `[tela]` dos temas de terminal.
pub const id_barra: usize = id_base + 2;

// --- A escolha da fonte ---------------------------------------------------------------

var lista: [32]tela.Item = undefined;
var n_lista: usize = 0;
var lista_ms: i64 = 0;
var escolha_idx: usize = 0;

/// A fonte escolhida no painel (no Linux, a do sistema: o portal pergunta).
pub fn escolhida() tela.Item {
    if (tela.so_teste.load(.acquire)) return tela.Item.de(.teste, 0, "test", tela.teste_w, tela.teste_h);
    if (tela.escolha_do_sistema) return .{ .tipo = .monitor };
    if (escolha_idx < n_lista) return lista[escolha_idx];
    return .{ .tipo = .monitor };
}

fn atualizaLista(now: i64) void {
    // Na hora em que o painel abre (e a cada 3 s com ele aberto: janelas abrem e fecham).
    if (lista_ms != 0 and now - lista_ms < 3000) return;
    lista_ms = now;
    const antes: ?tela.Item = if (escolha_idx < n_lista) lista[escolha_idx] else null;
    n_lista = tela.lista(&lista);
    escolha_idx = 0;
    if (antes) |a| for (lista[0..n_lista], 0..) |it, i| if (it.tipo == a.tipo and it.id == a.id) {
        escolha_idx = i;
    };
}

// --- O botão da barra da call -----------------------------------------------------

/// Por que não dá para compartilhar agora (null: dá).
pub fn motivo(st: *const @import("state.zig").State) ?[]const u8 {
    if (sys.web) return i18n.tr("No navegador não dá para compartilhar a tela.", "Screen sharing isn't available in the browser.");
    if (st.voice == null) return i18n.tr("Entre numa call para compartilhar a tela.", "Join a call to share your screen.");
    if (st.voice_status != .connected) return i18n.tr("A call ainda está conectando.", "The call is still connecting.");
    if (!tela.tem_tela and !tela.so_teste.load(.acquire)) return i18n.tr("Compartilhar a tela não é suportado neste sistema.", "Screen sharing isn't supported on this system.");
    if (ffmpeg.known() == false) return i18n.tr("Compartilhar a tela precisa do FFmpeg (Configurações → Chat → Vídeos).", "Screen sharing needs FFmpeg (Settings → Chat → Videos).");
    return null;
}

fn noAr(ctx: *const d.Ctx) bool {
    return ctx.store.tr.nossa.ativa() or @import("../app_tela.zig").ativa();
}

/// O ícone: a tela, o pé e a seta para cima (no ar, a seta cheia).
pub fn icone(dl: *c.ImDrawList, cx: f32, cy: f32, col: d.Rgba, ao_vivo: bool) void {
    const u = col.u();
    c.ImDrawList_AddRectEx(dl, d.v(cx - 9, cy - 7), d.v(cx + 9, cy + 5), u, 2, 1.7, 0);
    d.line(dl, cx - 4, cy + 8.5, cx + 4, cy + 8.5, col, 1.7);
    d.line(dl, cx, cy + 5, cx, cy + 8.5, col, 1.7);
    if (ao_vivo) {
        c.ImDrawList_AddTriangleFilled(dl, d.v(cx, cy - 4.5), d.v(cx - 4, cy), d.v(cx + 4, cy), u);
        d.line(dl, cx, cy, cx, cy + 2.5, col, 2);
    } else {
        d.line(dl, cx, cy - 4, cx, cy + 2.5, col, 1.6);
        d.line(dl, cx - 3, cy - 1, cx, cy - 4, col, 1.6);
        d.line(dl, cx + 3, cy - 1, cx, cy - 4, col, 1.6);
    }
}

fn abrir(ctx: *d.Ctx, r: d.Rect) void {
    lista_ms = 0;
    ctx.popup(.{ .tela = .{ .x = r.x + r.w / 2 - 170, .y = r.y - 340 } });
}

/// O botão na barra de ícones da call (`br` já com o fundo de quem chama).
pub fn botao(ctx: *d.Ctx, dl: *c.ImDrawList, br: d.Rect, raio: f32) void {
    const on = noAr(ctx);
    const porque = if (on) null else motivo(ctx.st);
    const hb = d.hit(ctx, id_base + 1, br);
    qa.mark(br, "grid-screen-button", .{});
    const k = anim.to(anim.id("grid-screen", 0), if (hb.hovered and porque == null) 1 else 0, 24);
    const base = if (on) ctx.col(.text) else ctx.col(.elevated);
    d.rect(dl, br, base.mix(ctx.col(.hover), k * 0.5), raio);
    const ink = if (porque != null) ctx.col(.muted).alpha(0.45) else if (on) ctx.col(.bg) else ctx.col(.muted).mix(ctx.col(.text), k);
    icone(dl, br.x + br.w / 2, br.y + br.h / 2, ink, on);
    const dica = porque orelse (if (on) i18n.tr("Você está ao vivo", "You're live") else i18n.tr("Compartilhar a tela", "Share Your Screen"));
    d.tip(ctx, br, dica, hb.hovered);
    if (hb.clicked and porque == null) abrir(ctx, br);
}

/// O mesmo nos temas de terminal: `[tela]` / `[tela ●]`.
pub fn rotuloTty(ctx: *const d.Ctx) []const u8 {
    return if (noAr(ctx)) i18n.tr("[tela ●]", "[screen ●]") else i18n.tr("[tela]", "[screen]");
}

pub fn cliqueTty(ctx: *d.Ctx, clicked: bool, r: d.Rect, hovered: bool) void {
    const on = noAr(ctx);
    const porque = if (on) null else motivo(ctx.st);
    d.tip(ctx, r, porque orelse (if (on) i18n.tr("Você está ao vivo", "You're live") else i18n.tr("Compartilhar a tela", "Share Your Screen")), hovered);
    if (clicked and porque == null) abrir(ctx, r);
}

// --- O painel ------------------------------------------------------------------------

const Estilo = enum { destaque, perigo, comum };

fn botaoTexto(ctx: *d.Ctx, dl: *c.ImDrawList, id: usize, r: d.Rect, label: []const u8, estilo: Estilo, ativo: bool, mark: []const u8) bool {
    const hb = d.hit(ctx, id, r);
    qa.mark(r, "{s}", .{mark});
    const base = switch (estilo) {
        .destaque => ctx.col(.accent),
        .perigo => ctx.col(.danger),
        .comum => ctx.col(.rail).mix(ctx.col(.elevated), 0.3),
    };
    const fundo = if (!ativo) base.alpha(0.4) else if (hb.hovered) base.mix(d.Rgba.white, 0.1) else base;
    d.rect(dl, r, fundo, ctx.th.radius);
    const f = ctx.ui.get(.semibold);
    const ink = switch (estilo) {
        .destaque => ctx.col(.accent_text),
        .perigo => d.Rgba.white,
        .comum => ctx.col(.text),
    };
    const tw = @min(d.width(f, 13.5, label), r.w - 12);
    _ = d.textClipped(dl, f, 13.5, r.x + (r.w - tw) / 2, d.centerY(r, 13.5), if (ativo) ink else ink.alpha(0.6), label, r.w - 12);
    return hb.clicked and ativo;
}

fn rotuloSecao(ctx: *d.Ctx, dl: *c.ImDrawList, x: f32, y: f32, t: []const u8) void {
    d.text(dl, ctx.ui.get(.bold), 11.5, x, y, ctx.col(.muted), t);
}

fn rodinha(ctx: *d.Ctx, dl: *c.ImDrawList, cx: f32, cy: f32, raio: f32) void {
    const k = @as(f32, @floatFromInt(@mod(ctx.now_ms, 100_000))) / 1000.0;
    c.ImDrawList_PathArcTo(dl, d.v(cx, cy), raio, k * 5, k * 5 + 4.2, 24);
    c.ImDrawList_PathStroke(dl, ctx.col(.accent).u(), 2.5, 0);
    anim.every(50);
}

pub fn draw(ctx: *d.Ctx, x: f32, y: f32) void {
    const wd: f32 = 340;
    const escolher_lista = !tela.escolha_do_sistema or tela.so_teste.load(.acquire);
    const app_tela = @import("../app_tela.zig");
    const n = &ctx.store.tr.nossa;
    const vivo = n.ativa() or n.situacao == .acabou;
    const h: f32 = if (vivo or app_tela.escolhendo()) 196 else if (escolher_lista) 360 else 300;
    const r = popup.fit(ctx, x, y, wd, h);
    const dl = popup.beginWindow("##tela-envio", r);
    defer c.ImGui_End();
    ctx.dl = dl;
    qa.mark(r, "screen-panel", .{});
    d.shadow(dl, r, 14, 22, ctx.col(.shadow).alpha(0.55));
    d.rect(dl, r, ctx.col(.elevated), 14);
    d.border(dl, r, ctx.col(.border), 14, 1);
    d.rect(dl, .{ .x = r.x + 1, .y = r.y + 1, .w = r.w - 2, .h = 2.5 }, (if (n.ativa()) ctx.col(.danger) else ctx.col(.accent)).alpha(0.85), 4);
    const xr: d.Rect = .{ .x = r.right() - 37, .y = r.y + 9, .w = 28, .h = 28 };
    const xh = d.hit(ctx, id_base + 3, xr);
    qa.mark(xr, "screen-panel-close", .{});
    if (xh.hovered) d.rect(dl, xr, ctx.col(.hover), 7);
    d.line(dl, xr.x + 9, xr.y + 9, xr.x + 19, xr.y + 19, ctx.col(.muted), 1.8);
    d.line(dl, xr.x + 19, xr.y + 9, xr.x + 9, xr.y + 19, ctx.col(.muted), 1.8);
    if (xh.clicked) return popup.close(ctx);
    if (vivo) return painelNoAr(ctx, dl, r, n);
    if (app_tela.escolhendo()) return painelEscolhendo(ctx, dl, r);
    painelComecar(ctx, dl, r, escolher_lista);
}

fn painelComecar(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, escolher_lista: bool) void {
    const s = &ctx.st.settings;
    d.text(dl, ctx.ui.get(.bold), 15, r.x + 16, r.y + 13, ctx.col(.text), i18n.tr("Compartilhar a tela", "Share Your Screen"));
    var yy = r.y + 46;
    const px = r.x + 16;
    const pw = r.w - 32;
    rotuloSecao(ctx, dl, px, yy, i18n.tr("O QUE MOSTRAR", "WHAT TO SHARE"));
    yy += 20;
    if (escolher_lista) {
        atualizaLista(ctx.now_ms);
        const area: d.Rect = .{ .x = px, .y = yy, .w = pw, .h = 120 };
        d.rect(dl, area, ctx.col(.rail).mix(ctx.col(.elevated), 0.2), ctx.th.radius);
        c.ImDrawList_PushClipRect(dl, d.v(area.x, area.y), d.v(area.right(), area.bottom()), true);
        defer c.ImDrawList_PopClipRect(dl);
        if (n_lista == 0) {
            _ = d.textClipped(dl, ctx.ui.get(.regular), 13, area.x + 10, area.y + 10, ctx.col(.faint), i18n.tr("Nenhuma tela ou janela encontrada.", "No screen or window found."), area.w - 20);
        }
        const row_h: f32 = 28;
        for (lista[0..@min(n_lista, 4)], 0..) |*it, i| {
            const rr: d.Rect = .{ .x = area.x + 2, .y = area.y + 2 + @as(f32, @floatFromInt(i)) * (row_h + 1), .w = area.w - 4, .h = row_h };
            const hb = d.hit(ctx, id_base + 0x40 + i, rr);
            qa.mark(rr, "screen-source:{d}", .{i});
            const sel = i == escolha_idx;
            if (sel) d.rect(dl, rr, ctx.col(.accent).alpha(0.25), ctx.th.radius) else if (hb.hovered) d.rect(dl, rr, ctx.col(.hover), ctx.th.radius);
            if (hb.clicked) escolha_idx = i;
            const tipo = switch (it.tipo) {
                .monitor => i18n.tr("Tela", "Screen"),
                .janela => i18n.tr("Janela", "Window"),
                .teste => i18n.tr("Teste", "Test"),
            };
            var nb: [192]u8 = undefined;
            const linha = std.fmt.bufPrint(&nb, "{s} · {s} · {d}×{d}", .{ tipo, it.nomeSlice(), it.w, it.h }) catch it.nomeSlice();
            _ = d.textClipped(dl, ctx.ui.get(if (sel) .semibold else .regular), 13, rr.x + 8, d.centerY(rr, 13), if (sel) ctx.col(.text) else ctx.col(.muted), linha, rr.w - 16);
        }
        yy += area.h + 12;
    } else {
        _ = d.textClipped(dl, ctx.ui.get(.regular), 13, px, yy, ctx.col(.muted), i18n.tr("O sistema pergunta qual tela ou janela mostrar.", "The system asks which screen or window to share."), pw);
        yy += 22;
        if (s.tela_token.len > 0) {
            const lbl = i18n.tr("Perguntar de novo da próxima vez", "Ask again next time");
            const lw = d.width(ctx.ui.get(.medium), 12.5, lbl) + 8;
            const lr: d.Rect = .{ .x = px, .y = yy, .w = lw, .h = 20 };
            const lh = d.hit(ctx, id_base + 4, lr);
            qa.mark(lr, "screen-forget", .{});
            d.text(dl, ctx.ui.get(.medium), 12.5, px, yy + 2, if (lh.hovered) ctx.col(.text) else ctx.col(.accent), lbl);
            d.tip(ctx, lr, i18n.tr("Esquece a tela lembrada pelo sistema.", "Forgets the screen the system remembered."), lh.hovered);
            if (lh.clicked) {
                s.tela_token = .{};
                ctx.act(.save_settings);
            }
        }
        yy += 26;
    }
    rotuloSecao(ctx, dl, px, yy, i18n.tr("QUALIDADE", "QUALITY"));
    yy += 20;
    const premium = ctx.store.premium_type;
    const qs = [_]tf.Qualidade{ .hd720_30, .hd1080_30, .hd1080_60 };
    const atual = tf.daConfig(s.tela_qualidade, premium);
    const gap: f32 = 6;
    const bw = (pw - gap * 2) / 3;
    for (qs, 0..) |q, i| {
        const br: d.Rect = .{ .x = px + @as(f32, @floatFromInt(i)) * (bw + gap), .y = yy, .w = bw, .h = 30 };
        const pode = tf.permitida(q, premium);
        const hb = d.hit(ctx, id_base + 0x20 + i, br);
        qa.mark(br, "screen-quality:{d}", .{i});
        const sel = q == atual;
        d.rect(dl, br, if (sel) ctx.col(.accent) else if (hb.hovered and pode) ctx.col(.hover) else ctx.col(.rail).mix(ctx.col(.elevated), 0.3), ctx.th.radius);
        const f = ctx.ui.get(.semibold);
        const lbl = q.rotulo();
        const tw = d.width(f, 13, lbl);
        d.text(dl, f, 13, br.x + (br.w - tw) / 2, d.centerY(br, 13), if (sel) ctx.col(.accent_text) else if (pode) ctx.col(.text) else ctx.col(.faint), lbl);
        if (!pode) d.tip(ctx, br, i18n.tr("Acima de 720p a 30 qps, o Discord pede Nitro.", "Above 720p at 30 fps, Discord requires Nitro."), hb.hovered);
        if (hb.clicked and pode) {
            s.tela_qualidade = @intFromEnum(q);
            ctx.act(.save_settings);
        }
    }
    yy += 42;
    if (tela.tem_som or tela.so_teste.load(.acquire)) {
        const sr: d.Rect = .{ .x = px, .y = yy, .w = pw, .h = 24 };
        const sh = d.hit(ctx, id_base + 5, sr);
        qa.mark(sr, "screen-sound", .{});
        const caixa: d.Rect = .{ .x = px, .y = yy + 3, .w = 18, .h = 18 };
        d.rect(dl, caixa, if (s.tela_som) ctx.col(.accent) else ctx.col(.rail), 4);
        d.border(dl, caixa, if (s.tela_som) ctx.col(.accent) else ctx.col(.border), 4, 1);
        if (s.tela_som) {
            d.line(dl, caixa.x + 4, caixa.y + 9, caixa.x + 8, caixa.y + 13, ctx.col(.accent_text), 2);
            d.line(dl, caixa.x + 8, caixa.y + 13, caixa.x + 14, caixa.y + 5, ctx.col(.accent_text), 2);
        }
        d.text(dl, ctx.ui.get(.medium), 13.5, px + 28, d.centerY(sr, 13.5), ctx.col(.text), i18n.tr("Compartilhar o som", "Share sound"));
        const dica = if (@import("builtin").os.tag == .windows)
            i18n.tr("Manda o som do computador junto com a tela, sem o som do larperCord (no Windows mais antigo que o build 20348, vai tudo, inclusive a call).", "Sends your computer's sound with the screen, without larperCord's own sound (on Windows older than build 20348, everything goes, including the call).")
        else
            i18n.tr("Manda junto o que toca na saída de som padrão, inclusive a call: use fones ou deixe desligado se a call vai voltar para quem assiste.", "Sends what plays on your default sound output along with the screen, including the call: leave it off if the call would echo back to viewers.");
        d.tip(ctx, sr, dica, sh.hovered);
        if (sh.clicked) {
            s.tela_som = !s.tela_som;
            ctx.act(.save_settings);
        }
        yy += 32;
    }
    const porque = motivo(ctx.st);
    const sem_fonte = escolher_lista and n_lista == 0;
    const gr: d.Rect = .{ .x = px, .y = r.bottom() - 46, .w = pw, .h = 34 };
    if (botaoTexto(ctx, dl, id_base + 6, gr, i18n.tr("Transmitir", "Go Live"), .destaque, porque == null and !sem_fonte, "screen-go-live")) {
        ctx.act(.{ .tela = .transmitir });
    }
    if (porque) |p| d.tip(ctx, gr, p, ctx.hovering(gr));
}

fn painelEscolhendo(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) void {
    d.text(dl, ctx.ui.get(.bold), 15, r.x + 16, r.y + 13, ctx.col(.text), i18n.tr("Compartilhar a tela", "Share Your Screen"));
    rodinha(ctx, dl, r.x + 30, r.y + 72, 10);
    const t = if (tela.escolha_do_sistema and !tela.so_teste.load(.acquire)) i18n.tr("Escolha a tela na janela do sistema…", "Pick the screen in the system dialog…") else i18n.tr("Abrindo a captura…", "Starting the capture…");
    _ = d.textClipped(dl, ctx.ui.get(.medium), 13.5, r.x + 50, r.y + 64, ctx.col(.text), t, r.w - 66);
    qa.mark(r, "screen-choosing", .{});
    const cr: d.Rect = .{ .x = r.x + 16, .y = r.bottom() - 46, .w = r.w - 32, .h = 34 };
    if (botaoTexto(ctx, dl, id_base + 7, cr, i18n.tr("Cancelar", "Cancel"), .comum, true, "screen-cancel")) ctx.act(.{ .tela = .encerrar });
}

fn painelNoAr(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect, n: *const tr.Nossa) void {
    const px = r.x + 16;
    const pw = r.w - 32;
    if (n.situacao == .acabou) {
        d.text(dl, ctx.ui.get(.bold), 15, px, r.y + 13, ctx.col(.text), i18n.tr("A transmissão acabou", "Your stream ended"));
        _ = d.textClipped(dl, ctx.ui.get(.regular), 13, px, r.y + 50, ctx.col(.muted), motivoTexto(n.motivo), pw);
        const fr: d.Rect = .{ .x = px, .y = r.bottom() - 46, .w = pw, .h = 34 };
        if (botaoTexto(ctx, dl, id_base + 8, fr, i18n.tr("Fechar", "Close"), .comum, true, "screen-ended-close")) {
            ctx.store.tr.nossa.fechar();
            popup.close(ctx);
        }
        return;
    }
    const live = i18n.tr("AO VIVO", "LIVE");
    const lw = d.width(ctx.ui.get(.bold), 11, live) + 12;
    const lr: d.Rect = .{ .x = px, .y = r.y + 14, .w = lw, .h = 20 };
    d.rect(dl, lr, ctx.col(.danger), 5);
    d.text(dl, ctx.ui.get(.bold), 11, lr.x + 6, d.centerY(lr, 11), d.Rgba.white, live);
    const titulo = switch (n.situacao) {
        .ao_vivo => if (n.pausada) i18n.tr("Transmissão pausada", "Stream paused") else i18n.tr("Você está ao vivo", "You're live"),
        else => i18n.tr("Entrando no ar…", "Going live…"),
    };
    d.text(dl, ctx.ui.get(.bold), 15, lr.right() + 10, r.y + 14, ctx.col(.text), titulo);
    qa.mark(r, "screen-live", .{});
    var b: [96]u8 = undefined;
    const quem = i18n.plural(&b, n.espectadores, "{d} assistindo", "{d} assistindo", "{d} watching", "{d} watching", .{n.espectadores});
    var b2: [160]u8 = undefined;
    const o = tela_envia.opcoes();
    const resumo = if (tela_envia.somAtivo())
        i18n.fmt(&b2, "{s} · {s} · com som", "{s} · {s} · with sound", .{ quem, o.qualidade.rotulo() })
    else
        i18n.fmt(&b2, "{s} · {s}", "{s} · {s}", .{ quem, o.qualidade.rotulo() });
    _ = d.textClipped(dl, ctx.ui.get(.regular), 13, px, r.y + 48, ctx.col(.muted), resumo, pw);
    if (!ctx.st.tela_foco) {
        const vr: d.Rect = .{ .x = px, .y = r.y + 76, .w = pw, .h = 30 };
        if (botaoTexto(ctx, dl, id_base + 9, vr, i18n.tr("Ver sua transmissão", "View Your Stream"), .comum, true, "screen-view")) {
            ctx.st.tela_foco = true;
            popup.close(ctx);
            return;
        }
    }
    const gap: f32 = 8;
    const hw = (pw - gap) / 2;
    const pr: d.Rect = .{ .x = px, .y = r.bottom() - 46, .w = hw, .h = 34 };
    const no_ar = n.situacao == .ao_vivo;
    if (botaoTexto(ctx, dl, id_base + 10, pr, if (n.pausada) i18n.tr("Voltar", "Resume") else i18n.tr("Pausar", "Pause"), .comum, no_ar, "screen-pause")) {
        ctx.act(.{ .tela = if (n.pausada) .voltar else .pausar });
    }
    const sr: d.Rect = .{ .x = px + hw + gap, .y = pr.y, .w = hw, .h = 34 };
    if (botaoTexto(ctx, dl, id_base + 11, sr, i18n.tr("Parar de transmitir", "Stop Streaming"), .perigo, true, "screen-stop")) {
        ctx.act(.{ .tela = .encerrar });
        popup.close(ctx);
    }
}

pub fn motivoTexto(m: tr.Motivo) []const u8 {
    return switch (m) {
        .pedido, .acabou => i18n.tr("A transmissão foi encerrada.", "The stream was stopped."),
        .cheia => i18n.tr("A transmissão está cheia.", "The stream is full."),
        .sem_permissao => i18n.tr("Sem permissão para transmitir neste canal.", "You aren't allowed to stream in this channel."),
        .limite => i18n.tr("O Discord limitou as transmissões deste servidor agora.", "Discord is rate limiting streams in this server right now."),
        .caiu => i18n.tr("A conexão da transmissão caiu.", "The stream connection dropped."),
        .outro => i18n.tr("Não deu para transmitir.", "Couldn't go live."),
    };
}

// --- A nossa transmissão em foco ---------------------------------------------------------

/// A nossa transmissão no lugar da grade da call. false: não está em foco (ou não estamos
/// no ar).
pub fn telaNossa(ctx: *d.Ctx, dl: *c.ImDrawList, r: d.Rect) bool {
    if (!ctx.st.tela_foco) return false;
    const n = &ctx.store.tr.nossa;
    if (!n.ativa() or ctx.st.voice != n.alvo.channel) {
        ctx.st.tela_foco = false;
        return false;
    }
    const area = r.inset(10, 10);
    const radius = @max(ctx.th.radius, 6);
    d.rect(dl, area, d.Rgba.hex(0x0E0F12), radius);
    qa.mark(area, "own-stream-view", .{});
    const bar_h: f32 = 44;
    const video_r: d.Rect = .{ .x = area.x, .y = area.y + bar_h, .w = area.w, .h = @max(area.h - bar_h, 40) };
    video_chamada.nossaTela(ctx, dl, video_r, radius, n.pausada);
    // A faixa de cima: AO VIVO, "Sua transmissão · N assistindo", pausar, parar e voltar.
    const cy = area.y + bar_h / 2;
    var x = area.x + 12;
    const live = i18n.tr("AO VIVO", "LIVE");
    const lw = d.width(ctx.ui.get(.bold), 11, live) + 12;
    const lr: d.Rect = .{ .x = x, .y = cy - 10, .w = lw, .h = 20 };
    d.rect(dl, lr, ctx.col(.danger), 5);
    d.text(dl, ctx.ui.get(.bold), 11, lr.x + 6, d.centerY(lr, 11), d.Rgba.white, live);
    x += lw + 10;
    const f = ctx.ui.get(.semibold);
    const voltar = i18n.tr("Voltar à grade", "Back to grid");
    const parar_t = i18n.tr("Parar de transmitir", "Stop Streaming");
    const pausa_t = if (n.pausada) i18n.tr("Voltar", "Resume") else i18n.tr("Pausar", "Pause");
    var dir = area.right() - 10;
    const sw = d.width(f, 13, parar_t) + 24;
    const sr: d.Rect = .{ .x = dir - sw, .y = cy - 15, .w = sw, .h = 30 };
    if (botaoTexto(ctx, dl, id_base + 12, sr, parar_t, .perigo, true, "own-stream-stop")) ctx.act(.{ .tela = .encerrar });
    dir = sr.x - 8;
    const pwd = d.width(f, 13, pausa_t) + 24;
    const pr: d.Rect = .{ .x = dir - pwd, .y = cy - 15, .w = pwd, .h = 30 };
    if (botaoTexto(ctx, dl, id_base + 13, pr, pausa_t, .comum, n.situacao == .ao_vivo, "own-stream-pause")) ctx.act(.{ .tela = if (n.pausada) .voltar else .pausar });
    dir = pr.x - 8;
    const vw = d.width(f, 13, voltar) + 24;
    const vr: d.Rect = .{ .x = dir - vw, .y = cy - 15, .w = vw, .h = 30 };
    if (vr.x > x + 120) {
        if (botaoTexto(ctx, dl, id_base + 14, vr, voltar, .comum, true, "own-stream-back")) ctx.st.tela_foco = false;
        dir = vr.x - 8;
    }
    var b: [128]u8 = undefined;
    const t = switch (n.situacao) {
        .ao_vivo => i18n.plural(&b, n.espectadores, "Sua transmissão · {d} assistindo", "Sua transmissão · {d} assistindo", "Your stream · {d} watching", "Your stream · {d} watching", .{n.espectadores}),
        else => i18n.tr("Entrando no ar…", "Going live…"),
    };
    _ = d.textClipped(dl, f, 14, x, d.centerY(.{ .x = area.x, .y = area.y, .w = area.w, .h = bar_h }, 14), d.Rgba.white.alpha(0.92), t, @max(dir - x - 8, 0));
    return true;
}
